# Changelog

## Unreleased

- **Fixed:** a conversation released during a call could let another conversation start a second call while the first was still ending.

## 1.0.0

The first release. A headless SDK: `Conversation` with published state and an event stream, session tokens from a backend or a public agent, client tools, the microphone permission, and audio routing (`auto`, `speaker`, `earpiece`).

From here on the public API follows semantic versioning: nothing an app can see is renamed or removed without a major version. The README's "Working on it" says what may be added in a minor release.
