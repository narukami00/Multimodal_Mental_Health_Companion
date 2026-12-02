"""Class imbalance (Phase 2 step 0), on the clean Phase 1 winner (upgrades.yaml winners: set, fusion, fusion_head).
Phase 1 already trained the winner with ls, wce, focal, la and focal+sc (step 5); this adds what it lacks.

  python imbalance.py --train ce          the plain reference: CE, no rebalancing
  python imbalance.py --train ros         CE + random oversampling (each training batch drawn class-balanced)
  python imbalance.py --train cbfocal     class-balanced focal loss (Cui et al. 2019): focal x (1-beta)/(1-beta^n_c)
  python imbalance.py --smote             SMOTE study on pooled features (SMOTE needs fixed-size vectors):
                                          logistic regression and an MLP x none / class weights / ROS / SMOTE
  python imbalance.py --report            per-class F1 of every imbalance method -> out_dir/results/imbalance.md / .csv
add --limit 5 to smoke-test. Trains with Phase 1's train.py (imported, unchanged); runs land in Phase 1's out_dir."""
import argparse
import sys

import numpy as np
import pandas as pd

from common import UP, load, patched                          # first: puts Phase 1's folder on sys.path
import preds_io                                               # Phase 1

METHODS = {"none": None, "cw": "class weights", "ros": "random oversampling", "smote": "SMOTE"}


def neural(a, cfg):
    """Phase 1 train.py on the winner, with the loss / batch sampler patched in."""
    import train                                              # Phase 1
    w = UP["winners"]
    head = w.get("fusion_head", w["head"])
    tag = {"ce": "ce", "ros": "ce_ros", "cbfocal": "cbfocal"}[a.train]
    name = f"fus-{w['set']}-{w['fusion']}-{head}-{tag}"
    beta = UP.get("imbalance", {}).get("cb_beta", 0.9999)
    Y = {}
    orig_smoke, orig_batches, Orig = train.smoke, train.batches, train.Criterion

    def smoke(df, limit):                                     # keep the labels, aligned with the feature rows
        b = orig_smoke(df, limit)
        Y["y"] = b["y"].to_numpy(np.int64)
        return b

    def batches(idx, bs, rng=None):                           # rng is only given for training batches
        if a.train == "ros" and rng is not None:
            yy = Y["y"][idx]
            p = 1.0 / np.bincount(yy)[yy]
            idx = rng.choice(idx, len(idx), replace=True, p=p / p.sum())
        yield from orig_batches(idx, bs, rng)

    class Criterion(Orig):
        def __init__(self, loss, y_train, k, cfg_, device):
            super().__init__("focal" if a.train == "cbfocal" else loss, y_train, k, cfg_, device)
            self.cb = None
            if a.train == "cbfocal":
                import torch
                n = np.bincount(np.asarray(y_train), minlength=k).astype(float)
                wt = np.where(n > 0, (1 - beta) / (1 - beta ** np.maximum(n, 1)), 0.0)
                self.cb = torch.tensor(wt / wt.sum() * (n > 0).sum(), dtype=torch.float32, device=device)

        def one(self, logits, y):
            if self.cb is None:
                return super().one(logits, y)
            lp = logits.log_softmax(-1)
            pt = lp.gather(1, y[:, None]).squeeze(1)
            return (-self.cb[y] * (1 - pt.exp()) ** self.gamma * pt).mean()

    argv = ["train.py", "--set", w["set"], "--fusion", w["fusion"], "--head", head, "--loss", "ce", "--name", name]
    argv += ["--limit", str(a.limit)] if a.limit else []
    old = sys.argv
    sys.argv = argv
    try:
        with patched(train, smoke=smoke, batches=batches, Criterion=Criterion):
            train.main()
    finally:
        sys.argv = old
    rd = preds_io.run_dir(cfg, name)
    if (rd / "run.json").exists():                            # record what was really done (train.py wrote loss "ce")
        m = preds_io.meta(cfg, name)
        m |= {"loss": {"ce": "ce", "ros": "ce+ros", "cbfocal": "cbfocal"}[a.train], "extra": "imbalance",
              "imbalance": {"ce": "none", "ros": "random oversampling", "cbfocal": f"class-balanced focal, beta {beta}"}[a.train]}
        preds_io.write_meta(cfg, name, m)


