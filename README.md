# Mist

A native iOS chat client for [OpenClaw](https://openclaw.ai) gateways, built like a messaging
app. Each agent you talk to is a character with a contact page. Agents can reply with native
components: charts, tickers, polls, songs, maps, checklists and more.

- SwiftUI, iOS 26+, Liquid Glass
- Several gateways and characters; each character can point at its own OpenClaw agent
- Streaming replies, tapback reactions, slash commands with search, attachments
- Agent-generated native UI through fenced `mist-ui` JSON blocks

## Setup

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
2. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and set your bundle ID
   prefix and signing team.
3. Optional: copy `Personal.example/` to `Personal/` to ship your own starting characters and
   avatars (see the README inside it).
4. `xcodegen generate`, then open `Mist.xcodeproj` and run.

In the app, add a gateway with its URL (for example a Tailscale Serve URL) and gateway token.
If the gateway asks, approve the device on the host with `openclaw devices approve <requestId>`
(the app shows the exact command). Mist then lists the gateway's agents: pick the ones you want
and give each a photo, name, bio and color. Their OpenClaw identity name and avatar are used as
defaults. Add more later from **Add agents** in the drawer.

## Connectors

**Connectors** (in the drawer, Settings, or a gateway's settings) adds capabilities to a gateway
from the phone: quick-add MCP servers (GitHub, Notion, Linear, Home Assistant and more), API keys
for skills that are already installed, plugins and skills from ClawHub, and custom MCP servers.
Each field says what goes in it and links to where you get it. Secrets are written to the
gateway config, which redacts them on read.

Changes need `operator.admin`. The first time, tap **Request admin access** and run the
`openclaw devices approve <requestId>` command the app shows on the gateway host.

## Native components

Install the skill in `agent/mist-app/` on your OpenClaw host so agents know the component format:

```sh
scp -r agent/mist-app <host>:~/.openclaw/skills/
```

The app adds a `[via mist app]` tag to the messages it sends (slash commands are left
untagged), and the skill tells agents to use components only in replies to tagged messages.
So channels that share the same conversation, such as Telegram, never receive raw component
JSON.

Debug builds launched with `-componentGallery` render every component type from local
sample data.

## Layout

| Path | What |
| --- | --- |
| `Mist/Models` | Gateways, characters, chat state, transcript parsing |
| `Mist/Net` | Gateway WebSocket protocol and device identity |
| `Mist/Views` | Chat UI, contact pages, components (`GenUI.swift`, `Media.swift`), slash commands |
| `agent/mist-app` | OpenClaw skill describing the component format |
| `Config/` | Build settings; `Local.xcconfig` is per machine and gitignored |
| `Personal/` | Your own seed characters and photos (gitignored) |
