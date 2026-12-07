"""Emotion SERVICE for the companion server (audio + text; camera frames when EMOTION_FACE=1).  HTTP on 127.0.0.1 only.

  POST /v1/emotion/audio?session_id=&turn_id=&sample_rate=16000   body: raw int16 mono PCM of ONE finished speech turn.
        Starts the audio features at once (runs while the caller's speech-to-text is still working) and returns immediately.
  POST /v1/emotion/finalize   {session_id, turn_id, text, use_audio=true}
        Text features of the transcript + the pending audio features -> calibrated estimate (pattern AT or T), smoothed per session,
        and the hedged cue for the chat model (cue.py).  Returns {estimate, decision, cue, timings_ms}.
  POST /v1/emotion/text       {session_id, text}      text-only estimate (chat / journaling).
  POST /v1/emotion/frame?session_id=&t=   body: ONE upright JPEG (EMOTION_FACE=1 only). The face is tracked per session and the
        numbers (never the image) are kept in memory for about 80 s; finalize may pool the frames of a turn's window ([face_window]).
        Returns {accepted, ..., face_now}: face_now is the face read of the last 3.0 s of frames (see face_now_of), recomputed at
        most once per 1.0 s per session and cached in between.
  POST /v1/emotion/face_now   {session_id}   the same face read, computed on demand; changes no state. Returns {face_now}.
  POST /v1/emotion/reset      {session_id}
  GET  /healthz
Design rules: the engine is single-threaded behind one worker (GPU jobs never interleave); every call is bounded in time by the
CALLER (it must treat a timeout as 'no cue'); audio and text exist only in memory and are never written or logged (only sizes and
timings); the service must never be required for a call to work.
Run (face venv): face/Scripts/python -m uvicorn emotion_api:app --host 127.0.0.1 --port 8766
"""
import os

for _k, _v in (("OMP_WAIT_POLICY", "PASSIVE"), ("OMP_NUM_THREADS", "2"), ("MKL_NUM_THREADS", "2"), ("OPENBLAS_NUM_THREADS", "2"),
               ("OPENCV_IO_MAX_IMAGE_PIXELS", str(4096 * 4096))):
    os.environ.setdefault(_k, _v)

import asyncio  # noqa: E402
import logging  # noqa: E402
import math  # noqa: E402
from collections import deque  # noqa: E402
import time  # noqa: E402
from concurrent.futures import ThreadPoolExecutor  # noqa: E402
from contextlib import asynccontextmanager  # noqa: E402
from math import gcd  # noqa: E402
from typing import List, Optional  # noqa: E402

import numpy as np  # noqa: E402
from fastapi import FastAPI, HTTPException, Request  # noqa: E402
from pydantic import BaseModel, field_validator  # noqa: E402

from cue import EmotionState, build_cue  # noqa: E402
from pipeline_utils import (  # noqa: E402
    UserBaselineTracker,
    allocate_words_by_weights,
    compute_speech_activity_ratios,
    pool_face_with_quality,
    pool_window_estimates,
)

EMOTION_MOCK = os.environ.get("EMOTION_MOCK", "0") == "1"
log = logging.getLogger("solace.emotion")  # sizes, timings and exception types only: never audio, text or face numbers

if EMOTION_MOCK:
    cv2 = None  # type: ignore[assignment]
    MIN_USABLE = 3
    pool_face = lambda *a, **kw: None  # noqa: E731
else:
    import cv2  # noqa: E402
    from emotion_engine import Engine, MIN_USABLE, pool_face  # noqa: E402


def _build_mock_engine():
    class _MockAudio:
        def features(self, pcm):
            return np.zeros(8, dtype=np.float32)

    class _MockText:
        def features(self, text):
            return np.zeros(8, dtype=np.float32)

    class _MockNorm:
        mu = {"A": np.zeros(8, dtype=np.float32), "T": np.zeros(8, dtype=np.float32), "V": np.zeros(8, dtype=np.float32)}

        def set_user_mean(self, mod, val):
            return None

        def __call__(self, mod, vec):
            return np.asarray(vec, dtype=np.float32)

    class _MockHeads:
        def predict(self, xa, xt, xv):
            mods = [m for m, v in (("A", xa), ("T", xt), ("V", xv)) if v is not None]
            return {
                "valence": 0.0,
                "arousal": 0.0,
                "lv": {"negative": 0.15, "neutral": 0.70, "positive": 0.15},
                "la": {"low": 0.25, "mid": 0.50, "high": 0.25},
                "l7": {"neutral": 0.64, "happy": 0.10, "sad": 0.08, "angry": 0.04, "fear": 0.05, "disgust": 0.04, "surprise": 0.05},
                "modalities": mods,
            }

    class _MockEng:
        audio = _MockAudio()
        text = _MockText()
        norm = _MockNorm()
        heads = _MockHeads()
        face = None

    return _MockEng()

