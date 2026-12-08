# Solace

**A privacy-aware self-care companion for Android, with multimodal emotion estimation.**

[![Solace CI](https://github.com/narukami00/Multimodal_Mental_Health_Companion/actions/workflows/ci.yml/badge.svg)](https://github.com/narukami00/Multimodal_Mental_Health_Companion/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Flutter](https://img.shields.io/badge/Flutter-Android-02569B?logo=flutter)
![Python](https://img.shields.io/badge/Python-3.11%2B-3776AB?logo=python&logoColor=white)

Solace lets a person check in with a mood word, keep a text, voice or video journal, look back at their own patterns
and try short self-care activities. Everything works offline, without an account, and stays encrypted on the phone.
If the person wants more, an optional companion called **Sol** can talk with them by text or live voice call, and,
with separate consent, a server can estimate how they sound or look. That estimate is treated as a rough, calibrated
guess: it can abstain, it is never shown to the language model as an emotion label, and the person can always correct
it.

> **Scope.** Solace is a reflection tool, not a medical device. It makes no diagnostic or clinical claims and does not
> replace professional care or emergency services. Crisis language opens local support resources (Bangladesh: 999 and
> Kaan Pete Roi) on the phone and on the server, independently of any model.

<p align="center">
  <img src=".github/readme/home_day.jpg" width="19%" alt="Daytime home and check-in">
  <img src=".github/readme/home_night.jpg" width="19%" alt="Moonlit night home and check-in">
  <img src=".github/readme/most_used_apps.jpg" width="19%" alt="Weekly screen time and most-used apps">
  <img src=".github/readme/therapist_pdf_p1.jpg" width="19%" alt="Therapist summary PDF page 1">
  <img src=".github/readme/therapist_pdf_p2.jpg" width="19%" alt="Therapist summary PDF page 2">
</p>

<p align="center">
  <img src=".github/readme/text_checkin.jpg" width="19%" alt="Text check-in">
  <img src=".github/readme/voice_call.jpg" width="19%" alt="Live voice call with Sol">
  <img src=".github/readme/reading.jpg" width="19%" alt="Mood reading with user review">
  <img src=".github/readme/breakdown.jpg" width="19%" alt="Conversation mood breakdown">
  <img src=".github/readme/forest.jpg" width="19%" alt="Daytime growing forest">
</p>

---

## Contents

- [What it does](#what-it-does)
- [Architecture](#architecture)
- [The emotion engine](#the-emotion-engine)
- [Repository layout](#repository-layout)
- [Getting started](#getting-started)
- [Testing and CI](#testing-and-ci)
- [Privacy and safety](#privacy-and-safety)
- [Status and roadmap](#status-and-roadmap)
- [Team](#team)
- [Citing and license](#citing-and-license)

## What it does

**On the phone, with no server and no account**

- Mood check-ins and a text, voice or video journal. Voice can be transcribed on the device (Whisper `base.en` via
  sherpa-onnx, downloaded directly from Hugging Face with live MB transfer progress; on-device YuNet and MediaPipe face
  files likewise download directly from Hugging Face / MediaPipe).
- Time-of-day home experience (warm sun by day, moonlit dusk/night card after dark) and unified **Warm Cream** and
  **Soft Twilight** themes across the app.
- A small forest that grows with each check-in. There are no streaks; a missed day costs nothing.
- Insights: a 30-day mood calendar, weekly recaps, and, with usage-access permission, phone rhythm with a personal
  baseline (robust median/MAD baseline and CUSUM, confirmed across feature families), personal goals, and an offline
  **Most-used apps** breakdown (7d/14d, native Android icons, launchers excluded).
- 154 short activities with bespoke animated scenes, offered according to the person's current capacity and adjusted by
  whether they helped.
- Export, restore and erase everything; a **2-page visual A4 PDF summary** for a therapist (mood trajectory spline,
  recurring themes, helpful ideas, 30-day screen time, sleep window estimates, categories, personal goals, and optional
  journal quotes / top app names).
- A home-screen widget and a daily reminder that can be answered from the notification.

**With the optional companion server (requires Firebase sign-in)**

- Text chat and full-duplex voice calls with Sol (plus starting a chat directly from any journal entry): Silero VAD,
  faster-whisper, a 4-bit Qwen3.5-2B served by llama.cpp, and local Kokoro or Piper speech synthesis (~1.2 s from end of
  speech to first audio on an 8 GB GPU).
- Memory the person controls: confirmed moments, a short profile snippet, and a separate opt-in toggle for occasional
  phone-usage hints reach Sol only with consent; *What Sol remembers* shows exactly what is sent.
- Selective fact retrieval (BM25 with semantic clusters) keeps prompt size constant as stored facts grow, and a priority
  scheduler keeps live turns responsive while background jobs run on the same GPU.
- Mood readings for journal entries, conversations, and a live **Face Playground** (with per-device session isolation),
  with a *Does this fit?* review stored separately from the model's estimate.
- Local **Solace Control Panel** (`solace_control/`) to manage the LLM, companion, and emotion engines, inspect GPU
  telemetry, and pair phones via QR code.

## Architecture

<p align="center"><img src=".github/readme/architecture.png" width="880" alt="Solace system architecture"></p>

| Component | Path | Role |
|---|---|---|
| Mobile app | [`mobile_application/`](mobile_application) | Flutter app with a Kotlin layer for audio, CameraX, Android Keystore, usage access and the widget. Works offline and is encrypted at rest (AES-GCM, key in the Keystore). |
| Companion server | [`companion_server/`](companion_server) | FastAPI and WebSockets. Firebase ID-token verification with owner-bound session leases, the voice pipeline, memory, priority LLM gate, safety gate. |
| Emotion server | [`emotion_server/`](emotion_server) | Loopback-only FastAPI sidecar. Audio, text and face features, fusion heads, per-pattern calibration and cue builder. Model artefacts are verified by SHA-256 and described by a model card. |
| Emotion training | [`emotion_training/`](emotion_training) | Everything that produces the emotion model: dataset build, feature extraction, training, evaluation, export to the server. Data and weights stay outside git. |
| Control panel | [`solace_control/`](solace_control) | Local browser dashboard for launching and monitoring llama.cpp, the companion gateway, the emotion engine, and QR phone pairing. |
| Release tooling | [`scripts/`](scripts) | One-command, model-free verification of all suites (`verify_release.py`) and data validation scripts. |

The app never depends on the servers. The companion talks to the emotion server only over loopback, with a 0.8 s
budget per turn and a circuit breaker, so any failure there simply means "no cue".

<details>
<summary><strong>Voice &amp; companion turn pipeline (sequence diagram &amp; runtime benchmarks)</strong></summary>

<p align="center">
  <img src=".github/readme/voice_turn_sequence.png" width="780" alt="Voice turn sequence diagram">
</p>

<p align="center">
  <img src=".github/readme/memory_tokens.png" width="48%" alt="Selective BM25 fact retrieval prompt token budget">
  <img src=".github/readme/priority_gate.png" width="48%" alt="Priority gate foreground turn latency">
</p>

<p align="center">
  <em>Left: selective top-4 retrieval (BM25 + semantic clusters) keeps fact prompt tokens flat up to 100 stored facts. Right: priority-0 gating cuts median foreground wait from 233 ms to 65 ms under background load.</em>
</p>

</details>

## The emotion engine

The deployed model, **emotion-v1**, is deliberately small: frozen pretrained encoders and a light fusion network
trained on top.

<p align="center"><img src=".github/readme/emotion_model.png" width="880" alt="Multimodal emotion model architecture (NetVA)"></p>

- **Data.** A frozen, checksummed release of 55,485 clips from CMU-MOSEI, IEMOCAP, CREMA-D, RAVDESS and MELD, with media
  QC, a corrected MOSEI label alignment, a leakage audit (person- and video-disjoint splits, duplicate removal) and a
  datasheet. Training uses 44,148 clips: the train/validation rows of all five corpora, with MELD at half loss weight
  and MOSEI's soft emotion labels. The test splits (including MELD test) are never trained or tuned on.
- **Features.** WavLM-Large and the Whisper-small encoder for audio (10,752-d), the EmbeddingGemma 2 text tower
  (3,072-d), and YuNet + EfficientNet-B0 + MediaPipe for the face (1,400-d).
- **Model.** Modality-masked projections and a fusion layer with three heads: 7 emotion classes, valence and arousal.
  Trained with modality dropout, 5 seeds averaged. Normalisation is learned both with and without each speaker's
  average, so the model is served without a per-user baseline (which, in testing, also absorbed lasting moods).
- **Calibration.** One temperature per available-modality pattern. The engine abstains on neutral, uncertain and
  face-only turns, and the companion only ever receives a valence-based mood word.

Test splits, scored exactly as served (7-class macro-F1 unless noted):

| Test set | Macro-F1 |
|---|---|
| RAVDESS, audio + face | 0.91 |
| CREMA-D, audio + face | 0.84 |
| IEMOCAP session 5, audio + text + face | 0.55 |
| CMU-MOSEI, audio + text + face | 0.30 |
| MELD, audio + text + face | 0.42 |
| CMU-MOSEI valence (3 classes) | 0.68 |
| MELD valence (3 classes) | 0.67 |

Person-grouped out-of-fold scores agree (0.89 RAVDESS, 0.84 CREMA-D, 0.61 IEMOCAP, 0.32 MOSEI, with face). The model
works well on clean, single-speaker speech and much less well on sitcom dialogue (MELD) and in-the-wild monologues
(MOSEI), so the app treats its output as a hedged hint the person can correct. The training code is in
[`emotion_training/`](emotion_training); MELD details are in [`emotion_server/evaluation/`](emotion_server/evaluation).
Trained weights and datasets are not in git: several corpora are research-only, so the heads are non-commercial
research artefacts. See [`emotion_server/README.md`](emotion_server/README.md) for the asset list, checksums and model
card.

<p align="center">
  <img src=".github/readme/grouped_oof_face_gain.png" width="49%" alt="Person-grouped out-of-fold macro-F1 with and without face features">
  <img src=".github/readme/calibration_ece.png" width="49%" alt="Expected calibration error before and after per-pattern temperature scaling">
</p>

<p align="center">
  <em>Left: person-grouped out-of-fold 7-class macro-F1 with and without face features. Right: expected calibration error (ECE) before and after per-pattern temperature scaling.</em>
</p>

<details>
<summary><strong>Turn-level inference, EMA smoothing &amp; abstention pipeline</strong></summary>

<p align="center">
  <img src=".github/readme/emotion_pipeline.png" width="880" alt="Turn-level emotion inference, EMA smoothing, safety override, and abstention pipeline">
</p>

</details>

## Repository layout

```
.
├── mobile_application/     Flutter app (lib/features, lib/domain, lib/core) and Android/Kotlin layer
├── companion_server/       FastAPI companion: auth, sessions, VAD, STT, LLM gate, memory, safety, TTS
├── emotion_server/         Emotion API, engine, fusion heads, cue builder, asset checker, MELD results
├── emotion_training/       dataset_build/ (frozen release) and pipeline/ (features, training, evaluation, export)
├── solace_control/         Local web control panel for managing the three engines, GPU telemetry and QR pairing
├── scripts/                verify_release.py and data validation tools
├── publication/            Release notes and evaluation planning
├── docker-compose.yml      Hardened two-service stack (mock models by default)
└── .github/workflows/      CI: companion, emotion, Flutter and Docker Compose jobs
```

## Getting started

### Mobile app

Requires Flutter (Dart SDK 3.8+) and an Android device or emulator (minimum Android 6).

```bash
cd mobile_application
flutter pub get
flutter run
```

The app is fully usable at this point. Sign-in is only needed for the companion. To enable it, register
`com.sysmentalhealth.solace_mobile` in a Firebase project (Email/Password and Google providers, plus your signing SHA
fingerprints) and place the downloaded `google-services.json` in `mobile_application/android/app/`. Do not commit it.

### Servers with Docker (mock models)

```bash
docker compose up --build
curl http://127.0.0.1:8000/healthz
```

The default Compose stack runs both services with mock speech, language and emotion models, so it starts anywhere
without a GPU. To use real models, copy `docker-compose.override.example.yml` to `docker-compose.override.yml`, mount
your model and artefact folders, and point `SOLACE_LLAMACPP_URL` at a llama.cpp server.

### Servers on the host (real models)

```bash
pip install -r companion_server/requirements.txt
cd companion_server
python -m uvicorn main:app --host 127.0.0.1 --port 8000
```

The companion verifies Firebase ID tokens (`SOLACE_AUTH_MODE=firebase` with `SOLACE_FIREBASE_PROJECT_ID`), or uses the
local Firebase Auth emulator for development (`SOLACE_AUTH_MODE=emulator`). For the emotion server, set
`SOLACE_EMOTION_MODELS_DIR` and `SOLACE_EMOTION_ARTIFACTS_DIR`, verify the files, and keep it on loopback:

```bash
cd emotion_server
python check_assets.py --verify-hashes
python -m uvicorn emotion_api:app --host 127.0.0.1 --port 8766
```

Then start the companion with `SOLACE_EMOTION=1` and `SOLACE_EMOTION_URL=http://127.0.0.1:8766`. Put a TLS proxy in
front of port 8000 for anything beyond a local network. Details are in
[`companion_server/README.md`](companion_server/README.md) and [`emotion_server/README.md`](emotion_server/README.md).

## Testing and CI

All suites run without GPUs, models or network; external services are replaced by fakes.

```bash
python scripts/verify_release.py
```

| Suite | Result |
|---|---|
| `flutter analyze` | 0 issues |
| Flutter unit and widget tests | 1,797 passed, 2 skipped |
| Companion server, every model-free suite (auth, sessions, memory, safety, turn detection, journal API, LLM, TTS text, video socket, playground) | 383 passed |
| Emotion server (cue rules, pooling, face read, API bounds; mock engine) | 56 passed |

GitHub Actions runs four jobs on every push to `main`: the companion tests and memory benchmark, the emotion tests with
a mock API boot, Flutter analysis and tests, and a Docker Compose smoke test that waits for both health checks.

## Privacy and safety

- Journals, chats, moments, the profile and the consent ledger are encrypted on the device and excluded from cloud
  backup. Nothing is synced to a server.
- Each kind of data that could leave the phone has its own versioned consent, and the server re-checks it on every
  request. Anything other than "granted" counts as no.
- Camera frames never leave the phone when the on-device face models are used; only a numeric face vector is sent.
- Server sessions are bound to the verified user and purpose and expire within an hour. Tokens never appear in URLs,
  and user text is not written to logs.
- The safety gate runs before the language model on every turn. An urgent match returns a fixed supportive reply and
  shows local support resources; it does not depend on the emotion model, which is not a crisis detector.

## Status and roadmap

Solace has been developed over the 2026 autumn semester as a system development project. It currently stands at 570
commits, with a working **v0.1.1** Android app, both servers, a local web control panel, a frozen dataset release
and a full test and CI setup.

Next steps:

- An ethics-approved study with real users, using the built-in ablation switches and research export.
- Naturalistic and Bangla speech data, so the emotion model can be evaluated and adapted for local users.
- A Bangla interface.
- Smaller audio and text emotion models that can run on mid-range phones.
- An omni model (audio, video and text in one network) that could replace the current engine behind the same API.
- Shared session state and rate limiting for multi-replica deployment.

## Team

Developed at the Department of Computer Science and Engineering, Khulna University of Engineering & Technology (KUET),
for CSE 3200: System Development Project.

- **Rafsan Riasat**: mobile application, companion server, security, packaging and CI.
- **Dadhichi Sarker**: datasets, emotion pipeline, training, evaluation and integration.

Supervised by **Kazi Saeed Alam**, Assistant Professor, Department of CSE, KUET.

## Citing and license

The source code is released under the [MIT License](LICENSE). Pretrained models and datasets used by the emotion engine
remain under their own licences and are not included. If you use this work, please cite it using
[`CITATION.cff`](CITATION.cff).
