#!/bin/sh
# Required: WEEK_AHEAD_ICS — where your calendars are, comma-separated. Each is
#           an https:// address of an .ics feed (the private "iCal" address
#           Google, iCloud and Outlook give every calendar) or a path to an
#           .ics file. A private address lets anyone holding it read the
#           calendar: keep it in config/.env, never on a schedule line.
# Optional: WEEK_AHEAD_DAYS — how many days to cover (default: 7)
#
# The family week ahead: each day's events, clashes, and what to prepare.
# Shell fetches the calendars and keeps only the events that can matter (those
# starting in the coming days, and repeating ones that have not ended). The
# model gets that short list and nothing else, and has no tools. Needs nothing
# beyond what macOS ships with.
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$WEEK_AHEAD_ICS" ]; then
  echo "WEEK_AHEAD_ICS not set" >&2
  notify "MacPilot: $AGENT_NAME" "WEEK_AHEAD_ICS not set. Check config/.env."
  exit 1
fi

days="${WEEK_AHEAD_DAYS:-7}"
from="$(date +%Y%m%d)"
to="$(date -v+"$days"d +%Y%m%d)"
report_file="$MACPILOT_REPORTS/week-ahead-$from.md"

# One line per event: start | end | repeats | title | place. An occurrence of
# a repeating event that was moved is its own entry, marked moved-from=<when>.
# .ics folds long lines (a continuation starts with a space); unfold first.
events_from_ics() {
  tr -d '\r' | awk '/^[ \t]/ { sub(/^[ \t]/, ""); line = line $0; next }
                    { if (NR > 1) print line; line = $0 }
                    END { print line }' |
  awk -v from="$from" -v to="$to" '
    function value(s) { sub(/^[^:]*:/, "", s); return s }
    /^BEGIN:VEVENT/ { inside = 1; start = end = rule = title = place = except = moved = ""; next }
    !inside { next }
    /^DTSTART/  { start = value($0) }
    /^DTEND/    { end = value($0) }
    /^RRULE/    { rule = value($0) }
    /^RECURRENCE-ID/ { moved = value($0) }
    /^EXDATE/   { except = except (except == "" ? "" : ",") value($0) }
    /^SUMMARY/  { title = value($0) }
    /^LOCATION/ { place = value($0) }
    /^END:VEVENT/ {
      inside = 0
      day = substr(start, 1, 8)
      keep = 0
      if (rule != "") {
        # A repeating event counts unless it started later or has ended
        keep = (day <= to)
        if (match(rule, /UNTIL=[0-9]+/) && substr(rule, RSTART + 6, 8) < from) keep = 0
      } else {
        # A one-off counts if any part of it falls in the window
        last = (end == "" ? day : substr(end, 1, 8))
        keep = (day <= to && last >= from)
      }
      if (keep) {
        gsub(/\|/, "/", title); gsub(/\|/, "/", place)
        print start " | " end " | " rule (except == "" ? "" : " except=" except) (moved == "" ? "" : "moved-from=" moved) " | " title " | " place
      }
    }'
}

events=""
old_ifs="$IFS"; IFS=','; set -f; set -- $WEEK_AHEAD_ICS; set +f; IFS="$old_ifs"
for source in "$@"; do
  source="$(printf '%s' "$source" | sed 's/^ *//; s/ *$//; s|^webcal://|https://|')"
  case "$source" in
    https://*) ics="$(curl -sfL --max-time 30 "$source" || true)" ;;
    "~/"*)     ics="$(cat "$HOME/${source#\~/}" 2>/dev/null || true)" ;;
    *)         ics="$(cat "$source" 2>/dev/null || true)" ;;
  esac
  if [ -z "$ics" ]; then
    # Never print the address: it is a secret
    echo "A calendar in WEEK_AHEAD_ICS could not be read" >&2
    notify "MacPilot: $AGENT_NAME" "A calendar could not be read. Check WEEK_AHEAD_ICS." "high"
    exit 1
  fi
  events="$events$(printf '%s\n' "$ics" | events_from_ics)
"
done
events="$(printf '%s' "$events" | sort | head -c 30000)"

if [ -z "$events" ]; then
  echo "No events in the next $days days. No brief."
  exit 0
fi

brief="$(run_agent "From: $from ($(date +%A))
To: $to
Time zone: $(date +%Z) (UTC$(date +%z))

Events:
$events" \
  --skill week-ahead \
  --max-turns 1 \
  --sandbox default)" || exit 1

case "$brief" in
  MACPILOT_OK*|"") echo "Nothing in the next $days days. No brief." ;;
  *)
    printf '%s\n' "$brief" > "$report_file"
    echo "Week ahead written: $report_file"
    ;;
esac