ENG = None
POOL = ThreadPoolExecutor(max_workers=1)  # one engine, one worker: GPU jobs run strictly one after another
STATES, LAST_USED, JOBS, BASELINES = {}, {}, {}, {}
FACES, TRACK = {}, {}  # session_id -> deque of (t, record, embedding) / (tracker state): numbers only, never images
PHONE_FACES = {}  # session_id -> (time received, the 1,400-number face vector a phone computed ITSELF): numbers only
PHONE_FACE_MAX_AGE_S = 600  # a phone face older than this belongs to an earlier recording and is ignored
FACE_NOW = {}  # session_id -> (time computed, face_now or None): the last live face read, cached for FACE_NOW_CACHE_S
FACE_NOW_WINDOW_S, FACE_NOW_MIN_FRAMES, FACE_NOW_CACHE_S = 3.0, 3, 1.0
FACE_DIM = 1400
FACE_COMPARE = os.environ.get("EMOTION_FACE_COMPARE", "0") == "1"  # testing: when a session has both, log how close they are
FACE_ON = False if EMOTION_MOCK else (os.environ.get("EMOTION_FACE", "0") == "1")
MAX_PENDING_FRAMES, FACE_BUFFER = 2, 400
PENDING = {"frames": 0}


def _model_card():
    """model_card.json written next to the trained heads by the export script ({} for the original v0 heads)."""
    import json
    from runtime_config import SERVICE
    try:
        return json.loads((SERVICE / "model_card.json").read_text())
    except (OSError, ValueError):
        return {}


CARD = _model_card()
MODEL_VERSION = "emotion-v0-mock" if EMOTION_MOCK else (CARD.get("version", "emotion-v0") + "-audio-text" + ("-face" if FACE_ON else ""))
# Per-conversation user baseline (subtract the running mean of the conversation's earlier turns). The heads declare how
# they were meant to be served (model card "user_baseline"); EMOTION_USER_BASELINE=on|off overrides. v1 is served with it
# OFF: the running mean also absorbs a persistent mood, so readings of a consistently low conversation drift to neutral.
USER_BASELINE = os.environ.get("EMOTION_USER_BASELINE", CARD.get("user_baseline", "on")) == "on"
BASELINE_K = 8.0 if USER_BASELINE else 1e12  # k -> infinity: effective mean == reference mean for every turn
MIN_AUDIO_S, SESSION_TTL_S, JOB_TTL_S = 0.3, 7200, 60
MAX_AUDIO_BYTES = 2 * 48000 * 300  # five minutes of 16-bit audio at the highest accepted rate (journals are capped at 3)
MAX_FRAME_BYTES = 2_000_000
MAX_TEXT_CHARS = 20000  # longer transcripts are cut, not rejected (the text encoder truncates long input anyway)
MAX_SESSIONS = 500  # the least recently used session state is dropped beyond this
MAX_AUDIO_CHUNKS = 120


@asynccontextmanager
async def lifespan(app):
    global ENG
    t0 = time.time()
    if EMOTION_MOCK:
        ENG = _build_mock_engine()
        print(f"emotion engine ready in {time.time() - t0:.2f} s (mock mode)", flush=True)
    else:
        ENG = Engine(load_face=FACE_ON, load_asr=False)  # the caller supplies the transcript; the camera branch only when asked for
        if FACE_ON:  # the first frame pays for the CUDA kernels and the detector: do it now, not during a call
            for _ in range(2):
                ENG.face.process(np.zeros((640, 360, 3), np.uint8), 0.0)
            ENG.face.reset()
        print(f"emotion engine ready in {time.time() - t0:.0f} s", flush=True)
    yield


app = FastAPI(title="Solace emotion service", version="0.1", lifespan=lifespan)


