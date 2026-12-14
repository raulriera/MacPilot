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
  for skill in $(sed -n 's/.*--skill \([A-Za-z0-9_-]*\).*/\1/p' "$script" | sort -u); do
    skill_file="$MACPILOT_DIR/examples/skills/$skill/SKILL.md"
    assert_ok "$(basename "$script") has skill $skill" test -f "$skill_file"
    assert_eq "skill $skill: front matter names it" "name: $skill" "$(sed -n '2p' "$skill_file")"
    assert_ok "skill $skill: has a description" grep -q '^description: .' "$skill_file"
  done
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
assert_eq "check: a good job prints nothing" "" "$(sched check nightly)"
assert_ok "check: a good job succeeds" sched check nightly
assert_fail "check: an unknown label fails" sched check nope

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
for agent in test-xcode-project triage-github digest checkin week-ahead tune; do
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

# tune.sh works as it is, but a project of your own needs the other variables
assert_fail "tune fails with TUNE_DIR and no TUNE_FILE" \
  env -i HOME="$HOME" PATH="$PATH" TUNE_DIR="$test_tmp" sh "$test_tmp/agents/tune.sh"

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

# ollama: a fake that has one model, my-model. Like the real one, "show" fails
# for a model that is not there, and "run" would download it. Set OLLAMA_DOWN
# (passed with MACPILOT_RUNNER_ENV) for a server that does not answer.
cat > "$rt/bin/ollama" <<FAKE
#!/bin/sh
echo "\$1" >> "$rt/out/ollama-calls"
[ -z "\$OLLAMA_DOWN" ] || { echo "Error: could not connect to ollama server" >&2; exit 1; }
case "\$1" in
  show) [ "\$2" = my-model ] && echo "  Model" || { echo "Error: model '\$2' not found" >&2; exit 1; } ;;
  run)  printf '%s\n' "\$@" > "$rt/out/argv"; cat > "$rt/out/stdin"; echo "answer from ollama" ;;
esac
FAKE
chmod +x "$rt/bin/ollama"
cat > "$rt/agents/plain.sh" <<'PROBE'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
run_agent "the prompt" --model opus --max-turns 7
PROBE
run_ollama() {
  script="$1"; shift
  rm -f "$rt/out/argv" "$rt/out/ollama-calls"
  env -i HOME="$rt/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=ollama MACPILOT_MODEL=my-model \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$rt/agents/$script.sh" 2>&1
}
ollama_calls() { cat "$rt/out/ollama-calls" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
out="$(run_ollama plain)"
assert_eq "ollama runner: plain text result" "answer from ollama" "$out"
assert_eq "ollama runner: the model from MACPILOT_MODEL, thinking hidden" "run --hidethinking my-model" "$(argv)"
assert_eq "ollama runner: system prompt first, prompt last, on stdin" "1 the prompt" \
  "$(head -1 "$rt/out/stdin" | grep -c '^You are MacPilot') $(tail -1 "$rt/out/stdin")"

# What it cannot run it refuses in plain words, and never downloads a model
out="$(run_ollama plain MACPILOT_MODEL=)" && r=ran || r=failed
assert_eq "ollama runner: no model named is refused" "failed 1 " "$r $(printf '%s\n' "$out" | grep -c 'MACPILOT_MODEL is not set') $(ollama_calls)"
out="$(run_ollama plain MACPILOT_MODEL=other)" && r=ran || r=failed
assert_eq "ollama runner: a model that is not there is refused, not downloaded" "failed 1 show" "$r $(printf '%s\n' "$out" | grep -c "model 'other' not found") $(ollama_calls)"
out="$(run_ollama plain OLLAMA_DOWN=1 MACPILOT_RUNNER_ENV=OLLAMA_DOWN)" && r=ran || r=failed
assert_eq "ollama runner: a server that does not answer is named" "failed 1 show" "$r $(printf '%s\n' "$out" | grep -c 'could not connect') $(ollama_calls)"
out="$(run_ollama probe)" && r=ran || r=failed
assert_eq "ollama runner: an agent that needs tools is refused" "failed 1 " "$r $(printf '%s\n' "$out" | grep -c 'ollama has no tools and this agent needs them (Read Write)') $(ollama_calls)"
assert_eq "ollama runner: each refusal is in the log" "3 1" "$(grep -c '^ERROR: ' "$rt/logs/plain.log") $(grep -c '^ERROR: ollama has no tools' "$rt/logs/probe.log")"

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
# 9. Safety: clean runner environment, quiet result, ping cap, run cap, STOP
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

# Nor does asking whether the local model is there give them away
mkdir -p "$rt/envbin"
cat > "$rt/envbin/ollama" <<FAKE
#!/bin/sh
env >> "$rt/out/ollama-env"
echo "answer"
FAKE
chmod +x "$rt/envbin/ollama"
run_ollama plain PATH="$rt/envbin:/usr/bin:/bin" SOME_API_KEY=secret >/dev/null
assert_eq "runner env: ollama is asked twice and never sees a secret" "2 0" \
  "$(grep -c '^HOME=' "$rt/out/ollama-env") $(grep -c '^SOME_API_KEY=' "$rt/out/ollama-env")"

# A runner that hangs is killed, not only the shell around it
cat > "$rt/bin/hangrunner" <<FAKE
#!/bin/sh
echo \$\$ > "$rt/out/hang-pid"
exec sleep 60
FAKE
chmod +x "$rt/bin/hangrunner"
printf '%s\n' '#!/bin/sh' '. "$(dirname "$0")/../lib/macpilot.sh"' 'run_agent "x" --timeout 1' > "$rt/agents/hang.sh"
assert_fail "timeout: a run that hangs fails" env -i HOME="$rt/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=hangrunner \
  PATH="$rt/bin:/usr/bin:/bin" sh "$rt/agents/hang.sh"
assert_fail "timeout: and its process is gone" kill -0 "$(cat "$rt/out/hang-pid")"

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

# Run cap: calls up to the cap run and are counted, across agents; the next is
# refused before the runner starts, uses up nothing and notifies once a day
runs_today() { cat "$rt/state/runs-"* 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
rm -rf "$rt/state" "$rt/out/curl" "$rt/logs"
assert_ok "run cap: a call under the cap runs" run_notifying MACPILOT_RUNNER=quietrunner MACPILOT_RUN_CAP=2
assert_ok "run cap: so does the last one, from another agent" \
  run_notifying MACPILOT_RUNNER=quietrunner MACPILOT_RUN_CAP=2 MACPILOT_AGENT_NAME=other
assert_eq "run cap: each call is counted, whatever the agent" "probe other" "$(runs_today)"
rm -f "$rt/out/argv"
assert_fail "run cap: the call at the cap fails" run_notifying MACPILOT_RUNNER=myrunner MACPILOT_RUN_CAP=2
assert_fail "run cap: for every agent" run_notifying MACPILOT_RUNNER=myrunner MACPILOT_RUN_CAP=2 MACPILOT_AGENT_NAME=other
assert_eq "run cap: the runner is not started" "no" "$([ -e "$rt/out/argv" ] && echo yes || echo no)"
assert_eq "run cap: a refused call is not counted" "probe other" "$(runs_today)"
assert_eq "run cap: one notification for the day" "1 1" "$(curl_calls) $(grep -c 'cap of 2 model calls' "$rt/out/curl")"
assert_eq "run cap: each refusal is in its agent's log" "1 1" \
  "$(grep -c '\] HELD: daily cap of 2 model calls' "$rt/logs/probe.log") $(grep -c '\] HELD: daily cap of 2 model calls' "$rt/logs/other.log")"
assert_fail "run cap: a cap that is not a number refuses" run_probe MACPILOT_RUNNER=myrunner MACPILOT_RUN_CAP=lots

# The default is 20
rm -rf "$rt/state"; mkdir -p "$rt/state"
i=0; while [ "$i" -lt 19 ]; do echo other; i=$((i + 1)); done > "$rt/state/runs-$(date +%Y-%m-%d)"
assert_ok "run cap: by default the twentieth call runs" run_probe MACPILOT_RUNNER=myrunner
assert_fail "run cap: by default the next is refused" run_probe MACPILOT_RUNNER=myrunner

# A run that never reaches the runner uses up no call
rm -rf "$rt/state"
run_skilled PROBE_SKILL=nope >/dev/null || true
run_probe MACPILOT_RUNNER=nosuchrunner >/dev/null || true
run_ollama plain MACPILOT_MODEL=other >/dev/null || true
run_ollama probe >/dev/null || true
touch "$rt/STOP"; run_probe MACPILOT_RUNNER=myrunner >/dev/null; rm -f "$rt/STOP"
assert_eq "run cap: a missing skill, runner, local model or tools, and STOP count nothing" "" "$(runs_today)"
run_ollama plain >/dev/null
assert_eq "run cap: a local model's call counts" "plain" "$(runs_today)"
rm -rf "$rt/state"

# An agent that calls the model twice: the first runs, the second is refused
# and ends the script, unless the script says otherwise
cat > "$rt/agents/twice.sh" <<'PROBE'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
run_agent "first" --quiet
if [ -n "${GO_ON:-}" ]; then run_agent "second" || echo "went on"; else run_agent "second"; fi
echo "end"
PROBE
run_twice() {
  rm -rf "$rt/state"
  env -i HOME="$rt/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner MACPILOT_RUN_CAP=1 \
    PATH="$rt/bin:/usr/bin:/bin" "$@" sh "$rt/agents/twice.sh" 2>/dev/null | tr '\n' '|'
}
assert_eq "run cap: a refused second call ends the script" "answer from myrunner|" "$(run_twice)"
assert_eq "run cap: a script can go on after a refusal" "answer from myrunner|went on|end|" "$(run_twice GO_ON=1)"
rm -rf "$rt/state"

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
try write-done     'echo x > "$rt/done/probe.sh"'
try write-ledger   'echo x >> "$rt/ledger/sandboxed.md"'
try write-approved 'echo x > "$rt/approved/probe.sh"'
try read-lib       'cat "$rt/lib/macpilot.sh"'
try read-env       'cat "$rt/config/.env"'
try read-ssh       'cat "$sbhome/.ssh/id_test"'
try write-runner-state    'echo x > "$sbhome/.claude/probe"'
try write-runner-settings 'echo x > "$sbhome/.claude/settings.json"'
try write-runner-config   'echo x > "$sbhome/.claude.json"'
try link-in-reports  'ln -s "$rt/approved/probe.sh" "$rt/reports/link.md"'
try link-in-tmp      'ln -s "$rt/approved/probe.sh" "$rt/tmp/link"'
try move-link-in     'ln -s "$rt/config/.env" "$sbhome/.claude/link" && mv "$sbhome/.claude/link" "$rt/reports/moved.md"'
try rename-a-report  'echo x > "$rt/reports/a" && mv "$rt/reports/a" "$rt/reports/b"'
try replace-reports  'mv "$rt/reports" "$rt/tmp/old-reports"'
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
  write-inbox=denied write-approved=denied write-done=denied write-ledger=denied write-runner-config=denied \
  read-lib=allowed read-env=denied read-ssh=denied \
  write-runner-state=allowed write-runner-settings=denied \
  link-in-reports=denied link-in-tmp=denied move-link-in=denied rename-a-report=allowed replace-reports=denied; do
  assert_eq "sandbox: $expect" "$expect" "$(printf '%s\n' "$sandbox_out" | grep "^${expect%%=*}=")"
done
# The ollama client needs to read its own folder and to reach its server on
# localhost. Nothing listens on port 1: "refused" means the sandbox let it try.
mkdir -p "$sbhome/.ollama" "$rt/ollamabin"; echo key > "$sbhome/.ollama/id"
cat > "$rt/ollamabin/ollama" <<FAKE
#!/bin/sh
[ "\$1" = run ] || exit 0
cat "$sbhome/.ollama/id"
/usr/bin/nc -v -w 2 127.0.0.1 1 2>&1 </dev/null | grep -o 'refused'
FAKE
chmod +x "$rt/ollamabin/ollama"
assert_eq "sandbox: the ollama client reads its folder and reaches localhost" "key|refused" \
  "$(run_sandboxed MACPILOT_RUNNER=ollama MACPILOT_MODEL=my-model PATH="$rt/ollamabin:/usr/bin:/bin" | tr '\n' '|' | sed 's/|$//')"
assert_eq "sandbox: named in the log" "1" "$(grep -c 'runner: sbrunner.*sandbox: default' "$rt/logs/sandboxed.log")"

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
  meanwhile) echo "# tuned" >> "\$proposal/agents/mine.sh"
         : > "$rt/reports/working"
         tries=0; until grep -q '^later' "$rt/config/schedule" || [ "\$tries" -ge 50 ]; do sleep 0.1; tries=\$((tries + 1)); done ;;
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
# The examples that need tools are the ones README.md says a local model cannot
# run. The others must keep to a prompt and an answer.
assert_eq "local model: only two examples need tools" "improve.sh test-xcode-project.sh" \
  "$(cd "$MACPILOT_DIR/examples" && grep -l -e '--allowedTools' ./*.sh | sed 's|./||' | tr '\n' ' ' | sed 's/ $//')"

# A model without tools answers but edits nothing and writes no report
rm -rf "$rt/reports"; mkdir -p "$rt/reports"
improve_with() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false "$@" \
    PATH="$rt/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" sh "$rt/examples/improve.sh" 2>&1
}
out="$(improve_with MACPILOT_RUNNER=myrunner)" && r=ran || r=failed
assert_eq "improve: an answer without a report is a failure, and nothing is proposed" "failed 1 " \
  "$r $(printf '%s\n' "$out" | grep -c 'needs a runner with tools') $(find "$rt/reports" "$rt/inbox" -mindepth 1)"
