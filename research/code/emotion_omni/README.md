# Phase 4: omni model (Qwen2.5-Omni) on the single-encoder protocol

Phase 4 runs the omni model on the same clips, classes, folds and MELD test as Phases 1–3. Its results are compared with the locked control, `late-ftctx` (test 0.598, MELD weighted-F1 0.322).

| File | What it does |
|---|---|
| `omni.yaml` | Model path, input settings (8 frames, 10 s window, transcript), prompt |
| `omni_common.py` | Phase 1 data access, model loading, building the inputs for one clip, class probabilities from the next token |
| `smoke.py` | Runs a few clips per corpus and checks the model, the input format and the label scoring. Reports seconds per clip and peak GPU memory |
| `zeroshot.py` | 4.1 zero-shot scoring, all clips, `--mode avt/a/v/t` (modality-neglect test) |
| `lora.py` | 4.2 plain LoRA on the language model, 6,000 training clips per fold, 1 epoch; resumes from checkpoints |
| `reliable.py` | Phase 5 reliability-aware LoRA: modality dropout/corruption, audio/video reliability gate, cross-corpus swap consistency; `--no-aug/--no-gate/--no-swap` for ablations |
| `wise.py` | WiSE-FT: blends a trained LoRA with zero-shot by scaling LoRA weights (`--lams`, `--folds`, `--full_test`); no training |
| `requirements_omni.txt` | Packages for the separate `omni` conda environment. Never install them into `emo` or `base` |

`lora.py` options: `--balanced` (sample evenly over corpus x emotion cells; current main omni model), `--context 3`
(3 previous dialogue turns in the prompt), `--folds`. Start runs with the full `omni` env Python path, e.g.
`C:\ProgramData\Anaconda3\envs\omni\python.exe lora.py --balanced`. Status, results and the plan: see `HANDOVER.md`
at the project root; analysis scripts are in `results/phase4/`.

**Contamination:** Qwen's audio models were trained on emotion recognition data. The Qwen2.5-Omni report gives MELD accuracy 0.570, and leaderboards list that result as in-domain. So the Qwen results on MELD, and possibly on IEMOCAP, CREMA-D and RAVDESS, are flagged.

Paired comparisons on the same Qwen model are unaffected: plain LoRA vs reliability-aware LoRA, and the swap and calibration audits.
