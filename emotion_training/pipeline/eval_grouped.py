"""Grouped out-of-fold evaluation (answers the research memo's critical point: validation sets contain very few PEOPLE).

Every train+val clip with a 7-class label gets an OUT-OF-FOLD prediction from a model that never saw its person / video /
dialog / session.  Folds: IEMOCAP = leave-one-session-out over sessions 1-4 (session 5 is the test set and is never read), all
other corpora = 5 folds by crc32(group_id) (MOSEI video, CREMA-D / RAVDESS actor).  One model per fold trained on the other folds
of ALL corpora (arm B: every labelled row; audio+text+face, modality dropout 0.3, per-modality auxiliary heads, class-balanced CE,
fixed 18 epochs, no early stopping so no labels of the held-out fold are used), 3 seeds.  The test split and MELD are never loaded
for training or scoring.
Each held-out row is scored under every presence pattern the row supports (A, T, V, AT, AV, TV, ATV; T-patterns only where text
exists), so later comparisons can be made on identical clips.
Output: probe_cache/fusion_full/grouped_oof.npz: idx [m] (row indices into fused_cache meta), fold [m], <pattern> [seeds, m, 7]
logits (NaN where the pattern does not apply).   Run (venv): emb/Scripts/python eval_grouped.py [--seeds 3] [--epochs 18]
"""
import argparse
import itertools
import time
import zlib

import numpy as np
import torch
import torch.nn.functional as F

from bench_common import CACHE
from fused_cache import load
from fusion3 import Net3

OUT = CACHE / "fusion_full"
MODS = "ATV"
PATTERNS = [p for k in (1, 2, 3) for p in ("".join(c) for c in itertools.combinations(MODS, k))]
dev = "cuda"


def fold_ids(meta):
    f = np.zeros(len(meta), int)
    for i, (c, g) in enumerate(zip(meta.corpus.values, meta.group_id.values)):
        f[i] = int(g.split("ses")[-1]) - 1 if c == "iemocap" else zlib.crc32(g.encode()) % 5
    return f


def train(D, tr_idx, seed, epochs, bs=256):
    torch.manual_seed(seed)
    np.random.seed(seed)
    y = D["y"]
    cnt = np.bincount(y[tr_idx], minlength=7).astype(np.float32)
    cw = torch.tensor(np.where(cnt > 0, cnt.sum() / (7 * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    net = Net3([x.shape[1] for x in D["X"]]).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=5e-4, weight_decay=1e-2)
    Y = torch.tensor(np.maximum(y, 0), device=dev)
    Hm = [torch.tensor(h, device=dev).float() for h in D["H"]]
    for ep in range(epochs):
        net.train()
        perm = torch.tensor(np.random.permutation(tr_idx), device=dev)
        for i in range(0, len(perm), bs):
            b = perm[i:i + bs]
            ms = [h[b] for h in Hm]
            keep = [m * (torch.rand(len(b), device=dev) >= 0.3).float() for m in ms]
            none = sum(keep) == 0
            ms = [torch.where(none, m0, k) for m0, k in zip(ms, keep)]
            out, auxs = net([x[b] for x in D["X"]], ms)
            loss = F.cross_entropy(out, Y[b], weight=cw)
            for a, m in zip(auxs, ms):
                loss = loss + 0.3 * (F.cross_entropy(a, Y[b], weight=cw, reduction="none") * m).sum() / m.sum().clamp_min(1)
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
    use = meta.split.isin(["train", "val"]).values & (y >= 0) & C["hA"]  # test split never used
    fold = fold_ids(meta)
    D = dict(y=y, X=[torch.tensor(np.asarray(C[k]), device=dev) for k in ("XA", "XT", "XV")], H=[C["hA"], C["hT"], C["hV"]])
    rows = np.where(use)[0]
    pos = {r: i for i, r in enumerate(rows)}
    oof = {p: np.full((a.seeds, len(rows), 7), np.nan, np.float32) for p in PATTERNS}
    print("rows", len(rows), "folds", np.bincount(fold[rows]).tolist(), round(time.time() - t0), "s", flush=True)
    for k in range(5):
        te = rows[fold[rows] == k]
        tr = rows[fold[rows] != k]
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
                    lg = net([x[t] for x in D["X"]], ms)[0].cpu().numpy()
                oof[p][seed, [pos[r] for r in ok]] = lg
            print("fold", k, "seed", seed, round(time.time() - t0), "s", flush=True)
    np.savez(OUT / "grouped_oof.npz", idx=rows, fold=fold[rows], **oof)
    print("saved", flush=True)


if __name__ == "__main__":
    main()
