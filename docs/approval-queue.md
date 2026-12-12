# The approval queue

An agent never changes your files, pushes code or sends a message by itself. It writes down what it wants to do and stops.

```mermaid
flowchart TD
  agent["An agent's script wants to do something outward"]
  inbox["It writes a small script into inbox/"]
  you{"You read it"}
  deleted["You delete it: nothing happens"]
  approved["You move it to approved/"]
  runner["The runner runs it once"]
  done["It is filed in done/, marked if it failed"]
  agent --> inbox --> you
  you -- no --> deleted
  you -- yes --> approved --> runner --> done
```

- **Only a script can propose.** The sandbox stops the model from writing to `inbox/`, `approved/` or `done/`.
- **Only you can approve**, by moving the file on the Mac. No agent and no file from your phone can do it.
- **A proposal checks that nothing changed** since it was written before it applies anything.
