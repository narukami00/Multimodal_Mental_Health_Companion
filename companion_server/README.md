# Solace companion server

## Authentication and owner-bound sessions

The companion now requires Firebase Authentication. The self-care app can continue storing journals and self-care activity locally without signing in; remote chat, calls, journal analysis and model downloads require an identity token. There is no anonymous or static `local-auth-token` fallback.

Production configuration (PowerShell):

```powershell
$env:SOLACE_AUTH_MODE = 'firebase' # default; never accepts emulator tokens
$env:SOLACE_FIREBASE_PROJECT_ID = 'your-project-id'
# Supply Application Default Credentials through the hosting identity, or an external
# GOOGLE_APPLICATION_CREDENTIALS file. Never commit credentials or put them in the app.
python -m uvicorn main:app --host 127.0.0.1 --port 8000
```

Install `firebase-admin` from requirements. Production identity checks use the Admin SDK with revocation/disabled-account checks enabled. Missing project configuration stops startup; missing credentials, unavailable verification or SDK dependencies fail closed. Never set `FIREBASE_AUTH_EMULATOR_HOST` in production: the server refuses that combination. Use HTTPS/WSS with a trusted certificate for network deployment, put this server behind a correctly configured TLS proxy, and keep inference service ports private. HTTP over an external network would expose bearer credentials; authentication does not encrypt transport.

Every `/v1/*` HTTP call must carry `Authorization: Bearer <Firebase ID token>` in its header. This includes model manifests/downloads, `/v1/models`, `/v1/voices`, session creation and every journal upload. `/healthz` is public for diagnostics and reports model availability; it no longer exposes the server recording-directory path. CORS is disabled for browser origins by default; set comma-separated exact `SOLACE_CORS_ORIGINS` if a browser client is intentionally supported. Wildcards are ignored.

1. `POST /v1/sessions` with `{ "purpose": "chat" }` or `{ "purpose": "journal" }` returns `{ "session_id": "...", "ws_url": "/ws/v1/session", "expires_at": 1234567890 }`. `expires_at` is UNIX epoch seconds. Legacy client/thread/capability metadata is accepted for compatibility but confers no authority. The response contains no reusable session token.
2. Native Flutter chat/call transport connects to `/ws/v1/session?session_id=...` with the Firebase bearer token in the **WebSocket handshake Authorization header**. Video uses `/ws/v1/video?session_id=...` with the same header and chat session ID. Query-string `token`, `access_token` and `id_token` fields are rejected. Browser WebSocket clients that cannot set headers are not supported by this authentication transport.
3. Journal text, audio, camera frames and face vectors all use a server-issued `purpose=journal` session ID and bearer headers. A client-generated local journal ID remains local; it is not an authorization credential. All uploads must use the same issued ID for that entry. Another account, an unknown ID, an expired lease or a chat-purpose ID is refused before inference. `/v1/journal/*` also enforces explicit `X-Solace-Consent-Emotion: 1` and `X-Solace-Consent-Face: 1` headers at processing time (failing closed when omitted or `0`).

Leases are bound to the verified Firebase UID and purpose and expire at the earlier of one hour or the issuing token's expiry. With `SOLACE_LEASE_SECRET` set they are stateless signed tokens (HMAC-SHA256 over the owner, purpose and expiry; nothing is stored on the server, so they survive a restart). Without it they are random IDs kept in memory, and one account may hold at most 20 live leases (its oldest is evicted). One chat transport is allowed per issued chat ID (duplicate connection: close 4409); reconnect after disconnect while the lease remains valid, or issue a fresh ID. WebSockets close at token/lease expiry (4401). Ownership/purpose denial closes 4403. Refresh the Firebase ID token before expiry and issue a new lease as needed. A token refresh does not extend an existing lease. Video also stops accepting frames once its parent live call ends, in addition to the existing per-frame camera-consent checks.

### Explicit offline development authentication

Use the Firebase Authentication Emulator rather than bypassing identity verification:

```powershell
$env:SOLACE_AUTH_MODE = 'emulator'
$env:SOLACE_FIREBASE_PROJECT_ID = 'demo-solace-local'
$env:FIREBASE_AUTH_EMULATOR_HOST = '127.0.0.1:9099' # host:port, no scheme
# Start the Auth emulator separately and configure the Flutter debug app to use it.
python -m uvicorn main:app --host 127.0.0.1 --port 8000
```

