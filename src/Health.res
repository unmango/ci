let check = "required"
let windowDays = 7
let thresholdSeconds = 300.
let healthLabel = "ci-health"
let redLabel = "ci-health:red"
let needsHuman = "renovate:needs-human"

type state =
  | @as("green") Green
  | @as("red") Red
  | @as("unknown") Unknown

// A push run of the caller's workflow, joined with its gate job.
type gateRun = {
  createdAt: string,
  // Start of the attempt that ran the gate job.
  startedAt: string,
  htmlUrl: string,
  conclusion: option<string>,
  completedAt: option<string>,
}

type marker = {state?: state, redSince?: string, p50?: float, p90?: float}

type report = {
  state: state,
  redSince: option<string>,
  p50: option<float>,
  p90: option<float>,
  latest: option<gateRun>,
  runs: int,
  slow: bool,
}

type scheduledRun = {conclusion: string, htmlUrl: string}

let finished = conclusion => ["success", "failure", "timed_out"]->Array.includes(conclusion)
let isDone = (r: gateRun) => r.conclusion->Option.mapOr(false, finished)

let percentile = (xs, p) =>
  xs
  ->Array.toSorted(Float.compare)
  ->Array.get(Math.Int.ceil(p *. xs->Array.length->Int.toFloat) - 1)

let time = iso => iso->Date.fromString->Date.getTime

let summarize = (runs, ~prev: marker, ~since) => {
  let done = runs->Array.filter(isDone)
  let latest = done[0]
  let state = switch latest {
  | None => Unknown
  | Some({conclusion: Some("success")}) => Green
  | Some(_) => Red
  }

  // Only green ends a streak; unknown carries it forward.
  let kept = prev.state == Some(Green) ? None : prev.redSince
  let redSince = switch state {
  | Unknown => kept
  | Green => None
  | Red =>
    switch done->Array.findIndex(r => r.conclusion == Some("success")) {
    | green if green > 0 => done[green - 1]->Option.map(r => r.createdAt)
    // The streak is older than anything fetched.
    | _ => kept->Option.orElse(done[done->Array.length - 1]->Option.map(r => r.createdAt))
    }
  }

  let durations =
    done
    ->Array.filter(r => r.createdAt >= since)
    ->Array.map(r => (time(r.completedAt->Option.getOr("")) -. time(r.startedAt)) /. 1000.)
  let p50 = percentile(durations, 0.5)
  {
    state,
    redSince,
    p50,
    p90: percentile(durations, 0.9),
    latest,
    runs: durations->Array.length,
    slow: p50->Option.mapOr(false, p => p > thresholdSeconds),
  }
}

let duration = s =>
  switch s {
  | None => "n/a"
  | Some(s) =>
    `${Math.floor(s /. 60.)->Float.toString}m ${Math.floor(Float.mod(s, 60.))->Float.toString}s`
  }

let when_ = iso =>
  `${iso->String.slice(~start=0, ~end=10)} ${iso->String.slice(~start=11, ~end=16)} UTC`

let markerLine = ({state, redSince, p50, p90}: report) => {
  let number = n => n->Option.mapOr(JSON.Null, n => JSON.Number(n))
  let json = dict{
    "state": JSON.String((state :> string)),
    "red_since": redSince->Option.mapOr(JSON.Null, s => JSON.String(s)),
    "p50": number(p50),
    "p90": number(p90),
  }
  `<!-- ci-health ${JSON.Object(json)->JSON.stringify} -->`
}

