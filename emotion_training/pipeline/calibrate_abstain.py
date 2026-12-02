"""Calibration + selective prediction on saved fusion logits (fusion_train.py outputs).

Validation logits only (no test).  Cross-fitting: the val clips of each corpus are split into 2 folds BY GROUP (video /
session / actor); calibration is fit on one fold and evaluated on the other, both directions, over all seeds.
Mondrian = one calibrator per presence pattern (A, T, AT), fit on the pooled folds of ALL corpora that have that pattern
(deployment does not know the corpus).  For comparison a per-(corpus, pattern) 'oracle' calibrator is also reported.

Per (corpus, pattern) and method:
  raw        softmax as trained
  temp       one temperature per pattern (minimises NLL on the calibration fold)
  temp+aps   temperature, then split-conformal APS prediction sets at alpha in {0.1, 0.2}: empirical coverage (target 1-alpha),
             mean set size, share of singleton sets (the model 'commits')
  abstain    max-probability threshold chosen on the calibration fold to reach TARGET_ACC accuracy among answered clips;
             reports achieved accuracy and coverage on the other fold (does the promise transfer?)
Output: probe_cache/fusion_full/calibration_<name>.csv and a printed summary.
Run (venv): emb/Scripts/python calibrate_abstain.py --name B_noaux [--target-acc 0.8]
"""
import argparse
import zlib

import numpy as np
import pandas as pd
import torch
import torch.nn.functional as F

from bench_common import CACHE
from fusion_data import manifest
from fusion_train import ece

OUT = CACHE / "fusion_full"
PATTERNS = ["A", "T", "V", "AT", "AV", "TV", "ATV"]  # V patterns exist in fusion3.py outputs only
CORPORA = ["mosei", "iemocap", "cremad", "ravdess"]
ALPHAS = [0.1, 0.2]


def fit_temp(lg, y):
    t = torch.zeros(1, requires_grad=True)  # log temperature
    opt = torch.optim.LBFGS([t], lr=0.5, max_iter=60)
    L, Y = torch.tensor(lg), torch.tensor(y)

    def closure():
        opt.zero_grad()
        loss = F.cross_entropy(L / t.exp(), Y)
        loss.backward()
        return loss
    opt.step(closure)
    return float(t.exp())


def nll(p, y):
    return float(-np.log(np.clip(p[np.arange(len(y)), y], 1e-9, 1)).mean())


def softmax(lg, T=1.0):
    return F.softmax(torch.tensor(lg) / T, -1).numpy()


def aps_scores(p, y):
    o = np.argsort(-p, 1)
    cs = np.cumsum(np.take_along_axis(p, o, 1), 1)
    rank = np.argmax(o == y[:, None], 1)
    return cs[np.arange(len(y)), rank]  # cumulative mass up to and including the true label


def aps_sets(p, q):
    o = np.argsort(-p, 1)
    cs = np.cumsum(np.take_along_axis(p, o, 1), 1)
    k = (cs < q).sum(1) + 1  # smallest prefix whose mass reaches q
    return np.minimum(k, p.shape[1]), o


def conf_eval(pc, yc, pe, ye, alpha):
    s = aps_scores(pc, yc)
    n = len(s)
    q = np.quantile(s, min(1.0, np.ceil((n + 1) * (1 - alpha)) / n), method="higher")
    k, o = aps_sets(pe, q)
    covered = np.array([ye[i] in o[i, :k[i]] for i in range(len(ye))])
    return float(covered.mean()), float(k.mean()), float((k == 1).mean())


def abstain_eval(pc, yc, pe, ye, target):
    conf, ok = pc.max(1), pc.argmax(1) == yc
    o = np.argsort(-conf)
    acc = np.cumsum(ok[o]) / np.arange(1, len(o) + 1)
    good = np.where(acc >= target)[0]
    if len(good) == 0:
        return np.nan, 0.0, 0.0
    tau = conf[o][good.max()]
    take = pe.max(1) >= tau
    return (float((pe.argmax(1) == ye)[take].mean()) if take.any() else np.nan), float(take.mean()), float(tau)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--target-acc", type=float, default=0.8)
    a = ap.parse_args()
    man = manifest().set_index("sample_id")
    rows = []
    seeds = sorted(int(p.stem.split("_s")[-1].split("_")[0]) for p in OUT.glob(f"{a.name}_s*_val.npz"))
    for seed in seeds:
        z = np.load(OUT / f"{a.name}_s{seed}_val.npz", allow_pickle=True)
        D = {}
        for c in CORPORA:
            for p in PATTERNS:
                if f"{c}_{p}_logits" in z:
                    ids = z[f"{c}_{p}_ids"]
                    key = "session_id" if c == "iemocap" else "group_id"  # IEMOCAP val is one session: fold by dialog
                    grp = np.array([man.at[i, key] for i in ids])
                    fold = np.array([zlib.crc32(g.encode()) % 2 for g in grp])
                    D[(c, p)] = (z[f"{c}_{p}_logits"], z[f"{c}_{p}_y"], fold)
        for cal_fold in (0, 1):
            for p in PATTERNS:
                keys = [k for k in D if k[1] == p]
                if not keys:
                    continue
                cl = np.concatenate([D[k][0][D[k][2] == cal_fold] for k in keys])
                cy = np.concatenate([D[k][1][D[k][2] == cal_fold] for k in keys])
                T_pool = fit_temp(cl, cy)
                for k in keys:
                    lg, y, fo = D[k]
                    m_c, m_e = fo == cal_fold, fo != cal_fold
                    if m_c.sum() < 30 or m_e.sum() < 30:
                        continue
                    T_or = fit_temp(lg[m_c], y[m_c])
                    for meth, T in (("raw", 1.0), ("temp", T_pool), ("temp_oracle", T_or)):
                        pe, pc = softmax(lg[m_e], T), softmax(lg[m_c], T)
                        r = dict(seed=seed, fold=cal_fold, corpus=k[0], pattern=p, method=meth, T=T, n_eval=int(m_e.sum()),
                                 ece=ece(pe, y[m_e]), nll=nll(pe, y[m_e]))
                        if meth == "temp":
                            for al in ALPHAS:
                                cov, size, single = conf_eval(pc, y[m_c], pe, y[m_e], al)
                                r.update({f"cov_{al}": cov, f"size_{al}": size, f"single_{al}": single})
                            acc, cvg, tau = abstain_eval(pc, y[m_c], pe, y[m_e], a.target_acc)
                            r.update(abst_acc=acc, abst_cov=cvg, abst_tau=tau)
                        rows.append(r)
    df = pd.DataFrame(rows)
    df.to_csv(OUT / f"calibration_{a.name}.csv", index=False)
    pd.set_option("display.width", 220)
    g = df.groupby(["corpus", "pattern", "method"])[["T", "ece", "nll"]].mean().round(3)
    print(f"\n{a.name}: calibration (val, cross-fitted by group; mean over {len(seeds)} seeds x 2 folds)")
    print(g.to_string())
    t = df[df.method == "temp"].groupby(["corpus", "pattern"])[[c for c in df.columns if c.startswith(("cov_", "size_", "single_", "abst_"))]].mean().round(3)
    print(f"\nconformal APS (coverage should be >= 1-alpha) and abstention (target acc {a.target_acc} among answered):")
    print(t.to_string())


if __name__ == "__main__":
    main()