class Finalize(BaseModel):
    session_id: str
    turn_id: str
    text: str = ""
    use_audio: bool = True
    use_face: bool = True  # when False (face consent off), drop any cached phone vector and skip face fusion
    max_audio_wait_ms: int = 500  # how long to wait for the audio features before answering from the text alone
    face_window: Optional[List[float]] = None  # [t0, t1] on the clock of the /frame calls: pool the frames inside it

    @field_validator("text")
    @classmethod
    def _cut_text(cls, v: str) -> str:
        return v[:MAX_TEXT_CHARS]


class TextReq(BaseModel):
    session_id: str
    text: str

    @field_validator("text")
    @classmethod
    def _cut_text(cls, v: str) -> str:
        return v[:MAX_TEXT_CHARS]


class ResetReq(BaseModel):
    session_id: str


def _drop_session(k):
    for store in (STATES, BASELINES, FACES, TRACK, PHONE_FACES, FACE_NOW, LAST_USED):
        store.pop(k, None)


def state_of(session_id):
    now = time.time()
    for k in [k for k, t in LAST_USED.items() if now - t > SESSION_TTL_S]:
        _drop_session(k)
    if session_id not in LAST_USED and len(LAST_USED) >= MAX_SESSIONS:
        for k, _ in sorted(LAST_USED.items(), key=lambda kv: kv[1])[: len(LAST_USED) - MAX_SESSIONS + 1]:
            _drop_session(k)
    for k in [k for k, (t, _) in JOBS.items() if now - t > JOB_TTL_S]:
        JOBS.pop(k, None)
    LAST_USED[session_id] = now
    return STATES.setdefault(session_id, EmotionState())


def baseline_of(session_id) -> UserBaselineTracker:
    return BASELINES.setdefault(session_id, UserBaselineTracker(k=BASELINE_K))


def clean(o):
    if isinstance(o, dict):
        return {k: clean(v) for k, v in o.items()}
    if isinstance(o, (list, tuple)):
        return [clean(v) for v in o]
    if isinstance(o, (np.floating, float)):
        return None if not np.isfinite(o) else float(o)
    return o


