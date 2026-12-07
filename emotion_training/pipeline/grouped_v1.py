"""Person-grouped out-of-fold evaluation for a train_v1 recipe (the report's main in-domain table, same protocol as v0's
eval_grouped.py / eval_grouped_va.py so v0 and v1 can be compared on identical clips).

Folds: IEMOCAP = leave-one-session-out over sessions 1-4 (session 5 = test, never read); CREMA-D / RAVDESS / MOSEI =
5 folds by crc32(group_id) (actor / video).  Scored rows: train+val clips of those corpora with audio.  Each fold's model
is trained on the other folds (plus MELD train/dev and GoEmotions train when the recipe uses them; MELD test is never
read), 3 seeds, fixed epochs; every held-out row is scored under every presence pattern it supports.
Normalisation follows the recipe exactly as served: speaker recipes use each person's own shrunk mean (label-free, as the
deployed UserBaselineTracker does after calibration); corpus recipes are scored with the deployed MOSEI-reference
normalisation unless --eval-norm own.
Outputs probe_cache/v1/grouped/<name>_oof.npz (idx, fold, <pattern>_{l7,lv,la} [seeds, m, k]) and <name>_report.json:
macro-F1 of the seed-ensemble per corpus x pattern, the paired face gain (A->AV, AT->ATV) with a 95% cluster-bootstrap
CI over groups, the direct-valence vs derived-valence comparison, and ECE before/after per-pattern temperature scaling.
Run (venv): emb/Scripts/python grouped_v1.py --name v1 --norm speaker --meld 0.5 --soft   (same switches as train_v1.py)
"""
import argparse
import json
import time
import zlib

import numpy as np
import torch
import torch.nn.functional as F
from sklearn.metrics import f1_score

import train_v1 as T
from calibrate_abstain import fit_temp
from fusion_data import manifest
from fusion_train import ece

SCORED = ["cremad", "ravdess", "iemocap", "mosei"]
GAINS = [("ravdess", "A", "AV"), ("cremad", "A", "AV"), ("iemocap", "AT", "ATV"), ("mosei", "AT", "ATV"), ("iemocap", "A", "AT")]


def folds(D):
    gid = manifest().set_index("sample_id").group_id.reindex(D["meta"].sample_id).fillna("").values
    f = np.full(len(gid), -1)
    for i, (c, g) in enumerate(zip(D["corpus"], gid)):
        if c == "iemocap":
            f[i] = int(g.split("ses")[-1]) - 1
        elif c in SCORED:
            f[i] = zlib.crc32(g.encode()) % 5
    return f, gid


