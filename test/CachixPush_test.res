open Test
open CachixPush

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let testPromise = (name, body) =>
  testAsync(name, done => body()->Promise.thenResolve(() => done())->ignore)

test("buildArgs passes the system and output types", () => {
  let args = buildArgs(~actionPath="a", ~head="h", ~system="aarch64-linux", ~types="packages")
  equals(
    args->Array.slice(~start=-6),
    ["--argstr", "systems", "aarch64-linux", "--argstr", "types", "packages"],
  )
})

let fake = (~built, ~pushed, ~stdout="/nix/store/a\n/nix/store/b-inputs\n") => {
  let ran = []
  let exec = {
    output: async (cmd, args) => {
      ran->Array.push((cmd, args))
      {Github.Exec.exitCode: built, stdout, stderr: ""}
    },
    run: async (cmd, args) => {
      ran->Array.push((cmd, args))
      pushed
    },
  }
  (ran, exec)
}

testPromise("buildAndPush sends every built path to the cache", async () => {
  let (ran, exec) = fake(~built=0, ~pushed=0)
  equals(await buildAndPush(exec, ~args=["build"], ~token=Some("t"), ~cache="c"), None)
  equals(
    ran,
    [("nix", ["build"]), ("cachix", ["push", "c", "/nix/store/a", "/nix/store/b-inputs"])],
  )
})

testPromise("buildAndPush only builds without a token", async () => {
  let (ran, exec) = fake(~built=0, ~pushed=0)
  equals(await buildAndPush(exec, ~args=["build"], ~token=Some(""), ~cache="c"), None)
  equals(ran, [("nix", ["build"])])
})

testPromise("buildAndPush skips cachix when nothing was built", async () => {
  let (ran, exec) = fake(~built=0, ~pushed=0, ~stdout="")
  equals(await buildAndPush(exec, ~args=["build"], ~token=Some("t"), ~cache="c"), None)
  equals(ran, [("nix", ["build"])])
})

testPromise("buildAndPush sends nothing when a build fails", async () => {
  let (ran, exec) = fake(~built=1, ~pushed=0)
  equals(
    await buildAndPush(exec, ~args=["build"], ~token=Some("t"), ~cache="c"),
    Some("nix build failed, so nothing was pushed"),
  )
  equals(ran->Array.length, 1)
})

testPromise("buildAndPush fails when cachix does", async () => {
  let (_, exec) = fake(~built=0, ~pushed=1)
  equals(
    await buildAndPush(exec, ~args=["build"], ~token=Some("t"), ~cache="c"),
    Some("cachix push failed"),
  )
})
