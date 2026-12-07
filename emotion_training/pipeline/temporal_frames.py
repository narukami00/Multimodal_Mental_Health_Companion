"""Do expression DYNAMICS matter?  Ordered vs shuffled frames on the same 2 s face windows (consult memo section 5).

build : per-frame tensors for exactly the windows of windows/meta.csv (same filters, same order, asserted):
        F [n, 10, 63] = 8 B0 emotion logits + 52 MediaPipe blendshapes + yaw/pitch/roll per frame (5 fps, <= 10 frames),
        M [n, 10] = frame is usable.  No embeddings (63-d frames keep the temporal models tiny).
run   : 5-fold CV over PERSONS on train+val windows (test split never read), 7 classes, class-balanced CE, 12 epochs.
        Variants (identical inputs and training budget; only how time is used differs):
          snapshot   : one usable frame (the middle one)                    -> MLP
          mean       : mean over usable frames                              -> MLP
          stats      : mean + std + max + mean|delta| over usable frames    -> MLP
          conv       : 2 temporal conv layers (k=3) + masked attention pool, frames in TIME ORDER
          conv_shuf  : the same network, frames randomly permuted inside every window (train and test)
        Reports pooled macro-F1 (all / speaking / quiet / silent windows) with 95% CI (bootstrap over persons) and the paired
        difference conv - conv_shuf (the dynamics test) and conv - mean.   -> fusion_full/temporal_results.csv
Run (venv): emb/Scripts/python temporal_frames.py build ; emb/Scripts/python temporal_frames.py run
"""
import glob
import sys
import time

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score
from sklearn.model_selection import GroupKFold

from fusion_data import CLASSES7
from silent_windows import CORPORA, EMO, FACE, HOP, OUT, SIL, SPK, VAD, W, WIN

T, D = 10, 63
dev = "cuda"


def build():
    meta = pd.read_csv(WIN / "meta.csv", dtype={"emo_label": str}, keep_default_na=False)
    Fs, Ms, keys = [], [], []
    t0 = time.time()
    for c in CORPORA:
        vad = np.load(VAD / f"{c}.npz", allow_pickle=True)
        vp_all, vo_all = vad["p"], vad["offs"]
        vpos = {s: i for i, s in enumerate(vad["ids"])}
        for f in sorted(glob.glob(str(FACE / f"{c}_*.npz"))):
            z = np.load(f, allow_pickle=True)
            ci = {k: i for i, k in enumerate(z["cols"])}
            lg = [ci["lg_" + e] for e in EMO]
            cols = lg + [ci["bs_%d" % i] for i in range(52)] + [ci["yaw"], ci["pitch"], ci["roll"]]
            vec, offs, ids = z["vec"], z["offs"], z["ids"]  # load each array ONCE per file (z[...] re-reads on every access)
            for i, sid in enumerate(ids):
                if sid not in vpos:
                    continue
                v = vec[offs[i]:offs[i + 1]]
                if len(v) < 3:
                    continue
                t, use = v[:, ci["t"]], v[:, ci["usable"]] == 1
                vi = vpos[sid]
                vp = vp_all[vo_all[vi]:vo_all[vi + 1]]
                dur = t.max() + 0.2
                for k, st in enumerate(np.arange(0, max(dur - W, 0) + 1e-6, HOP)):
                    m = (t >= st) & (t < st + W)
                    if m.sum() < 3 or use[m].sum() < 3 or use[m].mean() < 0.5:
                        continue
                    if len(vp[int(st / 0.032):int((st + W) / 0.032)]) < 10:
                        continue
                    fr = np.zeros((T, D), np.float16)
                    mk = np.zeros(T, bool)
                    ii = np.where(m)[0][:T]
                    fr[:len(ii)] = np.nan_to_num(v[ii][:, cols])
                    mk[:len(ii)] = use[ii]
                    Fs.append(fr)
                    Ms.append(mk)
                    keys.append((sid, round(float(st), 3)))
        print(c, len(Fs), "windows so far", round(time.time() - t0), "s", flush=True)
    assert len(keys) == len(meta), (len(keys), len(meta))
    assert all(a == (b, round(s, 3)) for a, b, s in zip(keys, meta.sample_id, meta.start)), "window alignment differs from meta.csv"
    np.save(WIN / "F.npy", np.stack(Fs))
    np.save(WIN / "M.npy", np.stack(Ms))
    print("saved", len(Fs), "windows", flush=True)


