open Test

let gate: Cli.subcommand = {name: "gate", summary: "Wait for Hercules", run: async _ => ()}
let subcommands = [gate]

let parsesTo = (argv, expected) =>
  assertion(~operator="parsesTo", (a, b) => a == b, Cli.parse(subcommands, argv), expected)

test("no arguments is missing a subcommand", () => parsesTo([], Missing))

test("help flags ask for help", () => {
  parsesTo(["-h"], Help)
  parsesTo(["--help"], Help)
  parsesTo(["help"], Help)
})

test("a known subcommand runs with the remaining arguments", () =>
  parsesTo(["gate", "--sha", "abc"], Run(gate, ["--sha", "abc"]))
)

test("the longest matching name wins, whatever the order", () => {
  let health: Cli.subcommand = {name: "health", summary: "", run: async _ => ()}
  let aggregate: Cli.subcommand = {...health, name: "health aggregate"}
  let parse = argv => Cli.parse([health, aggregate], argv)
  assertion(
    ~operator="parsesTo",
    (a, b) => a == b,
    parse(["health", "aggregate"]),
    Run(aggregate, []),
  )
  assertion(~operator="parsesTo", (a, b) => a == b, parse(["health", "x"]), Run(health, ["x"]))
})

test("an unknown subcommand is reported by name", () => parsesTo(["nope"], Unknown("nope")))

test("usage lists every subcommand", () =>
  assertion(
    ~operator="includes",
    (usage, line) => usage->String.includes(line),
    Cli.usage(subcommands),
    "  gate  Wait for Hercules",
  )
)

test("parseRepo splits owner/repo", () =>
  assertion(
    ~operator="equals",
    (a, b) => a == b,
    Cli.parseRepo("o/r"),
    {Github.owner: "o", repo: "r"},
  )
)

test("parseRepo refuses anything else", () =>
  ["o", "o/r/x", "/r", "o/"]->Array.forEach(full => throws(() => Cli.parseRepo(full)->ignore))
)
