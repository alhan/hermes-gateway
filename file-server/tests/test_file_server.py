import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import file_server  # noqa: E402

KEY = "test-key-123"


@pytest.fixture()
def root(tmp_path, monkeypatch):
    (tmp_path / "note.md").write_text("# Merhaba")
    (tmp_path / "plain.txt").write_text("duz metin")
    (tmp_path / "data.json").write_text("{}")
    (tmp_path / "sub").mkdir()
    (tmp_path / "sub" / "big.md").write_text("x" * 200)
    (tmp_path.parent / "secret.md").write_text("disarida")
    monkeypatch.setenv("HERMES_FILE_ROOT", str(tmp_path))
    monkeypatch.setenv("HERMES_API_KEY", KEY)
    monkeypatch.setenv("HERMES_FILE_MAX_BYTES", "100")
    monkeypatch.delenv("HERMES_FILE_KEY", raising=False)
    monkeypatch.delenv("HERMES_FILE_KEY_FILE", raising=False)
    file_server._auth_failures.clear()
    return tmp_path


@pytest.fixture()
def client():
    return TestClient(file_server.app)


def auth():
    return {"Authorization": f"Bearer {KEY}"}


def test_health(client):
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"


def test_missing_and_wrong_key(client, root):
    path = str(root / "note.md")
    assert client.get("/api/files", params={"path": path}).status_code == 401
    r = client.get(
        "/api/files",
        params={"path": path},
        headers={"Authorization": "Bearer nope"},
    )
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "invalid_api_key"


def test_serves_markdown_and_text(client, root):
    r = client.get("/api/files", params={"path": str(root / "note.md")}, headers=auth())
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/markdown")
    assert "Merhaba" in r.text

    r = client.get("/api/files", params={"path": str(root / "plain.txt")}, headers=auth())
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/plain")


def test_rejects_relative_missing_and_unsupported(client, root):
    assert client.get("/api/files", headers=auth()).status_code == 400
    r = client.get("/api/files", params={"path": "note.md"}, headers=auth())
    assert r.status_code == 400
    r = client.get(
        "/api/files", params={"path": str(root / "data.json")}, headers=auth()
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "unsupported_type"
    r = client.get(
        "/api/files", params={"path": str(root / "missing.md")}, headers=auth()
    )
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "file_not_found"


def test_blocks_traversal_and_outside_paths(client, root):
    assert client.get(
        "/api/files", params={"path": str(root / "note.md")}, headers=auth()
    ).status_code == 200

    outside = root.parent / "secret.md"
    r = client.get("/api/files", params={"path": str(outside)}, headers=auth())
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "path_forbidden"

    traversal = str(root / "sub" / ".." / ".." / "secret.md")
    assert client.get(
        "/api/files", params={"path": traversal}, headers=auth()
    ).status_code == 404


def test_size_cap(client, root):
    r = client.get(
        "/api/files", params={"path": str(root / "sub" / "big.md")}, headers=auth()
    )
    assert r.status_code == 413
    assert r.json()["error"]["code"] == "file_too_large"


def test_size_cap_checks_stat_before_read(client, root, monkeypatch):
    calls = []
    orig = Path.read_bytes

    def spy(self):
        calls.append(self)
        return orig(self)

    monkeypatch.setattr(Path, "read_bytes", spy)
    r = client.get(
        "/api/files", params={"path": str(root / "sub" / "big.md")}, headers=auth()
    )
    assert r.status_code == 413
    assert calls == []


def test_file_key_overrides_api_key(client, root, monkeypatch):
    monkeypatch.setenv("HERMES_FILE_KEY", "file-key-456")
    path = str(root / "note.md")
    assert client.get("/api/files", params={"path": path}, headers=auth()).status_code == 401
    r = client.get(
        "/api/files",
        params={"path": path},
        headers={"Authorization": "Bearer file-key-456"},
    )
    assert r.status_code == 200


def test_auth_failure_rate_limit(client, root):
    path = str(root / "note.md")
    bad = {"Authorization": "Bearer nope"}
    for _ in range(10):
        assert client.get("/api/files", params={"path": path}, headers=bad).status_code == 401
    r = client.get("/api/files", params={"path": path}, headers=bad)
    assert r.status_code == 429
    assert r.json()["error"]["code"] == "rate_limited"
    assert client.get("/api/files", params={"path": path}, headers=auth()).status_code == 200


def test_key_file_fallback(client, root, tmp_path, monkeypatch):
    key_file = tmp_path / "server.key"
    key_file.write_text(KEY)
    monkeypatch.delenv("HERMES_API_KEY", raising=False)
    monkeypatch.setenv("HERMES_API_KEY_FILE", str(key_file))
    r = client.get(
        "/api/files", params={"path": str(root / "note.md")}, headers=auth()
    )
    assert r.status_code == 200


def test_multiple_roots(client, root, tmp_path, monkeypatch):
    r1 = tmp_path / "r1"
    r2 = tmp_path / "r2"
    r1.mkdir()
    r2.mkdir()
    (r2 / "b.md").write_text("ikinci kok")
    monkeypatch.setenv("HERMES_FILE_ROOT", f"{r1}:{r2}")
    r = client.get("/api/files", params={"path": str(r2 / "b.md")}, headers=auth())
    assert r.status_code == 200
    assert "ikinci kok" in r.text
