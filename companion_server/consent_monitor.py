"""Loopback-only, zero-PII privacy and consent telemetry for the local control panel.

Records ONLY anonymized session tags, boolean consent states, and structural
enforcement events (e.g., consent toggled off + RAM flushed, frame refused).
Never records user text, transcripts, audio, images, identities, or raw session IDs.
"""
from __future__ import annotations

from collections import deque
import hashlib
import os
import threading
import time
from typing import Any, Deque, Dict, List, Optional
from urllib.parse import urlsplit

from fastapi import Request

_PROCESS_SALT = os.urandom(16)
_LOOPBACK_HOSTS = frozenset({"127.0.0.1", "::1"})
_ALLOWED_HOST_HEADERS = frozenset({"127.0.0.1", "localhost", "::1"})
_PROXY_HEADERS = frozenset({
    "x-forwarded-for",
    "x-forwarded-host",
    "x-forwarded-proto",
    "forwarded",
    "x-real-ip",
    "via",
    "tailscale-user-login",
    "tailscale-user-name",
})


def short_session_tag(session_id: Optional[str]) -> str:
    """Return a per-boot anonymized 4-hex-char tag for a session."""
    if not session_id:
        return "#----"
    digest = hashlib.sha256(_PROCESS_SALT + session_id.encode("utf-8", "ignore")).hexdigest()
    return f"#{digest[:4]}"


def is_strict_loopback(request: Request) -> bool:
    """True only for direct local loopback requests — never Tailscale/proxy traffic."""
    client = request.client
    if client is None or client.host not in _LOOPBACK_HOSTS:
        return False
    lower_headers = {k.lower() for k in request.headers.keys()}
    if lower_headers & _PROXY_HEADERS:
        return False
    host_header = (request.headers.get("host") or "").strip()
    if host_header:
        parsed = urlsplit(f"http://{host_header}")
        hostname = (parsed.hostname or "").lower()
        if hostname not in _ALLOWED_HOST_HEADERS:
            return False
    return True


class ConsentMonitor:
    """Thread-safe bounded ring buffer of privacy-safe consent enforcement events."""

    def __init__(self, maxlen: int = 80) -> None:
        self._lock = threading.Lock()
        self._events: Deque[Dict[str, Any]] = deque(maxlen=maxlen)
        self._seq = 0

    def record(
        self,
        kind: str,
        action: str,
        *,
        session_id: Optional[str] = None,
        detail: str = "",
    ) -> Dict[str, Any]:
        with self._lock:
            self._seq += 1
            entry = {
                "id": self._seq,
                "ts": int(time.time() * 1000),
                "kind": str(kind)[:24],
                "action": str(action)[:32],
                "session": short_session_tag(session_id),
                "detail": str(detail)[:140],
            }
            self._events.append(entry)
            return entry

    def clear(self) -> None:
        with self._lock:
            self._events.clear()
            self._seq = 0

    def snapshot(self, live_sessions: Dict[str, Any]) -> Dict[str, Any]:
        now_mono = time.monotonic()
        sessions: List[Dict[str, Any]] = []
        for sid, sess in list(live_sessions.items()):
            cfg = getattr(sess, "config", {}) or {}
            connected_at = getattr(sess, "_connected_at", now_mono)
            in_call = bool(getattr(sess, "listener", None) is not None or getattr(sess, "_explicit_duplex", False))
            phase = getattr(getattr(sess, "phase", None), "value", "idle")
            face_fn = getattr(sess, "face_allowed", None)
            face_ok = bool(face_fn()) if callable(face_fn) else bool(cfg.get("emotion_face"))
            sessions.append({
                "session": short_session_tag(sid),
                "mode": "call" if in_call else str(cfg.get("mode", "chat")),
                "phase": phase,
                "in_call": in_call,
                "connected_s": int(max(0.0, now_mono - connected_at)),
                "consents": {
                    "emotion": bool(cfg.get("emotion")),
                    "face": face_ok,
                    "memory_profile": bool(cfg.get("memory")),
                    "tts": bool(cfg.get("tts_enabled", True)),
                },
            })
        with self._lock:
            events = list(reversed(self._events))
        return {
            "server_time": int(time.time() * 1000),
            "active_count": len(sessions),
            "active_sessions": sessions,
            "events": events,
        }


consent_monitor = ConsentMonitor()
