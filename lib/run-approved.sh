#!/bin/sh
# run-approved.sh — runs the proposals the user approved.
#
# Agents write proposals to inbox/ (see Propose in lib/macpilot.sh). Moving one
# to approved/ is the approval. This script runs each .sh file it finds in
# approved/, oldest name first, appends its output to logs/<name>.log, and
# finishes it as applied, or as failed if it exited nonzero: that moves it to
# done/, so nothing ever runs twice, and tells the agent that proposed it (see
# Proposal outcomes in lib/macpilot.sh). Anything in approved/ that is not a
# .sh file is moved to done/ as ".skipped" without being run.
#
# Schedule it to poll (config/schedule.example runs it every five minutes), or
# run it by hand right after approving:  lib/run-approved.sh
#
# Optional: APPROVED_TIMEOUT — seconds before a proposal is killed (default: 600)

# Nothing waiting: leave without loading anything
approved_dir="$(cd "$(dirname "$0")/.." && pwd)/approved"
[ -n "$(ls -A "$approved_dir" 2>/dev/null)" ] || exit 0

. "$(dirname "$0")/macpilot.sh"

rm -f "$MACPILOT_APPROVED/.DS_Store"
log_file="$MACPILOT_LOGS/$AGENT_NAME.log"

for file in "$MACPILOT_APPROVED"/* "$MACPILOT_APPROVED"/.[!.]*; do
  [ -e "$file" ] || [ -L "$file" ] || continue
  name="$(basename "$file")"

  # Only plain .sh files are proposals
  case "$name" in
    *.sh) [ -f "$file" ] && [ ! -L "$file" ] && runnable=true || runnable=false ;;
    *)    runnable=false ;;
  esac
  if ! "$runnable"; then
    mv "$file" "$MACPILOT_DONE/$(date +%Y%m%d-%H%M%S)-$name.skipped"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Skipped (not a proposal): $name" >> "$log_file"
    continue
  fi

  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Running approved proposal: $name" >> "$log_file"
  if with_timeout "${APPROVED_TIMEOUT:-600}" sh "$file" >> "$log_file" 2>&1; then
    finish_proposal "$file" applied
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Done: $name" >> "$log_file"
    echo "Done: $name"
    notify "MacPilot: $AGENT_NAME" "Done: $name"
  else
    finish_proposal "$file" failed
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] FAILED: $name" >> "$log_file"
    echo "Failed: $name. See $log_file" >&2
    notify "MacPilot: $AGENT_NAME" "Approved proposal failed: $name. Check logs." "high"
  fi
done
