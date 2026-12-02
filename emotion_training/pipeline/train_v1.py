"""Emotion engine v1: ablation-ready trainer for the audio+text+face heads (same NetVA shape as demo model v0).

Every v1 change is a switch so each one is measured against the v0 recipe on the SAME features:
  --norm corpus|speaker  corpus = v0 (z-score per corpus with its train stats);
                         speaker = subtract each speaker's mean (shrunk towards the global mean, k=8 clips), divide by
                         one global sd.  Serving already does exactly this per user (UserBaselineTracker, k=8), so
                         train == serve; v0 trained per corpus but served with MOSEI stats.
  --meld W               add MELD train rows with loss weight W (0 = v0: MELD never used).  MELD dev selects, MELD test
                         is only read with --final.  MELD sentiment (from MELD.Raw csvs) gives extra valence labels.
  --soft                 MOSEI soft targets from emo_scores_raw (v0 threw them away).
  --balance A            corpus-balanced sampling, row prob ~ n_corpus^-A (0 = v0 uniform rows).
  --domain               learned per-domain logit bias (acted: CREMA-D, RAVDESS | natural: MOSEI, IEMOCAP, MELD); the
                         natural bias is folded into the exported head, so the deployed net is a plain NetVA.
Training rows: split==train (ablation) or train+val (--final, the deployable heads).  Evaluation: every corpus' val split
(--final: test split) and MELD dev (--final: MELD test), patterns A, T, AT, AV, ATV where the corpus has them.
Output: probe_cache/v1/results/<name>.json (per seed, corpus, pattern: macro-F1, weighted-F1, valence F1, ECE).
Run (venv): emb/Scripts/python train_v1.py --name base [--norm speaker] [--meld 0.5] [--soft] [--balance 0.5] [--domain]
"""
import argparse
import json
import time
from pathlib import Path

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE, ROOT
from fusion_data import CLASSES7, FULL, load_model, manifest
from fusion_train import ece
from va_head import NetVA, coarse

OUT = CACHE / "v1"
BAND_SETS = {  # hidden-state layers read per encoder (mean+std each); v0's were chosen on acted-data probes
    "v0": {"wavlm-large": [12, 16, 19], "whisper-small": [7, 9, 12], "egemma-text": [16, 18, 21]},
    # hidden states: WavLM-large 25 (0-24), Whisper-small encoder 13 (0-12), EmbeddingGemma-2 text 24 layers (0-23)
    "wide": {"wavlm-large": [8, 12, 16, 20, 24], "whisper-small": [6, 8, 10, 12], "egemma-text": [11, 14, 17, 20, 23]},
}
BANDS = dict(BAND_SETS["v0"])  # set from --bands in main() before any feature is read
CORPORA = ["mosei", "cremad", "ravdess", "iemocap", "meld"]
TEXT_C = ["mosei", "iemocap", "meld"]  # CREMA-D / RAVDESS sentences are fixed scripts: text carries no emotion
ACTED = {"cremad", "ravdess"}
SOFT6 = ["anger", "disgust", "fear", "happy", "sad", "surprise"]
SOFT_TO_7 = [3, 5, 4, 1, 2, 6]  # positions of SOFT6 in CLASSES7
FACE_EMO = ["Anger", "Contempt", "Disgust", "Fear", "Happiness", "Neutral", "Sadness", "Surprise"]
MIN_USABLE = 3
dev = "cuda"


def meld_split(sid):
    return sid.split("__")[1].split("_")[0]  # train | dev | test


def meld_sentiment():
    """{sample_id: valence class 0 neg / 1 neu / 2 pos} from the MELD.Raw label csvs."""
    out = {}
    base = ROOT / "emotion/MELD.Raw"
    for split, f in (("train", base / "train/train_sent_emo.csv"), ("dev", base / "dev_sent_emo.csv"), ("test", base / "test_sent_emo.csv")):
        d = pd.read_csv(f)
        for dia, utt, s in zip(d.Dialogue_ID, d.Utterance_ID, d.Sentiment):
            out[f"meld__{split}_dia{dia}_utt{utt}"] = {"negative": 0, "neutral": 1, "positive": 2}[s]
    return out


