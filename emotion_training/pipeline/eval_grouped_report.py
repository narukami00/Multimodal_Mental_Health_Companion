"""Report on the grouped out-of-fold predictions (eval_grouped.py): honest paired comparisons and class-conditional abstention.

1. PAIRED comparisons on identical clips: for each corpus, ATV vs AT, AV vs A, TV vs T are scored on the clips that have the
   richer pattern (so both sides see the same clips), using the 3-seed ENSEMBLE (mean logits) and, for reference, each seed.
   95% CIs: cluster bootstrap over videos (MOSEI), dialogs (IEMOCAP: session_id) or actors (CREMA-D, RAVDESS).
2. SELECTIVE prediction with class-conditional thresholds (the abstention gate of the 7-class head).  Cross-fitted over the 5
   folds: temperature (one per presence pattern, fit on the other folds) and thresholds are fit on the OTHER folds' out-of-fold
   logits and applied to the held-out fold.  Gates, each aiming at TARGET precision among answered clips:
     global  : one max-probability threshold
     class   : one threshold per PREDICTED class (a class with no feasible threshold never answers)
   Reported per corpus: share of clips answered, precision of the answers, selective macro-F1 (over answered clips), the class mix
   of the answers, and for the NEGATIVE classes (sad, angry, fear, disgust) the share of truly-negative clips that are answered and
   the precision of answers predicted negative.  Scope 'pooled' calibrates on all corpora (deployment does not know the corpus).
Output: fusion_full/grouped_paired.csv, grouped_abstain.csv.   Run (venv): emb/Scripts/python eval_grouped_report.py
"""
import numpy as np
import pandas as pd
import torch
from sklearn.metrics import f1_score

from bench_common import CACHE
from calibrate_abstain import fit_temp
from fused_cache import load
from fusion_data import CLASSES7, manifest

OUT = CACHE / "fusion_full"
NEG = [CLASSES7.index(c) for c in ("sad", "angry", "fear", "disgust")]
PAIRS = [("ATV", "AT"), ("AV", "A"), ("TV", "T"), ("ATV", "AV"), ("AT", "A")]
TARGETS = (0.6, 0.7)


def cluster_ci(fn, groups, n=300, seed=0):
    rng = np.random.RandomState(seed)
    ug = np.unique(groups)
    idx = {g: np.where(groups == g)[0] for g in ug}
    s = [fn(np.concatenate([idx[g] for g in rng.choice(ug, len(ug))])) for _ in range(n)]
    return np.percentile(s, [2.5, 97.5])


def thresholds(p, y, target, by_class, min_answers=10, min_n=20):
    conf, pr = p.max(1), p.argmax(1)
    taus = np.full(7, np.inf)
    groups = [(c, pr == c) for c in range(7)] if by_class else [(None, np.ones(len(y), bool))]
    for c, m in groups:
        if m.sum() < min_n:
            continue
        cc, ok = conf[m], (pr[m] == y[m])
        o = np.argsort(-cc)
        prec = np.cumsum(ok[o]) / np.arange(1, len(o) + 1)
        good = np.where((prec >= target) & (np.arange(1, len(o) + 1) >= min_answers))[0]
        if len(good):
            tau = cc[o][good.max()]
            if by_class:
                taus[c] = tau
            else:
                taus[:] = tau
    return taus


def metrics(y, pr, ans):
    """answered share, precision, selective macro-F1, negative-class coverage and precision."""
    neg_true = np.isin(y, NEG)
    neg_pred = ans & np.isin(pr, NEG)
    return dict(answered=float(ans.mean()), precision=float((pr[ans] == y[ans]).mean()) if ans.any() else np.nan,
                sel_macro_f1=f1_score(y[ans], pr[ans], average="macro") if ans.sum() > 5 else np.nan,
                neg_true_answered=float(ans[neg_true].mean()) if neg_true.any() else np.nan,
                neg_pred_precision=float((y[neg_pred] == pr[neg_pred]).mean()) if neg_pred.sum() > 0 else np.nan,
                n_neg_answers=int(neg_pred.sum()))


