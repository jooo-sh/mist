---
title: The Mist skill
description: What the skill does and how Mist installs it.
---

The `mist-app` skill tells an agent how Mist shows replies and how to send cards. The skill file is bundled with the app, so there's nothing to download.

## Installing

Open Mist features (from a gateway's settings or a contact's page) and choose the agents. Mist needs [admin access](/connectors/#admin-access) for this.

Gateways don't accept uploaded skills by default, so Mist turns on `skills.install.allowUploadedArchives`, uploads and installs the skill, then turns the setting off again.

If you update the app, run Mist features again to get the latest version of the skill.

## The `[via mist app]` tag

Your chat with an agent might be shared with other channels, like Telegram or the web UI. Card JSON would look like garbage there.

So once an agent has the skill, Mist starts every message with `[via mist app]`, and the skill tells the agent to only send cards when it sees that tag. Slash commands don't get the tag. Agents without the skill get your messages as you typed them.

## Reply format

- A blank line starts a new bubble, so short paragraphs work best.
- `[[react:😂]]` anywhere in a reply reacts to the user's message.
- `[[tts:text]]...[[/tts:text]]` sends a voice note, if the gateway has TTS. Put the whole reply inside it, because OpenClaw saves TTS replies as audio only.
- A link on its own line becomes a preview. Music and video links become players.

For cards, see [Components](/components/).

The skill's source is `skills/mist-app/SKILL.md`. Keep it in sync with what `Mist/Views/GenUI.swift` can actually render.