class Seq(nn.Module):
    def __init__(self, kind, h=64):
        super().__init__()
        self.kind = kind
        if kind in ("conv", "conv_shuf"):
            self.c1, self.c2 = nn.Conv1d(D, h, 3, padding=1), nn.Conv1d(h, h, 3, padding=1)
            self.att = nn.Linear(h, 1)
            self.out = nn.Sequential(nn.Dropout(0.2), nn.Linear(h, 7))
        else:
            d_in = D * (4 if kind == "stats" else 1)
            self.out = nn.Sequential(nn.Linear(d_in, 128), nn.GELU(), nn.Dropout(0.2), nn.Linear(128, 7))

    def forward(self, x, m):  # x [B,T,D], m [B,T] float
        if self.kind in ("conv", "conv_shuf"):
            if self.kind == "conv_shuf":  # random order of the frame slots (usable and unusable) inside every window
                p = torch.argsort(torch.rand(m.shape, device=x.device), 1)
                x, m = torch.gather(x, 1, p[..., None].expand(-1, -1, x.shape[2])), torch.gather(m, 1, p)
            h = F.gelu(self.c1((x * m[..., None]).transpose(1, 2)))
            h = F.gelu(self.c2(h)).transpose(1, 2)
            a = self.att(h).squeeze(-1).masked_fill(m == 0, -1e9)
            return self.out((torch.softmax(a, 1)[..., None] * h).sum(1))
        n = m.sum(1, keepdim=True).clamp_min(1)
        mean = (x * m[..., None]).sum(1) / n
        if self.kind == "mean":
            return self.out(mean)
        if self.kind == "snapshot":  # the middle usable frame
            cs = torch.cumsum(m, 1)
            mid = ((cs >= (n + 1) / 2) & (m > 0)).float().argmax(1)
            return self.out(x[torch.arange(len(x)), mid])
        std = (((x - mean[:, None]) ** 2 * m[..., None]).sum(1) / n).sqrt()
        mx = x.masked_fill(m[..., None] == 0, -1e4).max(1).values
        dm = (m[:, 1:] * m[:, :-1])[..., None]
        dl = ((x[:, 1:] - x[:, :-1]).abs() * dm).sum(1) / dm.sum(1).clamp_min(1)
        return self.out(torch.cat([mean, std, mx, dl], 1))


def train_predict(kind, Ftr, Mtr, ytr, Fte, Mte, seed=0, epochs=12, bs=512):
    torch.manual_seed(seed)
    net = Seq(kind).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=2e-3, weight_decay=1e-2)
    cnt = np.bincount(ytr, minlength=7).astype(np.float32)
    cw = torch.tensor(np.where(cnt > 0, cnt.sum() / (7 * np.maximum(cnt, 1)), 0), device=dev)
    Ft, Mt, yt = torch.tensor(Ftr, device=dev), torch.tensor(Mtr.astype(np.float32), device=dev), torch.tensor(ytr, device=dev)
    for ep in range(epochs):
        net.train()
        perm = torch.randperm(len(yt), device=dev)
        for i in range(0, len(perm), bs):
            b = perm[i:i + bs]
            loss = F.cross_entropy(net(Ft[b], Mt[b]), yt[b], weight=cw)
            opt.zero_grad()
            loss.backward()
            opt.step()
    net.eval()
    out = []
    with torch.no_grad():
        for i in range(0, len(Fte), 4096):
            out.append(net(torch.tensor(Fte[i:i + 4096], device=dev), torch.tensor(Mte[i:i + 4096].astype(np.float32), device=dev)).argmax(1).cpu().numpy())
    return np.concatenate(out)


