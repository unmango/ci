type kind =
  | @as("current") Current
  | @as("bumped") Bumped
  | @as("unbuildable") Unbuildable
  | @as("failed") Failed

type result = {name: string, kind: kind, title?: string, reason?: string}

external fromJson: JSON.t => array<result> = "%identity"
let parse = text => text->JSON.parseOrThrow->fromJson
let json = results => results->JSON.stringifyAny->Option.getOr("[]")

let unbuildable = 3
let timedOut = 124

let parseList = stdout =>
  stdout->String.split("\n")->Array.map(String.trim)->Array.filter(l => l != "")

let lastLine = text => parseList(text)->Array.at(-1)

let listed = ({exitCode, stdout, stderr}: Github.Exec.output) =>
  exitCode == 0
    ? Ok(parseList(stdout))
    : Error(`list failed: ${lastLine(stderr)->Option.getOr(`exit ${exitCode->Int.toString}`)}`)

let classify = (~name, ~timeout, ~code, ~stdout, ~stderr, ~changed) =>
  switch code {
  | c if c == timedOut => {name, kind: Failed, reason: `timed out after ${timeout}`}
  | 0 if !changed => {name, kind: Current}
  | c if c == unbuildable && !changed => {
      name,
      kind: Failed,
      reason: "reported unbuildable without changing anything",
    }
  | c if c == 0 || c == unbuildable =>
    let title = lastLine(stdout)->Option.getOr(`${name}: update`)
    {name, kind: c == 0 ? Bumped : Unbuildable, title}
  | c =>
    let reason =
      lastLine(stderr)->Option.orElse(lastLine(stdout))->Option.getOr(`exit ${c->Int.toString}`)
    {name, kind: Failed, reason}
  }

let isBump = r => r.kind == Bumped || r.kind == Unbuildable
let failures = results => results->Array.filter(r => r.kind == Failed)

let describe = ({name, kind, ?title, ?reason}) => {
  let detail = title->Option.mapOr(reason->Option.mapOr("", r => `: ${r}`), t => ` (${t})`)
  `${name}: ${(kind :> string)}${detail}`
}

// The inputs carry the token, and the runner's ACTIONS_ tokens can write the cache.
let commandEnv = env =>
  env
  ->Dict.toArray
  ->Array.filter(((k, _)) => !(/^(INPUT_|ACTIONS_)/->RegExp.test(k)))
  ->Dict.fromArray

let renderFailures = (failures, ~runUrl, ~now) => {
  let last = now->Date.toISOString->String.replaceRegExp(/\.\d+Z$/, "Z")
  // Code spans, so an @mention in build output notifies nobody.
  let lines =
    failures->Array.map(f =>
      `- \`${f.name}\`: \`${f.reason->Option.getOr("")->String.replaceAll("`", "'")}\``
    )
  [
    `Rewritten by each [package updates run](${runUrl}); last ${last}.`,
    "",
    lines == [] ? "No package failed to update." : lines->Array.join("\n"),
    "",
  ]->Array.join("\n")
}

let updateBranch = name => `update/${name}`
let scratchBranch = (branch, base) => `${branch}-${base->String.slice(~start=0, ~end=12)}`

type labelChange = AddLabel | RemoveLabel | KeepLabels
type publishPlan =
  | AlreadyTitled(int, string)
  | DryRun(option<int>, string)
  | Publish({pr: option<int>, title: string, label: labelChange})

let publishPlan = (~result, ~pr: option<Github.pullRequest>, ~label, ~dryRun) => {
  let title = result.title->Option.getOr(`${result.name}: update`)
  let labelled = pr->Option.mapOr(false, pr => pr.labels->Array.some(l => l.name == label))
  let number = pr->Option.map(pr => pr.number)
  switch pr {
  | Some(pr) if pr.title == title => AlreadyTitled(pr.number, title)
  | _ if dryRun => DryRun(number, title)
  | _ =>
    let label = switch (result.kind, labelled) {
    | (Unbuildable, false) => AddLabel
    | (Bumped, true) => RemoveLabel
    | _ => KeepLabels
    }
    Publish({pr: number, title, label})
  }
}

let issueTitle = "Package update failures"

type reportPlan = Rewrite(int) | Create | Leave

