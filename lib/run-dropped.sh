#!/bin/sh
# run-dropped.sh — starts agents from files saved in the drop folder.
#
# The drop folder is how the user starts an agent from their phone without a
# server: a Shortcut saves a small signed file in an iCloud Drive folder,
# iCloud syncs it, and launchd runs this script when the folder changes
# (config/schedule.example has the line). It is the only code that reads the
# folder. Assume someone else can read and write it: whoever has the user's
# iCloud login can.
#
# A file can do one thing: start a job that is named in DROP_ALLOW and listed
# in config/schedule, and leave it a short text. The text is data. It is never
# run, sourced, or used in a file name; it goes to the agent with send_request
# (see Requests in lib/macpilot.sh), where the sandboxed model cannot write.
# This script never writes to approved/ or inbox/, and a file can never
# approve a proposal: that takes the user, at the Mac. Never change that.
#
# The file. Its name is <signature>.txt, and its content is the message:
#
#   ask                          the label of the job to start
#   2026-12-12T12:09:00+01:00    when it was signed (ISO 8601, UTC offset)
#   What is the tallest bridge?  the text: the rest of the file, may be empty
#
# The signature is SHA-256 used twice, each time with the secret on a line in
# front, written as 64 lowercase hex characters:
#
#   inner     = sha256(secret + newline + message)
#   signature = sha256(secret + newline + inner)
#
# Shortcuts has no HMAC action, only plain hashes. One hash is not enough:
# from sha256(secret + message), anyone can compute the hash of the message
# with more text after it, without the secret. Hashing the result again with
# the secret closes that, and is the shape HMAC has. It is not HMAC itself: the
# two steps share one key instead of deriving two. They cannot be confused,
# because a message always has a second line and an inner hash never does. An
# attacker can test guesses of the secret against a signed file on their own
# computer, so the secret has to be random: it must be exactly 64 hex
# characters (openssl rand -hex 32), which no remembered passphrase is. The
# message is covered byte for byte, so there is nothing to normalise.
#
# A file is accepted when all of this holds, checked in this order on one copy
# read into memory. Nothing in it is interpreted before the signature matches.
#   - it has the right name, is a regular file and is not too large
#   - it is UTF-8 text without control characters
#   - the signature is right
#   - the label is in DROP_ALLOW and in config/schedule
#   - it was signed at most DROP_WINDOW seconds ago. Replays are refused by
#     the next rule; this one limits how long someone can hold a signed file
#     back and deliver it later. 15 minutes leaves room for a slow iCloud sync
#     and is the longest a held-back request stays good. Up to 2 minutes in
#     the future is allowed, for clocks that disagree.
#   - fewer than DROP_CAP were accepted today
#   - its signature was not used before (state/drop-used-<signature>). Log
#     rotation keeps the record for a day or more, longer than any DROP_WINDOW.
#   - its text could be filed for the agent
#
# Every file is removed once handled. A rejected one moves to
# done/<time>-<name>.rejected, unread, where log rotation keeps it as long as a
# log, so a wrong DROP_FOLDER destroys nothing at once;
# its reason and a cleaned-up name are logged, never its content, and at most
# one notification a day mentions rejections. Hidden files, which include
# iCloud's placeholders, are ignored. While STOP exists nothing is touched.
#
# The agent is started with start_agent. If that is refused or the agent is
# already running, the request waits for it (see Requests).
#
# Required: DROP_FOLDER — the folder to read, the same one as on the watch
#           line. Use a folder for this only. It cannot be a link or be reached
#           through one: whoever can write to iCloud Drive could replace the
#           folder with a link to another, and have its files moved away.
# Required: DROP_SECRET — 64 hex characters, in config/.env, never in
#           config/schedule. Without a good one nothing in the folder is read.
# Optional: DROP_ALLOW    — labels a file may start, separated by spaces (default: none)
# Optional: DROP_WINDOW   — seconds a signature stays good, at most 43200 (default: 900)
# Optional: DROP_CAP      — files accepted a day (default: 10)
# Optional: DROP_MAX_BYTES — largest file accepted (default: 4096)

