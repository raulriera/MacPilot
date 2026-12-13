# One run of an agent

An agent is three plain files: a script, a prompt (called a skill), and one line in `config/schedule`.

```mermaid
flowchart TD
  start["launchd starts the script"]
  stop{"Is there a STOP file?"}
  quit["Exit without doing anything"]
  gather["The script fetches data, using its own secrets"]
  new{"Anything new since the last run?"}
  skip["Exit quietly, no model call"]
  cap{"Has the day's limit of model calls been reached?"}
  held["Logged, and one notification for the whole day"]
  model["The model reads the skill, the notes and the data, inside the sandbox"]
  quiet{"Does the answer say there is nothing to report?"}
  log["Written to the log only"]
  ping["Report saved and a notification sent"]
  start --> stop
  stop -- yes --> quit
  stop -- no --> gather --> new
  new -- no --> skip
  new -- yes --> cap
  cap -- yes --> held
  cap -- no --> model --> quiet
  quiet -- yes --> log
  quiet -- no --> ping
```

- **The model can be any command-line model.** Claude is the default; `MACPILOT_RUNNER` picks another.
- **The model starts with a clean environment.** Nothing from `config/.env` reaches it.
- **Notifications are capped** at five a day across all agents, so a broken agent cannot flood your phone.
- **Model calls are capped** at twenty a day across all agents, so a busy schedule cannot use up your model's quota. `MACPILOT_RUN_CAP` changes the number.
- **Not every agent checks for something new.** A weekly summary runs whether or not anything changed.
