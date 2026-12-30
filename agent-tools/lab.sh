# lab: an interactive NixOS VM for one folder (lab.nix). lab.nix puts
# `runner` (the microvm.nix runner of vm.nix) in front of this text.
#
# The VM shares only its lab folder (as /work) and sees the Nix store of the
# host read-only. Its state lives in <lab folder>/.lab/: the disk image, the
# SSH key, the QMP socket and the console log. lab connects with SSH over
# vsock; the vsock CID is new at each start, because CIDs are global on the
# host. Started inside a jail, the VM runs inside that jail and stops with
# it; the disk stays.

usage() {
  cat <<'EOF'
lab: an interactive NixOS VM for this folder, where you may be root.

Usage:
  lab up            Start the VM. The first start makes .lab/ with a new disk.
  lab run <cmd>...  Run a command as root in the VM (in /work, the lab folder).
  lab ssh           Open a root shell in the VM.
  lab status        Show if the VM runs, its folder and its disk use.
  lab log [-f]      Show the console log of the VM (-f: follow it).
  lab down          Stop the VM. The disk stays.
  lab destroy       Stop the VM and delete .lab/ with the disk.
  lab help          Show this help.

The lab folder is the nearest folder above the current one that has a .lab/.
`lab up` without such a folder uses the root of the current jj workspace or
Git repository, otherwise the current folder. Inside the VM the lab folder is
/work, and nix gets tools: nix shell nixpkgs#<tool>. The VM has 4 CPUs, 4 GiB
memory and a 20 GiB disk, and reaches the internet through NAT.
EOF
}

die() {
  echo "lab: $*" >&2
  exit 1
}

# The nearest folder at or above the current one that has a .lab/ folder.
find_lab() {
  local dir=$PWD
  while :; do
    if [ -d "$dir/.lab" ]; then
      printf '%s\n' "$dir"
      return 0
    fi
    [ "$dir" = / ] && return 1
    dir=$(dirname "$dir")
  done
}

# The folder for a new lab: the root of the jj workspace or Git repository,
# otherwise the current folder.
new_lab_root() {
  local root=""
  if command -v jj >/dev/null 2>&1; then
    root=$(jj root 2>/dev/null) || root=""
  fi
  if [ -z "$root" ]; then
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root=""
  fi
  printf '%s\n' "${root:-$PWD}"
}

require_lab() {
  lab_root=$(find_lab) || die "no .lab/ here or above. Start a VM with: lab up"
  lab=$lab_root/.lab
}

# The QEMU process (through flock) holds this lock while it runs. A lock
# works across the mount and PID namespaces of different jails.
is_running() {
  [ -e "$lab/run.lock" ] || return 1
  ! flock -n "$lab/run.lock" true
}

# lab_ssh <-t|-T> [<remote command>]: the flag gives or refuses a terminal.
lab_ssh() {
  local tty_flag=$1 cid
  shift
  cid=$(cat "$lab/cid")
  ssh -F /dev/null "$tty_flag" \
    -i "$lab/ssh/id_ed25519" \
    -o IdentitiesOnly=yes \
    -o HostKeyAlias=lab \
    -o UserKnownHostsFile="$lab/ssh/known_hosts" \
    -o StrictHostKeyChecking=accept-new \
    -o LogLevel=ERROR \
    -o ConnectTimeout=5 \
    -o ProxyCommand="socat -d0 - VSOCK-CONNECT:$cid:22" \
    root@lab "$@"
}

