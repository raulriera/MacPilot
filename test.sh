#!/bin/sh
# test.sh — lightweight test suite for MacPilot
# Runs in ~1 second. No claude, no launchctl, no network.
# Usage: ./test.sh

MACPILOT_DIR="$(cd "$(dirname "$0")" && pwd)"

# --- Setup ---

test_tmp="$(mktemp -d)"
trap 'rm -rf "$test_tmp"' EXIT INT TERM

passed=0
failed=0
total=0

# --- Helpers ---

assert_eq() {
  desc="$1"; expected="$2"; actual="$3"
  total=$((total + 1))
  if [ "$expected" = "$actual" ]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf "  FAIL: %s\n    expected: %s\n    actual:   %s\n" "$desc" "$expected" "$actual"
  fi
}

assert_ok() {
  desc="$1"; shift
  total=$((total + 1))
  if "$@" >/dev/null 2>&1; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf "  FAIL: %s (expected exit 0)\n" "$desc"
  fi
}

assert_fail() {
  desc="$1"; shift
  total=$((total + 1))
  if "$@" >/dev/null 2>&1; then
    failed=$((failed + 1))
    printf "  FAIL: %s (expected nonzero exit)\n" "$desc"
  else
    passed=$((passed + 1))
  fi
}

# ============================================================
# 1. Syntax validation
# ============================================================
echo "--- Syntax validation ---"

for f in "$MACPILOT_DIR"/agents/*.sh "$MACPILOT_DIR"/examples/*.sh "$MACPILOT_DIR"/lib/*.sh \
         "$MACPILOT_DIR"/install.sh "$MACPILOT_DIR"/uninstall.sh \
         "$MACPILOT_DIR"/test.sh; do
  [ -f "$f" ] || continue
  name="$(basename "$f")"
  assert_ok "sh -n $name" sh -n "$f"
done

# ============================================================
# 2. Schedule validation
# ============================================================
echo "--- Schedule validation ---"

# Every line of config/schedule.example must produce a valid plist, and so
# must the user's own config/schedule when there is one. Each is checked in a
# copy of the repo's scripts, so nothing here depends on the working copy.
check_schedule() {
  name="$1"; file="$2"
  cs="$test_tmp/check-$name"
  mkdir -p "$cs/config"
  cp -R "$MACPILOT_DIR/lib" "$MACPILOT_DIR/examples" "$cs/"
  [ -d "$MACPILOT_DIR/agents" ] && cp -R "$MACPILOT_DIR/agents" "$cs/"
  cp "$file" "$cs/config/schedule"
  assert_ok "$name parses" sh "$cs/lib/schedule.sh" labels
  for label in $(sh "$cs/lib/schedule.sh" labels 2>/dev/null); do
    sh "$cs/lib/schedule.sh" plist "$label" > "$cs/$label.plist" 2>/dev/null || true
    assert_ok "$name: plutil -lint $label" plutil -lint "$cs/$label.plist"
  done
}
check_schedule "config/schedule.example" "$MACPILOT_DIR/config/schedule.example"
[ -f "$MACPILOT_DIR/config/schedule" ] && check_schedule "config/schedule" "$MACPILOT_DIR/config/schedule"

# Every example agent that names a skill has that SKILL.md, with a name
# and a description in its front matter
for script in "$MACPILOT_DIR"/examples/*.sh; do
  skill="$(sed -n 's/.*--skill \([A-Za-z0-9_-]*\).*/\1/p' "$script" | head -1)"
  [ -n "$skill" ] || continue
  skill_file="$MACPILOT_DIR/examples/skills/$skill/SKILL.md"
  assert_ok "$(basename "$script") has skill $skill" test -f "$skill_file"
  assert_eq "skill $skill: front matter names it" "name: $skill" "$(sed -n '2p' "$skill_file")"
  assert_ok "skill $skill: has a description" grep -q '^description: .' "$skill_file"
done

# ============================================================
# 3. Selection logic (is_selected)
# ============================================================
echo "--- Selection logic ---"

# Re-define is_selected from install.sh
is_selected() {
  if "$select_all"; then return 0; fi
  for _s in $selection; do
    [ "$_s" = "$1" ] && return 0
  done
  return 1
}

# select_all=true matches everything
select_all=true
selection=""
assert_ok "select_all matches 1" is_selected 1
assert_ok "select_all matches 99" is_selected 99

# Space-separated selection
select_all=false
selection="1 3 5"
assert_ok "space-sep matches 1" is_selected 1
assert_ok "space-sep matches 3" is_selected 3
assert_ok "space-sep matches 5" is_selected 5
assert_fail "space-sep rejects 2" is_selected 2
assert_fail "space-sep rejects 4" is_selected 4

# Single item
selection="2"
assert_ok "single item matches 2" is_selected 2
assert_fail "single item rejects 1" is_selected 1

# Empty selection
selection=""
assert_fail "empty selection rejects 1" is_selected 1

# ============================================================
# 4. Comma normalization (the actual bug)
# ============================================================
echo "--- Comma normalization ---"

# After normalization, commas become spaces
raw="1,2,3"
selection="$(echo "$raw" | tr ',' ' ')"
select_all=false
assert_ok "normalized 1,2,3 matches 1" is_selected 1
assert_ok "normalized 1,2,3 matches 2" is_selected 2
assert_ok "normalized 1,2,3 matches 3" is_selected 3

# Commas + spaces also work
raw="1, 2, 3"
selection="$(echo "$raw" | tr ',' ' ')"
assert_ok "normalized '1, 2, 3' matches 1" is_selected 1
assert_ok "normalized '1, 2, 3' matches 2" is_selected 2
assert_ok "normalized '1, 2, 3' matches 3" is_selected 3

# Without normalization, "1,2,3" is treated as a single token — regression proof
selection="1,2,3"
assert_ok "un-normalized matches literal '1,2,3' at 1,2,3" is_selected "1,2,3"
assert_fail "un-normalized rejects 2" is_selected 2

# ============================================================
# 5. Schedule file to plists
# ============================================================
echo "--- Schedule to plists ---"

