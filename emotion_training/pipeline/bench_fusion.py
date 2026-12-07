"""Three-modality fusion on MOSEI (audio + face + text) with missing and corrupted modalities.

Features: for each modality the representation (model, layer) with the best TRAINING cross-validation score on MOSEI
(from bench_layers.csv; no test peeking). Split: MOSEI train videos -> val+test videos (same as the probes).
Heads (small torch models on frozen features, 3 seeds):
  concat : modality projections concatenated -> classifier (missing modality = zeros)
  late   : one classifier per modality, log-probabilities summed over the PRESENT modalities
  gated  : per-modality classifier + learned reliability r_m in (0,1); fused logits = reliability-weighted mean of the
           present modalities' logits (a small stand-in for reliability-gated fusion)
Each trained WITHOUT and WITH random modality dropout. Evaluated on all 7 presence patterns (A, V, T, AV, AT, VT, AVT)
and under corruption (one modality replaced by another clip's features): macro-F1, ECE, mean reliability of the
corrupted vs clean modality (gated only).
Run (venv): emb/Scripts/python bench_fusion.py [--audio rep:layer --face rep:layer --text rep:layer]
"""
import argparse
import itertools
import warnings

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score
from sklearn.preprocessing import StandardScaler

from bench_common import CACHE
from bench_probe import load

warnings.filterwarnings("ignore")
CLASSES = ["angry", "disgust", "fear", "happy", "neutral", "sad"]
MODS = ["audio", "vision", "text"]
PATTERNS = [m for k in (1, 2, 3) for m in itertools.combinations(range(3), k)]
PNAME = {p: "".join("AVT"[i] for i in p) for p in PATTERNS}


def pick_best():
    df = pd.read_csv(CACHE / "bench_layers.csv")
    df = df[df.setting == "mosei"]
    out = {}
    for mod in MODS:
        g = df[df.modality == mod]
        if len(g):
            r = g.loc[g.cv_f1.idxmax()]
            out[mod] = (r.rep, int(r.layer), float(r.cv_f1))
    return out


def get_data(choice):
    parts = {}
    for mod, (rep, layer, _) in choice.items():
        ids, X = load(rep, "mosei")
        parts[mod] = (ids.set_index("sample_id"), X[:, layer])
    common = sorted(set.intersection(*[set(v[0].index) for v in parts.values()]))
    meta = parts["audio"][0].loc[common]
    xs = []
    for mod in MODS:
        ids, X = parts[mod]
        pos = {s: i for i, s in enumerate(ids.index)}
        xs.append(X[[pos[s] for s in common]])
    y = np.array([CLASSES.index(c) for c in meta.emo_label])
    tr = (meta.split == "train").values
    return xs, y, tr


class Fusion(nn.Module):
    def __init__(self, dims, kind, h=128):
        super().__init__()
        self.kind = kind
        self.proj = nn.ModuleList(nn.Sequential(nn.Dropout(0.2), nn.Linear(d, h), nn.ReLU()) for d in dims)
        self.cls = nn.ModuleList(nn.Linear(h, 6) for _ in dims)
        self.rel = nn.ModuleList(nn.Linear(h, 1) for _ in dims)
        self.joint = nn.Linear(h * len(dims), 6)

    def forward(self, xs, mask):
        hs = [self.proj[m](xs[m]) * mask[:, m:m + 1] for m in range(len(xs))]
        lg = [self.cls[m](hs[m]) for m in range(len(xs))]
        r = torch.stack([torch.sigmoid(self.rel[m](hs[m])).squeeze(-1) for m in range(len(xs))], 1)
        if self.kind == "concat":
            return self.joint(torch.cat(hs, 1)), lg, r
        if self.kind == "late":
            lp = sum(F.log_softmax(lg[m], -1) * mask[:, m:m + 1] for m in range(len(xs)))
            return lp, lg, r
        w = r * mask
        w = w / w.sum(1, keepdim=True).clamp_min(1e-6)
        return sum(lg[m] * w[:, m:m + 1] for m in range(len(xs))), lg, r


def ece(p, y, bins=10):
    conf, ok = p.max(1), (p.argmax(1) == y).astype(float)
    e = 0.0
    for lo in np.linspace(0, 1, bins, endpoint=False):
        m = (conf > lo) & (conf <= lo + 1 / bins)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return float(e)