def main():
    C = load()
    meta = C["meta"]
    Z = np.load(OUT / "grouped_oof.npz")
    rows, fold = Z["idx"], Z["fold"]
    m = meta.iloc[rows].reset_index(drop=True)
    y = C["y"][rows]
    corpus = m.corpus.values
    sess = manifest().set_index("sample_id").session_id.loc[m.sample_id].values  # IEMOCAP dialog (the cache meta has no session_id)
    cl = np.where(corpus == "iemocap", sess, m.group_id.values)
    ens = {p: (np.nanmean(Z[p], axis=0) if np.isfinite(Z[p]).any() else None) for p in ("A", "T", "V", "AT", "AV", "TV", "ATV")}
    seeds = Z["A"].shape[0]
    print("rows", len(rows), "| persons/clusters per corpus:", {c: int(len(np.unique(cl[corpus == c]))) for c in np.unique(corpus)}, flush=True)

    # ---- 1. paired comparisons -------------------------------------------------------------------------------------------
    res = []
    for c in ("mosei", "iemocap", "cremad", "ravdess"):
        for rich, poor in PAIRS:
            ok = (corpus == c) & np.isfinite(Z[rich][0, :, 0]) & np.isfinite(Z[poor][0, :, 0])
            if ok.sum() < 50:
                continue
            ii = np.where(ok)[0]

            def diff(t, a=ens[rich], b=ens[poor]):
                return f1_score(y[ii][t], a[ii][t].argmax(1), average="macro") - f1_score(y[ii][t], b[ii][t].argmax(1), average="macro")
            d = diff(np.arange(len(ii)))
            lo, hi = cluster_ci(diff, cl[ii])
            per = [f1_score(y[ii], Z[rich][s][ii].argmax(1), average="macro") - f1_score(y[ii], Z[poor][s][ii].argmax(1), average="macro") for s in range(seeds)]
            res.append(dict(corpus=c, comparison=f"{rich} - {poor}", n=len(ii), clusters=int(len(np.unique(cl[ii]))),
                            f1_rich=f1_score(y[ii], ens[rich][ii].argmax(1), average="macro"), f1_poor=f1_score(y[ii], ens[poor][ii].argmax(1), average="macro"),
                            diff_ensemble=d, ci_lo=lo, ci_hi=hi, per_seed_min=min(per), per_seed_max=max(per)))
    df = pd.DataFrame(res)
    df.to_csv(OUT / "grouped_paired.csv", index=False)
    pd.set_option("display.width", 240)
    df["diff [95% cluster CI]"] = df.apply(lambda r: f"{r.diff_ensemble:+.3f} [{r.ci_lo:+.3f},{r.ci_hi:+.3f}]", axis=1)
    print("\n=== 1. PAIRED macro-F1 differences on identical clips (3-seed ensemble; clusters = videos / dialogs / actors) ===")
    print(df[["corpus", "comparison", "n", "clusters", "f1_poor", "f1_rich", "diff [95% cluster CI]", "per_seed_min", "per_seed_max"]].round(3).to_string(index=False))

    # ---- 2. selective prediction ----------------------------------------------------------------------------------------
    rows2 = []
    for pat in ("ATV", "AT"):
        L = np.nanmean(Z[pat], axis=0)
        have = np.isfinite(L[:, 0])
        for scope in ("pooled", "own"):
            for target in TARGETS:
                for kind in ("global", "class"):
                    ans = np.zeros(len(y), bool)
                    for k in range(5):
                        ev = have & (fold == k)
                        if not ev.any():
                            continue
                        for c in np.unique(corpus[ev]):
                            e = ev & (corpus == c)
                            cal = have & (fold != k) & ((corpus == c) if scope == "own" else True)
                            if cal.sum() < 100:
                                continue
                            T = fit_temp(L[cal], y[cal])
                            pc = torch.softmax(torch.tensor(L[cal] / T), -1).numpy()
                            pe = torch.softmax(torch.tensor(L[e] / T), -1).numpy()
                            taus = thresholds(pc, y[cal], target, by_class=(kind == "class"))
                            ans[e] = pe.max(1) >= taus[pe.argmax(1)]
                    for c in ("mosei", "iemocap", "cremad", "ravdess"):
                        ii = np.where(have & (corpus == c))[0]
                        if len(ii) < 50:
                            continue
                        pr = L[ii].argmax(1)
                        r = metrics(y[ii], pr, ans[ii])
                        mix = {CLASSES7[j]: round(float((pr[ans[ii]] == j).mean()), 2) for j in range(7)} if ans[ii].any() else {}
                        lo, hi = cluster_ci(lambda t: float(ans[ii][t].mean()), cl[ii], n=150)
                        rows2.append(dict(pattern=pat, scope=scope, target_precision=target, gate=kind, corpus=c, n=len(ii),
                                          answered_lo=lo, answered_hi=hi, mix=str(mix), **r))
    d2 = pd.DataFrame(rows2)
    d2.to_csv(OUT / "grouped_abstain.csv", index=False)
    print("\n=== 2. selective prediction, cross-fitted (target = precision among answered clips) ===")
    cols = ["answered", "answered_lo", "answered_hi", "precision", "sel_macro_f1", "neg_true_answered", "neg_pred_precision", "n_neg_answers"]
    for corp in ("mosei", "iemocap"):
        t = d2[(d2.pattern == "ATV") & (d2.corpus == corp) & (d2.scope == "pooled")]
        print(f"\nATV on {corp} (calibration pooled over all corpora)")
        print(t[["target_precision", "gate"] + cols].round(3).to_string(index=False))
    t = d2[(d2.pattern == "ATV") & (d2.corpus == "mosei") & (d2.scope == "pooled")]
    print("\nclass mix of ANSWERED MOSEI clips")
    for _, r in t.iterrows():
        print(f"  target {r.target_precision} {r.gate:6s}: {r.mix}")
    print("  MOSEI true-class prevalence:", {CLASSES7[j]: round(float((y[corpus == "mosei"] == j).mean()), 2) for j in range(7)})
    print("\n'own' scope (calibrated on the same corpus' other folds; best case), ATV on MOSEI:")
    print(d2[(d2.pattern == "ATV") & (d2.corpus == "mosei") & (d2.scope == "own")][["target_precision", "gate"] + cols].round(3).to_string(index=False))


if __name__ == "__main__":
    main()
