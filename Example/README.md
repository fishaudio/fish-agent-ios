# Fish Agent iOS example

One screen that starts a voice call with an agent, shows the conversation, and lets you type, mute, switch the audio output, set the agent's volume and hang up. It uses the Swift package at the root of this repository.

The app never holds the Fish API key. It asks a backend for a session token and passes the response to the SDK.

## Run it

1. Start the token backend. It is the only place with the API key. A small one is in [`server/`](server):

   ```sh
   cd Example/server
   cp .env.example .env.local   # FISH_API_KEY and FISH_AGENT_ID
   node --env-file=.env.local index.mjs
   ```

   It listens on port 3001. The agent needs a published version.

2. Open `Example/FishAgentExample.xcodeproj` in Xcode (16.3 or later) and run it on a simulator.

   On a simulator the app reaches the backend at `http://127.0.0.1:3001/agent-session`. On an iPhone, set `FishAgentTokenURL` in `Info.plist` to the address of your machine on the local network, and pick your development team under Signing & Capabilities.

3. Tap **Start call** and allow the microphone.

## What to look at

[`FishAgentExampleApp.swift`](FishAgentExample/FishAgentExampleApp.swift) is the whole app:

- `startCall` fetches a session token and starts the call. The SDK asks for the microphone permission.
- The view reads `status`, `mode`, `micMuted` and `messages` straight from the `Conversation`.
- The two bars under the buttons read `inputLevel` and `outputLevel` each time the screen is drawn.
- The `get_device_info` client tool is passed when the `Conversation` is created. Add a client tool with that name to your agent to see it called.
- `startPublicCall` shows a public agent, which needs no backend.

`Info.plist` has what an app of your own needs too: `NSMicrophoneUsageDescription`, and the `audio` background mode so a call continues in the background. `NSAllowsLocalNetworking` is for the local backend over plain http during development. Remove it in an app of your own.

## Scripted checks

Debug builds run a script of commands from the `FISH_EXAMPLE_SCRIPT` environment variable, so a call can be checked without touching the screen. Every state change and event is printed to the app's console with the prefix `FishExample`.

```sh
xcrun simctl privacy booted grant microphone audio.fish.agent.example
SIMCTL_CHILD_FISH_EXAMPLE_SCRIPT="start; wait 12; msg Where is my order?; wait 10; hangup" \
  xcrun simctl launch --console booted audio.fish.agent.example
```

Commands: `start`, `start-text` (no microphone), `start-public agentId|serverUrl|origin`, `hangup`, `mute`, `unmute`, `msg <text>`, `interrupt`, `route auto|speaker|earpiece`, `restart` (hangs up and calls again at once), `wait <seconds>`, `audio` (prints the audio session), `levels <seconds>` (prints the loudest microphone and agent level over that time), `frames <seconds>` (counts the audio frames of both sides and prints their format and peak), `playback` (sets the audio session the way an app that plays its own audio would). `FISH_AGENT_TOKEN_URL` overrides the token backend's address.
Commands: `start`, `start-text` (no microphone), `start-public agentId|serverUrl|origin`, `hangup`, `mute`, `unmute`, `msg <text>`, `interrupt`, `route auto|speaker|earpiece`, `volume <0 to 1>` (the agent's volume), `restart` (hangs up and calls again at once), `wait <seconds>`, `audio` (prints the audio session), `playback` (sets the audio session the way an app that plays its own audio would). `FISH_AGENT_TOKEN_URL` overrides the token backend's address.

## What has been checked

Against a production agent, on 2026-11-21.

### On an iPhone 12 (iOS 26.6.1)

The microphone was checked by playing a sentence from a computer's speakers next to the phone and reading the user's transcript.

| Check | Result |
|---|---|
| A call connects, the opening line plays and its transcript arrives | Pass (6 of 6 calls) |
| The microphone captures: speech near the phone arrives as the user's transcript and the agent answers it | Pass |
| Switching the audio output during a call | Pass. The session's route is the receiver for `earpiece` and the speaker for `speaker` and `auto`. |
| A call started without the microphone, then unmuted | Pass. Speech after the unmute is transcribed and answered. |
| The microphone captures on the second and third call of one app run | Pass |
| With the app in the background, the agent still hears the user | Pass |
| With the screen locked, the agent still hears the user | Pass |
| After hanging up, the audio session is back to what the app had before the call | Pass |
| Hanging up | The call reads as ended about 0.3 seconds later. |
| Airplane mode for 5 seconds during a call | Pass. The call reads as reconnecting, comes back, and the agent hears and answers the user afterwards. A reply that was being spoken when the network dropped is kept with what had arrived. |
| Airplane mode for 12 seconds, connected again 50 seconds later, by when the agent had hung up for silence | Pass: the call ends as `agent_hangup`. |

The first run on a phone shows two more system prompts before the microphone one: local network access (the token backend is on the local network), and on iPhones sold in mainland China, wireless data. Until both are allowed, the token request fails as if the phone were offline.

### On an iPhone 16 simulator (iOS 18.5)

| Check | Result |
|---|---|
| A typed message is sent and answered | Pass |
| Mute and unmute during a call that started with the microphone | Pass |
| A call ended by the backend ends the call in the app | Pass |
| A public-agent request sends `Origin` when given and leaves it out otherwise | Pass (against a local server that echoes the headers) |
| Audio levels during a call (2026-12-22) | Pass. `outputLevel` moves while the agent speaks and is 0 while it is silent; `inputLevel` moves with sound at the microphone and is 0 while muted; both are 0 after hanging up. |
| Audio frame listeners during a call (2026-12-22) | Pass. About 100 frames a second on each side: the agent at 48 kHz stereo, the microphone at 48 kHz mono. No microphone frames while muted. |
| The agent's volume set to 0 before a call and to 1 during it (2026-12-22) | The call goes on and the agent's audio still arrives in full at volume 0 (read from its level, in a build that also had the level meter). Whether the loudspeaker was silent was not measured: nobody listened. |
| The Release configuration builds | Pass (built, not run) |
