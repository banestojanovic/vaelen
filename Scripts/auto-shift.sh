#!/bin/bash
# Run /shift one item per fresh Claude or Codex session until STOP, failure, or the round limit.
# Usage: Scripts/auto-shift.sh [max_rounds] (default 5). Never pushes.
set -u
cd "$(dirname "$0")/.." || exit 1

max=${1:-5}
if ! [[ "$max" =~ ^[1-9][0-9]*$ ]]; then
  echo "usage: $0 [positive max_rounds]" >&2
  exit 2
fi
engine=${SHIFT_ENGINE:-claude}
if [ "$engine" != claude ] && [ "$engine" != codex ]; then
  echo "SHIFT_ENGINE must be claude or codex" >&2
  exit 2
fi
logs=${VAELEN_SHIFT_LOGS:-$HOME/.cache/vaelen-shift}
mkdir -p "$logs" || exit 1
git_dir=$(git rev-parse --path-format=absolute --git-dir) || exit 1
git_common_dir=$(git rev-parse --path-format=absolute --git-common-dir) || exit 1
final="error:Auto-shift ended unexpectedly"

# Update the nearest Rex terminal when this script runs as a background task.
# No-op when there is no writable terminal; never open another tab or process.
tty_path=""
pid=$$
while [ "$pid" -gt 1 ]; do
  tty_name=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
  if [ -n "$tty_name" ] && [ "$tty_name" != "??" ]; then
    tty_path="/dev/$tty_name"
    break
  fi
  pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  [ -n "$pid" ] || break
done
report() {
  [ -w "$tty_path" ] || return 0
  title=$(printf 'Vaelen shift' | base64 | tr -d '\n')
  message=$(printf '%s' "$2" | tr -d '\000-\037' | cut -c1-200 | base64 | tr -d '\n')
  printf '\033]7501;state=%s:id=shift:app=vaelen-shift:title=%s:msg=%s\033\\' "$1" "$title" "$message" >"$tty_path" 2>/dev/null || true
}
trap 'report "${final%%:*}" "${final#*:}"; echo "stop: ${final#*:}"' EXIT

allowed=(
  Read Edit Write Grep Glob Agent
  "Bash(git status:*)" "Bash(git diff:*)" "Bash(git log:*)" "Bash(git show:*)"
  "Bash(git rev-parse:*)" "Bash(git branch:*)"
  "Bash(git add:*)" "Bash(git commit:*)"
  "Bash(Scripts/test.sh:*)" "Bash(Scripts/tests/:*)"
  "Bash(swift build:*)" "Bash(swift test:*)" "Bash(python3:*)"
  "Bash(rg:*)" "Bash(find:*)" "Bash(ls:*)" "Bash(cat:*)" "Bash(head:*)" "Bash(tail:*)"
)
prompt='/shift 1

Finish your report with one last line, exactly `SHIFT: CONTINUE` if another queue item remains that needs no owner decision, otherwise `SHIFT: STOP <reason>`. Never push.'

run_session() {
  local log_path=$1 result_path=$2
  if [ "$engine" = codex ]; then
    printf '%s\n' "$prompt" | codex exec --cd "$PWD" --model gpt-6-luna \
      --approve-for-me --add-dir "$git_dir" --add-dir "$git_common_dir" \
      --output-last-message "$result_path" - \
      >"$log_path" 2>&1
  else
    printf '%s\n' "$prompt" | claude -p --model sonnet --permission-mode acceptEdits \
      --allowedTools "${allowed[@]}" >"$log_path" 2>&1
    cp "$log_path" "$result_path"
  fi
}

for round in $(seq 1 "$max"); do
  before=$(git rev-parse HEAD) || exit 1
  log="$logs/$(date +%Y%m%d-%H%M%S)-round$round.log"
  echo "round $round/$max (log: $log)"
  report working "Auto-shift round $round of $max"
  result="$log.result"
  run_session "$log" "$result"
  status=$?
  if [ -f "$result" ]; then tail -n 8 "$result"; else tail -n 8 "$log"; fi
  if [ "$status" -ne 0 ]; then final="error:$engine exited $status in round $round"; exit 1; fi
  if tail -n 3 "$result" | grep -q '^SHIFT: STOP'; then
    final="done:$(grep '^SHIFT: STOP' "$result" | tail -n 1)"
    exit 0
  fi
  if [ "$(git rev-parse HEAD)" = "$before" ]; then final="error:No new commit in round $round"; exit 1; fi
  if ! tail -n 3 "$result" | grep -q '^SHIFT: CONTINUE'; then
    final="done:Round $round did not say CONTINUE"
    exit 0
  fi
done
final="done:Reached $max rounds"
