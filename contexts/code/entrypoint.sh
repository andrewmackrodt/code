#!/usr/bin/env bash
# Container entrypoint: the Claude Code and Codex Remote Control hosts, the OpenCode server, Orca and/or an SSH server.
# Self-contained: needs nothing from the home volume besides login state.
#
# Started as root (under tini, from the Dockerfile ENTRYPOINT) it does the root-only setup and becomes
# supervisord, which runs the services (supervisord.conf) and starts them again when they exit. The
# claude, codex, opencode and orca services are this same script, as the dev user, with an argument:
#   entrypoint.sh claude                 Remote Control host (revives the kept sessions first, once per boot)
#   entrypoint.sh codex                  Codex's Remote Control daemon, for the ChatGPT apps
#   entrypoint.sh opencode               OpenCode server
#   entrypoint.sh orca                   Orca server, for browsers
#   entrypoint.sh autoresume [--dry-run] only the resume step (by hand: bash -l entrypoint.sh autoresume)
#
# Env: ENABLE_CLAUDE=1 ENABLE_CODEX=1 ENABLE_OPENCODE=1 ENABLE_ORCA=1 ENABLE_SSH=1  what to start, in any
#                       combination (SSH: key login only, as dev). None of them: exit with an error, as nothing could
#                       reach the container.
#      ENABLE_PODMAN=1  start Podman's Docker-compatible API socket (the podman command needs no service)
#      HOUSEKEEPING=off  don't run the daily clean-up (housekeeping.sh); default on
#      ENABLE_DOCKER=1  start an inner dockerd (Sysbox runtime or a privileged container only)
#      RC_SSH_AUTHORIZED_KEYS  public keys allowed to log in as dev, separated by ";" or newlines (added to
#                       ~/.ssh/authorized_keys, which also works; neither = nobody can log in)
#      ORCA_AUTO_PAIR_URL  the https address of Orca behind a login of your own: lets browsers in without a pairing link
#      RUNNERS          other machines for the runner command: "name=host[:port]", separated by ";" or newlines
#      OPENCODE_DIR OPENCODE_PORT OPENCODE_CORS  (defaults /workspace, 4096, none)
#      OPENCODE_SERVER_PASSWORD  password for the user "opencode" (default: random at every start, logged)
#      RC_DIR RC_NAME RC_SPAWN RC_CAPACITY RC_PERMISSION_MODE  (Claude host)
#      RC_SKIP_STARTUP_SESSION=1  no empty session at each start of the Claude host; it then archives its sessions
#                       when it stops, so a restart doesn't bring them back (only the keep-list below does)
#      RC_AUTORESUME=0  skip the resume step
#      RC_AUTORESUME_SESSIONS  ids to resume (else ~/.claude/rc-autoresume.list)
#      RC_CLAUDE_MD_OVERWRITE=1  replace the agents' instructions (~/.claude/CLAUDE.md, ~/.codex/AGENTS.md,
#                       ~/.gemini/AGENTS.md) from the image on every boot (default: only seed them when missing)
#      RC_LOG           file for the host TUI output (default /var/log/claude-rc.log)
set -u

RC_USER="${RC_USER:-dev}"
RC_HOME="${RC_HOME:-/home/$RC_USER}"

