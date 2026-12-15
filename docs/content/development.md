---
title: Development
description: Repo layout and working on the docs.
---

The app is at the root of the repo. The gateway pieces live next to it in `skills/` and `plugins/`.

| Path | |
| --- | --- |
| `Mist/Models` | Gateways, contacts, chat state, transcript parsing |
| `Mist/Net` | Gateway WebSocket protocol, device identity |
| `Mist/Views` | UI. Cards are in `GenUI.swift` and `Media.swift`. |
| `skills/mist-app` | The skill, bundled into the app |
| `plugins/mist-push` | Bark plugin, mirrored to its own repo |
| `Config/` | Build settings |
| `Personal/` | Your own starting contacts (gitignored) |
| `scripts/` | Repo tooling |
| `docs/` | This site |

New screens should use the components in `Mist/Views/Kit.swift` rather than stock SwiftUI forms, toggles and menus, which look wrong on the Mac.

## The plugin mirror

`plugins/mist-push` gets copied, with its history, to its own repo:

```sh
scripts/sync-package.sh plugins/mist-push git@github.com:jooo-sh/mist-push.git
```

Without a remote it writes to a local `split/<name>` branch. CI runs this whenever `main` changes the plugin (`.github/workflows/sync-mist-push.yml`, with the `MIST_PUSH_DEPLOY_KEY` secret), so edit the plugin here and not in the mirror.

## Docs

This site is a small Next.js app in `docs/`.

```sh
cd docs
pnpm install
pnpm dev
```

Pages are Markdown files in `docs/content/`. To add one, create the file with a `title` and `description` at the top, then add its name to `NAV` in `docs/lib/docs.ts`.

```md
---
title: My page
description: Shown under the title.
---
```

Pushing changes under `docs/` to `main` deploys the site to GitHub Pages (`.github/workflows/docs.yml`).
