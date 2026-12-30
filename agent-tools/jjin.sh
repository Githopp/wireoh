# jjin (jj + in(side), with one n; "jjinn" is another program): runs a jailed
# coding agent in its own jj workspace of the current project, so that agents
# do not change the checkout of the owner or the work of each other, and lands
# its changes when it ends. jjin.nix puts this text into a
# writeShellApplication (set -euo pipefail, shellcheck at build time) and
# sets jail_claude, jail_pi, jail_vibe and jail_shell above it: the jails of
# jailed-agents.nix (workspaceJails).
#
# Its name was agent-ws until 29.12.2026. The old name stays where other
# programs read it: the folder .ws/.agent-ws, the variables AGENT_WS_* and the
# systemd units agent-ws-*. The factory (~/projects/factory) uses all three. It
# also refuses its page to programs in units with that name, so a new name
# there would let an agent press its buttons.
#
# Layout of a project:
#   <project>/.ws/<name>/                 the jj workspace of one agent
#   <project>/.ws/.agent-ws/<name>.base   the change IDs that the workspace
#                                         started from; the agent cannot
#                                         write here
#   <project>/.ws/.agent-ws/<name>.copy   the commit ID of the copy of your
#                                         open work, when it starts on one
#   <project>/.ws/.agent-ws/<name>.land   exists when it lands by itself
#   <project>/.ws/.agent-ws/<name>.lock   held while the agent of it works
#   <project>/.ws/.agent-ws/land.lock     held while something lands
#   <project>/.ws/.agent-ws/before/       the guarded files as they were before
#                                         the first of the agents that work
#   <project>/.ws/.agent-ws/put-back/     what agents have put in their place
# jj and Git ignore .ws/ (.gitignore of new-devshell, or .git/info/exclude).

usage() {
  cat <<'EOF'
Usage:
  jjin <claude|pi|vibe|shell> [<name>] [-r <revset>] [--keep]
       [--network=false] [-- <agent arguments>]
  jjin list
  jjin land <name> [--squash]
  jjin done <name>
  jjin help

Summary:
  Runs a coding agent in a jail, in its own jj workspace <project>/.ws/<name>,
  and puts its changes into your work when it ends.
  Agents in different workspaces do not change your checkout or each other.
  The jail can write only to its workspace, to the .jj and .git folders of the
  project, to the config folders of the agent and to the Nix user state.
  Files in .jj and .git that start programs (settings and hooks) are read-only
  in it. After the agent, jjin puts back what is different there anyway,
  names it in red, and keeps what it found in .ws/.agent-ws/put-back/. So do
  not change the Git settings of the project (git config, git remote add,
  git push -u) while an agent works: that takes the protection away from the
  file, and your change is put back too.

Commands:
  <agent> [<name>]  Make the workspace <name> (default: <agent>-1, <agent>-2,
                    ...) or enter it again, and start the agent in it, in this
                    terminal. The agent starts with the files of your @, with
                    your open work. It stands on a copy of your @, so you can
                    go on with your work.
                    When the agent ends without an error, its changes land as
                    with 'jjin land <name>', and the workspace goes away. It
                    stays when the agent ends with an error, when you close the
                    terminal, or when the changes do not fit your work.
                    The folder of a name is always the same, so
                    'jjin claude <name> -- --continue' resumes the last
                    Claude Code session there, also after it has landed.
    -r <revset>     Another parent for a new workspace, for example -r @- to
                    start without your open work.
    --keep          Do not land when the agent ends. The workspace remembers it.
    --network=false No network in the jail, and no Nix daemon, because that one
                    can download. claude, pi and vibe do not reach their model
                    then, so this is for 'jjin shell'.
    -- <arguments>  Arguments for the agent, for example a first prompt.
  list              Show the workspaces and the changes of their agents.
  land <name>       Put the changes of the agent into your line of work, just
                    before your @, then remove the workspace. When they do not
                    fit there because the agent has changed your open work, they
                    go into your @. When you have changed the same lines since
                    then, nothing lands. Changes that are below your @ already
                    do not land again.
                    Without a copy of your @ (with -r, or when your @ was
                    empty), and when the changes stand directly on the parent of
                    your @, only your @ moves, on top of them (jj rebase -s @).
                    Otherwise the changes move (jj rebase -B @), and land
                    refuses while another workspace stands on them.
    --squash        Squash the changes of the agent into your @ instead, also
                    when this makes a conflict that you must solve. This
                    refuses too while another workspace stands on them.
  done <name>       Remove the workspace without landing. The changes of the
                    agent stay in the repository ('jj log' shows them).

Both land and done abandon the empty changes without a description that the
agent leaves behind, but not those under another workspace. They also delete
the lab VM of the workspace (lab help) with its disk, and refuse while that VM
runs, while the agent still works, or when jj cannot save its files. land
prints the command that takes it back.

The project must be a jj repository; new-devshell makes one. Run jjin in
the project folder or in one of its workspaces.
EOF
}

