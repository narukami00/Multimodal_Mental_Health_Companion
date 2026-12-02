"""Shared helpers for the encoder benchmark (same clip selection and audio loading for every model).

Selection comes from the FROZEN release manifest (emotion v1.0.0). Identical to embed_layers.py so results are
directly comparable with the EmbeddingGemma 2 probe: 6 classes, CREMA-D (300/class), RAVDESS (all non-calm),
MOSEI train_pool/reserve (300/class), random_state=0.
"""
import os
import subprocess
from pathlib import Path

import numpy as np
import pandas as pd


def setting(key):
    """A machine path: the environment variable, else the same key in the repo's emotion_server/local.env
    (KEY=VALUE lines; see emotion_server/local.env.example and emotion_training/README.md)."""
    if os.environ.get(key):
        return os.environ[key]
    env = Path(__file__).resolve().parents[2] / "emotion_server" / "local.env"
    if env.is_file():
        for line in env.read_text(encoding="utf-8").splitlines():
            k, _, v = line.partition("=")
            if k.strip() == key and v.strip():
                return v.strip()
    raise SystemExit(f"{key} is not set: add it to emotion_server/local.env or the environment (emotion_training/README.md)")


ROOT = Path(setting("SOLACE_DATASET_DIR"))  # corpora, frozen manifests (release/emotion/vX), build outputs
CACHE = Path(setting("SOLACE_FEATURE_CACHE"))  # extracted features, results, trained runs, logs
MODELS = Path(setting("SOLACE_EMOTION_MODELS_DIR"))  # frozen encoders + face models (same folder the service uses)
MAX_S = 10
CLASSES6 = ["angry", "disgust", "fear", "happy", "neutral", "sad"]
MANIFEST = ROOT / "release/emotion/v1.0.0/manifest.csv"


def manifest():
    return pd.read_csv(MANIFEST, dtype=str, keep_default_na=False)


def select(man, corpus, per_class=300, need="has_audio"):
    d = man[(man.corpus == corpus) & (man.role.isin(["train_pool", "reserve"])) & (man[need] == "true")]
    d = d[d.emo_label.isin(CLASSES6)]
    if corpus == "ravdess":
        return d[d.emo_label_raw != "calm"].reset_index(drop=True)
    parts = [g.sample(min(per_class, len(g)), random_state=0) for _, g in d.groupby("emo_label")]
    return pd.concat(parts).reset_index(drop=True)


def load_audio(relpath, max_s=MAX_S):
    p = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(ROOT / relpath), "-t", str(max_s), "-ac", "1",
                        "-ar", "16000", "-f", "f32le", "pipe:1"], capture_output=True)
    a = np.frombuffer(p.stdout, dtype="<f4").copy()
    if a.size < 1600:
        raise ValueError("audio too short")
    return a
