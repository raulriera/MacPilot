#!/bin/sh
# Optional: DREAM_DAYS — how many days of logs and reports to read (default: 7)
#
# Keeps memory/MEMORY.md, the notes file every agent's prompt starts with,
# short and current. The model reads the tails of recent logs and reports
# (handed to it in the prompt, so it needs no tools) and answers with the new
# file. This script, not the model, checks its size, writes it, and commits it
# to a git repository inside memory/, so every change to memory can be read
# with: git -C memory log -p
#
# memory/USER.md is yours. This agent never changes it, but your edits to it
# are committed alongside, so they have history too.
. "$(dirname "$0")/../lib/macpilot.sh"

days="${DREAM_DAYS:-7}"
memory_file="$MACPILOT_MEMORY/MEMORY.md"
mkdir -p "$MACPILOT_MEMORY"

# Every change to memory is a commit, including the user's own edits
commit_memory() {
  [ -d "$MACPILOT_MEMORY/.git" ] || git -C "$MACPILOT_MEMORY" init -q
  git -C "$MACPILOT_MEMORY" add -A
  if ! git -C "$MACPILOT_MEMORY" diff --cached --quiet; then
    git -C "$MACPILOT_MEMORY" -c user.name="MacPilot" -c user.email="macpilot@localhost" \
      commit -q -m "$1 ($(date +%Y-%m-%d))"
  fi
}

# The evidence: the end of each recent log (run_agent's .log and launchd's
# .err, where failures before the model run end up) and the start of each
# recent report. Its own logs are left out, and the total is capped.
evidence="$(
  find "$MACPILOT_LOGS" -maxdepth 1 \( -name '*.log' -o -name '*.err' \) -size +0 -mtime -"$days" \
    ! -name "$AGENT_NAME.*" 2>/dev/null | sort | while IFS= read -r file; do
    echo "=== log: $(basename "$file") (last 40 lines) ==="
    tail -40 "$file"
    echo ""
  done
  find "$MACPILOT_REPORTS" -maxdepth 1 -name '*.md' -mtime -"$days" 2>/dev/null | sort | tail -10 | while IFS= read -r file; do
    echo "=== report: $(basename "$file") (first 30 lines) ==="
    head -30 "$file"
    echo ""
  done
)"
evidence="$(printf '%s' "$evidence" | head -c 60000)"

if [ -z "$evidence" ]; then
  echo "No logs or reports in the last $days days. Memory unchanged."
  exit 0
fi

new_memory="$(run_agent "Character limit: $MACPILOT_MEMORY_CAP

Logs and reports from the last $days days:

$evidence" \
  --skill dream \
  --max-turns 1 \
  --sandbox default \
  --quiet)" || exit 1

case "$new_memory" in
  MACPILOT_OK*|"")
    commit_memory "user: edits to memory files"
    echo "Memory unchanged."
    exit 0
    ;;
esac

size="$(printf '%s' "$new_memory" | wc -c | tr -d ' ')"
if [ "$size" -gt "$MACPILOT_MEMORY_CAP" ]; then
  echo "New memory is $size characters, over the limit of $MACPILOT_MEMORY_CAP. Memory unchanged." >&2
  notify "MacPilot: $AGENT_NAME" "New memory was too long ($size characters). Memory unchanged." "high"
  exit 1
fi

printf '%s\n' "$new_memory" > "$memory_file"

commit_memory "dream: consolidate memory"

echo "Memory updated ($size of $MACPILOT_MEMORY_CAP characters). Review: git -C $MACPILOT_MEMORY log -p"
