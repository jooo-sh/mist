---
title: Install
description: Build it in Xcode and run it on your phone or Mac.
---

You'll need:

- Xcode 26 or later
- A device on iOS 26 (or just your Mac)
- An Apple ID to sign with. A free one is fine, but the app stops opening after 7 days and you have to reinstall it.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Build

```sh
brew install xcodegen
cp Config/Local.example.xcconfig Config/Local.xcconfig
```

Open `Config/Local.xcconfig` and fill in your bundle ID prefix and team. Then:

```sh
xcodegen generate
open Mist.xcodeproj
```

Pick your device and hit Run.

The Xcode project is generated and gitignored, so run `xcodegen generate` again whenever files are added or removed.

## Your own starting contacts

If you want the app to come with your own contacts and photos, copy `Personal.example/` to `Personal/` and follow its README. `Personal/` is gitignored.

## Mac

Choose My Mac as the destination. It's a Mac Catalyst build, and the drawer turns into a sidebar when the window is wide enough.
