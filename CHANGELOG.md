# Changelog

## Unreleased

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
