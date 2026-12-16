# Fogar Home — System architecture

> Last reviewed: 2026-12-16, against fogar-gateway v5.17.0, fogar-transcriber v5.2.0, fogar-agent v1.0.4, fogar-tv v1.0.2, fogar-home-assistant v0.5.0, fogar-openclaw v0.6.0 and jota-speaker v1.1.6.
>
> This page is a map. Wire protocols and configuration live in each repo, which is the source of truth; follow the links instead of copying details here.

## Overview

Fogar Home is a home assistant with voice and screen. Clients (a Mac, the TV, Home Assistant, a phone) capture and play audio, show text and report what is in the house. The **Fogar Gateway** is the only thing they connect to. Behind it, an orchestrator (OpenClaw) reasons and acts, and speech-to-text and text-to-speech services handle the voice.

```
 Clients: Mac (fogar-agent) · TV (fogar-tv) · Home Assistant · phone (days)
    │  discover the gateway (/.well-known/fogar-gateway), pair with a 6-digit code
    │  then: WebSocket /ws/stream (voice and text), /speech/dictation, /events, REST
    ▼
 Fogar Gateway  (Python/FastAPI, :8004)
    │  people and permissions, paired devices, web panel, `fogar-gw` CLI
    │  identity and configuration in a local SQLite database
    │
    ├─► OpenClaw (WebSocket)  ── agents, memory, tools
    │       └─ fogar-openclaw plugin: tools offered by devices (`tv_*`) through the gateway
    ├─► STT: fogar-transcriber (WebSocket, protocol 2)  ·  ElevenLabs  ·  off
    └─► TTS: fogar-speaker (WebSocket)                  ·  ElevenLabs  ·  off
```

The gateway repo's README is the reference for everything the gateway exposes: [fogar-gateway](https://github.com/fogarhome/fogar-gateway#readme).

## Components

