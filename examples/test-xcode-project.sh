#!/bin/sh
# Required: PROJECT_DIR — path to the Xcode project
# Optional: SCHEME — scheme to test (default: the project's first scheme)
# Optional: TEST_PLAN — test plan name (omit to run all tests)
# Optional: SIMULATOR_DESTINATION — simulator device (default: iPhone 16)
# Optional: TEST_TIMEOUT — seconds before xcodebuild is killed (default: 1800)
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$PROJECT_DIR" ]; then
  echo "PROJECT_DIR not set" >&2
  notify "MacPilot: $AGENT_NAME" "PROJECT_DIR not set. Check .env or config/schedule."
  exit 1
fi

cd "$PROJECT_DIR" || exit 1
sync_repo || exit 1

SIMULATOR_DESTINATION="${SIMULATOR_DESTINATION:-iPhone 16}"
today="$(date +%Y%m%d)"
report_file="$MACPILOT_REPORTS/${AGENT_NAME}-${today}.md"

# The tests run here, in shell: xcodebuild needs the simulators, DerivedData
# and the Keychain, none of which a sandboxed model process should touch. The
# model is only called when something failed, and then only reads files: it
# cannot explain a failure without the project's source, so the fix plan needs
# a runner with tools. The report of what failed does not.
scheme="${SCHEME:-$(xcodebuild -list -json 2>/dev/null \
  | jq -r '(.project.schemes // .workspace.schemes // [])[0] // empty' 2>/dev/null || true)}"

if [ -z "$scheme" ]; then
  echo "No scheme found in $PROJECT_DIR" >&2
  notify "MacPilot: $AGENT_NAME" "No Xcode scheme found. Set SCHEME in config/schedule." "high"
  exit 1
fi

test_log="$MACPILOT_TMP/${AGENT_NAME}-xcodebuild.log"

echo "--- Running tests: scheme $scheme on $SIMULATOR_DESTINATION ---"
with_timeout "${TEST_TIMEOUT:-1800}" xcodebuild test \
  -scheme "$scheme" \
  ${TEST_PLAN:+-testPlan "$TEST_PLAN"} \
  -destination "platform=iOS Simulator,name=$SIMULATOR_DESTINATION" \
  > "$test_log" 2>&1 && test_exit=0 || test_exit=$?

executed="$(grep -E 'Executed [0-9]+ tests?' "$test_log" | tail -1 | sed 's/^[[:space:]]*//' || true)"

# Green: no model needed
if [ "$test_exit" -eq 0 ]; then
  {
    echo "# Test run: $AGENT_NAME"
    echo "**$(date +%Y-%m-%d)** · scheme \`$scheme\` · $SIMULATOR_DESTINATION"
    echo ""
    echo "All tests passed. ${executed}"
  } > "$report_file"
  rm -f "$test_log"
  echo "All tests passed. $executed"
  notify "MacPilot: $AGENT_NAME" "All tests passed. $executed"
  exit 0
fi

# Red: write down what failed first, so the report is there even when the model
# cannot be called, then add its fix plan. The model gets the failure lines and
# the end of the log, not all of it.
failures="$(grep -E 'error:|: failed|Test Case .* failed|\*\* (TEST|BUILD) FAILED \*\*|Testing failed' "$test_log" | head -100 || true)"
log_end="$(tail -80 "$test_log")"
rm -f "$test_log"
{
  echo "# Test run: $AGENT_NAME"
  echo "**$(date +%Y-%m-%d)** · scheme \`$scheme\` · $SIMULATOR_DESTINATION"
  echo ""
  echo "Tests failed (xcodebuild exit code $test_exit). ${executed}"
  echo ""
  echo '```'
  printf '%s\n' "${failures:-$log_end}"
  echo '```'
} > "$report_file"

if plan="$(run_agent "Project folder: $(pwd)
Scheme: $scheme
Destination: $SIMULATOR_DESTINATION
xcodebuild exit code: $test_exit

Failures and errors:
$failures

Last 80 lines of output:
$log_end" \
  --skill test-xcode-project \
  --max-turns 15 \
  --timeout 600 \
  --sandbox default \
  --quiet \
  --allowedTools "Read Glob Grep")" && [ -n "$plan" ]; then
  printf '\n%s\n' "$plan" >> "$report_file"
  echo "Tests failed. $executed Fix plan: $report_file"
  notify "MacPilot: $AGENT_NAME" "Tests failed. $executed Fix plan: $report_file" "high"
else
  echo "Tests failed. $executed No fix plan; the failures are in $report_file" >&2
  notify "MacPilot: $AGENT_NAME" "Tests failed. $executed No fix plan; the failures are in $report_file" "high"
  exit 1
fi
