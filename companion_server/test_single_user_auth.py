"""Adversarial security & exception tests for Single-User Paired-Key mode."""
import os
import secrets
import sys
import types
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

from auth_http import ServerAuth, protect_api
from auth_service import AuthError, AuthSettings, FirebaseVerifier, SingleUserVerifier, build_verifier
from session_api import build_router

STRONG_KEY = "solace_k_" + secrets.token_urlsafe(32)
ALT_KEY = "solace_k_" + secrets.token_urlsafe(32)
FAKE_JWT = "eyJhbGciOiJSUzI1NiJ9.eyJ1aWQiOiJhbGljZSJ9.signaturepart"


def _make_app(verifier):
    app = FastAPI()
    auth = ServerAuth(verifier=verifier)
    protect_api(app, auth=auth)
    app.include_router(build_router(auth, lambda ws, sid: None, {}))
    return app


@pytest.mark.parametrize(
    "bad_token",
    [
        "",
        "short",
        "a" * 40,  # zero entropy / single repeated char
        "ab" * 20,  # only 2 distinct chars
        "solace " + secrets.token_urlsafe(32),  # whitespace forbidden
        "1234567890" * 4,  # only 10 distinct chars (< 12)
    ],
)
def test_single_user_rejects_weak_or_malformed_pairing_keys(bad_token):
    with pytest.raises(AuthError) as exc:
        AuthSettings("", mode="single_user", pairing_token=bad_token).validate()
    assert exc.value.status == 503
    assert exc.value.code == "weak_pairing_key"


def test_single_user_forbids_emulator_host():
    with pytest.raises(AuthError) as exc:
        AuthSettings("", mode="single_user", emulator_host="127.0.0.1:9099", pairing_token=STRONG_KEY).validate()
    assert exc.value.status == 503


def test_single_user_verifies_strong_key_and_rejects_wrong_or_jwt():
    settings = AuthSettings("", mode="single_user", pairing_token=STRONG_KEY)
    verifier = build_verifier(settings)
    assert isinstance(verifier, SingleUserVerifier)

    app = _make_app(verifier)
    client = TestClient(app)

    # Missing auth header -> 401 auth_required
    r_none = client.post("/v1/sessions", json={"purpose": "chat"})
    assert r_none.status_code == 401
    assert r_none.json()["code"] == "auth_required"

    # Firebase JWT sent to Single-User server -> clear single_user_key_required code
    r_jwt = client.post("/v1/sessions", json={"purpose": "chat"}, headers={"Authorization": f"Bearer {FAKE_JWT}"})
    assert r_jwt.status_code == 401
    assert r_jwt.json()["code"] == "single_user_key_required"
    assert "Single-User" in r_jwt.json()["detail"]

    # Wrong/rotated pairing key -> clear pairing_key_invalid code (and never leaks real key)
    r_bad = client.post("/v1/sessions", json={"purpose": "chat"}, headers={"Authorization": f"Bearer {ALT_KEY}"})
    assert r_bad.status_code == 401
    assert r_bad.json()["code"] == "pairing_key_invalid"
    assert STRONG_KEY not in r_bad.text

    # Valid pairing key -> succeeds and issues session lease
    r_ok = client.post("/v1/sessions", json={"purpose": "chat"}, headers={"Authorization": f"Bearer {STRONG_KEY}"})
    assert r_ok.status_code == 200
    assert r_ok.json()["session_id"].startswith("sess_")


def test_firebase_server_identifies_stale_single_user_key_clearly():
    sdk = types.ModuleType("firebase_admin")
    sdk.initialize_app = lambda *args, **kwargs: object()
    InvalidIdTokenError = type("InvalidIdTokenError", (Exception,), {})

    def verify_fail(*args, **kwargs):
        raise InvalidIdTokenError("bad jwt")

    sdk.auth = types.SimpleNamespace(verify_id_token=verify_fail)
    sdk.credentials = types.SimpleNamespace(Base=type("Base", (), {}))

    with patch.dict(sys.modules, {"firebase_admin": sdk}), patch.dict(os.environ, {"SOLACE_FIREBASE_CHECK_REVOKED": "0"}, clear=True):
        verifier = FirebaseVerifier(AuthSettings("demo-proj", mode="firebase"))
        app = _make_app(verifier)
        client = TestClient(app)

        # Sending a non-JWT pairing key to a Firebase server returns firebase_signin_required
        r_key = client.post("/v1/sessions", json={"purpose": "chat"}, headers={"Authorization": f"Bearer {STRONG_KEY}"})
        assert r_key.status_code == 401
        assert r_key.json()["code"] == "firebase_signin_required"
        assert "Solace account" in r_key.json()["detail"]

        # Sending a malformed JWT returns invalid_token
        r_jwt = client.post("/v1/sessions", json={"purpose": "chat"}, headers={"Authorization": f"Bearer {FAKE_JWT}"})
        assert r_jwt.status_code == 401
        assert r_jwt.json()["code"] == "invalid_token"


def test_single_user_detects_runtime_env_key_or_mode_tampering():
    settings = AuthSettings("", mode="single_user", pairing_token=STRONG_KEY)
    verifier = SingleUserVerifier(settings)
    with patch.dict(os.environ, {"SOLACE_PAIRING_TOKEN": ALT_KEY}):
        with pytest.raises(AuthError) as exc:
            verifier(STRONG_KEY)
        assert exc.value.status == 503
        assert exc.value.code == "auth_env_changed"
    with patch.dict(os.environ, {"SOLACE_AUTH_MODE": "firebase"}):
        with pytest.raises(AuthError) as exc:
            verifier(STRONG_KEY)
        assert exc.value.status == 503
        assert exc.value.code == "auth_env_changed"


def test_websocket_refuses_pairing_key_in_query_string():
    settings = AuthSettings("", mode="single_user", pairing_token=STRONG_KEY)
    app = _make_app(SingleUserVerifier(settings))
    client = TestClient(app)
    with pytest.raises(Exception):
        with client.websocket_connect(f"/ws/v1/session?session_id=s1&key={STRONG_KEY}"):
            pass


def test_unconfigured_server_never_starts_anonymous_or_managed(monkeypatch):
    monkeypatch.delenv("SOLACE_AUTH_MODE", raising=False)
    monkeypatch.delenv("SOLACE_PAIRING_TOKEN", raising=False)
    monkeypatch.delenv("FIREBASE_AUTH_EMULATOR_HOST", raising=False)
    with pytest.raises(AuthError) as exc:
        AuthSettings.from_env()
    assert exc.value.code == "weak_pairing_key"
    monkeypatch.setenv("SOLACE_PAIRING_TOKEN", STRONG_KEY)
    assert AuthSettings.from_env().mode == "single_user"
