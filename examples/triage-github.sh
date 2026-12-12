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

# Ends a run that could not look. It notifies once a day per problem, so an
# offline Mac that polls does not use up the day's notifications.
give_up() {
  echo "ERROR: $1" >&2
  problem="$(date +%Y-%m-%d) $1"
  if ! printf '%s' "$problem" | seen_before problem; then
    notify "MacPilot: $AGENT_NAME" "$1" "high"
    printf '%s' "$problem" | mark_seen problem
  fi
  exit 1
}

# Verify gh is authenticated before spending turns on it
gh auth status >/dev/null 2>&1 || give_up "gh CLI not authenticated. Run: gh auth login"

# Fetch issues in shell (outside Claude) to avoid passing untrusted data
# through a prompt that has Bash access.
issues="$(gh issue list --repo "$GITHUB_REPO" --state open --limit 100 \
  --json number,title,body,labels,createdAt,author 2>/dev/null)" ||
  give_up "Could not fetch issues for $GITHUB_REPO."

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

issues_file="$MACPILOT_TMP/$AGENT_NAME-issues.json"
trap 'rm -f "$issues_file"' EXIT INT TERM
printf '%s\n' "$issues" > "$issues_file"

run_agent "Repository: $GITHUB_REPO
Issues file: $issues_file
Report path: $MACPILOT_REPORTS/github-$(date +%Y%m%d).md" \
  --skill triage-github \
  --max-turns 10 \
  --sandbox default \
  --allowedTools "Read Write"

# Remember these issues only once they were triaged
printf '%s' "$issues" | mark_seen

rm -f "$issues_file"
trap - EXIT INT TERM
