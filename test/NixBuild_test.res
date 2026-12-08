open Test
open NixBuild

let equals = (a, b) => assertion(~operator="equals", (a, b) => a == b, a, b)

let testPromise = (name, body) =>
  testAsync(name, done => body()->Promise.thenResolve(() => done())->ignore)

let nix = installables => ("nix", ["build", "--keep-going", "--no-link", ...installables])
let (packages, checks) = ([".#packages.s.a"], [".#checks.s.b"])

test("commands builds packages then checks", () =>
  equals(commands(~packages, ~checks, ~token=None, ~cache="c"), [nix(packages), nix(checks)])
)

test("commands pushes only packages", () => {
  let (_, args) = nix(packages)
  equals(
    commands(~packages, ~checks, ~token=Some("t"), ~cache="c"),
    [("cachix", ["watch-exec", "c", "--", "nix", ...args]), nix(checks)],
  )
})

test("commands pushes nothing without a token", () =>
  equals(commands(~packages, ~checks=[], ~token=Some(""), ~cache="c"), [nix(packages)])
)

test("commands skips an empty list", () => {
  equals(commands(~packages=[], ~checks, ~token=Some("t"), ~cache="c"), [nix(checks)])
  equals(commands(~packages=[], ~checks=[], ~token=None, ~cache="c"), [])
})

let fake = codes => {
  let ran = []
  let exec = async (cmd, args) => {
    ran->Array.push((cmd, args))
    codes->Array.shift->Option.getOr(0)
  }
  (ran, exec)
}

testPromise("buildAll builds checks even when packages fail, then fails", async () => {
  let (ran, exec) = fake([1, 0])
  let failure = await buildAll(exec, [nix(packages), nix(checks)])
  equals(ran->Array.length, 2)
  equals(failure, Some("1 of 2 builds failed"))
})

testPromise("buildAll passes when every build does", async () => {
  let (ran, exec) = fake([])
  equals(await buildAll(exec, [nix(packages), nix(checks)]), None)
  equals(ran->Array.length, 2)
})
