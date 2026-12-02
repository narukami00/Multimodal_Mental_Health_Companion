"""Step 3: which modality drives the fused decision? Counterfactual swaps and disagreement, from saved predictions only.

Works on late fusions made by Phase 2's late_fuse.py: their per-modality source runs and the weights chosen on val per
seed / fold are in run.json, so the fused prediction can be recomputed with one modality changed.

Swap test (test split, and MELD when present): for clip i and modality m, replace m's probabilities with those of a
donor clip j (same corpus, has m, a different true emotion), refuse, and record
  follows donor   fused prediction = donor's label   (m decides)
  keeps own       fused prediction = clip i's label   (the other modalities hold)
  changed         fused prediction differs from the unswapped one
Disagreement: on clips with 2+ modalities, how often the unimodal predictions disagree, fused accuracy when they agree /
disagree, which modality the fusion sides with, and the oracle gap (some modality right, fusion wrong): the headroom
for a reliability-aware fusion.
Writes results/phase3/swaps.csv, disagreement.csv, swaps.md, figures/phase3/swaps.png."""
import sys

import numpy as np
import pandas as pd

from common3 import UPD, exists, load, md, write_md
import preds_io

sys.path.insert(0, str(UPD))
from late_fuse import fuse  # noqa: E402  (Phase 2)


def sources(cfg, run):
    meta = preds_io.meta(cfg, run)
    if meta.get("extra") != "late_fuse":
        raise SystemExit(f"{run} is not a late_fuse run")
    srcs = meta["sources"]
    mods = [preds_io.meta(cfg, r)["modalities"][0] for r in srcs]
    return srcs, mods, meta["weights"]


def stacked(cfg, srcs, s, f, split):
    """-> ids, y, corpus, P (M, N, k) with nan where a source lacks the clip; None if a source lacks the file."""
    ds = []
    for r in srcs:
        hit = [p for s_, f_, sp, v, p in preds_io.files(cfg, r) if (s_, f_, sp, v) == (s, f, split, "")]
        if not hit:
            return None
        ds.append(preds_io.load(hit[0]))
    info = {}
    for d in ds:
        for i, sid in enumerate(d["ids"]):
            info.setdefault(sid, (int(d["y"][i]), str(d["corpus"][i])))
    ids = sorted(info)
    pos = {s_: i for i, s_ in enumerate(ids)}
    k = ds[0]["probs"].shape[1]
    P = np.full((len(srcs), len(ids), k), np.nan, np.float32)
    for j, d in enumerate(ds):
        P[j, [pos[x] for x in d["ids"]]] = d.get("probs_cal", d["probs"])
    return np.array(ids), np.array([info[i][0] for i in ids]), np.array([info[i][1] for i in ids]), P


def swap_rows(P, y, corp, w, mods, rng, repeats):
    have = ~np.isnan(P[..., 0])
    base = fuse(P, w).argmax(1)
    out = []
    for j, m in enumerate(mods):
        for c in np.unique(corp):
            rec = np.flatnonzero((corp == c) & have[j] & (have.sum(0) >= 2))     # clip has m and another modality
            if not len(rec):
                continue
            fol = keep = chg = n = 0
            for _ in range(repeats):
                donors = np.flatnonzero((corp == c) & have[j])
                pick = rng.choice(donors, size=len(rec))
                bad = y[pick] == y[rec]                                  # re-draw donors with the same emotion
                for _t in range(10):
                    if not bad.any():
                        break
                    pick[bad] = rng.choice(donors, size=bad.sum())
                    bad = y[pick] == y[rec]
                ok = ~bad
                Q = P[:, rec[ok]].copy()
                Q[j] = P[j, pick[ok]]
                pr = fuse(Q, w).argmax(1)
                fol += (pr == y[pick[ok]]).sum()
                keep += (pr == y[rec[ok]]).sum()
                chg += (pr != base[rec[ok]]).sum()
                n += ok.sum()
            if n:
                out.append({"modality": m, "corpus": c, "follows_donor": fol / n, "keeps_own": keep / n,
                            "changed": chg / n, "n": int(n)})
    return out


