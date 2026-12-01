"""Gap 2: how much of the MELD drop is the class prior? For each run and fold, MELD scores under
  raw            the model's own probabilities
  -src prior     divided by the model's mean prediction on in-domain val (removes the learned prior; label-free)
  -MELD batch    divided by the model's mean prediction on MELD itself (label-free, uses unlabelled MELD)
  oracle prior   src prior removed, then multiplied by the TRUE MELD class prior (upper bound for any prior fix)
  python prior_decomposition.py <preds_dir>"""
import os
import sys

import numpy as np
import pandas as pd
from sklearn.metrics import balanced_accuracy_score, f1_score

R = sys.argv[1]
RUNS = {"encoder baseline": "late-ftctx-wavlm_large_clip_b16_roberta_large", "zero-shot avt": "omni-q25o7b-zs-avt",
        "plain LoRA": "omni-q25o7b-lora-plain", "balanced LoRA": "omni-q25o7b-lora-balanced", "balanced+ctx3": "omni-q25o7b-lora-balanced-ctx3",
        "reliable LoRA": "omni-q25o7b-lora-reliable", "reliable no-swap": "omni-q25o7b-lora-reliable-noswap"}


def load(run, f, sp):
    p = os.path.join(R, run, f"s0_f{f}_{sp}.npz")
    return dict(np.load(p)) if os.path.exists(p) else None


def metrics(P, y):
    yh = P.argmax(1)
    return {"uar": balanced_accuracy_score(y, yh), "macro_f1": f1_score(y, yh, average="macro", labels=range(7), zero_division=0),
            "acc": (yh == y).mean(), "wf1": f1_score(y, yh, average="weighted", zero_division=0),
            "neutral_share": (yh == 0).mean()}


rows = []
for name, run in RUNS.items():
    for f in range(5):
        v, e = load(run, f, "val"), load(run, f, "external")
        if v is None or e is None:
            continue
        P, y = e["probs"].astype(np.float64), e["y"]
        src = v["probs"].mean(0)
        tgt_true = np.bincount(y, minlength=7) / len(y)
        variants = {"raw": P, "-src prior": P / src, "-MELD batch": P / P.mean(0),
                    "oracle prior": P / src * tgt_true}
        for k, Q in variants.items():
            rows.append({"model": name, "fold": f, "variant": k, **metrics(Q / Q.sum(1, keepdims=True), y)})
df = pd.DataFrame(rows)
order = ["raw", "-src prior", "-MELD batch", "oracle prior"]
pd.set_option("display.width", 200)
for m in ("uar", "macro_f1", "acc", "neutral_share"):
    t = df.groupby(["model", "variant"])[m].mean().unstack("variant")[order]
    t["folds"] = df.groupby("model").fold.nunique() if False else df[df.variant == "raw"].groupby("model").fold.nunique()
    print(f"\n=== MELD {m} (mean over folds) ===")
    print(t.reindex([k for k in RUNS if k in t.index]).round(3).to_string())
df.to_csv(os.path.join(os.path.dirname(os.path.abspath(__file__)), "prior_decomposition.csv"), index=False)
