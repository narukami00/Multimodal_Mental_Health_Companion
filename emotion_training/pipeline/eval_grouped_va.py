"""Grouped out-of-fold predictions for the 7-class, valence (3-class) and arousal (3-class) heads trained jointly (va_head.NetVA),
same protocol as eval_grouped.py: folds by person / video / session (IEMOCAP leave-one-session-out over sessions 1-4), arm B rows
plus every row with a valence or arousal label (MOSEI sentiment for all clips, IEMOCAP ratings for all utterances), 3 seeds,
fixed 18 epochs (no early stopping), test split and MELD never read.
Output: probe_cache/fusion_full/grouped_va_oof.npz: idx, fold, and per presence pattern p: <p>_l7 [seeds,m,7], <p>_lv [seeds,m,3],
<p>_la [seeds,m,3] logits (NaN where the pattern does not apply).
Run (venv): emb/Scripts/python eval_grouped_va.py [--seeds 3] [--epochs 18]
"""
import argparse
import time

import numpy as np
import torch
import torch.nn.functional as F

from bench_common import CACHE
from eval_grouped import MODS, PATTERNS, fold_ids
from fused_cache import load
from va_head import NetVA, targets

OUT = CACHE / "fusion_full"
dev = "cuda"


def train(D, tr_idx, seed, epochs, bs=256):
    torch.manual_seed(seed)
    np.random.seed(seed)

    def weights(t, k):
        cnt = np.bincount(t[tr_idx][t[tr_idx] >= 0], minlength=k).astype(np.float32)
        return torch.tensor(np.where(cnt > 0, cnt.sum() / (k * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    w7, wv, wa = weights(D["y"], 7), weights(D["val"], 3), weights(D["aro"], 3)
    net = NetVA([x.shape[1] for x in D["X"]]).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=5e-4, weight_decay=1e-2)
    T = {k: torch.tensor(D[k], device=dev) for k in ("y", "val", "aro")}
    Hm = [torch.tensor(h, device=dev).float() for h in D["H"]]

    def mce(logits, t, w):
        m = (t >= 0).float()
        return (F.cross_entropy(logits, t.clamp_min(0), weight=w, reduction="none") * m).sum() / m.sum().clamp_min(1)
    for ep in range(epochs):
        net.train()
        perm = torch.tensor(np.random.permutation(tr_idx), device=dev)
        for i in range(0, len(perm), bs):
            b = perm[i:i + bs]
            ms = [h[b] for h in Hm]
            keep = [m * (torch.rand(len(b), device=dev) >= 0.3).float() for m in ms]
            none = sum(keep) == 0
            ms = [torch.where(none, m0, k) for m0, k in zip(ms, keep)]
            l7, lv, la, auxs = net([x[b] for x in D["X"]], ms)
            loss = mce(l7, T["y"][b], w7) + mce(lv, T["val"][b], wv) + mce(la, T["aro"][b], wa)
            for a, m in zip(auxs, ms):
                mm = (T["val"][b] >= 0).float() * m
                loss = loss + 0.3 * (F.cross_entropy(a, T["val"][b].clamp_min(0), weight=wv, reduction="none") * mm).sum() / mm.sum().clamp_min(1)
            opt.zero_grad()
            loss.backward()
            opt.step()
    return net.eval()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--epochs", type=int, default=18)
    a = ap.parse_args()
    t0 = time.time()
    C = load()
    meta, y = C["meta"], C["y"]
    val, aro = targets(meta)
    use = meta.split.isin(["train", "val"]).values & C["hA"] & ((y >= 0) | (val >= 0) | (aro >= 0))  # test split never used
    fold = fold_ids(meta)
    D = dict(y=y, val=val, aro=aro, X=[torch.tensor(np.asarray(C[k]), device=dev) for k in ("XA", "XT", "XV")], H=[C["hA"], C["hT"], C["hV"]])
    rows = np.where(use)[0]
    pos = {r: i for i, r in enumerate(rows)}
    oof = {f"{p}_{h}": np.full((a.seeds, len(rows), d), np.nan, np.float32) for p in PATTERNS for h, d in (("l7", 7), ("lv", 3), ("la", 3))}
    print("rows", len(rows), "folds", np.bincount(fold[rows]).tolist(), round(time.time() - t0), "s", flush=True)
    for k in range(5):
        te, tr = rows[fold[rows] == k], rows[fold[rows] != k]
        if len(te) == 0:
            continue
        for seed in range(a.seeds):
            net = train(D, tr, seed, a.epochs)
            for p in PATTERNS:
                need = [MODS.index(m) for m in p]
                ok = te[np.all([D["H"][j][te] for j in need], axis=0)]
                if len(ok) == 0:
                    continue
                t = torch.tensor(ok, device=dev)
                ms = [torch.full((len(ok),), 1.0 if j in need else 0.0, device=dev) for j in range(3)]
                with torch.no_grad():
                    l7, lv, la, _ = net([x[t] for x in D["X"]], ms)
                ii = [pos[r] for r in ok]
                oof[f"{p}_l7"][seed, ii], oof[f"{p}_lv"][seed, ii], oof[f"{p}_la"][seed, ii] = l7.cpu().numpy(), lv.cpu().numpy(), la.cpu().numpy()
            print("fold", k, "seed", seed, round(time.time() - t0), "s", flush=True)
    np.savez(OUT / "grouped_va_oof.npz", idx=rows, fold=fold[rows], **oof)
    print("saved", flush=True)


if __name__ == "__main__":
    main()
