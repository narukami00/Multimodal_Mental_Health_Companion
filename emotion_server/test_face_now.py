"""face_now (live face read), the 1 s cache, and the face-only finalize. Runs the engine in mock mode, with a fake V head."""

import asyncio
import os
import unittest
from collections import deque
from unittest import mock

os.environ.setdefault("EMOTION_MOCK", "1")

import numpy as np  # noqa: E402

import emotion_api  # noqa: E402
from emotion_api import Finalize, face_mood_word  # noqa: E402

LV_NEUTRAL = {"negative": 0.1, "neutral": 0.8, "positive": 0.1}


def _lv(neg, neu, pos):
    return {"negative": neg, "neutral": neu, "positive": pos}


def _la(low, mid, high):
    return {"low": low, "mid": mid, "high": high}


class _FakeNorm:
    mu = {m: np.zeros(4, dtype=np.float32) for m in "ATV"}

    def set_user_mean(self, mod, val):
        return None

    def __call__(self, mod, vec):
        return np.asarray(vec, dtype=np.float32)


class _FakeHeads:
    def __init__(self, lv=LV_NEUTRAL, la=None):
        self.lv = lv
        self.la = la or _la(0.3, 0.4, 0.3)
        self.calls = 0

    def predict(self, xa=None, xt=None, xv=None):
        self.calls += 1
        if xv is None:
            return None
        return {
            "pattern": "V",
            "lv": self.lv,
            "la": self.la,
            "l7": {"neutral": 0.6, "sad": 0.4},
        }


class _FakeEng:
    norm = _FakeNorm()

    def __init__(self, heads):
        self.heads = heads


def _frame_row(t, usable=1):
    rec = {"found": 1, "usable": usable, "blur": 100.0, "bright": 128.0, "det_score": 0.9,
           "yaw": 0.0, "pitch": 0.0, "logits": np.zeros(7, np.float32), "bs": np.zeros(3, np.float32)}
    return (t, rec, np.ones(4, np.float32))


class MoodWordTests(unittest.TestCase):
    def test_neutral_when_neutral_is_largest(self):
        self.assertEqual(face_mood_word(_lv(0.2, 0.5, 0.3), _la(0.1, 0.1, 0.8)), "neutral")

    def test_neutral_ties_with_the_largest_side_count_as_neutral(self):
        self.assertEqual(face_mood_word(_lv(0.4, 0.4, 0.2), _la(0.1, 0.1, 0.8)), "neutral")

    def test_negative_low_arousal_is_tired_or_low(self):
        self.assertEqual(face_mood_word(_lv(0.6, 0.1, 0.3), _la(0.7, 0.2, 0.1)), "tired or low")

    def test_negative_high_arousal_is_tense_or_upset(self):
        self.assertEqual(face_mood_word(_lv(0.6, 0.1, 0.3), _la(0.1, 0.2, 0.7)), "tense or upset")

    def test_positive_high_arousal_is_excited_or_upbeat(self):
        self.assertEqual(face_mood_word(_lv(0.1, 0.2, 0.7), _la(0.1, 0.2, 0.7)), "excited or upbeat")

    def test_positive_low_arousal_is_calm_or_content(self):
        self.assertEqual(face_mood_word(_lv(0.1, 0.2, 0.7), _la(0.6, 0.3, 0.1)), "calm or content")


