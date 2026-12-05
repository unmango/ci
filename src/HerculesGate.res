type verdict =
  | @as("wait") Wait
  | @as("pass") Pass
  | @as("fail") Fail
  | @as("timeout") Timeout

type evaluation = {
  verdict: verdict,
  status: option<Github.status>,
  ignored: array<Github.status>,
}

let time = (s: Github.status) => s.createdAt->Date.fromString->Date.getTime

let newest = (a: Github.status, b: Github.status) =>
  switch time(b) -. time(a) {
  | d if d != 0. && !Float.isNaN(d) => d
  | _ => b.id -. a.id
  }

// Only the creator ties a status to an app.
let trusted = (s: Github.status, ~login) =>
  s.creator->Nullable.mapOr(false, c => c.login == login && c.kind == "Bot")

let evaluate = (statuses: array<Github.status>, ~context, ~login, ~remaining, ~interval) => {
  let forContext = statuses->Array.filter(s => s.context == context)->Array.toSorted(newest)
  let status = forContext->Array.find(s => trusted(s, ~login))
  let verdict = switch status {
  | Some({state: "success"}) => Pass
  | Some({state: "pending"}) | None => interval > remaining ? Timeout : Wait
  | Some(_) => Fail
  }
  {verdict, status, ignored: forContext->Array.filter(s => !trusted(s, ~login))}
}

let appLogin = ({id, slug}: Github.app, ~id as expected) =>
  id->Int.toFloat == expected
    ? Ok(`${slug}[bot]`)
    : Error(`app ${slug} has id ${id->Int.toString}, expected ${expected->Float.toString}`)

let ignoring = (s: Github.status, ~context) => {
  let creator = s.creator->Nullable.toOption
  let login = creator->Option.mapOr("unknown", c => c.login)
  let kind = creator->Option.mapOr("?", c => c.kind)
  `ignoring ${s.state} on ${context} from ${login} (${kind})`
}

type outcome =
  | Passed(string)
  | Failed(string)

let outcome = ({verdict, status}, ~context, ~login, ~minutes) => {
  let link =
    status
    ->Option.flatMap(s => s.targetUrl->Nullable.toOption)
    ->Option.mapOr("", url => ` (${url})`)
  switch (verdict, status) {
  | (Pass, _) => Passed(`${context} passed${link}`)
  | (Fail, Some({state})) => Failed(`${context} is ${state}${link}`)
  | _ => Failed(`no final ${context} from ${login} within ${minutes} minutes`)
  }
}

@val external toNumber: string => float = "Number"

let sleep = ms => Promise.make((resolve, _) => setTimeoutFloat(() => resolve(), ms)->ignore)

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let number = name =>
    switch input(name)->toNumber {
    | n if Float.isNaN(n) => JsError.throwWithMessage(`${name} is not a number`)
    | n => n
    }
  let octokit = Github.make(input("token"))
  let {owner, repo} = Cli.parseRepo(input("repository"))
  let context = input("context")
  let sha = input("sha")
  let minutes = input("timeout-minutes")
  let {data: app} = await octokit.rest.apps.getBySlug({appSlug: input("app-slug")})
  let login = switch appLogin(app, ~id=number("app-id")) {
  | Ok(login) => login
  | Error(message) => JsError.throwWithMessage(message)
  }
  Github.Core.info(`waiting for ${context} from ${login} on ${sha}`)

  let deadline = Date.now() +. number("timeout-minutes") *. 60000.
  let interval = number("interval-seconds") *. 1000.
  let rec poll = async () => {
    let statuses = await octokit->Github.paginate(
      octokit.rest.repos.listCommitStatusesForRef,
      {owner, repo, ref: sha, perPage: 100},
    )
    let result = evaluate(statuses, ~context, ~login, ~remaining=deadline -. Date.now(), ~interval)
    result.ignored->Array.forEach(s => Github.Core.warning(ignoring(s, ~context)))
    switch result.verdict {
    | Wait =>
      await sleep(interval)
      await poll()
    | _ => result
    }
  }
  let result = await poll()

  Github.Core.setOutput("verdict", (result.verdict :> string))
  Github.Core.setOutput("ignored", result.ignored->Array.length->Int.toString)
  switch outcome(result, ~context, ~login, ~minutes) {
  | Passed(message) => Github.Core.info(message)
  | Failed(message) => Github.Core.setFailed(message)
  }
}

let subcommand: Cli.subcommand = {
  name: "hercules-gate",
  summary: "Wait for the Hercules app's commit status and pass only if it is green",
  run,
}
