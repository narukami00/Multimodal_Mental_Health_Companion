"""Firebase identity verification and owner-bound ephemeral inference sessions.

No ML imports. The only development mode is the explicit Firebase Auth emulator;
there is no anonymous or static-token authentication fallback.
"""
from dataclasses import dataclass
import base64
import hashlib
import hmac
import ipaddress
import json
import os
import secrets
import threading
import time
from typing import Callable, Optional
from urllib.parse import urlsplit


class AuthError(Exception):
    def __init__(self, status: int, detail: str, code: str = ""):
        super().__init__(detail)
        self.status, self.detail, self.code = status, detail, code


@dataclass(frozen=True)
class Identity:
    uid: str
    expires_at: int


MIN_PAIRING_TOKEN_LEN = 32
_MIN_PAIRING_DISTINCT_CHARS = 12


def _looks_like_jwt(token: str) -> bool:
    parts = token.split(".")
    return len(parts) == 3 and all(parts) and parts[0].startswith("eyJ")


def _validate_pairing_token(token: str) -> None:
    if (
        not token
        or len(token) < MIN_PAIRING_TOKEN_LEN
        or any(ch.isspace() for ch in token)
        or len(set(token)) < _MIN_PAIRING_DISTINCT_CHARS
    ):
        raise AuthError(
            503,
            "Single-User mode requires a strong random pairing key (at least 32 characters).",
            code="weak_pairing_key",
        )


@dataclass(frozen=True)
class AuthSettings:
    project_id: str
    mode: str = "firebase"
    emulator_host: str = ""
    pairing_token: str = ""

    @classmethod
    def from_env(cls):
        settings = cls(
            os.environ.get("SOLACE_FIREBASE_PROJECT_ID", "").strip(),
            os.environ.get("SOLACE_AUTH_MODE", "firebase").strip() or "firebase",
            os.environ.get("FIREBASE_AUTH_EMULATOR_HOST", "").strip(),
            os.environ.get("SOLACE_PAIRING_TOKEN", "").strip(),
        )
        settings.validate()
        return settings

    def validate(self):
        if self.mode not in {"firebase", "emulator", "single_user"}:
            raise AuthError(503, "Configure a supported authentication mode", code="invalid_auth_mode")
        if self.mode == "single_user":
            if self.emulator_host:
                raise AuthError(503, "Emulator configuration is forbidden in Single-User mode", code="invalid_auth_mode")
            _validate_pairing_token(self.pairing_token)
            return
        if not self.project_id:
            raise AuthError(503, "Configure a Firebase project and a supported authentication mode", code="missing_firebase_project")
        if self.mode == "firebase" and self.emulator_host:
            raise AuthError(503, "Emulator configuration is forbidden in Firebase production mode", code="invalid_auth_mode")
        if self.mode == "emulator":
            parsed = urlsplit("//" + self.emulator_host)
            try:
                loopback = parsed.hostname == "localhost" or ipaddress.ip_address(parsed.hostname or "").is_loopback
                valid = loopback and parsed.port is not None and parsed.port > 0 and not parsed.path and not parsed.query and not parsed.fragment and not parsed.username and not parsed.password
            except ValueError:
                valid = False
            if not valid:
                raise AuthError(503, "Emulator mode requires a loopback FIREBASE_AUTH_EMULATOR_HOST host:port", code="invalid_emulator_host")


