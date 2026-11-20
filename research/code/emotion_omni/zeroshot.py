"""Phase 4.1: zero-shot Qwen2.5-Omni on every clip, saved as an ordinary run so Phase 1 / 3 tools score it.

  python zeroshot.py                 audio + video + text (mode avt), all clips + MELD
  python zeroshot.py --mode a        audio only   (also: v, t, av, at, vt) -> the modality-neglect test
  python zeroshot.py --limit 50      first 50 clips only (timing check), nothing assembled

Stage 1 scores each clip once (the model is not trained, so one score serves every fold) and caches it in
out_dir/omni/zs_<mode>/shard_*.npz, so a crash or a stop loses at most one shard: rerun to resume.
Stage 2 writes preds/omni-q25o7b-zs-<mode>/s0_f<k>_{val,test,external}.npz for every Phase 1 fold, with probs (raw)
and probs_cal (temperature fitted on that fold's val set), like every other run. MELD is flagged as possibly seen in
Qwen's training (contaminated_on), so Phase 1's evaluate.py keeps it out of the clean tables."""
import argparse
import json
import time

import numpy as np

from omni_common import P1, build, phase1_parts, class_probs, clip_inputs, keep_mods, label_token_ids, load_cfg, load_model
import preds_io                                                     # Phase 1

SHARD = 200


def fit_temp(P, y):
    Ts = np.exp(np.linspace(np.log(0.1), np.log(10), 300))
    logp = np.log(np.clip(P, 1e-12, 1))

    def nll(t):
        z = logp / t
        z = z - z.max(1, keepdims=True)
        q = np.exp(z) / np.exp(z).sum(1, keepdims=True)
        return -np.log(q[np.arange(len(y)), y] + 1e-12).mean()
    return float(Ts[int(np.argmin([nll(t) for t in Ts]))])


def temp(P, T):
    z = np.log(np.clip(P, 1e-12, 1)) / T
    z = np.exp(z - z.max(1, keepdims=True))
    return z / z.sum(1, keepdims=True)


def cached(d):
    ids, P, mass = [], [], []
    for f in sorted(d.glob("shard_*.npz")):
        z = np.load(f)
        ids += z["ids"].astype(str).tolist()
        P.append(z["probs"])
        mass.append(z["mass"])
    return ids, (np.concatenate(P) if P else np.zeros((0, 7))), (np.concatenate(mass) if mass else np.zeros(0))


def score(cfg, df, mode, d, limit):
    import torch
    done = set(cached(d)[0])
    todo = df[~df["sample_id"].astype(str).isin(done)]
    if limit:
        todo = todo.sample(min(limit, len(todo)), random_state=0)          # mixed corpora for the timing check
    print(f"mode {mode}: {len(done)} clips cached, {len(todo)} to score", flush=True)
    if todo.empty:
        return
    model, proc = load_model(cfg)
    seqs = label_token_ids(proc, cfg["classes"])
    buf = {"ids": [], "probs": [], "mass": []}
    n_shard = len(list(d.glob("shard_*.npz")))
    t0, n = time.time(), 0

    def flush():
        nonlocal n_shard
        if buf["ids"]:
            np.savez(d / f"shard_{n_shard:05d}.npz", ids=np.array(buf["ids"]), probs=np.array(buf["probs"], np.float32),
                     mass=np.array(buf["mass"], np.float32))
            n_shard += 1
            for v in buf.values():
                v.clear()

    for _, r in todo.iterrows():
        x = keep_mods(clip_inputs(r, cfg, mode), mode)
        if all(v is None for v in x.values()):
            continue                                                # clip has none of this mode's modalities
        try:
            p, mass = class_probs(model, build(proc, cfg, x), seqs)
        except torch.cuda.OutOfMemoryError:
            torch.cuda.empty_cache()
            print("  OOM, skipped:", r["sample_id"], flush=True)
            continue
        except Exception as e:                                      # noqa: BLE001
            print("  failed:", r["sample_id"], repr(e)[:150], flush=True)
            continue
        buf["ids"].append(str(r["sample_id"]))
        buf["probs"].append(p)
        buf["mass"].append(mass)
        n += 1
        if len(buf["ids"]) >= SHARD:
            flush()
            el = time.time() - t0
            print(f"  {n} scored, {el / n:.2f} s/clip, about {(len(todo) - n) * el / n / 3600:.1f} h left", flush=True)
    flush()
    print(f"mode {mode}: scored {n} clips in {(time.time() - t0) / 3600:.2f} h", flush=True)


def assemble(cfg, df, mode, d):
    ids, P, mass = cached(d)
    pos = {s: i for i, s in enumerate(ids)}
    run = f"omni-q25o7b-zs-{mode}"
    p1 = phase1_parts(cfg)                                          # the exact Phase 1 folds
    folds = sorted(p1)
    sid = df["sample_id"].astype(str)
    for f in folds:
        parts = {}
        for split in ("val", "test", "external"):
            rows = df[sid.isin(p1[f].get(split, set())) & sid.isin(pos)]
            parts[split] = (rows, P[[pos[s] for s in rows["sample_id"].astype(str)]])
        T = fit_temp(parts["val"][1], parts["val"][0]["y"].to_numpy())
        for split, (rows, p) in parts.items():
            if len(rows):
                preds_io.save(cfg, run, 0, f, split, rows, p, temp(p, T))
        print(f"fold {f}: val {len(parts['val'][0])} test {len(parts['test'][0])} MELD {len(parts['external'][0])}, T={T:.2f}")
    mods = [m for m, ch in (("audio", "a"), ("video", "v"), ("text", "t")) if ch in mode]
    preds_io.write_meta(cfg, run, {
        "run": run, "kind": "fusion" if len(mods) > 1 else "unimodal", "extra": "omni_zeroshot", "modalities": mods,
        "encoders": {m: "qwen2.5-omni-7b" for m in mods}, "set": None, "fusion": "omni", "head": "prompt",
        "loss": "none", "loco": None, "train_frac": 0, "split_mode": cfg["split"]["mode"], "folds": folds,
        "contaminated_on": ["meld"], "prompt": cfg["om"]["prompt"], "input": cfg["om"]["input"],
        "mean_format_mass": float(mass.mean()) if len(mass) else None})
    print(f"{run} -> {preds_io.run_dir(cfg, run)}  (mean probability on the 7 class words: {mass.mean():.2f})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", default="avt", choices=["avt", "av", "at", "vt", "a", "v", "t"])
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load_cfg()
    df = P1.table(cfg)
    d = cfg["out"] / "omni" / f"zs_{a.mode}"
    d.mkdir(parents=True, exist_ok=True)
    (d / "settings.json").write_text(json.dumps({"model": cfg["om"]["model"], "input": cfg["om"]["input"],
                                                 "prompt": cfg["om"]["prompt"]}, indent=2), encoding="utf-8")
    score(cfg, df, a.mode, d, a.limit)
    if not a.limit:
        assemble(cfg, df, a.mode, d)


if __name__ == "__main__":
    main()
