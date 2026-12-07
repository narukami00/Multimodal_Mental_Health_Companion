"""Fast audio feature extraction: ONE ffmpeg decode per clip feeds BOTH WavLM-large and Whisper-small, both BATCHED.

embed_full.py runs the two encoders as two separate passes, one clip at a time, so every clip is decoded twice and the GPU
waits on ffmpeg.  This script:
  * decodes each clip once, on a thread pool, a whole block ahead of the GPU;
  * WavLM: the 10 s chunks of all clips in a block are sorted by length and run in padded batches WITH the attention
    mask (wavlm-large uses layer-norm feature extraction, so padding + mask reproduces the unpadded result); per-chunk
    statistics use only the valid output frames;
  * Whisper: always a 30 s padded window, so batching is exact; statistics over the first n frames of real audio.
The maths is the same as embed_full.py (same chunking, same Acc mean/std over all layers) and the output is
byte-compatible: probe_cache/full/{wavlm-large,whisper-small}/<corpus>_<NNN>.npy [n, layers, 2, dim] fp16 and
ids_<corpus>.csv.  A shard that already exists with the right row count is skipped per model, so it resumes and can pick up
shards written by embed_full.py.
Run (venv): emb/Scripts/python embed_audio_fast.py [--only mosei,cremad] [--threads 4] [--wbatch 16] [--batch 8]
"""
import argparse
import time
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import pandas as pd
import torch

from bench_common import MODELS, load_audio
from embed_full import BLOCK, CORPORA, MAN, OUT, Acc

COLS = ["sample_id", "corpus", "role", "split", "group_id", "emo_label", "audio_relpath", "text"]
C = 160000  # WavLM chunk (10 s), as in embed_full.py


def chunks_of(wav):
    ch = [wav[i:i + C] for i in range(0, len(wav), C)]
    if len(ch) > 1 and len(ch[-1]) < 8000:  # tiny tail merged into the previous chunk (as in embed_full)
        ch[-2] = np.concatenate([ch[-2], ch[-1]])
        ch.pop()
    return ch


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default=",".join(CORPORA))
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--batch", type=int, default=8, help="Whisper clips per forward pass")
    ap.add_argument("--wbatch", type=int, default=16, help="max WavLM chunks per forward pass")
    ap.add_argument("--budget", type=int, default=960000, help="max padded WavLM samples per forward pass (60 s)")
    a = ap.parse_args()
    from transformers import AutoFeatureExtractor, AutoModel, WhisperFeatureExtractor, WhisperModel
    wfe = AutoFeatureExtractor.from_pretrained(str(MODELS / "wavlm-large"))
    wavlm = AutoModel.from_pretrained(str(MODELS / "wavlm-large"), dtype=torch.float32).cuda().eval()
    assert wavlm.config.feat_extract_norm == "layer", "padded batching needs layer-norm feature extraction"
    sfe = WhisperFeatureExtractor.from_pretrained(str(MODELS / "whisper-small"))
    enc = WhisperModel.from_pretrained(str(MODELS / "whisper-small"), dtype=torch.float32).encoder.cuda().eval()
    shape = {"wavlm-large": (wavlm.config.num_hidden_layers + 1, 2, wavlm.config.hidden_size),
             "whisper-small": (enc.config.encoder_layers + 1, 2, enc.config.d_model)}
    dirs = {m: OUT / m for m in shape}
    for d in dirs.values():
        d.mkdir(parents=True, exist_ok=True)

    def wavlm_block(wavs):
        """wavs: list of float32 arrays or None. Returns {index: [L, 2, D]}."""
        items = [(j, c) for j, w in enumerate(wavs) if w is not None for c in chunks_of(w)]
        accs = {j: Acc() for j, _ in items}

        def run(batch):
            arrs = [items[k][1] for k in batch]
            f = wfe(arrs, sampling_rate=16000, return_tensors="pt", padding=True, return_attention_mask=True)
            hs = wavlm(f.input_values.cuda(), attention_mask=f.attention_mask.cuda(), output_hidden_states=True).hidden_states
            L = wavlm._get_feat_extract_output_lengths(torch.tensor([len(x) for x in arrs])).tolist()
            for bi, k in enumerate(batch):
                accs[items[k][0]].add([h[bi, :int(L[bi])].float() for h in hs])
        batch = []
        for k in sorted(range(len(items)), key=lambda k: len(items[k][1])):
            if batch and (len(batch) >= a.wbatch or len(items[k][1]) * (len(batch) + 1) > a.budget):
                run(batch)
                batch = []
            batch.append(k)
        if batch:
            run(batch)
        return {j: acc.result() for j, acc in accs.items()}

    def whisper_block(wavs):
        ok = [j for j, w in enumerate(wavs) if w is not None]
        res = {}
        for i in range(0, len(ok), a.batch):
            js = ok[i:i + a.batch]
            x = sfe([wavs[j] for j in js], sampling_rate=16000, return_tensors="pt").input_features.cuda()
            hs = enc(x, output_hidden_states=True).hidden_states
            for bi, j in enumerate(js):
                n = max(1, min(1500, int(len(wavs[j]) / 16000 * 50)))
                acc = Acc()
                acc.add([h[bi, :n].float() for h in hs])
                res[j] = acc.result()
        return res
    runners = {"wavlm-large": wavlm_block, "whisper-small": whisper_block}

    def decode(row):
        try:
            return load_audio(row.audio_relpath, max_s=30)
        except Exception as ex:  # reported and stored as a NaN row, as in embed_full.py
            return ex

    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    man = man[(man.role != "excluded") & (man.has_audio == "true")]
    jobs = []  # (corpus, block start, n_total, rows, files, need)
    for corpus in a.only.split(","):
        d = man[man.corpus == corpus].reset_index(drop=True)
        for m in dirs:
            d[COLS].to_csv(dirs[m] / f"ids_{corpus}.csv", index=False)
        for b in range(0, len(d), BLOCK):
            rows = list(d.iloc[b:b + BLOCK].itertuples())
            files = {m: dirs[m] / f"{corpus}_{b // BLOCK:03d}.npy" for m in dirs}
            need = [m for m in dirs if not (files[m].exists() and np.load(files[m], mmap_mode="r").shape[0] == len(rows))]
            if need:
                jobs.append((corpus, b, len(d), rows, files, need))
    print("blocks to do:", len(jobs), flush=True)
    t0 = time.time()
    with torch.no_grad(), ThreadPoolExecutor(a.threads) as pool:
        nxt = [pool.submit(decode, r) for r in jobs[0][3]] if jobs else []
        for i, (corpus, b, n_total, rows, files, need) in enumerate(jobs):
            futs = nxt
            if i + 1 < len(jobs):  # decode the next block while the GPU works on this one
                nxt = [pool.submit(decode, r) for r in jobs[i + 1][3]]
            wavs = []
            for row, f in zip(rows, futs):
                w = f.result()
                if isinstance(w, Exception):
                    print("FAILED", row.sample_id, type(w).__name__, str(w)[:80], flush=True)
                    w = None
                wavs.append(w)
            for m in need:
                res = runners[m](wavs)
                arr = np.stack([res[j] if j in res else np.full(shape[m], np.nan, np.float32) for j in range(len(rows))])
                np.save(files[m], arr.astype(np.float16))
            print(corpus, f"block {b // BLOCK}", "+".join(need), f"{min(b + BLOCK, n_total)}/{n_total}",
                  round(time.time() - t0), "s", flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
