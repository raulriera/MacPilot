# MacPilot

Scheduled autonomous Claude agents for macOS, powered by launchd and shell scripts.

## What This Is

A collection of shell scripts that run a model CLI (Claude Code by default, see Runner) on a schedule via launchd. No app, no framework, no compilation. Each agent is a `.sh` file plus one or more lines in `config/schedule` that say when to run it.

## Project Goals

- Run Claude agents on a schedule (daily, hourly, whatever)
- Zero dependencies beyond a runner CLI (`claude` by default) and `jq`
- Each agent is a standalone script — easy to read, edit, copy
- Secrets and project paths live in one `.env` file, never hardcoded
- Every run is logged with timestamp and result
- Push notifications via ntfy.sh (with osascript fallback)
- Works headless on a dedicated Mac Mini — no GUI session required
- Install/uninstall with one command

## Interaction Model

Agents are fire-and-forget. They run unattended and produce **local artifacts** you review later:

- **Push notification** — via ntfy.sh if configured, plus osascript locally (always)
- **Log file** — full output in `logs/` (always)
- **Reports** — triage reports and fix plans in `reports/` (per agent)
- **Proposals** — an agent that changes files writes its changes to a copy for you to apply, or to a local git branch in a project (per agent)

Agents never take public-facing actions — no opening GitHub issues, no creating PRs, no posting comments. The repo may be public. Agents work locally and you decide what to publish.

If you need to guide an agent mid-task or have a conversation, use `claude` interactively in your terminal. Scheduled agents should be self-contained enough to run without supervision.

## Yours vs. shipped

MacPilot ships the machinery and a set of example agents. What you run is yours and git ignores it:

| Shipped (tracked) | Yours (untracked) |
|---|---|
| `examples/*.sh` — example agents | `agents/*.sh` — the agents you actually run |
| `config/schedule.example` | `config/schedule` |
| `config/.env.example` | `config/.env` |

To use an example, either schedule it where it is (`examples/digest.sh` in a schedule line) or copy it to `agents/` and edit the copy. Never put a user's own agent, project path or topic into a tracked file. Agents in `agents/` and `examples/` work the same way: both source `../lib/macpilot.sh`.

## How It Works

### An agent is a script and a schedule line

**1. A shell script** (`examples/triage-github.sh`, shortened):

```sh
#!/bin/sh
# Required: GITHUB_REPO — GitHub repo in owner/name format
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$GITHUB_REPO" ]; then
  echo "GITHUB_REPO not set" >&2
  notify "MacPilot: $AGENT_NAME" "GITHUB_REPO not set. Check .env or config/schedule."
  exit 1
fi

# Shell does the fetching (it holds the credentials)...
issues_file="$MACPILOT_TMP/github-issues.json"
gh issue list --repo "$GITHUB_REPO" --json number,title,body > "$issues_file"

# ...and the sandboxed model only reads the result and writes a report
run_agent "Read $issues_file and write a triage report to $MACPILOT_REPORTS/github-$(date +%Y%m%d).md ..." \
  --max-turns 10 \
  --sandbox default \
  --allowedTools "Read Write"
```

**2. A line in `config/schedule`:**

```
# label            | script                       | when        | variables, one per field
test-xcode-project | examples/test-xcode-project.sh | daily 02:00 | PROJECT_DIR=~/Developer/MyApp | TEST_PLAN=AllTargets
```

- **label** — names the job: the launchd label is `com.macpilot.<label>`, logs are `logs/<label>.*`, and the script sees `MACPILOT_AGENT_NAME=<label>`
- **when** — `daily HH:MM`, `weekly DAY HH:MM` (`sun` to `sat`) or `hourly :MM [H-H]`; comma lists work (`weekly mon,thu 08:00`, `hourly :00,:30 8-18`)
- **variables** — `KEY=value`, one per `|` field; a leading `~/` becomes the home directory

`install.sh` asks `lib/schedule.sh` for a launchd plist per line and loads it. Plists are never written by hand or kept in the repo. Every schedule becomes `StartCalendarInterval` entries, which launchd catches up on after sleep.

### Reusing scripts across projects

A single agent script can serve multiple projects. Each schedule line sets its own label and variables:

- `PROJECT_DIR` — the project to operate on
- the label — becomes `MACPILOT_AGENT_NAME`, so logs, reports, and notifications are distinct
- Any agent-specific config (e.g. `TEST_PLAN`, `SIMULATOR_DESTINATION`)

For example, `test-xcode-project.sh` can test any Xcode project. Add one line per project with a different label and variables — same script, separate logs and reports.

