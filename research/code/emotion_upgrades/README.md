# Emotion upgrades: the extras after the first Phase 1 run

This folder adds the seven extras we agreed to run **after** Phase 1, for the **winning encoders only**:

1. fine-tuning the winners
2. dialogue context
3. Whisper transcripts
4. noise and occlusion tests
5. audio and text saliency maps
6. MAE-DFER
7. MELD active-speaker faces

Phase 1's code (`../emotion`) is not changed. These scripts import it, read its `config.yaml`, and write into the same `out_dir`. So Phase 1's `evaluate.py`, `plots.py` and `stats.py` score the new runs next to the old ones, and nothing already run is redone.

## Before you start

1. Finish Phase 1 steps 0–8. Read `out_dir/results/report.md` and choose on the **val** column.
2. Put the winners in `upgrades.yaml` under `winners`:
   - the best audio, video and text encoder
   - the best head and loss (step 5)
   - the best fusion type (step 4)
   - the name of the best finished fusion run
3. Install the extra packages: `pip install -r requirements_plus.txt`. These are added to Phase 1's requirements.
4. Run the smoke test on the GPU machine: `python sweep_plus.py --step N --limit 5 --go` for N = 1…8. Then run the full steps.

`python selftest_plus.py` checks every script end to end on the CPU, using fake data and tiny random models. See "Tested" below.

## Files

| File | What it does |
|---|---|
| `upgrades.yaml` | Settings for the extras (winners, fine-tuning, context, ASR, perturbations, saliency, MAE-DFER, ASD) |
| `common.py` | Finds and imports Phase 1, and loads both configs |
| `encoders_plus.py` | New encoder names on top of Phase 1's: `<enc>@ctx<N>`, `<enc>@asr`, `<enc>@white_snr<dB>`, `<enc>@babble_snr<dB>`, `<enc>@occl_<region>`, `<enc>@asd`, `maedfer_b` |
| `extract_plus.py` | Extracts features for those names with Phase 1's `extract.py`, with the same shards, resume and `errors.csv` |
| `finetune.py` | **1.** End-to-end fine-tuning of one encoder, with the frozen run's head, loss, folds and clips |
| `late_fuse.py` | **1.** Late fusion of unimodal runs (fine-tuned or frozen), with weights chosen on val |
| `context.py` | **2.** Previous dialogue turns for IEMOCAP and MELD; writes a CSV you can inspect |
| `asr.py` | **3.** Whisper transcripts for every clip, plus word error rate against the gold text |
| `swap_eval.py` | **3, 4, 7.** Re-predicts a finished run with one modality's features swapped (noisy, occluded, ASR, active speaker), without retraining |
| `saliency.py` | **5.** Text: integrated gradients on words. Audio: occlusion over time |
| `asd.py` | **7.** MELD active-speaker face tracks |
| `report_extras.py` | Puts every extra next to its Phase 1 twin in `results/extras.md` and `figures/extras/` |
| `sweep_plus.py` | All of it as commands, in order |
| `selftest_plus.py` | CPU end-to-end check on fake data |

## The order

| Step | Command | What you get |
|---|---|---|
| 1 | `python sweep_plus.py --step 1 --go` | Fine-tuned audio, video and text winners (`ft-…` runs), plus late fusion of the fine-tuned runs and of their frozen twins |
| 2 | `python sweep_plus.py --step 2 --go` | Context features `@ctx0` and `@ctx3`, with unimodal and fusion runs on them |
| 3 | `python sweep_plus.py --step 3 --go` | Whisper transcripts and WER; runs trained on ASR text; the gold-trained runs tested on ASR text |
| 4 | `python sweep_plus.py --step 4 --go` | Noise and occlusion features; the winning fusion and unimodal runs re-predicted under each condition |
| 5 | `python sweep_plus.py --step 5 --go` | Saliency maps for the winning text and audio runs |
| 6 | `python sweep_plus.py --step 6 --go` | MAE-DFER features, unimodal heads, and fusion with it |
| 7 | `python sweep_plus.py --step 7 --go` | MELD active-speaker tracks and features; MELD re-predicted with them |
| 8 | `python sweep_plus.py --step 8 --go` | MELD once for the new runs, then Phase 1's `evaluate.py` and `plots.py`, then `report_extras.py` |

