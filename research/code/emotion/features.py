"""Cached features -> arrays aligned to the clip table (used by train.py, baselines.py, maps.py)."""
import numpy as np

from data import MODS
from extract import load_features


def assemble(cfg, df, encs):
    """encs {modality: encoder name} (None = not used). ->
    X {m: (N, S, D) float16}, Mk {m: (N, S) bool}, present (N, M) bool, spec {m: {S, D, kind}}, metas {m: meta}.
    A clip counts as having a modality only if its features exist and at least one slot is valid (e.g. a face)."""
    mods = [m for m in MODS if encs.get(m)]
    pos = {s: i for i, s in enumerate(df["sample_id"].astype(str))}
    X, Mk, spec, metas = {}, {}, {}, {}
    present = np.zeros((len(df), len(mods)), bool)
    for j, m in enumerate(mods):
        ids, F, M, meta = load_features(cfg, encs[m])
        if meta["modality"] != m:
            raise SystemExit(f"encoder {encs[m]} is a {meta['modality']} encoder, not {m}")
        S, D = F.shape[1], F.shape[2]
        X[m] = np.zeros((len(df), S, D), np.float16)
        Mk[m] = np.zeros((len(df), S), bool)
        rows = np.array([pos.get(str(i), -1) for i in ids])
        keep = rows >= 0
        X[m][rows[keep]] = F[keep]
        Mk[m][rows[keep]] = M[keep]
        present[:, j] = Mk[m].any(1) & df[f"has_{m}"].to_numpy()
        spec[m] = {"S": int(S), "D": int(D), "kind": meta["kind"]}
        metas[m] = meta
    return X, Mk, present, spec, metas


def pooled(X, Mk, m, kind):
    """Simple fixed pooling for the classic baselines: mean over valid slots (frames / vector),
    mean over all layers for layer slots. -> (N, D) float32."""
    x, mk = X[m].astype(np.float32), Mk[m].astype(np.float32)
    if kind == "layers":
        return x.mean(1)
    return (x * mk[..., None]).sum(1) / np.maximum(mk.sum(1, keepdims=True), 1)
