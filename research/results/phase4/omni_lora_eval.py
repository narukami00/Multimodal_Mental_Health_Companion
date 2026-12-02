"""Phase 4.2: plain LoRA Qwen2.5-Omni vs zero-shot omni vs the locked encoder baseline (late-ftctx), same folds.
  python omni_lora_eval.py <preds_dir>
Every model on the same clips per fold (ids present in all three). Calibration: each model's own probs_cal (LoRA: T on
its 1,500-clip val subset; zero-shot: T refitted on the baseline's val ids; baseline: as saved). Conformal: LAC,
alpha 0.1, calibrated on that model's val set. Writes omni_lora*.csv and prints the tables."""
import os
import sys
import warnings

import numpy as np
import pandas as pd
from scipy.stats import wilcoxon
from sklearn.metrics import balanced_accuracy_score, confusion_matrix, f1_score

warnings.filterwarnings("ignore")
R = sys.argv[1]
OUT = os.path.dirname(os.path.abspath(__file__))
C = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
BASE, ZS, LORA = "late-ftctx-wavlm_large_clip_b16_roberta_large", "omni-q25o7b-zs-avt", "omni-q25o7b-lora-plain"
NAMES = {BASE: "baseline late-ftctx", ZS: "omni zero-shot", LORA: "omni plain LoRA", "avg": "avg(LoRA, baseline)"}


def npz(run, f, sp):
    return dict(np.load(os.path.join(R, run, f"s0_f{f}_{sp}.npz")))


def temp(P, T):
    z = np.log(np.clip(P, 1e-12, 1)) / T
    z = np.exp(z - z.max(1, keepdims=True))
    return z / z.sum(1, keepdims=True)


def fit_temp(P, y):
    Ts = np.exp(np.linspace(np.log(0.1), np.log(10), 300))
    return Ts[np.argmin([-np.log(temp(P, t)[np.arange(len(y)), y] + 1e-12).mean() for t in Ts])]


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


ZSM = {}
for f in range(5):
    for sp in ("val", "test", "external"):
        d = npz(ZS, f, sp)
        ZSM.update(zip(d["ids"].astype(str), d["probs"]))

rows, pc, keep = [], [], {"test": [], "external": []}
for f in range(5):
    data = {}
    for sp in ("val", "test", "external"):
        b, l = npz(BASE, f, sp), npz(LORA, f, sp)
        bi, li = b["ids"].astype(str), l["ids"].astype(str)
        ids = [i for i in li if i in set(bi) and i in ZSM]               # LoRA val is a 1,500-clip subset
        pb, pl = {i: k for k, i in enumerate(bi)}, {i: k for k, i in enumerate(li)}
        ib, il = [pb[i] for i in ids], [pl[i] for i in ids]
        data[sp] = {"y": b["y"][ib], "corpus": b["corpus"][ib].astype(str),
                    BASE: (b["probs"][ib], b["probs_cal"][ib]), LORA: (l["probs"][il], l["probs_cal"][il]),
                    ZS: np.stack([ZSM[i] for i in ids])}
    T = fit_temp(data["val"][ZS], data["val"]["y"])                     # zero-shot recalibrated on this val subset
    for sp in data:
        z = data[sp][ZS]
        data[sp][ZS] = (z, temp(z, T))
        e = (data[sp][LORA][1] + data[sp][BASE][1]) / 2
        data[sp]["avg"] = (e, e)
    for sp in ("test", "external"):
        y, corp = data[sp]["y"], data[sp]["corpus"]
        for run in (BASE, ZS, LORA, "avg"):
            P, Pc = data[sp][run]
            yh = P.argmax(1)
            cov, size = conformal(data["val"][run][1], data["val"]["y"], Pc, y)
            rows.append({"split": "test" if sp == "test" else "MELD", "model": NAMES[run], "fold": f, "n": len(y),
                         "macro_f1": f1_score(y, yh, average="macro", labels=range(7), zero_division=0),
                         "uar": balanced_accuracy_score(y, yh), "acc": (yh == y).mean(),
                         "wf1": f1_score(y, yh, average="weighted", zero_division=0),
                         "ece_raw": ece(P, y), "ece_cal": ece(Pc, y), "cov90": cov, "set_size": size,
                         "neutral_pred": (yh == 0).mean()})
            if sp == "test":
                for c in np.unique(corp):
                    m = corp == c
                    pc.append({"model": NAMES[run], "corpus": c, "fold": f,
                               "macro_f1": f1_score(y[m], yh[m], average="macro", zero_division=0),
                               "uar": balanced_accuracy_score(y[m], yh[m])})
            keep[sp].append((run, f, y, yh))

pd.set_option("display.width", 250)
df, pcd = pd.DataFrame(rows), pd.DataFrame(pc)
order = [NAMES[k] for k in (BASE, ZS, LORA, "avg")]
cols = ["n", "macro_f1", "uar", "acc", "wf1", "ece_raw", "ece_cal", "cov90", "set_size", "neutral_pred"]
for s in ("test", "MELD"):
    print(f"\n=== {s} (mean over 5 folds; ± = std of macro-F1 / UAR) ===")
    g = df[df.split == s].groupby("model")
    t = g[cols].mean().reindex(order)
    t["mf1_sd"], t["uar_sd"] = g.macro_f1.std().reindex(order), g.uar.std().reindex(order)
    print(t.round(3).to_string())
    a = df[(df.split == s) & (df.model == NAMES[LORA])].sort_values("fold")
    for other in (NAMES[BASE], NAMES[ZS]):
        b = df[(df.split == s) & (df.model == other)].sort_values("fold")
        for m in ("macro_f1", "uar"):
            d = a[m].values - b[m].values
            print(f"  LoRA - {other:20s} {m:8s} per fold {np.round(d, 3)}  mean {d.mean():+.3f}  "
                  f"wins {int((d > 0).sum())}/5  wilcoxon p={wilcoxon(d).pvalue if np.any(d) else 1:.3f}")
print("\n=== test per corpus (macro-F1 | UAR) ===")
print(pcd.groupby(["corpus", "model"])[["macro_f1", "uar"]].mean().unstack("corpus").reindex(order).round(3).to_string())
for sp in ("test", "external"):
    print(f"\n=== {'test' if sp == 'test' else 'MELD (fold 0 models)'}: prediction share and recall per class ===")
    for run in (BASE, ZS, LORA):
        items = [k for k in keep[sp] if k[0] == run and (sp == "test" or k[1] == 0)]
        y = np.concatenate([k[2] for k in items])
        yh = np.concatenate([k[3] for k in items])
        rec = np.diag(confusion_matrix(y, yh, labels=range(7))) / np.maximum(np.bincount(y, minlength=7), 1)
        sh = np.bincount(yh, minlength=7) / len(yh)
        if run == BASE:
            print(f"  {'true share':22s}", " ".join(f"{c[:4]}={v:.2f}" for c, v in zip(C, np.bincount(y, minlength=7) / len(y))))
        print(f"  {NAMES[run] + ' pred':22s}", " ".join(f"{c[:4]}={v:.2f}" for c, v in zip(C, sh)))
        print(f"  {NAMES[run] + ' recall':22s}", " ".join(f"{c[:4]}={v:.2f}" for c, v in zip(C, rec)))
df.to_csv(os.path.join(OUT, "omni_lora_vs.csv"), index=False)
pcd.to_csv(os.path.join(OUT, "omni_lora_percorpus.csv"), index=False)
