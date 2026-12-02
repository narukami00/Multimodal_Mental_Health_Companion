"""Experiment 1: are coarse 'emotion WORDS' derived from valence/arousal more reliable than the 7-class labels?
(grouped out-of-fold predictions from eval_grouped_va.py; 3-seed ensemble of logits; CIs = cluster bootstrap over videos / dialogs.)

A. VALENCE (negative / neutral / positive), MOSEI and IEMOCAP: the DIRECT valence head vs the same 3 classes DERIVED from the
   7-class probabilities (negative = sad+angry+fear+disgust, neutral, positive = happy+surprise), on identical clips.
B. EMOTION WORDS on IEMOCAP (the only corpus with valence AND arousal): 4 words from the ratings -
   'sad/tired' (negative, low arousal), 'tense/angry' (negative, mid/high arousal), 'happy/upbeat' (positive), 'calm/neutral'
   (neutral valence) - predicted DIRECTLY by (valence head, arousal head) vs DERIVED from the 7-class output
   (sad -> sad/tired; angry, fear, disgust -> tense/angry; happy, surprise -> happy/upbeat; neutral -> calm/neutral).
C. ABSTENTION on the valence head (MOSEI, IEMOCAP), cross-fitted like eval_grouped_report: temperature and per-predicted-class
   thresholds fit on the other folds, target precision 0.7: share answered, precision, and per TRUE class the share of clips that
   receive a correct answer (does the negative class get answered, unlike the 7-class head?).
Output: fusion_full/grouped_words.csv, grouped_valence_abstain.csv.   Run (venv): emb/Scripts/python eval_grouped_va_report.py
"""
import numpy as np
import pandas as pd
import torch
from sklearn.metrics import f1_score

from bench_common import CACHE
from calibrate_abstain import fit_temp
from eval_grouped_report import cluster_ci
from fused_cache import load
from fusion_data import manifest
from va_head import targets

OUT = CACHE / "fusion_full"
NEG, POS = [2, 3, 4, 5], [1, 6]  # CLASSES7 = neutral, happy, sad, angry, fear, disgust, surprise
VAL_NAMES = ["negative", "neutral", "positive"]
WORDS = ["sad/tired", "tense/angry", "happy/upbeat", "calm/neutral"]


def derived_valence(p7):
    return np.stack([p7[:, NEG].sum(1), p7[:, 0], p7[:, POS].sum(1)], 1)


def derived_words(p7):
    return np.stack([p7[:, 2], p7[:, [3, 4, 5]].sum(1), p7[:, POS].sum(1), p7[:, 0]], 1)


def words_from_heads(lv, la):
    v, a = lv.argmax(1), la.argmax(1)
    return np.where(v == 1, 3, np.where(v == 2, 2, np.where(a == 0, 0, 1)))


def words_truth(val, aro):
    return np.where(val == 1, 3, np.where(val == 2, 2, np.where(aro == 0, 0, 1)))


def softmax(x):
    return torch.softmax(torch.tensor(x), -1).numpy()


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


def per_word(pred, truth):
    return {w: (round(float(((pred == j) & (truth == j)).sum() / max(1, (pred == j).sum())), 2),
                round(float(((pred == j) & (truth == j)).sum() / max(1, (truth == j).sum())), 2)) for j, w in enumerate(WORDS)}


