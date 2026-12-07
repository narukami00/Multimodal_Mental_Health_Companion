"""Tests for loopback-only, zero-PII live consent telemetry."""
from types import SimpleNamespace
import time

from fastapi import FastAPI
from fastapi.testclient import TestClient

from consent_monitor import consent_monitor, short_session_tag
from session_api import build_router


def _build_test_app(live_sessions):
    app = FastAPI()

    class _DummyAuth:
        registry = SimpleNamespace(create=lambda *a, **k: None, require=lambda *a, **k: None)

        async def http_identity(self, request):
            return SimpleNamespace(uid="u1", expires_at=time.time() + 3600)

        async def websocket_identity(self, ws):
            return None

    app.include_router(build_router(_DummyAuth(), lambda ws, sid: None, live_sessions, lambda *a: None))
    return app


def test_consent_monitor_allows_direct_loopback_and_anonymizes_sessions():
    consent_monitor.clear()
    raw_sid = "sess_secret_987654321"
    fake_session = SimpleNamespace(
        config={"mode": "chat_voice_playback", "emotion": True, "emotion_face": False, "memory": {"facts": ["likes tea"]}, "tts_enabled": True},
        listener=None,
        _explicit_duplex=False,
        phase=SimpleNamespace(value="idle"),
        _connected_at=time.monotonic() - 12,
        face_allowed=lambda: False,
    )
    app = _build_test_app({raw_sid: fake_session})
    consent_monitor.record("emotion", "revoked_flushed", session_id=raw_sid, detail="emotion=OFF, face=OFF · RAM flushed")

    client = TestClient(app, client=("127.0.0.1", 51234))
    resp = client.get("/internal/consent_monitor", headers={"Host": "127.0.0.1:8000"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["active_count"] == 1
    sess = body["active_sessions"][0]
    assert sess["session"] == short_session_tag(raw_sid)
    assert raw_sid not in str(body)
    assert "likes tea" not in str(body)
    assert sess["consents"] == {
        "emotion": True,
        "face": False,
        "memory_profile": True,
        "tts": True,
    }
    assert body["events"][0]["action"] == "revoked_flushed"
    assert body["events"][0]["session"] == short_session_tag(raw_sid)


def test_consent_monitor_blocks_non_loopback_and_tailscale_proxy():
    app = _build_test_app({})

    remote_client = TestClient(app, client=("100.88.46.59", 51234))
    assert remote_client.get("/internal/consent_monitor", headers={"Host": "127.0.0.1:8000"}).status_code == 403

    loopback_client = TestClient(app, client=("127.0.0.1", 51234))
    # Tailscale serve proxies from 127.0.0.1 with X-Forwarded-* and/or *.ts.net Host header.
    assert loopback_client.get(
        "/internal/consent_monitor",
        headers={"Host": "127.0.0.1:8000", "X-Forwarded-For": "100.88.46.99"},
    ).status_code == 403
    assert loopback_client.get(
        "/internal/consent_monitor",
        headers={"Host": "desktop-cdej4vj.tailc05ab0.ts.net"},
    ).status_code == 403
    assert loopback_client.get(
        "/internal/consent_monitor",
        headers={"Host": "localhost:8000", "Tailscale-User-Login": "user@example.com"},
    ).status_code == 403
    # Direct localhost loopback with no proxy headers succeeds.
    assert loopback_client.get(
        "/internal/consent_monitor",
        headers={"Host": "localhost:8000"},
    ).status_code == 200
