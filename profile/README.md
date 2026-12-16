# Fogar Home — an assistant for your home, with voice and screen

Fogar Home is a home assistant you talk to and see. Your devices (the TV, your Mac, Home Assistant, your phone) find the **Fogar Gateway** on your network, pair with it using a 6-digit code, and through it reach an agent that remembers what you tell it and acts on your home.

**Website:** [jota-project.com](https://jota-project.com)

Everything runs on your own hardware. What leaves your home depends on the providers you choose (see [Local first](#local-first)). The reasoning, memory, agents and tools live in [OpenClaw](https://github.com/openclaw/openclaw), an open-source AI orchestrator; this organization hosts the pieces around it.

## How it fits together

```
 Clients: Mac (fogar-agent) · TV (fogar-tv) · Home Assistant · phone (days)
    │  discover the gateway, pair with a code, then talk to it
    ▼
 Fogar Gateway  ── pairing, people and permissions, web panel, `fogar-gw` CLI
    │
    ├─► OpenClaw (agents, memory, tools)  ◄── fogar-openclaw plugin: device tools
    ├─► Speech-to-text:  fogar-transcriber (whisper.cpp)  ·  ElevenLabs  ·  off
    └─► Text-to-speech:  fogar-speaker (Kokoro)           ·  ElevenLabs  ·  off
```

Clients only talk to the gateway. The speech providers are chosen by whoever runs the gateway and can be swapped without touching any client; without voice, text keeps working.

## Local first

- The gateway keeps identity and configuration in a local SQLite database.
- `fogar-transcriber` and the speaker run on your machine, so audio stays in your network when you use them.
- Leaves the house only if you choose it: ElevenLabs for speech, the language model OpenClaw is configured with, and any tunnel or domain you use to reach the gateway from outside.

## Repositories

Status as of 2026-12-16. The migration from the old Jota names to Fogar is not finished; `jota-*` repos that are still listed have not been renamed yet.

| Repo | Status | What it is |
| :--- | :--- | :--- |
| [fogar-gateway](https://github.com/fogarhome/fogar-gateway) | Active | Front door: discovery and pairing, people and permissions, web panel, `fogar-gw` CLI, one-command install (Python). |
| [fogar-transcriber](https://github.com/fogarhome/fogar-transcriber) | Active | Streaming speech-to-text on whisper.cpp (C++, CUDA). Protocol 2, optional partials, per-person vocabulary support. |
| [fogar-openclaw](https://github.com/fogarhome/fogar-openclaw) | Active | OpenClaw plugin that gives the agent the tools of Fogar devices through the gateway. |
| [fogar-agent](https://github.com/fogarhome/fogar-agent) | Active | Mac client: Rust engine plus a menu-bar app (macOS first). |
| [fogar-tv](https://github.com/fogarhome/fogar-tv) | Active | The TV screen: a kiosk controlled from your phone and by the agent (Node.js). |
| [fogar-home-assistant](https://github.com/fogarhome/fogar-home-assistant) | Active (experimental) | Home Assistant integration: bridge to the gateway, Assist agent, `fogar.announce`. |
| [days](https://github.com/fogarhome/days) | Active (working name) | iPhone and Watch app (Swift 6, SwiftUI, local-first). |
| [fogar-landing](https://github.com/fogarhome/fogar-landing) | Active | The website (Next.js). |
| [fogar-skills](https://github.com/fogarhome/fogar-skills) | Active | Shared agent skills for every Fogar repo. |
| [jota-speaker](https://github.com/fogarhome/jota-speaker) | In migration (to `fogar-speaker`) | Streaming text-to-speech on Kokoro ONNX. Also speaks Wyoming for Home Assistant. |
| [jota-wake-trainer](https://github.com/fogarhome/jota-wake-trainer) | In migration (to `fogar-wake-trainer`) | Trains custom wake words for openWakeWord. The current wake word, `ok_jota`, is not renamed. |
| [jota-voice](https://github.com/fogarhome/jota-voice) | In migration (postponed) | Older voice client for macOS and Android (Termux). To be cut down to a simple test client and renamed then. |
| [jota-orchestrator](https://github.com/fogarhome/jota-orchestrator) | Archived | Former in-house orchestrator. Replaced by OpenClaw. |
| [jota-inference](https://github.com/fogarhome/jota-inference) | Archived | Former llama.cpp inference server. Replaced by OpenClaw. |
| [jota-db](https://github.com/fogarhome/jota-db) | Archived | Former identity and config service. The gateway keeps its own database. |

Archived repos are read-only and kept for reference. New setups should not depend on them. Private repos (brand assets, internal notes) are not listed.

## Build your own client

The gateway protocol is documented in [`fogar-gateway/docs/client-protocol.md`](https://github.com/fogarhome/fogar-gateway/blob/main/docs/client-protocol.md): discovery, pairing, scopes, voice and text sessions.

## Key docs

- [Fogar Gateway README](https://github.com/fogarhome/fogar-gateway#readme) — endpoints, pairing, people, configuration
- [Architecture](https://github.com/fogarhome/.github/blob/main/ARCHITECTURE.md) — the map of the system
- [fogar-transcriber API guide](https://github.com/fogarhome/fogar-transcriber/blob/main/clients/API_GUIDE.md)
- [Contributing](https://github.com/fogarhome/.github/blob/main/CONTRIBUTING.md) and [standards](https://github.com/fogarhome/.github/blob/main/STANDARDS.md)
