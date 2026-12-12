```
  __  __            ____  _ _       _
 |  \/  | __ _  ___|  _ \(_) | ___ | |_
 | |\/| |/ _` |/ __| |_) | | |/ _ \| __|
 | |  | | (_| | (__|  __/| | | (_) | |_
 |_|  |_|\__,_|\___|_|   |_|_|\___/ \__|
```

Scheduled autonomous Claude agents for macOS. Shell scripts + launchd, nothing else.

Each agent is a `.sh` file with a prompt and a line in `config/schedule` that says when to run it. Agents produce local artifacts — log files, reports, git branches — and send you a push notification when done. You review the results and decide what to publish. It even improves itself — a meta-agent reads your goals and recent logs, then proposes changes to your agents in a folder for you to review and apply.

## Requirements

- [Claude Code CLI](https://code.claude.com/docs/en/cli-reference) (`claude`)
- [jq](https://jqlang.github.io/jq/) (`brew install jq`)
- macOS (uses launchd for scheduling)

## Setup

```sh
git clone https://github.com/raulriera/MacPilot.git
cd MacPilot

# Create your config and schedule from the templates
cp config/.env.example config/.env
chmod 600 config/.env
cp config/schedule.example config/schedule
```

Edit `config/.env` with your values:

```sh
# Push notifications (required for headless, optional locally)
NTFY_TOPIC=your-topic-name

# Default project for project-scoped agents
PROJECT_DIR=~/Developer/MyApp

# API keys for specific agents
# BUGSNAG_API_KEY=...
# GITHUB_TOKEN=...
```

The agents in `examples/` ship with MacPilot as starting points. Your own agents go in `agents/`, which git ignores, as it does `config/schedule` and `config/.env`, so pulling updates never touches them. Copy an example into `agents/` to change it, or schedule it straight from `examples/`.

Edit `config/schedule` to say what runs when (one line per job: label, script, time, variables), then install the schedules:

```sh
./install.sh
```

You'll see a list of available agents — pick the ones you want by number, or type `a` to install all of them. To skip the prompt (useful for automation), pass `--all`:

```sh
./install.sh --all
```

Re-run `./install.sh` after every change to `config/schedule`; jobs you deleted from the file are removed from launchd.

To remove agents, run `./uninstall.sh` — same interactive menu, same `--all` flag.

To pause everything without uninstalling, `touch STOP` in the MacPilot directory; delete the file to resume.

## Notifications

If `NTFY_TOPIC` is set in your `.env`, agents send push notifications via [ntfy.sh](https://ntfy.sh). Install the ntfy app on your phone or subscribe from your main machine. Failures are sent with high priority.

osascript notifications also fire as a local fallback (silently ignored on headless machines).

You can self-host ntfy and point to it with `NTFY_SERVER=https://ntfy.example.com`.

## Adding an agent

Open Claude Code in the MacPilot directory and describe what you want:

> "Create an agent that summarizes the git log from the past week and runs every Monday at 9 AM"

Claude has the full project context via CLAUDE.md and will create the script in `agents/`, add its schedule line, and wire everything up. Run `./install.sh` to activate it.

## Running manually

```sh
# Run with .env defaults
./examples/example.sh

# Override per-run
PROJECT_DIR=~/Developer/OtherApp ./examples/test-xcode-project.sh
```

Agents can be tested from inside a Claude Code session — the library clears nesting env vars automatically.

## Project structure

```
examples/         Example agents that ship with MacPilot
agents/           Your own agents (gitignored)
config/schedule   Every scheduled job — one line per project/schedule (gitignored)
lib/macpilot.sh   Shared library (load env, pick runner, run, parse, log, notify)
lib/schedule.sh   Turns config/schedule into launchd plists
lib/rotate-logs.sh  Log/report cleanup
config/sandbox/   Sandbox profiles for the model process
config/.env       Your secrets and project paths (gitignored)
config/goals.md   Improvement goals for the meta-agent
logs/             Execution logs
reports/          Agent output (triage reports, fix plans, etc.)
```

## License

MIT
