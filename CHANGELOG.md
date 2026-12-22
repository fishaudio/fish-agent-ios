# Changelog

## Unreleased

- **A fallback client tool.** `SessionOptions.fallbackClientTool` and `Conversation.registerFallbackClientTool(_:)` set one tool that answers every call to a tool with no handler of its own. The tool's name is in `ClientToolContext.toolName`. Without a fallback, such a call fails as before.
- **`Conversation.unregisterClientTool(_:)`** removes a tool, for the current call and every later one.
- **Fixed:** a tool registered with `registerClientTool` while a call was still starting was not used in that call.
- **Fixed:** a tool registered with `registerClientTool` under the name of a tool in the conversation's default options replaced it only in the call in progress. The default came back with the next call.

## 1.0.0

The first release. A headless SDK: `Conversation` with published state and an event stream, session tokens from a backend or a public agent, client tools, the microphone permission, and audio routing (`auto`, `speaker`, `earpiece`).

From here on the public API follows semantic versioning: nothing an app can see is renamed or removed without a major version. The README's "Working on it" says what may be added in a minor release.