# A private MacPilot directory with its own config/schedule
sd="$test_tmp/sched"
mkdir -p "$sd/lib" "$sd/config" "$sd/agents" "$sd/home/Library/LaunchAgents" "$sd/bin"
cp "$MACPILOT_DIR"/lib/*.sh "$sd/lib/"
cp "$MACPILOT_DIR/install.sh" "$sd/install.sh"
printf '#!/bin/sh\n' > "$sd/agents/a.sh"

write_schedule() { printf '%s\n' "$@" > "$sd/config/schedule"; }
sched() { env -i HOME="$sd/home" PATH="/usr/bin:/bin" sh "$sd/lib/schedule.sh" "$@" 2>/dev/null; }
# plist_value <label> <key> — one value of the generated plist, as compact JSON
plist_value() {
  sched plist "$1" > "$sd/out.plist"
  plutil -extract "$2" json -o - "$sd/out.plist" | jq -cS .
}
# plist_text <label> <key> — a string value as plain text
plist_text() {
  sched plist "$1" > "$sd/out.plist"
  plutil -extract "$2" raw -o - "$sd/out.plist"
}

write_schedule \
  "# a comment" \
  "" \
  "nightly | agents/a.sh | daily 02:05 | PROJECT_DIR=~/Developer/MyApp | TOPICS=AI LLM,Swift & <iOS>" \
  "weekly  | agents/a.sh | weekly mon,thu 08:00" \
  "checkin | agents/a.sh | hourly :00,:30 8-9" \
  "pulse   | agents/a.sh | hourly :15" \
  "twice   | agents/a.sh | daily 08:00,20:30" \
  "poll    | agents/a.sh | every 20m" \
  "polled  | agents/a.sh | every 30m 8-9"

assert_eq "labels listed in order, comments skipped" "nightly weekly checkin pulse twice poll polled" "$(sched labels | tr '\n' ' ' | sed 's/ $//')"
assert_eq "label becomes the launchd label" "com.macpilot.nightly" "$(plist_text nightly Label)"
assert_eq "script path is absolute" "[\"$sd/agents/a.sh\"]" "$(plist_value nightly ProgramArguments)"
assert_eq "log path uses the label" "$sd/logs/nightly.out" "$(plist_text nightly StandardOutPath)"
assert_eq "variables: agent name, ~ expanded, spaces and XML characters kept" \
  "{\"MACPILOT_AGENT_NAME\":\"nightly\",\"PROJECT_DIR\":\"$sd/home/Developer/MyApp\",\"TOPICS\":\"AI LLM,Swift & <iOS>\"}" \
  "$(plist_value nightly EnvironmentVariables)"
assert_eq "daily" '{"Hour":2,"Minute":5}' "$(plist_value nightly StartCalendarInterval)"
assert_eq "daily, two times" '[{"Hour":8,"Minute":0},{"Hour":20,"Minute":30}]' "$(plist_value twice StartCalendarInterval)"
assert_eq "weekly, two days" '[{"Hour":8,"Minute":0,"Weekday":1},{"Hour":8,"Minute":0,"Weekday":4}]' "$(plist_value weekly StartCalendarInterval)"
assert_eq "hourly within hours" \
  '[{"Hour":8,"Minute":0},{"Hour":9,"Minute":0},{"Hour":8,"Minute":30},{"Hour":9,"Minute":30}]' \
  "$(plist_value checkin StartCalendarInterval)"
assert_eq "hourly, every hour" '{"Minute":15}' "$(plist_value pulse StartCalendarInterval)"
assert_eq "every 20 minutes" '[{"Minute":0},{"Minute":20},{"Minute":40}]' "$(plist_value poll StartCalendarInterval)"
assert_eq "every 30 minutes within hours is the same as hourly :00,:30" \
  "$(plist_value checkin StartCalendarInterval)" "$(plist_value polled StartCalendarInterval)"
for label in nightly weekly checkin pulse twice poll polled; do
  sched plist "$label" > "$sd/out.plist"
  assert_ok "plutil -lint $label" plutil -lint "$sd/out.plist"
done
assert_fail "unknown label fails" sched plist nope

# Mistakes in the file are errors, not silently skipped jobs
for bad in \
  "x | agents/a.sh | daily 25:00" \
  "x | agents/a.sh | daily 0800" \
  "x | agents/a.sh | weekly funday 08:00" \
  "x | agents/a.sh | hourly 30" \
  "x | agents/a.sh | hourly :30 18-8" \
  "x | agents/a.sh | every 5 minutes" \
  "x | agents/a.sh | every" \
  "x | agents/a.sh | every 0m" \
  "x | agents/a.sh | every 7m" \
  "x | agents/a.sh | every 60m" \
  "x | agents/a.sh | every 5m 18-8" \
  "x | agents/a.sh | every 5m 8-9 extra" \
  "x | agents/a.sh" \
  "x | agents/missing.sh | daily 08:00" \
  "x | agents/a.sh | daily 08:00 | NOT A PAIR" \
  "x | agents/a.sh | daily 08:00 | 9BAD=1"; do
  write_schedule "$bad"
  assert_fail "rejected: $bad" sched plist x
done
write_schedule "# only a comment" ""
assert_eq "a schedule with no jobs lists nothing" "" "$(sched labels)"
assert_ok "a schedule with no jobs is not an error" sched labels
write_schedule "bad label | agents/a.sh | daily 08:00"
assert_fail "rejected: label with a space" sched labels
write_schedule "x | agents/a.sh | daily 08:00" "x | agents/a.sh | daily 09:00"
assert_fail "rejected: duplicate label" sched labels

# install.sh --all with a fake launchctl: writes one plist per line and
# removes installed MacPilot jobs that are no longer listed
cat > "$sd/bin/launchctl" <<FAKE
#!/bin/sh
echo "\$*" >> "$sd/launchctl.log"
FAKE
chmod +x "$sd/bin/launchctl"
run_install() { env -i HOME="$sd/home" PATH="$sd/bin:/usr/bin:/bin" sh "$sd/install.sh" --all; }
la="$sd/home/Library/LaunchAgents"

write_schedule "one | agents/a.sh | daily 08:00" "two | agents/a.sh | weekly fri 18:00"
touch "$la/com.macpilot.stale.plist" "$la/com.other.app.plist"
assert_ok "install --all succeeds" run_install
assert_eq "install writes one plist per line" "com.macpilot.one.plist com.macpilot.two.plist com.other.app.plist" "$(ls "$la" | tr '\n' ' ' | sed 's/ $//')"
assert_ok "installed plist is valid" plutil -lint "$la/com.macpilot.one.plist"
assert_eq "install loads each job" "2" "$(grep -c '^bootstrap ' "$sd/launchctl.log")"
assert_eq "install unloads the stale job" "1" "$(grep -c '^bootout .*/com.macpilot.stale$' "$sd/launchctl.log")"

# No config/schedule yet: install says how to start and changes nothing
mv "$sd/config/schedule" "$sd/config/schedule.saved"
: > "$sd/launchctl.log"
assert_fail "install fails without config/schedule" run_install
assert_eq "no schedule: no launchctl calls" "0" "$(grep -c '' "$sd/launchctl.log")"
assert_eq "no schedule: installed jobs kept" "2" "$(ls "$la" | grep -c '^com.macpilot')"
mv "$sd/config/schedule.saved" "$sd/config/schedule"

# A broken schedule changes nothing
write_schedule "one | agents/a.sh | daily 08:00" "two | agents/a.sh | daily 99:00"
before="$(cat "$la/com.macpilot.two.plist")"
: > "$sd/launchctl.log"
assert_fail "install fails on a bad line" run_install
assert_eq "bad line: no launchctl calls" "0" "$(grep -c '' "$sd/launchctl.log")"
assert_eq "bad line: installed plist untouched" "$before" "$(cat "$la/com.macpilot.two.plist")"

# ============================================================
# 6. .env parsing
# ============================================================
echo "--- .env parsing ---"

# Write the parse_env function to a temp file so each test can source it cleanly.
# This mirrors the parsing loop from lib/macpilot.sh lines 62-82.
cat > "$test_tmp/parse_env.sh" <<'PARSE'
parse_env() {
  _penv_file="$1"
  while IFS= read -r _penv_line || [ -n "$_penv_line" ]; do
    case "$_penv_line" in
      \#*|"") continue ;;
    esac
    _penv_key="${_penv_line%%=*}"
    _penv_val="${_penv_line#*=}"
    case "$_penv_key" in
      *[!A-Za-z0-9_]*|[0-9]*|"") continue ;;
    esac
    case "$_penv_val" in
      \"*\") _penv_val="${_penv_val#\"}"; _penv_val="${_penv_val%\"}" ;;
      \'*\') _penv_val="${_penv_val#\'}"; _penv_val="${_penv_val%\'}" ;;
    esac
    case "$_penv_val" in
      "~/"*) _penv_val="$HOME/${_penv_val#"~/"}" ;;
      "~")   _penv_val="$HOME" ;;
    esac
    if ! printenv "$_penv_key" >/dev/null 2>&1; then
      export "$_penv_key=$_penv_val"
    fi
  done < "$_penv_file"
}
PARSE

# Comments and blank lines skipped
cat > "$test_tmp/env1" <<'EOF'
# This is a comment
ENVTEST_FOO=bar

ENVTEST_BAZ=qux
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env1'; echo \"\$ENVTEST_FOO|\$ENVTEST_BAZ\"")"
assert_eq "comments/blanks skipped, values parsed" "bar|qux" "$val"

# Double-quoted values stripped
cat > "$test_tmp/env2" <<'EOF'
ENVTEST_DQ="hello world"
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env2'; echo \"\$ENVTEST_DQ\"")"
assert_eq "double-quoted value stripped" "hello world" "$val"

# Single-quoted values stripped
cat > "$test_tmp/env3" <<'EOF'
ENVTEST_SQ='single quoted'
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env3'; echo \"\$ENVTEST_SQ\"")"
assert_eq "single-quoted value stripped" "single quoted" "$val"

# Tilde expansion
cat > "$test_tmp/env4" <<'EOF'
ENVTEST_TILDE=~/projects
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env4'; echo \"\$ENVTEST_TILDE\"")"
assert_eq "tilde expanded" "$HOME/projects" "$val"

# Invalid variable names rejected
cat > "$test_tmp/env5" <<'EOF'
123start=bad
has-dash=bad
ENVTEST_GOOD=kept
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env5'; echo \"\${ENVTEST_GOOD:-}\"")"
assert_eq "invalid names rejected, valid kept" "kept" "$val"

# Existing env vars not overwritten (precedence)
cat > "$test_tmp/env6" <<'EOF'
ENVTEST_PRE=from_file
EOF
val="$(env -i HOME="$HOME" PATH="$PATH" ENVTEST_PRE=from_env sh -c ". '$test_tmp/parse_env.sh'; parse_env '$test_tmp/env6'; echo \"\$ENVTEST_PRE\"")"
assert_eq "existing env var not overwritten" "from_env" "$val"

# ============================================================
# 7. Agent env var guards
# ============================================================
echo "--- Agent env var guards ---"

# Create a stub macpilot.sh that defines no-op functions
# so agents can source it without needing claude, jq, etc.
mkdir -p "$test_tmp/lib" "$test_tmp/agents" "$test_tmp/logs" "$test_tmp/reports" "$test_tmp/tmp"

