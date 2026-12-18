# Hermes Gateway

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Android 8.0+ (API 24)](https://img.shields.io/badge/Android-8.0%2B%20(API%2024)-3ddc84?logo=android&logoColor=white)
![Flutter](https://img.shields.io/badge/Flutter-Dart%203.12%2B-02569B?logo=flutter&logoColor=white)

A self-hosted remote control for [Hermes Agent](https://hermes-agent.nousresearch.com/docs):
an Android chat client plus two small services that make its report and voice
features work, talking to a Hermes agent over a private Tailscale network — no
cloud account, no relay: the phone connects straight to
`http://<tailscale-ip>:8642` with a bearer key.

> Unofficial community client. Not affiliated with or endorsed by Nous Research.

```
phone (Android app) ──Tailscale──▶ Hermes API server :8642   (the agent)
                                   Hermes file server :8643  (optional, .md/.txt)
                                   TTS/STT API (your own or DeepSeek, optional)
```

## What you get

- **Chat with a running Hermes agent** — runs API + live SSE stream, tool-call
  chips with detail sheets, approval cards, model/catalog picker, async runs
  that survive closing the app, session list with transcript restore.
- **Background notifications** — when the app is closed and a run finishes,
  needs approval or fails, a foreground-service monitor notifies you.
- **Report view** — `.md` paths in answers open as rendered markdown fetched
  from the optional read-only file server.
- **Voice** — read answers aloud (TTS) and dictate messages (STT), with two
  provider choices: your own HTTP API (self-hosted TTS/STT server) or DeepSeek's
  cloud `/v1/tools/tts` and `/v1/tools/asr` endpoints (paid, one API key).
- **No accounts, no telemetry** — the server address is yours; secrets live in
  Android Keystore (Flutter secure storage).

The app UI is currently Turkish only; code, docs and issues are English.

## Repository layout

| Path | What it is |
|---|---|
| [`HermesGateway/`](HermesGateway/README.md) | The Android app — Flutter package `hermes_gateway`. **Start here** |
| [`file-server/`](file-server/README.md) | FastAPI read-only file backend on port 8643; serves `.md`/`.txt` under configurable roots |
| [`server/`](server/README.md) | Sample nginx reverse proxy for the VPN-less scenario (not part of the default setup) |
| [`scripts/`](scripts) | Local helpers: emulator + APK install, QR pairing payload, launcher icons |
| [`SELF-HOSTING.md`](SELF-HOSTING.md) | Server-side setup guide: API server, Tailscale, firewall, file server, voice API contract |

## Quick start

1. **Server** — on the machine running Hermes Agent:

   ```bash
   hermes config set API_SERVER_ENABLED true
   hermes config set API_SERVER_KEY "$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
   hermes gateway stop && hermes gateway
   curl -s http://$(tailscale ip -4):8642/health         # {"status":"ok",...}
   ```

2. **File server (optional)** — enables tapping `.md` paths in answers:

   ```bash
   cd file-server && uv sync
   export HERMES_API_KEY=...                    # same key as API_SERVER_KEY
   uv run uvicorn file_server:app --host "$(tailscale ip -4)" --port 8643
   ```

3. **Phone** — build and install the APK (see below), add a profile (address
   `http://<tailscale-ip>:8642`, key from `~/.hermes/.env`), test the
   connection, pick a model. The profile form also scans a connection QR printed
   by `python3 scripts/hermes-qr.py`.

Full server, network, firewall, voice and troubleshooting details:
[`SELF-HOSTING.md`](SELF-HOSTING.md) and
[`HermesGateway/README.md`](HermesGateway/README.md).

Building the app: `cd HermesGateway && flutter pub get && flutter build apk --debug`.
Version lives in `HermesGateway/pubspec.yaml`; signing material
(`key.properties`, `*.jks`) is never committed.

## Known behaviour

- **Reasoning is not live** for providers that stream native `reasoning_content`:
  the runs event stream does not carry it, so the thinking block appears after
  reopening the session.
- **Stop is cooperative** — the local stream stops at once; the server run is
  asked to stop and may finish its current step.
- **Voice providers are bring-your-own.** No TTS/STT server is bundled; the
  app speaks to the endpoints you configure. DeepSeek cloud voice is billed by
  DeepSeek (see [HermesGateway/README.md](HermesGateway/README.md#voice-tts-and-stt)).
- **Cleartext HTTP is allowed app-wide** (`usesCleartextTraffic="true"`) because
  the server address is a user-supplied tailnet IP. Use Tailscale or TLS; do not
  enter a public plain-HTTP address.

## Security

Tailscale (or TLS in front of the API server) provides the transport; each
machine has its own `API_SERVER_KEY`, kept in Android Keystore on the phone and
`HERMES_API_KEY`/`.key` on the server. Ports 8642/8643 must be reachable only
from the tailnet. See [SECURITY.md](SECURITY.md).

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) — setup, tests, version rule, Conventional
Commits, no secrets in diffs. Change history in [CHANGELOG.md](CHANGELOG.md).
Dependency licenses: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## License

MIT — see [LICENSE](LICENSE).
