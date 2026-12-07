"""Journal check-ins: transcribe and read the emotion of what a person says or writes to THEMSELVES. No chat model is involved.

  POST /v1/journal/text    JSON {session_id, text}                          -> {transcript, safety, emotion}
  POST /v1/journal/audio   ?session_id=&sample_rate=16000&face=0|1  body: raw int16 mono PCM of the whole recording
                                                                      -> {transcript, confidence, language, duration_s, safety, emotion}
  POST /v1/journal/frame   ?session_id=       body: ONE upright JPEG taken while recording a video journal -> {usable, face_now}
  POST /v1/journal/face_read ?session_id=     body: 1,400 float32 a phone pooled from its last frames -> {face_now} (live hint only)
  POST /v1/journal/face_features ?session_id=  body: 1,400 float32 a phone computed from its own camera -> {accepted}

`emotion` is null when the optional emotion service is off or unavailable (the app then saves the entry without an analysis rather
than inventing one). Otherwise it is {pattern, mood, tier, valence, arousal, estimate: {l7, lv, la}, model_version} for the signals
that were present (A voice, T words, V face). Camera frames are only used when the server switch SOLACE_EMOTION_FACE=1 is on AND the app
says `face=1` (its own separate consent); they are kept in memory by the emotion service for this recording only and discarded after.
`safety` is the crisis-language gate's level for the text (or null); the app decides what to show, the words are never echoed or logged.
"""
import asyncio
import logging
import os
import time
from typing import Any, Dict, Optional

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel

from consent_monitor import consent_monitor
import safety_gate

logger = logging.getLogger("solace_companion.journal")

MAX_AUDIO_S = 180
MIN_AUDIO_S = 0.5
MAX_TEXT_CHARS = 20000
WINDOW_S = 12.0  # long recordings are read in windows of about this length (the models were trained on short clips)
FACE_SERVER_ENABLED = os.environ.get("SOLACE_EMOTION_FACE") == "1"
FACE_VECTOR_BYTES = 1400 * 4  # the face numbers a phone can send instead of camera frames: 1,400 float32 values
MAX_FRAME_BYTES = 2_000_000
MAX_AUDIO_BYTES = MAX_AUDIO_S * 48000 * 2  # the largest recording the sample-rate range allows (16-bit mono)
FIRST_FRAME_TTL_S = 600.0  # a recording whose start was never closed is forgotten after this long


def _refuse_by_content_length(request: Request, limit: int, status: int = 413) -> None:
    """Refuse an oversized body from its declared Content-Length, before any of it is read."""
    declared = request.headers.get("content-length")
    if declared is None:
        return
    try:
        size = int(declared)
    except ValueError:
        raise HTTPException(400, "bad Content-Length")
    if size > limit:
        raise HTTPException(status, "payload too large")


class TextEntry(BaseModel):
    session_id: str
    text: str


