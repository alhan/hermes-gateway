# Self-hosting guide

Everything the phone needs: a Hermes Agent with its API server enabled, a
private network path to it, and optionally the file server and a voice API.

## 1. Hermes API server

On the machine that runs Hermes Agent:

```bash
hermes config set API_SERVER_ENABLED true
hermes config set API_SERVER_KEY "$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
hermes gateway stop && hermes gateway
```

The key is stored in `~/.hermes/.env` (mode 600). Verify from the server:

```bash
IP=$(tailscale ip -4)
curl -s http://$IP:8642/health
# -> {"status":"ok", ...}            (no auth required)

curl -s -H "Authorization: Bearer $API_SERVER_KEY" \
     http://$IP:8642/v1/capabilities | python3 -m json.tool | head -20
# features should include run_submission, run_events_sse, run_stop
```

- `404` on `/health` → API server not enabled / gateway not restarted.
- `401` on `/v1/capabilities` → key mismatch.
- Missing `run_*` features → the app still works in **compat** mode (chat
  completions only; no tool or reasoning events).

## 2. Network exposure

The listener must be reachable over Tailscale, not loopback:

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

Do **not** port-forward 8642/8643 or publish them on a public IP. One key per
machine; do not reuse a key across servers.

## 3. File server (optional)

Enables tapping `.md` paths in answers.

```bash
cd file-server
uv sync
export HERMES_FILE_KEY="$(openssl rand -hex 24)"   # dedicated file-server key (recommended)
export HERMES_FILE_ROOT="$HOME/projects"      # colon-separated multiple roots allowed
uv run uvicorn file_server:app --host "$(tailscale ip -4)" --port 8643
```

Verify:

```bash
curl -s http://$(tailscale ip -4):8643/health
curl -s -H "Authorization: Bearer $HERMES_FILE_KEY" \
     "http://$(tailscale ip -4):8643/api/files?path=$HOME/projects/README.md"
```

For a systemd user service see `file-server/hermes-file-server.service`. All
options (`HERMES_FILE_KEY_FILE`, `HERMES_API_KEY` fallback, `HERMES_FILE_MAX_BYTES`) are in
[`file-server/README.md`](file-server/README.md).

The app derives the file-server URL from the profile address by swapping
`:8642` → `:8643`. If you use a different host/port/path (nginx, TLS), fill in
the profile's **Dosya sunucusu adresi** field instead. When the file server
uses a dedicated `HERMES_FILE_KEY`, enter it in the profile's **Dosya sunucusu
anahtarı** field (leave blank to reuse the API key).

## 4. Voice API (TTS / STT)

Voice is optional and bring-your-own. In **Settings → Sesli Okuma (TTS)** and
**Sesli Giriş (STT)** pick a provider:

### Custom API (self-hosted)

Point the app at an HTTP server you run. Contract:

| Method | Path | Request | Response |
|---|---|---|---|
| `GET` | `/health` | — | `{"voices": ["name", ...]}` (or `{"builtin": [...]}`). Optional; used to populate the voice picker. |
| `POST` | `/tts` | JSON `{"text": "...", "voice": "name"}` (`voice` omitted when unset in the app) | `audio/wav` bytes |
| `POST` | `/stt` | multipart form field `file` (16 kHz mono AAC/m4a) | JSON `{"text": "..."}` |

Empty address = feature off. Text sent to `/tts` is the answer stripped of
markdown and clamped to 2000 characters. Any server implementing this contract
works — a FastAPI + Whisper and/or VoxCPM-style server, a local GPU box, etc.
There is no bundled server implementation.

### DeepSeek cloud

Set provider to **DeepSeek (bulut)** and paste one API key (shared by TTS and
STT, stored in Android Keystore):

- TTS: `POST https://api.deepseek.com/v1/tools/tts` (`stella` / `tide` voices,
  WAV). Billed per 10K characters; **Turkish voice is not supported** (zh/en/ja/ko…).
- ASR: `POST https://api.deepseek.com/v1/tools/asr` (16-bit PCM WAV, ≤120 s,
  ≤8 MiB, language auto-detected). The app stops recording at 115 s and refuses
  files over 8 MiB.

Text and recordings go to DeepSeek's servers when these providers are selected.
See DeepSeek's API documentation and pricing for current rates and terms.

## 5. Reverse proxy without Tailscale (optional)

`server/` contains a sample nginx TLS config. Remember to:

- keep the bearer key unguessable and rotated,
- never expose 8642/8643 directly,
- set the profile's file-server address explicitly when using a path-based proxy
  (the port-swap default does not apply).

## Troubleshooting

| Symptom | Check |
|---|---|
| `404` on `/health` | API server enabled? gateway restarted? wrong port? |
| `401` | key mismatch (copy from `~/.hermes/.env`) |
| Phone cannot reach server | Tailscale running on the phone and in the same tailnet; battery optimisation allowed for Tailscale |
| Tapped `.md` fails to open | file server running on 8643? key same? path inside allowed roots? |
| TTS/STT button missing | address/key empty in Settings → feature is off |
| TTS silent on DeepSeek | Turkish text is unsupported; check the key and account balance |
