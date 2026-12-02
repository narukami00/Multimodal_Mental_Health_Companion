"""Step 4: is the confidence still honest when the data shifts? Calibration, abstention and conformal sets.

For each run (and its leave-one-corpus-out twins <run>-loco_<corpus>) and each condition it has predictions for:
  test                 in-corpus (no shift)          external   MELD (new corpus)
  test__<variant>      noise, occlusion, missing modalities, ASR text (Phase 1 / 2 re-predictions)
  loco_<corpus>        trained without that corpus, tested on it
Each prediction file is scored with the calibrated probabilities (temperature from that seed / fold's val set):
  macro-F1, accuracy, ECE (15 bins), NLL, Brier
  AURC        area under the risk-coverage curve (abstain on the least confident first; lower = better)
  sel@c       accuracy on the c most confident share of clips (the model says "not sure" on the rest)
  conformal   split-conformal sets (LAC) calibrated on the same seed / fold's clean val set at 1 - alpha:
              coverage (target 1 - alpha), mean set size, worst class coverage. Coverage below target = the
              guarantee breaks under that shift.
Writes results/phase3/calibration.csv, calibration.md, figures/phase3/risk_coverage.png, coverage.png."""
import numpy as np
import pandas as pd
from sklearn.metrics import f1_score

from common3 import by_key, exists, load, md, write_md
import preds_io

EPS = 1e-12


