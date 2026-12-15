---
title: Notifications
description: Getting replies when the app isn't open.
---

When Mist is open, replies in other chats show up as a banner at the top of the screen.

When it's in the background, it's trickier. Apps installed from Xcode can't use Apple's push service, so Mist has two workarounds. Both are under Settings → Notifications.

## Stay connected in background

This is on by default. Mist plays silent audio so iOS keeps it running, which keeps the connection to the gateway open. It doesn't interrupt music or podcasts.

It costs some battery, and iOS can still kill the app eventually.

## Bark

[Bark](https://bark.day.app) is a free app that receives notifications from a server. With Bark turned on, the gateway sends each reply to Bark whenever Mist isn't open. This keeps working after iOS kills Mist.

1. Install Bark and open it once.
2. Turn on Bark in Mist. It installs the [mist-push](/mist-push/) plugin on the gateway, which needs [admin access](/connectors/#admin-access).
3. Send a test notification.

Notifications are encrypted before they leave the gateway. Tapping one opens that chat. If Bark is on, Mist doesn't also send its own notification.
