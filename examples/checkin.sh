#!/bin/sh
# Required: CHECKIN_COMMAND — a shell command whose output shows the thing you
#           want watched, e.g. "git -C ~/Developer/MyApp status --short"
# Optional: CHECKIN_FOCUS — what you care about in that output, in your words
# Optional: CHECKIN_TIMEOUT — seconds before the command is killed (default: 60)
#
# A check-in: runs your command on a schedule and tells you only when its
# output needs your attention. The command runs here, in shell. The model is
# called only when the output changed since the last check-in, sees nothing
# but that output, and stays quiet (MACPILOT_OK) unless something matters.
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$CHECKIN_COMMAND" ]; then
  echo "CHECKIN_COMMAND not set" >&2
  notify "MacPilot: $AGENT_NAME" "CHECKIN_COMMAND not set. Check .env or config/schedule." "high"
  exit 1
fi

output="$(with_timeout "${CHECKIN_TIMEOUT:-60}" sh -c "$CHECKIN_COMMAND" 2>&1 | head -c 20000)" || true

# Nothing new since last time: no model call, no notification
last_file="$MACPILOT_STATE/checkin-$AGENT_NAME.last"
fingerprint="$(printf '%s' "$output" | cksum)"
if [ "$fingerprint" = "$(cat "$last_file" 2>/dev/null)" ]; then
  echo "Unchanged since the last check-in."
  exit 0
fi

run_agent "Command: $CHECKIN_COMMAND
What I care about: ${CHECKIN_FOCUS:-(not specified)}

Output:
$output" \
  --skill checkin \
  --max-turns 1 \
  --sandbox default

# Remember this output only once the model has seen it
echo "$fingerprint" > "$last_file"
