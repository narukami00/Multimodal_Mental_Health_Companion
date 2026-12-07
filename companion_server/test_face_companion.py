"""The face read as the person sees it in a call (fake models, fake socket, fake emotion service: no GPU, no network).

What must hold: while the camera is on (with the server switch AND the app's face consent) the app gets a live `emotion.face` at most
every 2.5 s, and a failing read never disturbs the call; a turn with no usable words but a camera on is read as a face-only turn
(pattern V, source "face") without a cue and without the chat model; without face consent none of this happens.
Run: python -m pytest test_face_companion.py
"""
import pytest

import session as session_module
from emotion_client import EmotionClient
from test_emotion_session import CUE, CueLlm, FakeEmotion, result, with_emotion
from test_session_logic import Call

FACE_NOW = {"lv": {"negative": 0.1, "neutral": 0.2, "positive": 0.7}, "la": {"low": 0.1, "mid": 0.2, "high": 0.7},
            "l7": {"happy": 0.6, "neutral": 0.4}, "mood": "excited or upbeat", "usable_frames": 4}


class LiveFace(FakeEmotion):
    """A service whose live face read can be switched on, and which counts how often it is asked."""

    def __init__(self, face_now=FACE_NOW, res=None):
        super().__init__(res if res is not None else result())
        self.face_now_value = face_now
        self.face_now_calls = 0

    async def face_now(self, session_id):
        self.face_now_calls += 1
        return self.face_now_value

    async def frame(self, session_id, t, jpeg):
        self.frames = getattr(self, "frames", []) + [t]
        return {"accepted": True, "usable": 1, "face_now": self.face_now_value}


def face_only_result() -> dict:
    res = result(cue=None, mood=None)
    res["decision"]["pattern"] = "V"
    res["decision"]["suppressed"] = "face only: never used for a cue"
    res["estimate"] = {"lv": FACE_NOW["lv"], "la": FACE_NOW["la"], "l7": FACE_NOW["l7"]}
    res["face"] = {"lv": FACE_NOW["lv"], "la": FACE_NOW["la"], "l7": FACE_NOW["l7"]}
    return res


async def enable_face(call: Call) -> None:
    call.ws.put_json({"type": "session.configure", "emotion": {"enabled": True, "face_features": True}})
    await call.until("session.ready")