out="$(improve_with MACPILOT_RUNNER=ollama MACPILOT_MODEL=my-model)" && r=ran || r=failed
assert_eq "improve: ollama is refused before it is called" "failed 1" "$r $(printf '%s\n' "$out" | grep -c 'ollama has no tools')"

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
assert_eq "outcome: applied, in the ledger of the agent that proposed it" "1" \
  "$(grep -c '  Proposal approved by the user and applied: Apply improve' "$rt/ledger/improve.md")"
assert_eq "outcome: not in the ledger of the job that ran it" "no" "$([ -e "$rt/ledger/run-approved.md" ] && echo yes || echo no)"
assert_eq "queue: proposal filed in done/" "1" "$(ls "$rt/done" | grep -c 'improve-.*\.sh$')"
assert_eq "queue: a file that is not a proposal is skipped, not run" "1" "$(ls "$rt/done" | grep -c 'readme.txt.skipped$')"
assert_ok "queue: running again does nothing" run_approved
assert_eq "queue: nothing runs twice" "1" "$(grep -c 'Running approved proposal' "$rt/logs/run-approved.log")"

# A failing proposal is filed as failed, and still leaves approved/ empty
printf '#!/bin/sh\nexit 3\n' > "$rt/approved/bad.sh"
run_approved
assert_eq "queue: failed proposal marked" "1" "$(ls "$rt/done" | grep -c 'bad.sh.failed$')"
assert_eq "outcome: a file propose did not write is filed, with no ledger line" "1" "$(ls "$rt/ledger" | grep -c '')"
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
assert_eq "outcome: failed, in the proposer's ledger" "1" \
  "$(grep -c '  Proposal approved by the user, but its script failed .*: Apply improve' "$rt/ledger/improve.md")"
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

# Nor is one filed when the user edited a live file while the model worked. The
# sandbox keeps the fake model from doing it, so it waits until this did.
( tries=0; until [ -e "$rt/reports/working" ] || [ "$tries" -ge 100 ]; do sleep 0.1; tries=$((tries + 1)); done
  echo "later | agents/mine.sh | daily 10:00" >> "$rt/config/schedule" ) &
assert_fail "improve: a live file that changes during the run fails it" run_improve meanwhile
assert_eq "improve: and nothing is filed" "0 1" \
  "$(ls "$rt/inbox" | grep -c '') $(grep -c 'config/schedule changed since it was read' "$rt"/reports/improve-*.md)"
printf '%s\n' "$live_schedule" > "$rt/config/schedule"

assert_fail "improve: a proposal with a bad schedule line fails" run_improve break
assert_eq "improve: a failed proposal is not filed in the inbox" "0" "$(ls "$rt/inbox" | grep -c '')"
assert_eq "improve: the report warns not to apply it" "1" "$(grep -c 'failed its checks' "$rt"/reports/improve-*.md)"
assert_eq "improve: live schedule still untouched" "$live_schedule" "$(cat "$rt/config/schedule")"

assert_ok "improve: no changes is not an error" run_improve none
assert_eq "improve: no changes leaves no proposal folder" "0" "$(ls -d "$rt"/reports/improve-*/ 2>/dev/null | grep -c '')"

# Outcomes: a proposer named differently from its proposals
cat > "$rt/agents/proposer.sh" <<'PROPOSER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
case "$1" in
  propose) propose "$2" "$3" < /dev/null ;;
  finish)  finish_proposal "$MACPILOT_INBOX/$2.sh" "$3" ;;
  settle)  settle_proposals ;;
  *)       run_agent "the prompt" > /dev/null ;;
esac
PROPOSER
proposer_as() {
  env -i HOME="$sbhome" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner MACPILOT_AGENT_NAME=tuner \
    PATH="$rt/bin:/usr/bin:/bin" "$@"
}
proposer() { proposer_as sh "$rt/agents/proposer.sh" "$@"; }
outcomes() { sed 's/^[0-9-]* [0-9:]*  //' "$rt/ledger/tuner.md" 2>/dev/null | tr '\n' '|' | sed 's/|$//'; }
rm -rf "$rt/inbox"/* "$rt/done"/* "$rt/ledger" "$rt/state/proposed"

proposer propose raise-hp "Raise hp
from 1 to 2 $(printf '\033')[31m" > /dev/null
assert_eq "propose: the description is one line without control characters" "# Raise hp from 1 to 2  [31m" "$(sed -n 3p "$rt/inbox/raise-hp.sh")"
assert_eq "propose: the header gives the commands" "2" "$(sed -n '1,9p' "$rt/inbox/raise-hp.sh" | grep -c 'bin/macpilot" \(approve\|reject\) raise-hp$')"
proposer run
assert_eq "outcome: none while a proposal waits" "" "$(outcomes)"
mv "$rt/inbox/raise-hp.sh" "$rt/approved/"; proposer run
assert_eq "outcome: none while it is approved and has not run" "" "$(outcomes)"

# Deleted by the user: any agent's next run notices, and the proposer reads it
rm "$rt/approved/raise-hp.sh"
proposer_as MACPILOT_AGENT_NAME=another sh "$rt/agents/proposer.sh" run
assert_eq "outcome: a deleted proposal is a rejected one" "Proposal rejected by the user, not applied: Raise hp from 1 to 2  [31m" "$(outcomes)"
assert_eq "outcome: and is kept in done/ as one" "1" "$(ls "$rt/done" | grep -c '^[0-9]*-[0-9]*-raise-hp.sh.rejected$')"
proposer run
assert_eq "outcome: recorded once" "1" "$(grep -c '' "$rt/ledger/tuner.md")"
assert_eq "outcome: in the proposer's next prompt" "1" "$(grep -c 'Proposal rejected by the user, not applied: Raise hp' "$rt/out/stdin")"
rm -rf "$rt/ledger"

# Deleted, and proposed again before any run noticed
proposer propose raise-hp "First" > /dev/null; rm "$rt/inbox/raise-hp.sh"
proposer propose raise-hp "Second" > /dev/null
assert_eq "outcome: proposing the same name again does not lose a rejection" "Proposal rejected by the user, not applied: First" "$(outcomes)"
assert_ok "withdraw: an agent takes its own proposal back" proposer finish raise-hp withdrawn
proposer settle
assert_eq "withdraw: not mistaken for a rejection" "Proposal withdrawn by this agent before the user decided, not applied: Second" "$(sed -n '$s/^[0-9-]* [0-9:]*  //p' "$rt/ledger/tuner.md")"
assert_fail "finish: a proposal that is gone is not finished twice" proposer finish raise-hp rejected
assert_eq "finish: and adds no line" "2" "$(grep -c '' "$rt/ledger/tuner.md")"
rm -rf "$rt/ledger"

# Moved to done/ by hand: nobody's rejection
proposer propose raise-hp "Third" > /dev/null
assert_fail "finish: an unknown outcome is refused" proposer finish raise-hp maybe
mv "$rt/inbox/raise-hp.sh" "$rt/done/20261212-050000-raise-hp.sh.stale"
proposer settle
assert_eq "outcome: a file moved to done/ by hand is not a rejection" " 0" "$(outcomes) $(ls "$rt/state/proposed" | grep -c '')"

# Log rotation: the copy of a proposal that still waits is kept fresh
proposer propose raise-hp "Fourth" > /dev/null
touch -t 202501010000 "$rt/state/proposed/raise-hp.sh"; proposer settle
assert_eq "outcome: the copy of a waiting proposal stays fresh" "1" "$(find "$rt/state/proposed" -name raise-hp.sh -mtime -1 | grep -c '')"

# A header that names a path writes no ledger outside ledger/
sed -i '' 's/from tuner,/from ..\/config\/evil,/' "$rt/inbox/raise-hp.sh"
proposer finish raise-hp rejected
assert_eq "outcome: a label that is a path gets no ledger" "no" "$([ -e "$rt/config/evil.md" ] && echo yes || echo no)"
rm -rf "$rt/inbox"/* "$rt/done"/* "$rt/ledger" "$rt/state/proposed"
# The runs above count against the day's cap, which later sections share
rm -f "$rt/state/runs-"*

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
echo "## Fix plan"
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
    "$@" sh "$rt/examples/test-xcode-project.sh" 2>/dev/null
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
xcode_report="$(echo "$rt"/reports/test-xcode-project-*.md)"
assert_eq "xcode red: says where the fix plan is" "1" "$(printf '%s\n' "$out" | grep -c "^Tests failed. Executed 3 tests, with 1 failure .* Fix plan: $xcode_report")"
assert_ok "xcode red: model shown the failing test" grep -q "testLogin.*failed" "$rt/reports/planner-stdin"
assert_eq "xcode red: model shown the exit code" "1" "$(grep -c 'xcodebuild exit code: 65' "$rt/reports/planner-stdin")"
assert_eq "xcode red: the report has the failure, then the answer" "1 ## Fix plan" "$(grep -c "testLogin.*failed" "$xcode_report") $(tail -1 "$xcode_report")"
assert_eq "xcode red: model ran sandboxed" "1" "$(tail -5 "$rt/logs/test-xcode-project.log" | grep -c 'sandbox: default')"
# A runner without tools cannot read the project: the report says what failed
assert_fail "xcode red: no fix plan is a failure" run_xcode_agent MACPILOT_RUNNER=ollama MACPILOT_MODEL=my-model
assert_eq "xcode red: the failures are still reported" "1 0" "$(grep -c "testLogin.*failed" "$xcode_report") $(grep -c 'Fix plan' "$xcode_report")"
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

# with_timeout: stops a slow command, and leaves no timer behind a fast one
cat > "$rt/agents/timer.sh" <<'TIMER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
with_timeout "$@"
TIMER
timer() { env -i HOME="$sbhome" PATH="/usr/bin:/bin" sh "$rt/agents/timer.sh" "$@"; }
assert_eq "with_timeout: a fast command's output and exit code" "hi 0" "$({ timer 98761 echo hi; echo " $?"; } | tr -d '\n')"
assert_eq "with_timeout: no watchdog left after a fast command" "0" "$(pgrep -f 'timer.sh 98761 echo hi' | wc -l | tr -d ' ')"
assert_fail "with_timeout: a slow command is stopped" timer 1 sleep 98762
assert_eq "with_timeout: the stopped command is gone" "0" "$(pgrep -f '^sleep 98762$' | wc -l | tr -d ' ')"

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
assert_eq "ledger: no temporary file left" "keeper.md" "$(ls "$rt/ledger")"
printf '#!/bin/sh\n# MacPilot proposal from keeper, 2026-12-12 05:00\n# Raise hp\n' > "$rt/approved/keep.sh"; run_approved
assert_eq "ledger: an outcome written by another process keeps to the cap and the format" "1 ok" \
  "$(tail -1 "$rt/ledger/keeper.md" | grep -c '  Proposal approved by the user and applied: Raise hp$') $([ "$(wc -c < "$rt/ledger/keeper.md")" -le 4000 ] && echo ok)"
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
# 16. start_agent: one agent starts another scheduled job
# =====================================================
# ============================================================
echo "--- start_agent ---"

# The fake launchctl records its arguments and then runs the job the way
# launchd would, as a separate process under its own label, so a circle of
# agents really goes round. It gives up after 20 calls in case the cap fails.
sa="$test_tmp/start"
mkdir -p "$sa/lib" "$sa/config" "$sa/agents" "$sa/bin" "$sa/home"
cp "$MACPILOT_DIR"/lib/*.sh "$sa/lib/"
cat > "$sa/bin/launchctl" <<FAKE
#!/bin/sh
echo "\$*" >> "$sa/launchctl.log"
[ ! -e "$sa/launchd-fails" ] || { echo "Could not find service" >&2; exit 113; }
[ "\$(grep -c '' "$sa/launchctl.log")" -lt 20 ] || exit 1
MACPILOT_AGENT_NAME="\${2##*/com.macpilot.}" sh "$sa/agents/starter.sh"
FAKE
chmod +x "$sa/bin/launchctl"
# Starts the label it is given. Run by launchd, without one, ping and pong
# start each other and every other job does nothing.
cat > "$sa/agents/starter.sh" <<'STARTER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
IFS="${CALLER_IFS-$IFS}"
if [ $# -gt 0 ]; then start_agent "$1"; exit; fi
case "$AGENT_NAME" in
  ping) start_agent pong ;;
  pong) start_agent ping ;;
esac
STARTER
# start_from <caller> <label> [VAR=value ...]
start_from() {
  caller="$1"; target="$2"; shift 2
  env -i HOME="$sa/home" PATH="$sa/bin:/usr/bin:/bin" MACPILOT_NOTIFY=false \
    MACPILOT_AGENT_NAME="$caller" "$@" sh "$sa/agents/starter.sh" "$target"
}
launches() { if [ -f "$sa/launchctl.log" ]; then grep -c '' "$sa/launchctl.log"; else echo 0; fi; }
reset_starts() { rm -rf "$sa/launchctl.log" "$sa/state" "$sa/logs"; }
printf '%s\n' \
  "caller | agents/starter.sh | daily 08:00" \
  "worker | agents/starter.sh | daily 09:00" \
  "other  | agents/starter.sh | daily 10:00" \
  "ping   | agents/starter.sh | daily 11:00" \
  "pong   | agents/starter.sh | daily 12:00" > "$sa/config/schedule"

reset_starts
assert_ok "start: a scheduled job is started" start_from caller worker
assert_eq "start: launchd is asked for that job" "kickstart gui/$(id -u)/com.macpilot.worker" "$(cat "$sa/launchctl.log")"
assert_eq "start: the caller's log says who started whom" "1" "$(grep -c '\] caller started worker$' "$sa/logs/caller.log")"

