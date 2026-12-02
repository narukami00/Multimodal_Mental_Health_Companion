"""Valence / arousal heads on the audio+text+face model: is a coarse affect signal more reliable than 7 classes?

Targets (coarse, 3 classes each; thresholds +-0.15 on the -1..1 scales):
  valence  negative / neutral / positive   MOSEI: sentiment polarity (manifest `valence`) for ALL 22.8k clips;
                                           IEMOCAP: evaluator-mean valence (`dim_valence`) for ALL 10k utterances
                                           (includes frustrated/other/xxx rows that have no 7-class label)
  arousal  low / mid / high                IEMOCAP only (`dim_arousal`)
The 7-class head is trained jointly (multitask).  Comparison that answers the question: the DIRECT valence head vs the valence
DERIVED from the 7-class probabilities (positive = happy+surprise, negative = sad+angry+fear+disgust, neutral = neutral), scored
on the same clips and the same coarse labels.  Presence patterns A,T,V,AT,AV,TV,ATV; VAL only; 5 seeds.
Needs probe_cache/fused_cache (fused_cache.py).  Output: probe_cache/fusion_full/va_results.csv, va_<seed>_val.npz (logits).
Run (venv): emb/Scripts/python va_head.py [--seeds 5]
"""
import argparse
import itertools
import time

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE
from fused_cache import load
from fusion_data import manifest
from fusion_train import ece

OUT = CACHE / "fusion_full"
MODS = "ATV"
PATTERNS = [p for k in (1, 2, 3) for p in ("".join(c) for c in itertools.combinations(MODS, k))]
THR = 0.15
dev = "cuda"


def coarse(x):
    c = np.full(len(x), -1)
    ok = ~np.isnan(x)
    c[ok] = np.where(x[ok] < -THR, 0, np.where(x[ok] > THR, 2, 1))
    return c


def targets(meta):
    man = manifest().set_index("sample_id").loc[meta.sample_id]

    def num(c):
        return pd.to_numeric(man[c], errors="coerce").values
    mo, ie = (meta.corpus == "mosei").values, (meta.corpus == "iemocap").values
    val = np.where(mo, num("valence"), np.where(ie, num("dim_valence"), np.nan))
    aro = np.where(ie, num("dim_arousal"), np.nan)
    return coarse(val), coarse(aro)


class NetVA(nn.Module):
    def __init__(self, dims, h=256):
        super().__init__()
        self.proj = nn.ModuleList(nn.Sequential(nn.Dropout(0.3), nn.Linear(d, h), nn.GELU(), nn.LayerNorm(h)) for d in dims)
        self.fuse = nn.Sequential(nn.Linear(len(dims) * (h + 1), h), nn.GELU(), nn.Dropout(0.3))
        self.h7, self.hv, self.ha = nn.Linear(h, 7), nn.Linear(h, 3), nn.Linear(h, 3)
        self.aux = nn.ModuleList(nn.Linear(h, 3) for _ in dims)  # per-modality valence heads

    def forward(self, xs, ms):
        hs = [p(x) * m[:, None] for p, x, m in zip(self.proj, xs, ms)]
        z = self.fuse(torch.cat(hs + [m[:, None] for m in ms], 1))
        return self.h7(z), self.hv(z), self.ha(z), [a(h) for a, h in zip(self.aux, hs)]


def derived_valence(p7):
    return np.stack([p7[:, [2, 3, 4, 5]].sum(1), p7[:, 0], p7[:, [1, 6]].sum(1)], 1)


