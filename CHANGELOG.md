# Changelog

## Unreleased

- **Changed: a call is held during an interruption**, an incoming phone call for one. Its microphone is muted for the agent, the agent is silent and what it was saying is interrupted, and the call resumes by itself when the interruption ends or the app comes back to the foreground. `Conversation.onHold` is the state and `ConversationEvent.HoldChange` reports each start and end. `micMuted` and `outputVolume` do not change with a hold. In 1.1.0 and before a call took no notice of interruptions; `ConversationOptions.holdOnInterruption = false` keeps that. The SDK sends the agent nothing during a hold, so an agent that hangs up after a time of silence ends a call that is held for longer.
- **Changed: `setAudioOutput(_:)` during a call takes only a route the call can play on.** Another one changes nothing and is reported as an `Error` with the code `deviceChangeFailed`. Without a call any route is taken, as before.
- **Headset routes.** `AudioOutputRoute.wiredHeadset` and `.bluetooth`. `auto` prefers a Bluetooth headset, then a wired one, then the loudspeaker.
- **Where the agent's voice plays, and where it can.** `Conversation.activeAudioOutput` is the route the call plays on, and `availableAudioOutputs` the routes it can play on right now, for a picker. `ConversationEvent.AudioOutputChange` reports each change of either. `audioOutput` is still the route that was asked for. `activeAudioOutput` can also be `airPlay`, `carAudio`, `hdmi`, `lineOut` or `other`, places the user chose outside the app.

## 1.1.0

- **Audio levels.** `Conversation.inputLevel` and `outputLevel` say how loud the microphone and the agent's voice are right now, from 0 to 1, for a meter or an orb. They are measured on the device from the call's audio and are not published: read them each time you draw.
- **The agent's volume.** `Conversation.setOutputVolume(_:)` sets how loud the agent plays in the conversation's calls, from 0 to 1, and `outputVolume` is the current value. The phone's volume setting is not touched.
- **The call's audio as PCM.** `Conversation.setAgentAudioFrameListener(_:)` and `setMicrophoneAudioFrameListener(_:)` hand each side of a call's audio to a listener as `AudioFrame`s of 16-bit PCM, to record, draw or analyse it. The listener runs on a background queue and a frame is valid only during the callback.
- **Speech into a muted microphone.** With `ConversationOptions.mutedSpeechDetection` on, the SDK emits `ConversationEvent.MutedSpeech` when the user talks while muted, at most once every 3 seconds, so an app can say "you are muted". Off by default. With it on, a muted call goes on capturing the microphone and sends silence, and the system's microphone indicator stays on.
- **A fallback client tool.** `SessionOptions.fallbackClientTool` and `Conversation.registerFallbackClientTool(_:)` set one tool that answers every call to a tool with no handler of its own. The tool's name is in `ClientToolContext.toolName`. Without a fallback, such a call fails as before.
- **`Conversation.unregisterClientTool(_:)`** removes a tool, for the current call and every later one.
- **More platforms.** macOS 12, tvOS 17 and visionOS 26 are supported. The API is the same on all of them. The audio output route takes effect on iPhone and iPad only.
- **Fixed:** a tool registered with `registerClientTool` while a call was still starting was not used in that call.
- **Fixed:** a tool registered with `registerClientTool` under the name of a tool in the conversation's default options replaced it only in the call in progress. The default came back with the next call.
- **Fixed:** a conversation released during a call could let another conversation start a second call while the first was still ending.
- **Fixed:** a conversation released before a start it had asked for could run left the app unable to start a call until it was restarted.

## 1.0.0

The first release. A headless SDK: `Conversation` with published state and an event stream, session tokens from a backend or a public agent, client tools, the microphone permission, and audio routing (`auto`, `speaker`, `earpiece`).

From here on the public API follows semantic versioning: nothing an app can see is renamed or removed without a major version. The README's "Working on it" says what may be added in a minor release.
