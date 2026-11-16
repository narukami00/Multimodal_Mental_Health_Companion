"""Shared helpers for Phase 3. Imports Phase 1 through Phase 2's common.py (nothing in either is changed).

load() -> cfg: Phase 1's config, Phase 2's upgrades.yaml under cfg["up"], phase3.yaml under cfg["p3"];
cfg["r3"] = out_dir/results/phase3 and cfg["f3"] = out_dir/figures/phase3 (created)."""
import os
import sys
from pathlib import Path

import numpy as np
import yaml

HERE = Path(__file__).parent
P3 = yaml.safe_load(open(os.environ.get("PHASE3_CONFIG") or HERE / "phase3.yaml", encoding="utf-8"))
_UPD = Path(P3["upgrades_dir"])
UPD = _UPD if _UPD.is_absolute() else (HERE / _UPD).resolve()
if str(UPD) not in sys.path:
    sys.path.insert(0, str(UPD))
if not (UPD / "common.py").exists():
    raise SystemExit(f"Phase 2 code not found in {UPD}: set upgrades_dir in phase3.yaml")

from common import UP, load as _load  # noqa: E402  (Phase 2; puts Phase 1 on sys.path)
import preds_io  # noqa: E402,F401  (Phase 1)


def load():
    cfg = _load(0)
    cfg["p3"] = P3
    cfg["r3"] = cfg["out"] / "results" / "phase3"
    cfg["f3"] = cfg["out"] / "figures" / "phase3"
    cfg["r3"].mkdir(parents=True, exist_ok=True)
    cfg["f3"].mkdir(parents=True, exist_ok=True)
    return cfg


def exists(cfg, run):
    return (cfg["out"] / "preds" / run / "run.json").exists()


def by_key(cfg, run, split, variant=""):
    """-> {(seed, fold): path} of one run's prediction files for a split and variant."""
    return {(s, f): p for s, f, sp, v, p in preds_io.files(cfg, run) if sp == split and v == variant}


def ms(x):
    x = np.asarray([v for v in x if v is not None and not np.isnan(v)], float)
    return (float(x.mean()), float(x.std())) if len(x) else (np.nan, np.nan)


def fmt(x, nd=3):
    m, s = ms(x)
    return "" if np.isnan(m) else (f"{m:.{nd}f} ± {s:.{nd}f}" if len(x) > 1 else f"{m:.{nd}f}")


def md(df):
    """DataFrame -> markdown table (no tabulate dependency)."""
    cols = list(df.columns)
    out = ["| " + " | ".join(map(str, cols)) + " |", "|" + "---|" * len(cols)]
    for _, r in df.iterrows():
        out.append("| " + " | ".join("" if (isinstance(v, float) and np.isnan(v)) else
                                     (f"{v:.3f}" if isinstance(v, float) else str(v)) for v in r) + " |")
    return "\n".join(out)


def write_md(cfg, name, title, parts):
    path = cfg["r3"] / name
    path.write_text(f"# {title}\n\n" + "\n\n".join(parts) + "\n", encoding="utf-8")
    print(f"-> {path}")
    return path
