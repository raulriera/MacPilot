# The approval queue

An agent never changes your files, pushes code or sends a message by itself. It writes down what it wants to do and stops.

```mermaid
flowchart TD
  agent["An agent's script wants to do something outward"]
  inbox["It writes a small script into inbox/"]
  you{"You read it"}
  rejected["You reject it: nothing runs"]
  approved["You approve it: it moves to approved/"]
  runner["The runner runs it once"]
  done["It is filed in done/, marked rejected or failed if it was"]
  ledger["The outcome goes into the agent's ledger"]
  agent --> inbox --> you
  you -- no --> rejected --> done
  you -- yes --> approved --> runner --> done
  done --> ledger
  ledger -- "its next run knows" --> agent
```

- **Four commands are all you need.** `macpilot inbox` lists what waits, and `macpilot show NAME`, `macpilot approve NAME` and `macpilot reject NAME` act on one. Moving the file to `approved/`, or deleting it, works too.
- **The agent learns what you decided.** One line in its [ledger](memory.md) says the proposal was applied, failed or was rejected, so it knows not to ask for the same thing again.
- **You see it too.** `macpilot` shows the last decisions under "Decided". A report is written before you decide, so it can still say that a proposal is waiting.
- **Only a script can propose.** The sandbox stops the model from writing to `inbox/`, `approved/` or `done/`.
- **Only you can approve**, on the Mac. No agent and no file from your phone can do it.
- **A proposal checks that nothing changed** before it puts a file in place, and it shows you the lines that would change.
- **An agent can take its own proposal back** while it waits, when the file it would change has changed. It is filed in `done/`, marked withdrawn.
