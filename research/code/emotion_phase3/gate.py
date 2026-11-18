"""Step 6: reliability-gate pilot. Can per-clip modality weights beat the fixed late-fusion weights under shift?

Input: a late fusion from late_fuse.py (its source unimodal runs give per-modality probabilities for val, test, MELD).
For every seed / fold, each method fuses the same per-modality probabilities and is fitted on that fold's val set only
(training corpora); test (in-corpus) and MELD (never seen) are untouched:
  fixed     the late_fuse weights (one weight per modality for all clips): the locked baseline
  equal     the same weight for every modality the clip has
  maxconf   only the most confident modality
  entropy   w_m ∝ exp(-H_m / tau), tau chosen on val (training-free reliability heuristic)
  gate      learned linear gate: per-clip cues -> softmax weights over the clip's modalities, trained on val NLL
            cues per modality: present, max prob, normalised entropy, top-1/top-2 margin, agrees with the others;
            plus pairwise argmax agreement. No corpus label, no clip label.
  oracle    a clip counts as right if any modality is right (upper bound for any weighting; accuracy only)
Each fused output gets its own temperature on val. Saved as ordinary runs (<method>-<base>) so calibration.py and
Phase 1's evaluate.py can score them. Writes results/phase3/gate.md, gate.csv."""
import itertools
import sys

import numpy as np
import pandas as pd
from scipy.optimize import minimize
from scipy.stats import wilcoxon
from sklearn.metrics import balanced_accuracy_score, f1_score

from common3 import UPD, exists, fmt, load, md, write_md
import preds_io

sys.path.insert(0, str(UPD))
from late_fuse import fit_temp, fuse, temp_scale  # noqa: E402  (Phase 2)
from swaps import sources, stacked  # noqa: E402  (Phase 3)

K_EPS = 1e-12


# ---------------- cues ----------------
def cues(P):
    """P (M, N, k) with nan rows for missing modalities -> C (N, F) cue matrix, have (M, N)."""
    M, N, k = P.shape
    have = ~np.isnan(P[..., 0])
    Q = np.nan_to_num(P)
    top = np.sort(Q, 2)
    maxp, margin = top[..., -1], top[..., -1] - top[..., -2]
    ent = -(Q * np.log(Q + K_EPS)).sum(2) / np.log(k)
    am = Q.argmax(2)
    cols = []
    for m in range(M):
        others = [j for j in range(M) if j != m]
        agree = np.zeros(N)
        cnt = np.zeros(N)
        for j in others:
            both = have[m] & have[j]
            agree += both * (am[m] == am[j])
            cnt += both
        cols += [have[m].astype(float), maxp[m] * have[m], ent[m] * have[m], margin[m] * have[m],
                 np.where(cnt > 0, agree / np.maximum(cnt, 1), 0.0)]
    for a, b in itertools.combinations(range(M), 2):
        cols.append(((am[a] == am[b]) & have[a] & have[b]).astype(float))
    return np.stack(cols, 1), have


def mix(P, W):
    """Per-clip weights W (N, M) -> fused (N, k)."""
    out = np.einsum("nm,mnk->nk", W, np.nan_to_num(P))
    return out / np.maximum(out.sum(1, keepdims=True), K_EPS)


def masked_softmax(Z, have):
    Z = np.where(have.T, Z, -np.inf)
    Z = Z - Z.max(1, keepdims=True)
    E = np.exp(Z)
    return E / E.sum(1, keepdims=True)


# ---------------- learned gate ----------------
class Gate:
    """z_m = c . A[:, m] + b_m, weights = softmax over present modalities; trained on val NLL + l2."""

    def __init__(self, l2=1e-2):
        self.l2 = l2

    def fit(self, P, y):
        C, have = cues(P)
        self.mu, self.sd = C.mean(0), C.std(0) + 1e-6
        X = (C - self.mu) / self.sd
        M, N = have.shape
        F = X.shape[1]
        Q = np.nan_to_num(P)
        Py = Q[:, np.arange(N), y].T                                 # (N, M) prob of the true class per modality

        def f(theta):
            A, b = theta[:F * M].reshape(F, M), theta[F * M:]
            W = masked_softmax(X @ A + b, have)
            py = (W * Py).sum(1) + K_EPS
            loss = -np.log(py).mean() + self.l2 * (A ** 2).sum()
            dZ = -(W * (Py - py[:, None])) / py[:, None] / N          # d loss / d z  (softmax Jacobian)
            dZ = np.where(have.T, dZ, 0.0)
            return loss, np.concatenate([(X.T @ dZ + 2 * self.l2 * A).ravel(), dZ.sum(0)])

        r = minimize(f, np.zeros(F * M + M), jac=True, method="L-BFGS-B", options={"maxiter": 500})
        self.A, self.b = r.x[:F * M].reshape(F, M), r.x[F * M:]
        return self

    def weights(self, P):
        C, have = cues(P)
        return masked_softmax(((C - self.mu) / self.sd) @ self.A + self.b, have)


