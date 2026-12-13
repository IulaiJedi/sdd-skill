#!/usr/bin/env bash
# Хук скилла sdd на Stop и PreCompact: напоминает обновить живую передачу, когда она отстала от кода.
#
# Молчит везде, кроме git-репозитория, в котором лежит docs/handoff-*.md. В проектах без SDD
# не делает ничего.
#
# Какой документ судится: из закоммиченных docs/handoff-*.md, которые ещё открыты, — тот, что
# закоммичен последним (по порядку истории: время файла после клонирования ничего не значит).
# Передача со строкой `Status: closed` или «Статус: закрыта» в начале строки закончена и не
# судится; когда закрыты все, хук молчит.
#
# Считает коммиты после последней правки этого документа. Набралось SDD_HANDOFF_THRESHOLD
# (по умолчанию 3) или больше, и у самого документа нет незакоммиченной правки — говорит:
#   Stop        {"decision":"block","reason":…} — один раз за ответ: на повторе в stdin приходит
#               stop_hook_active, и хук молчит. Простой текст от Stop до модели не доходит:
#               первая версия хука печатала его и молчала с первого дня (найдено 13.12.2026
#               живой сессией в песочнице).
#   PreCompact  простой текст в stdout: Claude Code добавляет его к указаниям для сводки,
#               и напоминание переезжает в следующий контекст. Сжатие не блокируется.
#
# Закон хуков: любая неожиданность — тихий выход с кодом 0. Хук напоминает, а не мешает работать.
# Случаи: handoff-stale-cases/run.sh. Хук поменяли — гоняется весь набор.
#
# Блокировка на Stop, выход по stop_hook_active, отметка закрытия и выбор документа по истории —
# доработка из https://github.com/sensei-dagsmith/agent-kit (plugins/kit-flow/hooks/handoff-stale.sh),
# который вырос из первой версии этого файла.
set -u
trap 'exit 0' ERR

input="$(cat 2>/dev/null || true)"
read -r event active cwd < <(printf '%s' "$input" | python3 -I -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: d = {}
print(d.get("hook_event_name", ""), "1" if d.get("stop_hook_active") else "0", d.get("cwd", ""))
' 2>/dev/null) || exit 0
[[ "$active" == "1" ]] && exit 0
[[ -n "$cwd" && -d "$cwd" ]] && cd "$cwd" 2>/dev/null

command -v git >/dev/null 2>&1 || exit 0
root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ -n "$root" ]] || exit 0

compgen -G "$root/docs/handoff-*.md" >/dev/null || exit 0   # no document: no walk of the history

# History from the newest commit down: the first open document met is the one committed last.
# core.quotePath=false: a name outside ASCII comes out as written, not quoted with escapes.
rel="" last="" h="" seen=" "
while IFS= read -r line; do
  if [[ "$line" =~ ^commit\ ([0-9a-f]+)$ ]]; then h="${BASH_REMATCH[1]}"; continue; fi
  [[ -n "$line" && -f "$root/$line" && "$seen" != *" $line "* ]] || continue
  seen+="$line "
  grep -qiE '^[[:space:]]*status:[[:space:]]*closed' "$root/$line" 2>/dev/null && continue
  # Русская отметка; без скобочных классов, чтобы совпадало и в локали C.
  grep -qE '^[[:space:]]*(Статус|статус|СТАТУС):[[:space:]]*(закрыт|Закрыт|ЗАКРЫТ)' "$root/$line" 2>/dev/null && continue
  rel="$line" last="$h"
  break
done < <(git -C "$root" -c core.quotePath=false log --format='commit %H' --name-only -- 'docs/handoff-*.md' 2>/dev/null)
[[ -n "$rel" && -n "$last" ]] || exit 0

# An uncommitted edit of the document counts as fresh: the agent is already on it.
[[ -z "$(git -C "$root" status --porcelain -- "$rel" 2>/dev/null)" ]] || exit 0
behind="$(git -C "$root" rev-list --count "$last"..HEAD 2>/dev/null)" || exit 0
threshold="${SDD_HANDOFF_THRESHOLD:-${KIT_HANDOFF_THRESHOLD:-3}}"
[[ "$behind" -ge "$threshold" ]] 2>/dev/null || exit 0
dirty="$(git -C "$root" status --porcelain 2>/dev/null | grep -vc '^?? \.claude/' || true)"

msg="Передача $rel отстала: $behind коммит(ов) после её последней правки, незакоммиченных файлов $dirty. Обнови её по ~/.claude/skills/sdd/handoff.md (состояние тикетов, ветки и рабочие копии, план на остаток, разрешения оператора) и закоммить вместе с работой. Если работа по ней закончена, поставь в ней строку «Статус: закрыта» с датой и причиной (в начале строки) и закоммить: напоминания прекратятся."
case "$event" in
  Stop)       printf '{"decision":"block","reason":%s}\n' "$(printf '%s' "$msg" | python3 -I -c 'import json,sys; print(json.dumps(sys.stdin.read()))')" ;;
  PreCompact) printf 'Сохрани это в сводке как открытый пункт для следующего контекста: %s\n' "$msg" ;;
esac
exit 0
