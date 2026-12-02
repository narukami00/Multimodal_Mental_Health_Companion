"""Silero VAD speech probability (one value per 32 ms = 512 samples at 16 kHz) for every clip of the full pool, so that face
windows can be labelled 'speaking' or 'silent' (silent_windows.py).  Uses the TorchScript model from the local torch-hub cache
(~/.cache/torch/hub/snakers4_silero-vad_master; the package itself needs torchaudio, which is not installed, and is not needed).
Audio: first 30 s of audio_relpath, mono 16 kHz (bench_common.load_audio).  Clips shorter than 0.1 s get an empty array.
Output: probe_cache/vad/<corpus>.npz  ids [n] (sample_id), offs [n+1] int64, p [sum frames] float16.  Resumable per corpus.
Run (venv): emb/Scripts/python vad_cache.py [--workers 6] [--corpora cremad,ravdess,iemocap,mosei]
"""
import argparse
import os
import time
from multiprocessing import Pool

import numpy as np
import pandas as pd
import torch

from bench_common import CACHE, ROOT, load_audio

OUT = CACHE / "vad"
MAN = ROOT / "release/emotion/v2.0.0/manifest.csv"
_vad = None


def _init():
    global _vad
    torch.set_num_threads(1)
    p = os.path.expanduser("~/.cache/torch/hub/snakers4_silero-vad_master/src/silero_vad/data/silero_vad.jit")
    _vad = torch.jit.load(p).eval()


def one(args):
    sid, rel = args
    try:
        w = load_audio(rel, max_s=30)
    except ValueError:
        return sid, np.zeros(0, np.float16)
    _vad.reset_states()
    n = len(w) // 512
    x = torch.tensor(w[:n * 512]).reshape(n, 512)
    with torch.no_grad():
        return sid, np.array([float(_vad(x[i], 16000)) for i in range(n)], np.float16)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--corpora", default="cremad,ravdess,iemocap,mosei")
    a = ap.parse_args()
    OUT.mkdir(exist_ok=True)
    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    man = man[(man.role != "excluded") & (man.has_audio == "true")]
    t0 = time.time()
    with Pool(a.workers, initializer=_init) as pool:
        for c in a.corpora.split(","):
            f = OUT / f"{c}.npz"
            d = man[man.corpus == c]
            if f.exists() and len(np.load(f, allow_pickle=True)["ids"]) == len(d):
                continue
            res = pool.map(one, list(zip(d.sample_id, d.audio_relpath)), chunksize=16)
            offs = np.cumsum([0] + [len(r[1]) for r in res]).astype(np.int64)
            np.savez(f, ids=np.array([r[0] for r in res]), offs=offs, p=np.concatenate([r[1] for r in res]))
            print(c, len(res), "clips", round(time.time() - t0), "s", flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
