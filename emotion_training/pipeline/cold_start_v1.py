"""Cold-start check: how the deployed heads score when a person's baseline is built the way the SERVICE builds it.

The service (emotion_api.estimate_job + UserBaselineTracker, k=8) normalises turn t with the mean of that person's EARLIER
turns only, shrunk towards the reference mean, and updates the baseline after scoring.  Training and the grouped
benchmark used the mean over ALL of a person's clips (a fully calibrated user).  This script scores the TEST splits of a
trained recipe (probe_cache/v1/service/<name>/heads_s*.pt, plain NetVA + its ref_stats_v1.npz) under:
  full    : mean of all of the person's clips (what training/benchmarks assumed)
  causal  : mean of the person's earlier clips only (what the service does turn by turn), clips in manifest order
  cold    : reference mean only (every turn is a stranger's first turn)
Corpus-normalised recipes (v0) use the MOSEI training reference, as v0 was served.
Writes probe_cache/v1/results/<name>_coldstart.json.  Run (venv): emb/Scripts/python cold_start_v1.py final_v1 final_v0r
"""
import json
import sys

import numpy as np
import pandas as pd
import torch
from sklearn.metrics import f1_score

import train_v1 as T
from va_head import NetVA

K = 8.0
PATS = [("cremad", "A"), ("cremad", "AV"), ("ravdess", "A"), ("ravdess", "AV"), ("iemocap", "AT"), ("iemocap", "ATV"),
        ("mosei", "AT"), ("mosei", "ATV"), ("meld", "AT"), ("meld", "ATV")]


def causal_means(X, person, h, mu_ref):
    """Row-wise mean of the same person's EARLIER present rows (manifest order), shrunk to mu_ref with k=K."""
    out = np.zeros((h.sum(), X.shape[1]), np.float32)
    idx = np.where(h)[0]
    df = pd.DataFrame({"p": person[idx], "i": np.arange(len(idx))})
    for _, g in df.groupby("p", sort=False):
        rows = g.i.values
        cs = np.cumsum(X[idx[rows]], axis=0)
        prev = np.vstack([np.zeros((1, X.shape[1]), np.float32), cs[:-1]])
        n = np.arange(len(rows), dtype=np.float32)[:, None]
        out[rows] = (prev + K * mu_ref) / (n + K)
    return out


def main():
    D = T.load_or_build("cremad,ravdess,iemocap,mosei,meld".split(","))
    test = D["split"] == "test"
    for name in sys.argv[1:]:
        sdir = T.OUT / "service" / name
        cks = [torch.load(p, map_location="cpu") for p in sorted(sdir.glob("heads_s*.pt"))]
        norm = cks[0].get("norm", "corpus")
        nets = []
        for ck in cks:
            n = NetVA(ck["dims"])
            n.load_state_dict(ck["state"])
            nets.append(n.to(T.dev).eval())
        st = np.load(sdir / "ref_stats_v1.npz")
        refs = {}
        for m, X, h in zip("ATV", D["X"], D["H"]):
            if norm in ("speaker", "global", "mixed"):
                refs[m] = (st[f"{m}_mu"], st[f"{m}_sd"])
            else:  # v0 served with the MOSEI training reference (pooled training rows when MOSEI lacks the modality)
                r = (D["corpus"] == "mosei") & h & np.isin(D["split"], ["train", "val"])
                r = r if r.any() else h & np.isin(D["split"], ["train", "val"])
                refs[m] = (np.nanmean(X[r], 0), np.nanstd(X[r], 0) + 1e-5)
        res = {}
        for mode in ("full", "causal", "cold"):
            Z = []
            for m, X, h in zip("ATV", D["X"], D["H"]):
                mu, sd = refs[m]
                z = np.zeros(X.shape, np.float32)
                if mode == "full":
                    z[h] = (X[h] - T.person_means(X, D["person"], h, mu, K)) / sd
                elif mode == "causal":
                    z[h] = (X[h] - causal_means(X, D["person"], h, mu)) / sd
                else:
                    z[h] = (X[h] - mu) / sd
                Z.append(torch.tensor(np.nan_to_num(z).astype(np.float16), device=T.dev))  # fp16: shares the GPU with the service
            for c, p in PATS:
                need = ["ATV".index(x) for x in p]
                ii = np.where(test & (D["corpus"] == c) & np.all([D["H"][k] for k in need], axis=0) & (D["y"] >= 0))[0]
                if len(ii) < 30:
                    continue
                t = torch.tensor(ii, device=T.dev)
                ms = [torch.full((len(ii),), 1.0 if k in need else 0.0, device=T.dev) for k in range(3)]
                with torch.no_grad():
                    outs = [n([z[t].float() for z in Z], ms) for n in nets]
                l7 = torch.stack([o[0] for o in outs]).mean(0).cpu().numpy()
                lv = torch.stack([o[1] for o in outs]).mean(0).cpu().numpy()
                y, yv = D["y"][ii], D["val"][ii]
                r = res.setdefault(f"{c}_{p}", {"n": int(len(ii))})
                r[mode] = float(f1_score(y, l7.argmax(1), average="macro"))
                ok = yv >= 0
                if ok.sum() >= 30:
                    r[f"{mode}_val"] = float(f1_score(yv[ok], lv[ok].argmax(1), average="macro"))
            del Z
            torch.cuda.empty_cache()
        (T.OUT / "results" / f"{name}_coldstart.json").write_text(json.dumps(res, indent=1))
        print(f"\n{name} (norm={norm})   7-class macro-F1 full / causal / cold   | valence full / causal / cold")
        for k, v in res.items():
            print(f"  {k:12s} n={v['n']:5d}  {v.get('full', float('nan')):.3f} / {v.get('causal', float('nan')):.3f} / "
                  f"{v.get('cold', float('nan')):.3f}   | {v.get('full_val', float('nan')):.3f} / "
                  f"{v.get('causal_val', float('nan')):.3f} / {v.get('cold_val', float('nan')):.3f}", flush=True)


if __name__ == "__main__":
    main()