enabled() { case "${1:-}" in 1|true|yes|on) return 0;; *) return 1;; esac; }
if [ "$(id -u)" = 0 ]; then
  # Root here is NOT host root under rootless Podman or Sysbox, which run this container in a user namespace. It is
  # under Docker's own runtime, with only Docker's default capabilities. The agents always run as dev.
  if ! enabled "${ENABLE_CLAUDE:-}" && ! enabled "${ENABLE_CODEX:-}" && ! enabled "${ENABLE_OPENCODE:-}" \
     && ! enabled "${ENABLE_ORCA:-}" && ! enabled "${ENABLE_SSH:-}"; then
    echo "ERROR: nothing to start: set at least one of ENABLE_CLAUDE=1, ENABLE_CODEX=1, ENABLE_OPENCODE=1, ENABLE_ORCA=1" \
         "and ENABLE_SSH=1" >&2
    sleep 5   # a restart policy would otherwise spin
    exit 1
  fi

  # Runtime directory for the dev user (/run is a tmpfs): the inner rootless Podman keeps its state here.
  RC_UID=$(id -u "$RC_USER")
  install -d -m 755 /run/user && install -d -o "$RC_USER" -g "$RC_USER" -m 700 "/run/user/$RC_UID"

  # SSH server. Host keys live in the /etc/ssh/keys volume, so they survive a rebuild.
  if enabled "${ENABLE_SSH:-}"; then
    install -d -m 755 /run/sshd /etc/ssh/authorized_keys.d
    [ -s /etc/ssh/keys/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N "" -C "" -f /etc/ssh/keys/ssh_host_ed25519_key
    # one key per line, or several on one line separated by ";"
    printf '%s\n' "${RC_SSH_AUTHORIZED_KEYS:-}" | tr ';' '\n' | sed 's/^[[:space:]]*//; /^$/d' > "/etc/ssh/authorized_keys.d/$RC_USER"
    chmod 644 "/etc/ssh/authorized_keys.d/$RC_USER"

    # sshd does not pass the container's environment on, so give its sessions the variables they need.
    ssh_env="XDG_RUNTIME_DIR=/run/user/$RC_UID"
    for name in PATH TZ PLAYWRIGHT_BROWSERS_PATH RUSTUP_HOME JAVA_HOME ANDROID_HOME ANDROID_NDK_HOME NDK_HOME \
                CC_aarch64_linux_android AR_aarch64_linux_android AGY_CLI_DISABLE_AUTO_UPDATE; do
      [ -z "${!name:-}" ] || ssh_env="$ssh_env $name=${!name}"
    done
    echo "SetEnv $ssh_env" > /etc/ssh/sshd_config.d/20-env.conf
  fi

  # Runners: each becomes an SSH host, which both ssh and the runner command use.
  runners=/etc/ssh/ssh_config.d/20-runners.conf
  printf '%s\n' "${RUNNERS:-}" | tr ';' '\n' | sed 's/[[:space:]]//g; /^$/d' | while IFS= read -r entry; do
    if [[ ! "$entry" =~ ^([A-Za-z0-9][A-Za-z0-9._-]*)=([A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(:([0-9]+))?$ ]]; then
      echo "RUNNERS: ignoring '$entry': it has to be name=host or name=host:port" >&2; continue
    fi
    host="${BASH_REMATCH[2]#[}"
    # Only these keys are offered, and no agent or port of this container is made available to the runner. Its host key
    # is accepted the first time, and has to stay the same after that.
    printf 'Host %s\n  HostName %s\n  Port %s\n' "${BASH_REMATCH[1]}" "${host%]}" "${BASH_REMATCH[4]:-2222}"
    printf '  %s\n' "User $RC_USER" "IdentityFile ~/.ssh/id_ed25519_runner" "IdentitiesOnly yes" "ForwardAgent no" \
      "StrictHostKeyChecking accept-new" "UserKnownHostsFile ~/.ssh/known_hosts_runners" \
      "ConnectTimeout 8" "ServerAliveInterval 30"
  done > "$runners"
  chmod 644 "$runners"
  if [ ! -s "$runners" ]; then rm -f "$runners"
  else   # make the key now, so that it can be shown before the first connection
    setpriv --reuid "$RC_USER" --regid "$RC_USER" --init-groups env HOME="$RC_HOME" USER="$RC_USER" runner key > /dev/null
  fi

  # ROCm finds AMD GPUs through this folder, which Sysbox can't mount here itself (docker-compose.sysbox-amd.yml).
  if [ -d /host-kfd ]; then
    mount --bind /host-kfd /sys/devices/virtual/kfd || echo "could not mount /sys/devices/virtual/kfd: ROCm won't find the GPU" >&2
  fi

  # A tmpfs on /tmp hides the folder that the image made for OpenCode.
  install -d -o "$RC_USER" -g "$RC_USER" /tmp/opencode

  # Claude Code has its main settings file next to its folder instead of in it. Keep it in the folder, which is a volume.
  # A plain file here is from before that, or something replaced the link: it is the one that was in use, so it wins.
  if [ -f "$RC_HOME/.claude.json" ] && [ ! -L "$RC_HOME/.claude.json" ]; then
    mv -b "$RC_HOME/.claude.json" "$RC_HOME/.claude/.claude.json"
  fi
  ln -sfn .claude/.claude.json "$RC_HOME/.claude.json" && chown -h "$RC_USER:$RC_USER" "$RC_HOME/.claude.json"

  # Seed the workspace instructions into the home volume where they are missing. With
  # RC_CLAUDE_MD_OVERWRITE=1 the image copy replaces the home copies on every boot.
  # .claude: Claude Code, and OpenCode unless ~/.config/opencode/AGENTS.md exists. .codex: Codex. .gemini: Antigravity.
  if [ -f /etc/claude-workspace/CLAUDE.md ]; then
    for file in .claude/CLAUDE.md .codex/AGENTS.md .gemini/AGENTS.md; do
      if [ ! -e "$RC_HOME/$file" ] || [ "${RC_CLAUDE_MD_OVERWRITE:-0}" = 1 ]; then
        install -d -o "$RC_USER" -g "$RC_USER" "$RC_HOME/${file%/*}"
        install -o "$RC_USER" -g "$RC_USER" -m 644 /etc/claude-workspace/CLAUDE.md "$RC_HOME/$file"
      fi
    done
  fi

  # Bypass mode otherwise asks for a one-time confirmation that nobody can answer here.
  if enabled "${ENABLE_CLAUDE:-}" && [ "${RC_PERMISSION_MODE:-acceptEdits}" = "bypassPermissions" ] && [ ! -f "$RC_HOME/.claude/settings.json" ]; then
    install -d -o "$RC_USER" -g "$RC_USER" "$RC_HOME/.claude"
    printf '{\n  "skipDangerousModePermissionPrompt": true\n}\n' > "$RC_HOME/.claude/settings.json"
    chown "$RC_USER:$RC_USER" "$RC_HOME/.claude/settings.json"
  fi

  # Log file for the host TUI (written by the dev phase, see RC_LOG below).
  touch "${RC_LOG:-/var/log/claude-rc.log}" && chown "$RC_USER:$RC_USER" "${RC_LOG:-/var/log/claude-rc.log}"

  # Once, before the services: two of them writing ~/.gitconfig at the same time would collide.
  setpriv --reuid "$RC_USER" --regid "$RC_USER" --init-groups env HOME="$RC_HOME" USER="$RC_USER" bash "$0" gitsetup

  # Orca keeps its projects and worktrees in ~/orca. Put that next to the sessions, in their volume.
  # A dot folder, so that the session command leaves it alone.
  if enabled "${ENABLE_ORCA:-}" && [ ! -e "$RC_HOME/orca" ] && [ ! -L "$RC_HOME/orca" ]; then
    ln -s /workspace/sessions/.orca "$RC_HOME/orca" && chown -h "$RC_USER:$RC_USER" "$RC_HOME/orca"
  fi

  sv() { if enabled "${1:-}"; then echo true; else echo false; fi; }
  export RC_USER RC_HOME RC_RUNTIME="/run/user/$RC_UID"
  export SV_CLAUDE=$(sv "${ENABLE_CLAUDE:-}") SV_CODEX=$(sv "${ENABLE_CODEX:-}") SV_OPENCODE=$(sv "${ENABLE_OPENCODE:-}") SV_ORCA=$(sv "${ENABLE_ORCA:-}") SV_SSH=$(sv "${ENABLE_SSH:-}")
  # With automatic pairing, orca-autopair.js takes Orca's port and one for phones. Orca gets one that only this container
  # can reach.
  export SV_ORCA_AUTOPAIR=false ORCA_INTERNAL_PORT=
  if [ "$SV_ORCA" = true ] && [ -n "${ORCA_AUTO_PAIR_URL:-}" ]; then
    if [[ "$ORCA_AUTO_PAIR_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]]; then SV_ORCA_AUTOPAIR=true ORCA_INTERNAL_PORT=6767
    else echo "ORCA_AUTO_PAIR_URL: ignoring '$ORCA_AUTO_PAIR_URL': it has to be like https://orca.example.com" >&2; fi
  fi
  export SV_PODMAN=$(sv "${ENABLE_PODMAN:-}") SV_DOCKER=$(sv "${ENABLE_DOCKER:-}")
  # on unless HOUSEKEEPING says off
  case "${HOUSEKEEPING:-on}" in 0|off|false|no) SV_HOUSEKEEPING=false;; *) SV_HOUSEKEEPING=true;; esac
  export SV_HOUSEKEEPING
  echo "services: claude=$SV_CLAUDE codex=$SV_CODEX opencode=$SV_OPENCODE orca=$SV_ORCA ssh=$SV_SSH podman-api=$SV_PODMAN docker=$SV_DOCKER housekeeping=$SV_HOUSEKEEPING"
  exec supervisord -c /etc/supervisor/supervisord.conf
fi

[ -z "${GH_TOKEN:-}" ] && unset GH_TOKEN
# Git identity + GitHub credentials, shared by every session (state lives in the home volume).
git_setup() {
  [ -n "${GIT_USER_NAME:-}" ]  && git config --global user.name  "$GIT_USER_NAME"
  [ -n "${GIT_USER_EMAIL:-}" ] && git config --global user.email "$GIT_USER_EMAIL"
  git config --global --replace-all credential.https://github.com.helper ""
  git config --global --add credential.https://github.com.helper "!gh auth git-credential"
}

# Revive the Remote Control sessions named in a keep-list, and only those.
# The host loop below only respawns sessions it created itself; everything else
# (REPL-origin and `claude --bg` sessions) must be resumed from its local state.
#
# Why a keep-list: scanning every transcript with a "bridge-session" record revived
# sessions deleted on claude.ai and long-finished ones, and each resume that hit an
# existing background job made the CLI fork a copy (new local id + new claude.ai id),
# either because flags were passed ("keeps its own saved options") or because a stale
# sessions/<pid>.json pointed at a pid reused by another process ("already running").
# The copies carried their own bridge-session records, so the set doubled every boot.
#
# Keep-list: RC_AUTORESUME_SESSIONS (space/comma separated), else one id per line in
# $CLAUDE_CONFIG_DIR/rc-autoresume.list (# comments). An id is a claude.ai id
# (session_... or cse_...), a local session UUID, or its 8-char short id. No list or
# an empty one: nothing is resumed.
# Background jobs (jobs/<short>/state.json) are resumed with NO flags, which continues
# the job itself under its saved options and claude.ai id. Flags are passed only to
# REPL-origin transcripts that are not background jobs.
# Idempotent: skips sessions with a live process (pid alive AND same start time).
rc_autoresume() {
  local dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  local cdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" log list ids want id f pid dir short
  log="$cdir/rc-autoresume.log"
  rclog() { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$log"; }
  [ -d "$cdir/projects" ] || return 0

  list="$cdir/rc-autoresume.list"
  if [ -n "${RC_AUTORESUME_SESSIONS:-}" ]; then
    ids=$(printf '%s\n' "$RC_AUTORESUME_SESSIONS" | tr ', ' '\n\n')
  elif [ -f "$list" ]; then
    ids=$(sed 's/#.*//' "$list")
  else
    rclog "no keep-list ($list or RC_AUTORESUME_SESSIONS); nothing resumed"; return 0
  fi
  ids=$(printf '%s\n' "$ids" | tr -d ' \t\r' | grep -v '^$')
  [ -n "$ids" ] || { rclog "keep-list is empty; nothing resumed"; return 0; }

  # A record is live only if its pid exists and started when the record says it did.
  rc_live_record() {
    local pid ps
    pid=$(basename "$1" .json)
    ps=$(sed -n 's/.*"procStart":"\([0-9]*\)".*/\1/p' "$1")
    [ -n "$ps" ] && [ -r "/proc/$pid/stat" ] && [ "$(awk '{print $22}' "/proc/$pid/stat")" = "$ps" ]
  }
  # Move stale process records aside so the CLI does not mistake a reused pid for
  # the session still running and fork a copy instead of continuing it.
  if [ "$dry" = 0 ]; then
    for f in "$cdir"/sessions/*.json; do
      [ -f "$f" ] || continue
      rc_live_record "$f" && continue
      mkdir -p "$cdir/sessions/stale" && mv -f "$f" "${f%.json}".*.key "$cdir/sessions/stale/" 2>/dev/null
    done
  fi

  for want in $ids; do
    # Prints "<local session id>\t<cwd>" for the newest match, nothing if none.
    read -r id dir < <(python3 -I - "$cdir" "$want" <<'PYEOF'
import glob, json, os, re, sys
cdir, want = sys.argv[1], sys.argv[2]
def load(p):
    try: return json.load(open(p))
    except Exception: return {}
m = re.fullmatch(r'(?:session_|cse_)(\w+)', want)
hits = []  # (mtime, local session id, cwd or None)
if m:
    suf = m.group(1)
    match = lambda b: isinstance(b, str) and re.fullmatch(r'(?:session_|cse_)' + re.escape(suf), b)
    for p in glob.glob(f'{cdir}/jobs/*/state.json') + glob.glob(f'{cdir}/sessions/*.json'):
        d = load(p)
        if match(d.get('bridgeSessionId')) and d.get('sessionId'):
            hits.append((os.path.getmtime(p), d['sessionId'], d.get('cwd')))
    if not hits:  # REPL-origin: only the transcript knows its claude.ai id
        for p in glob.glob(f'{cdir}/projects/*/*.jsonl'):
            with open(p, errors='replace') as fh:
                if any(f'"bridgeSessionId":"{b}_{suf}"' in l for l in fh for b in ('session', 'cse')):
                    hits.append((os.path.getmtime(p), os.path.basename(p)[:-6], None))
elif re.fullmatch(r'[0-9a-f]{8}(-[0-9a-f-]{27})?', want):
    for p in glob.glob(f'{cdir}/projects/*/{want}*.jsonl'):
        hits.append((os.path.getmtime(p), os.path.basename(p)[:-6], None))
if hits:
    _, sid, cwd = max(hits)
    job = load(f'{cdir}/jobs/{sid[:8]}/state.json')
    cwd = job.get('cwd') or cwd
    if not cwd:  # first cwd recorded in the session's own project transcript
        for p in sorted(glob.glob(f'{cdir}/projects/*/{sid}.jsonl'), key=os.path.getmtime, reverse=True):
            with open(p, errors='replace') as fh:
                cwd = next((m.group(1) for l in fh for m in [re.search(r'"cwd":"([^"]*)"', l)] if m), None)
            if cwd: break
    print(f'{sid}\t{cwd or ""}')
PYEOF
)
    if [ -z "$id" ]; then rclog "skip $want: no local session found"; continue; fi
    short=${id:0:8}
    pid=""
    for f in "$cdir"/sessions/*.json; do
      [ -f "$f" ] && grep -q "\"sessionId\":\"$id\"" "$f" && rc_live_record "$f" && { pid=$(basename "$f" .json); break; }
    done
    if [ -n "$pid" ]; then rclog "skip $want ($id): already running (pid $pid)"; continue; fi
    [ -d "${dir:-/nonexistent}" ] || dir="${RC_DIR:-/workspace}"
    if [ -f "$cdir/jobs/$short/state.json" ]; then
      set -- claude --bg --resume "$id"          # continues the job itself, saved options
    else
      set -- claude --bg --resume "$id" --remote-control \
        --permission-mode "${RC_PERMISSION_MODE:-acceptEdits}"
    fi
    if [ "$dry" = 1 ]; then rclog "would resume $want ($id) in $dir: $*"; continue; fi
    rclog "resuming $want ($id) in $dir: $*"
    ( cd "$dir" && "$@" 2>&1 | tr -d '\033' | head -1 | tee -a "$log" )
  done
}

if [ "${1:-}" = "autoresume" ]; then
  rc_autoresume "${2:-}"; exit $?
fi

# The host draws a full-screen TUI. Run it on its own pseudo-terminal (script) and
# keep that output in a file, so the container log (podman logs or docker logs) only gets
# plain one-line status messages instead of clear-screen escape codes.
claude_host() {
  local rc
  RC_LOG="${RC_LOG:-/var/log/claude-rc.log}"
  [ -w "$RC_LOG" ] || [ -w "$(dirname "$RC_LOG")" ] || RC_LOG="$HOME/.claude/claude-rc.log"
  cd "${RC_DIR:-/workspace}" || exit 1
  # Once per boot (/run is a tmpfs), not at every restart of this service.
  export RC_AUTORESUME_DONE=1   # tells an older ~/.profile hook, if present, not to repeat this
  if [ "${RC_AUTORESUME:-1}" = 1 ] && [ ! -e "$XDG_RUNTIME_DIR/rc-autoresumed" ]; then
    : > "$XDG_RUNTIME_DIR/rc-autoresumed"; rc_autoresume
  fi
  # Without it, every start makes one empty session in the directory. With it, Claude Code archives the server's sessions
  # when it stops, so the next start has none to bring back.
  local startup=""
  ! enabled "${RC_SKIP_STARTUP_SESSION:-}" || startup=" --no-create-session-in-dir"
  echo "starting claude remote-control (name=${RC_NAME:-claude-dev}, spawn=${RC_SPAWN:-same-dir}${startup:+, no startup session}); TUI output: $RC_LOG"
  # There is no consent flag, so answer the "Enable Remote Control? (y/n)" prompt via stdin.
  # The log is truncated on each (re)start so it cannot grow without bound.
  script -q -e -f -c "printf 'y\\n' | claude remote-control --name '${RC_NAME:-claude-dev}' \
      --spawn '${RC_SPAWN:-same-dir}' --capacity '${RC_CAPACITY:-8}' \
      --permission-mode '${RC_PERMISSION_MODE:-acceptEdits}'$startup" "$RC_LOG" </dev/null >/dev/null 2>&1 & sp=$!
  trap 'kill -TERM "$sp" 2>/dev/null; wait "$sp"; exit 0' TERM INT
  wait "$sp"; rc=$?
  echo "claude remote-control exited (rc=$rc); last lines:"
  tail -n 5 "$RC_LOG" | sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\x1b\][^\x07]*\x07//g; s/\r//g' | grep -v '^[[:space:]]*$' | tail -n 3
  echo "retrying in 30s"
  sleep 30 & sp=$!; wait "$sp"
  exit "$rc"
}

# Codex's Remote Control, which lets the ChatGPT desktop and mobile apps start and continue Codex chats here.
# `codex remote-control start` launches Codex's own app-server daemon, detached, and returns: it is idempotent, and
# `pair` reaches the daemon through its socket in ~/.codex (a --no-daemon server listens elsewhere, out of pair's reach).
# So this service starts it, stays as long as the daemon runs, and stops it when supervisord stops the service.
codex_host() {
  local engine=podman; [ ! -e /.dockerenv ] || engine=docker
  cd /workspace || exit 1
  echo "starting codex remote-control; to pair a ChatGPT app: $engine exec -u $USER <container> codex remote-control pair"
  trap 'codex remote-control stop; exit 0' TERM INT
  if ! codex remote-control start; then
    echo "codex remote-control start failed; is Codex logged in (codex login --device-auth)? retrying in 30s"
    sleep 30 & wait $!; exit 1
  fi
  # The daemon's command line, from Codex's source: <codex binary> app-server --remote-control --listen unix:// ...
  while pgrep -u "$USER" -f 'app-server --remote-control' > /dev/null; do
    sleep 30 & wait $!
  done
  echo "the codex remote-control daemon is not running (see ~/.codex/app-server-daemon/daemon.stderr.log); starting it again in 30s"
  sleep 30 & wait $!
  exit 1
}

opencode_server() {
  cd "${OPENCODE_DIR:-/workspace}" || exit 1
  [ -n "${OPENCODE_SERVER_PASSWORD:-}" ] || echo "OPENCODE_SERVER_PASSWORD is empty: OpenCode generates a password and prints it below"
  echo "starting opencode serve on port ${OPENCODE_PORT:-4096}"
  exec opencode serve --hostname 0.0.0.0 --port "${OPENCODE_PORT:-4096}" ${OPENCODE_CORS:+--cors "$OPENCODE_CORS"}
}

orca_server() {
  # By its full path: this runs in a login shell, and ~/.config/orca/cli/bin, which Orca fills with launchers of its
  # own, may be ahead of it in PATH. Those can't start a server ("isn't running from an installed Orca app").
  local profile="$HOME/.config/orca" orca=/usr/local/bin/orca-ide
  if [ ! -x "$orca" ]; then
    echo "Orca is not in this image: build it again with ENABLE_ORCA=1 in .env"
    sleep 300 & wait $!; exit 1
  fi
  mkdir -p /workspace/sessions/.orca
  # Orca's first start takes its settings from this file. Later ones don't read it, so changes made in Orca stay.
  #   claudeOAuthUsageEnabled  it would ask Anthropic for your usage itself, with Claude Code's login. Without that, it
  #                            shows what Claude Code reports.
  #   agentPermissionDefault   "auto", as for Remote Control. Orca's own default skips all permission checks. The two
  #                            settings after it are needed for this to be used.
  if [ ! -e "$profile/profiles" ] && [ ! -e "$profile/orca-data.json" ]; then
    mkdir -p -m 700 "$profile"
    echo '{"settings":{"claudeOAuthUsageEnabled":false,"agentPermissionDefault":"auto","agentYoloDefaultsMigrated":true,"agentDefaultArgs":{}}}' \
      > "$profile/orca-data.json"
  fi
  export ORCA_TELEMETRY_DISABLED=1
  local bind=0.0.0.0 port=6768
  if [ -n "${ORCA_INTERNAL_PORT:-}" ]; then bind=127.0.0.1 port=$ORCA_INTERNAL_PORT; fi
  # Without --no-pairing, every start would print a link in the log that gives access to Orca.
  local engine=podman; [ ! -e /.dockerenv ] || engine=docker
  echo "starting orca on port $port; for a link to open it: $engine exec -u $USER <container> orca-ide pair --address localhost"
  cd /workspace && exec "$orca" serve --bind "$bind" --port "$port" --no-pairing
}

export TERM="${TERM:-xterm-256color}"
case "${1:-}" in
  claude)   claude_host;;
  codex)    codex_host;;
  opencode) opencode_server;;
  orca)     orca_server;;
  gitsetup) git_setup;;
  *) echo "usage: entrypoint.sh claude|codex|opencode|orca|autoresume [--dry-run] (as root, with no argument: start everything)" >&2; exit 2;;
esac
