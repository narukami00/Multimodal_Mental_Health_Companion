# Research: multimodal emotion recognition under corpus shift

Research code and results behind the emotion engine. Task: 7 emotion classes (neutral, happy, sad, angry, fear,
disgust, surprise) from audio, video and text.

- **Training data:** CREMA-D, RAVDESS, IEMOCAP, CMU-MOSEI (34,563 clips), speaker-grouped 5-fold cross-validation.
- **Unseen test corpus:** MELD test (2,610 clips), never used for training or model selection.

## Phases

| Phase | What | Code |
|---|---|---|
| 1 | Separate encoders per modality, fusion and head comparison | `code/emotion/` |
| 2 | Class imbalance, fine-tuning, dialogue context, ASR, noise, saliency, MAE-DFER, active speaker | `code/emotion_upgrades/` |
| 3 | Locked baseline, shortcut probes, modality swaps, calibration and conformal prediction | `code/emotion_phase3/` |
| 4-5 | Omni model (Qwen2.5-Omni-7B): zero-shot, LoRA fine-tuning, balanced sampling, dialogue context, WiSE-FT | `code/emotion_omni/` |

The code folders find each other through relative paths: keep `emotion`, `emotion_upgrades`, `emotion_phase3` and
`emotion_omni` side by side. Omni code needs its own environment (`code/emotion_omni/requirements_omni.txt`).

## Main results (5-fold means)

| Model | Test macro-F1 | Test UAR | MELD macro-F1 | MELD UAR | MELD wF1 |
|---|---|---|---|---|---|
| Encoder baseline (fine-tuned WavLM-L + CLIP-B/16 + RoBERTa-L with context, late fusion) | 0.598 | 0.558 | 0.216 | 0.261 | 0.322 |
| Omni zero-shot | 0.333 | 0.341 | 0.482 | 0.485 | 0.614 |
| Omni LoRA | 0.607 | 0.570 | 0.373 | 0.390 | 0.429 |
| Omni LoRA, balanced sampling | 0.590 | 0.593 | 0.420 | 0.461 | 0.477 |
| Omni LoRA, balanced + 3-turn context | 0.594 | 0.597 | 0.416 | 0.436 | 0.492 |
| Omni (balanced) + encoder late fusion | 0.634 | 0.599 | 0.302 | 0.329 | 0.396 |

MELD results for the omni model are flagged: the backbone was likely exposed to MELD during pre-training.

## Results folders

- `results/phase1/`, `results/phase2/`: reports and tables (the large per-run metric files are not included).
- `results/phase3/`: baseline lock, probes, swaps, calibration, gate pilot (with figures).
- `results/phase4/`: omni analyses. Scripts take a predictions folder as input:
  `omni_reliable_eval.py` (5-fold metrics), `prior_decomposition.py` (label-prior share of the shift drop),
  `c3_conformal_loco.py` (shift-aware conformal prediction, selected by leave-one-corpus-out),
  `omni_encoder_fusion.py` (omni + encoder fusion).

Prediction files, trained adapters, datasets and model weights are not stored in the repository.
