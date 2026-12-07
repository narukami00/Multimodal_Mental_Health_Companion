"""Fusion heads on the FULL pool (audio = WavLM-large + Whisper-small layer bands, text = EmbeddingGemma-2 text tower
band), missing-modality tolerant (modality dropout + presence mask), 7 classes.  Frozen features, per-corpus z-scoring.

Training rows = split=="train"; arm A = role train_pool (frozen design) | arm B = every row with a 7-class label.
--aux-mosei adds a soft multi-label BCE on ALL MOSEI train rows (incl. reserve rows without a hard label) from
emo_scores_raw (anger/disgust/fear/happy/sad/surprise in 0..1).  Early stopping + config choice use VAL only; TEST is
evaluated only with --report-test (use once, for the chosen config).  MELD is never loaded.
Metrics per (corpus, presence pattern A|T|AT): macro-F1, accuracy, ECE, AURC (risk = 1-acc, confidence = max softmax).
Outputs: probe_cache/fusion_full/results.csv (appended), <name>_s<seed>_<split>.npz (logits for calibration).
Run (venv): emb/Scripts/python fusion_train.py --name A_aux --arm A --aux-mosei [--no-moddrop] [--seeds 5] [--report-test]
"""
import argparse
import json
import time

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE
from fusion_data import CLASSES7, load_model, manifest, normalise

AUDIO_C = ["mosei", "cremad", "ravdess", "iemocap"]
BANDS = {"wavlm-large": [12, 16, 19], "whisper-small": [7, 9, 12], "egemma-text": [16, 18, 21]}
SOFT = ["anger", "disgust", "fear", "happy", "sad", "surprise"]
OUT = CACHE / "fusion_full"
dev = "cuda"


def build():
    """Returns meta, XA (audio, flattened), XT (text, flattened), has_a, has_t, y (7-class, -1 none), soft (n,6; nan none)."""
    xs = []
    for m in ("wavlm-large", "whisper-small"):
        meta, X = load_model(m, AUDIO_C, BANDS[m])
        xs.append(normalise(meta, X).reshape(len(meta), -1))
    XA = np.concatenate(xs, 1)
    mt, XT_ = load_model("egemma-text", ["mosei", "iemocap"], BANDS["egemma-text"])
    XT_ = normalise(mt, XT_).reshape(len(mt), -1)
    XT = np.zeros((len(meta), XT_.shape[1]), np.float32)
    pos = {s: i for i, s in enumerate(meta.sample_id)}
    has_t = np.zeros(len(meta), bool)
    for i, s in enumerate(mt.sample_id):
        XT[pos[s]] = XT_[i]
        has_t[pos[s]] = True
    has_a = ~np.isnan(XA).any(1)
    has_t &= ~np.isnan(XT).any(1)
    man = manifest().set_index("sample_id")
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])
    soft = np.full((len(meta), 6), np.nan, np.float32)
    for i, (s, c) in enumerate(zip(meta.sample_id, meta.corpus)):
        if c == "mosei":
            d = json.loads(man.at[s, "emo_scores_raw"] or "{}")
            if d:
                soft[i] = [d.get(k, 0.0) for k in SOFT]
    return meta, np.nan_to_num(XA).astype(np.float32), np.nan_to_num(XT).astype(np.float32), has_a, has_t, y, soft


class Net(nn.Module):
    def __init__(self, da, dt, h=256):
        super().__init__()
        self.pa = nn.Sequential(nn.Dropout(0.3), nn.Linear(da, h), nn.GELU(), nn.LayerNorm(h))
        self.pt = nn.Sequential(nn.Dropout(0.3), nn.Linear(dt, h), nn.GELU(), nn.LayerNorm(h))
        self.fuse = nn.Sequential(nn.Linear(2 * h + 2, h), nn.GELU(), nn.Dropout(0.3))
        self.out = nn.Linear(h, 7)
        self.aux_a, self.aux_t = nn.Linear(h, 7), nn.Linear(h, 7)
        self.soft = nn.Linear(h, 6)

    def forward(self, xa, xt, ma, mt):
        ha, ht = self.pa(xa) * ma[:, None], self.pt(xt) * mt[:, None]
        z = self.fuse(torch.cat([ha, ht, ma[:, None], mt[:, None]], 1))
        return self.out(z), self.aux_a(ha), self.aux_t(ht), self.soft(z)


def ece(p, y, bins=10):
    conf, ok = p.max(1), (p.argmax(1) == y).astype(float)
    e = 0.0
    for lo in np.linspace(0, 1, bins, endpoint=False):
        m = (conf > lo) & (conf <= lo + 1 / bins)
        if m.any():
            e += m.mean() * abs(ok[m].mean() - conf[m].mean())
    return float(e)


def aurc(p, y):
    o = np.argsort(-p.max(1))
    err = (p.argmax(1)[o] != y[o]).astype(float)
    return float((np.cumsum(err) / np.arange(1, len(err) + 1)).mean())


