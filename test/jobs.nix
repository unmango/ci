{ runCommand, lib }:
let
  jobs = import ../.github/actions/drv-diff/jobs.nix;
  names = lib.mapAttrs (_: lib.mapAttrs (_: lib.attrNames));
  select = outputs: args: names (jobs ({ inherit outputs; } // args));
  pushed =
    outputs: types: args:
    import ../.github/actions/cachix-push/outputs.nix ({ inherit outputs types; } // args);

  each = {
    a = 1;
    b = 2;
    c = 3;
  };
  plain = {
    packages = {
      x86_64-linux = each;
      riscv64-linux = each;
      aarch64-darwin = {
        a = 1;
        c = 3;
        d = 4;
      };
    };
    checks.x86_64-linux.fmt = 1;
    devShells.x86_64-linux = {
      default.inputDerivation = "default-inputs";
      heavy.inputDerivation = "heavy-inputs";
    };
  };
  # What flakeModules.ci makes of exclude.packages = [ "c" ], exclude.devShells = [ "heavy" ]
  # and nightly.packages = [ "b" ].
  withLists = plain // {
    herculesCI = {
      ciSystems = [ "x86_64-linux" ];
      onPush.default.outputs = {
        packages.x86_64-linux.a = 1;
        checks.x86_64-linux.fmt = 1;
      };
      onSchedule.nightly.outputs = {
        packages.x86_64-linux.b = 2;
        checks.x86_64-linux = { };
        devShells.x86_64-linux.default = { };
      };
    };
  };
  systems = "x86_64-linux aarch64-darwin";

  results = lib.runTests {
    testPlainTakesEverythingOnTheWantedSystems = {
      expr = select plain { inherit systems; };
      expected = {
        checks.x86_64-linux = [ "fmt" ];
        packages = {
          x86_64-linux = [
            "a"
            "b"
            "c"
          ];
          aarch64-darwin = [
            "a"
            "c"
            "d"
          ];
        };
      };
    };
    testCiSystemsAloneIsNoList = {
      expr =
        (select (plain // { herculesCI.ciSystems = [ "x86_64-linux" ]; }) { inherit systems; })
        .packages.x86_64-linux;
      expected = [
        "a"
        "b"
        "c"
      ];
    };
    testDiffDropsExcludedAndNightly = {
      expr = select withLists { inherit systems; };
      expected = {
        checks.x86_64-linux = [ "fmt" ];
        packages = {
          x86_64-linux = [ "a" ];
          # d isn't on the reference system, so no list names it.
          aarch64-darwin = [
            "a"
            "d"
          ];
        };
      };
    };
    testFullAddsNightly = {
      expr =
        (select withLists {
          inherit systems;
          full = true;
        }).packages;
      expected = {
        x86_64-linux = [
          "a"
          "b"
        ];
        aarch64-darwin = [
          "a"
          "d"
        ];
      };
    };
    testPushTakesOnPushPackagesAndShellInputs = {
      expr = pushed withLists "packages devShells" { };
      # b is on the nightly list.
      expected = [
        1
        "default-inputs"
      ];
    };
    testPushTakesShellInputsAlone = {
      expr = pushed withLists "devShells" { };
      expected = [ "default-inputs" ];
    };
    testPushTakesAnotherSystemsPackages = {
      expr = pushed withLists "packages" { systems = "riscv64-linux"; };
      # The reference system's lists drop b and c.
      expected = [ 1 ];
    };
    testPushWithoutListsTakesEveryShell = {
      expr = pushed plain "devShells" { };
      expected = [
        "default-inputs"
        "heavy-inputs"
      ];
    };
  };
in
if results == [ ] then
  runCommand "jobs-nix-tests" { } "touch $out"
else
  throw "jobs.nix tests failed: ${builtins.toJSON results}"