def boot_gain(y, pa, pb, groups, n=1000, seed=0):
    rng = np.random.default_rng(seed)
    ug = np.unique(groups)
    pos = {g: np.where(groups == g)[0] for g in ug}
    diffs = []
    for _ in range(n):
        idx = np.concatenate([pos[g] for g in rng.choice(ug, len(ug))])
        diffs.append(f1_score(y[idx], pb[idx], average="macro") - f1_score(y[idx], pa[idx], average="macro"))
    return float(np.percentile(diffs, 2.5)), float(np.percentile(diffs, 97.5))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--norm", default="corpus", choices=["corpus", "speaker", "global", "mixed"])
    ap.add_argument("--eval-norm", default="serve", choices=["serve", "own", "cold"])
    ap.add_argument("--meld", type=float, default=0.0)
    ap.add_argument("--goemo", type=float, default=0.0)
    ap.add_argument("--soft", action="store_true")
    ap.add_argument("--balance", type=float, default=0.0)
    ap.add_argument("--domain", action="store_true")
    ap.add_argument("--bands", default="v0", choices=list(T.BAND_SETS))
    ap.add_argument("--face", default="cremad,ravdess,iemocap,mosei,meld")
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--epochs", type=int, default=18)
    a = ap.parse_args()
    T.BANDS.clear()
    T.BANDS.update(T.BAND_SETS[a.bands])
    t0 = time.time()
    out_dir = T.OUT / "grouped"
    out_dir.mkdir(parents=True, exist_ok=True)
    D = T.load_or_build(a.face.split(","))
    if a.goemo > 0:
        D = T.add_goemotions(D, ("train", "val"))
    fold, gid = folds(D)
    corpus = D["corpus"]
    labelled = (D["y"] >= 0) | (D["val"] >= 0) | (D["aro"] >= 0)
    in_tv = np.isin(D["split"], ["train", "val"])
    scored = np.where(in_tv & np.isin(corpus, SCORED) & D["H"][0] & labelled)[0]
    extra = in_tv & labelled & (((corpus == "meld") & (a.meld > 0) & D["H"][0]) | ((corpus == "goemo") & (a.goemo > 0)))
    ref_rows = in_tv & (corpus != "goemo") & ((corpus != "meld") | (a.meld > 0))
    X, stats = T.normalise(D, "speaker" if a.norm == "mixed" else a.norm, ref_rows)
    fixed = None  # every row against the fixed serving reference, no per-person mean (= the user baseline OFF)
    if a.norm == "mixed" or (a.eval_norm == "cold" and a.norm != "corpus"):
        fixed = [np.nan_to_num(np.where(h[:, None], (x - stats[m][0]) / stats[m][1], 0.0)).astype(np.float16)
                 for m, x, h in zip("ATV", D["X"], D["H"])]
    Xe = T.serve_normalise(D, ref_rows) if a.norm == "corpus" and a.eval_norm == "serve" else None
    if a.eval_norm == "cold" and a.norm != "corpus":
        Xe = fixed
    Xg = [torch.tensor(x, device=T.dev) for x in X]
    Xeg = Xg if Xe is None else [torch.tensor(x, device=T.dev) for x in Xe]
    Xaltg = None if a.norm != "mixed" else (Xeg if Xe is fixed else [torch.tensor(x, device=T.dev) for x in fixed])
    del X, Xe, fixed
    pos = {r: i for i, r in enumerate(scored)}
    pats = T.ALL_PATTERNS
    oof = {f"{p}_{h}": np.full((a.seeds, len(scored), k), np.nan, np.float32) for p in pats for h, k in (("l7", 7), ("lv", 3), ("la", 3))}
    print(a.name, "scored rows", len(scored), "folds", np.bincount(fold[scored]).tolist(), "extra train rows", int(extra.sum()),
          round(time.time() - t0), "s", flush=True)
    for k in range(5):
        te = scored[fold[scored] == k]
        tr = np.concatenate([scored[fold[scored] != k], np.where(extra)[0]])
        for seed in range(a.seeds):
            net = T.train(D, Xg, tr, a, seed, Xaltg)
            for p in pats:
                need = ["ATV".index(m) for m in p]
                ok = te[np.all([D["H"][j][te] for j in need], axis=0)]
                if "T" in p:
                    ok = ok[~np.isin(corpus[ok], list(T.ACTED))]
                if len(ok) == 0:
                    continue
                t = torch.tensor(ok, device=T.dev)
                ms = [torch.full((len(ok),), 1.0 if j in need else 0.0, device=T.dev) for j in range(3)]
                dom = torch.ones(len(ok), dtype=torch.long, device=T.dev)
                with torch.no_grad():
                    l7, lv, la, _ = net([x[t].float() for x in Xeg], ms, dom)
                ii = [pos[r] for r in ok]
                oof[f"{p}_l7"][seed, ii], oof[f"{p}_lv"][seed, ii], oof[f"{p}_la"][seed, ii] = (
                    l7.cpu().numpy(), lv.cpu().numpy(), la.cpu().numpy())
            print("fold", k, "seed", seed, round(time.time() - t0), "s", flush=True)
    np.savez(out_dir / f"{a.name}_oof.npz", idx=scored, fold=fold[scored], **oof)

    # ---- report
    y7, yv = D["y"][scored], D["val"][scored]
    c_s, g_s = corpus[scored], gid[scored]
    rep = {"name": a.name, "args": vars(a), "f1": {}, "gain": [], "valence": {}, "ece": {}}
    ens = {p: np.nanmean(oof[f"{p}_l7"], 0) for p in pats}
    for c in SCORED:
        for p in pats:
            m = (c_s == c) & np.isfinite(ens[p][:, 0]) & (y7 >= 0)
            if m.sum() >= 30:
                rep["f1"][f"{c}_{p}"] = dict(n=int(m.sum()), clusters=int(len(np.unique(g_s[m]))),
                                            f1=float(f1_score(y7[m], ens[p][m].argmax(1), average="macro")))
    for c, pa, pb in GAINS:
        m = (c_s == c) & np.isfinite(ens[pa][:, 0]) & np.isfinite(ens[pb][:, 0]) & (y7 >= 0)
        if m.sum() < 30:
            continue
        fa = f1_score(y7[m], ens[pa][m].argmax(1), average="macro")
        fb = f1_score(y7[m], ens[pb][m].argmax(1), average="macro")
        lo, hi = boot_gain(y7[m], ens[pa][m].argmax(1), ens[pb][m].argmax(1), g_s[m])
        rep["gain"].append(dict(corpus=c, base=pa, plus=pb, n=int(m.sum()), clusters=int(len(np.unique(g_s[m]))),
                                f1_base=float(fa), f1_plus=float(fb), gain=float(fb - fa), ci=[lo, hi]))
    for c in ("mosei", "iemocap"):
        p = "AT"
        lv = np.nanmean(oof[f"{p}_lv"], 0)
        m = (c_s == c) & np.isfinite(lv[:, 0]) & (yv >= 0)
        if m.sum() >= 30:
            p7 = F.softmax(torch.tensor(ens[p][m]), -1).numpy()
            derived = np.stack([p7[:, [2, 3, 4, 5]].sum(1), p7[:, 0], p7[:, [1, 6]].sum(1)], 1)
            rep["valence"][c] = dict(n=int(m.sum()), head_f1=float(f1_score(yv[m], lv[m].argmax(1), average="macro")),
                                     derived_f1=float(f1_score(yv[m], derived.argmax(1), average="macro")))
    for p in pats:
        m = np.isfinite(ens[p][:, 0]) & (y7 >= 0)
        if m.sum() < 200:
            continue
        L, y = ens[p][m], y7[m]
        tmp = fit_temp(L, y)
        rep["ece"][p] = dict(raw=ece(F.softmax(torch.tensor(L), -1).numpy(), y),
                             scaled=ece(F.softmax(torch.tensor(L / tmp), -1).numpy(), y), temp=float(tmp))
    (out_dir / f"{a.name}_report.json").write_text(json.dumps(rep, indent=1, default=float))
    for kk, v in rep["f1"].items():
        print(f"{kk:16s} n={v['n']:6d} f1={v['f1']:.3f}")
    for g in rep["gain"]:
        print(f"gain {g['corpus']:8s} {g['base']}->{g['plus']}: {g['f1_base']:.3f} -> {g['f1_plus']:.3f} "
              f"({g['gain']:+.3f} [{g['ci'][0]:+.3f}, {g['ci'][1]:+.3f}])")
    print("valence", json.dumps(rep["valence"]), "\nece", json.dumps(rep["ece"]), flush=True)


if __name__ == "__main__":
    main()
