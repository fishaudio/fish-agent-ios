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
- The `get_device_info` client tool is passed when the `Conversation` is created. Add a client tool with that name to your agent to see it called. Any other client tool of the agent is answered by the fallback tool.
- The switch turns muted-speech detection on from the next launch (it is an option of the `Conversation`). With it on, talking while muted shows "You are muted".
- `startPublicCall` shows a public agent, which needs no backend.

`Info.plist` has what an app of your own needs too: `NSMicrophoneUsageDescription`, and the `audio` background mode so a call continues in the background. `NSAllowsLocalNetworking` is for the local backend over plain http during development. Remove it in an app of your own.

## Scripted checks

Debug builds run a script of commands from the `FISH_EXAMPLE_SCRIPT` environment variable, so a call can be checked without touching the screen. Every state change and event is printed to the app's console with the prefix `FishExample`.

```sh
xcrun simctl privacy booted grant microphone audio.fish.agent.example
SIMCTL_CHILD_FISH_EXAMPLE_SCRIPT="start; wait 12; msg Where is my order?; wait 10; hangup" \
  xcrun simctl launch --console booted audio.fish.agent.example
```

Commands: `start`, `start-text` (no microphone), `start-public agentId|serverUrl|origin`, `hangup`, `mute`, `unmute`, `msg <text>`, `ask <text>` (a typed message the agent answers aloud), `interrupt`, `route auto|speaker|earpiece|wired_headset|bluetooth`, `volume <0 to 1>` (the agent's volume), `restart` (hangs up and calls again at once), `wait <seconds>`, `audio` (prints the audio session), `levels <seconds>` (prints the loudest microphone and agent level over that time), `frames <seconds>` (counts the audio frames of both sides and prints their format and peak), `playback` (sets the audio session the way an app that plays its own audio would), `trace <seconds>` (prints both levels for every half second), `tap on|report|off` (frame listeners that stay across commands and calls), `register <tool>`, `unregister <tool>`, `fallback on|off` (client tools during a call), `mem` (prints the app's memory). `FISH_AGENT_TOKEN_URL` overrides the token backend's address, `FISH_EXAMPLE_MUTED_SPEECH=1` turns muted-speech detection on for the launch, and `FISH_EXAMPLE_NO_HOLD=1` turns holds off (`holdOnInterruption = false`).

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

### On an iPhone 12 (iOS 26.6.1), 2026-12-23: what 1.1.0 adds

A build of this branch, against an agent with two client tools, one of which the app has no handler for. Speech came from a computer's speakers next to the phone. The loudspeaker was measured by recording it with the computer's microphone.

| Check | Result |
|---|---|
| Audio levels | Pass. `outputLevel` moves while the agent speaks and is 0 while it is silent. `inputLevel` moves with speech at the phone, stays at 0 in a quiet room and while muted. Both are 0 after hanging up, and both work on the next call. |
| The agent's volume | Pass. At volume 0 the loudspeaker is as quiet as the room without a call (-66 dBFS at the computer, against -34 dBFS at volume 1), and 0.5 is quieter than 1. `outputLevel` goes on moving at volume 0 and the agent still hears and answers the user. A volume set before a call holds from the opening line, is kept for the next call, and holds after a switch to the receiver and back. |
| Audio frame listeners | Pass. About 100 frames a second on each side, the agent at 48 kHz stereo and the microphone at 48 kHz mono. No microphone frames while muted. A listener that is removed and set again gets frames again, and a listener set in one call gets the next call's frames. Over 10 minutes, one wait between two frames was longer than 30 ms (32 ms). |
| A fallback tool, and unregistering a tool | Pass. A registered tool is called and the agent uses its result. A tool without a handler goes to the fallback with its name and parameters. With the fallback removed it fails as "not registered" and the call goes on. An unregistered tool goes to the fallback, and is called again once registered. A tool registered while the call was starting is used in that call. |
| Speech into a muted microphone | Pass in a quiet room. Speech at the muted phone gives `MutedSpeech` once every 3 seconds, the agent gets no transcript of it, and speech after the unmute is heard and answered. `inputLevel` is 0 and no microphone frame arrives while muted. No event in 4 calls that were muted while the agent spoke and then stayed silent. The same with the app in the background. With the option off, no event. The system's microphone indicator stays on while muted. |
| Speech into a muted microphone on the call after one that ended by itself while muted (2026-12-24) | Pass, for a call the server ended and for one lost to airplane mode (`connection_lost`). On the next call the agent hears the user from the start, speech while muted gives the events, and speech after the unmute is answered. |
| Speech into a muted microphone, spoken quietly | No event. Speech that reaches the phone at a level of 0.01 to 0.02 is under the fixed loudness. |
| Speech into a muted microphone, with a loud fan next to the phone | The noise alone gives an event every 3 seconds (levels 0.02 to 0.05, just over the fixed -35 dB). |
| Ten calls in a row in one app run | Pass (10 of 10 connect and play the opening line). |
| A 10-minute call with the levels read and both frame listeners set | No crash, no error, and the audio session is put back afterwards. The app's memory grows during the call, from 18 MB to 31 MB, and falls back when it ends; 1.0.0 stops at about 20 MB. |
| Where that memory goes (2026-12-24, 6-minute calls, muted and silent) | Taking the agent's audio from LiveKit costs about 0.4 MB a minute, also with a renderer that does nothing (0.35 MB a minute). With no renderer on the agent's audio the memory does not move. It is given back when the call ends. Left as it is; the microphone's side was not measured. |
| The 1.0.0 checks again: a call started without the microphone and then unmuted, switching the audio output, the microphone on the second and third call, the app in the background, the audio session after hanging up | Pass |
| Airplane mode for about 5 seconds, and for about 12 seconds | Pass. The call reads as reconnecting and comes back (after 1 and 11 seconds), and the agent hears and answers the user afterwards. |
| The Release configuration, by hand on the screen | Pass: a call, a tool call, mute with the "You are muted" hint, unmute, the fallback tool, hanging up. |
| Crash reports on the phone after all of the above | None for the app. |
| With the screen locked | Not checked again. |

