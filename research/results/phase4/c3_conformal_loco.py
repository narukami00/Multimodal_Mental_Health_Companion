"""Gap 1: shift-robust conformal prediction, variant chosen WITHOUT looking at MELD.
  python c3_conformal_loco.py <preds_dir>
Step 1 (selection, val only): leave-one-training-corpus-out. For each training corpus c, calibrate on the other
corpora's val clips and test on c's val clips (a pseudo-unseen corpus). The variant with the best worst-held-out-corpus
coverage (ties -> smaller sets) is selected.
Step 2 (report): every variant calibrated on all val clips, tested on MELD: marginal coverage, set size, per-class
coverage (so marginal coverage cannot hide a class). Target 0.90 (alpha 0.1). Scores: LAC and APS on probs_cal."""
import os
import sys

import numpy as np
import pandas as pd

R = sys.argv[1]
A = 0.1
C = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
RUNS = {"encoder baseline": "late-ftctx-wavlm_large_clip_b16_roberta_large", "plain LoRA": "omni-q25o7b-lora-plain",
        "balanced LoRA": "omni-q25o7b-lora-balanced", "balanced+ctx3": "omni-q25o7b-lora-balanced-ctx3"}
MODES = ["pooled", "class", "worst-corpus", "class x worst-corpus"]


def qhat(s, a=A):
    n = len(s)
    return np.quantile(s, min(1, np.ceil((n + 1) * (1 - a)) / n), method="higher")


def scores(P, kind, seed=0):
    if kind == "LAC":
        return 1 - P
    rng = np.random.default_rng(seed)
    o = np.argsort(-P, 1)
    Ps = np.take_along_axis(P, o, 1)
    sc = np.cumsum(Ps, 1) - rng.random((len(P), 1)) * Ps
    S = np.empty_like(P)
    np.put_along_axis(S, o, sc, 1)
    return S


def thresholds(sv, yv, cv, mode):
    K = 7
    if mode == "pooled":
        return np.full(K, qhat(sv))
    if mode == "class":
        return np.array([qhat(sv[yv == k]) if (yv == k).sum() > 10 else qhat(sv) for k in range(K)])
    if mode == "worst-corpus":
        return np.full(K, max(qhat(sv[cv == c]) for c in np.unique(cv) if (cv == c).sum() > 10))
    return np.array([max([qhat(sv[(yv == k) & (cv == c)]) for c in np.unique(cv) if ((yv == k) & (cv == c)).sum() > 10]
                         or [qhat(sv[yv == k]) if (yv == k).sum() > 10 else qhat(sv)]) for k in range(K)])


def apply(q, St, yt):
    S = St <= q[None, :]
    hit = S[np.arange(len(yt)), yt]
    per = {C[k]: hit[yt == k].mean() for k in range(7) if (yt == k).sum() > 0}
    return hit.mean(), S.sum(1).mean(), per


sel_rows, meld_rows = [], []
for name, run in RUNS.items():
    for f in range(5):
        pv, pe = (os.path.join(R, run, f"s0_f{f}_{s}.npz") for s in ("val", "external"))
        if not (os.path.exists(pv) and os.path.exists(pe)):
            continue
        v, e = np.load(pv), np.load(pe)
        yv, cv = v["y"], v["corpus"].astype(str)
        for kind in ("LAC", "APS"):
            sv_all, se = scores(v["probs_cal"], kind), scores(e["probs_cal"], kind)
            sv = sv_all[np.arange(len(yv)), yv]
            for mode in MODES:
                for c in np.unique(cv):                         # step 1: leave one training corpus out
                    tr, te = cv != c, cv == c
                    if te.sum() < 30 or len(np.unique(cv[tr])) < 2:
                        continue
                    cov, size, per = apply(thresholds(sv[tr], yv[tr], cv[tr], mode), sv_all[te], yv[te])
                    sel_rows.append({"model": name, "fold": f, "score": kind, "mode": mode, "held_out": c,
                                     "cov": cov, "size": size, "worst_class": min(per.values())})
                cov, size, per = apply(thresholds(sv, yv, cv, mode), se, e["y"])     # step 2: MELD
                meld_rows.append({"model": name, "fold": f, "score": kind, "mode": mode, "cov": cov, "size": size,
                                  "worst_class": min(per.values()), **per})

sel, meld = pd.DataFrame(sel_rows), pd.DataFrame(meld_rows)
pd.set_option("display.width", 250)
print("=== Step 1, selection on val only: leave-one-training-corpus-out (mean over folds) ===")
g = sel.groupby(["model", "score", "mode", "held_out"])[["cov", "size"]].mean().reset_index()
s1 = g.groupby(["model", "score", "mode"]).agg(worst_heldout_cov=("cov", "min"), mean_cov=("cov", "mean"),
                                                mean_size=("size", "mean")).reset_index()
print(s1.round(3).to_string(index=False))
chosen = {}
for m, d in s1.groupby("model"):
    ok = d[d.worst_heldout_cov >= 1 - A]
    pick = (ok.sort_values("mean_size") if len(ok) else d.sort_values("worst_heldout_cov", ascending=False)).iloc[0]
    chosen[m] = (pick["score"], pick["mode"])
print("\nselected (val only, MELD never used):", chosen)

print("\n=== Step 2, MELD (unseen), calibrated on all val clips, mean over folds ===")
cols = ["cov", "size", "worst_class"] + C
t = meld.groupby(["model", "score", "mode"])[cols].mean().reset_index()
t["selected"] = [chosen.get(m) == (s, mo) for m, s, mo in zip(t.model, t.score, t["mode"])]
print(t.round(3).to_string(index=False))
out = os.path.dirname(os.path.abspath(__file__))
sel.to_csv(os.path.join(out, "c3_loco_selection.csv"), index=False)
meld.to_csv(os.path.join(out, "c3_loco_meld.csv"), index=False)
