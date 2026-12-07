"""Playground endpoints (fake emotion service and fake sign-in: no GPU, no network).

What must hold: both endpoints need a signed-in person; the frame needs the emotion AND face consent headers like the journal frame;
the frame is forwarded under the session "pg-<uid>" and the live face read comes back unchanged; the reset clears that session; with
the emotion service or the camera switch off the answer is a clear 503.
Run: python -m pytest test_playground_api.py
"""
from types import SimpleNamespace
from typing import Any, Dict, Optional

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

import journal_api
from playground_api import build_router

FACE_NOW = {"lv": {"negative": 0.1, "neutral": 0.2, "positive": 0.7}, "la": {"low": 0.1, "mid": 0.2, "high": 0.7},
            "l7": {"happy": 0.6}, "mood": "excited or upbeat", "usable_frames": 3}
JPEG = b"\xff\xd8" + b"x" * 500


class FakeEmotion:
    def __init__(self, usable: bool = True, face_now: Optional[Dict[str, Any]] = FACE_NOW) -> None:
        self.usable, self.face_now_value = usable, face_now
        self.frames, self.resets = [], []

    async def frame(self, session_id, t, jpeg):
        self.frames.append({"session_id": session_id, "bytes": len(jpeg), "t": t})
        return {"accepted": True, "usable": 1, "face_now": self.face_now_value}

    async def reset(self, session_id):
        self.resets.append(session_id)


def identify(request):
    """Stands in for the server's sign-in: a bearer token of 'token-<uid>' is a person; anything else is refused."""
    async def _identify(request):
        auth = request.headers.get("authorization", "")
        if not auth.startswith("Bearer token-"):
            raise HTTPException(401, "sign in first")
        return SimpleNamespace(uid=auth.removeprefix("Bearer token-"))
    return _identify(request)


def client(emotion: FakeEmotion) -> TestClient:
    app = FastAPI()
    app.include_router(build_router(emotion, identify=identify))
    return TestClient(app)


AUTH = {"Authorization": "Bearer token-u1", "X-Solace-Consent-Emotion": "1", "X-Solace-Consent-Face": "1"}


@pytest.fixture
def face_switch_on(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)


def test_frame_is_forwarded_under_the_playground_session_and_the_face_read_comes_back(face_switch_on):
    emo = FakeEmotion()
    r = client(emo).post("/v1/playground/frame", headers=AUTH, content=JPEG)
    assert r.status_code == 200
    assert r.json() == {"face_now": FACE_NOW, "accepted": True}
    assert emo.frames and emo.frames[0]["session_id"] == "pg-u1" and emo.frames[0]["bytes"] == len(JPEG)


def test_no_face_read_yet_is_reported_as_null(face_switch_on):
    r = client(FakeEmotion(face_now=None)).post("/v1/playground/frame", headers=AUTH, content=JPEG)
    assert r.json() == {"face_now": None, "accepted": True}


def test_frames_need_a_signed_in_person(face_switch_on):
    emo = FakeEmotion()
    r = client(emo).post("/v1/playground/frame", headers={"X-Solace-Consent-Emotion": "1", "X-Solace-Consent-Face": "1"}, content=JPEG)
    assert r.status_code == 401 and emo.frames == []
    assert client(emo).post("/v1/playground/reset").status_code == 401 and emo.resets == []


def test_frames_need_both_consents_like_the_journal_frame(face_switch_on):
    emo = FakeEmotion()
    c = client(emo)
    no_face = c.post("/v1/playground/frame", headers={**AUTH, "X-Solace-Consent-Face": "0"}, content=JPEG)
    assert no_face.status_code == 200 and no_face.json() == {"face_now": None, "accepted": False}
    no_emotion = c.post("/v1/playground/frame", headers={**AUTH, "X-Solace-Consent-Emotion": "0"}, content=JPEG)
    assert no_emotion.json() == {"face_now": None, "accepted": False}
    assert emo.frames == []


def test_frame_size_limits_match_the_journal(face_switch_on):
    emo = FakeEmotion()
    c = client(emo)
    assert c.post("/v1/playground/frame", headers=AUTH, content=b"x" * 50).json() == {"face_now": None, "accepted": False}
    assert c.post("/v1/playground/frame", headers=AUTH, content=b"x" * 2_000_001).json() == {"face_now": None, "accepted": False}
    assert emo.frames == []


def test_camera_switch_off_on_the_server_is_a_clear_503(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", False)
    emo = FakeEmotion()
    r = client(emo).post("/v1/playground/frame", headers=AUTH, content=JPEG)
    assert r.status_code == 503 and "camera" in r.json()["detail"] and emo.frames == []


def test_emotion_service_off_is_a_clear_503(face_switch_on):
    emo = FakeEmotion(usable=False)
    c = client(emo)
    assert c.post("/v1/playground/frame", headers=AUTH, content=JPEG).status_code == 503
    assert c.post("/v1/playground/reset", headers=AUTH).status_code == 503
    assert emo.frames == [] and emo.resets == []


def test_reset_clears_only_this_persons_playground_session(face_switch_on):
    emo = FakeEmotion()
    r = client(emo).post("/v1/playground/reset", headers={"Authorization": "Bearer token-u9"})
    assert r.status_code == 200 and r.json() == {"ok": True}
    assert emo.resets == ["pg-u9"]