def face_matrix(meta, corpora):
    """[n, 1400] pooled face vector (v0 recipe, fusion3.face_matrix) or NaN when < 3 usable frames / not extracted.
    Only the listed corpora are read, so runs compared against each other see the same face rows while extraction
    of the remaining corpora is still writing shards."""
    import glob
    pos = {s: i for i, s in enumerate(meta.sample_id)}
    X = np.full((len(meta), 1400), np.nan, np.float32)
    files = sorted(glob.glob(str(CACHE / "face_v2" / "full" / "*.npz")))
    for f in [f for f in files if Path(f).name.split("_")[0] in corpora]:
        z = np.load(f, allow_pickle=True)
        ci = {c: i for i, c in enumerate(z["cols"])}
        lg = [ci["lg_" + e] for e in FACE_EMO]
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
    return X


def build(corpora, face_corpora):
    """Raw (un-normalised) feature matrices aligned to the audio rows, labels and split/domain info."""
    xs = []
    for m in ("wavlm-large", "whisper-small"):
        meta, X = load_model(m, corpora, BANDS[m])
        xs.append(X.reshape(len(meta), -1))
    XA = np.concatenate(xs, 1)
    tc = [c for c in TEXT_C if c in corpora]
    mt, XT_ = load_model("egemma-text", tc, BANDS["egemma-text"])
    pos = {s: i for i, s in enumerate(meta.sample_id)}
    XT = np.full((len(meta), XT_.shape[1] * XT_.shape[2]), np.nan, np.float32)
    for i, s in enumerate(mt.sample_id):
        if s in pos:
            XT[pos[s]] = XT_[i].reshape(-1)
    XV = face_matrix(meta, face_corpora)
    man = manifest().set_index("sample_id").loc[meta.sample_id]
    corpus = meta.corpus.values
    sid = meta.sample_id.values
    split = np.array([meld_split(s) if c == "meld" else sp for s, c, sp in zip(sid, corpus, meta.split.values)])
    split = np.where(split == "dev", "val", split)  # MELD dev plays the val role
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])

    def num(c):
        return pd.to_numeric(man[c], errors="coerce").values
    val = coarse(np.where(corpus == "mosei", num("valence"), np.where(corpus == "iemocap", num("dim_valence"), np.nan)))
    ms = meld_sentiment()
    val = np.where(corpus == "meld", [ms.get(s, -1) for s in sid], val)
    aro = coarse(np.where(corpus == "iemocap", num("dim_arousal"), np.nan))
    soft = np.full((len(meta), 7), np.nan, np.float32)
    for i, (c, raw) in enumerate(zip(corpus, man.emo_scores_raw.values)):
        if c == "mosei" and raw:
            d = json.loads(raw)
            s6 = np.array([d.get(k, 0.0) for k in SOFT6], np.float32)
            q = np.zeros(7, np.float32)
            q[SOFT_TO_7] = s6
            q[0] = max(0.05, 1.0 - s6.max())  # no / weak emotion -> neutral mass
            soft[i] = q / q.sum()
    H = [~np.isnan(XA).any(1), ~np.isnan(XT).any(1), ~np.isnan(XV).any(1)]
    return dict(meta=meta, X=[XA, XT, XV], H=H, y=y, val=val, aro=aro, soft=soft, split=split, corpus=corpus,
                person=man.person_id.values, dom=np.array([0 if c in ACTED else 1 for c in corpus]))


GO_DIR = ROOT / "emotion/GoEmotion/data"


