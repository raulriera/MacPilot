#!/bin/sh
# schedule.sh — turns config/schedule into launchd plists.
#
# config/schedule is the one place schedules are written. It is yours and git
# ignores it; config/schedule.example is the template. Each line is:
#
#   label | script | when | KEY=value | KEY=value ...
#
#   label   names the job: the plist is com.macpilot.<label>, the logs are
#           logs/<label>.*, and the script sees MACPILOT_AGENT_NAME=<label>.
#           One script can appear on several lines under different labels.
#   script  path of the script to run, relative to the MacPilot directory:
#           agents/<name>.sh for your own, examples/<name>.sh for a shipped one.
#   when    daily HH:MM[,HH:MM]             every day at those times
#           weekly DAY[,DAY] HH:MM[,HH:MM]  DAY is sun mon tue wed thu fri sat
#           watch PATH                      when something is added to, removed
#                                           from or renamed in the folder PATH
#                                           (see Watching a folder)
#           hourly :MM[,:MM] [H-H]          those minutes of every hour, or
#                                           only of the hours H through H
#           every Nm [H-H]                  every N minutes from :00, for
#                                           polling. N must divide 60 evenly.
#   KEY=value  optional environment variables, one per field. A leading ~/
#           becomes the home directory. A value cannot contain "|".
#
# Blank lines and lines starting with # are ignored.
#
# Every "when" becomes StartCalendarInterval entries (never StartInterval,
# which loses runs across sleep), so "hourly :00,:30 8-18" is 22 entries.
# "every 30m 8-18" is another way to write that same line.
#
# Watching a folder: "watch PATH" has no times. It becomes a WatchPaths entry,
# so launchd starts the job when the folder changes. PATH is absolute or
# starts with ~/, is not quoted, and may contain spaces. ThrottleInterval keeps
# the starts at least 30 seconds apart, however often the folder changes. The
# job's own changes to the folder start it once more, so it must end quietly
# when it finds nothing to do, and must not change the folder on every run.
# launchd(5) warns that changes can be missed and that a file may be seen half
# written: look at everything in the folder on each run, not only at what is new.
#
# Usage:
#   lib/schedule.sh labels          # print every label, one per line
#   lib/schedule.sh plist <label>   # print the launchd plist for one label
#   lib/schedule.sh check <label>   # succeed when plist would, printing nothing
#   lib/schedule.sh jobs            # print label|script|when for every job
#   lib/schedule.sh run <label>     # run the job's script now, in place of this
#                                   # process, with the label and variables its
#                                   # line gives it (launchd is not involved)
#
# check is what agents use to ask "is this a job?" (is_scheduled in
# lib/macpilot.sh), often several times a run, so reading the file starts as
# few other programs as it can: the file is filtered once, and trimming and
# number handling are done by the shell itself.
#
# Any mistake in the file (unknown label, bad time, missing script, duplicate
# label) is an error on stderr and a nonzero exit, with nothing on stdout.

set -e

MACPILOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEDULE="$MACPILOT_DIR/config/schedule"

die() {
  echo "schedule: $*" >&2
  exit 1
}

trim() {
  _t="${1#"${1%%[![:space:]]*}"}"
  printf '%s' "${_t%"${_t##*[![:space:]]}"}"
}

xml() {
  printf '%s' "$1" | sed 's/&/\&amp;/g;s/</\&lt;/g;s/>/\&gt;/g'
}

# A leading ~/ becomes the home directory.
expand_home() {
  case "$1" in
    "~/"*) printf '%s' "$HOME/${1#"~/"}" ;;
    "~")   printf '%s' "$HOME" ;;
    *)     printf '%s' "$1" ;;
  esac
}

print_labels() {
  seen=" "
  [ -n "$ENTRIES" ] || return 0
  while IFS='|' read -r label _; do
    label="$(trim "$label")"
    case "$label" in
      ""|*[!A-Za-z0-9._-]*) die "bad label: '$label' (use letters, digits, . _ -)" ;;
    esac
    case "$seen" in *" $label "*) die "duplicate label: $label" ;; esac
    seen="$seen$label "
    echo "$label"
  done <<EOF
$ENTRIES
EOF
}