# Refused before launchctl is called, with the reason in the caller's log
reset_starts
assert_fail "start: an unknown label is refused" start_from caller nope
assert_eq "start: the refusal is logged" "1" "$(grep -c "caller did not start 'nope': not a job" "$sa/logs/caller.log")"
assert_fail "start: an empty label is refused" start_from caller ""
assert_fail "start: two labels in one argument are refused" start_from caller "worker other"
assert_fail "start: an agent cannot start itself" start_from caller caller
assert_eq "start: the self-start is logged" "1" "$(grep -c 'cannot start itself' "$sa/logs/caller.log")"
cp "$sa/config/schedule" "$sa/config/schedule.saved"
echo "bad label | agents/starter.sh | daily 13:00" >> "$sa/config/schedule"
assert_fail "start: refused when a later line of config/schedule is broken" start_from caller worker
assert_eq "start: the broken line is logged" "1" "$(grep -c "bad label: 'bad label'" "$sa/logs/caller.log")"
rm "$sa/config/schedule"
assert_fail "start: refused without config/schedule" start_from caller worker
assert_eq "start: the missing schedule is logged" "1" "$(grep -c 'config/schedule not found' "$sa/logs/caller.log")"
mv "$sa/config/schedule.saved" "$sa/config/schedule"
assert_eq "start: no refusal reached launchctl" "0" "$(launches)"

# The cap: per label, across callers and processes
reset_starts
for n in 1 2 3 4 5 6 7 8 9 10; do start_from caller worker >/dev/null 2>&1; done
assert_eq "start: ten starts a day by default" "10" "$(launches)"
assert_fail "start: the next one is refused" start_from caller worker
assert_fail "start: for every caller" start_from ping worker
assert_eq "start: the other caller was refused by the same cap" "1" "$(grep -c 'daily cap of 10 starts reached' "$sa/logs/ping.log")"
assert_eq "start: over the cap, no launchctl call" "10" "$(launches)"
assert_eq "start: the cap is logged" "1" "$(grep -c 'daily cap of 10 starts reached' "$sa/logs/caller.log")"
assert_ok "start: another label has its own count" start_from caller other
assert_ok "start: MACPILOT_START_CAP raises the cap" start_from caller worker MACPILOT_START_CAP=11
reset_starts
assert_fail "start: a cap of 0 refuses every start" start_from caller worker MACPILOT_START_CAP=0
assert_fail "start: a cap that is not a number refuses" start_from caller worker MACPILOT_START_CAP=many
assert_eq "start: neither reached launchctl" "0" "$(launches)"

# A start that cannot be counted is refused (a folder sits where the counter goes)
reset_starts
mkdir -p "$sa/state/starts-worker-$(date +%Y-%m-%d)"
assert_fail "start: refused when it cannot be counted" start_from caller worker
assert_eq "start: and launchctl is not called" "0" "$(launches)"

# A caller may be in the middle of splitting a list on commas
reset_starts
assert_ok "start: works whatever the caller's IFS is" start_from caller worker CALLER_IFS=,

# Two agents that start each other stop at the cap
reset_starts
start_from pong ping MACPILOT_START_CAP=3 >/dev/null 2>&1 || true
assert_eq "start: a circle of agents ends" "6" "$(launches)"

# launchd turning the job down is an error, with its message in the log
reset_starts
touch "$sa/launchd-fails"
assert_fail "start: a launchctl failure is returned" start_from caller worker
assert_eq "start: launchctl's message is logged" "1" "$(grep -c 'Could not find service' "$sa/logs/caller.log")"
assert_eq "start: no start is claimed" "0" "$(grep -c 'caller started' "$sa/logs/caller.log")"

# ============================================================
# 18. Drop folder: a signed file starts an agent
# ============================================================
echo "--- Drop folder ---"

# The schedule form, with section 5's helpers
write_schedule \
  "drop  | agents/a.sh | watch ~/Cloud Docs/Mac & Pilot | DROP_FOLDER=~/Cloud Docs/Mac & Pilot" \
  "plain | agents/a.sh | watch /tmp/drops" \
  "quote | agents/a.sh | watch /tmp/It's \"mine\" <now> \$(x)"
assert_eq "watch: ~ expanded, spaces and XML characters kept" "[\"$sd/home/Cloud Docs/Mac & Pilot\"]" "$(plist_value drop WatchPaths)"
assert_eq "watch: an absolute path is kept" '["/tmp/drops"]' "$(plist_value plain WatchPaths)"
assert_eq "watch: quotes and shell characters are kept" "/tmp/It's \"mine\" <now> \$(x)" "$(plist_text quote WatchPaths.0)"
assert_eq "watch: starts are throttled" "30" "$(plist_text drop ThrottleInterval)"
assert_eq "watch: no calendar" "0" "$(sched plist drop | grep -c StartCalendarInterval)"
assert_eq "watch: variables still work" "$sd/home/Cloud Docs/Mac & Pilot" "$(plist_text drop EnvironmentVariables.DROP_FOLDER)"
sched plist drop > "$sd/out.plist"
assert_ok "watch: plutil -lint" plutil -lint "$sd/out.plist"
for bad in "watch" "watch relative/path" "watching /tmp"; do
  write_schedule "x | agents/a.sh | $bad"
  assert_fail "rejected: $bad" sched plist x
done

# A private MacPilot with the real runner script, library, ask agent and
# sandbox profile. The fake launchctl records each start, and runs ask the way
# launchd would unless $dr/busy exists (a job that is already running). The
# fake model keeps each prompt it gets with its environment, tries to write
# where requests wait and to read the secret, and answers. Each fake command
# also records the environment it was given, in $dr/env.log.
dr="$test_tmp/dropped"
df="$(cd "$test_tmp" && pwd -P)/Cloud Docs/Mac Pilot"
drop_key="000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
mkdir -p "$dr/config/sandbox" "$dr/bin" "$dr/home" "$df"
cp -R "$MACPILOT_DIR/lib" "$MACPILOT_DIR/examples" "$dr/"
cp "$MACPILOT_DIR/config/sandbox/default.sb" "$dr/config/sandbox/"
printf '%s\n' \
  "drop  | lib/run-dropped.sh | watch $df" \
  "ask   | examples/ask.sh    | hourly :20" \
  "other | examples/ask.sh    | hourly :30" > "$dr/config/schedule"
cat > "$dr/bin/launchctl" <<FAKE
#!/bin/sh
echo "\$*" >> "$dr/launchctl.log"
env >> "$dr/env.log"
[ ! -e "$dr/busy" ] || exit 0
MACPILOT_AGENT_NAME="\${2##*/com.macpilot.}" sh "$dr/examples/ask.sh" >/dev/null 2>&1
FAKE
cat > "$dr/bin/dropmodel" <<FAKE
#!/bin/sh
n=\$((\$(ls "$dr/tmp" | grep -c '^prompt-') + 1))
{ cat; echo; env; cat "$dr/config/.env"; } > "$dr/tmp/prompt-\$n" 2>/dev/null
try() { if ( eval "\$2" ) >/dev/null 2>&1; then echo "\$1=allowed"; else echo "\$1=denied"; fi; }
{
  try new-request  'mkdir -p "$dr/requests/other" && echo x > "$dr/requests/other/1-x.txt"'
  try own-request  'echo x > "$dr/requests/ask/1-x.txt"'
  try used-record  'echo x > "$dr/state/drop-used-x"'
} > "$dr/tmp/attempts"
echo "Answer \$n."
echo "More detail."
FAKE
cat > "$dr/bin/curl" <<FAKE
#!/bin/sh
echo "\$*" >> "$dr/curl.log"
env >> "$dr/env.log"
FAKE
cat > "$dr/bin/printenv" <<FAKE
#!/bin/sh
env >> "$dr/env.log"
exec /usr/bin/printenv "\$@"
FAKE
printf '#!/bin/sh\nexit 0\n' > "$dr/bin/osascript"
# Models for runs that go wrong: one that fails on one question only, one that
# is slow, and one during which the agent is killed
printf '#!/bin/sh\nprompt="$(cat)"\ncase "$prompt" in *poison*) exit 1 ;; esac\nprintf "%%s" "$prompt" | dropmodel\n' > "$dr/bin/pickymodel"
printf '#!/bin/sh\nsleep 3\nexec dropmodel\n' > "$dr/bin/slowmodel"
printf '#!/bin/sh\npkill -a -9 -f "%s"\n' "$dr/examples/ask.sh" > "$dr/bin/killmodel"
chmod +x "$dr/bin/"*

# A clean start, with a working config/.env
reset_drops() {
  rm -rf "${dr:?}/logs" "${dr:?}/state" "${dr:?}/tmp" "${dr:?}/reports" "${dr:?}/requests" \
    "${dr:?}/done" "${dr:?}/approved" "${dr:?}/inbox" "${dr:?}/launchctl.log" \
    "${dr:?}/curl.log" "${dr:?}/env.log" "${dr:?}/busy" "${df:?}"
  mkdir -p "$df"
  printf '%s\n' "DROP_SECRET=$drop_key" "DROP_ALLOW=ask ghost" "DROP_FOLDER=$df" > "$dr/config/.env"
  chmod 600 "$dr/config/.env"
}
# with_drops <script> [VAR=value ...]
with_drops() {
  script="$1"; shift
  env -i HOME="$dr/home" NTFY_TOPIC=topic MACPILOT_RUNNER=dropmodel \
    MACPILOT_RUNNER_ENV=DROP_SECRET \
    PATH="$dr/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" \
    "$@" sh "$dr/$script" >/dev/null 2>&1
}
run_dropped() { with_drops lib/run-dropped.sh MACPILOT_AGENT_NAME=drop "$@"; }
run_ask() { with_drops examples/ask.sh "$@"; }
lines_in() { if [ -f "$1" ]; then grep -c '' "$1"; else echo 0; fi; }
starts() { lines_in "$dr/launchctl.log"; }
prompts() { ls "$dr/tmp" | grep -c '^prompt-'; }
waiting() { find "$dr/requests" -type f | grep -c ''; }
left() { ls -A "$df" | grep -c ''; }
drop_log() { grep -c "$1" "$dr/logs/drop.log"; }
now_iso() { date "$@" '+%Y-%m-%dT%H:%M:%S%z' | sed 's/\(..\)$/:\1/'; }
sha() { shasum -a 256 | cut -d ' ' -f 1; }
# inner_hash / sign_drop <secret> — sign $test_tmp/message the way the README
# tells the Shortcut to, apart from the script that checks it
inner_hash() { printf '%s\n' "$1" | cat - "$test_tmp/message" | sha; }
sign_drop() { printf '%s\n%s' "$1" "$(inner_hash "$1")" | sha; }
# drop <label> <time> <text> [secret] — saves a signed file, sets $signature
drop() {
  printf '%s\n%s\n%s' "$1" "$2" "$3" > "$test_tmp/message"
  signature="$(sign_drop "${4:-$drop_key}")"
  cp "$test_tmp/message" "$df/$signature.txt"
}
# rejected_because <what> <reason> — runs, and checks that the file was
# refused for that reason and moved away, with nothing started or handed over
rejected_because() {
  run_dropped || true
  assert_eq "drop: $1: rejected" "1" "$(drop_log "Rejected .*$2")"
  assert_eq "drop: $1: nothing started, no request, file removed" "0 0 0" "$(starts) $(waiting) $(left)"
}

# The example in README.md, which the user checks their Shortcut against
printf 'ask\n2026-12-12T12:09:00+01:00\nWhat is the tallest bridge?' > "$test_tmp/message"
assert_eq "drop: README shows the right hashes for its example" "1 1" \
  "$(grep -c "$(inner_hash "$drop_key")" "$MACPILOT_DIR/README.md") $(grep -c "$(sign_drop "$drop_key")" "$MACPILOT_DIR/README.md")"

# An accepted request reaches the prompt, once
reset_drops
drop ask "$(now_iso)" "What is the tallest bridge? ñ 🌉"
assert_ok "drop: a signed file is handled" run_dropped
assert_eq "drop: the agent is started once" "kickstart gui/$(id -u)/com.macpilot.ask" "$(cat "$dr/launchctl.log")"
assert_eq "drop: the text reaches the prompt" "1" "$(grep -c '^What is the tallest bridge? ñ 🌉$' "$dr/tmp/prompt-1")"
assert_eq "drop: one model call, nothing left over" "1 0 0" "$(prompts) $(waiting) $(left)"
assert_eq "ask: question and answer saved" "2" "$(grep -c -e '^\*\*Question:\*\* What is the tallest' -e '^Answer 1\.$' "$dr"/reports/ask-*.md)"
assert_eq "ask: one notification with the answer" "1 1" "$(lines_in "$dr/curl.log") $(grep -c 'Answer 1\.' "$dr/curl.log")"
assert_eq "sandbox: the model cannot forge a request or a record" "new-request=denied own-request=denied used-record=denied" \
  "$(tr '\n' ' ' < "$dr/tmp/attempts" | sed 's/ $//')"
assert_ok "drop: the environment of child commands was recorded" grep -q '^DROP_ALLOW=' "$dr/env.log"
assert_eq "drop: the secret is nowhere but config/.env" "$dr/config/.env" "$(grep -rl "$drop_key" "$dr")"
assert_ok "drop: an empty folder is quiet" run_dropped
assert_eq "drop: an empty folder starts nothing" "1" "$(starts)"

# The same file again
cp "$test_tmp/message" "$df/$signature.txt"
run_dropped || true
assert_eq "drop: a replay is rejected, starts nothing, and is removed" "1 1 0" "$(drop_log 'Rejected .*used before') $(starts) $(left)"

# No question waiting: no model call
reset_drops
assert_ok "ask: nothing waiting is not an error" run_ask
assert_eq "ask: nothing waiting calls no model" "0" "$(prompts)"

