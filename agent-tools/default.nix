# agent-tools: the jailed coding agents (jailed-*), jjin and lab, as one
# Nix function. The system flake and the projects of new-devshell use the
# same code:
#
# - The master copy is devshell-templates/agent-tools/ in the system flake
#   repository (nixos_system_flake). modules/agent-tools.nix there calls it
#   with the inputs of the system flake.
# - new-devshell copies this folder into each new project. The flake.nix of
#   the project calls it with the inputs of the project. The copy has no
#   link back: a later change of the master copy reaches only new projects.
#
# Use:
#
#   agentTools = import ./agent-tools { inherit pkgs inputs; };
#
# `inputs` must have nixpkgs, jail-nix, llm-agents, pi and microvm;
# nixpkgs-unstable is optional. The result has the packages jjin, lab,
# lab-vm, jailed-bash, jailed-fish, jailed-claude, jailed-pi, jailed-vibe,
# mistral-vibe and nixpkgs-unfree.
{
  pkgs,
  inputs,
  # More commands for the PATH of every jail, for example the commands of a
  # repository. The jail keeps its limits for them: a command that needs
  # sudo, or a path that the jail does not bind, fails inside the jail.
  extraCommands ? [ ],
  # Settings for the Nix in the lab VM. A NixOS module gives the VM the cache
  # of its host here, with host-cache.nix. Without them the VM gets everything
  # from cache.nixos.org.
  labNixSettings ? { },
}:
let
  nixpkgs-unfree = import ./nixpkgs-unfree.nix {
    inherit pkgs;
    inherit (inputs) nixpkgs;
  };

  labPkgs = import ./lab.nix {
    inherit pkgs inputs nixpkgs-unfree;
    nixSettings = labNixSettings;
  };

  jails = import ./jailed-agents.nix {
    inherit pkgs inputs nixpkgs-unfree;
    # lab works in the jails too: they bind /dev/kvm and /dev/vhost-vsock.
    commands = extraCommands ++ [ labPkgs.lab ];
  };
in
{
  inherit nixpkgs-unfree;
  inherit (labPkgs) lab lab-vm;
  inherit (jails)
    jailed-bash
    jailed-claude
    jailed-fish
    jailed-pi
    jailed-vibe
    mistral-vibe
    ;

  jjin = import ./jjin.nix {
    inherit pkgs;
    inherit (jails) workspaceJails;
  };
}