Without `--go` the commands are only printed, so you can run them one by one or spread them over sessions. Steps 2–7 do not depend on each other. Step 1 is the most expensive.

**Use `sweep_plus.py --step 8` for MELD, not Phase 1's `sweep.py --step 7`.** Phase 1's command does not know the `ft-…` and `late-…` runs. For those runs it stops with "not found" or an assertion and writes nothing, so it is harmless, but they don't get MELD scores.

## 0. Class imbalance (added at the teacher's request)
`imbalance.py`, on the clean winning fusion (`winners: set / fusion / fusion_head`). Phase 1 step 5 already trained
it with ls, wce, focal, la and focal+sc; step 0 adds the plain CE reference, CE + random oversampling (class-balanced
training batches), class-balanced focal loss (Cui et al. 2019, `imbalance.cb_beta`), and a SMOTE study on pooled
features (SMOTE needs fixed-size vectors): logistic regression and an MLP x none / class weights / ROS / SMOTE.
`--report` writes `results/imbalance.md` / `.csv`: macro-F1, UAR, accuracy and the F1 of every emotion per method.
Needs `pip install imbalanced-learn`. Every command runs on `upgrades.yaml gpu` (CUDA_VISIBLE_DEVICES).

## 1. Fine-tuning the winners

```
python finetune.py --modality audio --encoder wavlm_large --head mlp --loss ce
python finetune.py --modality audio --encoder wavlm_large --fold 0      # one fold per session, if needed
python finetune.py ... --meld                                           # MELD once, at the end
python late_fuse.py --runs ft-audio-… ft-video-… ft-text-…              # fused fine-tuned model
```

- **Same as the frozen run.** The head (the same `EmotionModel` code), loss, folds, seeds, early stopping on val macro-F1, temperature scaling and prediction files all match. The clips match too: a clip counts only if the frozen features have it, for example a face was found. The only difference is that the encoder now learns.
- **How each encoder is trained.**
  - Encoder learning rate 2e-5, head 1e-3, with 10% warm-up and then linear decay.
  - bf16, gradient checkpointing, effective batch 32 (8 × 4 accumulation).
  - WavLM and HuBERT keep their CNN front-end frozen.
  - `qwen3_4b` is tuned with LoRA (`peft`); every other encoder is fully fine-tuned.