# ---------------- methods ----------------
def weights_for(method, P, have, w_fixed, tau=None, gate=None):
    M, N = have.shape
    if method == "fixed":
        W = np.repeat(w_fixed[None], N, 0) * have.T
    elif method == "equal":
        W = have.T.astype(float)
    elif method == "maxconf":
        mp = np.where(have, np.nan_to_num(P).max(2), -1)
        W = np.eye(M)[mp.argmax(0)]
    elif method == "entropy":
        Q = np.nan_to_num(P)
        H = -(Q * np.log(Q + K_EPS)).sum(2) / np.log(P.shape[2])
        W = np.exp(-H / tau).T * have.T
    else:
        W = gate.weights(P)
    s = W.sum(1, keepdims=True)
    W = np.where(s > 0, W / np.maximum(s, K_EPS), have.T / np.maximum(have.sum(0)[:, None], 1))
    return W


def ece(P, y, bins=15):
    conf, ok = P.max(1), P.argmax(1) == y
    e = 0.0
    for lo, hi in zip(np.linspace(0, 1, bins + 1)[:-1], np.linspace(0, 1, bins + 1)[1:]):
        m = (conf > lo) & (conf <= hi)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return e


METHODS = ["fixed", "equal", "maxconf", "entropy", "gate"]


def run_base(cfg, base, rows, recov):
    srcs, mods, weights = sources(cfg, base)
    tag = base.replace("late-", "", 1)
    for key, wd in sorted(weights.items()):
        s, f = (int(x[1:]) for x in key.split("_"))
        w_fixed = np.array([wd[r] for r in srcs])
        data = {sp: stacked(cfg, srcs, s, f, sp) for sp in ("val", "test", "external")}
        if data["val"] is None or data["test"] is None:
            continue
        _, yv, _, Pv = data["val"]
        hv = ~np.isnan(Pv[..., 0])
        taus = np.exp(np.linspace(np.log(0.02), np.log(2), 40))
        tau = max(taus, key=lambda t: f1_score(yv, mix(Pv, weights_for("entropy", Pv, hv, w_fixed, tau=t)).argmax(1),
                                               average="macro", zero_division=0))
        gate = Gate().fit(Pv, yv)
        fused = {}
        for meth in METHODS:
            Fv = mix(Pv, weights_for(meth, Pv, hv, w_fixed, tau, gate))
            T = fit_temp(Fv, yv)
            for sp, got in data.items():
                if got is None:
                    continue
                ids, y, corp, P = got
                h = ~np.isnan(P[..., 0])
                Fp = mix(P, weights_for(meth, P, h, w_fixed, tau, gate))
                Fc = temp_scale(Fp, T)
                fused[(meth, sp)] = Fp.argmax(1)
                preds_io.save(cfg, f"{meth}-{tag}", s, f, sp, pd.DataFrame(
                    {"sample_id": ids, "y": y, "corpus": corp, "group": corp}), Fp, Fc)
                if sp == "val":
                    continue
                r = {"base": base, "method": meth, "split": sp, "seed": s, "fold": f,
                     "macro_f1": f1_score(y, Fp.argmax(1), average="macro", zero_division=0),
                     "uar": balanced_accuracy_score(y, Fp.argmax(1)),
                     "weighted_f1": f1_score(y, Fp.argmax(1), average="weighted", zero_division=0),
                     "ece": ece(Fc, y)}
                rows.append(r)
                if meth == "fixed":                               # oracle once per file
                    uni = np.where(h, np.nan_to_num(P).argmax(2), -1)
                    anyok = (uni == y[None]).any(0)
                    rows.append({**r, "method": "oracle", "macro_f1": np.nan, "uar": np.nan, "weighted_f1": np.nan,
                                 "ece": np.nan, "accuracy": anyok.mean()})
                r["accuracy"] = float((Fp.argmax(1) == y).mean())
        for sp in ("test", "external"):                            # oracle-gap recovery vs fixed
            got = data[sp]
            if got is None:
                continue
            ids, y, corp, P = got
            h = ~np.isnan(P[..., 0])
            uni = np.where(h, np.nan_to_num(P).argmax(2), -1)
            gap = (uni == y[None]).any(0) & (fused[("fixed", sp)] != y)
            okfix = fused[("fixed", sp)] == y
            for meth in METHODS[1:]:
                pr = fused[(meth, sp)]
                recov.append({"base": base, "method": meth, "split": sp, "seed": s, "fold": f, "gap_clips": int(gap.sum()),
                              "recovered": float((pr[gap] == y[gap]).mean()) if gap.any() else np.nan,
                              "broken": float((pr[okfix] != y[okfix]).mean()),
                              "net_acc_change": float((pr == y).mean() - okfix.mean())})
        print(f"{base} s{s} f{f}: tau={tau:.3f}", flush=True)
    for meth in METHODS:
        preds_io.write_meta(cfg, f"{meth}-{tag}", {"run": f"{meth}-{tag}", "kind": "fusion", "extra": "gate_pilot",
                                                  "base": base, "sources": srcs, "modalities": mods, "fusion": meth,
                                                  "folds": sorted({int(k.split('_f')[1]) for k in weights})})


