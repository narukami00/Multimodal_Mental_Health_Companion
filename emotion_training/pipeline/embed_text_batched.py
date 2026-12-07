"""Batched EmbeddingGemma-2 text features (same features as embed_full.py --model egemma-text and the live TextEncoder).

Per text: "task: classification | query: " + text, the text tower's hidden states of every layer, mean+std over the
VALID tokens (attention mask), stored as fp16 [n, layers, 2, 768].  embed_full.py runs one sentence per forward pass;
this runs padded batches (bidirectional encoder + attention mask, so padding does not change the valid tokens).
Sources:
  --goemotions : <SOLACE_DATASET_DIR>/emotion/GoEmotion/data/{train,dev,test}.tsv  (Reddit comments, 28 labels)
                 -> probe_cache/full/egemma-text/goemo_<NNN>.npy + ids_goemo.csv (sample_id, split, labels, text)
  --parity N   : re-encode the first N MOSEI texts and compare with the existing mosei_000.npy shard
Run (venv): emb/Scripts/python embed_text_batched.py --goemotions | --parity 32
"""
import argparse
import time

import numpy as np
import pandas as pd
import torch

from bench_common import MODELS, ROOT
from embed_full import OUT, Acc

PREFIX = "task: classification | query: "
GO = ROOT / "emotion/GoEmotion/data"
BLOCK = 4000


def encoder():
    from sentence_transformers import SentenceTransformer
    m = SentenceTransformer(str(MODELS / "embeddinggemma-2"), model_kwargs={"torch_dtype": torch.float32}, device="cuda")
    store = {}

    def hook(i):
        def h(mod, inp, out):
            store[i] = (out[0] if isinstance(out, tuple) else out).detach()
        return h
    layers = m[0].auto_model.language_model.layers
    for i, l in enumerate(layers):
        l.register_forward_hook(hook(i))

    @torch.no_grad()
    def run(texts):
        feats = m.preprocess([PREFIX + (t.strip() or ".") for t in texts])
        feats = {k: (v.to("cuda") if torch.is_tensor(v) else v) for k, v in feats.items()}
        store.clear()
        m.forward(feats)
        mask = feats["attention_mask"].bool()
        res = []
        for b in range(len(texts)):
            a = Acc()
            a.add([store[i][b][mask[b]].float() for i in range(len(layers))])
            res.append(a.result())
        return res
    return run


def batched(run, texts, bs=32):
    order = np.argsort([len(t) for t in texts])  # similar lengths per batch: less padding
    out = [None] * len(texts)
    for i in range(0, len(order), bs):
        idx = order[i:i + bs]
        for j, r in zip(idx, run([texts[k] for k in idx])):
            out[j] = r
    return np.stack(out).astype(np.float16)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--goemotions", action="store_true")
    ap.add_argument("--parity", type=int, default=0)
    a = ap.parse_args()
    run = encoder()
    out = OUT / "egemma-text"
    if a.parity:
        ids = pd.read_csv(out / "ids_mosei.csv", dtype=str, keep_default_na=False).head(a.parity)
        ref = np.load(out / "mosei_000.npy", mmap_mode="r")[:a.parity].astype(np.float32)
        new = batched(run, list(ids.text)).astype(np.float32)
        d = np.abs(new - ref)
        cos = [float(x.ravel() @ y.ravel() / (np.linalg.norm(x) * np.linalg.norm(y))) for x, y in zip(new, ref)]
        print("max abs", d.max(), "rel", d.max() / np.abs(ref).max(), "min cos", min(cos))
        return
    if a.goemotions:
        parts = []
        for split in ("train", "dev", "test"):
            d = pd.read_csv(GO / f"{split}.tsv", sep="\t", header=None, names=["text", "labels", "rid"], dtype=str)
            d["split"] = "val" if split == "dev" else split
            parts.append(d)
        d = pd.concat(parts, ignore_index=True)
        d["sample_id"] = "goemo__" + d.rid
        d[["sample_id", "split", "labels", "text"]].to_csv(out / "ids_goemo.csv", index=False)
        t0 = time.time()
        for b in range(0, len(d), BLOCK):
            f = out / f"goemo_{b // BLOCK:03d}.npy"
            n = len(d.iloc[b:b + BLOCK])
            if f.exists() and np.load(f, mmap_mode="r").shape[0] == n:
                continue
            np.save(f, batched(run, list(d.text.iloc[b:b + BLOCK])))
            print("goemo block", b // BLOCK, f"{min(b + BLOCK, len(d))}/{len(d)}", round(time.time() - t0), "s", flush=True)
        print("done", flush=True)


if __name__ == "__main__":
    main()
