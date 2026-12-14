# Requests

A request is a text one agent leaves for another, such as a question you sent from your phone. It waits in `requests/` and leaves only when the agent it is for has finished with it.

```mermaid
flowchart TD
  filed["An agent files a text in requests/"]
  take["The other agent runs and takes the oldest one"]
  tried{"Tried 3 times already?"}
  aside["Moved to done/, and you get one notification"]
  work["The agent does the work"]
  ok{"Did the work finish?"}
  gone["Removed from requests/"]
  stays["It stays, and the next run tries it again"]
  filed --> take --> tried
  tried -- yes --> aside
  tried -- no --> work --> ok
  ok -- yes --> gone
  ok -- no --> stays --> take
```

- **A failed run loses nothing.** It does not matter whether the model failed, took too long or was stopped halfway.
- **A run held by the daily limit of model calls is not a try.** The text waits until there is room again.
- **One bad text cannot block the others for long.** After three tries it is set aside and the next one gets its turn.
- **In rare cases the work is done twice**, when a run is stopped just after it finished and before it could say so.
