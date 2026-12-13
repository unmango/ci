open Test
open CachixPush

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let testPromise = (name, body) =>
  testAsync(name, done => body()->Promise.thenResolve(() => done())->ignore)

test("buildArgs leaves packages out on request", () => {
  let types = packages => buildArgs(~actionPath="a", ~head="h", ~packages)->Array.at(-1)
  equals(types(true), Some("packages devShells"))
  equals(types(false), Some("devShells"))
})

let fake = (~built, ~pushed) => {
  let ran = []
  let exec = {
    output: async (cmd, args) => {
      ran->Array.push((cmd, args))
      {Github.Exec.exitCode: built, stdout: "/nix/store/a\n/nix/store/b-inputs\n", stderr: ""}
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
