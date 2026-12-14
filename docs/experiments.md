# The experiment loop

Some things can be measured: a score, a size, the result of a simulation. An agent can improve them by trying, the way you would, without touching your files.

```mermaid
flowchart TD
  measure["The script measures a copy of your project"]
  suggest["The model suggests a few small changes"]
  try["The script makes each one in a copy and measures it"]
  ledger["The figures go into the agent's ledger"]
  judge{"The model compares. Is one clearly better?"}
  prove{"The script measures the final file again. Same figures?"}
  inbox["A proposal waits in inbox/ for your yes"]
  nothing["Nothing is proposed"]
  measure --> suggest --> try --> judge
  try --> ledger
  ledger -- "the next run knows" --> suggest
  judge -- no --> nothing
  judge -- yes --> prove
  prove -- no --> nothing
  prove -- yes --> inbox
```

- **The model has ideas, the script has the facts.** The model never measures, edits or calculates. It writes a line of text in a fixed form, and any other line is ignored. That is why a small model on your own Mac will do.
- **It can only pick what was measured.** An answer that names anything else, or two changes, proposes nothing.
- **Your project is never written to.** All work happens in a copy in `tmp/`, which is removed when the run ends.
- **One proposal at a time.** While one waits, nothing new is tried. If you edit the file meanwhile, the agent takes the proposal back and starts from your version.
- **A change is measured once.** The same change gives the same figures, so the agent tries something new each time, until it has no ideas left.
- **It needs a measurement that repeats.** If the same settings give different figures each time, the second measurement fails and nothing is proposed.

`examples/tune.sh` does this for the numbers in a settings file, and comes with a sample to try. See [the approval queue](approval-queue.md) for what happens to a proposal, and [memory and the ledger](memory.md) for what the next run remembers.