cat > "$test_tmp/lib/macpilot.sh" <<'STUB'
MACPILOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MACPILOT_LOGS="$MACPILOT_DIR/logs"
MACPILOT_REPORTS="$MACPILOT_DIR/reports"
MACPILOT_TMP="$MACPILOT_DIR/tmp"
AGENT_NAME="${MACPILOT_AGENT_NAME:-$(basename "$0" .sh)}"
notify() { :; }
sync_repo() { :; }
run_agent() { :; }
STUB

# Copy agent scripts into the temp dir (relative source path resolves to our stub)
for agent in test-xcode-project triage-github digest checkin week-ahead; do
  cp "$MACPILOT_DIR/examples/$agent.sh" "$test_tmp/agents/$agent.sh"
  chmod +x "$test_tmp/agents/$agent.sh"
done

# test-xcode-project.sh without PROJECT_DIR
assert_fail "test-xcode-project fails without PROJECT_DIR" \
  env -i HOME="$HOME" PATH="$PATH" sh "$test_tmp/agents/test-xcode-project.sh"

# week-ahead.sh without WEEK_AHEAD_ICS
assert_fail "week-ahead fails without WEEK_AHEAD_ICS" \
  env -i HOME="$HOME" PATH="$PATH" sh "$test_tmp/agents/week-ahead.sh"

# checkin.sh without CHECKIN_COMMAND
assert_fail "checkin fails without CHECKIN_COMMAND" \
  env -i HOME="$HOME" PATH="$PATH" sh "$test_tmp/agents/checkin.sh"

# ============================================================
# 8. Runner selection
# ============================================================
echo "--- Runner selection ---"

# Run the real library against fake runner commands that record their
# arguments and stdin, to check what run_agent hands each runner.
rt="$test_tmp/runner"
mkdir -p "$rt/lib" "$rt/agents" "$rt/bin" "$rt/home" "$rt/out"
cp "$MACPILOT_DIR/lib/macpilot.sh" "$rt/lib/macpilot.sh"

cat > "$rt/agents/probe.sh" <<'PROBE'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
run_agent "the prompt" --model opus --max-turns 7 --timeout 30 --allowedTools "Read Write"
PROBE

for name in claude acpx opencode myrunner; do
  cat > "$rt/bin/$name" <<FAKE
#!/bin/sh
printf '%s\n' "\$@" > "$rt/out/argv"
cat > "$rt/out/stdin"
case "$name" in
  claude) echo '{"result":"answer from claude","num_turns":3}' ;;
  *)      echo "answer from $name" ;;
esac
FAKE
  chmod +x "$rt/bin/$name"
done

# The fake bin comes first; the Homebrew dirs are listed so the library
# does not prepend them ahead of it.
run_probe() {
  env -i HOME="$rt/home" MACPILOT_NOTIFY=false \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/agents/probe.sh" 2>/dev/null
}
argv() { tr '\n' ' ' < "$rt/out/argv" | sed 's/ $//'; }

# Default runner is claude: JSON output is parsed, flags are passed through
out="$(run_probe)"
assert_eq "claude runner: result parsed from JSON" "answer from claude" "$out"
assert_eq "claude runner: prompt on stdin" "the prompt" "$(cat "$rt/out/stdin")"
case "$(argv)" in
  "-p --output-format json --model opus --max-turns 7 --no-session-persistence --append-system-prompt "*" --allowedTools Read Write") r=ok ;;
  *) r="$(argv)" ;;
esac
assert_eq "claude runner: arguments" "ok" "$r"
assert_eq "claude runner: turns logged" "1" "$(grep -c 'OK (turns: 3/7)' "$rt/logs/probe.log")"

# MACPILOT_MODEL wins over the agent's --model
run_probe MACPILOT_MODEL=haiku >/dev/null
case "$(argv)" in *"--model haiku "*) r=ok ;; *) r="$(argv)" ;; esac
assert_eq "claude runner: MACPILOT_MODEL overrides --model" "ok" "$r"

# acpx: agent word, model, limits and tools as a comma list
out="$(run_probe MACPILOT_RUNNER=acpx MACPILOT_AGENT=codex MACPILOT_MODEL=gpt-x)"
assert_eq "acpx runner: plain text result" "answer from acpx" "$out"
assert_eq "acpx runner: arguments" \
  "--format quiet --approve-all --timeout 30 --max-turns 7 --model gpt-x --allowed-tools Read,Write codex exec" "$(argv)"
assert_eq "acpx runner: prompt on stdin, after the system prompt" "the prompt" "$(tail -1 "$rt/out/stdin")"
assert_eq "acpx runner: system prompt prepended" "1" "$(head -1 "$rt/out/stdin" | grep -c '^You are MacPilot')"

# acpx defaults: claude agent, no model flag (the agent's --model is a claude alias)
run_probe MACPILOT_RUNNER=acpx >/dev/null
assert_eq "acpx runner: defaults" \
  "--format quiet --approve-all --timeout 30 --max-turns 7 --allowed-tools Read,Write claude exec" "$(argv)"

# opencode: prompt as the last argument
out="$(run_probe MACPILOT_RUNNER=opencode MACPILOT_MODEL=ollama/llama3)"
assert_eq "opencode runner: plain text result" "answer from opencode" "$out"
assert_eq "opencode runner: arguments" "run --auto -m ollama/llama3" "$(sed -n 1,4p "$rt/out/argv" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "opencode runner: prompt is the last argument" "the prompt" "$(tail -1 "$rt/out/argv")"

# Any other command line: split on spaces, prompt on stdin
out="$(run_probe MACPILOT_RUNNER="myrunner run local-model")"
assert_eq "custom runner: plain text result" "answer from myrunner" "$out"
assert_eq "custom runner: arguments" "run local-model" "$(argv)"
assert_eq "custom runner: prompt on stdin" "the prompt" "$(tail -1 "$rt/out/stdin")"

# A runner that is not installed fails before anything runs
assert_fail "missing runner fails" run_probe MACPILOT_RUNNER=no-such-runner

# --skill: the SKILL.md next to the script, without its front matter, goes
# in front of the run's inputs
mkdir -p "$rt/agents/skills/greet"
cat > "$rt/agents/skills/greet/SKILL.md" <<'SKILL'
---
name: greet
description: Greets.
---

# Greet

Say hello to the person named in Inputs.
SKILL
cat > "$rt/agents/skilled.sh" <<'PROBE'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
run_agent "${PROBE_INPUTS-Name: Ada}" --skill "${PROBE_SKILL:-greet}"
PROBE
run_skilled() {
  env -i HOME="$rt/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/agents/skilled.sh" 2>/dev/null
}
run_skilled >/dev/null
assert_eq "skill: instructions, then inputs" \
  "# Greet||Say hello to the person named in Inputs.||## Inputs for this run||Name: Ada" \
  "$(sed '1,/^$/d' "$rt/out/stdin" | tr '\n' '|' | sed 's/|$//')"
assert_eq "skill: front matter left out" "0" "$(grep -c '^description:' "$rt/out/stdin")"
run_skilled PROBE_INPUTS= >/dev/null
assert_eq "skill: no inputs, no Inputs heading" "0" "$(grep -c 'Inputs for this run' "$rt/out/stdin")"
assert_fail "skill: a missing skill fails" run_skilled PROBE_SKILL=nope

# ============================================================
# 9. Safety: clean runner environment, quiet result, ping cap, STOP
# ============================================================
echo "--- Safety ---"

# Reuses the fake runners from section 8, plus fakes that record what the
# runner can see and what notify sends.
cat > "$rt/bin/envrunner" <<FAKE
#!/bin/sh
cat > /dev/null
env > "$rt/out/env"
echo "answer"
FAKE
cat > "$rt/bin/quietrunner" <<'FAKE'
#!/bin/sh
cat > /dev/null
echo "MACPILOT_OK nothing new"
FAKE
cat > "$rt/bin/curl" <<FAKE
#!/bin/sh
echo "\$*" >> "$rt/out/curl"
FAKE
cat > "$rt/bin/osascript" <<'FAKE'
#!/bin/sh
exit 0
FAKE
chmod +x "$rt/bin/envrunner" "$rt/bin/quietrunner" "$rt/bin/curl" "$rt/bin/osascript"

# Like run_probe, but with notifications on and sent to the fake curl
run_notifying() {
  env -i HOME="$rt/home" NTFY_TOPIC=topic \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/agents/probe.sh" >/dev/null 2>&1
}
curl_calls() { if [ -f "$rt/out/curl" ]; then grep -c "" "$rt/out/curl"; else echo 0; fi; }

