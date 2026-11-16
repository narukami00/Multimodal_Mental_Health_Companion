# Phase 3: closing the single-encoder track

Phase 3 locks the single-encoder baseline and audits it before the omni-model phases. It reads Phase 1 and Phase 2 outputs from `out_dir`: `preds/` (per-clip predictions and embeddings) and `features/` (frozen encoder features). It retrains nothing and runs no encoder. Everything runs on the CPU. Phase 1 and Phase 2 code is not changed.

| Step | Script | Question | Output (`out_dir/results/phase3/`) |
|---|---|---|---|
| 1 | `late_fuse.py` (Phase 2) + `lock_baseline.py` | Which single-encoder system is the control for the omni work? Adds fine-tuned audio + video + 3-turn-context text, then picks on val | `baseline.md`, `baseline.json` |
| 2 | `probes.py` | Shortcuts: can a linear probe read the corpus or the speaker from the features? From the trained embeddings? | `probes.md`, `probes.csv` |
| 3 | `swaps.py` | Which modality decides? Swap one modality's prediction for another clip's, and check whether the fused output follows it. Also: disagreement, and the oracle gap (some modality right, fusion wrong) | `swaps.md`, `swaps.csv`, `disagreement.csv` |
| 4 | `calibration.py` | Is confidence honest under shift (in-corpus vs MELD vs LOCO vs noise vs missing modalities)? ECE, risk-coverage (abstention), conformal coverage | `calibration.md`, `calibration.csv` |
| 5 | `report3.py` | One report | `phase3.md` |

Figures are in `out_dir/figures/phase3/`: `probes.png`, `swaps.png`, `risk_coverage.png`, `coverage.png`.

## Run

```
python selftest3.py                 # CPU check on fake data, about 1 minute
python sweep3.py --all              # steps 1-5
python sweep3.py --step 2 --go      # one step
```

## Settings

All settings are in `phase3.yaml`: the run names, the probe encoders, the swap repeats, the conformal alpha and the coverages.
