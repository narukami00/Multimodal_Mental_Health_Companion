"""Silent-face study (face consult memo, sections 3-5): how does the face behave when the person is NOT speaking, and does a
label-agnostic personal neutral baseline stop resting faces from being read as sad/angry?

build    : cut every clip's per-frame face features (cache_faces_v2, 5 fps) into 2 s windows with a 1 s hop; a window is kept
           if >= 3 usable frames and >= 50% of its frames are usable.  speech_frac = share of the window the Silero VAD calls
           speech (p > 0.5).  Conditions: silent (speech_frac <= 0.10), speaking (>= 0.60), mixed (between; excluded from the
           contrast).  Features per window (1400-d, as for clips): B0 logits mean+std, blendshapes mean+std, B0 embedding mean.
           Labels are INHERITED from the clip (weak for silent windows: the expression may not be held) - report n and treat as
           a weak-label test.   -> probe_cache/windows/{X.npy (fp16), meta.csv}
analyse  : per-corpus z-scored windows; classifier = class-balanced softmax regression (GPU) trained on TRAIN windows of all
           corpora (speaking + silent + mixed), scored on VAL windows (test is never read here), per corpus x condition:
           macro-F1 with 95% CI (bootstrap over persons) and the NEUTRAL FALSE-ALARM RATE (share of neutral-labelled windows
           predicted non-neutral with confidence >= 0.5).  Baseline conditions (input = [x, x - b]):
             none    : x only
             median  : b = median of that PERSON's windows in the same split (label-free, deployable after a few minutes of use)
             oracle  : b = mean of that person's neutral-labelled windows (uses labels; upper bound)
           -> fusion_full/silent_results.csv.  Persons: CREMA-D/RAVDESS actor, MOSEI video, IEMOCAP speaker.
Run (venv): emb/Scripts/python silent_windows.py build ; emb/Scripts/python silent_windows.py analyse
"""
import glob
import sys
import time

import numpy as np
import pandas as pd
import torch
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE
from fusion_data import CLASSES7, manifest

FACE, VAD, WIN = CACHE / "face_v2" / "full", CACHE / "vad", CACHE / "windows"
OUT = CACHE / "fusion_full"
CORPORA = ["cremad", "ravdess", "iemocap", "mosei"]
EMO = ["Anger", "Contempt", "Disgust", "Fear", "Happiness", "Neutral", "Sadness", "Surprise"]
W, HOP, SIL, SPK = 2.0, 1.0, 0.10, 0.60
dev = "cuda"


def build():
    man = manifest().set_index("sample_id")
    WIN.mkdir(exist_ok=True)
    X, rows = [], []
    t0 = time.time()
    for c in CORPORA:
        vad = np.load(VAD / f"{c}.npz", allow_pickle=True)
        vpos = {s: i for i, s in enumerate(vad["ids"])}
        for f in sorted(glob.glob(str(FACE / f"{c}_*.npz"))):
            z = np.load(f, allow_pickle=True)
            ci = {k: i for i, k in enumerate(z["cols"])}
            lg = [ci["lg_" + e] for e in EMO]
            bs = [ci["bs_%d" % i] for i in range(52)]
            for i, sid in enumerate(z["ids"]):
                if sid not in vpos:
                    continue
                s_ = slice(z["offs"][i], z["offs"][i + 1])
                v, e = z["vec"][s_], z["emb"][s_].astype(np.float32)
                if len(v) < 3:
                    continue
                t, use = v[:, ci["t"]], v[:, ci["usable"]] == 1
                vi = vpos[sid]
                vp = vad["p"][vad["offs"][vi]:vad["offs"][vi + 1]].astype(np.float32)
                dur = t.max() + 0.2
                for k, st in enumerate(np.arange(0, max(dur - W, 0) + 1e-6, HOP)):
                    m = (t >= st) & (t < st + W)
                    if m.sum() < 3 or use[m].sum() < 3 or use[m].mean() < 0.5:
                        continue
                    pp = vp[int(st / 0.032):int((st + W) / 0.032)]
                    if len(pp) < 10:
                        continue
                    u = m & use
                    L, B, E = v[u][:, lg], v[u][:, bs], e[u]
                    X.append(np.concatenate([L.mean(0), L.std(0), B.mean(0), B.std(0), E.mean(0)]).astype(np.float16))
                    r = man.loc[sid]
                    rows.append(dict(sample_id=sid, corpus=c, split=r.split, role=r.role, group_id=r.group_id,
                                     person_id=r.person_id or r.group_id, emo_label=r.emo_label, start=float(st),
                                     speech_frac=float((pp > 0.5).mean()), n_usable=int(u.sum()), win=k))
        print(c, len(rows), "windows so far", round(time.time() - t0), "s", flush=True)
    np.save(WIN / "X.npy", np.stack(X))
    meta = pd.DataFrame(rows)
    meta.to_csv(WIN / "meta.csv", index=False)
    meta["cond"] = np.where(meta.speech_frac <= SIL, "silent", np.where(meta.speech_frac >= SPK, "speaking", "mixed"))
    print(pd.crosstab([meta.corpus, meta.split], meta.cond).to_string())


