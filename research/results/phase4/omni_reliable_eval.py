"""Phase 5: reliability-aware LoRA vs plain LoRA vs the encoder baseline, paired by fold (only folds finished in both).
  python omni_reliable_eval.py <preds_dir> [reliable run name]
Same clips per fold for all three. Each model's own probs_cal; conformal LAC alpha 0.1 calibrated on the shared val
clips (the 1,500-clip val subset is the same for both LoRA runs). Also: what the per-clip gates track."""
import os
import sys
import warnings

import numpy as np
import pandas as pd
from sklearn.metrics import balanced_accuracy_score, f1_score

warnings.filterwarnings("ignore")
R = sys.argv[1]
REL = sys.argv[2] if len(sys.argv) > 2 else "omni-q25o7b-lora-reliable"
OUT = os.path.dirname(os.path.abspath(__file__))
C = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
BASE, PLAIN = "late-ftctx-wavlm_large_clip_b16_roberta_large", "omni-q25o7b-lora-plain"
NAMES = {BASE: "baseline", PLAIN: "plain LoRA", REL: REL.replace("omni-q25o7b-lora-", "")}


def npz(run, f, sp):
    p = os.path.join(R, run, f"s0_f{f}_{sp}.npz")
    return dict(np.load(p)) if os.path.exists(p) else None


def ece(P, y, b=15):
    c, ok, e = P.max(1), P.argmax(1) == y, 0.0
    edges = np.linspace(0, 1, b + 1)
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (c > lo) & (c <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - c[m].mean())
    return e


def conformal(Pv, yv, P, y, a=0.1):
    s = 1 - Pv[np.arange(len(yv)), yv]
    n = len(s)
    q = np.quantile(s, min(1, np.ceil((n + 1) * (1 - a)) / n), method="higher")
    S = P >= 1 - q
    return S[np.arange(len(y)), y].mean(), S.sum(1).mean()


folds = [f for f in range(5) if npz(REL, f, "external") is not None and npz(PLAIN, f, "external") is not None]
print(f"{REL}: paired folds {folds}")
rows, pc, shares, gates = [], [], [], []
for f in folds:
    D = {sp: {r: npz(r, f, sp) for r in (BASE, PLAIN, REL)} for sp in ("val", "test", "external")}
    al = {}
    for sp, d in D.items():
        ids = set(d[PLAIN]["ids"].astype(str)) & set(d[REL]["ids"].astype(str)) & set(d[BASE]["ids"].astype(str))
        ids = sorted(ids)
        al[sp] = {}
        for r, z in d.items():
            pos = {s: i for i, s in enumerate(z["ids"].astype(str))}
            k = [pos[s] for s in ids]
            al[sp][r] = {key: z[key][k] for key in ("y", "corpus", "probs", "probs_cal") + (("gates",) if "gates" in z else ())}
    for sp in ("test", "external"):
        for r in (BASE, PLAIN, REL):
            z, v = al[sp][r], al["val"][r]
            y, P, Pc = z["y"], z["probs"], z["probs_cal"]
            yh = P.argmax(1)
            cov, size = conformal(v["probs_cal"], v["y"], Pc, y)
            rows.append({"split": "test" if sp == "test" else "MELD", "model": NAMES[r], "fold": f, "n": len(y),
                         "macro_f1": f1_score(y, yh, average="macro", labels=range(7), zero_division=0),
                         "uar": balanced_accuracy_score(y, yh), "acc": (yh == y).mean(),
                         "wf1": f1_score(y, yh, average="weighted", zero_division=0),
                         "ece_cal": ece(Pc, y), "cov90": cov, "set_size": size})
            shares.append({"split": sp, "model": NAMES[r], "fold": f, **{c: (yh == i).mean() for i, c in enumerate(C)}})
            if sp == "test":
                for c in np.unique(z["corpus"]):
                    m = z["corpus"] == c
                    pc.append({"model": NAMES[r], "corpus": c, "fold": f, "uar": balanced_accuracy_score(y[m], yh[m]),
                               "macro_f1": f1_score(y[m], yh[m], average="macro", zero_division=0)})
        z = al[sp][REL]
        if "gates" in z:
            ok = z["probs"].argmax(1) == z["y"]
            for c in np.unique(z["corpus"]):
                m = z["corpus"] == c
                g = z["gates"][m]
                gates.append({"fold": f, "split": sp, "corpus": c, "n": int(m.sum()),
                              "gate_audio": np.nanmean(g[:, 0]), "gate_video": np.nanmean(g[:, 1]) if np.isfinite(g[:, 1]).any() else np.nan,
                              "gate_audio_when_right": np.nanmean(g[ok[m], 0]), "gate_audio_when_wrong": np.nanmean(g[~ok[m], 0])})

pd.set_option("display.width", 250)
df, pcd, sh, gd = pd.DataFrame(rows), pd.DataFrame(pc), pd.DataFrame(shares), pd.DataFrame(gates)
order = [NAMES[r] for r in (BASE, PLAIN, REL)]
for s in ("test", "MELD"):
    print(f"\n=== {s}: mean over folds {folds} ===")
    print(df[df.split == s].groupby("model")[["n", "macro_f1", "uar", "acc", "wf1", "ece_cal", "cov90", "set_size"]]
          .mean().reindex(order).round(3).to_string())
    a = df[(df.split == s) & (df.model == NAMES[REL])].sort_values("fold")
    b = df[(df.split == s) & (df.model == NAMES[PLAIN])].sort_values("fold")
    for m in ("macro_f1", "uar", "wf1", "ece_cal", "cov90"):
        d = a[m].values - b[m].values
        print(f"  {NAMES[REL]} - plain  {m:8s} per fold {np.round(d, 3)}  mean {d.mean():+.3f}")
print("\n=== test per corpus, UAR ===")
print(pcd.groupby(["corpus", "model"]).uar.mean().unstack("corpus").reindex(order).round(3).to_string())
print("\n=== prediction share (mean over folds); MELD true: neut .48 happ .15 sad .08 angr .13 fear .02 disg .03 surp .11 ===")
print(sh.groupby(["split", "model"])[C].mean().round(2).to_string())
if len(gd):
    print("\n=== gates (reliable run): mean per corpus ===")
    print(gd.groupby(["fold", "split", "corpus"])[["n", "gate_audio", "gate_video", "gate_audio_when_right",
                                                    "gate_audio_when_wrong"]].mean().round(3).to_string())
tag = NAMES[REL]
df.to_csv(os.path.join(OUT, f"omni_{tag}_vs_plain.csv"), index=False)
gd.to_csv(os.path.join(OUT, f"omni_{tag}_gates.csv"), index=False)