You can also override env vars inline when running manually:

```sh
PROJECT_DIR=~/Developer/OtherApp TEST_PLAN=UnitTests ./examples/test-xcode-project.sh
```

The `.env` file provides defaults. Variables already set in the environment (via inline override or a schedule line) are not overwritten by `.env`.

### Shared library

`lib/macpilot.sh` handles the boring parts every agent needs:

- **Load .env** — sources `config/.env` to inject API keys and defaults (skips vars already set, expands `~` to `$HOME`)
- **Set up PATH** — prepends `~/.local/bin`, Homebrew and Xcode tool directories so launchd jobs find everything, including the runner
- **Agent name** — uses `MACPILOT_AGENT_NAME` if set, otherwise derives from script filename
- **Kill switch** — exits before doing anything if a `STOP` file exists in the MacPilot directory (see Safety)
- **Sync repo** — `sync_repo` fetches origin, checks out the default branch, and pulls with `--ff-only`. Fails if the working tree is dirty. Project-scoped agents call this after `cd "$PROJECT_DIR"` to stay up to date with the remote.
- **With timeout** — `with_timeout SECONDS command...` kills a command that runs too long (macOS has no `timeout`); use it for slow shell steps such as `xcodebuild`
- **Call the runner** — builds the command from `MACPILOT_RUNNER` (see Runner), pipes the prompt to it on stdin, with sensible defaults and a timeout
- **Parse output** — the runner's stdout is the result; the `claude` runner's JSON goes through `jq` to extract the text response
- **Log** — appends timestamped results to the agent's log file
- **Notify** — sends push notification via ntfy.sh (if `NTFY_TOPIC` is set) and attempts osascript locally, up to a daily cap (see Safety)

Agents source this library and call `run_agent "prompt"` with optional flag overrides. One function, one line.

Every section in `lib/macpilot.sh` has a doc comment block (between the `# --- Section ---` header and the code) that explains what it does, why, and any non-obvious behavior. When you modify a section, update its doc comment to reflect the change. When you add a new section, include a doc comment following the same pattern.

### Runner

The model CLI is a variable, so no vendor is required. Set these in `config/.env`, a schedule line, or inline:

| Variable | Default | Purpose |
|---|---|---|
| `MACPILOT_RUNNER` | `claude` | `claude`, `acpx`, `opencode`, or any command line that reads a prompt on stdin and prints the answer (e.g. `ollama run llama3`) |
| `MACPILOT_AGENT` | `claude` | The agent `acpx` drives (`codex`, `opencode`, `goose`, `gemini`, ...). acpx only |
| `MACPILOT_MODEL` | runner's default | Model id in the runner's own format. Overrides an agent's `--model` |
| `MACPILOT_RUNNER_ENV` | empty | Names of environment variables the runner may see, space-separated (see Safety) |

```sh
MACPILOT_RUNNER=acpx MACPILOT_AGENT=codex DIGEST_TOPICS="Swift" ./examples/digest.sh
```

`run_agent` flags reach each runner as far as it supports them: `claude` gets all of them; `acpx` gets the model, `--max-turns` and `--allowed-tools` (which it forwards only to adapters that support them); `opencode` gets the model; any other command gets only the prompt. `--timeout` always applies, because the shell enforces it. `acpx` runs with `--approve-all` and `opencode` with `--auto`, since nobody can answer a permission prompt, so on those runners a tool allowlist is not a boundary. Until model runs are sandboxed, use them only for agents like `digest`, where the model needs no tools, secrets or network.

An agent that should work with every runner asks the model for text only and does the fetching and file writing in shell, as `examples/digest.sh` does.

### Safety

Five controls live in `lib/macpilot.sh`. The first four apply to every agent and every runner; the sandbox is turned on per agent:

- **`STOP` file** — `touch STOP` in the MacPilot directory and every agent exits (code 0, one log line) before it loads secrets, fetches data or calls a model. Remove the file to resume.
- **Clean runner environment** — the runner starts under `env -i` with only `HOME`, `PATH`, `USER`, `TMPDIR` and `LANG`. Variables from `config/.env` and the schedule stay with the agent's shell code and never reach the model process. If the runner itself needs one (e.g. an auth token for unattended use), name it: `MACPILOT_RUNNER_ENV="CLAUDE_CODE_OAUTH_TOKEN"`. Never name a secret the model has no use for; fetch with it in shell and hand the model the resulting file.
- **Quiet result** — when a result is empty or starts with `MACPILOT_OK`, `run_agent` logs it and sends no notification.
- **Sandbox** — `run_agent "..." --sandbox default` runs the runner under Apple's built-in `sandbox-exec` with the profile `config/sandbox/default.sb`. The model process can write only to temp folders, its own state and MacPilot's `reports/` and `tmp/`; it cannot read `config/.env` or credential folders such as `~/.ssh`, and cannot change its own settings, hooks or plugins. Only the runner is sandboxed, so fetching, secrets and notifications stay in the agent's shell code. Limits: the network is not filtered (`sandbox-exec` cannot allow one host), and a runner's own nested sandbox cannot start inside it. A missing profile is an error, never an unsandboxed run. Every example agent uses it. An agent whose model would need to build, run tools or edit a project does that work in shell instead and hands the model the result, as `examples/test-xcode-project.sh` does with `xcodebuild`.
- **Daily ping cap** — `notify` sends at most `MACPILOT_PING_CAP` notifications a day (default 5) across all agents, failures included. The next one is replaced by a single "cap reached" notice and the rest are only written to the agent's log. Counts live in `state/pings-<date>`.

### Claude CLI flags

These apply to the `claude` runner.

| Flag | Default | Purpose |
|---|---|---|
| `-p` | always | Non-interactive mode (prompt on stdin) |
| `--output-format json` | always | Structured output for `jq` parsing |
| `--model sonnet` | sonnet | Model selection (sonnet, opus, haiku) |
| `--max-turns 10` | 10 | Limit agentic turns |
| `--timeout 300` | 300 (5 min) | Kill the process if it exceeds this many seconds |
| `--allowedTools` | per agent | Pre-approve tools to avoid prompts |
| `--no-session-persistence` | always | Don't clutter Claude's session list |
| `--append-system-prompt` | set by lib | Inject "execute without asking" context |

### Project-scoped agents

Agents that work inside a project directory read `PROJECT_DIR` from the environment:

```sh
#!/bin/sh
. "$(dirname "$0")/../lib/macpilot.sh"

if [ -z "$PROJECT_DIR" ]; then
  echo "PROJECT_DIR not set" >&2
  notify "MacPilot: $AGENT_NAME" "PROJECT_DIR not set. Check .env or config/schedule."
  exit 1
fi

cd "$PROJECT_DIR" || exit 1
sync_repo || exit 1

run_agent "Find all TODO comments, fix them, and summarize what you did." \
  --max-turns 10 \
  --allowedTools "Read Edit Write Bash"
```

Set `PROJECT_DIR` in `config/.env` for a default, or override per schedule line or inline.

## Project Structure

```
MacPilot/
  examples/            # Example agents that ship with MacPilot
    example.sh         # Minimal starter template
    triage-bugs.sh     # BugSnag error triage
    triage-github.sh   # GitHub issues triage
    test-xcode-project.sh  # Run Xcode test plans
    improve.sh         # Meta-agent: proposes changes to your agents in reports/improve-<date>/
    digest.sh          # Weekly Reddit + HN digest per topic
  agents/              # Your own agents (untracked)
  lib/
    macpilot.sh        # Shared library (load env, pick runner, run, parse, log, notify)
    schedule.sh        # Turns config/schedule into launchd plists
    rotate-logs.sh     # Deletes logs, reports and state older than 30 days
  config/
    schedule.example   # Template for the schedule
    schedule           # Every scheduled job, one line each (yours, untracked)
    sandbox/default.sb # What a sandboxed model process may write and read
    .env.example       # Template for secrets and project paths
    .env               # Secrets and project paths (yours, untracked)
    goals.md           # User-directed improvement goals for the meta-agent
  tmp/                 # Temporary data files (cleaned up after each run)
  state/               # Counters the library keeps between runs (daily ping counts)
  STOP                 # Kill switch: while this file exists, no agent runs
  logs/                # Execution logs (one .log and .err per agent)
  reports/             # Agent output (triage reports, fix plans, etc.)
  test.sh              # Test suite — run before pushing (./test.sh)
  install.sh           # Generates plists from config/schedule into ~/Library/LaunchAgents/, loads them
  uninstall.sh         # Unloads and removes installed plists
  CLAUDE.md
```

## Setup

```sh
# 1. Clone
git clone ... && cd MacPilot

# 2. Add secrets and project paths
cp config/.env.example config/.env
# Edit config/.env with your API keys and PROJECT_DIR
chmod 600 config/.env

# 3. Say what runs when
cp config/schedule.example config/schedule
# Edit config/schedule: keep the examples you want, add your own agents

# 4. Install schedules
./install.sh
```