def run():
    meta = pd.read_csv(WIN / "meta.csv", dtype={"emo_label": str}, keep_default_na=False)
    Fr, Mk = np.load(WIN / "F.npy").astype(np.float32), np.load(WIN / "M.npy")
    for c in meta.corpus.unique():  # per-corpus z-score of frame features, train windows, usable frames only
        idx = (meta.corpus == c).values
        ref = idx & (meta.split == "train").values
        v = Fr[ref][Mk[ref]]
        Fr[idx] = (Fr[idx] - v.mean(0)) / (v.std(0) + 1e-5)
    Fr = Fr * Mk[..., None]
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])
    use = meta.split.isin(["train", "val"]).values & (y >= 0)
    idx_all = np.where(use)[0]
    persons = meta.person_id.values
    sf = meta.speech_frac.values
    conds = {"all": np.ones(len(meta), bool), "speaking": sf >= SPK, "quiet": sf <= 0.25, "silent": sf <= SIL}
    kinds = ["snapshot", "mean", "stats", "conv", "conv_shuf"]
    pred = {k: np.zeros(len(meta), int) for k in kinds}
    t0 = time.time()
    for fold, (a, b) in enumerate(GroupKFold(5).split(idx_all, groups=persons[idx_all])):
        ia, ib = idx_all[a], idx_all[b]
        for k in kinds:
            pred[k][ib] = train_predict(k, Fr[ia], Mk[ia], y[ia], Fr[ib], Mk[ib], seed=fold)
        print("fold", fold, round(time.time() - t0), "s", flush=True)

    def boot_f1(mask, n=200, seed=0):
        rng = np.random.RandomState(seed)
        ug = np.unique(persons[mask])
        idx = {u: np.where(mask & (persons == u))[0] for u in ug}
        res = {k: [] for k in kinds}
        for _ in range(n):
            t = np.concatenate([idx[u] for u in rng.choice(ug, len(ug))])
            for k in kinds:
                res[k].append(f1_score(y[t], pred[k][t], average="macro"))
        return {k: np.array(v) for k, v in res.items()}
    rows = []
    for cn, cm in conds.items():
        m = use & cm
        if m.sum() < 30:
            continue
        bs_ = boot_f1(m)
        for k in kinds:
            lo, hi = np.percentile(bs_[k], [2.5, 97.5])
            rows.append(dict(cond=cn, variant=k, n=int(m.sum()), f1=f1_score(y[m], pred[k][m], average="macro"), ci_lo=lo, ci_hi=hi))
        for a_, b_ in (("conv", "conv_shuf"), ("conv", "mean"), ("conv", "stats"), ("stats", "mean"), ("mean", "snapshot")):
            d = bs_[a_] - bs_[b_]
            rows.append(dict(cond=cn, variant=f"{a_} - {b_}", n=int(m.sum()),
                             f1=f1_score(y[m], pred[a_][m], average="macro") - f1_score(y[m], pred[b_][m], average="macro"),
                             ci_lo=np.percentile(d, 2.5), ci_hi=np.percentile(d, 97.5)))
    df = pd.DataFrame(rows)
    df.to_csv(OUT / "temporal_results.csv", index=False)
    pd.set_option("display.width", 220)
    df["f1 [95% CI]"] = df.apply(lambda r: f"{r.f1:+.3f} [{r.ci_lo:+.3f},{r.ci_hi:+.3f}]", axis=1)
    print("\nmacro-F1 (7 classes) of 63-d frame features, person-grouped 5-fold CV on train+val windows; differences are paired")
    print(df.pivot_table(index="variant", columns="cond", values="f1 [95% CI]", aggfunc="first")[[c for c in conds if c in set(df.cond)]]
          .reindex(kinds + [v for v in df.variant.unique() if " - " in v]).to_string())


if __name__ == "__main__":
    {"build": build, "run": run}[sys.argv[1]]()
