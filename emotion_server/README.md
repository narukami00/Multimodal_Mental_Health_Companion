# Solace reference emotion service

This is the inference service for Solace's emotion model, **emotion-v1** (December 2026): frozen pretrained encoders
for voice, words and face, and a small fusion network with calibrated heads. It runs on loopback next to the companion
server. It is not a diagnostic model or a crisis detector, and no clinical benefit has been shown.

## Contents

`emotion_api.py` (HTTP API and session state), `emotion_engine.py` (encoders, normalisation, heads), `cue.py` (the
abstaining, hedged cue for the companion), `heads.py` (the `NetVA` fusion network), `face_runtime.py` (face constants
and geometry), `pipeline_utils.py` (pooling and windowing), `runtime_config.py` (paths from the environment or
`local.env`) and `check_assets.py` (verifies files against `artifact_manifest.json` without loading them). The code that
trains the heads is in [`../emotion_training/`](../emotion_training).

No datasets, recordings, logs, pretrained backbones or trained weights are in git. Several training corpora are
research-only, so the trained heads are non-commercial research artefacts.

## Assets required

Set `SOLACE_EMOTION_MODELS_DIR` to a directory containing:

| Directory/file | Use |
| --- | --- |
| `wavlm-large/` | Local Transformers WavLM-large encoder with its feature extractor and weights; upstream revision/provenance must be pinned |
| `whisper-small/` | Local `openai/whisper-small` configuration, feature extractor and weights |
| `embeddinggemma-2/` | Local SentenceTransformer EmbeddingGemma-2 model including tokenizer and module metadata; source notes identify `google/embeddinggemma-2`, but upstream revision/license must be verified |
| `face/face_detection_yunet_2023mar.onnx` | Optional YuNet face detector |
| `face/face_landmarker.task` | Optional MediaPipe face landmarker |
| `face/enet_b0_8_best_afew_tf_statedict.pt` | Optional EfficientNet-B0 emotion weights loaded into timm `tf_efficientnet_b0` |

Set `SOLACE_EMOTION_ARTIFACTS_DIR` to the directory containing `heads_s0.pt` through `heads_s4.pt`, `temps.json`, and `ref_stats.npz`. Exact observed sizes and SHA256 values are in `artifact_manifest.json`. Only load trusted checkpoints. The five heads total approximately 82 MB. All seven artifacts were found in the source workstation; they are not included in this directory. No raw training data are needed for inference once these artifacts and backbones are supplied.

The checkpoints use audio vectors of 10,752 values, text vectors of 3,072 values and optional face vectors of 1,400 values. Five heads (seeds) are averaged and temperature-scaled for each available-modality pattern. Inputs are normalised with fixed training-reference statistics (`ref_stats.npz`); no per-user baseline is used by default.

## Quick start (an existing machine)

1. Copy `local.env.example` to `local.env` (gitignored) and fill in the Python that has the runtime packages and the
   models folder. The trained heads go in `artifacts\` (gitignored; the default `SOLACE_EMOTION_ARTIFACTS_DIR`).
2. `.\start_emotion_service.ps1 -CheckOnly` verifies the encoders and the heads against `artifact_manifest.json`.
3. `.\start_emotion_service.ps1` (add `-Face` for the server-side camera model), or start everything with the repo's
   `start_solace.bat`, which reads the same `local.env` and switches the companion's emotion cue on when the service answers.

`artifacts\model_card.json` (written by the export script) records which recipe and data produced the heads, with their
validation and test scores. If the heads are missing, the service cannot start: retrain them (below) rather than
looking for the old ones. Keep a copy of `artifacts\` outside this machine; it is small (about 85 MB).

## Retraining

The training code is in [`../emotion_training/`](../emotion_training) (its README has the full rebuild recipe); its
machine paths come from the same `local.env`. The order is: feature extraction (`embed_audio_fast.py` for WavLM + Whisper, `embed_full.py --model
egemma-text`, `cache_faces_v2.py`), then `train_v1.py` (ablations on the val splits, then `--final`), then
`export_v1.py`, which writes `artifacts\` and updates `artifact_manifest.json`.

## Setup and run

Use an isolated Python environment. `environment-observed.txt` records versions inspected from source environment metadata; it is **not** a complete tested lock. That environment used Python 3.13.4 with dependencies spread across two environments. `requirements.txt` supplies runtime dependency bounds; a clean installation and exact lock still need validation. CUDA wheel installation depends on the target machine.

From this directory in PowerShell:

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
$env:SOLACE_EMOTION_MODELS_DIR = 'C:\path\to\models'
$env:SOLACE_EMOTION_ARTIFACTS_DIR = 'C:\path\to\service-artifacts'
python check_assets.py --verify-hashes
$env:EMOTION_FACE = '0'
python -m uvicorn emotion_api:app --host 127.0.0.1 --port 8766
```

