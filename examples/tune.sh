#!/bin/sh
# Optional: TUNE_DIR — the folder with your project (default: the sample,
#           examples/tune/). Every measurement copies the whole folder, except
#           .git, so keep it small
# Optional: TUNE_FILE — the settings file in it whose numbers may change. A
#           number is a line "name = 12", a comment after it is fine. The whole
#           file is put in the prompt, so it must hold no secret
#           (default: backup.conf, with the sample only)
# Optional: TUNE_MEASURE — a shell command that prints a few short lines of
#           figures, run in a copy of the folder. The same settings must always
#           give the same figures (default: sh measure.sh, with the sample only)
# Optional: TUNE_GOAL — what good figures are, in your words, with numbers
#           (default: the sample's goal, with the sample only)
# Optional: TUNE_NUMBERS — names of the numbers that may change, separated by
#           spaces (default: every one in the file)
# Optional: TUNE_EXPERIMENTS — most changes measured in a run (default: 4)
# Optional: TUNE_DAILY — most runs a day that reach the model (default: 4)
# Optional: TUNE_TIMEOUT — seconds one measurement may take (default: 60)
#
# With TUNE_DIR set, TUNE_FILE, TUNE_MEASURE and TUNE_GOAL are required.
#
# Looks for better numbers in a settings file by trying them. A model is good
# at ideas and bad at arithmetic, so it only suggests and compares, and shell
# does everything that has to be right. It needs no tools, so any runner will
# do, a local model included. One run is one round:
#   1. Shell measures the project as it is.
#   2. The model names a few changes worth trying.
#   3. Shell makes each change in a copy of the project and measures the copy.
#   4. The model reads the results and may pick one.
#   5. Shell writes the file with that change, measures it again and, only if
#      the figures are the same, proposes putting it in place.
# The project itself is never written to: you approve or reject the proposal
# (macpilot inbox). While one waits no round is played, since approving it
# would make the new measurements out of date. If the file changes meanwhile,
# the agent withdraws the proposal and starts again from the new version.
#
# What was measured goes in the ledger and the report, and a change is measured
# once for each version of the project. When the model has no more ideas, the
# agent waits for the project to change.
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "${TUNE_DIR:-}" ]; then
  TUNE_DIR="$(dirname "$0")/tune"
  TUNE_FILE="backup.conf"
  TUNE_MEASURE="sh measure.sh"
  TUNE_GOAL="The oldest copy is at least 180 days old. No gap is over 24 hours in the last 30 days. The space used is under 55 GB, and less is better."
fi
if [ -z "${TUNE_FILE:-}" ] || [ -z "${TUNE_MEASURE:-}" ] || [ -z "${TUNE_GOAL:-}" ] || [ ! -f "$TUNE_DIR/$TUNE_FILE" ]; then
  echo "TUNE_DIR needs TUNE_FILE (a file in it), TUNE_MEASURE and TUNE_GOAL" >&2
  notify "MacPilot: $AGENT_NAME" "TUNE_DIR needs TUNE_FILE (a file in it), TUNE_MEASURE and TUNE_GOAL. Check config/schedule." "high"
  exit 1
fi

project="$(cd "$TUNE_DIR" && pwd)"
most="${TUNE_EXPERIMENTS:-4}"

# A change as the model must write it: one to three numbers, "a = 1, b = 2.5".
# These characters are safe in a ledger line, a file name and a proposal.
one='[A-Za-z_][A-Za-z0-9_.-]* = -?(0|[1-9][0-9]{0,8})(\.[0-9]{1,6})?'
change_form="$one(, $one){0,2}"