def disagreement(P, y, corp, w, mods):
    have = ~np.isnan(P[..., 0])
    fused = fuse(P, w).argmax(1)
    uni = np.where(have, np.nan_to_num(P).argmax(2), -1)                 # (M, N)
    out = []
    for c in list(np.unique(corp)) + ["all"]:
        sel = (have.sum(0) >= 2) & ((corp == c) if c != "all" else True)
        if not sel.any():
            continue
        u, h, f, t = uni[:, sel], have[:, sel], fused[sel], y[sel]
        preds = [set(u[h[:, i], i]) for i in range(sel.sum())]
        dis = np.array([len(s) > 1 for s in preds])
        any_ok = np.array([t[i] in s for i, s in enumerate(preds)])
        row = {"corpus": c, "clips": int(sel.sum()), "disagree": dis.mean(),
               "acc_agree": (f == t)[~dis].mean() if (~dis).any() else np.nan,
               "acc_disagree": (f == t)[dis].mean() if dis.any() else np.nan,
               "oracle_gap": (any_ok & (f != t)).mean()}
        for j, m in enumerate(mods):
            hm = dis & h[j]
            row[f"sides_{m}"] = (f[hm] == u[j][hm]).mean() if hm.any() else np.nan
            row[f"acc_{m}_disagree"] = (u[j][hm] == t[hm]).mean() if hm.any() else np.nan
        out.append(row)
    return out


def main():
    cfg = load()
    p = cfg["p3"]["swaps"]
    sw, dg = [], []
    for run in p["runs"]:
        if not exists(cfg, run):
            print(f"{run}: not found, skipped")
            continue
        srcs, mods, weights = sources(cfg, run)
        for key, wd in sorted(weights.items()):
            s, f = (int(x[1:]) for x in key.split("_"))
            w = np.array([wd[r] for r in srcs])
            for split in ("test", "external"):
                got = stacked(cfg, srcs, s, f, split)
                if got is None:
                    continue
                ids, y, corp, P = got
                rng = np.random.default_rng(1000 * s + f)
                for r in swap_rows(P, y, corp, w, mods, rng, p["repeats"]):
                    sw.append({"run": run, "split": split, "seed": s, "fold": f, **r})
                for r in disagreement(P, y, corp, w, mods):
                    dg.append({"run": run, "split": split, "seed": s, "fold": f, **r})
        print(f"{run}: done", flush=True)
    if not sw:
        raise SystemExit("no late-fusion run found (swaps.runs)")
    sw, dg = pd.DataFrame(sw), pd.DataFrame(dg)
    sw.to_csv(cfg["r3"] / "swaps.csv", index=False)
    dg.to_csv(cfg["r3"] / "disagreement.csv", index=False)
    a = (sw.groupby(["run", "split", "modality", "corpus"])[["follows_donor", "keeps_own", "changed"]].mean()
         .reset_index())
    tot = (sw.assign(wf=sw.follows_donor * sw.n, wc=sw.changed * sw.n).groupby(["run", "split", "modality"])
           .apply(lambda g: pd.Series({"follows_donor": g.wf.sum() / g.n.sum(), "changed": g.wc.sum() / g.n.sum()}),
                  include_groups=False).reset_index())
    d = dg.groupby(["run", "split", "corpus"]).mean(numeric_only=True).drop(columns=["seed", "fold"]).reset_index()
    parts = ["## Swap test: share of fused decisions that follow the swapped-in modality (all corpora)", md(tot),
             "## Per corpus", md(a),
             "## Disagreement between the unimodal predictions",
             md(d),
             "Read: `follows_donor` near 1 for one modality = the fusion is driven by it; near 0 = ignored. "
             "`oracle_gap` = share of clips where some modality was right but the fusion was wrong: the room a "
             "reliability-aware fusion could recover."]
    write_md(cfg, "swaps.md", "Phase 3.3 Modality swaps and disagreement", parts)
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        t = tot[tot.split == "test"].pivot(index="run", columns="modality", values="follows_donor")
        fig, ax = plt.subplots(figsize=(6, 0.6 * len(t) + 1.5))
        im = ax.imshow(t.to_numpy(), vmin=0, vmax=1, cmap="viridis")
        ax.set_xticks(range(t.shape[1]), t.columns)
        ax.set_yticks(range(t.shape[0]), t.index, fontsize=7)
        for (i, j), v in np.ndenumerate(t.to_numpy()):
            ax.text(j, i, f"{v:.2f}", ha="center", va="center", color="w" if v < 0.6 else "k")
        fig.colorbar(im, label="fused prediction follows the swapped modality")
        fig.tight_layout()
        fig.savefig(cfg["f3"] / "swaps.png", dpi=150)
    except ImportError:
        pass


if __name__ == "__main__":
    main()
