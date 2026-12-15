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

In the app, add a gateway with its URL (any address your phone can reach, such as a Tailscale
Serve URL) and gateway token. If the gateway asks, approve the device on the host with
`openclaw devices approve <requestId>` (the app shows the exact command). Mist then lists the
gateway's agents: pick the ones you want and give each a photo, name, bio and color. Their
OpenClaw identity name and avatar are used as defaults. Add more later from **Add agents** in
the drawer.

Nothing has to be installed on the gateway by hand. After you add agents, **Mist features**
offers to install Mist's skill on them (also in the gateway's settings and on a contact's page).

## Connectors

**Connectors** (in the drawer, Settings, or a gateway's settings) adds capabilities to a gateway
from the phone: quick-add MCP servers (GitHub, Notion, Linear, Home Assistant and more), API keys
for skills that are already installed, plugins and skills from ClawHub, and custom MCP servers.
Each field says what goes in it and links to where you get it. Secrets are written to the
gateway config, which redacts them on read.

Changes need `operator.admin`. The first time, tap **Request admin access** and run the
`openclaw devices approve <requestId>` command the app shows on the gateway host.

## Native components

Agents learn the component format from the `mist-app` skill (`skills/mist-app/SKILL.md`), which
ships inside the app. **Mist features** uploads it to each agent's workspace with
`skills.upload.*` and `skills.install`. That needs admin access (Mist asks for it) and briefly
turns on `skills.install.allowUploadedArchives`, which Mist turns back off afterwards.

Once an agent has the skill, the app adds a `[via mist app]` tag to the messages it sends
(slash commands are left untagged), and the skill tells agents to use components only in
replies to tagged messages. So other channels that share the same conversation never receive
raw component JSON. Agents without the skill get plain, untagged messages.

Debug builds launched with `-componentGallery` render every component type from local
sample data.

## Notifications while Mist is closed

Sideloaded builds can't use Apple push. Mist either stays connected in the background, or
hands replies to the free [Bark](https://bark.day.app) app through the `mist-push` gateway
plugin (`plugins/mist-push/`, published as its own repo because gateways only install plugins
from remote sources). **Mist features** installs and enables the plugin for you.

## Layout

| Path | What |
| --- | --- |
| `Mist/Models` | Gateways, characters, chat state, transcript parsing |
| `Mist/Net` | Gateway WebSocket protocol and device identity |
| `Mist/Views` | Chat UI, contact pages, components (`GenUI.swift`, `Media.swift`), slash commands |
| `skills/mist-app` | OpenClaw skill describing the component format (bundled into the app) |
| `plugins/mist-push` | OpenClaw plugin for Bark notifications (mirrored to its own repo) |
| `Config/` | Build settings; `Local.xcconfig` is per machine and gitignored |
| `Personal/` | Your own seed characters and photos (gitignored) |
| `scripts/` | Repo tooling, such as mirroring a package to its own repo |

This is a monorepo: the iOS app sits at the root, and the gateway-side pieces live beside it in
`skills/` and `plugins/`, each one self-contained. Gateways only install plugins from a remote
source, so a plugin is mirrored to its own repo with its history:

```sh
scripts/sync-package.sh plugins/mist-push git@github.com:jooo-sh/mist-push.git
```

Without a remote, the script writes the split history to a local `split/<name>` branch instead.
Make changes here, not in the mirror; the next sync carries them over. CI does this for
`plugins/mist-push` on every push to `main` that touches it
(`.github/workflows/sync-mist-push.yml`, using the `MIST_PUSH_DEPLOY_KEY` deploy key secret).
