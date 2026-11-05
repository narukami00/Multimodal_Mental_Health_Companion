"""Classic baselines on the cached features (H1 as a non-neural reference): logistic regression and a linear SVM
(probabilities via calibration), on fixed-pooled features. No GPU needed.

  python baselines.py --modality audio --encoder egemaps --model logreg
  python baselines.py --set generic --model svm            (concatenated per-modality features + presence flags)
  Runs every cross-validation fold (or --fold k); add --meld once at the end, --loco <corpus>, --limit 5 to smoke-test.
Deterministic, so one "seed" (0). Predictions go to out_dir/preds/<run>/ like every other run."""
import argparse

import numpy as np
from sklearn.calibration import CalibratedClassifierCV
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler
from sklearn.svm import LinearSVC

import preds_io
from data import MODS, assign_splits, cv_folds, load_cfg, smoke, table
from features import assemble, pooled


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--modality", choices=MODS)
    ap.add_argument("--encoder")
    ap.add_argument("--set")
    ap.add_argument("--model", choices=["logreg", "svm"], default="logreg")
    ap.add_argument("--fold", type=int, help="only this fold (default: every cross-validation fold)")
    ap.add_argument("--loco")
    ap.add_argument("--meld", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load_cfg()
    if a.limit:
        cfg["out"] = cfg["out"] / "smoke"
    encs = {a.modality: a.encoder} if a.modality else {m: e for m, e in cfg["sets"][a.set].items() if e}
    tag = f"uni-{a.modality}-{a.encoder}" if a.modality else f"fus-{a.set}-concat"
    run = f"{tag}-{a.model}-sk" + (f"-loco_{a.loco}" if a.loco else "")
    folds = [a.fold] if a.fold is not None else cv_folds(cfg, a.loco)
    if not (a.meld or a.fold is not None) and preds_io.skip_done(cfg, run, folds):
        return
    base = smoke(table(cfg), a.limit)
    X, Mk, P, spec, metas = assemble(cfg, base, encs)
    mods = list(spec)
    F = np.concatenate([pooled(X, Mk, m, spec[m]["kind"]) * P[:, [j]] for j, m in enumerate(mods)]
                       + ([P.astype(np.float32)] if len(mods) > 1 else []), 1)
    y, k = base["y"].to_numpy(), len(cfg["classes"])
    usable = P.any(1)
    flagged, ns = set(), {}
    for fold in folds:
        df = assign_splits(base, cfg, fold, a.loco)
        part = df["part"].to_numpy()
        idx = {s: np.flatnonzero((part == s) & usable) for s in ("train", "val", "test", "external")}
        est = LogisticRegression(max_iter=3000, class_weight="balanced", C=1.0) if a.model == "logreg" else \
            CalibratedClassifierCV(LinearSVC(class_weight="balanced", C=0.1, max_iter=5000), cv=3)
        clf = make_pipeline(StandardScaler(), est).fit(F[idx["train"]], y[idx["train"]])
        classes = clf.classes_                   # probabilities for every class, even ones absent from training
        for s in (["external"] if a.meld else ["val", "test"]):
            if len(idx[s]):
                Pp = np.zeros((len(idx[s]), k), np.float32)
                Pp[:, classes] = clf.predict_proba(F[idx[s]])
                preds_io.save(cfg, run, 0, fold, s, df.iloc[idx[s]], Pp)
        flagged |= {c for m in metas.values() for c in m.get("contaminated", [])} & set(df["corpus"].iloc[idx["test"]])
        ns[f"fold{fold}"] = {s: int(len(v)) for s, v in idx.items()}
        print(f"{run} fold {fold} done")
    if not a.meld:
        preds_io.write_meta(cfg, run, {"run": run, "kind": "baseline", "modalities": mods, "encoders": encs,
                                       "set": a.set, "fusion": "concat" if len(mods) > 1 else "none", "head": a.model,
                                       "loss": "-", "loco": a.loco, "folds": folds, "encoder_meta": metas,
                                       "contaminated_on": sorted(flagged), "trainable_params": int(F.shape[1] * k), "n": ns})
    print(f"{run} done")


if __name__ == "__main__":
    main()
