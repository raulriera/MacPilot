#!/bin/sh
# Required: GITHUB_REPO — GitHub repo in owner/name format
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$GITHUB_REPO" ]; then
  echo "GITHUB_REPO not set" >&2
  notify "MacPilot: $AGENT_NAME" "GITHUB_REPO not set. Check .env or config/schedule." "high"
  exit 1
fi

# Verify gh is authenticated before spending turns on it
if ! gh auth status >/dev/null 2>&1; then
  echo "ERROR: gh CLI not authenticated" >&2
  notify "MacPilot: $AGENT_NAME" "gh CLI not authenticated. Run: gh auth login" "high"
  exit 1
fi

# Fetch issues in shell (outside Claude) to avoid passing untrusted data
# through a prompt that has Bash access.
issues_file="$MACPILOT_TMP/github-issues.json"
trap 'rm -f "$issues_file"' EXIT INT TERM

gh issue list --repo "$GITHUB_REPO" --state open --limit 100 \
  --json number,title,body,labels,createdAt,author > "$issues_file" 2>/dev/null || true

# An empty list is "[]", so count the issues instead of checking the file size
if [ "$(jq 'length' "$issues_file" 2>/dev/null || echo 0)" -eq 0 ]; then
  echo "No open issues or failed to fetch from $GITHUB_REPO" >&2
  notify "MacPilot: $AGENT_NAME" "No open issues or fetch failed for $GITHUB_REPO."
  rm -f "$issues_file"
  trap - EXIT INT TERM
  exit 0
fi

run_agent "Repository: $GITHUB_REPO
Issues file: $issues_file
Report path: $MACPILOT_REPORTS/github-$(date +%Y%m%d).md" \
  --skill triage-github \
  --max-turns 10 \
  --sandbox default \
  --allowedTools "Read Write"

rm -f "$issues_file"
trap - EXIT INT TERM
