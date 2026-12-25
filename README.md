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
.package(url: "https://github.com/fishaudio/fish-agent-ios.git", from: "1.0.0"),
```

- **Docs:** [`docs/ios.md`](docs/ios.md)
- **Example app:** [`Example`](Example)
- **Requirements:** iOS 15, macOS 12, tvOS 17 or visionOS 26; Xcode 16.3 (visionOS needs Xcode 26)
- **Android:** [fish-agent-android](https://github.com/fishaudio/fish-agent-android)

It has been checked on an iPhone 12 and a simulator. On macOS, tvOS and visionOS it is built and its tests run on the Mac, but no call has been checked on those devices. [`Example/README.md`](Example/README.md) lists what was checked.

## Working on it

```sh
swift build
swift test
```

The tests run on the Mac. They include:

- **Conformance fixtures** (`Tests/FishAgentTests/Fixtures`), the test cases every Fish Agent SDK runs. They are written in [fish-agent-sdk](https://github.com/fishaudio/fish-agent-sdk/tree/main/packages/protocol/fixtures) and copied here; do not edit the copy. `scripts/sync-fixtures.sh` replaces it, and a weekly job opens a pull request when the copy is behind.
- **Recordings** (`Tests/FishAgentTests/Recordings`), event sequences from real calls that the transport tests replay.

**The public API is frozen at 1.0.0.** Renaming or removing anything an app can see needs a major version. These rules keep additions from breaking apps too:

- **A set that will grow is not an enum.** A new case breaks every `switch` in an app that listed the cases, and the compiler does not ask for a `default`. End reasons, error codes, error stages, tool sources and audio routes are structs with static members and a `rawValue`. `ConversationStatus`, `AgentMode` and `MessageRole` are enums because they are closed: no minor release adds a case.
- **Events are a class and its subclasses**, not an enum, for the same reason. An app matches with `case let event as ConversationEvent.Message` and has to write a `default`.
- **Types only the SDK makes have no public initializer**: events, messages, transcript segments, errors. A session token is made from JSON and shows only its session ID.
- **Something that may change is behind `@_spi(Experimental)`**, so an app has to ask for it by name (`origin` today).
- **LiveKit is imported in two files only**, `LiveKitRoomAdapter.swift` and `AppleEnvironment.swift`, and none of its types is public.

`PublicAPITests` uses the API the way an app does and stops compiling when a name changes; `SourceLayoutTests` holds the last rule. From the first release on, CI also runs `swift package diagnose-api-breaking-changes` against the latest tag.

`RealRoomTests` runs a `Conversation` on LiveKit's real room, without a backend. The other tests use a fake room.

Comments in the sources that name `packages/…` or `docs/protocol.md` mean files in fish-agent-sdk: the TypeScript SDK this one is ported from, and the protocol it follows.

Releases are described in [`RELEASING.md`](RELEASING.md).

## License

MIT