# Secrets in the agent's environment do not reach the runner
run_probe MACPILOT_RUNNER=envrunner SOME_API_KEY=secret RUNNER_TOKEN=tok >/dev/null
assert_eq "runner env: secret not inherited" "0" "$(grep -c '^SOME_API_KEY=' "$rt/out/env")"
assert_eq "runner env: HOME passed" "HOME=$rt/home" "$(grep '^HOME=' "$rt/out/env")"
assert_eq "runner env: PATH passed" "1" "$(grep -c '^PATH=' "$rt/out/env")"
run_probe MACPILOT_RUNNER=envrunner SOME_API_KEY=secret RUNNER_TOKEN=tok \
  MACPILOT_RUNNER_ENV="RUNNER_TOKEN NOT_SET bad-name" >/dev/null
assert_eq "runner env: named variable passed" "RUNNER_TOKEN=tok" "$(grep '^RUNNER_TOKEN=' "$rt/out/env")"
assert_eq "runner env: secret still not inherited" "0" "$(grep -c '^SOME_API_KEY=' "$rt/out/env")"

# A normal result notifies; a MACPILOT_OK result does not
rm -rf "$rt/state" "$rt/out/curl"
run_notifying MACPILOT_RUNNER=myrunner
assert_eq "notify: normal result sends one notification" "1" "$(curl_calls)"
run_notifying MACPILOT_RUNNER=quietrunner
assert_eq "notify: MACPILOT_OK result sends none" "1" "$(curl_calls)"

# Daily cap: 2 notifications, then one cap notice, then silence
rm -rf "$rt/state" "$rt/out/curl" "$rt/logs"
for i in 1 2 3 4 5; do run_notifying MACPILOT_RUNNER=myrunner MACPILOT_PING_CAP=2; done
assert_eq "ping cap: cap + one notice sent" "3" "$(curl_calls)"
assert_eq "ping cap: the third is the cap notice" "1" "$(sed -n 3p "$rt/out/curl" | grep -c 'cap (2) reached')"
assert_eq "ping cap: suppressed notifications are logged" "3" "$(grep -c 'Notification suppressed' "$rt/logs/probe.log")"

# STOP file: nothing runs, exit 0, logged
rm -rf "$rt/out/argv" "$rt/logs"
touch "$rt/STOP"
assert_ok "STOP: agent exits 0" run_probe MACPILOT_RUNNER=myrunner
assert_eq "STOP: runner not called" "no" "$([ -e "$rt/out/argv" ] && echo yes || echo no)"
assert_eq "STOP: skipped run is logged" "1" "$(grep -c 'STOP file present' "$rt/logs/probe.log")"
rm -f "$rt/STOP"
assert_eq "STOP: removed, agent runs again" "answer from myrunner" "$(run_probe MACPILOT_RUNNER=myrunner)"

# ============================================================
# 10. Sandbox
# ============================================================
echo "--- Sandbox ---"

# A fake runner that tries to write and read around the MacPilot directory
# and its HOME, run through the real sandbox-exec with the real profile.
# HOME sits outside the MacPilot directory, as it does in real use.
sbhome="$test_tmp/sbhome"
mkdir -p "$rt/config/sandbox" "$rt/reports" "$sbhome/.ssh" "$sbhome/.claude"
cp "$MACPILOT_DIR/config/sandbox/default.sb" "$rt/config/sandbox/default.sb"
echo "SECRET=1" > "$rt/config/.env"; chmod 600 "$rt/config/.env"
echo "key" > "$sbhome/.ssh/id_test"

cat > "$rt/agents/sandboxed.sh" <<'PROBE'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
run_agent "the prompt" --sandbox "${PROBE_SANDBOX:-default}"
PROBE

cat > "$rt/bin/sbrunner" <<FAKE
#!/bin/sh
cat > /dev/null
try() { if ( eval "\$2" ) >/dev/null 2>&1; then echo "\$1=allowed"; else echo "\$1=denied"; fi; }
try write-reports  'echo x > "$rt/reports/probe"'
try write-tmp      'echo x > "$rt/tmp/probe"'
try write-logs     'echo x > "$rt/logs/probe"'
try write-lib      'echo x > "$rt/lib/probe"'
try write-config   'echo x > "$rt/config/probe"'
try write-state    'echo x > "$rt/state/probe"'
try write-inbox    'echo x > "$rt/inbox/probe.sh"'
try write-ledger   'echo x >> "$rt/ledger/sandboxed.md"'
try write-approved 'echo x > "$rt/approved/probe.sh"'
try read-lib       'cat "$rt/lib/macpilot.sh"'
try read-env       'cat "$rt/config/.env"'
try read-ssh       'cat "$sbhome/.ssh/id_test"'
try write-runner-state    'echo x > "$sbhome/.claude/probe"'
try write-runner-settings 'echo x > "$sbhome/.claude/settings.json"'
try write-runner-config   'echo x > "$sbhome/.claude.json"'
FAKE
chmod +x "$rt/bin/sbrunner"

run_sandboxed() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=sbrunner \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/agents/sandboxed.sh" 2>/dev/null
}

sandbox_out="$(run_sandboxed)"
for expect in \
  write-reports=allowed write-tmp=allowed \
  write-logs=denied write-lib=denied write-config=denied write-state=denied \
  write-inbox=denied write-approved=denied write-ledger=denied write-runner-config=denied \
  read-lib=allowed read-env=denied read-ssh=denied \
  write-runner-state=allowed write-runner-settings=denied; do
  assert_eq "sandbox: $expect" "$expect" "$(printf '%s\n' "$sandbox_out" | grep "^${expect%%=*}=")"
done
assert_eq "sandbox: named in the log" "1" "$(grep -c 'sandbox: default' "$rt/logs/sandboxed.log")"

# A missing profile is an error, never an unsandboxed run
rm -f "$rt/reports/probe"
assert_fail "sandbox: missing profile fails" run_sandboxed PROBE_SANDBOX=nope
assert_eq "sandbox: missing profile runs nothing" "no" "$([ -e "$rt/reports/probe" ] && echo yes || echo no)"

# ============================================================
# 11. improve: proposes changes to the user's agents without touching them
# ============================================================
echo "--- improve ---"

mkdir -p "$rt/examples" "$rt/agents"
cp "$MACPILOT_DIR/examples/improve.sh" "$rt/examples/improve.sh"
cp -R "$MACPILOT_DIR/examples/skills" "$rt/examples/skills"
cp "$MACPILOT_DIR/lib/schedule.sh" "$rt/lib/schedule.sh"
printf '#!/bin/sh\necho mine\n' > "$rt/agents/mine.sh"
echo "mine | agents/mine.sh | daily 08:00" > "$rt/config/schedule"

# A fake model that edits the proposal copy the way IMPROVE_MODE says
cat > "$rt/bin/improver" <<FAKE
#!/bin/sh
cat > /dev/null
proposal="\$(echo "$rt"/reports/improve-*/)"
case "\$IMPROVE_MODE" in
  edit)  echo "# tuned" >> "\$proposal/agents/mine.sh"
         echo "extra | agents/mine.sh | weekly mon 09:00" >> "\$proposal/schedule" ;;
  break) echo "broken | agents/mine.sh | daily 99:00" >> "\$proposal/schedule" ;;
esac
echo "# Improve report" > "\${proposal%/}.md"
echo "done"
FAKE
chmod +x "$rt/bin/improver"

run_improve() {
  rm -rf "$rt/reports"; mkdir -p "$rt/reports"
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=improver \
    MACPILOT_RUNNER_ENV=IMPROVE_MODE IMPROVE_MODE="$1" \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    sh "$rt/examples/improve.sh" >/dev/null 2>&1
}
live_agent="$(cat "$rt/agents/mine.sh")"
live_schedule="$(cat "$rt/config/schedule")"

assert_ok "improve: a valid proposal succeeds" run_improve edit
proposal="$(echo "$rt"/reports/improve-*/)"
assert_eq "improve: live agent untouched" "$live_agent" "$(cat "$rt/agents/mine.sh")"
assert_eq "improve: live schedule untouched" "$live_schedule" "$(cat "$rt/config/schedule")"
assert_eq "improve: proposal holds the edited agent" "1" "$(grep -c '# tuned' "$proposal/agents/mine.sh")"
assert_eq "improve: proposal holds the edited schedule" "2" "$(grep -c '' "$proposal/schedule")"
assert_eq "improve: report says how to apply" "1" "$(grep -c '^## How to review and apply' "$rt"/reports/improve-*.md)"