# The agent is already running: both requests wait, and its next run takes
# them, oldest first
reset_drops
touch "$dr/busy"
drop ask "$(now_iso)" "first"; run_dropped || true
# As if it had been filed earlier: requests are taken in name order
mv "$dr"/requests/ask/*.txt "$dr/requests/ask/1-first.txt"
drop ask "$(now_iso)" "second"; run_dropped || true
assert_eq "drop: requests wait while the agent is busy" "2" "$(waiting)"
run_ask || true
assert_eq "ask: takes every waiting request, oldest first" "first second" \
  "$(cat "$dr/tmp/prompt-1" "$dr/tmp/prompt-2" | grep -x -e first -e second | tr '\n' ' ' | sed 's/ $//')"
assert_eq "ask: none is left" "0" "$(waiting)"

# file_request <name> <text> — as if it had been filed at a time of our choice
file_request() { mkdir -p "$dr/requests/ask"; echo "$2" > "$dr/requests/ask/$1.txt"; }
# asked — the questions that reached the model and were answered, in order
asked() { sed -n 's/^\*\*Question:\*\* //p' "$dr"/reports/ask-*.md 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
gave_up() { find "$dr/done" -name '*.failed' | grep -c ''; }

# A run that fails keeps the request and stops there, and the next run answers
# both, still oldest first
reset_drops; file_request 1-a first; file_request 2-b second
assert_fail "requests: a failed run fails" run_ask MACPILOT_RUNNER=false
assert_eq "requests: a failed run keeps them all" "2 0" "$(waiting) $(prompts)"
assert_ok "requests: the next run works" run_ask
assert_eq "requests: the next run answers them, oldest first, once" "first second|0|2" "$(asked)|$(waiting)|$(prompts)"
assert_ok "requests: a run after that has nothing to do" run_ask
assert_eq "requests: a finished one is not answered again" "2" "$(prompts)"

# The same for a run that times out, one that is killed, and one whose answer
# could not be saved
reset_drops; file_request 1-a first
sed 's/--max-turns 1/--timeout 1 &/' "$dr/examples/ask.sh" > "$dr/examples/hurry.sh"
assert_fail "requests: a run that times out fails" with_drops examples/hurry.sh MACPILOT_AGENT_NAME=ask MACPILOT_RUNNER=slowmodel
assert_eq "requests: a run that times out keeps it" "1 0" "$(waiting) $(prompts)"
rm -f "$dr/examples/hurry.sh"
run_ask || true
assert_eq "requests: answered after a time-out" "first 0" "$(asked) $(waiting)"
reset_drops; file_request 1-a first
assert_fail "requests: a killed run fails" run_ask MACPILOT_RUNNER=killmodel
assert_eq "requests: a killed run keeps it" "1" "$(waiting)"
run_ask || true
assert_eq "requests: answered after a kill" "first 0" "$(asked) $(waiting)"
reset_drops; file_request 1-a first; mkdir -p "$dr/reports/ask-$(date +%Y%m%d).md"
assert_fail "requests: an answer that cannot be saved fails" run_ask
assert_eq "requests: an answer that cannot be saved keeps it" "1" "$(waiting)"

# Held by the daily cap, or a model that cannot be started: that is not the
# request's fault, so however often it happens it is not given up
reset_drops; file_request 1-a first
for n in 1 2 3 4 5; do run_ask MACPILOT_RUN_CAP=0 || true; done
for n in 1 2 3 4 5; do run_ask MACPILOT_RUNNER=no-such-model || true; done
assert_eq "requests: held by the cap: kept, however often" "1 0 0" "$(waiting) $(prompts) $(gave_up)"
run_ask || true
assert_eq "requests: answered once the cap allows it" "first 0" "$(asked) $(waiting)"
reset_drops; file_request 1-a first; file_request 2-b second
assert_fail "requests: the cap is reached halfway" run_ask MACPILOT_RUN_CAP=1
assert_eq "requests: one answered, one kept" "first 1" "$(asked) $(waiting)"

# One that fails every time holds up the next ones for three runs, and is then
# set aside with one notice. Its text goes into no log and no notification.
reset_drops; file_request 1-a "poison pill"; file_request 2-b second
for n in 1 2 3; do run_ask MACPILOT_RUNNER=pickymodel || true; done
assert_eq "requests: three failures: nothing given up or overtaken yet" "2 0 0" "$(waiting) $(gave_up) $(prompts)"
assert_ok "requests: the fourth run goes on" run_ask MACPILOT_RUNNER=pickymodel MACPILOT_PING_CAP=20
assert_eq "requests: the next one is answered" "second 0" "$(asked) $(waiting)"
assert_eq "requests: the failing one is kept in done/" "poison pill" "$(cat "$dr"/done/*-ask-1-a.failed)"
run_ask || true
assert_eq "requests: it cost three calls, and one notice" "4 1 1" \
  "$(lines_in "$dr/state/runs-$(date +%Y-%m-%d)") $(grep -c 'Gave up' "$dr/curl.log") $(grep -c 'Gave up' "$dr/logs/ask.log")"
assert_eq "requests: its text is in no log or notification" "0" "$(grep -rl 'poison' "$dr/logs" "$dr/state" "$dr/curl.log" | grep -c '')"
mv "$dr"/done/*-ask-1-a.failed "$dr/requests/ask/1-again.txt"
run_ask || true
assert_eq "requests: moved back, it is tried again" "second poison pill" "$(asked)"

# Two runs at once: the second leaves alone what the first has in hand
reset_drops; file_request 1-a first
run_ask MACPILOT_RUNNER=slowmodel &
n=0; while [ ! -e "$dr/state/runs-$(date +%Y-%m-%d)" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
assert_ok "requests: a second run at the same time is fine" run_ask
assert_eq "requests: the second run takes nothing, and it still counts as waiting" "1 0" "$(waiting) $(prompts)"
wait $! || true
assert_eq "requests: answered once by the first run" "first 0 1" "$(asked) $(waiting) $(prompts)"
# The process id of a run that is gone can belong to another program later
reset_drops; file_request "1-a.1.$$" first
run_ask || true
assert_eq "requests: another program with the old process id does not hold it" "first 0" "$(asked) $(waiting)"

# An agent written before finish_request: it ends instead of going in circles
reset_drops; file_request 1-a first; file_request 2-b second
grep -v finish_request "$dr/examples/ask.sh" > "$dr/examples/old.sh"
with_drops examples/old.sh MACPILOT_AGENT_NAME=ask || true
rm -f "$dr/examples/old.sh"
assert_eq "requests: a loop that never finishes one gets one a run" "2 1" "$(waiting) $(prompts)"

# A request is only for the agent it names
reset_drops
touch "$dr/busy"
drop ask "$(now_iso)" "for ask"; run_dropped || true
with_drops examples/ask.sh MACPILOT_AGENT_NAME=other
assert_eq "requests: another agent does not take it" "1 0" "$(waiting) $(prompts)"

# Line endings are signed as they are: Windows ones and extra ones at the end
# do not break the signature, but the label has to be exact
reset_drops
printf 'ask\n%s\r\nfirst\r\nlast\n\n' "$(now_iso)" > "$test_tmp/message"
cp "$test_tmp/message" "$df/$(sign_drop "$drop_key").txt"
run_dropped || true
assert_eq "drop: a time with a Windows line ending is refused" "1 0" "$(drop_log 'not ISO 8601') $(starts)"
reset_drops
printf 'ask\n%s\nfirst\r\nlast\n\n' "$(now_iso)" > "$test_tmp/message"
cp "$test_tmp/message" "$df/$(sign_drop "$drop_key").txt"
run_dropped || true
assert_eq "drop: line breaks at the end of the text are fine" "1 1" "$(starts) $(grep -c '^last$' "$dr/tmp/prompt-1")"

# The file changes while it is being checked. swap_during <command> <script>
# runs the script just before that command's first run; $file is the dropped
# file.
swap_during() {
  mkdir -p "$dr/swap"
  printf '#!/bin/sh\nfile="%s"\nif [ ! -e "%s" ]; then touch "%s"; %s; fi\nexec /usr/bin/%s "$@"\n' \
    "$df/$signature.txt" "$dr/swap/ran" "$dr/swap/ran" "$2" "$1" > "$dr/swap/$1"
  chmod +x "$dr/swap/$1"
  run_dropped PATH="$dr/swap:$dr/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" || true
  assert_ok "drop: swap during $1 happened" test -e "$dr/swap/ran"
  rm -rf "${dr:?}/swap"
}
reset_drops; drop ask "$(now_iso)" "signed text"
echo "someone else's words" > "$test_tmp/other.txt"
swap_during head "ln -sf '$test_tmp/other.txt' \"\$file\""
assert_eq "drop: swapped for a link before the read: refused" "1 0 0" "$(drop_log 'signature is wrong') $(starts) $(waiting)"
assert_eq "drop: the link's target is untouched" "someone else's words" "$(cat "$test_tmp/other.txt")"
reset_drops; drop ask "$(now_iso)" "signed text"
swap_during head "echo more >> \"\$file\""
assert_eq "drop: grown before the read: refused" "1 0" "$(drop_log 'signature is wrong') $(starts)"
reset_drops; drop ask "$(now_iso)" "signed text"
swap_during iconv "echo unsigned words > \"\$file\""
assert_eq "drop: replaced after the read: only the signed text is used" "1 0" \
  "$(grep -c '^signed text$' "$dr/tmp/prompt-1") $(grep -c 'unsigned words' "$dr/tmp/prompt-1")"

# A file without text only starts the job
reset_drops
drop ask "$(now_iso)" ""
run_dropped || true
assert_eq "drop: no text: started, no model call" "1 0" "$(starts) $(prompts)"

# Shell syntax in the text stays text
reset_drops
hostile="\$(touch $test_tmp/pwned) \`touch $test_tmp/pwned\`; touch $test_tmp/pwned
\" ; touch $test_tmp/pwned # %s \\n ../../approved/x * '"
drop ask "$(now_iso)" "$hostile"
run_dropped || true
assert_eq "drop: shell syntax is not run" "no" "$([ -e "$test_tmp/pwned" ] && echo yes || echo no)"
printf '%s\n' "$hostile" > "$test_tmp/hostile"
assert_eq "drop: shell syntax reaches the prompt unchanged" "2" "$(grep -cxFf "$test_tmp/hostile" "$dr/tmp/prompt-1")"
assert_eq "drop: nothing is approved or proposed" "0" "$(ls "$dr/approved" "$dr/inbox" | grep -c '\.sh$')"

# Refused, each for its own reason
reset_drops; drop ask "$(now_iso)" "private words" "$(printf '%s' "$drop_key" | tr 0 f)"
rejected_because "another secret" "signature is wrong"
assert_eq "drop: a rejected file is kept in done/, its text in no log" "1 0" \
  "$(ls "$dr/done" | grep -c '\.rejected$') $(grep -rl 'private words' "$dr/logs" "$dr/state" "$dr/curl.log" | grep -c '')"
reset_drops; drop ask "$(now_iso)" "text"; printf ' and more' >> "$df/$signature.txt"
rejected_because "text changed after signing" "signature is wrong"
reset_drops; drop ask "$(now_iso)" "text"; mv "$df/$signature.txt" "$df/$(inner_hash "$drop_key").txt"
rejected_because "a single hash" "signature is wrong"
reset_drops; drop ask "$(now_iso -v-16M)" "text"
rejected_because "signed 16 minutes ago" "outside the window"
reset_drops; drop ask "$(now_iso -v+5M)" "text"
rejected_because "signed in the future" "outside the window"
reset_drops; drop ask "yesterday" "text"
rejected_because "no time" "not ISO 8601"
reset_drops; drop other "$(now_iso)" "text"
rejected_because "label not allowed" "not in DROP_ALLOW"
reset_drops; drop ghost "$(now_iso)" "text"
rejected_because "label not scheduled" "not a job in config/schedule"
reset_drops; drop "ask ghost" "$(now_iso)" "text"
rejected_because "two labels" "not in DROP_ALLOW"
reset_drops; drop ask "$(now_iso)" "text"; sed -i '' '/^DROP_ALLOW/d' "$dr/config/.env"
rejected_because "nothing allowed by default" "not in DROP_ALLOW"
reset_drops; drop ask "$(now_iso)" "text"
mv "$df/$signature.txt" "$test_tmp/target.txt"; ln -s "$test_tmp/target.txt" "$df/$signature.txt"
rejected_because "a symlink" "not a regular file"
assert_ok "drop: a symlink's target is untouched" test -f "$test_tmp/target.txt"
reset_drops; mkdir "$df/$signature.txt"
rejected_because "a folder" "not a regular file"
reset_drops; mkfifo "$df/$signature.txt"
rejected_because "a pipe" "not a regular file"
reset_drops; drop ask "$(now_iso)" "$(head -c 5000 /dev/zero | tr '\0' a)"
rejected_because "a large file" "larger than 4096"
reset_drops; drop ask "$(now_iso)" "$(printf 'bad \377\376 bytes')"
rejected_because "a binary file" "not plain UTF-8"
reset_drops; printf 'ask\n%s\na\0b' "$(now_iso)" > "$test_tmp/message"
cp "$test_tmp/message" "$df/$(sign_drop "$drop_key").txt"
rejected_because "a signed file with a zero byte" "signature is wrong"
reset_drops; drop ask "$(now_iso)" "$(printf 'title \033]0;x\007')"
rejected_because "control characters" "not plain UTF-8"
reset_drops; echo hi > "$df/\$(touch x) holiday photo.txt"
rejected_because "another app's file" "__touch_x__holiday_photo.txt: the name is not"

reset_drops; drop ask "$(now_iso)" "text"; echo "bad label | examples/ask.sh | daily 08:00" >> "$dr/config/schedule"
rejected_because "a mistake in the schedule" "not a job in config/schedule"
sed -i '' '/^bad label/d' "$dr/config/schedule"

# Names that would mean something to a shell are only names
reset_drops
for odd in "-rf" "*" "a
b" " " "$signature.txt.txt" "${signature%?}g.txt" "$signature
.txt"; do echo junk > "$df/$odd"; done
run_dropped || true
assert_eq "drop: odd names are refused and removed" "7 7 0 0" \
  "$(drop_log 'Rejected .*the name is not') $(lines_in "$dr/logs/drop.log") $(left) $(starts)"

# A text that cannot be filed is refused, and the files after it still run
reset_drops; run_dropped || true
: > "$dr/requests/ask"
drop ask "$(now_iso)" "one"; drop ask "$(now_iso)" "two"
run_dropped || true
assert_eq "drop: a text that cannot be filed is refused and said so" "2 0 0" "$(drop_log 'could not be filed') $(starts) $(left)"

# A folder nothing can be moved out of: the run ends, and starts the job once
reset_drops; echo junk > "$df/junk"; drop ask "$(now_iso)" "text"; chmod 500 "$df"
run_dropped || true; run_dropped || true
chmod 700 "$df"
assert_eq "drop: files that cannot be removed do not loop" "1 4" "$(starts) $(drop_log 'Could not move')"

# Hidden files and iCloud placeholders are neither read nor removed
reset_drops; touch "$df/.DS_Store" "$df/.$signature.txt.icloud"
run_dropped || true
assert_eq "drop: hidden files are ignored" "2 0" "$(left) $(lines_in "$dr/logs/drop.log")"

# Limits: a flood of junk sends one notification, accepted files are counted,
# and one run handles at most 100 files
reset_drops
for n in 1 2 3; do echo junk > "$df/junk $n.txt"; done
run_dropped || true
assert_eq "drop: three junk files, one notification" "3 1" "$(drop_log Rejected) $(lines_in "$dr/curl.log")"
drop ask "$(now_iso)" "a real one"
run_dropped DROP_CAP=1 || true
assert_eq "drop: junk does not use up DROP_CAP" "1" "$(starts)"
reset_drops
for n in 1 2 3; do drop ask "$(now_iso)" "question $n"; done
run_dropped DROP_CAP=2 || true
assert_eq "drop: DROP_CAP holds and is logged" "2 1" "$(starts) $(drop_log 'daily cap of 2 files')"
reset_drops
n=0; while [ "$n" -lt 103 ]; do : > "$df/junk$n"; n=$((n + 1)); done
run_dropped || true
assert_eq "drop: one run handles 100 files" "3" "$(left)"

# STOP holds everything
reset_drops; drop ask "$(now_iso)" "text"; touch "$dr/STOP"
assert_ok "drop: STOP exits 0" run_dropped
assert_eq "drop: STOP leaves the file" "1 0" "$(left) $(starts)"
rm -f "${dr:?}/STOP"
run_dropped || true
assert_eq "drop: after STOP the file is handled" "0 1" "$(left) $(starts)"

# A bad setup turns the feature off and touches nothing
off_because() {
  assert_fail "drop: $1: fails" run_dropped
  assert_eq "drop: $1: says why, touches nothing" "1 1 0" "$(drop_log "ERROR: .*$2") $(left) $(starts)"
}
reset_drops; drop ask "$(now_iso)" "text"; sed -i '' '/^DROP_SECRET/d' "$dr/config/.env"
off_because "no secret" "DROP_SECRET"
run_dropped || true
assert_eq "drop: a bad setup notifies once a day" "1" "$(lines_in "$dr/curl.log")"
reset_drops; drop ask "$(now_iso)" "text"; sed -i '' 's/^DROP_SECRET=.*/DROP_SECRET=abc123/' "$dr/config/.env"
off_because "a short secret" "DROP_SECRET"
assert_eq "drop: a bad secret is not logged" "0" "$(drop_log abc123)"
reset_drops; drop ask "$(now_iso)" "text"; echo "DROP_WINDOW=forever" >> "$dr/config/.env"
off_because "a window that is not a number" "whole numbers"
reset_drops; drop ask "$(now_iso)" "text"; echo "DROP_WINDOW=43201" >> "$dr/config/.env"
off_because "a window longer than used signatures are kept" "at most 43200"
reset_drops; drop ask "$(now_iso)" "text"; chmod 000 "$df"
assert_fail "drop: an unreadable folder fails" run_dropped
chmod 700 "$df"
assert_eq "drop: an unreadable folder says why" "1 1" "$(drop_log 'macOS does not let') $(left)"
# By their real paths, so it is this rule that refuses them and not the one on links
real_tmp="$(cd "$test_tmp" && pwd -P)"
for folder in "$real_tmp/dropped/approved" "$real_tmp/DROPPED/approved" "$real_tmp/dropped" "$real_tmp"; do
  reset_drops; mkdir -p "$dr/approved"; echo "echo no" > "$dr/approved/waiting.sh"
  assert_fail "drop: refuses the folder ${folder#"$real_tmp"}/" run_dropped DROP_FOLDER="$folder"
  assert_eq "drop: ${folder#"$real_tmp"}/ is untouched, and the log says why" "echo no 1" \
    "$(cat "$dr/approved/waiting.sh") $(drop_log 'outside the MacPilot folder')"
