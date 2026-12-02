"""All metrics from per-clip probabilities (numpy / scikit-learn only).

compute(y, P, classes) -> flat dict:
  headline   accuracy (= WA in speech-emotion papers), uar (= UA, balanced accuracy, macro recall),
             f1_macro, f1_weighted (MELD's convention), f1_micro, precision_macro/weighted, recall_macro/weighted
  ranking    auc_ovr_macro, auc_ovr_weighted, auc_ovo_macro (insensitive to imbalance), ap_macro (PR-AUC)
  agreement  kappa, mcc, top2
  confidence ece, brier, nll
  per class  precision_<c>, recall_<c>, f1_<c>, support_<c>, auc_<c>, ap_<c>
  confusion  confusion (JSON list, rows = true class)
AUC / AP are computed over the classes present in y (a class with no positives has no ROC curve).
bootstrap_ci(...) resamples speakers (groups), not clips, as the report recommends."""
import json
import warnings

import numpy as np
from sklearn.metrics import (accuracy_score, average_precision_score, balanced_accuracy_score, cohen_kappa_score,
                             confusion_matrix, f1_score, matthews_corrcoef, precision_recall_fscore_support,
                             roc_auc_score)

# a test set without some class (CREMA-D has no surprise, small folds) while the model still predicts it: expected
warnings.filterwarnings("ignore", message="y_pred contains classes not in y_true")