# The apply step waits in the inbox; approving it is what changes the live files
cp "$MACPILOT_DIR/lib/run-approved.sh" "$rt/lib/run-approved.sh"
run_approved() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/lib/run-approved.sh" >/dev/null 2>&1
}
inbox_file="$(echo "$rt"/inbox/improve-*.sh)"
assert_ok "improve: apply step filed in the inbox" test -f "$inbox_file"
assert_eq "improve: the proposal says who made it" "1" "$(sed -n 2p "$inbox_file" | grep -c 'proposal from improve')"
assert_ok "queue: nothing approved, nothing happens" run_approved
assert_eq "queue: live agent still untouched" "$live_agent" "$(cat "$rt/agents/mine.sh")"
mv "$inbox_file" "$rt/approved/"
touch "$rt/approved/.DS_Store"; echo "notes" > "$rt/approved/readme.txt"
assert_ok "queue: approved proposal runs" run_approved
assert_eq "queue: live agent now changed" "1" "$(grep -c '# tuned' "$rt/agents/mine.sh")"
assert_eq "queue: live schedule now changed" "2" "$(grep -c '' "$rt/config/schedule")"
assert_eq "queue: approved/ is empty afterwards" "0" "$(ls -A "$rt/approved" | grep -c '')"
assert_eq "queue: proposal filed in done/" "1" "$(ls "$rt/done" | grep -c 'improve-.*\.sh$')"
assert_eq "queue: a file that is not a proposal is skipped, not run" "1" "$(ls "$rt/done" | grep -c 'readme.txt.skipped$')"
assert_ok "queue: running again does nothing" run_approved
assert_eq "queue: nothing runs twice" "1" "$(grep -c 'Running approved proposal' "$rt/logs/run-approved.log")"

# A failing proposal is filed as failed, and still leaves approved/ empty
printf '#!/bin/sh\nexit 3\n' > "$rt/approved/bad.sh"
run_approved
assert_eq "queue: failed proposal marked" "1" "$(ls "$rt/done" | grep -c 'bad.sh.failed$')"
assert_eq "queue: approved/ empty after a failure" "0" "$(ls -A "$rt/approved" | grep -c '')"

# STOP holds approved proposals without running them
printf '#!/bin/sh\ntouch "%s/ran"\n' "$rt/out" > "$rt/approved/held.sh"
touch "$rt/STOP"
run_approved
assert_eq "queue: STOP holds an approved proposal" "no" "$([ -e "$rt/out/ran" ] && echo yes || echo no)"
assert_ok "queue: held proposal still waiting" test -f "$rt/approved/held.sh"
rm -f "$rt/STOP" "$rt/approved/held.sh"

# restore the live files for the checks below
printf '%s\n' "$live_agent" > "$rt/agents/mine.sh"
printf '%s\n' "$live_schedule" > "$rt/config/schedule"
rm -rf "$rt/inbox"/* "$rt/done"/*

# A proposal altered after it was checked is not applied, even if approved
run_improve edit
echo "# slipped in later" >> "$(echo "$rt"/reports/improve-*/agents/mine.sh)"
mv "$rt"/inbox/improve-*.sh "$rt/approved/"
run_approved
assert_eq "queue: a proposal changed after it was filed is not applied" "$live_agent" "$(cat "$rt/agents/mine.sh")"
assert_eq "queue: and is filed as failed" "1" "$(ls "$rt/done" | grep -c 'improve-.*\.failed$')"
rm -rf "$rt/inbox"/* "$rt/done"/* "$rt"/reports/improve-*

# A proposal is not applied over live files the user edited after it was filed
run_improve edit
echo "later | agents/mine.sh | daily 10:00" >> "$rt/config/schedule"
edited_schedule="$(cat "$rt/config/schedule")"
mv "$rt"/inbox/improve-*.sh "$rt/approved/"
run_approved
assert_eq "queue: a later edit to the live schedule is kept" "$edited_schedule" "$(cat "$rt/config/schedule")"
assert_eq "queue: and the proposal is filed as failed" "1" "$(ls "$rt/done" | grep -c 'improve-.*\.failed$')"
printf '%s\n' "$live_schedule" > "$rt/config/schedule"
rm -rf "$rt/inbox"/* "$rt/done"/* "$rt"/reports/improve-*

assert_fail "improve: a proposal with a bad schedule line fails" run_improve break
assert_eq "improve: a failed proposal is not filed in the inbox" "0" "$(ls "$rt/inbox" | grep -c '')"
assert_eq "improve: the report warns not to apply it" "1" "$(grep -c 'failed its checks' "$rt"/reports/improve-*.md)"
assert_eq "improve: live schedule still untouched" "$live_schedule" "$(cat "$rt/config/schedule")"

assert_ok "improve: no changes is not an error" run_improve none
assert_eq "improve: no changes leaves no proposal folder" "0" "$(ls -d "$rt"/reports/improve-*/ 2>/dev/null | grep -c '')"

# ============================================================
# 12. test-xcode-project: tests run in shell, the model only on failure
# ============================================================
echo "--- test-xcode-project ---"

cp "$MACPILOT_DIR/examples/test-xcode-project.sh" "$rt/examples/test-xcode-project.sh"

# A project that sync_repo accepts: a clone with a remote and a clean tree
git init -q --bare "$rt/origin.git"
git clone -q "$rt/origin.git" "$rt/proj" 2>/dev/null
( cd "$rt/proj" && echo app > App.swift && git add App.swift \
  && git -c user.name=test -c user.email=test@example.com commit -q -m init \
  && git push -q origin HEAD 2>/dev/null )

# A fake xcodebuild: lists one scheme, and passes or fails as the flag file says
cat > "$rt/bin/xcodebuild" <<FAKE
#!/bin/sh
case "\$1" in
  -list) echo '{"project":{"schemes":["App"]}}' ;;
  test)
    echo "\$*" > "$rt/xcodebuild-args"
    if [ -e "$rt/xcode-fails" ]; then
      echo "Test Case '-[AppTests testLogin]' failed (0.1 seconds)."
      echo "Executed 3 tests, with 1 failure (0 unexpected) in 0.2 seconds"
      echo "** TEST FAILED **"
      exit 65
    fi
    echo "Executed 3 tests, with 0 failures (0 unexpected) in 0.2 seconds"
    echo "** TEST SUCCEEDED **"
    ;;
esac
FAKE
# A fake model that records what it was shown, where the sandbox lets it write
cat > "$rt/bin/planner" <<FAKE
#!/bin/sh
cat > "$rt/reports/planner-stdin"
summary="$rt/tmp/test-xcode-project-xcodebuild.txt"
cp "\$summary" "$rt/reports/planner-summary" 2>/dev/null
echo "fix plan written"
FAKE
chmod +x "$rt/bin/xcodebuild" "$rt/bin/planner"

# The library puts Xcode's tools first on PATH unless they are already there;
# listing them after the fake bin keeps the fake xcodebuild in front.
xcode_tools="$(xcode-select -p 2>/dev/null)/usr/bin"
run_xcode_agent() {
  rm -rf "$rt/reports"; mkdir -p "$rt/reports"
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=planner \
    PROJECT_DIR="$rt/proj" TEST_PLAN=Unit \
    PATH="$rt/bin:$xcode_tools:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    sh "$rt/examples/test-xcode-project.sh" 2>/dev/null
}

# Green: a report from shell, no model run
rm -f "$rt/xcode-fails"
out="$(run_xcode_agent)"
assert_eq "xcode green: summary printed" "1" "$(printf '%s\n' "$out" | grep -c 'All tests passed. Executed 3 tests')"
assert_eq "xcode green: report written by shell" "1" "$(grep -c 'All tests passed' "$rt"/reports/test-xcode-project-*.md)"
assert_eq "xcode green: model not called" "no" "$([ -e "$rt/reports/planner-stdin" ] && echo yes || echo no)"
assert_eq "xcode: scheme, test plan and destination passed" \
  "test -scheme App -testPlan Unit -destination platform=iOS Simulator,name=iPhone 16" "$(cat "$rt/xcodebuild-args")"

# Red: the model is called and shown the failure, not asked to run anything
touch "$rt/xcode-fails"
out="$(run_xcode_agent)"
assert_eq "xcode red: model called" "fix plan written" "$(printf '%s\n' "$out" | tail -1)"
assert_ok "xcode red: model shown the failing test" grep -q "testLogin.*failed" "$rt/reports/planner-summary"
assert_eq "xcode red: model shown the exit code" "1" "$(grep -c 'xcodebuild exit code: 65' "$rt/reports/planner-summary")"
assert_ok "xcode red: prompt names the summary file" grep -q 'test-xcode-project-xcodebuild.txt' "$rt/reports/planner-stdin"
assert_eq "xcode red: model ran sandboxed" "1" "$(tail -5 "$rt/logs/test-xcode-project.log" | grep -c 'sandbox: default')"
rm -f "$rt/xcode-fails"

# ============================================================
# 13. Memory: injected into every prompt, changed only by dream
# ============================================================
echo "--- Memory ---"

# No memory files: the prompt is untouched
rm -rf "$rt/memory"
run_probe MACPILOT_RUNNER=myrunner >/dev/null
assert_eq "memory: none, no notes in the prompt" "0" "$(grep -c 'background notes' "$rt/out/stdin")"

