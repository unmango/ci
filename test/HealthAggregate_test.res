open Test
open! HealthAggregate

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let found = (~body=?, ~red=false, ~updated="2026-11-24T00:00:00Z", repo): Github.foundIssue => {
  htmlUrl: `https://github.com/${repo}/issues/1`,
  repositoryUrl: `https://api.github.com/repos/${repo}`,
  updatedAt: updated,
  body: Nullable.fromOption(body),
  labels: (red ? ["ci-health", "ci-health:red"] : ["ci-health"])->Array.map(name => {
    Github.name: name,
  }),
}

test("toRow reads the label and the marker", () => {
  let body = `<!-- ci-health {"state":"green","red_since":null,"p50":61,"p90":90} -->\n\n| | |`
  equals(
    toRow(found(~body, "o/a")),
    {
      repo: "o/a",
      url: "https://github.com/o/a/issues/1",
      state: Green,
      redSince: None,
      p50: Some(61.),
      updated: "2026-11-24T00:00:00Z",
    },
  )
  let body = `<!-- ci-health {"state":"unknown","red_since":"2026-11-20T09:00:00Z","p50":null} -->`
  let red = toRow(found(~red=true, ~body, "o/b"))
  equals(red.state, Red)
  equals(red.redSince, Some("2026-11-20T09:00:00Z"))
  equals(toRow(found(~body="<!-- ci-health {broken -->", "o/c")).state, Unknown)
  equals(toRow(found("o/d")).p50, None)
})

let row = (~state=Health.Green, ~redSince=?, ~p50=100., ~updated="2026-11-24T00:00:00Z", repo) => {
  repo,
  url: `https://x/${repo}`,
  state,
  redSince,
  p50: Some(p50),
  updated,
}

test("render lists red repos first", () =>
  equals(
    render(
      [row("o/b"), row(~state=Red, ~redSince="2026-11-20T09:00:12Z", ~p50=3725., "o/a")],
      ~runUrl="https://run",
      ~now=Date.fromString("2026-11-24T10:07:30Z"),
    ),
    [
      "| Repo | `main` | Red since | `required` p50 |",
      "| --- | --- | --- | --- |",
      "| [o/a](https://x/o/a) | 🔴 red | 2026-11-20T09:00Z | 62m 05s |",
      "| [o/b](https://x/o/b) | 🟢 green | – | 1m 40s |",
      "",
      "Public repos whose `ci-health` job has run. [Updated](https://run) 2026-11-24T10:07Z.",
      "",
    ]->Array.join("\n"),
  )
)

let streak = row(~state=Red, ~redSince="2026-11-20T09:00:00Z", "o/a")

test("pages fires once a day from the first full day red", () => {
  let at = iso => due([streak], Date.fromString(iso))->Array.length
  equals(at("2026-11-21T08:59:00Z"), 0)
  equals(at("2026-11-21T09:00:00Z"), 1)
  equals(at("2026-11-21T09:59:00Z"), 1)
  equals(at("2026-11-21T10:00:00Z"), 0)
  equals(at("2026-11-22T09:30:00Z"), 1)
  equals(due([row("o/b"), row(~state=Red, "o/c")], Date.fromString("2026-11-22T09:30:00Z")), [])
})

test("a page posts to the topic, or only warns without one", () => {
  let now = Date.fromString("2026-11-22T09:07:00Z")
  equals(
    page(streak, ~now, ~ntfyUrl="https://ntfy", ~topic="t"),
    Post({
      url: "https://ntfy/t",
      title: "o/a: main red for 2d",
      click: "https://x/o/a",
      message: "main in o/a has been red since 2026-11-20T09:00Z.",
    }),
  )
  equals(
    page(streak, ~now, ~ntfyUrl="https://ntfy", ~topic=""),
    Warn("o/a has been red for 2d, but there is no ntfy topic to page"),
  )
})

test("digest lists slow, unknown and stale repos", () => {
  let now = Date.fromString("2026-11-24T00:00:00Z")
  equals(digest([row("o/a")], now), None)
  equals(
    digest(
      [row(~updated="2026-11-21T00:00:00Z", "o/c"), row(~state=Unknown, ~p50=400., "o/b")],
      now,
    ),
    Some(
      [
        "Weekly digest",
        "",
        "- [o/b](https://x/o/b): `required` p50 6m 40s; no `required` result",
        "- [o/c](https://x/o/c): not updated since 2026-11-21T00:00Z",
        "",
      ]->Array.join("\n"),
    ),
  )
})
