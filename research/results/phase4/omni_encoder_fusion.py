"""Omni + encoder late fusion, corpus-blind. One weight w (prob = w*omni + (1-w)*encoder, calibrated probs)
chosen on in-domain val macro-F1 only (MELD never used to choose). Optional label-free '-MELD batch' correction
(divide by the mean MELD prediction). Reports test and MELD, mean over folds.
  python omni_encoder_fusion.py <preds_dir> [omni_run ...]"""
import os
import sys

import numpy as np
import pandas as pd
from sklearn.metrics import balanced_accuracy_score, f1_score

R = sys.argv[1]
ENC = "late-ftctx-wavlm_large_clip_b16_roberta_large"
OMNI = sys.argv[2:] or ["omni-q25o7b-zs-avt", "omni-q25o7b-lora-plain", "omni-q25o7b-lora-balanced"]
WS = np.round(np.arange(0, 1.01, 0.1), 2)


def load(run, f, sp):
    p = os.path.join(R, run, f"s0_f{f}_{sp}.npz")
    return dict(np.load(p)) if os.path.exists(p) else None


def align(a, b):
    ib = {k: i for i, k in enumerate(b["ids"])}
    ia = [i for i, k in enumerate(a["ids"]) if k in ib]
    return a["probs_cal"][ia], b["probs_cal"][[ib[a["ids"][i]] for i in ia]], a["y"][ia]


def m(P, y):
    yh = P.argmax(1)
    return {"macro_f1": f1_score(y, yh, average="macro", labels=range(7), zero_division=0),
            "uar": balanced_accuracy_score(y, yh), "acc": (yh == y).mean(),
            "wf1": f1_score(y, yh, average="weighted", zero_division=0)}


rows = []
for run in OMNI:
    for f in range(5):
        d = {s: (load(run, f, s), load(ENC, f, s)) for s in ("val", "test", "external")}
        if any(o is None or e is None for o, e in d.values()):
            continue
        A = {s: align(*d[s]) for s in d}
        w = max(WS, key=lambda w: m(w * A["val"][0] + (1 - w) * A["val"][1], A["val"][2])["macro_f1"])
        for name, ww in (("encoder only", 0.0), ("omni only", 1.0), ("fusion (w on val)", w)):
            for corr in ("raw", "-MELD batch"):
                for s in ("test", "external"):
                    P = ww * A[s][0] + (1 - ww) * A[s][1]
                    if corr != "raw":
                        if s == "test":
                            continue
                        P = P / P.mean(0)
                    rows.append({"omni": run.replace("omni-q25o7b-", ""), "fold": f, "model": name, "w": ww,
                                 "corr": corr, "split": s, **m(P, A[s][2])})
df = pd.DataFrame(rows)
pd.set_option("display.width", 200)
t = df.groupby(["omni", "model", "corr", "split"])[["w", "macro_f1", "uar", "acc", "wf1"]].mean()
t["folds"] = df.groupby(["omni", "model", "corr", "split"]).fold.nunique()
print(t.round(3).to_string())
out = os.path.dirname(os.path.abspath(__file__))
df.to_csv(os.path.join(out, "omni_encoder_fusion.csv"), index=False)
