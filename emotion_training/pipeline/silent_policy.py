"""Silent-mode policy test.  Question: can a calibrated threshold on an 'expressive vs resting face' detector control the
neutral false-alarm rate in SILENCE, when the threshold is set on SPEAKING data (the only place the app has plenty of data)?

Detector: class-balanced logistic regression (GPU) on 2 s face windows, target = expressive (7-class label != neutral) vs
resting (neutral); input = [x] ('none') or [x, x - b] with b = person median ('median', label-free) or person neutral mean
('oracle').  5-fold CV over persons on train+val windows (test split never read), out-of-fold scores.
Per baseline and per set (all four corpora / 'wild' = MOSEI + IEMOCAP) and condition (all, speaking, quiet <=25% speech,
silent <=10%):
  AUROC (95% CI, bootstrap over persons) of the expressive score
  tau_speak  = threshold giving a 10% false-alarm rate on SPEAKING neutral windows of that set
  fa_at_speak_tau  = false-alarm rate of the SAME threshold in the condition (does the promise transfer to silence?)
  tpr_at_speak_tau = detection rate of expressive windows at that threshold
  tpr_at_own_tau   = detection rate if the threshold were set on the condition's own neutral windows (10% FA; optimistic)
Output: fusion_full/silent_policy.csv.  Run (venv): emb/Scripts/python silent_policy.py
"""
import numpy as np
import pandas as pd
from sklearn.metrics import roc_auc_score
from sklearn.model_selection import GroupKFold

from fusion_data import CLASSES7
from silent_windows import OUT, SIL, SPK, WIN, baselines, fit_probs, zscore

TARGET_FA = 0.10


def boot_auc(y, s, g, n=200, seed=0):
    rng = np.random.RandomState(seed)
    ug = np.unique(g)
    idx = {k: np.where(g == k)[0] for k in ug}
    out = []
    for _ in range(n):
        t = np.concatenate([idx[k] for k in rng.choice(ug, len(ug))])
        if 0 < y[t].sum() < len(t):
            out.append(roc_auc_score(y[t], s[t]))
    return np.percentile(out, [2.5, 97.5])


def main():
    meta = pd.read_csv(WIN / "meta.csv", dtype={"emo_label": str}, keep_default_na=False)
    X = zscore(meta, np.load(WIN / "X.npy"))
    sf = meta.speech_frac.values
    cond = {"speaking": sf >= SPK, "quiet": sf <= 0.25, "silent": sf <= SIL}
    lab = np.array([c in CLASSES7 for c in meta.emo_label])
    use = meta.split.isin(["train", "val"]).values & lab
    expr = (meta.emo_label.values != "neutral").astype(int)
    idx_all = np.where(use)[0]
    persons = meta.person_id.values
    sets = {"all4": np.ones(len(meta), bool), "wild": meta.corpus.isin(["mosei", "iemocap"]).values}
    rows = []
    for mode in ("none", "median", "oracle"):
        Xin = X if mode == "none" else np.concatenate([X, X - baselines(meta, X, mode)], 1)
        score = np.zeros(len(meta), np.float32)
        for a, b in GroupKFold(5).split(idx_all, groups=persons[idx_all]):
            score[idx_all[b]] = fit_probs(Xin[idx_all[a]], expr[idx_all[a]], Xin[idx_all[b]])[:, 1]
        for sname, smask in sets.items():
            base = use & smask
            sp = base & cond["speaking"] & (expr == 0)
            tau = np.quantile(score[sp], 1 - TARGET_FA)
            for cname in ("all", "speaking", "quiet", "silent"):
                m = base & (cond[cname] if cname != "all" else True)
                neu, exp_ = m & (expr == 0), m & (expr == 1)
                if neu.sum() < 20 or exp_.sum() < 20:
                    continue
                lo, hi = boot_auc(expr[m], score[m], persons[m])
                own = np.quantile(score[neu], 1 - TARGET_FA)
                rows.append(dict(set=sname, baseline=mode, cond=cname, n=int(m.sum()), n_neutral=int(neu.sum()),
                                 auroc=roc_auc_score(expr[m], score[m]), auroc_lo=lo, auroc_hi=hi,
                                 fa_at_speak_tau=float((score[neu] >= tau).mean()), tpr_at_speak_tau=float((score[exp_] >= tau).mean()),
                                 tpr_at_own_tau=float((score[exp_] >= own).mean())))
        print("done", mode, flush=True)
    df = pd.DataFrame(rows)
    df.to_csv(OUT / "silent_policy.csv", index=False)
    pd.set_option("display.width", 240)
    df["AUROC [95% CI]"] = df.apply(lambda r: f"{r.auroc:.3f} [{r.auroc_lo:.2f},{r.auroc_hi:.2f}]", axis=1)
    for sname in sets:
        d = df[df.set == sname]
        print(f"\n=== set: {sname} ===  (n_neutral per condition: {d[d.baseline == 'none'].set_index('cond').n_neutral.to_dict()})")
        for col, title in (("AUROC [95% CI]", "AUROC expressive vs resting (0.5 = chance)"),
                           ("fa_at_speak_tau", "false-alarm rate at the threshold that gives 10% on speaking neutral windows (target 0.10)"),
                           ("tpr_at_speak_tau", "detection rate of expressive windows at that threshold"),
                           ("tpr_at_own_tau", "detection rate if the threshold is set inside the condition (10% FA, optimistic)")):
            t = d.pivot_table(index="cond", columns="baseline", values=col, aggfunc="first")[["none", "median", "oracle"]]
            print(f"\n{title}")
            print((t.round(3) if col != "AUROC [95% CI]" else t).to_string())


if __name__ == "__main__":
    main()
