"""First experiment from the consult memo: can a CROSS-MODAL, swap-supervised gate detect swapped modalities?

Variants (all on the same cached features / splits as bench_fusion.py: MOSEI, 3 modalities, 1,282 train / 518 test):
  A0 concat + modality dropout, no gate
  A2 gate trained only through the emotion loss (what bench_fusion.py did)
  A3 gate q_m supervised with feature-noise corruption only (no swaps)
  A4 gate supervised with swaps AND noise, but each gate sees only its own modality
  A5 q_m (own modality, noise) times a_m = cross-modal agreement from pairwise correspondence heads (swap supervised)
Curriculum (A4, A5): clean / drop / noise / swap (swap partner from the same corpus, a DIFFERENT video; half same
label, half different label). A3 uses clean / drop / noise. Swap AUROC is reported separately for same-label and
different-label swaps (does the gate learn label disagreement or just 'a different clip'?).
Metrics (test): macro-F1 clean and under 30% swaps, per-modality swap AUROC, AURC (risk-coverage) clean and swapped.
Run (venv): emb/Scripts/python bench_gate.py [--seeds 3]
"""
import argparse
import warnings

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score, roc_auc_score
from sklearn.preprocessing import StandardScaler

from bench_common import CACHE
from bench_fusion import get_data, pick_best
from bench_probe import load

warnings.filterwarnings("ignore")
M = 3
PAIRS = [(0, 1), (0, 2), (1, 2)]
MODN = "AVT"
VARIANTS = ["A0", "A2", "A3", "A4", "A5"]


class Net(nn.Module):
    def __init__(self, dims, variant, h=128):
        super().__init__()
        self.v = variant
        self.proj = nn.ModuleList(nn.Sequential(nn.Dropout(0.2), nn.Linear(d, h), nn.ReLU()) for d in dims)
        self.cls = nn.ModuleList(nn.Linear(h, 6) for _ in dims)
        self.q = nn.ModuleList(nn.Linear(h, 1) for _ in dims)
        self.corr = nn.ModuleList(nn.Sequential(nn.Linear(3 * h, 64), nn.ReLU(), nn.Linear(64, 1)) for _ in PAIRS)
        self.joint = nn.Linear(h * M, 6)

    def forward(self, xs, mask):
        B = mask.shape[0]
        hs = [self.proj[m](xs[m]) * mask[:, m:m + 1] for m in range(M)]
        lg = [self.cls[m](hs[m]) for m in range(M)]
        q = torch.stack([torch.sigmoid(self.q[m](hs[m])).squeeze(-1) for m in range(M)], 1)
        cl = {p: self.corr[k](torch.cat([hs[p[0]], hs[p[1]], hs[p[0]] * hs[p[1]]], 1)).squeeze(-1) for k, p in enumerate(PAIRS)}
        agree = torch.ones(B, M)
        for m in range(M):
            num, den = torch.zeros(B), torch.zeros(B)
            for (a, b), z in cl.items():
                if m in (a, b):
                    o = b if m == a else a
                    num = num + torch.sigmoid(z) * mask[:, o]
                    den = den + mask[:, o]
            agree[:, m] = torch.where(den > 0, num / den.clamp_min(1e-6), torch.ones(B))
        if self.v == "A0":
            return self.joint(torch.cat(hs, 1)), lg, q, agree, cl
        w = mask * q * (agree if self.v == "A5" else 1.0)
        out = sum(lg[m] * w[:, m:m + 1] for m in range(M)) / (w.sum(1, keepdim=True) + 1e-6)
        return out, lg, q, agree, cl


def partner(i, y, g, by_class, rng, same_label):
    pool = by_class[y[i]] if same_label else np.concatenate([v for c, v in by_class.items() if c != y[i]])
    pool = pool[g[pool] != g[i]]
    if len(pool) == 0:
        pool = np.where(g != g[i])[0]
    return int(rng.choice(pool))


