"""Authenticated test leases for an explicitly started loopback gateway."""
import os
from urllib.parse import urlsplit

import httpx
from websockets.asyncio.client import connect


def headers():
    key = os.environ.get("SOLACE_PAIRING_TOKEN")
    if not key:
        raise RuntimeError("Start a local single_user gateway and set SOLACE_PAIRING_TOKEN for live tests.")
    return {"Authorization": f"Bearer {key}"}


def local_base():
    base = "http://" + os.environ.get("SOLACE_SERVER", "127.0.0.1:8000")
    parsed = urlsplit(base)
    if (parsed.hostname not in {"127.0.0.1", "localhost", "::1"} or parsed.username is not None
            or parsed.query or parsed.fragment or parsed.path):
        raise ValueError("Live tests require a loopback host:port")
    return base


def lease():
    with httpx.Client(trust_env=False, timeout=5) as client:
        response = client.post(local_base() + "/v1/sessions", headers=headers(), json={"purpose": "chat"})
        response.raise_for_status()
        return response.json()["session_id"]


def socket(session_id=None, **kwargs):
    url = "ws://" + urlsplit(local_base()).netloc + "/ws/v1/session?session_id=" + (session_id or lease())
    return connect(url, additional_headers=headers(), **kwargs)
