"""WiSE-FT for the omni LoRA: blend the fine-tuned model with the zero-shot model, no new training.
For LoRA the blend is exact: weights = base + lam * (B A) * s, so lam=0 is zero-shot and lam=1 is the trained LoRA.
Uses the trained balanced-LoRA adapters (out_dir/omni/lora_balanced/f<k>/adapter.pt) and the same prompt/scoring as lora.py.

  python wise.py                      fold 0, lam 0.25 0.5 0.75 (test cut to 2000 random clips to save time)
  python wise.py --folds 0 1 2 3 4 --lams 0.5 --full_test

lam is not chosen on MELD: we report the whole curve, and fix lam=0.5 (the WiSE-FT default) for the 5-fold run.
Resumable: finished eval files are skipped. Outputs: preds/omni-q25o7b-lora-balanced-wise<lam>/s0_f<k>_<split>.npz"""
import argparse
import inspect
import json

import numpy as np

from lora import add_lora, first_tokens, score, trainable
from omni_common import P1, load_cfg, load_model, phase1_parts
import preds_io                                                     # Phase 1
from zeroshot import fit_temp, temp


def main():
    import torch
    ap = argparse.ArgumentParser()
    ap.add_argument("--folds", type=int, nargs="*", default=[0])
    ap.add_argument("--lams", type=float, nargs="*", default=[0.25, 0.5, 0.75])
    ap.add_argument("--src", default="balanced", help="which trained LoRA run to blend (lora_<src>)")
    ap.add_argument("--test_clips", type=int, default=2000)
    ap.add_argument("--full_test", action="store_true")
    a = ap.parse_args()
    cfg = load_cfg()
    lc = cfg["om"]["lora"]
    df = P1.table(cfg)
    df = df[df["has_audio"] | df["has_video"] | df["has_text"]]
    sid = df["sample_id"].astype(str)
    p1 = phase1_parts(cfg)
    for f in a.folds:
        ad = cfg["out"] / "omni" / f"lora_{a.src}" / f"f{f}" / "adapter.pt"
        if not ad.exists():
            raise SystemExit(f"trained adapter not found: {ad}")
    model, proc = load_model(cfg)
    keep = "logits_to_keep" in inspect.signature(model.forward).parameters
    tok7 = first_tokens(proc, cfg["classes"])
    model = add_lora(model, lc)
    names = set(trainable(model))
    for f in a.folds:
        sd = torch.load(cfg["out"] / "omni" / f"lora_{a.src}" / f"f{f}" / "adapter.pt")
        if set(sd) != names:
            raise SystemExit(f"adapter keys do not match the model: {len(set(sd) ^ names)} differ")
        va = df[sid.isin(p1[f]["val"])]
        va = va.sample(min(lc["val_clips"], len(va)), random_state=f)  # the same 1500 val clips as lora.py
        te = df[sid.isin(p1[f]["test"])]
        if not a.full_test:
            te = te.sample(min(a.test_clips, len(te)), random_state=0)
        parts = {"val": va, "test": te, "external": df[sid.isin(p1[f]["external"])]}
        for lam in a.lams:
            run = f"omni-q25o7b-lora-{a.src}-wise{lam:g}"
            if (preds_io.run_dir(cfg, run) / f"s0_f{f}_external.npz").exists():
                print(f"{run} fold {f}: already done", flush=True)
                continue
            model.load_state_dict({k: v * lam if "lora_B" in k else v for k, v in sd.items()}, strict=False)
            wd = cfg["out"] / "omni" / f"wise_{a.src}" / f"f{f}_lam{lam:g}"
            wd.mkdir(parents=True, exist_ok=True)
            print(f"{run} fold {f}: lam {lam}, val {len(va)}, test {len(te)}, MELD {len(parts['external'])}", flush=True)
            P = {s: score(model, proc, cfg, [r for _, r in d.iterrows()], tok7, keep, wd / f"eval_{s}.npz", f, s)
                 for s, d in parts.items()}
            T = fit_temp(P["val"], va["y"].to_numpy())
            for s, d in parts.items():
                preds_io.save(cfg, run, 0, f, s, d, P[s], temp(P[s], T))
            acc = {s: round(float((P[s].argmax(1) == parts[s]["y"].to_numpy()).mean()), 3) for s in P}
            print(f"{run} fold {f} done: T={T:.2f}  accuracy {json.dumps(acc)}", flush=True)
            preds_io.write_meta(cfg, run, {
                "run": run, "kind": "fusion", "extra": "omni_lora_wise", "modalities": ["audio", "video", "text"],
                "encoders": {m: "qwen2.5-omni-7b" for m in ("audio", "video", "text")}, "set": None, "fusion": "omni",
                "head": "lora-firsttoken", "loss": "ce", "wise_lambda": lam, "wise_src": f"lora_{a.src}",
                "test_subset": None if a.full_test else a.test_clips, "loco": None, "train_frac": None,
                "split_mode": cfg["split"]["mode"], "folds": [f], "contaminated_on": ["meld"], "lora": lc})


if __name__ == "__main__":
    main()