def evaluate(net, D, split, seed, name, save):
    meta, XA, XT, hA, hT, y = D["meta"], D["XA"], D["XT"], D["hA"], D["hT"], D["y"]
    rows, store = [], {}
    net.eval()
    for c in AUDIO_C:
        idx = np.where((meta.corpus == c).values & (meta.split == split).values & (y >= 0) & hA)[0]
        if len(idx) < 20:
            continue
        t = torch.tensor(idx, device=dev)
        for pat, (ua, ut) in {"A": (1, 0), "T": (0, 1), "AT": (1, 1)}.items():
            if ut and not hT[idx].all():
                continue
            ma = torch.full((len(idx),), float(ua), device=dev)
            mt = torch.full((len(idx),), float(ut), device=dev)
            with torch.no_grad():
                lg = net(XA[t], XT[t], ma, mt)[0].cpu().numpy()
            p = F.softmax(torch.tensor(lg), -1).numpy()
            yt = y[idx]
            rows.append(dict(name=name, seed=seed, split=split, corpus=c, pattern=pat, n=len(idx),
                             f1=f1_score(yt, p.argmax(1), average="macro"), acc=float((p.argmax(1) == yt).mean()),
                             ece=ece(p, yt), aurc=aurc(p, yt)))
            store[f"{c}_{pat}_logits"] = lg
            store[f"{c}_{pat}_y"] = yt
            store[f"{c}_{pat}_ids"] = meta.sample_id.values[idx]
    if save:
        np.savez(OUT / f"{name}_s{seed}_{split}.npz", **store)
    return rows


def run(D, arm, aux, moddrop, seed, epochs=40, bs=256):
    torch.manual_seed(seed)
    np.random.seed(seed)
    meta, y = D["meta"], D["y"]
    tr = (meta.split == "train").values
    lab = tr & (y >= 0) & D["hA"]
    if arm == "A":
        lab &= (meta.role == "train_pool").values
    softm = tr & ~np.isnan(D["soft"]).any(1) & D["hA"] if aux else np.zeros(len(y), bool)
    idx = np.where(lab | softm)[0]
    cnt = np.bincount(y[lab], minlength=7).astype(np.float32)
    cw = torch.tensor(np.where(cnt > 0, cnt.sum() / (7 * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    net = Net(D["XA"].shape[1], D["XT"].shape[1]).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=5e-4, weight_decay=1e-2)
    Y = torch.tensor(np.maximum(y, 0), device=dev)
    L = torch.tensor(lab, device=dev)
    S = torch.tensor(softm, device=dev)
    SO = torch.tensor(np.nan_to_num(D["soft"]), device=dev)
    HA, HT = torch.tensor(D["hA"], device=dev).float(), torch.tensor(D["hT"], device=dev).float()
    best, best_state, bad = -1, None, 0
    for ep in range(epochs):
        net.train()
        perm = torch.tensor(np.random.permutation(idx), device=dev)
        for i in range(0, len(perm), bs):
            b = perm[i:i + bs]
            ma, mt = HA[b], HT[b]
            if moddrop:  # drop each present modality with p=0.3; never drop both
                da = (torch.rand(len(b), device=dev) < 0.3).float() * ma
                dt = (torch.rand(len(b), device=dev) < 0.3).float() * mt
                both = (ma - da + mt - dt) == 0
                keep_a = torch.rand(len(b), device=dev) < 0.5
                da = torch.where(both & keep_a, torch.zeros_like(da), da)
                dt = torch.where(both & ~keep_a, torch.zeros_like(dt), dt)
                ma, mt = ma - da, mt - dt
            out, oa, ot, sf = net(D["XA"][b], D["XT"][b], ma, mt)
            l = L[b].float()
            loss = (F.cross_entropy(out, Y[b], weight=cw, reduction="none") * l).sum() / l.sum().clamp_min(1)
            loss = loss + 0.3 * (F.cross_entropy(oa, Y[b], weight=cw, reduction="none") * l * ma).sum() / (l * ma).sum().clamp_min(1)
            loss = loss + 0.3 * (F.cross_entropy(ot, Y[b], weight=cw, reduction="none") * l * mt).sum() / (l * mt).sum().clamp_min(1)
            if aux:
                s = S[b].float()
                bce = F.binary_cross_entropy_with_logits(sf, SO[b], reduction="none").mean(1)
                loss = loss + 0.5 * (bce * s).sum() / s.sum().clamp_min(1)
            opt.zero_grad()
            loss.backward()
            opt.step()
        r = evaluate(net, D, "val", seed, "tmp", False)
        score = np.mean([x["f1"] for x in r if x["corpus"] in ("mosei", "iemocap") and x["pattern"] == "AT"])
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
    ap.add_argument("--arm", choices=["A", "B"], default="A")
    ap.add_argument("--aux-mosei", action="store_true")
    ap.add_argument("--no-moddrop", action="store_true")
    ap.add_argument("--seeds", type=int, default=5)
    ap.add_argument("--report-test", action="store_true")
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    meta, XA, XT, hA, hT, y, soft = build()
    print("loaded", XA.shape, XT.shape, round(time.time() - t0), "s", flush=True)
    D = dict(meta=meta, XA=torch.tensor(XA, device=dev), XT=torch.tensor(XT, device=dev), hA=hA, hT=hT, y=y, soft=soft)
    res = []
    for seed in range(a.seeds):
        net, best, ep = run(D, a.arm, a.aux_mosei, not a.no_moddrop, seed)
        for split in ["val"] + (["test"] if a.report_test else []):
            res += evaluate(net, D, split, seed, a.name, True)
        print(a.name, "seed", seed, "best val (mosei+iemocap AT macro-F1)", round(best, 4), "epochs", ep, round(time.time() - t0), "s", flush=True)
    df = pd.DataFrame(res)
    f = OUT / "results.csv"
    df.to_csv(f, mode="a", header=not f.exists(), index=False)
    pd.set_option("display.width", 200)
    g = df.groupby(["split", "corpus", "pattern"])[["f1", "acc", "ece", "aurc"]].agg(["mean", "std"]).round(3)
    print(g.to_string())


if __name__ == "__main__":
    main()
