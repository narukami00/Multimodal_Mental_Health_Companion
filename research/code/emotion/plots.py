"""Figures, from the saved predictions and results/ (run evaluate.py first). PNGs at 200 dpi in out_dir/figures/.

  python plots.py all                       every per-run figure + every comparison figure
  python plots.py run <run>                 one run: confusion matrices (counts, row-normalised; overall and per
                                            corpus), ROC and PR curves per class, reliability diagram (before / after
                                            temperature scaling), per-class precision / recall / F1 bars, learning curves
  python plots.py compare                   encoder comparison per modality (with 95% CIs), encoder sets / fusion,
                                            heads x losses heatmap, Pareto (macro-F1 vs parameters / extraction time),
                                            modality ablation, missing-modality curves, cross-corpus, MELD
  python plots.py delta <runA> <runB>       difference of row-normalised confusion matrices (A - B)
add --smoke for the smoke-test outputs."""
import argparse

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402
import seaborn as sns  # noqa: E402
from sklearn.metrics import average_precision_score, confusion_matrix, precision_recall_curve, roc_curve  # noqa: E402

import preds_io  # noqa: E402
from data import load_cfg  # noqa: E402
from metrics import reliability  # noqa: E402

sns.set_theme(style="whitegrid", context="paper")


def save(fig, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    fig.tight_layout()
    fig.savefig(path, dpi=200)
    plt.close(fig)


def short(cls):
    return [c[:4] for c in cls]


# ---------------- per run ----------------
def confusion_plots(d, classes, out, tag=""):
    present = np.unique(np.r_[d["y"], d["probs"].argmax(1)])
    labels = [i for i in range(len(classes)) if i in present]
    cm = confusion_matrix(d["y"], d["probs"].argmax(1), labels=labels)
    names = [classes[i] for i in labels]
    fig, ax = plt.subplots(1, 2, figsize=(11, 4.5))
    sns.heatmap(cm, annot=True, fmt="d", cmap="Blues", xticklabels=names, yticklabels=names, ax=ax[0], cbar=False)
    norm = cm / np.clip(cm.sum(1, keepdims=True), 1, None)
    sns.heatmap(norm, annot=True, fmt=".2f", cmap="Blues", vmin=0, vmax=1, xticklabels=names, yticklabels=names, ax=ax[1])
    for a, t in zip(ax, ("counts", "row-normalised (recall on the diagonal)")):
        a.tick_params(axis="y", labelrotation=0)
        a.tick_params(axis="x", labelrotation=45)
        a.set_xlabel("predicted")
        a.set_ylabel("true")
        a.set_title(t)
    fig.suptitle(f"Confusion matrix {tag}".strip())
    save(fig, out / f"confusion{('_' + tag) if tag else ''}.png")


def roc_pr(d, classes, out):
    y, P = d["y"], d["probs"]
    fig, ax = plt.subplots(1, 2, figsize=(11, 4.5))
    for i, c in enumerate(classes):
        pos = (y == i).astype(int)
        if 0 < pos.sum() < len(y):
            fpr, tpr, _ = roc_curve(pos, P[:, i])
            pr, rc, _ = precision_recall_curve(pos, P[:, i])
            from sklearn.metrics import auc
            l = ax[0].plot(fpr, tpr, label=f"{c} (AUC {auc(fpr, tpr):.2f})")[0]
            ax[1].plot(rc, pr, color=l.get_color(), label=f"{c} (AP {average_precision_score(pos, P[:, i]):.2f})")
            ax[1].axhline(pos.mean(), color=l.get_color(), ls=":", lw=0.8)        # prevalence = chance level
    ax[0].plot([0, 1], [0, 1], "k--", lw=0.8)
    ax[0].set(xlabel="false positive rate", ylabel="true positive rate", title="ROC, one-vs-rest")
    ax[1].set(xlabel="recall", ylabel="precision", title="Precision-recall (dotted: prevalence)")
    for a in ax:
        a.legend(fontsize=7)
    save(fig, out / "roc_pr.png")


def reliability_plot(d, out, bins):
    fig, ax = plt.subplots(figsize=(4.5, 4.5))
    for key, lab in (("probs", "before"), ("probs_cal", "after temperature scaling")):
        if key in d:
            c, acc, conf, n = reliability(d[key], d["y"], bins)
            ok = n > 0
            ax.plot(conf[ok], acc[ok], "o-", label=lab)
    ax.plot([0, 1], [0, 1], "k--", lw=0.8)
    ax.set(xlabel="confidence", ylabel="accuracy", title="Reliability diagram", xlim=(0, 1), ylim=(0, 1))
    ax.legend(fontsize=8)
    save(fig, out / "reliability.png")


def per_class_bars(L, run, classes, out):
    x = L[(L["run"] == run) & (L["split"] == "test") & (L["variant"] == "") & (L["corpus"] == "all")]
    rows = []
    for m in ("precision", "recall", "f1"):
        for c in classes:
            v = pd.to_numeric(x[x["metric"] == f"{m}_{c}"]["value"], errors="coerce").dropna()
            if len(v):
                rows += [{"class": c, "metric": m, "value": vv} for vv in v]
    if not rows:
        return
    fig, ax = plt.subplots(figsize=(9, 4))
    sns.barplot(pd.DataFrame(rows), x="class", y="value", hue="metric", errorbar="sd", ax=ax)
    ax.set(ylim=(0, 1), ylabel="score (mean ± sd over seeds)", title="Per-class precision, recall, F1")
    save(fig, out / "per_class.png")


def learning_curves(cfg, run, out):
    files = sorted((cfg["out"] / "models" / run).glob("history_s*_f*.csv"))
    if not files:
        return
    fig, ax = plt.subplots(1, 2, figsize=(10, 3.8))
    for f in files:
        h = pd.read_csv(f)
        ax[0].plot(h["epoch"], h["train_loss"], alpha=0.7, label=f.stem.replace("history_", ""))
        ax[1].plot(h["epoch"], h["val_macro_f1"], alpha=0.7)
    ax[0].set(xlabel="epoch", ylabel="training loss", title="Training loss")
    ax[1].set(xlabel="epoch", ylabel="val macro-F1", title="Validation macro-F1 (early stopping)")
    ax[0].legend(fontsize=7)
    save(fig, out / "learning_curves.png")


def run_figures(cfg, L, run):
    out = cfg["out"] / "figures" / run
    d = preds_io.averaged(cfg, run, "test")
    if d is None:
        return
    classes = cfg["classes"]
    confusion_plots(d, classes, out)
    for c in np.unique(d["corpus"]):
        m = d["corpus"] == c
        if m.sum() >= 20 and len(np.unique(d["corpus"])) > 1:
            confusion_plots({k: v[m] for k, v in d.items()}, classes, out, c)
    roc_pr(d, classes, out)
    reliability_plot(d, out, cfg["eval"]["ece_bins"])
    per_class_bars(L, run, classes, out)
    learning_curves(cfg, run, out)
    e = preds_io.averaged(cfg, run, "external")
    if e is not None:
        confusion_plots(e, classes, out, "MELD")


def delta(cfg, ra, rb):
    a, b = preds_io.averaged(cfg, ra, "test"), preds_io.averaged(cfg, rb, "test")
    ids = np.intersect1d(a["ids"], b["ids"])
    k = len(cfg["classes"])
    mats = []
    for d in (a, b):
        ix = np.searchsorted(d["ids"], ids)
        cm = confusion_matrix(d["y"][ix], d["probs"][ix].argmax(1), labels=range(k))
        mats.append(cm / np.clip(cm.sum(1, keepdims=True), 1, None))
    fig, ax = plt.subplots(figsize=(6, 5))
    sns.heatmap(mats[0] - mats[1], annot=True, fmt="+.2f", cmap="RdBu", center=0, xticklabels=cfg["classes"],
                yticklabels=cfg["classes"], ax=ax)
    ax.tick_params(axis="y", labelrotation=0)
    ax.set(xlabel="predicted", ylabel="true", title=f"Δ row-normalised confusion\n{ra}\nminus {rb}")
    save(fig, cfg["out"] / "figures" / "compare" / f"delta_{ra}__{rb}.png")


# ---------------- comparisons ----------------
def compare(cfg, S, CI):
    out = cfg["out"] / "figures" / "compare"
    metas = {r: preds_io.meta(cfg, r) for r in preds_io.runs(cfg)}
    base = S[(S["split"] == "test") & (S["variant"] == "") & (S["corpus"] == "all")]

    def val(r, m="f1_macro", src=base):
        x = src[(src["run"] == r) & (src["metric"] == m)]
        return (float(x["mean"].iloc[0]), float(x["std"].iloc[0]) if x["count"].iloc[0] > 1 else 0.0) if len(x) else (np.nan, 0)

    def bars(runs, labels, title, path, colors=None):
        if not runs:
            return
        mv = [val(r) for r in runs]
        fig, ax = plt.subplots(figsize=(max(5, 0.55 * len(runs) + 2), 4))
        ax.bar(range(len(runs)), [m for m, _ in mv], yerr=[s for _, s in mv], color=colors, capsize=3)
        if CI is not None:
            for i, r in enumerate(runs):
                c = CI[CI["run"] == r]
                if len(c):
                    ax.vlines(i + 0.25, c["f1_macro_ci_lo"], c["f1_macro_ci_hi"], color="k", lw=1)
        ax.set_xticks(range(len(runs)), labels, rotation=40, ha="right", fontsize=7)
        ax.set(ylabel="test macro-F1", title=title + "\n(bar: mean ± sd over seeds; black line: 95% CI, speaker bootstrap)")
        save(fig, path)

    plain = {r: m for r, m in metas.items() if not m.get("loco") and m.get("train_frac", 1) == 1}
    for mod in ("audio", "video", "text"):
        rr = sorted([r for r, m in plain.items() if m["modalities"] == [mod]], key=lambda r: -val(r)[0])
        bars(rr, [f"{plain[r]['encoders'][mod]} · {plain[r]['head']} · {plain[r]['loss']}"
                  + (" ⚑" if plain[r].get("contaminated_on") else "") for r in rr],
             f"{mod}: encoder × head (⚑ = flagged)", out / f"encoders_{mod}.png",
             ["tab:red" if plain[r].get("contaminated_on") else "tab:blue" for r in rr])
    fus = sorted([r for r, m in plain.items() if len(m["modalities"]) > 1], key=lambda r: -val(r)[0])
    bars(fus, [f"{plain[r].get('set') or 'custom'} · {plain[r]['fusion']} · {plain[r]['head']} · {plain[r]['loss']}" for r in fus],
         "Encoder sets and fusion", out / "fusion.png",
         ["tab:red" if plain[r].get("contaminated_on") else "tab:green" for r in fus])
    # heads x losses heatmap for every (set, fusion) that has several of them
    hl = [(r, m) for r, m in plain.items() if m["kind"] in ("fusion", "unimodal")]
    keyf = lambda m: (m.get("set") or "+".join(m["encoders"].values()), m["fusion"])
    for key in {keyf(m) for _, m in hl}:
        rr = [(r, m) for r, m in hl if keyf(m) == key]
        heads, losses = sorted({m["head"] for _, m in rr}), sorted({m["loss"] for _, m in rr})
        if len(heads) * len(losses) < 4:
            continue
        M = pd.DataFrame(np.nan, index=heads, columns=losses)
        for r, m in rr:
            M.loc[m["head"], m["loss"]] = val(r)[0]
        fig, ax = plt.subplots(figsize=(1.3 * len(losses) + 2, 0.7 * len(heads) + 1.5))
        sns.heatmap(M, annot=True, fmt=".3f", cmap="viridis", ax=ax)
        ax.set(title=f"Heads × losses, {key[0]} / {key[1]} (test macro-F1)")
        save(fig, out / f"heads_losses_{key[0]}_{key[1]}.png".replace("/", "_"))
    # cross-validation: macro-F1 of every fold, per run (best 25 by mean)
    L = pd.read_csv(cfg["out"] / "results" / "metrics_long.csv", low_memory=False)
    L["variant"] = L["variant"].fillna("")
    L["value"] = pd.to_numeric(L["value"], errors="coerce")
    cvd = L[(L["split"] == "test") & (L["variant"] == "") & (L["corpus"] == "all") & (L["metric"] == "f1_macro")]
    cvd = cvd.groupby(["run", "fold"])["value"].mean().reset_index()
    multi = cvd.groupby("run")["fold"].nunique()
    cvd = cvd[cvd["run"].isin(multi[multi > 1].index)]
    if len(cvd):
        order = cvd.groupby("run")["value"].mean().sort_values(ascending=False).index[:25]
        sub = cvd[cvd["run"].isin(order)]
        fig, ax = plt.subplots(figsize=(8, 0.32 * len(order) + 1.5))
        sns.boxplot(sub, y="run", x="value", order=order, color="0.9", ax=ax, showfliers=False)
        sns.stripplot(sub, y="run", x="value", order=order, hue="fold", palette="tab10", size=5, ax=ax)
        ax.set(xlabel="test macro-F1 (one point per fold, mean over seeds)", ylabel="", title="Cross-validation folds")
        ax.tick_params(axis="y", labelsize=7)
        ax.legend(title="fold", fontsize=7)
        save(fig, out / "cv_folds.png")
    # Pareto: macro-F1 vs encoder size and extraction time (unimodal runs)
    rows = []
    for r, m in plain.items():
        if m["kind"] in ("unimodal", "baseline") and len(m["modalities"]) == 1:
            em = m["encoder_meta"][m["modalities"][0]]
            rows.append({"run": r, "modality": m["modalities"][0], "encoder": em["name"], "f1": val(r)[0],
                         "params_M": (em.get("params") or np.nan) / 1e6, "sec_per_clip": em.get("sec_per_clip"),
                         "vram": em.get("peak_vram_gb")})
    if rows:
        D = pd.DataFrame(rows).groupby(["modality", "encoder"]).agg(f1=("f1", "max"), params_M=("params_M", "first"),
                                                                  sec=("sec_per_clip", "first")).reset_index()
        fig, ax = plt.subplots(1, 2, figsize=(11, 4))
        for a, col, lab in ((ax[0], "params_M", "encoder parameters (M, log)"), (ax[1], "sec", "extraction s / clip (log)")):
            sub = D[D[col].notna() & (D[col] > 0)]
            sns.scatterplot(sub, x=col, y="f1", hue="modality", ax=a, s=60)
            for _, r in sub.iterrows():
                a.annotate(r["encoder"], (r[col], r["f1"]), fontsize=6, xytext=(3, 3), textcoords="offset points")
            a.set(xscale="log", xlabel=lab, ylabel="best test macro-F1")
        save(fig, out / "pareto.png")
    # modality ablation and missing-modality curves
    V = S[(S["split"] == "test") & (S["corpus"] == "all") & (S["metric"] == "f1_macro")]
    rob = sorted(set(V[V["variant"].str.startswith("mods_")]["run"]))
    for r in rob:
        x = V[(V["run"] == r) & (V["variant"].str.startswith("mods_") | (V["variant"] == ""))].copy()
        x["kept"] = x["variant"].replace("", "all").str.replace("mods_", "")
        fig, ax = plt.subplots(figsize=(6, 3.5))
        ax.bar(x["kept"], x["mean"], yerr=x["std"].fillna(0), capsize=3)
        ax.set(xlabel="modalities kept at test (a = audio, v = video, t = text)", ylabel="macro-F1", title=f"Modality ablation\n{r}")
        save(fig, out / f"ablation_{r}.png")
        m = V[(V["run"] == r) & V["variant"].str.match(r"^miss_\d+$")].copy()
        if len(m):
            m["rate"] = m["variant"].str.replace("miss_", "").astype(int)
            m = pd.concat([m, V[(V["run"] == r) & (V["variant"] == "")].assign(rate=0)]).sort_values("rate")
            fig, ax = plt.subplots(figsize=(5, 3.5))
            ax.errorbar(m["rate"], m["mean"], yerr=m["std"].fillna(0), marker="o", capsize=3, label="shared rate")
            imb = V[(V["run"] == r) & (V["variant"] == "miss_imbalanced")]
            if len(imb):
                ax.axhline(imb["mean"].iloc[0], color="tab:red", ls="--", label="imbalanced (MissBench-style)")
            ax.set(xlabel="% of each modality removed at test", ylabel="macro-F1", title=f"Missing-modality robustness\n{r}")
            ax.legend(fontsize=7)
            save(fig, out / f"missing_{r}.png")
    # learning curve over training fraction
    fr = [(r, m) for r, m in metas.items() if m.get("train_frac", 1) < 1]
    if fr:
        rows = []
        for r, m in fr:
            full = r.rsplit("-frac", 1)[0]
            rows += [{"base": full, "frac": m["train_frac"], "f1": val(r)[0]}, {"base": full, "frac": 1.0, "f1": val(full)[0]}]
        D = pd.DataFrame(rows).drop_duplicates()
        fig, ax = plt.subplots(figsize=(6, 4))
        sns.lineplot(D, x="frac", y="f1", hue="base", marker="o", ax=ax)
        ax.set(xlabel="fraction of training data", ylabel="test macro-F1", title="Learning curves")
        ax.legend(fontsize=6)
        save(fig, out / "train_fraction.png")
    # MELD
    ext = S[(S["split"] == "external") & (S["corpus"] == "all") & (S["metric"] == "f1_weighted")]
    if len(ext):
        fig, ax = plt.subplots(figsize=(max(5, 0.5 * len(ext) + 2), 4))
        ax.bar(range(len(ext)), ext["mean"], yerr=ext["std"].fillna(0), capsize=3)
        ax.set_xticks(range(len(ext)), ext["run"], rotation=40, ha="right", fontsize=7)
        ax.set(ylabel="weighted-F1", title="MELD (held-out, run once)")
        save(fig, out / "meld.png")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["all", "run", "compare", "delta"])
    ap.add_argument("runs", nargs="*")
    ap.add_argument("--smoke", action="store_true")
    a = ap.parse_args()
    cfg = load_cfg()
    if a.smoke:
        cfg["out"] = cfg["out"] / "smoke"
    res = cfg["out"] / "results"
    if not (res / "summary.csv").exists():
        raise SystemExit("run evaluate.py first")
    S = pd.read_csv(res / "summary.csv")
    S["variant"] = S["variant"].fillna("")
    L = pd.read_csv(res / "metrics_long.csv", low_memory=False)
    L["variant"] = L["variant"].fillna("")
    L["value"] = pd.to_numeric(L["value"], errors="coerce")       # the confusion matrices are stored as text
    CI = pd.read_csv(res / "ci.csv") if (res / "ci.csv").exists() else None
    if a.mode == "delta":
        if len(a.runs) != 2:
            raise SystemExit("delta needs two runs")
        delta(cfg, *a.runs)
        return
    if a.mode in ("all", "run"):
        for r in (a.runs if a.mode == "run" else preds_io.runs(cfg)):
            run_figures(cfg, L, r)
    if a.mode in ("all", "compare"):
        compare(cfg, S, CI)
    print("figures ->", cfg["out"] / "figures")


if __name__ == "__main__":
    main()
