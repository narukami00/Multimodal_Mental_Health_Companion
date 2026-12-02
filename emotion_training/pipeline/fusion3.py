"""Audio + text + FACE fusion on the full pool (extends fusion_train.py to three modalities; the 2-modality code is kept
unchanged so earlier results stay reproducible).  Face features come from cache_faces_v2.py (probe_cache/face_v2/full):
per clip, over USABLE frames only (>= 3 usable frames, else the face is missing): B0 emotion logits mean+std (16),
MediaPipe blendshapes mean+std (104), B0 embedding mean (1280) = 1400-d, per-corpus z-scored like the other modalities.
Presence patterns evaluated: A, T, V, AT, AV, TV, ATV (a pattern containing V is scored on the clips of that corpus that have
a face; n and coverage are reported).  Training / early stopping / test discipline identical to fusion_train.py
(arm B, no soft aux, modality dropout 0.3 per present modality, >= 1 modality kept; VAL only unless --report-test).
Corpora whose face features are not extracted yet simply have V missing (mask 0).
Run (venv): emb/Scripts/python fusion3.py --name ATV --seeds 5 [--corpora cremad,ravdess,iemocap,mosei] [--report-test]
"""
import argparse
import glob
import itertools
import time

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE
from fusion_data import normalise
from fusion_train import AUDIO_C, aurc, build, ece

FACE = CACHE / "face_v2" / "full"
OUT = CACHE / "fusion_full"
EMO = ["Anger", "Contempt", "Disgust", "Fear", "Happiness", "Neutral", "Sadness", "Surprise"]
MODS = "ATV"
PATTERNS = [p for k in (1, 2, 3) for p in ("".join(c) for c in itertools.combinations(MODS, k))]
MIN_USABLE = 3
dev = "cuda"


def face_matrix(meta):
    """[n, 1400] pooled face features (NaN where the face is missing) and the has-face mask."""
    pos = {s: i for i, s in enumerate(meta.sample_id)}
    X = np.full((len(meta), 1400), np.nan, np.float32)
    for f in sorted(glob.glob(str(FACE / "*.npz"))):
        z = np.load(f, allow_pickle=True)
        ci = {c: i for i, c in enumerate(z["cols"])}
        lg = [ci["lg_" + e] for e in EMO]
        bs = [ci["bs_%d" % i] for i in range(52)]
        for i, sid in enumerate(z["ids"]):
            if sid not in pos:
                continue
            s = slice(z["offs"][i], z["offs"][i + 1])
            v = z["vec"][s]
            u = v[:, ci["usable"]] == 1
            if u.sum() < MIN_USABLE:
                continue
            L, B, E = v[u][:, lg], v[u][:, bs], z["emb"][s][u].astype(np.float32)
            X[pos[sid]] = np.concatenate([L.mean(0), L.std(0), B.mean(0), B.std(0), E.mean(0)])
    return X, ~np.isnan(X).any(1)


class Net3(nn.Module):
    def __init__(self, dims, h=256):
        super().__init__()
        self.proj = nn.ModuleList(nn.Sequential(nn.Dropout(0.3), nn.Linear(d, h), nn.GELU(), nn.LayerNorm(h)) for d in dims)
        self.fuse = nn.Sequential(nn.Linear(len(dims) * (h + 1), h), nn.GELU(), nn.Dropout(0.3))
        self.out = nn.Linear(h, 7)
        self.aux = nn.ModuleList(nn.Linear(h, 7) for _ in dims)

    def forward(self, xs, ms):
        hs = [p(x) * m[:, None] for p, x, m in zip(self.proj, xs, ms)]
        z = self.fuse(torch.cat(hs + [m[:, None] for m in ms], 1))
        return self.out(z), [a(h) for a, h in zip(self.aux, hs)]


def evaluate(net, D, split, seed, name, save, corpora):
    meta, y, X, H = D["meta"], D["y"], D["X"], D["H"]
    rows, store = [], {}
    net.eval()
    for c in corpora:
        base = (meta.corpus == c).values & (meta.split == split).values & (y >= 0) & H[0]
        for pat in PATTERNS:
            need = [MODS.index(m) for m in pat]
            idx = np.where(base & np.all([H[k] for k in need], axis=0))[0]
            if len(idx) < 20 or (c in ("cremad", "ravdess") and "T" in pat):
                continue
            t = torch.tensor(idx, device=dev)
            ms = [torch.full((len(idx),), 1.0 if k in need else 0.0, device=dev) for k in range(3)]
            with torch.no_grad():
                lg = net([x[t] for x in X], ms)[0].cpu().numpy()
            p = F.softmax(torch.tensor(lg), -1).numpy()
            yt = y[idx]
            rows.append(dict(name=name, seed=seed, split=split, corpus=c, pattern=pat, n=len(idx),
                             coverage=len(idx) / max(1, int(base.sum())), f1=f1_score(yt, p.argmax(1), average="macro"),
                             acc=float((p.argmax(1) == yt).mean()), ece=ece(p, yt), aurc=aurc(p, yt)))
            store[f"{c}_{pat}_logits"], store[f"{c}_{pat}_y"], store[f"{c}_{pat}_ids"] = lg, yt, meta.sample_id.values[idx]
    if save:
        np.savez(OUT / f"{name}_s{seed}_{split}.npz", **store)
    return rows


