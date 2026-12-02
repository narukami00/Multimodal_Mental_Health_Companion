"""Significance testing (Demsar 2006; Dietterich 1998), from the saved predictions and results/metrics_long.csv.

Pairwise, two or more runs on the same test clips (each vs the first, or --all-pairs):
  python stats.py pairs --runs fus-generic-concat-mlp-ce fus-generic-gated-mlp-ce fus-generic-moe-mlp-ce
    paired bootstrap of the macro-F1 difference (resampling speakers) -> 95% CI and p
    McNemar exact test on per-clip correctness (seed-averaged predictions)
    Wilcoxon signed-rank over paired (seed, fold) macro-F1 (needs >= 6 pairs to reach p < 0.05)
    Holm correction within each test family
Many runs over blocks (corpus x seed x fold): Friedman test, average ranks, Nemenyi critical difference, CD diagram
  python stats.py friedman --prefix uni-audio-            (or --runs ...)
Outputs go to out_dir/results/stats/ (CSV + Markdown + cd_<name>.png)."""
import argparse
import itertools

import numpy as np
import pandas as pd
from scipy import stats as st
from sklearn.metrics import f1_score

import preds_io
from data import load_cfg

Q05 = {2: 1.960, 3: 2.343, 4: 2.569, 5: 2.728, 6: 2.850, 7: 2.949, 8: 3.031, 9: 3.102, 10: 3.164}   # Demsar 2006


def holm(p):
    p = np.asarray(p, float)
    order = np.argsort(p)
    adj = np.empty_like(p)
    run = 0.0
    for i, j in enumerate(order):
        run = max(run, min(1.0, (len(p) - i) * p[j]))
        adj[j] = run
    return adj


def q_alpha(k):
    if k in Q05:
        return Q05[k]
    return float(st.studentized_range.ppf(0.95, k, np.inf) / np.sqrt(2))


def common(a, b):
    ids = np.intersect1d(a["ids"], b["ids"])
    ia, ib = np.searchsorted(a["ids"], ids), np.searchsorted(b["ids"], ids)
    return ids, ia, ib


def paired_bootstrap(y, pa, pb, groups, n_boot=1000, seed=0):
    rng = np.random.default_rng(seed)
    ug = np.unique(groups)
    rows = {g: np.flatnonzero(groups == g) for g in ug}
    f = lambda yy, p: f1_score(yy, p, average="macro", labels=np.unique(yy), zero_division=0)
    obs = f(y, pa) - f(y, pb)
    d = []
    for _ in range(n_boot):
        ix = np.concatenate([rows[g] for g in rng.choice(ug, len(ug), replace=True)])
        d.append(f(y[ix], pa[ix]) - f(y[ix], pb[ix]))
    d = np.array(d)
    p = min(1.0, 2 * min((d <= 0).mean(), (d >= 0).mean()))
    return obs, float(np.quantile(d, 0.025)), float(np.quantile(d, 0.975)), p


def mcnemar(y, pa, pb):
    a_ok, b_ok = pa == y, pb == y
    n01, n10 = int((a_ok & ~b_ok).sum()), int((~a_ok & b_ok).sum())
    if n01 + n10 == 0:
        return n01, n10, 1.0
    return n01, n10, float(st.binomtest(n01, n01 + n10, 0.5).pvalue)


def seed_scores(L, run, metric="f1_macro"):
    x = L[(L["run"] == run) & (L["split"] == "test") & (L["variant"].fillna("") == "") & (L["corpus"] == "all")
          & (L["metric"] == metric)]
    return {(int(s), int(f)): float(v) for s, f, v in zip(x["seed"], x["fold"], x["value"])}


def pairs(cfg, L, runs, all_pairs, out):
    n_boot = cfg["eval"]["n_boot"]
    data = {r: preds_io.averaged(cfg, r, "test") for r in runs}
    for r, d in data.items():
        if d is None:
            raise SystemExit(f"no test predictions for {r}")
    combos = list(itertools.combinations(runs, 2)) if all_pairs else [(runs[0], r) for r in runs[1:]]
    rec = []
    for ra, rb in combos:
        a, b = data[ra], data[rb]
        ids, ia, ib = common(a, b)
        y = a["y"][ia]
        pa, pb = a["probs"][ia].argmax(1), b["probs"][ib].argmax(1)
        dlt, lo, hi, pboot = paired_bootstrap(y, pa, pb, a["group"][ia], n_boot)
        n01, n10, pmc = mcnemar(y, pa, pb)
        sa, sb = seed_scores(L, ra), seed_scores(L, rb)
        keys = sorted(set(sa) & set(sb))
        pw = float(st.wilcoxon([sa[k] for k in keys], [sb[k] for k in keys]).pvalue) if len(keys) >= 2 and \
            any(sa[k] != sb[k] for k in keys) else np.nan
        rec.append({"run_a": ra, "run_b": rb, "n_clips": len(ids), "delta_f1_macro": dlt, "ci_lo": lo, "ci_hi": hi,
                    "p_bootstrap": pboot, "a_only_correct": n01, "b_only_correct": n10, "p_mcnemar": pmc,
                    "n_seed_pairs": len(keys), "p_wilcoxon": pw})
    D = pd.DataFrame(rec)
    for c in ("p_bootstrap", "p_mcnemar", "p_wilcoxon"):
        ok = D[c].notna()
        D.loc[ok, c + "_holm"] = holm(D.loc[ok, c])
    D.to_csv(out / f"pairs_{runs[0]}.csv", index=False)
    lines = ["| A | B | Δ macro-F1 (A−B) | 95% CI | p boot (Holm) | p McNemar (Holm) | p Wilcoxon (Holm, n) |",
             "|---|---|---|---|---|---|---|"]
    for r in D.itertuples():
        lines.append(f"| {r.run_a} | {r.run_b} | {r.delta_f1_macro:+.3f} | [{r.ci_lo:+.3f}, {r.ci_hi:+.3f}] | "
                     f"{r.p_bootstrap_holm:.3g} | {r.p_mcnemar_holm:.3g} | "
                     f"{'' if pd.isna(r.p_wilcoxon) else format(r.p_wilcoxon_holm, '.3g')} ({r.n_seed_pairs}) |")
    (out / f"pairs_{runs[0]}.md").write_text("\n".join(lines), encoding="utf-8")
    print("\n".join(lines))


