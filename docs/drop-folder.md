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
  failed["Your question stays in line for the next run"]
  answer["Answer saved, and a notification sent to your phone"]
  phone --> cloud --> mac --> check
  check -- no --> rejected
  check -- yes --> agent --> model --> answer
  model -- "the run failed" --> failed --> agent
```

- **The secret key never reaches iCloud.** It lives in a file on the phone and in `config/.env` on the Mac.
- **A file can only start an agent you put on a list**, and can only hand it a short text. The text is never run as a command.
- **A file works once**, and only for 15 minutes after it was signed.
- **A failed run does not lose your question.** The next run asks it again, up to three times, and then you are told ([how that works](requests.md)).
- **It cannot approve a proposal.**

## What it does not protect against

- Your question sits in iCloud as plain text, including in Recently Deleted.
- Someone with your iCloud login can block a file or delay it by up to 15 minutes. They cannot forge or reuse one.
- Anyone who gets the secret key from the phone or the Mac can sign files.

Setup, including the Shortcut's steps, is in the [README](../README.md).
