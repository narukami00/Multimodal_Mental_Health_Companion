"""Loader for the full-pool feature shards written by embed_full.py, aligned to the frozen v2.0.0 manifest.

Shards: probe_cache/full/<model>/<corpus>_<NNN>.npy  [n, layers, 2, dim] fp16 (axis 2 = mean, std over time), row order
= ids_<corpus>.csv.  The text model also has <corpus>_<NNN>_F.npy = final 768-d embedding.
load_model(model, corpora, layers, pool) returns (meta, X): X is [n, len(layers), dim_pool] float32 (dim_pool = D for
pool="mean", 2D for "meanstd"); meta is ids_<corpus>.csv without the path/text columns.  Failed clips are NaN rows.
normalise() z-scores each corpus with the statistics of that corpus' TRAIN-split rows (label-free, per corpus).
"""
import numpy as np
import pandas as pd

from bench_common import CACHE, ROOT

FULL = CACHE / "full"
MAN = ROOT / "release/emotion/v2.0.0/manifest.csv"
CLASSES7 = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]


def manifest():
    return pd.read_csv(MAN, dtype=str, keep_default_na=False)


def shards(model, corpus, final=False):
    pat = f"{corpus}_[0-9][0-9][0-9]{'_F' if final else ''}.npy"
    return sorted((FULL / model).glob(pat))


def n_layers(model):
    return np.load(shards(model, "mosei")[0], mmap_mode="r").shape[1]


def load_model(model, corpora, layers, pool="meanstd", final=False):
    """layers: layer indices (ignored when final=True, the text model's final 768-d embedding)."""
    metas, xs = [], []
    for c in corpora:
        ids = pd.read_csv(FULL / model / f"ids_{c}.csv", dtype=str, keep_default_na=False)
        parts = []
        for p in shards(model, c, final):
            a = np.load(p)
            if final:
                parts.append(a.astype(np.float32)[:, None, :])
            else:
                a = a[:, layers]  # [n, k, 2, D]
                parts.append((a[:, :, 0] if pool == "mean" else a.reshape(a.shape[0], a.shape[1], -1)).astype(np.float32))
        x = np.concatenate(parts)
        assert len(x) == len(ids), (model, c, len(x), len(ids))
        metas.append(ids.drop(columns=["audio_relpath", "text"]))
        xs.append(x)
    return pd.concat(metas, ignore_index=True), np.concatenate(xs)


def normalise(meta, X, ref_split="train"):
    """Per-corpus z-score (per layer, per feature) using that corpus' ref_split rows; NaN rows ignored."""
    X = X.copy()
    for c in meta.corpus.unique():
        idx = (meta.corpus == c).values
        ref = idx & (meta.split == ref_split).values
        if ref.sum() < 50:
            ref = idx
        mu = np.nanmean(X[ref], axis=0, keepdims=True)
        sd = np.nanstd(X[ref], axis=0, keepdims=True) + 1e-5
        X[idx] = (X[idx] - mu) / sd
    return X
