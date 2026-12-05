let title = "Nix CI health"
let query = "label:ci-health is:issue is:open is:public user:UnstoppableMango org:unmango"
let staleHours = 48.
let hour = 3600000.

type row = {
  repo: string,
  url: string,
  state: Health.state,
  redSince: option<string>,
  p50: option<float>,
  updated: string,
}

let toRow = (issue: Github.foundIssue) => {
  let m = Health.parseMarker(issue.body->Nullable.toOption)
  let red = issue.labels->Array.some(l => l.name == Health.redLabel)
  {
    repo: issue.repositoryUrl->String.split("/")->Array.slice(~start=-2)->Array.join("/"),
    url: issue.htmlUrl,
    // The label holds through an unknown run.
    state: red ? Red : m.state == Some(Green) ? Green : Unknown,
    redSince: red ? m.redSince : None,
    p50: m.p50,
    updated: issue.updatedAt,
  }
}

let duration = s =>
  switch s {
  | None => "–"
  | Some(s) =>
    let seconds = Math.floor(Float.mod(s, 60.))->Float.toString->String.padStart(2, "0")
    `${Math.floor(s /. 60.)->Float.toString}m ${seconds}s`
  }

let minute = iso => iso->String.replaceRegExp(/:\d\d(\.\d+)?Z$/, "Z")

let order = (state: Health.state) =>
  switch state {
  | Red => 0
  | Unknown => 1
  | Green => 2
  }

let byRepo = (a, b) => a.repo->String.localeCompare(b.repo)

let render = (rows, ~runUrl, ~now) => {
  let line = r => {
    let state = switch r.state {
    | Red => "🔴 red"
    | Unknown => "⚪ unknown"
    | Green => "🟢 green"
    }
    let since = r.redSince->Option.mapOr("–", minute)
    `| [${r.repo}](${r.url}) | ${state} | ${since} | ${duration(r.p50)} |`
  }
  let sorted = rows->Array.toSorted((a, b) =>
    switch Int.compare(order(a.state), order(b.state)) {
    | 0. => byRepo(a, b)
    | c => c
    }
  )
  [
    "| Repo | `main` | Red since | `required` p50 |",
    "| --- | --- | --- | --- |",
    ...sorted->Array.map(line),
    "",
    `Public repos whose \`ci-health\` job has run. [Updated](${runUrl}) ${minute(
        now->Date.toISOString,
      )}.`,
    "",
  ]->Array.join("\n")
}

let hoursSince = (now, iso) => (now->Date.getTime -. Health.time(iso)) /. hour

let due = (rows, now) =>
  rows->Array.filter(r =>
    switch (r.state, r.redSince) {
    | (Red, Some(since)) =>
      let hours = hoursSince(now, since)
      hours >= 24. && Float.mod(hours, 24.) < 1.
    | _ => false
    }
  )

type delivery =
  | Post({url: string, title: string, click: string, message: string})
  | Warn(string)

let page = (r, ~now, ~ntfyUrl, ~topic) => {
  let since = r.redSince->Option.getOr("")
  let days = Math.floor(hoursSince(now, since) /. 24.)->Float.toString
  switch topic {
  | "" => Warn(`${r.repo} has been red for ${days}d, but there is no ntfy topic to page`)
  | topic =>
    Post({
      url: `${ntfyUrl}/${topic}`,
      title: `${r.repo}: main red for ${days}d`,
      click: r.url,
      message: `main in ${r.repo} has been red since ${minute(since)}.`,
    })
  }
}

let digest = (rows, now) => {
  let notes = r =>
    [
      r.p50
      ->Option.filter(p => p > Health.thresholdSeconds)
      ->Option.map(p => `\`${Health.check}\` p50 ${duration(Some(p))}`),
      r.state == Unknown ? Some(`no \`${Health.check}\` result`) : None,
      hoursSince(now, r.updated) > staleHours
        ? Some(`not updated since ${minute(r.updated)}`)
        : None,
    ]->Array.keepSome
  let lines =
    rows
    ->Array.toSorted(byRepo)
    ->Array.filterMap(r =>
      switch notes(r) {
      | [] => None
      | notes => Some(`- [${r.repo}](${r.url}): ${notes->Array.join("; ")}`)
      }
    )
  switch lines {
  | [] => None
  | lines => Some(["Weekly digest", "", ...lines, ""]->Array.join("\n"))
  }
}

type init = {method: string, headers: dict<string>, body: string}
type reply = {ok: bool, status: int}
@val external fetch: (string, init) => promise<reply> = "fetch"

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let octokit = Github.make(input("token"))
  let {owner, repo}: Github.repo = Cli.parseRepo(input("repository"))
  let {issues, search} = octokit.rest
  let now = Date.make()
  let found = await octokit->Github.paginateNested(
    search.issuesAndPullRequests,
    {q: query, perPage: 100},
  )
  let rows = found->Array.map(toRow)
  let body = render(rows, ~runUrl=input("run-url"), ~now)
  let _ = await Github.Core.summary->Github.Core.addRaw(body)->Github.Core.write
  if input("write") == "true" {
    let open_ = await octokit->Github.paginate(
      issues.listForRepo,
      {owner, repo, state: "open", perPage: 100},
    )
    let issueNumber = switch open_->Array.find(i =>
      i.pullRequest->Option.isNone && i.title == title
    ) {
    | Some({number}) =>
      let _ = await issues.update({owner, repo, issueNumber: number, body})
      number
    | None =>
      let {data: {number, nodeId}} = await issues.create({owner, repo, title, body})
      await octokit->Github.pin(~number, ~nodeId)
      number
    }

    switch (input("digest"), digest(rows, now)) {
    | ("true", Some(body)) =>
      let _ = await issues.createComment({owner, repo, issueNumber, body})
    | _ => ()
    }

    if input("page") == "true" {
      let (ntfyUrl, topic) = (input("ntfy-url"), input("ntfy-topic"))
      let pages = due(rows, now)
      for i in 0 to pages->Array.length - 1 {
        let r = pages->Array.getUnsafe(i)
        let failed = reason => Github.Core.warning(`paging for ${r.repo} failed: ${reason}`)
        switch page(r, ~now, ~ntfyUrl, ~topic) {
        | Warn(message) => Github.Core.warning(message)
        | Post({url, title, click, message}) =>
          try {
            let headers = dict{"Title": title, "Tags": "rotating_light", "Click": click}
            let {ok, status} = await fetch(url, {method: "POST", headers, body: message})
            ok ? Github.Core.info(`paged for ${r.repo}`) : failed(status->Int.toString)
          } catch {
          | JsExn(e) => failed(e->JsExn.message->Option.getOr("unknown error"))
          }
        }
      }
    }
  }
}

let subcommand: Cli.subcommand = {
  name: "health aggregate",
  summary: "Keep the pinned \"Nix CI health\" issue listing every public repo's ci-health issue",
  run,
}
