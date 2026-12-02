"""Decision experiment from the face consult memo: was the face weak, or was the pipeline?  Old pipeline (Haar, 3 frames,
centre-crop fallback; ViT-face-expression / CLIP features at the layer chosen by training CV) vs the new pipeline
(cache_faces_v2.py: YuNet + alignment + 5 fps; EmotiEffLib B0 logits / embedding, MediaPipe blendshapes), on the SAME clips
with the SAME probe (standardise -> logistic regression C=0.05, 6 classes) and the same three settings as bench_probe.py:
  cremad : CREMA-D train actors -> val+test actors      rav : CREMA-D (all) -> RAVDESS      mosei : MOSEI train -> val+test videos
New per-clip features use only 'usable' frames; a clip with < 3 usable frames counts as face-MISSING.  Scores are reported on
  covered  = clips with a usable face in the new pipeline (old and new compared on exactly these clips)
  all      = every clip (new pipeline: missing-face clips get the training mean = no information; old pipeline as before)
rav is also reported with per-corpus z-scoring ('zc': each corpus standardised with its own statistics).
95% CIs: bootstrap over test groups (actors / videos), 300 resamples.
Output: probe_cache/face_probe_results.csv.  Run (venv): emb/Scripts/python face_probe.py
"""
import glob
import warnings

import numpy as np
import pandas as pd
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import f1_score
from sklearn.preprocessing import StandardScaler

from bench_common import CACHE
from bench_probe import load

warnings.filterwarnings("ignore")
NEW = CACHE / "face_v2" / "decision"
MIN_USABLE = 3
SETTINGS = {"cremad": "cremad", "rav": "ravdess", "mosei": "mosei"}
EMO = ["Anger", "Contempt", "Disgust", "Fear", "Happiness", "Neutral", "Sadness", "Surprise"]
NEW_SETS = ["B0 logits mean", "B0 logits mean+std", "B0 embedding mean", "blendshapes mean+std", "logits+blendshapes",
            "logits+blendshapes+embedding"]
OLD_SETS = ["vit-face-expression", "clip-vit-base-patch32"]


def new_features(corpus):
    """sample_id -> dict of feature sets (pooled over usable frames) for one corpus; None if < MIN_USABLE usable frames."""
    out = {}
    for f in sorted(glob.glob(str(NEW / f"{corpus}_*.npz"))):
        z = np.load(f, allow_pickle=True)
        ci = {c: i for i, c in enumerate(z["cols"])}
        lg = [ci["lg_" + e] for e in EMO]
        bs = [ci["bs_%d" % i] for i in range(52)]
        for i, sid in enumerate(z["ids"]):
            v = z["vec"][z["offs"][i]:z["offs"][i + 1]]
            e = z["emb"][z["offs"][i]:z["offs"][i + 1]].astype(np.float32)
            u = v[:, ci["usable"]] == 1
            if u.sum() < MIN_USABLE:
                out[sid] = None
                continue
            L, B, E = v[u][:, lg], v[u][:, bs], e[u]

            def ms(a):
                return np.concatenate([a.mean(0), a.std(0)])
            out[sid] = {"B0 logits mean": L.mean(0), "B0 logits mean+std": ms(L), "B0 embedding mean": E.mean(0),
                        "blendshapes mean+std": ms(B), "logits+blendshapes": np.concatenate([ms(L), ms(B)]),
                        "logits+blendshapes+embedding": np.concatenate([ms(L), ms(B), E.mean(0)])}
    return out


def boot_f1(y, pred, g, n=300, seed=0):
    rng = np.random.RandomState(seed)
    ug = np.unique(g)
    idx = {k: np.where(g == k)[0] for k in ug}
    s = []
    for _ in range(n):
        take = np.concatenate([idx[k] for k in rng.choice(ug, len(ug))])
        s.append(f1_score(y[take], pred[take], average="macro"))
    return np.percentile(s, [2.5, 97.5])