die() {
  echo "jjin: $*" >&2
  exit 1
}

# A jj revset of the empty changes without a description.
trivial='(empty() & description(exact:""))'

# The first line of the copy of your open work that an agent stands on. The jails
# (jjConfig in jailed-agents.nix) and the banner of the devshells know this text.
copy_subject='jjin: copy of your open work'

# Sets root to the folder of the default workspace: the one whose .jj/repo is
# a folder. In another workspace, .jj/repo is a file with the path of it.
# This does not ask jj, and it takes the outermost project around a .ws/: an
# agent writes the settings and the .jj/repo file of its workspace, and it can
# make a repository of its own in there. jj would read all of that.
find_root() {
  local here repo_dir
  here="$(pwd -P)"
  root="$here"
  if [[ "$here/" == */.ws/* ]] && [ -d "${here%%/.ws*}/.jj/repo" ]; then
    root="${here%%/.ws*}"
  fi
  while [ ! -d "$root/.jj" ] && [ "$root" != / ]; do
    root="$(dirname "$root")"
  done
  [ -d "$root/.jj" ] ||
    die "this is not a jj repository. new-devshell makes one; in a Git repository run: jj git init --colocate"
  if [ ! -d "$root/.jj/repo" ]; then
    repo_dir="$(cd "$root/.jj" && realpath "$(cat repo)")"
    root="$(dirname "$(dirname "$repo_dir")")"
  fi
  meta="$root/.ws/.agent-ws"
  # A project that is not colocated has its Git repository in the store of jj.
  git_dir=.git
  [ -d "$root/.git" ] || git_dir=.jj/repo/store/git
  settle
}

# --- The files that can start a program -------------------------------------
#
# jj and Git read settings in .git and .jj that name programs, and the next jj
# or git command outside of the jail would start them. Three things together
# keep an agent from planting one there:
#
# 1. The jail binds these files read-only (workspaceJails in jailed-agents.nix).
#    A file that is missing would have no protection, so protect makes it, with
#    a content that means nothing.
# 2. They are remembered before the agent starts and put back after its end,
#    before the first jj or git command: the read-only bind of a file ends when
#    a program outside replaces that file, for example `git remote add`.
# 3. The settings in the workspace of an agent are removed before each jj
#    command there (clean_workspace).
#
# AGENT_WS_GUARDED=1 says that the caller does 1 and 2 itself. The factory sets
# it in its own jails around agent-ws, because it tells the ticket what was put
# back.

# Sets guarded to the files, as paths in the project.
guarded_files() {
  guarded=(
    "$git_dir/config" "$git_dir/commondir" "$git_dir/config.worktree"
    .jj/repo/config.toml .jj/repo/config-id .jj/repo/store/git_target
  )
}

# The flat name of a guarded file in before/ and put-back/. In folders with the
# names .git and .jj, jj and Git would read them.
flat() {
  local name="${1#.}"
  printf '%s' "${name//\//-}"
}

# protect makes these two, and only when they are missing: "./" in commondir is
# the folder itself (with "." alone, Nix does not find the repository), and an
# empty config.worktree sets nothing.
is_placeholder() {
  [ -f "$root/$1" ] && [ ! -L "$root/$1" ] || return 1
  case "$1" in
    */commondir) printf './\n' | cmp -s - "$root/$1" ;;
    */config.worktree) [ ! -s "$root/$1" ] ;;
    *) return 1 ;;
  esac
}

# Whether the file $1 is as it was before the agents.
is_same() {
  local now="$root/$1" before
  before="$meta/before/$(flat "$1")"
  if [ -L "$before" ]; then
    [ -L "$now" ] && [ "$(readlink "$now")" = "$(readlink "$before")" ]
  elif [ -e "$before" ]; then
    [ -f "$now" ] && [ ! -L "$now" ] && cmp -s "$now" "$before"
  else
    { [ ! -e "$now" ] && [ ! -L "$now" ]; } || is_placeholder "$1"
  fi
}

remember() {
  local file
  rm -rf -- "${meta:?}/before.new"
  mkdir -p "$meta/before.new"
  for file in "${guarded[@]}"; do
    if { [ -f "$root/$file" ] || [ -L "$root/$file" ]; } && ! is_placeholder "$file"; then
      cp -pP -- "$root/$file" "$meta/before.new/$(flat "$file")"
    fi
  done
  mv -T -- "$meta/before.new" "$meta/before"
}

