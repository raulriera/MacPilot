#!/bin/sh
# Required: PROJECT_DIR — path to the project codebase
# Required: BUGSNAG_API_KEY — BugSnag API token
# Required: BUGSNAG_PROJECT_ID — BugSnag project ID
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$PROJECT_DIR" ]; then
  echo "PROJECT_DIR not set" >&2
  notify "MacPilot: $AGENT_NAME" "PROJECT_DIR not set. Check .env or config/schedule."
  exit 1
fi

if [ -z "$BUGSNAG_API_KEY" ]; then
  echo "BUGSNAG_API_KEY not set" >&2
  notify "MacPilot: $AGENT_NAME" "BUGSNAG_API_KEY not set. Check .env or config/schedule."
  exit 1
fi

if [ -z "$BUGSNAG_PROJECT_ID" ]; then
  echo "BUGSNAG_PROJECT_ID not set" >&2
  notify "MacPilot: $AGENT_NAME" "BUGSNAG_PROJECT_ID not set. Check .env or config/schedule."
  exit 1
fi

cd "$PROJECT_DIR" || exit 1
sync_repo || exit 1

# Fetch BugSnag data in shell, where the API key lives. The model only gets
# the resulting file, reads the project, and writes the plan; it runs sandboxed
# and never sees the key.
bugsnag_file="$MACPILOT_TMP/bugsnag-data.json"
trap 'rm -f "$bugsnag_file"' EXIT INT TERM

# Get the top error
top_error="$(curl -sf -H "Authorization: token $BUGSNAG_API_KEY" \
  "https://api.bugsnag.com/projects/$BUGSNAG_PROJECT_ID/errors?sort=events&direction=desc&per_page=1" 2>/dev/null)"

if [ -z "$top_error" ]; then
  echo "Failed to fetch errors from BugSnag" >&2
  notify "MacPilot: $AGENT_NAME" "Failed to fetch BugSnag errors." "high"
  rm -f "$bugsnag_file"
  trap - EXIT INT TERM
  exit 1
fi

# Extract the error ID and fetch the latest event
error_id="$(printf '%s' "$top_error" | jq -r '.[0].id // empty' 2>/dev/null)"

if [ -n "$error_id" ]; then
  latest_event="$(curl -sf -H "Authorization: token $BUGSNAG_API_KEY" \
    "https://api.bugsnag.com/errors/$error_id/events?per_page=1" 2>/dev/null)"
else
  latest_event=""
fi

# Write both to the temp file for Claude to read
printf '{"top_error": %s, "latest_event": %s}\n' \
  "${top_error:-null}" "${latest_event:-null}" > "$bugsnag_file"

run_agent "Data file: $bugsnag_file
Project folder: $(pwd)
Report path: $MACPILOT_REPORTS/bugsnag-$(date +%Y%m%d).md" \
  --skill triage-bugs \
  --max-turns 10 \
  --sandbox default \
  --allowedTools "Read Write Glob Grep"

rm -f "$bugsnag_file"
trap - EXIT INT TERM
