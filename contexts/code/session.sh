#!/usr/bin/env bash
# session: one independent clone per agent session, in /workspace/sessions/<id>/<repo>.
# Clones are made from a local copy of each repository in sessions/.cache, which is updated first, so only
# new commits are downloaded. The cache is safe to delete: no session depends on it.
set -euo pipefail

SESSIONS="${SESSIONS_ROOT:-/workspace/sessions}"
CACHE="$SESSIONS/.cache"

usage() {
  cat >&2 <<'USAGE'
usage:
  session new <repo> [ref] [id]   fresh clone, on a new branch agent/<id>; prints its path
                                  <repo> = owner/name on GitHub, or a git URL
                                  [ref]  = branch, tag or commit to start from (default: the default branch)
  session ls                      list sessions: id, repository, branch, age, unsaved work
  session rm <id> [-f]            delete a session; refuses to lose unsaved work without -f
  session prune [--older-than <days>] [--yes]
                                  delete sessions without unsaved work that were not used for <days>
                                  (default 7) and that no process is using; only lists them without --yes
USAGE
  exit 2
}

die() { echo "session: $*" >&2; exit 1; }

# An id is one folder name that doesn't start with a dot (".cache", "..").
valid_id() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; }

# Never update a clone's index just by looking at it: its age is used by prune.
git_ro() { GIT_OPTIONAL_LOCKS=0 git -C "$@"; }

# clones <id>: the repositories in a session
clones() {
  local d
  for d in "$SESSIONS/$1"/*/; do
    if [ -e "${d}.git" ]; then printf '%s\n' "${d%/}"; fi
  done
}

# unsaved <id>: what deleting the session would lose, empty if nothing. Anything unreadable counts.
unsaved() {
  local d n head out="" other
  while IFS= read -r d; do
    if ! n=$(git_ro "$d" status --porcelain 2>/dev/null); then out+=", unreadable clone"; continue; fi
    [ -z "$n" ] || out+=", uncommitted changes"
    # commits on any local branch, or a detached HEAD, that origin doesn't have
    head=HEAD; git_ro "$d" rev-parse -q --verify HEAD >/dev/null || head=--branches   # no commit yet
    if ! n=$(git_ro "$d" rev-list --count --branches "$head" --not --remotes --tags 2>/dev/null); then out+=", unreadable clone"
    elif [ "$n" != 0 ]; then out+=", $n unpushed"; fi
    if git_ro "$d" rev-parse -q --verify refs/stash >/dev/null; then out+=", stash"; fi
  done < <(clones "$1")
  other=$(find "$SESSIONS/$1" -mindepth 1 -maxdepth 1 ! -exec test -e '{}/.git' \; -print -quit)
  [ -z "$other" ] || out+=", other files"
  printf '%s' "${out#, }"
}

# age_days <id>: days since the session was created or git last changed something in it
age_days() {
  local newest
  newest=$( { stat -c %Y "$SESSIONS/$1"
              while IFS= read -r d; do
                stat -c %Y "$d" "$d/.git" "$d/.git/index" "$d/.git/logs/HEAD" 2>/dev/null || true
              done < <(clones "$1"); } | sort -n | tail -n 1)
  echo $(( ($(date +%s) - newest) / 86400 ))
}

# in_use <id>: whether a process has its working directory in the session
in_use() {
  local p cwd
  for p in /proc/[0-9]*/cwd; do
    cwd=$(readlink "$p" 2>/dev/null) || continue
    case "$cwd/" in "$SESSIONS/$1"/*) return 0;; esac
  done
  return 1
}

ids() {
  local d
  for d in "$SESSIONS"/*/; do
    [ -d "$d" ] || continue
    d="${d%/}"; d="${d##*/}"
    if valid_id "$d"; then printf '%s\n' "$d"; fi
  done
}

# update_cache <url> <cache folder>: create or update the local copy (call it with the lock held)
update_cache() {
  local url="$1" cache="$2" head
  if [ ! -e "$cache/HEAD" ]; then
    git init -q --bare "$cache"
    git -C "$cache" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
  fi
  git -C "$cache" config remote.origin.url "$url"
  git -C "$cache" fetch -q --prune --tags --force origin
  head=$(git -C "$cache" ls-remote --symref origin HEAD | awk '$1 == "ref:" { print $2; exit }')
  if [ -n "$head" ]; then git -C "$cache" symbolic-ref HEAD "$head"; fi
}

