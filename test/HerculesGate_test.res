open Test
open HerculesGate

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let context = "ci/hercules/onPush/default"
let login = "hercules-ci[bot]"
let hercules: Github.creator = {login, kind: "Bot"}
let spoofer: Github.creator = {login: "github-actions[bot]", kind: "Bot"}

let status = (~context=context, ~url=?, id, state, creator): Github.status => {
  id: Int.toFloat(id),
  context,
  state,
  createdAt: `2026-01-01T00:00:0${id->Int.toString}Z`,
  targetUrl: Nullable.fromOption(url),
  creator: Value(creator),
}

let ids = statuses => statuses->Array.map((s: Github.status) => s.id)

let gate = (~remaining=60000., statuses) =>
  evaluate(statuses, ~context, ~login, ~remaining, ~interval=1000.)

test("waits while no status has been posted", () => equals(gate([]).verdict, Wait))

test("waits while Hercules's latest status is pending", () =>
  equals(gate([status(2, "pending", hercules), status(1, "success", hercules)]).verdict, Wait)
)

test("passes on Hercules's latest status being success", () =>
  equals(gate([status(1, "pending", hercules), status(2, "success", hercules)]).verdict, Pass)
)

test("fails on failure or error from Hercules", () =>
  ["failure", "error"]->Array.forEach(state =>
    equals(gate([status(1, state, hercules)]).verdict, Fail)
  )
)

test("ignores a success from another app on the same context", () => {
  let r = gate([status(1, "pending", hercules), status(2, "success", spoofer)])
  equals(r.verdict, Wait)
  equals(ids(r.ignored), [2.])
})

test("ignores a user posting under the bot's login shape", () => {
  let r = gate([status(1, "success", {login, kind: "User"})])
  equals(r.verdict, Wait)
  equals(ids(r.ignored), [1.])
})

test("a spoofed success does not mask Hercules's failure", () =>
  equals(gate([status(1, "failure", hercules), status(2, "success", spoofer)]).verdict, Fail)
)

test("ignores other contexts", () => {
  let r = gate([status(1, "success", hercules, ~context="ci/hercules/evaluation")])
  equals(r.verdict, Wait)
  equals(r.ignored, [])
})

test("times out once another poll would pass the deadline", () => {
  let r = gate(~remaining=500., [status(1, "success", spoofer)])
  equals(r.verdict, Timeout)
  equals(ids(r.ignored), [1.])
})

test("a final status wins over the deadline", () =>
  equals(gate(~remaining=0., [status(1, "success", hercules)]).verdict, Pass)
)

test("appLogin returns the bot login when the slug's id matches", () =>
  equals(appLogin({id: 24794, slug: "hercules-ci"}, ~id=24794.), Ok(login))
)

test("appLogin refuses a slug owned by another app", () =>
  equals(
    appLogin({id: 1, slug: "hercules-ci"}, ~id=24794.),
    Error("app hercules-ci has id 1, expected 24794"),
  )
)

test("appLogin refuses a fractional id", () =>
  equals(appLogin({id: 24794, slug: "hercules-ci"}, ~id=24794.5)->Result.isError, true)
)

let report = statuses => outcome(gate(statuses), ~context, ~login, ~minutes="1")

test("outcome links the passing status", () =>
  equals(
    report([status(1, "success", hercules, ~url="https://h/1")]),
    Passed(`${context} passed (https://h/1)`),
  )
)

test("outcome names a red status's state", () =>
  equals(report([status(1, "failure", hercules)]), Failed(`${context} is failure`))
)

test("outcome names the wait on a timeout", () =>
  equals(
    outcome(gate(~remaining=0., []), ~context, ~login, ~minutes="1"),
    Failed(`no final ${context} from ${login} within 1 minutes`),
  )
)

test("ignoring names the status's creator", () =>
  equals(
    ignoring(status(1, "success", spoofer), ~context),
    `ignoring success on ${context} from github-actions[bot] (Bot)`,
  )
)
