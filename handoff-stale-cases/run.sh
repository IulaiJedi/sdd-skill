#!/usr/bin/env bash
# run.sh [папка-с-хуком]: случаи для handoff-stale.sh (Stop и PreCompact) на одноразовых репозиториях.
# Одна строка итога: `ok: handoff-stale N cases` или `FAIL: handoff-stale K of N cases wrong`
# и ниже неверные случаи. Код 0 / 1; 2 — папки с хуком нет.
# Сначала пишется случай и падает, потом правится хук.
# Основа набора — https://github.com/sensei-dagsmith/agent-kit (handoff-stale-cases/run.sh).
set -u
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null) GIT_CONFIG GIT_CONFIG_COUNT KIT_HANDOFF_THRESHOLD SDD_HANDOFF_THRESHOLD 2>/dev/null || true
CASES="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
if ! HOOKS="$(cd "${1:-$CASES/..}" 2>/dev/null && pwd)"; then
  echo "FAIL: hooks directory not found: ${1:-$CASES/..}"
  exit 2
fi
HOOK="$HOOKS/handoff-stale.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/handoff-stale-cases.XXXXXX")" || { echo "FAIL: handoff-stale mktemp"; exit 1; }
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
export GIT_CEILING_DIRECTORIES="$T"
n=0 bad=() k=0

repo() {  # <dir>: a fresh repository with one commit
  git init -q "$1" && git -C "$1" config user.name t && git -C "$1" config user.email t@t \
    && git -C "$1" config commit.gpgsign false
  echo 0 >"$1/f" && git -C "$1" add f && git -C "$1" commit -qm base
}
doc() {  # <repo> <name> <text>: write and commit docs/<name>
  mkdir -p "$1/docs" && printf '%b' "$3" >"$1/docs/$2" && git -C "$1" add "docs/$2" \
    && git -C "$1" commit -qm "doc $2"
}
work() {  # <repo> <count>: that many commits of other work
  local i
  for ((i = 0; i < $2; i++)); do
    k=$((k + 1)); echo "$k" >"$1/f" && git -C "$1" commit -qam "work $k"
  done
}
run() {  # <event> <cwd> [stop_hook_active]: sets out, rc
  local active="${3:-false}"
  out="$(printf '{"hook_event_name":"%s","cwd":"%s","stop_hook_active":%s}' "$1" "$2" "$active" | "$HOOK" 2>/dev/null)"
  rc=$?
}
expect() {  # <label> <silent|block|compact> [text the output must hold]
  n=$((n + 1))
  local why=""
  if [[ "$rc" != 0 ]]; then
    why="exit $rc"
  else
    case "$2" in
      silent) [[ -z "$out" ]] || why="spoke: ${out:0:140}" ;;
      block)
        python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["decision"]=="block" and d["reason"]' "$out" 2>/dev/null \
          || why="want a Stop block, got: ${out:0:140}" ;;
      compact)
        # PreCompact: stdout is plain text the compaction takes as instructions, not JSON
        if [[ -z "$out" ]] || python3 -I -c 'import json,sys; json.loads(sys.argv[1])' "$out" 2>/dev/null; then
          why="want plain text for the compaction, got: ${out:0:140}"
        fi ;;
    esac
  fi
  # У нас причина блокировки русская, а JSON отдаёт её как \uXXXX: текст ищется в разобранной причине.
  local text="$out"
  [[ "$2" == block && -z "$why" ]] && text="$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["reason"])' "$out" 2>/dev/null)"
  if [[ -z "$why" && -n "${3:-}" ]] && ! grep -qF -- "$3" <<<"$text"; then
    why="output lacks '$3': ${out:0:140}"
  fi
  [[ -z "$why" ]] || bad+=("$1: $why")
}

