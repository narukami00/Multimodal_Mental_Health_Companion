"""Layer-by-layer linear probes on the cached EmbeddingGemma 2 audio representations.

Three settings, all with a linear (logistic-regression) probe on standardised features, 6 classes
(angry, disgust, fear, happy, neutral, sad):
  cremad_within : train CREMA-D train actors -> test CREMA-D val+test actors (unseen actors)
  cremad_to_rav : train all CREMA-D -> test RAVDESS (unseen corpus, unseen actors)
  mosei_within  : train MOSEI train videos -> test MOSEI val+test videos (in the wild)
Also reports calibration (ECE, 10 bins) of the best layer, and simple layer-combination baselines.
Run (training venv): python probe_layers.py
"""
import warnings

import numpy as np
import pandas as pd
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, f1_score
from sklearn.preprocessing import StandardScaler

warnings.filterwarnings("ignore")
C = 0.05
from bench_common import CACHE as _CACHE  # noqa: E402  machine paths (local.env)

CACHE = _CACHE.as_posix() + "/"


def load(c):
    meta = pd.read_csv(CACHE + f"{c}_meta.csv")
    return meta, np.load(CACHE + f"{c}_A.npy").astype(np.float32), np.load(CACHE + f"{c}_L.npy").astype(np.float32), \
        np.load(CACHE + f"{c}_F.npy").astype(np.float32)


def feats(A, L, F, name):
    if name == "F":
        return F
    if name == "A_mean":
        return A.mean(1)
    if name == "A_concat":
        return A.reshape(len(A), -1)
    if name == "A4-10_mean":
        return A[:, 4:11].mean(1)
    kind, i = name[0], int(name[1:])
    return (A if kind == "A" else L)[:, i]


def fit_eval(Xtr, ytr, Xte, yte):
    sc = StandardScaler().fit(Xtr)
    clf = LogisticRegression(max_iter=500, C=C).fit(sc.transform(Xtr), ytr)
    p = clf.predict_proba(sc.transform(Xte))
    pred = clf.classes_[p.argmax(1)]
    return f1_score(yte, pred, average="macro"), accuracy_score(yte, pred), p, clf.classes_


def ece(p, y, classes, bins=10):
    conf = p.max(1)
    ok = (classes[p.argmax(1)] == y).astype(float)
    e = 0.0
    for lo in np.linspace(0, 1, bins, endpoint=False):
        m = (conf > lo) & (conf <= lo + 1 / bins)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return e


def main():
    cm, cA, cL, cF = load("cremad")
    rm, rA, rL, rF = load("ravdess")
    mm, mA, mL, mF = load("mosei")
    ctr, cte = (cm.split == "train").values, (cm.split != "train").values
    mtr, mte = (mm.split == "train").values, (mm.split != "train").values
    names = [f"A{i}" for i in range(12)] + [f"L{i}" for i in range(24)] + ["F", "A_mean", "A4-10_mean", "A_concat"]
    rows = []
    print(f"CREMA-D {len(cm)} (train {ctr.sum()}, test {cte.sum()}) | RAVDESS {len(rm)} | MOSEI {len(mm)} (train {mtr.sum()}, test {mte.sum()})")
    for n in names:
        r = {"rep": n}
        X = feats(cA, cL, cF, n)
        r["cremad_f1"], r["cremad_acc"], _, _ = fit_eval(X[ctr], cm.emo_label[ctr], X[cte], cm.emo_label[cte])
        r["cremad_to_rav_f1"], _, _, _ = fit_eval(X, cm.emo_label, feats(rA, rL, rF, n), rm.emo_label)
        Xm = feats(mA, mL, mF, n)
        r["mosei_f1"], r["mosei_acc"], p, cl = fit_eval(Xm[mtr], mm.emo_label[mtr], Xm[mte], mm.emo_label[mte])
        r["mosei_ece"] = ece(p, mm.emo_label[mte].values, cl)
        rows.append(r)
        print(f"{n:11s} cremad {r['cremad_f1']:.3f} | crema->rav {r['cremad_to_rav_f1']:.3f} | mosei {r['mosei_f1']:.3f} (ECE {r['mosei_ece']:.3f})", flush=True)
    df = pd.DataFrame(rows)
    df.to_csv(CACHE + "probe_results.csv", index=False)
    print("\nchance macro-F1 = 0.167")
    for col in ["cremad_f1", "cremad_to_rav_f1", "mosei_f1"]:
        b = df.loc[df[col].idxmax()]
        f = df[df.rep == "F"].iloc[0]
        print(f"best {col}: {b.rep} {b[col]:.3f} | final embedding F {f[col]:.3f} | delta {b[col] - f[col]:+.3f}")


if __name__ == "__main__":
    main()
