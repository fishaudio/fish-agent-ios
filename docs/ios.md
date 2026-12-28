# iOS SDK

The iOS SDK adds voice calls with a Fish Audio agent to a native iOS app, in Swift. It behaves like the [Web SDK](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/README.md) and the [React Native SDK](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/react-native.md): the same options, events, error codes and end reasons. On top of the call it handles the microphone permission and audio routing (loudspeaker, receiver, headsets).

It has no UI. You build the screen; the SDK gives you the state to show.

> **Status.** Calls, the microphone, audio routes, reconnection, and calls in the background and with the screen locked were checked on an iPhone 12. Headsets, phone-call interruptions and moving between Wi-Fi and cellular have not been checked yet.

## Requirements

- **iOS 15 or later.** The same package also runs on **macOS 12**, **tvOS 17** and **visionOS 26** or later (see [Other Apple platforms](#other-apple-platforms)).
- **Xcode 16.3 or later.** The SDK is built on LiveKit's Swift SDK, which needs Swift 6.1 tools.
- **Your own backend** to create session tokens, or a public agent (see [Starting a session](#starting-a-session)). Do not ship an API key inside an app.
- **Tested with** LiveKit's Swift SDK 2.19.0 on an iPhone 12 with iOS 26.6 and an iPhone 16 simulator with iOS 18.5. Other versions may work but are untested.

## Install

Add the package in Xcode (File › Add Package Dependencies) with the repository's URL, or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/fishaudio/fish-agent-ios.git", from: "1.1.0"),
],
targets: [
    .target(name: "YourApp", dependencies: [.product(name: "FishAgent", package: "fish-agent-ios")]),
]
```

Add two things to the app's `Info.plist`:

- `NSMicrophoneUsageDescription`, the sentence iOS shows when it asks for the microphone. iOS ends an app that uses the microphone without it.
- The `audio` background mode (`UIBackgroundModes`), so a call continues in the background and with the screen locked.

### Other Apple platforms

The API is the same on every platform. What differs is the `Info.plist` and the audio:

- **macOS:** `NSMicrophoneUsageDescription`. A sandboxed app also needs the `com.apple.security.device.audio-input` and `com.apple.security.network.client` entitlements. macOS has no audio session: the SDK leaves the output to the system.
- **tvOS:** `NSMicrophoneUsageDescription`. The microphone comes from a connected iPhone or iPad (Continuity) or a headset.
- **visionOS:** `NSMicrophoneUsageDescription`. visionOS 26 is the lowest version LiveKit's Swift SDK builds for.

`setAudioOutput` and `ConversationOptions.audioOutput` change the output only on an iPhone or iPad. Elsewhere the route is recorded in `audioOutput` and the system chooses the output. On tvOS and visionOS, `activeAudioOutput` still says where the call plays (`hdmi` on an Apple TV, for one), `availableAudioOutputs` is empty, and a call is held during an interruption as on iOS; the SDK also puts the audio session's category back after a call. macOS has no audio session: there `activeAudioOutput` is `nil` and a call is never held.

No call has been checked yet on a Mac, an Apple TV or a Vision Pro: the SDK is built for them and its tests run on the Mac.

## Starting a session

An app starts a call in one of two ways, the same two the Web SDK offers.

### From your backend (recommended)

The app asks your backend for a session token when the user starts a call. The backend calls `POST /v1/agent/sessions` with your API key and returns the response as is. [Authenticated sessions](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/authentication.md) has backend examples in Node and Python. The same endpoint serves web and mobile.

Pass the response body to the SDK without picking fields out of it:

```swift
let token = try SessionToken(json: responseBody)
try await conversation.startSession(.sessionToken(token))
```

On a phone, `localhost` is the phone, not your computer: use your computer's LAN address during development. iOS also blocks plain `http://` unless the app allows it (`NSAllowsLocalNetworking` covers the local network). Serve the token endpoint over HTTPS in production.

### Public agent

An agent with public access enabled takes sessions without a key or a backend. Pass its ID:

```swift
try await conversation.startSession(.agentId("your-agent-id"))
```

If the agent has **Restrict origins** on, the server checks the request's `Origin` against the agent's allowed origins. An app sends none, so pass one that is on the list:

```swift
@_spi(Experimental) import FishAgent

try await conversation.startSession(.agentId("your-agent-id")) {
    $0.origin = "https://www.example.com"
}
```

Without it, a restricted agent answers `origin_forbidden`.

> **Experimental.** The `origin` option may change or be removed in a minor release: a dedicated way for apps to identify themselves may replace it. It is only visible to a file that imports the SDK as `@_spi(Experimental) import FishAgent`.

Anyone with the agent ID can start sessions, billed to the agent's owner. For a production app, especially one with signed-in users, prefer your backend: it decides who gets a token and can pass `end_user_id`. [React Native SDK](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/react-native.md#public-agent) says more about what a public agent exposes; all of it applies here.

## Quick start

```swift
import FishAgent
import SwiftUI

struct CallView: View {
    @StateObject private var conversation = Conversation()

    var body: some View {
        VStack {
            Text(conversation.status.rawValue)
            ForEach(conversation.messages) { message in
                Text(message.text)
            }
            Button("Start call") {
                Task {
                    do {
                        let token = try SessionToken(json: try await fetchTokenFromYourBackend())
                        try await conversation.startSession(.sessionToken(token))
                    } catch is CancellationError {
                        // The user hung up while the call was starting.
                    } catch let error as FishAgentError {
                        showError(error.code.rawValue, error.message)
                    }
                }
            }
            Button("Hang up") {
                Task { try? await conversation.endSession() }
            }
        }
    }
}
```

`startSession` asks for the microphone permission if the user has not been asked yet. The example app in [`Example`](../Example) is one screen that does all of this.

## `Conversation`

One object for the app's calls, an `ObservableObject` on the main actor. It can make any number of calls, one at a time.

```swift
Conversation(defaults: SessionOptions = .init(), options: ConversationOptions = .init())
```

| Member | |
|---|---|
| `status: ConversationStatus` | `idle` before the first call and after a failed start. Stays `ended` after a call until the next one starts. |
| `mode: AgentMode` | What the agent is doing. |
| `micMuted: Bool` | |
| `audioOutput: AudioOutputRoute` | The route that was asked for, not the device audio is playing on. |
| `activeAudioOutput: AudioOutputRoute?`, `availableAudioOutputs: [AudioOutputRoute]` | Where the call plays right now, and where it can. See [Where the agent plays](#where-the-agent-plays). |
| `onHold: Bool` | The call is held during an interruption. See [Hold](#hold). |
| `messages: [ChatMessage]` | The chat log of the current call, streaming entries included (`isFinal` is false while one is streaming). It stays after the call and is emptied when the next call starts. |
| `endReason: EndReason?` | Why the last call ended. |
| `events() -> AsyncStream<ConversationEvent>` | What happened. Each call returns a stream of its own; see below. |
| `sessionId`, `isSpeaking` | |
| `inputLevel: Float`, `outputLevel: Float` | How loud the microphone and the agent's voice are right now, from 0 to 1. See [Audio levels](#audio-levels). |
| `transcript: [TranscriptSegment]` | Every transcript segment of the current or last call, in conversation order. A snapshot, later segments are not added to it. |
| `startSession(_:configure:) async throws -> String` | Starts a call. Returns the session ID once connected. |
| `endSession() async throws` | Hangs up. Safe at any time. |
| `setMicMuted(_:) async throws` | |
| `sendUserMessage(_:audio:)` | A typed message. The agent answers in text only unless `audio` is true. |
| `sendUserActivity()`, `interrupt()` | |
| `setAudioOutput(_:)` | `.auto`, `.speaker`, `.earpiece`, `.wiredHeadset` or `.bluetooth`, during a call or before one. See [Where the agent plays](#where-the-agent-plays). |
| `outputVolume`, `setOutputVolume(_:)` | How loud the agent plays, from 0 to 1. See [The agent's volume](#the-agents-volume). |
| `registerClientTool(_:handler:)` | For the current call and every later one. |
| `setAgentAudioFrameListener(_:)`, `setMicrophoneAudioFrameListener(_:)` | Each side's audio as PCM. See [The call's audio as PCM](#the-calls-audio-as-pcm). |
| `unregisterClientTool(_:)` | Removes a tool, for the current call and every later one. |
| `registerFallbackClientTool(_:)` | The tool for calls no other tool handles; `nil` removes it. See [A fallback tool](#a-fallback-tool). |

The first six, `activeAudioOutput`, `availableAudioOutputs`, `onHold` and `outputVolume` are `@Published`. `SessionOptions` has the same fields as the Web SDK's [session options](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/sessions.md): `origin`, `serverUrl`, `language`, `timezone`, `context`, `overrides`, `dynamicVariables`, `endUserId`, `metadata`, `toolEvents`, `clientTools`, `clientToolTimeout` and `microphone`. `clientToolTimeout` is a `TimeInterval` in seconds (15 by default) where the Web SDK counts milliseconds. `ConversationOptions` holds what the device needs around calls: `audioOutput`, `mutedSpeechDetection` (see [Speech into a muted microphone](#speech-into-a-muted-microphone)) and `holdOnInterruption` (see [Hold](#hold)).

The same rules as the other SDKs:

- A second `startSession` while one is on its way, or during a live call, joins that call.
- `endSession` during a start stops it where it is, before the microphone is captured if the call had not got that far: `startSession` throws `CancellationError`, and the session, if one was created, is closed.
- A failed start puts `status` back to `idle`.
- `sendUserMessage`, `sendUserActivity` and `interrupt` do nothing when there is no call.
- The start belongs to the conversation. Cancelling the task that called `startSession` (a SwiftUI `.task` whose view went away, for one) stops the wait, not the call. Call `endSession` to hang up. Releasing the `Conversation` also ends its call.

**Events.** `events()` carries the same events as the Web SDK's [event reference](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/events.md), as subclasses of `ConversationEvent`, and three of its own, the Android SDK's too: `MutedSpeech` (see [Speech into a muted microphone](#speech-into-a-muted-microphone)), `AudioOutputChange` (see [Where the agent plays](#where-the-agent-plays)) and `HoldChange` (see [Hold](#hold)):

```swift
for await event in conversation.events() {
    switch event {
    case let event as ConversationEvent.Message:
        append(event.role, event.text)
    case let event as ConversationEvent.Error:
        show(event.error)
    default:
        break
    }
}
```

Each call to `events()` makes a new stream, so several parts of an app can listen. Nothing is replayed: an event from before the stream was made is gone, so read state from the published properties. A consumer that falls more than 256 events behind loses the oldest ones. The streams end when the `Conversation` is released.

**One call per app.** Only one call can run in a process at a time, whichever `Conversation` makes it. A second conversation's `startSession` throws `ConversationUsageError.callAlreadyActive` until the first call has ended. The audio session is shared by the whole process.

**Compatibility.** The public API is frozen at 1.0.0, and what can gain members in a minor release is shaped so that your code already handles a member it does not know.

- **Events.** `ConversationEvent` is a class, and each kind of event is a subclass (`ConversationEvent.Message`, `ConversationEvent.ToolCallStarted`, …). A `switch` over events matches with `as` and has a `default`. An event can also gain a property.
- **End reasons, error codes, error stages, tool sources and audio routes.** `EndReason`, `FishAgentError.Code`, `FishAgentError.Stage`, `ToolCallSource` and `AudioOutputRoute` are structs with static members, not enums. Compare with the members (`reason == .userHangup`) and keep a `default`. Their `rawValue` is the text the API and the other SDKs use (`"user_hangup"`), which is also how this page writes them.

`ConversationStatus`, `AgentMode` and `MessageRole` are enums. They are closed sets, and a minor release adds no case to them, so a `switch` over one of them needs no `default`.

A session token shows only its `sessionId`. The rest of it is how the SDK joins the call.

**Left out.** As in the React Native SDK, the browser-only members are not there: `startAudio`, `setInputDevice`, `setOutputDevice` and the screen wake lock. A route is chosen by type instead, with `setAudioOutput`. There is also no `getRoom()`: no LiveKit type appears in the SDK's API, so your app can move to a newer LiveKit 2.x without the SDK changing.

## The agent's volume

`conversation.setOutputVolume(0.5)` sets how loud the agent plays, from 0 (silent) to 1 (as its audio arrives, the default), for the current call and every later one. `outputVolume` is the current value and is `@Published`, so a slider can bind to it:

```swift
Slider(
    value: Binding(get: { Double(conversation.outputVolume) }, set: { conversation.setOutputVolume(Float($0)) }),
    in: 0...1
)
```

It is a gain on the agent's audio in this conversation's calls and nothing else. The phone's volume setting and other apps' audio stay as they are, and the phone's volume buttons work on top of it. A value outside the range is brought into it. At 0 the call goes on as before: the agent still speaks and its transcript still arrives, only nothing is heard. `outputLevel` and the agent's audio frames are taken before the volume, so a lower volume does not lower them.

## Client tools

A tool is an async closure from the arguments to a result:

```swift
var options = SessionOptions()
options.clientTools = [
    "get_cart": { _, _ in
        ["items": .number(Double(cart.items.count)), "total": .number(cart.total)]
    },
]
let conversation = Conversation(defaults: options)
```

Arguments and results are `JSONValue`, which can be written with literals. Returning `nil` sends no result. Throwing reports a failure to the agent. Handlers do not run on the main actor; mark the closure `@MainActor` to touch the UI. The timeout and size rules are the ones in [Client tools](https://github.com/fishaudio/fish-agent-sdk/blob/main/docs/client-tools.md).

`conversation.registerClientTool("name") { … }` adds or replaces a tool later, and `conversation.unregisterClientTool("name")` removes one. Both apply to the call in progress, to a call that is still starting, and to every later call. A call to a tool that is already running when the tool is removed finishes and sends its result.

### A fallback tool

A fallback tool answers every call to a tool that has no handler of its own. Use it when the tools are only known at run time, for example when your backend decides them:

```swift
var options = SessionOptions()
options.fallbackClientTool = { params, tool in
    try await toolRouter.run(tool.toolName, params)
}
```

`conversation.registerFallbackClientTool(handler)` sets it later, and `nil` removes it. One call can have its own, or none: `startSession(auth) { $0.fallbackClientTool = nil }`.

A tool with a handler of its own never reaches the fallback. The fallback follows the rules of any tool: it gets the same time, what it returns is the result, and throwing reports a failure. Without a fallback, a call to a tool that is not registered fails, and the agent is told "Tool is not registered".

## Audio

LiveKit configures, activates and deactivates the app's audio session by itself as a call's audio starts and stops. The SDK does not touch activation. It chooses the call's route, watches the session for route changes and interruptions, and when the call ends it puts the session's category, mode and options back to what your app had before the call. LiveKit leaves the call category behind, and other audio in the app would otherwise play quieter and ignore the silent switch.

During a call the session is `playAndRecord`, in video-chat mode on the speaker and voice-chat mode on the receiver. If your app plays other audio, expect its audio session to be reconfigured for the length of a call. The SDK does not activate the session again afterwards: an app that was playing starts its playback again itself.

### Where the agent plays

`setAudioOutput(_:)` asks for a route, and `audioOutput` is the route that was asked for.

| Route | `rawValue` | |
|---|---|---|
| `.auto` | `auto` | The default. A connected Bluetooth headset, otherwise a wired one, otherwise the loudspeaker. Connecting or removing a headset during a call moves the call. |
| `.speaker` | `speaker` | The loudspeaker, even with a headset connected. |
| `.earpiece` | `earpiece` | The iPhone's receiver. |
| `.wiredHeadset` | `wired_headset` | A headset on a cable, or by USB. |
| `.bluetooth` | `bluetooth` | A Bluetooth headset, hearing aid or speaker. |

A route is a type of place, not one device: with two Bluetooth headsets connected, iOS chooses between them.

`activeAudioOutput` is where the call plays right now, and `availableAudioOutputs` where it can, in the order `auto` prefers them (`bluetooth`, `wiredHeadset`, `speaker`, `earpiece`). Both are about the call in progress: without a call the first is `nil` and the second is empty. A headset is in `availableAudioOutputs` while it is connected. `earpiece` is in it on an iPhone, and not while a wired headset is plugged in, since a call then plays on the headset, as a phone call does. Each change of either is one `ConversationEvent.AudioOutputChange` with both values.

```swift
// A picker: the route in use, auto, and what the call can play on.
Menu("Playing on \(conversation.activeAudioOutput?.rawValue ?? "-")") {
    ForEach([AudioOutputRoute.auto] + conversation.availableAudioOutputs, id: \.self) { route in
        Button(route.rawValue) { conversation.setAudioOutput(route) }
    }
}
```

`activeAudioOutput` can also be a place the user chose outside your app, which the SDK cannot send the call to: `airPlay` (`airplay`), `carAudio` (`car_audio`), `hdmi`, `lineOut` (`line_out`), or `other` for the rarer ones. They are never in `availableAudioOutputs`. The Android SDK has none of them.

During a call, `setAudioOutput` takes `.auto` and the routes in `availableAudioOutputs`. Asked for another, it changes nothing: `audioOutput` and `activeAudioOutput` stay as they are, and `events()` has an `Error` with the code `deviceChangeFailed`. Without a call it takes any route, for the next call. A call that starts with a route the device does not have at that moment, a headset that is not connected for one, plays where it can, and moves to the route that was asked for when it comes. The same happens when the route a call was asked onto goes away: `audioOutput` keeps the request, and `activeAudioOutput` says where the call plays instead.

A route is chosen through the session's preferred input, since a headset takes the call's audio with its microphone, and through the speaker override. Leave both alone during a call.

### Hold

When something else takes the audio for a while (an incoming phone call, Siri, an alarm, another app that starts playing), the call is put on hold instead of talking over it. The microphone is muted for the agent, the agent is silent, and what it was saying is interrupted. The connection is kept. When the interruption ends, the call resumes by itself.

```swift
if conversation.onHold { Text("On hold") }
```

`onHold` is the state, and `events()` has a `ConversationEvent.HoldChange` for each start and end of a hold. There is nothing to call to start or end one.

- **`micMuted` and `outputVolume` stay the app's own.** A hold changes neither. `setMicMuted` and `setOutputVolume` during a hold are kept, and apply when the call resumes.
- **Every hold ends by itself.** iOS does not always tell that an interruption is over: an app that took the audio to play something may never say it is done. A hold also ends when the app comes back to the foreground, and when the call ends; a call that ends while held reports `HoldChange` before its end.
- **A held app in the background is suspended.** It plays no audio during a hold, so iOS suspends it after a few seconds, and the call's connection waits. When the app comes back, the call reads as `reconnecting` for a few seconds and goes on; what the agent sent meanwhile arrives then.
- **An iPad's closed cover is not a hold.** It mutes the built-in microphone, and the call goes on.
- **The agent does not know about a hold.** The SDK sends it nothing while the call is held, so an agent that hangs up after a time of silence does so on a held call too. An agent made in the console hangs up after 60 seconds of silence unless that setting is changed, so a phone call of more than a minute ends the call with the agent. Raise the agent's silence hangup to allow longer holds.
- **The microphone's frame listener is not called during a hold**, as while muted, and `MutedSpeech` is not emitted.

To let a call take no notice of interruptions, as before 1.2.0:

```swift
var options = ConversationOptions()
options.holdOnInterruption = false
```

## Audio levels

`inputLevel` and `outputLevel` say how loud the microphone and the agent's voice are right now, for a meter, a waveform or an orb that moves with the voice.

```swift
TimelineView(.animation) { _ in
    Circle().scaleEffect(1 + CGFloat(conversation.outputLevel) * 2)
}
```

- Each is the RMS of the newest audio, from 0 to 1. Silence reads 0 and a full-scale sine wave 0.71. Speech stays far below full scale, so a meter usually magnifies the value.
- They are not `@Published`: they change about 100 times a second. Read them each time you draw, from a `TimelineView` or a display link.
- `inputLevel` is 0 while the microphone is muted. Both are 0 when there is no call.
- `outputLevel` is the agent's voice as it arrives, before the device's volume. Background sound the agent plays is not counted.

## Speech into a muted microphone

People forget that they are muted and go on talking. With `mutedSpeechDetection` on, the SDK tells you when that happens, so that your app can say "you are muted":

```swift
var options = ConversationOptions()
options.mutedSpeechDetection = true
let conversation = Conversation(options: options)

for await event in conversation.events() {
    if event is ConversationEvent.MutedSpeech { showMutedHint() }
}
```

`MutedSpeech` is emitted when the muted microphone picks up sound above a fixed loudness (-35 dB of full scale) for 40 ms, and then at most once every 3 seconds, so a user who goes on talking gives you one event every 3 seconds: show the hint for a few seconds each time. `level` is how loud the sound was, on the scale of `inputLevel`. The option belongs to the conversation and holds for all of its calls.

The option changes how a call is muted:

| `mutedSpeechDetection` | How a call is muted | What the agent's side receives |
|---|---|---|
| `false` (default) | The microphone's track is muted. | A muted microphone. |
| `true` | The microphone goes on being captured, and the SDK replaces its audio with silence before it is sent. | Silence. |

In both, nothing the user says while muted leaves the phone, `micMuted` is what your app chose, `inputLevel` reads 0 while muted and the microphone's frame listener is not called. Unmuting brings the audio back with the next 10 ms of it.

What to know before turning it on:

- **The system's microphone indicator stays on while muted.** The SDK has to hear the microphone to do its work, so the phone goes on capturing it.
- **Any sound that loud counts, not only speech.** The loudness is fixed. In a noisy place (a fan next to the phone, music, traffic) a muted call gives an event every 3 seconds for as long as the noise lasts.
- The sound is measured after the phone's echo cancellation, so the agent's own voice from the loudspeaker is mostly taken out of it first.
- A call started without the microphone captures nothing until its first unmute. Until then there is nothing to hear and no event.

## The call's audio as PCM

To record a call, draw a waveform from the samples or analyse the audio, set a listener for the agent's audio, the microphone's, or both:

```swift
conversation.setAgentAudioFrameListener { frame in
    // On a background queue, 100 times a second: copy the samples and return.
    recorder.offer(frame.data, sampleRate: frame.sampleRate, channelCount: frame.channelCount)
}
conversation.setMicrophoneAudioFrameListener(microphoneRecorder.listener)
```

An `AudioFrame` is a short piece of audio, 10 ms as a rule. `samples` holds 16-bit signed PCM with the channels interleaved, and `data` is a copy of it as bytes. `sampleRate` and `channelCount` say how to read it, and `sampleCount` is the number of samples per channel. Read the format from each frame: it is not the same for the two sides, and it can change between calls.

**The listener runs on a background queue of the SDK's**, not on the main thread, about 100 times a second and one frame at a time. The call's audio does not wait for it, but the frames do: behind a slow listener they queue up, arrive late and take memory. So it must be quick: no file or network access, no waiting for a lock, no work on the samples. Copy them, as above, and do the rest on a thread of your own. The frame and its `samples` are valid only until the listener returns, since the memory is used again for the audio that follows.

Each side has one listener, and `nil` removes it. A listener can be set at any time, also before the first call, and it stays for every later call. Once the setter has returned, the listener it replaced is not called again, and no listener is called after `endSession()` has returned, until the next call. Called from another thread while a listener is at work, the setter waits for it to return. While no listener is set, the SDK does not copy or convert the audio.

What each side delivers:

- **The agent's** frames are its voice as it arrives, before `outputVolume` is applied.
- **The microphone's** frames are the audio as the phone captures it, as for `inputLevel`. The listener is not called while the microphone is muted, nor during a call started without the microphone until the first unmute.

Frames carry no timestamps. To record both sides into one file, line them up by when they arrive.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The package does not resolve | Xcode is older than 16.3, or the version is older than the first one with the iOS SDK. |
| The app is ended when a call starts | `NSMicrophoneUsageDescription` is missing from `Info.plist`. |
| `mic_permission_denied` | The user refused the microphone. iOS does not ask twice: send them to Settings. |
| `ConversationUsageError.callAlreadyActive` | Only one call runs per app. End the other call, or use one `Conversation` for the app. |
| A public agent fails with `origin_forbidden` | The agent restricts origins. Pass `origin`, matching one of its allowed origins exactly (scheme, host and port). |
| The token request fails on an iPhone | `localhost` is the phone. Use your computer's LAN address, and allow local networking or use HTTPS. On the first run iOS also asks whether the app may reach the local network; until that is allowed, requests to it fail as if the phone were offline. Add `NSLocalNetworkUsageDescription` to explain the prompt. |
| The call stops in the background | The `audio` background mode is missing from `Info.plist`. |
