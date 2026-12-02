"""Every run saves per-clip predictions; every metric, test, plot and map is computed from these files offline.

out_dir/preds/<run>/run.json                                  what the run is (kind, encoders, fusion, head, loss, ...)
out_dir/preds/<run>/s<seed>_f<fold>_<split>[__<variant>].npz   ids, y, corpus, group, probs, probs_cal, emb, gates
split: val | test | external (MELD).  variant: "" (full input) or a robustness condition (mods_at, miss_30, ...)."""
import json
import re

import numpy as np

PAT = re.compile(r"^s(\d+)_f(\d+)_(val|test|external)(?:__(.+))?\.npz$")


def run_dir(cfg, run):
    d = cfg["out"] / "preds" / run
    d.mkdir(parents=True, exist_ok=True)
    return d


def write_meta(cfg, run, meta):
    (run_dir(cfg, run) / "run.json").write_text(json.dumps(meta, indent=2, default=str), encoding="utf-8")


def save(cfg, run, seed, fold, split, rows, probs, probs_cal=None, emb=None, gates=None, variant=""):
    f = run_dir(cfg, run) / f"s{seed}_f{fold}_{split}{'__' + variant if variant else ''}.npz"
    extra = {}
    if probs_cal is not None:
        extra["probs_cal"] = np.asarray(probs_cal, np.float32)
    if emb is not None:
        extra["emb"] = np.asarray(emb, np.float16)
    if gates is not None:
        extra["gates"] = np.asarray(gates, np.float32)
    np.savez(f, ids=_text(rows["sample_id"]), y=rows["y"].to_numpy(np.int64), corpus=_text(rows["corpus"]),
             group=_text(rows["group"]), probs=np.asarray(probs, np.float32), **extra)


def _text(col):
    """Fixed-width unicode array. pandas 3's string columns turn into object arrays, which np.load refuses."""
    return np.array(col.astype(str).tolist(), dtype=str)


def runs(cfg):
    base = cfg["out"] / "preds"
    return sorted(p.name for p in base.iterdir() if (p / "run.json").exists()) if base.exists() else []


def meta(cfg, run):
    return json.loads((cfg["out"] / "preds" / run / "run.json").read_text(encoding="utf-8"))


def skip_done(cfg, run, want):
    """-> True when run.json exists with every expected fold written. run.json is written once, at the end of a
    successful command, so it is the marker of a finished run: rerunning while it is complete would just retrain."""
    path = cfg["out"] / "preds" / run / "run.json"
    try:
        m = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return False
    except json.JSONDecodeError:                # half-written by a kill during write: retrain and overwrite cleanly
        return False
    if set(m.get("folds", [])) >= set(want):
        print(f"{run}: already done, skipping")
        return True
    return False


def files(cfg, run):
    """-> list of (seed, fold, split, variant, path)."""
    out = []
    for p in sorted((cfg["out"] / "preds" / run).glob("*.npz")):
        m = PAT.match(p.name)
        if m:
            out.append((int(m.group(1)), int(m.group(2)), m.group(3), m.group(4) or "", p))
    return out


def load(path):
    try:
        z = np.load(path, allow_pickle=False)
        return {k: z[k] for k in z.files}
    except ValueError:                          # written before _text (object arrays): our own files, read as text
        z = np.load(path, allow_pickle=True)
        return {k: (z[k].astype(str) if z[k].dtype == object else z[k]) for k in z.files}


def averaged(cfg, run, split="test", variant=""):
    """Seed-averaged probabilities per clip (folds concatenated): the input for the significance tests and plots."""
    acc = {}
    for seed, fold, sp, var, p in files(cfg, run):
        if sp != split or var != variant:
            continue
        d = load(p)
        for i, sid in enumerate(d["ids"]):
            a = acc.setdefault(sid, {"y": int(d["y"][i]), "corpus": str(d["corpus"][i]), "group": str(d["group"][i]),
                                     "p": [], "pc": []})
            a["p"].append(d["probs"][i])
            if "probs_cal" in d:
                a["pc"].append(d["probs_cal"][i])
    if not acc:
        return None
    ids = sorted(acc)
    out = {"ids": np.array(ids), "y": np.array([acc[i]["y"] for i in ids]),
           "corpus": np.array([acc[i]["corpus"] for i in ids]), "group": np.array([acc[i]["group"] for i in ids]),
           "probs": np.stack([np.mean(acc[i]["p"], 0) for i in ids])}
    if all(acc[i]["pc"] for i in ids):
        out["probs_cal"] = np.stack([np.mean(acc[i]["pc"], 0) for i in ids])
    return out