def train(xs, y, kind, dropout, seed, epochs=80):
    torch.manual_seed(seed)
    np.random.seed(seed)
    net = Fusion([x.shape[1] for x in xs], kind)
    opt = torch.optim.AdamW(net.parameters(), lr=1e-3, weight_decay=1e-2)
    X = [torch.tensor(x, dtype=torch.float32) for x in xs]
    Y = torch.tensor(y)
    n = len(y)
    for ep in range(epochs):
        net.train()
        perm = torch.randperm(n)
        for i in range(0, n, 128):
            b = perm[i:i + 128]
            mask = torch.ones(len(b), 3)
            if dropout:
                mask = (torch.rand(len(b), 3) > 0.35).float()
                none = mask.sum(1) == 0
                mask[none, torch.randint(0, 3, (int(none.sum()),))] = 1
            out, lg, _ = net([x[b] for x in X], mask)
            loss = F.cross_entropy(out, Y[b])
            for m in range(3):  # each present modality's own head must also be right
                loss = loss + 0.3 * (F.cross_entropy(lg[m], Y[b], reduction="none") * mask[:, m]).sum() / mask[:, m].sum().clamp_min(1)
            opt.zero_grad()
            loss.backward()
            opt.step()
    return net.eval()


def evaluate(net, xs, y, kind, seed):
    X = [torch.tensor(x, dtype=torch.float32) for x in xs]
    rows = []
    rng = np.random.RandomState(seed)
    with torch.no_grad():
        for p in PATTERNS:
            mask = torch.zeros(len(y), 3)
            mask[:, list(p)] = 1
            out, _, _ = net(X, mask)
            pr = F.softmax(out, -1).numpy()
            rows.append(dict(test="present_" + PNAME[p], f1=f1_score(y, pr.argmax(1), average="macro"), ece=ece(pr, y)))
        for m in range(3):  # corruption: modality m replaced by another random clip's features
            Xc = [x.clone() for x in X]
            Xc[m] = X[m][torch.tensor(rng.permutation(len(y)))]
            out, _, r = net(Xc, torch.ones(len(y), 3))
            pr = F.softmax(out, -1).numpy()
            rows.append(dict(test="corrupt_" + "AVT"[m], f1=f1_score(y, pr.argmax(1), average="macro"), ece=ece(pr, y),
                             rel_corrupt=r[:, m].mean().item(),
                             rel_clean=r[:, [k for k in range(3) if k != m]].mean().item()))
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--audio")
    ap.add_argument("--face")
    ap.add_argument("--text")
    a = ap.parse_args()
    choice = pick_best()
    for mod, arg in (("audio", a.audio), ("vision", a.face), ("text", a.text)):
        if arg:
            rep, _, layer = arg.rpartition(":")
            choice[mod] = (rep, int(layer), float("nan"))
    print("chosen representations (by training CV):", choice, flush=True)
    xs, y, tr = get_data(choice)
    print("clips", len(y), "train", tr.sum(), "test", (~tr).sum(), flush=True)
    sc = [StandardScaler().fit(x[tr]) for x in xs]
    xs = [s.transform(x).astype(np.float32) for s, x in zip(sc, xs)]
    res = []
    for kind, drop in itertools.product(["concat", "late", "gated"], [False, True]):
        for seed in range(3):
            net = train([x[tr] for x in xs], y[tr], kind, drop, seed)
            for r in evaluate(net, [x[~tr] for x in xs], y[~tr], kind, seed):
                res.append(dict(kind=kind, modality_dropout=drop, seed=seed, **r))
        print("done", kind, "dropout" if drop else "no dropout", flush=True)
    df = pd.DataFrame(res)
    df.to_csv(CACHE / "fusion_results.csv", index=False)
    pd.set_option("display.width", 220)
    print("\nmacro-F1 by presence pattern / corruption (mean over 3 seeds); chance 0.167")
    print(df.pivot_table(index=["kind", "modality_dropout"], columns="test", values="f1").round(3).to_string())
    g = df[df.kind == "gated"].groupby(["modality_dropout", "test"])[["rel_corrupt", "rel_clean"]].mean().dropna().round(3)
    print("\ngated: mean reliability of the corrupted vs the clean modalities")
    print(g.to_string())


if __name__ == "__main__":
    main()
