#!/bin/sh
# Required: GITHUB_REPO — GitHub repo in owner/name format
#
# The model is called only when the open issues changed since the last triage,
# so this can also run every few minutes. It is shown the issues and needs no
# tools; its answer is saved here as the report.
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$GITHUB_REPO" ]; then
  echo "GITHUB_REPO not set" >&2
  notify "MacPilot: $AGENT_NAME" "GITHUB_REPO not set. Check .env or config/schedule." "high"
  exit 1
fi

# give_up PROBLEM "message" ends a run that could not look. It notifies once a
# day per problem, so an offline Mac that polls does not use up the day's
# notifications.
give_up() {
  echo "ERROR: $2" >&2
  notify_daily "$AGENT_NAME-$1" "MacPilot: $AGENT_NAME" "$2" "high"
  exit 1
}

# Verify gh is authenticated before spending turns on it
gh auth status >/dev/null 2>&1 || give_up sign-in "gh CLI not authenticated. Run: gh auth login"

issues="$(gh issue list --repo "$GITHUB_REPO" --state open --limit 100 \
  --json number,title,body,labels,createdAt,author 2>/dev/null)" ||
  give_up fetch "Could not fetch issues for $GITHUB_REPO."

# The same issues as last time: the last report still stands
if printf '%s' "$issues" | seen_before; then
  echo "Issues unchanged since the last triage."
  exit 0
fi

if [ "$issues" = "[]" ]; then
  echo "No open issues in $GITHUB_REPO"
  notify "MacPilot: $AGENT_NAME" "No open issues in $GITHUB_REPO."
  printf '%s' "$issues" | mark_seen
  exit 0
fi

report_file="$MACPILOT_REPORTS/$AGENT_NAME-$(date +%Y%m%d).md"

# The end of a very long issue is cut, so that a hundred fit in one prompt
report="$(run_agent "Repository: $GITHUB_REPO

Open issues (JSON):
$(printf '%s' "$issues" | jq -c 'map(.body |= ((. // "")[:2000]))')" \
  --skill triage-github \
  --max-turns 1 \
  --sandbox default)" || exit 1

if [ -z "$report" ]; then
  echo "The model gave no answer. No report written." >&2
  exit 1
fi
printf '%s\n' "$report" > "$report_file"
echo "Report written: $report_file"

# Remember these issues only once they were triaged
printf '%s' "$issues" | mark_seen
