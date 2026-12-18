# Changelog

All notable changes to this project are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The build number
after `+` is bumped on every build, the semantic version only on real changes.

## [Unreleased]

## [0.10.0] - 2026-12-18

### Added
- Biometric app lock (`local_auth`): unlock on launch and before `session`/`always`
  approval answers; toggle in Settings → "Uygulama kilidi (biyometrik)".
- Optional per-profile file-server key (`HERMES_FILE_KEY` / profile's
  "Dosya sunucusu anahtarı"), falling back to the API key when empty.
- Approval confirmation dialog for `session`/`always` showing the full command.

### Changed
- Approval card shows the complete command in a scrollable monospace box (no
  400-character truncation).
- Agent markdown images are never loaded from the network; they render as
  `[resim: url]` placeholders. External links require confirmation showing the
  target host and only open for `http`/`https`; `hermesfile://` flow unchanged.
- Scheme-less profile/QR hosts prefer `https` except Tailscale/localhost hosts;
  explicit cleartext `http://` to non-tailnet hosts asks for confirmation at
  profile save. Empty API keys no longer send an `Authorization` header.
- Debug logs are suppressed in release builds via `logDebug`.
- `file-server`: `HERMES_FILE_KEY` / `HERMES_FILE_KEY_FILE` preferred over the
  shared API key, size check via `stat()` before reading, and per-client rate
  limit on repeated invalid keys (`429`).
- CI also runs `flutter test --exclude-tags live`, builds the release APK with
  debug signing (`-PallowDebugSigning=true`), and checks reference files.
- Release builds without `key.properties` now fail unless debug signing is
  explicitly allowed.

### Fixed
- Session/profile deletion removes message caches and pending-run records
  (previously orphaned in secure storage).
- STT temporary recording files are deleted after transcription.
- `stop()` keeps the pending-run record and reports an error when the server
  stop request fails instead of pretending the run stopped.
- SSE stream decoding is UTF-8 safe across chunk boundaries and local cancel
  aborts silent streams immediately (`CancelToken`).
- Android backups disabled (`allowBackup=false`, data extraction rules).

## [0.9.0] - 2026-12-18

### Added
- **Custom voice API is now a first-class provider**: TTS/STT provider is
  labelled "Özel API (kendi sunucum)"; the TTS voice list is fetched from the
  server's `GET /health` (`voices` / `builtin`) instead of being hard-coded, and
  an empty voice sends no `voice` field (server default).
- **Per-profile file-server address** (`fileServerUrl`) with fallback to the
  8642→8643 port swap — needed behind TLS/path reverse proxies.
- Voice usage notices: TTS truncation (>2000 chars), DeepSeek ASR auto-stop at
  115 s and 8 MiB upload guard.
- In-app open-source license page (Settings → Açık kaynak lisansları).
- Unit tests for TTS text cleaning, voice-list parsing, WAV header fixing and
  profile JSON round-trip.
- Repository meta: CI workflow, issue/PR templates, Dependabot,
  CODE_OF_CONDUCT, SUPPORT, THIRD_PARTY_LICENSES, SELF-HOSTING guide.

### Changed
- DeepSeek API key is a single shared field for TTS and STT with privacy/cost
  notes; TTS/STT helper texts describe the configured provider.
- `file-server`: `HERMES_FILE_ROOT`, `HERMES_API_KEY`, `HERMES_API_KEY_FILE`,
  `HERMES_FILE_MAX_BYTES` env configuration, constant-time key compare,
  FastAPI docs disabled, systemd unit example, pytest suite.
- Android application id changed to `io.github.alhan.hermes_gateway`.
- Release build without `key.properties` now signs with the debug key (the old
  fallback path pointed at a non-existent keystore).
- README/CHANGELOG/security docs updated to match current behaviour (removed
  stale notes about restored turns and cleartext scope).

## [0.8.2] - 2026-12-18

### Fixed
- DeepSeek TTS WAV playback on Android: DeepSeek returns placeholder stream
  lengths (`0xFFFFFFFF`) in the RIFF/data headers, which MediaPlayer rejects;
  the cache now rewrites them to real sizes. DeepSeek cache key bumped to
  `ds2:` so previously broken cached files are ignored.

## [0.8.1] - 2026-12-18

### Added
- Voice provider selection for TTS and STT: custom self-hosted API (previous
  behaviour) or DeepSeek cloud (`/v1/tools/tts`, `/v1/tools/asr`) with one
  shared DeepSeek API key stored in secure storage.
- STT records 16 kHz mono WAV for DeepSeek (m4a remains for custom STT).
- Error messages now surface the server's message for Dio errors.

## [0.8.0] - 2026-12-18

