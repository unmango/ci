let commands = (~packages, ~checks, ~token, ~cache) => {
  let build = installables => ["build", "--keep-going", "--no-link", ...installables]
  let packageBuild = switch (packages, token->Option.getOr("") != "") {
  | ([], _) => []
  | (_, true) => [("cachix", ["watch-exec", cache, "--", "nix", ...build(packages)])]
  | (_, false) => [("nix", build(packages))]
  }
  checks == [] ? packageBuild : [...packageBuild, ("nix", build(checks))]
}

let buildAll = async (exec, commands) => {
  let failed = ref(0)
  for i in 0 to commands->Array.length - 1 {
    let (cmd, args) = commands->Array.getUnsafe(i)
    if (await exec(cmd, args)) != 0 {
      failed := failed.contents + 1
    }
  }
  let total = commands->Array.length->Int.toString
  failed.contents == 0 ? None : Some(`${failed.contents->Int.toString} of ${total} builds failed`)
}

external toStrings: JSON.t => array<string> = "%identity"

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let list = name => input(name)->JSON.parseOrThrow->toStrings
  let builds = commands(
    ~packages=list("packages"),
    ~checks=list("checks"),
    ~token=Github.env->Dict.get("CACHIX_AUTH_TOKEN"),
    ~cache=input("cache"),
  )
  let exec = (cmd, args) => Github.Exec.run(cmd, args, {ignoreReturnCode: true})
  (await buildAll(exec, builds))->Option.forEach(Github.Core.setFailed)
}

let subcommand: Cli.subcommand = {
  name: "nix-build",
  summary: "Build packages and checks, pushing the packages to Cachix when CACHIX_AUTH_TOKEN is set",
  run,
}
