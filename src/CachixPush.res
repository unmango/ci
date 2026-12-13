let buildArgs = (~actionPath, ~head, ~system, ~types) => [
  "build",
  "--impure",
  "--keep-going",
  "--no-link",
  "--print-out-paths",
  "--file",
  `${actionPath}/outputs.nix`,
  "--argstr",
  "flake",
  `git+file://${head}`,
  "--argstr",
  "systems",
  system,
  "--argstr",
  "types",
  types,
]

type exec = {
  output: (string, array<string>) => promise<Github.Exec.output>,
  run: (string, array<string>) => promise<int>,
}

let buildAndPush = async (exec, ~args, ~token, ~cache) => {
  let built = await exec.output("nix", args)
  let paths = built.stdout->String.split("\n")->Array.filter(p => p->String.trim != "")
  switch (built.exitCode, token->Option.getOr("")) {
  | (0, "") => None
  // Given no paths, cachix push reads them from stdin.
  | (0, _) if paths == [] => None
  | (0, _) =>
    let code = await exec.run("cachix", ["push", cache, ...paths])
    code == 0 ? None : Some("cachix push failed")
  | _ => Some("nix build failed, so nothing was pushed")
  }
}

let run = async _args => {
  let input = name => Github.Core.input(name, {required: false})
  let args = buildArgs(
    ~actionPath=input("action-path"),
    ~head=input("head"),
    ~system=input("system"),
    ~types=input("types"),
  )
  let exec = {
    output: (cmd, args) => Github.Exec.output(cmd, args, {ignoreReturnCode: true}),
    run: (cmd, args) => Github.Exec.run(cmd, args, {ignoreReturnCode: true}),
  }
  let token = Github.env->Dict.get("CACHIX_AUTH_TOKEN")
  let failure = await buildAndPush(exec, ~args, ~token, ~cache=input("cache"))
  failure->Option.forEach(Github.Core.setFailed)
}

let subcommand: Cli.subcommand = {
  name: "cachix-push",
  summary: "Build the packages and devShell inputs, pushing their closures to Cachix when CACHIX_AUTH_TOKEN is set",
  run,
}