### Added
- Background notifications for pending runs: `flutter_foreground_task`
  dataSync monitor + local notifications; pending-run record written at 202 so
  it survives process death; two-tap suppression model so a foreground chat is
  not double-notified; tap opens the session (cold start included).
- Native plugin registration for the task engine via `HermesApplication`.

### Changed
- Android toolchain: AGP 9.1.1, Gradle 9.3.1, compileSdk 37, core library
  desugaring, Gradle heap 4G.

## [0.7.0] - 2026-12-17

### Added
- Voice input (STT): microphone button in the message row records 16 kHz mono
  audio and posts it to `POST {stt_url}/stt`; transcript is inserted into the
  input field.

## [0.6.1] - 2026-12-17

### Added
- Third TTS voice `vox` and "auto-read when the answer arrives" switch
  (`tts_autoplay`, off by default).

## [0.6.0] - 2026-12-17

### Added
- On-device TTS cache (`tts_cache/<sha1(voice,text)>.wav`) with 30-day sweep;
  repeated playback no longer calls the server.
- TTS button state moved to `ValueNotifier` so only the button row rebuilds.

## [0.5.9] - 2026-12-17

### Added
- Voice output (TTS): per-answer speak/stop button, `POST {tts_url}/tts`
  request, markdown stripping, 2000-char clamp, stale-response guard.
- Scroll to bottom after session restore.

## [0.5.8] - 2026-12-11

### Fixed
- Context-size estimate (M-007): exact for tool-less runs; for tool runs a
  post-stream transcript refinement with previous context extrapolation.
- Approval request body now always includes `execution_generation`, and pending
  approvals are rebuilt from `pending_controls` (with legacy `approval`
  fallback).

## [0.5.7] - 2026-12-11

### Fixed
- Approval responses returned 400: server requires
  `{request_id, execution_generation, choice}`; generation is taken from the
  event or run status.

## [0.5.6] - 2026-12-11

### Changed
- Context-size formula: derived from run `usage` (input + cache_read tokens)
  instead of a `chars/4` guess.

## [0.5.5] - 2026-12-11

### Fixed
- Estimated-context flag persisted with sessions so the home list and the chat
  header agree; home backfill writes to the store.

## [0.5.4] - 2026-12-11

### Changed
- Restored sessions merge consecutive assistant transcript rows into one
  bubble; tool chips sit side by side there as in live turns.
- Context chip shows exact `input_tokens` for tool-less runs and a `~` estimate
  for tool-loop runs.

## [0.5.1] - 2026-12-05

### Changed
- The session list loads once when the screen appears (health + server merge).
  Page transitions, returning to the foreground and renaming a session only
  re-read the local index — no network round trip. Server state is refreshed
  only by the app-bar refresh button or pull-to-refresh.

### Fixed
- Every rebuild of the home screen re-issued the health check, the server
  session merge and the detail backfill; the result of the first load is now
  cached in the list state.

## [0.5.0] - 2026-12-05

### Added
- **QR pairing** — a connection QR generated on the Hermes host
  (`scripts/hermes-qr.py`) can be scanned from the profile form to fill name,
  address and API key in one step. Payload format:
  `hermes://connect?name=…&url=…&key=…` (JSON with the same fields is accepted).
- **Version in the UI** — the settings screen shows the running
  `version+build` (from `package_info_plus`).

## [0.4.0] - 2026-10-21

### Added
- Tool chips in a wrapping row with a detail sheet: tool name and state,
  primary argument, result summary (≤500 chars), duration, error flag, copy,
  and "fetch full result" from the transcript.
- Approval cards for runs waiting on a confirmation, including restore after the
  app was closed while the run was pending.
- Contrast fix for reasoning text (≥5:1 at 12 px italic).

### Changed
- Session restore fills tool detail data (argument preview from the assistant
  row, result preview from the tool row).

## [0.3.19] - 2026-10-11

### Added
- Async runs: closing the app mid-run no longer loses the answer. A pending-run
  record plus a status poll fetch the server transcript on the next open; the
  home screen badges runs still processing on the server.
- Stop button with honest cooperative semantics (`POST /v1/runs/{id}/stop`).

### Changed
- Mid-turn commentary (`message.interim`) is kept apart from reasoning, so the
  answer is not printed twice.

## Earlier (0.3.x)

- Markdown rendering with highlighted code blocks and copy button; `.md` report
  paths in answers become tappable and open in a full-screen popup served by the
  Hermes file server (port 8643).
- Session delete removes the device index, the message cache and the server
  transcript.
- Multiple profiles with connection test; model catalog shared across profiles;
  served-model indicator; context/output token chips.
- Compat fallback to `POST /v1/chat/completions` when the server has no runs API.
