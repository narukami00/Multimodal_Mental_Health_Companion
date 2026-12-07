"""Train the DEPLOYABLE heads (demo model v0): the same joint network as the grouped evaluation (va_head.NetVA: 7-class + valence
3-class + arousal 3-class, audio+text+face with modality dropout), trained on ALL train+val rows that carry any label, 5 seeds,
fixed 18 epochs.  The test split and MELD are never read.  Also fits the calibration temperatures (one per presence pattern and
head) from the person-grouped OUT-OF-FOLD logits (grouped_oof.npz, grouped_va_oof.npz) so they are not fitted on training fits.
Output: probe_cache/service/heads_s<seed>.pt (state_dict + dims), temps.json {pattern: {l7, lv, la}}.
Run (venv): emb/Scripts/python train_prod.py [--seeds 5] [--epochs 18]
"""
import argparse
import json
import time

import numpy as np
import torch

from bench_common import CACHE
from calibrate_abstain import fit_temp
from eval_grouped import PATTERNS
from eval_grouped_va import train
from fused_cache import load
from va_head import targets

OUT = CACHE / "service"
FUS = CACHE / "fusion_full"
dev = "cuda"


def fit_temps(C):
    """temperature per pattern and head from the pooled out-of-fold ensemble logits."""
    val_all, aro_all = targets(C["meta"])
    Zv = np.load(FUS / "grouped_va_oof.npz")
    rows = Zv["idx"]
    lab = {"l7": C["y"][rows], "lv": val_all[rows], "la": aro_all[rows]}
    temps = {}
    for p in PATTERNS:
        temps[p] = {}
        for h in ("l7", "lv", "la"):
            L = np.nanmean(Zv[f"{p}_{h}"], axis=0)
            ok = np.isfinite(L[:, 0]) & (lab[h] >= 0)
            temps[p][h] = float(fit_temp(L[ok], lab[h][ok])) if ok.sum() > 200 else 1.0
    return temps


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=5)
    ap.add_argument("--epochs", type=int, default=18)
    a = ap.parse_args()
    t0 = time.time()
    OUT.mkdir(exist_ok=True)
    C = load()
    meta, y = C["meta"], C["y"]
    val, aro = targets(meta)
    use = meta.split.isin(["train", "val"]).values & C["hA"] & ((y >= 0) | (val >= 0) | (aro >= 0))  # test split never used
    D = dict(y=y, val=val, aro=aro, X=[torch.tensor(np.asarray(C[k]), device=dev) for k in ("XA", "XT", "XV")], H=[C["hA"], C["hT"], C["hV"]])
    rows = np.where(use)[0]
    print("training rows", len(rows), round(time.time() - t0), "s", flush=True)
    for seed in range(a.seeds):
        net = train(D, rows, seed, a.epochs)
        torch.save({"state": net.state_dict(), "dims": [x.shape[1] for x in D["X"]]}, OUT / f"heads_s{seed}.pt")
        print("seed", seed, round(time.time() - t0), "s", flush=True)
    temps = fit_temps(C)
    (OUT / "temps.json").write_text(json.dumps(temps, indent=1))
    print("temperatures:", json.dumps({p: {h: round(v, 2) for h, v in d.items()} for p, d in temps.items()}), flush=True)


if __name__ == "__main__":
    main()
