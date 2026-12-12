# The drop folder

Start an agent from your phone with no server: a Shortcut saves a small signed file into an iCloud Drive folder, and your Mac picks it up.

```mermaid
flowchart TD
  phone["Your iPhone: a Shortcut signs your question with a secret key"]
  cloud["iCloud Drive folder (not trusted)"]
  mac["Your Mac notices the new file"]
  check{"Signed with your key, recent, never used, for an allowed agent?"}
  rejected["Moved aside, reason logged"]
  agent["The agent is started and takes your question"]
  model["A sandboxed model answers"]
  answer["Answer saved, and a notification sent to your phone"]
  phone --> cloud --> mac --> check
  check -- no --> rejected
  check -- yes --> agent --> model --> answer
```

- **The secret key never reaches iCloud.** It lives in a file on the phone and in `config/.env` on the Mac.
- **A file can only start an agent you put on a list**, and can only hand it a short text. The text is never run as a command.
- **A file works once**, and only for 15 minutes after it was signed.
- **It cannot approve a proposal.**

## What it does not protect against

- Your question sits in iCloud as plain text, including in Recently Deleted.
- Someone with your iCloud login can block a file or delay it by up to 15 minutes. They cannot forge or reuse one.
- Anyone who gets the secret key from the phone or the Mac can sign files.

Setup, including the Shortcut's steps, is in the [README](../README.md).

<details>
<summary>The detailed flow</summary>

```mermaid
flowchart TD
  subgraph phone["Your iPhone (trusted)"]
    key["Secret key, in a file kept only on the iPhone"]
    shortcut["Shortcut: you type a question"]
    sign["Signs the agent's name, the time and the question"]
    key --> sign
    shortcut --> sign
  end

  subgraph cloud["NOT TRUSTED: someone with your iCloud login can read, add, change and delete everything here"]
    folder["iCloud Drive folder: a signed file, readable as plain text"]
  end

  subgraph mac["Your Mac (trusted)"]
    watch["launchd notices that the folder changed"]
    stop{"Is the STOP file there?"}
    held["Nothing is touched; files stay in the folder"]
    setup{"Good secret, and a safe, readable folder?"}
    off["Feature is off: files stay, one notification a day"]

    subgraph checks["lib/run-dropped.sh checks each file, in this order"]
      c1{"1. Name is a signature, a normal file, 4 KB or less?"}
      c2{"2. Plain text?"}
      c3{"3. Signature matches the secret?"}
      c4{"4. Agent is on your allow-list and in the schedule?"}
      c5{"5. Signed in the last 15 minutes?"}
      c6{"6. Fewer than 10 accepted today?"}
      c7{"7. Signature never used before?"}
      c1 -- yes --> c2 -- yes --> c3 -- yes --> c4 -- yes --> c5 -- yes --> c6 -- yes --> c7
    end

    rejected["Moved to done/ as .rejected; reason logged, one notification a day"]
    requests["Question waits in requests/ask/ (the model cannot write here)"]
    start["File removed, then start_agent asks launchd to run ask (at most 10 starts a day)"]
    sweep["ask also runs twice an hour, for questions that arrived while it was busy"]
    ask["ask agent takes the oldest question, until none is left"]

    subgraph box["Sandbox"]
      model["Model answers; it cannot read the secret or file a request"]
    end

    report["Answer saved in reports/"]
  end

  notice["Notification on your iPhone with the first lines of the answer"]

  sign -- "saves the file" --> folder
  folder -- "iCloud syncs it" --> watch
  watch --> stop
  stop -- yes --> held
  stop -- no --> setup
  setup -- no --> off
  setup -- yes --> c1
  c1 -- no --> rejected
  c2 -- no --> rejected
  c3 -- no --> rejected
  c4 -- no --> rejected
  c5 -- no --> rejected
  c6 -- no --> rejected
  c7 -- no --> rejected
  c7 -- yes --> requests
  requests --> start
  start --> ask
  sweep --> ask
  ask --> model
  model --> report
  model --> notice

  classDef danger fill:#fde2e2,stroke:#c0392b,color:#000
  class folder,rejected danger
  style cloud stroke:#c0392b,stroke-width:3px,stroke-dasharray:6 4
```

</details>