# Puts back what is different. It starts neither jj nor Git.
put_back() {
  local file folder before kept="" names="" red="" plain=""
  # Without the memory, every file would look like one of an agent, and go away.
  # The caller has the lock now, and the last agent can have ended and taken the
  # memory away since the caller looked for it. This took .git/config and
  # git_target from a project when four agents ended together (29.12.2026).
  [ -d "$meta/before" ] || return 0
  for file in "${guarded[@]}"; do
    is_same "$file" && continue
    # A folder that became a link would lead the file to another place.
    folder="$(dirname "$file")"
    [ "$(realpath -m "$root/$folder")" = "$root/$folder" ] ||
      die "$root/$folder is a link now. Look at it before you run jj or git in this project"
    if [ -z "$kept" ]; then
      kept="$meta/put-back/$(date +%Y-%m-%d-%H%M%S)-$$"
      mkdir -p "$kept"
    fi
    if [ -e "$root/$file" ] || [ -L "$root/$file" ]; then
      mv -T -- "$root/$file" "$kept/$(flat "$file")"
    fi
    before="$meta/before/$(flat "$file")"
    if [ -e "$before" ] || [ -L "$before" ]; then
      mkdir -p "$root/$folder"
      cp -pP -- "$before" "$root/$file"
    fi
    names="$names${names:+, }$file"
  done
  if [ -n "$names" ]; then
    if [ -t 2 ]; then red=$'\e[1;31m' plain=$'\e[0m'; fi
    # The terminal can be gone, and that must not stop what comes next.
    printf '%sjjin: these files can start a program outside of the jail, and they changed while an agent worked. They are put back: %s. What was there is in %s%s\n' \
      "$red" "$names" "$kept" "$plain" >&2 || true
  fi
}

# Makes the files that are missing, and sets readonly_files to what the jail
# binds read-only.
protect() {
  local file
  # The jail binds these folders read-only when they exist: hooks, and the
  # settings of submodules, which `git status` of the project reads too.
  # The Git repository can also lie outside of the project (jj git init
  # --git-repo): the jail does not show it at all.
  if [ -d "$root/$git_dir" ]; then
    mkdir -p "$root/$git_dir/hooks" "$root/$git_dir/modules"
  fi
  [ -z "${AGENT_WS_GUARDED:-}" ] || return 0
  if [ -d "$root/$git_dir" ] && [ ! -e "$root/$git_dir/commondir" ]; then
    printf './\n' >"$root/$git_dir/commondir"
  fi
  # Git reads this one only with the extension.
  if [ ! -e "$root/$git_dir/config.worktree" ] &&
    [ "$(git config --file "$root/$git_dir/config" --type bool extensions.worktreeConfig 2>/dev/null)" = true ]; then
    : >"$root/$git_dir/config.worktree"
  fi
  # config.toml stays unprotected, because jj reads it only without config-id.
  for file in "${guarded[@]}"; do
    if [ -f "$root/$file" ] && [ ! -L "$root/$file" ] && [ "$file" != .jj/repo/config.toml ]; then
      readonly_files+=("$file")
    fi
  done
}

# No agent works any more: takes away what protect has made, and the memory.
forget() {
  local file
  for file in "$git_dir/commondir" "$git_dir/config.worktree"; do
    if [ ! -e "$meta/before/$(flat "$file")" ] && is_placeholder "$file"; then
      rm -f -- "${root:?}/${file:?}"
    fi
  done
  rm -rf -- "${meta:?}/before"
}

# One jjin at a time looks at these files. Each jjin holds agents.lock
# while its agent works; the last one that ends gets it alone.
guard_lock() {
  exec 8>"$meta/guard.lock"
  flock 8
}
guard_unlock() { exec 8>&-; }

# Every command does this before its first jj or git command. A jjin that
# was killed could not put back anything.
settle() {
  guarded_files
  if [ -n "${AGENT_WS_GUARDED:-}" ] || [ ! -d "$meta/before" ]; then return 0; fi
  guard_lock
  put_back
  if flock -n -x "$meta/agents.lock" true; then forget; fi
  guard_unlock
}

readonly_files=()
guard_begin() {
  status_file=""
  exec 7>"$meta/$1.lock"
  flock -s 7
  if [ -n "${AGENT_WS_GUARDED:-}" ]; then
    protect
    return
  fi
  # bubblewrap writes the number of its first process here, for wait_for_jail.
  status_file="$meta/status.$$"
  # jj reads the old settings file .jj/repo/config.toml when config-id is
  # missing. This makes config-id, and its folder in ~/.config/jj/repos.
  if [ ! -e "$root/.jj/repo/config-id" ]; then
    jj -R "$root" config path --repo >/dev/null 2>&1 || true
  fi
  guard_lock
  exec 9>"$meta/agents.lock"
  flock -s 9
  # While other agents work, the first memory counts.
  if [ -d "$meta/before" ]; then put_back; else remember; fi
  protect
  guard_unlock
  # Also when the terminal closes, or systemd stops the unit. Ctrl+C is for the
  # agent; the rest of this script goes on after it.
  trap guard_end EXIT
  trap 'exit 129' HUP
  trap 'exit 143' TERM
  trap : INT
}