def probe(Xtr, ytr, Xte, yte, gte, zc=False):
    if zc:  # per-corpus standardisation (unsupervised: each side with its own statistics)
        Xtr = (Xtr - Xtr.mean(0)) / (Xtr.std(0) + 1e-6)
        Xte = (Xte - Xte.mean(0)) / (Xte.std(0) + 1e-6)
        pred = LogisticRegression(max_iter=500, C=0.05).fit(Xtr, ytr).predict(Xte)
    else:
        sc = StandardScaler().fit(Xtr)
        pred = LogisticRegression(max_iter=500, C=0.05).fit(sc.transform(Xtr), ytr).predict(sc.transform(Xte))
    lo, hi = boot_f1(yte, pred, gte)
    return f1_score(yte, pred, average="macro"), lo, hi


def main():
    summ = pd.read_csv(CACHE / "bench_summary.csv")
    sel = {(r.rep, r.setting): int(r.selected_layer) for r in summ[summ.modality == "vision"].itertuples()}
    meta, newf, oldf = {}, {}, {}
    for st, corp in SETTINGS.items():
        meta[st] = pd.read_csv(CACHE / "faces" / f"{corp}_faces_meta.csv")
        newf[st] = new_features(corp)
        for rep in OLD_SETS:
            ids, X = load(rep, st)
            oldf[(st, rep)] = dict(zip(ids.sample_id, X[:, sel[(rep, st)]]))

    def build(st, name, kind, sids):
        """feature matrix for the given sample ids; face-missing rows (new pipeline) are NaN, filled by the caller."""
        d = newf[st] if kind == "new" else oldf[(st, name)]
        first = next(v for v in d.values() if v is not None)
        dim = len(first[name]) if kind == "new" else len(first)
        X = np.full((len(sids), dim), np.nan, np.float32)
        for i, s in enumerate(sids):
            v = d.get(s)
            if v is not None:
                X[i] = v[name] if kind == "new" else v
        return np.where(np.isnan(X), np.nanmean(X, 0), X)

    def subset_meta(st, subset):
        m = meta[st]
        if subset == "covered":
            m = m[m.sample_id.map(lambda s: newf[st].get(s) is not None).values]
        return m.reset_index(drop=True)

    rows = []

    def add(setting, kind, name, subset, r, n):
        rows.append(dict(setting=setting, kind=kind, features=name, subset=subset, f1=r[0], ci_lo=r[1], ci_hi=r[2], n=n))

    for subset in ("covered", "all"):
        mc, mr, mm = (subset_meta(s, subset) for s in ("cremad", "rav", "mosei"))
        for kind, names in (("old", OLD_SETS), ("new", NEW_SETS)):
            for name in names:
                Xc, Xr, Xm = (build(s, name, kind, m.sample_id.values) for s, m in (("cremad", mc), ("rav", mr), ("mosei", mm)))
                tr, te = (mc.split == "train").values, (mc.split != "train").values
                add("cremad", kind, name, subset, probe(Xc[tr], mc.emo_label[tr].values, Xc[te], mc.emo_label[te].values, mc.group_id[te].values), int(te.sum()))
                for tag, zc in (("rav", False), ("rav_zc", True)):
                    add(tag, kind, name, subset, probe(Xc, mc.emo_label.values, Xr, mr.emo_label.values, mr.group_id.values, zc), len(mr))
                tr, te = (mm.split == "train").values, (mm.split != "train").values
                add("mosei", kind, name, subset, probe(Xm[tr], mm.emo_label[tr].values, Xm[te], mm.emo_label[te].values, mm.group_id[te].values), int(te.sum()))
        print("done subset", subset, flush=True)
    df = pd.DataFrame(rows)
    df.to_csv(CACHE / "face_probe_results.csv", index=False)
    pd.set_option("display.width", 220)
    for st in ("covered", "all"):
        t = df[df.subset == st].copy()
        t["f1 [95% CI]"] = t.apply(lambda r: f"{r.f1:.3f} [{r.ci_lo:.2f},{r.ci_hi:.2f}]", axis=1)
        p = t.pivot_table(index=["kind", "features"], columns="setting", values="f1 [95% CI]", aggfunc="first")
        print(f"\n=== subset: {st} (chance 0.167) ===")
        print(p[[c for c in ["cremad", "rav", "rav_zc", "mosei"] if c in p.columns]].to_string())
    print("\nface coverage in the new pipeline (>= %d usable frames):" % MIN_USABLE)
    for st in SETTINGS:
        v = [newf[st].get(s) is not None for s in meta[st].sample_id]
        print(" ", st, round(float(np.mean(v)), 3), "of", len(v))


if __name__ == "__main__":
    main()