def make_batch(X, y, g, idx, by_class, variant, rng):
    B = len(idx)
    xs = [x[idx].clone() for x in X]
    mask = torch.ones(B, M)
    swapped = torch.zeros(B, M, dtype=torch.bool)
    noisy = torch.zeros(B, M, dtype=torch.bool)
    ulab = torch.tensor(y[idx]).unsqueeze(1).repeat(1, M)
    full = variant in ("A4", "A5")
    for r, i in enumerate(idx):
        u = rng.rand()
        if variant in ("A0", "A2"):  # dropout-only curriculum, as in bench_fusion.py
            mk = (rng.rand(M) > 0.35).astype(np.float32)
            if mk.sum() == 0:
                mk[rng.randint(M)] = 1
            mask[r] = torch.tensor(mk)
        elif u < 0.4:
            pass
        elif u < 0.6:
            k = rng.choice(M, size=rng.choice([1, 2]), replace=False)
            mask[r, k] = 0
        elif u < 0.8 or not full:  # noise (A3 spends its whole non-clean, non-drop share on noise)
            m = rng.randint(M)
            a = rng.uniform(0.6, 1.0)
            xs[m][r] = (1 - a) * xs[m][r] + a * torch.randn(xs[m].shape[1])
            noisy[r, m] = True
        else:
            m = rng.randint(M)
            j = partner(i, y, g, by_class, rng, same_label=rng.rand() < 0.5)
            xs[m][r] = X[m][j]
            swapped[r, m] = True
            ulab[r, m] = int(y[j])
    return xs, mask, swapped, noisy, ulab


def losses(net, xs, mask, swapped, noisy, ulab, y):
    out, lg, q, agree, cl = net(xs, mask)
    loss = F.cross_entropy(out, y)
    for m in range(M):
        ce = F.cross_entropy(lg[m], ulab[:, m], reduction="none")
        loss = loss + 0.5 * (ce * mask[:, m]).sum() / mask[:, m].sum().clamp_min(1)
    if net.v in ("A3", "A4", "A5"):
        tgt = (~noisy).float() if net.v != "A4" else (~(noisy | swapped)).float()
        bce = F.binary_cross_entropy(q, tgt, reduction="none")
        loss = loss + 0.5 * (bce * mask).sum() / mask.sum().clamp_min(1)
    if net.v == "A5":
        tot, n = 0.0, 0.0
        for (a, b), z in cl.items():
            ok = mask[:, a] * mask[:, b] * (~noisy[:, a]).float() * (~noisy[:, b]).float()
            tgt = (~(swapped[:, a] | swapped[:, b])).float()
            tot = tot + (F.binary_cross_entropy_with_logits(z, tgt, reduction="none") * ok).sum()
            n = n + ok.sum()
        loss = loss + 0.5 * tot / max(float(n), 1.0)
    return loss


def train(Xtr, ytr, gtr, variant, seed, epochs=60):
    torch.manual_seed(seed)
    rng = np.random.RandomState(seed)
    net = Net([x.shape[1] for x in Xtr], variant)
    opt = torch.optim.AdamW(net.parameters(), lr=1e-3, weight_decay=1e-2)
    X = [torch.tensor(x, dtype=torch.float32) for x in Xtr]
    by_class = {c: np.where(ytr == c)[0] for c in range(6)}
    n = len(ytr)
    for ep in range(epochs):
        net.train()
        perm = rng.permutation(n)
        for s in range(0, n, 128):
            idx = perm[s:s + 128]
            xs, mask, sw, nz, ul = make_batch(X, ytr, gtr, idx, by_class, variant, rng)
            loss = losses(net, xs, mask, sw, nz, ul, torch.tensor(ytr[idx]))
            opt.zero_grad()
            loss.backward()
            opt.step()
    return net.eval()


def aurc(conf, correct):
    o = np.argsort(-conf)
    risk = 1 - np.cumsum(correct[o]) / np.arange(1, len(o) + 1)
    return float(risk.mean())


