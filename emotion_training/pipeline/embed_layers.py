"""Cache layer-wise mean-pooled audio representations of EmbeddingGemma 2 (audio-only input).

For each clip: mean over time of every audio-tower layer (12 x 1024), every language-backbone layer (24 x 512)
and the final 768-d embedding. Selection comes from the FROZEN release manifest (emotion v1.0.0).
Run (training venv): python embed_layers.py [--per-class 300] [--only cremad,ravdess,mosei]
Output: <SOLACE_FEATURE_CACHE>/<corpus>_{A,L,F}.npy + <corpus>_meta.csv  (one corpus per file, rerun skips done ones)
"""
import argparse
import subprocess
import time
from pathlib import Path

import numpy as np
import pandas as pd
import torch
from sentence_transformers import SentenceTransformer

from bench_common import CACHE as OUT, MODELS, ROOT  # noqa: E402  machine paths (local.env)
MAX_S = 10
CLASSES6 = ["angry", "disgust", "fear", "happy", "neutral", "sad"]


def load_audio(relpath):
    p = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(ROOT / relpath), "-t", str(MAX_S), "-ac", "1",
                        "-ar", "16000", "-f", "f32le", "pipe:1"], capture_output=True)
    a = np.frombuffer(p.stdout, dtype="<f4").copy()
    if a.size < 1600:
        raise ValueError("audio too short")
    return a


def select(man, corpus, per_class):
    d = man[(man.corpus == corpus) & (man.role.isin(["train_pool", "reserve"])) & (man.has_audio == "true")]
    d = d[d.emo_label.isin(CLASSES6)]
    if corpus == "ravdess":
        d = d[d.emo_label_raw != "calm"]
        return d.reset_index(drop=True)
    parts = [g.sample(min(per_class, len(g)), random_state=0) for _, g in d.groupby("emo_label")]
    return pd.concat(parts).reset_index(drop=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--per-class", type=int, default=300)
    ap.add_argument("--only", default="cremad,ravdess,mosei")
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    man = pd.read_csv(ROOT / "release/emotion/v1.0.0/manifest.csv", dtype=str, keep_default_na=False)
    m = SentenceTransformer(str(MODELS / "embeddinggemma-2"), model_kwargs={"torch_dtype": torch.float32}, device="cuda")
    am = m[0].auto_model
    store = {}

    def hook(name):
        def h(mod, inp, out):
            o = out[0] if isinstance(out, tuple) else out
            store[name] = o.detach().float().reshape(-1, o.shape[-1]).mean(0).cpu().numpy()
        return h
    for i, l in enumerate(am.audio_tower.layers):
        l.register_forward_hook(hook(f"A{i}"))
    for i, l in enumerate(am.language_model.layers):
        l.register_forward_hook(hook(f"L{i}"))
    for corpus in a.only.split(","):
        if (OUT / f"{corpus}_F.npy").exists():
            print("skip", corpus, flush=True)
            continue
        d = select(man, corpus, a.per_class)
        print(corpus, len(d), d.split.value_counts().to_dict(), flush=True)
        A, L, F, keep = [], [], [], []
        t = time.time()
        for i, r in d.iterrows():
            try:
                wav = load_audio(r.audio_relpath)
                store.clear()
                f = m.encode({"audio": wav}, normalize_embeddings=True)
                A.append(np.stack([store[f"A{k}"] for k in range(12)]))
                L.append(np.stack([store[f"L{k}"] for k in range(24)]))
                F.append(f)
                keep.append(i)
            except Exception as e:
                print("skip clip", r.sample_id, type(e).__name__, str(e)[:80], flush=True)
            if i % 300 == 0:
                print(corpus, i, round(time.time() - t), "s", flush=True)
        np.save(OUT / f"{corpus}_A.npy", np.stack(A).astype(np.float16))
        np.save(OUT / f"{corpus}_L.npy", np.stack(L).astype(np.float16))
        np.save(OUT / f"{corpus}_F.npy", np.stack(F).astype(np.float16))
        d.loc[keep, ["sample_id", "corpus", "emo_label", "split", "group_id"]].to_csv(OUT / f"{corpus}_meta.csv", index=False)
        print("saved", corpus, len(keep), flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
