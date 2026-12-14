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
- **To pass a text along**, the caller files a [request](requests.md) first; the other agent takes it when it runs.
- **The started job still obeys `STOP`.**