# What both programs below make of a settings file's line: sets name, before
# (the text up to the number), number and after. It fails for any other line.
read_line='
  function number_line(line) {
    if (!match(line, /^[ \t]*[A-Za-z_][A-Za-z0-9_.-]*[ \t]*=[ \t]*/)) return 0
    before = substr(line, 1, RLENGTH); after = substr(line, RLENGTH + 1)
    if (!match(after, /^-?[0-9]+(\.[0-9]+)?/)) return 0
    number = substr(after, 1, RLENGTH); after = substr(after, RLENGTH + 1)
    name = before; gsub(/[ \t=]/, "", name)
    return after ~ /^([ \t;#,\r]|$)/
  }'

# numbers FILE — the numbers that may change, as name = value. A name on two
# lines is left out, because it is not clear which of them counts.
numbers() {
  LC_ALL=C awk -v only="${TUNE_NUMBERS:-}" "$read_line"'
    BEGIN { limited = split(only, part, " "); for (i in part) allowed[part[i]] = 1 }
    number_line($0) && (!limited || name in allowed) { if (!count[name]++) order[++n] = name; value[name] = number }
    END { for (i = 1; i <= n; i++) if (count[order[i]] == 1) print order[i] " = " value[order[i]] }' "$1"
}

# with_change CHANGE FILE — the file with those numbers in place and nothing
# else touched. It fails if the change names a number that may not change, one
# twice, or one that already has that value.
with_change() {
  numbers "$2" | LC_ALL=C awk -v change="$1" "$read_line"'
    BEGIN {
      n = split(change, part, ", ")
      for (i = 1; i <= n; i++) { split(part[i], pair, " = "); if (pair[1] in to) exit 1; to[pair[1]] = pair[2] }
    }
    FNR == NR { split($0, pair, " = "); if (pair[1] in to && pair[2] + 0 != to[pair[1]] + 0) good++; next }
    good != n { exit 1 }
    number_line($0) && name in to { print before to[name] after; next }
    { print }
    END { if (good != n) exit 1 }' - "$2"
}

# measure FILE — the figures of the project with FILE as its settings, or
# nothing if the command fails. Each time in a new copy, so whatever one
# measurement leaves behind cannot touch the next.
measure() {
  rm -rf "${scratch:?}/try"
  cp -R "$scratch/project" "$scratch/try"
  rm -f "${scratch:?}/try/${TUNE_FILE:?}"
  cp "$1" "$scratch/try/$TUNE_FILE"
  _figures="$(cd "$scratch/try" && run_clean "${TUNE_TIMEOUT:-60}" sh -c "$TUNE_MEASURE" < /dev/null)" || return 0
  printf '%s\n' "$_figures" | first_bytes 2000
}

# effect FIGURES — the lines in which they differ from the baseline
effect() {
  printf '%s\n' "$baseline" "//" "$1" | LC_ALL=C awk '
    $0 == "//" { second = 1; next }
    !second { was[++n] = $0; next }
    $0 != was[++i] { out = out (out == "" ? "" : "; ") was[i] " -> " $0 }
    END { print (out == "" ? "no figure changed" : out) }' | first_bytes 300
}

# result_of CHANGE [CHANGE FIGURES]... — the figures measured for that change
# in this round; it fails if there are none
result_of() {
  _wanted="$1"
  shift
  while [ $# -gt 0 ]; do
    if [ "$1" = "$_wanted" ]; then printf '%s\n' "$2"; return 0; fi
    shift 2
  done
  return 1
}

# One proposal at a time, always under the agent's own name
withdraw_stale "$AGENT_NAME"
if proposal_waits "$AGENT_NAME"; then
  echo "A proposal is waiting, so nothing is tried: macpilot show $AGENT_NAME"
  exit 0
fi

if [ "$(daily_count "rounds-$AGENT_NAME")" -ge "${TUNE_DAILY:-4}" ]; then
  echo "Done for today: ${TUNE_DAILY:-4} rounds. More tomorrow."
  exit 0
fi

# The project as it is now, which every measurement starts from
scratch_dir
case "$scratch/" in "$project"/*)
  echo "TUNE_DIR holds MacPilot itself, and a copy of it would hold the copy. Name a smaller folder." >&2
  exit 1 ;;
esac
mkdir "$scratch/project"
cp -R "$project/." "$scratch/project/"
rm -rf "${scratch:?}/project/.git"
settings="$scratch/project/$TUNE_FILE"
# A link in the project could lead out of the copy, to the real file
case "$(cd "$(dirname "$settings")" && pwd -P)/" in
  "$(cd "$scratch/project" && pwd -P)"/*) ;;
  *) echo "TUNE_FILE is not inside TUNE_DIR: $TUNE_FILE" >&2; exit 1 ;;
esac
version="$(sum_of "$scratch/project")"
settings_sum="$(sum_of "$settings")"

# untouched — ends the run if the copy is not what was put there. A sandboxed
# model can write in tmp/, and the next step runs what is in the copy.
untouched() {
  [ "$(sum_of "$scratch/project")" != "$version" ] || return 0
  echo "Something changed the copy of the project during the run. Stopping." >&2
  notify "MacPilot: $AGENT_NAME" "Something changed the copy of the project during a run, so it was stopped." "high"
  exit 1
}

# What was measured, and what the model has run out of ideas for, holds for
# this version of the project, this command and this goal
question="$version
$TUNE_MEASURE
$TUNE_GOAL
${TUNE_NUMBERS:-}"
if printf '%s' "$question" | seen_before; then
  echo "No ideas left until the project changes."
  exit 0
fi

baseline="$(measure "$settings")"
choices="$(numbers "$settings")"
if [ -z "$baseline" ] || [ -z "$choices" ]; then
  echo "TUNE_MEASURE printed no figures, or TUNE_FILE has no numbers that may change." >&2
  notify_daily "$AGENT_NAME-measure" "MacPilot: $AGENT_NAME" "TUNE_MEASURE printed no figures, or TUNE_FILE has no numbers that may change. See logs/$AGENT_NAME.err." "high"
  exit 1
fi

# --- The model suggests ---
daily_add "rounds-$AGENT_NAME"
plan="$(run_agent "Goal: $TUNE_GOAL
Most changes to name: $most

Figures now:
$baseline

Numbers you may change:
$(printf '%s\n' "$choices" | first_bytes 4000)

The settings file, for what each number means:
$(first_bytes 8000 < "$settings")" \
  --skill tune \
  --max-turns 1 \
  --sandbox default \
  --quiet)" || exit 1
untouched

case "$plan" in MACPILOT_OK*|"")
  printf '%s' "$question" | mark_seen
  echo "The model has no ideas left. Waiting for the project to change."
  exit 0 ;;
esac

# --- Shell measures ---
# "$@" keeps each change measured in this round and its figures. A change is
# marked as measured only once it has been judged, so that a failed model call
# does not lose it.
record_of() { printf 'tried-%s' "$(printf '%s' "$1" | cksum | tr -d ' ')"; }
set --
tried=0
repeated=0
results=""
new="$scratch/settings"
while IFS= read -r line; do
  [ -n "$line" ] && [ "$tried" -lt "$most" ] || continue
  change="${line#TRY: }"
  change="${change%% | *}"
  if result_of "$change" "$@" > /dev/null || printf '%s' "$question" | seen_before "$(record_of "$change")"; then
    repeated=$((repeated + 1))
    continue
  fi
  with_change "$change" "$settings" > "$new" || continue
  tried=$((tried + 1))
  echo "Trying $tried: $change"
  figures="$(measure "$new")"
  if [ -z "$figures" ]; then
    ledger_add "Tried $change: the measure command failed with it."
    printf '%s' "$question" | mark_seen "$(record_of "$change")"
    continue
  fi
  set -- "$@" "$change" "$figures"
  results="$results### $change

Why: $(printf '%s' "${line#* | }" | first_bytes 300)

$(printf '%s\n' "$figures" | sed 's/^/    /')

"
done <<PLAN
$(printf '%s\n' "$plan" | answer_lines 50 "TRY: $change_form \| .+")
PLAN

if [ $# -eq 0 ]; then
  if [ "$repeated" -gt 0 ]; then
    ledger_add "Every usable change named was one already measured. Name new ones."
  elif [ "$tried" -eq 0 ]; then
    ledger_add "No change named could be tried: wrong form, a name that is not in the list, or the value it already has."
  fi
  echo "Nothing new was measured."
  exit 0
fi

# --- The model judges ---
verdict="$(run_agent "Goal: $TUNE_GOAL

Figures now:
$baseline

Changes measured:

$results" \
  --skill tune-judge \
  --max-turns 1 \
  --sandbox default \
  --quiet)" || exit 1
untouched

i=1
while [ "$i" -lt $# ]; do
  eval "change=\${$i} figures=\${$((i + 1))}"
  ledger_add "Measured $change: $(effect "$figures")"
  printf '%s' "$question" | mark_seen "$(record_of "$change")"
  i=$((i + 2))
done

# --- Shell proves the pick and proposes it ---
# The answer only selects. It must hold one APPLY line, and that line must be,
# character for character, a change measured above.
round="$AGENT_NAME-$(date +%Y%m%d-%H%M%S)"
pick="$(printf '%s\n' "$verdict" | answer_lines 2 'APPLY:.*')"
pick="${pick#APPLY: }"
prepared="reports/$round-$(basename "$TUNE_FILE")"

# propose_pick — sets outcome, and fails when nothing was proposed
propose_pick() {
  if ! figures="$(result_of "$pick" "$@")"; then
    outcome="the answer did not name exactly one of the changes measured"
    return 1
  fi
  with_change "$pick" "$settings" > "$MACPILOT_DIR/$prepared"
  prepared_sum="$(sum_of "$MACPILOT_DIR/$prepared")"
  if [ "$(measure "$MACPILOT_DIR/$prepared")" != "$figures" ]; then
    outcome="measured again, $pick gave other figures. TUNE_MEASURE must give the same ones every time"
    return 1
  fi
  if proposal_waits "$AGENT_NAME"; then
    outcome="another proposal is waiting"
    return 1
  fi
  if ! propose_files "$AGENT_NAME" "Set $pick in $project/$TUNE_FILE. Measured: $(effect "$figures")" \
    "$prepared" "$prepared_sum" "$project/$TUNE_FILE" "$settings_sum" > /dev/null; then
    outcome="$TUNE_FILE or the prepared file changed during the round"
    return 1
  fi
  outcome="$pick. $(effect "$figures")"
}

case "$verdict" in
  MACPILOT_OK*|"") decision="None of the changes is clearly worth making." ;;
  *)
    if propose_pick "$@"; then
      decision="Proposed: $outcome. To decide: macpilot show $AGENT_NAME"
    else
      decision="Nothing proposed: $outcome."
      ledger_add "$decision"
    fi
    notify "MacPilot: $AGENT_NAME" "$decision"
    ;;
esac

report_file="$MACPILOT_REPORTS/$round.md"
{
  echo "# $AGENT_NAME: $TUNE_FILE, $(date '+%Y-%m-%d %H:%M')"
  printf '\n%s\n\n## Figures now\n\n%s\n\n' "$decision" "$(printf '%s\n' "$baseline" | sed 's/^/    /')"
  printf '## Changes measured\n\n%s\n\n## What the model made of them\n\n%s\n' "$results" "$verdict"
} > "$report_file"
echo "$decision"
echo "Report: $report_file"