For server-side camera processing, set `EMOTION_FACE=1` and run `python check_assets.py --verify-hashes --face` before startup. Keep this unauthenticated reference service on localhost. On-phone derived face vectors can be ingested without the server's face-processing models; consent must be enforced by the calling app/companion.

Configure the companion server with `SOLACE_EMOTION=1` and `SOLACE_EMOTION_URL=http://127.0.0.1:8766`; the app must separately opt in. The API exposes `/healthz` and, under `/v1/emotion`, `/audio`, `/finalize`, `/text`, `/frame`, `/face_now`, `/face_vector`, `/face_read` and `/reset`. See the module docstring for payloads. Inputs are bounded: audio up to five minutes at 48 kHz (even byte count), frames up to 2 MB and 4096x4096 pixels, text cut at 20,000 characters, a phone face vector used for 10 minutes, and at most 500 sessions in memory (least recently used dropped first). It returns estimates and optional hedged tone cues; uncertainty suppresses cues and face-only estimates never drive companion tone. The separate companion safety gate remains necessary.

## Verification and limits

```powershell
$env:EMOTION_MOCK = '1'; python -m unittest discover -s . -p 'test_*.py'
python check_assets.py --verify-hashes
```

The tests (cue rules, pooling, face read, API bounds) run on a mock engine: no models, GPU or network. The asset checker imports no ML libraries and never deserializes weights. A successful presence check is not a successful model load: pretrained backbone identities/revisions, tokenizer completeness, live inference, capture-path parity, memory usage and latency still require integration validation. There is no bundled synthetic inference substitute.

### Training data and recipe

The heads were trained on the frozen emotion v2.0.0 release (55,485 clips, SHA-256 checksummed): the train/validation
clips of CMU-MOSEI, IEMOCAP, CREMA-D and RAVDESS (33,066) plus MELD's train and dev splits (11,082) at loss weight 0.5,
44,148 in all. MOSEI uses soft emotion labels from its intensities. Normalisation is trained half with and half without
each speaker's mean, so the heads are served with the per-conversation user baseline OFF (`model_card.json`
`user_baseline: off`, honoured by `emotion_api.py`; `EMOTION_USER_BASELINE=on|off` overrides): a running mean would
also absorb a lasting mood. 5 seeds, 18 epochs. Every test split, MELD test included, is held out from training,
early stopping and temperature fitting. IEMOCAP needs a USC research agreement; MOSEI, CREMA-D, RAVDESS and MELD carry
non-commercial or share-alike terms.

### Results

Test splits, scored as served (7-class macro-F1): RAVDESS AV 0.905, CREMA-D AV 0.838, IEMOCAP ATV 0.549, MOSEI ATV
0.303, MELD ATV 0.419 (accuracy 0.605 against a 0.475 majority baseline). Valence (3 classes): MOSEI 0.679, MELD 0.665.
Person-grouped out-of-fold scores with face: 0.885 RAVDESS, 0.843 CREMA-D, 0.607 IEMOCAP, 0.320 MOSEI. The full MELD
breakdown is in [`evaluation/`](evaluation). `artifacts\model_card.json` also stores the training script's own
validation and test tables; those are scored with the training loop's batching, so they differ slightly from the
served numbers above. Research benchmarks are not evidence of clinical effectiveness.
