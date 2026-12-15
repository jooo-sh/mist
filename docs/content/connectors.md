---
title: Connectors
description: Add MCP servers, keys, plugins and skills to a gateway.
---

Connectors lets you add things to a gateway from the app instead of editing its config. Open it from the drawer, Settings or a gateway's settings.

You can add:

- MCP servers from a list (GitHub, Notion, Linear, Home Assistant and others), or your own
- API keys for skills you already have
- Plugins and skills from ClawHub

Each field links to where you get the value. Secrets go into the gateway config, which hides them when read back.

## Admin access

Changing the gateway config needs the `operator.admin` scope. The first time, tap Request admin access and run the command it gives you on the gateway host:

```sh
openclaw devices approve <requestId>
```

You only need to do this once per gateway.