def zscore(meta, X):
    X = X.astype(np.float32).copy()
    for c in meta.corpus.unique():
        idx = (meta.corpus == c).values
        ref = idx & (meta.split == "train").values
        mu, sd = X[ref].mean(0, keepdims=True), X[ref].std(0, keepdims=True) + 1e-5
        X[idx] = (X[idx] - mu) / sd
    return X


def baselines(meta, X, mode):
    """Per-window baseline vector b (same shape as X): per person within the same split."""
    B = np.zeros_like(X)
    y = meta.emo_label.values
    key = meta.person_id.values  # a person belongs to exactly one split
    for k, idx in pd.Series(np.arange(len(meta))).groupby(key):
        idx = idx.values
        if mode == "median":
            B[idx] = np.median(X[idx], axis=0)
        else:  # oracle neutral mean; fall back to the median when the person has no neutral window
            neu = idx[y[idx] == "neutral"]
            B[idx] = X[neu].mean(0) if len(neu) else np.median(X[idx], axis=0)
    return B


def fit_probs(Xtr, ytr, Xva, lam=1e-2):
    Xt, yt, Xv = (torch.tensor(a, device=dev) for a in (Xtr, ytr, Xva))
    w = torch.zeros(Xt.shape[1], 7, device=dev, requires_grad=True)
    b = torch.zeros(7, device=dev, requires_grad=True)
    cnt = torch.bincount(yt, minlength=7).float()
    cw = torch.where(cnt > 0, cnt.sum() / (7 * cnt.clamp_min(1)), torch.zeros_like(cnt))
    opt = torch.optim.Adam([w, b], lr=0.02)
    for _ in range(150):
        loss = F.cross_entropy(Xt @ w + b, yt, weight=cw) + lam * (w * w).sum()
        opt.zero_grad()
        loss.backward()
        opt.step()
    with torch.no_grad():
        lg = Xv @ w + b
        lg[:, cnt == 0] = -1e9
        return F.softmax(lg, -1).cpu().numpy()


def boot(y, pred, g, n=200, seed=0):
    rng = np.random.RandomState(seed)
    ug = np.unique(g)
    if len(ug) < 3:
        return np.nan, np.nan
    idx = {k: np.where(g == k)[0] for k in ug}
    s = []
    for _ in range(n):
        take = np.concatenate([idx[k] for k in rng.choice(ug, len(ug))])
        s.append(f1_score(y[take], pred[take], average="macro"))
    return tuple(np.percentile(s, [2.5, 97.5]))


def analyse():
    meta = pd.read_csv(WIN / "meta.csv", dtype={"emo_label": str}, keep_default_na=False)
    X = zscore(meta, np.load(WIN / "X.npy"))
    meta["cond"] = np.where(meta.speech_frac <= SIL, "silent", np.where(meta.speech_frac >= SPK, "speaking", "mixed"))
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])
    tr = (meta.split == "train").values & (y >= 0)
    va = (meta.split == "val").values & (y >= 0)
    print("labelled windows (val) by corpus/condition:\n", pd.crosstab(meta[va].corpus, meta[va].cond).to_string(), flush=True)
    res = []
    for mode in ("none", "median", "oracle"):
        Xin = X if mode == "none" else np.concatenate([X, X - baselines(meta, X, mode)], 1)
        P = fit_probs(Xin[tr], y[tr], Xin[va])
        pred = P.argmax(1)
        mv, yv = meta[va].reset_index(drop=True), y[va]
        for c in CORPORA:
            for cond in ("all", "silent", "speaking"):
                s = ((mv.corpus == c) & ((mv.cond == cond) if cond != "all" else True)).values
                if s.sum() < 30:
                    continue
                lo, hi = boot(yv[s], pred[s], mv.person_id.values[s])
                neu = s & (yv == CLASSES7.index("neutral"))
                fa = float(((pred[neu] != CLASSES7.index("neutral")) & (P[neu].max(1) >= 0.5)).mean()) if neu.sum() >= 20 else np.nan
                res.append(dict(baseline=mode, corpus=c, cond=cond, n=int(s.sum()), n_neutral=int(neu.sum()),
                                f1=f1_score(yv[s], pred[s], average="macro"), ci_lo=lo, ci_hi=hi, neutral_false_alarm=fa))
        print("done", mode, flush=True)
    df = pd.DataFrame(res)
    df.to_csv(OUT / "silent_results.csv", index=False)
    pd.set_option("display.width", 220)
    df["f1 [95% CI]"] = df.apply(lambda r: f"{r.f1:.3f} [{r.ci_lo:.2f},{r.ci_hi:.2f}] n={r.n}", axis=1)
    print("\nmacro-F1 (7 classes, chance ~0.14), val windows")
    print(df.pivot_table(index=["corpus", "cond"], columns="baseline", values="f1 [95% CI]", aggfunc="first")[["none", "median", "oracle"]].to_string())
    print("\nneutral false-alarm rate (neutral windows predicted non-neutral with confidence >= 0.5; lower is better)")
    print(df.pivot_table(index=["corpus", "cond"], columns="baseline", values="neutral_false_alarm")[["none", "median", "oracle"]].round(3).to_string())


