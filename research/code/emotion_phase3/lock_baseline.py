"""Step 1b: lock the single-encoder baseline, the control every omni model is compared with.

Scores each candidate in phase3.yaml from its prediction files (per seed and fold): val / test macro-F1, test UAR and
accuracy, MELD weighted- and macro-F1. Picks the best mean val macro-F1 (never test). Writes
results/phase3/baseline.json and baseline.md."""
import json

import numpy as np
from sklearn.metrics import balanced_accuracy_score, f1_score

from common3 import by_key, exists, fmt, load, md, write_md
import pandas as pd
import preds_io


def scores(cfg, run):
    out = {k: [] for k in ("val_f1", "test_f1", "test_uar", "test_acc", "meld_wf1", "meld_f1")}
    n = 0
    for split, keys in (("val", ("val_f1",)), ("test", ("test_f1", "test_uar", "test_acc")),
                        ("external", ("meld_wf1", "meld_f1"))):
        for _, p in sorted(by_key(cfg, run, split).items()):
            d = preds_io.load(p)
            y, yh = d["y"], d["probs"].argmax(1)
            if split == "val":
                out["val_f1"].append(f1_score(y, yh, average="macro", zero_division=0))
            elif split == "test":
                out["test_f1"].append(f1_score(y, yh, average="macro", zero_division=0))
                out["test_uar"].append(balanced_accuracy_score(y, yh))
                out["test_acc"].append(float((y == yh).mean()))
                n += 1
            else:
                out["meld_wf1"].append(f1_score(y, yh, average="weighted", zero_division=0))
                out["meld_f1"].append(f1_score(y, yh, average="macro", zero_division=0))
    return out, n


def main():
    cfg = load()
    rows, raw = [], {}
    for run in cfg["p3"]["baseline"]["candidates"]:
        if not exists(cfg, run):
            print(f"{run}: not found, skipped")
            continue
        s, n = scores(cfg, run)
        raw[run] = s
        rows.append({"run": run, "seed×fold": n, "val macro-F1": fmt(s["val_f1"]), "test macro-F1": fmt(s["test_f1"]),
                     "test UAR": fmt(s["test_uar"]), "test acc": fmt(s["test_acc"]),
                     "MELD weighted-F1": fmt(s["meld_wf1"]), "MELD macro-F1": fmt(s["meld_f1"])})
    if not raw:
        raise SystemExit("no candidate run found")
    best = max(raw, key=lambda r: np.mean(raw[r]["val_f1"]) if raw[r]["val_f1"] else -1)
    meta = preds_io.meta(cfg, best)
    card = {"run": best, "chosen_on": "mean val macro-F1", "sources": meta.get("sources"),
            "encoders": meta.get("encoders"), "fusion": meta.get("fusion"), "head": meta.get("head"),
            "loss": meta.get("loss"), "weights": meta.get("weights"),
            **{k: {"mean": float(np.mean(v)), "std": float(np.std(v)), "n": len(v)} for k, v in raw[best].items() if v}}
    (cfg["r3"] / "baseline.json").write_text(json.dumps(card, indent=2), encoding="utf-8")
    note = (f"**Locked baseline: `{best}`** (highest mean val macro-F1). This is the control for the omni-model phases: "
            "same folds, same clips, same MELD test. Runs with fewer seed×fold pairs have wider uncertainty.")
    write_md(cfg, "baseline.md", "Phase 3.1 Locked single-encoder baseline", [md(pd.DataFrame(rows)), note])


if __name__ == "__main__":
    main()
