"""HermesGateway file-read backend.

GET /health
GET /api/files?path=<abs> — Bearer auth, allowed roots, .md/.txt, size cap,
realpath traversal guard.

Environment:
  HERMES_FILE_ROOT       colon-separated allowed roots (default ~/projects)
  HERMES_FILE_KEY        file-server bearer key (preferred)
  HERMES_FILE_KEY_FILE   path to the file-server key file (mode 600)
  HERMES_API_KEY         fallback bearer key (then HERMES_API_KEY_FILE, ./.key)
  HERMES_API_KEY_FILE    path to the key file (mode 600)
  HERMES_FILE_MAX_BYTES  size cap in bytes (default 2 MiB)
"""
import asyncio
import hmac
import os
import time
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, Response

_DEFAULT_MAX_BYTES = 2 * 1024 * 1024
_SUFFIXES = (".md", ".txt")
_KEY_FILE = Path(os.path.dirname(os.path.abspath(__file__))) / ".key"
_AUTH_FAIL_LIMIT = 10
_AUTH_FAIL_WINDOW = 60.0
_auth_failures: dict[str, list[float]] = {}

app = FastAPI(
    title="hermes-file-server",
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)


def _err(status: int, msg: str, code: str) -> Response:
    return JSONResponse(
        status_code=status,
        content={"object": "hermes.error", "error": {"code": code, "message": msg}},
    )


def _roots() -> tuple[Path, ...]:
    raw = os.environ.get("HERMES_FILE_ROOT", "").strip()
    parts = [p for p in raw.split(":") if p.strip()] if raw else []
    if not parts:
        parts = [os.path.expanduser("~/projects")]
    return tuple(Path(p).expanduser().resolve() for p in parts)


def _max_bytes() -> int:
    try:
        n = int(os.environ.get("HERMES_FILE_MAX_BYTES", ""))
        return n if n > 0 else _DEFAULT_MAX_BYTES
    except ValueError:
        return _DEFAULT_MAX_BYTES


def _key_from_env_or_file(env_name: str, file_env: str) -> str:
    env = os.environ.get(env_name, "").strip()
    if env:
        return env
    p = os.environ.get(file_env, "").strip()
    if not p:
        return ""
    try:
        return Path(p).expanduser().read_text().strip()
    except OSError:
        return ""


def _expected_key() -> str:
    key = _key_from_env_or_file("HERMES_FILE_KEY", "HERMES_FILE_KEY_FILE")
    if key:
        return key
    key = _key_from_env_or_file("HERMES_API_KEY", "HERMES_API_KEY_FILE")
    if key:
        return key
    try:
        return _KEY_FILE.read_text().strip()
    except OSError:
        return ""


def _rate_limited(ip: str, now: float) -> bool:
    cutoff = now - _AUTH_FAIL_WINDOW
    hits = [t for t in _auth_failures.get(ip, []) if t > cutoff]
    _auth_failures[ip] = hits
    return len(hits) >= _AUTH_FAIL_LIMIT


def _record_failure(ip: str, now: float) -> None:
    _auth_failures.setdefault(ip, []).append(now)


@app.get("/health")
async def health():
    return {"object": "hermes.file_server.health", "status": "ok"}


@app.get("/api/files")
async def file_read(request: Request):
    ip = request.client.host if request.client else "unknown"
    now = time.monotonic()
    auth = (request.headers.get("Authorization") or "").removeprefix("Bearer ").strip()
    expected = _expected_key()
    if not auth or not expected or not hmac.compare_digest(auth, expected):
        if _rate_limited(ip, now):
            return _err(429, "too many invalid key attempts", "rate_limited")
        _record_failure(ip, now)
        return _err(401, "invalid or missing API key", "invalid_api_key")

    raw = request.query_params.get("path") or ""
    if not raw or "\x00" in raw:
        return _err(400, "Missing or invalid path", "invalid_path")
    candidate = Path(os.path.expanduser(raw))
    if not candidate.is_absolute():
        return _err(400, "path must be absolute", "invalid_path")
    resolved = candidate.resolve()
    if not any(resolved.is_relative_to(root) for root in _roots()):
        return _err(404, "path outside allowed roots", "path_forbidden")
    if resolved.suffix.lower() not in _SUFFIXES:
        return _err(400, "only .md/.txt files are served", "unsupported_type")
    if not resolved.is_file():
        return _err(404, "not found", "file_not_found")
    try:
        st_size = (await asyncio.to_thread(resolved.stat)).st_size
    except OSError:
        return _err(404, "not found", "file_not_found")
    if st_size > _max_bytes():
        return _err(413, "file too large", "file_too_large")
    data = await asyncio.to_thread(resolved.read_bytes)
    if len(data) > _max_bytes():
        return _err(413, "file too large", "file_too_large")
    is_md = resolved.suffix.lower() == ".md"
    return Response(
        content=data,
        media_type="text/markdown" if is_md else "text/plain",
        headers={"Content-Disposition": f'inline; filename="{resolved.name}"'},
    )
