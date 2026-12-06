open Test
open DrvDiff

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let testPromise = (name, body) =>
  testAsync(name, done => body()->Promise.thenResolve(() => done())->ignore)

let job = (kind, system, name, drv): job => {
  attr: `${kind}.${system}.${name}`,
  attrPath: [kind, system, name],
  drvPath: `/nix/store/${drv}-${name}.drv`,
}
let broken = (kind, system, name, error): job => {
  attr: `${kind}.${system}.${name}`,
  attrPath: [kind, system, name],
  error,
}
let jsonl = jobs => jobs->Array.map(j => JSON.stringifyAny(j)->Option.getOr(""))->Array.join("\n")

let failure = (attr, error): evalError => {attr, error}

test("parseJobs reads one job per line and skips blank lines", () => {
  let jobs = parseJobs(
    jsonl([
      job("packages", "x86_64-linux", "a", "1"),
      broken("checks", "x86_64-linux", "b", "boom"),
    ]) ++ "\n\n",
  )
  equals(jobs->Array.length, 2)
  equals(jobs[1]->Option.flatMap(j => j.error), Some("boom"))
})

test("installable quotes segments that aren't plain identifiers", () => {
  equals(installable(["packages", "x86_64-linux", "hello"]), ".#packages.x86_64-linux.hello")
  equals(installable(["packages", "x86_64-linux", "foo.bar"]), `.#packages.x86_64-linux."foo.bar"`)
  equals(installable(["checks", "aarch64-darwin", "1.37"]), `.#checks.aarch64-darwin."1.37"`)
})

let base = [
  job("packages", "x86_64-linux", "a", "1"),
  job("packages", "x86_64-linux", "b", "1"),
  job("packages", "aarch64-darwin", "a", "1"),
  job("checks", "x86_64-linux", "fmt", "1"),
]

test("an unchanged head builds nothing", () => {
  let p = plan(base, Some(base))
  equals(p.matrix, [])
  equals(p.errors, [])
})

test("only outputs whose drv changed or are new are built, per system", () => {
  let head = [
    job("packages", "x86_64-linux", "a", "2"),
    job("packages", "x86_64-linux", "b", "1"),
    job("packages", "aarch64-darwin", "a", "2"),
    job("checks", "x86_64-linux", "fmt", "1"),
    job("checks", "x86_64-linux", "new", "1"),
  ]
  equals(
    plan(head, Some(base)).matrix,
    [
      {
        system: "aarch64-darwin",
        runner: "macos-latest",
        packages: [".#packages.aarch64-darwin.a"],
        checks: [],
      },
      {
        system: "x86_64-linux",
        runner: "ubuntu-latest",
        packages: [".#packages.x86_64-linux.a"],
        checks: [".#checks.x86_64-linux.new"],
      },
    ],
  )
})

let sizes = p =>
  p.matrix->Array.map(b => (b.system, b.packages->Array.length + b.checks->Array.length))

test("with no base everything is built", () =>
  equals(sizes(plan(base, None)), [("aarch64-darwin", 1), ("x86_64-linux", 3)])
)

test("aarch64-linux runs on the hosted arm runner", () =>
  equals(
    plan([job("packages", "aarch64-linux", "a", "1")], None).matrix->Array.map(b => b.runner),
    ["ubuntu-24.04-arm"],
  )
)

test("a head eval error is reported unless base failed the same way", () => {
  let old = broken("packages", "x86_64-linux", "d", "old")
  let head = [...base, broken("packages", "x86_64-linux", "c", "new"), old]
  let p = plan(head, Some([...base, old]))
  equals(p.errors, [failure("packages.x86_64-linux.c", "new")])
  equals(p.matrix, [])
})

test("errors differing only in their trace count as the same", () => {
  let at = (h, line) => {
    let store = `/nix/store/${h->String.repeat(32)}`
    `error:\n  … while calling the 'throw' builtin\n  at ${store}-source/flake.nix:4:74:\n  3| ${line}\n\n  \x1b[31;1merror:\x1b[0m nope ${store}-x`
  }
  let errors = (head, base) =>
    plan(
      [broken("packages", "x86_64-linux", "d", head)],
      Some([broken("packages", "x86_64-linux", "d", base)]),
    ).errors->Array.length
  equals(errors(at("a", "one"), at("b", "two")), 0)
  equals(errors("error: new", "error: old"), 1)
  equals(errors("missing 'foo'", "missing 'bar'"), 1)
})

test("with no base every eval error is reported", () =>
  equals(plan([broken("packages", "x86_64-linux", "d", "old")], None).errors->Array.length, 1)
)

test("a system with no hosted runner is an error", () => {
  let p = plan([job("packages", "x86_64-darwin", "a", "1")], None)
  equals(p.matrix, [])
  equals(p.errors, [failure("packages.x86_64-darwin.a", "no hosted runner for x86_64-darwin")])
})

