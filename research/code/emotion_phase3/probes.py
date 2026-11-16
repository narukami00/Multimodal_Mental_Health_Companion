"""Step 2: shortcut probes. What else, besides emotion, can a linear probe read from the features?

For each source of clip vectors:
  frozen encoders  out_dir/features/<enc> pooled per clip (mean over layers, or over valid frames); the probe is trained
                   on 4 CV folds and tested on the 5th (the Phase 1 folds, speaker-grouped).
  trained models   the embeddings saved in a run's test files (one model per fold, so each fold is probed on its own
                   with an inner speaker-grouped 5-fold CV, then averaged).
Tasks (logistic regression after standardising and PCA, fit on the probe's training part only):
  emotion  macro-F1 (the reference: what the features are for)
  corpus   balanced accuracy over the 4 corpora; chance 0.25. High = recording / dataset identity is linearly readable
  speaker  balanced accuracy within one corpus, over speakers with >= min_clips (split by clip, stratified by speaker);
           chance = 1 / speakers. IEMOCAP's group is its session, so there it is a session probe.
Plus the corpus-only bound: emotion macro-F1 from the corpus label alone (how much emotion the corpus already tells).
Writes results/phase3/probes.csv, probes.md, figures/phase3/probes.png."""
import json
import warnings

import numpy as np
import pandas as pd
from sklearn.decomposition import PCA
from sklearn.exceptions import ConvergenceWarning
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import balanced_accuracy_score, f1_score
from sklearn.model_selection import StratifiedGroupKFold, StratifiedKFold
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

from common3 import by_key, exists, load, md, write_md
import preds_io

warnings.filterwarnings("ignore", category=ConvergenceWarning)


def index(cfg, run):
    """Every test clip of the index run (lowest seed): id, label, corpus, speaker group, fold."""
    files = [(s, f, p) for s, f, sp, v, p in preds_io.files(cfg, run) if sp == "test" and not v]
    if not files:
        raise SystemExit(f"{run}: no test prediction files (probes.index_run)")
    s0 = min(s for s, _, _ in files)
    parts = []
    for s, f, p in files:
        if s == s0:
            d = preds_io.load(p)
            parts.append(pd.DataFrame({"id": d["ids"], "y": d["y"], "corpus": d["corpus"], "group": d["group"], "fold": f}))
    return pd.concat(parts, ignore_index=True).drop_duplicates("id").set_index("id")


def pooled(cfg, enc):
    """-> ids, (N, D) float32: one vector per clip, pooled shard by shard (keeps memory low)."""
    d = cfg["out"] / "features" / enc
    files = sorted(d.glob("shard_*.npz"))
    if not files:
        return None, None
    kind = json.loads((d / "meta.json").read_text(encoding="utf-8")).get("kind", "frames")
    ids, X = [], []
    for f in files:
        z = np.load(f)
        x, m = z["feats"].astype(np.float32), z["mask"].astype(np.float32)
        if kind == "layers":
            v = x.mean(1)
        else:
            v = (x * m[..., None]).sum(1) / np.maximum(m.sum(1, keepdims=True), 1)
        ok = m.any(1)
        ids.append(z["ids"][ok].astype(str))
        X.append(v[ok])
    return np.concatenate(ids), np.concatenate(X)


def model(n_comp):
    return make_pipeline(StandardScaler(), PCA(n_comp, random_state=0),
                         LogisticRegression(max_iter=1000, class_weight="balanced"))


def cv_predict(X, y, splits, n_comp):
    """Out-of-fold predictions over the given (train, test) index splits."""
    pred = np.full(len(y), -1)
    for tr, te in splits:
        if len(np.unique(y[tr])) < 2:
            continue
        k = max(2, min(n_comp, X.shape[1], len(tr) - 1))
        pred[te] = model(k).fit(X[tr], y[tr]).predict(X[te])
    return pred


def score(task, y, pred):
    ok = pred >= 0
    if not ok.any():
        return np.nan
    if task == "emotion":
        return f1_score(y[ok], pred[ok], average="macro", zero_division=0)
    return balanced_accuracy_score(y[ok], pred[ok])


def speaker_tasks(X, idx, p):
    """-> {corpus: (score, chance, n_speakers)} for the speaker probe inside each corpus."""
    out = {}
    for c, g in idx.reset_index().groupby("corpus"):
        cnt = g["group"].value_counts()
        keep = cnt[cnt >= p["min_clips_per_speaker"]].index[:p["max_speakers"]]
        g = g[g["group"].isin(keep)]
        if len(keep) < 2:
            continue
        rows = g.index.to_numpy()
        lab = pd.factorize(g["group"])[0]
        n_split = int(min(5, np.bincount(lab).min()))
        splits = list(StratifiedKFold(n_split, shuffle=True, random_state=0).split(rows, lab))
        pred = cv_predict(X[rows], lab, splits, p["pca"])
        out[c] = (score("speaker", lab, pred), 1 / len(keep), len(keep))
    return out


