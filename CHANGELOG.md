# Changelog

## Unreleased

- **Audio levels.** `Conversation.inputLevel` and `outputLevel` say how loud the microphone and the agent's voice are right now, from 0 to 1, for a meter or an orb. They are measured on the device from the call's audio and are not published: read them each time you draw.

## 1.0.0

The first release. A headless SDK: `Conversation` with published state and an event stream, session tokens from a backend or a public agent, client tools, the microphone permission, and audio routing (`auto`, `speaker`, `earpiece`).

From here on the public API follows semantic versioning: nothing an app can see is renamed or removed without a major version. The README's "Working on it" says what may be added in a minor release.
