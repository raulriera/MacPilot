```
  __  __            ____  _ _       _
 |  \/  | __ _  ___|  _ \(_) | ___ | |_
 | |\/| |/ _` |/ __| |_) | | |/ _ \| __|
 | |  | | (_| | (__|  __/| | | (_) | |_
 |_|  |_|\__,_|\___|_|   |_|_|\___/ \__|
```

Scheduled autonomous agents for macOS. Shell scripts + launchd, nothing else. Runs Claude Code by default, or any other model CLI.

Each agent is a `.sh` file, a prompt in a `SKILL.md` file, and a line in `config/schedule` that says when to run it. Agents produce local artifacts — log files, reports, proposals — and send you a push notification when done. You review the results and decide what to publish. It even improves itself — a meta-agent reads your goals and recent logs, then proposes changes to your agents in a folder for you to review and apply.

For a picture of how each part works, see [docs/](docs/README.md).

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

An agent's script can also start another job on your schedule right away with `start_agent <label>`, for example when a cheap check finds work for a bigger agent. Each job can be started this way at most `MACPILOT_START_CAP` times a day (default 10), so agents cannot keep starting each other.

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
| `ask.sh` | Answers a question you send from your phone (see [Drop folder](#drop-folder)) | the drop folder |
| `tune.sh` | Looks for better numbers in a settings file by trying them, and proposes the best (see [Tuning by experiment](#tuning-by-experiment)) | nothing for its sample; `TUNE_*` for your file |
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

An agent that works on the same thing run after run also keeps its own ledger, `ledger/<label>.md`: one dated line for each thing it tried and what came of it. Its script writes the lines and its next prompt includes them, so it does not repeat a dead end. What you decided about its proposals is added too. The file is plain text; edit or delete it to change what the agent remembers.

Delete a line from either file whenever it is wrong; the next run simply stops seeing it.

## Approving what agents propose

Agents never change your files, push or post on their own. When one wants to, it leaves a small script in `inbox/` and stops. Read it (it is a few lines of shell), then:

```sh
bin/macpilot inbox                       # what is waiting, with its name
bin/macpilot show improve-20261212       # read it
bin/macpilot approve improve-20261212    # approve
bin/macpilot reject improve-20261212     # or reject
```

Moving the file to `approved/`, or deleting it, does the same as the last two.

The `approved` schedule line runs approved scripts within five minutes, or run `lib/run-approved.sh` yourself. Each runs once and ends up in `done/`.

The agent finds out what you decided: its ledger gets a line saying that the proposal was applied, failed or was rejected, so it knows not to ask for the same thing again. `macpilot` shows the last three decisions under "Decided", because a report was written before you decided and cannot say. The morning brief lists what is waiting. `improve` and `tune` use the queue; your own agents can with `propose`.

## Tuning by experiment

`tune.sh` improves the numbers in a settings file when a command can say how good they are. The model suggests changes, the script tries each one in a copy of your project and measures it, and the model picks from the measured results. Before anything is proposed, the script measures the final file again and stops if the figures differ. Your project is never written to: the change waits in `inbox/`.

Try it on the sample that ships with it, the settings of an imaginary backup:

```sh
./examples/tune.sh
bin/macpilot show tune
```

Approving that one edits `examples/tune/backup.conf`; `git checkout examples/tune` puts it back.

For your own file, add a line to `config/schedule`:

```
tune-app | examples/tune.sh | daily 03:30 | TUNE_DIR=~/Developer/MyApp/tuning | TUNE_FILE=app.conf | TUNE_MEASURE=sh measure.sh | TUNE_GOAL=Answer in under 200 ms with the least memory
```

- **The file** has lines like `workers = 4`. `TUNE_NUMBERS=workers queue` limits which may change. The model reads the whole file, so keep secrets out of it.
- **The command** runs in a copy of `TUNE_DIR` and prints a few short lines of figures. It must print the same ones every time for the same settings, so it suits a simulation, a score or a size, not a stopwatch. It starts with a clean environment, without your `.env`.
- **The folder** is copied for every measurement, so keep it small.

Nothing new is tried while a proposal waits. A run makes at most two model calls, and once the model has no ideas left it waits for the project to change.

## Drop folder

Start an agent from your iPhone, without a server. A Shortcut saves a small signed file in an iCloud Drive folder, iCloud syncs it to your Mac, and launchd starts the agent you named with the text you typed. The example agent `ask` answers a question and sends the answer as a notification. The feature is off until you do all of the steps below.

A file can only start a job you listed in `DROP_ALLOW`, with a text of up to 4 KB. It cannot run a command, change a file or approve a proposal.

### 1. Make the secret

The Mac and the iPhone share one random secret, which signs every file. In the MacPilot directory:

```sh
openssl rand -hex 32 | tr -d '\n' > ~/Downloads/macpilot-key.txt
{ printf '\nDROP_SECRET='; cat ~/Downloads/macpilot-key.txt; printf '\nDROP_ALLOW=ask\n'; } >> config/.env
echo 'DROP_FOLDER=~/Library/Mobile Documents/com~apple~CloudDocs/MacPilot' >> config/.env
```

AirDrop `macpilot-key.txt` to your iPhone and save it in the Files app under **On My iPhone**, in a new folder called `MacPilot`. Then delete the copy on the Mac:

```sh
rm ~/Downloads/macpilot-key.txt
```

**Never let the secret touch iCloud.** Do not type it into the Shortcut: Shortcuts sync through iCloud, so whoever has your iCloud login would get it. Do not put it in iCloud Drive, Notes or a message either. If your MacPilot directory is in Desktop or Documents and iCloud syncs those, move it out, because `config/.env` would sync too.

### 2. Make the folder and the schedule lines

Make an empty folder called `MacPilot` at the top of iCloud Drive and use it for nothing else: whatever does not belong is moved out of it, to `done/` in the MacPilot directory. Check that `config/schedule` has these two lines, then run `./install.sh`:

```
drop | lib/run-dropped.sh | watch ~/Library/Mobile Documents/com~apple~CloudDocs/MacPilot
ask  | examples/ask.sh    | hourly :20,:50
```

`ask` normally runs when a file arrives. Its schedule picks up a question that came in at a bad moment or whose run failed, and calls no model when there is none. A question that fails three times is moved to `done/`, and you get one notification. To ask it again, move the file to `requests/ask/` under a name like `again.txt`.

### 3. Build the Shortcut

On the iPhone, make a new shortcut and add these actions in order. Words in *italics* are the result of an earlier action, inserted as a variable. Each Text action must contain exactly the lines shown, with no spaces or empty lines added.

1. **Ask for Input**: type Text, prompt "Ask what?". Result: *Question*.
2. **Get File from Folder**: folder On My iPhone › MacPilot, file path `macpilot-key.txt`.
3. **Get Text from Input**: the file from step 2. Result: *Key*.
4. **Format Date**: date Current Date, date format ISO 8601, Include ISO 8601 Time on. Result: *Time*.
5. **Text**, three lines. Result: *Message*.
   1. `ask` (the label of the job to start, in lower case)
   2. *Time*
   3. *Question*
6. **Text**, two lines: *Key*, then *Message*.
7. **Generate Hash**: SHA256 of step 6. Result: *Inner*.
8. **Text**, two lines: *Key*, then *Inner*.
9. **Generate Hash**: SHA256 of step 8. Result: *Signature*.
10. **Set Name**: input *Message* from step 5 (not a hash), name *Signature* followed by `.txt`.
11. **Save File**: the result of step 10, Ask Where to Save off, folder iCloud Drive › MacPilot.

For another agent, copy the shortcut, change the label in step 5 and add that label to `DROP_ALLOW`. To start a job that needs no text, leave the third line of step 5 empty.

**Check it before you use it.** A stray space gives a different hash. Put these example values in Text actions in place of *Key* and *Message*, and add Show Result after steps 7 and 9:

```
Key        000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
Message    ask
           2026-12-12T12:09:00+01:00
           What is the tallest bridge?
Inner      0a0febfdc525ae41e42dfbfd86cff31a9a33db80851152613fbb904d792a6805
Signature  2df5c9925fd2911e06f4f73747a92ff0df630b297a9599ca4dcb0518133bd533
```

Then put your own values back. When a real file is refused, `logs/drop.log` says why.

### What nobody has verified yet

- **Whether macOS lets the job read iCloud Drive.** A launchd job may be refused access to `~/Library/Mobile Documents`, with or without a prompt. If it is, files stay in the folder and you get one notification a day saying macOS does not let the job read it (or nothing happens at all, if launchd may not watch the folder either). Allow it if macOS asks. The other known way is Full Disk Access for `/bin/sh` in System Settings › Privacy & Security, but think twice: it would apply to every script launchd runs with that shell, possibly including the models MacPilot starts.
- **Whether the watch always fires.** Apple warns that launchd can miss changes to a folder. A missed file is handled at the next change, but is too old after 15 minutes. Run `lib/run-dropped.sh` by hand to look now (it then logs to `logs/run-dropped.log`), or put the job on a schedule such as `hourly :00,:15,:30,:45` instead of `watch`.
- **The Shortcut on a real iPhone.** The steps come from the documented actions and the names may differ a little on your iOS version. If Get File cannot read On My iPhone on yours, do not paste the secret into the Shortcut instead.

### What this does and does not protect against

It protects against:

- **Someone who can read and write the folder**, your iCloud login included. Without the secret they cannot sign a file, change one you signed, or send one twice.
- **Junk and sync conflicts.** Files that do not belong are moved out unread, with at most one notification a day.
- **A hostile text.** It is never run as a command. The model that reads it is sandboxed and cannot send requests to other agents.
- **Too much of it.** At most `DROP_CAP` files a day are accepted (default 10).

It does not protect against:

- **Being read.** Your question is plain text in iCloud Drive and stays in Recently Deleted for a while. Do not send secrets.
- **Being blocked.** Someone in your iCloud account can delete files before the Mac sees them, or hold one back and deliver it up to 15 minutes late (`DROP_WINDOW`).
- **Someone who has the secret**: your unlocked iPhone, your Mac account, or possibly a backup. iCloud Backup may include files stored on the iPhone, and Apple holds the keys to it unless Advanced Data Protection is on.
- **What the agent itself can do.** A signed file starts the job with all the powers it normally has, so list only agents in `DROP_ALLOW` that you would let run at any time.

If you lose the iPhone or suspect the secret leaked, `touch STOP`, then repeat step 1 and delete the old `DROP_SECRET` line from `config/.env`. The first one in the file is the one used.

## Choosing a runner

The model CLI is one variable, set in `config/.env`, on a schedule line, or inline:

| Variable | Default | Purpose |
|---|---|---|
| `MACPILOT_RUNNER` | `claude` | `claude`, `acpx`, `opencode`, `ollama` ([a model on this Mac](#running-on-a-local-model)), or any command that reads a prompt on stdin and prints the answer (e.g. `llm -m my-model`) |
| `MACPILOT_AGENT` | `claude` | The agent `acpx` drives (`codex`, `opencode`, `goose`, `gemini`, ...) |
| `MACPILOT_MODEL` | runner's default | Model id in the runner's own format. `ollama` has no default and needs it |
| `MACPILOT_RUNNER_ENV` | empty | Names of variables the runner may see, e.g. `CLAUDE_CODE_OAUTH_TOKEN` on a headless Mac |

```sh
MACPILOT_RUNNER=acpx MACPILOT_AGENT=codex DIGEST_TOPICS="Swift" ./examples/digest.sh
```

## Running on a local model

With [Ollama](https://ollama.com) (0.9 or later) the model runs on your Mac, with no cloud service and no account. Install it, start its server, and pull a model that fits your memory:

```sh
brew install ollama
brew services start ollama
ollama pull qwen3:8b
```

Give the model room to read. Ollama's default context can be shorter than an agent's prompt, and what does not fit is dropped without an error. This makes a copy of the model with a larger one:

```sh
printf 'FROM qwen3:8b\nPARAMETER num_ctx 32768\n' > "$TMPDIR/Modelfile"
ollama create macpilot -f "$TMPDIR/Modelfile"
```

Then name it in `config/.env`, and check the setup:

```sh
MACPILOT_RUNNER=ollama
MACPILOT_MODEL=macpilot
```

```sh
bin/macpilot doctor
```

A local model has no tools. It reads the prompt and answers; it cannot open a file, write one or run anything. The agents that need only that work as they are, because their script gathers the data and saves the answer:

| Agent | With `ollama` |
|---|---|
| `ask`, `brief`, `checkin`, `digest`, `dream`, `triage-github`, `tune`, `week-ahead`, `example` | Works |
| `test-xcode-project` | Runs the tests and reports what failed, but writes no fix plan: that needs the project's source |
| `improve` | Does not run: it edits files |

An agent that needs tools stops with a notification saying so, before the model is called. To keep it on another model, say so on its line in `config/schedule`:

```
improve | examples/improve.sh | weekly sun 04:00 | MACPILOT_RUNNER=claude | MACPILOT_MODEL=sonnet
```

- **Nothing is downloaded by a run.** If the model is missing or the server is down, the agent stops and tells you.
- **Pick a model that is really local.** Ollama also offers models that run on its own servers; their names end in `cloud`.
- **Only the model is local.** Agents still fetch what they report on, and `NTFY_TOPIC` still sends notifications through ntfy.
- **Expect less.** A small model is slower and misses more than a large one. Most agents give it five minutes.
- **The daily cap still applies.** Local calls cost no quota, so you can raise `MACPILOT_RUN_CAP`.

## Safety

- **Local only.** Agents never open issues, PRs or comments. They write files; you decide what to publish.
- **Sandboxed model.** The model runs under macOS's built-in `sandbox-exec`: it can write only to temp folders, its own state, `reports/` and `tmp/`, and cannot read `config/.env` or folders like `~/.ssh`. The profile is `config/sandbox/default.sb`. It does not filter the network.
- **No secrets in the model process.** Your `.env` is used by the agent's shell code; the model starts with a clean environment.
- **Approval queue.** Changes to your files wait in `inbox/` until you approve them. The model cannot write to `inbox/`, `approved/` or `done/`.
- **Kill switch.** `touch STOP` pauses every agent, and holds approved proposals and files in the drop folder.
- **Notification cap.** At most `MACPILOT_PING_CAP` notifications a day (default 5). An agent with nothing to report stays silent.
- **Model call cap.** At most `MACPILOT_RUN_CAP` model calls a day across all agents (default 20). After that no agent calls the model until midnight, and you get one notification about it. `macpilot` shows today's count.
- **Limits.** Every run has a timeout; turn limits apply where the runner supports them.

## Notifications

If `NTFY_TOPIC` is set in your `.env`, agents send push notifications via [ntfy.sh](https://ntfy.sh). Install the ntfy app on your phone or subscribe from your main machine. Failures are sent with high priority.

osascript notifications also fire as a local fallback (silently ignored on headless machines).

You can self-host ntfy and point to it with `NTFY_SERVER=https://ntfy.example.com`.

## Adding an agent

Open Claude Code in the MacPilot directory and describe what you want:

> "Create an agent that summarizes the git log from the past week and runs every Monday at 9 AM"

Any coding agent can read the conventions in `AGENTS.md` (`CLAUDE.md` links to it) and will create the script and its `SKILL.md` in `agents/`, add its schedule line, and wire everything up. Run `./install.sh` to activate it.

## The macpilot command

One command shows what MacPilot is doing and steers it, so you do not have to remember where things live:

```sh
bin/macpilot                 # every job, its last run, and what is waiting for you
bin/macpilot run LABEL       # run a job now, with its schedule line's variables
bin/macpilot logs LABEL      # the end of its log
bin/macpilot inbox           # proposals waiting and the last ones decided
bin/macpilot show NAME       # read a proposal; then approve NAME or reject NAME
bin/macpilot stop            # hold every agent; resume lets them run again
bin/macpilot new NAME        # start your own agent: script, skill and schedule line
bin/macpilot doctor          # check the setup and say what to fix
bin/macpilot reports [LABEL] # the newest reports, or one job's newest in full
bin/macpilot help TOPIC      # a page from docs/, such as polling or drop-folder
```

To type just `macpilot`, link it into a folder on your PATH: `ln -s "$PWD/bin/macpilot" ~/.local/bin/macpilot`.

At a terminal the output is coloured: green is fine, yellow is worth a look, red needs doing. Piped or redirected it is plain text, and `NO_COLOR=1` turns colour off. Each view starts at the top of an empty screen, so you see only the last one; scroll up for what was there before.

`approve` only works when you run it in a terminal, so nothing scheduled can approve a proposal through it. `reject` keeps the file in `done/`, unrun, until log rotation.

## Running manually

```sh
# A job from your schedule, with its line's variables
bin/macpilot run LABEL

# A script directly, with .env defaults
./examples/example.sh

# Override per-run
PROJECT_DIR=~/Developer/OtherApp ./examples/test-xcode-project.sh
```

Agents can be tested from inside a Claude Code session — the model runner starts with a clean environment.

## Headless Mac

MacPilot runs on a dedicated Mac with auto-login and no one at the screen. Set `NTFY_TOPIC` so notifications reach your phone. launchd gives jobs a minimal `PATH`, so the library adds `~/.local/bin`, Homebrew and Xcode's tools. Logs, reports, counters and leftovers in `tmp/` older than 30 days are deleted weekly by the `rotate-logs` schedule line (`MACPILOT_LOG_RETENTION_DAYS` changes that).

## Project structure

```
docs/                   One page and one diagram per feature
examples/               Example agents and their prompts (skills/<name>/SKILL.md)
agents/                 Your own agents and prompts, same shape (gitignored)
bin/macpilot            The command: status, run, inbox, new, doctor, help
lib/
├── macpilot.sh         Shared library (load env, pick runner, run, parse, log, notify)
├── schedule.sh         Turns config/schedule into launchd plists
├── rotate-logs.sh      Log/report cleanup
├── run-approved.sh     Runs the proposals you approved
└── run-dropped.sh      Starts agents from signed files in the drop folder
config/
├── schedule            Every scheduled job — one line per project/schedule (gitignored)
├── sandbox/            Sandbox profiles for the model process
├── .env                Your secrets and project paths (gitignored)
└── goals.md            Improvement goals for the meta-agent
memory/                 Notes every prompt starts with (gitignored, own git history)
ledger/                 Each agent's own notes on what it tried (gitignored)
inbox/                  Proposals waiting (gitignored)
approved/               Proposals approved (gitignored)
done/                   Proposals finished, and requests given up (gitignored)
requests/               Texts an agent has not finished with (gitignored)
logs/                   Execution logs
reports/                Agent output (triage reports, fix plans, etc.)
AGENTS.md               Conventions for anyone, or any agent, changing the code
```

## License

MIT
