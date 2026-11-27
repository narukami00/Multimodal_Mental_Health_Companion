# Existing MELD aggregate results

`meld_eval.json` is an unchanged copy of the existing aggregate benchmark output
from the demo engine's `probe_cache/service/meld_eval.json`. It contains metrics,
not raw recordings or participant journals. This packaging task did not rerun
the model evaluation. The file must not be presented as app-user study results.

Source methods were inspected in the external dataset workspace:

- `scripts/modeling/train_prod.py`: production training on train/validation rows;
  the MELD test was excluded.
- `scripts/modeling/eval_meld.py`: official MELD test, paired available-modality
  comparisons and dialogue-cluster bootstrap.
- `docs/PREREG_meld_run.md`: frozen-test evaluation plan.

Under `ref_mosei`, the fixed reference normalization used by the demo yields
seven-class macro-F1 T=0.265785, TV=0.283435 and ATV=0.269395. The reported paired
interval for ATV minus T includes zero; do not claim an established multimodal
advantage. Under `own_stats`, normalization statistics are estimated from the
MELD test inputs themselves. This is transductive analysis, not a deployed
unseen-user calibration result. Keep these conditions separate.

## Training data and why MELD is out of domain

The frozen heads were trained on 33,066 labelled train/validation clips of the
frozen emotion v2.0.0 release: CMU-MOSEI (YouTube monologues), IEMOCAP (acted lab
dialogue, USC EULA, not public), CREMA-D and RAVDESS (acted). MELD was never
trained or tuned on. The training material is clean single-speaker speech; MELD
is sitcom dialogue with a laughter track, music, overlapping speakers, a visible
face that is often not the speaker, and labels with Fleiss' kappa 0.43. It is
therefore a hard out-of-domain check, not the app's target condition.

For comparison, person-grouped out-of-fold 7-class macro-F1 on the training
corpora (3-seed ensembles, never seeing the scored person) is about 0.85 on
RAVDESS (AV), 0.73 on CREMA-D (AV), 0.59 on IEMOCAP (ATV) and 0.31 on MOSEI (ATV).

A post-hoc confusion matrix of the same frozen model on the same paired 2,147
clips (descriptive only, nothing refitted) is kept with the report material
(`docs/report/data/meld_confusion.json`, not in git). Its main finding: with
MOSEI reference normalization 648 of 1,019 neutral clips are predicted happy;
label-free domain statistics raise neutral recall from 0.13 to 0.42.

Before publication, archive the full evaluation code and dependency/data-access
instructions, verify model/split lineage, reproduce these aggregates and report
limitations. Public benchmarks do not establish self-care benefit or dependable
crisis detection. Do not tune on this spent test and relabel it as untouched.
