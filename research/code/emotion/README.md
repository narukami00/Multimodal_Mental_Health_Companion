# Emotion recognition with separate encoders per modality

7 classes: neutral, happy, sad, angry, fear, disgust, surprise. Data: CREMA-D, RAVDESS, CMU-MOSEI, IEMOCAP (when its
emotion rows are released), MELD as the held-out test. One frozen pretrained encoder per modality (audio, face video,
text), compared as **sets**; then fusion types, heads and losses; then a full analysis (precision, recall, F1, AUC,
confusion matrices, significance tests, graphs, maps). The plan and the reasons behind every choice are in the
research report *Emotion encoders and fusion heads*.

Everything runs on the RTX 4070 (12 GB): encoders only run once to save features; all training is on saved features.
Fine-tuning the winning encoders comes later on the 48 GB card and is not in this code.

## Files

| File | What it does |
|---|---|
| `config.yaml` | Paths, classes and label mapping, splits, encoders, encoder sets, training / loss / fusion settings, data preparation |
| `prepare.py` | Step 0: raw downloads → one checked manifest (audio conversion, file checks, data report, optional OpenFace) |
| `prepare_corpora.py` | One reader per corpus (CREMA-D, RAVDESS, IEMOCAP, CMU-MOSEI, MELD) and the MOSEI single-label rule |
| `prepare_selftest.py` | Runs the whole preparation on tiny fake copies of the five corpora |
| `data.py` | Reads the manifests, maps labels to the 7 classes, splits (5-fold speaker-grouped cross-validation, manifest split, leave-one-corpus-out), loads audio / video |
| `faces.py` | One face pipeline for every visual encoder (MediaPipe detection, square crop with margin) |
| `encoders.py` | The encoder registry: checkpoints, licences, contamination flags, and how each turns a clip into features |
| `extract.py` | Step 1: runs an encoder once over all clips and saves the features |
| `features.py` | Lines saved features up with the clip table |
| `models.py` | Pooling (mean / learned layer weights / attention), the 6 fusion types, the 4 heads |
| `losses.py` | CE, label smoothing, class-weighted CE, focal, logit adjustment, + supervised contrastive |
| `train.py` | Trains unimodal or fusion models over all 5 folds × seeds; saves per-clip predictions, models, histories, robustness variants, MELD |
| `baselines.py` | Logistic regression / linear SVM on the saved features (classic reference) |
| `evaluate.py` | Every metric for every prediction file; summary tables and `report.md` |
| `stats.py` | Paired bootstrap, McNemar, Wilcoxon, Holm; Friedman + critical-difference diagram |
| `plots.py` | Confusion matrices, ROC / PR curves, reliability diagrams, per-class bars, learning curves, comparisons, Pareto, ablation, missing-modality curves, MELD |
| `maps.py` | t-SNE / UMAP maps (by emotion and by corpus), speaker-ID probe, fusion-weight heatmaps, layer-weight heatmap, cross-corpus heatmap |
| `gradcam.py` | Grad-CAM saliency maps on faces |
| `sweep.py` | The experiment plan as commands, step by step (prints them, or runs them with `--go`) |
| `selftest.py` | Checks the whole analysis side on fake predictions, no GPU or data needed |

## Encoders (from the research report; check each checkpoint and licence on its model card)

