"""Experiment 2: how fast does PER-USER adaptation improve named-emotion accuracy as the user gives corrections?

Simulation on the grouped out-of-fold 7-class logits (eval_grouped.py; the model never saw these people): for each held-out
person, draw k of their clips as 'user corrections' (true label given), fit a per-person LOGIT BIAS b (7 numbers, L2-regularised:
minimise sum CE(softmax(z + b), y) + lambda |b|^2 over the k clips), and score the person's REMAINING clips with z + b versus
the unadapted z.  k = 0 is the baseline.  10 random draws per person and k.  Persons: MOSEI video, CREMA-D / RAVDESS actor,
IEMOCAP speaker (train+val speakers: 8).  Logits: ATV (MOSEI, IEMOCAP) or AV (CREMA-D, RAVDESS), 3-seed ensemble.
A person needs >= k + 4 clips; MOSEI videos are short (median a few clips) so only k <= 3 is possible there.
Reported per corpus and k: pooled accuracy and macro-F1 on the remaining clips (adapted vs not), paired accuracy difference with a
95% CI from a bootstrap over persons.   -> fusion_full/personal_adapt.csv
Caveat: acted actors perform every class equally, so there the bias learns expression style, not a class prior; MOSEI/IEMOCAP
persons have uneven class mixes, where a bias also learns the person's usual mood.
Run (venv): emb/Scripts/python eval_personal.py
"""
import numpy as np
import pandas as pd
from sklearn.metrics import f1_score

from bench_common import CACHE
from fused_cache import load
from fusion_data import manifest

OUT = CACHE / "fusion_full"
KS = [0, 1, 2, 3, 5, 10, 20, 40]
REPEATS, LAM = 10, 2.0
PATTERN = {"mosei": "ATV", "iemocap": "ATV", "cremad": "AV", "ravdess": "AV"}


def fit_bias(z, y, steps=40, lr=0.3):
    """z [k,7] logits, y [k] labels -> bias [7] (gradient descent on sum CE + LAM |b|^2)."""
    b = np.zeros(7)
    for _ in range(steps):
        p = np.exp(z + b - (z + b).max(1, keepdims=True))
        p /= p.sum(1, keepdims=True)
        g = p.sum(0) - np.bincount(y, minlength=7) + 2 * LAM * b
        b -= lr * g / (len(y) + LAM)
    return b


def main():
    C = load()
    meta = C["meta"]
    Z = np.load(OUT / "grouped_oof.npz")
    rows = Z["idx"]
    m = meta.iloc[rows].reset_index(drop=True)
    y = C["y"][rows]
    person = manifest().set_index("sample_id").person_id.loc[m.sample_id].values
    person = np.where(person == "", m.group_id.values, person)
    rng = np.random.RandomState(0)
    res = []
    for c, pat in PATTERN.items():
        L = np.nanmean(Z[pat], axis=0)
        ok = (m.corpus.values == c) & np.isfinite(L[:, 0])
        idx_by_p = {p: np.where(ok & (person == p))[0] for p in np.unique(person[ok])}
        per_k = {}
        for k in KS:
            store = {}  # person -> (y, base_pred, adapted_pred) over repeats
            for p, ii in idx_by_p.items():
                if len(ii) < k + 4:
                    continue
                ys, pb, pa = [], [], []
                for _ in range(REPEATS if k > 0 else 1):
                    perm = rng.permutation(ii)
                    lab, rest = perm[:k], perm[k:]
                    b = fit_bias(L[lab], y[lab]) if k > 0 else np.zeros(7)
                    ys.append(y[rest])
                    pb.append(L[rest].argmax(1))
                    pa.append((L[rest] + b).argmax(1))
                store[p] = (np.concatenate(ys), np.concatenate(pb), np.concatenate(pa))
            per_k[k] = store
        for k in KS:
            store = per_k[k]
            if len(store) < 3:
                continue
            ps = list(store)
            Y, PB, PA = (np.concatenate([store[p][i] for p in ps]) for i in range(3))
            rb = np.random.RandomState(1)
            diffs = []
            for _ in range(200):
                take = rb.choice(len(ps), len(ps))
                yy = np.concatenate([store[ps[t]][0] for t in take])
                aa = np.concatenate([store[ps[t]][2] for t in take])
                bb = np.concatenate([store[ps[t]][1] for t in take])
                diffs.append((aa == yy).mean() - (bb == yy).mean())
            lo, hi = np.percentile(diffs, [2.5, 97.5])
            res.append(dict(corpus=c, k=k, n_persons=len(ps), n_eval=len(Y), acc_base=float((PB == Y).mean()), acc_adapted=float((PA == Y).mean()),
                            f1_base=f1_score(Y, PB, average="macro"), f1_adapted=f1_score(Y, PA, average="macro"),
                            diff_acc=float((PA == Y).mean() - (PB == Y).mean()), ci_lo=lo, ci_hi=hi))
    d = pd.DataFrame(res)
    d.to_csv(OUT / "personal_adapt.csv", index=False)
    pd.set_option("display.width", 240)
    d["diff acc [95% CI]"] = d.apply(lambda r: f"{r.diff_acc:+.3f} [{r.ci_lo:+.3f},{r.ci_hi:+.3f}]", axis=1)
    print("per-user bias adaptation: accuracy / macro-F1 on the person's remaining clips vs number of corrections k\n")
    print(d[["corpus", "k", "n_persons", "n_eval", "acc_base", "acc_adapted", "f1_base", "f1_adapted", "diff acc [95% CI]"]].round(3).to_string(index=False))


if __name__ == "__main__":
    main()
