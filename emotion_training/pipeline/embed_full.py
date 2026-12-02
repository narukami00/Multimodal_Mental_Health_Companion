"""Full-pool feature extraction (consult-memo spec) from the FROZEN emotion v2.0.0 manifest.

Per clip and per layer: mean AND std over time (frames/tokens), computed from running sums so that long clips are covered
completely (WavLM: 10 s chunks; Whisper: whole clip up to 30 s in one pass, padding ignored).  Saved as fp16 shards
probe_cache/full/<model>/<corpus>_<block>.npy with shape [n, layers, 2, dim] (axis 2: mean, std); a shard is skipped if it
already exists, so the job can be stopped and restarted.  ids_<corpus>.csv lists the clips in shard order.
Models: whisper-small (audio), wavlm-large (audio), egemma-text (text tower of EmbeddingGemma 2; also saves the final 768-d
embedding as <corpus>_<block>_F.npy).
Rows used: every non-excluded row with the modality (train_pool, reserve and the MELD standby set).
Run (venv): emb/Scripts/python embed_full.py --model whisper-small [--only mosei,cremad] [--limit 50]
"""
import argparse
import time

import numpy as np
import pandas as pd
import torch

from bench_common import CACHE, MODELS, ROOT, load_audio

MAN = ROOT / "release/emotion/v2.0.0/manifest.csv"
OUT = CACHE / "full"
BLOCK = 2000
CORPORA = ["mosei", "cremad", "ravdess", "iemocap", "meld"]


class Acc:
    """Running per-layer mean/std over frames."""
    def __init__(self):
        self.s = self.q = None
        self.n = 0

    def add(self, hs):  # hs: list of [T, D] tensors (one per layer)
        s = torch.stack([h.sum(0) for h in hs])
        q = torch.stack([(h * h).sum(0) for h in hs])
        self.s = s if self.s is None else self.s + s
        self.q = q if self.q is None else self.q + q
        self.n += hs[0].shape[0]

    def result(self):
        mean = self.s / self.n
        std = (self.q / self.n - mean * mean).clamp_min(0).sqrt()
        return torch.stack([mean, std], 1).float().cpu().numpy()  # [L, 2, D]


def whisper_runner():
    from transformers import WhisperFeatureExtractor, WhisperModel
    path = str(MODELS / "whisper-small")
    fe = WhisperFeatureExtractor.from_pretrained(path)
    enc = WhisperModel.from_pretrained(path, dtype=torch.float32).encoder.cuda().eval()

    def run(row):
        wav = load_audio(row.audio_relpath, max_s=30)
        x = fe(wav, sampling_rate=16000, return_tensors="pt").input_features.cuda()
        hs = enc(x, output_hidden_states=True).hidden_states
        n = max(1, min(1500, int(len(wav) / 16000 * 50)))
        a = Acc()
        a.add([h[0, :n].float() for h in hs])
        return a.result(), None
    return run


def wavlm_runner():
    from transformers import AutoFeatureExtractor, AutoModel
    path = str(MODELS / "wavlm-large")
    fe = AutoFeatureExtractor.from_pretrained(path)
    model = AutoModel.from_pretrained(path, dtype=torch.float32).cuda().eval()
    C = 160000

    def run(row):
        wav = load_audio(row.audio_relpath, max_s=30)
        chunks = [wav[i:i + C] for i in range(0, len(wav), C)]
        if len(chunks) > 1 and len(chunks[-1]) < 8000:  # tiny tail: merge into the previous chunk
            chunks[-2] = np.concatenate([chunks[-2], chunks[-1]])
            chunks.pop()
        a = Acc()
        for c in chunks:
            x = fe(c, sampling_rate=16000, return_tensors="pt").input_values.cuda()
            a.add([h[0].float() for h in model(x, output_hidden_states=True).hidden_states])
        return a.result(), None
    return run


def egemma_text_runner():
    from sentence_transformers import SentenceTransformer
    m = SentenceTransformer(str(MODELS / "embeddinggemma-2"), model_kwargs={"torch_dtype": torch.float32}, device="cuda")
    store = {}

    def hook(i):
        def h(mod, inp, out):
            o = out[0] if isinstance(out, tuple) else out
            store[i] = o.detach().float().reshape(-1, o.shape[-1])
        return h
    for i, l in enumerate(m[0].auto_model.language_model.layers):
        l.register_forward_hook(hook(i))

    def run(row):
        store.clear()
        f = m.encode("task: classification | query: " + (row.text or "."), normalize_embeddings=True)
        a = Acc()
        a.add([store[i] for i in range(24)])
        return a.result(), f
    return run


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True, choices=["whisper-small", "wavlm-large", "egemma-text"])
    ap.add_argument("--only", default=",".join(CORPORA))
    ap.add_argument("--limit", type=int, default=0, help="debug: only the first N clips per corpus")
    a = ap.parse_args()
    text = a.model == "egemma-text"
    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    man = man[(man.role != "excluded") & ((man.has_text == "true") if text else (man.has_audio == "true"))]
    out = OUT / a.model
    out.mkdir(parents=True, exist_ok=True)
    run = {"whisper-small": whisper_runner, "wavlm-large": wavlm_runner, "egemma-text": egemma_text_runner}[a.model]()
    cols = ["sample_id", "corpus", "role", "split", "group_id", "emo_label", "audio_relpath", "text"]
    with torch.no_grad():
        for c in a.only.split(","):
            d = man[man.corpus == c].reset_index(drop=True)
            if a.limit:
                d = d.head(a.limit)
            d[cols].to_csv(out / f"ids_{c}.csv", index=False)
            t0 = time.time()
            for b in range(0, len(d), BLOCK):
                f = out / f"{c}_{b // BLOCK:03d}.npy"
                want = len(d.iloc[b:b + BLOCK])
                if f.exists():
                    if np.load(f, mmap_mode="r").shape[0] == want:
                        continue
                    print("shard", f.name, "has the wrong size (stale test output?): recomputing", flush=True)
                H, F = [], []
                for row in d.iloc[b:b + BLOCK].itertuples():
                    try:
                        h, e = run(row)
                    except Exception as ex:  # keep the shard aligned: a failed clip becomes NaN and is reported
                        print("FAILED", row.sample_id, type(ex).__name__, str(ex)[:80], flush=True)
                        if not H:
                            raise
                        h, e = np.full_like(H[-1], np.nan), None
                    H.append(h)
                    if e is not None:
                        F.append(e)
                np.save(f, np.stack(H).astype(np.float16))
                if F:
                    np.save(out / f"{c}_{b // BLOCK:03d}_F.npy", np.stack(F).astype(np.float16))
                print(a.model, c, f"block {b // BLOCK}", f"{min(b + BLOCK, len(d))}/{len(d)}", round(time.time() - t0), "s", flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