def main():
    C = load()
    meta = C["meta"]
    val_all, aro_all = targets(meta)
    Z = np.load(OUT / "grouped_va_oof.npz")
    rows, fold = Z["idx"], Z["fold"]
    m = meta.iloc[rows].reset_index(drop=True)
    corpus = m.corpus.values
    sess = manifest().set_index("sample_id").session_id.loc[m.sample_id].values
    cl = np.where(corpus == "iemocap", sess, m.group_id.values)
    val, aro = val_all[rows], aro_all[rows]

    def ens(p, h):
        return np.nanmean(Z[f"{p}_{h}"], axis=0)
    rows_out = []

    print("=== A. VALENCE (3 classes): direct head vs derived from the 7-class probabilities (identical clips) ===", flush=True)
    for c in ("mosei", "iemocap"):
        for pat in ("ATV", "AT", "A"):
            lv, l7 = ens(pat, "lv"), ens(pat, "l7")
            ii = np.where((corpus == c) & np.isfinite(lv[:, 0]) & (val >= 0))[0]
            if len(ii) < 100:
                continue
            pd_, pq = lv[ii].argmax(1), derived_valence(softmax(l7[ii])).argmax(1)

            def f(t):
                return f1_score(val[ii][t], pd_[t], average="macro") - f1_score(val[ii][t], pq[t], average="macro")
            lo, hi = cluster_ci(f, cl[ii], n=200)
            r = dict(part="A_valence", corpus=c, pattern=pat, n=len(ii), direct=f1_score(val[ii], pd_, average="macro"),
                     derived=f1_score(val[ii], pq, average="macro"), diff=f(np.arange(len(ii))), ci_lo=lo, ci_hi=hi)
            rows_out.append(r)
            print(f"  {c:8s} {pat:3s} n={len(ii):6d}  direct {r['direct']:.3f}  derived {r['derived']:.3f}  diff {r['diff']:+.3f} [{lo:+.3f},{hi:+.3f}]")

    print("\n=== B. EMOTION WORDS on IEMOCAP (4 words from valence+arousal ratings) ===", flush=True)
    for pat in ("ATV", "AT", "A"):
        lv, la, l7 = ens(pat, "lv"), ens(pat, "la"), ens(pat, "l7")
        ii = np.where((corpus == "iemocap") & np.isfinite(lv[:, 0]) & (val >= 0) & (aro >= 0))[0]
        if len(ii) < 100:
            continue
        truth = words_truth(val[ii], aro[ii])
        pd_, pq = words_from_heads(lv[ii], la[ii]), derived_words(softmax(l7[ii])).argmax(1)

        def f(t):
            return f1_score(truth[t], pd_[t], average="macro") - f1_score(truth[t], pq[t], average="macro")
        lo, hi = cluster_ci(f, cl[ii], n=200)
        rep = dict(part="B_words", corpus="iemocap", pattern=pat, n=len(ii), direct=f1_score(truth, pd_, average="macro"),
                   derived=f1_score(truth, pq, average="macro"), diff=f(np.arange(len(ii))), ci_lo=lo, ci_hi=hi)
        rows_out.append(rep)
        print(f"  {pat:3s} n={len(ii)} 4-word macro-F1: direct heads {rep['direct']:.3f} | derived from 7-class {rep['derived']:.3f} | diff {rep['diff']:+.3f} [{lo:+.3f},{hi:+.3f}]")
        if pat == "ATV":
            print("     per word (precision, recall) direct :", per_word(pd_, truth))
            print("     per word (precision, recall) derived:", per_word(pq, truth))

    print("\n=== C. ABSTENTION on the valence head (cross-fitted, target precision 0.7 per predicted class) ===", flush=True)
    res = []
    for c in ("mosei", "iemocap"):
        for pat in ("ATV", "AT"):
            L = ens(pat, "lv")
            have = np.isfinite(L[:, 0]) & (val >= 0)
            for scope in ("pooled", "own"):
                ans = np.zeros(len(val), bool)
                for k in range(5):
                    ev = have & (fold == k) & (corpus == c)
                    if not ev.any():
                        continue
                    cal = have & (fold != k) & ((corpus == c) if scope == "own" else np.isin(corpus, ["mosei", "iemocap"]))
                    if cal.sum() < 100:
                        continue
                    T = fit_temp(L[cal], val[cal])
                    taus = thresholds_k(softmax(L[cal] / T), val[cal], 0.7, 3)
                    pe = softmax(L[ev] / T)
                    ans[ev] = pe.max(1) >= taus[pe.argmax(1)]
                ii = np.where(have & (corpus == c))[0]
                pr, a_ = L[ii].argmax(1), ans[ii]
                row = dict(corpus=c, pattern=pat, scope=scope, n=len(ii), answered=float(a_.mean()),
                           precision=float((pr[a_] == val[ii][a_]).mean()) if a_.any() else np.nan)
                for j, nme in enumerate(VAL_NAMES):
                    tj = val[ii] == j
                    row[f"{nme}_answered_correct"] = float((a_ & (pr == val[ii]))[tj].mean()) if tj.any() else np.nan
                    pj = a_ & (pr == j)
                    row[f"{nme}_answer_precision"] = float((val[ii][pj] == j).mean()) if pj.sum() else np.nan
                res.append(row)
    d = pd.DataFrame(res)
    pd.set_option("display.width", 240)
    print(d.round(3).to_string(index=False))
    pd.DataFrame(rows_out).to_csv(OUT / "grouped_words.csv", index=False)
    d.to_csv(OUT / "grouped_valence_abstain.csv", index=False)


if __name__ == "__main__":
    main()