let reportPlan = (issues: array<Github.issue>, ~any) =>
  switch issues->Array.find(i => i.pullRequest->Option.isNone && i.title == issueTitle) {
  | Some(i) => Rewrite(i.number)
  | None if any => Create
  | None => Leave
  }

@scope("process") @val external processEnv: dict<string> = "env"

let input = name => Github.Core.input(name, {required: false})
let git = args => Github.Exec.run("git", args)
let quiet = args => Github.Exec.output("git", args, {ignoreReturnCode: true, silent: true})
let command = (cmd, args) =>
  Github.Exec.output(cmd, args, {ignoreReturnCode: true, env: commandEnv(processEnv)})

let bumpAll = async names => {
  let (bump, timeout) = (input("bump"), input("timeout"))
  let head = await Github.Exec.output("git", ["rev-parse", "HEAD"], {silent: true})
  let base = head.stdout->String.trim
  let results = []
  for i in 0 to names->Array.length - 1 {
    let name = names->Array.getUnsafe(i)
    let _ = await git(["reset", "--quiet", "--hard", base])
    let _ = await git(["clean", "--quiet", "--force", "-d"])
    let args = [timeout, "bash", "-c", `${bump} "$1"`, "bump", name]
    let {exitCode: code, stdout, stderr} = await command("timeout", args)
    let _ = await git(["add", "--all"])
    let staged = await quiet(["diff", "--cached", "--quiet"])
    let changed = staged.exitCode != 0
    let result = classify(~name, ~timeout, ~code, ~stdout, ~stderr, ~changed)
    if isBump(result) {
      let _ = await git(["diff", "--cached", "--binary", `--output=${input("dir")}/${name}.patch`])
    }
    Github.Core.info(describe(result))
    results->Array.push(result)
  }
  let _ = await git(["reset", "--quiet", "--hard", base])
  results
}

let autoMerge = `
mutation($id: ID!) {
  enablePullRequestAutoMerge(input: { pullRequestId: $id, mergeMethod: SQUASH }) { clientMutationId }
}`

let pinIssue = `mutation($id: ID!) { pinIssue(input: { issueId: $id }) { issue { id } } }`

let message = e => e->JsExn.message->Option.getOr("failed")

// So update/<name> never points at base and its PR never shows an empty diff.
let moveBranch = async (octokit: Github.t, {owner, repo}: Github.repo, ~branch, input) => {
  let git = octokit.rest.git
  let {Github.branch: {branchName: scratch}, expectedHeadOid: base} = input
  let _ = await git.createRef({owner, repo, ref: `refs/heads/${scratch}`, sha: base})
  let moved = try {
    let sha = await octokit->Github.commit(input)
    let ref = `heads/${branch}`
    let _ = try await git.updateRef({owner, repo, ref, sha, force: true}) catch {
    | JsExn(e) if [404, 422]->Array.includes(e->Github.status->Nullable.getOr(0)) =>
      await git.createRef({owner, repo, ref: `refs/${ref}`, sha})
    }
    Ok()
  } catch {
  | e => Error(e)
  }
  let _ = await git.deleteRef({owner, repo, ref: `heads/${scratch}`})
  switch moved {
  | Ok() => ()
  | Error(e) => throw(e)
  }
}

