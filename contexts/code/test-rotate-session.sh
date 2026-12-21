#!/bin/bash
# Test for rotate-session.sh with a stub `claude` and a throwaway config dir: the successor gets the old job's
# saved options and a prompt naming the handover, and the boot list swaps the old id for the new one, comments kept.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/cfg/jobs/a1b2c3d4" "$T/bin" "$T/cwd"
printf '{"cwd":"%s","respawnFlags":["--remote-control","--name","Slip Angle Orchestrator","--model","opus"]}' "$T/cwd" \
    > "$T/cfg/jobs/a1b2c3d4/state.json"
printf '# boot list\na1b2c3d4   # Slip Angle Orchestrator\nffff0000   # other\n' > "$T/cfg/rc-autoresume.list"
echo handover > "$T/h.md"
cat > "$T/bin/claude" <<'S'
#!/bin/bash
printf '%s\n' "$PWD" "$@" > "$STUB_ARGS"; echo "backgrounded · 9e8d7c6b · x"
S
chmod +x "$T/bin/claude"
fail() { echo "FAIL: $1"; exit 1; }
out=$(PATH="$T/bin:$PATH" STUB_ARGS="$T/args" CLAUDE_CONFIG_DIR="$T/cfg" "$HERE/rotate-session.sh" a1b2c3d4 "Read $T/h.md, then claude stop a1b2c3d4")
[ "$(tail -1 <<<"$out")" = 9e8d7c6b ] || fail "new id printed: $out"
grep -qx "$T/cwd" "$T/args" || fail "started in the old job's folder"
grep -qx -- --remote-control "$T/args" && grep -qx "Slip Angle Orchestrator" "$T/args" || fail "the old job's options"
grep -q "$T/h.md" "$T/args" && grep -q 'claude stop a1b2c3d4' "$T/args" || fail "the first prompt passed as given"
grep -q '^9e8d7c6b   # Slip Angle Orchestrator$' "$T/cfg/rc-autoresume.list" || fail "boot list: new id on the old line"
grep -q '^a1b2c3d4' "$T/cfg/rc-autoresume.list" && fail "boot list: old id gone"
grep -q '^# boot list$' "$T/cfg/rc-autoresume.list" && grep -q '^ffff0000' "$T/cfg/rc-autoresume.list" || fail "other lines kept"
CLAUDE_CONFIG_DIR="$T/cfg" "$HERE/rotate-session.sh" deadbeef "x" >/dev/null 2>&1 && fail "an id not on the list is refused"
mkdir -p "$T/other"; printf 'a1b2c3d4   # x\n' > "$T/cfg/rc-autoresume.list"
PATH="$T/bin:$PATH" STUB_ARGS="$T/args" CLAUDE_CONFIG_DIR="$T/cfg" "$HERE/rotate-session.sh" a1b2c3d4 "p" --cwd "$T/other" >/dev/null || fail "--cwd run"
grep -qx "$T/other" "$T/args" || fail "--cwd starts the successor there"
echo "rotate-session: 9 checks ok"