def add_goemotions(D, splits=("train",)):
    """Append GoEmotions Reddit comments as TEXT-ONLY rows (audio and face absent).  28 labels -> the 7 classes via the
    dataset's own Ekman mapping (+ neutral); a comment counts only when all its labels fall in one class.  Valence from
    the dataset's sentiment mapping (ambiguous labels give no valence)."""
    names = (GO_DIR / "emotions.txt").read_text().split()
    ekman = json.loads((GO_DIR / "ekman_mapping.json").read_text())
    senti = json.loads((GO_DIR / "sentiment_mapping.json").read_text())
    to7 = {"anger": 3, "disgust": 5, "fear": 4, "joy": 1, "sadness": 2, "surprise": 6}
    cls = {"neutral": 0}
    for k, v in ekman.items():
        for e in v:
            cls[e] = to7[k]
    val_of = {"neutral": 1, **{e: 2 for e in senti["positive"]}, **{e: 0 for e in senti["negative"]}}
    ids = pd.read_csv(FULL / "egemma-text" / "ids_goemo.csv", dtype=str, keep_default_na=False)
    shards = sorted((FULL / "egemma-text").glob("goemo_[0-9][0-9][0-9].npy"))
    parts = [np.load(p)[:, BANDS["egemma-text"]] for p in shards]
    XT = np.concatenate([x.reshape(len(x), -1) for x in parts])  # [n, layers * (mean, std) * hidden]
    assert len(XT) == len(ids)
    keep = ids.split.isin(splits).values
    ids, XT = ids[keep].reset_index(drop=True), XT[keep].astype(np.float32)
    y, val = [], []
    for lab in ids.labels:
        em = [names[int(i)] for i in lab.split(",")]
        c = {cls[e] for e in em}
        y.append(c.pop() if len(c) == 1 else -1)
        v = {val_of.get(e, -1) for e in em}
        val.append(v.pop() if len(v) == 1 else -1)
    n = len(ids)
    dA, dV = D["X"][0].shape[1], D["X"][2].shape[1]
    D["X"] = [np.concatenate([D["X"][0], np.full((n, dA), np.nan, np.float32)]),
              np.concatenate([D["X"][1], XT]), np.concatenate([D["X"][2], np.full((n, dV), np.nan, np.float32)])]
    D["H"] = [~np.isnan(x).any(1) for x in D["X"]]
    add = dict(y=np.array(y), val=np.array(val), aro=np.full(n, -1), soft=np.full((n, 7), np.nan, np.float32),
               split=ids.split.values, corpus=np.full(n, "goemo"), person=("goemo:" + ids.sample_id).values,
               dom=np.ones(n, int))
    for k, v in add.items():
        D[k] = np.concatenate([D[k], v])
    D["meta"] = pd.concat([D["meta"], pd.DataFrame({"sample_id": ids.sample_id})], ignore_index=True)
    return D


def load_or_build(face_corpora):
    """build() takes ~25 min (6 GB of WavLM shards); cache the raw matrices once per face-corpus set.  Shards are fp16,
    so storing XA/XT as fp16 loses nothing."""
    key = "_".join(sorted(face_corpora))
    tag = "" if BANDS == BAND_SETS["v0"] else next(k for k, v in BAND_SETS.items() if v == BANDS) + "_"
    f = OUT / f"built_{tag}{key}.npz"
    if f.exists():
        z = np.load(f, allow_pickle=True)
        X = [z["XA"].astype(np.float32), z["XT"].astype(np.float32), z["XV"]]
        D = {k: z[k] for k in ("y", "val", "aro", "soft", "split", "corpus", "person", "dom")}
        D.update(meta=pd.DataFrame({"sample_id": z["sid"]}), X=X, H=[~np.isnan(x).any(1) for x in X])
        return D
    D = build(CORPORA, face_corpora)
    np.savez(f, XA=D["X"][0].astype(np.float16), XT=D["X"][1].astype(np.float16), XV=D["X"][2],
             sid=D["meta"].sample_id.values, **{k: D[k] for k in ("y", "val", "aro", "soft", "split", "corpus", "person", "dom")})
    return D


def person_means(X, person, h, mu_ref, k):
    """Each present row's person mean, shrunk towards mu_ref: (sum + k*mu_ref) / (n + k) (UserBaselineTracker).
    Vectorised with reduceat; returns an array aligned with X[h]."""
    idx = np.where(h)[0]
    _, inv, cnt = np.unique(person[idx], return_inverse=True, return_counts=True)
    order = np.argsort(inv, kind="stable")
    starts = np.r_[0, np.cumsum(cnt)[:-1]]
    sums = np.add.reduceat(X[idx[order]], starts, axis=0)
    mu_p = (sums + k * mu_ref) / (cnt[:, None] + k)
    return mu_p[inv]


