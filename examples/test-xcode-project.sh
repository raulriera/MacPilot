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
# model is only called when something failed, and then only reads files.
scheme="${SCHEME:-$(xcodebuild -list -json 2>/dev/null \
  | jq -r '(.project.schemes // .workspace.schemes // [])[0] // empty' 2>/dev/null || true)}"

if [ -z "$scheme" ]; then
  echo "No scheme found in $PROJECT_DIR" >&2
  notify "MacPilot: $AGENT_NAME" "No Xcode scheme found. Set SCHEME in config/schedule." "high"
  exit 1
fi

test_log="$MACPILOT_TMP/${AGENT_NAME}-xcodebuild.log"
test_summary="$MACPILOT_TMP/${AGENT_NAME}-xcodebuild.txt"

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

# Red: hand the model the failure lines and the end of the log, not all of it
{
  echo "xcodebuild exit code: $test_exit (scheme $scheme, destination $SIMULATOR_DESTINATION)"
  echo ""
  echo "== Failures and errors =="
  grep -E 'error:|: failed|Test Case .* failed|\*\* (TEST|BUILD) FAILED \*\*|Testing failed' "$test_log" | head -100 || true
  echo ""
  echo "== Last 80 lines of output =="
  tail -80 "$test_log"
} > "$test_summary"
rm -f "$test_log"

run_agent "Project folder: $(pwd)
Scheme: $scheme
Results file: $test_summary
Report path: $report_file" \
  --skill test-xcode-project \
  --max-turns 15 \
  --timeout 600 \
  --sandbox default \
  --allowedTools "Read Write Glob Grep"

rm -f "$test_summary"
