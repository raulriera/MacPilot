#!/bin/sh
# No additional env vars — works on your own agents/ and config/schedule
#
# Proposes improvements to the agents you actually run. Your files are never
# changed: the model edits a copy in reports/improve-<date>/, and the step that
# would apply it waits in inbox/ until you approve it. Nothing here needs git,
# so it works on agents/ and config/schedule even though git ignores them.
#
# The one example whose model must edit files, so it needs a runner with tools.
. "$(dirname "$0")/../lib/macpilot.sh"

cd "$MACPILOT_DIR" || exit 1

if [ ! -f "$MACPILOT_DIR/config/schedule" ]; then
  echo "config/schedule not found" >&2
  notify "MacPilot: $AGENT_NAME" "config/schedule not found. Copy config/schedule.example first." "high"
  exit 1
fi

TODAY="$(date +%Y%m%d)"
PROPOSAL="$MACPILOT_REPORTS/improve-$TODAY"
REPORT="$MACPILOT_REPORTS/improve-$TODAY.md"

# Start the proposal as an exact copy of what runs today
rm -rf "$PROPOSAL" "$REPORT"
mkdir -p "$PROPOSAL/agents" "$MACPILOT_DIR/agents"
cp -R "$MACPILOT_DIR/agents/." "$PROPOSAL/agents/"
cp "$MACPILOT_DIR/config/schedule" "$PROPOSAL/schedule"

# Recent evidence, listed in shell so the model needs no shell tool
recent_logs="$(ls -t "$MACPILOT_LOGS"/*.log 2>/dev/null | head -5 || true)"
recent_reports="$(ls -t "$MACPILOT_REPORTS"/*.md 2>/dev/null | head -5 || true)"

run_agent "MacPilot folder: $MACPILOT_DIR
Proposal folder: $PROPOSAL
Report path: $REPORT

Recent logs:
${recent_logs:-(none yet)}

Recent reports:
${recent_reports:-(none yet)}" \
  --skill improve \
  --max-turns 40 \
  --timeout 900 \
  --quiet \
  --sandbox default \
  --allowedTools "Read Edit Write Glob Grep"

# A model that has no tools, or ran out of turns, answers without having written
# the report. Whatever it says then, it did not do the work.
if [ ! -s "$REPORT" ]; then
  rm -rf "$PROPOSAL"
  echo "The model wrote no report, so nothing is proposed. This agent needs a runner with tools." >&2
  notify "MacPilot: $AGENT_NAME" "The model wrote no report, so nothing is proposed. This agent needs a runner with tools." "high"
  exit 1
fi

# What did the model change? Compare the copy with what runs today.
changes="$( { diff -rq "$MACPILOT_DIR/agents" "$PROPOSAL/agents" || true
              diff -q "$MACPILOT_DIR/config/schedule" "$PROPOSAL/schedule" || true; } 2>/dev/null )"

if [ -z "$changes" ]; then
  rm -rf "$PROPOSAL"
  echo "No changes proposed. See $REPORT"
  exit 0
fi

# Check the proposal the way install.sh would use it: every script parses,
# and every schedule line turns into a plist. The check runs on a throwaway
# copy laid out like a MacPilot directory.
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT INT TERM
mkdir -p "$check/config"
cp -R "$MACPILOT_DIR/lib" "$MACPILOT_DIR/examples" "$check/"
cp -R "$PROPOSAL/agents" "$check/agents"
cp "$PROPOSAL/schedule" "$check/config/schedule"

problems=""
for script in "$PROPOSAL"/agents/*.sh; do
  [ -f "$script" ] || continue
  sh -n "$script" 2>/dev/null || problems="$problems
- $(basename "$script") has a shell syntax error"
done
if labels="$(sh "$check/lib/schedule.sh" labels 2>&1)"; then
  for label in $labels; do
    error="$(sh "$check/lib/schedule.sh" plist "$label" 2>&1 >/dev/null)" || problems="$problems
- $error"
  done
else
  problems="$problems
- $labels"
fi

# File the apply step in the inbox. It runs only if the user approves it, and
# only if nothing moved since it was checked here, so it carries two checksums:
# of the proposal folder (reports/ is writable by sandboxed agents) and of the
# live files (the proposal is a full copy, and would undo a later edit).
sum_of='find . -type f -exec cksum {} + | sort | cksum'
if [ -z "$problems" ]; then
  sum="$(cd "$PROPOSAL" && eval "$sum_of")"
  live_sum="$( { cd "$MACPILOT_DIR/agents" && eval "$sum_of"; cksum < "$MACPILOT_DIR/config/schedule"; } | cksum)"
  propose "improve-$TODAY" "Apply improve's proposed changes to agents/ and config/schedule (read reports/improve-$TODAY.md first)" > /dev/null <<ACTION
if [ "\$(cd "reports/improve-$TODAY" && $sum_of)" != "$sum" ]; then
  echo "reports/improve-$TODAY changed after it was proposed. Nothing applied." >&2
  exit 1
fi
if [ "\$( { (cd agents && $sum_of); cksum < config/schedule; } | cksum)" != "$live_sum" ]; then
  echo "agents/ or config/schedule changed after this was proposed. Nothing applied; wait for the next proposal." >&2
  exit 1
fi
cp -R "reports/improve-$TODAY/agents/." agents/
cp "reports/improve-$TODAY/schedule" config/schedule
echo "Applied. If the schedule changed, run ./install.sh to reload it."
ACTION
fi

change_count="$(printf '%s\n' "$changes" | grep -c '')"

{
  echo ""
  echo "## How to review and apply"
  echo ""
  if [ -n "$problems" ]; then
    echo "**This proposal failed its checks. Do not apply it as it is:**"
    echo "$problems"
    echo ""
  fi
  echo "Nothing has been applied. Your agents and schedule are unchanged."
  echo ""
  echo '```sh'
  echo "cd $MACPILOT_DIR"
  echo "diff -ru agents reports/improve-$TODAY/agents     # what would change in your agents"
  echo "diff -u config/schedule reports/improve-$TODAY/schedule"
  if [ -z "$problems" ]; then
    echo ""
    echo "# Nothing is applied until you approve the proposal:"
    echo "bin/macpilot approve improve-$TODAY     # or: bin/macpilot reject improve-$TODAY"
    echo "lib/run-approved.sh     # after approving; or wait for its next scheduled run"
    echo "./install.sh            # only if the schedule changed"
  fi
  echo '```'
} >> "$REPORT"

if [ -n "$problems" ]; then
  echo "Proposal failed checks:$problems"
  notify "MacPilot: $AGENT_NAME" "Proposal failed its checks. See reports/improve-$TODAY.md" "high"
  exit 1
fi

echo "Proposal ready ($change_count file(s) differ). See $REPORT"
notify "MacPilot: $AGENT_NAME" "Proposal ready: $change_count file(s) differ. Review reports/improve-$TODAY.md, then macpilot approve improve-$TODAY (or reject)"
