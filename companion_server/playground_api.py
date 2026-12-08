"""Playground: the person tries the camera face read on its own, outside any conversation. Nothing is stored and no words are involved.

  POST /v1/playground/frame   body: ONE upright JPEG (same size limits as journal frames). Needs the emotion AND face consent headers
                              (X-Solace-Consent-Emotion, X-Solace-Consent-Face), exactly like /v1/journal/frame.
                              -> {"face_now": {lv, la, l7, mood, usable_frames} | null, "accepted": bool}
  POST /v1/playground/reset   -> {"ok": true}   forgets this person's playground frames in the emotion service

The playground keeps its own emotion-service session, "pg-<uid>", separate from any conversation or journal. Both endpoints need a
signed-in person. When the emotion service is off (or unavailable) or the server's camera switch is off, they answer 503 with a
clear detail instead of pretending. Frames, numbers and words are never logged here.
"""
import re
import time
from typing import Any, Dict, Optional

from fastapi import APIRouter, HTTPException, Request

import journal_api
from journal_api import _consent_flag

MIN_FRAME_BYTES, MAX_FRAME_BYTES = 100, 2_000_000  # the same limits as the journal frames
_DEVICE_SESSION_RE = re.compile(r"^[A-Za-z0-9_-]{1,48}$")


def _session_id(uid: str, request: Optional[Request] = None) -> str:
    raw = request.headers.get("X-Solace-Device-Session", "").strip() if request is not None else ""
    if raw and _DEVICE_SESSION_RE.match(raw):
        return f"pg-{uid}-{raw}"
    return f"pg-{uid}"


def build_router(emotion: Any, *, identify=None) -> APIRouter:
    """[identify]: async (request) -> an object with a `uid` (the signed-in person). Defaults to the server's own auth."""
    if identify is None:
        from auth_http import server_auth
        identify = server_auth.http_identity
    router = APIRouter(prefix="/v1/playground")

    @router.post("/frame")
    async def playground_frame(request: Request) -> Dict[str, Any]:
        identity = await identify(request)
        consent_emotion = _consent_flag(request, "X-Solace-Consent-Emotion")
        consent_face = _consent_flag(request, "X-Solace-Consent-Face")
        if not (consent_emotion and consent_face):
            return {"face_now": None, "accepted": False}
        if not journal_api.FACE_SERVER_ENABLED:
            raise HTTPException(503, "camera analysis is off on this server")
        if not emotion.usable:
            raise HTTPException(503, "emotion analysis is off or unavailable")
        jpeg = await request.body()
        if not MIN_FRAME_BYTES <= len(jpeg) <= MAX_FRAME_BYTES:
            return {"face_now": None, "accepted": False}
        res: Optional[Dict[str, Any]] = await emotion.frame(_session_id(identity.uid, request), time.monotonic(), jpeg)
        return {"face_now": (res or {}).get("face_now"), "accepted": bool(res and res.get("accepted"))}

    @router.post("/reset")
    async def playground_reset(request: Request) -> Dict[str, Any]:
        identity = await identify(request)
        if not emotion.usable:
            raise HTTPException(503, "emotion analysis is off or unavailable")
        await emotion.reset(_session_id(identity.uid, request))
        return {"ok": True}

    return router
