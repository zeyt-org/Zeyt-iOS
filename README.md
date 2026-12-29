<div align="center">

<img src=".github/icon.svg" width="96" alt="">

# Zeyt for iPhone

The iPhone app of the [Zeyt](https://zeyt.org) messenger, in Swift.

<a href="LICENSE"><img src="https://img.shields.io/badge/licence-AGPL--3.0-0969da?style=flat-square" alt="Licence: AGPL-3.0"></a>
<a href="project.yml"><img src="https://img.shields.io/badge/iOS-16.4+-0969da?style=flat-square" alt="iOS 16.4 or later"></a>
<a href="PairxChat"><img src="https://img.shields.io/badge/Swift-SwiftUI,_UIKit-0969da?style=flat-square" alt="Swift: SwiftUI, UIKit"></a>

[Build](#build) · [What's inside](#whats-inside) · [Security](#security) · [Contributing](#contributing) · [Licence](#licence)

</div>

<div align="center">
<img src=".github/screens.png" width="830" alt="Four screens of the app: the list of chats, a group, a call and a community">
</div>

## Build

You need a Mac on Apple silicon with Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and
[Rust](https://rustup.rs).

```sh
git clone --recurse-submodules https://github.com/zeyt-org/Zeyt-iOS.git
cd Zeyt-iOS
xcodegen generate      # builds the Rust libraries and libvpx too; slow the first time
open Pairx.xcodeproj
```

The first time, Xcode also downloads the Swift packages. That can take ten minutes or more.

- **In the Simulator** the app runs without signing. **Take a look** on the first screen of a debug build opens a demonstration
  with made-up data and no network. An unsigned build may first say that it could not restore the session: that is expected.
- **On an iPhone**, set your `DEVELOPMENT_TEAM` in `project.yml` and replace `org.example.zeyt` everywhere with an identifier
  of your own. Calls and messages that arrive while the app is closed need push notifications, which only work in our own
  builds.
- **Tests:** `swift test --package-path PairxChat`.

`Pairx` in the code is the app's former name.

## What's inside

| Folder | What it holds |
| --- | --- |
| [`App`](App) | the app's entry point and icon |
| [`PairxChat/Sources/Core`](PairxChat/Sources/Core) | data, network, synchronisation |
| [`PairxChat/Sources/UI`](PairxChat/Sources/UI) | screens |
| [`PairxApps`](PairxApps) | what opens mini apps in chats; the apps themselves are not here |
| [`Notifications`](Notifications), [`Share`](Share), [`Broadcast`](Broadcast), [`Files`](Files) | extensions |
| [`StickerVideo`](StickerVideo) | video stickers |
| [`ZeytCrypto`](ZeytCrypto) | the Swift package of libzeyt |
| [`libzeyt`](https://github.com/zeyt-org/libzeyt), [`isomorph`](https://github.com/zeyt-org/isomorph) | cryptography and the engine of the file storage, in Rust, as submodules |
| [`assets`](assets) | animations, stickers, emoji data |

## Security

Calls are end-to-end encrypted. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Contributing

Bug reports, ideas and fixes are welcome: [CONTRIBUTING.md](CONTRIBUTING.md) says how. Before we accept your first pull request,
we ask you to agree to a short [agreement](CLA.md). Your code stays yours.

## The Zeyt repositories

| Repository | What it is | Licence |
| --- | --- | --- |
| **Zeyt-iOS** (this one) | the app for iPhone | AGPL-3.0 |
| [isomorph](https://github.com/zeyt-org/isomorph) | the engine of Files, the encrypted storage | AGPL-3.0 |
| [libzeyt](https://github.com/zeyt-org/libzeyt) | the cryptography | Apache-2.0 |

The server is not published. Each repository is a copy of what we build the apps from, updated with releases.

## Licence

[GNU AGPL, version 3](LICENSE). Other people's work is listed in [THIRD_PARTY.txt](THIRD_PARTY.txt). The names Zeyt and Pairx,
the logos, icons, and the animations and stickers that draw them are not covered by the licence: a build you give to others
needs its own name and icon.
