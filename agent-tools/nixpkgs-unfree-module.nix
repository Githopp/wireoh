# A NixOS module: the flake registry name `nixpkgs` points to the wrapper
# flake of nixpkgs-unfree.nix, the pinned `nixpkgs` input with allowUnfree.
# So `nix shell nixpkgs#<tool>`, `nix run nixpkgs#<tool>` and
# `nix search nixpkgs <name>` also reach unfree packages. The hosts of the
# system flake use it (modules/nixos-nixpkgs-unfree.nix), and so does the lab
# VM (lab.nix). The jails use the same wrapper flake (jailed-agents.nix).
# The AGENTS.md of new projects (new-devshell) tells agents to get their
# tools this way instead of adding them to the devshell.
{ nixpkgs, nixpkgs-unfree }:
{ config, lib, ... }:
{
  # Replaces the mkDefault entry of nixpkgs.flake.setFlakeRegistry, which
  # points to the plain `nixpkgs` input.
  nix.registry.nixpkgs.to = {
    type = "path";
    path = "${nixpkgs-unfree}";
  };

  # The NixOS default is "nixpkgs=flake:nixpkgs", which goes through the
  # registry. The wrapper flake has no default.nix, so `<nixpkgs>`
  # (nix-shell -p, nix repl '<nixpkgs>') must point to nixpkgs itself.
  nix.nixPath = [
    "nixpkgs=${nixpkgs}"
  ]
  ++ lib.optional config.nix.channel.enable "/nix/var/nix/profiles/per-user/root/channels";

  # `<nixpkgs>` evaluates impurely and reads this variable, so nix-shell
  # -p allows unfree packages too. Pure flake evaluation ignores it.
  environment.variables.NIXPKGS_ALLOW_UNFREE = "1";
}
