# Fish Agent iOS SDK

Voice calls with a [Fish Audio](https://fish.audio) agent in a native iOS app, in Swift: realtime voice over WebRTC, live transcripts, text chat and client tools. It behaves like the [Web and React Native SDKs](https://github.com/fishaudio/fish-agent-sdk): the same session options, events, error codes and end reasons.

```swift
import FishAgent

@StateObject private var conversation = Conversation()

// The session token comes from your backend.
let token = try SessionToken(json: responseBodyFromYourBackend)
try await conversation.startSession(.sessionToken(token))
```

`conversation.status`, `mode` and `messages` are published properties for SwiftUI.

## Install

In Xcode, File › Add Package Dependencies, with `https://github.com/fishaudio/fish-agent-ios.git`. Or in `Package.swift`:

```swift
.package(url: "https://github.com/fishaudio/fish-agent-ios.git", from: "0.1.0"),
```

- **Docs:** [`docs/ios.md`](docs/ios.md)
- **Example app:** [`Example`](Example)
- **Requirements:** iOS 15, Xcode 16.3
- **Android:** [fish-agent-android](https://github.com/fishaudio/fish-agent-android)

It has been checked on an iPhone 12 and a simulator. The docs list what was checked and what is still open.

## Working on it

```sh
swift build
swift test
```

The tests run on the Mac. They include:

- **Conformance fixtures** (`Tests/FishAgentTests/Fixtures`), the test cases every Fish Agent SDK runs. They are written in [fish-agent-sdk](https://github.com/fishaudio/fish-agent-sdk/tree/main/packages/protocol/fixtures) and copied here; do not edit the copy. `scripts/sync-fixtures.sh` replaces it, and a weekly job opens a pull request when the copy is behind.
- **Recordings** (`Tests/FishAgentTests/Recordings`), event sequences from real calls that the transport tests replay.

Comments in the sources that name `packages/…` or `docs/protocol.md` mean files in fish-agent-sdk: the TypeScript SDK this one is ported from, and the protocol it follows.

Releases are described in [`RELEASING.md`](RELEASING.md).

## License

MIT