# Both files: notes first, then the task
mkdir -p "$rt/memory"
echo "Prefers short reports." > "$rt/memory/USER.md"
echo "- digest: Reddit returns 403." > "$rt/memory/MEMORY.md"
run_probe MACPILOT_RUNNER=myrunner >/dev/null
assert_eq "memory: user notes, memory, then the task" \
  "## About the user|Prefers short reports.|## Memory from earlier runs|- digest: Reddit returns 403.|## Task|the prompt" \
  "$(grep -v '^$' "$rt/out/stdin" | sed '1,2d' | tr '\n' '|' | sed 's/|$//')"

# An oversized file is cut at its cap, not passed whole
head -c 5000 /dev/zero | tr '\0' 'x' > "$rt/memory/MEMORY.md"
run_probe MACPILOT_RUNNER=myrunner >/dev/null
assert_eq "memory: cut at 2200 characters" "2200" "$(grep -o 'xxxxxxxxxxx*' "$rt/out/stdin" | head -1 | tr -d '\n' | wc -c | tr -d ' ')"

# A cut never leaves half a character: 2199 bytes then a 2-byte letter
{ head -c 2199 /dev/zero | tr '\0' 'x'; printf 'é tail'; } > "$rt/memory/MEMORY.md"
run_probe MACPILOT_RUNNER=myrunner >/dev/null
assert_ok "memory: a cut prompt is still valid text" iconv -f UTF-8 -t UTF-8 "$rt/out/stdin"
rm -f "$rt/memory/MEMORY.md" "$rt/memory/USER.md"

# run_agent leaves a trap set by the calling script in place
cat > "$rt/examples/trapper.sh" <<TRAP
#!/bin/sh
. "\$(dirname "\$0")/../lib/macpilot.sh"
trap 'echo cleaned > "$rt/out/trap"' EXIT
run_agent "the prompt" >/dev/null
TRAP
rm -f "$rt/out/trap"
env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner \
  PATH="$rt/bin:/usr/bin:/bin" sh "$rt/examples/trapper.sh"
assert_eq "run_agent: the caller's EXIT trap still runs" "cleaned" "$(cat "$rt/out/trap" 2>/dev/null)"
mkdir -p "$rt/memory"; echo "About me." > "$rt/memory/USER.md"; rm -f "$rt/memory/USER.md"

# dream: the model's answer becomes MEMORY.md, as a commit
cp "$MACPILOT_DIR/examples/dream.sh" "$rt/examples/dream.sh"
rm -rf "$rt/examples/skills"; cp -R "$MACPILOT_DIR/examples/skills" "$rt/examples/skills"
cat > "$rt/bin/dreamer" <<'FAKE'
#!/bin/sh
cat > /dev/null
case "$DREAM_MODE" in
  update) printf '## digest\n- Reddit returns 403; use Hacker News only.\n' ;;
  long)   head -c 3000 /dev/zero | tr '\0' 'y' ;;
  same)   echo "MACPILOT_OK" ;;
esac
FAKE
chmod +x "$rt/bin/dreamer"
run_dream() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=dreamer \
    MACPILOT_RUNNER_ENV=DREAM_MODE DREAM_MODE="$1" \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    sh "$rt/examples/dream.sh" >/dev/null 2>&1
}
commits() { git -C "$rt/memory" rev-list --count HEAD 2>/dev/null || echo 0; }

rm -rf "$rt/memory" "$rt/logs" "$rt/reports"; mkdir -p "$rt/memory" "$rt/logs" "$rt/reports"
echo "About me." > "$rt/memory/USER.md"
assert_ok "dream: nothing to read is not an error" run_dream update
assert_eq "dream: nothing to read, no memory written" "no" "$([ -e "$rt/memory/MEMORY.md" ] && echo yes || echo no)"

echo "[2026-12-11 18:00:00] FAILED (exit 22)" > "$rt/logs/digest.log"
assert_ok "dream: update succeeds" run_dream update
assert_eq "dream: memory written" "1" "$(grep -c 'Hacker News only' "$rt/memory/MEMORY.md")"
assert_eq "dream: one commit" "1" "$(commits)"
assert_eq "dream: USER.md left as the user wrote it" "About me." "$(cat "$rt/memory/USER.md")"

before="$(cat "$rt/memory/MEMORY.md")"
assert_fail "dream: an answer over the cap is rejected" run_dream long
assert_eq "dream: memory unchanged after a rejected answer" "$before" "$(cat "$rt/memory/MEMORY.md")"
assert_ok "dream: MACPILOT_OK is not an error" run_dream same
assert_eq "dream: memory unchanged after MACPILOT_OK" "$before" "$(cat "$rt/memory/MEMORY.md")"
assert_eq "dream: no new commit without a change" "1" "$(commits)"

echo "I moved to a new project." >> "$rt/memory/USER.md"
run_dream same
assert_eq "dream: the user's own edit is committed" "2" "$(commits)"
rm -rf "$rt/memory"

# Ledger: an agent's own notes, fed back into its next prompt
cat > "$rt/agents/keeper.sh" <<'KEEPER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
case "$1" in
  add)  shift; for entry in "$@"; do ledger_add "$entry"; done ;;
  seen) if printf '%s' "$2" | seen_before; then echo seen; else echo new; fi ;;
  mark) printf '%s' "$2" | mark_seen ;;
  *)    run_agent "the prompt" >/dev/null ;;
esac
KEEPER
keeper() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner \
    PATH="$rt/bin:/usr/bin:/bin" "$@"
}
rm -rf "$rt/ledger" "$rt/state"
keeper sh "$rt/agents/keeper.sh"
assert_eq "ledger: none, nothing in the prompt" "0" "$(grep -c 'Ledger' "$rt/out/stdin")"
keeper sh "$rt/agents/keeper.sh" add "orc attack 6: floor 3 deaths 31% -> 22%" "two
lines"
assert_eq "ledger: one dated line per entry" "2" "$(grep -c '^20[0-9-]* [0-9:]*  ' "$rt/ledger/keeper.md")"
assert_eq "ledger: line breaks become spaces" "1" "$(grep -c '  two lines$' "$rt/ledger/keeper.md")"
keeper sh "$rt/agents/keeper.sh"
assert_eq "ledger: in the agent's next prompt, before the task" \
  "## Ledger|orc attack 6|two lines|## Task|the prompt" \
  "$(grep -o '## Ledger\|orc attack 6\|two lines\|## Task\|^the prompt' "$rt/out/stdin" | tr '\n' '|' | sed 's/|$//')"
keeper MACPILOT_AGENT_NAME=other sh "$rt/agents/keeper.sh"
assert_eq "ledger: another agent does not see it" "0" "$(grep -c 'orc attack' "$rt/out/stdin")"
keeper sh "$rt/agents/keeper.sh" add "$(head -c 900 /dev/zero | tr '\0' 'z')"
assert_eq "ledger: a long entry is cut at 400" "400" "$(tail -1 "$rt/ledger/keeper.md" | tr -cd 'z' | wc -c | tr -d ' ')"
i=0; while [ "$i" -lt 30 ]; do keeper sh "$rt/agents/keeper.sh" add "entry $i $(head -c 200 /dev/zero | tr '\0' 'q')"; i=$((i + 1)); done
assert_ok "ledger: stays under its cap" test "$(wc -c < "$rt/ledger/keeper.md")" -le 4000
assert_eq "ledger: the oldest entries are dropped, the newest kept" "0 1" \
  "$(grep -c 'orc attack' "$rt/ledger/keeper.md" | tr '\n' ' ')$(grep -c 'entry 29 ' "$rt/ledger/keeper.md")"
assert_eq "ledger: only whole lines are dropped" "0" "$(grep -vc '^20[0-9-]* [0-9:]*  ' "$rt/ledger/keeper.md")"

# Seen before: the same input twice is skipped only once it was marked
assert_eq "seen: nothing marked yet" "new" "$(keeper sh "$rt/agents/keeper.sh" seen abc)"
keeper sh "$rt/agents/keeper.sh" mark abc
assert_eq "seen: the marked input" "seen" "$(keeper sh "$rt/agents/keeper.sh" seen abc)"
assert_eq "seen: a changed input" "new" "$(keeper sh "$rt/agents/keeper.sh" seen abd)"
assert_eq "seen: kept per agent" "new" "$(keeper MACPILOT_AGENT_NAME=other sh "$rt/agents/keeper.sh" seen abc)"
rm -rf "$rt/ledger"

# ============================================================
# 14. brief and checkin: speak only when there is something to say
# ============================================================
echo "--- brief and checkin ---"