`install.sh` generates a plist for each line of `config/schedule`, writes it to `~/Library/LaunchAgents/` and loads it with `launchctl bootstrap`. It also unloads and removes installed `com.macpilot.*` jobs that are no longer in the file, so re-run it after every edit. A mistake in the file stops the install before anything changes.

`uninstall.sh` reverses this — unloads and removes the plists.

## Off-Limits Files

These files exist as templates and references. Agents (including the improve agent) must never modify them or add schedule lines for them:

- `examples/example.sh` — ships as a starter template for new users
- `agents/` and `config/schedule` — the user's own agents and schedule; change them only when the user asks
- `config/.env` — contains secrets and user-specific paths
- `config/.env.example` — template showing available config variables (adding new documented variables is OK)
- Any file whose sole purpose is documentation or demonstration

## Testing

`test.sh` is a lightweight test suite that validates syntax, the schedule file and the plists generated from it, selection logic, .env parsing, agent env var guards, runner commands and the safety controls. It runs in a few seconds with no external dependencies (no claude, no launchctl, no network).

```sh
./test.sh
```

Run `./test.sh` before every push. When adding or modifying agents, library code, or the schedule, update `test.sh` to cover the new behavior. Specifically:

- **New example agent** — add an env var guard test (section 7) that verifies it exits nonzero without its required env vars
- **New schedule line** — automatically covered: section 2 generates and lints a plist for every line of `config/schedule.example`, and of `config/schedule` when it exists
- **Changes to `lib/macpilot.sh`** — add or update tests for the affected parsing/logic (section 6 for .env, section 3 for selection, section 8 for how `run_agent` builds each runner's command, section 9 for the runner environment, quiet results, the ping cap and `STOP`, section 10 for the sandbox profile, etc.)
- **Changes to `lib/schedule.sh`, `install.sh` or `uninstall.sh`** — update the selection tests (sections 3-4) or the schedule parsing and install tests (section 5)

## Adding a New Agent

1. Create `agents/my-task.sh` (the user's own, untracked) or, for an agent meant to ship with MacPilot, `examples/my-task.sh` — source the lib, guard on required env vars, call `run_agent` with your prompt. Fetch data and write files in shell, and pass `--sandbox default` unless the model truly needs more access
2. Add a line to `config/schedule` — label, script, when, and any variables (and to `config/schedule.example` if the agent ships)
3. Add env var guard tests to `test.sh` and verify they pass (`./test.sh`)
4. Run `./install.sh` to activate it

To reuse an existing script for a different project, just add another schedule line with a different label and variables pointing to the same script.

Every agent script must document its environment variables in comments at the top of the file, between the shebang and the library source line. Mark each variable as `Required` or `Optional` with a short description. Optional variables with defaults should note the default value.

Prefer making environment variables optional with sensible defaults over requiring them. Use `${VAR:-default}` for defaults and `${VAR:+...}` to conditionally include flags. Only guard with `exit 1` on variables the agent truly cannot function without.

```sh
#!/bin/sh
# Required: PROJECT_DIR — path to the Xcode project
# Optional: TEST_PLAN — test plan name (omit to run all tests)
# Optional: SIMULATOR_DESTINATION — simulator device (default: iPhone 16)
. "$(dirname "$0")/../lib/macpilot.sh"
```

## Writing Prompts

- **Be explicit about steps** — numbered steps with exact commands work better than vague instructions
- **Say when to stay quiet** — for agents that check on something, add "If nothing needs my attention, answer with MACPILOT_OK and nothing else." so an uneventful run sends no notification
- **End with a stop instruction** — "After writing the report file, stop immediately. Do not verify, re-read, or do any follow-up work." prevents Claude from burning extra turns
- **Keep `--max-turns` tight** — 10 is a good default; raise only if the task genuinely needs more steps
- **Pipe verbose output through `tail`** — e.g. `xcodebuild ... 2>&1 | tail -50` to avoid flooding Claude's context

## Headless Deployment (Mac Mini)

MacPilot can run on a dedicated Mac Mini with auto-login and no interactive GUI session.

### Notifications via ntfy.sh

Set `NTFY_TOPIC` in `config/.env` to receive push notifications on your phone or main machine. The `notify()` function in `lib/macpilot.sh` POSTs to `${NTFY_SERVER:-https://ntfy.sh}/$NTFY_TOPIC`. Failure notifications are sent with `high` priority.

osascript still fires as a local fallback — it silently fails without a GUI, so no harm on headless machines.

### PATH handling

launchd jobs inherit a minimal PATH. `lib/macpilot.sh` prepends `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `/usr/local/bin`, and the Xcode developer tools directory (via `xcode-select -p`) so that agents and Claude's Bash tool can find `jq`, `git`, `xcodebuild`, etc.

### Running agents from within Claude Code

The runner starts with a clean environment (see Safety), so Claude Code's own session variables never reach it and agents can be run from inside a Claude Code session without "cannot be launched inside another session" errors.

## Log Rotation

`lib/rotate-logs.sh` deletes files in `logs/`, `reports/` and `state/` older than 30 days (configurable via `MACPILOT_LOG_RETENTION_DAYS` or a command-line argument). The `rotate-logs` line in `config/schedule` runs it every Sunday at 3 AM.

Manual run: `lib/rotate-logs.sh [days]`

## Security

- **No secrets or paths in scripts** — everything goes through `config/.env` (gitignored, `chmod 600`) or `config/schedule`
- **No secrets in the model process** — the runner gets a clean environment; only variables named in `MACPILOT_RUNNER_ENV` pass through
- **Sandboxed model runs** — agents that pass `--sandbox` run the model under `sandbox-exec` (see Safety)
- **Kill switch** — a `STOP` file halts every agent
- **No network exposure** — no servers, no ports, no listeners
- **The runner handles auth** — no model tokens stored by MacPilot
- **`--timeout` on every invocation** — the shell kills hanging processes on any runner (default 5 minutes)
- **`--max-turns` where the runner supports it** — always on `claude`, on `acpx` only for adapters that honor it, never on `opencode` or custom commands; there the timeout is the only limit
- **Logs are local** — no telemetry, no external reporting

## Dependencies

| Tool | Purpose | Install |
|---|---|---|
| `claude` | Default runner (replace via `MACPILOT_RUNNER`) | Already installed |
| `jq` | JSON parsing | `brew install jq` |
| `curl` | ntfy.sh notifications | Built into macOS |
| `osascript` | Local notifications (fallback) | Built into macOS |

## Example Agents

These live in `examples/` and are meant to be copied or scheduled as they are.

### Nightly Xcode test run (2 AM)

Runs `xcodebuild test` in shell. A green run writes a one-line report without calling a model. A red run hands the failure lines to the model, which reads the code and writes a fix plan. Reusable across projects via variables.

```sh
PROJECT_DIR=~/Developer/MyApp TEST_PLAN=AllTargets ./examples/test-xcode-project.sh
```

**You wake up:** notification says "All tests passed. Executed 295 tests" or carries the start of the fix plan. You open the report in `reports/` and decide what to act on.

### Daily BugSnag triage → code plan (8 AM)

Fetches the top error, analyzes it in the context of the actual codebase, and writes a fix plan to a local file.

```sh
PROJECT_DIR=~/Developer/MyApp ./examples/triage-bugs.sh
```

### GitHub issues triage

Fetches all open issues, groups duplicates, ranks by severity, and writes a prioritized triage report.

```sh
./examples/triage-github.sh
```

### Weekly self-improvement (Sunday 4 AM)

Reads `config/goals.md`, recent logs, and reports, then proposes improvements to the agents you actually run: your `agents/` and `config/schedule`. It never changes them. The model edits a copy in `reports/improve-<date>/` (sandboxed, so that copy is the only place it can write), and the script checks that every proposed script parses and every schedule line is valid. It needs no git, which is why it works on your untracked files.

```sh
./examples/improve.sh
```

**You review:** read `reports/improve-20260222.md`, which ends with the exact `diff` and `cp` commands to compare and apply the proposal, then run `./install.sh`. Changes it thinks the shared library needs are described in the report, not made.

### Weekly Reddit + HN digest (Friday 6 PM)

Fetches top posts from Reddit and Hacker News for each topic in shell, hands them to the model in the prompt, and saves the model's answer as that topic's report. The model uses no tools, so it runs on any runner.

```sh
DIGEST_TOPICS="AI LLM,Swift iOS development" ./examples/digest.sh
```

**Friday evening:** you get a notification per topic. Open `reports/digest-ai-llm-<date>.md` and `reports/digest-swift-ios-development-<date>.md` to catch up on the week.

## Releases

GitHub releases must use the auto-generated template format. When creating a release with `gh release create`, use `--generate-notes` to let GitHub produce the "What's Changed" section with PR links and the "Full Changelog" compare URL. Do not write custom release notes.

```sh
gh release create v0.X.Y --generate-notes
```

## References

- [Claude Code CLI Reference](https://code.claude.com/docs/en/cli-reference)
- [launchd.plist man page](x-man-page://5/launchd.plist)
- [launchctl man page](x-man-page://1/launchctl)