class FaceNowOfTests(unittest.TestCase):
    def setUp(self):
        self.heads = _FakeHeads(lv=_lv(0.1, 0.2, 0.7), la=_la(0.1, 0.2, 0.7))
        self.patches = [
            mock.patch.object(emotion_api, "ENG", _FakeEng(self.heads)),
            mock.patch.dict(emotion_api.FACES, {}, clear=True),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()

    def test_none_without_frames(self):
        self.assertIsNone(emotion_api.face_now_of("nobody"))

    def test_pools_only_the_last_three_seconds(self):
        emotion_api.FACES["s"] = deque([_frame_row(5.0), _frame_row(6.0), _frame_row(10.0), _frame_row(10.5), _frame_row(11.0)])
        out = emotion_api.face_now_of("s")
        self.assertEqual(out["usable_frames"], 3)  # t=5.0 and 6.0 fall before 11.0 - 3.0
        self.assertEqual(out["mood"], "excited or upbeat")
        self.assertEqual(set(out), {"lv", "la", "l7", "mood", "usable_frames"})

    def test_fewer_than_three_usable_frames_gives_none(self):
        emotion_api.FACES["s"] = deque([_frame_row(10.0), _frame_row(10.5), _frame_row(11.0, usable=0)])
        self.assertIsNone(emotion_api.face_now_of("s"))

    def test_old_frames_do_not_count_toward_the_minimum(self):
        emotion_api.FACES["s"] = deque([_frame_row(1.0), _frame_row(2.0), _frame_row(3.0), _frame_row(11.0)])
        self.assertIsNone(emotion_api.face_now_of("s"))


class FaceNowCacheTests(unittest.TestCase):
    def test_recomputed_at_most_once_per_second(self):
        clock = {"now": 100.0}
        calls = []

        def fake_face_now(session_id, baseline=None):
            calls.append(session_id)
            return {"mood": "calm or content", "n": len(calls)}

        async def run():
            results = []
            for now in (100.0, 100.5, 100.9, 101.0, 101.4):
                clock["now"] = now
                results.append(await emotion_api.face_now_cached("cache-test"))
            return results

        emotion_api.FACE_NOW.pop("cache-test", None)
        with mock.patch.object(emotion_api, "face_now_of", fake_face_now), \
                mock.patch.object(emotion_api, "_now", lambda: clock["now"]):
            results = asyncio.run(run())
        self.assertEqual(len(calls), 2)  # computed at 100.0 and again at 101.0
        self.assertEqual([r["n"] for r in results], [1, 1, 1, 2, 2])
        emotion_api.FACE_NOW.pop("cache-test", None)


class FaceOnlyFinalizeTests(unittest.TestCase):
    def setUp(self):
        self.heads = _FakeHeads(lv=_lv(0.1, 0.1, 0.8), la=_la(0.1, 0.2, 0.7))
        self.patches = [
            mock.patch.object(emotion_api, "ENG", _FakeEng(self.heads)),
            mock.patch.object(emotion_api, "FACE_ON", True),
            mock.patch.dict(emotion_api.FACES, {}, clear=True),
            mock.patch.dict(emotion_api.JOBS, {}, clear=True),
        ]
        for p in self.patches:
            p.start()
        emotion_api.STATES.pop("face-only", None)

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()
        emotion_api.STATES.pop("face-only", None)

    def test_face_only_turn_returns_pattern_v_without_a_cue(self):
        emotion_api.FACES["face-only"] = deque([_frame_row(10.0), _frame_row(10.5), _frame_row(11.0)])
        req = Finalize(session_id="face-only", turn_id="t1", text="   ", face_window=[8.0, 11.5])
        out = asyncio.run(emotion_api.finalize(req))
        self.assertEqual(out["decision"]["pattern"], "V")
        self.assertIsNone(out["cue"])
        self.assertEqual(out["estimate"]["pattern"], "V")
        self.assertIn("face", out)
        self.assertEqual(out["face"]["lv"]["positive"], 0.8)
        self.assertEqual(out["face_quality"]["usable_frames"], 3)

    def test_no_face_window_frames_means_no_estimate(self):
        req = Finalize(session_id="face-only", turn_id="t2", text="", face_window=[8.0, 11.5])
        out = asyncio.run(emotion_api.finalize(req))
        self.assertIsNone(out["estimate"])
        self.assertNotIn("face", out)

    def test_use_face_false_blocks_and_purges_cached_phone_vector_and_frames(self):
        import time as _time
        emotion_api.PHONE_FACES["face-only"] = (_time.time(), np.ones(4, dtype=np.float32))
        emotion_api.FACES["face-only"] = deque([_frame_row(10.0), _frame_row(10.5), _frame_row(11.0)])
        req = Finalize(session_id="face-only", turn_id="t3", text="", face_window=[8.0, 11.5], use_face=False)
        out = asyncio.run(emotion_api.finalize(req))
        self.assertIsNone(out["estimate"])
        self.assertNotIn("face", out)
        self.assertNotIn("face_quality", out)
        self.assertNotIn("face-only", emotion_api.PHONE_FACES)


class FaceReadTests(unittest.TestCase):
    def setUp(self):
        self.heads = _FakeHeads(lv=_lv(0.1, 0.2, 0.7), la=_la(0.1, 0.2, 0.7))
        self.patches = [
            mock.patch.object(emotion_api, "ENG", _FakeEng(self.heads)),
            mock.patch.dict(emotion_api.FACES, {}, clear=True),
            mock.patch.dict(emotion_api.FACE_NOW, {}, clear=True),
            mock.patch.dict(emotion_api.STATES, {}, clear=True),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()

    def test_face_read_of_returns_mood_and_mutates_no_state(self):
        out = emotion_api.face_read_of(np.zeros(4, dtype=np.float32))
        self.assertEqual(set(out), {"lv", "la", "l7", "mood"})
        self.assertEqual(out["mood"], "excited or upbeat")
        self.assertEqual(emotion_api.FACES, {})
        self.assertEqual(emotion_api.FACE_NOW, {})
        self.assertEqual(emotion_api.STATES, {})

    def test_http_face_read_validates_payload_and_runs_statelessly(self):
        from fastapi.testclient import TestClient

        client = TestClient(emotion_api.app)
        valid = np.zeros(1400, dtype="<f4").tobytes()
        r = client.post("/v1/emotion/face_read", content=valid)
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json()["face_now"]["mood"], "excited or upbeat")
        self.assertEqual(set(r.json()["face_now"]), {"lv", "la", "l7", "mood"})

        for bad in (
            b"",
            b"\x00" * 5596,
            np.full(1400, np.nan, dtype="<f4").tobytes(),
            np.full(1400, np.inf, dtype="<f4").tobytes(),
        ):
            self.assertEqual(client.post("/v1/emotion/face_read", content=bad).status_code, 400)

        with mock.patch.object(emotion_api, "ENG", None):
            none_res = client.post("/v1/emotion/face_read", content=valid)
            self.assertEqual(none_res.status_code, 200)
            self.assertEqual(none_res.json(), {"face_now": None})


class WindowWordCountTests(unittest.TestCase):
    def test_estimate_job_attaches_word_counts_matching_speech_weights(self):
        from cue import EmotionState

        class _FakeText:
            def features(self, seg):
                return np.ones(4, dtype=np.float32)

        class _FakeMultiHeads(_FakeHeads):
            def predict(self, xa=None, xt=None, xv=None):
                return {
                    "pattern": "AT",
                    "lv": _lv(0.1, 0.2, 0.7),
                    "la": _la(0.1, 0.2, 0.7),
                    "l7": {"happy": 0.7, "neutral": 0.3},
                }

        class _Eng:
            text = _FakeText()
            norm = _FakeNorm()
            heads = _FakeMultiHeads()

        v1 = np.zeros(4, dtype=np.float32)
        v2 = np.zeros(4, dtype=np.float32)
        with mock.patch.object(emotion_api, "ENG", _Eng()):
            _, _, _, windows = emotion_api.estimate_job(
                {"raws": [v1, v2], "speech_ratios": [0.25, 0.75]},
                "one two three four",
                EmotionState(),
            )
        self.assertEqual(len(windows), 2)
        self.assertEqual(sum(w["n_words"] for w in windows), 4)
        self.assertGreater(windows[1]["n_words"], windows[0]["n_words"])


if __name__ == "__main__":
    unittest.main()
