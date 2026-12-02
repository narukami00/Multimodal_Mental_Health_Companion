"""Fair layer-wise benchmark of encoders per modality (audio, vision/face, text) with linear probes.

For every representation (model, layer): standardise -> logistic regression (C=0.05), 6 classes, macro-F1.
Layer selection uses TRAINING data only (3-fold grouped CV by actor / video); test numbers are then read for the
selected layer. Also reported: the last layer and the oracle best layer (for reference only, optimistic).
Settings (macro-F1, chance 0.167):
  cremad : CREMA-D train actors -> val+test actors            (audio, vision)
  rav    : CREMA-D (layer picked by CREMA-D CV) -> RAVDESS    (audio, vision)  unseen corpus and actors
  mosei  : MOSEI train videos -> val+test videos              (audio, vision, text) in the wild
Writes probe_cache/bench_layers.csv (every layer) and prints/writes bench_summary.csv. Re-running only computes
representations not yet in bench_layers.csv.
Run (venv): emb/Scripts/python bench_probe.py
"""
import warnings

import numpy as np
import pandas as pd
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import f1_score
from sklearn.model_selection import GroupKFold
from sklearn.preprocessing import StandardScaler

from bench_common import CACHE

warnings.filterwarnings("ignore")
C = 0.05
REPS = {
    "audio": ["egemma-audio:A", "egemma-audio:L", "egemma-audio:F", "wavlm-base-plus", "hubert-base-ls960",
              "wav2vec2-base", "whisper-base", "whisper-small", "wavlm-large"],
    "vision": ["dinov2-small", "clip-vit-base-patch32", "vit-face-expression", "egemma-vision:H", "egemma-vision:F"],
    "text": ["all-MiniLM-L6-v2", "distilroberta-base", "egemma-text:H", "egemma-text:F"],
}
CORPORA = {"audio": ["cremad", "rav", "mosei"], "vision": ["cremad", "rav", "mosei"], "text": ["mosei"]}
FILE = {"cremad": "cremad", "rav": "ravdess", "mosei": "mosei"}


def load(rep, corpus):
    """Return (ids DataFrame, array [N, L, D]) or None if not extracted yet."""
    c = FILE[corpus]
    if rep.startswith("egemma-audio:"):
        k = rep.split(":")[1]
        p = CACHE / f"{c}_{k}.npy"
        if not p.exists():
            return None
        x = np.load(p).astype(np.float32)
        return pd.read_csv(CACHE / f"{c}_meta.csv"), (x[:, None, :] if x.ndim == 2 else x)
    name, _, k = rep.partition(":")
    p = CACHE / name / f"{c}_{k or 'H'}.npy"
    if not p.exists():
        return None
    x = np.load(p).astype(np.float32)
    return pd.read_csv(CACHE / name / f"{c}_ids.csv"), (x[:, None, :] if x.ndim == 2 else x)


def ece(p, y, classes, bins=10):
    conf, ok = p.max(1), (classes[p.argmax(1)] == y).astype(float)
    e = 0.0
    for lo in np.linspace(0, 1, bins, endpoint=False):
        m = (conf > lo) & (conf <= lo + 1 / bins)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return float(e)


def fit(Xtr, ytr):
    sc = StandardScaler().fit(Xtr)
    return sc, LogisticRegression(max_iter=300, C=C).fit(sc.transform(Xtr), ytr)


def f1_of(sc, clf, X, y):
    p = clf.predict_proba(sc.transform(X))
    return f1_score(y, clf.classes_[p.argmax(1)], average="macro"), p, clf.classes_


def cv_f1(X, y, g):
    s = []
    for a, b in GroupKFold(3).split(X, y, g):
        sc, clf = fit(X[a], y[a])
        s.append(f1_of(sc, clf, X[b], y[b])[0])
    return float(np.mean(s))


def main():
    out = CACHE / "bench_layers.csv"
    done = pd.read_csv(out) if out.exists() else pd.DataFrame(columns=["modality", "rep", "layer", "setting", "cv_f1", "test_f1", "ece"])
    rows = done.to_dict("records")
    have = set(zip(done.modality, done.rep))
    for mod, reps in REPS.items():
        for rep in reps:
            if (mod, rep) in have:
                continue
            data = {s: load(rep, s) for s in CORPORA[mod]}
            if any(v is None for v in data.values()):
                print("not ready:", mod, rep, flush=True)
                continue
            cm, cx = data.get("cremad", (None, None))
            res = []
            nl = next(iter(data.values()))[1].shape[1]
            for L in range(nl):
                if "cremad" in data:
                    tr, te = (cm.split == "train").values, (cm.split != "train").values
                    X = cx[:, L]
                    cv = cv_f1(X[tr], cm.emo_label[tr].values, cm.group_id[tr].values)
                    sc, clf = fit(X[tr], cm.emo_label[tr])
                    f, _, _ = f1_of(sc, clf, X[te], cm.emo_label[te])
                    res.append(dict(layer=L, setting="cremad", cv_f1=cv, test_f1=f, ece=np.nan))
                    rm, rx = data["rav"]
                    sc2, clf2 = fit(X, cm.emo_label)
                    f2, p2, cl2 = f1_of(sc2, clf2, rx[:, L], rm.emo_label)
                    res.append(dict(layer=L, setting="rav", cv_f1=cv, test_f1=f2, ece=ece(p2, rm.emo_label.values, cl2)))
                mm, mx = data["mosei"]
                tr, te = (mm.split == "train").values, (mm.split != "train").values
                X = mx[:, L]
                cv = cv_f1(X[tr], mm.emo_label[tr].values, mm.group_id[tr].values)
                sc, clf = fit(X[tr], mm.emo_label[tr])
                f, p, cl = f1_of(sc, clf, X[te], mm.emo_label[te])
                res.append(dict(layer=L, setting="mosei", cv_f1=cv, test_f1=f, ece=ece(p, mm.emo_label[te].values, cl)))
            for r in res:
                rows.append({"modality": mod, "rep": rep, **r})
            pd.DataFrame(rows).to_csv(out, index=False)
            print("done", mod, rep, nl, "layers", flush=True)
    df = pd.DataFrame(rows)
    summ = []
    for (mod, rep, st), g in df.groupby(["modality", "rep", "setting"]):
        sel = g.loc[g.cv_f1.idxmax()]
        last = g.loc[g.layer.idxmax()]
        summ.append(dict(modality=mod, rep=rep, setting=st, n_layers=len(g), selected_layer=int(sel.layer),
                         test_f1_selected=round(sel.test_f1, 3), test_f1_last=round(last.test_f1, 3),
                         test_f1_oracle=round(g.test_f1.max(), 3), ece_selected=round(sel.ece, 3) if sel.ece == sel.ece else np.nan))
    s = pd.DataFrame(summ)
    s.to_csv(CACHE / "bench_summary.csv", index=False)
    pd.set_option("display.width", 220)
    for mod in REPS:
        for st in CORPORA[mod]:
            t = s[(s.modality == mod) & (s.setting == st)].sort_values("test_f1_selected", ascending=False)
            if len(t):
                print(f"\n== {mod} / {st} (chance 0.167) ==")
                print(t.drop(columns=["modality", "setting"]).to_string(index=False))


if __name__ == "__main__":
    main()