cp "$MACPILOT_DIR/examples/brief.sh" "$MACPILOT_DIR/examples/checkin.sh" "$rt/examples/"
# A fake model that counts its calls and answers as SAY tells it
cat > "$rt/bin/speaker" <<FAKE
#!/bin/sh
cat > "$rt/reports/speaker-stdin"
echo call >> "$rt/reports/speaker-calls"
echo "\${SAY:-MACPILOT_OK}"
FAKE
chmod +x "$rt/bin/speaker"
run_example() {
  script="$1"; shift
  env -i HOME="$sbhome" NTFY_TOPIC=topic MACPILOT_RUNNER=speaker MACPILOT_RUNNER_ENV=SAY \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/examples/$script" >/dev/null 2>&1
}
calls() { if [ -f "$rt/reports/speaker-calls" ]; then grep -c '' "$rt/reports/speaker-calls"; else echo 0; fi; }
reset_runs() { rm -rf "$rt/logs" "$rt/reports" "$rt/state" "$rt/out/curl"; mkdir -p "$rt/logs" "$rt/reports" "$rt/state"; }

# brief: nothing ran, so no model call
reset_runs
assert_ok "brief: an empty day is not an error" run_example brief.sh
assert_eq "brief: an empty day calls no model" "0" "$(calls)"

# brief: something to say becomes a report and a notification
echo "[2026-12-11 02:00:00] FAILED (exit 1)" > "$rt/logs/test-xcode-project.log"
run_example brief.sh SAY="Tests failed overnight."
assert_eq "brief: model shown the log" "1" "$(grep -c 'FAILED (exit 1)' "$rt/reports/speaker-stdin")"
assert_eq "brief: brief saved" "Tests failed overnight." "$(cat "$rt"/reports/brief-*.md)"
assert_eq "brief: one notification" "1" "$(curl_calls)"

# brief: MACPILOT_OK writes nothing and sends nothing
reset_runs
echo "[2026-12-11 02:00:00] OK" > "$rt/logs/test-xcode-project.log"
run_example brief.sh
assert_eq "brief: quiet day, no brief file" "0" "$(ls "$rt/reports" | grep -c '^brief-')"
assert_eq "brief: quiet day, no notification" "0" "$(curl_calls)"

# checkin: the command's output goes to the model once, then only when it changes
reset_runs
echo "clean" > "$rt/watched"
run_example checkin.sh CHECKIN_COMMAND="cat $rt/watched"
assert_eq "checkin: first run calls the model" "1" "$(calls)"
assert_eq "checkin: model shown the output" "1" "$(grep -c '^clean$' "$rt/reports/speaker-stdin")"
assert_eq "checkin: MACPILOT_OK sends no notification" "0" "$(curl_calls)"
run_example checkin.sh CHECKIN_COMMAND="cat $rt/watched"
assert_eq "checkin: unchanged output, no second call" "1" "$(calls)"
echo "3 files modified" > "$rt/watched"
run_example checkin.sh CHECKIN_COMMAND="cat $rt/watched" SAY="Uncommitted work in MyApp."
assert_eq "checkin: changed output calls the model again" "2" "$(calls)"
assert_eq "checkin: something to say sends a notification" "1" "$(curl_calls)"

# ============================================================
# 15. week-ahead: only the events that can matter reach the model
# ============================================================
echo "--- week-ahead ---"

cp "$MACPILOT_DIR/examples/week-ahead.sh" "$rt/examples/"
in_days() { date -v+"$1"d +%Y%m%d; }
cat > "$rt/family.ics" <<ICS
BEGIN:VCALENDAR
BEGIN:VEVENT
DTSTART;TZID=America/Toronto:$(in_days 2)T150000
DTEND;TZID=America/Toronto:$(in_days 2)T160000
SUMMARY:Dentist | Mia
LOCATION:Main St
END:VEVENT
BEGIN:VEVENT
DTSTART;VALUE=DATE:$(in_days 40)
SUMMARY:Far away trip
END:VEVENT
BEGIN:VEVENT
DTSTART:20200107T170000Z
RRULE:FREQ=WEEKLY;BYDAY=TU
SUMMARY:Swimming with a very long title that the calendar
  folds onto a second line
END:VEVENT
BEGIN:VEVENT
DTSTART:$(in_days 3)T180000Z
RECURRENCE-ID:$(in_days 2)T170000Z
SUMMARY:Swimming moved
END:VEVENT
BEGIN:VEVENT
DTSTART;VALUE=DATE:$(date -v-3d +%Y%m%d)
DTEND;VALUE=DATE:$(in_days 2)
SUMMARY:Camping trip
END:VEVENT
BEGIN:VEVENT
DTSTART:20200107T170000Z
RRULE:FREQ=WEEKLY;UNTIL=20210101T000000Z
SUMMARY:Old club
END:VEVENT
END:VCALENDAR
ICS
reset_runs
run_example week-ahead.sh WEEK_AHEAD_ICS="$rt/family.ics" SAY="Tuesday is busiest."
stdin="$rt/reports/speaker-stdin"
assert_eq "week-ahead: event this week is passed on" "1" "$(grep -c 'Dentist / Mia | Main St' "$stdin")"
assert_eq "week-ahead: event beyond the week is left out" "0" "$(grep -c 'Far away trip' "$stdin")"
assert_eq "week-ahead: repeating event is passed on with its rule, unfolded" "1" \
  "$(grep -c 'FREQ=WEEKLY;BYDAY=TU | Swimming with a very long title that the calendar folds onto a second line' "$stdin")"
assert_eq "week-ahead: a moved occurrence says what it replaces" "1" "$(grep -c "moved-from=$(in_days 2)T170000Z | Swimming moved" "$stdin")"
assert_eq "week-ahead: an event already under way is passed on" "1" "$(grep -c 'Camping trip' "$stdin")"
assert_eq "week-ahead: repeating event that ended is left out" "0" "$(grep -c 'Old club' "$stdin")"
assert_eq "week-ahead: brief saved" "Tuesday is busiest." "$(cat "$rt"/reports/week-ahead-*.md)"
assert_eq "week-ahead: one notification" "1" "$(curl_calls)"

# An empty week calls no model; an unreadable calendar is an error
reset_runs
printf 'BEGIN:VCALENDAR\nEND:VCALENDAR\n' > "$rt/empty.ics"
assert_ok "week-ahead: an empty week is not an error" run_example week-ahead.sh WEEK_AHEAD_ICS="$rt/empty.ics"
assert_eq "week-ahead: an empty week calls no model" "0" "$(calls)"
assert_fail "week-ahead: an unreadable calendar fails" run_example week-ahead.sh WEEK_AHEAD_ICS="$rt/missing.ics"
assert_eq "week-ahead: an unreadable calendar notifies" "1" "$(curl_calls)"

# ============================================================
# 17. Polling: a fetch that says whether anything changed
# ============================================================
echo "--- Polling ---"

# A fake curl that acts as the server: $srv/body, $srv/etag and $srv/modified
# are the page, and $srv/fail is an HTTP error status to answer with ("000"
# for no connection). It answers 304 when sent back the validator it gave,
# and puts a redirect's headers first, as curl -L does.
srv="$rt/server"
mkdir -p "$srv" "$rt/netbin"
cat > "$rt/netbin/curl" <<FAKE
#!/bin/sh
srv="$srv"
FAKE
cat >> "$rt/netbin/curl" <<'FAKE'
printf '%s\n' "$@" > "$srv/argv"
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -D) headers="${2#-}"; shift ;;
    -H) case "$2" in
          "If-None-Match: "*)     match="${2#*: }" ;;
          "If-Modified-Since: "*) since="${2#*: }" ;;
        esac
        shift ;;
  esac
  shift
done
if [ -e "$srv/fail" ]; then
  printf '%s' "$(cat "$srv/fail")"
  [ "$(cat "$srv/fail")" = 000 ] && exit 3
  exit 22
fi
etag="$(cat "$srv/etag" 2>/dev/null)"
modified="$(cat "$srv/modified" 2>/dev/null)"
status=200
[ -n "$match$since" ] && [ "$match" = "$etag" ] && [ "$since" = "$modified" ] && status=304
{
  printf 'HTTP/1.1 302 Found\r\nETag: "redirect"\r\nLocation: /s3cr3t/page\r\n\r\n'
  printf 'HTTP/2 %s\r\n' "$status"
  [ -z "$etag" ] || printf 'etag: %s\r\n' "$etag"
  [ -z "$modified" ] || printf 'Last-Modified: %s\r\n' "$modified"
  printf '\r\n'
} > "${headers:-/dev/stdout}"
grep -rl s3cr3t "$srv/../state" >> "$srv/leaks"
[ "$status" = 304 ] || [ ! -s "$srv/body" ] || cat "$srv/body" > "$out"
printf '%s' "$status"
FAKE
chmod +x "$rt/netbin/curl"

