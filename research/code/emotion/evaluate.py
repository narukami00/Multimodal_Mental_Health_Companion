"""Compute every metric for every saved prediction file and write the tables.

  python evaluate.py              (python evaluate.py --smoke for the smoke-test outputs)

Writes out_dir/results/:
  metrics_long.csv   one row per (run, seed, fold, split, variant, corpus, metric): everything, recomputable
  summary.csv        mean, std and count over seeds x folds
  ci.csv             95% bootstrap CIs (speakers resampled), per seed and fold, averaged
  report.md          the main tables: unimodal ranking per modality, encoder sets / fusion, heads x losses,
                     per corpus, cross-corpus (LOCO), robustness, MELD (held-out), flagged (contaminated) runs
Calibrated metrics (after temperature scaling on val) carry the suffix _cal."""
import argparse

import numpy as np
import pandas as pd

import preds_io
from data import load_cfg
from metrics import HEADLINE, bootstrap_ci, compute

MIN_CORPUS = 20          # per-corpus metrics only for corpora with at least this many clips


def per_file(cfg, d):
    classes, bins = cfg["classes"], cfg["eval"]["ece_bins"]
    out = {"all": compute(d["y"], d["probs"], classes, bins)}
    if "probs_cal" in d:
        c = compute(d["y"], d["probs_cal"], classes, bins)
        out["all"] |= {f"{k}_cal": c[k] for k in ("ece", "brier", "nll")}
    for corp in np.unique(d["corpus"]):
        m = d["corpus"] == corp
        if m.sum() >= MIN_CORPUS and len(np.unique(d["corpus"])) > 1:
            out[corp] = compute(d["y"][m], d["probs"][m], classes, bins)
    return out


def score(S, run, metric="f1_macro"):
    x = S[(S["run"] == run) & (S["split"] == "test") & (S["variant"] == "") & (S["corpus"] == "all") & (S["metric"] == metric)]
    return float(x["mean"].iloc[0]) if len(x) else -1.0


def fmt(mean, std, n):
    if pd.isna(mean):
        return ""
    return f"{mean:.3f}" if n <= 1 or pd.isna(std) else f"{mean:.3f} ± {std:.3f}"


def table(S, runs, metrics, split="test", variant="", corpus="all", ci=None):
    rows = []
    for r in runs:
        g = S[(S["run"] == r) & (S["split"] == split) & (S["variant"] == variant) & (S["corpus"] == corpus)]
        row = {"run": r}
        for m in metrics:
            x = g[g["metric"] == m]
            row[m] = fmt(x["mean"].iloc[0], x["std"].iloc[0], x["count"].iloc[0]) if len(x) else ""
        if split == "test" and variant == "" and corpus == "all" and metrics:
            v = S[(S["run"] == r) & (S["split"] == "val") & (S["variant"] == "") & (S["corpus"] == "all")
                  & (S["metric"] == "f1_macro")]
            row["val f1_macro (choose on this)"] = fmt(v["mean"].iloc[0], v["std"].iloc[0], v["count"].iloc[0]) if len(v) else ""
        if ci is not None:
            c = ci[ci["run"] == r]
            row["f1_macro 95% CI"] = (f"[{c['f1_macro_ci_lo'].iloc[0]:.3f}, {c['f1_macro_ci_hi'].iloc[0]:.3f}]"
                                      if len(c) else "")
        rows.append(row)
    return pd.DataFrame(rows)


