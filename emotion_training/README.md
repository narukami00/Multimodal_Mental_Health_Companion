# Emotion training

Everything that produced the emotion engine: building the frozen dataset release, extracting features with the frozen
encoders, training and evaluating the fusion heads, and exporting them to the service in `../emotion_server/`.
Datasets, feature caches and trained weights are **not** in git (size and licences); this folder is the code, and the
machine paths come from `../emotion_server/local.env` (keys below) or the environment.

| Key | What |
|---|---|
| `SOLACE_TRAIN_PYTHON` | Training Python (torch + CUDA, transformers, sentence-transformers, scikit-learn, pandas) |
| `SOLACE_EMOTION_PYTHON` | Runtime Python, also used for face extraction (adds mediapipe, timm, opencv-contrib) |
| `SOLACE_DATASET_DIR` | Corpora (`emotion/<corpus>/`), frozen releases (`release/emotion/v2.0.0/manifest.csv`), build outputs |
| `SOLACE_FEATURE_CACHE` | Extracted features (`full/`, `face_v2/full/`), runs and results (`v1/`), logs (`logs/`) |
| `SOLACE_EMOTION_MODELS_DIR` | Frozen encoders: `wavlm-large/`, `whisper-small/`, `embeddinggemma-2/`, `face/` |

## Layout

- `dataset_build/` turns the raw corpora (CMU-MOSEI, IEMOCAP, CREMA-D, RAVDESS, MELD) into the frozen, checksummed release:
  `prep_<corpus>.py` per corpus, `media_qc*.py` / `face_qc*.py`, `merge_emotion.py` (labels, person-grouped splits,
  leakage audit, datasheet). Run them only to rebuild the release; everything below reads the existing manifest.
- `pipeline/` is everything after the release, as flat scripts that import each other (run them from this folder):

| Stage | Scripts |
|---|---|
| Features | `embed_audio_fast.py` (WavLM-large + Whisper-small, one decode, batched), `embed_full.py` (text: `--model egemma-text`), `embed_text_batched.py`, `cache_faces_v2.py` (face, CPU workers) |
| v1 training | `train_v1.py` (recipe switches: `--norm`, `--meld`, `--soft`, `--balance`, `--domain`, `--goemo`, `--bands`; `--final` = train+val, test splits), `export_v1.py` (writes `../emotion_server/artifacts` + the manifest hashes) |
| v1 evaluation | `grouped_v1.py` (person-grouped OOF), `compare_grouped.py` (paired v1 vs v0 with cluster bootstrap), `cold_start_v1.py` (turn-by-turn calibration as served), `compare_v1.py` / `show_run.py` (tables) |
| Live service checks | `live_check_v1.py`, `probe_unsure.py` + `analyse_unsure.py` + `text_floor_check.py` ('Unsure' rate and thresholds), `probe_edges.py` (odd inputs, bad audio, crisis language) |
| v0 (the report's original model) | `fused_cache.py`, `eval_grouped.py` (+`_report`), `eval_grouped_va.py` (+`_report`), `ref_stats.py`, `train_prod.py`, `eval_meld.py`, `calibrate_abstain.py`, `fusion_train.py`, `fusion3.py`, `va_head.py` |
| Encoder benchmark | `embed_layers.py`, `embed_audio_models.py`, `cache_faces.py`, `embed_vision_text.py`, `bench_probe.py`, `probe_layers.py`, `face_probe.py` |
| Shared | `bench_common.py` (paths from `local.env`, audio loading), `fusion_data.py` (shard loader) |

## Rebuild from scratch

What was done on 2026-12-01/02 after the v0 heads and caches were lost (about 1.5 days on one 8 GB Quadro P4000, most
of it the CPU-bound face pass). From `pipeline/`, with `python` = `SOLACE_TRAIN_PYTHON` unless noted:

```powershell
python embed_audio_fast.py                                    # WavLM + Whisper, ~4 h
python embed_full.py --model egemma-text --only mosei,iemocap,meld
<SOLACE_EMOTION_PYTHON> cache_faces_v2.py --corpora mosei,cremad,ravdess,iemocap,meld --tag full --workers 6   # ~15 h, CPU
python train_v1.py --name full_v1m --norm mixed --meld 0.5 --soft --eval-norm cold         # val run: temperatures
python train_v1.py --name final_v1m --norm mixed --meld 0.5 --soft --final --seeds 5        # deployable heads + test
python cold_start_v1.py final_v1m                                                           # test scores as served
python export_v1.py --final final_v1m --ablation full_v1m --version emotion-v1 --user-baseline off
```

`overnight_v1.sh` chains the v0 reproduction and the v1 evaluation; it is the exact record of the 2026-12-02 run.

Lessons from that run:
- Run one GPU job per CUDA process family. Several CUDA processes on the 8 GB card (for example 3 face workers with B0 on
  the GPU) overfill it, Windows pages GPU memory and everything slows several-fold; the face B0 model stays on the CPU.
- `train_v1.py` caches the assembled matrices (`<cache>/v1/built_*.npz`): 25 minutes to build once, 1.5 minutes after.
- Test splits are read once per recipe; thresholds and temperatures are fitted on val, or on one half of the test
  speakers and reported on the other half.

## Keep it safe

- The deployed heads (`../emotion_server/artifacts/`, about 85 MB with `model_card.json`) are small: keep at least one
  copy off this machine (a GitHub release asset or private model repo, plus the OneDrive sync).
- The feature cache (`full/` + `face_v2/full/`, about 16 GB) is what turns a rebuild from a day and a half into minutes;
  it is worth a copy on another drive.
- Results behind the report's numbers live in `<cache>/v1/results/`, `<cache>/v1/grouped/`, `<cache>/logs/` and the
  model card.