# The folder in the VM that matches the current folder on the host.
work_dir() {
  local rel=${PWD#"$lab_root"}
  printf '/work%s\n' "$rel"
}

start_vm() {
  local cid
  # A random CID above the reserved ones. On a clash with another VM, QEMU
  # stops at once and start_vm tries a new number.
  cid=$((((RANDOM << 15) | RANDOM) + 1000))
  printf '%s\n' "$cid" >"$lab/cid"
  : >"$lab/console.log"
  # Relative paths: the runner finds .lab/root.img, .lab/qmp.sock and the
  # shared folder "." from the current folder.
  (
    cd "$lab_root"
    setsid -f flock -n .lab/run.lock \
      "$runner/bin/microvm-run" \
      -device "vhost-vsock-pci,guest-cid=$cid" \
      -fw_cfg "name=opt/io.systemd.credentials/ssh.authorized_keys.root,file=.lab/ssh/id_ed25519.pub" \
      </dev/null >"$lab/console.log" 2>&1
  )
}

cmd_up() {
  if lab_root=$(find_lab); then
    :
  else
    lab_root=$(new_lab_root)
  fi
  lab=$lab_root/.lab

  if [ -d "$lab" ] && is_running; then
    echo "lab: the VM of $lab_root runs already."
    return 0
  fi

  [ -w /dev/kvm ] || die "/dev/kvm is missing or not writable here."
  [ -w /dev/vhost-vsock ] || die "/dev/vhost-vsock is missing or not writable here."

  mkdir -p "$lab/ssh"
  # Git and jj ignore everything in .lab/, this file too. Write it first,
  # before the key and the disk exist.
  [ -e "$lab/.gitignore" ] || printf '*\n' >"$lab/.gitignore"
  if [ ! -e "$lab/ssh/id_ed25519" ]; then
    ssh-keygen -q -t ed25519 -N "" -C lab -f "$lab/ssh/id_ed25519"
  fi

  local attempt waited
  for attempt in 1 2 3; do
    start_vm
    echo "lab: starting the VM of $lab_root (vsock CID $(cat "$lab/cid"))..."
    waited=0
    while [ "$waited" -lt 120 ]; do
      sleep 1
      waited=$((waited + 1))
      if ! is_running; then
        break
      fi
      # `sync` and not `true`: the first start writes the SSH key of the VM to
      # its new disk. When the VM ended soon after that without `lab down`, for
      # example together with its jail, the file was empty, and the next
      # `lab up` waited in vain for an answer.
      if lab_ssh -T sync 2>/dev/null; then
        echo "lab: the VM runs. Use: lab run <command>, lab ssh, lab down"
        return 0
      fi
    done
    if is_running; then
      die "the VM runs but SSH does not answer after 120 s. See: lab log"
    fi
    if grep -q "guest cid" "$lab/console.log"; then
      echo "lab: vsock CID in use, trying another one (attempt $attempt)." >&2
      continue
    fi
    tail -n 20 "$lab/console.log" >&2
    die "the VM stopped during the start (log: $lab/console.log)."
  done
  die "no free vsock CID found."
}

cmd_run() {
  require_lab
  is_running || die "the VM of $lab_root does not run. Start it with: lab up"
  [ "$#" -gt 0 ] || die "usage: lab run <command> [<argument>...]"
  local remote
  remote=$(printf '%q ' "$@")
  lab_ssh -T "cd $(printf '%q' "$(work_dir)") && $remote"
}

cmd_ssh() {
  require_lab
  is_running || die "the VM of $lab_root does not run. Start it with: lab up"
  lab_ssh -t "cd $(printf '%q' "$(work_dir)") && exec bash -l"
}

cmd_status() {
  require_lab
  if is_running; then
    echo "lab: running, vsock CID $(cat "$lab/cid")"
  else
    echo "lab: stopped"
  fi
  echo "folder: $lab_root (in the VM: /work)"
  if [ -e "$lab/root.img" ]; then
    echo "disk: $(du -h "$lab/root.img" | cut -f1) used of 20G"
  else
    echo "disk: none yet"
  fi
}

cmd_log() {
  require_lab
  [ -e "$lab/console.log" ] || die "no console log yet."
  if [ "${1:-}" = "-f" ]; then
    tail -n 50 -f "$lab/console.log"
  else
    tail -n 100 "$lab/console.log"
  fi
}

stop_vm() {
  is_running || return 0
  echo "lab: stopping the VM of $lab_root..."
  # microvm-shutdown presses the ACPI power button through QMP and waits.
  if (cd "$lab_root" && timeout 60 "$runner/bin/microvm-shutdown" >/dev/null) && ! is_running; then
    return 0
  fi
  echo "lab: no clean stop after 60 s, stopping QEMU." >&2
  printf '%s\n' '{"execute":"qmp_capabilities"}' '{"execute":"quit"}' |
    socat - "UNIX-CONNECT:$lab/qmp.sock" >/dev/null 2>&1 || true
  sleep 2
  ! is_running || die "QEMU still runs."
}

cmd_down() {
  require_lab
  stop_vm
  echo "lab: stopped. The disk stays in $lab."
}

cmd_destroy() {
  require_lab
  stop_vm
  rm -rf "$lab"
  echo "lab: deleted $lab."
}

case "${1:-help}" in
up)
  shift
  cmd_up "$@"
  ;;
run)
  shift
  cmd_run "$@"
  ;;
ssh)
  shift
  cmd_ssh "$@"
  ;;
status)
  shift
  cmd_status "$@"
  ;;
log)
  shift
  cmd_log "$@"
  ;;
down)
  shift
  cmd_down "$@"
  ;;
destroy)
  shift
  cmd_destroy "$@"
  ;;
help | -h | --help)
  usage
  ;;
*)
  usage >&2
  exit 2
  ;;
esac
