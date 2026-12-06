type evalError = {attr: string, error: string}

// `attrPath` is `[type, system, name]`.
type job = {
  attr: string,
  attrPath: array<string>,
  drvPath?: string,
  error?: string,
}

type build = {
  system: string,
  runner: string,
  packages: array<string>,
  checks: array<string>,
}

type plan = {matrix: array<build>, errors: array<evalError>}

external toJob: JSON.t => job = "%identity"

let parseJobs = text =>
  text
  ->String.split("\n")
  ->Array.filter(line => line->String.trim != "")
  ->Array.map(line => line->JSON.parseOrThrow->toJob)

let runner = system =>
  switch system {
  | "x86_64-linux" => Some("ubuntu-latest")
  | "aarch64-linux" => Some("ubuntu-24.04-arm")
  | "aarch64-darwin" => Some("macos-latest")
  | _ => None
  }

// The trace quotes source lines, which any nearby edit changes.
let cause = error =>
  error->Option.map(e => {
    let plain = e->String.replaceRegExp(/\x1b\[[0-9;]*m/g, "")
    plain
    ->String.slice(~start=Math.Int.max(plain->String.lastIndexOf("error:"), 0))
    ->String.trim
    ->String.replaceRegExp(/\/nix\/store\/[0-9a-z]{32}-/g, "/nix/store/")
  })

let installable = path =>
  ".#" ++
  path
  ->Array.map(s => /^[A-Za-z_][\w'-]*$/->RegExp.test(s) ? s : JSON.String(s)->JSON.stringify)
  ->Array.join(".")

// No base builds every head output.
let plan = (head: array<job>, base) => {
  let before = base->Option.getOr([])->Array.map(j => (j.attr, j))->Dict.fromArray
  let builds = Dict.make()
  let errors: array<evalError> = []
  head->Array.forEach(job => {
    let prev = before->Dict.get(job.attr)
    switch job {
    | {error} =>
      if cause(prev->Option.flatMap(p => p.error)) != cause(Some(error)) {
        errors->Array.push({attr: job.attr, error})
      }
    | _ if prev->Option.flatMap(p => p.drvPath) == job.drvPath => ()
    | {attr, attrPath} =>
      let system = attrPath->Array.getUnsafe(1)
      switch runner(system) {
      | None => errors->Array.push({attr, error: `no hosted runner for ${system}`})
      | Some(runner) =>
        let build =
          builds->Dict.get(system)->Option.getOr({system, runner, packages: [], checks: []})
        builds->Dict.set(system, build)
        let outputs = attrPath[0] == Some("packages") ? build.packages : build.checks
        outputs->Array.push(installable(attrPath))
      }
    }
  })
  let matrix =
    builds
    ->Dict.valuesToArray
    ->Array.toSorted((a, b) => String.localeCompare(a.system, b.system))
    ->Array.map(b => {
      ...b,
      packages: b.packages->Array.toSorted(String.compare),
      checks: b.checks->Array.toSorted(String.compare),
    })
  {matrix, errors}
}

let render = ({matrix, errors}, ~full) => {
  let lines = [full ? "## Full build" : "## Changed outputs", ""]
  if matrix == [] {
    lines->Array.pushMany(["Nothing to build.", ""])
  }
  matrix->Array.forEach(b => {
    let items = [...b.packages, ...b.checks]->Array.map(i => `- \`${i->String.slice(~start=2)}\``)
    lines->Array.pushMany([`### ${b.system}`, "", ...items, ""])
  })
  if errors != [] {
    lines->Array.pushMany(["## Evaluation errors", ""])
    errors->Array.forEach(e =>
      lines->Array.pushMany([`### \`${e.attr}\``, "", "```", e.error->String.trim, "```", ""])
    )
  }
  lines->Array.join("\n")
}

type sha = {sha: string}
type pullRequest = {base: sha}
type event = {
  @as("pull_request") pullRequest?: pullRequest,
  before?: string,
  created?: bool,
}

external toEvent: JSON.t => event = "%identity"

// None builds everything.
let baseSha = (~eventName, event, ~full) =>
  switch (eventName, event) {
  | _ if full => None
  | ("pull_request", {pullRequest: {base: {sha}}}) => Some(sha)
  | ("push", {before, created: ?None | Some(false)}) => Some(before)
  | _ => None
  }

// nix-eval-jobs from this repo's lock, so base and head agree on it.
let evalArgs = (~actionPath, ~flake, ~systems, ~full) => [
  "run",
  "--inputs-from",
  `path:${actionPath}/../../..`,
  "nixpkgs#nix-eval-jobs",
  "--",
  "--impure",
  "--force-recurse",
  "--no-instantiate",
  "--workers",
  "4",
  "--max-memory-size",
  "3072",
  "--argstr",
  "flake",
  flake,
  "--argstr",
  "systems",
  systems,
  "--arg",
  "full",
  full ? "true" : "false",
  `${actionPath}/jobs.nix`,
]

@val external btoa: string => string = "btoa"

let fetchArgs = (~head, ~token, ~sha) => [
  "-C",
  head,
  "-c",
  `http.extraheader=AUTHORIZATION: basic ${btoa(`x-access-token:${token}`)}`,
  "fetch",
  "--depth",
  "1",
  "origin",
  sha,
]

type sources = {
  evaluate: (string, ~full: bool) => promise<array<job>>,
  fetch: string => promise<unit>,
}

type diff = {plan: plan, full: bool, warning: option<string>}

let diff = async (sources, ~head, ~sha) => {
  let full = sha->Option.isNone
  let headJobs = await sources.evaluate(`git+file://${head}`, ~full)
  let (base, warning) = switch sha {
  | None => (None, None)
  | Some(sha) =>
    try {
      await sources.fetch(sha)
      (Some(await sources.evaluate(`git+file://${head}?rev=${sha}&shallow=1`, ~full)), None)
    } catch {
    // A force-push can leave the base commit gone.
    | JsExn(e) =>
      let message = e->JsExn.message->Option.getOr("failed")
      (None, Some(`${message}\nBuilding every output.`))
    }
  }
  {plan: plan(headJobs, base), full: base->Option.isNone, warning}
}

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let (head, actionPath, systems) = (input("head"), input("action-path"), input("systems"))
  let event = Github.event()->toEvent
  let sha = baseSha(~eventName=Github.eventName(), event, ~full=input("full") == "true")
  let output = async (cmd, args) => {
    let options: Github.Exec.options = {silent: true, ignoreReturnCode: true}
    switch await Github.Exec.output(cmd, args, options) {
    | {exitCode: 0, stdout} => stdout
    | {stderr} => JsError.throwWithMessage(`${cmd} failed:\n${stderr}`)
    }
  }
  let sources = {
    evaluate: async (flake, ~full) =>
      (await output("nix", evalArgs(~actionPath, ~flake, ~systems, ~full)))->parseJobs,
    fetch: async sha => {
      let _ = await output("git", fetchArgs(~head, ~token=input("token"), ~sha))
    },
  }
  let {plan, full, warning} = await diff(sources, ~head, ~sha)
  warning->Option.forEach(Github.Core.warning)
  Github.Core.setOutput("matrix", plan.matrix->JSON.stringifyAny->Option.getOr("[]"))
  let _ = await Github.Core.summary->Github.Core.addRaw(render(plan, ~full))->Github.Core.write
  if plan.errors != [] {
    let count = plan.errors->Array.length->Int.toString
    Github.Core.setFailed(`${count} output(s) failed to evaluate`)
  }
}

let subcommand: Cli.subcommand = {
  name: "drv-diff",
  summary: "Plan a build of the checks and packages whose derivation changed since the base",
  run,
}
