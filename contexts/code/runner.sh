#!/usr/bin/env bash
# runner: build and test on another machine, from a clone on this one.
# A runner is a container of this same image that only runs SSH. It has no agent or GitHub logins: the code stays here
# and a copy of the files goes to the runner, in the same folder as here. entrypoint.sh turns RUNNERS into SSH hosts.
set -euo pipefail

SESSIONS="${SESSIONS_ROOT:-/workspace/sessions}"
CONFIG=/etc/ssh/ssh_config.d/20-runners.conf
KEY="$HOME/.ssh/id_ed25519_runner"
# On a runner: who holds this lock may run a job. If a project has a lock of its own there, make this a link to that file.
LOCK=/workspace/shared/runner.lock

usage() {
  cat >&2 <<'USAGE'
usage:
  runner ls                              list the runners, after this machine: CPUs, memory, GPU, load, free disk, queue
  runner run <name> [-n] [--now] <command> ...
                                         copy this clone to the runner and run a command there, in the same folder.
                                         One command runs at a time, and others wait for it.
                                         -n = don't copy first; --now = don't wait, for a command that needs few CPUs.
                                         For shell syntax, give the command as one argument.
  runner sync <name>                     only copy this clone
  runner get <name> <path> ...           copy files or folders back, to the same place in this clone
  runner forward <name> <port> [local]   reach a port of the runner on localhost here, until this is stopped
  runner rm <name>                       delete the runner's copy of this clone
  runner prune <name> [--yes]            delete its copies of clones that are gone here; only lists them without --yes
  runner key                             print the public key that the runners have to accept

Files that git ignores are not copied and not touched on the runner, and neither is .git. For anything else: ssh <name>.
USAGE
  exit 2
}

die() { echo "runner: $*" >&2; exit 1; }

names() { if [ -r "$CONFIG" ]; then awk '$1 == "Host" { print $2 }' "$CONFIG"; fi; }

need_runner() {
  [ -n "${1:-}" ] || usage
  names | grep -qxF -- "$1" || die "no runner '$1'. There is: $(names | paste -sd ' ' - | grep . || echo 'none, see RUNNERS in README.md')"
}

# on <name> <script> [argument ...]: run a bash script on a runner
on() {
  local name="$1" script="$2"; shift 2
  ssh -o BatchMode=yes "$name" "bash -c $(printf '%q ' "$script" runner "$@")"
}

# Sets $top, the clone that the current folder is in, and $list, where a runner keeps the list of files it got for it.
find_clone() {
  cd -P .
  top=$(git rev-parse --show-toplevel 2>/dev/null) || die "run this inside a git clone"
  case "$top/" in "$SESSIONS"/?*) ;; *) die "$top is not in $SESSIONS" ;; esac
  list="$SESSIONS/.runner/$(hostname)${top#"$SESSIONS"}.files"
}