| Modality | Encoder (name in config) | Checkpoint | Notes |
|---|---|---|---|
| audio | `wavlm_large` | microsoft/wavlm-large | generic anchor |
| audio | `whisper_large_v3` | openai/whisper-large-v3 (encoder) | best in EmoBox |
| audio | `hubert_large` | facebook/hubert-large-ll60k | second self-supervised model |
| audio | `wavlm_base_plus` | microsoft/wavlm-base-plus | efficient |
| audio | `emotion2vec_plus_large` | emotion2vec/emotion2vec_plus_large (funasr) | **flagged**: trained on our corpora |
| audio | `egemaps` | openSMILE eGeMAPSv02 | classic, 88 features |
| video | `clip_b16` | openai/clip-vit-base-patch16 | generic, per frame |
| video | `siglip2_b16` | google/siglip2-base-patch16-224 | newest generic, per frame |
| video | `dinov2_b` | facebook/dinov2-base | newest generic, per frame |
| video | `videomae_b` | MCG-NJU/videomae-base | generic video control, 16 frames |
| video | `marlin_b` | MARLIN ViT-B (marlin-pytorch) | face-video model, research-only licence |
| video | `hsemotion_b2` | HSEmotion enet_b2_7 | emotion-trained on AffectNet, research only |
| video | `openface_au` | OpenFace 2.0 CSVs | classic: action units, gaze, head pose |
| text | `roberta_large` | FacebookAI/roberta-large | generic anchor |
| text | `deberta_v3_large` | microsoft/deberta-v3-large | modern encoder |
| text | `bge_large` | BAAI/bge-large-en-v1.5 | sentence embedder |
| text | `minilm` | sentence-transformers/all-MiniLM-L6-v2 | efficient |
| text | `qwen3_4b` | Qwen/Qwen3-4B (every 2nd layer) | newest: LLM middle layers |
| text | `goemotions_roberta` | SamLowe/roberta-base-go_emotions | emotion-tuned (Reddit) |
| text | `jhartmann_distilroberta` | j-hartmann/emotion-english-distilroberta-base | **flagged**: MELD in its training data |

**Sets** (config `sets`): generic (WavLM-L + CLIP + RoBERTa-L), newest (Whisper-v3 + SigLIP2 + Qwen3-4B), emotion
(flagged: emotion2vec+ + MARLIN + GoEmotions RoBERTa), efficient (WavLM-Base+ + HSEmotion + MiniLM), classic
(eGeMAPS + OpenFace AUs). Edit freely.

**Flagged runs**: if an encoder saw a test corpus during its own training, the run is marked and listed in a separate
table, never as a clean result on that corpus. **Licences**: fine for research; for the app, use the permissive
encoders (WavLM, Whisper, CLIP, SigLIP2, DINOv2, RoBERTa, Qwen3) and licence-cleared training data.

## Step 0: prepare the data

The datasets go in as downloaded; `prepare.py` turns them into the one manifest every other script reads.

| Corpus | Get it from | Put in `data_root/` | What is used |
|---|---|---|---|
| CMU-MOSEI | CMU Multimodal SDK page: the **raw** videos, WAV_16000 audio, segmented transcripts, plus `CMU_MOSEI_Labels.csd` | `CMU_MOSEI/` | audio + face + text; the main 3-modality data. The pre-cut MMSA release (`Raw/<video_id>/<clip_id>.mp4` + `label.csv`, with the `.csd` in `labels/`) also works: clips are paired with the `.csd` segments by time order and checked on sentiment |
| CREMA-D | github.com/CheyneyComputerScience/CREMA-D (AudioWAV, VideoFlash, VideoDemographics.csv) | `CREMA-D/` | audio + face (fear, disgust, neutral) |
| RAVDESS | zenodo.org/records/1188976 (`Audio_Speech_Actors_01-24.zip`, `Video_Speech_Actor_XX.zip`) | `RAVDESS/` | audio + face (surprise, neutral; calm → neutral) |
| IEMOCAP | sail.usc.edu/iemocap (release form) | `IEMOCAP_full_release/` | audio + text, leave-one-session-out |
| MELD | `MELD.Raw.tar.gz` (unpack it and the train / dev / test archives inside) | `MELD.Raw/` | test set only, held out (audio + face + text) |

Set a corpus to `null` under `prepare.raw` in `config.yaml` to leave it out; add it later and rerun with
`--corpus <name>`. Each folder is searched recursively, so the exact unzip layout does not matter. Then:

```
python prepare_selftest.py            # optional: checks the preparation code on fake data (1-2 minutes)
python prepare.py --limit 20          # trial: 20 clips per corpus -> data_root/_prepared_smoke/, read its data_report.md
python prepare.py                     # everything -> data_root/_prepared/manifest.csv
```