def normalise(D, mode, ref_rows, k=8.0):  # k matches emotion_server pipeline_utils.UserBaselineTracker (serving)
    """Returns normalised fp16 copies of X and the serving statistics {mod: (mu_global, sd)}."""
    out, stats = [], {}
    for name, X, h in zip("ATV", D["X"], D["H"]):
        Z = np.zeros(X.shape, np.float32)
        ref = ref_rows & h
        if not ref.any():
            out.append(Z.astype(np.float16))
            stats[name] = (np.zeros(X.shape[1], np.float32), np.ones(X.shape[1], np.float32))
            continue
        mu_g = np.nanmean(X[ref], 0)
        if mode == "corpus":
            for c in np.unique(D["corpus"]):
                idx = (D["corpus"] == c) & h
                if not idx.any():
                    continue
                r = idx & ref
                if r.sum() < 50:
                    r = idx
                mu, sd = np.nanmean(X[r], 0), np.nanstd(X[r], 0) + 1e-5
                Z[idx] = (X[idx] - mu) / sd
            sd_g = np.nanstd(X[ref], 0) + 1e-5
        elif mode == "global":  # one fixed reference for everyone: no per-person mean (serving with the user baseline off)
            sd_g = np.nanstd(X[ref], 0) + 1e-5
            Z[h] = (X[h] - mu_g) / sd_g
        else:  # speaker (and the speaker half of mixed)
            C = np.zeros(X.shape, np.float32)
            C[h] = X[h] - person_means(X, D["person"], h, mu_g, k)
            sd_g = np.nanstd(C[ref], 0) + 1e-5
            Z[h] = C[h] / sd_g
        Z[~h] = 0.0
        out.append(np.nan_to_num(Z).astype(np.float16))
        stats[name] = (mu_g.astype(np.float32), sd_g.astype(np.float32))
    return out, stats


def serve_normalise(D, ref_rows, k=8.0):
    """How the DEPLOYED v0 service normalises a person (emotion_engine.Normaliser + UserBaselineTracker): the person's
    mean shrunk towards the MOSEI reference mean (k=8), divided by the MOSEI reference sd.  Used to score corpus-normalised
    models the way they would actually run; per-corpus z-scoring of a val corpus with its own statistics is not
    available for a new user's microphone (v0 reported that variant only as a transductive secondary result)."""
    out = []
    for X, h in zip(D["X"], D["H"]):
        Z = np.zeros(X.shape, np.float32)
        ref = ref_rows & h & (D["corpus"] == "mosei")
        if not ref.any():  # e.g. face before MOSEI's face pass exists: pooled training rows stand in for MOSEI
            ref = ref_rows & h
        if not ref.any():
            out.append(Z.astype(np.float16))
            continue
        mu_r, sd_r = np.nanmean(X[ref], 0), np.nanstd(X[ref], 0) + 1e-5
        Z[h] = (X[h] - person_means(X, D["person"], h, mu_r, k)) / sd_r
        out.append(np.nan_to_num(Z).astype(np.float16))
    return out


class NetV1(NetVA):
    """NetVA plus a per-domain logit bias for each head (frozen at zero when --domain is off)."""
    def __init__(self, dims, h=256):
        super().__init__(dims, h)
        self.b7, self.bv, self.ba = (nn.Parameter(torch.zeros(2, k)) for k in (7, 3, 3))

    def forward(self, xs, ms, dom):
        l7, lv, la, aux = super().forward(xs, ms)
        return l7 + self.b7[dom], lv + self.bv[dom], la + self.ba[dom], aux

    def export(self):
        """plain NetVA state with the NATURAL-domain bias folded into the head biases."""
        sd = {k: v.detach().clone() for k, v in self.state_dict().items() if k not in ("b7", "bv", "ba")}
        sd["h7.bias"] += self.b7[1].detach()
        sd["hv.bias"] += self.bv[1].detach()
        sd["ha.bias"] += self.ba[1].detach()
        return sd