test("render lists each system's outputs and the eval errors", () => {
  let p = plan(
    [job("packages", "x86_64-linux", "a", "2"), broken("checks", "x86_64-linux", "c", "boom\n")],
    Some(base),
  )
  equals(
    render(p, ~full=false),
    "## Changed outputs\n\n### x86_64-linux\n\n- `packages.x86_64-linux.a`\n\n" ++ "## Evaluation errors\n\n### `checks.x86_64-linux.c`\n\n```\nboom\n```\n",
  )
  equals(render({matrix: [], errors: []}, ~full=true), "## Full build\n\nNothing to build.\n")
})

let pr: event = {pullRequest: {base: {sha: "b1"}}}

test("baseSha diffs a PR against its base and a push against before", () => {
  equals(baseSha(~eventName="pull_request", pr, ~full=false), Some("b1"))
  equals(baseSha(~eventName="push", {before: "b0", created: false}, ~full=false), Some("b0"))
})

test("baseSha builds everything for a new branch, a schedule, a manual run, or full", () => {
  let created = {before: "0"->String.repeat(40), created: true}
  equals(baseSha(~eventName="push", created, ~full=false), None)
  equals(baseSha(~eventName="schedule", {}, ~full=false), None)
  equals(baseSha(~eventName="workflow_dispatch", {}, ~full=false), None)
  equals(baseSha(~eventName="pull_request", pr, ~full=true), None)
})

let after = (args, name) => args[args->Array.indexOf(name) + 1]

test("evalArgs runs this repo's nix-eval-jobs over jobs.nix", () => {
  let flake = "git+file:///w"
  let args = evalArgs(
    ~actionPath="/a/drv-diff",
    ~flake,
    ~systems="x86_64-linux aarch64-darwin",
    ~full=true,
  )
  equals(
    args->Array.slice(~start=0, ~end=5),
    ["run", "--inputs-from", "path:/a/drv-diff/../../..", "nixpkgs#nix-eval-jobs", "--"],
  )
  equals(args->Array.at(-1), Some("/a/drv-diff/jobs.nix"))
  equals(after(args, "flake"), Some(flake))
  equals(after(args, "full"), Some("true"))
  equals(after(args, "systems"), Some("x86_64-linux aarch64-darwin"))
})

test("fetchArgs fetches the base into the checkout with the token", () =>
  equals(
    fetchArgs(~head="/w", ~token="t", ~sha="b1"),
    [
      "-C",
      "/w",
      "-c",
      `http.extraheader=AUTHORIZATION: basic ${btoa("x-access-token:t")}`,
      "fetch",
      "--depth",
      "1",
      "origin",
      "b1",
    ],
  )
)

let headFlake = "git+file:///w"
let baseFlake = "git+file:///w?rev=b1&shallow=1"

let sources = (~fetched=true, flakes) => {
  let calls = []
  let sources = {
    evaluate: async (flake, ~full) => {
      calls->Array.push(`${flake} full=${full ? "true" : "false"}`)
      switch flakes->Dict.get(flake) {
      | Some(jobs) => jobs
      | None => JsError.throwWithMessage("eval broke")
      }
    },
    fetch: async sha => {
      calls->Array.push(`fetch ${sha}`)
      if !fetched {
        JsError.throwWithMessage("not our ref")
      }
    },
  }
  (sources, calls)
}

testPromise("diff fetches the base and builds what changed", async () => {
  let head = [...base->Array.slice(~start=1), job("packages", "x86_64-linux", "a", "2")]
  let (s, calls) = sources(Dict.fromArray([(headFlake, head), (baseFlake, base)]))
  let d = await diff(s, ~head="/w", ~sha=Some("b1"))
  equals(sizes(d.plan), [("x86_64-linux", 1)])
  equals((d.full, d.warning), (false, None))
  equals(calls, [`${headFlake} full=false`, "fetch b1", `${baseFlake} full=false`])
})

testPromise("diff with no base evaluates only the head, with the nightly list", async () => {
  let (s, calls) = sources(Dict.fromArray([(headFlake, base)]))
  let d = await diff(s, ~head="/w", ~sha=None)
  equals((sizes(d.plan)->Array.length, d.full, d.warning), (2, true, None))
  equals(calls, [`${headFlake} full=true`])
})

testPromise("diff builds everything when the base can't be fetched", async () => {
  let (s, _) = sources(~fetched=false, Dict.fromArray([(headFlake, base)]))
  let d = await diff(s, ~head="/w", ~sha=Some("b1"))
  equals((sizes(d.plan)->Array.length, d.full), (2, true))
  equals(d.warning->Option.map(w => w->String.includes("not our ref")), Some(true))
})

testPromise("diff builds everything when the base fails to evaluate", async () => {
  let (s, _) = sources(Dict.fromArray([(headFlake, base)]))
  let d = await diff(s, ~head="/w", ~sha=Some("b1"))
  equals((sizes(d.plan)->Array.length, d.full, d.plan.errors), (2, true, []))
  equals(d.warning->Option.map(w => w->String.includes("eval broke")), Some(true))
})

testPromise("diff throws when the head fails to evaluate", async () => {
  let (s, _) = sources(Dict.make())
  let thrown = try {
    let _ = await diff(s, ~head="/w", ~sha=Some("b1"))
    false
  } catch {
  | JsExn(_) => true
  }
  equals(thrown, true)
})
