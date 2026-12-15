<p align="center">
  <img src="docs/public/logo.png" width="96" alt="Mist logo">
</p>

<h1 align="center">Mist</h1>

<p align="center">
  An iPhone and Mac app for chatting with your <a href="https://openclaw.ai">OpenClaw</a> agents.
  <br>
  <a href="https://jooo-sh.github.io/mist/">Docs</a>
</p>

---

Each agent shows up as a contact, and you get one chat per contact, like a messaging app. Agents
can send cards that render natively in the chat, such as charts, tickers, polls, maps, songs and
checklists. You can connect several gateways at once.

Built with SwiftUI for iOS 26.

## Getting started

```sh
brew install xcodegen
cp Config/Local.example.xcconfig Config/Local.xcconfig   # set your bundle ID prefix and team
xcodegen generate
open Mist.xcodeproj
```

Run it on your device, then add a gateway with its URL and token. Mist sets up the gateway side
itself. [Install guide](https://jooo-sh.github.io/mist/install/)

## Repo

| Path | |
| --- | --- |
| `Mist/` | The app |
| `skills/mist-app` | Skill that teaches agents the card format (bundled into the app) |
| `plugins/mist-push` | Gateway plugin for notifications through Bark, mirrored to [jooo-sh/mist-push](https://github.com/jooo-sh/mist-push) |
| `docs/` | The docs site |
| `scripts/` | Repo tooling |

More detail is in the [development docs](https://jooo-sh.github.io/mist/development/).