guard_end() {
  if [ -n "${AGENT_WS_GUARDED:-}" ]; then
    exec 7>&-
    return
  fi
  trap - EXIT HUP TERM INT
  wait_for_jail
  rm -f -- "${status_file:?}"
  guard_lock
  put_back
  # Only the last jjin gets the lock alone.
  if flock -n -x 9; then forget; fi
  exec 9>&-
  guard_unlock
  # Only now: until here, nobody may land this workspace.
  exec 7>&-
}

# bubblewrap ends a moment before the last program in its jail, and that one
# could still write. Its first process is gone, or a zombie, only after all
# others.
wait_for_jail() {
  local pid stat i
  [ -f "$status_file" ] && [[ "$(<"$status_file")" =~ \"child-pid\":\ *([0-9]+) ]] || return 0
  pid="${BASH_REMATCH[1]}"
  for ((i = 0; i < 500; i++)); do
    { read -r stat <"/proc/$pid/stat"; } 2>/dev/null || return 0
    stat="${stat##*) }"
    [ "${stat%% *}" != Z ] || return 0
    sleep 0.02
  done
  die "the jail did not end. Do not run jj or git here before 'jjin list' has put back the files of the project"
}

# Whether an agent works in workspace $1.
works() {
  [ -e "$meta/$1.lock" ] && ! flock -n -x "$meta/$1.lock" true
}

# An agent can write everything in its workspace. jj reads settings there, and
# .jj/repo names the repository: it must be the one of the project, and not one
# with the settings of the agent.
clean_workspace() {
  local ws="${root:?}/.ws/${1:?}"
  if [ -L "$root/.ws" ] || [ -L "$ws" ] || [ -L "$ws/.jj" ]; then
    die "$ws or its .jj is a link. Look at it before you go on"
  fi
  [ -d "$ws/.jj" ] || return 0
  rm -rf -- "${ws:?}/.jj/workspace-config.toml" "${ws:?}/.jj/workspace-config-id"
  if [ -L "$ws/.jj/repo" ] || [ ! -f "$ws/.jj/repo" ] ||
    [ "$(cd "$ws/.jj" && realpath -m -- "$(head -c 4096 repo | tr -d '\0')")" != "$root/.jj/repo" ]; then
    rm -rf -- "${ws:?}/.jj/repo"
    printf '%s' ../../../.jj/repo >"$ws/.jj/repo"
  fi
}

# Whether the systemd of the user answers. It is not there in a jail or in a
# build.
user_manager() {
  command -v systemd-run >/dev/null || return 1
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  systemctl --user show-environment >/dev/null 2>&1
}

check_name() {
  case "$1" in
    default) die "the name 'default' belongs to your own workspace" ;;
    .* | "") die "a workspace name must not be empty or start with a dot" ;;
  esac
  if ! [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]]; then
    die "use only letters, digits, '.', '_' and '-' in a workspace name: $1"
  fi
}

# Not in a pipe with `grep -q`: that one ends at the first match, and then jj
# ends with an error, and pipefail makes it the result.
is_workspace() {
  local names
  names="$(jj -R "$root" workspace list -T 'name ++ "\n"')"
  grep -qxF -- "$1" <<<"$names"
}

# jj and Git must ignore .ws/, or the files of every agent would become part
# of your @.
ensure_ignored() {
  mkdir -p "$root/.ws" "$meta"
  if git -C "$root" check-ignore -q .ws/ 2>/dev/null; then
    return
  fi
  if [ -d "$root/.git" ]; then
    mkdir -p "$root/.git/info"
    printf '.ws/\n' >>"$root/.git/info/exclude"
    echo "jjin: added .ws/ to .git/info/exclude, so jj and Git ignore it"
  else
    die "add the line '.ws/' to $root/.gitignore first, so jj ignores the workspaces"
  fi
}

# A revset of the changes that the agent of workspace $1 made and that have not
# landed: the ancestors of its working copy without the ancestors of the
# changes it started from and without the ancestors of your @. A workspace that
# was moved after its start can stand on changes that are below your @ already.
agent_revs() {
  local name="$1" base=""
  if [ -s "$meta/$name.base" ]; then
    base="$(paste -sd '|' "$meta/$name.base")"
  fi
  if [ -n "$base" ] && jj -R "$root" log --no-graph -r "$base" -T '""' >/dev/null 2>&1; then
    printf '(::"%s"@ ~ ::(%s) ~ ::@) & mutable()' "$name" "$base"
  else
    # No usable start point (a workspace that jjin did not make, or its
    # start changes are gone): take what your @ does not contain.
    printf '(::"%s"@ ~ ::@) & mutable()' "$name"
  fi
}