def audio_job(pcm: bytes, sr: int, chunk_s: float = 0.0):
    """Raw audio features: ONE vector, or (chunk_s > 0 and a long recording) one per ~chunk_s window,
    along with per-window speech-activity ratios so silent stretches don't wash out peaks."""
    x = np.frombuffer(pcm, np.int16).astype(np.float32) / 32768.0
    if sr != 16000:
        from scipy.signal import resample_poly
        g = gcd(sr, 16000)
        x = resample_poly(x, 16000 // g, sr // g).astype(np.float32)
    t = time.time()
    parts = [x]
    if chunk_s > 0 and len(x) > 1.5 * chunk_s * 16000:
        n = min(int(len(x) // (chunk_s * 16000)), MAX_AUDIO_CHUNKS)
        size = len(x) // n
        parts = [x[i * size:(i + 1) * size] if i < n - 1 else x[i * size:] for i in range(n)]
    speech_ratios = compute_speech_activity_ratios(parts, sr=16000)
    raws = [ENG.audio.features(p) for p in parts]
    return {"raws": raws, "speech_ratios": speech_ratios}, int(1000 * (time.time() - t))


def face_vector(session_id, window, baseline: Optional[UserBaselineTracker] = None, use_face: bool = True):
    """Normalised face vector and structured quality report. Two sources: phone-computed
    1,400-d vector (wins), or quality-weighted pooled camera frames inside [window].
    When [use_face] is False, any stored phone vector is purged and no face signal is used."""
    if not use_face:
        PHONE_FACES.pop(session_id, None)
        return None, None
    stored = PHONE_FACES.get(session_id)
    phone = None
    if stored is not None:
        received, vec = stored
        if time.time() - received <= PHONE_FACE_MAX_AGE_S:
            phone = vec
        else:
            PHONE_FACES.pop(session_id, None)
    if phone is not None:
        if FACE_COMPARE and FACE_ON and window and len(window) == 2 and FACES.get(session_id):
            _log_face_comparison(session_id, phone, window)
        if baseline is not None:
            ENG.norm.set_user_mean("V", baseline.effective_mean("V", ENG.norm.mu["V"]))
        xv = ENG.norm("V", phone)
        if baseline is not None:
            baseline.update("V", phone)
            ENG.norm.set_user_mean("V", None)
        return xv, {"total_frames": 1, "usable_frames": 1, "reason": None, "source": "phone"}
    if not (FACE_ON and window and len(window) == 2):
        return None, None
    buf = FACES.get(session_id)
    if not buf:
        return None, {"total_frames": 0, "usable_frames": 0, "reason": "no_frames"}
    raw, quality = pool_face_with_quality(
        [(r, e) for t, r, e in list(buf) if window[0] <= t <= window[1]],
        min_usable=MIN_USABLE,
    )
    if raw is None:
        return None, quality
    if baseline is not None:
        ENG.norm.set_user_mean("V", baseline.effective_mean("V", ENG.norm.mu["V"]))
    xv = ENG.norm("V", raw)
    if baseline is not None:
        baseline.update("V", raw)
        ENG.norm.set_user_mean("V", None)
    return xv, quality


def face_mood_word(lv, la):
    """A plain word for the face read. Neutral wins when it is the largest valence class; otherwise the sign of
    positive vs negative and high vs low arousal pick one of four words."""
    if lv["neutral"] >= max(lv["negative"], lv["positive"]):
        return "neutral"
    high = la["high"] > la["low"]
    if lv["positive"] > lv["negative"]:
        return "excited or upbeat" if high else "calm or content"
    return "tense or upset" if high else "tired or low"


def _normalise_face_readonly(raw, baseline: Optional[UserBaselineTracker]):
    """Normalise a pooled face vector with the session's user baseline applied, WITHOUT updating the baseline."""
    if baseline is not None:
        ENG.norm.set_user_mean("V", baseline.effective_mean("V", ENG.norm.mu["V"]))
    try:
        return ENG.norm("V", raw)
    finally:
        if baseline is not None:
            ENG.norm.set_user_mean("V", None)


def face_now_of(session_id, baseline: Optional[UserBaselineTracker] = None):
    """The face read of the LAST FACE_NOW_WINDOW_S seconds of the session's /frame calls (frame clock t), V head only.
    None unless at least FACE_NOW_MIN_FRAMES usable frames are in that window. Runs on the engine worker; changes no state."""
    rows = list(FACES.get(session_id) or [])
    if not rows:
        return None
    t_end = max(t for t, _, _ in rows)
    frames = [(r, e) for t, r, e in rows if t_end - FACE_NOW_WINDOW_S <= t <= t_end]
    raw, quality = pool_face_with_quality(frames, min_usable=FACE_NOW_MIN_FRAMES)
    if raw is None:
        return None
    est = ENG.heads.predict(None, None, _normalise_face_readonly(raw, baseline))
    if est is None:
        return None
    return {
        "lv": est["lv"],
        "la": est["la"],
        "l7": est["l7"],
        "mood": face_mood_word(est["lv"], est["la"]),
        "usable_frames": int(quality["usable_frames"]),
    }


def face_read_of(vec):
    """The face read of 1,400 numbers a phone pooled itself from its last few camera frames, V head only. Stores nothing."""
    est = ENG.heads.predict(None, None, _normalise_face_readonly(vec, None))
    if est is None:
        return None
    return {"lv": est["lv"], "la": est["la"], "l7": est["l7"], "mood": face_mood_word(est["lv"], est["la"])}


def _now():
    return time.time()


async def face_now_cached(session_id):
    """face_now for the /frame response: recomputed at most once per FACE_NOW_CACHE_S per session, cached in between."""
    now = _now()
    hit = FACE_NOW.get(session_id)
    if hit is not None and 0 <= now - hit[0] < FACE_NOW_CACHE_S:
        return hit[1]
    loop = asyncio.get_running_loop()
    value = await loop.run_in_executor(POOL, face_now_of, session_id, BASELINES.get(session_id))
    FACE_NOW[session_id] = (now, value)
    return value


def face_only_job(xv, state):
    """A turn with no usable speech and no words: the V-only estimate. build_cue never smooths it or cues from it."""
    est = ENG.heads.predict(None, None, xv)
    if est is None:
        return None, None, 0, []
    return est, build_cue(est, state, ""), 0, []


def _log_face_comparison(session_id, phone, window):
    """Testing aid (EMOTION_FACE_COMPARE=1): the phone's vector against the one this server pooled from the same frames."""
    raw = pool_face([(r, e) for t, r, e in list(FACES.get(session_id) or []) if window[0] <= t <= window[1]])
    if raw is None:
        print(f"[face-compare {session_id}] the server pooled no vector (fewer than 3 usable frames); phone vector kept", flush=True)
        return
    cos = float(np.dot(raw, phone) / (np.linalg.norm(raw) * np.linalg.norm(phone) + 1e-12))
    pa = ENG.heads.predict(None, None, ENG.norm("V", raw))
    pb = ENG.heads.predict(None, None, ENG.norm("V", phone))
    names = list(pa["l7"].keys())
    ta, tb = max(names, key=lambda n: pa["l7"][n]), max(names, key=lambda n: pb["l7"][n])
    l1 = sum(abs(pa["l7"][n] - pb["l7"][n]) for n in names)
    print(f"[face-compare {session_id}] cosine {cos:.5f}  server top={ta} phone top={tb}  L1 prob diff {l1:.3f}  "
          f"max|diff| first 120 {float(np.abs(raw[:120] - phone[:120]).max()):.4f}  usable frames server={sum(1 for t, r, e in list(FACES.get(session_id) or []) if r['usable'])}",
          flush=True)


def estimate_job(audio_data, text, state, xv=None, baseline: Optional[UserBaselineTracker] = None):
    """[audio_data] is None, one raw vector, a list of vectors, or {'raws': [...], 'speech_ratios': [...]}.
    Uses empirical-Bayes user baseline shrinkage, speech-weighted transcript slicing/pooling,
    and cross-modal incongruence detection."""
    if isinstance(audio_data, dict):
        raws = audio_data.get("raws") or [None]
        speech_ratios = audio_data.get("speech_ratios") or [1.0] * len(raws)
    elif isinstance(audio_data, list):
        raws = audio_data
        speech_ratios = [1.0] * len(raws)
    else:
        raws = [audio_data]
        speech_ratios = [1.0]

    words = text.split()
    segments = allocate_words_by_weights(words, speech_ratios) if len(raws) > 1 else [text]
    t = time.time()
    ests = []
    est_words = []  # how many of the transcript's words went with each window (the app slices the transcript the same way)
    raw_a_seen = []
    raw_t_seen = []
    last_xa = None
    last_xt = None

    if baseline is not None:
        ENG.norm.set_user_mean("A", baseline.effective_mean("A", ENG.norm.mu["A"]))
        ENG.norm.set_user_mean("T", baseline.effective_mean("T", ENG.norm.mu["T"]))
    try:
        for i, raw in enumerate(raws):
            seg = segments[i] if i < len(segments) else ""
            raw_t = ENG.text.features(seg) if seg.strip() else None
            xa = ENG.norm("A", raw) if raw is not None else None
            xt = ENG.norm("T", raw_t) if raw_t is not None else None
            if raw is not None:
                raw_a_seen.append(raw)
            if raw_t is not None:
                raw_t_seen.append(raw_t)
            last_xa, last_xt = xa, xt
            est = ENG.heads.predict(xa, xt, xv)
            if est is not None:
                ests.append(est)
                est_words.append(len(seg.split()))

        ms_text = int(1000 * (time.time() - t))
        if not ests:
            return None, None, ms_text, []

        est, window_summaries = pool_window_estimates(ests, speech_ratios)
        for summary, n_words in zip(window_summaries, est_words):
            summary["n_words"] = n_words
        if est is not None and len(ests) == 1 and last_xa is not None and last_xt is not None:
            est_a = ENG.heads.predict(last_xa, None, None)
            est_t = ENG.heads.predict(None, last_xt, None)
            if est_a is not None and est_t is not None:
                est = {**est, "modalities": {"A": est_a["lv"], "T": est_t["lv"]}}
    finally:
        if baseline is not None:
            ENG.norm.set_user_mean("A", None)
            ENG.norm.set_user_mean("T", None)

    if baseline is not None:
        if raw_a_seen:
            baseline.update("A", np.mean(np.stack(raw_a_seen), axis=0))
        if raw_t_seen:
            baseline.update("T", np.mean(np.stack(raw_t_seen), axis=0))

    return est, build_cue(est, state, text), ms_text, (window_summaries if len(ests) > 1 else [])


def pack(est, decision, windows=None, calibrated_turns=None, face_quality=None, **timings):
    if est is None:
        out = dict(estimate=None, decision=None, cue=None, model_version=MODEL_VERSION, timings_ms=timings)
    else:
        dv = {k: decision[k] for k in ("mood", "tier", "valence", "arousal", "suppressed", "safety", "pattern", "incongruent") if k in decision}
        clean_est = {k: v for k, v in est.items() if k != "modalities"}
        out = dict(estimate=clean_est, decision=dv, cue=decision["cue"], model_version=MODEL_VERSION, timings_ms=timings)
    if windows:
        out["windows"] = windows
    if calibrated_turns:
        out["calibrated_turns"] = calibrated_turns
    if face_quality is not None:
        out["face_quality"] = face_quality
    return clean(out)


@app.get("/healthz")
async def healthz():
    gpu_mb = 0
    try:
        import torch
        if torch.cuda.is_available():
            gpu_mb = int(torch.cuda.memory_allocated() / 1e6)
    except Exception:
        pass
    return dict(
        ready=ENG is not None,
        mock=EMOTION_MOCK,
        model_version=MODEL_VERSION,
        face=FACE_ON,
        sessions=len(STATES),
        pending_audio=len(JOBS),
        gpu_allocated_mb=gpu_mb,
    )


def _reject_large(request: Request, limit: int):
    """Refuse before reading the body when the declared size is already too large."""
    declared = request.headers.get("content-length")
    if declared is not None:
        try:
            too_large = int(declared) > limit
        except ValueError:
            raise HTTPException(400, "bad Content-Length")
        if too_large:
            raise HTTPException(413, "body too large")


@app.post("/v1/emotion/audio")
async def audio(request: Request, session_id: str, turn_id: str, sample_rate: int = 16000, chunk_s: float = 0.0):
    if sample_rate < 8000 or sample_rate > 48000:
        raise HTTPException(400, "sample_rate out of range")
    if not math.isfinite(chunk_s) or chunk_s < 0:
        raise HTTPException(400, "chunk_s must be a non-negative number")
    if chunk_s:
        chunk_s = min(max(chunk_s, 1.0), 60.0)
    _reject_large(request, MAX_AUDIO_BYTES)
    pcm = await request.body()
    if len(pcm) > MAX_AUDIO_BYTES:
        raise HTTPException(413, "audio too long")
    if len(pcm) % 2:
        raise HTTPException(400, "PCM must be 16-bit samples (an even number of bytes)")
    if len(pcm) < 2 * sample_rate * MIN_AUDIO_S:
        return dict(accepted=False, reason="too short")
    state_of(session_id)
    JOBS[(session_id, turn_id)] = (time.time(), asyncio.wrap_future(POOL.submit(audio_job, pcm, sample_rate, chunk_s)))
    return dict(accepted=True, bytes=len(pcm))


@app.post("/v1/emotion/finalize")
async def finalize(req: Finalize):
    state = state_of(req.session_id)
    baseline = baseline_of(req.session_id)
    raw_a, ms_audio = None, None
    job = JOBS.pop((req.session_id, req.turn_id), None) if req.use_audio else None
    if job:
        try:
            raw_a, ms_audio = await asyncio.wait_for(asyncio.shield(job[1]), timeout=max(0.05, req.max_audio_wait_ms / 1000.0))
        except asyncio.TimeoutError:
            raw_a = None  # audio not ready in time: continue with text only; the late result is simply dropped
        except Exception as exc:
            raw_a = None  # audio features failed: continue with text only
            log.warning("audio features failed for a turn: %s", type(exc).__name__)
    loop = asyncio.get_running_loop()
    xv, face_quality = await loop.run_in_executor(
        POOL, face_vector, req.session_id, req.face_window if req.use_face else None, baseline, req.use_face
    )
    if raw_a is None and not req.text.strip() and xv is not None:
        # face-only turn: no usable speech and no words, but a face window with enough usable frames
        est, decision, ms_text, windows = await loop.run_in_executor(POOL, face_only_job, xv, state)
    else:
        est, decision, ms_text, windows = await loop.run_in_executor(
            POOL, estimate_job, raw_a, req.text, state, xv, baseline
        )
    out = pack(
        est,
        decision,
        windows=windows,
        calibrated_turns=baseline.counts(),
        face_quality=face_quality,
        audio=ms_audio,
        text=ms_text,
    )
    if xv is not None:
        # The face on its own, for the person's optional "how you looked" view. Never used for the cue or the decision:
        # the face is the weakest signal, so it is reported separately and labelled as a rough guess by the app.
        face_est = await loop.run_in_executor(POOL, ENG.heads.predict, None, None, xv)
        if face_est is not None:
            out["face"] = clean(face_est)
    return out


def frame_job(session_id, jpg, t):
    fr = cv2.imdecode(np.frombuffer(jpg, np.uint8), cv2.IMREAD_COLOR)
    if fr is None:
        return dict(accepted=False, reason="not an image")
    f = ENG.face
    f.prev, f.miss = TRACK.get(session_id, (None, 99))  # the models are shared, the tracker state belongs to the session
    rec, emb = f.process(fr, t)
    TRACK[session_id] = (f.prev, f.miss)
    FACES.setdefault(session_id, deque(maxlen=FACE_BUFFER)).append((t, rec, emb))
    return dict(accepted=True, found=int(rec["found"]), usable=int(rec["usable"]),
                face_h=None if rec["box"] is None else round(rec["box"][3], 3))


class FaceNowReq(BaseModel):
    session_id: str


@app.post("/v1/emotion/frame")
async def frame(request: Request, session_id: str, t: float):
    if not math.isfinite(t):
        raise HTTPException(400, "t must be a finite number")
    if not FACE_ON or ENG is None or ENG.face is None:
        return dict(accepted=False, reason="camera analysis is off", face_now=None)
    _reject_large(request, MAX_FRAME_BYTES)
    jpg = await request.body()
    if not 100 <= len(jpg) <= MAX_FRAME_BYTES:
        return dict(accepted=False, reason="bad size", face_now=None)
    if PENDING["frames"] >= MAX_PENDING_FRAMES:
        # frames are droppable; audio and text jobs are not. The cached face read is still returned.
        hit = FACE_NOW.get(session_id)
        return dict(accepted=False, reason="busy", face_now=hit[1] if hit else None)
    state_of(session_id)
    PENDING["frames"] += 1
    try:
        loop = asyncio.get_running_loop()
        out = await loop.run_in_executor(POOL, frame_job, session_id, jpg, t)
    finally:
        PENDING["frames"] -= 1
    out["face_now"] = await face_now_cached(session_id)
    return clean(out)


@app.post("/v1/emotion/face_now")
async def face_now_endpoint(req: FaceNowReq):
    """The live face read without recording a frame. Changes no state (no session created, no cache written)."""
    if not FACE_ON or ENG is None:
        return dict(face_now=None)
    loop = asyncio.get_running_loop()
    value = await loop.run_in_executor(POOL, face_now_of, req.session_id, BASELINES.get(req.session_id))
    return clean(dict(face_now=value))


@app.post("/v1/emotion/face_vector")
async def face_vector_in(request: Request, session_id: str):
    """A phone that read the face ITSELF sends only the resulting 1,400 numbers (float32, little endian), never pictures."""
    _reject_large(request, FACE_DIM * 4)
    body = await request.body()
    if len(body) != FACE_DIM * 4:
        raise HTTPException(400, f"expected {FACE_DIM} float32 values")
    vec = np.frombuffer(body, dtype="<f4").astype(np.float32)
    if not np.all(np.isfinite(vec)):
        raise HTTPException(400, "values must be finite")
    state_of(session_id)
    PHONE_FACES[session_id] = (time.time(), vec)
    return dict(accepted=True)


@app.post("/v1/emotion/face_read")
async def face_read(request: Request):
    """The live face read for a phone that reads the face ITSELF: it sends the 1,400 numbers pooled from its last few
    frames (float32, little endian), never pictures, and gets {face_now} back. Nothing is kept: no session, no cache."""
    if ENG is None:
        return dict(face_now=None)
    _reject_large(request, FACE_DIM * 4)
    body = await request.body()
    if len(body) != FACE_DIM * 4:
        raise HTTPException(400, f"expected {FACE_DIM} float32 values")
    vec = np.frombuffer(body, dtype="<f4").astype(np.float32)
    if not np.all(np.isfinite(vec)):
        raise HTTPException(400, "values must be finite")
    loop = asyncio.get_running_loop()
    value = await loop.run_in_executor(POOL, face_read_of, vec)
    return clean(dict(face_now=value))


@app.post("/v1/emotion/text")
async def text_only(req: TextReq):
    state = state_of(req.session_id)
    baseline = baseline_of(req.session_id)
    loop = asyncio.get_running_loop()
    est, decision, ms_text, _ = await loop.run_in_executor(
        POOL, estimate_job, None, req.text, state, None, baseline
    )
    return pack(est, decision, calibrated_turns=baseline.counts(), text=ms_text)


@app.post("/v1/emotion/reset")
async def reset(req: ResetReq):
    _drop_session(req.session_id)
    return dict(ok=True)