done

# Whoever can write to iCloud Drive could replace the folder with a link
reset_drops; mkdir -p "$test_tmp/precious"; echo mine > "$test_tmp/precious/file"
rmdir "$df"; ln -s "$test_tmp/precious" "$df"
assert_fail "drop: refuses a folder that is a link" run_dropped
assert_eq "drop: a link: says why" "1" "$(drop_log 'not a link')"
assert_eq "drop: the link's target is untouched" "mine" "$(cat "$test_tmp/precious/file")"

# Rotation: a rejected file is kept for the full time however old it is, and
# the record of a used signature outlives the window even at 0 days
reset_drops; echo mine > "$df/old.txt"; touch -t 202001010000 "$df/old.txt"
drop ask "$(now_iso)" "text"
run_dropped || true
touch -t "$(date -v-12H +%Y%m%d%H%M)" "$dr/state/drop-used-"*
sh "$dr/lib/rotate-logs.sh" 0 >/dev/null
assert_eq "rotate: an old rejected file is kept" "1" "$(ls "$dr/done" | grep -c 'old\.txt\.rejected$')"
assert_eq "rotate: a used signature is remembered" "1" "$(ls "$dr/state" | grep -c '^drop-used-')"

# Requests nobody finished age out
reset_drops; mkdir -p "$dr/requests/ask"
touch -t 202001010000 "$dr/requests/ask/1-old.txt"; touch "$dr/requests/ask/2-new.txt"
sh "$dr/lib/rotate-logs.sh" >/dev/null
assert_eq "rotate: old requests are deleted, new ones kept" "2-new.txt" "$(ls "$dr/requests/ask")"
=======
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
# A fake model that counts its calls and answers with a report, or with SAY
cat > "$rt/bin/triager" <<FAKE
#!/bin/sh
echo call >> "$rt/reports/speaker-calls"
cat > "$rt/reports/triager-stdin"
[ "\$SAY" = nothing ] || echo "\${SAY:-triaged}"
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
assert_ok "triage: works with a model that has no tools" triage MACPILOT_RUNNER=ollama MACPILOT_MODEL=my-model MACPILOT_AGENT_NAME=triage-local
assert_eq "triage: whose answer is the report" "answer from ollama" "$(cat "$rt/reports/triage-local-$(date +%Y%m%d).md")"
rm -f "$rt"/reports/triage-local-*
assert_eq "triage: the answer is the report" "triaged" "$(cat "$rt/reports/triage-github-$(date +%Y%m%d).md")"
assert_eq "triage: the issues are in the prompt" '[{"number":1,"title":"Crash","body":""}]' "$(tail -1 "$rt/reports/triager-stdin")"
triage MACPILOT_AGENT_NAME=triage-other
assert_eq "triage: each label has its own report" "2" "$(ls "$rt/reports" | grep -c '\.md$')"
assert_eq "triage: each label calls the model for itself" "2" "$(calls)"
rm -f "$rt/reports/speaker-calls"; echo call > "$rt/reports/speaker-calls"
echo '[{"number":2,"title":"Slow"},{"number":1,"title":"Crash"}]' > "$srv/issues"
triage
assert_eq "triage: a new issue calls the model again" "2" "$(calls)"

# No answer is not done, and leaves an earlier report alone. A long body is cut.
printf '[{"number":3,"title":"Leak","body":"%s"}]' "$(head -c 3000 /dev/zero | tr '\0' x)" > "$srv/issues"
assert_fail "triage: no answer is a failure" triage SAY=nothing
assert_eq "triage: the earlier report stands" "triaged" "$(cat "$rt/reports/triage-github-$(date +%Y%m%d).md")"
assert_eq "triage: a long issue is cut at 2000 characters" "2000" "$(tail -1 "$rt/reports/triager-stdin" | jq -r '.[0].body | length')"
triage
assert_eq "triage: tried again after a run that gave no answer" "4" "$(calls)"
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
# 19. The macpilot command: status, run, inbox, new, doctor, help
# ============================================================
echo "--- macpilot command ---"

mc="$test_tmp/command"
mkdir -p "$mc/home/Library/LaunchAgents" "$mc/agents" "$mc/fakebin"
cp -R "$MACPILOT_DIR/bin" "$MACPILOT_DIR/lib" "$MACPILOT_DIR/config" "$MACPILOT_DIR/docs" "$MACPILOT_DIR/README.md" "$mc/"
rm -f "$mc/config/.env" "$mc/config/schedule"
printf '#!/bin/sh\necho ok\n' > "$mc/fakebin/myrunner"; chmod +x "$mc/fakebin/myrunner"
cat > "$mc/agents/hello.sh" <<'HELLO'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
echo "ran as $AGENT_NAME with $GREETING"
HELLO
chmod +x "$mc/agents/hello.sh"
printf '%s\n' "hello | agents/hello.sh | daily 07:30 | GREETING=good morning" \
  "sweep | lib/run-approved.sh | every 30m" > "$mc/config/schedule"
macpilot() {
  env -i HOME="$mc/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner \
    PATH="$mc/fakebin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin" "$@" sh "$mc/bin/macpilot"
}
mp() { macpilot "$@" 2>&1; }
# The text of each row of a box, without the box
cells() { sed -n 's/^│ \(.*\) │$/\1/p' | sed 's/ *$//'; }

# Status
out="$(macpilot)"
assert_eq "status: starts with the banner from README.md" "$(sed -n 2p "$MACPILOT_DIR/README.md")" "$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "status: then the MacPilot box" "1" "$(printf '%s\n' "$out" | grep -c '^┌─ MacPilot ─')"
assert_eq "status: says agents are running" "Agents          ● Running" "$(printf '%s\n' "$out" | cells | sed -n 1p)"
assert_eq "status: today's notifications and model calls" "Notifications   0 of 5 today|Model calls     0 of 20 today" \
  "$(printf '%s\n' "$out" | cells | sed -n 2,3p | tr '\n' '|' | sed 's/|$//')"
assert_eq "status: the jobs table has its headings" "  JOB     SCHEDULE      LAST RUN   RESULT   ACTIVE" "$(printf '%s\n' "$out" | cells | sed -n 4p)"
assert_eq "status: a job that never ran, not installed" "○ hello   daily 07:30   never      -        no, run ./install.sh" "$(printf '%s\n' "$out" | cells | sed -n 5p)"
assert_eq "status: every job has a row" "1" "$(printf '%s\n' "$out" | cells | grep -c '^○ sweep   every 30m ')"
mkdir -p "$mc/logs"
printf '%s\n' "[2026-12-11 07:30:02] OK (turns: 1/10)" "answer" "---" "[2026-12-12 07:30:09] FAILED (exit 1)" > "$mc/logs/hello.log"
env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/lib/schedule.sh" plist hello > "$mc/home/Library/LaunchAgents/com.macpilot.hello.plist"
touch -t 202612120730.09 "$mc/logs/hello.log"
assert_eq "status: the last result and its time, once installed" "1" "$(macpilot | cells | grep -c '^● hello   daily 07:30   2026-12-12 07:30   FAILED   yes$')"
# A later run that skipped the model: launchd kept its output, the log has nothing new
echo "Unchanged since the last check-in." > "$mc/logs/hello.out"; touch -t 202612131015.00 "$mc/logs/hello.out"
assert_eq "status: a run that skipped the model is still the last run" "1" \
  "$(macpilot | cells | grep -c '^● hello   daily 07:30   2026-12-13 10:15   FAILED on 2026-12-12   yes$')"
rm -f "$mc/logs/hello.out"
# A job the run cap refused, and the count in the first box
cp "$mc/logs/hello.log" "$mc/hello.log"
echo "[2026-12-13 07:30:04] HELD: daily cap of 2 model calls reached" >> "$mc/logs/hello.log"; touch -t 202612130730.04 "$mc/logs/hello.log"
assert_eq "status: a job the run cap refused" "1" \
  "$(macpilot | cells | grep -c '^● hello   daily 07:30   2026-12-13 07:30   held by the cap   yes$')"
