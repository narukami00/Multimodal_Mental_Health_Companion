"""Report data for a grouped_v1.py run (default: v1m, the deployed recipe), in the formats docs/report/figures/src/make_figures.py
reads, with the same definitions as the first model's report scripts (eval_grouped_report.py, eval_grouped_va_report.py):

  grouped_paired.csv      paired gain of the richer pattern (ensemble macro-F1, 95% cluster-bootstrap CI over actors / videos /
                          IEMOCAP sessions, per-seed min / max of the gain)
  calibration_ATV_all.csv ECE of the 3-seed ensemble per fold x corpus x pattern: raw softmax vs one temperature per pattern
                          cross-fitted on the other folds (all corpora pooled), as deployed
  report_v1.json          valence head vs valence derived from the 7-class output (identical clips, CI), and abstention at target
                          precision 0.7 (cross-fitted temperature and per-predicted-class thresholds, pooled over MOSEI+IEMOCAP):
                          valence head vs 7-class head, share answered, precision, share of truly negative clips given a
                          negative answer, and the mix of the answers

Run (venv): emb/Scripts/python report_data_v1.py [--name v1m] [--out <dir>]
"""
import argparse
import csv
import json
from pathlib import Path

import numpy as np
import torch
from sklearn.metrics import f1_score

import train_v1 as T
from calibrate_abstain import fit_temp
from fusion_data import manifest
from fusion_train import ece
from grouped_v1 import SCORED, folds

NEG7 = [2, 3, 4, 5]  # sad, angry, fear, disgust


def softmax(x):
    return torch.softmax(torch.tensor(x), -1).numpy()


def derived_valence(p7):
    return np.stack([p7[:, NEG7].sum(1), p7[:, 0], p7[:, [1, 6]].sum(1)], 1)


def boot(fn, groups, n=1000, seed=0):
    rng = np.random.default_rng(seed)
    ug = np.unique(groups)
    idx = [np.where(groups == g)[0] for g in ug]
    vals = [fn(np.concatenate([idx[i] for i in rng.integers(0, len(ug), len(ug))])) for _ in range(n)]
    return float(np.percentile(vals, 2.5)), float(np.percentile(vals, 97.5))


