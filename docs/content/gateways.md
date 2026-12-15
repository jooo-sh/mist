---
title: Connect a gateway
description: Add a gateway and choose which agents to talk to.
---

Add a gateway with its URL and token. The URL can be anything your phone can reach. Tailscale Serve works well (something like `wss://gateway.your-tailnet.ts.net`) because the gateway stays off the public internet. Tokens are stored in the Keychain.

The first time you connect, the gateway will probably want to approve the device. Mist shows a command to run on the gateway host:

```sh
openclaw devices approve <requestId>
```

## Agents

Once you're connected, Mist lists the gateway's agents. Pick the ones you want and set a photo, name, bio and color for each. It starts with the agent's OpenClaw name and avatar.

These contacts only exist in Mist. Changing one doesn't touch the agent on the gateway.

To add more later, use Add agents in the drawer.

## Mist features

After you add agents, Mist asks whether to install its skill on them. You can also do this later from the gateway's settings or a contact's page, under Mist features. Without the skill, agents reply in plain text. [More on the skill](/agent-skill/).

## More than one gateway

Add more under Settings → Gateways. Every contact belongs to one gateway, but the drawer shows all of them together.
