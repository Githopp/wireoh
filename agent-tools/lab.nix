# lab: an interactive NixOS VM in which a jailed agent may be root, run
# services and pull tools with nix, without access to the host. It is the
# same small system for every project (vm.nix), built with microvm.nix and
# run by QEMU with KVM. `lab up` starts it for the current folder: the VM
# shares only that folder (as /work) and keeps its disk, SSH key and log in
# the .lab/ of that folder. The script is lab.sh.
#
# default.nix puts the command on the PATH of every jail. In the system
# flake, modules/nixos-jailed-agents.nix also puts it on the system PATH. A
# project of new-devshell has it in its devshell. The jails bind /dev/kvm
# and /dev/vhost-vsock for it (jailed-agents.nix).
{
  pkgs,
  inputs,
  nixpkgs-unfree,
  # Settings for the Nix in the VM, for example the cache of the host
  # (host-cache.nix).
  nixSettings ? { },
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  # The unfree registry module gives the VM the same `nixpkgs` as the
  # hosts and the jails: the pinned input with unfree packages allowed.
  labSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      inputs.microvm.nixosModules.microvm
      (import ./nixpkgs-unfree-module.nix {
        inherit (inputs) nixpkgs;
        inherit nixpkgs-unfree;
      })
      ./vm.nix
      { nix.settings = nixSettings; }
    ];
  };

  lab-vm = labSystem.config.microvm.declaredRunner;
in
{
  inherit lab-vm;

  lab = pkgs.writeShellApplication {
    name = "lab";
    runtimeInputs = with pkgs; [
      coreutils
      git
      gnugrep
      openssh
      socat
      util-linux # flock, setsid
    ];
    text = ''
      runner=${lab-vm}
    ''
    + builtins.readFile ./lab.sh;
  };
}