# Prints the change IDs of a revset, one per line, oldest first.
change_ids() {
  jj -R "$root" log --no-graph --reversed -r "$1" -T 'change_id ++ "\n"'
}

show_changes() {
  jj -R "$root" log --no-graph --reversed -r "$1" \
    -T '"  " ++ change_id.shortest(8) ++ " " ++ if(description, description.first_line(), "(no description)") ++ if(empty, " (empty)") ++ "\n"'
}

# Saves the files of workspace $1 into its working-copy change. jj saves them
# only when a jj command runs in that workspace. Not while an agent works in it:
# it could write new settings between clean_workspace and jj.
# When jj cannot save them, this says why and fails: then the files are only in
# the folder, and the folder must stay.
snapshot() {
  local why
  if [ -d "$root/.ws/$1" ] && ! works "$1"; then
    clean_workspace "$1"
    why="$(jj -R "$root/.ws/$1" status 2>&1 >/dev/null)" && return 0
    printf 'jjin: jj cannot save the files of %s:\n%s\n' "$1" "$why" >&2
    return 1
  fi
}

# Makes workspace $1 with the parent $2. For "@", the parent is a copy of your @
# and not @ itself: each of your edits rewrites @ and everything above it. jj
# then calls the workspace stale, and `jj workspace update-stale` takes the files
# that the agent has not saved yet out of its folder, into a second version of
# its change (tested with jj 0.47.1). The copy moves only when you rewrite what
# is below your @.
make_workspace() {
  local name="$1" revset="$2" ws="$root/.ws/$1" open=""
  local add_args=(workspace add --name "$name")
  # A Git worktree for the workspace, so Git and Nix (git+file flakes)
  # work there as in the project folder.
  if [ -d "$root/.git" ]; then
    add_args+=(--colocate)
  fi
  if [ "$revset" = @ ]; then
    # An empty @ has the files of its parent, so that needs no copy.
    revset=@-
    open="$(jj -R "$root" log --no-graph -r '@ ~ empty()' -T commit_id)"
  fi
  # jj 0.48 has a default of its own: without -r, the workspace starts at
  # the root change.
  add_args+=(-r "$revset")
  if [ -n "$open" ]; then
    add_args+=(-m "$copy_subject, for $name")
  fi
  rm -f -- "${meta:?}/${name:?}".{copy,land}
  jj -R "$root" "${add_args[@]}" "$ws"
  if [ -n "$open" ]; then
    if ! { jj -R "$ws" --quiet restore --from "$open" && jj -R "$ws" --quiet new; }; then
      jj -R "$root" --quiet abandon -r "\"$name\"@" || true
      jj -R "$root" workspace forget "$name" || true
      die "could not copy your open work into the new workspace. Look at $ws and delete it"
    fi
    jj -R "$root" log --no-graph -r "parents(\"$name\"@)" -T commit_id >"$meta/$name.copy"
    echo "jjin: the agent starts on a copy of your open work (@)"
  fi
  change_ids "parents(\"$name\"@)" >"$meta/$name.base"
}

