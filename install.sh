#!/bin/sh
# Installs MacPilot agent schedules into launchd.
#
# config/schedule is the source. For each selected line, lib/schedule.sh
# generates a launchd plist, which is written to ~/Library/LaunchAgents/ and
# loaded. Installed com.macpilot.* jobs that are no longer in config/schedule
# are unloaded and removed, so launchd always matches the file.
#
# Usage:
#   ./install.sh          # Interactive — choose which agents to install
#   ./install.sh --all    # Install all agents without prompting

set -e

MACPILOT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"

mkdir -p "$LAUNCH_AGENTS"
mkdir -p "$MACPILOT_DIR/logs"
mkdir -p "$MACPILOT_DIR/reports"
mkdir -p "$MACPILOT_DIR/tmp"
mkdir -p "$MACPILOT_DIR/state"
mkdir -p "$MACPILOT_DIR/ledger"

# Restrict permissions on dirs that may contain sensitive output
chmod 700 "$MACPILOT_DIR/logs" "$MACPILOT_DIR/reports" "$MACPILOT_DIR/tmp" "$MACPILOT_DIR/state" "$MACPILOT_DIR/ledger"

# Enforce restrictive permissions on .env (contains API keys)
if [ -f "$MACPILOT_DIR/config/.env" ]; then
  chmod 600 "$MACPILOT_DIR/config/.env"
fi

# agents/ and memory/ are yours (git ignores them); examples/ ships with MacPilot
mkdir -p "$MACPILOT_DIR/agents" "$MACPILOT_DIR/memory"
chmod 700 "$MACPILOT_DIR/memory"

# Make agent and library scripts executable
for script in "$MACPILOT_DIR"/agents/*.sh "$MACPILOT_DIR"/examples/*.sh; do
  [ -f "$script" ] && chmod +x "$script"
done
chmod +x "$MACPILOT_DIR"/lib/rotate-logs.sh "$MACPILOT_DIR"/lib/schedule.sh "$MACPILOT_DIR"/lib/run-approved.sh "$MACPILOT_DIR"/lib/run-dropped.sh
[ ! -f "$MACPILOT_DIR/bin/macpilot" ] || chmod +x "$MACPILOT_DIR/bin/macpilot"

# The approval queue: proposals wait in inbox/, run from approved/, end in done/
mkdir -p "$MACPILOT_DIR/inbox" "$MACPILOT_DIR/approved" "$MACPILOT_DIR/done"
chmod 700 "$MACPILOT_DIR/inbox" "$MACPILOT_DIR/approved" "$MACPILOT_DIR/done"

# Requests wait in requests/ until the agent they are for has finished with them
mkdir -p "$MACPILOT_DIR/requests"
chmod 700 "$MACPILOT_DIR/requests"

# Every label in config/schedule. A mistake in the file stops here, before
# anything in launchd changes.
labels="$("$MACPILOT_DIR/lib/schedule.sh" labels)"

# --- Selection ---
# When run without --all, displays a numbered list of available agents
# and lets the user pick which ones to install. Enter space-separated
# numbers, 'a' for all, or 'q' to quit.

select_all=false
if [ "${1:-}" = "--all" ]; then
  select_all=true
fi

# Check if a number is in the user's selection
is_selected() {
  if "$select_all"; then return 0; fi
  for _s in $selection; do
    [ "$_s" = "$1" ] && return 0
  done
  return 1
}

if ! "$select_all"; then
  # Display available agents
  total=0
  for label in $labels; do
    total=$((total + 1))
    printf "  %d) %s\n" "$total" "$label"
  done

  if [ "$total" -eq 0 ]; then
    echo "config/schedule lists no agents. Add a line and re-run."
    exit 0
  fi

  printf "\nSelect agents to install (space-separated numbers, 'a' for all, 'q' to quit): "
  read -r selection

  if [ "$selection" = "q" ]; then
    echo "Cancelled."
    exit 0
  fi

  # Normalize commas to spaces so "1,2,3" works the same as "1 2 3"
  selection="$(echo "$selection" | tr ',' ' ')"

  if [ "$selection" = "a" ]; then
    select_all=true
  fi
fi

# --- Generate selected plists ---
# All of them are generated before any is installed, so one bad line in
# config/schedule leaves launchd untouched.

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT INT TERM

i=0
for label in $labels; do
  i=$((i + 1))
  is_selected "$i" || continue
  "$MACPILOT_DIR/lib/schedule.sh" plist "$label" > "$staging/com.macpilot.$label.plist"
done

# --- Install them ---

count=0
for plist in "$staging"/*.plist; do
  [ -f "$plist" ] || continue

  name="$(basename "$plist")"
  dest="$LAUNCH_AGENTS/$name"
  label="$(basename "$name" .plist)"

  # Unload if already loaded
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true

  cp "$plist" "$dest"

  # Load
  launchctl bootstrap "gui/$(id -u)" "$dest"

  echo "Installed: $name"
  count=$((count + 1))
done

if [ "$count" -eq 0 ]; then
  echo "No agents installed."
else
  echo "Done. $count agent(s) installed."
fi

# --- Remove jobs no longer in config/schedule ---

for plist in "$LAUNCH_AGENTS"/com.macpilot.*.plist; do
  [ -f "$plist" ] || continue
  label="$(basename "$plist" .plist)"
  listed=false
  for known in $labels; do
    [ "com.macpilot.$known" = "$label" ] && listed=true
  done
  "$listed" && continue

  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm "$plist"
  echo "Removed (not in config/schedule): $(basename "$plist")"
done
