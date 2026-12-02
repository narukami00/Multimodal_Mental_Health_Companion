# MELD test results for emotion-v1

`meld_eval.json` holds the aggregate scores of the deployed model (`emotion-v1`, December 2026) on the official MELD
test split: 2,147 utterances that have audio, text and a face. It contains metrics only, no recordings, transcripts
or user data. It is not a user study.

It was produced by `emotion_training/pipeline/eval_meld.py` against the exported service heads (5 seeds averaged,
per-pattern temperatures), scored exactly as the server runs: training-reference normalisation, no per-user baseline.

## What MELD is in this model

emotion-v1 was trained on 44,148 clips: the train/validation rows of CMU-MOSEI, IEMOCAP, CREMA-D and RAVDESS
(33,066) plus MELD's **train and dev** splits (11,082) at loss weight 0.5. Only MELD **test** is held out; no
training, early stopping, temperature fitting or threshold choice reads it. The decision to serve without a per-user
baseline was made after comparing both settings on the test splits, so the result is a held-out test, not a strictly
one-shot one.

MELD is sitcom dialogue with a laughter track, overlapping speakers, a visible face that is often not the speaker and
labels with Fleiss' kappa 0.43, so it is far harder than the acted corpora and is not the app's target condition.

## Key numbers (`ref_mosei` = the served training-reference normalisation)

| Available modalities | 7-class macro-F1 [95% CI] | Accuracy | ECE | Valence macro-F1 |
|---|---|---|---|---|
| Audio | 0.330 [0.305, 0.353] | 0.491 | 0.058 | 0.563 |
| Text | 0.387 [0.358, 0.416] | 0.545 | 0.044 | 0.608 |
| Face | 0.200 [0.178, 0.222] | 0.325 | 0.051 | 0.463 |
| Audio + text | 0.413 [0.385, 0.440] | 0.597 | 0.039 | 0.643 |
| Audio + text + face | **0.419 [0.388, 0.448]** | 0.605 | 0.049 | 0.665 |

- The majority-class accuracy on these clips is 0.475. Neutral recall is 0.78.
- Answering only the most confident 20% of clips raises macro-F1 to 0.643 (`coverage_curve_ATV`).
- `own_stats` re-estimates the normalisation from the MELD test inputs themselves (label-free, transductive):
  ATV 0.409. It is kept as an analysis, not as a deployed setting.
- Confidence intervals come from a bootstrap over dialogues.

For comparison, person-grouped out-of-fold macro-F1 of the same recipe (with face) is 0.885 on RAVDESS, 0.843 on
CREMA-D, 0.607 on IEMOCAP and 0.320 on MOSEI.

Do not tune on this test split and report it as untouched afterwards. Public benchmarks do not show self-care
benefit and the model is not a crisis detector.