def train(D, Xg, rows, a, seed, Xalt=None):
    """Xalt (only for --norm mixed): the same rows normalised WITHOUT the per-person mean; each training row is drawn from
    Xg or Xalt at random (p=0.5), so the heads work for a calibrated user and for a stranger's first turns alike."""
    torch.manual_seed(seed)
    np.random.seed(seed)
    T = {k: torch.tensor(D[k], device=dev) for k in ("y", "val", "aro", "dom")}
    soft = torch.tensor(np.nan_to_num(D["soft"], nan=0.0), device=dev)
    has_soft = torch.tensor(~np.isnan(D["soft"][:, 0]), device=dev)
    Hm = [torch.tensor(h, device=dev).float() for h in D["H"]]
    Wr = torch.tensor(np.where(D["corpus"] == "meld", a.meld, np.where(D["corpus"] == "goemo", a.goemo, 1.0)).astype(np.float32), device=dev)

    def cw(t, kk):
        t = t[rows]
        cnt = np.bincount(t[t >= 0], minlength=kk).astype(np.float32)
        return torch.tensor(np.where(cnt > 0, cnt.sum() / (kk * np.maximum(cnt, 1)), 0), device=dev, dtype=torch.float32)
    w7, wv, wa = cw(D["y"], 7), cw(D["val"], 3), cw(D["aro"], 3)
    p = None
    if a.balance > 0:
        n_c = pd.Series(D["corpus"][rows]).value_counts()
        p = np.array([n_c[c] ** -a.balance for c in D["corpus"][rows]])
        p /= p.sum()
    net = NetV1([x.shape[1] for x in Xg]).to(dev)
    if not a.domain:
        for b in (net.b7, net.bv, net.ba):
            b.requires_grad_(False)
    opt = torch.optim.AdamW([q for q in net.parameters() if q.requires_grad], lr=5e-4, weight_decay=1e-2)

    def mce(logits, t, w, rw):
        m = (t >= 0).float() * rw
        return (F.cross_entropy(logits, t.clamp_min(0), weight=w, reduction="none") * m).sum() / m.sum().clamp_min(1e-6)
    for _ in range(a.epochs):
        net.train()
        order = np.random.choice(rows, len(rows), replace=True, p=p) if p is not None else np.random.permutation(rows)
        perm = torch.tensor(order, device=dev)
        for i in range(0, len(perm), 256):
            b = perm[i:i + 256]
            ms = [h[b] for h in Hm]
            keep = [m * (torch.rand(len(b), device=dev) >= 0.3).float() for m in ms]
            none = sum(keep) == 0
            ms = [torch.where(none, m0, kk) for m0, kk in zip(ms, keep)]
            xs = [x[b].float() for x in Xg]
            if Xalt is not None:
                pick = (torch.rand(len(b), device=dev) < 0.5)[:, None]
                xs = [torch.where(pick, xa[b].float(), x) for xa, x in zip(Xalt, xs)]
            l7, lv, la, auxs = net(xs, ms, T["dom"][b])
            rw = Wr[b]
            yh = T["y"][b]
            if a.soft:
                hs = has_soft[b]
                loss = mce(l7, torch.where(hs, torch.full_like(yh, -1), yh), w7, rw)
                q = torch.where((yh >= 0)[:, None], 0.5 * soft[b] + 0.5 * F.one_hot(yh.clamp_min(0), 7).float(), soft[b])
                hsf = hs.float() * rw
                loss = loss + (-(q * F.log_softmax(l7, -1)).sum(1) * hsf).sum() / hsf.sum().clamp_min(1e-6)
            else:
                loss = mce(l7, yh, w7, rw)
            loss = loss + mce(lv, T["val"][b], wv, rw) + mce(la, T["aro"][b], wa, rw)
            for aux, m in zip(auxs, ms):
                mm = (T["val"][b] >= 0).float() * m * rw
                loss = loss + 0.3 * (F.cross_entropy(aux, T["val"][b].clamp_min(0), weight=wv, reduction="none") * mm).sum() / mm.sum().clamp_min(1e-6)
            opt.zero_grad()
            loss.backward()
            opt.step()
    return net.eval()