def analyse_cv():
    """As analyse(), but 5-fold cross-validation over PERSONS on train+val windows (test split never read): silent windows are
    rare (a few hundred per corpus), so a single val split would give tiny samples.  Adds the 'quiet' tier (speech_frac <= 0.25)."""
    from sklearn.model_selection import GroupKFold
    meta = pd.read_csv(WIN / "meta.csv", dtype={"emo_label": str}, keep_default_na=False)
    X = zscore(meta, np.load(WIN / "X.npy"))
    sf = meta.speech_frac.values
    meta["cond"] = np.where(sf <= SIL, "silent", np.where(sf >= SPK, "speaking", "mixed"))
    meta["quiet"] = sf <= 0.25
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])
    use = meta.split.isin(["train", "val"]).values & (y >= 0)
    idx_all = np.where(use)[0]
    print("labelled train+val windows:\n", pd.crosstab(meta[use].corpus, meta[use].cond).to_string(), "\nquiet (<=25% speech):",
          meta[use].groupby("corpus").quiet.sum().to_dict(), flush=True)
    neu_id = CLASSES7.index("neutral")
    res = []
    for mode in ("none", "median", "oracle"):
        Xin = X if mode == "none" else np.concatenate([X, X - baselines(meta, X, mode)], 1)
        P = np.zeros((len(meta), 7), np.float32)
        for a, b in GroupKFold(5).split(idx_all, groups=meta.person_id.values[idx_all]):
            P[idx_all[b]] = fit_probs(Xin[idx_all[a]], y[idx_all[a]], Xin[idx_all[b]])
        pred = P.argmax(1)
        for c in CORPORA + ["pooled"]:
            for cond in ("all", "silent", "quiet", "speaking"):
                s = use & ((meta.corpus == c).values if c != "pooled" else True)
                s = s & {"all": True, "silent": (meta.cond == "silent").values, "quiet": meta.quiet.values,
                         "speaking": (meta.cond == "speaking").values}[cond]
                if s.sum() < 30:
                    continue
                lo, hi = boot(y[s], pred[s], meta.person_id.values[s])
                neu = s & (y == neu_id)
                fa = float(((pred[neu] != neu_id) & (P[neu].max(1) >= 0.5)).mean()) if neu.sum() >= 10 else np.nan
                res.append(dict(baseline=mode, corpus=c, cond=cond, n=int(s.sum()), n_neutral=int(neu.sum()),
                                f1=f1_score(y[s], pred[s], average="macro"), ci_lo=lo, ci_hi=hi, neutral_false_alarm=fa))
        print("done", mode, flush=True)
    df = pd.DataFrame(res)
    df.to_csv(OUT / "silent_results_cv.csv", index=False)
    pd.set_option("display.width", 240)
    df["f1 [95% CI]"] = df.apply(lambda r: f"{r.f1:.3f} [{r.ci_lo:.2f},{r.ci_hi:.2f}] n={r.n}", axis=1)
    print("\nmacro-F1 (7 classes, chance ~0.14), 5-fold person-grouped CV on train+val windows")
    print(df.pivot_table(index=["corpus", "cond"], columns="baseline", values="f1 [95% CI]", aggfunc="first")[["none", "median", "oracle"]].to_string())
    print("\nneutral false-alarm rate (neutral windows predicted non-neutral with confidence >= 0.5; lower is better); n_neutral in brackets")
    t = df.pivot_table(index=["corpus", "cond"], columns="baseline", values="neutral_false_alarm")[["none", "median", "oracle"]].round(3)
    t["n_neutral"] = df[df.baseline == "none"].set_index(["corpus", "cond"]).n_neutral
    print(t.to_string())


if __name__ == "__main__":
    {"build": build, "analyse": analyse, "analyse_cv": analyse_cv}[sys.argv[1]]()