# The copy is made from git's list of files and not from the folder, so that a runner keeps its own build folders.
# rsync can't delete with such a list. Therefore, the runner keeps the list too, and deletes what was in the previous
# one and isn't in the new one: only files that came from here.
# The first copy of a clone starts from the newest copy of the same repository that the runner has, so that only the
# differences are sent. It copies files from that one, and doesn't link them: both can be changed afterwards.
sync_clone() {
  local tmp old rc=0
  tmp=$(mktemp)
  { git -C "$top" ls-files -z -c --recurse-submodules
    git -C "$top" ls-files -z -o --exclude-standard
  } | (cd "$top" && perl -0ne 'chomp; print "$_\0" if !m{/$} && lstat') | LC_ALL=C sort -zu > "$tmp"
  { old=$(on "$1" '
      set -e
      if [ ! -e "$1" ]; then
        for other in $(ls -t "${2%/*/*}"/*/"${2##*/}" 2> /dev/null); do
          other=${other%.files}; other="$3/${other#"${2%/*/*}/"}"
          if [ -d "$other" ]; then echo "$other"; break; fi
        done
      fi
      mkdir -p "$1" "${2%/*}"; touch "$2"; cat > "$2.new"; cd "$1"
      LC_ALL=C comm -z -23 "$2" "$2.new" > "$2.old"
      xargs -0r rm -f -- < "$2.old"
      # and the folders that this leaves empty
      { xargs -0r dirname -z -- | sort -zu | grep -zvx "[.]" | xargs -0r rmdir -p --ignore-fail-on-non-empty --; } < "$2.old" 2> /dev/null || true
      rm -f "$2.old"
      # Until the copy is complete, both lists count.
      LC_ALL=C sort -zu -o "$2" "$2" "$2.new"' "$top" "$list" "$SESSIONS" < "$tmp") \
    && rsync -a ${old:+"--copy-dest=$old"} --from0 --files-from="$tmp" "$top/" "$1:$top/" \
    && on "$1" 'mv "$1.new" "$1"' "$list" < /dev/null; } || rc=$?
  rm -f "$tmp"
  [ "$rc" = 0 ] || die "could not copy $top to $1"
}

# Run on a runner, before a command that has to wait for its turn: says what it waits for.
QUEUE='
  lock=$1; shift
  [ -e "$lock" ] || : >> "$lock"
  if ! flock -n "$lock" true; then
    pid=$(lslocks -rno PID,INODE | awk -v i="$(stat -Lc %i "$lock")" "\$2 == i { print \$1; exit }")
    what=$(tr "\0" " " < "/proc/$pid/cmdline" 2> /dev/null | cut -c 1-120) || true
    echo "runner: waiting for another command to end${what:+: $what(in $(readlink "/proc/$pid/cwd"))}" >&2
  fi'

cmd_run() {
  local name="${1:-}" copy=1 queue=1 dir script fifo
  need_runner "$name"; shift
  while :; do
    case "${1:-}" in
      -n) copy=0; shift ;;
      --now) queue=0; shift ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  [ $# -gt 0 ] || usage
  find_clone
  dir=$PWD
  [ "$copy" = 0 ] || sync_clone "$name"
  [ $# -gt 1 ] || set -- bash -c "$1"

  # flock keeps the lock to itself (-o). Otherwise, a server that the command leaves behind would keep it too.
  if [ "$queue" = 1 ]; then set -- bash -c "$QUEUE"'; exec flock -o "$lock" "$@"' runner "$LOCK" "$@"; fi

  if [ -t 0 ] && [ -t 1 ]; then
    exec ssh -t "$name" "cd $(printf %q "$dir") && exec $(printf '%q ' "$@")"
  fi
  # Without a terminal, SSH leaves the command running when the connection ends, e.g. because an agent gave up on it.
  # So the runner watches its end of the connection, and stops the command when that closes.
  script='
    cd "$1" || exit 1; shift
    exec 3<&0
    setsid "$@" < /dev/null 3<&- & pid=$!
    { cat <&3; kill -- "-$pid"; sleep 5; kill -9 -- "-$pid"; } > /dev/null 2>&1 & watch=$!
    wait "$pid"; rc=$?
    kill "$watch" 2> /dev/null
    exit "$rc"'
  # ssh holds both ends of this pipe, so it stays open for exactly as long as ssh runs.
  fifo=$(mktemp -u); mkfifo -m 600 "$fifo"; exec 3<> "$fifo"; rm -f "$fifo"
  exec ssh -o BatchMode=yes "$name" "bash -c $(printf '%q ' "$script" runner "$dir" "$@")" <&3 3<&-
}

cmd_get() {
  local name="${1:-}" path full
  need_runner "$name"; shift
  [ $# -gt 0 ] || usage
  find_clone
  for path in "$@"; do
    full=$(realpath -ms -- "$path")
    case "$full" in
      "$top"/.git|"$top"/.git/*) die "not .git" ;;
      "$top"/*) ;;
      *) die "$path is not in $top" ;;
    esac
    mkdir -p "${full%/*}"
    rsync -a "$name:$full" "${full%/*}/"
  done
}

cmd_forward() {
  local name="${1:-}" port="${2:-}" here="${3:-${2:-}}"
  need_runner "$name"
  [[ "$port" =~ ^[0-9]+$ && "$here" =~ ^[0-9]+$ ]] || usage
  echo "localhost:$here here is port $port on $name, until this is stopped" >&2
  exec ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes -L "127.0.0.1:$here:localhost:$port" "$name"
}

# delete_copy <name> <folder> <its list>, and the session's folder if that was all
delete_copy() {
  on "$1" 'rm -rf -- "$1" "$2" "$2.new"; rmdir -- "${1%/*}" 2> /dev/null || true' "$2" "$3" < /dev/null
}

cmd_rm() {
  need_runner "${1:-}"
  find_clone
  delete_copy "$1" "$top" "$list"
}

cmd_prune() {
  local name="${1:-}" yes="${2:-}" root dir
  need_runner "$name"
  case "$yes" in ''|--yes) ;; *) usage ;; esac
  root="$SESSIONS/.runner/$(hostname)"
  on "$name" 'if [ -d "$1" ]; then find "$1" -name "*.files" -printf "%P\0"; fi' "$root" < /dev/null \
    | while IFS= read -r -d '' dir; do
        dir="$SESSIONS/${dir%.files}"
        [ ! -e "$dir" ] || continue
        if [ "$yes" = --yes ]; then
          delete_copy "$name" "$dir" "$root${dir#"$SESSIONS"}.files"
          echo "deleted $dir"
        else echo "would delete $dir"; fi
      done
}

# One line about the machine it runs on, separated by tabs
INFO='
  cpus=$(nproc)
  if read -r quota period 2> /dev/null < /sys/fs/cgroup/cpu.max && [ "$quota" != max ]; then
    cpus=$(awk -v q="$quota" -v p="$period" -v n="$cpus" "BEGIN { l = q / p; print (l < n ? l : n) }")
  fi
  mem=$(awk "/^MemTotal:/ { print \$2 * 1024 }" /proc/meminfo)
  limit=$(cat /sys/fs/cgroup/memory.max 2> /dev/null || echo max)
  if [ "$limit" != max ] && [ "$limit" -lt "$mem" ]; then mem=$limit; fi
  gpu=$(nvidia-smi --query-gpu=name --format=csv,noheader 2> /dev/null | head -n 1) || true
  [ -n "$gpu" ] || gpu=$(vulkaninfo --summary 2> /dev/null | sed -n "s/^[[:space:]]*deviceName[[:space:]]*= //p" | grep -v llvmpipe | head -n 1) || true
  queue=-
  if [ -e "$lock" ]; then if flock -n "$lock" true; then queue=free; else queue=busy; fi; fi
  printf "%s\t%s\t%sG\t%s\t%s\t%s\t%s\n" "$(dpkg --print-architecture)" "$cpus" "$((mem / 1073741824))" "${gpu:--}" \
    "$(cut -d " " -f 1 /proc/loadavg)" "$(df -h --output=avail /workspace/sessions | tail -n 1 | tr -d " ")" "$queue"'
INFO="lock=$LOCK; $INFO"

cmd_ls() {
  local name tmp
  tmp=$(mktemp -d)
  while IFS= read -r name; do
    { on "$name" "$INFO" < /dev/null > "$tmp/$name" 2> "$tmp/$name.error" || echo 'offline' > "$tmp/$name"; } &
  done < <(names)
  wait
  {
    printf 'NAME\tARCH\tCPUS\tMEMORY\tGPU\tLOAD\tFREE DISK\tQUEUE\n'
    printf '(here)\t%s\n' "$(bash -c "$INFO")"
    while IFS= read -r name; do printf '%s\t%s\n' "$name" "$(cat "$tmp/$name")"; done < <(names)
  } | column -t -s $'\t'
  while IFS= read -r name; do
    if grep -qx offline "$tmp/$name"; then echo "$name: $(grep . "$tmp/$name.error" | tail -n 1 | tr -d '\r')" >&2; fi
  done < <(names)
  rm -rf "$tmp"
  [ -n "$(names)" ] || echo "No runners are set up (RUNNERS)." >&2
}

cmd_key() {
  if [ ! -s "$KEY" ]; then
    mkdir -p -m 700 "${KEY%/*}"
    ssh-keygen -q -t ed25519 -N "" -C "runner@$(hostname)" -f "$KEY"
  fi
  cat "$KEY.pub"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  ls)      cmd_ls ;;
  run)     cmd_run "$@" ;;
  sync)    need_runner "${1:-}"; find_clone; sync_clone "$1" ;;
  get)     cmd_get "$@" ;;
  forward) cmd_forward "$@" ;;
  rm)      cmd_rm "$@" ;;
  prune)   cmd_prune "$@" ;;
  key)     cmd_key ;;
  *)       usage ;;
esac
