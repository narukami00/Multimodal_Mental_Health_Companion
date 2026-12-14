"""Model-free route integration tests; FastAPI/httpx required, no Firebase or ML models."""
import time
import unittest
from auth_service import AuthError, Identity

try:
    from fastapi import FastAPI
    from fastapi.testclient import TestClient
    from starlette.websockets import WebSocketDisconnect
    from auth_http import ServerAuth, protect_api
    from session_api import build_router as sessions_router
    AVAILABLE = True
except ImportError:
    AVAILABLE = False


@unittest.skipUnless(AVAILABLE, "Install FastAPI and httpx to run HTTP/WebSocket integration tests")
class AuthHttpTests(unittest.TestCase):
    def setUp(self):
        def verifier(token):
            if token not in {"alice", "bob"}:
                raise AuthError(401, "invalid")
            return Identity(token, int(time.time()) + 3600)
        self.auth = ServerAuth(verifier=verifier)
        self.live, self.model_calls = {}, []
        outer = self

        class FakeSession:
            def __init__(self, ws, sid):
                self.ws, self.sid = ws, sid
            async def run(self):
                await self.ws.accept()
                outer.live[self.sid] = self
                try:
                    await self.ws.send_json({"type": "ready"})
                    await self.ws.receive_text()
                finally:
                    if outer.live.get(self.sid) is self:
                        del outer.live[self.sid]

        self.app = FastAPI()
        protect_api(self.app, self.auth)
        self.app.include_router(sessions_router(self.auth, FakeSession, self.live))
        @self.app.get("/v1/model-probe")
        async def probe():
            self.model_calls.append("probe")
            return {"ok": True}
        self.client = TestClient(self.app)

    def headers(self, uid="alice"):
        return {"Authorization": "Bearer " + uid}

    def issue(self, purpose="chat", uid="alice"):
        response = self.client.post("/v1/sessions", headers=self.headers(uid), json={"purpose": purpose})
        self.assertEqual(response.status_code, 200)
        result = response.json()
        self.assertNotIn("token", result)
        self.assertIsInstance(result["expires_at"], int)
        return result["session_id"]

    def test_http_calls_require_identity_before_models(self):
        self.assertEqual(self.client.get("/v1/model-probe").status_code, 401)
        self.assertEqual(self.client.post("/v1/sessions", json={}).status_code, 401)
        self.assertEqual(self.model_calls, [])
        self.assertEqual(self.client.get("/v1/model-probe", headers=self.headers()).status_code, 200)

    def test_no_media_or_journal_inference_routes(self):
        response = self.client.post("/v1/sessions", headers=self.headers(), json={"purpose": "journal"})
        self.assertEqual(response.status_code, 422)
        def paths(routes):
            for route in routes:
                if hasattr(route, "path"):
                    yield route.path
                included = getattr(route, "original_router", None)
                if included is not None:
                    yield from paths(included.routes)

        for path in paths(self.app.routes):
            self.assertFalse(path.startswith(("/v1/journal", "/v1/playground", "/ws/v1/video")))

    def assertSocketDenied(self, url, headers, code):
        with self.assertRaises(WebSocketDisconnect) as caught:
            with self.client.websocket_connect(url, headers=headers):
                pass
        self.assertEqual(caught.exception.code, code)

    def test_websocket_requires_header_and_ownership(self):
        sid = self.issue()
        url = "/ws/v1/session?session_id=" + sid
        self.assertSocketDenied(url, {}, 4401)
        self.assertSocketDenied(url, self.headers("bob"), 4403)
        self.assertSocketDenied(url + "&token=alice", self.headers(), 4401)
        with self.client.websocket_connect(url, headers=self.headers()) as ws:
            self.assertEqual(ws.receive_json(), {"type": "ready"})
            self.assertSocketDenied(url, self.headers(), 4409)
            ws.send_text("end")

if __name__ == "__main__":
    unittest.main()
