# Memory and the ledger

Every prompt starts with a few short notes, so a run does not begin from nothing.

```mermaid
flowchart TD
  user["memory/USER.md: about you, written by you"]
  shared["memory/MEMORY.md: what all agents have learned"]
  ledger["ledger/: one file per agent, what it tried and what happened"]
  prompt["The start of the agent's next prompt"]
  run["The agent runs"]
  decision["You approve or reject what it proposed"]
  dream["The weekly dream agent rewrites MEMORY.md from logs and reports"]
  user --> prompt
  shared --> prompt
  ledger --> prompt
  prompt --> run
  run -- "its script adds a line" --> ledger
  decision -- "the outcome is added" --> ledger
  run -- "logs and reports" --> dream --> shared
```

- **The model never writes these files.** A script does, after checking the size.
- **An agent learns what you decided.** When you approve or reject something it proposed, its ledger gets a line about it.
- **Each file has a size limit**, and the oldest ledger lines drop off first.
- **Every change to `memory/` is saved in its own history**, which you can read with `git -C memory log -p`.
- **They are plain text.** Edit or delete a file to change what an agent remembers.
