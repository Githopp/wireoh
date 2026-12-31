# Wireoh: Agent Instructions

## The Project

Wireoh connects the NixOS machines of the owner. WireGuard is the trust: it alone decides who is in. iroh is only the
road for the WireGuard packets, and it can be exchanged. Each peer has its own interface, named after it: `beta0` on
alpha, `alpha0` on beta. The network is `10.11.44.0/24`.

Read `plan.md` before you change something. It has the design, the reasons, and the steps in order. Do only the step
that the owner asks for, and update its Status when a step is done.

Code map:

- `nix/module.nix`: the NixOS module `services.wireoh`, exported as `nixosModules.default`.
- `nix/tests/`: the NixOS VM tests, exported as flake checks.
- `wireoh/`: the iroh daemon in Rust (step 8, does not exist yet).
- `wireoh-cache/`: the router for the Nix cache (step 6, does not exist yet), from `irohif-cache`, under MPL-2.0.

Checks: `nix flake check`. It runs the VM tests.

How it reaches the system: the owner pushes it to GitHub. The system flake (`~/nixos_system_flake`) takes it as an
input, and the owner runs `nix flake update <input>` and `rebuild switch` there.

Rules for this project:

- Keep the stack small. The daemon only carries packets: no names, no membership, no firewall, no own encryption.
- Use iroh from crates.io, without forks or patches.
- The daemon never runs as root and never sees a WireGuard key.
- Never print a private key, and never put one into the repository or the Nix store.

## Version Control: jj

This project uses jj (Jujutsu) together with Git. jj and Git share the folder ("colocated"): `.jj` and `.git` are
both present. Use `jj` for all version-control work. Use `git` only to read, for example `git log` or `git show`.

Words:

- **Change**: one unit of work, like a Git commit. The change ID (letters such as `kmlzqvop`) stays the same when the
  change is edited. The commit ID (a hash) changes with each edit.
- **`@`**: the change of the working copy. jj has no staging area: every file in the folder is part of `@`.
- **`@-`**: the parent of `@`.
- **Snapshot**: each jj command first saves the files of the folder into `@`.

Do one task like this:

1. Run `jj st`. It shows `@`, its parent, and the changed files.
2. If `@` already has work that is not part of your task, start a new change: `jj new`.
3. Edit the files.
4. Run `jj st` and `jj diff`, and check your work.
5. Describe the change: `jj describe -m "<message>"` (form below).
6. Run `jj new`, so the next step starts in a new, empty change.

Make one change for each coherent step. Use this form for the description:

```text
<short summary in one line>

Two or three sentences: what changed and why.

Agent: <your name, for example claude, pi or vibe>
```

`Agent:` is a trailer. Put it in the last paragraph, together with other trailers (for example `Co-Authored-By:`),
and put no other text there.

Commands that only read:

```bash
jj log                    # the history; @ is the working copy
jj show <change>          # one change with its diff
jj diff -r <change>       # only the diff
jj op log                 # every jj operation; jj undo goes back one
```

To take back your last jj command, run `jj undo`.

Do not:

- push or pull (`jj git push`, `git push`, `jjup`, `jjdown`). Only the owner does that.
- create, move, or delete bookmarks (`jj bookmark ...`).
- rebase, squash, split, abandon, or edit changes that you did not make for this task.
- run `git commit`, `git add`, `git checkout`, `git switch`, `git reset`, or `git stash`. They confuse jj.
- resolve conflicts in changes of other people. jj records a conflict in the change; tell the owner about it.

## Agent Workspaces (factory workspace)

The owner can start you with `factory workspace`. Then you work in a jail, in the jj workspace `<project>/.ws/<name>`.
The environment variable `AGENT_WS_NAME` contains the name. In a workspace:

- You can write only to the workspace folder. The project folder, other workspaces, and `~/projects` are not visible.
  jj and Git work, because the jail also binds the `.jj` and `.git` folders of the project.
- The settings and hooks of Git and jj are read-only, because they can start programs outside of the jail. Do not try to
  change them (`git config`, `git remote add`, `jj config set --repo`): `factory workspace` puts them back and tells the
  owner.
- Your changes are yours alone. The owner takes them over later with `factory ship <name>`.
- Do not change the working copy of another workspace (`<name>@` in `jj log`).
- jj can show the warning "Per-repo config not found" in the jail. Ignore it.

The devshell of this project has the command `factory`, from the input `factory` of `flake.nix`. In the jail, `factory`
has only `factory lab`.

## Tools: Get Them With Nix

You can use every program of nixpkgs, not only the ones on your `PATH`. Do not say that a tool is missing: get it with
Nix for one command. The devshell (`flake.nix`, loaded by direnv) has only the tools of the project. Do not add a tool to
it for your own task.