let render = (report, ~prs: array<Github.issue>, ~branch, ~runUrl, ~now, ~scheduled=?) => {
  let link = report.latest->Option.mapOr("", l => l.htmlUrl)
  let main = switch report.state {
  | Unknown => `No \`${check}\` result yet`
  | Green => `🟢 green ([run](${link}))`
  | Red => `🔴 red since ${when_(report.redSince->Option.getOr(""))} ([latest](${link}))`
  }
  let slow = report.slow ? ` ⚠️ over ${duration(Some(thresholdSeconds))}` : ""
  let days = windowDays->Int.toString
  let scheduled = switch scheduled {
  | Some({conclusion, htmlUrl}: scheduledRun) =>
    let icon = conclusion == "success" ? "🟢" : "🔴"
    `| Scheduled run | ${icon} ${conclusion} ([run](${htmlUrl})) |\n`
  | None => ""
  }
  let list = prs->Array.map(pr => `- [${pr.title}](${pr.htmlUrl})\n`)->Array.join("")
  let list = list == "" ? "" : list ++ "\n"
  let updated = when_(now->Date.toISOString)
  `${markerLine(report)}

| | |
| --- | --- |
| \`${branch}\` | ${main} |
${scheduled}| \`${check}\` p50, ${days} days | ${duration(report.p50)}${slow} |
| \`${check}\` p90, ${days} days | ${duration(report.p90)} |
| Runs, ${days} days | ${report.runs->Int.toString} |
| \`${needsHuman}\` | ${prs->Array.length->Int.toString} |

${list}Measured from a run's start to \`${check}\` finishing, on pushes to \`${branch}\`. [Updated](${runUrl}) ${updated}.
`
}

let markerPattern = /^<!-- ci-health (.*) -->\r?$/m

let parseMarker = (body): marker => {
  let json = try body
  ->Option.flatMap(b => markerPattern->RegExp.exec(b))
  ->Option.flatMap(m => m->RegExp.Result.matches->Array.getUnsafe(0))
  ->Option.map(s => JSON.parseOrThrow(s)) catch {
  // A hand-edited marker shouldn't fail the run.
  | _ => None
  }
  let field = key =>
    switch json {
    | Some(Object(d)) => d->Dict.get(key)
    | _ => None
    }
  let number = key =>
    switch field(key) {
    | Some(Number(n)) => Some(n)
    | _ => None
    }
  {
    state: ?switch field("state") {
    | Some(String("green")) => Some(Green)
    | Some(String("red")) => Some(Red)
    | Some(String("unknown")) => Some(Unknown)
    | _ => None
    },
    redSince: ?switch field("red_since") {
    | Some(String(s)) => Some(s)
    | _ => None
    },
    p50: ?number("p50"),
    p90: ?number("p90"),
  }
}

let scheduled = (runs: array<Github.workflowRun>) =>
  runs
  ->Array.find(r => r.conclusion->Nullable.mapOr(false, finished))
  ->Option.map(r => {conclusion: r.conclusion->Nullable.getOr(""), htmlUrl: r.htmlUrl})

type sources = {
  recent: unit => promise<array<Github.workflowRun>>,
  latest: unit => promise<array<Github.workflowRun>>,
  jobs: float => promise<array<Github.job>>,
  attemptStart: (float, int) => promise<string>,
}

let gate = async (run: Github.workflowRun, {jobs, attemptStart}) => {
  let all = await jobs(run.id)
  let job = all->Array.find((j: Github.job) => j.name == check)
  let startedAt = switch job->Option.flatMap(j => j.runAttempt) {
  // A partial re-run keeps the job from an earlier attempt, which started at another time.
  | Some(attempt) if attempt != run.runAttempt => await attemptStart(run.id, attempt)
  | _ => run.runStartedAt
  }
  {
    createdAt: run.createdAt,
    startedAt,
    htmlUrl: run.htmlUrl,
    conclusion: job->Option.flatMap(j => j.conclusion->Nullable.toOption),
    completedAt: job->Option.flatMap(j => j.completedAt->Nullable.toOption),
  }
}

let collect = async sources => {
  let join = async runs => {
    let out = []
    // In turn, so a busy repo doesn't trip the secondary rate limit.
    for i in 0 to runs->Array.length - 1 {
      let joined = await gate(runs->Array.getUnsafe(i), sources)
      out->Array.push(joined)
    }
    out
  }
  let recent = await sources.recent()
  let joined = await join(recent)
  if joined->Array.some(isDone) {
    joined
  } else {
    // A quiet repo has nothing in the window, but still has a latest result.
    let latest = await sources.latest()
    await join(latest)
  }
}

let windowStart = now =>
  (now->Date.getTime -. windowDays->Int.toFloat *. 86400000.)
  ->Date.fromTime
  ->Date.toISOString
  ->String.replaceRegExp(/\.\d+Z$/, "Z")