R="$T/r1"; repo "$R"; doc "$R" handoff-2026-01-01-a.md '# Handoff: a\n\nStatus: open\n'
work "$R" 2
run Stop "$R"; expect "2 commits behind (threshold 3): silent" silent
work "$R" 1
run Stop "$R"; expect "3 commits behind: Stop is blocked, the reason names the document" block "docs/handoff-2026-01-01-a.md"
run Stop "$R" true; expect "stop_hook_active: silent" silent
mkdir -p "$R/sub/deeper"
run Stop "$R/sub/deeper"; expect "cwd in a subdirectory: the repository root is found" block "3 коммит"
run PreCompact "$R"; expect "PreCompact: plain text for the compaction" compact "docs/handoff-2026-01-01-a.md"
KIT_HANDOFF_THRESHOLD=5 run Stop "$R"; expect "KIT_HANDOFF_THRESHOLD=5: silent at 3" silent
SDD_HANDOFF_THRESHOLD=5 run Stop "$R"; expect "SDD_HANDOFF_THRESHOLD=5 (наше имя порога): silent at 3" silent
SDD_HANDOFF_THRESHOLD=3 KIT_HANDOFF_THRESHOLD=9 run Stop "$R"; expect "наше имя порога важнее чужого" block "handoff-2026-01-01-a.md"
run Stop "$R"; expect "текст напоминания ведёт в наш handoff.md и называет отметку закрытия" block "skills/sdd/handoff.md"
run Stop "$R"; expect "текст называет отметку закрытия" block "Статус: закрыта"
echo "edit" >>"$R/docs/handoff-2026-01-01-a.md"
run Stop "$R"; expect "an uncommitted edit of the document: silent" silent
git -C "$R" checkout -q -- docs/handoff-2026-01-01-a.md

R="$T/r2"; repo "$R"; doc "$R" handoff-2026-01-01-b.md '# Handoff: b\n\nStatus: closed\n'
work "$R" 5
run Stop "$R"; expect "Status: closed: silent" silent
run PreCompact "$R"; expect "Status: closed, PreCompact: silent" silent

R="$T/r3"; repo "$R"; doc "$R" handoff-2026-01-01-c.md '# Handoff: c\n\nstatus: Closed (merged 2026-01-02)\n'
work "$R" 5
run Stop "$R"; expect "status: Closed with a note: silent" silent

R="$T/r3ru"; repo "$R"; doc "$R" handoff-2026-01-01-ru.md '# Передача: ru\n\nСтатус: закрыта 02.01.2026, влито\n'
work "$R" 5
run Stop "$R"; expect "Статус: закрыта (русская отметка): silent" silent
R="$T/r3ru2"; repo "$R"; doc "$R" handoff-2026-01-01-ru2.md '# Передача: ru2\n\nВ тексте: Статус: закрыта стоит не в начале строки.\n'
work "$R" 3
run Stop "$R"; expect "русская отметка только в прозе: напоминает" block "handoff-2026-01-01-ru2.md"

R="$T/r4"; repo "$R"; doc "$R" handoff-2026-01-01-d.md '# Handoff: d\n\nThe word closed in prose: Status: closed is not at a line start here.\n'
work "$R" 3
run Stop "$R"; expect "closed only in prose: still speaks" block "handoff-2026-01-01-d.md"

# two open documents: the one committed last is judged, whatever the file times say
R="$T/r5"; repo "$R"; doc "$R" handoff-2026-01-01-old.md '# Handoff: old\n'
work "$R" 4
doc "$R" handoff-2026-02-01-new.md '# Handoff: new\n'
work "$R" 1
touch -d '2030-01-01' "$R/docs/handoff-2026-01-01-old.md"
run Stop "$R"; expect "the document committed last is judged, not the newest file time" silent
R="$T/r6"; repo "$R"; doc "$R" handoff-2026-01-01-x.md '# Handoff: x\n'
doc "$R" handoff-2026-02-01-y.md '# Handoff: y\n\nStatus: closed\n'
work "$R" 3
run Stop "$R"; expect "the last committed one is closed: the open one is judged" block "handoff-2026-01-01-x.md"

R="$T/r7"; repo "$R"; mkdir -p "$R/docs" && echo '# Handoff: never committed' >"$R/docs/handoff-2026-01-01-z.md"
work "$R" 4
run Stop "$R"; expect "a document never committed: silent" silent

R="$T/r9"; repo "$R"; doc "$R" handoff-2026-01-01-перенос.md '# Handoff: x\n'
work "$R" 3
run Stop "$R"; expect "a name outside ASCII is read as written, not as git quotes it" block "handoff-2026-01-01-"

R="$T/r8"; repo "$R"; work "$R" 4
run Stop "$R"; expect "no handoff document: silent" silent
mkdir -p "$T/nogit"
run Stop "$T/nogit"; expect "not a git repository: silent" silent

out="$(printf 'not json' | "$HOOK" 2>/dev/null)"; rc=$?
expect "malformed input: silent" silent

if ((${#bad[@]})); then
  echo "FAIL: handoff-stale ${#bad[@]} of $n cases wrong"
  printf '  %s\n' "${bad[@]}"
  exit 1
fi
echo "ok: handoff-stale $n cases"
