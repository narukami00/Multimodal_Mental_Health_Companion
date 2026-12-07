"""Analyse probe_unsure.json: the current cue rule vs a precision-targeted rule.

Current rule (emotion_server/cue.py): strength = max(P(neg), P(pos)); 'Unsure' when P(neutral) < strength < floor
(0.45 voice/AT, 0.55 text-only) - committed moods are low/tense (negative), upbeat/calm (positive) or 'even' (neutral).
Proposed rule: commit to argmax(P(neg), P(neu), P(pos)) when that probability >= tau[path], else Unsure; tau per path is the
smallest value whose committed answers reach the target precision on these held-out VAL turns (fresh sessions).
Precision = committed valence (neg / neutral / pos) equals the corpus label.  Coverage = share of turns not Unsure.
Run (venv): emb/Scripts/python analyse_unsure.py [--target 0.7]
"""
import argparse
import json

import numpy as np
import pandas as pd

from bench_common import CACHE

NEG = {"low or tired", "tense or upset"}
POS = {"upbeat", "calm or content"}
NEU = {"even", "neutral"}


def mood_valence(m):
    return "negative" if m in NEG else "positive" if m in POS else "neutral" if m in NEU else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", type=float, default=0.7)
    a = ap.parse_args()
    df = pd.DataFrame(json.loads((CACHE / "logs" / "probe_unsure.json").read_text()))
    df = df[df.lv.notna()].copy()
    P = np.array([[r["negative"], r["neutral"], r["positive"]] for r in df.lv])
    names = np.array(["negative", "neutral", "positive"])
    df["pmax"], df["parg"] = P.max(1), names[P.argmax(1)]
    df["cur"] = df.mood.map(mood_valence)
    out = {"target": a.target, "current": {}, "proposed": {}}
    print("CURRENT RULE (what the app shows today, fresh session)")
    for (path, corpus), g in df.groupby(["path", "corpus"]):
        com = g.cur.notna()
        prec = float((g.cur[com] == g.vlab[com]).mean()) if com.any() else float("nan")
        out["current"][f"{path}_{corpus}"] = dict(n=len(g), unsure=float(1 - com.mean()), precision=prec,
                                                 committed=g.cur[com].value_counts().to_dict())
        print(f"  {path:5s} {corpus:8s} n={len(g):4d} unsure={1 - com.mean():.2f} precision_when_committed={prec:.2f} "
              f"committed={g.cur[com].value_counts().to_dict()}")
    # tune on half of the speakers (A), report on the other half (B): no number grades itself
    import zlib
    df["half"] = ["A" if zlib.crc32(str(p).encode()) % 2 == 0 else "B" for p in df.person]
    print(f"\nPROPOSED RULE (argmax; tau per path tuned on speaker half A for precision >= {a.target}; reported on half B)")
    for path, g in df.groupby("path"):
        ga, gb = g[g.half == "A"], g[g.half == "B"]
        best = None
        for tau in np.arange(0.34, 0.90, 0.005):
            com = ga.pmax >= tau
            if com.sum() < 50:
                break
            if (ga.parg[com] == ga.vlab[com]).mean() >= a.target:
                best = float(tau)
                break
        out["proposed"][path] = best
        if best is None:
            print(f"  {path:5s} no threshold reaches {a.target} on half A")
            continue
        com_b = gb.pmax >= best
        cur_b = gb.cur.notna()
        print(f"  {path:5s} tau={best:.3f} | half B proposed: coverage={com_b.mean():.2f} "
              f"precision={(gb.parg[com_b] == gb.vlab[com_b]).mean():.2f} | half B current rule: coverage={cur_b.mean():.2f} "
              f"precision={(gb.cur[cur_b] == gb.vlab[cur_b]).mean():.2f}")
        for c, gc in gb.groupby("corpus"):
            com = gc.pmax >= best
            cur = gc.cur.notna()
            print(f"        {c:8s} proposed coverage={com.mean():.2f} precision={(gc.parg[com] == gc.vlab[com]).mean():.2f} | "
                  f"current coverage={cur.mean():.2f} precision={(gc.cur[cur] == gc.vlab[cur]).mean():.2f}")
    print("\nalways answering (argmax, no abstention), all test turns:")
    for (path, c), g in df.groupby(["path", "corpus"]):
        print(f"  {path:5s} {c:8s} accuracy={(g.parg == g.vlab).mean():.2f}  label share={g.vlab.value_counts(normalize=True).round(2).to_dict()}")
    print("\nprobability spread: quantiles of max valence probability per path")
    print(df.groupby("path").pmax.quantile([0.1, 0.25, 0.5, 0.75, 0.9]).unstack().round(3).to_string())
    (CACHE / "logs" / "analyse_unsure.json").write_text(json.dumps(out, indent=1, default=float))


if __name__ == "__main__":
    main()