### On an iPhone 12 (iOS 26.6.1), 2026-12-28: what 1.2.0 adds

A Debug build of this branch, run by script, unless a row says otherwise. No headset was connected. Interruptions came from Safari starting to play audio, and from a timer of the Clock app going off, while the call ran. The script logged iOS's own interruption notifications next to the SDK's events.

| Check | Result |
|---|---|
| Where the call plays | Pass. A call starts with `activeAudioOutput` `speaker` and `availableAudioOutputs` `speaker, earpiece`. `earpiece` moves the call to the receiver (the session's output is `Receiver`) and `speaker` back (`Speaker`), each one `AudioOutputChange`. `auto` takes the loudspeaker with no headset. The end of the call reports `active=nil` before `ended`. |
| A route that is not there | Pass. `bluetooth` with no headset connected changes nothing and gives `device_change_failed` with the routes that can be chosen. |
| Hold | Pass. Another app starting to play holds the call at once (`HoldChange`, `onHold=true`). |
| The end of a hold when the app comes back | Pass. iOS does not tell the end of the interruption: pausing Safari's audio gives the app nothing. The hold ends when the app comes back to the foreground. Afterwards the agent is heard (`outputLevel` 0.08 to 0.17, as before the hold) and the microphone works (`inputLevel` 0.01 to 0.04, as before), with no activation of the audio session by the SDK. |
| A hold of about 25 seconds in the background | The app is suspended a few seconds into the hold, since it plays no audio then: what the agent sent meanwhile arrives when the app comes back. The call then reads as reconnecting for 1 to 6 seconds, comes back, and the agent hears and answers the user. Seen twice. A hold of about 8 seconds came back without reconnecting. |
| A hold longer than the agent's silence hangup | The call ends as `agent_hangup` about 60 seconds after the last speech, as the docs say. |
| A timer that goes off during a call, the app in the foreground | Pass, 3 times. The call is held and the screen shows "On hold". Stopping the timer makes iOS tell the end of the interruption (`ended`, with the option to resume), and the hold ends by that, without the app leaving the foreground. The agent is heard and answers afterwards. In 1 of the 3 the call read as reconnecting 7 seconds after the hold ended, came back after 8 seconds, and the agent did not answer the next message; the cause was not found. |
| Mute and volume set during a hold | Pass. A mute during the hold leaves the microphone off after it (`inputLevel` 0) until the unmute, after which it moves again. `outputVolume` reads the value set during the hold. |
| Holds turned off (`FISH_EXAMPLE_NO_HOLD=1`) | Pass. Another app's audio gives no `HoldChange`, and the call works afterwards. |
| The screen locked during a call | Pass. The agent is heard with the screen locked and the microphone moves; locking is no hold. |
| An iPad (simulator) | Pass. `availableAudioOutputs` is `speaker` alone, and `earpiece` is refused with `device_change_failed`. |
| The Release configuration, by hand on the screen | Pass. The audio menu offers auto, speaker and earpiece during a call and every route before one; earpiece shows "Playing on: earpiece", auto "Playing on: speaker"; hanging up removes the line and keeps the route asked for. |
| AirPlay | Not checked: the phone offered no AirPlay device for the call. |
| Crash reports on the phone after all of the above | None for the app. |
| An incoming phone call, a headset, Siri | Not checked. |

### On an iPhone 16 simulator (iOS 18.5)

| Check | Result |
|---|---|
| A typed message is sent and answered | Pass |
| Mute and unmute during a call that started with the microphone | Pass |
| A call ended by the backend ends the call in the app | Pass |
| A public-agent request sends `Origin` when given and leaves it out otherwise | Pass (against a local server that echoes the headers) |
| Audio levels during a call (2026-12-22) | Pass. `outputLevel` moves while the agent speaks and is 0 while it is silent; `inputLevel` moves with sound at the microphone and is 0 while muted; both are 0 after hanging up. |
| Audio frame listeners during a call (2026-12-22) | Pass. About 100 frames a second on each side: the agent at 48 kHz stereo, the microphone at 48 kHz mono. No microphone frames while muted. |
| The agent's volume set to 0 before a call and to 1 during it (2026-12-22) | The call goes on and the agent's audio still arrives in full at volume 0 (`outputLevel` goes on moving: it is measured before the volume). Whether the loudspeaker was silent was not measured: nobody listened. |
| The Release configuration builds | Pass (built, not run) |
