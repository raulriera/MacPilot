#!/bin/sh
# Required: GITHUB_REPO — GitHub repo in owner/name format
#
# The model is called only when the open issues changed since the last triage,
# so this can also run every few minutes.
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
  if ! date +%Y-%m-%d | seen_before "$1"; then
    notify "MacPilot: $AGENT_NAME" "$2" "high"
    date +%Y-%m-%d | mark_seen "$1"
  fi
  exit 1
}

# Verify gh is authenticated before spending turns on it
gh auth status >/dev/null 2>&1 || give_up sign-in "gh CLI not authenticated. Run: gh auth login"

# Fetch issues in shell (outside Claude) to avoid passing untrusted data
# through a prompt that has Bash access.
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
issues_file="$MACPILOT_TMP/$AGENT_NAME-issues.json"
trap 'rm -f "$issues_file"' EXIT INT TERM
printf '%s\n' "$issues" > "$issues_file"

run_agent "Repository: $GITHUB_REPO
Issues file: $issues_file
Report path: $report_file" \
  --skill triage-github \
  --max-turns 10 \
  --sandbox default \
  --allowedTools "Read Write"

# A model that ran out of turns answers without writing the report. One from
# earlier in the day is older than the issues file.
if [ ! -s "$report_file" ] || [ "$issues_file" -nt "$report_file" ]; then
  echo "No report written: $report_file" >&2
  exit 1
fi

# Remember these issues only once they were triaged
printf '%s' "$issues" | mark_seen

rm -f "$issues_file"
trap - EXIT INT TERM
