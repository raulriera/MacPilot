# Agents starting agents

One agent's script can start another job from your schedule, for example a test agent starting a fix-plan agent when tests fail.

```mermaid
flowchart TD
  caller["An agent's script calls start_agent with a job's name"]
  listed{"Is that job in your schedule?"}
  self{"Is it the caller itself?"}
  cap{"Started fewer than 10 times today?"}
  refused["Refused, and the reason is logged"]
  launchd["launchd runs the job now, with its own settings"]
  caller --> listed
  listed -- no --> refused
  listed -- yes --> self
  self -- yes --> refused
  self -- no --> cap
  cap -- no --> refused
  cap -- yes --> launchd
```

- **Only jobs in `config/schedule` can be started.**
- **The daily limit ends circles** of agents that keep starting each other.
- **To pass a text along**, the caller files a request first; the other agent takes it when it runs.
- **The started job still obeys `STOP`.**

<details>
<summary>The detailed flow</summary>

```mermaid
flowchart TD
    caller["An agent's script calls start_agent with a job's label"]
    caller --> scheduled{"Is the label a valid job in config/schedule?"}

    scheduled -- "no, or the file is missing or broken" --> refused["Not started: the reason goes in the caller's log and start_agent returns an error"]
    scheduled -- yes --> itself{"Is it the calling agent itself?"}

    itself -- yes --> refused
    itself -- no --> cap{"Has the job been started fewer times today than the cap? (10 unless changed)"}

    counter[("Today's count for that job, a file in state/")]
    counter -. "read" .-> cap
    cap -- "no, the cap is reached" --> refused
    cap -- yes --> add{"Add one to today's count. Did that work?"}
    add -. "write" .-> counter

    add -- no --> refused
    add -- yes --> launchd{"Ask launchd to run the job now. Did it accept?"}

    launchd -- "no, for example the job is not installed" --> refused
    launchd -- yes --> logged["The caller's log says who started whom, and the caller carries on without waiting"]
    launchd -- yes --> running{"Is the job already running?"}

    running -- yes --> same["No second run: the one under way continues"]
    running -- no --> job["The job starts as its own process, with the label and variables from its schedule line"]

    job --> stop{"Is there a STOP file?"}
    stop -- yes --> quit["It writes a line in its log and exits without doing anything"]
    stop -- no --> work["It does its work"]
    work -. "it may start another agent, which goes through the same checks" .-> caller
```

</details>