@pytest.mark.asyncio
async def test_live_face_read_is_pushed_at_most_every_2_5_seconds(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call(["unused"]) as call:
        fake = with_emotion(call, LiveFace())
        await enable_face(call)
        s = call.session
        for _ in range(5):  # five frames in a row: one read, one message
            await s.video_frame(b"x" * 500)
        await call.settle(0.1)
        assert fake.face_now_calls == 1
        faces = call.ws.of("emotion.face")
        assert len(faces) == 1
        assert faces[0]["face"] == {"lv": FACE_NOW["lv"], "la": FACE_NOW["la"], "l7": FACE_NOW["l7"], "mood": "excited or upbeat"}

        s._last_face_push -= 2.6  # simulate 2.6 s passing since the last read
        await s.video_frame(b"x" * 500)
        await call.settle(0.1)
        assert fake.face_now_calls == 2 and len(call.ws.of("emotion.face")) == 2


@pytest.mark.asyncio
async def test_no_live_face_message_when_the_service_has_no_read_yet(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call(["unused"]) as call:
        fake = with_emotion(call, LiveFace(face_now=None))
        await enable_face(call)
        await call.session.video_frame(b"x" * 500)
        await call.settle(0.1)
        assert fake.face_now_calls == 1 and call.ws.of("emotion.face") == []


@pytest.mark.asyncio
async def test_a_failing_live_read_is_ignored_and_the_call_goes_on(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)

    class Broken(LiveFace):
        async def face_now(self, session_id):
            raise RuntimeError("service fell over")

    async with Call(["I have been feeling really low lately."]) as call:
        with_emotion(call, Broken(), CueLlm())
        await enable_face(call)
        await call.session.video_frame(b"x" * 500)
        await call.settle(0.1)
        assert call.ws.of("emotion.face") == []
        await call.session._push_face()  # direct call: still no exception escapes
        call.ws.put_json({"type": "session.configure", "mode": "duplex_call"})  # the session is still alive
        await call.until("session.ready", count=2)


@pytest.mark.asyncio
async def test_no_live_face_message_without_face_consent(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call(["unused"]) as call:
        fake = with_emotion(call, LiveFace())
        call.ws.put_json({"type": "session.configure", "emotion": {"enabled": True}})  # emotion yes, face no
        await call.until("session.ready")
        assert await call.session.video_frame(b"x" * 500) == {"refused": "no_consent"}
        await call.settle(0.1)
        assert fake.face_now_calls == 0 and call.ws.of("emotion.face") == []


@pytest.mark.asyncio
async def test_face_only_discarded_turn_is_read_from_the_face_and_never_reaches_the_llm(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call([""], ) as call:  # the transcript comes back empty: unintelligible
        fake = with_emotion(call, LiveFace(res=face_only_result()), CueLlm())
        await enable_face(call)
        await call.speak()
        await call.until("turn.discarded")
        update = await call.until("emotion.update")
        assert update["pattern"] == "V" and update["source"] == "face"
        assert update["cue_used"] is False and update["face"]["l7"] == FACE_NOW["l7"]
        assert call.ws.of("turn.discarded")[0]["reason"] == "unintelligible"  # the discard itself is unchanged
        assert fake.finalized and fake.finalized[-1]["text"] == "" and fake.finalized[-1]["use_audio"] is False
        assert fake.finalized[-1]["face_window"] is not None
        assert call.llm.prompts == [] and "llm_start" not in call.ws.types()
        assert "emotion.update" in call.ws.types()


@pytest.mark.asyncio
async def test_a_discarded_turn_without_face_consent_gets_no_face_reading(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call([""]) as call:
        fake = with_emotion(call, LiveFace(res=face_only_result()), CueLlm())
        call.ws.put_json({"type": "session.configure", "emotion": {"enabled": True}})
        await call.until("session.ready")
        await call.speak()
        await call.until("turn.discarded")
        await call.settle(0.2)
        assert "emotion.update" not in call.ws.types()
        assert all(f["face_window"] is None for f in fake.finalized)


@pytest.mark.asyncio
async def test_a_spoken_turn_is_unchanged_by_the_face_only_path(monkeypatch):
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)
    async with Call(["I have been feeling really low lately."]) as call:
        fake = with_emotion(call, LiveFace(), CueLlm())
        await enable_face(call)
        await call.speak()
        await call.until("tts.end")
        assert fake.finalized[0]["text"] == "I have been feeling really low lately."
        assert fake.finalized[0]["use_audio"] is True
        assert call.llm.cues[-1] == CUE


@pytest.mark.asyncio
async def test_face_read_client_is_fail_safe_and_uses_the_shared_breaker():
    c = EmotionClient(base_url="http://127.0.0.1:9", timeout_s=0.2, enabled=True)  # nothing listens on port 9
    assert await c.face_now("s") is None
    assert await c.face_now("s") is None
    assert c.usable is False  # like the other estimate calls, two failures open the breaker
    await c.aclose()


@pytest.mark.asyncio
async def test_mid_session_face_or_emotion_revocation_flushes_ram_and_suppresses_inflight_face(monkeypatch):
    import asyncio
    monkeypatch.setattr(session_module, "FACE_SERVER_ENABLED", True)

    class SlowFaceNow(LiveFace):
        def __init__(self):
            super().__init__()
            self.started = asyncio.Event()
            self.release = asyncio.Event()

        async def face_now(self, session_id):
            self.face_now_calls += 1
            self.started.set()
            await self.release.wait()
            return self.face_now_value

    async with Call(["unused"]) as call:
        fake = with_emotion(call, SlowFaceNow())
        await enable_face(call)
        await call.session.video_frame(b"x" * 500)
        await asyncio.wait_for(fake.started.wait(), timeout=2.0)

        # Revoke face consent while face_now() is still in flight.
        call.ws.put_json({"type": "session.configure", "emotion": {"enabled": True, "face_features": False}})
        await call.until("session.ready", count=2)
        await call.settle(0.1)
        assert fake.resets == [call.session.session_id]

        # Now release the in-flight face_now(); it MUST NOT emit emotion.face after revocation.
        fake.release.set()
        await call.settle(0.1)
        assert call.ws.of("emotion.face") == []

        # Also revoking emotion consent triggers another reset.
        call.ws.put_json({"type": "session.configure", "emotion": {"enabled": False, "face_features": False}})
        await call.until("session.ready", count=3)
        await call.settle(0.1)
        assert len(fake.resets) == 2


@pytest.mark.asyncio
async def test_ws_facts_extract_refuses_without_memory_consent():
    async with Call(["unused"]) as call:
        call.ws.put_json({"type": "session.configure", "mode": "text_chat"})
        await call.until("session.ready")
        call.ws.put_json({
            "type": "facts.extract",
            "request_id": "req-1",
            "messages": [{"role": "user", "text": "My name is Alex and I study CS."}],
        })
        res = await call.until("facts.result")
        assert res["request_id"] == "req-1"
        assert res["facts"] == []
        assert res["method"] == "no_consent"