start_agent() {
  local agent="$1" jail name="" revset="" ws user_name user_email status=0 n keep=false network=true
  shift
  case "$agent" in
    claude) jail="$jail_claude" ;;
    pi) jail="$jail_pi" ;;
    vibe) jail="$jail_vibe" ;;
    shell) jail="$jail_shell" ;;
    *) die "unknown agent: $agent (claude, pi, vibe or shell)" ;;
  esac
  while [ $# -gt 0 ]; do
    case "$1" in
      -r | --revision)
        [ $# -ge 2 ] || die "-r needs a revset"
        revset="$2"
        shift 2
        ;;
      --keep)
        keep=true
        shift
        ;;
      --network=true | --network=false)
        network="${1#*=}"
        shift
        ;;
      --network | --network=*) die "write --network=false or --network=true" ;;
      --)
        shift
        break
        ;;
      -*) die "unknown option: $1 (put arguments for the agent after --)" ;;
      *)
        [ -z "$name" ] || die "one workspace name is enough: $1 (put arguments for the agent after --)"
        name="$1"
        shift
        ;;
    esac
  done

  find_root
  ensure_ignored
  if [ -z "$name" ]; then
    n=1
    while [ -e "$root/.ws/$agent-$n" ] || is_workspace "$agent-$n"; do
      n=$((n + 1))
    done
    name="$agent-$n"
  fi
  check_name "$name"
  ws="$root/.ws/$name"

  if [ -e "$ws" ]; then
    [ -z "$revset" ] || die "the workspace $name exists already; -r is only for a new one"
    is_workspace "$name" || die "$ws exists, but it is not a jj workspace of this project"
    echo "jjin: enter the workspace $name again"
  else
    is_workspace "$name" && die "jj knows a workspace $name in another folder; choose another name"
    make_workspace "$name" "${revset:-@}"
    # A caller that guards (the factory) also lands by itself.
    if [ -z "${AGENT_WS_GUARDED:-}" ]; then : >"$meta/$name.land"; fi
  fi
  if [ "$keep" = true ]; then rm -f -- "${meta:?}/${name:?}.land"; fi
  if [ "$network" = false ] && [ "$agent" != shell ]; then
    echo "jjin: without the network, $agent does not reach its model" >&2
  fi

  # The author of the changes of the agent is the owner of the project.
  user_name="$(jj -R "$root" config get user.name 2>/dev/null || git -C "$root" config user.name 2>/dev/null || true)"
  user_email="$(jj -R "$root" config get user.email 2>/dev/null || git -C "$root" config user.email 2>/dev/null || true)"
  if [ -z "$user_name" ] || [ -z "$user_email" ]; then
    echo "jjin: no user.name or user.email in jj or Git; the changes of the agent get no author" >&2
  fi

  guard_begin "$name"
  (
    cd "$ws"
    export AGENT_WS_REPO="$root" AGENT_WS_NAME="$name"
    if [ -n "$user_name" ]; then export JJ_USER="$user_name"; fi
    if [ -n "$user_email" ]; then export JJ_EMAIL="$user_email"; fi
    export AGENT_WS_READONLY="${readonly_files[*]}" AGENT_WS_STATUS="$status_file"
    export JJIN_NETWORK="$network"
    # The agent gets no lock: it could open it.
    exec 7>&- 8>&- 9>&-
    if user_manager; then
      # The name of the unit says that an agent is in it. Agents share the
      # network of the computer, and a page such as the factory looks at this
      # name before it lets somebody press a button.
      exec systemd-run --user --scope --quiet --collect --unit="agent-ws-$name-$$" -- "$jail" "$@"
    fi
    exec "$jail" "$@"
  ) || status=$?
  # Before the first command of jj or Git.
  guard_end

  echo
  if [ -e "$meta/$name.land" ] && [ "$status" -eq 0 ] && ! works "$name"; then
    # A process of its own: in `land_workspace || ...`, bash would go on after
    # an error, and delete the folder.
    if "$0" land "$name" --auto; then return 0; fi
    status=1
    is_workspace "$name" ||
      die "the workspace $name is removed, but its changes did not land. 'jj log' shows them"
  fi
  snapshot "$name" || true
  echo "jjin: the workspace $name ($ws) stays, with these changes of the agent:"
  show_changes "$(agent_revs "$name")"
  if works "$name"; then echo "Another agent still works in it."; fi
  echo "Next: jjin land $name | jjin done $name | jjin $agent $name (go on)"
  return "$status"
}

list_workspaces() {
  local name found=false
  find_root
  while IFS= read -r name; do
    [ "$name" = default ] && continue
    [ -d "$root/.ws/$name" ] || continue
    found=true
    snapshot "$name" || true
    echo "$name  ($root/.ws/$name)"
    show_changes "$(agent_revs "$name")"
  done < <(jj -R "$root" workspace list -T 'name ++ "\n"')
  if [ "$found" = false ]; then
    echo "jjin: no agent workspaces in $root/.ws"
  fi
}

# Sets revs to the revset of the changes of the agent of workspace $1, keep to
# those that are not trivial ("none()" if there are none), and copy to the
# change ID of the copy of your open work below them ("" without one). Refuses
# while something works in the workspace, and when jj cannot save its files. It
# removes nothing, so land can still refuse.
read_workspace() {
  local name="$1" lab_lock
  if works "$name"; then
    die "the agent of $name still works. Stop it first"
  fi
  # The lab VM of the workspace (lab, lab.nix) keeps its disk in
  # .ws/<name>/.lab/, and its QEMU holds this lock while it runs. Do not
  # delete the disk under a running VM.
  lab_lock="$root/.ws/$name/.lab/run.lock"
  if [ -e "$lab_lock" ] && ! flock -n "$lab_lock" true; then
    die "the lab VM of $name still runs. Stop it first: (cd .ws/$name && lab down)"
  fi
  # The factory saves the files itself before it calls this, and it also removes
  # a workspace that an agent has broken.
  snapshot "$name" || [ -n "${AGENT_WS_GUARDED:-}" ] ||
    die "nothing is removed. When the workspace is stale: jj -R $root/.ws/$name workspace update-stale, then look for the files of the agent in the other version of its change (jj log -r 'divergent()'). When you do not need the files, delete the folder $root/.ws/$name and try again"
  copy=""
  if [ -s "$meta/$name.copy" ]; then
    copy="$(head -n 1 "$meta/$name.base")"
    # The agent can have abandoned it. Then its changes stand on your @-.
    [ -n "$(change_ids "change_id($copy)")" ] || copy=""
  fi
  revs="$(agent_revs "$name")"
  keep="$(change_ids "$revs ~ $trivial" | paste -sd '|')"
  keep="${keep:-none()}"
}