def ece(P, y, bins=15):
    conf, ok = P.max(1), P.argmax(1) == y
    e = 0.0
    for lo, hi in zip(np.linspace(0, 1, bins + 1)[:-1], np.linspace(0, 1, bins + 1)[1:]):
        m = (conf > lo) & (conf <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return float(e)


def risk_coverage(P, y):
    """-> coverage grid (1/N .. 1), risk (error rate) at each coverage, sorted by confidence."""
    order = np.argsort(-P.max(1), kind="stable")
    err = (P.argmax(1) != y)[order].astype(float)
    n = np.arange(1, len(y) + 1)
    return n / len(y), np.cumsum(err) / n


def qhat(Pv, yv, alpha):
    s = 1 - Pv[np.arange(len(yv)), yv]
    n = len(s)
    lvl = min(1.0, np.ceil((n + 1) * (1 - alpha)) / n)
    return float(np.quantile(s, lvl, method="higher"))


def metrics(P, y, Pv, yv, cfg):
    c = cfg["p3"]["calibration"]
    k = P.shape[1]
    out = {"n": len(y), "macro_f1": f1_score(y, P.argmax(1), average="macro", zero_division=0),
           "accuracy": float((P.argmax(1) == y).mean()), "ece": ece(P, y),
           "nll": float(-np.log(P[np.arange(len(y)), y] + EPS).mean()),
           "brier": float(((P - np.eye(k)[y]) ** 2).sum(1).mean())}
    cov, risk = risk_coverage(P, y)
    out["aurc"] = float(risk.mean())
    for cv in c["coverages"]:
        i = max(0, int(np.ceil(cv * len(y))) - 1)
        out[f"sel@{cv:g}"] = float(1 - risk[i])
    q = qhat(Pv, yv, c["alpha"])
    sets = P >= 1 - q
    hit = sets[np.arange(len(y)), y]
    out["coverage"] = float(hit.mean())
    out["set_size"] = float(sets.sum(1).mean())
    per = [hit[y == j].mean() for j in range(k) if (y == j).sum() >= 10]
    out["worst_class_cov"] = float(min(per)) if per else np.nan
    return out


def probs(d):
    return d.get("probs_cal", d["probs"]).astype(np.float64)


def conditions(cfg, run):
    """-> list of (condition name, split, variant) this run has."""
    seen = sorted({(sp, v) for _, _, sp, v, _ in preds_io.files(cfg, run) if sp in ("test", "external")})
    return [((sp if not v else f"{sp}__{v}"), sp, v) for sp, v in seen]


def score_run(cfg, run, label=None):
    rows = []
    val = {k: preds_io.load(p) for k, p in by_key(cfg, run, "val").items()}
    for name, split, variant in conditions(cfg, run):
        for key, path in sorted(by_key(cfg, run, split, variant).items()):
            if key not in val:
                continue
            d, v = preds_io.load(path), val[key]
            P, y = probs(d), d["y"]
            r = {"run": label or run, "condition": name if label is None else f"loco_{run.rsplit('loco_', 1)[1]}",
                 "corpus": "all", "seed": key[0], "fold": key[1], **metrics(P, y, probs(v), v["y"], cfg)}
            rows.append(r)
            if split == "test" and not variant and label is None:            # in-corpus, per corpus
                for c in np.unique(d["corpus"]):
                    m = d["corpus"] == c
                    if m.sum() >= 30:
                        rows.append({**r, "corpus": c, **metrics(P[m], y[m], probs(v), v["y"], cfg)})
    return rows


def main():
    cfg = load()
    c = cfg["p3"]["calibration"]
    rows = []
    for run in c["runs"]:
        if not exists(cfg, run):
            print(f"{run}: not found, skipped")
            continue
        rows += score_run(cfg, run)
        for lo in sorted(p.name for p in (cfg["out"] / "preds").glob(f"{run}-loco_*") if (p / "run.json").exists()):
            rows += score_run(cfg, lo, label=run)
        print(f"{run}: done", flush=True)
    if not rows:
        raise SystemExit("no calibration run found")
    df = pd.DataFrame(rows)
    df.to_csv(cfg["r3"] / "calibration.csv", index=False)
    cols = ["macro_f1", "ece", "nll", "aurc", "sel@0.8", "coverage", "set_size", "worst_class_cov"]
    cols = [x for x in cols if x in df]
    g = df[df.corpus == "all"].groupby(["run", "condition"])
    tab = g[cols].mean().round(3)
    tab.insert(0, "seed×fold", g.size())
    tab = tab.reset_index()
    order = {"test": 0, "external": 1}
    tab["_o"] = tab.condition.map(lambda x: order.get(x, 2 if x.startswith("loco") else 3))
    tab = tab.sort_values(["run", "_o", "condition"]).drop(columns="_o")
    per = df[(df.corpus != "all")].groupby(["run", "corpus"])[cols].mean().round(3).reset_index()
    target = 1 - c["alpha"]
    parts = [f"Conformal target coverage {target:.2f} (alpha {c['alpha']}); sel@0.8 = accuracy on the 80% most "
             "confident clips. Scored with temperature-scaled probabilities.",
             "## By condition", md(tab), "## In-corpus test, per corpus", md(per),
             "Read: in-corpus `coverage` should be near the target. Where it drops (MELD, LOCO, noise) the model is "
             "over-confident under shift: its 'sure' answers are not as sure as they look, which matters for an "
             "assistant that must know when to abstain."]
    write_md(cfg, "calibration.md", "Phase 3.4 Calibration, abstention and conformal sets under shift", parts)
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        run0 = next(r for r in c["runs"] if exists(cfg, r))
        fig, ax = plt.subplots(figsize=(6, 4.5))
        for cond in c["curves"]:
            if cond.startswith("loco_"):
                lo = f"{run0}-{cond}"
                if not exists(cfg, lo):
                    continue
                files = by_key(cfg, lo, "test")
            else:
                sp, _, var = cond.partition("__")
                files = by_key(cfg, run0, sp, var)
            if not files:
                continue
            d = preds_io.load(files[sorted(files)[0]])
            cov, risk = risk_coverage(probs(d), d["y"])
            ax.plot(cov, risk, label=cond.replace("external", "MELD"), lw=1.2)
        ax.set_xlabel("coverage (share of clips answered)")
        ax.set_ylabel("error rate on answered clips")
        ax.set_title(run0, fontsize=8)
        ax.legend(fontsize=7)
        fig.tight_layout()
        fig.savefig(cfg["f3"] / "risk_coverage.png", dpi=150)
        t = tab[tab.run == run0]
        fig, ax = plt.subplots(figsize=(0.45 * len(t) + 2, 4))
        ax.bar(range(len(t)), t["coverage"])
        ax.axhline(target, ls="--", c="r", lw=1, label=f"target {target:.2f}")
        ax.set_xticks(range(len(t)), t["condition"].str.replace("external", "MELD"), rotation=60, ha="right", fontsize=7)
        ax.set_ylabel("conformal coverage")
        ax.set_ylim(0, 1)
        ax.legend()
        fig.tight_layout()
        fig.savefig(cfg["f3"] / "coverage.png", dpi=150)
    except (ImportError, StopIteration):
        pass


if __name__ == "__main__":
    main()
