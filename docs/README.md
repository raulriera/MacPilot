# How MacPilot works

MacPilot runs small scripts on your Mac at set times or when something happens. Each script gathers what is needed, asks a model to read it, and saves a report. Nothing it produces leaves your Mac unless you approve it.

```mermaid
flowchart TD
  trigger["A trigger: a time, a changed folder, or another agent"]
  script["The agent's script gathers data and holds the secrets"]
  model["A sandboxed model reads the data"]
  report["A report is saved in reports/"]
  ping["A notification, only if there is something to say"]
  inbox["A proposal waits in inbox/ for your yes"]
  trigger --> script --> model --> report --> ping
  script -- "anything outward or permanent" --> inbox
```

## The pages

| Page | What it explains |
|---|---|
| [One run of an agent](agent-run.md) | What happens between the trigger and the notification |
| [Memory and the ledger](memory.md) | How a run learns from earlier runs |
| [The approval queue](approval-queue.md) | How anything outward waits for you |
| [The experiment loop](experiments.md) | How an agent tries changes in a copy and proposes the one that measured best |
| [Polling](polling.md) | How an agent checks often but calls the model rarely |
| [Agents starting agents](starting-agents.md) | How one agent hands work to another |
| [Requests](requests.md) | How a text waits for an agent until it is done with it |
| [The drop folder](drop-folder.md) | How you start an agent from your phone |

## The safety rules behind every page

- **The model is boxed in.** It can write only to `reports/` and `tmp/`, and cannot read your secrets.
- **Secrets stay in the script.** The model never receives a key or a private address.
- **Nothing outward happens alone.** Changes to your files, pushes and messages wait in `inbox/` until you approve them.
- **One file stops everything.** While a file named `STOP` exists, no agent runs.