What it does, per corpus: reads labels, speakers and transcripts from each corpus' own files; pairs audio, video and
text of each clip; converts audio out of video files to 16 kHz mono WAV where no WAV is shipped (MELD, MOSEI without
WAV_16000; needs ffmpeg or `pip install imageio-ffmpeg`); then checks every clip (file opens, window inside the file,
first frame decodes, audio not silent). A clip whose modality is broken keeps its other modalities; a clip with none left
is marked `drop`. Last, it loads the result through `data.py` and checks every fold for speaker leakage.

**Read `data_report.md` before training.** It has clips per corpus and class, speakers, how many clips have each
modality and all three, every unmapped label, the MOSEI rule outcome, every problem found, the fold sizes and warnings.

Label decisions (all in `config.yaml`, all reported):
- Labels are stored as each corpus spells them; `label_map` maps them to the 7 classes. Remove `calm: neutral` to drop
  RAVDESS calm; IEMOCAP frustrated / other / no-agreement (`fru`, `oth`, `xxx`) are not mapped, so they are dropped.
- **MOSEI** has six emotion intensities (0-3) per segment and no neutral. `prepare.mosei`: neutral when every intensity
  is 0; else the strongest emotion if it reaches `min_intensity` (0.33) and is not tied; else the segment is dropped.
  The raw intensities stay in the manifest (`mosei_happy`, ...) so the rule can be changed and rerun (`--corpus mosei`).
- **Speakers** (`group_id`): CREMA-D / RAVDESS actor, IEMOCAP session + speaker (folds use the session), MELD character
  name, MOSEI video id (MOSEI publishes no speaker ids, so one YouTuber with two videos can land in two folds: say so as
  a limitation).
- **MELD**: test = held-out (`role: standby_test`); train / dev are `excluded` unless `prepare.meld.use_train: true`.

Optional, only for the classic face encoder (`openface_au`): install OpenFace 2.0, then
`python prepare.py --openface PATH/TO/FeatureExtraction` writes one CSV per clip and prints the `openface_dir` to set.

## Setup

1. Install PyTorch with CUDA, then `pip install -r requirements.txt` (plus the optional packages for the encoders you use).
2. Edit `config.yaml`: `data_root`, `out_dir`, and `prepare.raw` (the folder of each download), then run Step 0 above.
   `manifests` already points at the manifest `prepare.py` writes.
3. `python selftest.py` (no GPU, checks the analysis side) and `python models.py`, `python losses.py`,
   `python encoders.py` (need torch).
4. Faces: the first video extraction downloads MediaPipe's small face-detector model (`blaze_face_short_range.tflite`)
   to `out_dir/face_model/`. If that download is blocked, fetch it by hand and set `video.face_model` to its path.
   If MediaPipe cannot run, extraction stops instead of silently losing every face (`face_detector: none` = centre crops).
5. Splits: **5-fold cross-validation is the default** (`split.mode: cv`), see below. `split.mode: manifest` uses your
   manifest's split column instead.

## 5-fold cross-validation

- Each corpus is split into 5 folds **by speaker** (`group_column`; no speaker is in two folds) and stratified by
  emotion. For fold k: fold k is the test set; from the other 4 folds, 15% of the speakers (`val_frac`) are held out
  as validation (early stopping, temperature scaling), the rest is training data.
- **Every training command runs all 5 folds** (× the seeds). Every clip is tested exactly once, by models that never
  saw its speaker. `--fold k` runs a single fold (to spread the work over several sessions); the run record merges.
- MELD stays outside the folds (held-out test). With `--meld`, each fold's models predict MELD; results average over
  folds × seeds.
- Leave-one-corpus-out runs (`--loco`) use one fold: the held-out corpus is the test set.
- IEMOCAP: set `group_column_by_corpus: {iemocap: session}` (if your manifest has a session column) to get the standard
  leave-one-session-out (5 sessions = 5 folds).
- A corpus without speaker ids falls back to clip-level folds, with a warning (speaker leakage: fix the manifest).
- Reported: mean ± std over folds × seeds in every table; the per-fold table (`results/cv_folds.csv`, in `report.md`)
  and `figures/compare/cv_folds.png` (one point per fold). Significance tests pair runs by (fold, seed).

## Smoke test (about an hour)

