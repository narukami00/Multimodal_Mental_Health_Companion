# Solace companion server

The Android journal works independently. This service adds chat, live calls and background language tasks. It does not host emotion models, receive camera frames or process journal recordings. There is no third-party LLM API key to enter.

## Personal setup

Use Python 3.11, an Android phone and a computer you control. Run one of these commands from the repository root. On Windows you can also double-click `start_solace.bat` for the standard installation.

| Command | Use it for |
|---|---|
| `python scripts/start_personal.py --demo` | Test pairing and messaging with simulated replies and speech. Use fictional data. |
| `python scripts/start_personal.py` | Real chat and call transcription. A local voice must already be installed for spoken replies. |
| `python scripts/start_personal.py --voice` | Real chat and transcription plus the [Kokoro v1.0 local voice](https://k2-fsa.github.io/sherpa/onnx/tts/pretrained_models/kokoro.html). |

The launcher installs Python packages in a project-local virtual environment. The demo has its own environment. Use `--no-browser` for a terminal-only launch, then visit http://127.0.0.1:8787 on the host. Keep the terminal open. Stop services before switching modes. Real setup may download several GB of packages and weights. The default fallback LLM is Qwen2.5-0.5B-Instruct and the default recognizer is Whisper base.en. For a local GGUF, select a llama-server executable and compatible model in Configure. Model downloads contact the upstream hosts and are subject to their terms.

1. Select **Configure**. A fresh install uses Single-User Personal and creates a random key. Existing configurations are preserved. Check the mode before pairing. Default companion binding is 127.0.0.1:8000. Leave local-only speech enabled.
2. Select **Wake Solace**. Check the gateway and model status. A mock speech engine cannot provide natural speech. Use `--voice` or configure local Kokoro or Piper files if needed.
3. Install Tailscale on the computer and phone, connect both to your private tailnet and enable MagicDNS and HTTPS certificates. Open **Pairing → Finish HTTPS Setup**. The panel expects the root HTTPS route on port 443 to proxy to the companion. Keep the control panel itself on loopback. Never expose port 8787 or use a public tunnel for it.
4. In the app, choose **Scan server QR** during onboarding, confirm the hostname, then open Chat. Alternatively, use **Chat → Connection → Scan QR**. Paste the private pairing link there if the camera is unavailable. No Solace account is needed. Tailscale has its own sign-in.
5. Send a fictional message. If pairing fails, check both devices are on the same tailnet, the server is running, the address matches and the key is current. After rotating a key, restart the companion and scan again. Stop the gateway to end access. Tailscale Serve can persist after shutdown.

**Treat the QR code and pairing link as passwords.** Anyone with the key and network access can use this personal server. The key is stored in the host's ignored `solace_control/config.json`. Restrict access to that file, keep it out of shared backups, and never include the QR or link in a paper, log or screenshot. Android stores paired keys encrypted and binds them to an origin. Use separate Firebase identities for shared installations.

## Reviewer checklist

| Scenario | Expected behavior |
|---|---|
| Fresh public build, no models, skip pairing | Text journaling and local history work. No login or invented emotion readings. |
| Install standalone Whisper only | English voice entries can be transcribed locally without research access. |
| Pair the demo and send fictional text | Chat marks simulated replies. This checks the protocol, not model quality. |
| Use the full server with local voice | Test real chat and a call. Verify the engines in `/healthz`. Readiness alone does not distinguish mock from real engines. |
| Disconnect the companion | Existing history remains readable. No server journal retry queue is created. |
| Authorized Edge 04 installation only | Grant local readings, disconnect the network and review a journal. Sharing a tone hint is a separate permission. |

Research weights are not bundled. [Pack access and installation](../mobile_application/tool/edge04/README.md) are independent of server pairing. The historical `emotion_server/` is a research reference only. Public reviewers cannot validate private model accuracy from this demo.

## Managed deployment

Select Firebase Auth in Configure, set your own project ID, provide server-side Application Default Credentials, enable revocation checks and restart. Build the [Android application](../mobile_application/README.md) with matching Firebase configuration and `--dart-define=SOLACE_MANAGED_SERVER=https://your-host.example`. Use a bare HTTPS origin, including the port if nonstandard. The managed app sends Firebase tokens only there. A personal key rejected by a server never triggers an automatic JWT retry. Forget the key before changing that address to managed mode. Each managed user signs in separately.

For direct service startup, export the settings described in [.env.example](.env.example). Direct startup defaults to single_user and fails without a strong secret. Existing Firebase operators must set `SOLACE_AUTH_MODE=firebase` explicitly. Run `python -m uvicorn main:app --host 127.0.0.1 --port 8000` from this directory. The root Compose file is an alternative loopback mock stack. Supply a unique `SOLACE_PAIRING_TOKEN` before `docker compose up --build`. Compose does not start the control panel or share its generated key.

## Data boundaries

The authenticated chat session accepts typed messages, voice message transcripts, streamed live call audio, voluntarily shared journal context and enabled background requests. A text message may include a single `tone_hint` label. Unknown values are ignored. Safety screening uses the words independently and suppresses hints during safety-sensitive replies. Neither emotion inference nor a face capture endpoint is available. Upgrade the phone and server together. Older apps relying on remote journal analysis cannot use those removed routes.

Keep `SOLACE_LOG_TEXT` and `SOLACE_DEBUG_RECORDINGS` off. The reference setup defaults to local-only synthesis. Enabling cloud synthesis can send reply text to a third party when the client permits it. A managed host controls its own access, logs, retention and network settings.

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

## Development checks

From the repository root, use the same Python environment as the deployment. Run `python -m pytest -q companion_server` and `python -m pytest -q solace_control` separately. Live-server and real-model tests are opt-in. Live checks target a loopback personal gateway and require the same SOLACE_PAIRING_TOKEN in the test environment. Never paste a key in an issue or test report. Run Flutter checks from the mobile directory. Manually verify QR pairing, key rotation, managed rejection and consent changes on hardware.
