"""Shared helpers for the extras. Imports the Phase 1 code from upgrades.yaml `phase1_dir` (nothing in it is changed).

load() -> cfg: Phase 1's config (EMOTION_CONFIG or its config.yaml) with this folder's upgrades.yaml under cfg["up"].
Every script here writes into Phase 1's out_dir, so Phase 1's evaluate.py / plots.py / stats.py see the new runs."""
import contextlib
import hashlib
import os
import sys
from pathlib import Path

import numpy as np
import yaml

HERE = Path(__file__).parent


def _up_cfg():
    path = os.environ.get("UPGRADES_CONFIG") or HERE / "upgrades.yaml"
    up = yaml.safe_load(open(path, encoding="utf-8"))
    p1 = Path(up["phase1_dir"])
    up["phase1_dir"] = str(p1 if p1.is_absolute() else (HERE / p1).resolve())
    return up


UP = _up_cfg()
if UP["phase1_dir"] not in sys.path:
    sys.path.insert(0, UP["phase1_dir"])
if not (Path(UP["phase1_dir"]) / "data.py").exists():
    raise SystemExit(f"Phase 1 code not found in {UP['phase1_dir']}: set phase1_dir in upgrades.yaml")

import data  # noqa: E402  (Phase 1)


def load(limit=0):
    cfg = data.load_cfg()
    cfg["up"] = UP
    if limit:
        cfg["out"] = cfg["out"] / "smoke"
    return cfg


def rng_for(*keys):
    """Deterministic generator per clip and condition (same noise on every rerun, different per clip)."""
    h = hashlib.md5("|".join(map(str, keys)).encode()).hexdigest()
    return np.random.default_rng(int(h[:16], 16))


@contextlib.contextmanager
def patched(module, **attrs):
    """Temporarily replace module-level names (e.g. encoders.load_audio) so a Phase 1 encoder reads perturbed input."""
    old = {k: getattr(module, k) for k in attrs}
    for k, v in attrs.items():
        setattr(module, k, v)
    try:
        yield
    finally:
        for k, v in old.items():
            setattr(module, k, v)


def manifest_all(cfg):
    """Every manifest row, before any filtering (dialogue context needs unlabelled and excluded turns too)."""
    import pandas as pd
    return pd.concat([pd.read_csv(data.resolve(cfg, m), low_memory=False) for m in cfg["manifests"]], ignore_index=True)


def checkpoints(cfg, run, prefix=""):
    """-> sorted list of (seed, fold, path) of a run's saved models."""
    import re
    out = []
    for p in sorted((cfg["out"] / "models" / run).glob(f"{prefix}s*_f*.pt")):
        m = re.match(rf"^{prefix}s(\d+)_f(\d+)\.pt$", p.name)
        if m:
            out.append((int(m.group(1)), int(m.group(2)), p))
    return out


def load_head(cfg, path, device):
    """A Phase 1 head / fusion model from models/<run>/s<seed>_f<fold>.pt -> (model, temperature, checkpoint)."""
    import torch
    from models import EmotionModel
    ck = torch.load(path, map_location=device, weights_only=False)
    model = EmotionModel(ck["spec"], len(cfg["classes"]), ck["fusion"], ck["head"], cfg).to(device)
    model.load_state_dict(ck["state"])
    return model.eval(), float(ck["T"]), ck


def split_name(name):
    """'roberta_large@ctx3' -> ('roberta_large', 'ctx3'); 'wavlm_large' -> ('wavlm_large', '')."""
    base, _, tag = name.partition("@")
    return base, tag
