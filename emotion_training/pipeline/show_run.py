"""Print every corpus x pattern row of one or more train_v1 result files side by side (f1 / weighted f1 / valence f1).
Run (venv): emb/Scripts/python show_run.py full_v0r full_v1"""
import json
import sys

import pandas as pd

from bench_common import CACHE

frames = []
for name in sys.argv[1:]:
    r = json.loads((CACHE / "v1" / "results" / f"{name}.json").read_text())
    m = pd.DataFrame(r["mean"])
    d = m.set_index(["corpus", "pattern"])[[c for c in ("f1", "wf1", "val_f1") if c in m]]
    d.columns = [f"{name}:{c}" for c in d.columns]
    frames.append(d)
pd.set_option("display.width", 250)
print(pd.concat(frames, axis=1).round(3).to_string())
