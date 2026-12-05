open Test
open! Health

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)
let contains = (body, part) =>
  assertion(~operator="contains", (b, p) => b->String.includes(p), body, part)

let since = "2026-11-15T00:00:00Z"
let (ok, bad) = (Some("success"), Some("failure"))

let iso = ms => ms->Date.fromTime->Date.toISOString

// Day `d` of November 2026, the gate finishing `minutes` after the run starts.
let run = (~minutes=4., d, conclusion) => {
  let start = Date.UTC.makeWithYMDH(~year=2026, ~month=10, ~day=d, ~hours=9)
  {
    createdAt: iso(start),
    startedAt: iso(start),
    htmlUrl: `https://example.test/runs/${d->Int.toString}`,
    conclusion,
    completedAt: conclusion->Option.map(_ => iso(start +. minutes *. 60000.)),
  }
}

let summarize = (~prev: marker={}, runs) => summarize(runs, ~prev, ~since)

test("unknown with no finished gate", () => {
  let r = summarize([run(22, None)])
  equals(r.state, Unknown)
  equals(r.latest, None)
  equals(r.p50, None)
})

test("green when the latest finished gate passed, skipping one still running", () => {
  let r = summarize([run(22, None), run(21, ok), run(20, bad)])
  equals(r.state, Green)
  equals(r.redSince, None)
  equals(r.latest->Option.map(l => l.htmlUrl), Some("https://example.test/runs/21"))
})

test("cancelled gates count toward nothing", () => {
  let r = summarize([run(22, Some("cancelled")), run(~minutes=3., 21, ok)])
  equals(r.state, Green)
  equals(r.runs, 1)
})

test("timed_out is red", () => equals(summarize([run(22, Some("timed_out"))]).state, Red))

let streak = {state: Red, redSince: "2026-10-01T00:00:00Z"}

test("a red streak starts at the first failure after the last green", () => {
  let failed = run(20, bad)
  let runs = [run(22, bad), run(21, Some("cancelled")), failed, run(19, ok)]
  let r = summarize(~prev=streak, runs)
  equals(r.state, Red)
  equals(r.redSince, Some(failed.createdAt))
})

test("a streak older than the fetched runs keeps the recorded start", () =>
  equals(
    summarize(~prev=streak, [run(22, bad), run(21, bad)]).redSince,
    Some("2026-10-01T00:00:00Z"),
  )
)

test("a new streak with no green fetched starts at the oldest failure", () => {
  let oldest = run(21, bad)
  equals(summarize(~prev={state: Green}, [run(22, bad), oldest]).redSince, Some(oldest.createdAt))
})

test("an unknown report carries the streak start until a green one", () => {
  let unknown = summarize(~prev=streak, [])
  equals(unknown.redSince, Some("2026-10-01T00:00:00Z"))
  let prev = {state: unknown.state, redSince: ?unknown.redSince}
  equals(summarize(~prev, [run(22, bad)]).redSince, Some("2026-10-01T00:00:00Z"))
  equals(summarize(~prev={state: Green}, []).redSince, None)
})

test("percentiles are nearest-rank over runs in the window", () => {
  let r = summarize([
    run(~minutes=2., 22, ok),
    run(~minutes=8., 21, ok),
    run(20, bad),
    run(~minutes=60., 10, ok),
  ])
  equals(r.runs, 3)
  equals(r.p50, Some(240.))
  equals(r.p90, Some(480.))
  equals(r.slow, false)
})

test("flags a p50 over five minutes", () => {
  equals(summarize([run(~minutes=6., 22, ok)]).slow, true)
  equals(summarize([run(~minutes=5., 22, ok)]).slow, false)
})

test("times a gate from the start of its own attempt", () => {
  let r = run(~minutes=10., 22, ok)
  let startedAt = iso(Date.fromString(r.startedAt)->Date.getTime +. 7. *. 60000.)
  equals(summarize([{...r, startedAt}]).p50, Some(180.))
})

let now = Date.fromString("2026-11-22T15:36:00Z")
let render = (~prs=[], ~scheduled=?, report) =>
  render(report, ~prs, ~branch="main", ~runUrl="https://example.test/run", ~now, ~scheduled?)

test("the marker line keeps its format and reads back", () => {
  let failed = run(22, bad)
  let body = render(summarize([failed, run(21, ok)]))
  equals(
    body->String.split("\n")->Array.get(0),
    Some(
      `<!-- ci-health {"state":"red","red_since":"${failed.createdAt}","p50":240,"p90":240} -->`,
    ),
  )
  equals(parseMarker(Some(body)), {state: Red, redSince: failed.createdAt, p50: 240., p90: 240.})
})

test("an empty report writes nulls into the marker", () =>
  contains(
    render(summarize([])),
    `<!-- ci-health {"state":"unknown","red_since":null,"p50":null,"p90":null} -->`,
  )
)

let pr: Github.issue = {
  number: 3,
  nodeId: "",
  title: "chore(deps): x",
  body: Null,
  labels: [],
  htmlUrl: "https://example.test/pr/3",
}

