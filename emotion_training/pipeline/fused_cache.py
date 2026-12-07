"""Cache the assembled, per-corpus z-scored feature matrices used by the fusion experiments, so that later experiments load in
seconds instead of re-reading ~12 GB of shards.  Same content as fusion_train.build() + fusion3.face_matrix() (audio: WavLM-large
{12,16,19} + Whisper-small {7,9,12} mean+std; text: EmbeddingGemma-2 {16,18,21} mean+std; face: B0 logits/blendshapes/embedding
pooled over usable frames), WITHOUT MELD.
  make()  -> probe_cache/fused_cache/{XA,XT,XV}.npy, flags.npz (hA,hT,hV,y,soft), meta.csv
  load()  -> dict(meta, XA, XT, XV, hA, hT, hV, y, soft)  (arrays memory-mapped read-only where possible)
Run (venv): emb/Scripts/python fused_cache.py
"""
import numpy as np
import pandas as pd

from bench_common import CACHE
from fusion3 import face_matrix
from fusion_data import normalise
from fusion_train import build

DIR = CACHE / "fused_cache"


def make():
    DIR.mkdir(exist_ok=True)
    meta, XA, XT, hA, hT, y, soft = build()
    XV, hV = face_matrix(meta)
    XV = np.nan_to_num(normalise(meta, XV))
    np.save(DIR / "XA.npy", XA)
    np.save(DIR / "XT.npy", XT)
    np.save(DIR / "XV.npy", XV.astype(np.float32))
    np.savez(DIR / "flags.npz", hA=hA, hT=hT, hV=hV, y=y, soft=soft)
    meta.to_csv(DIR / "meta.csv", index=False)
    print("cached", XA.shape, XT.shape, XV.shape, flush=True)


def load():
    f = np.load(DIR / "flags.npz")
    return dict(meta=pd.read_csv(DIR / "meta.csv", dtype=str, keep_default_na=False),
                XA=np.load(DIR / "XA.npy", mmap_mode="r"), XT=np.load(DIR / "XT.npy", mmap_mode="r"),
                XV=np.load(DIR / "XV.npy", mmap_mode="r"), hA=f["hA"], hT=f["hT"], hV=f["hV"], y=f["y"], soft=f["soft"])


if __name__ == "__main__":
    make()