PATTERNS = ["A", "T", "AT", "AV", "ATV"]
ALL_PATTERNS = ["A", "T", "V", "AT", "AV", "TV", "ATV"]  # every presence pattern the service can see


def fit_temps(nets, D, Xg, split):
    """One temperature per presence pattern and head, fitted on the ensemble-mean logits of the given split (val in
    ablation runs: the heads were not trained on it).  Same estimator as v0 (calibrate_abstain.fit_temp)."""
    from calibrate_abstain import fit_temp
    temps = {}
    for pat in ALL_PATTERNS:
        need = ["ATV".index(m) for m in pat]
        ok = (D["split"] == split) & np.all([D["H"][k] for k in need], axis=0)
        if "T" in pat:
            ok &= ~np.isin(D["corpus"], list(ACTED))
        idx = np.where(ok)[0]
        temps[pat] = {}
        if len(idx) == 0:
            temps[pat] = {"l7": 1.0, "lv": 1.0, "la": 1.0}
            continue
        t = torch.tensor(idx, device=dev)
        ms = [torch.full((len(idx),), 1.0 if k in need else 0.0, device=dev) for k in range(3)]
        dom = torch.ones(len(idx), dtype=torch.long, device=dev)
        with torch.no_grad():
            outs = [net([x[t].float() for x in Xg], ms, dom)[:3] for net in nets]
        for j, (h, lab) in enumerate((("l7", D["y"]), ("lv", D["val"]), ("la", D["aro"]))):
            L = torch.stack([o[j] for o in outs]).mean(0).cpu().numpy()
            yy = lab[idx]
            m = yy >= 0
            temps[pat][h] = float(fit_temp(L[m], yy[m])) if m.sum() > 200 else 1.0
    return temps


