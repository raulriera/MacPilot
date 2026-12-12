```
  __  __            ____  _ _       _
 |  \/  | __ _  ___|  _ \(_) | ___ | |_
 | |\/| |/ _` |/ __| |_) | | |/ _ \| __|
 | |  | | (_| | (__|  __/| | | (_) | |_
 |_|  |_|\__,_|\___|_|   |_|_|\___/ \__|
```

Scheduled autonomous agents for macOS. Shell scripts + launchd, nothing else. Runs Claude Code by default, or any other model CLI.

Each agent is a `.sh` file, a prompt in a `SKILL.md` file, and a line in `config/schedule` that says when to run it. Agents produce local artifacts — log files, reports, proposals — and send you a push notification when done. You review the results and decide what to publish. It even improves itself — a meta-agent reads your goals and recent logs, then proposes changes to your agents in a folder for you to review and apply.

## Requirements

- A model CLI: [Claude Code](https://code.claude.com/docs/en/cli-reference) (`claude`) by default; see [Choosing a runner](#choosing-a-runner)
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

## Example agents

| Example | What it does | Needs |
|---|---|---|
| `digest.sh` | Weekly Reddit + Hacker News digest, one report per topic | `DIGEST_TOPICS` |
| `triage-github.sh` | Groups and ranks a repo's open issues, plans the top one | `GITHUB_REPO`, `gh` signed in |
| `week-ahead.sh` | Family week ahead from your calendars: each day, clashes, what to prepare | `WEEK_AHEAD_ICS` |
| `test-xcode-project.sh` | Runs your Xcode tests; on failure, writes a fix plan | `PROJECT_DIR` |
| `improve.sh` | Reads your goals, logs and reports, and proposes changes to your agents in `reports/improve-<date>/` | `config/goals.md` |
| `brief.sh` | Morning brief: what ran, what failed, what needs a decision; silent on a quiet day | nothing |
| `checkin.sh` | Runs a command you choose on a schedule and notifies you only when its output needs attention | `CHECKIN_COMMAND` |
| `dream.sh` | Distils the week's logs and reports into the shared memory file | nothing |
| `example.sh` | One-line starter to check your setup | nothing |

Each script lists its variables at the top. Its prompt is in `examples/skills/<name>/SKILL.md`.

## Reacting to changes

Agents can watch a feed, a web page or a repository without a server. Give the job a short interval in `config/schedule`:

```
triage-github | examples/triage-github.sh | every 10m | GITHUB_REPO=owner/repo
```

Each run looks in plain shell and calls the model only when something changed, so checking often costs no model calls. `triage-github.sh` and `checkin.sh` work this way. Your own agents can do the same for any address with `fetch_changed`, which asks the server for the page only if it is newer than the last one handled.

## Memory

Two small files in `memory/` are placed at the top of every agent's prompt:

- **`memory/USER.md`** is yours. Write a few lines about yourself and your projects ("I build iOS apps in Swift. Keep reports short."). Agents read it and never change it. Up to 1,375 characters are used.
- **`memory/MEMORY.md`** is what the agents have learned, such as a failure that keeps recurring and its cause. Only the weekly `dream` agent updates it, and it stays under 2,200 characters.

`memory/` is ignored by MacPilot's git and keeps its own history instead, so you can read every change to it:

```sh
git -C memory log -p
```

An agent that works on the same thing run after run also keeps its own ledger, `ledger/<label>.md`: one dated line for each thing it tried and what came of it. Its script writes the lines and its next prompt includes them, so it does not repeat a dead end. The file is plain text; edit or delete it to change what the agent remembers.

Delete a line from either file whenever it is wrong; the next run simply stops seeing it.

## Approving what agents propose

Agents never change your files, push or post on their own. When one wants to, it leaves a small script in `inbox/` and stops. Read it (it is a few lines of shell), then:

```sh
mv inbox/improve-20261212.sh approved/   # approve
rm inbox/improve-20261212.sh             # or reject
```

The `approved` schedule line runs approved scripts within five minutes, or run `lib/run-approved.sh` yourself. Each runs once and ends up in `done/`. The morning brief lists what is waiting. Today `improve` is the agent that uses the queue; your own agents can with `propose`.

## Choosing a runner

The model CLI is one variable, set in `config/.env`, on a schedule line, or inline:

| Variable | Default | Purpose |
|---|---|---|
| `MACPILOT_RUNNER` | `claude` | `claude`, `acpx`, `opencode`, or any command that reads a prompt on stdin and prints the answer (e.g. `ollama run llama3`) |
| `MACPILOT_AGENT` | `claude` | The agent `acpx` drives (`codex`, `opencode`, `goose`, `gemini`, ...) |
| `MACPILOT_MODEL` | runner's default | Model id in the runner's own format |
| `MACPILOT_RUNNER_ENV` | empty | Names of variables the runner may see, e.g. `CLAUDE_CODE_OAUTH_TOKEN` on a headless Mac |

```sh
MACPILOT_RUNNER=acpx MACPILOT_AGENT=codex DIGEST_TOPICS="Swift" ./examples/digest.sh
```

## Safety

- **Local only.** Agents never open issues, PRs or comments. They write files; you decide what to publish.
- **Sandboxed model.** The model runs under macOS's built-in `sandbox-exec`: it can write only to temp folders, its own state, `reports/` and `tmp/`, and cannot read `config/.env` or folders like `~/.ssh`. The profile is `config/sandbox/default.sb`. It does not filter the network.
- **No secrets in the model process.** Your `.env` is used by the agent's shell code; the model starts with a clean environment.
- **Approval queue.** Changes to your agents wait in `inbox/` until you move them to `approved/`. The model cannot write to either folder.
- **Kill switch.** `touch STOP` pauses every agent, and holds approved proposals.
- **Notification cap.** At most `MACPILOT_PING_CAP` notifications a day (default 5). An agent with nothing to report stays silent.
- **Limits.** Every run has a timeout; turn limits apply where the runner supports them.

## Notifications

If `NTFY_TOPIC` is set in your `.env`, agents send push notifications via [ntfy.sh](https://ntfy.sh). Install the ntfy app on your phone or subscribe from your main machine. Failures are sent with high priority.

osascript notifications also fire as a local fallback (silently ignored on headless machines).

You can self-host ntfy and point to it with `NTFY_SERVER=https://ntfy.example.com`.

## Adding an agent

Open Claude Code in the MacPilot directory and describe what you want:

> "Create an agent that summarizes the git log from the past week and runs every Monday at 9 AM"

Any coding agent can read the conventions in `AGENTS.md` (`CLAUDE.md` links to it) and will create the script and its `SKILL.md` in `agents/`, add its schedule line, and wire everything up. Run `./install.sh` to activate it.

## Running manually

```sh
# Run with .env defaults
./examples/example.sh

# Override per-run
PROJECT_DIR=~/Developer/OtherApp ./examples/test-xcode-project.sh
```

Agents can be tested from inside a Claude Code session — the model runner starts with a clean environment.

## Headless Mac

MacPilot runs on a dedicated Mac with auto-login and no one at the screen. Set `NTFY_TOPIC` so notifications reach your phone. launchd gives jobs a minimal `PATH`, so the library adds `~/.local/bin`, Homebrew and Xcode's tools. Logs, reports and counters older than 30 days are deleted weekly by the `rotate-logs` schedule line (`MACPILOT_LOG_RETENTION_DAYS` changes that).

## Project structure

```
examples/         Example agents and their prompts (skills/<name>/SKILL.md)
agents/           Your own agents and prompts, same shape (gitignored)
AGENTS.md         Conventions for anyone, or any agent, changing the code
config/schedule   Every scheduled job — one line per project/schedule (gitignored)
lib/macpilot.sh   Shared library (load env, pick runner, run, parse, log, notify)
lib/schedule.sh   Turns config/schedule into launchd plists
lib/rotate-logs.sh  Log/report cleanup
config/sandbox/   Sandbox profiles for the model process
config/.env       Your secrets and project paths (gitignored)
config/goals.md   Improvement goals for the meta-agent
memory/           Notes every prompt starts with (gitignored, own git history)
ledger/           Each agent's own notes on what it tried (gitignored)
inbox/ approved/ done/   Proposals waiting, approved, and finished (gitignored)
logs/             Execution logs
reports/          Agent output (triage reports, fix plans, etc.)
```

## License

MIT