def swap_version(X, y, g, by_class, rng, m, same_label):
    Xs = [x.clone() for x in X]
    j = np.array([partner(i, y, g, by_class, rng, same_label) for i in range(len(y))])
    Xs[m] = X[m][torch.tensor(j)]
    return Xs


def evaluate(net, Xte, yte, gte, seed):
    rng = np.random.RandomState(1000 + seed)
    X = [torch.tensor(x, dtype=torch.float32) for x in Xte]
    by_class = {c: np.where(yte == c)[0] for c in range(6)}
    ones = torch.ones(len(yte), M)
    rows = {}
    with torch.no_grad():
        out, _, q, agree, _ = net(X, ones)
        p = F.softmax(out, -1).numpy()
        rows["f1_clean"] = f1_score(yte, p.argmax(1), average="macro")
        rows["aurc_clean"] = aurc(p.max(1), (p.argmax(1) == yte).astype(float))
        score_clean = None if net.v == "A0" else (agree if net.v == "A5" else q).numpy()
        Xs = [x.clone() for x in X]  # 30% of samples get one modality swapped with a different-label clip
        pick = rng.rand(len(yte)) < 0.3
        which = rng.randint(M, size=len(yte))
        for m in range(M):
            rows_m = np.where(pick & (which == m))[0]
            if len(rows_m):
                js = np.array([partner(i, yte, gte, by_class, rng, False) for i in rows_m])
                Xs[m][torch.tensor(rows_m)] = X[m][torch.tensor(js)]
        out2, _, _, _, _ = net(Xs, ones)
        p2 = F.softmax(out2, -1).numpy()
        rows["f1_swap30"] = f1_score(yte, p2.argmax(1), average="macro")
        rows["aurc_swap30"] = aurc(p2.max(1), (p2.argmax(1) == yte).astype(float))
        if score_clean is not None:
            for same in (False, True):
                for m in range(M):
                    _, _, qs, ag, _ = net(swap_version(X, yte, gte, by_class, rng, m, same), ones)
                    sc = (ag if net.v == "A5" else qs).numpy()[:, m]
                    lab = np.r_[np.ones(len(yte)), np.zeros(len(yte))]
                    rows[f"auroc_{MODN[m]}_{'same' if same else 'diff'}"] = roc_auc_score(lab, np.r_[score_clean[:, m], sc])
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=3)
    a = ap.parse_args()
    choice = pick_best()
    print("representations:", choice, flush=True)
    xs, y, tr = get_data(choice)
    # get_data orders clips by sorted common sample_id; rebuild that order to recover the video (group) of each clip
    gmap = dict(zip(*[pd.read_csv(CACHE / "mosei_meta.csv")[c] for c in ("sample_id", "group_id")]))
    ids = [set(load(choice[m][0], "mosei")[0].sample_id) for m in ("audio", "vision", "text")]
    common = sorted(set.intersection(*ids))
    g_all = np.array([gmap[s] for s in common])
    sc = [StandardScaler().fit(x[tr]) for x in xs]
    xs = [s.transform(x).astype(np.float32) for s, x in zip(sc, xs)]
    Xtr, Xte = [x[tr] for x in xs], [x[~tr] for x in xs]
    res = []
    for v in VARIANTS:
        for seed in range(a.seeds):
            net = train(Xtr, y[tr], g_all[tr], v, seed)
            res.append(dict(variant=v, seed=seed, **evaluate(net, Xte, y[~tr], g_all[~tr], seed)))
        print("done", v, flush=True)
    df = pd.DataFrame(res)
    df.to_csv(CACHE / "gate_results.csv", index=False)
    pd.set_option("display.width", 240)
    cols = [c for c in df.columns if c not in ("variant", "seed")]
    print("\nmean over seeds (chance macro-F1 0.167; AUROC 0.5 = cannot detect; AURC lower is better)")
    print(df.groupby("variant")[cols].mean().round(3).T.to_string())


if __name__ == "__main__":
    main()