. "$(dirname "$0")/macpilot.sh"

# Compare and cut text as bytes, whatever the language settings
LC_ALL=C
export LC_ALL

window="${DROP_WINDOW:-900}"
drop_cap="${DROP_CAP:-10}"
max_bytes="${DROP_MAX_BYTES:-4096}"
files_per_run=100
newline='
'

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$MACPILOT_LOGS/$AGENT_NAME.log"
}

# Ends the run before any file is touched
setup_error() {
  log "ERROR: $1"
  echo "ERROR: $1" >&2
  notify_daily drop-setup "MacPilot: $AGENT_NAME" "Drop folder is off: $1" "high"
  exit 1
}

# is_hex64 TEXT — a SHA-256 hash, or a secret of that size
is_hex64() {
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#1}" -eq 64 ]
}

# signed TEXT — one step of the signature. printf is built into the shell and
# the library does not export DROP_SECRET, so the secret never appears in a
# list of processes.
signed() {
  printf '%s\n%s' "$DROP_SECRET" "$1" | shasum -a 256 | cut -d ' ' -f 1
}

# seconds_since_1970 TIME — fails unless TIME is ISO 8601 with a UTC offset
seconds_since_1970() {
  printf '%s\n' "$1" | grep -qxE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})' || return 1
  date -j -f '%Y-%m-%dT%H:%M:%S%z' "$(printf '%s' "$1" | sed 's/Z$/+0000/;s/:\(..\)$/\1/')" +%s 2>/dev/null
}

# is_within PATH FOLDER — both absolute. Compares the folders themselves, not
# their names, which can differ in upper and lower case.
is_within() {
  inside="$1"
  until [ "$inside" -ef "$2" ]; do
    [ "$inside" != / ] || return 1
    inside="$(dirname "$inside")"
  done
}

# accept FILE — files the text and sets $label, or fails with $reason
accept() {
  name="${1##*/}"
  signature="${name%.txt}"

  reason="the name is not <signature>.txt"
  [ "$name" = "$signature.txt" ] && is_hex64 "$signature" || return 1

  reason="not a regular file"
  [ ! -L "$1" ] && [ -f "$1" ] || return 1

  reason="larger than $max_bytes bytes"
  [ "$(stat -f %z "$1")" -le "$max_bytes" ] || return 1

  # The x keeps line breaks at the end, which $(...) would drop. iCloud may
  # have to download the file first, which can hang.
  reason="could not be read"
  message="$(with_timeout 30 head -c "$max_bytes" "$1" 2>/dev/null && printf x)" || return 1
  message="${message%x}"

  reason="not plain UTF-8 text"
  printf '%s' "$message" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || return 1
  [ -z "$(printf '%s' "$message" | tr -cd '\001-\010\013\014\016-\037\177')" ] || return 1

  reason="the signature is wrong"
  inner="$(signed "$message")"
  is_hex64 "$inner" && [ "$(signed "$inner")" = "$signature" ] || return 1

  # From here on the file is known to come from a holder of the secret
  label="${message%%"$newline"*}"
  rest="${message#*"$newline"}"
  signed_at="${rest%%"$newline"*}"
  case "$rest" in
    *"$newline"*) body="${rest#*"$newline"}" ;;
    *)            body="" ;;
  esac

  reason="the label is not in DROP_ALLOW"
  case "$label" in ""|*[!A-Za-z0-9._-]*) return 1 ;; esac
  case " ${DROP_ALLOW:-} " in *" $label "*) ;; *) return 1 ;; esac

  reason="the label is not a job in config/schedule"
  is_scheduled "$label" || return 1

  reason="the signing time is not ISO 8601 with a UTC offset"
  signed_at="$(seconds_since_1970 "$signed_at")" || return 1
  age=$(($(date +%s) - signed_at))
  reason="signed $age seconds ago, outside the window of $window"
  [ "$age" -le "$window" ] && [ "$age" -ge -120 ] || return 1

  reason="daily cap of $drop_cap files reached"
  [ "$(daily_count drops)" -lt "$drop_cap" ] || return 1

  # Creating the record fails when it exists, so two runs at the same moment
  # cannot both accept the file
  reason="this signature was used before"
  ( set -C; : > "$MACPILOT_STATE/drop-used-$signature" ) 2>/dev/null || return 1

  reason="it could not be counted in state/"
  daily_add drops || return 1

  reason="its text could not be filed in requests/"
  [ -z "$body" ] || printf '%s\n' "$body" | send_request "$label" 2>/dev/null
}