def _consent_flag(request: Request, header_name: str, *, default: bool = False) -> bool:
    raw = request.headers.get(header_name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _emotion_view(res: Optional[Dict[str, Any]], face_ok: bool = False) -> Optional[Dict[str, Any]]:
    """What the app needs from the emotion service's answer (the chat cue is dropped: there is no chat here).
    [face_ok]: the person's face consent allows the face's own reading, which is then included as `face` ({lv, la, l7})."""
    if not res or not res.get("decision"):
        return None
    d = res["decision"]
    view = {"pattern": d.get("pattern"), "mood": d.get("mood"), "tier": d.get("tier"), "valence": d.get("valence"),
            "arousal": d.get("arousal"), "estimate": res.get("estimate"), "model_version": res.get("model_version")}
    windows = res.get("windows")
    if isinstance(windows, list) and windows:
        # how the reading moved across a long recording, piece by piece (about 12 s each): mood, valence, arousal, n_words
        view["windows"] = [{k: w.get(k) for k in ("index", "mood", "valence", "arousal", "speech_ratio", "n_words")}
                           for w in windows if isinstance(w, dict)]
    face = res.get("face")
    if face_ok and face:
        view["face"] = {"lv": face.get("lv"), "la": face.get("la"), "l7": face.get("l7")}
    return view


def build_router(stt: Any, emotion: Any, *, authorize=None) -> APIRouter:
    if authorize is None:
        from auth_http import server_auth
        authorize = server_auth.require_http_session
    router = APIRouter(prefix="/v1/journal")
    stt_lock = asyncio.Lock()
    first_frame_at: Dict[str, float] = {}

    @router.post("/text")
    async def journal_text(entry: TextEntry, request: Request) -> Dict[str, Any]:
        await authorize(request, entry.session_id)
        text = entry.text.strip()
        if not text or len(text) > MAX_TEXT_CHARS:
            raise HTTPException(400, "text is empty or too long")
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_monitor.record(
            "journal",
            "allowed" if consent_emotion else "skipped_no_consent",
            session_id=entry.session_id,
            detail=f"POST /v1/journal/text · emotion={'ON' if consent_emotion else 'OFF'}",
        )
        res = await emotion.text(entry.session_id, text) if (consent_emotion and emotion.usable) else None
        if consent_emotion and emotion.usable:
            await emotion.reset(entry.session_id)
        return {"transcript": text, "safety": safety_gate.assess(text), "emotion": _emotion_view(res)}

    @router.post("/frame")
    async def journal_frame(request: Request, session_id: str) -> Dict[str, Any]:
        await authorize(request, session_id)
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_face = _consent_flag(request, "X-Solace-Consent-Face")
        consent_monitor.record(
            "journal",
            "allowed" if consent_emotion else "skipped_no_consent",
            session_id=session_id,
            detail=f"POST /v1/journal/audio · emotion={'ON' if consent_emotion else 'OFF'}, face={'ON' if consent_face else 'OFF'}",
        )
        if not (consent_emotion and consent_face and FACE_SERVER_ENABLED and emotion.usable):
            if not (consent_emotion and consent_face):
                consent_monitor.record("face", "refused_no_consent", session_id=session_id, detail="POST /v1/journal/frame refused (face/emotion consent OFF)")
            return {"usable": None, "accepted": False}
        _refuse_by_content_length(request, MAX_FRAME_BYTES)
        jpeg = await request.body()
        if not 100 <= len(jpeg) <= MAX_FRAME_BYTES:
            return {"usable": None, "accepted": False}
        now = time.monotonic()
        for stale_id, started in list(first_frame_at.items()):  # a recording that never closed must not be kept for ever
            if now - started > FIRST_FRAME_TTL_S:
                del first_frame_at[stale_id]
        first_frame_at.setdefault(session_id, now)
        res = await emotion.frame(session_id, now, jpeg)
        out = {"usable": None if not res or not res.get("accepted") else res.get("usable"), "accepted": bool(res and res.get("accepted"))}
        if res and "face_now" in res:
            out["face_now"] = res["face_now"]  # the live face read (null when there is not enough to read yet)
        return out

    @router.post("/face_features")
    async def journal_face_features(request: Request, session_id: str) -> Dict[str, Any]:
        """A phone that read the face ITSELF sends only the 1,400 resulting numbers (float32), never pictures. They are
        used for this session's emotion reading instead of camera frames."""
        await authorize(request, session_id)
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_face = _consent_flag(request, "X-Solace-Consent-Face")
        consent_monitor.record(
            "journal",
            "allowed" if consent_emotion else "skipped_no_consent",
            session_id=session_id,
            detail=f"POST /v1/journal/audio · emotion={'ON' if consent_emotion else 'OFF'}, face={'ON' if consent_face else 'OFF'}",
        )
        _refuse_by_content_length(request, FACE_VECTOR_BYTES, status=400)
        raw = await request.body()
        if len(raw) != FACE_VECTOR_BYTES:
            raise HTTPException(400, f"expected {FACE_VECTOR_BYTES} bytes (1,400 float32 values)")
        accepted = bool(consent_emotion and consent_face and emotion.usable and await emotion.face_vector(session_id, raw))
        if not (consent_emotion and consent_face):
            consent_monitor.record("face", "refused_no_consent", session_id=session_id, detail="POST /v1/journal/face_features refused (face/emotion consent OFF)")
        return {"accepted": accepted}

    @router.post("/face_read")
    async def journal_face_read(request: Request, session_id: str) -> Dict[str, Any]:
        """The live face hint for a phone that reads the face ITSELF: 1,400 numbers pooled from its last few frames (never
        pictures) in, {face_now} out. Nothing is kept for the recording: the entry's own reading still comes from
        /face_features + /audio."""
        await authorize(request, session_id)
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_face = _consent_flag(request, "X-Solace-Consent-Face")
        consent_monitor.record(
            "journal",
            "allowed" if consent_emotion else "skipped_no_consent",
            session_id=session_id,
            detail=f"POST /v1/journal/audio · emotion={'ON' if consent_emotion else 'OFF'}, face={'ON' if consent_face else 'OFF'}",
        )
        _refuse_by_content_length(request, FACE_VECTOR_BYTES, status=400)
        raw = await request.body()
        if len(raw) != FACE_VECTOR_BYTES:
            raise HTTPException(400, f"expected {FACE_VECTOR_BYTES} bytes (1,400 float32 values)")
        if not (consent_emotion and consent_face and emotion.usable):
            if not (consent_emotion and consent_face):
                consent_monitor.record("face", "refused_no_consent", session_id=session_id, detail="POST /v1/journal/face_read refused (face/emotion consent OFF)")
            return {"face_now": None}
        return {"face_now": await emotion.face_read(raw)}

    @router.post("/audio")
    async def journal_audio(request: Request, session_id: str, sample_rate: int = 16000, face: int = 0,
                            words: Optional[str] = None) -> Dict[str, Any]:
        """[words]: what a phone with its own speech model already wrote down. They are used as they are (this server's
        speech model does not run), and the audio is still read for emotion."""
        await authorize(request, session_id)
        if not 8000 <= sample_rate <= 48000:
            raise HTTPException(400, "sample_rate out of range")
        supplied = (words or "").strip()
        if len(supplied) > MAX_TEXT_CHARS:
            raise HTTPException(400, "words too long")
        _refuse_by_content_length(request, MAX_AUDIO_BYTES)
        pcm = await request.body()
        seconds = len(pcm) / 2 / sample_rate
        if seconds < MIN_AUDIO_S:
            raise HTTPException(400, "recording too short")
        if seconds > MAX_AUDIO_S:
            raise HTTPException(413, f"recording longer than {MAX_AUDIO_S} s")
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_face = _consent_flag(request, "X-Solace-Consent-Face")
        consent_monitor.record(
            "journal",
            "allowed" if consent_emotion else "skipped_no_consent",
            session_id=session_id,
            detail=f"POST /v1/journal/audio · emotion={'ON' if consent_emotion else 'OFF'}, face={'ON' if consent_face else 'OFF'}",
        )
        turn_id = f"journal_{session_id}"
        upload = None
        if consent_emotion and emotion.usable:
            upload = asyncio.ensure_future(emotion.start_audio(session_id, turn_id, pcm, sample_rate, chunk_s=WINDOW_S))  # runs beside the transcription
        if supplied:
            text, confidence, language = supplied, 1.0, "en"  # the phone already wrote it down: do not transcribe again
        else:
            async with stt_lock:
                text, confidence, language = await asyncio.to_thread(stt.transcribe, pcm, sample_rate)
        text = (text or "").strip()
        res = None
        if consent_emotion and emotion.usable:
            accepted = bool(await upload) if upload is not None else False
            window = None
            start = first_frame_at.pop(session_id, None)
            if face and consent_face and FACE_SERVER_ENABLED and start is not None:
                window = [start - 0.5, time.monotonic()]
            res = await emotion.finalize(session_id, turn_id, text, use_audio=accepted, max_audio_wait_ms=15000, face_window=window,
                                         timeout_s=30.0, use_face=bool(consent_face))  # a long recording is read window by window
            await emotion.reset(session_id)
        else:
            first_frame_at.pop(session_id, None)
            if upload is not None:
                upload.cancel()
        return {"transcript": text, "confidence": round(float(confidence), 2), "language": language, "duration_s": round(seconds, 1),
                "safety": safety_gate.assess(text), "emotion": _emotion_view(res, face_ok=consent_face)}

    return router
