# Hermes Gateway (Android)

An Android chat client for a [Hermes Agent](https://hermes-agent.nousresearch.com/docs)
API server. The app talks to a Hermes agent over a private Tailscale network —
no relay server, no cloud account, no proxy: the phone connects directly to
`http://<tailscale-ip>:8642` and authenticates with a bearer API key.

> Unofficial community client. Not affiliated with or endorsed by Nous Research.

Hermes keeps the tools, memory and skills; this app is the remote control
(keyboard, transcript view, run control, notifications, voice).

## Features

- **Multiple Hermes profiles** — one card per machine (name, address, API key,
  optional file-server address), each with a connection test.
- **Runs API with SSE** — `POST /v1/runs` + `GET /v1/runs/{id}/events`; tool
  calls appear as chips while the agent works.
- **Async runs** — send a message, close the app, reopen later: the answer is
  fetched from the server transcript. A "running on server" badge is shown
  while the run is still in flight.
- **Background notifications** — with a run still pending, a foreground-service
  monitor polls the server and posts a local notification when the run
  finishes, needs approval or fails. See "Background notifications" below.
- **Tool chips + detail sheet** — tool name/state, primary argument, result
  summary (≤500 chars), duration; "fetch full result" pulls the whole body from
  the transcript.
- **Reasoning blocks** — the agent's thinking, collapsed by default.
- **Approval cards** — when a run waits for confirmation, choose in the app.
- **Markdown rendering** with syntax-highlighted code blocks and copy button.
- **Report view** — `.md` paths in answers become tappable and open as rendered
  markdown fetched from the optional file server.
- **Local session index and message cache** — instant reopen; refresh from the
  server when the transcript moved on.
- **Model catalog** — pick model and provider per message; the model actually
  served is shown when it differs from the request.
- **Voice output (TTS)** — read an answer aloud (button on the bubble, or
  "auto-read when the answer arrives"). Provider: your own HTTP API or DeepSeek
  cloud. Generated audio is cached on the device for 30 days.
- **Voice input (STT)** — microphone button records and appends the transcript
  to the input field (you still press send). Provider: your own HTTP API or
  DeepSeek cloud.
- **QR pairing** — scan a connection QR generated on the host (see root
  `scripts/hermes-qr.py`).
- **Compat fallback** — servers without the runs API fall back to
  `POST /v1/chat/completions` (streaming text, no tool/reasoning events).

The UI is currently Turkish only.

## Requirements

- Android phone, **Android 8.0 (API 24)** or newer, with **Tailscale** installed
  and logged into the same tailnet as the server.
- A machine running **Hermes Agent** with its **API server** enabled (port
  8642) — see [../SELF-HOSTING.md](../SELF-HOSTING.md).
- To build: Flutter stable (Dart `^3.12.2`; tested with Flutter 3.44.7), JDK 17,
  Android SDK with platform **37** (`compileSdk = 37`). The Gradle wrapper is
  included; AGP 9.1.1 / Gradle 9.3.1. If your SDK manager names the platform
  `android-37.0`, AGP still expects `android-37` — a symlink in
  `$ANDROID_HOME/platforms` fixes it.

## Server side

Enable the API server and set a bearer key on the machine running Hermes:

```bash
hermes config set API_SERVER_ENABLED true
hermes config set API_SERVER_KEY "$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
hermes gateway stop && hermes gateway
```

Verify from the server itself:

```bash
IP=$(tailscale ip -4)
curl -s http://$IP:8642/health
# → {"status":"ok", ...}    (no auth required)

curl -s -H "Authorization: Bearer $API_SERVER_KEY" \
     http://$IP:8642/v1/capabilities | python3 -m json.tool | head -20
# → features must include run_submission, run_events_sse, run_stop
```

- `404` on `/health` → the API server is not enabled / gateway was not restarted.
- `401` on `/v1/capabilities` → key mismatch.
- Missing `run_*` features → the app still works in **compat** mode
  (chat completions only; no tool or reasoning events).

### Network exposure

The listener must be reachable over Tailscale, not on loopback:

```bash
ss -tlnp | grep 8642
# good:  100.x.y.z:8642     (tailnet address only)
# also:  0.0.0.0:8642       (restrict it with a firewall, see below)
# bad:   127.0.0.1:8642     (the phone can never reach it)
```

If the gateway listens on `0.0.0.0`, restrict the port to the tailnet:

```bash
sudo ufw allow in on tailscale0 to any port 8642 proto tcp
```

Do **not** port-forward 8642 or publish it on a public IP. One key per machine;
do not reuse a key across servers.

### File server (optional)

When the agent references a `.md` path, the app opens it through the Hermes
file server on port **8643** of the same host (base URL port swapped
8642 → 8643). If the profile's **Dosya sunucusu adresi** field is filled, that
URL is used instead (needed behind a path/TLS reverse proxy). If the server is
not running, tapped paths simply fail to load; chat is unaffected. See
[../file-server/README.md](../file-server/README.md).

## Phone side

1. Install Tailscale on the phone, log in, keep the VPN on. Allow Tailscale to
   run in the background (Android battery optimisation may kill it, and then no
   server is reachable).
2. Open the app → **+** → fill in the profile:
   - **Name** — e.g. "Home server", "GPU box".
   - **Address** — `http://<tailscale-ip>:8642` (e.g. `http://100.x.y.z:8642`).
   - **File server address** (optional) — blank uses the 8642→8643 port swap.
   - **API key** — the `API_SERVER_KEY` from `~/.hermes/.env`.
   - **Model** — profile default model id (usually `hermes-agent`).
3. Tap the **connection test** button on the profile card:
   `Bağlı ✓ runs=true stream=true reasoning=...` means the server exposes the
   runs API; `compat` means it does not.
4. **Model catalog** (Settings → Model Katalogu → Ekle), once, shared by all
   profiles:
   - **Label** — what you see in the app.
   - **Model** — the server-side model id (e.g. `deepseek-chat`).
   - **Provider** — provider slug as shown by `/api/model/options`
     (display name, case-sensitive; empty = Hermes default). The provider must
     be installed and keyed **on that machine**.
5. Open the profile → new chat → send a message. The info line shows an `runs`
   chip and, after the turn, `ctx` / `out` token chips. A purple `→ model` chip
   appears when the server served a different model than requested.

The session list is loaded from the server once per visit to the home screen;
page transitions only re-read the local index. Use the refresh button in the
app bar (or pull down on the list) to re-check the server.

### Permissions

| Permission | Why |
|---|---|
| `INTERNET` | talk to the Hermes API server, file server, voice API |
| `CAMERA` | optional QR pairing only (camera is never used otherwise) |
| `RECORD_AUDIO` | voice input (STT) while you hold the recording button; the clip is sent only to the configured STT provider |
| `POST_NOTIFICATIONS` | background run notifications (Android 13+ asks at runtime) |
| `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `WAKE_LOCK` | run monitor while a pending run is being tracked |

### QR pairing

Instead of typing the fields, generate a connection QR on the host and scan it
in the profile form (**QR kodu ile ekle**):

```bash
python3 scripts/hermes-qr.py --name "Home server"   # QR printed in the terminal
```

The script takes the tailnet address from `tailscale ip -4` and the key from
`~/.hermes/.env` (or `HERMES_API_KEY`), and does not print the key itself. It
needs the `qrcode` package (`pip install qrcode`). Payload format:

```
hermes://connect?name=<name>&url=<http://ip:8642>&key=<API_SERVER_KEY>
```

A JSON object with `name`/`url`/`key` is accepted too; a missing scheme becomes
`http` and a missing port becomes `8642`. The QR carries the key — show it on a
screen you trust and do not keep screenshots of it.

## Voice (TTS and STT)

Voice is optional and off until configured: **Settings → Sesli Okuma (TTS)** and
**Sesli Giriş (STT)** each have a provider selector.

### Custom API (self-hosted)

Choose **Özel API (kendi sunucum)** and enter the base URL of a server you run.
The app calls:

| Method | Path | Request | Response |
|---|---|---|---|
| `GET` | `/health` | — | `{"voices": ["name", ...]}` (or `{"builtin": [...]}`) — optional; populates the voice picker (**Sesleri sunucudan al**) |
| `POST` | `/tts` | JSON `{"text": "…", "voice": "name"}` — `voice` omitted when "Sunucu varsayılanı" is selected | `audio/wav` bytes |
| `POST` | `/stt` | multipart form field `file` — 16 kHz mono AAC (m4a) | JSON `{"text": "…"}` |

- Answer text is stripped of markdown and clamped to **2000 characters**; a
  notice appears when an answer was longer.
- Generated WAV files are cached on the device (`tts_cache/`, 30-day retention).
- Any server implementing this contract works (local GPU box, VoxCPM/Whisper
  style, a gateway in front of another cloud). No reference server ships with
  this repository.
- Empty address = feature off (buttons hidden).

### DeepSeek cloud

Choose **DeepSeek (bulut)** and paste one DeepSeek API key (the field is shared
by TTS and STT, stored in Android Keystore, never in profile JSON).

- **TTS:** `POST https://api.deepseek.com/v1/tools/tts` with
  `{text, voice_id: stella|tide, format: wav}`. Billed per 10K characters.
  **Turkish is not among the supported voice languages** (zh/en/ja/ko…), and
  the app still applies the 2000-character clamp. DeepSeek returns a WAV with
  placeholder (`0xFFFFFFFF`) stream sizes; the app rewrites them to real sizes
  before playback/cache so Android MediaPlayer accepts the file.
- **ASR:** `POST https://api.deepseek.com/v1/tools/asr` with the recording
  (16-bit PCM WAV, 16 kHz mono). Limits: **120 s / 8 MiB**, language
  auto-detected. Recording auto-stops at 115 s and clips over 8 MiB are
  rejected before upload.

Using these providers sends answer text / recordings to `api.deepseek.com`.

### Behaviour

- **Auto-read** (switch, off by default): when an answer transitions to
  complete it is spoken immediately; restored history is not spoken.
- Playback stops when the screen/app is backgrounded (no background audio
  service).
- A new speak request or tapping the stop button cancels the previous one
  (stale responses are dropped by request id).

## Background notifications

When a run is still pending after the chat screen detaches, the app starts a
`dataSync` foreground service (separate Flutter engine, `exported=false`,
survives task removal) that polls `GET /v1/runs/{id}` every 8 seconds. A
notification is posted when the run completes, needs approval or fails, and is
suppressed while you are actively watching the run.

- Notification ids are derived from the run id, so updates replace rather than
  stack.
- Tapping a notification opens the session (including cold start).
- Android may kill foreground services under memory pressure; Android 15+
  limits `dataSync` foreground services in time, and aggressive battery
  optimisers may stop the monitor — the answer remains on the server and is
  fetched the next time you open the session.
- Works without Google Play services (local notifications only, no FCM).

## Build from source

```bash
flutter pub get
flutter analyze
flutter test                  # unit tests (live tests skip without env)
flutter build apk --debug     # app-debug.apk
flutter build apk --release   # needs a signing config, see below
```

Version lives in `pubspec.yaml` (`version: X.Y.Z+N`) and is bumped on every
build.

Release signing is read from `android/key.properties`, which is **not** in the
repository (`.gitignore` blocks `key.properties`, `*.jks`, `*.keystore`):

```properties
storeFile=<path-to-keystore>
storePassword=<password>
keyAlias=<alias>
keyPassword=<password>
```

Without `key.properties` the release build is signed with the **debug key** so
it still builds — do not distribute such an APK.

Live tests need a reachable server and are skipped without it:

```bash
HERMES_BASE_URL=http://100.x.y.z:8642 HERMES_API_KEY=... flutter test test/live_api_test.dart
HERMES_BASE_URL=http://100.x.y.z:8642 HERMES_API_KEY=... flutter test test/live_fallback_test.dart
```

`HERMES_API_KEY` falls back to `$HERMES_HOME/.env` (or `~/.hermes/.env`), so a
local server with the key already configured needs only `HERMES_BASE_URL`.

## How it works

```
Android app (Flutter, package hermes_gateway)
   │  HTTP + SSE over Tailscale, port 8642
   ▼
Hermes API server (per machine, bearer auth)
   │
   ▼
Hermes agent runtime (tools, memory, skills)
```

Endpoints used:

| Endpoint | Purpose |
|---|---|
| `GET /health` | connection test |
| `GET /v1/capabilities` | feature discovery (runs, streaming, reasoning) |
| `POST /v1/runs` | submit a turn (`conversation`/`session_id` names the thread) |
| `GET /v1/runs/{id}/events` | SSE: `message.delta`, `message.interim`, `tool.started`, `tool.completed`, `reasoning.available`, `approval.request`, `run.completed` |
| `GET /v1/runs/{id}` | status polling when the stream was detached |
| `POST /v1/runs/{id}/stop` | stop request |
| `POST /v1/runs/{id}/approval` | answer an approval request |
| `GET /api/sessions`, `GET /api/sessions/{id}/messages` | session list and transcript restore |
| `GET /api/model/options` | model/provider inventory |
| `POST /v1/chat/completions` | compat fallback |

- The API key is kept in Android Keystore (flutter_secure_storage); it is not
  written into the profile JSON.
- Closing the app mid-run is supported by design: the run keeps going on the
  server, a pending-run record survives on the device, and the transcript is
  re-fetched on the next open (or a notification arrives if the monitor is
  running).

## Known behaviour and limitations

- **Reasoning appears live only when the server sends it.** The runs stream
  carries `reasoning.available`; providers that stream native reasoning
  (`reasoning_content`) produce no reasoning event on that stream, so the
  thinking block shows up after reopening the session. Chat-completions compat
  mode streams reasoning live.
- **Restored turns** merge consecutive assistant transcript rows into one bubble
  in a session opened from history; live, the turn grows as one bubble with
  tool chips side by side.
- **Stop is cooperative.** The local stream stops immediately; the server run is
  asked to stop and may finish its current step. The UI does not claim a
  guaranteed token cut.
- **No automatic reconnect.** If Tailscale drops mid-run the stream falls to
  pending; use the refresh action in the app bar when the network is back.
- **Deleting a session deletes the device index, message cache and the server
  transcript** for that thread.
- **TTS clamps to the first 2000 characters** of an answer.
- **No background audio and no background recording.**
- Compat mode shows no tool or reasoning events (the server exposes no runs
  API).
- Tailscale IPs are stable per machine, but re-registering a node changes it —
  update the profile address in that case.
- UI strings are Turkish only; no screen-reader labels yet.

## Security notes

- One API key per machine; rotate by setting a new `API_SERVER_KEY` and
  restarting the gateway, then updating the profile.
- Keep 8642/8643 reachable only from the tailnet (bind address or a firewall rule on the Tailscale interface).
- **Cleartext HTTP is enabled app-wide** (`android:usesCleartextTraffic="true"`)
  because the server address is a user-supplied tailnet IP and network security
  config cannot express CIDR ranges. The intended transport is Tailscale's
  WireGuard tunnel; if you expose the API server publicly, put TLS in front
  (see `server/`) and use an `https://` profile URL.
- The app stores no credentials in source; there are no default hosts, no
  telemetry, and no third-party services in the request path except the voice
  provider you configure (DeepSeek or your own server).
- The DeepSeek API key and per-profile API keys live in Android Keystore.
- QR payloads contain the API key in plain text — treat them like the key.

## Contributing

This package is part of the Hermes Gateway repository — see
[../CONTRIBUTING.md](../CONTRIBUTING.md). Security issues:
[../SECURITY.md](../SECURITY.md).

## License

MIT — see [../LICENSE](../LICENSE). Change history: [../CHANGELOG.md](../CHANGELOG.md).
Dependency licenses: [../THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md).