```bash
nix shell nixpkgs#<package> -c <command> [arguments]   # run one command with the package
nix run nixpkgs#<package> -- [arguments]               # run the main program of the package
nix search nixpkgs <word>                              # find the name of a package
nix shell nixpkgs#ripgrep nixpkgs#jq -c sh -c '...'    # several packages for one command
nix develop -c <command>                               # run a command in the devshell of this project
```

| Command | Use it for | What it does |
| --- | --- | --- |
| `nix shell` | any other tool; take this one when you are not sure | puts the programs of the packages on the `PATH` |
| `nix run` | a package with one main program | starts that program; fails when the package names none |
| `nix develop -c` | build and test this project | the compilers, variables, and `projectHook` of `flake.nix` |

- In a jail of `factory workspace`, `nixpkgs` is the pinned nixpkgs of the factory, not the one in `flake.lock` of this
  project. In the other jails and shells of the owner, `nixpkgs` is the pinned nixpkgs of the system. Unfree packages are
  allowed in both: unfree packages (for example `vscode`) need no extra flag.
- The name of a program can be different from the name of its package. Find the programs of a package with
  `ls "$(nix build --no-link --print-out-paths nixpkgs#<package>)/bin"`.
- Add a tool to the devshell only when the project always needs it (for example its compiler), and only when the task
  asks for it. Add it to the list `packages` in the project part at the top of `flake.nix`:

  ```nix
  packages = [ pkgs.<package> ];
  ```

- `flake.nix` has two parts. The project part at the top (`packages`, `projectHook`, `commands`, `versions`) belongs
  to this project. When the project gets a new main command (test, build, run), add it to `commands`. The banner below
  it is the same in every project of the owner: do not change it for a task.
- The banner prints only when direnv loads the shell in a terminal. `nix develop -c <command>` prints no banner, and
  `projectHook` must write nothing to stdout, so the output of your commands stays clean.

## Lab VM: Be Root in a Throwaway System

You cannot see or change the system of the computer: no `sudo`, no `systemctl` of the host, no host logs. For work
that needs a whole system (a service, systemd, root, a package that must be installed system-wide), use
`factory lab`. Start one NixOS virtual machine (VM) per workspace when you need it.

```bash
factory lab up                 # start the VM (the first start takes a few seconds more)
factory lab run <command> [args]   # run a command as root in the VM, in the matching folder below /work
factory lab run nix shell nixpkgs#postgresql -c postgres --version   # tools: nix inside the VM, as on the host
factory lab status             # current settings and disk use
factory lab list               # visible labs in the project and its workspaces
factory lab ssh                # open a root shell
factory lab log                # the console of the VM, when it does not start
factory lab down               # stop the VM and keep a persistent disk
factory lab destroy            # delete the VM and its disk
```

- The VM shares only the folder of the lab (the workspace, or the project root) as `/work`. Files that the VM writes
  there belong to the owner, and jj sees them as normal changes.
- The VM keeps its own disk in `.lab/` (jj and Git ignore it). Tools that nix installs, `/var`, and `/root` stay until
  `factory lab destroy`. Another `up` reuses a running VM. Stop it to change settings.
- The defaults are 4 virtual processors, 4 GiB of memory, a sparse 20 GiB disk and internet access.
  For a new offline disk, run `factory lab up --cpus 8 --memory 16G --disk 50G --network=false --ephemeral`.
  Use whole GiB. Avoid 2 GiB of memory because QEMU can hang at that size.
- `--ephemeral` discards the temporary disk on shutdown. The persistent disk and changes in `/work` stay.
  `--disk` cannot resize a persistent disk. With networking enabled, the VM can reach host services at `10.0.2.2`.
- The computer has two lab slots by default. Extra starts wait. Use Ctrl+C to cancel a waiting start.
- The VM is not the computer of the owner. Use it to try things, not to make claims about the host.
- To check a NixOS module or service in a test that repeats, write a NixOS VM test (`pkgs.testers.runNixOSTest`) and
  run it with `nix build`. That works without `factory lab`.
- Run `factory lab down` when you finish. The VM stops with your jail, but a clean stop protects its disk.

## Sound: Stay Silent

Make no sound that the owner does not expect. Desktops without a window, browsers, players and the scripts that you write
stay silent. Only when the task is about sound may one play, and the owner knows it before.

- Your jail has no sound device, but programs started outside it reach the speakers of the owner.
- A desktop starts with fresh settings, and there GNOME has its alert sounds on. Turn them off in the session of that
  desktop, never in the session of the owner: `gsettings set org.gnome.desktop.sound event-sounds false`.

## Nix and New Files

- Nix reads this flake through Git. A new file is visible to Nix only after a jj command (for example `jj st`) has
  added it to the change. Run `jj st` before a `nix` command when you have created files.
- `flake.lock` pins the inputs. Do not run `nix flake update` unless the task asks for it.
- Run long builds with `nice -n 19`, so the computer stays usable.