# number <text> <min> <max> <what> — prints the number without leading zeros
number() {
  case "$1" in ""|*[!0-9]*) die "bad $4: '$1'" ;; esac
  n="${1#"${1%%[!0]*}"}"
  n="${n:-0}"
  if [ "$n" -lt "$2" ] || [ "$n" -gt "$3" ]; then
    die "$4 out of range: $1"
  fi
  echo "$n"
}

weekday_number() {
  case "$1" in
    sun) echo 0 ;; mon) echo 1 ;; tue) echo 2 ;; wed) echo 3 ;;
    thu) echo 4 ;; fri) echo 5 ;; sat) echo 6 ;;
    *) die "bad day: '$1' (use sun mon tue wed thu fri sat)" ;;
  esac
}

# calendar_entry <weekday> <hour> <minute> — an empty argument leaves that
# key out, which launchd reads as "every". Appends to $calendar.
calendar_entry() {
  calendar="$calendar    <dict>
${1:+      <key>Weekday</key><integer>$1</integer>
}${2:+      <key>Hour</key><integer>$2</integer>
}      <key>Minute</key><integer>$3</integer>
    </dict>
"
  calendar_count=$((calendar_count + 1))
}

# calendar_at <weekday> <HH:MM,HH:MM> — one entry per time
calendar_at() {
  for time in $(printf '%s' "$2" | tr ',' ' '); do
    case "$time" in *:*) ;; *) die "bad time: '$time' (use HH:MM)" ;; esac
    hour="$(number "${time%%:*}" 0 23 hour)"
    minute="$(number "${time#*:}" 0 59 minute)"
    calendar_entry "$1" "$hour" "$minute"
  done
}

