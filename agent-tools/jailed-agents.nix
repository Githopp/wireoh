# The jailed coding agents: jailed-bash, jailed-fish, jailed-claude,
# jailed-pi and jailed-vibe, and the jails of jjin (workspaceJails).
# default.nix calls this function and gives it the commands for the PATH of
# every jail (lab, and the repository commands of the calling flake).
{
  pkgs,
  inputs,
  nixpkgs-unfree,
  commands,
}:
let
  jail = inputs.jail-nix.lib.init pkgs;
  agentPkgs = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  piPkg = inputs.pi.packages.${pkgs.stdenv.hostPlatform.system}.pi;

  # Mistral Vibe from llm-agents.nix, with the agent-client-protocol
  # release that this Vibe needs. Vibe 3.2.3 pins
  # agent-client-protocol==1.0.0, but llm-agents.nix (rev 74eb504) still
  # builds it against 0.10.1. Its build only imports the lazy
  # vibe.acp.entrypoint, so it passed; at runtime vibe-acp (the ACP
  # server that agent-sh and editors start) crashed with "ImportError:
  # cannot import name 'AcpMcpServer' from 'acp.schema'". The extra
  # import check makes such a mismatch fail the build. When llm-agents.nix
  # moves to the version that Vibe pins, remove this override.
  # The override applies only while llm-agents.nix builds a release older
  # than 1.0.0 (since 16.12.2026 the system pin builds 1.0.0 already). A
  # project of new-devshell locks a newer llm-agents.nix, and the override
  # must not take a newer release back to 1.0.0.
  #
  # The same override also adds the mistralai-vibe-harness wheel, when
  # llm-agents.nix leaves it out. llm-agents.nix (rev 9a7d0a8, Vibe 3.2.4)
  # removes that dependency (pythonRemoveDeps) and says that Vibe never
  # imports it, but the app server of Vibe 3.2.4 imports
  # mistralai.vibe.harness in 38 files. Without the wheel every start
  # failed: vibe-rs printed "App server closed unexpectedly" (`vibe -p`:
  # "initialize failed: app-server closed"), and ~/.vibe/logs/vibe-rs.log
  # showed "No module named 'mistralai.vibe'". vibe-task shows
  # only that error. The import checks below make a missing or
  # mismatched harness fail the build. Vibe 3.2.4 pins
  # mistralai-vibe-harness==0.1.44: when a new Vibe pins another
  # release, change the version and the hashes. When llm-agents.nix
  # ships the harness itself, this part stops by itself.
  # The hosts install this package too (mistral-vibe below),
  # so `vibe`, `vibe-acp` and jailed-vibe run the same build.
  vibePkg = agentPkgs.mistral-vibe.overridePythonAttrs (
    old:
    let
      inherit (pkgs) lib;
      hasDep = name: lib.any (dep: (dep.pname or "") == name) old.dependencies;

      acpTooOld = lib.any (
        dep: (dep.pname or "") == "agent-client-protocol" && lib.versionOlder dep.version "1.0.0"
      ) old.dependencies;
      acpDeps =
        if acpTooOld then
          map (
            dep:
            if (dep.pname or "") == "agent-client-protocol" then
              dep.overridePythonAttrs (_: rec {
                version = "1.0.0";
                src = pkgs.fetchPypi {
                  pname = "agent_client_protocol";
                  inherit version;
                  hash = "sha256-JJFNmZaq7rCJMRkTgtDKECi4N0PieXzAXe05s7t1RCU=";
                };
              })
            else
              dep
          ) old.dependencies
        else
          old.dependencies;

      harnessMissing = !hasDep "mistralai-vibe-harness";
      # The Python package set that llm-agents.nix builds Vibe with (its
      # own mistralai and mcp releases). buildPythonApplication has no
      # pythonModule, so take it from a dependency.
      vibePython =
        (lib.findFirst (dep: (dep.pname or "") == "mistralai") null old.dependencies).pythonModule;
      # Binary wheel (Apache-2.0) with a native module that needs
      # libgcc_s; autoPatchelfHook adds the library path.
      harnessWheels = {
        x86_64-linux = {
          platform = "manylinux_2_28_x86_64";
          hash = "sha256-jCRwcX2yXvoWxyTtUZyzcv3eNGuEJWQ2g+WqOCSLeAE=";
        };
        aarch64-linux = {
          platform = "manylinux_2_28_aarch64";
          hash = "sha256-ZZd9cHcaROMqE80hKWdPG/cGUeAgDaV1JdSXfGearJs=";
        };
      };
      harness = vibePython.pkgs.buildPythonPackage rec {
        pname = "mistralai-vibe-harness";
        version = "0.1.44";
        format = "wheel";
        src = pkgs.fetchPypi {
          pname = "mistralai_vibe_harness";
          inherit version format;
          dist = "cp312";
          python = "cp312";
          abi = "abi3";
          inherit (harnessWheels.${pkgs.stdenv.hostPlatform.system}) platform hash;
        };
        nativeBuildInputs = [ pkgs.autoPatchelfHook ];
        buildInputs = [ pkgs.stdenv.cc.cc.lib ];
        dependencies = with vibePython.pkgs; [
          httpx
          jsonpatch
          mcp
          mistralai
          pydantic
          pyyaml
          structlog
          tenacity
        ];
        pythonImportsCheck = [
          "mistralai.vibe.harness._project_instructions"
          "mistralai.vibe.harness.core._native"
        ];
      };
    in
    {
      dependencies = acpDeps ++ lib.optional harnessMissing harness;
      pythonImportsCheck =
        old.pythonImportsCheck
        ++ lib.optional acpTooOld "vibe.acp.agent"
        # The modules that crashed the app server at its start.
        ++ lib.optionals harnessMissing [
          "vibe.app_server._agents_md_hooks"
          "vibe.app_server._unified_harness_backend_adapter"
          "vibe.app_server._target_session_transport"
        ];
    }
  );

  jailedNix = pkgs.writeShellApplication {
    name = "nix";
    runtimeInputs = [ pkgs.nix ];
    text = ''
      exec ${pkgs.lib.getExe pkgs.nix} --extra-experimental-features ${pkgs.lib.escapeShellArg "nix-command flakes"} "$@"
    '';
  };

  # The legacy nix-shell, for shell.nix files, `nix-shell -p` and
  # `#! nix-shell` script lines; `<nixpkgs>` comes from NIX_PATH
  # (baseSystemNixEnv). No runtimeInputs: they would put the unwrapped
  # `nix` before the wrapper above on the PATH of the shell it opens.
  # No --extra-experimental-features either: nix-shell runs a script
  # only when the script is its first argument, and NIX_CONFIG of
  # every jail already enables the features.
  jailedNixShell = pkgs.writeShellApplication {
    name = "nix-shell";
    text = ''
      exec ${pkgs.nix}/bin/nix-shell "$@"
    '';
  };

  commonPkgs = with pkgs; [
    bashInteractive
    curl
    wget
    jq
    git
    which
    ripgrep
    gnugrep
    gawkInteractive
    ps
    findutils
    gzip
    unzip
    gnutar
    diffutils
    nettools # provides hostname, so agents can resolve which host they work on
  ];

  commonAgentSupportPkgs = with pkgs; [
    python3
    git
    jujutsu # jj: agents describe their changes in the jj projects of new-devshell and jjin
    nix-prefetch-github
    nix-prefetch-scripts # provides nix-prefetch-url
    gnused
    diffutils
    findutils
    coreutils
    file
    tree
    less
    procps
    lsof
    strace
    shellcheck
    shfmt
    nil
    nixfmt # nixfmt-rfc-style is an alias in current nixpkgs
    statix
    deadnix
    markdownlint-cli2 # Markdown linter for AGENTS.md and README.md; rules in .markdownlint-cli2.jsonc
    yq-go
    rsync
    openssl
    cacert
    pciutils
    nodejs
  ];

  # The commands of default.nix (lab, and the repository commands of the
  # flake that calls agent-tools) join the generic tools in every jail and
  # every jailed shell.
  repoCommands = commands;

  commonAgentPkgs = [
    jailedNix
    jailedNixShell
  ]
  ++ commonAgentSupportPkgs
  ++ repoCommands;

  autonomousAgent =
    {
      name,
      pkg,
      args,
    }:
    pkgs.writeShellApplication {
      inherit name;
      text = ''
        exec ${pkgs.lib.getExe pkg} ${pkgs.lib.escapeShellArgs args} "$@"
      '';
    };

  # Auto-approve: bypass every Claude Code permission prompt, like `--approve`
  # for pi and `auto-approve` for vibe. The jail is the safety boundary; it
  # limits which files and programs the agent reaches.
  claudeAutonomous = autonomousAgent {
    name = "claude";
    pkg = agentPkgs.claude-code;
    args = [ "--dangerously-skip-permissions" ];
  };

  piAutonomous = autonomousAgent {
    name = "pi";
    pkg = piPkg;
    args = [ "--approve" ];
  };

  vibeAutonomous = autonomousAgent {
    name = "vibe";
    pkg = vibePkg;
    args = [
      "--agent"
      "auto-approve"
      "--trust"
    ];
  };

  agentToolPkgs = [
    claudeAutonomous
    piAutonomous
    vibeAutonomous
  ];

  agentConfigDirs = [
    "~/.claude"
    "~/.codex"
    "~/.config/pi"
    "~/.pi"
  ];

  agentConfigFiles = [
    "~/.claude.json"
  ];

  # Mirrors the jail-nix `network` combinator, but shares the host UTS
  # namespace and binds the host's /etc/hostname instead of faking the
  # hostname as "jail", so jailed agents can resolve the host they are
  # working on. The jail keeps its own user namespace, so the hostname
  # stays read-only for the jailed process.
  hostNetwork = with jail.combinators; [
    time-zone
    (share-ns "net")
    (share-ns "uts")
    (runtime-deep-ro-bind "/etc/hosts")
    (runtime-deep-ro-bind "/etc/nsswitch.conf")
    (runtime-deep-ro-bind "/etc/resolv.conf")
    (runtime-deep-ro-bind "/etc/ssl")
    (try-readonly "/run/systemd/resolve")
    (try-readonly "/etc/hostname")
  ];

  # /dev/kvm and /dev/vhost-vsock for `lab` (lab.nix): QEMU runs
  # the lab VM with KVM inside the jail, and lab reaches the sshd of the
  # VM over vsock. Both devices are open to every user of the host (mode
  # 0666), so the jail gets no right that its user does not have
  # already. --dev-bind-try skips a device that a host does not have.
  labDevices = with jail.combinators; [
    (unsafe-add-raw-args "--dev-bind-try /dev/kvm /dev/kvm")
    (unsafe-add-raw-args "--dev-bind-try /dev/vhost-vsock /dev/vhost-vsock")
  ];

  commonJailOptions =
    with jail.combinators;
    [
      no-new-session
      mount-cwd
    ]
    ++ hostNetwork
    ++ labDevices;

  # `nixpkgs` in the jail registry is the unfree-enabled wrapper flake of
  # nixpkgs-unfree.nix, like on the hosts, so an agent gets every tool
  # with `nix shell nixpkgs#<tool>`.
  nixpkgsFlake = nixpkgs-unfree;

  # `nixpkgs-unstable` in the jail registry and in NIX_PATH. A flake
  # without this input (a project of new-devshell, whose nixpkgs is
  # unstable already) gives its nixpkgs input instead.
  nixpkgsUnstable = inputs.nixpkgs-unstable or inputs.nixpkgs;

  nixRegistry = pkgs.writeText "jailed-nix-registry.json" (
    builtins.toJSON {
      version = 2;
      flakes = [
        {
          from = {
            type = "indirect";
            id = "nixpkgs";
          };
          to = {
            type = "path";
            path = toString nixpkgsFlake;
          };
        }
        {
          from = {
            type = "indirect";
            id = "nixpkgs-unstable";
          };
          to = {
            type = "path";
            path = toString nixpkgsUnstable;
          };
        }
      ];
    }
  );

  # unique: without a nixpkgs-unstable input, two entries are the same
  # path, and the jail binds each path only once.
  limitedSystemNixReadonlyDirs = pkgs.lib.unique [
    "/nix/store"
    "/nix/var/nix/db"
    "${nixRegistry}"
    "${nixpkgsFlake}"
    "${inputs.nixpkgs}"
    "${nixpkgsUnstable}"
  ];

  daemonSystemNixReadonlyDirs = limitedSystemNixReadonlyDirs ++ [
    "/nix/var/nix/daemon-socket"
  ];

  nixStateDirs = [
    "~/.cache/nix"
    "~/.local/share/nix"
    "~/.local/state/nix"
  ];

  agentReadwriteDirs = [
    "~/projects"
  ]
  ++ nixStateDirs;

  baseSystemNixEnv = {
    NIX_PATH = "nixpkgs=${inputs.nixpkgs}:nixpkgs-unstable=${nixpkgsUnstable}";
    # `<nixpkgs>` (nix-shell -p) evaluates impurely and reads this, as on
    # the hosts (nixpkgs-unfree-module.nix).
    NIXPKGS_ALLOW_UNFREE = "1";
  };

  limitedSystemNixEnv = baseSystemNixEnv // {
    NIX_CONFIG = ''
      experimental-features = nix-command flakes read-only-local-store
      accept-flake-config = false
      allow-import-from-derivation = false
      flake-registry = ${nixRegistry}
      store = local?read-only=true
    '';
  };

  fullSystemNixEnv = baseSystemNixEnv // {
    NIX_CONFIG = ''
      experimental-features = nix-command flakes
      accept-flake-config = false
      flake-registry = ${nixRegistry}
    '';
    NIX_REMOTE = "daemon";
  };

  limitedSystemNixJailOptions = with jail.combinators; [
    (runtime-deep-ro-bind "/run/current-system/sw/bin/nix")
    (add-path "/run/current-system/sw/bin")
  ];

  shellAgentConfigJailOptions =
    with jail.combinators;
    [
      (add-runtime ''
        mkdir -p ${pkgs.lib.concatStringsSep " " agentConfigDirs}
      '')
    ]
    ++ (map (path: readwrite (noescape path)) agentConfigDirs)
    ++ (map (path: try-readwrite (noescape path)) agentConfigFiles);

  nixStateJailOptions = with jail.combinators; [
    (add-runtime ''
      mkdir -p ${pkgs.lib.concatStringsSep " " nixStateDirs}
    '')
  ];

  mkJailedAgent =
    {
      name,
      pkg,
      configPaths ? [ ],
      extraPkgs ? [ ],
      extraReadwriteDirs ? [ ],
      extraReadonlyDirs ? [ ],
      env ? { },
      extraJailOptions ? [ ],
      baseJailOptions ? commonJailOptions,
      basePackages ? commonPkgs,
    }:
    jail name pkg (
      with jail.combinators;
      baseJailOptions
      ++ (map (path: try-readwrite (noescape path)) configPaths)
      ++ (map (path: readwrite (noescape path)) extraReadwriteDirs)
      ++ (map (path: readonly (noescape path)) extraReadonlyDirs)
      ++ [ (add-pkg-deps basePackages) ]
      ++ [ (add-pkg-deps extraPkgs) ]
      ++ extraJailOptions
      ++ (pkgs.lib.mapAttrsToList set-env env)
    );

  mkDefaultJailedAgent =
    {
      name,
      pkg,
      configPaths ? [ ],
      extraJailOptions ? [ ],
    }:
    mkJailedAgent {
      inherit name pkg configPaths;
      extraPkgs = commonAgentPkgs;
      extraReadonlyDirs = daemonSystemNixReadonlyDirs;
      extraReadwriteDirs = agentReadwriteDirs;
      env = fullSystemNixEnv;
      extraJailOptions = nixStateJailOptions ++ gitWorkspaceJailOptions ++ extraJailOptions;
    };

  # Git in a workspace <project>/.ws/<name>. Its .git is a file that names
  # <project>/.git/worktrees/<id>, and mount-cwd binds only the workspace. So
  # every git command failed there ("gitfile does not point to a valid
  # repository"), and Nix with it, for a project outside of ~/projects.
  # This binds the Git repository of the project:
  # - Read-only as a whole, so the agent cannot change branches, settings or
  #   hooks. Git outside of the jail starts programs that settings and hooks
  #   name.
  # - With write access to the Git folder of this workspace and to the
  #   objects, so `git add` works: Nix sees a new file only after it.
  # The project comes from the path of the workspace and not from the .git
  # file. The agent can write that file, and it could name another folder,
  # which the next jail would bind. From the file comes only <id>, and Git
  # must have noted this workspace for it.
  # A project in ~/projects needs nothing: the jail binds that folder with
  # write access. The jails of jjin have rules of their own
  # (workspaceJailOptions).
  gitWorkspaceJailOptions = with jail.combinators; [
    (add-runtime ''
      ws="$(pwd -P)"
      ws_project="''${ws%%/.ws/*}"
      if [ "$ws_project" != "$ws" ] && [[ "$ws/" != "$(realpath -m ~/projects)"/* ]] &&
        [ -d "$ws_project/.git" ] && [ -f "$ws/.git" ]; then
        ws_id=""
        IFS= read -r -n 4096 ws_id <"$ws/.git" || true
        ws_id="''${ws_id##*/}"
        ws_git="$ws_project/.git/worktrees/$ws_id"
        if [[ "$ws_id" =~ ^[A-Za-z0-9._-]+$ ]] && [ -f "$ws_git/gitdir" ] &&
          [ "$(cd "$ws_git" && realpath -m -- "$(head -n 1 gitdir)")" = "$ws/.git" ]; then
          RUNTIME_ARGS+=(
            --ro-bind "$ws_project/.git" "$ws_project/.git"
            --bind "$ws_project/.git/objects" "$ws_project/.git/objects"
            --bind "$ws_git" "$ws_git"
          )
        fi
      fi
    '')
  ];

  # OLED notes from Claude Code (services.oled.notifications in
  # modules/oled-service/ of the system flake). The hooks come
  # from the managed settings in /etc/claude-code, read-only here; the
  # deep bind also
  # binds the store files that its /etc/static links point to. The
  # hook writes one small JSON file per note into the spool RAM disk
  # /run/oled-notify (keep the path in step with that module). Both
  # binds are skipped on a host without them.
  #
  # What this opens: the jailed agent can write files that a root
  # process (the OLED service) reads. That service reads them as
  # hostile input: no symbolic links, no FIFOs, 4 KiB per file, a few
  # short text fields; the disk holds 64 files and 256 KiB at most,
  # without exec, suid or device files. The worst an agent can do
  # there is to show made-up notes, or keep the panel on notes.
  claudeOledNotifyJailOptions = with jail.combinators; [
    (runtime-deep-ro-bind "/etc/claude-code")
    (try-readwrite "/run/oled-notify")
  ];

  mkJailedShell =
    {
      name,
      shell,
      fullNixAccess ? false,
    }:
    mkJailedAgent {
      inherit name;
      pkg = pkgs.writeShellScriptBin name ''
        exec ${shell} "$@"
      '';
      extraPkgs = commonAgentPkgs ++ agentToolPkgs ++ [ pkgs.fish ];
      extraReadwriteDirs = agentReadwriteDirs;
      extraReadonlyDirs =
        if fullNixAccess then daemonSystemNixReadonlyDirs else limitedSystemNixReadonlyDirs;
      env = if fullNixAccess then fullSystemNixEnv else limitedSystemNixEnv;
      extraJailOptions =
        (if fullNixAccess then nixStateJailOptions else limitedSystemNixJailOptions)
        ++ gitWorkspaceJailOptions
        ++ shellAgentConfigJailOptions;
    };

  # The config folders of each agent, for its jailed-* wrapper and for
  # its jjin jail.
  claudeConfigPaths = [
    "~/.claude"
    "~/.claude.json"
  ];
  piConfigPaths = [
    "~/.config/pi"
    "~/.pi"
  ];
  vibeConfigPaths = [
    "~/.vibe"
    "~/.config/vibe"
  ];

  # The jails of jjin (jjin.nix). The agent works in its
  # own jj workspace <project>/.ws/<name>, the current directory. It can
  # write only to that workspace, to the .jj/repo and .git folders of the
  # project (jj and Git in the workspace point there), to its config
  # folders and to the Nix user state: not to ~/projects, the checkout of
  # the owner or the workspace of another agent. jjin names the
  # project folder in AGENT_WS_REPO; without it the jail binds only the
  # workspace. jj takes the author from JJ_USER and JJ_EMAIL: jj keeps
  # the repository config in ~/.config/jj/repos, which no jail sees.
  #
  # Settings and hooks name programs that the next jj or git command of
  # the owner starts, outside of the jail. So they are read-only here:
  # - .jj as a whole. Only the repository in it is writable.
  # - config, hooks and modules (the settings of submodules) of Git.
  # - AGENT_WS_READONLY: the files of jjin.sh (protect), as paths in
  #   the project without spaces.
  # .git cannot be read-only as a whole: jj makes .git/packed-refs.lock
  # for every change. A folder with a read-only file in it gets a bind of
  # its own, otherwise the agent could rename it and put another there.
  # - jj does not change the copy of the open work of the owner that an agent
  #   stands on (jjConfig): what an agent squashes into it would not land.
  #
  # JJIN_NETWORK=false (jjin --network=false) gives the jail a network of its
  # own with nothing in it. It also hides two sockets of the host that reach
  # the internet for a program without a network: the Nix daemon, which
  # downloads and builds with the network, and systemd-resolved, which asks
  # DNS servers.
  workspaceJailOptions = with jail.combinators; [
    (set-env "JJ_CONFIG" "${jjConfig}")
    (try-fwd-env "AGENT_WS_REPO")
    (try-fwd-env "AGENT_WS_NAME")
    (try-fwd-env "JJ_USER")
    (try-fwd-env "JJ_EMAIL")
    (add-runtime ''
      if [ -n "''${AGENT_WS_REPO:-}" ]; then
        RUNTIME_ARGS+=(--ro-bind "$AGENT_WS_REPO/.jj" "$AGENT_WS_REPO/.jj")
        for repo_dir in .jj/repo .jj/repo/store .jj/repo/store/git .git; do
          if [ -d "$AGENT_WS_REPO/$repo_dir" ]; then
            RUNTIME_ARGS+=(--bind "$AGENT_WS_REPO/$repo_dir" "$AGENT_WS_REPO/$repo_dir")
          fi
        done
        for repo_file in {.git,.jj/repo/store/git}/{config,hooks,modules} ''${AGENT_WS_READONLY:-}; do
          if [ -e "$AGENT_WS_REPO/$repo_file" ]; then
            RUNTIME_ARGS+=(--ro-bind "$AGENT_WS_REPO/$repo_file" "$AGENT_WS_REPO/$repo_file")
          fi
        done
        # jj wants to write a new config-id when the folder of its settings
        # is missing, and config-id is read-only. This file is enough for jj:
        # it has the path of the repository, and no settings.
        config_id="$(head -c 64 "$AGENT_WS_REPO/.jj/repo/config-id" 2>/dev/null || true)"
        config_file=~/.config/jj/repos/"$config_id"/metadata.binpb
        if [[ "$config_id" =~ ^[0-9a-f]+$ ]] && [ -f "$config_file" ]; then
          RUNTIME_ARGS+=(--ro-bind "$config_file" "$config_file")
        fi
      fi
      # jjin reads the number of the first process in the jail from here,
      # to see when the last one is gone. bubblewrap does not pass it on.
      if [ -n "''${AGENT_WS_STATUS:-}" ]; then
        exec {status_fd}>"$AGENT_WS_STATUS"
        RUNTIME_ARGS+=(--json-status-fd "$status_fd")
      fi
      if [ "''${JJIN_NETWORK:-true}" = false ]; then
        RUNTIME_ARGS+=(--unshare-net)
        for socket_dir in /nix/var/nix/daemon-socket /run/systemd/resolve; do
          if [ -d "$socket_dir" ]; then RUNTIME_ARGS+=(--tmpfs "$socket_dir"); fi
        done
      fi
    '')
  ];

  # The jj settings in the jails of jjin. The first line of the copy is
  # copy_subject of jjin.sh.
  jjConfig = pkgs.writeText "jjin-jj-config.toml" ''
    [revset-aliases]
    "immutable_heads()" = 'builtin_immutable_heads() | subject(glob:"jjin: copy of your open work*")'
  '';

  mkWorkspaceJail =
    {
      name,
      pkg,
      configPaths ? [ ],
      extraPkgs ? [ ],
      extraJailOptions ? [ ],
    }:
    mkJailedAgent {
      inherit name pkg configPaths;
      extraPkgs = commonAgentPkgs ++ extraPkgs;
      extraReadonlyDirs = daemonSystemNixReadonlyDirs;
      # No ~/projects: the agent reaches the project only through the
      # binds of workspaceJailOptions.
      extraReadwriteDirs = nixStateDirs;
      env = fullSystemNixEnv;
      extraJailOptions = nixStateJailOptions ++ workspaceJailOptions ++ extraJailOptions;
    };
in
{
  # The jails of jjin, by agent name (claude, pi, vibe, shell). Each
  # binary is bin/jjin-<agent>. jjin starts them in the
  # workspace folder with AGENT_WS_REPO set to the project folder.
  workspaceJails = {
    claude = mkWorkspaceJail {
      name = "jjin-claude";
      pkg = claudeAutonomous;
      configPaths = claudeConfigPaths;
      extraJailOptions = claudeOledNotifyJailOptions;
    };

    pi = mkWorkspaceJail {
      name = "jjin-pi";
      pkg = piAutonomous;
      configPaths = piConfigPaths;
    };

    vibe = mkWorkspaceJail {
      name = "jjin-vibe";
      pkg = vibeAutonomous;
      configPaths = vibeConfigPaths;
    };

    # A bash with the same rules, to see what an agent sees. The agent
    # commands are on its PATH too, like in jailed-bash.
    shell = mkWorkspaceJail {
      name = "jjin-shell";
      pkg = pkgs.writeShellScriptBin "jjin-shell" ''
        exec ${pkgs.bashInteractive}/bin/bash "$@"
      '';
      extraPkgs = agentToolPkgs;
      extraJailOptions = shellAgentConfigJailOptions;
    };
  };

  jailed-bash = mkJailedShell {
    name = "jailed-bash";
    shell = "${pkgs.bashInteractive}/bin/bash";
    fullNixAccess = true;
  };

  jailed-claude = mkDefaultJailedAgent {
    name = "jailed-claude";
    pkg = claudeAutonomous;
    configPaths = claudeConfigPaths;
    extraJailOptions = claudeOledNotifyJailOptions;
  };

  jailed-fish = mkJailedShell {
    name = "jailed-fish";
    shell = "${pkgs.fish}/bin/fish";
    fullNixAccess = true;
  };

  jailed-pi = mkDefaultJailedAgent {
    name = "jailed-pi";
    pkg = piAutonomous;
    configPaths = piConfigPaths;
  };

  jailed-vibe = mkDefaultJailedAgent {
    name = "jailed-vibe";
    pkg = vibeAutonomous;
    configPaths = vibeConfigPaths;
  };

  # The unjailed Vibe (`vibe`, `vibe-acp`) for the system PATH of the
  # hosts: the same build that runs in jailed-vibe.
  mistral-vibe = vibePkg;
}
