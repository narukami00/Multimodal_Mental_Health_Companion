"""Input bounds and session hygiene of the emotion API (mock engine, no models)."""

import os
import time
import unittest

os.environ.setdefault("EMOTION_MOCK", "1")

import numpy as np  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

import emotion_api  # noqa: E402


class ApiBoundsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._client_cm = TestClient(emotion_api.app)
        cls.client = cls._client_cm.__enter__()

    @classmethod
    def tearDownClass(cls):
        cls._client_cm.__exit__(None, None, None)

    def test_odd_length_pcm_is_rejected_up_front(self):
        r = self.client.post("/v1/emotion/audio", params=dict(session_id="b1", turn_id="t1"), content=b"\x00" * 16001)
        self.assertEqual(r.status_code, 400)

    def test_declared_oversize_audio_is_refused_before_reading(self):
        r = self.client.post("/v1/emotion/audio", params=dict(session_id="b1", turn_id="t2"), content=b"\x00" * 64,
                             headers={"content-length": str(emotion_api.MAX_AUDIO_BYTES + 2)})
        self.assertEqual(r.status_code, 413)

    def test_bad_chunk_size_is_rejected(self):
        r = self.client.post("/v1/emotion/audio", params=dict(session_id="b1", turn_id="t3", chunk_s="nan"),
                             content=b"\x00" * 32000)
        self.assertEqual(r.status_code, 400)

    def test_non_finite_frame_time_is_rejected(self):
        r = self.client.post("/v1/emotion/frame", params=dict(session_id="b1", t="nan"), content=b"\xff" * 200)
        self.assertEqual(r.status_code, 400)

    def test_very_long_text_is_cut_not_rejected(self):
        r = self.client.post("/v1/emotion/text", json=dict(session_id="b2", text="word " * 10000))
        self.assertEqual(r.status_code, 200)

    def test_a_stale_phone_face_is_not_used(self):
        vec = np.zeros(emotion_api.FACE_DIM, dtype=np.float32)
        emotion_api.PHONE_FACES["b3"] = (time.time() - emotion_api.PHONE_FACE_MAX_AGE_S - 1, vec)
        xv, quality = emotion_api.face_vector("b3", None)
        self.assertIsNone(xv)
        self.assertNotIn("b3", emotion_api.PHONE_FACES)
        emotion_api.PHONE_FACES["b3"] = (time.time(), vec)
        xv, quality = emotion_api.face_vector("b3", None)
        self.assertIsNotNone(xv)
        self.assertEqual(quality["source"], "phone")

    def test_session_count_is_capped(self):
        old_cap = emotion_api.MAX_SESSIONS
        try:
            emotion_api.MAX_SESSIONS = 5
            for i in range(12):
                emotion_api.state_of(f"cap{i}")
            self.assertLessEqual(len(emotion_api.LAST_USED), 5)
            self.assertIn("cap11", emotion_api.STATES)
            self.assertNotIn("cap0", emotion_api.STATES)
        finally:
            emotion_api.MAX_SESSIONS = old_cap

    def test_reset_forgets_the_session_entirely(self):
        emotion_api.state_of("b4")
        self.assertEqual(self.client.post("/v1/emotion/reset", json=dict(session_id="b4")).status_code, 200)
        self.assertNotIn("b4", emotion_api.LAST_USED)
        self.assertNotIn("b4", emotion_api.STATES)


if __name__ == "__main__":
    unittest.main()
