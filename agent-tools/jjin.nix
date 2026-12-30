# jjin: starts a jailed coding agent in its own jj workspace
# <project>/.ws/<name>, and lands or removes that workspace afterwards. The
# script is jjin.sh; the jails are workspaceJails of jailed-agents.nix.
# In the system flake, modules/nixos-jailed-agents.nix puts the command on
# the system PATH. A project of new-devshell has it in its devshell.
{ pkgs, workspaceJails }:
let
  jails = workspaceJails;
in
pkgs.writeShellApplication {
  name = "jjin";
  runtimeInputs = with pkgs; [
    coreutils
    diffutils # cmp: compares the guarded files
    git
    gnugrep
    gnused
    jujutsu
    util-linux # flock: sees whether the lab VM of a workspace runs
  ];
  text = ''
    jail_claude=${jails.claude}/bin/jjin-claude
    jail_pi=${jails.pi}/bin/jjin-pi
    jail_vibe=${jails.vibe}/bin/jjin-vibe
    jail_shell=${jails.shell}/bin/jjin-shell
  ''
  + builtins.readFile ./jjin.sh;
}