```
python sweep.py --step 1 --limit 5 --go      # every encoder on 5 clips per corpus and split
python sweep.py --step 2 --limit 5 --go
python sweep.py --step 3 --limit 5 --go
python train.py --set generic --fusion gated --robust --limit 5
python sweep.py --step 8 --limit 5 --go
```
Check `out_dir/smoke/features/*/errors.csv` (failed clips) and the printed peak VRAM in each `meta.json`.

## The experiment, in order

**One command for all of it:** `python run_phase1.py`. Step 1 runs on every GPU at once, then steps 2-8 run in order, with
the set / fusion / head+loss for steps 4-6 chosen on validation macro-F1 (printed, and saved to
`results/phase1_choices.json`). `--start N` resumes from step N; `--limit 5` is the quick test; `--dry-run` only prints.
The table below is the same thing step by step.

| Step | Command | What you get |
|---|---|---|
| 0 | `python prepare.py` | the checked manifest and `data_report.md` (see Step 0 above) |
| 1 | `python sweep.py --step 1 --go` | features of every encoder (hours per encoder; Qwen3-4B and Whisper are the slowest) |
| 2 | `python sweep.py --step 2 --go` | every encoder × heads (linear / MLP / attention) + logistic regression: the per-modality ranking |
| 3 | `python sweep.py --step 3 --go` | every encoder set × fusion (concat, gated): the main "sets" table |
| 4 | `python sweep.py --step 4 --set <best> --go` | all 6 fusion types on the best set |
| 5 | `python sweep.py --step 5 --set <best> --fusion <best> --go` | 4 heads × 5 losses (+ focal+contrastive) |
| 6 | `python sweep.py --step 6 --set <best> --fusion <best> --head <h> --loss <l> --go` | robustness (modalities removed, missing rates), leave-one-corpus-out, learning curve |
| 7 | `python sweep.py --step 7 --go` | MELD, once, for every finished run |
| 8 | `python sweep.py --step 8 --go` | metrics, tables, figures |
| 9 | stats / maps / Grad-CAM (below) | significance, maps, saliency |

Pick "best" from `out_dir/results/report.md` on the **val** scores if you want to stay strict (`summary.csv` has
split = val), then report test.

## Analysis commands

```
python evaluate.py                                    # results/metrics_long.csv, summary.csv, ci.csv, report.md
python stats.py friedman --prefix uni-audio-          # rank all audio runs, CD diagram
python stats.py friedman --prefix fus-                # rank all fusion runs
python stats.py pairs --runs <best> <second> <third>  # paired bootstrap / McNemar / Wilcoxon, Holm-corrected
python plots.py all                                   # every figure
python plots.py delta <fusion run> <best unimodal run>  # what fusion fixes, class by class
python maps.py embed <run>                            # t-SNE / UMAP of the learned space, by emotion and by corpus
python maps.py features wavlm_large                   # same on raw encoder features + speaker-ID probe
python maps.py gates <gated or moe run>               # which modality the model relied on, per emotion / corpus
python maps.py layers                                 # which encoder layers matter
python maps.py crosscorpus                            # leave-one-corpus-out vs in-domain
python gradcam.py --run uni-video-clip_b16-mlp-ce     # face saliency maps (pip install grad-cam)
```

### Metrics in every table (`metrics.py`)

accuracy (WA), UAR (UA, balanced accuracy), macro / weighted / micro F1, macro and weighted precision and recall,
per-class precision / recall / F1 / support, ROC-AUC (one-vs-rest macro and weighted; one-vs-one macro, which class
imbalance does not distort), PR-AUC (average precision), Cohen's kappa, MCC, top-2 accuracy, ECE, Brier, NLL (before
and after temperature scaling), confusion matrix. Overall and per corpus. 95% CIs resample speakers, not clips.
Macro-F1 averages over the classes present in that test set (CREMA-D has no surprise).

### Figures

