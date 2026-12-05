open Test
open PackageUpdates

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

test("parseList drops blank lines and whitespace", () => {
  equals(parseList(" a\n\nb \n"), ["a", "b"])
  equals(parseList(""), [])
})

test("listed fails with the list command's last error line", () => {
  equals(listed({exitCode: 0, stdout: "a\nb\n", stderr: ""}), Ok(["a", "b"]))
  equals(listed({exitCode: 1, stdout: "", stderr: "x\nno flake\n"}), Error("list failed: no flake"))
  equals(listed({exitCode: 2, stdout: "", stderr: ""}), Error("list failed: exit 2"))
})

let classify = (~code, ~stdout="building\np: 1.0 -> 1.1\n", ~stderr="", changed) =>
  classify(~name="p", ~timeout="1m", ~code, ~stdout, ~stderr, ~changed)

test("classify reads the exit code and the work tree", () => {
  let bumped = classify(~code=0, true)
  equals(bumped, {name: "p", kind: Bumped, title: "p: 1.0 -> 1.1"})
  equals(json([bumped]), `[{"name":"p","kind":"bumped","title":"p: 1.0 -> 1.1"}]`)
  equals(classify(~code=unbuildable, true), {name: "p", kind: Unbuildable, title: "p: 1.0 -> 1.1"})
  equals(classify(~code=0, false), {name: "p", kind: Current})
  equals(classify(~code=unbuildable, false).kind, Failed)
  equals(
    classify(~code=1, ~stderr="x\nnix-update failed\n", true),
    {name: "p", kind: Failed, reason: "nix-update failed"},
  )
  equals(classify(~code=0, ~stdout="", true), {name: "p", kind: Bumped, title: "p: update"})
  equals(classify(~code=2, ~stdout="", false).reason, Some("exit 2"))
  equals(classify(~code=124, true), {name: "p", kind: Failed, reason: "timed out after 1m"})
})

test("commandEnv drops the action's inputs and the runner's tokens", () => {
  let env = dict{"INPUT_TOKEN": "t", "ACTIONS_RUNTIME_TOKEN": "r", "GITHUB_TOKEN": "g"}
  equals(commandEnv(env), dict{"GITHUB_TOKEN": "g"})
})

test("renderFailures lists failures or says there are none", () => {
  let render = failures =>
    renderFailures(failures, ~runUrl="https://run", ~now=Date.fromString("2026-11-27T00:30:00.1Z"))
  equals(
    render([{name: "p", kind: Failed, reason: "bo`om"}]),
    "Rewritten by each [package updates run](https://run); last 2026-11-27T00:30:00Z.\n\n- `p`: `bo'om`\n",
  )
  equals(render([])->String.includes("No package failed to update."), true)
})

test("scratchBranch is named for the update branch and its base", () =>
  equals(scratchBranch("update/a", "basesha000000000"), "update/a-basesha00000")
)

let pr = (~labels=[], ~title, n): Github.pullRequest => {
  number: n,
  nodeId: `PR${n->Int.toString}`,
  title,
  body: Null,
  labels: labels->Array.map(name => {Github.name: name}),
  head: {ref: "update/a", sha: "h", repo: Null},
}

let bumped = {name: "a", kind: Bumped, title: "a: 1 -> 2"}
let label = "renovate:needs-human"
let plan = (~dryRun=false, ~result=bumped, pr) => publishPlan(~result, ~pr, ~label, ~dryRun)

test("publishPlan opens a PR on a new update branch", () => {
  equals(plan(None), Publish({pr: None, title: "a: 1 -> 2", label: KeepLabels}))
  equals(
    plan(~result={...bumped, kind: Unbuildable}, None),
    Publish({pr: None, title: "a: 1 -> 2", label: AddLabel}),
  )
})

test("publishPlan retitles an open PR for a newer version and unlabels a fixed bump", () =>
  equals(
    plan(Some(pr(~labels=[label], ~title="a: 1 -> 1.5", 4))),
    Publish({pr: Some(4), title: "a: 1 -> 2", label: RemoveLabel}),
  )
)

test("publishPlan leaves a PR that already has the version alone", () =>
  equals(plan(Some(pr(~title="a: 1 -> 2", 4))), AlreadyTitled(4, "a: 1 -> 2"))
)

test("publishPlan writes nothing on a dry run", () => {
  equals(plan(~dryRun=true, None), DryRun(None, "a: 1 -> 2"))
  equals(plan(~dryRun=true, Some(pr(~title="a: 1", 4))), DryRun(Some(4), "a: 1 -> 2"))
})

let issue = (~pullRequest=?, ~title="Package update failures", n): Github.issue => {
  number: n,
  nodeId: `I${n->Int.toString}`,
  title,
  body: Null,
  labels: [],
  htmlUrl: "",
  ?pullRequest,
}

test("reportPlan rewrites the open failures issue", () =>
  equals(reportPlan([issue(2)], ~any=false), Rewrite(2))
)

test("reportPlan opens the issue on the first failure only", () => {
  let others = [issue(~title="Other", 5), issue(~pullRequest=JSON.Null, 6)]
  equals(reportPlan(others, ~any=false), Leave)
  equals(reportPlan(others, ~any=true), Create)
})