# Fills $watch_path, or $calendar and $calendar_count, from a "when" field.
parse_when() {
  calendar=""
  calendar_count=0
  watch_path=""

  # A path may contain spaces, so it is read before the field is split
  case "$1" in
    watch|watch[[:space:]]*)
      watch_path="$(expand_home "$(trim "${1#watch}")")"
      case "$watch_path" in /*) return 0 ;; esac
      die "bad schedule: use 'watch PATH' with a path that starts with / or ~/"
      ;;
  esac

  # shellcheck disable=SC2086
  set -- $1

  # "every Nm" is "hourly" with the minutes written out
  if [ "${1:-}" = every ]; then
    case "${2:-}" in *m) ;; *) die "bad schedule: use 'every Nm [H-H]'" ;; esac
    step="$(number "${2%m}" 1 30 "minutes")"
    [ $((60 % step)) -eq 0 ] || die "bad interval: '$2' (N must divide 60 evenly)"
    minutes=":0"
    minute="$step"
    while [ "$minute" -lt 60 ]; do
      minutes="$minutes,:$minute"
      minute=$((minute + step))
    done
    shift 2
    set -- hourly "$minutes" "$@"
  fi

  case "${1:-}" in
    daily)
      [ $# -eq 2 ] || die "bad schedule: use 'daily HH:MM'"
      calendar_at "" "$2"
      ;;
    weekly)
      [ $# -eq 3 ] || die "bad schedule: use 'weekly DAY HH:MM'"
      for day in $(printf '%s' "$2" | tr ',' ' '); do
        weekday="$(weekday_number "$day")"
        calendar_at "$weekday" "$3"
      done
      ;;
    hourly)
      [ $# -eq 2 ] || [ $# -eq 3 ] || die "bad schedule: use 'hourly :MM [H-H]'"
      first_hour=""
      last_hour=""
      if [ $# -eq 3 ]; then
        case "$3" in *-*) ;; *) die "bad hour range: '$3' (use H-H)" ;; esac
        first_hour="$(number "${3%%-*}" 0 23 hour)"
        last_hour="$(number "${3#*-}" 0 23 hour)"
        [ "$first_hour" -le "$last_hour" ] || die "bad hour range: '$3'"
      fi
      for minute in $(printf '%s' "$2" | tr ',' ' '); do
        case "$minute" in :*) ;; *) die "bad minute: '$minute' (use :MM)" ;; esac
        minute="$(number "${minute#:}" 0 59 minute)"
        if [ -z "$first_hour" ]; then
          calendar_entry "" "" "$minute"
        else
          hour="$first_hour"
          while [ "$hour" -le "$last_hour" ]; do
            calendar_entry "" "$hour" "$minute"
            hour=$((hour + 1))
          done
        fi
      done
      ;;
    *)
      die "bad schedule: '$*' (use daily, weekly, hourly, every or watch)"
      ;;
  esac
  [ "$calendar_count" -gt 0 ] || die "schedule has no times"
}

# Fills $environment with plist key/string pairs from "K=v | K=v" fields.
parse_environment() {
  environment=""
  rest="$1"
  while [ -n "$rest" ]; do
    pair="${rest%%|*}"
    case "$rest" in
      *"|"*) rest="${rest#*|}" ;;
      *)     rest="" ;;
    esac
    pair="$(trim "$pair")"
    [ -n "$pair" ] || continue
    case "$pair" in *=*) ;; *) die "bad variable: '$pair' (use KEY=value)" ;; esac
    key="${pair%%=*}"
    value="$(expand_home "${pair#*=}")"
    case "$key" in
      ""|[0-9]*|*[!A-Za-z0-9_]*) die "bad variable name: '$key'" ;;
    esac
    [ -z "${export_job:-}" ] || export "$key=$value"
    environment="$environment    <key>$key</key>
    <string>$(xml "$value")</string>
"
  done
}

# Finds the job and checks its whole line. Fills $script, $environment and
# what parse_when fills.
load_job() {
  wanted="$1"
  print_labels >/dev/null

  found=false
  while IFS='|' read -r label script when variables; do
    [ "$(trim "$label")" = "$wanted" ] || continue
    found=true
    script="$(trim "$script")"
    when="$(trim "$when")"
    break
  done <<EOF
$ENTRIES
EOF
  "$found" || die "no such label: $wanted"

  [ -n "$script" ] || die "$wanted: no script"
  [ -f "$MACPILOT_DIR/$script" ] || die "$wanted: script not found: $script"
  parse_when "$when"
  parse_environment "$variables"
}

print_plist() {
  load_job "$1"

  if [ "$calendar_count" -gt 1 ]; then
    calendar="  <array>
$calendar  </array>
"
  fi
  if [ -n "$watch_path" ]; then
    trigger="  <key>WatchPaths</key>
  <array>
    <string>$(xml "$watch_path")</string>
  </array>
  <key>ThrottleInterval</key>
  <integer>30</integer>
"
  else
    trigger="  <key>StartCalendarInterval</key>
$calendar"
  fi

  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.macpilot.$wanted</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>MACPILOT_AGENT_NAME</key>
    <string>$wanted</string>
$environment  </dict>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml "$MACPILOT_DIR/$script")</string>
  </array>
$trigger  <key>StandardOutPath</key>
  <string>$(xml "$MACPILOT_DIR/logs/$wanted.out")</string>
  <key>StandardErrorPath</key>
  <string>$(xml "$MACPILOT_DIR/logs/$wanted.err")</string>
</dict>
</plist>
EOF
}

[ -f "$SCHEDULE" ] || die "$SCHEDULE not found. Start from the example: cp config/schedule.example config/schedule"

# The lines that describe jobs: no comments, no blank lines. Read once.
ENTRIES="$(grep -Ev '^[[:space:]]*(#|$)' "$SCHEDULE" || true)"

case "${1:-}" in
  labels) print_labels ;;
  plist)
    [ -n "${2:-}" ] || die "usage: schedule.sh plist <label>"
    print_plist "$2"
    ;;
  check)
    [ -n "${2:-}" ] || die "usage: schedule.sh check <label>"
    load_job "$2"
    ;;
  jobs)
    print_labels >/dev/null
    [ -n "$ENTRIES" ] || exit 0
    while IFS='|' read -r label script when _; do
      echo "$(trim "$label")|$(trim "$script")|$(trim "$when")"
    done <<LINES
$ENTRIES
LINES
    ;;
  run)
    [ -n "${2:-}" ] || die "usage: schedule.sh run <label>"
    export_job=1
    load_job "$2"
    [ -x "$MACPILOT_DIR/$script" ] || die "$2: $script cannot be run: chmod +x $script"
    export MACPILOT_AGENT_NAME="$2"
    exec "$MACPILOT_DIR/$script"
    ;;
  *) die "usage: schedule.sh labels | jobs | plist <label> | check <label> | run <label>" ;;
esac
