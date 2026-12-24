{
  description = "Reusable GitHub Actions workflows for Nix repositories";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
    systems.url = "github:UnstoppableMango/nix-systems";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    mangonix = {
      url = "github:UnstoppableMango/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import inputs.systems;

      imports = with inputs; [
        mangonix.flakeModules.ci
        systems.flakeModule or { }
        treefmt-nix.flakeModule
      ];

      perSystem =
        {
          pkgs,
          lib,
          self',
          ...
        }:
        {
          packages.unmango-ci = pkgs.callPackage ./nix/cli { };
          packages.default = self'.packages.unmango-ci;

          # Actions run the committed bundle.
          checks.bundle = pkgs.runCommand "unmango-ci-bundle" { } ''
            diff -r ${self'.packages.unmango-ci}/lib/unmango-ci ${./dist}
            ${lib.getExe self'.packages.unmango-ci} --help
            status=0
            ${lib.getExe self'.packages.unmango-ci} no-such-subcommand || status=$?
            [ "$status" -eq 2 ]
            touch $out
          '';

          checks.jobs = pkgs.callPackage ./test/jobs.nix { };

          ci.fixup.steps = [ "install -m644 ${self'.packages.unmango-ci}/lib/unmango-ci/* dist" ];

          devShells.default = pkgs.mkShellNoCC {
            packages = with pkgs; [
              nixfmt
              nodejs_24
            ];
          };

          treefmt.programs = {
            nixfmt.enable = true;
          };
        };
    };
}
