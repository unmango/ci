{ ... }@args:
let
  inherit (builtins) attrValues concatMap;
  jobs =
    full:
    import ../drv-diff/jobs.nix (
      {
        systems = "x86_64-linux";
        inherit full;
      }
      // args
    );
  all = bySystem: concatMap attrValues (attrValues bySystem);
  # devShells are only on the nightly list.
  shells = (jobs true).devShells or { };
in
# A shell doesn't reference its inputs; its inputDerivation's closure does.
all ((jobs false).packages or { }) ++ map (shell: shell.inputDerivation) (all shells)
