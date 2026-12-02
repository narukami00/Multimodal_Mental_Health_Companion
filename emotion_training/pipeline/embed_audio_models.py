"""Layer-wise mean-pooled audio features for standard speech encoders (benchmark against EmbeddingGemma 2).

Models: WavLM (base-plus, large), wav2vec2-base, HuBERT-base, Whisper encoders (base, small).
Per clip: mean over time of every hidden state (embedding output + each transformer layer) -> [L+1, D].
Whisper pools only over frames that cover real audio (30 s padding is ignored).
Run (venv): emb/Scripts/python embed_audio_models.py [--models wavlm-base-plus,hubert-base-ls960] [--only cremad,ravdess,mosei]
Output: probe_cache/<model>/<corpus>_H.npy (float16) + <corpus>_ids.csv
"""
import argparse
import time

import numpy as np
import pandas as pd
import torch
from transformers import AutoFeatureExtractor, AutoModel, WhisperFeatureExtractor, WhisperModel

from bench_common import CACHE, MODELS, load_audio, manifest, select

ALL = ["wavlm-base-plus", "hubert-base-ls960", "wav2vec2-base", "whisper-base", "whisper-small", "wavlm-large"]


def build(name):
    path = str(MODELS / name)
    if name.startswith("whisper"):
        fe = WhisperFeatureExtractor.from_pretrained(path)
        enc = WhisperModel.from_pretrained(path, torch_dtype=torch.float32).encoder.cuda().eval()

        def run(wav):
            x = fe(wav, sampling_rate=16000, return_tensors="pt").input_features.cuda()
            hs = enc(x, output_hidden_states=True).hidden_states
            n = max(1, min(1500, int(len(wav) / 16000 * 50)))
            return torch.stack([h[0, :n].mean(0) for h in hs])
        return run
    fe = AutoFeatureExtractor.from_pretrained(path)
    model = AutoModel.from_pretrained(path, torch_dtype=torch.float32).cuda().eval()

    def run(wav):
        x = fe(wav, sampling_rate=16000, return_tensors="pt").input_values.cuda()
        hs = model(x, output_hidden_states=True).hidden_states
        return torch.stack([h[0].mean(0) for h in hs])
    return run


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", default=",".join(ALL))
    ap.add_argument("--only", default="cremad,ravdess,mosei")
    ap.add_argument("--per-class", type=int, default=300)
    a = ap.parse_args()
    man = manifest()
    sel = {c: select(man, c, a.per_class) for c in a.only.split(",")}
    for name in a.models.split(","):
        out = CACHE / name
        out.mkdir(parents=True, exist_ok=True)
        todo = [c for c in sel if not (out / f"{c}_H.npy").exists()]
        if not todo:
            print("skip", name, flush=True)
            continue
        run = build(name)
        with torch.no_grad():
            for c in todo:
                d = sel[c]
                H, keep, t = [], [], time.time()
                for i, r in d.iterrows():
                    try:
                        H.append(run(load_audio(r.audio_relpath)).float().cpu().numpy())
                        keep.append(i)
                    except Exception as e:
                        print("skip clip", r.sample_id, type(e).__name__, str(e)[:80], flush=True)
                    if i % 600 == 0:
                        print(name, c, i, round(time.time() - t), "s", flush=True)
                np.save(out / f"{c}_H.npy", np.stack(H).astype(np.float16))
                d.loc[keep, ["sample_id", "emo_label", "split", "group_id"]].to_csv(out / f"{c}_ids.csv", index=False)
                print("saved", name, c, len(keep), "layers x dim", H[0].shape, flush=True)
        del run
        torch.cuda.empty_cache()
    print("done", flush=True)


if __name__ == "__main__":
    main()
