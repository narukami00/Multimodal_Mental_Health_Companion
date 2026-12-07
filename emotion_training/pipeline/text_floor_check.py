"""Re-apply cue.py's decision rule to the recorded TEST probe with different text-only floors (coverage vs precision).
Rule: strength = max(P(neg), P(pos)); neutral-dominant -> 'even'; strength < floor -> Unsure; else the sign.
(The EMA disagreement check does not apply: every probe turn is a fresh session.)  Run: emb/Scripts/python text_floor_check.py"""
import json
import zlib

import numpy as np
import pandas as pd

from bench_common import CACHE

df = pd.DataFrame(json.loads((CACHE / "logs" / "probe_unsure.json").read_text()))
df = df[df.lv.notna()]
df["half"] = ["A" if zlib.crc32(str(p).encode()) % 2 == 0 else "B" for p in df.person]


def decide(lv, floor):
    s = max(lv["negative"], lv["positive"])
    if lv["neutral"] >= s:
        return "neutral"
    if s < floor:
        return None
    return "positive" if lv["positive"] > lv["negative"] else "negative"


rows = []
for path, g in df.groupby("path"):
    for floor in (0.35, 0.40, 0.45, 0.50, 0.55):
        d = g.lv.map(lambda lv: decide(lv, floor))
        for half in ("all", "B"):
            m = (g.half == "B") if half == "B" else np.ones(len(g), bool)
            com = d[m].notna()
            rows.append(dict(path=path, floor=floor, half=half, coverage=round(com.mean(), 3),
                             precision=round((d[m][com] == g.vlab[m][com]).mean(), 3)))
print(pd.DataFrame(rows).pivot_table(index=["path", "floor"], columns="half", values=["coverage", "precision"]).to_string())
