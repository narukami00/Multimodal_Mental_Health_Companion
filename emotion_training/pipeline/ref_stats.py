"""Raw per-corpus feature statistics (mean, std) for deployment-time normalisation.

Training normalised every feature per corpus with the mean/std of that corpus' TRAIN rows (fusion_data.normalise: std + 1e-5; if
a corpus has < 50 train rows, all its rows).  The fused_cache keeps only the normalised result, so a live pipeline cannot invert
it.  This script recomputes the statistics from the RAW features, in the exact flattened order the fusion heads expect:
  wavlm   : layers {12,16,19} x (mean,std) x 1024  -> 6144      whisper : layers {7,9,12} x (mean,std) x 768 -> 4608
  text    : layers {16,18,21} x (mean,std) x 512   -> 3072      face    : 1400 (B0 logits mean+std, blendshapes mean+std, emb mean)
Corpora: wavlm/whisper: mosei, cremad, ravdess, iemocap; text: mosei, iemocap; face: all four (clips without a usable face ignored).
Output: probe_cache/service/ref_stats.npz  keys <modality>_<corpus>_mu / _sd (float32).   Run (venv): emb/Scripts/python ref_stats.py
(face_matrix needs mediapipe-free code only: it just reads the cached npz files.)
"""
import numpy as np

from bench_common import CACHE
from fusion3 import face_matrix
from fusion_data import load_model
from fusion_train import AUDIO_C, BANDS

OUT = CACHE / "service"
TEXT_C = ["mosei", "iemocap"]


def stats(meta, X):
    """per-corpus (mu, sd) exactly as fusion_data.normalise computes them."""
    out = {}
    for c in meta.corpus.unique():
        idx = (meta.corpus == c).values
        ref = idx & (meta.split == "train").values
        if ref.sum() < 50:
            ref = idx
        out[c] = (np.nanmean(X[ref], axis=0), np.nanstd(X[ref], axis=0) + 1e-5)
    return out


def main():
    OUT.mkdir(exist_ok=True)
    res = {}
    for name, model, corp in (("wavlm", "wavlm-large", AUDIO_C), ("whisper", "whisper-small", AUDIO_C), ("text", "egemma-text", TEXT_C)):
        meta, X = load_model(model, corp, BANDS[model])
        X = X.reshape(len(meta), -1)
        for c, (mu, sd) in stats(meta, X).items():
            res[f"{name}_{c}_mu"], res[f"{name}_{c}_sd"] = mu.astype(np.float32), sd.astype(np.float32)
        print(name, X.shape, flush=True)
    meta, _ = load_model("whisper-small", AUDIO_C, [0])  # same row order as fused_cache meta (audio models share ids)
    XV, hV = face_matrix(meta)
    for c, (mu, sd) in stats(meta, XV).items():
        res[f"face_{c}_mu"], res[f"face_{c}_sd"] = mu.astype(np.float32), sd.astype(np.float32)
    print("face", XV.shape, "present", float(hV.mean()), flush=True)
    np.savez(OUT / "ref_stats.npz", **res)
    print("saved", len(res), "arrays", flush=True)


if __name__ == "__main__":
    main()