def ece(P, y, bins=15):
    conf, ok = P.max(1), P.argmax(1) == y
    e = 0.0
    for lo, hi in zip(np.linspace(0, 1, bins + 1)[:-1], np.linspace(0, 1, bins + 1)[1:]):
        m = (conf > lo) & (conf <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return float(e)


def reliability(P, y, bins=15):
    """-> bin centres, accuracy per bin, confidence per bin, count per bin (for reliability diagrams)."""
    conf, ok = P.max(1), P.argmax(1) == y
    edges = np.linspace(0, 1, bins + 1)
    acc, cf, n = [], [], []
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (conf > lo) & (conf <= hi)
        acc.append(ok[m].mean() if m.any() else np.nan)
        cf.append(conf[m].mean() if m.any() else np.nan)
        n.append(int(m.sum()))
    return (edges[:-1] + edges[1:]) / 2, np.array(acc), np.array(cf), np.array(n)


def compute(y, P, classes, bins=15):
    y, P = np.asarray(y, int), np.asarray(P, float)
    P = P / np.clip(P.sum(1, keepdims=True), 1e-12, None)
    k = len(classes)
    pred = P.argmax(1)
    labels = list(range(k))
    r = {"n": len(y), "accuracy": accuracy_score(y, pred), "uar": balanced_accuracy_score(y, pred),
         "f1_macro": f1_score(y, pred, average="macro", labels=np.unique(y), zero_division=0),
         "f1_weighted": f1_score(y, pred, average="weighted", zero_division=0),
         "f1_micro": f1_score(y, pred, average="micro", zero_division=0),
         "kappa": cohen_kappa_score(y, pred), "mcc": matthews_corrcoef(y, pred),
         "top2": float(np.mean([yy in np.argsort(-p)[:2] for yy, p in zip(y, P)])),
         "ece": ece(P, y, bins), "brier": float(np.mean(((P - np.eye(k)[y]) ** 2).sum(1))),
         "nll": float(-np.mean(np.log(np.clip(P[np.arange(len(y)), y], 1e-12, None))))}
    present = np.unique(y)
    for avg in ("macro", "weighted"):
        p, rc, _, _ = precision_recall_fscore_support(y, pred, labels=present, average=avg, zero_division=0)
        r[f"precision_{avg}"], r[f"recall_{avg}"] = p, rc
    p, rc, f, s = precision_recall_fscore_support(y, pred, labels=labels, zero_division=0)
    for i, c in enumerate(classes):
        r |= {f"precision_{c}": p[i], f"recall_{c}": rc[i], f"f1_{c}": f[i], f"support_{c}": int(s[i])}
    if len(present) >= 2:
        Pp = P[:, present] / np.clip(P[:, present].sum(1, keepdims=True), 1e-12, None)
        yy = np.searchsorted(present, y)
        try:
            if len(present) == 2:
                r["auc_ovr_macro"] = r["auc_ovr_weighted"] = r["auc_ovo_macro"] = roc_auc_score(yy, Pp[:, 1])
            else:
                r["auc_ovr_macro"] = roc_auc_score(yy, Pp, multi_class="ovr", average="macro")
                r["auc_ovr_weighted"] = roc_auc_score(yy, Pp, multi_class="ovr", average="weighted")
                r["auc_ovo_macro"] = roc_auc_score(yy, Pp, multi_class="ovo", average="macro")
        except ValueError:
            pass
        aps = []
        for i in present:
            pos = (y == i).astype(int)
            if 0 < pos.sum() < len(y):
                r[f"auc_{classes[i]}"] = roc_auc_score(pos, P[:, i])
                r[f"ap_{classes[i]}"] = average_precision_score(pos, P[:, i])
                aps.append(r[f"ap_{classes[i]}"])
        if aps:
            r["ap_macro"] = float(np.mean(aps))
    r["confusion"] = json.dumps(confusion_matrix(y, pred, labels=labels).tolist())
    return {kk: (float(v) if isinstance(v, (np.floating, np.integer)) else v) for kk, v in r.items()}


HEADLINE = ("accuracy", "uar", "f1_macro", "f1_weighted", "precision_macro", "recall_macro", "auc_ovr_macro",
            "auc_ovo_macro", "ap_macro", "kappa", "mcc", "ece")


def bootstrap_ci(y, P, groups, classes, n_boot=1000, alpha=0.05, seed=0, keys=("f1_macro", "uar", "accuracy", "f1_weighted")):
    """Percentile CI by resampling speakers (groups) with replacement."""
    rng = np.random.default_rng(seed)
    y, P, groups = np.asarray(y), np.asarray(P), np.asarray(groups)
    ug = np.unique(groups)
    rows = {g: np.flatnonzero(groups == g) for g in ug}
    vals = {k: [] for k in keys}
    for _ in range(n_boot):
        ix = np.concatenate([rows[g] for g in rng.choice(ug, len(ug), replace=True)])
        pred = P[ix].argmax(1)
        yy = y[ix]
        f = {"f1_macro": lambda: f1_score(yy, pred, average="macro", labels=np.unique(yy), zero_division=0),
             "uar": lambda: balanced_accuracy_score(yy, pred), "accuracy": lambda: accuracy_score(yy, pred),
             "f1_weighted": lambda: f1_score(yy, pred, average="weighted", zero_division=0)}
        for k in keys:
            vals[k].append(f[k]())
    return {f"{k}_ci_lo": float(np.quantile(v, alpha / 2)) for k, v in vals.items()} | \
           {f"{k}_ci_hi": float(np.quantile(v, 1 - alpha / 2)) for k, v in vals.items()}


if __name__ == "__main__":
    rng = np.random.default_rng(0)
    cls = ["a", "b", "c"]
    y = rng.integers(0, 3, 300)
    P = np.eye(3)[y] * 0.6 + rng.random((300, 3)) * 0.4
    m = compute(y, P, cls)
    assert m["accuracy"] > 0.9 and m["auc_ovr_macro"] > 0.95 and 0 <= m["ece"] <= 1 and m["support_a"] == (y == 0).sum()
    perfect = compute(y, np.eye(3)[y], cls)
    assert perfect["f1_macro"] == 1 and perfect["ece"] == 0 and perfect["mcc"] == 1
    y2 = np.array([0, 0, 1, 1])                                    # class "c" absent: AUC over present classes only
    m2 = compute(y2, np.array([[.9, .1, 0], [.6, .3, .1], [.2, .7, .1], [.4, .5, .1]]), cls)
    assert m2["auc_ovr_macro"] == 1.0 and "auc_c" not in m2 and m2["support_c"] == 0
    ci = bootstrap_ci(y, P, rng.integers(0, 20, 300), cls, n_boot=200)
    assert ci["f1_macro_ci_lo"] <= m["f1_macro"] <= ci["f1_macro_ci_hi"]
    print("metrics.py ok")