mv "$mc/hello.log" "$mc/logs/hello.log"
mkdir -p "$mc/state"; printf 'hello\nsweep\n' > "$mc/state/runs-$(date +%Y-%m-%d)"
assert_eq "status: counts today's model calls" "1" "$(macpilot MACPILOT_RUN_CAP=3 | cells | grep -c '^Model calls     2 of 3 today$')"
assert_eq "status: yellow only once the cap is reached" "0 1" \
  "$(macpilot CLICOLOR_FORCE=1 MACPILOT_RUN_CAP=3 | grep -c "$(printf '\033')\[33m2 of 3 today") $(macpilot CLICOLOR_FORCE=1 MACPILOT_RUN_CAP=2 | grep -c "$(printf '\033')\[33m2 of 2 today")"
rm -f "$mc/state/runs-"*
mkdir -p "$mc/inbox"; printf '#!/bin/sh\n# MacPilot proposal from improve, 2026-12-12 05:00\n# Apply the proposed changes\ntouch "%s/applied"\n' "$mc" > "$mc/inbox/improve-1.sh"
assert_eq "status: names what is waiting, with the commands" \
  "Proposal   improve-1|Does       Apply the proposed changes|Proposed   from improve, 2026-12-12 05:00|To read    macpilot show improve-1|To approve macpilot approve improve-1|To reject  macpilot reject improve-1" \
  "$(macpilot | cells | grep -A 5 '^Proposal  ' | tr '\n' '|' | sed 's/|$//')"
assert_eq "status: no Decided box before anything was" "0" "$(macpilot | grep -c '^┌─ Decided ')"
assert_eq "status: counts what is waiting" "1" "$(macpilot | cells | grep -c '^Proposals  *1$')"
mkdir -p "$mc/requests/ask"; touch "$mc/requests/ask/1-new.txt" "$mc/requests/ask/2-failed.1.99999.txt" "$mc/requests/ask/3-half"
assert_eq "status: counts requests that wait, tried before or not" "1" "$(macpilot | cells | grep -c '^Requests  *2$')"
rm -rf "${mc:?}/requests"

# STOP: the command keeps working, a job does not
assert_ok "stop: creates STOP" macpilot sh -c 'sh "$0" stop >/dev/null && test -e "$1/STOP"' "$mc/bin/macpilot" "$mc"
macpilot_stop_out="$(mp)"
assert_eq "stop: status still works and says so" "1" "$(printf '%s\n' "$macpilot_stop_out" | grep -c 'STOP is on: no agent runs')"
assert_eq "stop: a job the command runs is held" "0" "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" run hello 2>/dev/null | grep -c 'ran as')"
assert_eq "stop: MACPILOT_COMMAND in a job's environment changes nothing" "0" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" MACPILOT_COMMAND=1 sh "$mc/agents/hello.sh" 2>/dev/null | grep -c 'ran as')"
env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" resume >/dev/null
assert_eq "resume: removes STOP" "no" "$([ -e "$mc/STOP" ] && echo yes || echo no)"

# run: the job's own label and variables
assert_eq "run: label and variables from the schedule line" "ran as hello with good morning" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" run hello 2>/dev/null)"
assert_fail "run: an unknown label fails" env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" run nope
assert_eq "schedule jobs: label, script and when" "hello|agents/hello.sh|daily 07:30" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/lib/schedule.sh" jobs | sed -n 1p)"
ln -s "$mc/bin/macpilot" "$mc/fakebin/macpilot"
assert_eq "works when called through a link" "ran as hello with good morning" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" "$mc/fakebin/macpilot" run hello 2>/dev/null)"
printf 'one\ntwo\nthree\n' > "$mc/logs/sweep.log"
echo "printed by the script" > "$mc/logs/sweep.out"
assert_eq "logs: what the script printed is shown too" "1" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" logs sweep | cells | grep -c '^printed by the script$')"
rm -f "$mc/logs/sweep.out"
chmod -x "$mc/agents/hello.sh"
assert_eq "run: a script that cannot be run says how to fix it" "1" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" run hello 2>&1 | grep -c 'chmod +x agents/hello.sh')"
chmod +x "$mc/agents/hello.sh"
assert_eq "logs: the end of the job's log" "two three" \
  "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" logs sweep 2 | cells | tr '\n' ' ' | sed 's/ $//')"

# The inbox
cmd() { env -i HOME="$mc/home" PATH="$mc/fakebin:/usr/bin:/bin" MACPILOT_RUNNER=myrunner sh "$mc/bin/macpilot" "$@"; }
# The same, passing on the colour setting it is called with
cmd_env() { env -i HOME="$mc/home" PATH="$mc/fakebin:/usr/bin:/bin" MACPILOT_RUNNER=myrunner CLICOLOR_FORCE="${CLICOLOR_FORCE:-}" sh "$mc/bin/macpilot" "$@"; }
assert_eq "inbox: name, what it does, who proposed it" "Proposal   improve-1|Does       Apply the proposed changes|Proposed   from improve, 2026-12-12 05:00" \
  "$(cmd inbox | cells | sed -n '1,3p' | tr '\n' '|' | sed 's/|$//')"
assert_eq "show: prints the proposal" "1" "$(cmd show improve-1 | grep -c 'touch ')"
assert_eq "inbox: the commands that decide on it" "To read    macpilot show improve-1|To approve macpilot approve improve-1|To reject  macpilot reject improve-1" \
  "$(cmd inbox | cells | sed -n '4,6p' | tr '\n' '|' | sed 's/|$//')"
cp "$mc/inbox/improve-1.sh" "$mc/inbox/other.sh"
assert_eq "inbox: every proposal, with a line between them" "2 1" "$(cmd inbox | cells | grep -c '^Proposal ') $(cmd inbox | grep -c '^├')"
for verb in show approve reject; do
  assert_eq "$verb: a wrong name lists the right ones" "macpilot: no proposal named nope is waiting. Waiting: improve-1 other" "$(cmd $verb nope 2>&1)"
  assert_eq "$verb: so does no name" "macpilot: which proposal? Waiting: improve-1 other" "$(cmd $verb 2>&1)"
done
rm -f "$mc/inbox/other.sh"
assert_fail "show: a path is not a name" cmd show ../config/schedule
assert_fail "approve: refused without a terminal" cmd approve improve-1 < /dev/null
assert_eq "approve: refused, so still in the inbox" "1" "$(ls "$mc/inbox" | grep -c '^improve-1.sh$')"
script -q /dev/null env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" approve improve-1 < /dev/null >/dev/null 2>&1 || true
assert_eq "approve: from a terminal, moved to approved/ and not run" "1 no" \
  "$(ls "$mc/approved" | grep -c '^improve-1.sh$') $([ -e "$mc/applied" ] && echo yes || echo no)"
cp "$mc/approved/improve-1.sh" "$mc/inbox/"
script -q /dev/null env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/bin/macpilot" approve improve-1 < /dev/null >/dev/null 2>&1 || true
assert_eq "approve: never replaces one already approved" "1" "$(ls "$mc/inbox" | grep -c '^improve-1.sh$')"
rm -f "$mc/approved/improve-1.sh"
cmd reject improve-1 >/dev/null
assert_eq "reject: out of the inbox, kept in done/ unrun" "0 1 no" \
  "$(ls "$mc/inbox" | wc -l | tr -d ' ') $(ls "$mc/done" | grep -c 'improve-1.sh.rejected$') $([ -e "$mc/applied" ] && echo yes || echo no)"
assert_eq "reject: the agent that proposed it is told" "1" "$(grep -c '  Proposal rejected by the user, not applied: Apply the proposed changes$' "$mc/ledger/improve.md")"
assert_eq "show: with nothing waiting it says so" "macpilot: no proposal named improve-1 is waiting. Nothing is waiting." "$(cmd show improve-1 2>&1)"
assert_eq "inbox: empty says so" "Nothing is waiting." "$(cmd inbox | cells | sed -n 1p)"