# Removes workspace $1 and abandons the trivial changes of its agent, after
# read_workspace.
remove_workspace() {
  local name="$1" inside=false
  # jjin can run in the workspace itself, for example from a shell that
  # an agent session opened there. After the rm below, that folder is gone,
  # and the next jj or git command stops with "Could not determine current
  # directory": land then removed the workspace but did not move the changes.
  # So go to the root first.
  case "$(pwd -P)/" in
    "$root/.ws/$name/"*)
      inside=true
      cd -- "$root"
      ;;
  esac
  # Not those under another workspace: that would rewrite the changes there.
  # This comes before forget, which abandons a trivial last change itself: with
  # one change that is gone, jj abandon fails and leaves all the others.
  jj -R "$root" --quiet abandon -r "$revs & $trivial ~ ::(working_copies() ~ \"$name\"@)"
  jj -R "$root" workspace forget "$name"
  # jj forgets the Git worktree too, but leaves the folder.
  rm -rf -- "${root:?}/.ws/$name"
  rm -f -- "${meta:?}/${name:?}".{base,copy,land,lock}
  if [ -d "$root/.git" ]; then
    git -C "$root" worktree prune
  fi
  # jjin cannot move the shell that started it.
  if [ "$inside" = true ]; then
    echo "jjin: your shell is still in the removed folder .ws/$name. Go back with: cd $root" >&2
  fi
}

# Abandons the copy of your open work, when nothing stands on it any more.
drop_copy() {
  [ -n "$copy" ] || return 0
  jj -R "$root" --quiet abandon -r "change_id($copy) & visible_heads()"
}

# Sets how to the jj command that lands the changes keep in the way $1.
set_how() {
  local own_message message
  case "$1" in
    # Your @ moves on top of the changes.
    onto) how=(rebase -s @ -d "heads($keep)") ;;
    # The changes move below your @.
    below) how=(rebase -r "$keep" --insert-before @) ;;
    # The changes go into your @.
    squash)
      own_message="$(jj -R "$root" log --no-graph -r @ -T description)"
      if [ -n "$own_message" ]; then
        how=(squash --from "$keep" --into @ --use-destination-message)
      else
        message="$(jj -R "$root" log --no-graph --reversed -r "$keep" -T 'if(description, description ++ "\n")')"
        how=(squash --from "$keep" --into @ -m "$message")
      fi
      ;;
  esac
}

# Whether the command in how makes no new conflict. jj runs it without making it
# a part of the repository, and no file changes.
fits() {
  local conflicts='mutable() & conflicts()' before out op after new
  before="$(change_ids "$conflicts")" || die "nothing landed: jj cannot read the conflicts of the project"
  out="$(jj -R "$root" --color never --no-integrate-operation "${how[@]}" 2>&1)" ||
    die "nothing landed: jj cannot try it: $out"
  # jj names one more operation before the last one when it saves your files.
  op="$(sed -n 's/.*--no-integrate-operation was requested: \([0-9a-f]*\).*/\1/p' <<<"$out" | tail -n 1)"
  [ -n "$op" ] || die "nothing landed: jj does not name its try: $out"
  after="$(jj -R "$root" --at-op "$op" log --no-graph -r "$conflicts" -T 'change_id ++ "\n"')" ||
    die "nothing landed: jj cannot read its try"
  # The conflicts of before do not count. grep fails when it finds no other one.
  new="$(grep -vxF -f <(printf '%s\n' "$before") <<<"$after" || true)"
  [ -z "$new" ]
}

