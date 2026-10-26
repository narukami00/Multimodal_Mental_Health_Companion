"""Step 1: run one frozen encoder over every clip that has its modality, once, and save the features.

  python extract.py --encoder wavlm_large           (modality comes from the registry)
  python extract.py --all                           every encoder listed in config.yaml `encoders`
  python extract.py --encoder clip_b16 --limit 5    smoke test (writes under out_dir/smoke)

Output: out_dir/features/<encoder>/shard_XXXXX.npz (ids, feats (N, S, D) fp16, mask (N, S)) + meta.json
(kind, S, D, params, seconds per clip, peak VRAM, checkpoint, licence, contamination). Shards of 500 clips; a rerun
skips finished shards, so a crash loses at most one shard. Failed clips go to errors.csv and count as missing."""
import argparse
import csv
import json
import time

import numpy as np
import pandas as pd
import torch

from data import load_cfg, smoke, table
from encoders import get

SHARD = 500
FP16_MAX = 65000.0


def feat_dir(cfg, enc):
    return cfg["out"] / "features" / enc


def load_features(cfg, enc):
    """-> (ids array, feats (N, S, D) float16, mask (N, S) bool, meta dict)."""
    d = feat_dir(cfg, enc)
    files = sorted(d.glob("shard_*.npz"))
    if not files:
        raise SystemExit(f"No features for {enc} in {d}. Run: python extract.py --encoder {enc}")
    parts = [np.load(f) for f in files]
    meta = json.loads((d / "meta.json").read_text(encoding="utf-8"))
    return (np.concatenate([p["ids"] for p in parts]), np.concatenate([p["feats"] for p in parts]),
            np.concatenate([p["mask"] for p in parts]), meta)


def run(cfg, name, df):
    e = get(name)
    rows = df[df[f"has_{e.modality}"]]
    d = feat_dir(cfg, name)
    d.mkdir(parents=True, exist_ok=True)
    snap = d / "rows.csv"
    if snap.exists() and pd.read_csv(snap, dtype=str)["sample_id"].tolist() != rows["sample_id"].astype(str).tolist():
        raise SystemExit(f"The clip list changed since {d} was written. Delete that folder and rerun.")
    rows[["sample_id"]].to_csv(snap, index=False)
    print(f"{name}: {len(rows)} clips with {e.modality}")
    e.load()
    if torch.cuda.is_available():
        torch.cuda.reset_peak_memory_stats()
    errors = open(d / "errors.csv", "a", newline="", encoding="utf-8")
    t_total, n_done = 0.0, 0
    first = next(iter(sorted(d.glob("shard_*.npz"))), None)
    shape = tuple(np.load(first)["feats"].shape[1:]) if first else None     # a resumed run must match old shards
    idx = list(rows.index)
    for s in range(0, len(idx), SHARD):
        f = d / f"shard_{s // SHARD:05d}.npz"
        if f.exists():
            continue
        ids, F, M = [], [], []
        for i in idx[s:s + SHARD]:
            row = rows.loc[i]
            t0 = time.time()
            try:
                x, m = e.encode(row, cfg)
            except torch.cuda.OutOfMemoryError:
                raise
            except Exception as err:
                csv.writer(errors).writerow([row["sample_id"], repr(err)[:300]])
                errors.flush()
                continue
            x = np.nan_to_num(np.asarray(x, np.float32)).clip(-FP16_MAX, FP16_MAX)
            if shape is None:
                shape = x.shape
            if x.shape != shape:
                csv.writer(errors).writerow([row["sample_id"], f"shape {x.shape} != {shape} (config changed?)"])
                errors.flush()
                continue
            t_total += time.time() - t0
            n_done += 1
            ids.append(str(row["sample_id"]))
            F.append(x.astype(np.float16))
            M.append(np.ones(x.shape[0], bool) if m is None else np.asarray(m, bool))
        if ids:
            np.savez(f, ids=np.array(ids, dtype=str), feats=np.stack(F), mask=np.stack(M))
        print(f"{name}: {min(s + SHARD, len(idx))}/{len(idx)}", flush=True)
    meta = e.info() | {"slots": None if shape is None else int(shape[0]), "dim": None if shape is None else int(shape[1]),
                       "sec_per_clip": round(t_total / max(n_done, 1), 4) if n_done else None,
                       "peak_vram_gb": round(torch.cuda.max_memory_allocated() / 2**30, 2) if torch.cuda.is_available() else None}
    old = d / "meta.json"
    if old.exists() and not n_done:                       # nothing new was run: keep the timing of the real run
        meta = json.loads(old.read_text(encoding="utf-8")) | {k: v for k, v in meta.items() if v is not None and k not in ("sec_per_clip", "peak_vram_gb")}
    old.write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print(f"{name} done: S={meta['slots']} D={meta['dim']}  errors -> {d / 'errors.csv'}")
    del e
    if torch.cuda.is_available():
        torch.cuda.empty_cache()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--encoder", nargs="*")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load_cfg()
    if a.limit:
        cfg["out"] = cfg["out"] / "smoke"
    df = smoke(table(cfg), a.limit)
    names = sum(cfg["encoders"].values(), []) if a.all else (a.encoder or [])
    if not names:
        raise SystemExit("give --encoder NAME ... or --all")
    for n in names:
        run(cfg, n, df)


if __name__ == "__main__":
    main()