def md(df, title, note=""):
    if df.empty or (df.drop(columns="run") == "").all().all():
        return ""
    head = "| " + " | ".join(df.columns) + " |\n|" + "---|" * len(df.columns) + "\n"
    body = "".join("| " + " | ".join(str(v) for v in r) + " |\n" for r in df.itertuples(index=False))
    return f"### {title}\n\n" + (note + "\n\n" if note else "") + head + body + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--smoke", action="store_true")
    ap.add_argument("--no-ci", action="store_true")
    a = ap.parse_args()
    cfg = load_cfg()
    if a.smoke:
        cfg["out"] = cfg["out"] / "smoke"
    res = cfg["out"] / "results"
    res.mkdir(parents=True, exist_ok=True)
    runs = preds_io.runs(cfg)
    if not runs:
        raise SystemExit("no predictions yet")
    long, metas, cis = [], {}, []
    for r in runs:
        metas[r] = preds_io.meta(cfg, r)
        for seed, fold, split, variant, p in preds_io.files(cfg, r):
            for corp, m in per_file(cfg, preds_io.load(p)).items():
                long += [(r, seed, fold, split, variant, corp, k, v) for k, v in m.items()]
        if not a.no_ci:                       # per-seed speaker-bootstrap CIs, averaged over seeds and folds
            per = [bootstrap_ci(d["y"], d["probs"], d["group"], cfg["classes"], cfg["eval"]["n_boot"], cfg["eval"]["alpha"])
                   for d in (preds_io.load(p) for s_, f_, sp, var, p in preds_io.files(cfg, r) if sp == "test" and not var)]
            if per:
                cis.append({"run": r} | {k: float(np.mean([c[k] for c in per])) for k in per[0]})
    L = pd.DataFrame(long, columns=["run", "seed", "fold", "split", "variant", "corpus", "metric", "value"])
    L.to_csv(res / "metrics_long.csv", index=False)
    num = L[pd.to_numeric(L["value"], errors="coerce").notna()].copy()
    num["value"] = num["value"].astype(float)
    S = num.groupby(["run", "split", "variant", "corpus", "metric"])["value"].agg(["mean", "std", "count"]).reset_index()
    S.to_csv(res / "summary.csv", index=False)
    CI = pd.DataFrame(cis)
    if len(CI):
        CI.to_csv(res / "ci.csv", index=False)

    K = ["f1_macro", "uar", "accuracy", "f1_weighted", "precision_macro", "recall_macro", "auc_ovr_macro", "ap_macro", "ece"]
    clean = [r for r in runs if not metas[r].get("contaminated_on") and not metas[r].get("loco")
             and metas[r].get("train_frac", 1) == 1]
    split_mode = cfg["split"]["mode"]
    out = ["# Results", "",
           (f"{cfg['split']['n_folds']}-fold cross-validation, speaker-grouped per corpus: every clip is tested once, by "
            "models that never saw its speaker. " if split_mode != "manifest" else "Manifest split. ")
           + "Test results unless stated; mean ± std over folds x seeds. Flagged runs (encoder saw the test corpora "
             "during its own training) are listed separately.", ""]
    cv = num[(num["split"] == "test") & (num["variant"] == "") & (num["corpus"] == "all") & (num["metric"] == "f1_macro")]
    per_fold = cv.groupby(["run", "fold"])["value"].mean().unstack("fold")
    per_fold = per_fold[per_fold.notna().sum(1) > 1]
    if len(per_fold):
        F = per_fold.copy()
        F.columns = [f"fold {c}" for c in F.columns]
        F["mean ± std over folds"] = [f"{r.mean():.3f} ± {r.std():.3f}" for _, r in per_fold.iterrows()]
        F = F.sort_values("mean ± std over folds", ascending=False)
        F.reset_index().to_csv(res / "cv_folds.csv", index=False)
        T = F.reset_index().rename(columns={"run": "run"})
        T = T.apply(lambda c: c.map(lambda v: f"{v:.3f}" if isinstance(v, float) else v))
        cv_md = md(T, "Cross-validation: test macro-F1 per fold (mean over seeds)",
                   "Fold-to-fold spread shows how much the result depends on which speakers are tested.")
    else:
        cv_md = ""
    for mod in ("audio", "video", "text"):
        rr = [r for r in clean if metas[r]["kind"] in ("unimodal", "baseline") and metas[r]["modalities"] == [mod]]
        rr.sort(key=lambda r: -score(S, r))
        out.append(md(table(S, rr, K, ci=CI if len(CI) else None), f"Unimodal: {mod} (best first)"))
    out.append(cv_md)
    rr = [r for r in clean if metas[r]["kind"] in ("fusion", "baseline") and len(metas[r]["modalities"]) > 1]
    out.append(md(table(S, rr, K, ci=CI if len(CI) else None), "Encoder sets, fusion, heads and losses"))
    cal = [r for r in clean if metas[r]["kind"] != "baseline"]
    out.append(md(table(S, cal, ["ece", "ece_cal", "nll", "nll_cal", "brier", "brier_cal"]),
                  "Calibration before / after temperature scaling"))
    corpora = sorted(set(S["corpus"]) - {"all"})
    if corpora:
        out.append(md(table(S, clean, [], corpus="all").assign(**{c: table(S, clean, ["f1_macro"], corpus=c)["f1_macro"]
                                                                   for c in corpora}), "Macro-F1 per corpus"))
    loco = [r for r in runs if metas[r].get("loco")]
    if loco:
        out.append(md(table(S, loco, ["f1_macro", "uar", "accuracy"]), "Cross-corpus: leave one corpus out (test = that corpus)"))
    frac = [r for r in runs if metas[r].get("train_frac", 1) < 1]
    if frac:
        out.append(md(table(S, frac, ["f1_macro", "uar"]), "Learning curve (fraction of training data)"))
    variants = sorted(v for v in set(S["variant"]) if v)
    if variants:
        rob = [r for r in runs if len(S[(S["run"] == r) & (S["variant"] != "")])]
        T = table(S, rob, ["f1_macro"]).rename(columns={"f1_macro": "full"})
        for v in variants:
            T[v] = table(S, rob, ["f1_macro"], variant=v)["f1_macro"]
        out.append(md(T, "Robustness: macro-F1 with modalities removed (mods_<kept>) and with random missing rates (miss_<%>)"))
    ext = [r for r in runs if len(S[(S["run"] == r) & (S["split"] == "external")])]
    if ext:
        out.append(md(table(S, ext, ["f1_weighted", "f1_macro", "uar", "accuracy"], split="external"),
                      "MELD (held-out, run once); weighted-F1 is MELD's convention"))
    flagged = [r for r in runs if metas[r].get("contaminated_on")]
    if flagged:
        T = table(S, flagged, K)
        T.insert(1, "encoder saw", [", ".join(metas[r]["contaminated_on"]) for r in flagged])
        out.append(md(T, "FLAGGED runs (not clean results on the listed corpora)"))
    (res / "report.md").write_text("\n".join(x for x in out if x), encoding="utf-8")
    print(f"{len(runs)} runs, {len(L)} metric rows -> {res}")


if __name__ == "__main__":
    main()