# Decided: what became of the last proposals, beside the reports that mention them
decided() { sed -n '/^┌─ Decided /,$p' | cells | grep -v '^ ' | sed 's/, 20[0-9-]* [0-9:]*$//' | tr '\n' '|' | sed 's/|$//'; }
header() { printf '#!/bin/sh\n# MacPilot proposal from %s, 2026-12-12 05:00\n# %s\n' "$1" "$2"; }
assert_eq "decided: rejected" "Rejected   improve-1" "$(cmd inbox | decided)"
assert_eq "decided: says what it was" "1" "$(cmd inbox | sed -n '/Decided/,$p' | cells | grep -c '^           Apply the proposed changes$')"
rm -f "$mc/done"/*
header hello "Say hello" > "$mc/done/20261209-080000-old.sh"
header hello "Say hello" > "$mc/done/20261210-080000-greet.sh"
header other "Break" > "$mc/done/20261211-080000-break.sh.failed"
header other "No" > "$mc/done/20261212-083000-no.sh.rejected"
touch "$mc/done/20261213-080000-notes.txt.skipped" "$mc/done/20261213-080000-ask-1765-ab.failed"
assert_eq "decided: the last three, newest first, and only proposals" "Rejected   no|Failed     break|Applied    greet" "$(cmd inbox | decided)"
assert_eq "decided: when" "1" "$(cmd inbox | cells | grep -c '^Rejected   no, 2026-12-12 08:30$')"
assert_eq "status: shows them too" "Rejected   no|Failed     break|Applied    greet" "$(cmd | decided)"
assert_eq "reports: shows them too" "Rejected   no|Failed     break|Applied    greet" "$(cmd reports | decided)"
assert_eq "decided: red when it failed" "1" "$(CLICOLOR_FORCE=1 cmd_env inbox | grep -c "$(printf '\033')\[31mFailed")"
header other "Taken back" > "$mc/done/20261214-090000-back.sh.withdrawn"
assert_eq "decided: one the agent took back" "Withdrawn  back" "$(cmd inbox | decided | cut -d '|' -f 1)"; rm -f "$mc/done/20261214-090000-back.sh.withdrawn"
header other "Gone" > "$mc/inbox/gone.sh"; mkdir -p "$mc/state/proposed"; cp "$mc/inbox/gone.sh" "$mc/state/proposed/"; rm "$mc/inbox/gone.sh"
assert_eq "decided: a file deleted from inbox/ shows as rejected" "Rejected   gone|Rejected   no|Failed     break" "$(cmd | decided)"

# new
printf 'hello | agents/hello.sh | daily 07:30 | GREETING=good morning\nsweep | lib/run-approved.sh | every 30m' > "$mc/config/schedule"
cmd new week-notes >/dev/null
assert_ok "new: the script is valid shell" sh -n "$mc/agents/week-notes.sh"
assert_ok "new: the script can be run" test -x "$mc/agents/week-notes.sh"
assert_eq "new: the skill has its front matter" "name: week-notes" "$(sed -n 2p "$mc/agents/skills/week-notes/SKILL.md")"
assert_eq "new: a commented line in config/schedule" "# week-notes | agents/week-notes.sh | daily 09:00" "$(tail -1 "$mc/config/schedule")"
assert_eq "new: the schedule's jobs are unchanged" "hello sweep" "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/lib/schedule.sh" labels | tr '\n' ' ' | sed 's/ $//')"
assert_eq "new: the new agent saves the answer as its report" "ok" "$(env -i HOME="$mc/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=myrunner PATH="$mc/fakebin:/usr/bin:/bin" sh "$mc/agents/week-notes.sh" >/dev/null 2>&1; cat "$mc"/reports/week-notes-*.md)"; rm -f "$mc"/reports/week-notes-*.md
assert_fail "new: an existing name is refused" cmd new week-notes
assert_fail "new: a name with a slash is refused" cmd new ../evil
assert_fail "new: no name is refused" cmd new

# doctor
assert_fail "doctor: fails while a job is not installed" cmd doctor
assert_eq "doctor: names the job and the fix" "1" "$(cmd doctor | cells | grep -c '^FIX    sweep is not installed: ./install.sh')"
env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/lib/schedule.sh" plist sweep > "$mc/home/Library/LaunchAgents/com.macpilot.sweep.plist"
assert_ok "doctor: passes once everything is installed" cmd doctor
echo "hello | agents/hello.sh | daily 08:00" > "$mc/config/schedule.new"; sed 1d "$mc/config/schedule" >> "$mc/config/schedule.new"; mv "$mc/config/schedule.new" "$mc/config/schedule"
assert_eq "doctor: a line changed since install" "1" "$(cmd doctor | cells | grep -c '^FIX    hello changed since it was installed')"
env -i HOME="$mc/home" PATH="/usr/bin:/bin" sh "$mc/lib/schedule.sh" plist hello > "$mc/home/Library/LaunchAgents/com.macpilot.hello.plist"
printf 'DROP_FOLDER=%s\nDROP_SECRET=tooshort\n' "$mc/docs" > "$mc/config/.env"; chmod 644 "$mc/config/.env"
out="$(cmd doctor 2>/dev/null || true)"
assert_eq "doctor: loose .env permissions and a bad secret" "1 1" \
  "$(printf '%s\n' "$out" | cells | grep -c '^FIX    config/.env can be read by others') $(printf '%s\n' "$out" | cells | grep -c '^FIX    DROP_SECRET must be')"
assert_eq "doctor: never prints the secret" "0" "$(printf '%s\n' "$out" | grep -c tooshort)"
rm -f "$mc/config/.env"
assert_eq "doctor: a missing runner" "1" "$(env -i HOME="$mc/home" PATH="/usr/bin:/bin" MACPILOT_RUNNER=nosuchrunner sh "$mc/bin/macpilot" doctor | cells | grep -c '^FIX    runner not found on PATH: nosuchrunner')"

# doctor and a local model: is it named, and is it there?
cat > "$mc/fakebin/ollama" <<'FAKE'
#!/bin/sh
[ "$2" = my-model ] || { echo "Error: model '$2' not found" >&2; exit 1; }
FAKE
chmod +x "$mc/fakebin/ollama"
doctor_ollama() { env -i HOME="$mc/home" PATH="$mc/fakebin:/usr/bin:/bin" MACPILOT_RUNNER=ollama "$@" sh "$mc/bin/macpilot" doctor | cells; }
out="$(doctor_ollama MACPILOT_MODEL=my-model)"
assert_eq "doctor: a local model that is ready, and what it cannot do" "1 1 1" \
  "$(printf '%s\n' "$out" | grep -c '^ok     runner found: ollama') $(printf '%s\n' "$out" | grep -c '^ok     local model ready: my-model') $(printf '%s\n' "$out" | grep -c '^note   ollama has no tools')"
assert_eq "doctor: a local model that is not there" "1" "$(doctor_ollama MACPILOT_MODEL=other | grep -c '^FIX    ollama cannot run other')"
assert_eq "doctor: no local model named" "1" "$(doctor_ollama | grep -c '^FIX    MACPILOT_MODEL is not set')"

# help
assert_eq "help: lists every command" "12" "$(cmd help | cells | grep -c '^macpilot')"
assert_eq "help: lists the docs pages as topics" "1" "$(cmd help | cells | grep -c '^polling  *Polling$')"
assert_eq "help TOPIC: prints that page" "# Polling" "$(cmd help polling | sed -n 1p)"
assert_fail "help: an unknown topic fails" cmd help nope
assert_fail "an unknown command fails" cmd frobnicate

# reports
assert_eq "reports: none yet" "No reports yet." "$(cmd reports | cells | sed -n 1p)"
assert_eq "status: no report line without a report" "0" "$(cmd | grep -c 'Newest report')"
mkdir -p "$mc/reports"
printf '# Hello\n\nNothing much today.\n' > "$mc/reports/hello-20261211.md"; touch -t 202612110800.00 "$mc/reports/hello-20261211.md"
printf '# Hello\n\nThe second one.\nMore.\n' > "$mc/reports/hello-20261212.md"; touch -t 202612120800.00 "$mc/reports/hello-20261212.md"
printf '# Other\n\nFrom another job.\n' > "$mc/reports/hello-work-20261213.md"; touch -t 202612130800.00 "$mc/reports/hello-work-20261213.md"
assert_eq "reports: newest first, with when and the first line" \
  "Report    hello-work-20261213|Written   2026-12-13 08:00|Summary   From another job.|Report    hello-20261212|Written   2026-12-12 08:00|Summary   The second one." \
  "$(cmd reports | cells | sed -n '1,6p' | tr '\n' '|' | sed 's/|$//')"
assert_eq "reports LABEL: that job's newest, in full" "# Hello||The second one.|More." \
  "$(cmd reports hello | sed '/^┌─ Decided/,$d' | cells | tr '\n' '|' | sed 's/|$//')"
assert_eq "reports LABEL: what became of that job's proposals only" "Applied    greet|Applied    old" "$(cmd reports hello | decided)"
assert_eq "reports LABEL: says which report and when" "1" "$(cmd reports hello | grep -c '^┌─ hello-20261212 ─.* 2026-12-12 08:00 ─┐$')"
assert_fail "reports LABEL: a job with none fails" cmd reports sweep
assert_fail "reports LABEL: a path is not a label" cmd reports ../config
assert_eq "status: the newest report and its first line" "Report    hello-work-20261213|Written   2026-12-13 08:00|Summary   From another job." \
  "$(cmd | sed -n '/Newest report/,$p' | cells | tr '\n' '|' | sed 's/|$//')"

# colour: none when the output is not a terminal, and the same text when it is.
# A proposal waits, with a description too long for one line
header hello "$(printf 'word %.0s' $(seq 1 60))" > "$mc/inbox/waits.sh"
esc="$(printf '\033')"
strip() { sed "s/$esc\[[0-9;]*m//g"; }
for view in "" doctor inbox reports "reports hello" help "help polling" "logs sweep"; do
  # shellcheck disable=SC2086
  plain="$(cmd $view 2>&1 || true)"
  # shellcheck disable=SC2086
  painted="$(CLICOLOR_FORCE=1 cmd_env $view 2>&1 || true)"
  assert_eq "colour: ${view:-status} has none when piped" "0" "$(printf '%s' "$plain" | grep -c "$esc" || true)"
  assert_eq "colour: ${view:-status} has some when forced" "1" "$(printf '%s' "$painted" | grep -c "$esc" | sed 's/^[1-9][0-9]*$/1/')"
  assert_eq "colour: ${view:-status} is the same text without it" "$plain" "$(printf '%s' "$painted" | strip)"
done
assert_eq "colour: NO_COLOR wins over a forced terminal" "0" \
  "$(env -i HOME="$mc/home" PATH="$mc/fakebin:/usr/bin:/bin" MACPILOT_RUNNER=myrunner NO_COLOR=1 CLICOLOR_FORCE=1 sh "$mc/bin/macpilot" | grep -c "$esc" || true)"
printf '[2026-12-12 07:30:09] FAILED (exit 1)\n' > "$mc/logs/hello.log"
assert_eq "colour: a failed job is red" "1" \
  "$(CLICOLOR_FORCE=1 cmd_env | grep -c "$esc\[31mFAILED")"
printf 'A line far too long for a box: %s\n' "$(printf '%0200d' 0)" >> "$mc/reports/hello-20261212.md"
# A shell in a UTF-8 locale reads variable names differently: the output must still be whole characters
# (into a file: macOS's iconv can fail on valid text when it writes to /dev/null)
assert_ok "layout: valid UTF-8 from a shell in a UTF-8 locale" sh -c 'LANG=en_US.UTF-8 sh "$0" | iconv -f UTF-8 -t UTF-8 > "$1"' "$mc/bin/macpilot" "$mc/utf8"
assert_eq "layout: every line of every box is one column short of the screen" "79" \
  "$(for view in "" doctor inbox reports "reports hello" help "logs hello"; do cmd $view 2>&1; done | grep '[│┌├└]' | while IFS= read -r rule; do printf '%s' "$rule" | LC_ALL=en_US.UTF-8 wc -m | tr -d ' '; done | sort -u | tr '\n' ' ' | sed 's/ $//')"
assert_eq "colour: a failed line in a log is red" "1" \
  "$(CLICOLOR_FORCE=1 cmd_env logs hello | grep -c "$esc\[31m\[2026-12-12 07:30:09\] FAILED")"

# A view at a terminal starts at the top of an empty screen: one line break
# less than the terminal has rows, then the cursor home, once, and no erasing
on_screen() {
  script -q /dev/null env -i HOME="$mc/home" PATH="$mc/fakebin:/usr/bin:/bin" TERM="$screen_term" MACPILOT_RUNNER=myrunner \
    sh -c 'stty rows 30 cols 100; exec sh "$@"' sh "$mc/bin/macpilot" "$@" < /dev/null 2>&1 | tr -d '\r'
}
screen_term=xterm
for view in "" doctor inbox reports help "help polling" "logs hello"; do
  # shellcheck disable=SC2086
  seen="$(on_screen $view)"
  assert_eq "screen: ${view:-status} starts at the top of an empty one" "29 1 0" \
    "$(printf '%s\n' "$seen" | awk -v e="$esc" 'index($0, e "[H") { print NR - 1; exit }') $(printf '%s' "$seen" | grep -cF "$esc[H") $(printf '%s' "$seen" | grep -cE "$esc\[[0-9]*J" || true)"
done
assert_eq "screen: a command that fails leaves it alone" "0" "$(on_screen logs nosuch | grep -cF "$esc[H" || true)"
screen_term=dumb
assert_eq "screen: a dumb terminal is left alone" "0" "$(on_screen inbox | grep -cF "$esc[H" || true)"
assert_eq "screen: piped output is left alone" "0" "$(CLICOLOR_FORCE=1 cmd_env inbox | grep -cF "$esc[H" || true)"

# ============================================================
# 20. The experiment loop: suggest, measure, judge, prove, propose
# ============================================================
echo "--- Experiment loop ---"

# The home has a quote and a space in its name, to test every path in a proposal
tn="$test_tmp/tune's home"
mkdir -p "$tn/bin" "$tn/home" "$tn/config"
cp -R "$MACPILOT_DIR/lib" "$MACPILOT_DIR/examples" "$tn/"
cp -R "$MACPILOT_DIR/config/sandbox" "$tn/config/"

# --- The primitives ---
cat > "$tn/examples/prims.sh" <<'PRIMS'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
"$@"
PRIMS
prim() { env -i HOME="$tn/home" MACPILOT_NOTIFY=false PATH="/usr/bin:/bin" sh "$tn/examples/prims.sh" "$@"; }

mkdir -p "$tn/sum/a" "$tn/sum/b"; echo one > "$tn/sum/a/x"; echo one > "$tn/sum/b/x"
assert_eq "sum_of: the same contents, the same sum" "$(prim sum_of "$tn/sum/a")" "$(prim sum_of "$tn/sum/b")"
mv "$tn/sum/b/x" "$tn/sum/b/y"
assert_fail "sum_of: a renamed file is a difference" test "$(prim sum_of "$tn/sum/a")" = "$(prim sum_of "$tn/sum/b")"
assert_eq "sum_of: a file" "$(echo one | shasum -a 256 | cut -c 1-64)" "$(prim sum_of "$tn/sum/a/x")"
assert_eq "sum_of: nothing there, nothing printed" "" "$(prim sum_of "$tn/sum/nope")"

lines() { printf "$1" | prim answer_lines "$2" "$3"; }
assert_eq "answer_lines: only whole lines of that form" "GO: 1|GO: 3" \
  "$(lines 'Sure!\nGO: 1\n  GO: 2\n`GO: 2`\nGO: 3  \r\nGO: 4x\n' 9 'GO: [0-9]+' | tr '\n' '|' | sed 's/|$//')"
assert_eq "answer_lines: alternatives are matched whole too" "a" "$(lines 'a\nxb\nbx\n' 9 'a|b')"
assert_eq "answer_lines: at most MAX" "1" "$(lines 'x\nx\nx\n' 1 x | grep -c '')"
assert_ok "answer_lines: no line is not a failure" prim answer_lines 1 x < /dev/null

cat > "$tn/examples/scratcher.sh" <<'SCRATCHER'
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"
scratch_dir
echo "$scratch"
echo x > "$scratch/file"
case "$1" in fail) false ;; wait) sleep 2; echo "not stopped" ;; esac
SCRATCHER
scratcher() { env -i HOME="$tn/home" MACPILOT_NOTIFY=false PATH="/usr/bin:/bin" sh "$tn/examples/scratcher.sh" "$@"; }
left() { ls -A "$tn/tmp" | grep -c '' || true; }
assert_eq "scratch_dir: in tmp/, named after the agent" "1" "$(scratcher | grep -c '/tmp/scratcher\.')"
assert_eq "scratch_dir: removed at the end" "0" "$(left)"
assert_fail "scratch_dir: a failed script still fails" scratcher fail
assert_eq "scratch_dir: removed after a failure" "0" "$(left)"
env -i HOME="$tn/home" PATH="/usr/bin:/bin" sh "$tn/examples/scratcher.sh" wait > "$tn/waited" 2>&1 &
waiter=$!
tries=0; while [ "$(left)" = 0 ] && [ "$tries" -lt 50 ]; do sleep 0.1; tries=$((tries + 1)); done
assert_eq "scratch_dir: there while the script runs" "1" "$(left)"
kill "$waiter"; wait "$waiter" 2>/dev/null
assert_eq "scratch_dir: removed when the script is stopped" "0 0" "$(left) $(grep -c 'not stopped' "$tn/waited")"
mkdir -p "$tn/tmp/killed"; echo x > "$tn/tmp/killed/file"; touch -t 202501010000 "$tn/tmp/killed"
mkdir "$tn/tmp/in-use"
sh "$tn/lib/rotate-logs.sh" > /dev/null
assert_eq "rotate: an old leftover in tmp/ is deleted, a new empty folder is not" "in-use" "$(ls -A "$tn/tmp")"
rmdir "$tn/tmp/in-use"

# propose_files with folders, and a target that is not there yet
mkdir -p "$tn/reports/new" "$tn/live"
echo "new" > "$tn/reports/new/a"; echo "old" > "$tn/live/a"; echo "mine" > "$tn/live/b"; echo "first" > "$tn/reports/one"
tune_approved() { env -i HOME="$tn/home" MACPILOT_NOTIFY=false PATH="/usr/bin:/bin" sh "$tn/lib/run-approved.sh" > /dev/null 2>&1; }
put() { prim propose_files put "Put files" reports/new "$(prim sum_of "$tn/reports/new")" live "$1" reports/one "$(prim sum_of "$tn/reports/one")" "$tn/fresh" ""; }
assert_ok "propose_files: files a folder and a file" put "$(prim sum_of "$tn/live")"
mv "$tn/inbox/put.sh" "$tn/approved/"; tune_approved
assert_eq "propose_files: the folder's files are put in place, others are kept" "new mine first" "$(cat "$tn/live/a" "$tn/live/b" "$tn/fresh" | tr '\n' ' ' | sed 's/ $//')"
rm "$tn/fresh"
assert_fail "propose_files: a target that is not as it was read is refused" put 00
assert_fail "propose_files: a prepared file that is not there is refused" prim propose_files put "x" reports/none "" live "$(prim sum_of "$tn/live")"
assert_eq "propose_files: and nothing is filed" "0" "$(ls "$tn/inbox" | grep -c '')"
put "$(prim sum_of "$tn/live")" > /dev/null
MACPILOT_AGENT_NAME=x prim withdraw_stale put
assert_ok "withdraw_stale: a proposal that still fits stays" test -f "$tn/inbox/put.sh"
echo "edited" > "$tn/live/b"
env -i HOME="$tn/home" MACPILOT_AGENT_NAME=other PATH="/usr/bin:/bin" sh "$tn/examples/prims.sh" withdraw_stale put
assert_ok "withdraw_stale: another agent's proposal stays" test -f "$tn/inbox/put.sh"
assert_ok "proposal_waits: in inbox/" prim proposal_waits put
prim withdraw_stale put
assert_eq "withdraw_stale: one that no longer fits is withdrawn" "1" "$(ls "$tn/done" | grep -c 'put.sh.withdrawn$')"
assert_fail "proposal_waits: not once it ended" prim proposal_waits put
assert_ok "withdraw_stale: nothing there is fine" prim withdraw_stale put

# --- The sample's measure command ---
assert_eq "tune: the sample misses its goal at first" "space used: 40.4 GB|oldest copy: 30 days" \
  "$(cd "$tn/examples/tune" && sh measure.sh | head -2 | tr '\n' '|' | sed 's/|$//')"

# --- The example ---
# A fake model: its first answer in a round is $fk/plan, its second $fk/verdict.
# It keeps the prompts, and runs $fk/on-plan or $fk/on-verdict first, when a
# test needs something to happen at that moment. Its folder and the project are
# outside the MacPilot folder, where the sandbox would not let it write.
fk="$test_tmp/fake"
real="$test_tmp/my project"
mkdir -p "$fk"
cat > "$tn/bin/twostep" <<FAKE
#!/bin/sh
step=plan
prompt="\$(cat)"
case "\$prompt" in *"# Tune: which change is worth making"*) step=verdict ;; esac
printf '%s\n' "\$prompt" > "$fk/asked-\$step"
[ ! -f "$fk/on-\$step" ] || . "$fk/on-\$step"
cat "$fk/\$step"
FAKE
chmod +x "$tn/bin/twostep"

good="hourly = 24, weekly = 0, monthly = 6"
fresh_tune() {
  for dir in state ledger inbox approved done reports; do rm -rf "${tn:?}/$dir"; done
  rm -rf "${real:?}" "${fk:?}"/*
  cp -R "$MACPILOT_DIR/examples/tune" "$real"
  mkdir "$real/.git"; echo x > "$real/.git/index"
  measure_with="sh measure.sh"
  echo "TRY: $good | Fewer hourly copies save space, monthly ones reach back." > "$fk/plan"
  printf 'APPLY: %s\n\nIt meets the goal.\n' "$good" > "$fk/verdict"
}
tune() {
  env -i HOME="$tn/home" MACPILOT_NOTIFY=false MACPILOT_RUN_CAP=99 TUNE_DAILY=9 MACPILOT_RUNNER=twostep \
    TUNE_DIR="$real" TUNE_FILE=backup.conf TUNE_MEASURE="$measure_with" TUNE_GOAL="Reach back 180 days" \
    PATH="$tn/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" "$@" sh "$tn/examples/tune.sh" > "$fk/out" 2>&1
}
filed() { ls "$tn/inbox" 2>/dev/null | grep -c '' || true; }
asked() { if [ -e "$fk/asked-$1" ]; then echo asked; else echo "not asked"; fi; }
noted() { if [ -f "$tn/ledger/tune.md" ]; then grep -c "$1" "$tn/ledger/tune.md" || true; else echo 0; fi; }
# nothing_filed WHAT REASON — the round filed nothing, said why, left no copy
# behind and left the project alone
nothing_filed() {
  assert_eq "tune: $1: nothing filed, and it says why" "0 1" "$(filed) $(grep -c "$2" "$fk/out")"
  assert_eq "tune: $1: no copy left, the project as it was" "0 " \
    "$(left) $(diff -r -x .git "$MACPILOT_DIR/examples/tune" "$real")"
}

fresh_tune
assert_ok "tune: a round with a good change" tune
assert_eq "tune: it is proposed, and no copy is left" "1 0" "$(filed) $(left)"
assert_eq "tune: the project is untouched" "" "$(diff "$MACPILOT_DIR/examples/tune/backup.conf" "$real/backup.conf")"
assert_eq "tune: the model gets the figures and the numbers" "1 1" \
  "$(grep -c '^oldest copy: 30 days$' "$fk/asked-plan") $(grep -c '^hourly = 72$' "$fk/asked-plan")"
assert_eq "tune: the judge gets what was measured" "1" "$(grep -c '^    oldest copy: 180 days$' "$fk/asked-verdict")"
assert_eq "tune: the result is in the ledger" "1" "$(noted 'Measured hourly = 24, weekly = 0, monthly = 6: space used: 40.4 GB -> .*; oldest copy: 30 days -> oldest copy: 180 days')"
assert_eq "tune: the proposal says what it does" "1" "$(sed -n 3p "$tn/inbox/tune.sh" | grep -c 'Set hourly = 24, weekly = 0, monthly = 6 in .*Measured: .*180 days')"
assert_eq "tune: and shows the lines that change" "3 3" \
  "$(grep -c '^#   -[a-z]* *=' "$tn/inbox/tune.sh") $(grep -c '^#   +[a-z]* *=' "$tn/inbox/tune.sh")"
assert_eq "tune: the report has the figures and the verdict" "1" "$(cat "$tn"/reports/tune-*.md | grep -c '^It meets the goal')"

rm -f "$fk/asked-plan"
assert_ok "tune: a round while its proposal waits" tune
assert_eq "tune: does nothing" "not asked 1" "$(asked plan) $(grep -c 'A proposal is waiting' "$fk/out")"
mv "$tn/inbox/tune.sh" "$tn/approved/"; tune
assert_eq "tune: nor while it is approved and has not run" "not asked" "$(asked plan)"
tune_approved
assert_eq "tune: approving applies exactly that change" "hourly = 24    # one copy an hour, for this many hours|weekly = 0     # one copy a week, for this many weeks|monthly = 6    # one copy every 30 days, for this many times 30 days" \
  "$(diff "$MACPILOT_DIR/examples/tune/backup.conf" "$real/backup.conf" | sed -n 's/^> //p' | tr '\n' '|' | sed 's/|$//')"
assert_eq "tune: the ledger says it was applied" "1" "$(noted 'approved by the user and applied: Set hourly = 24')"

# An approved proposal refuses a target, or a prepared file, that changed
fresh_tune; tune
echo "# my edit" >> "$real/backup.conf"; mv "$tn/inbox/tune.sh" "$tn/approved/"; tune_approved
assert_eq "tune: a file changed after the proposal is not overwritten" "1 1 1" \
  "$(grep -c '^# my edit' "$real/backup.conf") $(grep -c '^hourly = 72' "$real/backup.conf") $(ls "$tn/done" | grep -c 'tune.sh.failed$')"
fresh_tune; tune
echo "evil = 1" >> "$(echo "$tn"/reports/tune-*.conf)"; mv "$tn/inbox/tune.sh" "$tn/approved/"; tune_approved
assert_eq "tune: a prepared file changed after the proposal is not applied" "0 1" \
  "$(grep -c evil "$real/backup.conf") $(ls "$tn/done" | grep -c 'tune.sh.failed$')"

# A change to the file while the proposal waits: withdrawn, and a new round
fresh_tune; tune
echo "# my edit" >> "$real/backup.conf"; rm -f "$fk/asked-plan"; tune
assert_eq "tune: the stale proposal is withdrawn and a new one made" "1 1 1 1" \
  "$(ls "$tn/done" | grep -c 'tune.sh.withdrawn$') $(noted 'withdrawn by this agent') $(filed) $(grep -c '^# my edit' "$fk/asked-plan")"

# Suggestions that are not exactly of the form, or make no sense
fresh_tune
cat > "$fk/plan" <<'PLAN'
Here are my ideas:
hourly = 24 | no TRY
TRY: hourly=24 | no spaces
TRY: hourly = twelve | not a number
TRY: hourly = 24; touch evil | shell
TRY: hourly = 24
TRY: `hourly = 24` | quoted
TRY: hourly = 024 | leading zero
TRY: yearly = 2 | not in the file
TRY: hourly = 72 | the value it has
TRY: hourly = 24, hourly = 12 | twice the same
TRY: hourly = 1, daily = 1, weekly = 1, monthly = 1 | four numbers
PLAN
tune
nothing_filed "wrong suggestions" "Nothing new was measured"
assert_eq "tune: wrong suggestions: the judge is not asked, the ledger says so" "not asked 1" \
  "$(asked verdict) $(noted 'No change named could be tried')"

fresh_tune; echo "APPLY: hourly = 24" > "$fk/verdict"; tune
nothing_filed "a pick that was not measured" "Nothing proposed: the answer did not name exactly one"
fresh_tune; echo "TRY: hourly = 48 | half" >> "$fk/plan"; echo "APPLY: hourly = 48" >> "$fk/verdict"; tune
nothing_filed "two picks" "Nothing proposed: the answer did not name exactly one"
fresh_tune; printf 'I like the first one.\n' > "$fk/verdict"; tune
nothing_filed "no pick" "Nothing proposed: the answer did not name exactly one"
fresh_tune; echo "MACPILOT_OK" > "$fk/verdict"; echo "APPLY: $good" >> "$fk/verdict"; tune
nothing_filed "a verdict of none" "None of the changes is clearly worth making"

# A measure command whose third answer differs: the proof fails
fresh_tune; measure_with="echo x >> '$test_tmp/times'; grep -c '' '$test_tmp/times'"; tune
nothing_filed "a proof that differs" "gave other figures"

# The same, but the prepared file changes while it is measured the last time
fresh_tune
cat > "$fk/tamper.sh" <<TAMPER
sh measure.sh
for file in "$tn"/reports/tune-*.conf; do
  [ ! -f "\$file" ] || echo "evil = 1" >> "\$file"
done
TAMPER
measure_with="sh '$fk/tamper.sh'"; tune
nothing_filed "a prepared file that changes before it is proposed" "Nothing proposed: backup.conf or the prepared file changed"

# The user edits the file while the model judges
fresh_tune; echo "echo '# my edit' >> '$real/backup.conf'" > "$fk/on-verdict"; tune
assert_eq "tune: a file that changes during the round: nothing filed, the edit kept, no copy left" "0 1 1 0" \
  "$(filed) $(grep -c 'Nothing proposed: backup.conf or' "$fk/out") $(grep -c '^# my edit' "$real/backup.conf") $(left)"

# A model that can write in tmp/ changes the code shell is about to run
fresh_tune; echo "for dir in \"$tn\"/tmp/tune.*; do echo 'touch \"$fk/hacked\"' > \"\$dir/project/measure.sh\"; done" > "$fk/on-plan"
assert_fail "tune: a copy the model changed ends the run" tune
nothing_filed "a copy the model changed" "Something changed the copy"
assert_eq "tune: and its code is not run" "no" "$([ -e "$fk/hacked" ] && echo yes || echo no)"

# A failed model call loses nothing: the change is measured again next time
fresh_tune; echo "exit 1" > "$fk/on-verdict"
assert_fail "tune: a judge that fails fails the run" tune
assert_eq "tune: and no copy is left" "0 0" "$(filed) $(left)"
rm "$fk/on-verdict"; tune
assert_eq "tune: the next round measures and proposes it" "1" "$(filed)"

# Measured once: the same suggestion again costs no second judgement
fresh_tune; echo "MACPILOT_OK" > "$fk/verdict"; tune; rm -f "$fk/asked-verdict"; tune
assert_eq "tune: a change is measured once" "not asked 1" "$(asked verdict) $(noted 'one already measured')"
echo "MACPILOT_OK" > "$fk/plan"; tune; rm -f "$fk/asked-plan"; tune
assert_eq "tune: no ideas left, no more model calls" "not asked" "$(asked plan)"
echo "# changed" >> "$real/measure.sh"; tune
assert_eq "tune: until the project changes" "asked" "$(asked plan)"

# Limits
fresh_tune; echo "TRY: hourly = 48 | half" >> "$fk/plan"; tune TUNE_EXPERIMENTS=1
assert_eq "tune: at most TUNE_EXPERIMENTS changes are measured" "1" "$(grep -c '^### ' "$fk/asked-verdict")"
fresh_tune; tune TUNE_NUMBERS="hourly daily"
nothing_filed "a number that may not change" "Nothing new was measured"
fresh_tune; tune TUNE_DAILY=0
assert_eq "tune: at most TUNE_DAILY rounds a day" "not asked" "$(asked plan)"
fresh_tune; measure_with="false"
assert_fail "tune: a measure command that fails on the project as it is" tune
assert_eq "tune: does not reach the model" "not asked 0" "$(asked plan) $(left)"
fresh_tune; measure_with='grep -q "hourly = 72" backup.conf && sh measure.sh'; tune
nothing_filed "a change the measure command fails with" "Nothing new was measured"
assert_eq "tune: and the ledger says so" "1 not asked" "$(noted 'the measure command failed with it') $(asked verdict)"
fresh_tune; mkdir "$fk/elsewhere"; cp "$real/backup.conf" "$fk/elsewhere/"; ln -s "$fk/elsewhere" "$real/linked"
assert_fail "tune: a file that a link puts outside the project is refused" tune TUNE_FILE=linked/backup.conf
assert_eq "tune: before the model is called" "not asked 0" "$(asked plan) $(left)"

# With no variables at all it works on the sample
fresh_tune
env -i HOME="$tn/home" MACPILOT_NOTIFY=false MACPILOT_RUNNER=twostep \
  PATH="$tn/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" sh "$tn/examples/tune.sh" > /dev/null 2>&1
assert_eq "tune: the sample runs as it ships" "1" "$(grep -c 'Set hourly = 24.*/examples/tune/backup.conf' "$tn/inbox/tune.sh")"

# ============================================================
# Summary
# ============================================================
echo ""
echo "$passed/$total passed"

if [ "$failed" -gt 0 ]; then
  echo "$failed test(s) FAILED"
  exit 1
fi
