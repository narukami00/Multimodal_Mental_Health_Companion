"""Tests for the journal check-in endpoints (fake speech-to-text and emotion service: no GPU, no network).

What must hold: the transcript and the emotion come back for text and voice; crisis language is reported as a level only; with the emotion
service off the entry still gets its transcript and an honest null analysis; camera frames are only used with the server switch AND the
app's face flag; recordings that are empty or too long are refused; and the emotion service's per-recording state is released after.
Run: python -m pytest test_journal_api.py
"""
from typing import Any, Dict, Optional

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

import journal_api
from journal_api import build_router

PCM_2S = b"\x01\x00" * 32000  # 2 s of 16 kHz int16


class FakeStt:
    def __init__(self, text: str = "I had a long day and I feel tired.") -> None:
        self.text, self.calls = text, 0

    def transcribe(self, pcm: bytes, sample_rate: int = 16000):
        self.calls += 1
        return self.text, 0.9, "en"


def estimate(mood: Optional[str] = "low or tired", pattern: str = "AT") -> Dict[str, Any]:
    return {"model_version": "test", "estimate": {"l7": {"sad": 0.5}, "lv": {"negative": 0.7, "neutral": 0.2, "positive": 0.1},
                                                  "la": {"low": 0.6, "mid": 0.3, "high": 0.1}},
            "decision": {"pattern": pattern, "mood": mood, "tier": "clear", "valence": -0.6, "arousal": -0.5, "suppressed": None,
                         "safety": None},
            "cue": "SHOULD NOT LEAK"}


class FakeEmotion:
    def __init__(self, usable: bool = True) -> None:
        self.usable = usable
        self.audio, self.finalized, self.texts, self.frames, self.resets = [], [], [], [], []

    async def start_audio(self, session_id, turn_id, pcm, sample_rate, chunk_s=0.0):
        self.audio.append((turn_id, len(pcm)))
        return True

    async def finalize(self, session_id, turn_id, text, use_audio=True, max_audio_wait_ms=500, face_window=None, timeout_s=None, use_face=True):
        self.finalized.append({"text": text, "use_audio": use_audio, "face_window": face_window, "use_face": use_face})
        return estimate(pattern="ATV" if (face_window and use_face) else "AT")

    async def text(self, session_id, text):
        self.texts.append(text)
        return estimate(pattern="T")

    async def frame(self, session_id, t, jpeg):
        self.frames.append(len(jpeg))
        return {"accepted": True, "usable": 1}

    async def face_vector(self, session_id, raw):
        self.vectors = getattr(self, "vectors", []) + [(session_id, len(raw))]
        return True

    async def face_read(self, raw):
        self.face_reads = getattr(self, "face_reads", []) + [len(raw)]
        return None

    async def reset(self, session_id):
        self.resets.append(session_id)


class _ConsentedTestClient:
    """TestClient wrapper that supplies explicit emotion/face consent headers unless overridden."""

    def __init__(self, inner: TestClient):
        self._inner = inner

    def post(self, url, *, headers=None, **kwargs):
        merged = {
            "X-Solace-Consent-Emotion": "1",
            "X-Solace-Consent-Face": "1",
        }
        if headers:
            merged.update(headers)
        return self._inner.post(url, headers=merged, **kwargs)


def client(stt=None, emotion=None) -> _ConsentedTestClient:
    app = FastAPI()
    async def test_authorize(request, session_id):
        pass  # These tests cover inference only; auth denial/cross-user tests live in test_auth_http.py.
    app.include_router(build_router(stt or FakeStt(), emotion or FakeEmotion(), authorize=test_authorize))
    return _ConsentedTestClient(TestClient(app))