def run(D, corpora, seed, moddrop=True, epochs=40, bs=256):
    torch.manual_seed(seed)
    np.random.seed(seed)
    meta, y = D["meta"], D["y"]
    lab = (meta.split == "train").values & (y >= 0) & D["H"][0]
    idx = np.where(lab)[0]
    cnt = np.bincount(y[lab], minlength=7).astype(np.float32)
    cw = torch.tensor(np.where(cnt > 0, cnt.sum() / (7 * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    net = Net3([x.shape[1] for x in D["X"]]).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=5e-4, weight_decay=1e-2)
    Y = torch.tensor(np.maximum(y, 0), device=dev)
    Hm = [torch.tensor(h, device=dev).float() for h in D["H"]]
    best, best_state, bad = -1, None, 0
    for ep in range(epochs):
        net.train()
        perm = torch.tensor(np.random.permutation(idx), device=dev)
        for i in range(0, len(perm), bs):
            b = perm[i:i + bs]
            ms = [h[b] for h in Hm]
            if moddrop:  # drop each present modality with p=0.3; if all would go, keep the originals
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
        r = evaluate(net, D, "val", seed, "tmp", False, [c for c in ("mosei", "iemocap") if c in corpora])
        full = []
        for c in ("mosei", "iemocap"):
            rc = {x["pattern"]: x["f1"] for x in r if x["corpus"] == c}
            if rc:
                full.append(rc.get("ATV", rc.get("AT")))
        score = float(np.mean(full)) if full else 0.0
        if score > best:
            best, bad = score, 0
            best_state = {k: v.detach().clone() for k, v in net.state_dict().items()}
        else:
            bad += 1
            if bad >= 8:
                break
    net.load_state_dict(best_state)
    return net, best, ep + 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--seeds", type=int, default=5)
    ap.add_argument("--corpora", default="cremad,ravdess,iemocap,mosei")
    ap.add_argument("--report-test", action="store_true")
    ap.add_argument("--no-moddrop", action="store_true")
    a = ap.parse_args()
    corpora = a.corpora.split(",")
    OUT.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    meta, XA, XT, hA, hT, y, _ = build()
    XV, hV = face_matrix(meta)
    XV = np.nan_to_num(normalise(meta, XV))
    print("loaded; face present per corpus:", {c: round(float(hV[(meta.corpus == c).values].mean()), 3) for c in AUDIO_C}, round(time.time() - t0), "s", flush=True)
    sel = np.where(meta.corpus.isin(corpora).values)[0]  # corpora without face features yet can be left out of a run
    meta = meta.iloc[sel].reset_index(drop=True)
    D = dict(meta=meta, y=y[sel], X=[torch.tensor(x[sel], device=dev) for x in (XA, XT, XV)], H=[hA[sel], hT[sel], hV[sel]])
    res = []
    for seed in range(a.seeds):
        net, best, ep = run(D, corpora, seed, not a.no_moddrop)
        for split in ["val"] + (["test"] if a.report_test else []):
            res += evaluate(net, D, split, seed, a.name, True, corpora)
        print(a.name, "seed", seed, "best val score", round(best, 4), "epochs", ep, round(time.time() - t0), "s", flush=True)
    df = pd.DataFrame(res)
    f = OUT / "results3.csv"  # separate file: extra 'coverage' column and patterns containing V
    df.to_csv(f, mode="a", header=not f.exists(), index=False)
    pd.set_option("display.width", 220)
    print(df.pivot_table(index=["split", "corpus"], columns="pattern", values="f1").round(3).to_string())
    print("\ncoverage (share of the corpus' labelled clips that have the needed modalities):")
    print(df.pivot_table(index=["split", "corpus"], columns="pattern", values="coverage").round(2).to_string())


if __name__ == "__main__":
    main()