let publish = async (octokit: Github.t, repository: Github.repo, result, ~dryRun) => {
  let {owner, repo} = repository
  let (base, label) = (input("base"), input("label"))
  let branch = updateBranch(result.name)
  let head = `${owner}:${branch}`
  let prs = await octokit->Github.paginate(
    octokit.rest.pulls.list,
    {owner, repo, state: "open", head, perPage: 100},
  )
  switch publishPlan(~result, ~pr=prs[0], ~label, ~dryRun) {
  | AlreadyTitled(number, title) =>
    Github.Core.info(`${branch}: #${number->Int.toString} already has ${title}`)
  | DryRun(pr, title) =>
    let what = pr->Option.mapOr("open a PR", n => `update #${n->Int.toString}`)
    Github.Core.info(`${branch}: would ${what} with ${title}`)
  | Publish({pr, title, label: change}) =>
    let _ = await git(["reset", "--quiet", "--hard", base])
    let _ = await git(["apply", "--index", `${input("dir")}/${result.name}.patch`])
    let scratch = scratchBranch(branch, base)
    switch Github.prepare(
      ~repo=repository,
      ~branch=scratch,
      ~expectedHeadOid=base,
      ~message=title,
    ) {
    | Refused(paths) =>
      let paths = paths->Array.join(", ")
      JsError.throwWithMessage(`refused to push symlinks, submodules or workflows: ${paths}`)
    | Unchanged => JsError.throwWithMessage("the patch changed nothing")
    | Commit(input) => await octokit->moveBranch(repository, ~branch, input)
    }

    let issueNumber = switch pr {
    | Some(pullNumber) =>
      let _ = await octokit.rest.pulls.update({owner, repo, pullNumber, title})
      pullNumber
    | None =>
      let body = "Automated update to the latest upstream release."
      let pull = {Github.owner, repo, title, head: branch, base: input("default-branch"), body}
      let {data} = await octokit.rest.pulls.create(pull)
      try {
        let _: unknown = await octokit->Github.graphql(autoMerge, {"id": data.nodeId})
      } catch {
      | JsExn(e) =>
        Github.Core.info(`#${data.number->Int.toString}: auto-merge not enabled: ${message(e)}`)
      }
      data.number
    }

    let issues = octokit.rest.issues
    switch change {
    | AddLabel =>
      let _ = await issues.addLabels({owner, repo, issueNumber, labels: [label]})
    | RemoveLabel =>
      let _ = await issues.removeLabel({owner, repo, issueNumber, name: label})
    | KeepLabels => ()
    }
    let verb = pr->Option.isSome ? "updated" : "opened"
    Github.Core.info(`${branch}: #${issueNumber->Int.toString} ${verb} with ${title}`)
  }
}

let report = async (octokit: Github.t, {owner, repo}: Github.repo, ~body, ~any) => {
  let issues = octokit.rest.issues
  let open_ = await octokit->Github.paginate(
    issues.listForRepo,
    {owner, repo, state: "open", perPage: 100},
  )
  switch reportPlan(open_, ~any) {
  | Rewrite(issueNumber) =>
    let _ = await issues.update({owner, repo, issueNumber, body})
  | Leave => ()
  | Create =>
    let {data} = await issues.create({owner, repo, title: issueTitle, body})
    try {
      let _: unknown = await octokit->Github.graphql(pinIssue, {"id": data.nodeId})
    } catch {
    | JsExn(e) => Github.Core.warning(`could not pin #${data.number->Int.toString}: ${message(e)}`)
    }
  }
}

let run = async _args => {
  let dryRun = input("dry-run") == "true"
  let client = () => (Github.make(input("token")), Cli.parseRepo(input("repository")))
  switch input("step") {
  | "bump" =>
    let list = await command("bash", ["-c", input("list")])
    switch listed(list) {
    | Error(message) => Github.Core.setFailed(message)
    | Ok(names) =>
      let results = await bumpAll(names)
      Github.Core.setOutput("results", json(results))
      Github.Core.setOutput("failures", json(failures(results)))
    }
  | "publish" =>
    let (octokit, repository) = client()
    let results = parse(input("results"))
    let failed = failures(results)
    let bumps = results->Array.filter(isBump)
    for i in 0 to bumps->Array.length - 1 {
      let {name} as result = bumps->Array.getUnsafe(i)
      try await octokit->publish(repository, result, ~dryRun) catch {
      | JsExn(e) =>
        Github.Core.warning(`${name}: ${message(e)}`)
        failed->Array.push({name, kind: Failed, reason: `publishing failed: ${message(e)}`})
      }
    }
    Github.Core.setOutput("failures", json(failed))
  | "report" =>
    let failed = parse(input("failures"))
    let body = renderFailures(failed, ~runUrl=input("run-url"), ~now=Date.make())
    let _ = await Github.Core.summary->Github.Core.addRaw(body)->Github.Core.write
    if !dryRun {
      let (octokit, repository) = client()
      await octokit->report(repository, ~body, ~any=failed->Array.length > 0)
    }
  | step => Github.Core.setFailed(`unknown step ${step}`)
  }
}

let subcommand: Cli.subcommand = {
  name: "package-updates",
  summary: "Bump each listed package, then publish one PR per bump and a failures issue",
  run,
}