# reject FILE — fails when the file cannot be moved out of the folder
reject() {
  name="$(printf '%s' "${1##*/}" | tr -c 'A-Za-z0-9._-' '_' | head -c 80)"
  log "Rejected $name: $reason"
  notify_daily drop-rejected "MacPilot: $AGENT_NAME" "Rejected a file in the drop folder: $reason. Any others today are only in the log."
  kept="$MACPILOT_DONE/$(date +%Y%m%d-%H%M%S)-$$-$handled-$name.rejected"
  with_timeout 60 mv "$1" "$kept" 2>/dev/null || return 1
  # Log rotation goes by date: count from today, however old the file is
  find "$kept" -exec touch -h {} + 2>/dev/null || true
}

# --- Check the setup ---

is_hex64 "$DROP_SECRET" || setup_error "DROP_SECRET in config/.env must be 64 lowercase hex characters. Make one with: openssl rand -hex 32"

for number in "$window" "$drop_cap" "$max_bytes"; do
  case "$number" in ""|*[!0-9]*) setup_error "DROP_WINDOW, DROP_CAP and DROP_MAX_BYTES must be whole numbers" ;; esac
done
[ "$window" -le 43200 ] || setup_error "DROP_WINDOW can be at most 43200 seconds"

[ -n "${DROP_FOLDER:-}" ] || setup_error "DROP_FOLDER is not set"
[ -d "$DROP_FOLDER" ] || setup_error "DROP_FOLDER is not a folder"
ls "$DROP_FOLDER" >/dev/null 2>&1 || setup_error "macOS does not let this job read DROP_FOLDER (see Drop folder in README.md)"

# Everything in the folder gets moved out of it, so it must not be MacPilot's
# own folder, one inside it (approved/, say) or one around it (the home folder)
folder="$(cd "$DROP_FOLDER" && pwd -P)"
[ "$(cd "$DROP_FOLDER" && pwd)" = "$folder" ] || setup_error "DROP_FOLDER must be the folder itself, not a link or a path through one"
here="$(cd "$MACPILOT_DIR" && pwd -P)"
if is_within "$folder" "$here" || is_within "$here" "$folder"; then
  setup_error "DROP_FOLDER must be outside the MacPilot folder, and must not contain it"
fi

# --- Handle what is there ---
# Looks again until nothing is left, for files that arrive meanwhile. Stops
# after $files_per_run files, or when a round could not remove any; the folder
# changed, so launchd runs this again for the rest.

handled=0
progress=true
while [ "$progress" = true ]; do
  progress=false
  for file in "$DROP_FOLDER"/*; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    [ "$handled" -lt "$files_per_run" ] || exit 0
    handled=$((handled + 1))

    if ! accept "$file"; then
      if reject "$file"; then progress=true; else log "Could not move it out of the drop folder"; fi
      continue
    fi

    log "Accepted a request for $label"
    if rm -f "$file" 2>/dev/null; then progress=true; else log "Could not move it out of the drop folder"; fi
    start_agent "$label" ||
      notify_daily drop-start "MacPilot: $AGENT_NAME" "Could not start $label. See logs/$AGENT_NAME.log." "high"
  done
done