Per run: confusion matrices (counts and row-normalised; overall, per corpus, MELD), ROC and PR curves per class,
reliability diagram, per-class precision / recall / F1 bars, learning curves.
Comparisons: encoders per modality with CIs, encoder sets and fusion, heads × losses heatmap, Pareto (macro-F1 vs
encoder size and extraction time), modality ablation, missing-modality curves (shared and imbalanced rates), learning
curve over training fraction, MELD, Δ confusion between two runs, critical-difference diagrams.
Maps: t-SNE / UMAP by emotion and by corpus (with silhouette and k-NN scores), speaker-ID probe, fusion-weight
heatmaps, layer-weight heatmap, cross-corpus heatmaps, Grad-CAM on faces.

## Outputs (`out_dir`)

```
features/<encoder>/        saved features, meta.json (size, speed, VRAM, licence, contamination), errors.csv
preds/<run>/               run.json + per-clip predictions per seed, fold, split and robustness variant
models/<run>/              weights per seed (for MELD and Grad-CAM), training histories, learned layer weights
results/                   metrics_long.csv, summary.csv, ci.csv, report.md, stats/
figures/<run>/, figures/compare/, figures/maps/, figures/gradcam/
logs/                      every script's console output (<time>_<script>_<args>.log) + config_<hash>.yaml it ran with
```
Logging is automatic (every script that loads the config); `EMOTION_NO_LOG=1` turns it off. The `--limit` smoke runs write
the other folders under `out_dir/smoke/`; their logs stay in `out_dir/logs/` (the file name shows `--limit`).
Prediction files are named `s<seed>_f<fold>_<split>.npz`. Run names: `uni-<modality>-<encoder>-<head>-<loss>`, `fus-<set>-<fusion>-<head>-<loss>`, with `-loco_<corpus>` or
`-frac<N>` added; sklearn baselines end in `-sk`.

## After the first run (agreed to add later)

Run steps 0–8 first, read `results/report.md`, then add these **for the winning encoders only**. Each one adds new
runs next to the existing ones; nothing already run is redone. The code is in **`../emotion_upgrades`** (its own
README, `upgrades.yaml` for the winners, `sweep_plus.py` for the order); it imports this folder and writes into the
same `out_dir`, so `evaluate.py` and `plots.py` here score the new runs too.

| Extra | What it adds | Touches |
|---|---|---|
| Fine-tuning the winners | unfreeze the best encoder per modality (48 GB card), compare with its frozen run | new training script |
| Dialogue context | previous turns as extra text input on IEMOCAP and MELD | text features of those two corpora |
| Noise and occlusion tests | audio noise at several SNRs, masked face regions; on top of the missing-modality tests | test-time features only |
| Whisper transcripts | ASR text instead of the gold transcripts: the realistic, deployable text input | text features |
| Audio and text saliency maps | which time spans and which words drove the prediction (faces already have Grad-CAM) | analysis only |
| MAE-DFER | a second face-video encoder next to MARLIN | one new video encoder |
| MELD active-speaker faces | the speaking face instead of the largest one | MELD video features only |

Already done before the first run, because they change labels and folds: speaker IDs for every corpus and the
MOSEI single-label rule (both in `prepare.py`).

## Known limits

- MELD has several people on screen; the face pipeline takes the largest face, not the active speaker
  (the report's fix: MELD-FAIR active-speaker detection). Faces matter little on MELD anyway.
- Text on CREMA-D / RAVDESS is treated as missing (fixed sentences), so fusion learns to work without it.
- Dialogue context (previous turns on IEMOCAP / MELD) is not modelled; the text is the utterance alone.
- MOSEI's single labels come from our rule (`prepare.mosei`), not from the annotators; MOSEI has no neutral class.
- The corpus readers follow each corpus' published layout and file formats, checked on fake copies
  (`prepare_selftest.py`), not yet on the real downloads: run `prepare.py --limit 20` first and read the report.
  The MOSEI `.csd` column order (`prepare.mosei.label_order`) is the SDK's documented order; check a few segments.
- Several checkpoint names, licences and the APIs of the optional packages (emotion2vec / funasr, MARLIN, HSEmotion)
  were not checked against their current releases; the smoke test is the first real check. `errors.csv` per encoder
  shows what failed.
- `--robust` on a finished run reuses its saved models and only adds the robustness predictions.
- Not yet run on a GPU. The analysis side is tested on fake predictions (`selftest.py`).