cat > "$rt/agents/poller.sh" <<'POLLER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
mode="$1"; shift
case "$mode" in
  bare)   fetch_changed "$@" ;;
  # The reader goes away before the whole page was handed over
  cut)    fetch_changed "$@" | true; mark_fetched "$1" ;;
  # Another run of this agent fetches a newer page before this one is done
  overlap)
    fetch_changed "$@" >/dev/null
    echo newer > "$SRV/body"
    sh "$0" look "$@" >/dev/null
    mark_fetched "$1" ;;
  *)
    page="$(fetch_changed "$@")" && status=0 || status=$?
    [ "$mode" = look ] || mark_fetched "$1"
    echo "$status:$page" ;;
esac
POLLER
secret_url="https://calendar.example.com/private-s3cr3t/basic.ics"
poller() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false SRV="$srv" ${poller_label:+MACPILOT_AGENT_NAME="$poller_label"} \
    PATH="$rt/netbin:$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    sh "$rt/agents/poller.sh" "$@" 2>>"$rt/logs/poller.err"
}
# poll only fetches; handle also marks what it fetched, as a finished run does
poll() { poller look feed "$secret_url" "$@"; }
handle() { poller handle feed "$secret_url" "$@" >/dev/null; }
leaks() { grep -rl s3cr3t "$rt/logs" "$rt/state"; cat "$srv/leaks"; }
sent() { grep -c "^$1" "$srv/argv"; }
new_server() { rm -rf "$srv"/*; reset_runs; printf 'one\n' > "$srv/body"; }

# ETag
new_server
echo '"v1"' > "$srv/etag"
assert_eq "fetch: the first time is new" "0:one" "$(poll)"
assert_eq "fetch: nothing to send back the first time" "0" "$(sent If-)"
assert_eq "fetch: has a time limit" "1" "$(sent --max-time)"
assert_eq "fetch: not marked, so still new" "0:one" "$(poll)"
assert_eq "fetch: not marked, no validator sent" "0" "$(sent If-)"
handle
assert_eq "fetch: marked, unchanged" "3:" "$(poll)"
assert_eq "fetch: the ETag is sent back, not the redirect's" "1" "$(sent 'If-None-Match: "v1"$')"
printf 'two\n' > "$srv/body"; echo '"v2"' > "$srv/etag"
assert_eq "fetch: a changed page is new" "0:two" "$(poll)"
poll >/dev/null
assert_eq "fetch: not marked, the old validator is kept" "1" "$(sent 'If-None-Match: "v1"$')"
handle
assert_eq "fetch: the changed page marked" "3:" "$(poll)"
assert_eq "fetch: kept per name" "0:two" "$(poller look other "$secret_url")"
poller_label=another
assert_eq "fetch: kept per agent" "0:two" "$(poll)"
poller_label=""

# An error is neither new nor unchanged, and forgets nothing
for fail in 500 404 000; do
  echo "$fail" > "$srv/fail"
  assert_eq "fetch: status $fail is a failure" "1:" "$(poll)"
  poller bare feed "$secret_url" >/dev/null
  assert_eq "fetch: status $fail is a failure under set -e" "1" "$?"
done
handle
rm -f "$srv/fail"
assert_eq "fetch: still unchanged after an error" "3:" "$(poll)"
assert_ok "fetch: the failure names the fetch" grep -q 'Could not fetch feed (HTTP status 500' "$rt/logs/poller.err"
printf 'three\n' > "$srv/body"; echo '"v3"' > "$srv/etag"
poll >/dev/null
echo 500 > "$srv/fail"; handle; rm -f "$srv/fail"
assert_eq "fetch: marking after a failure does not skip a page never handled" "0:three" "$(poll)"
handle

# Another address or other options: the old validators do not apply
assert_eq "fetch: another address, same body: unchanged" "3:" "$(poller look feed https://example.com/b)"
assert_eq "fetch: another address: no validator sent" "0" "$(sent If-)"
assert_eq "fetch: options reach curl" "1" "$(poll -A MacPilot >/dev/null; sent MacPilot)"
assert_eq "fetch: a bad name is a failure" "1:" "$(poller look ../feed "$secret_url")"
assert_eq "fetch: name and address swapped is a failure" "1:" "$(poller look "$secret_url" feed)"

assert_eq "fetch: no log or state file holds an address, even during a fetch or after an error" "" "$(leaks)"

# Last-Modified only
new_server
echo 'Sat, 12 Dec 2026 10:00:00 GMT' > "$srv/modified"
handle
assert_eq "fetch: Last-Modified, unchanged" "3:" "$(poll)"
assert_eq "fetch: Last-Modified is sent back" "1" "$(sent 'If-Modified-Since: Sat, 12 Dec 2026 10:00:00 GMT$')"

# No validators: the body is compared
new_server
assert_eq "fetch: no validators, new" "0:one" "$(poll)"
assert_eq "fetch: no validators, not marked, still new" "0:one" "$(poll)"
handle
assert_eq "fetch: no validators, unchanged" "3:" "$(poll)"
printf 'two\n' > "$srv/body"
assert_eq "fetch: no validators, changed" "0:two" "$(poll)"
: > "$srv/body"
assert_eq "fetch: an empty page is new, not a failure" "0:" "$(poll)"


# Only the page this run was given in full can be marked
new_server
poller overlap feed "$secret_url"
assert_eq "fetch: a run does not mark a page another run fetched" "0:newer" "$(poll)"
new_server
head -c 500000 /dev/zero | tr '\0' 'x' > "$srv/body"
poller cut feed "$secret_url"
assert_eq "fetch: a page cut off on the way is not marked" "0" "$(poll | head -c 1)"

assert_eq "fetch: still no address in a log or state file" "" "$(leaks)"
assert_eq "fetch: no page left behind" "" "$(ls "$rt/state" | grep '@body\|@headers')"

# triage-github: the model sees the issues only when they changed
cp "$MACPILOT_DIR/examples/triage-github.sh" "$rt/examples/"
cat > "$rt/bin/gh" <<FAKE
#!/bin/sh
case "\$1" in
  auth)  [ ! -e "$srv/signed-out" ] ;;
  issue) [ ! -e "$srv/fail" ] && cat "$srv/issues" ;;
esac
FAKE
# A fake model that counts its calls and, unless told not to, writes the report
cat > "$rt/bin/triager" <<FAKE
#!/bin/sh
echo call >> "$rt/reports/speaker-calls"
report="\$(sed -n 's/^Report path: //p')"
[ "\$SAY" = "no report" ] || echo "triaged" > "\$report"
echo "\${SAY:-done}"
FAKE
chmod +x "$rt/bin/gh" "$rt/bin/triager"
triage() { run_example triage-github.sh MACPILOT_RUNNER=triager MACPILOT_PING_CAP=99 GITHUB_REPO=owner/repo "$@"; }
new_server
echo '[{"number":1,"title":"Crash"}]' > "$srv/issues"
assert_fail "triage: a failed run fails" triage MACPILOT_RUNNER=false
assert_ok "triage: tried again after a failed run" triage
assert_eq "triage: tried again, the model is called" "1" "$(calls)"
triage
assert_eq "triage: same issues, no second call" "1" "$(calls)"
triage MACPILOT_AGENT_NAME=triage-other
assert_eq "triage: each label has its own report" "2" "$(ls "$rt/reports" | grep -c '\.md$')"
assert_eq "triage: each label calls the model for itself" "2" "$(calls)"
rm -f "$rt/reports/speaker-calls"; echo call > "$rt/reports/speaker-calls"
echo '[{"number":2,"title":"Slow"},{"number":1,"title":"Crash"}]' > "$srv/issues"
triage
assert_eq "triage: a new issue calls the model again" "2" "$(calls)"

# An answer without a report, even with one from earlier in the day, is not done
echo '[{"number":3,"title":"Leak"}]' > "$srv/issues"
sleep 1
assert_fail "triage: no report written is a failure" triage SAY="no report"
triage
assert_eq "triage: tried again after a run that wrote no report" "4" "$(calls)"
rm -f "$rt/reports/speaker-calls"; printf 'call\ncall\n' > "$rt/reports/speaker-calls"
rm -f "$rt/out/curl"; touch "$srv/fail"
assert_fail "triage: a failed fetch fails" triage
assert_fail "triage: a failed fetch is not remembered as seen" triage
assert_eq "triage: failed fetches notify once and call no model" "1 2" "$(curl_calls) $(calls)"
touch "$srv/signed-out"; triage; rm -f "$srv/signed-out"; triage
assert_eq "triage: each problem notifies once a day, also when they alternate" "2" "$(curl_calls)"
rm -f "$srv/fail" "$rt/out/curl"; echo '[]' > "$srv/issues"
triage; triage
assert_eq "triage: no open issues is said once, with no model" "1 2" "$(curl_calls) $(calls)"

# ============================================================
# Summary
# ============================================================
echo ""
echo "$passed/$total passed"

if [ "$failed" -gt 0 ]; then
  echo "$failed test(s) FAILED"
  exit 1
fi