class SingleUserVerifier:
    """Constant-time 256-bit paired-device key verifier for personal self-hosting.

    Requires an explicit strong random SOLACE_PAIRING_TOKEN transferred via QR code.
    Never accepts anonymous requests, query tokens, or Firebase JWTs.
    """

    def __init__(self, settings: AuthSettings, *, clock=time.time, lease_horizon_s: int = 86400):
        settings.validate()
        if settings.mode != "single_user":
            raise AuthError(503, "Single-User verifier requires single_user auth mode", code="invalid_auth_mode")
        self.settings = settings
        self._clock = clock
        self._horizon = lease_horizon_s
        self._expected_bytes = settings.pairing_token.encode("utf-8")

    def __call__(self, token: str) -> Identity:
        env_mode = os.environ.get("SOLACE_AUTH_MODE", "").strip()
        if env_mode and env_mode != "single_user":
            raise AuthError(503, "Authentication mode changed; restart the server", code="auth_env_changed")
        env_tok = os.environ.get("SOLACE_PAIRING_TOKEN", "").strip()
        if env_tok and not hmac.compare_digest(env_tok.encode("utf-8"), self._expected_bytes):
            raise AuthError(503, "Pairing key changed; restart the server", code="auth_env_changed")

        candidate = token.encode("utf-8", "ignore")
        if not hmac.compare_digest(candidate, self._expected_bytes):
            if _looks_like_jwt(token):
                raise AuthError(
                    401,
                    "This server is in Single-User mode. Scan its QR code in Connection to pair.",
                    code="single_user_key_required",
                )
            raise AuthError(
                401,
                "Pairing key was rejected or rotated. Re-scan the server QR code in Connection.",
                code="pairing_key_invalid",
            )
        return Identity("local_owner", int(self._clock()) + self._horizon)


def build_verifier(settings: AuthSettings):
    settings.validate()
    if settings.mode == "single_user":
        return SingleUserVerifier(settings)
    return FirebaseVerifier(settings)


class FirebaseVerifier:
    def __init__(self, settings: AuthSettings):
        settings.validate()
        self.settings = settings
        self._app = None
        self._lock = threading.Lock()

    def __call__(self, token: str) -> Identity:
        try:
            if os.environ.get("FIREBASE_AUTH_EMULATOR_HOST", "").strip() != self.settings.emulator_host:
                raise AuthError(503, "Authentication environment changed; restart the server")
            import firebase_admin
            from firebase_admin import auth
            raw_revoked = os.environ.get("SOLACE_FIREBASE_CHECK_REVOKED", "").strip().lower()
            check_revoked = (
                self.settings.mode == "firebase"
                if raw_revoked == ""
                else raw_revoked in {"1", "true", "yes", "on"}
            )
            with self._lock:
                if self._app is None:
                    # ADC for production with revocation checks; emulator and local signature-only verification use AnonymousCredentials.
                    credential = None
                    if self.settings.mode == "emulator" or not check_revoked:
                        from firebase_admin import credentials
                        from google.auth.credentials import AnonymousCredentials

                        class _AnonymousFirebaseCredential(credentials.Base):
                            def get_credential(self):
                                return AnonymousCredentials()

                        credential = _AnonymousFirebaseCredential()
                    self._app = firebase_admin.initialize_app(credential, options={"projectId": self.settings.project_id},
                                                              name="solace-" + secrets.token_hex(8))
            claims = auth.verify_id_token(token, app=self._app, check_revoked=check_revoked)
            uid, expiry = claims.get("uid"), claims.get("exp")
            if not isinstance(uid, str) or not uid or not isinstance(expiry, (int, float)) or expiry <= time.time():
                raise AuthError(401, "Invalid or expired identity token")
            return Identity(uid, int(expiry))
        except AuthError:
            raise
        except ImportError:
            raise AuthError(503, "Firebase authentication dependencies are unavailable") from None
        except Exception as exc:
            # Never return SDK diagnostics containing token, account or credential details.
            if type(exc).__name__ in {"InvalidIdTokenError", "ExpiredIdTokenError", "RevokedIdTokenError", "UserDisabledError", "UserNotFoundError", "ValueError"}:
                if not _looks_like_jwt(token):
                    raise AuthError(
                        401,
                        "This server requires signing in with a Solace account.",
                        code="firebase_signin_required",
                    ) from None
                raise AuthError(401, "Invalid or expired identity token", code="invalid_token") from None
            raise AuthError(503, "Identity verification is temporarily unavailable", code="auth_unavailable") from None


def bearer_identity(authorization: Optional[str], verifier: Callable[[str], Identity]) -> Identity:
    if not authorization or len(authorization) > 16384:
        raise AuthError(401, "Sign in or pair this phone with the server QR code.", code="auth_required")
    parts = authorization.split()
    if len(parts) != 2 or parts[0].lower() != "bearer":
        raise AuthError(401, "A valid bearer token is required.", code="auth_required")
    return verifier(parts[1])


