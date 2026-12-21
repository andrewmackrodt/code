#!/usr/bin/env bash
# housekeeping: daily clean-up of what agents leave behind, independent of any agent session or account.
#   housekeeping [--dry-run]   one pass now (--dry-run only prints what it would do)
#   housekeeping --loop        what supervisord runs: first pass 10 minutes after start, then every 24 hours
# Steps: gzip old Claude transcripts, delete leaked top-level /tmp entries, prune unused container images and build cache.
# Never touches git clones or anything outside those paths, and always exits 0, so it can't fail the container.
# Log: ~/housekeeping.log (cut to its last lines when it grows past 1 MB). Env: HOUSEKEEPING=off turns the service off.

DRY=0 LOOP=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    --loop) LOOP=1 ;;
    *) echo "usage: housekeeping [--dry-run | --loop]" >&2; exit 0 ;;
  esac
done

LOG="${HOUSEKEEPING_LOG:-$HOME/housekeeping.log}"
PROJECTS="${HOUSEKEEPING_PROJECTS:-$HOME/.claude/projects}"
TMPDIR_TOP="${HOUSEKEEPING_TMP:-/tmp}"
CONTAINERS="$HOME/.local/share/containers"

log() { if [ "$DRY" = 1 ]; then echo "$*"; else echo "$*" >>"$LOG" 2>/dev/null; echo "$*"; fi; }
mb() { echo $(( ($1 < 0 ? 0 : $1) / 1048576 )); }
# Bytes used by the NUL-separated paths on stdin.
bytes() { xargs -0 -r du -sb --apparent-size 2>/dev/null | awk '{s += $1} END {print s + 0}'; }

step_transcripts() {
  [ -d "$PROJECTS" ] || { T_FREED=0; return; }
  local before after
  before=$(du -sb "$PROJECTS" 2>/dev/null | awk '{print $1 + 0}')
  local old
  old=$(find "$PROJECTS" -name '*.jsonl' -mmin +1440 -print0 2>/dev/null | bytes)
  if [ "$DRY" = 1 ]; then
    echo "would gzip: $(find "$PROJECTS" -name '*.jsonl' -mmin +1440 2>/dev/null | wc -l) transcripts, $(mb "$old") MB"
    T_FREED=0; return
  fi
  find "$PROJECTS" -name '*.jsonl' -mmin +1440 -print0 2>/dev/null | xargs -0 -r -n 50 -P 2 gzip -6 2>/dev/null
  after=$(du -sb "$PROJECTS" 2>/dev/null | awk '{print $1 + 0}')
  T_FREED=$(mb $((${before:-0} - ${after:-0})))
}

step_tmp() {
  [ -d "$TMPDIR_TOP" ] || { M_FREED=0; return; }
  local list before
  list=$(mktemp "${TMPDIR:-/tmp}/housekeeping.XXXXXX") || { M_FREED=0; return; }
  # Top level only, older than 3 hours, ours, and only the leak patterns.
  find "$TMPDIR_TOP" -mindepth 1 -maxdepth 1 -mmin +180 -user "$(id -un)" \( \
      \( -type d -regextype posix-extended -regex '.*/[A-Za-z0-9_-]{21}' \) \
      -o -name 'org.chromium.Chromium.*' -o -name 'tex-out-*' -o -name 'perfwin-*' -o -name 'blender_*' \
      -o -name 'w10dist' -o -name 'blender.crash.txt' \
      -o \( -type f \( -name '*.py' -o -name '*.mts' -o -name '*.ts' -o -name '*.log' -o -name '*.md' \) \) \
    \) -print0 2>/dev/null >"$list"
  before=$(bytes <"$list")
  if [ "$DRY" = 1 ]; then
    echo "would delete from $TMPDIR_TOP ($(mb "$before") MB):"
    tr '\0' '\n' <"$list" | sed 's/^/  /'
    M_FREED=0
  else
    xargs -0 -r rm -rf --one-file-system -- <"$list" 2>/dev/null
    M_FREED=$(mb "$before")
  fi
  rm -f "$list"
}

step_containers() {
  C_FREED=0
  command -v docker >/dev/null 2>&1 || { C_NOTE=" (no docker)"; return; }
  if [ "$DRY" = 1 ]; then
    echo "would run: docker builder prune -f; docker image prune -a -f --filter until=168h"
    return
  fi
  local before after
  before=$(du -sk "$CONTAINERS" 2>/dev/null | awk '{print $1 * 1024}')
  timeout 600 docker builder prune -f >/dev/null 2>&1
  timeout 600 docker image prune -a -f --filter until=168h >/dev/null 2>&1
  after=$(du -sk "$CONTAINERS" 2>/dev/null | awk '{print $1 * 1024}')
  C_FREED=$(mb $((${before:-0} - ${after:-0})))
}

run_once() {
  T_FREED=0 M_FREED=0 C_FREED=0 C_NOTE=""
  step_transcripts
  step_tmp
  step_containers
  local h w
  h=$(df -h --output=avail,pcent "$HOME" 2>/dev/null | tail -1 | xargs)
  w=$(df -h --output=avail,pcent /workspace 2>/dev/null | tail -1 | xargs)
  log "$(date -Is) housekeeping$([ "$DRY" = 1 ] && echo ' (dry run)'): gzip ${T_FREED} MB, tmp ${M_FREED} MB, containers ${C_FREED} MB${C_NOTE}; df home: ${h:-?}, /workspace: ${w:-?} (avail, used)"
}

trim_log() {
  [ -f "$LOG" ] && [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ] || return 0
  tail -n 2000 "$LOG" >"$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
}

pass() { ( run_once ) || true; trim_log; }

if [ "$LOOP" = 1 ]; then
  sleep 600
  while true; do
    pass
    sleep 86400
  done
fi
pass
exit 0