def evaluate(net, D, Xg, split):
    res = []
    for c in CORPORA:
        base = (D["corpus"] == c) & (D["split"] == split) & D["H"][0]
        for pat in PATTERNS:
            if "T" in pat and c in ACTED:
                continue
            need = ["ATV".index(m) for m in pat]
            idx = np.where(base & np.all([D["H"][k] for k in need], axis=0))[0]
            if len(idx) < 30:
                continue
            t = torch.tensor(idx, device=dev)
            ms = [torch.full((len(idx),), 1.0 if k in need else 0.0, device=dev) for k in range(3)]
            dom = torch.ones(len(idx), dtype=torch.long, device=dev)  # always the deployed (natural) prior
            with torch.no_grad():
                l7, lv, _, _ = net([x[t].float() for x in Xg], ms, dom)
            p7, pv = F.softmax(l7, -1).cpu().numpy(), F.softmax(lv, -1).cpu().numpy()
            r = dict(corpus=c, pattern=pat, n=int(len(idx)))
            y = D["y"][idx]
            ok = y >= 0
            if ok.sum() >= 30:
                r.update(f1=f1_score(y[ok], p7[ok].argmax(1), average="macro"),
                         wf1=f1_score(y[ok], p7[ok].argmax(1), average="weighted"), ece=ece(p7[ok], y[ok]))
            yv = D["val"][idx]
            okv = yv >= 0
            if okv.sum() >= 30:
                r["val_f1"] = f1_score(yv[okv], pv[okv].argmax(1), average="macro")
            res.append(r)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--norm", default="corpus", choices=["corpus", "speaker", "global", "mixed"])
    ap.add_argument("--meld", type=float, default=0.0)
    ap.add_argument("--soft", action="store_true")
    ap.add_argument("--balance", type=float, default=0.0)
    ap.add_argument("--domain", action="store_true")
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--epochs", type=int, default=18)
    ap.add_argument("--final", action="store_true", help="train on train+val, report the TEST splits, save deployable heads")
    ap.add_argument("--eval-norm", default="serve", choices=["serve", "own", "cold"])
    ap.add_argument("--bands", default="v0", choices=list(BAND_SETS))
    ap.add_argument("--goemo", type=float, default=0.0, help="loss weight of GoEmotions text-only rows (0 = not used)")
    ap.add_argument("--face", default="cremad,ravdess,iemocap,mosei,meld", help="corpora whose face features are read")
    a = ap.parse_args()
    BANDS.clear()
    BANDS.update(BAND_SETS[a.bands])
    t0 = time.time()
    (OUT / "results").mkdir(parents=True, exist_ok=True)
    D = load_or_build(a.face.split(","))
    tr_splits = ["train", "val"] if a.final else ["train"]
    if a.goemo > 0:
        D = add_goemotions(D, tuple(tr_splits))
    is_go = D["corpus"] == "goemo"
    use = np.isin(D["split"], tr_splits) & (D["H"][0] | is_go) & ((D["y"] >= 0) | (D["val"] >= 0) | (D["aro"] >= 0))
    ref_rows = np.isin(D["split"], tr_splits) & ~is_go  # serving statistics stay those of spoken-language corpora
    if a.meld == 0:
        use &= D["corpus"] != "meld"
        ref_rows &= D["corpus"] != "meld"
    X, stats = normalise(D, "speaker" if a.norm == "mixed" else a.norm, ref_rows)
    Xalt = None
    if a.norm == "mixed":  # same rows without the per-person mean, scaled with the serving sd
        Xalt = [np.nan_to_num(np.where(h[:, None], (x - stats[m][0]) / stats[m][1], 0.0)).astype(np.float16)
                for m, x, h in zip("ATV", D["X"], D["H"])]
    # speaker-normalised models are already scored exactly as served; corpus-normalised ones are scored as served too
    # unless --eval-norm own (the optimistic per-corpus variant)
    Xe = serve_normalise(D, ref_rows) if a.norm == "corpus" and a.eval_norm == "serve" else None
    if a.eval_norm == "cold" and a.norm != "corpus":  # served with the user baseline OFF: fixed reference for every turn
        Xe = [np.nan_to_num(np.where(h[:, None], (x - stats[m][0]) / stats[m][1], 0.0)).astype(np.float16)
              for m, x, h in zip("ATV", D["X"], D["H"])]
    rows = np.where(use)[0]
    print(a.name, "rows", len(rows), "per corpus", pd.Series(D["corpus"][rows]).value_counts().to_dict(),
          "face rows", int(D["H"][2].sum()), round(time.time() - t0), "s", flush=True)
    ev_split = "test" if a.final else "val"
    allres = []
    Xg = [torch.tensor(x, device=dev) for x in X]
    Xeg = Xg if Xe is None else [torch.tensor(x, device=dev) for x in Xe]
    Xaltg = None if Xalt is None else [torch.tensor(x, device=dev) for x in Xalt]
    del X, Xe, Xalt
    nets = []
    for seed in range(a.seeds):
        net = train(D, Xg, rows, a, seed, Xaltg)
        nets.append(net)
        for r in evaluate(net, D, Xeg, ev_split):
            allres.append(dict(seed=seed, **r))
        if a.final:
            sd = OUT / "service" / a.name
            sd.mkdir(parents=True, exist_ok=True)
            torch.save({"state": net.export(), "dims": [x.shape[1] for x in Xg], "norm": a.norm}, sd / f"heads_s{seed}.pt")
        print("seed", seed, round(time.time() - t0), "s", flush=True)
    df = pd.DataFrame(allres)
    summary = df.groupby(["corpus", "pattern"])[[c for c in ("f1", "wf1", "val_f1", "ece") if c in df]].mean().round(4)
    print(summary.to_string(), flush=True)
    out = dict(name=a.name, args=vars(a), split=ev_split, rows=int(len(rows)), per_seed=allres,
               mean=summary.reset_index().to_dict("records"))
    if not a.final:  # val logits are held out here, so they can calibrate the deployable twin of this recipe
        out["temps"] = fit_temps(nets, D, Xeg, "val")
    (OUT / "results" / f"{a.name}.json").write_text(json.dumps(out, indent=1, default=float))
    if a.final:
        np.savez(OUT / "service" / a.name / "ref_stats_v1.npz", **{f"{m}_mu": s[0] for m, s in stats.items()},
                 **{f"{m}_sd": s[1] for m, s in stats.items()})


if __name__ == "__main__":
    main()
