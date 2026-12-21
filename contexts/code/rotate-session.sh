#!/bin/bash
# Replaces a background Claude session with a fresh one that keeps its name and options, and moves it on the boot list.
#
#   rotate-session <old short id> <first prompt> [--cwd <dir>] [--dry-run]
#
# - The successor is a background session started in --cwd (default: the old job's folder; a trusted folder either
#   way, or claude refuses to start it), with the old job's saved options (its
#   jobs/<id>/state.json `respawnFlags`: --remote-control, --name, --model, --effort, --permission-mode), so it keeps the
#   session's name and is reachable from claude.ai the same way (with the user setting remoteControlAtStartup on).
# - The boot list the entrypoint's autoresume reads (~/.claude/rc-autoresume.list) has the old id's line rewritten with
#   the new id (temp file, then rename), every comment and other line kept; so a restart wakes the successor.
# - It does not stop the old session: the successor does (`claude stop <old>`), once it has taken over, which the
#   first prompt should ask for.
# Prints the new short id last. Exit: 0 started, 1 a step failed, 2 usage.
set -uo pipefail
OLD=${1:-} PROMPT=${2:-}; shift 2 2>/dev/null || true
DRY="" CWD_ARG=""
while [ $# -gt 0 ]; do case $1 in --dry-run) DRY=--dry-run ;; --cwd) CWD_ARG=${2:-}; shift ;; *) sed -n '2,13p' "$0"; exit 2 ;; esac; shift; done
[[ $OLD =~ ^[0-9a-f]{8}$ && -n $PROMPT ]] || { sed -n '2,13p' "$0"; exit 2; }
CDIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
STATE=$CDIR/jobs/$OLD/state.json
LIST=$CDIR/rc-autoresume.list
[ -f "$STATE" ] || { echo "rotate-session: no job state at $STATE" >&2; exit 1; }
grep -qE "^$OLD([[:space:]]|$)" "$LIST" 2>/dev/null || { echo "rotate-session: $OLD is not on the boot list $LIST" >&2; exit 1; }
mapfile -t FLAGS < <(python3 -I -c 'import json,sys; [print(f) for f in json.load(open(sys.argv[1]))["respawnFlags"]]' "$STATE") \
    || { echo "rotate-session: cannot read respawnFlags" >&2; exit 1; }
CWD=${CWD_ARG:-$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["cwd"])' "$STATE")} || exit 1
[ -d "$CWD" ] || { echo "rotate-session: no folder $CWD" >&2; exit 1; }
if [ "$DRY" = --dry-run ]; then
    printf 'would run in %s: claude --bg' "$CWD"; printf ' %q' "${FLAGS[@]}" "$PROMPT"; echo
    echo "would replace $OLD with <new id> in $LIST"; exit 0
fi
OUT=$(cd "$CWD" && claude --bg "${FLAGS[@]}" "$PROMPT" 2>&1) || { echo "rotate-session: claude --bg failed: $OUT" >&2; exit 1; }
NEW=$(grep -oE 'backgrounded · [0-9a-f]{8}' <<<"$OUT" | grep -oE '[0-9a-f]{8}$')
[ -n "$NEW" ] || { echo "rotate-session: no new id in: $OUT" >&2; exit 1; }
TMP=$LIST.tmp.$$
sed -E "s/^$OLD([[:space:]]|$)/$NEW\\1/" "$LIST" > "$TMP" && mv "$TMP" "$LIST" || { echo "rotate-session: boot list not updated" >&2; exit 1; }
grep -qE "^$NEW([[:space:]]|$)" "$LIST" || { echo "rotate-session: $NEW missing from $LIST" >&2; exit 1; }
echo "$NEW"