test("renders the table and the PR list", () => {
  let six = run(~minutes=6., ...)
  let body = render(summarize([six(22, bad), six(21, ok)]), ~prs=[pr])
  contains(
    body,
    "| `main` | 🔴 red since 2026-11-22 09:00 UTC ([latest](https://example.test/runs/22)) |",
  )
  contains(body, "| `required` p50, 7 days | 6m 0s ⚠️ over 5m 0s |")
  contains(body, "| 1 |\n\n- [chore(deps): x](https://example.test/pr/3)\n\nMeasured")
  contains(body, "[Updated](https://example.test/run) 2026-11-22 15:36 UTC.\n")
})

test("renders an empty report", () => {
  let body = render(summarize([]))
  contains(body, "No `required` result yet")
  contains(body, "| `required` p90, 7 days | n/a |")
  contains(body, "| 0 |\n\nMeasured")
})

test("renders the latest scheduled run, which never changes the state", () => {
  let report = summarize([run(21, ok)])
  let url = "https://example.test/runs/s"
  let red = render(report, ~scheduled={conclusion: "failure", htmlUrl: url})
  contains(red, `| Scheduled run | 🔴 failure ([run](${url})) |`)
  equals(parseMarker(Some(red)).state, Some(Green))
  contains(
    render(report, ~scheduled={conclusion: "success", htmlUrl: url}),
    "| Scheduled run | 🟢 success ",
  )
  equals(render(report)->String.includes("Scheduled"), false)
})

let workflowRun = (~attempt=1, id, conclusion): Github.workflowRun => {
  id: Int.toFloat(id),
  createdAt: `2026-11-2${id->Int.toString}T09:00:00Z`,
  runStartedAt: "start",
  runAttempt: attempt,
  htmlUrl: `https://example.test/runs/${id->Int.toString}`,
  conclusion: Nullable.fromOption(conclusion),
}

test("scheduled skips cancelled runs and is None with none", () => {
  let runs = [workflowRun(1, Some("cancelled")), workflowRun(2, Some("timed_out"))]
  equals(scheduled(runs), Some({conclusion: "timed_out", htmlUrl: "https://example.test/runs/2"}))
  equals(scheduled([]), None)
})

let job = (~name=check, ~attempt=?, conclusion): Github.job => {
  name,
  runAttempt: ?attempt,
  conclusion: Value(conclusion),
  completedAt: Value("end"),
}

let testPromise = (name, body) =>
  testAsync(name, done => body()->Promise.thenResolve(() => done())->ignore)

let sources = (~recent, ~latest=[], jobs) => {
  recent: async () => recent,
  latest: async () => latest,
  jobs: async id => jobs(id),
  attemptStart: async (id, attempt) => `attempt ${attempt->Int.toString} of ${id->Float.toString}`,
}

testPromise("collect times a re-run job from its own attempt", async () => {
  let runs = await collect(
    sources(~recent=[workflowRun(~attempt=2, 1, None)], _ => [job(~attempt=1, "success")]),
  )
  equals(runs->Array.map(r => (r.conclusion, r.startedAt)), [(ok, "attempt 1 of 1")])
})

testPromise(
  "collect falls back to the latest runs only when none in the window finished",
  async () => {
    let latest = [workflowRun(2, None)]
    let jobs = conclusion =>
      id => [job(~name="build", "failure"), job(id == 1. ? conclusion : "failure")]
    let quiet = await collect(sources(~recent=[workflowRun(1, None)], ~latest, jobs("cancelled")))
    equals(
      quiet->Array.map(r => (r.htmlUrl, r.startedAt)),
      [("https://example.test/runs/2", "start")],
    )
    let busy = await collect(sources(~recent=[workflowRun(1, None)], ~latest, jobs("success")))
    equals(busy->Array.map(r => r.htmlUrl), ["https://example.test/runs/1"])
  },
)

test("windowStart is seven days back, to the second", () =>
  equals(windowStart(Date.fromString("2026-11-22T15:36:00.123Z")), "2026-11-15T15:36:00Z")
)

let labelled = (state, labels) =>
  labelChange(state, ~labels=labels->Array.map(name => {Github.name: name}))

test("the red label is added on red and removed only on green", () => {
  equals(labelled(Red, []), AddRed)
  equals(labelled(Red, [redLabel]), KeepLabels)
  equals(labelled(Green, [redLabel, "other"]), RemoveRed)
  equals(labelled(Green, []), KeepLabels)
  equals(labelled(Unknown, [redLabel]), KeepLabels)
})

test("a missing, edited or CRLF marker", () => {
  let read = body => {
    let {?state, ?redSince, ?p50} = parseMarker(body)
    (state, redSince, p50)
  }
  equals(read(None), (None, None, None))
  equals(read(Some("no marker here")), (None, None, None))
  equals(read(Some("<!-- ci-health {broken -->")), (None, None, None))
  equals(read(Some(`<!-- ci-health {"state":"red"} -->\r\nrest`)), (Some(Red), None, None))
  equals(
    read(Some(`<!-- ci-health {"state":"red","red_since":42,"p50":"1"} -->`)),
    (Some(Red), None, None),
  )
})
