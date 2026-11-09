"""Re-predict a finished run with one modality's features swapped (trained on clean input, tested on changed input).
No training: the run's saved models (models/<run>/s<seed>_f<fold>.pt) are reused for every seed and fold.

  python swap_eval.py --run fus-generic-gated-mlp-ce --perturb
        every noise / occlusion condition extracted for the run's audio / video encoders (extract_plus.py --perturb)
        -> test predictions with variant white_snr10, babble_snr0, occl_upper, ...
  python swap_eval.py --run fus-generic-gated-mlp-ce --swap video=clip_b16@asd --split external --variant asd
        MELD with active-speaker faces instead of the largest face
  python swap_eval.py --run uni-text-roberta_large-mlp-ce --swap text=roberta_large@asr --variant asr
        trained on gold transcripts, tested on Whisper transcripts

Predictions go into the run's own folder as variants (preds/<run>/s<seed>_f<fold>_<split>__<variant>.npz), so Phase 1's
evaluate.py scores them (metrics_long.csv / summary.csv, robustness table) and report_extras.py compares them.
Clips whose swapped features failed to extract keep their clean features; their number is printed and stored."""
import argparse
import json

import numpy as np

from common import checkpoints, load, load_head, split_name                          # first: puts Phase 1's folder on sys.path
import preds_io                                              # Phase 1
from data import assign_splits, smoke, table
from encoders_plus import perturb_names
from extract import feat_dir, load_features
from features import assemble
from train import DEV, predict


def swaps_from_args(a, meta, cfg):
    out = []
    for s in a.swap or []:
        m, _, name = s.partition("=")
        out.append((m, name, a.variant or split_name(name)[1]))
    if a.perturb:
        enc = meta["encoders"]
        for name in perturb_names(cfg, enc.get("audio"), enc.get("video")):
            if (feat_dir(cfg, name) / "meta.json").exists():
                out.append(("audio" if name.startswith(f"{enc.get('audio')}@") else "video", name, split_name(name)[1]))
            else:
                print(f"skip {name}: not extracted (python extract_plus.py --perturb)")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--swap", nargs="*", help="modality=feature_name, e.g. video=clip_b16@asd")
    ap.add_argument("--perturb", action="store_true")
    ap.add_argument("--split", default="test", choices=["test", "external", "val"])
    ap.add_argument("--variant", help="name of the prediction variant (default: the feature name's @tag)")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    meta = preds_io.meta(cfg, a.run)
    swaps = swaps_from_args(a, meta, cfg)
    if not swaps:
        raise SystemExit("nothing to swap: give --swap modality=feature or --perturb")
    cks = checkpoints(cfg, a.run)
    if not cks:
        raise SystemExit(f"no saved models in {cfg['out'] / 'models' / a.run}")
    base = smoke(table(cfg), a.limit)
    encs = meta["encoders"]
    X, Mk, P, spec, _ = assemble(cfg, base, encs)
    mods = list(spec)
    usable = P.any(1)
    pos = {s: i for i, s in enumerate(base["sample_id"].astype(str))}
    record = meta.get("swap_variants", {})
    for mod, name, variant in swaps:
        if mod not in mods:
            raise SystemExit(f"{a.run} has no {mod} input ({mods})")
        j = mods.index(mod)
        ids, F, M, fm = load_features(cfg, name)
        if F.shape[1:] != X[mod].shape[1:]:
            raise SystemExit(f"{name} has shape {F.shape[1:]}, the run's {encs[mod]} features {X[mod].shape[1:]}")
        rows = np.array([pos.get(str(i), -1) for i in ids])
        keep = rows >= 0
        rows, F, M = rows[keep], F[keep], M[keep]
        ok = M.any(1) | ~Mk[mod][rows].any(1)            # a swap that would leave no valid slot keeps the clean input
        rows, F, M = rows[ok], F[ok], M[ok]
        old = X[mod][rows].copy(), Mk[mod][rows].copy(), P[rows, j].copy()
        X[mod][rows], Mk[mod][rows] = F, M
        P[rows, j] = M.any(1) & base[f"has_{mod}"].to_numpy()[rows]
        swapped = np.zeros(len(base), bool)
        swapped[rows] = True
        miss = []
        for seed, fold, path in cks:
            df = assign_splits(base, cfg, fold, meta.get("loco"))
            idx = np.flatnonzero((df["part"].to_numpy() == a.split) & usable)
            if not len(idx):
                continue
            model, T, _ = load_head(cfg, path, DEV)
            lg, z, g = predict(model, X, Mk, P, idx)
            preds_io.save(cfg, a.run, seed, fold, a.split, df.iloc[idx], lg.softmax(-1), (lg / T).softmax(-1), z, g,
                          variant=variant)
            miss.append(int((~swapped[idx] & P[idx, j]).sum()))
        X[mod][rows], Mk[mod][rows], P[rows, j] = old
        record[variant] = {"modality": mod, "features": name, "split": a.split, "clips_without_swapped_features": max(miss or [0])}
        print(f"{a.run} [{variant}] {mod} -> {name}: {len(cks)} models, {a.split}; "
              f"clips without swapped features (kept clean): {max(miss or [0])}")
    meta["swap_variants"] = record
    preds_io.write_meta(cfg, a.run, meta)


if __name__ == "__main__":
    main()
