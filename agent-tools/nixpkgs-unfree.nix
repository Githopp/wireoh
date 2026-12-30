# A small flake that is the `nixpkgs` input of this flake with
# `config.allowUnfree = true`. The flake registry name `nixpkgs` points to it
# on the hosts and in the lab VM (nixpkgs-unfree-module.nix) and in the jails
# (jailed-agents.nix), so `nix shell nixpkgs#<tool>` also gives unfree
# tools, with no `--impure` and no NIXPKGS_ALLOW_UNFREE.
#
# Why a generated flake: flake commands evaluate in pure mode and ignore
# every nixpkgs config outside the flake, so only a flake that calls nixpkgs
# with allowUnfree can do this. Its flake.lock locks its only input to the
# revision and the hash of this flake's `nixpkgs` input, so the registry
# entry keeps the pin of flake.lock (a GitHub wrapper such as numtide's
# nixpkgs-unfree would bring its own nixpkgs revision through the registry).
#
# Why the revision and not the store path: Nix 2.35 does not remember the
# hash of an input of the type `path`. It read all 56,000 files of nixpkgs
# again for each new `nixpkgs#<tool>`. That took 0.6 s on a host, but 24 s in
# the lab VM, which reads the store of the host through 9p. With the revision
# the VM needs about 1 s. Nix finds the source by its hash in the store, so it
# asks GitHub for nothing.
#
# The wrapper re-exports every output of nixpkgs (lib, nixosModules, ...) and
# replaces only legacyPackages. Free packages keep their store paths, so
# cache.nixos.org still serves them.
{ pkgs, nixpkgs }:
let
  nixpkgsPath = "${nixpkgs}";

  # The input, the same in flake.nix and in flake.lock. A nixpkgs without a
  # revision, for example from a local folder, has only its store path.
  source =
    if nixpkgs ? rev then
      {
        type = "github";
        owner = "NixOS";
        repo = "nixpkgs";
        inherit (nixpkgs) rev;
      }
    else
      {
        type = "path";
        path = nixpkgsPath;
      };

  flakeNix = pkgs.writeText "flake.nix" ''
    {
      description = "nixpkgs with config.allowUnfree = true (agent-tools/nixpkgs-unfree.nix)";

      inputs.nixpkgs = ${pkgs.lib.generators.toPretty { indent = "  "; } source};

      outputs =
        { nixpkgs, ... }:
        nixpkgs.outputs
        // {
          legacyPackages = builtins.mapAttrs (
            system: _:
            import nixpkgs {
              inherit system;
              config.allowUnfree = true;
            }
          ) nixpkgs.legacyPackages;
        };
    }
  '';

  # The lock of the input above. With a complete lock Nix never writes
  # one, which it could not do in the read-only store anyway.
  flakeLock = pkgs.writeText "flake.lock" (
    builtins.toJSON {
      version = 7;
      root = "root";
      nodes = {
        root.inputs.nixpkgs = "nixpkgs";
        nixpkgs = {
          locked = source // {
            inherit (nixpkgs) lastModified narHash;
          };
          original = source;
        };
      };
    }
  );
in
# The link `source` keeps nixpkgs in the store as long as this flake is there.
# Without it, Nix could have to get nixpkgs from GitHub after a garbage
# collection.
pkgs.runCommand "nixpkgs-unfree" { } ''
  mkdir -p "$out"
  cp ${flakeNix} "$out/flake.nix"
  cp ${flakeLock} "$out/flake.lock"
  ln -s ${nixpkgsPath} "$out/source"
''
