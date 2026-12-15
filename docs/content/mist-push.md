---
title: mist-push
description: Gateway plugin that forwards replies to Bark.
---

`mist-push` sends replies to [Bark](https://bark.day.app) while Mist is closed. Turning on Bark in the app installs it, so you usually won't need this page.

It watches for finished agent runs. Mist pings the plugin while it's open, and the plugin only sends a notification when it hasn't heard from the app recently. Notifications are AES-256-CBC encrypted, use the contact's photo as the icon, and open the chat when tapped.

## Installing by hand

Gateways only install plugins from a remote source, so the plugin is mirrored to [jooo-sh/mist-push](https://github.com/jooo-sh/mist-push).

```sh
openclaw plugins install git:github.com/jooo-sh/mist-push
```

It needs conversation access to read replies:

```json
{
  "plugins": {
    "entries": {
      "mist-push": { "enabled": true, "hooks": { "allowConversationAccess": true } }
    }
  }
}
```

## Config

| Key | |
| --- | --- |
| `skipChannels` | Channels to never forward, e.g. `["telegram"]` if Telegram already notifies you |

## Routes

| Route | Auth | |
| --- | --- | --- |
| `POST /mist/push/register` | gateway token | Add or remove a phone |
| `POST /mist/push/presence` | gateway token | `{ deviceId, foreground }` |
| `POST /mist/push/test` | gateway token | Send a test |
| `GET /mist/push/avatar/<hash>.png` | none | Contact photos for the icon |

State is kept in `~/.openclaw/mist-push/`.