The project IDs in emulator client and server must match. Emulator mode is deliberately insecure for identity minting, requires a loopback emulator address, and must only run locally with test identities/data. It requires no production service credentials and never substitutes an unverified production token. There is no network-free static bearer mode; core auth logic can be tested without any SDK or network using injected fakes.

```powershell
python -m unittest discover -s . -p 'test_auth_*.py' -v
```

`test_auth_service.py` runs with the standard library. `test_auth_http.py` adds real FastAPI HTTP/WebSocket route tests using fake identity verification and fake models; it requires FastAPI/httpx and explicitly skips when they are unavailable. The existing journal inference tests inject an explicit test authorizer. No test mode is activated by production environment variables.

Current boundaries: without `SOLACE_LEASE_SECRET` leases are in memory and single-process (restart loses them; multiple workers need a shared session store or the shared secret). Revocation is checked when verifying each request/handshake; an already open socket is not continuously reverified and is bounded by its expiry. This is identity/ownership enforcement, not a complete public-service deployment: rate limits, deployment TLS, operational monitoring, Firebase account-deletion coordination and independent security review still require configuration. The companion's ephemeral inference state does not synchronize app journals to Firebase or change local storage ownership.

Local speech-to-text, language model and text-to-speech behind one WebSocket
(`/ws/v1/session`), serving the app's text chat, push-to-talk voice and live calls.

```
run_companion_server.bat          # or: python -m uvicorn main:app --host 0.0.0.0 --port 8000
curl http://127.0.0.1:8000/healthz
```

`/healthz` shows where each model actually runs. **Check it first when a call
feels slow**: `stt_device` and `llm_device` should say `cuda` on a machine with an
NVIDIA card.

## Setup

```
pip install -r requirements.txt
pip install nvidia-cublas-cu12 "nvidia-cudnn-cu12<10"     # GPU: Whisper ~10x, LLM first token ~10x
```

The cuBLAS / cuDNN libraries are found automatically (`cuda_libs.py`). If they were
installed elsewhere, point `SOLACE_CUDA_LIBS` at the folder that contains `nvidia/`.

The first start converts the language model to CTranslate2 int8 (about 30 s, once).
It is stored under `models/llm/`.

## Settings (environment variables)

| Variable | Default | Meaning |
|---|---|---|
| `SOLACE_TTS` | `auto` | `auto`, `piper`, `kokoro`, `edge`, `local`, `mock`. `auto` uses local Kokoro/Piper weights when present, otherwise the cloud Edge voice unless `SOLACE_TTS_LOCAL_ONLY=1`. |
| `SOLACE_TTS_LOCAL_ONLY` | `0` | `1` disables cloud Edge TTS fallback on the server (`EdgeTtsEngine`). Clients can also set `tts.local_only: true` in `session.configure`. |
| `SOLACE_ESPEAK_DATA` | `models/tts/espeak-ng-data` | The espeak-ng data folder local voices need. |
| `SOLACE_LLM_MODEL` | `Qwen/Qwen2.5-0.5B-Instruct` | Built-in fallback only. The deployed setup (`start_solace.bat`) serves **Qwen3.5-2B-Q4_K_M** (GGUF, 4-bit) through an external `llama-server` and points `SOLACE_LLAMACPP_URL` at it; the fallback is used only when that server is missing. |
| `SOLACE_LLM_BACKEND` | `auto` | `hf` forces the slower Transformers path. |
| `SOLACE_WHISPER_MODEL` | `base.en` | Any faster-whisper model name. |
| `SOLACE_DEBUG_RECORDINGS` | `0` | `1` writes each turn's audio to `debug_recordings/`. |
| `SOLACE_AUTH_MODE` | `firebase` | `firebase` (production, Admin SDK with revocation checks) or `emulator` (local Firebase Auth emulator only, requires `FIREBASE_AUTH_EMULATOR_HOST` on loopback). Any other value stops startup. |
| `SOLACE_FIREBASE_PROJECT_ID` | (none) | Required. Must match the app's Firebase project. |
| `SOLACE_LEASE_SECRET` | (none) | When set, session leases are stateless HMAC-signed tokens instead of in-memory IDs. Keep it private; changing it invalidates every lease. |
| `SOLACE_CORS_ORIGINS` | (none) | Comma-separated exact browser origins allowed by CORS. Empty means no browser origin; `*` is ignored. |
| `SOLACE_SAFETY_GATE` | `on` | Set to `off` only for tests. The deterministic crisis-language gate runs on every final user text, independently of the emotion service. |
| `SOLACE_EMOTION` | `0` | `1` enables the optional emotion service. It is still used only for sessions whose app opts in with `session.configure` `emotion.enabled`. |
| `SOLACE_EMOTION_URL` | `http://127.0.0.1:8766` | Where the emotion service listens. |
| `SOLACE_EMOTION_FACE` | `0` | `1` is the server-side switch for camera and face-vector use. The app must also give its separate face consent per session. |
| `SOLACE_LOG_TEXT` | `0` | `1` writes the user's words to the log (development only). Otherwise only word counts are logged. |