- **What can be fine-tuned.** WavLM, HuBERT and the Whisper encoder; the transformers text encoders; CLIP, SigLIP2 and DINOv2 on face frames; VideoMAE; MAE-DFER. Not emotion2vec, eGeMAPS, OpenFace or MARLIN (its package's training API is not verified).
- **Cache.** Audio cuts and face crops are cached once in `out_dir/ft_cache`, so later epochs and folds don't decode video again. Faces are stored as JPEG.
- **Run names.** `ft-<modality>-<encoder>-<head>-<loss>`. `run.json` names the frozen twin (`frozen_baseline`). The runs appear in Phase 1's unimodal tables, and `report_extras.py` gives the paired difference with a Wilcoxon test over folds × seeds.
- **Fusing fine-tuned encoders.** Fine-tuned encoders are fused by **late fusion** (`late_fuse.py`). Each fold's models only saw that fold's training speakers, so per-fold probabilities can be fused without leakage. Do the same with the frozen twins (step 1 does) for a like-for-like comparison. Feature-level fusion of fine-tuned encoders would need per-fold features; it is not done here.
- **Cost.** One fold × seed of WavLM-large on about 30k clips takes roughly an hour per few epochs on a 48 GB card. A full run is 5 folds × 3 seeds × up to 10 epochs. Start with `--seeds 0` to see the gain before paying for all seeds.

## 2. Dialogue context

`python context.py --turns 3` writes `out_dir/context/context_3.csv` and prints examples. Read a few before training.

- **Input.** The encoder reads `A: <turn -3> B: <turn -2> A: <turn -1> </s> B: <utterance>`. It pools **only the utterance's tokens**, so the embedding is still the utterance's, informed by what came before.
- **The baseline.** `<enc>@ctx0` uses the same pooling with no turns, so the comparison changes only the context. Phase 1's plain text is compared too.
- **What counts as a turn.** Only previous turns are used, never later ones. Unlabelled turns count (IEMOCAP's xxx and frustrated, MELD's other rows). Speakers become letters, not names, so the model can't learn who Joey is.
- **Corpora.** IEMOCAP and MELD only. Add `mosei` under `context.corpora` to use the previous segments of the same video. For the other corpora the `@ctxN` features equal `@ctx0`, so read the IEMOCAP and MELD columns of the report.
- The oldest context is cut first when the input reaches `context.max_len` tokens.

## 3. Whisper transcripts

`python asr.py` writes `out_dir/asr/transcripts.csv` and `wer.csv`. It transcribes the same window the other encoders see.

- **Two protocols.**
  - (a) Train and test on ASR text: `<enc>@asr` runs. This is the realistic deployment.
  - (b) Train on gold text and test on ASR text: `swap_eval.py … --swap text=<enc>@asr --variant asr`. This shows how much the gold-text results depend on perfect transcripts.
- Report both, with the WER per corpus.
- The WER uses a simple normaliser (lower case, no punctuation), not Whisper's English normaliser. Say so if you quote it.
- An empty transcript counts as missing text, as it would in an app.

## 4. Noise and occlusion

- **Audio noise.** White noise and babble at 20, 10, 5 and 0 dB SNR. Babble is 4 other speakers' clips from the manifest, never the clip's own speaker.
- **Face occlusion.**
  - upper half (eyes)
  - lower half (mouth)
  - a random square covering 30% of the face, in the same place in every frame
- **How the test works.** Models are trained clean and tested perturbed. `swap_eval.py` reuses the saved models, so nothing is retrained. Results land in the run's folder as test variants, so Phase 1's robustness table shows them too.
- **Reproducible.** The noise is seeded per clip and condition, so it is the same on every rerun.
- **Detection stays clean.** Faces are detected on the clean frame and the occluder is drawn on the crop. That isolates what the encoder does with a covered face from detector failures.
- **Which clips.** Only the cross-validation clips are perturbed (each is a test clip in one fold). MELD is not.
- **OpenFace.** `openface_au` can't be occluded, because it reads precomputed CSVs.

## 5. Saliency maps

`python saliency.py --run uni-text-<enc>-<head>-<loss>`, and the same with an audio run. It uses the seed 0, fold 0 model and that fold's test clips.

**Text: integrated gradients**
- How it works: integrated gradients on the input word embeddings, from a pad-embedding baseline, toward the probability of the emotion. Token scores are summed into words.
- `examples.html`: words coloured red (toward the emotion) or blue (against it), for the true and the predicted emotion, on correct and wrong clips.
- `top_words.png` / `.csv`: the words that raise each emotion most, over the correctly classified test clips.
- Sanity check: the completeness gap is printed. Near 0 means enough steps; otherwise raise `saliency.ig_steps`.

**Audio: occlusion**
- How it works: a 0.4 s window of silence slides along the clip. Saliency at a moment is the average drop in the emotion's probability when that moment is silenced.
- This works for every audio encoder, including eGeMAPS.
- `examples_<emotion>.png`: mel spectrogram with the saliency curves.
- `time_profile.png`: where in the clip the evidence sits, per emotion.
- `energy.csv`: whether saliency follows loudness.

Only Phase 1 (frozen) runs are supported. Faces already have Phase 1's `gradcam.py`.

## 6. MAE-DFER

A face-video encoder: an LGI-Former ViT-B, self-supervised on VoxCeleb2, from Sun et al., ACM MM 2023. It sits next to MARLIN.

1. `git clone https://github.com/sunlicai/MAE-DFER`
2. Download the VoxCeleb2 pre-trained `checkpoint-49.pth` from the Google Drive link in the repository's README.
3. Set `maedfer.repo` and `maedfer.checkpoint` in `upgrades.yaml`.
4. `pip install timm`.

The model settings match the repository's fine-tuning script:
- `vit_base_dim512_no_depth_patch16_160`
- depth 16
- local-global attention with regions 2, 5 and 10
- 16 face frames at 160 px, ImageNet normalisation
- features: the mean of the region tokens after `fc_norm`

The loader refuses to run if backbone weights are missing from the checkpoint. **Check it in the smoke test:** its repository code needs an older `timm`. If `timm` errors appear, install the version the repository's README names.

It has no emotion labels (VoxCeleb2 only), so it is a clean, unflagged encoder. The repository is MIT; check the checkpoint's terms.

## 7. MELD active-speaker faces

`python asd.py --show 20` writes the tracks, a summary, and 20 check images in `out_dir/asd/`. In each image green is the chosen face and red the largest. **Look at them.**

- **Method.**
  1. Faces are detected at 10 fps with Phase 1's MediaPipe detector and linked into tracks.
  2. For each track, mouth-region motion is correlated with audio loudness. The best-correlated track is the speaker.
  3. With no audio, the track with the most mouth motion is chosen.
- **Clips with one face track** keep the largest face, which is the same face.
- **This is a lightweight proxy.** The research report's fix is MELD-FAIR, with SCRFD and TalkNet-ASD. To use TalkNet, write its chosen track as `out_dir/asd/boxes/<sample_id>.csv` (columns `time_s, x, y, w, h`). `<enc>@asd` uses whatever is there.
- **Which runs are affected.** Only MELD features change, and the models are not retrained. `swap_eval.py --split external --variant asd` scores MELD again, and the report puts it next to the largest-face score.
- **Report** how many clips had several faces and how often the choice differs from the largest face. `report_extras.py` writes both.

## Outputs (all in Phase 1's `out_dir`)

```
features/<enc>@ctx3, @asr, @white_snr10, @occl_upper, @asd, maedfer_b/   new feature folders (same format)
preds/ft-…, late-…, uni-…@ctx3-…, fus-custom-…/                          new runs (same format)
preds/<existing run>/s<seed>_f<fold>_test__white_snr10.npz              re-predictions of finished runs (variants)
models/ft-…/ft_s<seed>_f<fold>.pt                                       fine-tuned weights (trained part only, bf16)
ft_cache/                                                               audio cuts and face crops for fine-tuning
context/  asr/  asd/                                                    context CSVs, transcripts + WER, speaker tracks
figures/saliency/<run>/   figures/extras/                               saliency maps, noise / occlusion plots
results/extras.md                                                       every extra next to its Phase 1 twin
```

## Tested

`python selftest_plus.py` passes on the CPU, with no real data. It builds fake IEMOCAP-, CREMA-D-, MOSEI- and MELD-style corpora with real dialogue structure, and tiny random wav2vec2-, DINOv2- and RoBERTa-style models. Then it runs every step through Phase 1's own extraction, training and evaluation, and checks that:

- **context:** follows the dialogue, never crosses dialogues, uses letters instead of names, and leaves non-dialogue clips unchanged
- **perturbations:** cover the cross-validation clips only and change the features
- **re-predictions:** each finished run gets every noise and occlusion variant
- **active-speaker crops:** use the track when there is one and fall back to the largest face otherwise
- **fine-tuning:** runs every fold and seed, and its runs test exactly the same clips as their frozen twins
- **late fusion:** produces valid probabilities, including on MELD
- **saliency:** writes every figure
- **reports:** Phase 1's report and `extras.md` contain every section

**Not checked:**
- MAE-DFER (needs its repository and checkpoint)
- MediaPipe detection and the ASD track choice on real faces (the linking is unit-checked)
- LoRA
- the real checkpoints at full size

The smoke test on the GPU machine is the first real check of those.

## Known limits

- The ASD method is audio-visual correlation, not a trained active-speaker model. Look at the check images, and report it as such.
- Fine-tuned encoders are fused only by late fusion (see 1).
- Text saliency needs a transformers text encoder. Context runs (`@ctxN`) and fine-tuned runs have no saliency maps.
- MOSEI has no dialogue turns, only consecutive segments of a monologue. It is off by default in `context.corpora`.
- Whisper can produce text on non-speech, which is visible in `transcripts.csv`. The WER table gives the overall picture.
