#!/bin/sh
# Optional: BRIEF_DAYS — how many days back to look (default: 1)
#
# A morning brief: what your agents did since yesterday, what failed, and what
# needs a decision. The shell gathers the evidence and saves the answer; the
# model needs no tools. A quiet day sends nothing.
. "$(dirname "$0")/../lib/macpilot.sh"

days="${BRIEF_DAYS:-1}"
report_file="$MACPILOT_REPORTS/brief-$(date +%Y%m%d).md"

# The end of each recent log (run_agent's .log and launchd's .err) and the
# start of each recent report, plus the proposals waiting in inbox/. Its own
# files are left out.
evidence="$(
  find "$MACPILOT_LOGS" -maxdepth 1 \( -name '*.log' -o -name '*.err' \) -size +0 -mtime -"$days" \
    ! -name "$AGENT_NAME.*" 2>/dev/null | sort | while IFS= read -r file; do
    echo "=== log: $(basename "$file") (last 15 lines) ==="
    tail -15 "$file"
    echo ""
  done
  find "$MACPILOT_REPORTS" -maxdepth 1 -name '*.md' -mtime -"$days" ! -name 'brief-*' 2>/dev/null | sort | tail -10 | while IFS= read -r file; do
    echo "=== report: reports/$(basename "$file") (first 15 lines) ==="
    head -15 "$file"
    echo ""
  done
  for file in "$MACPILOT_INBOX"/*.sh; do
    [ -f "$file" ] || continue
    echo "=== waiting for your approval: inbox/$(basename "$file") ==="
    sed -n '2,3p' "$file"
    echo ""
  done
)"
evidence="$(printf '%s' "$evidence" | head -c 40000)"

if [ -z "$evidence" ]; then
  echo "Nothing ran in the last $days day(s). No brief."
  exit 0
fi

# run_agent sends the notification (the first line of the brief) unless the
# answer is MACPILOT_OK
brief="$(run_agent "Date: $(date '+%A %Y-%m-%d')

$evidence" \
  --skill brief \
  --max-turns 1 \
  --sandbox default)" || exit 1

case "$brief" in
  MACPILOT_OK*|"") echo "Nothing needs attention. No brief." ;;
  *)
    printf '%s\n' "$brief" > "$report_file"
    echo "Brief written: $report_file"
    ;;
esac
