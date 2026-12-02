"""Fold-0 comparison of every omni LoRA variant against plain LoRA and the encoder baseline, on the same clips.
  python omni_fold0_variants.py <preds_dir> [fold]
Metrics: macro-F1, UAR, accuracy, weighted F1, ECE (each run's own probs_cal), conformal LAC (alpha 0.1) calibrated on
the shared val clips pooled and per worst training corpus, MELD prediction shares, test UAR per corpus."""
import os
import sys
import warnings

import numpy as np
import pandas as pd
from sklearn.metrics import balanced_accuracy_score, f1_score

warnings.filterwarnings("ignore")
R = sys.argv[1]
F = int(sys.argv[2]) if len(sys.argv) > 2 else 0
C = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
RUNS = {"baseline (encoders)": "late-ftctx-wavlm_large_clip_b16_roberta_large", "plain LoRA": "omni-q25o7b-lora-plain",
        "reliable (full)": "omni-q25o7b-lora-reliable", "reliable no-swap": "omni-q25o7b-lora-reliable-noswap",
        "balanced LoRA": "omni-q25o7b-lora-balanced"}


def ece(P, y, b=15):
    c, ok, e = P.max(1), P.argmax(1) == y, 0.0
    edges = np.linspace(0, 1, b + 1)
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (c > lo) & (c <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - c[m].mean())
    return e


def qhat(s, a=0.1):
    n = len(s)
    return np.quantile(s, min(1, np.ceil((n + 1) * (1 - a)) / n), method="higher")


def conf(v, t, worst):
    sv = 1 - v["probs_cal"][np.arange(len(v["y"])), v["y"]]
    q = max(qhat(sv[v["corpus"] == c]) for c in np.unique(v["corpus"])) if worst else qhat(sv)
    S = (1 - t["probs_cal"]) <= q
    return S[np.arange(len(t["y"])), t["y"]].mean(), S.sum(1).mean()


L = {k: {sp: dict(np.load(os.path.join(R, r, f"s0_f{F}_{sp}.npz"))) for sp in ("val", "test", "external")}
     for k, r in RUNS.items() if os.path.exists(os.path.join(R, r, f"s0_f{F}_external.npz"))}
for sp in ("val", "test", "external"):                              # same clips for every run
    ids = sorted(set.intersection(*[set(d[sp]["ids"].astype(str)) for d in L.values()]))
    for k, d in L.items():
        pos = {s: i for i, s in enumerate(d[sp]["ids"].astype(str))}
        ix = [pos[s] for s in ids]
        d[sp] = {key: d[sp][key][ix] for key in ("ids", "y", "corpus", "probs", "probs_cal")}
rows, shares, pc = [], [], []
for k, d in L.items():
    for sp, name in (("test", "test"), ("external", "MELD")):
        t = d[sp]
        y, yh = t["y"], t["probs"].argmax(1)
        c1, s1 = conf(d["val"], t, False)
        c2, s2 = conf(d["val"], t, True)
        rows.append({"split": name, "model": k, "n": len(y),
                     "macro_f1": f1_score(y, yh, average="macro", labels=range(7), zero_division=0),
                     "uar": balanced_accuracy_score(y, yh), "acc": (yh == y).mean(),
                     "wf1": f1_score(y, yh, average="weighted", zero_division=0), "ece_cal": ece(t["probs_cal"], y),
                     "cov": c1, "set": s1, "cov_worstcorpus": c2, "set_worstcorpus": s2})
        if sp == "external":
            shares.append({"model": k, **{c: (yh == i).mean() for i, c in enumerate(C)}})
        else:
            for c in np.unique(t["corpus"]):
                m = t["corpus"] == c
                pc.append({"model": k, "corpus": c, "uar": balanced_accuracy_score(y[m], yh[m])})
pd.set_option("display.width", 250)
df = pd.DataFrame(rows)
for s in ("test", "MELD"):
    print(f"\n=== fold {F}, {s} (same clips for all runs) ===")
    print(df[df.split == s].drop(columns="split").set_index("model").round(3).to_string())
print("\n=== test UAR per corpus ===")
print(pd.DataFrame(pc).pivot(index="model", columns="corpus", values="uar").reindex(list(L)).round(3).to_string())
yt = next(iter(L.values()))["external"]["y"]
print("\n=== MELD prediction share ===")
print(f"  {'true':20s}", " ".join(f"{c[:4]} {v:.2f}" for c, v in zip(C, np.bincount(yt, minlength=7) / len(yt))))
for r in shares:
    print(f"  {r['model']:20s}", " ".join(f"{c[:4]} {r[c]:.2f}" for c in C))
df.to_csv(os.path.join(os.path.dirname(os.path.abspath(__file__)), f"omni_fold{F}_variants.csv"), index=False)
