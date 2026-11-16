"""Late fusion of unimodal runs: weighted mean of their calibrated probabilities, weights chosen on validation.
The way to fuse fine-tuned encoders (each fold's models only saw that fold's training speakers, so nothing leaks).
Run it on the frozen twins as well for a like-for-like comparison.

  python late_fuse.py --runs ft-audio-wavlm_large-mlp-ce ft-video-clip_b16-mlp-ce ft-text-roberta_large-mlp-ce
  python late_fuse.py --runs uni-audio-wavlm_large-mlp-ce uni-video-clip_b16-mlp-ce uni-text-roberta_large-mlp-ce

Per seed and fold: the weights (a grid over the simplex, step 0.1) that give the best val macro-F1; a clip without some
modality averages over the runs that have it. Saves an ordinary run (val, test, and MELD when every source has it):
late-<source names joined>, kind fusion, so Phase 1's evaluate.py / plots.py / stats.py treat it like any fusion run."""
import argparse
import itertools

import numpy as np
import pandas as pd
from sklearn.metrics import f1_score

from common import load                          # first: puts Phase 1's folder on sys.path
import preds_io                                               # Phase 1


def grid(m, step=0.1):
    n = int(round(1 / step))
    return [np.array(c) / n for c in itertools.product(range(n + 1), repeat=m) if sum(c) == n]


def stack(files, ids):
    """-> P (M, N, k) calibrated probabilities (nan where a run lacks the clip)."""
    k = next(iter(files.values()))["probs"].shape[1]
    P = np.full((len(files), len(ids), k), np.nan, np.float32)
    pos = {s: i for i, s in enumerate(ids)}
    for j, d in enumerate(files.values()):
        p = d.get("probs_cal", d["probs"])
        P[j, [pos[s] for s in d["ids"]]] = p
    return P


def fuse(P, w):
    have = ~np.isnan(P[..., 0])                                # (M, N)
    ww = w[:, None] * have
    ww = ww / np.where(ww.sum(0) > 0, ww.sum(0), 1)
    out = np.nansum(P * ww[..., None], 0)
    none = ww.sum(0) == 0                                      # weight 0 on every run this clip has: plain mean
    if none.any():
        out[none] = np.nanmean(P[:, none], 0)
    return out / out.sum(1, keepdims=True)


def temp_scale(P, T):
    z = np.log(np.clip(P, 1e-12, 1)) / T
    z = np.exp(z - z.max(1, keepdims=True))
    return z / z.sum(1, keepdims=True)


def fit_temp(P, y):
    """Temperature for the fused probabilities (log-probabilities as logits), by val NLL over a log grid. Averaging
    calibrated probabilities is not itself calibrated (the mean is flatter), so the fusion gets its own temperature."""
    Ts = np.exp(np.linspace(np.log(0.1), np.log(5), 300))
    nll = [-np.log(temp_scale(P, t)[np.arange(len(y)), y] + 1e-12).mean() for t in Ts]
    return float(Ts[int(np.argmin(nll))])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", nargs="+", required=True)
    ap.add_argument("--name")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    metas = {r: preds_io.meta(cfg, r) for r in a.runs}
    name = a.name or "late-" + "+".join(a.runs)
    files = {r: {(s, f, sp): p for s, f, sp, v, p in preds_io.files(cfg, r) if not v} for r in a.runs}
    keys = set.intersection(*(set(f) for f in files.values()))
    combos = sorted({(s, f) for s, f, sp in keys if sp == "val"})
    if not combos:
        raise SystemExit("the runs share no seed / fold with validation predictions")
    W = grid(len(a.runs))
    weights, temps = {}, {}
    for s, f in combos:
        d = {sp: {r: preds_io.load(files[r][(s, f, sp)]) for r in a.runs} for sp in ("val", "test", "external")
             if all((s, f, sp) in files[r] for r in a.runs)}
        ids = {sp: sorted(set().union(*(set(x["ids"]) for x in dd.values()))) for sp, dd in d.items()}
        info = {}
        for sp, dd in d.items():                               # labels / corpus / speaker per clip, from any source
            m = {}
            for x in dd.values():
                for i, sid in enumerate(x["ids"]):
                    m.setdefault(sid, (x["y"][i], x["corpus"][i], x["group"][i]))
            info[sp] = m
        Pv = stack(d["val"], ids["val"])
        yv = np.array([info["val"][i][0] for i in ids["val"]])
        scores = [f1_score(yv, fuse(Pv, w).argmax(1), average="macro", zero_division=0) for w in W]
        best = max(range(len(W)), key=lambda i: (round(scores[i], 6), -np.abs(W[i] - 1 / len(a.runs)).sum()))
        w = W[best]
        weights[f"s{s}_f{f}"] = dict(zip(a.runs, map(float, w)))
        T = fit_temp(fuse(Pv, w), yv)
        temps[f"s{s}_f{f}"] = T
        for sp in d:
            P = fuse(stack(d[sp], ids[sp]), w)
            rows = {"sample_id": np.array(ids[sp]), "y": np.array([info[sp][i][0] for i in ids[sp]]),
                    "corpus": np.array([info[sp][i][1] for i in ids[sp]]), "group": np.array([info[sp][i][2] for i in ids[sp]])}
            preds_io.save(cfg, name, s, f, sp, pd.DataFrame(rows), P, temp_scale(P, T))
        print(f"seed {s} fold {f}: weights {np.round(w, 2).tolist()} T={T:.2f} (val macro-F1 {scores[best]:.3f})")
    mods = [m for r in a.runs for m in metas[r]["modalities"]]
    meta = {"run": name, "kind": "fusion", "extra": "late_fuse", "modalities": mods,
            "encoders": {m: e for r in a.runs for m, e in metas[r]["encoders"].items()}, "set": None,
            "fusion": "late_prob", "head": metas[a.runs[0]]["head"], "loss": metas[a.runs[0]]["loss"], "loco": None,
            "train_frac": 1, "split_mode": cfg["split"]["mode"], "folds": sorted({f for _, f in combos}),
            "sources": a.runs, "weights": weights, "temperatures": temps, "encoder_meta": {m: em for r in a.runs for m, em in metas[r].get("encoder_meta", {}).items()},
            "contaminated_on": sorted(set().union(*(metas[r].get("contaminated_on", []) for r in a.runs)))}
    preds_io.write_meta(cfg, name, meta)
    print(f"{name} -> {preds_io.run_dir(cfg, name)}")


if __name__ == "__main__":
    P = np.array([[[0.9, 0.1], [np.nan, np.nan]], [[0.2, 0.8], [0.3, 0.7]]], np.float32)
    f = fuse(P, np.array([1.0, 0.0]))
    assert np.allclose(f[0], [0.9, 0.1]) and np.allclose(f[1], [0.3, 0.7])     # clip 1 has only run 2
    assert len(grid(3)) == 66
    main()