@dataclass(frozen=True)
class Lease:
    session_id: str
    owner_uid: str
    purpose: str
    expires_at: int


MAX_LEASES_PER_UID = 20  # live (in-memory) sessions one account may hold at a time


class SessionRegistry:
    def __init__(self, clock=time.time, ttl_s=3600, capacity=10000, secret: Optional[str] = None):
        self.clock, self.ttl_s, self.capacity = clock, ttl_s, capacity
        self._leases = {}
        self._secret = os.environ.get("SOLACE_LEASE_SECRET", "").strip() if secret is None else secret.strip()

    @property
    def is_stateless(self) -> bool:
        return bool(self._secret)

    def _sign_lease(self, lease: Lease) -> str:
        payload = json.dumps(
            {
                "u": lease.owner_uid,
                "p": lease.purpose,
                "e": lease.expires_at,
                "n": secrets.token_hex(8),
            },
            separators=(",", ":"),
        ).encode("utf-8")
        body = base64.urlsafe_b64encode(payload).decode("ascii").rstrip("=")
        sig = base64.urlsafe_b64encode(
            hmac.new(self._secret.encode("utf-8"), body.encode("ascii"), hashlib.sha256).digest()
        ).decode("ascii").rstrip("=")
        return f"sess_tok_{body}.{sig}"

    def _verify_signed_lease(self, session_id: str) -> Optional[Lease]:
        if not self._secret or not session_id.startswith("sess_tok_") or "." not in session_id:
            return None
        try:
            body, sig = session_id[len("sess_tok_"):].split(".", 1)
            expected = base64.urlsafe_b64encode(
                hmac.new(self._secret.encode("utf-8"), body.encode("ascii"), hashlib.sha256).digest()
            ).decode("ascii").rstrip("=")
            if not hmac.compare_digest(sig, expected):
                return None
            padded = body + "=" * (-len(body) % 4)
            data = json.loads(base64.urlsafe_b64decode(padded.encode("ascii")).decode("utf-8"))
            uid = data.get("u")
            purpose = data.get("p")
            expires_at = data.get("e")
            if (
                not isinstance(uid, str)
                or not isinstance(purpose, str)
                or not isinstance(expires_at, int)
                or expires_at <= self.clock()
            ):
                return None
            return Lease(session_id, uid, purpose, expires_at)
        except Exception:
            return None

    def _prune(self):
        for sid in [sid for sid, lease in self._leases.items() if lease.expires_at <= self.clock()]:
            del self._leases[sid]

    def create(self, identity: Identity, purpose="chat") -> Lease:
        self._prune()
        if purpose not in {"chat", "journal"}:
            raise AuthError(400, "Unknown session purpose")
        if identity.expires_at <= self.clock():
            raise AuthError(401, "Identity token has expired")
        expires_at = min(identity.expires_at, int(self.clock()) + self.ttl_s)
        if self._secret:
            tmp = Lease("", identity.uid, purpose, expires_at)
            return Lease(self._sign_lease(tmp), identity.uid, purpose, expires_at)
        # One account may hold only so many live leases: its oldest is evicted to make room (dict order = creation order).
        owned = [sid for sid, lease in self._leases.items() if lease.owner_uid == identity.uid]
        for sid in owned[: max(0, len(owned) - (MAX_LEASES_PER_UID - 1))]:
            del self._leases[sid]
        if len(self._leases) >= self.capacity:
            raise AuthError(503, "Session capacity reached; try again later")
        sid = "sess_" + secrets.token_urlsafe(24)
        lease = Lease(sid, identity.uid, purpose, expires_at)
        self._leases[sid] = lease
        return lease

    def require(self, identity: Identity, session_id: str, purpose: str) -> Lease:
        self._prune()
        if identity.expires_at <= self.clock():
            raise AuthError(401, "Identity token has expired")
        lease = self._verify_signed_lease(session_id) if self._secret else self._leases.get(session_id)
        if lease is None or lease.owner_uid != identity.uid or lease.purpose != purpose:
            # Do not disclose whether another person's session exists.
            raise AuthError(403, "Session is unavailable or does not belong to this account")
        return lease