def thresholds_k(p, y, target, k, min_answers=10, min_n=20):
    conf, pr = p.max(1), p.argmax(1)
    taus = np.full(k, np.inf)
    for c in range(k):
        m = pr == c
        if m.sum() < min_n:
            continue
        o = np.argsort(-conf[m])
        prec = np.cumsum((pr[m] == y[m])[o]) / np.arange(1, m.sum() + 1)
        good = np.where((prec >= target) & (np.arange(1, m.sum() + 1) >= min_answers))[0]
        if len(good):
            taus[c] = conf[m][o][good.max()]
    return taus


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", default="v1m")
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    out = T.OUT / "grouped" / f"{a.name}_report_data" if a.out is None else Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    rep = json.loads((T.OUT / "grouped" / f"{a.name}_report.json").read_text())
    Z = np.load(T.OUT / "grouped" / f"{a.name}_oof.npz")
    D = T.load_or_build(rep["args"]["face"].split(","))
    _, gid = folds(D)
    # bootstrap clusters as in the first model's report: IEMOCAP by dialogue (manifest session_id), others by actor / video
    sess = manifest().set_index("sample_id").session_id.reindex(D["meta"].sample_id).fillna("").values
    clusters = np.where(D["corpus"] == "iemocap", sess, gid)
    idx, fold = Z["idx"], Z["fold"]
    corpus, y7, yv, g = D["corpus"][idx], D["y"][idx], D["val"][idx], clusters[idx]
    seeds = Z["A_l7"].shape[0]
    ens = {k: np.nanmean(Z[k], 0) for k in Z.files if k not in ("idx", "fold")}

    # ---- paired gains
    rows = []
    for c, pa, pb in [("ravdess", "A", "AV"), ("cremad", "A", "AV"), ("iemocap", "AT", "ATV"), ("mosei", "AT", "ATV"),
                      ("iemocap", "A", "AT"), ("mosei", "A", "AT")]:
        m = np.where((corpus == c) & np.isfinite(ens[f"{pa}_l7"][:, 0]) & np.isfinite(ens[f"{pb}_l7"][:, 0]) & (y7 >= 0))[0]
        pa_, pb_ = ens[f"{pa}_l7"][m].argmax(1), ens[f"{pb}_l7"][m].argmax(1)
        yy = y7[m]

        def gain(t, yy=yy, pa_=pa_, pb_=pb_):
            return f1_score(yy[t], pb_[t], average="macro") - f1_score(yy[t], pa_[t], average="macro")
        lo, hi = boot(gain, g[m])
        per_seed = [f1_score(yy, Z[f"{pb}_l7"][s][m].argmax(1), average="macro")
                    - f1_score(yy, Z[f"{pa}_l7"][s][m].argmax(1), average="macro") for s in range(seeds)]
        rows.append(dict(corpus=c, comparison=f"{pb} - {pa}", n=len(m), clusters=len(np.unique(g[m])),
                         f1_rich=f1_score(yy, pb_, average="macro"), f1_poor=f1_score(yy, pa_, average="macro"),
                         diff_ensemble=gain(np.arange(len(m))), ci_lo=lo, ci_hi=hi,
                         per_seed_min=min(per_seed), per_seed_max=max(per_seed)))
    with open(out / "grouped_paired.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)

    # ---- calibration: raw vs cross-fitted temperature per pattern
    cal_rows = []
    for p in T.ALL_PATTERNS:
        L = ens[f"{p}_l7"]
        have = np.isfinite(L[:, 0]) & (y7 >= 0)
        for k in range(5):
            tr, ev_all = have & (fold != k), have & (fold == k)
            if tr.sum() < 200 or ev_all.sum() == 0:
                continue
            tmp = fit_temp(L[tr], y7[tr])
            for c in SCORED:
                ev = ev_all & (corpus == c)
                if ev.sum() < 50:
                    continue
                for meth, t in (("raw", 1.0), ("temp", tmp)):
                    cal_rows.append(dict(seed="ens", fold=k, corpus=c, pattern=p, method=meth, T=float(t), n_eval=int(ev.sum()),
                                         ece=ece(softmax(L[ev] / t), y7[ev])))
    with open(out / "calibration_ATV_all.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(cal_rows[0]))
        w.writeheader()
        w.writerows(cal_rows)

    # ---- valence head vs derived, ATV and AT
    res = {"valence": {}, "abstain": {}, "temps_oof": {}}
    for c in ("mosei", "iemocap"):
        for pat in ("ATV", "AT"):
            lv, l7 = ens[f"{pat}_lv"], ens[f"{pat}_l7"]
            ii = np.where((corpus == c) & np.isfinite(lv[:, 0]) & (yv >= 0))[0]
            yy, pd_, pq = yv[ii], lv[ii].argmax(1), derived_valence(softmax(l7[ii])).argmax(1)

            def diff(t, yy=yy, pd_=pd_, pq=pq):
                return f1_score(yy[t], pd_[t], average="macro") - f1_score(yy[t], pq[t], average="macro")
            lo, hi = boot(diff, g[ii], n=300)
            res["valence"][f"{c}_{pat}"] = dict(n=len(ii), direct=f1_score(yy, pd_, average="macro"),
                                                derived=f1_score(yy, pq, average="macro"), diff=diff(np.arange(len(ii))), ci=[lo, hi])

    # ---- abstention at target precision 0.7 (pooled calibration over MOSEI + IEMOCAP), valence head vs 7-class head
    for c in ("mosei", "iemocap"):
        for head in ("lv", "l7"):
            L = ens[f"ATV_{head}"]
            lab = yv if head == "lv" else y7
            k_ = 3 if head == "lv" else 7
            have = np.isfinite(L[:, 0]) & (lab >= 0) & (yv >= 0)
            ans = np.zeros(len(idx), bool)
            for k in range(5):
                ev = have & (fold == k) & (corpus == c)
                cal = have & (fold != k) & np.isin(corpus, ["mosei", "iemocap"])
                if not ev.any() or cal.sum() < 100:
                    continue
                tmp = fit_temp(L[cal], lab[cal])
                taus = thresholds_k(softmax(L[cal] / tmp), lab[cal], 0.7, k_)
                pe = softmax(L[ev] / tmp)
                ans[ev] = pe.max(1) >= taus[pe.argmax(1)]
            ii = np.where(have & (corpus == c))[0]
            pr, a_ = L[ii].argmax(1), ans[ii]
            neg = yv[ii] == 0  # truly negative valence
            neg_answer = a_ & ((pr == 0) if head == "lv" else np.isin(pr, NEG7))
            res["abstain"][f"{c}_{head}"] = dict(
                n=len(ii), answered=float(a_.mean()),
                precision=float((pr[a_] == lab[ii][a_]).mean()) if a_.any() else float("nan"),
                negative_clips_given_negative_answer=float(neg_answer[neg].mean()) if neg.any() else float("nan"),
                answer_mix={str(j): round(float((pr[a_] == j).mean()), 3) for j in range(k_)} if a_.any() else {})
    for p in T.ALL_PATTERNS:
        for h, lab in (("l7", y7), ("lv", yv)):
            L = ens[f"{p}_{h}"]
            m = np.isfinite(L[:, 0]) & (lab >= 0)
            if m.sum() > 200:
                res["temps_oof"].setdefault(p, {})[h] = float(fit_temp(L[m], lab[m]))
    (out / "report_v1.json").write_text(json.dumps(res, indent=1, default=float))
    for r in rows:
        print(f"{r['corpus']:8s} {r['comparison']:9s} n={r['n']:6d} {r['f1_poor']:.3f} -> {r['f1_rich']:.3f} "
              f"{r['diff_ensemble']:+.3f} [{r['ci_lo']:+.3f}, {r['ci_hi']:+.3f}]  seeds {r['per_seed_min']:+.3f}..{r['per_seed_max']:+.3f}")
    print(json.dumps(res, indent=1, default=float))
    by = {}
    for r in cal_rows:
        by.setdefault((r["pattern"], r["method"]), []).append(r["ece"])
    print("ECE mean raw / temp per pattern:", {p: (round(float(np.mean(by[(p, 'raw')])), 3), round(float(np.mean(by[(p, 'temp')])), 3))
                                               for p in T.ALL_PATTERNS if (p, "raw") in by})
    print("saved to", out)


if __name__ == "__main__":
    main()
