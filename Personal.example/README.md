# Personal folder

Copy this folder to `Personal/` (gitignored) to ship your own starting characters with the app.
XcodeGen adds every file in `Personal/` to the app bundle, and the folder is optional.

- `seed-characters.json`: characters created on first launch (or the first time you add a
  gateway). Each entry is applied once, matched by `agentId`: a character for that agent that
  already exists only gets a missing photo or bio filled in. Omit `agentId` for the gateway's
  default agent.
- Photos: any image file next to it, referenced by `photo`.

Without `Personal/`, the app starts with one character called "Assistant" on the default agent.
