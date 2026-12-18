# Security Policy

## Reporting

Do not open a public issue for a vulnerability. Report it privately through
GitHub's **Security → Report a vulnerability** (private vulnerability reporting)
on this repository, with: affected version, platform, reproduction steps, and
impact. Expect an acknowledgement within a few days.

## Scope

This repository contains the Android client (`HermesGateway/`), the optional
read-only report backend (`file-server/`) and a sample nginx proxy (`server/`).
Security depends on:

- **Tailscale** (or a TLS reverse proxy) providing the encrypted, authenticated
  transport.
- The **Hermes API server** key (`API_SERVER_KEY`), one per machine.
- The phone's storage: per-profile keys and the optional DeepSeek API key are
  kept in Android Keystore (`flutter_secure_storage`), not in profile JSON or
  source.
- The file server's key: `HERMES_FILE_KEY` (dedicated random key, preferred)
  or its mode-600 key file (`HERMES_FILE_KEY_FILE`); when unset it falls back
  to the API server key (`HERMES_API_KEY` / `HERMES_API_KEY_FILE` / `.key`).

## Deployment expectations

- Keep ports 8642/8643 reachable only from the tailnet — by bind address or a
  firewall rule on the Tailscale interface. Never port-forward or publish them.
- Use a separate, random key per machine; rotate by setting a new
  `API_SERVER_KEY`, restarting the gateway, updating the file server env/key and
  the app profile.
- **The app allows cleartext HTTP app-wide** (`usesCleartextTraffic="true"`):
  network security config cannot express CIDR ranges, so the tailnet is the
  boundary. Plain HTTP is intended only inside WireGuard/Tailscale. If you reach
  the server over the public internet, terminate TLS (see `server/`) and use an
  `https://` profile URL.
- Connection QR codes and their screenshots carry the API key in plain text.
- Voice providers are user-configured: selecting DeepSeek cloud sends answer
  text (TTS) and recordings (STT) to `api.deepseek.com`; selecting a custom API
  sends them to the URL you enter. No voice data goes anywhere else.
- The background run monitor runs a `dataSync` foreground service that polls
  the configured API server for pending run status only.

## Handling a leaked key

Revoke first (new `API_SERVER_KEY`, gateway restart, file-server env/key
update), then check the server's logs for unexpected runs. The key only grants
what the Hermes agent itself can do, so treat a leak as full agent access on
that machine.
