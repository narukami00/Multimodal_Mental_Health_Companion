"""Paired v1-vs-v0 comparison on the person-grouped out-of-fold predictions (identical clips, same folds).

For each corpus x pattern: macro-F1 of each recipe's 3-seed ensemble and the difference with a 95% cluster bootstrap
(resampling groups: actors / videos / IEMOCAP dialogue groups) - 1000 resamples.  Valence (3-class head) is compared the
same way.  Reads probe_cache/v1/grouped/<a>_oof.npz and <b>_oof.npz; writes <b>_vs_<a>.json there.
Run (venv): emb/Scripts/python compare_grouped.py v0r v1
"""
import json
import sys

import numpy as np
from sklearn.metrics import f1_score

import train_v1 as T
from grouped_v1 import folds

PAIRS = [("ravdess", "A"), ("ravdess", "AV"), ("cremad", "A"), ("cremad", "AV"), ("iemocap", "A"), ("iemocap", "AT"),
         ("iemocap", "ATV"), ("mosei", "A"), ("mosei", "T"), ("mosei", "AT"), ("mosei", "ATV")]


def boot(y, pa, pb, groups, n=1000, seed=0):
    rng = np.random.default_rng(seed)
    ug = np.unique(groups)
    pos = {g: np.where(groups == g)[0] for g in ug}
    d = []
    for _ in range(n):
        idx = np.concatenate([pos[g] for g in rng.choice(ug, len(ug))])
        d.append(f1_score(y[idx], pb[idx], average="macro") - f1_score(y[idx], pa[idx], average="macro"))
    return float(np.percentile(d, 2.5)), float(np.percentile(d, 97.5))


def main():
    a, b = sys.argv[1], sys.argv[2]
    za, zb = (np.load(T.OUT / "grouped" / f"{n}_oof.npz") for n in (a, b))
    assert (za["idx"] == zb["idx"]).all(), "different scored rows"
    D = T.load_or_build("cremad,ravdess,iemocap,mosei,meld".split(","))
    idx = za["idx"]
    _, gid = folds(D)
    corpus, g, y7, yv = D["corpus"][idx], gid[idx], D["y"][idx], D["val"][idx]
    out = []
    for head, y in (("l7", y7), ("lv", yv)):
        for c, p in PAIRS:
            ea, eb = np.nanmean(za[f"{p}_{head}"], 0), np.nanmean(zb[f"{p}_{head}"], 0)
            m = (corpus == c) & np.isfinite(ea[:, 0]) & np.isfinite(eb[:, 0]) & (y >= 0)
            if m.sum() < 30:
                continue
            pa, pb = ea[m].argmax(1), eb[m].argmax(1)
            fa, fb = f1_score(y[m], pa, average="macro"), f1_score(y[m], pb, average="macro")
            lo, hi = boot(y[m], pa, pb, g[m])
            out.append(dict(head=head, corpus=c, pattern=p, n=int(m.sum()), clusters=int(len(np.unique(g[m]))),
                            **{a: float(fa), b: float(fb)}, diff=float(fb - fa), ci=[lo, hi]))
            print(f"{head} {c:8s} {p:4s} n={m.sum():6d} {a}={fa:.3f} {b}={fb:.3f} diff={fb - fa:+.3f} [{lo:+.3f}, {hi:+.3f}]", flush=True)
    (T.OUT / "grouped" / f"{b}_vs_{a}.json").write_text(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