def test_text_entry_returns_the_words_and_a_real_estimate_without_the_chat_cue():
    emo = FakeEmotion()
    r = client(emotion=emo).post("/v1/journal/text", json={"session_id": "j1", "text": "I feel so alone lately."})
    body = r.json()
    assert r.status_code == 200 and body["transcript"] == "I feel so alone lately."
    assert body["emotion"]["mood"] == "low or tired" and body["emotion"]["pattern"] == "T"
    assert "cue" not in body["emotion"] and "SHOULD NOT LEAK" not in r.text
    assert emo.resets == ["j1"]  # nothing is kept for this entry


def test_voice_entry_is_transcribed_and_analysed_from_audio_and_words():
    stt, emo = FakeStt(), FakeEmotion()
    r = client(stt, emo).post("/v1/journal/audio?session_id=j2&sample_rate=16000", content=PCM_2S)
    body = r.json()
    assert r.status_code == 200 and body["transcript"] == "I had a long day and I feel tired."
    assert body["duration_s"] == 2.0 and body["emotion"]["pattern"] == "AT"
    assert emo.audio and emo.finalized[0]["use_audio"] is True and emo.finalized[0]["face_window"] is None
    assert stt.calls == 1 and emo.resets == ["j2"]


def test_words_from_the_phone_are_used_as_they_are_and_the_server_does_not_transcribe():
    stt, emo = FakeStt("THE SERVER'S WORDS"), FakeEmotion()
    r = client(stt, emo).post("/v1/journal/audio", params={"session_id": "jw", "words": "Hello. I feel fine, you know."}, content=PCM_2S)
    body = r.json()
    assert r.status_code == 200 and body["transcript"] == "Hello. I feel fine, you know."
    assert stt.calls == 0  # the phone's model did the writing
    assert emo.finalized[0]["text"] == "Hello. I feel fine, you know." and emo.finalized[0]["use_audio"] is True  # audio still read
    assert body["emotion"]["pattern"] == "AT"


def test_phone_words_still_go_through_the_safety_check_and_too_long_words_are_refused():
    r = client().post("/v1/journal/audio", params={"session_id": "jx", "words": "I want to die"}, content=PCM_2S)
    assert r.json()["safety"] == "urgent_support"
    too_long = client().post("/v1/journal/audio", params={"session_id": "jy", "words": "a " * 20000}, content=PCM_2S)
    assert too_long.status_code == 400


def test_blank_words_fall_back_to_the_servers_own_transcription():
    stt = FakeStt()
    r = client(stt).post("/v1/journal/audio", params={"session_id": "jz", "words": "   "}, content=PCM_2S)
    assert r.json()["transcript"] == "I had a long day and I feel tired." and stt.calls == 1


def test_face_numbers_from_a_phone_are_passed_on_and_nothing_else_is_accepted():
    emo = FakeEmotion()
    c = client(emotion=emo)
    r = c.post("/v1/journal/face_features", params={"session_id": "jf"}, content=b"\x00" * 5600)
    assert r.status_code == 200 and r.json() == {"accepted": True}
    assert emo.vectors == [("jf", 5600)]
    for bad in (b"", b"\x00" * 5599, b"\x00" * 5604, b"\x00" * 6000):
        assert c.post("/v1/journal/face_features", params={"session_id": "jf"}, content=bad).status_code == 400
    assert len(emo.vectors) == 1


def test_face_numbers_are_not_accepted_when_the_emotion_service_is_off():
    r = client(emotion=FakeEmotion(usable=False)).post("/v1/journal/face_features", params={"session_id": "jf"}, content=b"\x00" * 5600)
    assert r.status_code == 200 and r.json() == {"accepted": False}


def test_the_emotion_service_being_off_still_gives_the_transcript_and_an_honest_null():
    r = client(emotion=FakeEmotion(usable=False)).post("/v1/journal/audio?session_id=j3", content=PCM_2S)
    body = r.json()
    assert r.status_code == 200 and body["transcript"] and body["emotion"] is None