def main():
    cfg = load()
    rows, recov = [], []
    for base in cfg["p3"]["gate"]["bases"]:
        if not exists(cfg, base):
            print(f"{base}: not found, skipped")
            continue
        run_base(cfg, base, rows, recov)
    if not rows:
        raise SystemExit("no base fusion found (gate.bases)")
    df, rc = pd.DataFrame(rows), pd.DataFrame(recov)
    df.to_csv(cfg["r3"] / "gate.csv", index=False)
    rc.to_csv(cfg["r3"] / "gate_recovery.csv", index=False)
    parts = ["Per-clip modality weighting vs the fixed late-fusion weights. Every method is fitted on the fold's val "
             "set (training corpora only); MELD is never seen. Mean ± std over seed × fold; Wilcoxon = paired vs `fixed`."]
    for base, g in df.groupby("base"):
        tab = []
        for meth in METHODS + ["oracle"]:
            r = {"method": meth}
            for sp, name in (("test", "test"), ("external", "MELD")):
                x = g[(g.method == meth) & (g.split == sp)].sort_values(["seed", "fold"])
                fx = g[(g.method == "fixed") & (g.split == sp)].sort_values(["seed", "fold"])
                if meth == "oracle":
                    r[f"{name} acc"] = fmt(x["accuracy"])
                    continue
                r[f"{name} macro-F1"] = fmt(x["macro_f1"])
                r[f"{name} UAR"] = fmt(x["uar"])
                r[f"{name} acc"] = fmt(x["accuracy"])
                r[f"{name} ECE"] = fmt(x["ece"])
                if meth != "fixed" and len(x) == len(fx) and len(x) >= 5:
                    d = x["uar"].to_numpy() - fx["uar"].to_numpy()
                    r[f"{name} ΔUAR"] = f"{d.mean():+.3f} (p={wilcoxon(d).pvalue:.3g})" if np.any(d) else "+0.000"
            tab.append(r)
        parts += [f"## Base: `{base}`", md(pd.DataFrame(tab).fillna(""))]
        rr = rc[rc.base == base].groupby(["method", "split"])[["gap_clips", "recovered", "broken", "net_acc_change"]].mean()
        parts += ["Oracle-gap recovery (clips where some modality was right but `fixed` was wrong: share now right; "
                  "`broken` = share of clips `fixed` got right that the method gets wrong):", md(rr.round(3).reset_index())]
    parts.append("**Go / no-go:** the Q1 method is promising if `gate` (or `entropy`) raises MELD UAR over `fixed` "
                 "with a consistent sign across folds, without lowering in-corpus test.")
    write_md(cfg, "gate.md", "Phase 3.6 Reliability-gate pilot", parts)


if __name__ == "__main__":
    main()
