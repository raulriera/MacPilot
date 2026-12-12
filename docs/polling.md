# Polling

To react to the outside world without running a server, an agent looks often and calls the model only when something changed. Looking costs almost nothing.

```mermaid
flowchart TD
  timer["Every few minutes"]
  look["The script fetches the page or runs the command"]
  same{"Same as the last finished run?"}
  stop["Stop: no model call"]
  model["The model reads what is new"]
  ok{"Did the work finish?"}
  save["Remember this version"]
  retry["Remember nothing, so the next look tries again"]
  timer --> look --> same
  same -- yes --> stop
  same -- no --> model --> ok
  ok -- yes --> save
  ok -- no --> retry
```

- **How it knows.** Most servers send a version tag with a page; the script sends it back and the server answers "not modified". Without a tag, the script compares a checksum of the page.
- **Where a fetch is defined.** In the agent's own script, one line: `fetch_changed NAME URL`. For a command's output, such as `gh` or `git`, the script uses `seen_before`.
- **A failed fetch is never treated as "unchanged".**
- **The address is never written to a log**, because it can be a secret.