cmd_new() {
  local spec="${1:-}" ref="${2:-}" id="${3:-}" url name key cache dest
  [ -n "$spec" ] || usage
  [ -n "$id" ] || id="$(date +%y%m%d-%H%M)-$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"
  valid_id "$id" || die "bad id '$id'"

  if [[ "$spec" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then url="https://github.com/${spec%.git}.git"; else url="$spec"; fi
  name="${url%/}"; name="${name%.git}"; name="${name##*[/:]}"
  valid_id "$name" || die "can't tell the repository name from '$spec'"
  [ ! -e "$SESSIONS/$id" ] || die "session $id already exists"

  # Cache folder: the URL without scheme and user, plus a checksum so that two URLs never share one
  key="${url#*://}"; key="${key#*@}"
  key="$(printf '%s' "${key%.git}" | tr -c 'A-Za-z0-9._-' '_')-$(printf '%s' "$url" | sha256sum | cut -c1-8)"
  cache="$CACHE/$key"
  mkdir -p "$CACHE"

  # From here on, a failure leaves no half-made session behind.
  trap 'rm -rf "${SESSIONS:?}/$new_id"' EXIT
  new_id="$id"
  mkdir "$SESSIONS/$id"
  dest="$SESSIONS/$id/$name"

  # The lock keeps two sessions from updating the same cache, and the cache unchanged while it is cloned.
  (
    flock 9
    update_cache "$url" "$cache"
    # Cloning a local path hardlinks .git/objects, so sessions share that storage. This is safe: git never
    # changes an object file, it only adds or replaces them. Working files are always real copies.
    git clone -q "$cache" "$dest"
  ) 9> "$cache.lock" >&2
  git -C "$dest" remote set-url origin "$url"

  if [ -z "$ref" ]; then
    git -C "$dest" checkout -q -b "agent/$id" >&2
  elif git -C "$dest" rev-parse -q --verify "refs/remotes/origin/$ref" >/dev/null; then
    git -C "$dest" checkout -q --no-track -b "agent/$id" "origin/$ref" >&2
  else
    git -C "$dest" rev-parse -q --verify "$ref^{commit}" >/dev/null || die "no branch, tag or commit '$ref' in $spec"
    git -C "$dest" checkout -q -b "agent/$id" "$ref" >&2
  fi
  trap - EXIT
  echo "$dest"
}

cmd_ls() {
  local id d state
  {
    printf 'ID\tREPO\tBRANCH\tAGE\tUNSAVED\n'
    while IFS= read -r id; do
      state=$(unsaved "$id")
      [ -n "$(clones "$id")" ] || printf '%s\t-\t-\t%sd\t%s\n' "$id" "$(age_days "$id")" "${state:--}"
      while IFS= read -r d; do
        printf '%s\t%s\t%s\t%sd\t%s\n' "$id" "${d##*/}" \
          "$(git_ro "$d" symbolic-ref -q --short HEAD 2>/dev/null || echo '(detached)')" "$(age_days "$id")" "${state:--}"
      done < <(clones "$id")
    done < <(ids)
  } | column -t -s $'\t'
}

cmd_rm() {
  local id="${1:-}" force="${2:-}" state
  [ -n "$id" ] || usage
  case "$force" in ''|-f) ;; *) usage;; esac
  valid_id "$id" || die "bad id '$id'"
  [ -d "$SESSIONS/$id" ] || die "no session $id"
  if [ "$force" != -f ]; then
    state=$(unsaved "$id")
    [ -z "$state" ] || die "$id has unsaved work: $state (use -f to delete it anyway)"
  fi
  rm -rf "${SESSIONS:?}/$id"
}

cmd_prune() {
  local days=7 yes=0 id age
  while [ $# -gt 0 ]; do
    case "$1" in
      --older-than) [ $# -ge 2 ] || usage; days="${2%d}"; shift;;
      --yes) yes=1;;
      *) usage;;
    esac
    shift
  done
  [[ "$days" =~ ^[0-9]+$ ]] || die "--older-than needs a number of days"
  while IFS= read -r id; do
    age=$(age_days "$id")
    [ "$age" -ge "$days" ] || continue
    if [ -n "$(unsaved "$id")" ] || in_use "$id"; then continue; fi
    if [ "$yes" = 1 ]; then rm -rf "${SESSIONS:?}/$id"; echo "deleted $id (${age}d)"
    else echo "would delete $id (${age}d)"; fi
  done < <(ids)
}

cmd="${1:-}"; shift || true
case "$cmd" in
  new)   cmd_new "$@";;
  ls)    cmd_ls;;
  rm)    cmd_rm "$@";;
  prune) cmd_prune "$@";;
  *)     usage;;
esac
