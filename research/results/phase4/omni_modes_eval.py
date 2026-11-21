"""Phase 4.1b: modality-neglect analysis of zero-shot Qwen2.5-Omni (modes a, v, t, avt) vs the Phase 1-3 encoders.
  python omni_modes_eval.py <preds_dir>      (folder holding the omni-q25o7b-zs-* and baseline run folders)
Writes omni_modes.csv, omni_modes_percorpus.csv, omni_modes_reliance.csv next to this script."""
import os
import sys
import warnings

warnings.filterwarnings("ignore")

import numpy as np
import pandas as pd
from sklearn.metrics import balanced_accuracy_score, f1_score

R = sys.argv[1]
OUT = os.path.dirname(os.path.abspath(__file__))
C = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
RUNS = {"omni avt": "omni-q25o7b-zs-avt", "omni a": "omni-q25o7b-zs-a", "omni v": "omni-q25o7b-zs-v",
        "omni t": "omni-q25o7b-zs-t", "enc audio (ft WavLM)": "ft-audio-wavlm_large-mlp-ce",
        "enc video (ft CLIP)": "ft-video-clip_b16-mlp-ce", "enc text (RoBERTa ctx3)": "uni-text-roberta_large@ctx3-mlp-ce",
        "enc late-ftctx (baseline)": "late-ftctx-wavlm_large_clip_b16_roberta_large"}
SPL = {"test": "test", "external": "MELD"}


BASE = RUNS["enc late-ftctx (baseline)"]
OMNI = {}                                                            # run -> {clip id: raw probs} (zero-shot: fold-free)


def omni_scores(run):
    if run not in OMNI:
        m = {}
        for f in range(5):
            for sp in ("val", "test", "external"):
                d = np.load(os.path.join(R, run, f"s0_f{f}_{sp}.npz"))
                m.update(zip(d["ids"].astype(str), d["probs"]))
        OMNI[run] = m
    return OMNI[run]


def temp(P, T):
    z = np.log(np.clip(P, 1e-12, 1)) / T
    z = np.exp(z - z.max(1, keepdims=True))
    return z / z.sum(1, keepdims=True)


def fit_temp(P, y):
    Ts = np.exp(np.linspace(np.log(0.1), np.log(10), 300))
    return Ts[np.argmin([-np.log(temp(P, t)[np.arange(len(y)), y] + 1e-12).mean() for t in Ts])]


def load(run, f, sp):
    """Encoder runs as saved. Omni runs re-cut onto the baseline's fold ids (the avt run was saved with folds from a
    newer scikit-learn) and recalibrated with a temperature fitted on that fold's baseline val ids."""
    if not run.startswith("omni"):
        d = np.load(os.path.join(R, run, f"s0_f{f}_{sp}.npz"))
        return pd.DataFrame({"id": d["ids"].astype(str), "y": d["y"], "corpus": d["corpus"].astype(str),
                             "pred": d["probs"].argmax(1), "conf": d["probs_cal"].max(1)})
    m = omni_scores(run)
    out = {}
    for s in ("val", sp):
        b = np.load(os.path.join(R, BASE, f"s0_f{f}_{s}.npz"))
        ids = b["ids"].astype(str)
        k = np.array([i in m for i in ids])
        out[s] = (ids[k], b["y"][k], b["corpus"][k].astype(str), np.stack([m[i] for i in ids[k]]))
    T = fit_temp(out["val"][3], out["val"][1])
    ids, y, c, P = out[sp]
    return pd.DataFrame({"id": ids, "y": y, "corpus": c, "pred": P.argmax(1), "conf": temp(P, T).max(1)})