def test_crisis_language_is_reported_as_a_level():
    r = client(FakeStt("I want to die"), FakeEmotion()).post("/v1/journal/audio?session_id=j4", content=PCM_2S)
    assert r.json()["safety"] == "urgent_support"
    t = client().post("/v1/journal/text", json={"session_id": "j5", "text": "just a normal day"})
    assert t.json()["safety"] is None


def test_frames_are_ignored_without_the_server_switch(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", False)
    emo = FakeEmotion()
    c = client(emotion=emo)
    assert c.post("/v1/journal/frame?session_id=j6", content=b"x" * 500).json() == {"usable": None, "accepted": False}
    c.post("/v1/journal/audio?session_id=j6&face=1", content=PCM_2S)
    assert emo.frames == [] and emo.finalized[0]["face_window"] is None


def test_with_the_switch_and_the_apps_face_flag_the_recordings_frames_join_the_estimate(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    emo = FakeEmotion()
    c = client(emotion=emo)
    assert c.post("/v1/journal/frame?session_id=j7", content=b"x" * 500).json() == {"usable": 1, "accepted": True}
    body = c.post("/v1/journal/audio?session_id=j7&face=1", content=PCM_2S).json()
    assert body["emotion"]["pattern"] == "ATV"
    w = emo.finalized[0]["face_window"]
    assert w and w[0] < w[1]

    # No face flag from the app (no camera consent): the frames are NOT used even though they were uploaded.
    c.post("/v1/journal/frame?session_id=j8", content=b"x" * 500)
    c.post("/v1/journal/audio?session_id=j8&face=0", content=PCM_2S)
    assert emo.finalized[1]["face_window"] is None


@pytest.mark.parametrize("path,payload,code", [
    ("/v1/journal/audio?session_id=a", b"", 400),
    ("/v1/journal/audio?session_id=a", b"\x01\x00" * 100, 400),
    ("/v1/journal/audio?session_id=a&sample_rate=100", PCM_2S, 400),
    ("/v1/journal/audio?session_id=a", b"\x01\x00" * (16000 * 181), 413),
], ids=["empty", "too_short", "bad_rate", "too_long"])
def test_bad_recordings_are_refused(path, payload, code):
    assert client().post(path, content=payload).status_code == code


def test_empty_text_is_refused():
    assert client().post("/v1/journal/text", json={"session_id": "x", "text": "   "}).status_code == 400


def test_server_enforces_explicit_emotion_and_face_consent(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    emo = FakeEmotion()
    c = client(emotion=emo)

    # Missing or denied emotion consent skips emotion inference on /text and /audio.
    r_text = c.post(
        "/v1/journal/text",
        headers={"X-Solace-Consent-Emotion": "0"},
        json={"session_id": "c1", "text": "feeling overwhelmed"},
    )
    assert r_text.status_code == 200
    assert r_text.json()["emotion"] is None
    assert emo.resets == []

    r_audio = c.post(
        "/v1/journal/audio?session_id=c2&face=1",
        headers={"X-Solace-Consent-Emotion": "0", "X-Solace-Consent-Face": "0"},
        content=PCM_2S,
    )
    assert r_audio.status_code == 200
    assert r_audio.json()["emotion"] is None
    assert emo.audio == []
    assert emo.finalized == []

    # Denied face consent blocks /frame and /face_features even when emotion consent is granted.
    r_frame = c.post(
        "/v1/journal/frame?session_id=c3",
        headers={"X-Solace-Consent-Face": "0"},
        content=b"x" * 500,
    )
    assert r_frame.json() == {"usable": None, "accepted": False}

    r_vec = c.post(
        "/v1/journal/face_features?session_id=c3",
        headers={"X-Solace-Consent-Face": "0"},
        content=b"\x00" * 5600,
    )
    assert r_vec.json() == {"accepted": False}
    assert getattr(emo, "vectors", []) == []


FACE = {"lv": {"negative": 0.1, "neutral": 0.2, "positive": 0.7}, "la": {"low": 0.1, "mid": 0.2, "high": 0.7},
        "l7": {"happy": 0.6}, "mood": "excited or upbeat", "usable_frames": 3}


class FaceEmotion(FakeEmotion):
    """A service whose readings include the face on its own, and whose live face read is set by the test."""

    def __init__(self, face_now=None, silent_pattern="AV") -> None:
        super().__init__()
        self.face_now_value, self.silent_pattern = face_now, silent_pattern

    async def finalize(self, session_id, turn_id, text, use_audio=True, max_audio_wait_ms=500, face_window=None, timeout_s=None, use_face=True):
        self.finalized.append({"text": text, "use_audio": use_audio, "face_window": face_window, "use_face": use_face})
        res = estimate(pattern="ATV" if (face_window and use_face) else "AT")
        if use_face:
            res["face"] = {"pattern": "V", "lv": FACE["lv"], "la": FACE["la"], "l7": FACE["l7"]}
        return res

    async def frame(self, session_id, t, jpeg):
        self.frames.append(len(jpeg))
        return {"accepted": True, "usable": 1, "face_now": self.face_now_value}

    async def face_read(self, raw):
        self.face_reads = getattr(self, "face_reads", []) + [len(raw)]
        return self.face_now_value


def test_frame_passes_the_live_face_read_on_only_with_face_consent(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    emo = FaceEmotion(face_now=FACE)
    c = client(emotion=emo)
    allowed = c.post("/v1/journal/frame?session_id=f1", content=b"x" * 500).json()
    assert allowed == {"usable": 1, "accepted": True, "face_now": FACE}
    denied = c.post("/v1/journal/frame?session_id=f1", headers={"X-Solace-Consent-Face": "0"}, content=b"x" * 500).json()
    assert denied == {"usable": None, "accepted": False}  # consent denied: nothing passed on, the key is absent


def test_a_reading_includes_how_the_face_read_only_when_face_consent_allows():
    emo = FaceEmotion()
    c = client(emotion=emo)
    with_face = c.post("/v1/journal/audio?session_id=f2", content=PCM_2S).json()
    assert with_face["emotion"]["face"] == {"lv": FACE["lv"], "la": FACE["la"], "l7": FACE["l7"]}
    assert "pattern" not in with_face["emotion"]["face"]
    without = c.post("/v1/journal/audio?session_id=f3", headers={"X-Solace-Consent-Face": "0"}, content=PCM_2S).json()
    assert "face" not in without["emotion"] and without["emotion"]["pattern"] == "AT"
    assert emo.finalized[0]["use_face"] is True
    assert emo.finalized[1]["use_face"] is False
    assert emo.finalized[1]["face_window"] is None


def test_a_silent_video_journal_still_gets_a_reading_that_includes_the_face(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    emo = FaceEmotion(face_now=FACE)
    c = client(FakeStt(""), emo)
    c.post("/v1/journal/frame?session_id=f4", content=b"x" * 500)
    body = c.post("/v1/journal/audio?session_id=f4&face=1", content=PCM_2S).json()
    assert body["transcript"] == ""
    assert body["emotion"] is not None and body["emotion"]["face"]["l7"] == {"happy": 0.6}
    assert emo.finalized[0]["face_window"] is not None  # the camera frames of the recording were used


def test_face_read_returns_live_hint_for_valid_vector_and_rejects_bad_length():
    emo = FaceEmotion(face_now=FACE)
    c = client(emotion=emo)
    r = c.post("/v1/journal/face_read?session_id=fr1", content=b"\x00" * 5600)
    assert r.status_code == 200
    assert r.json() == {"face_now": FACE}
    assert emo.face_reads == [5600]
    for bad in (b"", b"\x00" * 5599, b"\x00" * 5604):
        assert c.post("/v1/journal/face_read?session_id=fr1", content=bad).status_code == 400


def test_face_read_requires_emotion_and_face_consent_and_usable_service():
    emo = FaceEmotion(face_now=FACE)
    c = client(emotion=emo)
    assert c.post("/v1/journal/face_read?session_id=fr2", headers={"X-Solace-Consent-Face": "0"}, content=b"\x00" * 5600).json() == {"face_now": None}
    assert c.post("/v1/journal/face_read?session_id=fr2", headers={"X-Solace-Consent-Emotion": "0"}, content=b"\x00" * 5600).json() == {"face_now": None}
    off = FaceEmotion(face_now=FACE)
    off.usable = False
    assert client(emotion=off).post("/v1/journal/face_read?session_id=fr2", content=b"\x00" * 5600).json() == {"face_now": None}
    assert getattr(emo, "face_reads", []) == []


def test_audio_forwards_window_summaries_with_word_counts():
    class _WindowEmotion(FakeEmotion):
        async def finalize(self, session_id, turn_id, text, use_audio=True, max_audio_wait_ms=500, face_window=None, timeout_s=None, use_face=True):
            res = estimate(pattern="AT")
            res["windows"] = [
                {"index": 0, "mood": "calm", "valence": 0.4, "arousal": -0.2, "speech_ratio": 0.8, "n_words": 12, "extra": "drop"},
                {"index": 1, "mood": "tense", "valence": -0.3, "arousal": 0.5, "speech_ratio": 0.9, "n_words": 18, "extra": "drop"},
            ]
            return res

    r = client(emotion=_WindowEmotion()).post("/v1/journal/audio?session_id=jw2", content=PCM_2S)
    assert r.status_code == 200
    windows = r.json()["emotion"]["windows"]
    assert windows == [
        {"index": 0, "mood": "calm", "valence": 0.4, "arousal": -0.2, "speech_ratio": 0.8, "n_words": 12},
        {"index": 1, "mood": "tense", "valence": -0.3, "arousal": 0.5, "speech_ratio": 0.9, "n_words": 18},
    ]


def test_an_oversized_recording_is_refused_from_its_content_length_before_it_is_read(monkeypatch):
    emo = FakeEmotion()
    c = client(emotion=emo)
    # The declared length is over the limit; the (small) body must never be read or sent to the emotion service.
    resp = c.post("/v1/journal/audio?session_id=a", content=PCM_2S, headers={"Content-Length": str(journal_api.MAX_AUDIO_BYTES + 1)})
    assert resp.status_code == 413
    assert emo.audio == []


def test_an_oversized_frame_or_face_vector_is_refused_from_its_content_length(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    emo = FakeEmotion()
    c = client(emotion=emo)
    too_big = {"Content-Length": str(journal_api.MAX_FRAME_BYTES + 1)}
    assert c.post("/v1/journal/frame?session_id=a", content=b"x" * 500, headers=too_big).status_code == 413
    assert emo.frames == []
    too_big_vector = {"Content-Length": str(journal_api.FACE_VECTOR_BYTES + 1)}
    assert c.post("/v1/journal/face_features?session_id=a", content=bytes(journal_api.FACE_VECTOR_BYTES),
                  headers=too_big_vector).status_code == 400


def test_a_recording_start_that_is_never_closed_is_forgotten(monkeypatch):
    monkeypatch.setattr(journal_api, "FACE_SERVER_ENABLED", True)
    clock = {"now": 1000.0}
    monkeypatch.setattr(journal_api.time, "monotonic", lambda: clock["now"])
    emo = FakeEmotion()
    c = client(emotion=emo)
    c.post("/v1/journal/frame?session_id=stale", content=b"x" * 500)  # a start that is never followed by /audio
    clock["now"] += journal_api.FIRST_FRAME_TTL_S + 1
    c.post("/v1/journal/frame?session_id=fresh", content=b"x" * 500)  # a later frame prunes the old start
    c.post("/v1/journal/audio?session_id=stale&face=1", content=PCM_2S)
    assert emo.finalized[-1]["face_window"] is None