### Running directly

`python main.py` (and the batch launcher) binds `0.0.0.0:8000` by design, so other devices on the LAN can reach it. Beyond a trusted LAN, put the server behind a TLS proxy (HTTPS/WSS) as described above; bearer tokens must not travel in clear text.

## How a live call works

```
phone                                   server
  call.listen ───────────────────────►  Silero VAD (own model instance per call)
  20 ms mic frames, always, ─────────►  TurnDetector: speech onset / end of turn
                                         │  turn.started, turn.speech_detected
                                         │  turn.endpointed        (650 ms of silence)
                                         ▼
                                        Whisper ──► transcript_final
                                         │          (an unfinished sentence waits 0.7 s
                                         ▼           for its continuation)
                                        LLM tokens ─► llm_chunk ... llm_done
                                         │
                                         ▼  clause by clause, next one synthesised
                                        TTS ───────► tts.start / segment / PCM / end
  ◄───────────────────────────────────  turn.latency  (where the time went)
```

* The **phone never decides** where a turn starts or ends. It streams the
  microphone and plays what it is sent. On a loudspeaker it sends silence while
  Sol is audible (her own voice would come back in); on headphones the mic stays
  open and speaking over Sol interrupts her (`call.config`).
* `turn.latency` and the `LATENCY ...` log line break each turn into
  speech-to-text, first LLM token and text-to-speech time.
* History records what the person *heard*: an interrupted reply is truncated to
  the clauses that were played, and a reply they never heard leaves only their own
  words, which merge into what they say next.

Messages the app sends for a call: `session.configure`, `call.listen`, `call.mute`,
`call.config`, `call.barge_in`, `turn.interrupted`, `call.end`. Explicit
`input.start` / `input.end` and `audio_start` / `audio_end` turns remain for
push-to-talk voice messages in chat.

## Tests

```
python -m pytest                     # the whole model-free suite (run from companion_server/)
```

`conftest.py` decides what `python -m pytest` collects. The live-server scripts (`test_call_stream.py`, `test_duplex_turn.py`,
`test_phase3_vad_stt.py`, `test_audio_stream.py`, `test_phase4_llm_streaming.py`, `test_tts_stream.py`, `test_client.py`) are skipped
unless `SOLACE_LIVE_TESTS=1` and a server is running (set `SOLACE_SERVER=host:port` if it is not on 127.0.0.1:8000). Tests that load
real speech models (`test_stt_service.py`) need `SOLACE_MODEL_TESTS=1`. Tests that need the built-in model's dependencies (PyTorch,
Transformers, CTranslate2) skip themselves when those are not installed.

`test_call_stream.py` streams real recorded speech and room noise at real-time pace,
the way the phone does, and prints the measured latency.

## Choosing the voice

The cloud Edge voice sounds good but needs the internet and costs 1.3-2.9 s per
clause. Local Piper costs about 0.15-0.4 s. To use it, place the model files in
`models/tts/` (`en_US-amy-low.onnx`, `tokens.txt`) and the espeak-ng data folder
beside them, then start with `SOLACE_TTS=piper`.
