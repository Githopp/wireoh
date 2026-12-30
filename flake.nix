{
  description = "WireGuard mesh of the NixOS machines, with iroh as an exchangeable road";

  inputs = {
    # Unstable so scaffolded dev environments are never outdated.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # The inputs of jjin and lab (agent-tools/): the jails (jail-nix),
    # the coding agents (llm-agents: Claude Code and Vibe; pi) and the lab
    # VM (microvm). llm-agents and pi keep their own nixpkgs, so the binary
    # cache of llm-agents serves its builds; the lab VM uses the nixpkgs of
    # this project.
    jail-nix.url = "sourcehut:~alexdavid/jail.nix";
    llm-agents.url = "github:numtide/llm-agents.nix";
    pi.url = "github:earendil-works/pi/main";
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (nixpkgs) lib;

      # ----------------------------------------------------------------------
      # The project: change this part.
      # ----------------------------------------------------------------------

      # The tools that the project always needs, for example its compiler.
      # Agents get other tools with `nix shell nixpkgs#<tool>` (AGENTS.md).
      packages = [
        # pkgs.go
        # pkgs.python3
      ];

      # Shell lines of the project, for example environment variables. They
      # run at every start of the shell, also in `nix develop -c <command>`:
      # write nothing to stdout here.
      projectHook = "";

      # The banner shows these commands under the project name.
      commands = [
        {
          cmd = "nix flake check";
          help = "run the VM tests";
        }
      ];

      # The banner shows the name and the version of these packages.
      versions = [ ];

      # ----------------------------------------------------------------------
      # jjin and lab: the same in every stack of devshell-templates.
      # ----------------------------------------------------------------------

      # agent-tools/ is a copy of the agent tools of the system flake, made
      # by new-devshell. It builds jjin (agents in their own jj
      # workspace) and lab (a NixOS VM for agents) from the inputs of this
      # project, so `nix flake update` updates them. The devshell puts both
      # before the commands of the system on the PATH. A later change of the
      # master copy does not reach this project: copy the folder again.
      agentTools = import ./agent-tools { inherit pkgs inputs; };

      # ----------------------------------------------------------------------
      # The banner: the same in every stack of devshell-templates. Change it
      # there in all stacks together, not in one project.
      # ----------------------------------------------------------------------

      # The banner tells you on entry what the project is, what it can do,
      # and what needs attention. It prints only when direnv loads the shell
      # in a terminal: once when you enter the folder, and again when direnv
      # reloads after a change of flake.nix or flake.lock. `nix develop -c`
      # and the shells of agents get no banner, so their output stays clean.
      # It writes to stderr. Each status line is best effort: a check that
      # fails prints nothing. jj, git and flock come from PATH; without them
      # their lines do not show.
      inherit (import ./flake.nix) description;
      width = lib.foldl' lib.max 0 (map (c: lib.stringLength c.cmd) commands);
      banner = pkgs.writeShellScript "devshell-banner" ''
        line() { printf '  %s\n' "$*"; }
        # plural <n> <word>: "1 change", "2 changes".
        plural() { if [ "$1" -eq 1 ]; then printf '%s %s' "$1" "$2"; else printf '%s %ss' "$1" "$2"; fi; }

        # The name is the folder of .envrc, where direnv runs: `self.outPath`
        # is the store copy of the flake ("<hash>-source"), not the project.
        ${pkgs.figlet}/bin/figlet -f slant "$(basename "$PWD")"
        line ${lib.escapeShellArg description}
        ${lib.optionalString (versions != [ ]) ''
          line ${
            lib.escapeShellArg (
              lib.concatMapStringsSep " · " (p: "${lib.getName p} ${lib.getVersion p}") versions
            )
          }
        ''}
        ${lib.optionalString (commands != [ ]) ''
          echo
          ${lib.concatMapStrings (c: ''
            printf '  %-${toString width}s  %s\n' ${lib.escapeShellArg c.cmd} ${lib.escapeShellArg c.help}
          '') commands}
        ''}
        echo

        if [ -d .jj ] && command -v jj >/dev/null; then
          # Read only: --ignore-working-copy takes no snapshot, so the banner
          # writes no jj operation.
          j() { jj --ignore-working-copy --no-pager --color never "$@" 2>/dev/null; }
          count() { j log --no-graph -r "$1" -T '"x\n"' | wc -l; }

          at=$(j log --no-graph -r @ -T 'change_id.shortest(8) ++ " " ++ if(description, description.first_line(), "(no description)")')
          ago=$(j log --no-graph -r 'latest(::@ ~ empty())' -T 'committer.timestamp().ago()')
          # git sees the files of the folder now; jj without a snapshot would
          # show the state of its last command.
          files=""
          if command -v git >/dev/null; then
            n=$(git --no-optional-locks status --porcelain 2>/dev/null | wc -l)
            [ "$n" -gt 0 ] && files=" · $(plural "$n" file) changed"
          fi
          [ -n "$at" ] && line "@ $at$files''${ago:+ · last change $ago}"

          # The remote state is the one of the last fetch or push: no network.
          if [ -n "$(j git remote list)" ]; then
            n=$(count '(remote_bookmarks()..@) ~ empty()')
            [ "$n" -gt 0 ] && line "$(plural "$n" change) not pushed → jjup"
            n=$(count '(@..remote_bookmarks()) ~ empty()')
            [ "$n" -gt 0 ] && line "$(plural "$n" change) on the remote, not here → jjdown"
          fi

          n=$(count 'conflicts() & mutable()')
          [ "$n" -gt 0 ] && line "$(plural "$n" change) with conflicts → jj log -r 'conflicts()'"

          # The agent workspaces of jjin live in .ws/<name>; list them so
          # that finished agent work is not forgotten.
          ws=""
          hint=""
          for dir in .ws/*/; do
            [ -d "$dir" ] || continue
            name=$(basename "$dir")
            # Without the copy of your open work that an agent of jjin stands on.
            n=$(count "(::\"$name\"@ ~ ::@) ~ empty() ~ subject(glob:\"jjin: copy of your open work*\")")
            ws="$ws, $name ($n not landed)"
            [ "$n" -gt 0 ] && hint=" → jjin land <name>"
          done
          [ -n "$ws" ] && line "agent workspaces: ''${ws#, }$hint"
        fi

        locked=${toString nixpkgs.lastModified}
        days=$(( ($(date +%s) - locked) / 86400 ))
        if [ "$days" -ge 30 ]; then
          line "nixpkgs locked $days days ago → nix flake update"
        else
          line "nixpkgs locked $days days ago"
        fi

        # lab keeps the disk of its VM in .lab/; QEMU holds .lab/run.lock
        # while the VM runs.
        if [ -d .lab ]; then
          size=$(du -sh .lab 2>/dev/null | cut -f1)
          state=""
          if [ -e .lab/run.lock ] && command -v flock >/dev/null; then
            if flock -n .lab/run.lock true 2>/dev/null; then state="stopped"; else state="running"; fi
          fi
          line "lab VM ''${state:+$state, }disk .lab/ $size → lab destroy frees it"
        fi
      '';
      bannerHook = ''
        if [ -n "''${DIRENV_IN_ENVRC:-}" ] && [ -t 2 ]; then
          ${banner} >&2 || true
        fi
      '';
    in
    {
      nixosModules.default = ./nix/module.nix;

      checks.${system} = {
        public-keys = import ./nix/tests/public-keys.nix { inherit pkgs lib; };
        direct = pkgs.testers.runNixOSTest ./nix/tests/direct.nix;
        rotate = pkgs.testers.runNixOSTest ./nix/tests/rotate.nix;
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = packages ++ [
          agentTools.jjin
          agentTools.lab
        ];
        shellHook = projectHook + bannerHook;
      };
    };
}