def evaluate(net, D, split, seed, save):
    meta = D["meta"]
    rows, store = [], {}
    net.eval()
    for c in ("mosei", "iemocap"):
        base = (meta.corpus == c).values & (meta.split == split).values & D["hA"] & (D["val"] >= 0)
        for pat in PATTERNS:
            need = [MODS.index(m) for m in pat]
            idx = np.where(base & np.all([D["H"][k] for k in need], axis=0))[0]
            if len(idx) < 20:
                continue
            t = torch.tensor(idx, device=dev)
            ms = [torch.full((len(idx),), 1.0 if k in need else 0.0, device=dev) for k in range(3)]
            with torch.no_grad():
                l7, lv, la, _ = net([x[t] for x in D["X"]], ms)
            p7, pv = F.softmax(l7, -1).cpu().numpy(), F.softmax(lv, -1).cpu().numpy()
            yv = D["val"][idx]
            r = dict(seed=seed, split=split, corpus=c, pattern=pat, n=len(idx),
                     val_f1=f1_score(yv, pv.argmax(1), average="macro"), val_acc=float((pv.argmax(1) == yv).mean()),
                     val_ece=ece(pv, yv), derived_val_f1=f1_score(yv, derived_valence(p7).argmax(1), average="macro"))
            ya = D["aro"][idx]
            if c == "iemocap" and (ya >= 0).all():
                r["aro_f1"] = f1_score(ya, F.softmax(la, -1).cpu().numpy().argmax(1), average="macro")
            y7 = D["y"][idx]
            if (y7 >= 0).sum() > 20:
                r["f7"] = f1_score(y7[y7 >= 0], p7.argmax(1)[y7 >= 0], average="macro")
            rows.append(r)
            store[f"{c}_{pat}_vlogits"], store[f"{c}_{pat}_vy"] = lv.cpu().numpy(), yv
            store[f"{c}_{pat}_ids"] = meta.sample_id.values[idx]
    if save:
        np.savez(OUT / f"va_s{seed}_{split}.npz", **store)
    return rows


def run(D, seed, epochs=40, bs=256):
    torch.manual_seed(seed)
    np.random.seed(seed)
    meta, y = D["meta"], D["y"]
    tr = (meta.split == "train").values & D["hA"]
    idx = np.where(tr & ((y >= 0) | (D["val"] >= 0) | (D["aro"] >= 0)))[0]

    def weights(t, k):
        cnt = np.bincount(t[t >= 0], minlength=k).astype(np.float32)
        return torch.tensor(np.where(cnt > 0, cnt.sum() / (k * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    w7, wv, wa = weights(y[tr], 7), weights(D["val"][tr], 3), weights(D["aro"][tr], 3)
    net = NetVA([x.shape[1] for x in D["X"]]).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=5e-4, weight_decay=1e-2)
    T = {k: torch.tensor(v, device=dev) for k, v in dict(y=y, val=D["val"], aro=D["aro"]).items()}
    Hm = [torch.tensor(h, device=dev).float() for h in D["H"]]
    best, best_state, bad = -1, None, 0

    def mce(logits, t, w):  # CE over rows that have the label (t >= 0)
        m = (t >= 0).float()
        return (F.cross_entropy(logits, t.clamp_min(0), weight=w, reduction="none") * m).sum() / m.sum().clamp_min(1)
    for ep in range(epochs):
        net.train()
        perm = torch.tensor(np.random.permutation(idx), device=dev)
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
        r = evaluate(net, D, "val", seed, False)
        sc = [x["val_f1"] for x in r if x["pattern"] == "ATV"]
        score = float(np.mean(sc)) if sc else 0.0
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
    ap.add_argument("--seeds", type=int, default=5)
    a = ap.parse_args()
    t0 = time.time()
    C = load()
    val, aro = targets(C["meta"])
    D = dict(meta=C["meta"], y=C["y"], val=val, aro=aro, hA=C["hA"], H=[C["hA"], C["hT"], C["hV"]],
             X=[torch.tensor(np.asarray(C[k]), device=dev) for k in ("XA", "XT", "XV")])
    print("loaded", round(time.time() - t0), "s; valence labels:", int((val >= 0).sum()), "arousal labels:", int((aro >= 0).sum()), flush=True)
    res = []
    for seed in range(a.seeds):
        net, best, ep = run(D, seed)
        res += evaluate(net, D, "val", seed, True)
        print("seed", seed, "best val valence F1 (ATV, mean of corpora)", round(best, 4), "epochs", ep, round(time.time() - t0), "s", flush=True)
    df = pd.DataFrame(res)
    df.to_csv(OUT / "va_results.csv", index=False)
    pd.set_option("display.width", 220)
    for m in ("val_f1", "derived_val_f1", "val_acc", "val_ece", "aro_f1", "f7"):
        if m in df:
            print(f"\n{m} (mean of seeds)")
            print(df.pivot_table(index="corpus", columns="pattern", values=m)[[p for p in PATTERNS if p in set(df.pattern)]].round(3).to_string())


if __name__ == "__main__":
    main()