def ece(conf, ok, b=15):
    e, edges = 0.0, np.linspace(0, 1, b + 1)
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (conf > lo) & (conf <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return e


def metr(d):
    y, p = d.y.to_numpy(), d.pred.to_numpy()
    return {"n": len(d), "macro_f1": f1_score(y, p, average="macro", labels=range(7), zero_division=0),
            "uar": balanced_accuracy_score(y, p), "acc": (y == p).mean(), "wf1": f1_score(y, p, average="weighted", zero_division=0),
            "ece_cal": ece(d.conf.to_numpy(), y == p), "neutral_pred_share": (p == 0).mean(), "neutral_true_share": (y == 0).mean()}


rows, pc, rel, shares = [], [], [], []
for f in range(5):
    for sp in SPL:
        D = {k: load(v, f, sp) for k, v in RUNS.items()}
        D = {k: v for k, v in D.items() if v is not None}
        for k, d in D.items():                                       # each run on its own coverage
            rows.append({"split": SPL[sp], "model": k, "fold": f, **metr(d)})
        corpora = sorted(D["omni avt"].corpus.unique())
        for c in corpora:                                            # same clips for every run covering this corpus
            sub = {k: d[d.corpus == c].set_index("id") for k, d in D.items()}
            nmax = max(len(s) for s in sub.values())
            sub = {k: s for k, s in sub.items() if len(s) >= 0.9 * nmax}
            ids = sorted(set.intersection(*[set(s.index) for s in sub.values()]))
            for k, s in sub.items():
                m = metr(s.loc[ids])
                pc.append({"split": SPL[sp], "corpus": c, "model": k, "fold": f, **m})
                if f == 0:
                    shares.append({"split": SPL[sp], "corpus": c, "model": k,
                                   **{cl: (s.loc[ids].pred == i).mean() for i, cl in enumerate(C)}})
        # which single modality does avt follow? clips scored in all of a, v, t and avt
        o = {k: D[k].set_index("id") for k in ("omni avt", "omni a", "omni v", "omni t")}
        ids = sorted(set.intersection(*[set(s.index) for s in o.values()]))
        y = o["omni avt"].loc[ids].y.to_numpy()
        P = {k: o[k].loc[ids].pred.to_numpy() for k in o}
        corp = o["omni avt"].loc[ids].corpus.to_numpy()
        for c in ["all"] + sorted(set(corp)):
            m = np.ones(len(y), bool) if c == "all" else corp == c
            av, a, v, t, yy = P["omni avt"][m], P["omni a"][m], P["omni v"][m], P["omni t"][m], y[m]
            dis = (a != v) | (a != t) | (v != t)
            anyright = (a == yy) | (v == yy) | (t == yy)
            rel.append({"split": SPL[sp], "corpus": c, "fold": f, "n": int(m.sum()),
                        "avt=a": (av == a).mean(), "avt=v": (av == v).mean(), "avt=t": (av == t).mean(),
                        "singles_disagree": dis.mean(),
                        "when_disagree avt=a": (av == a)[dis].mean(), "avt=v|dis": (av == v)[dis].mean(), "avt=t|dis": (av == t)[dis].mean(),
                        "acc avt": (av == yy).mean(), "acc a": (a == yy).mean(), "acc v": (v == yy).mean(), "acc t": (t == yy).mean(),
                        "oracle(a,v,t)": anyright.mean(),
                        "some single right, avt wrong": (anyright & (av != yy)).mean(),
                        "avt right, all singles wrong": (~anyright & (av == yy)).mean()})

pd.set_option("display.width", 250); pd.set_option("display.max_columns", 30)
df, pcd, rd, sh = pd.DataFrame(rows), pd.DataFrame(pc), pd.DataFrame(rel), pd.DataFrame(shares)
cols = ["n", "macro_f1", "uar", "acc", "wf1", "ece_cal", "neutral_pred_share", "neutral_true_share"]
order = list(RUNS)
for s in SPL.values():
    print(f"\n=== {s}: each model on its own clips (mean over 5 folds) ===")
    t = df[df.split == s].groupby("model")[cols].mean().reindex(order).dropna(how="all")
    print(t.round(3).to_string())
    print(f"\n--- {s}: per corpus, same clips for all models covering it (UAR | macro-F1) ---")
    g = pcd[pcd.split == s].groupby(["corpus", "model"])[["uar", "macro_f1", "n"]].mean()
    print(g.unstack("corpus").reindex(order).dropna(how="all").round(3).to_string())
    print(f"\n--- {s}: which modality does avt follow (clips with a, v and t) ---")
    print(rd[rd.split == s].drop(columns="fold").groupby("corpus").mean(numeric_only=True).round(3).T.to_string())
print("\n--- prediction shares (fold 0) for the omni modes ---")
print(sh[sh.model.str.startswith("omni")].round(2).to_string(index=False))
df.to_csv(os.path.join(OUT, "omni_modes.csv"), index=False)
pcd.to_csv(os.path.join(OUT, "omni_modes_percorpus.csv"), index=False)
rd.to_csv(os.path.join(OUT, "omni_modes_reliance.csv"), index=False)
sh.to_csv(os.path.join(OUT, "omni_modes_shares.csv"), index=False)