def smote(a, cfg):
    from imblearn.over_sampling import SMOTE, RandomOverSampler
    from imblearn.pipeline import make_pipeline
    from sklearn.linear_model import LogisticRegression
    from sklearn.neural_network import MLPClassifier
    from sklearn.preprocessing import StandardScaler

    from data import assign_splits, cv_folds, smoke, table   # Phase 1
    from features import assemble, pooled

    w = UP["winners"]
    encs = {m: e for m, e in cfg["sets"][w["set"]].items() if e}
    base = smoke(table(cfg), a.limit)
    X, Mk, P, spec, metas = assemble(cfg, base, encs)
    mods = list(spec)
    F = np.concatenate([pooled(X, Mk, m, spec[m]["kind"]) * P[:, [j]] for j, m in enumerate(mods)]
                       + [P.astype(np.float32)], 1)
    del X, Mk
    y, k = base["y"].to_numpy(), len(cfg["classes"])
    usable = P.any(1)
    folds = cv_folds(cfg, None)
    for clf_name in ("logreg", "mlp"):
        for meth in METHODS:
            if clf_name == "mlp" and meth == "cw":            # sklearn's MLP has no class weights
                continue
            run = f"imb-pooled-{w['set']}-{clf_name}-{meth}"
            if preds_io.skip_done(cfg, run, folds):
                continue
            ns = {}
            for fold in folds:
                df = assign_splits(base, cfg, fold, None)
                part = df["part"].to_numpy()
                idx = {s: np.flatnonzero((part == s) & usable) for s in ("train", "val", "test")}
                ytr = y[idx["train"]]
                cnt = np.bincount(ytr, minlength=k)
                grow = {c: int(cnt.max()) for c in range(k) if 2 <= cnt[c] < cnt.max()}   # SMOTE needs >= 2 per class
                steps = [StandardScaler()]
                if meth == "ros":
                    steps.append(RandomOverSampler(random_state=fold))
                if meth == "smote" and grow:
                    kn = int(min(5, min(cnt[c] for c in grow) - 1))
                    steps.append(SMOTE(sampling_strategy=grow, k_neighbors=kn, random_state=fold))
                if clf_name == "logreg":
                    steps.append(LogisticRegression(max_iter=3000, C=1.0, class_weight="balanced" if meth == "cw" else None))
                else:
                    steps.append(MLPClassifier((256,), early_stopping=True, max_iter=200, random_state=0))
                clf = make_pipeline(*steps).fit(F[idx["train"]], ytr)
                for s in ("val", "test"):
                    Pp = np.zeros((len(idx[s]), k), np.float32)
                    Pp[:, clf.classes_] = clf.predict_proba(F[idx[s]])
                    preds_io.save(cfg, run, 0, fold, s, df.iloc[idx[s]], Pp)
                ns[f"fold{fold}"] = {s: int(len(v)) for s, v in idx.items()}
                print(f"{run} fold {fold} done", flush=True)
            preds_io.write_meta(cfg, run, {
                "run": run, "kind": "baseline", "extra": "imbalance", "imbalance": METHODS[meth] or "none",
                "modalities": mods, "encoders": encs, "set": w["set"], "fusion": "concat", "head": clf_name,
                "loss": "-", "loco": None, "train_frac": 1, "folds": folds, "encoder_meta": metas,
                "contaminated_on": [], "n": ns})
            print(f"{run} done", flush=True)


def report(a, cfg):
    from evaluate import per_file                             # Phase 1
    w = UP["winners"]
    head = w.get("fusion_head", w["head"])
    pre = f"fus-{w['set']}-{w['fusion']}-{head}-"
    names = {"ce": "CE (no rebalancing)", "ls": "label smoothing", "wce": "weighted CE", "focal": "focal",
             "la": "logit adjustment", "focal_sc": "focal + supervised contrastive", "ce_ros": "CE + random oversampling",
             "cbfocal": "class-balanced focal"}
    runs = [(pre + t, "neural (winner)", lbl) for t, lbl in names.items()]
    runs += [(f"imb-pooled-{w['set']}-{c}-{m}", f"pooled {c}", METHODS[m] or "none")
             for c in ("logreg", "mlp") for m in METHODS if not (c == "mlp" and m == "cw")]
    classes = cfg["classes"]
    rows = []
    for run, model, method in runs:
        fs = [p for _, _, sp, v, p in preds_io.files(cfg, run) if sp == "test" and not v]
        if not fs:
            continue
        ms = [per_file(cfg, preds_io.load(p))["all"] for p in fs]
        r = {"model": model, "method": method, "run": run}
        for key in ["f1_macro", "uar", "accuracy"] + [f"f1_{c}" for c in classes]:
            v = np.array([m.get(key, np.nan) for m in ms], float)
            r[key] = np.nanmean(v)
            r[key + "_std"] = np.nanstd(v)
        rows.append(r)
    if not rows:
        raise SystemExit("no imbalance runs finished yet")
    T = pd.DataFrame(rows)
    res = cfg["out"] / "results"
    res.mkdir(parents=True, exist_ok=True)
    T.to_csv(res / "imbalance.csv", index=False)
    cols = ["f1_macro", "uar", "accuracy"] + [f"f1_{c}" for c in classes]
    head_row = "| model | method | " + " | ".join(c.replace("f1_", "F1 ") for c in cols) + " |"
    lines = ["# Class imbalance: per-class test F1 (mean ± std over folds x seeds)", "",
             "Same 5-fold speaker-grouped splits as Phase 1. Rare classes (fear, disgust, surprise) are where rebalancing"
             " should show; macro-F1 and UAR weight every class equally.", "", head_row,
             "|" + "---|" * (len(cols) + 2)]
    for _, r in T.iterrows():
        lines.append(f"| {r['model']} | {r['method']} | "
                     + " | ".join(f"{r[c]:.3f} ± {r[c + '_std']:.3f}" for c in cols) + " |")
    (res / "imbalance.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines))
    print(f"\n-> {res / 'imbalance.md'}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--train", choices=["ce", "ros", "cbfocal"])
    ap.add_argument("--smote", action="store_true")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    if a.train:
        neural(a, load(a.limit))     # train.main() loads its own config; load() here only for the meta update
    if a.smote:
        smote(a, load(a.limit))
    if a.report:
        report(a, load(a.limit))


if __name__ == "__main__":
    main()