def friedman(cfg, L, runs, name, out):
    x = L[L["run"].isin(runs) & (L["split"] == "test") & (L["variant"].fillna("") == "") & (L["metric"] == "f1_macro")]
    corp = sorted(set(x["corpus"]) - {"all"}) or ["all"]
    x = x[x["corpus"].isin(corp)]
    W = x.pivot_table(index=["corpus", "seed", "fold"], columns="run", values="value").dropna()
    runs = [r for r in runs if r in W]
    W = W[runs]
    if len(runs) < 3 or len(W) < 2:
        raise SystemExit(f"Friedman needs >= 3 runs over >= 2 complete blocks (have {len(runs)} runs, {len(W)} blocks)")
    chi, p = st.friedmanchisquare(*[W[r] for r in runs])
    ranks = W.rank(axis=1, ascending=False).mean().sort_values()
    k, n = len(runs), len(W)
    cd = q_alpha(k) * np.sqrt(k * (k + 1) / (6 * n))
    best = ranks.index[0]
    pw = [float(st.wilcoxon(W[best], W[r]).pvalue) if (W[best] != W[r]).any() else 1.0 for r in ranks.index[1:]]
    R = pd.DataFrame({"run": ranks.index, "avg_rank": ranks.values,
                      "mean_f1_macro": [W[r].mean() for r in ranks.index],
                      "p_wilcoxon_vs_best_holm": [np.nan] + list(holm(pw))})
    R.to_csv(out / f"friedman_{name}.csv", index=False)
    txt = (f"Friedman chi2 = {chi:.2f}, p = {p:.3g} over {n} blocks (corpus x seed x fold), {k} runs. "
           f"Nemenyi CD (alpha 0.05) = {cd:.2f} rank units.")
    (out / f"friedman_{name}.md").write_text(txt + "\n\n" + R.to_string(index=False), encoding="utf-8")
    cd_diagram(ranks, cd, out / f"cd_{name}.png", f"{name}: CD = {cd:.2f} (Nemenyi, α = 0.05)")
    print(txt)
    print(R.to_string(index=False))


def cd_diagram(ranks, cd, path, title):
    """Critical-difference diagram: average ranks on an axis; runs joined by a bar are not significantly different."""
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    k = len(ranks)
    fig, ax = plt.subplots(figsize=(9, 1.2 + 0.32 * k))
    ax.set_xlim(0.5, k + 0.5)
    ax.set_ylim(-(k + 2), 1.5)
    ax.invert_xaxis()
    ax.hlines(0, 1, k, color="k")
    for i in range(1, k + 1):
        ax.vlines(i, 0, 0.15, color="k")
        ax.text(i, 0.3, str(i), ha="center", fontsize=8)
    ax.hlines(1.1, 1, 1 + cd, color="tab:red", lw=3)
    ax.text(1 + cd / 2, 1.25, "CD", ha="center", fontsize=8, color="tab:red")
    for j, (name, r) in enumerate(ranks.items()):
        yy = -(j + 1)
        ax.plot([r, r], [0, yy], color="0.4", lw=0.8)
        ax.text(r, yy, f" {name} ({r:.2f})", va="center", ha="right" if j % 2 else "left", fontsize=7)
    vals = ranks.values
    groups = []
    for i in range(k):
        jmax = max(j for j in range(i, k) if vals[j] - vals[i] <= cd)
        if jmax > i and not any(g[0] <= i and g[1] >= jmax for g in groups):
            groups.append((i, jmax))
    for n_, (i, j) in enumerate(groups):
        ax.hlines(-0.35 - 0.25 * n_, vals[i] - 0.03, vals[j] + 0.03, color="k", lw=3)
    ax.axis("off")
    ax.set_title(title, fontsize=9)
    fig.tight_layout()
    fig.savefig(path, dpi=200)
    plt.close(fig)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["pairs", "friedman"])
    ap.add_argument("--runs", nargs="*")
    ap.add_argument("--prefix")
    ap.add_argument("--all-pairs", action="store_true")
    ap.add_argument("--name")
    ap.add_argument("--smoke", action="store_true")
    a = ap.parse_args()
    cfg = load_cfg()
    if a.smoke:
        cfg["out"] = cfg["out"] / "smoke"
    f = cfg["out"] / "results" / "metrics_long.csv"
    if not f.exists():
        raise SystemExit("run evaluate.py first")
    L = pd.read_csv(f, low_memory=False)
    L["variant"] = L["variant"].fillna("")
    L["value"] = pd.to_numeric(L["value"], errors="coerce")       # the confusion matrices are stored as text
    runs = a.runs or sorted(r for r in preds_io.runs(cfg) if a.prefix and r.startswith(a.prefix))
    if len(runs) < 2:
        raise SystemExit("give --runs A B ... or --prefix")
    out = cfg["out"] / "results" / "stats"
    out.mkdir(parents=True, exist_ok=True)
    if a.mode == "pairs":
        pairs(cfg, L, runs, a.all_pairs, out)
    else:
        friedman(cfg, L, runs, a.name or (a.prefix or "runs").strip("-"), out)


if __name__ == "__main__":
    main()
