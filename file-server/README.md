# file-server

Read-only file backend for the app's report view. When an answer mentions a
`.md` path, the app makes it tappable and fetches it from
`http://<host>:8643` — by default the Hermes API server's port **8642 replaced
by 8643** on the same host. The profile can also set an explicit file-server
address (useful behind a TLS reverse proxy or a different port).

```
GET /health
GET /api/files?path=<absolute path>      Authorization: Bearer <HERMES_FILE_KEY>
```

## Behaviour

- **Auth:** the request key must match `HERMES_FILE_KEY`, else
  `HERMES_FILE_KEY_FILE`, else `HERMES_API_KEY` / `HERMES_API_KEY_FILE`, else
  `.key` next to `file_server.py` (mode `600`, git-ignored). Prefer a
  dedicated random `HERMES_FILE_KEY` so a read-only file server does not share
  the full agent key; leave it unset to keep using `API_SERVER_KEY`.
  Repeated invalid keys from one client are rate limited (10 per minute → `429`).
- **Allowed roots:** `HERMES_FILE_ROOT` — colon-separated list of directories
  (default `~/projects`), resolved with `realpath`. Any path escaping them is
  refused (`404 path outside allowed roots`).
- **Types:** `.md` and `.txt` only; `.md` is served as `text/markdown`.
- **Size:** 2 MB cap by default (`HERMES_FILE_MAX_BYTES` overrides), answered
  with `413 file too large`.
- Interactive API docs (`/docs`, `/openapi.json`) are disabled.
- Errors use the Hermes error shape:
  `{"object":"hermes.error","error":{"code":"...","message":"..."}}`.

## Environment

| Variable | Default | Purpose |
|---|---|---|
| `HERMES_FILE_KEY` | — | Dedicated file-server bearer key (preferred) |
| `HERMES_FILE_KEY_FILE` | — | Key file path when `HERMES_FILE_KEY` is unset |
| `HERMES_API_KEY` | — | Fallback bearer key (wins over files) |
| `HERMES_API_KEY_FILE` | `./.key` | Fallback key file path when the env var is unset |
| `HERMES_FILE_ROOT` | `~/projects` | Colon-separated allowed roots |
| `HERMES_FILE_MAX_BYTES` | `2097152` | Size cap in bytes |

## Run

```bash
cd file-server
uv sync
export HERMES_FILE_KEY="..."       # dedicated random key (or HERMES_API_KEY=...)
export HERMES_FILE_ROOT="$HOME/projects"
uv run uvicorn file_server:app --host "$(tailscale ip -4)" --port 8643
```

Or keep the key in a file (mode 600):

```bash
printf '%s' "$API_SERVER_KEY" > .key && chmod 600 .key
```

Bind to the tailnet address (not `0.0.0.0`) so the port is not exposed outside
the VPN; if it must listen on `0.0.0.0`, restrict 8643 with the same firewall
rule as 8642 (`ufw allow in on tailscale0 to any port 8643 proto tcp`).

`hermes-file-server.service` is a ready-to-adapt systemd user unit.

## Tests

```bash
uv sync                     # installs the dev group (pytest, httpx)
uv run pytest -q
```

Dependencies: `fastapi`, `uvicorn` (pinned in `uv.lock`, Python ≥ 3.10).
