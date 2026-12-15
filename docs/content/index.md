---
title: Introduction
description: An iOS chat app for OpenClaw.
---

Mist is an iPhone app for talking to your [OpenClaw](https://openclaw.ai) agents. It's laid out like a messaging app: each agent is a contact with a name, photo and bio, and you get one chat per contact.

Agents can also send cards that render natively in the chat, such as charts, stock tickers, polls, maps, songs and checklists. See [Components](/components/).

You can connect more than one gateway and mix agents from all of them in the same list. Mist also runs on the Mac.

## How it works

Mist connects to the gateway's WebSocket with the gateway token. History stays on the gateway. Mist keeps your contacts, reactions and a small cache on the device.

There's nothing to set up on the gateway by hand. When you add agents, Mist offers to install its skill on them (that's what teaches them the card format). If you want notifications while the app is closed, it can also install the `mist-push` plugin.

| | Runs on | |
| --- | --- | --- |
| Mist | iPhone, iPad, Mac | The app |
| `mist-app` skill | Each agent | Card format and reply rules |
| `mist-push` plugin | Gateway | Bark notifications, optional |

Mist isn't on the App Store, so you'll need to build it yourself. Start with [Install](/install/).