type labelChange =
  | AddRed
  | RemoveRed
  | KeepLabels

let labelChange = (state, ~labels: array<Github.label>) =>
  switch (state, labels->Array.some(l => l.name == redLabel)) {
  | (Red, false) => AddRed
  | (Green, true) => RemoveRed
  | _ => KeepLabels
  }

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let octokit = Github.make(input("token"))
  let repository = Cli.parseRepo(input("repository"))
  let {owner, repo} = repository
  let now = Date.make()
  let since = windowStart(now)
  let {data: {defaultBranch: branch}} = await octokit.rest.repos.get(repository)
  let {actions, issues} = octokit.rest
  let ensureLabel = async (name, color, description) =>
    try {
      let _ = await issues.createLabel({owner, repo, name, color, description})
    } catch {
    | JsExn(e) if e->Github.status == Value(422) => ()
    }

  let pushRuns: Github.listRuns = {
    owner,
    repo,
    workflowId: input("workflow"),
    branch,
    event: "push",
    perPage: 100,
  }
  let gateRuns = await collect({
    recent: () =>
      octokit->Github.paginateNested(
        actions.listWorkflowRuns,
        {...pushRuns, created: `>=${since}`},
      ),
    latest: async () => {
      let {data} = await actions.listWorkflowRuns({...pushRuns, perPage: 50})
      data.workflowRuns
    },
    jobs: runId =>
      octokit->Github.paginateNested(
        actions.listJobsForWorkflowRun,
        {owner, repo, runId, perPage: 100},
      ),
    attemptStart: async (runId, attemptNumber) => {
      let {data} = await actions.getWorkflowRunAttempt({owner, repo, runId, attemptNumber})
      data.runStartedAt
    },
  })
  let schedule = {...pushRuns, event: "schedule", status: "completed", perPage: 10}
  let {data: {workflowRuns: scheduledRuns}} = await actions.listWorkflowRuns(schedule)

  let open_ = {Github.owner, repo, labels: healthLabel, state: "open", perPage: 100}
  let {data: labelled} = await issues.listForRepo({...open_, sort: "created", direction: "asc"})
  let issue = labelled->Array.find(i => i.pullRequest->Option.isNone)
  let needingHuman = await octokit->Github.paginate(
    issues.listForRepo,
    {...open_, labels: needsHuman},
  )
  let prs = needingHuman->Array.filter(i => i.pullRequest->Option.isSome)

  let prev = parseMarker(issue->Option.flatMap(i => i.body->Nullable.toOption))
  let report = summarize(gateRuns, ~prev, ~since)
  let runUrl = input("run-url")
  let body = render(report, ~prs, ~branch, ~runUrl, ~now, ~scheduled=?scheduled(scheduledRuns))
  let _ = await Github.Core.summary->Github.Core.addRaw(body)->Github.Core.write
  Github.Core.setOutput("state", (report.state :> string))
  if input("write") == "true" {
    let (issueNumber, nodeId, labels) = switch issue {
    | Some({number, nodeId, labels}) =>
      let _ = await issues.update({owner, repo, issueNumber: number, body})
      (number, nodeId, labels)
    | None =>
      await ensureLabel(healthLabel, "0e8a16", "This repo's CI health report")
      let {data} = await issues.create({
        owner,
        repo,
        title: "CI health",
        body,
        labels: [healthLabel],
      })
      (data.number, data.nodeId, [])
    }

    await octokit->Github.pin(~number=issueNumber, ~nodeId)

    switch labelChange(report.state, ~labels) {
    | AddRed =>
      await ensureLabel(redLabel, "d73a4a", "main's gate is failing")
      let _ = await issues.addLabels({owner, repo, issueNumber, labels: [redLabel]})
    | RemoveRed =>
      let _ = await issues.removeLabel({owner, repo, issueNumber, name: redLabel})
    | KeepLabels => ()
    }
  }
}

let subcommand: Cli.subcommand = {
  name: "health",
  summary: "Keep the pinned ci-health issue reporting the required gate on the default branch",
  run,
}