def probe_set(X, idx, p, outer):
    """All tasks on one set of clips. outer=True: Phase 1 folds; else inner speaker-grouped 5-fold CV."""
    res = {}
    y_emo = idx["y"].to_numpy()
    y_cor = pd.factorize(idx["corpus"])[0]
    if outer:
        folds = idx["fold"].to_numpy()
        splits = [(np.flatnonzero(folds != f), np.flatnonzero(folds == f)) for f in np.unique(folds)]
    else:
        n = int(min(5, idx["group"].nunique()))
        splits = list(StratifiedGroupKFold(n, shuffle=True, random_state=0).split(X, y_cor, idx["group"]))
    res["emotion"] = score("emotion", y_emo, cv_predict(X, y_emo, splits, p["pca"]))
    if len(np.unique(y_cor)) > 1:
        res["corpus"] = score("corpus", y_cor, cv_predict(X, y_cor, splits, p["pca"]))
        res["corpus_chance"] = 1 / len(np.unique(y_cor))       # video: 3 corpora, text: 2 (not every corpus has them)
    for c, (s, ch, n) in speaker_tasks(X, idx.reset_index(drop=True), p).items():
        res[f"speaker_{c}"], res[f"speaker_{c}_chance"], res[f"speaker_{c}_n"] = s, ch, n
    return res


def corpus_only(idx):
    """Emotion macro-F1 of a model that only sees the corpus label (outer folds)."""
    X = pd.get_dummies(idx["corpus"]).to_numpy(float)
    y, folds = idx["y"].to_numpy(), idx["fold"].to_numpy()
    pred = np.full(len(y), -1)
    for f in np.unique(folds):
        tr, te = folds != f, folds == f
        pred[te] = LogisticRegression(max_iter=1000, class_weight="balanced").fit(X[tr], y[tr]).predict(X[te])
    return f1_score(y, pred, average="macro", zero_division=0)


def main():
    cfg = load()
    p = cfg["p3"]["probes"]
    idx = index(cfg, p["index_run"])
    print(f"{len(idx)} clips, corpora {sorted(idx['corpus'].unique())}")
    rows = []
    for enc in p["encoders"]:
        ids, X = pooled(cfg, enc)
        if ids is None:
            print(f"{enc}: no features, skipped")
            continue
        keep = np.isin(ids, idx.index)
        sub = idx.loc[ids[keep]]
        print(f"{enc}: {keep.sum()} clips", flush=True)
        rows.append({"source": enc, "type": "frozen features", "clips": int(keep.sum()),
                     **probe_set(X[keep], sub, p, outer=True)})
    for run in p["emb_runs"]:
        if not exists(cfg, run):
            print(f"{run}: not found, skipped")
            continue
        files = by_key(cfg, run, "test")
        s0 = min(s for s, _ in files) if files else None
        per = []
        for (s, f), path in sorted(files.items()):
            d = preds_io.load(path)
            if s != s0 or "emb" not in d:
                continue
            ok = np.isin(d["ids"], idx.index)
            sub = idx.loc[d["ids"][ok]]
            per.append(probe_set(d["emb"][ok].astype(np.float32), sub, p, outer=False))
        if not per:
            print(f"{run}: no embeddings saved, skipped")
            continue
        avg = {k: float(np.nanmean([r.get(k, np.nan) for r in per])) for k in set().union(*per)}
        rows.append({"source": run, "type": "trained embedding", "clips": None, **avg})
        print(f"{run}: done", flush=True)
    df = pd.DataFrame(rows)
    df.to_csv(cfg["r3"] / "probes.csv", index=False)
    co = corpus_only(idx)
    spk = sorted({k[8:] for k in df.columns if k.startswith("speaker_") and not k.endswith(("_chance", "_n"))})
    view = df[["source", "type", "emotion"]].copy()
    view.columns = ["source", "type", "emotion macro-F1"]
    view["corpus bal-acc"] = [f"{s:.3f} (1/{round(1 / c)})" for s, c in zip(df["corpus"], df["corpus_chance"])]
    for c in spk:                                            # score (chance): chance differs per row (speakers kept)
        view[f"speaker {c}"] = [("" if np.isnan(s) else f"{s:.3f} (1/{round(n)})") for s, n in
                                zip(df[f"speaker_{c}"], df[f"speaker_{c}_n"].fillna(1))]
    notes = ["Chance in brackets: corpus = 1 / corpora that have the modality (audio 4, video 3, text 2); speaker = 1 / speakers probed. Trained embeddings "
             "are probed inside one test fold, so they see fewer speakers than the frozen features.",
             f"Corpus-only bound: emotion macro-F1 from the corpus label alone = **{co:.3f}**.",
             "Read: a probe far above chance means that information is linearly present. A trained embedding with "
             "lower corpus / speaker scores than its frozen encoder has partly discarded it; one that keeps it can use "
             "it as a shortcut."]
    write_md(cfg, "probes.md", "Phase 3.2 Shortcut probes", [md(view), *notes])
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        cols = ["emotion", "corpus"] + [f"speaker_{c}" for c in spk]
        fig, ax = plt.subplots(figsize=(1.2 * len(df) + 3, 4))
        w = 0.8 / len(cols)
        for i, c in enumerate(cols):
            ax.bar(np.arange(len(df)) + i * w, df[c], w, label=c.replace("_", " "))
        ax.set_xticks(np.arange(len(df)) + 0.4 - w / 2)
        ax.set_xticklabels(df["source"], rotation=30, ha="right", fontsize=7)
        ax.axhline(0.25, ls="--", c="grey", lw=0.8)
        ax.set_ylabel("probe score")
        ax.legend(fontsize=7, ncol=3)
        fig.tight_layout()
        fig.savefig(cfg["f3"] / "probes.png", dpi=150)
    except ImportError:
        pass


if __name__ == "__main__":
    main()
