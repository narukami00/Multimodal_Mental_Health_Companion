"""Layer-wise linear probe on the FULL pool (v2.0.0 manifest, per-corpus z-scored features) to choose the layers that feed
the fusion heads.  Test splits and MELD are never touched: fit on split==train, score on split==val.

Arms:  A = frozen design (role train_pool only)   B = every row that has a 7-class label (adds labelled 'reserve' rows,
       e.g. CREMA-D/RAVDESS angry/sad/happy/disgust, which the frozen design held back).
Score: macro-F1 on val, per corpus, for each (model, layer, pool, arm); lambda (L2) picked on val per cell from 3 values.
Probe = class-balanced softmax regression on the GPU (full-batch Adam, 150 steps).
Writes probe_cache/full_layers.csv and prints the best layers.  Run (venv): emb/Scripts/python full_probe.py [--models ...]
"""
import argparse
import time

import numpy as np
import pandas as pd
import torch
import torch.nn.functional as F
from sklearn.metrics import f1_score

from bench_common import CACHE
from fusion_data import CLASSES7, load_model, n_layers, normalise

AUDIO = ["mosei", "cremad", "ravdess", "iemocap"]
TEXT = ["mosei", "iemocap"]
LAMBDAS = [1e-3, 1e-2, 1e-1]
dev = "cuda"


def fit_predict(Xtr, ytr, Xva, lam):
    w = torch.zeros(Xtr.shape[1], 7, device=dev, requires_grad=True)
    b = torch.zeros(7, device=dev, requires_grad=True)
    cnt = torch.bincount(ytr, minlength=7).float()
    cw = torch.where(cnt > 0, cnt.sum() / (7 * cnt.clamp_min(1)), torch.zeros_like(cnt))
    opt = torch.optim.Adam([w, b], lr=0.02)
    for _ in range(150):
        loss = F.cross_entropy(Xtr @ w + b, ytr, weight=cw) + lam * (w * w).sum()
        opt.zero_grad()
        loss.backward()
        opt.step()
    with torch.no_grad():
        lg = Xva @ w + b
        lg[:, cnt == 0] = -1e9  # a class never seen in training cannot be predicted
        return lg.argmax(1).cpu().numpy()


def probe_layer(meta, X, rows):
    """X: [n, d] normalised features. rows: dict arm -> boolean train mask. Returns list of result dicts."""
    y = np.array([CLASSES7.index(c) if c in CLASSES7 else -1 for c in meta.emo_label])
    ok = ~np.isnan(X).any(1) & (y >= 0)
    val = ok & (meta.split == "val").values
    Xg = torch.tensor(np.nan_to_num(X), device=dev)
    yg = torch.tensor(np.maximum(y, 0), device=dev)
    out = []
    for arm, tm in rows.items():
        tr = torch.tensor(np.where(tm & ok)[0], device=dev)
        for c in meta.corpus.unique():
            vi = np.where(val & (meta.corpus == c).values)[0]
            if len(vi) < 30:
                continue
            best = (-1, None)
            for lam in LAMBDAS:
                pred = fit_predict(Xg[tr], yg[tr], Xg[torch.tensor(vi, device=dev)], lam)
                f1 = f1_score(y[vi], pred, average="macro")
                if f1 > best[0]:
                    best = (f1, lam)
            out.append(dict(arm=arm, corpus=c, f1=best[0], lam=best[1], n_val=len(vi)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", default="whisper-small,wavlm-large,egemma-text")
    a = ap.parse_args()
    res = []
    for model in a.models.split(","):
        corp = TEXT if model == "egemma-text" else AUDIO
        L = n_layers(model)
        cells = [(l, p, False) for l in range(L) for p in ("mean", "meanstd")]
        if model == "egemma-text":
            cells.append((0, "mean", True))  # final 768-d embedding
        t0 = time.time()
        for l, pool, final in cells:
            meta, X = load_model(model, corp, [l], pool, final)
            X = normalise(meta, X[:, 0])
            tm_b = (meta.split == "train").values
            rows = {"A_trainpool": tm_b & (meta.role == "train_pool").values, "B_alllabelled": tm_b}
            for r in probe_layer(meta, X, rows):
                res.append(dict(model=model, layer=("final" if final else l), pool=pool, **r))
            print(model, "final" if final else l, pool, round(time.time() - t0), "s", flush=True)
            pd.DataFrame(res).to_csv(CACHE / "full_layers.csv", index=False)
    df = pd.DataFrame(res)
    df.to_csv(CACHE / "full_layers.csv", index=False)
    pd.set_option("display.width", 200)
    for (m, arm), g in df.groupby(["model", "arm"]):
        p = g.pivot_table(index=["layer", "pool"], columns="corpus", values="f1")
        p["mean"] = p.mean(1)
        print("\n", m, arm, "- top 6 cells by mean val macro-F1 over corpora")
        print(p.sort_values("mean", ascending=False).head(6).round(3).to_string())


if __name__ == "__main__":
    main()