| Component | Role | Tech | Docs |
|---|---|---|---|
| fogar-gateway | Single entry point. Discovery and pairing, people (owner, admins, members) and per-device scopes, conversations, turn coordination between clients, OpenClaw, STT and TTS, web panel, `fogar-gw` CLI. | Python, FastAPI | [README](https://github.com/fogarhome/fogar-gateway#readme), [client protocol](https://github.com/fogarhome/fogar-gateway/blob/main/docs/client-protocol.md), [OpenClaw protocol](https://github.com/fogarhome/fogar-gateway/blob/main/docs/openclaw-protocol.md) |
| OpenClaw | Orchestrator: reasoning, memory, agents, tools, scheduled tasks. External project. | Node.js, TypeScript | [openclaw/openclaw](https://github.com/openclaw/openclaw) |
| fogar-openclaw | OpenClaw plugin: offers the agent the tools that devices declare to the gateway, and relays the calls back. | TypeScript | [README](https://github.com/fogarhome/fogar-openclaw#readme) |
| fogar-transcriber | Streaming speech-to-text on whisper.cpp. WebSocket protocol 2: confirmed `segment`s, a `final` per utterance and optional provisional `partial`s. Receives language, vocabulary and replacement rules from the gateway; optional `POST /v1/vocabulary/candidates` for learning from a person's corrections. | C++, whisper.cpp, CUDA | [README](https://github.com/fogarhome/fogar-transcriber#readme), [API guide](https://github.com/fogarhome/fogar-transcriber/blob/main/clients/API_GUIDE.md) |
| fogar-speaker (repo `jota-speaker`) | Streaming text-to-speech, sentence by sentence. Also OpenAI-compatible `POST /v1/audio/speech` and a Wyoming server for Home Assistant. | Python, Kokoro ONNX | [README](https://github.com/fogarhome/jota-speaker#readme) |
| fogar-agent | Mac client: Rust always-on engine plus a menu-bar app. macOS first. | Rust, Swift | [roadmap](https://github.com/fogarhome/fogar-agent/blob/main/docs/ROADMAP.md) |
| fogar-tv | The TV screen: Chrome in kiosk mode on Linux, controlled from a phone web remote and by the agent. | Node.js | [README](https://github.com/fogarhome/fogar-tv#readme) |
| fogar-home-assistant | Home Assistant integration (HACS): outbound bridge to the gateway, Assist conversation agent, `fogar.announce`. Experimental. | Python | [README](https://github.com/fogarhome/fogar-home-assistant#readme) |
| days | iPhone and Watch app, local-first. Working name. | Swift 6, SwiftUI | [README](https://github.com/fogarhome/days#readme) |

The website ([fogar-landing](https://github.com/fogarhome/fogar-landing)) and the shared agent skills ([fogar-skills](https://github.com/fogarhome/fogar-skills)) are not part of the runtime. [jota-wake-trainer](https://github.com/fogarhome/jota-wake-trainer) trains wake-word models for openWakeWord; the current wake word, `ok_jota`, is not renamed.

## A voice turn

1. A client opens a session with the gateway, authenticated with the token it got when it paired (or its person's login token), and streams microphone audio (PCM Float32, 16 kHz).
2. The gateway forwards the audio to the STT provider. With fogar-transcriber it sends the language and, for a personal device, the person's vocabulary and replacement rules; provisional text can be streamed back as live captions (`TRANSCRIBER_PARTIALS`). The final text goes back to the client.
3. The text goes to the person's (or the household's) agent in OpenClaw. The agent can call tools: the gateway serves Home Assistant tools itself (`ha_overview`, `ha_search`, `ha_act`) and the fogar-openclaw plugin offers the tools of connected devices. A delicate action runs only after a person approves it.
4. The reply streams back as text. The gateway forwards it to the client and to the TTS provider at the same time, and sends the audio on the same session. Barge-in, cancellation and notices that arrive without being asked (push) are described in the [client protocol](https://github.com/fogarhome/fogar-gateway/blob/main/docs/client-protocol.md).

The gateway also learns vocabulary: it pairs a finished dictation with the message the person sends next and, when fogar-transcriber's candidates endpoint is enabled, counts proposed corrections. Dictations and messages are never written to disk or logs.

Speech providers are chosen by whoever runs the gateway (`STT_PROVIDER` / `TTS_PROVIDER`: `fogar`, `elevenlabs` or `off`; ElevenLabs can also act as an STT fallback) with `fogar-gw onboard` or `fogar-gw configure`. Clients see the same messages either way; with speech off, text still works.

## Local first

Everything runs on machines you control: the gateway and its SQLite database, OpenClaw, fogar-transcriber (GPU) and the speaker. With those, audio stays in your network. What can leave the house is a choice:

- ElevenLabs, if selected for STT or TTS.
- The language model OpenClaw is configured with.
- A tunnel or domain used to reach the gateway from outside (Tailscale or your own).
- Optional services of individual repos, for example the weather and Spotify in fogar-tv.

## Home Assistant

- **Integration** ([fogar-home-assistant](https://github.com/fogarhome/fogar-home-assistant)): Home Assistant opens the connection to the gateway (`/ws/ha`), so nothing is exposed at home. The gateway can read the house and run a closed set of actions through it; a switch in Home Assistant cuts the tunnel.
- **Assist**: the integration registers Fogar as a conversation agent for an Assist pipeline; each sentence goes to the gateway and the answer comes from its OpenClaw agent.
- **TTS**: fogar-speaker offers a Wyoming server (default port 20424) for Home Assistant's voice pipeline.

## Repository status

| Repo | Status |
|---|---|
| fogar-gateway, fogar-transcriber, fogar-openclaw, fogar-agent, fogar-tv, fogar-home-assistant, days, fogar-landing, fogar-skills | Active |
| jota-speaker (to `fogar-speaker`), jota-wake-trainer (to `fogar-wake-trainer`), jota-voice (to `fogar-voice`, postponed until it is cut down to a simple test client) | In migration: not renamed yet |
| jota-orchestrator | Archived. Replaced by OpenClaw. |
| jota-inference | Archived. Replaced by OpenClaw, with the language model it is configured to use. |
| jota-db | Archived. Replaced by the gateway's own database. jota-speaker can still use it as an auth backend until its migration removes that mode. |

Archived repos are read-only and kept for reference; new setups should not depend on them. Not renamed on purpose: the wake word `ok_jota`, the domain `jota-project.com`, dated historical documents and the archived repos' contents.
