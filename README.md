# Solace

**A local-first self-care journal for Android, with an optional voice companion and consent-gated emotion estimation.**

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
  <img src=".github/readme/on_welcome.jpg" width="16%" alt="Onboarding">
  <img src=".github/readme/text_checkin.jpg" width="16%" alt="Text check-in">
  <img src=".github/readme/reading.jpg" width="16%" alt="Mood reading with user review">
  <img src=".github/readme/breakdown.jpg" width="16%" alt="Conversation breakdown">
  <img src=".github/readme/insights_weeks.jpg" width="16%" alt="Weekly recaps">
  <img src=".github/readme/forest.jpg" width="16%" alt="The forest">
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

- Mood check-ins and a text, voice or video journal. Voice can be transcribed on the device (Whisper-base via
  sherpa-onnx).
- A small forest that grows with each check-in. There are no streaks; a missed day costs nothing.
- Insights: a 30-day mood calendar, weekly recaps, and, with usage-access permission, phone rhythm with a personal
  baseline that notices sustained changes (robust median/MAD baseline and CUSUM, confirmed across feature families).
- 154 short activities, offered according to the person's current capacity and adjusted by whether they helped.
- Export, restore and erase everything; a one-page summary that can be shared with a therapist.
- A home-screen widget and a daily reminder that can be answered from the notification.

**With the optional companion server**

- Text chat and full-duplex voice calls with Sol: Silero VAD, faster-whisper, a 4-bit Qwen3.5-2B served by llama.cpp,
  and local Kokoro or Piper speech synthesis. About 1.2 s from the end of speech to the first audio on an 8 GB GPU.
- Memory the person controls. Confirmed moments and a short profile snippet reach Sol only with consent, and the
  *What Sol remembers* page shows exactly what is sent.
- Selective fact retrieval (BM25 with semantic clusters) that keeps prompts small, and a priority scheduler that keeps
  live turns responsive while background jobs run on the same GPU.
- Mood readings for journal entries and conversations, with a *Does this fit?* review that is stored separately from
  the model's estimate.

## Architecture

<p align="center"><img src=".github/readme/architecture.png" width="760" alt="System architecture"></p>

| Component | Path | Role |
|---|---|---|
| Mobile app | [`mobile_application/`](mobile_application) | Flutter app with a Kotlin layer for audio, CameraX, Android Keystore, usage access and the widget. Local-first and encrypted at rest (AES-GCM, key in the Keystore). |
| Companion server | [`companion_server/`](companion_server) | FastAPI and WebSockets. Firebase ID-token verification with owner-bound session leases, the voice pipeline, memory, priority LLM gate, safety gate. |
| Emotion server | [`emotion_server/`](emotion_server) | Loopback-only FastAPI sidecar. Audio, text and face features, fusion heads, per-pattern calibration and cue builder. Model artefacts are verified by SHA-256 and described by a model card. |
| Emotion training | [`emotion_training/`](emotion_training) | Everything that produces the emotion model: dataset build, feature extraction, training, evaluation, export to the server. Data and weights stay outside git. |
| Release tooling | [`scripts/`](scripts) | One-command, model-free verification of all suites (`verify_release.py`) and data validation scripts. |

The app never depends on the servers. The companion talks to the emotion server only over loopback, with a 0.8 s
budget per turn and a circuit breaker, so any failure there simply means "no cue".

## The emotion engine

The deployed model is deliberately small: frozen pretrained encoders and a light fusion network trained on top.

- **Data.** A frozen, checksummed release of 55,485 clips from CMU-MOSEI, IEMOCAP, CREMA-D, RAVDESS and MELD, with media
  QC, a corrected MOSEI label alignment, a leakage audit (person- and video-disjoint splits, duplicate removal) and a
  datasheet. MELD is held out as a test set that no training step reads.
- **Features.** WavLM-Large and the Whisper-small encoder for audio (10,752-d), the EmbeddingGemma 2 text tower
  (3,072-d), and YuNet + EfficientNet-B0 + MediaPipe for the face (1,400-d).
- **Model.** Modality-masked projections and a fusion layer with three heads: 7 emotion classes, valence and arousal.
  Trained with modality dropout, 5 seeds averaged.
- **Calibration.** One temperature per available-modality pattern. The engine abstains on neutral, uncertain and
  face-only turns, and the companion only ever receives a valence-based mood word.

The deployed model is **emotion-v1** (December 2026), retrained after the first heads (v0) were lost. Same encoders and
network; MELD's training split added at half weight, MOSEI's soft emotion labels used, and normalisation trained with and
without each speaker's average so that it is served without a running per-conversation baseline (which also absorbed a
lasting mood). Test splits, scored exactly as served (7-class macro-F1; v0 recipe served the same way in brackets):

| Test set | v1 | (v0) |
|---|---|---|
| MELD, audio + text + face | 0.42 | (0.32) |
| MELD valence (3 classes) | 0.67 | (0.50) |
| CMU-MOSEI valence (3 classes) | 0.68 | (0.66) |
| IEMOCAP session 5, audio + text + face | 0.55 | (0.54) |
| RAVDESS, audio + face | 0.91 | (0.77) |

The report's v0 results were reproduced from the rebuilt features with the original scripts (person-grouped out-of-fold
0.85 RAVDESS, 0.73 CREMA-D, 0.59 IEMOCAP, 0.31 MOSEI; MELD test 0.27 with the default normalisation). The model works
well on clean, single-speaker speech and much less well on sitcom dialogue (MELD) and in-the-wild monologues (MOSEI).
The training code is in [`emotion_training/`](emotion_training); MELD notes are in
[`emotion_server/evaluation/`](emotion_server/evaluation). Trained weights and datasets are not distributed: several
corpora are research-only, so the heads are research artefacts. See [`emotion_server/README.md`](emotion_server/README.md)
for the asset list, checksums and model card.

## Repository layout

```
.
├── mobile_application/     Flutter app (lib/features, lib/domain, lib/core) and Android/Kotlin layer
├── companion_server/       FastAPI companion: auth, sessions, VAD, STT, LLM gate, memory, safety, TTS
├── emotion_server/         Emotion API, engine, fusion heads, cue builder, asset checker, MELD results
├── emotion_training/       dataset_build/ (frozen release) and pipeline/ (features, training, evaluation, export)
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
| Flutter unit and widget tests | 1,657 passed, 2 skipped |
| Companion server (auth, sessions, memory, safety, turn detection, journal API, LLM streaming) | 151 passed |
| Emotion server cue rules | 23 passed |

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

Solace has been developed over the 2026 autumn semester as a system development project. It currently stands at more
than 350 commits, with a working app, both servers, a frozen dataset release and a full test and CI setup.

Next steps:

- An ethics-approved study with real users, using the built-in ablation switches and research export.
- Naturalistic and Bangla speech data, so the emotion model can be evaluated and adapted for local users.
- A Bangla interface.
- Smaller audio and text emotion models that can run on mid-range phones.
- An omni-model research track (code in progress) that could replace the current engine behind the same API.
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