# Lands the changes of a workspace, and keeps the base of every other workspace.
# There are two ways:
# - Your @ moves on top of the changes. This rewrites no change of an agent, but
#   it is only possible when your @ gets no other work together with them.
# - The changes move below your @, or into it (--squash). This pulls them out
#   from under every workspace that stands on them, so then land refuses.
# An agent that started on a copy of your @ always needs the second way. Below
# your @ its changes stay apart, but they miss your open work there: when the
# agent has changed lines of it, they fit only into your @.
# --auto is for the end of an agent: it never leaves a conflict in your work.
land_workspace() {
  local name="" squash=false auto=false copy_commit changed below in_the_way on_top
  local ways=() way="" how=() before
  while [ $# -gt 0 ]; do
    case "$1" in
      --squash) squash=true ;;
      --auto) auto=true ;;
      -*) die "unknown option: $1" ;;
      *)
        [ -z "$name" ] || die "land takes one workspace name"
        name="$1"
        ;;
    esac
    shift
  done
  [ -n "$name" ] || die "usage: jjin land <name> [--squash]"
  find_root
  check_name "$name"
  is_workspace "$name" || die "no workspace $name (jjin list)"
  # Two agents can end at the same moment.
  mkdir -p "$meta"
  exec 6>"$meta/land.lock"
  flock 6

  read_workspace "$name"
  if [ "$keep" = "none()" ]; then
    remove_workspace "$name"
    drop_copy
    echo "jjin: $name has no changes to land; the workspace is removed"
    return
  fi
  # In the jail, jj does not change the copy, but an agent can get around that.
  # What it has put in there would be lost.
  if [ -n "$copy" ]; then
    copy_commit="$(<"$meta/$name.copy")"
    changed="$(jj -R "$root" diff --name-only --from "$copy_commit" --to "change_id($copy)")"
    [ -z "$changed" ] ||
      die "nothing landed: the agent has changed the copy of your open work that it stands on. See: jj diff --from $copy_commit --to 'change_id($copy)'"
  fi
  # What keeps your @ from moving on top of the changes, in this order:
  # - a parent of your @ that is not below the changes
  # - your @ itself, when the workspace started on it
  # - below the changes, work that has not landed: the copy of your open work, or
  #   work of somebody else
  # - below or among the changes, the working copy of another workspace: each
  #   edit there would rewrite your @
  below="(::($keep) ~ ::@)"
  in_the_way="$(change_ids "(parents(@) ~ ::($keep)) | (@ & ::($keep)) \
    | ($below ~ ($keep) ~ $trivial) | ($below & working_copies() ~ \"$name\"@)")"
  if [ "$squash" = true ] || [ -n "$in_the_way" ]; then
    on_top="$(jj -R "$root" log --no-graph -r "working_copies() & ($keep)::" \
      -T "working_copies.map(|w| if(w.name() != '$name', ' ' ++ w.name())).join('')")"
    [ -z "$on_top" ] ||
      die "nothing landed: these workspaces stand on the changes of $name, and this would pull the changes out from under them:$on_top. Land or remove them first"
  fi

  if [ "$squash" = true ]; then
    ways=(squash)
  elif [ -n "$in_the_way" ]; then
    ways=(below)
  else
    ways=(onto)
  fi
  if [ "$squash" = false ] && [ -n "$copy" ]; then ways+=(squash); fi
  if [ "$auto" = true ] || [ "${#ways[@]}" -gt 1 ]; then
    for way in "${ways[@]}" ""; do
      [ -n "$way" ] ||
        die "nothing landed: you and the agent have changed the same lines. To land it with a conflict that you solve in your files: jjin land $name --squash"
      set_how "$way"
      if fits; then break; fi
    done
  else
    # Without a copy, land leaves a conflict to you. The factory has looked for
    # one before.
    way="${ways[0]}"
    set_how "$way"
  fi

  remove_workspace "$name"
  before="$(jj -R "$root" op log --no-graph --limit 1 -T 'id.short()')"
  echo "jjin: land these changes of $name:"
  show_changes "$keep"
  jj -R "$root" "${how[@]}"
  drop_copy
  if [ "$way" = squash ] && [ "$squash" = false ]; then
    echo "jjin: the agent has changed lines of your open work, so its changes went into your open change (@)"
  fi
  echo "jjin: done. 'jj log' shows the result; 'jj op restore $before' takes it back."
}

done_workspace() {
  local name="${1:-}"
  [ -n "$name" ] || die "usage: jjin done <name>"
  [ $# -eq 1 ] || die "done takes one workspace name"
  find_root
  check_name "$name"
  is_workspace "$name" || die "no workspace $name (jjin list)"

  read_workspace "$name"
  remove_workspace "$name"
  echo "jjin: removed the workspace $name"
  if [ "$keep" = "none()" ]; then
    drop_copy
  else
    echo "These changes of the agent stay in the repository${copy:+, on the copy of your open work}:"
    show_changes "$keep"
    echo "Remove them with: jj abandon '$keep${copy:+|$copy}'"
  fi
}

[ $# -gt 0 ] || {
  usage
  exit 1
}
command="$1"
shift
case "$command" in
  help | -h | --help) usage ;;
  list) list_workspaces ;;
  land) land_workspace "$@" ;;
  done) done_workspace "$@" ;;
  *) start_agent "$command" "$@" ;;
esac
