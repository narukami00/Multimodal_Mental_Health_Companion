"""Extract features for the new encoder names (encoders_plus.py) with Phase 1's extract.py (same shards, resume,
errors.csv and meta.json; output out_dir/features/<name>).

  python extract_plus.py --encoder roberta_large@ctx0 roberta_large@ctx3
  python extract_plus.py --encoder roberta_large@asr maedfer_b
  python extract_plus.py --perturb                      every noise / occlusion condition for the winning audio and
                                                        video encoders (upgrades.yaml winners, perturb)
  python extract_plus.py --encoder clip_b16@asd         MELD clips only
  add --limit 5 for the smoke test (out_dir/smoke)

Which clips: test-time perturbations only the cross-validation clips (every one is a test clip in some fold);
@asd only the corpora in asd.corpora; everything else every clip that has the modality."""
import argparse

from common import load, split_name                          # first: puts Phase 1's folder on sys.path
import extract                               # Phase 1
from data import smoke, table
from encoders_plus import NOISE, OCCL, get_plus, perturb_names


def rows_for(name, df, cfg):
    tag = split_name(name)[1]
    if NOISE.match(tag) or OCCL.match(tag):
        return df[df["split"] != "external"]
    if tag == "asd":
        return df[df["corpus"].isin(cfg["up"]["asd"]["corpora"])]
    return df


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--encoder", nargs="*", default=[])
    ap.add_argument("--perturb", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    names = list(a.encoder)
    if a.perturb:
        w = cfg["up"]["winners"]
        names += perturb_names(cfg, w.get("audio"), w.get("video"))
    if not names:
        raise SystemExit("give --encoder NAME ... and/or --perturb")
    df = smoke(table(cfg), a.limit)
    extract.get = lambda n: get_plus(n, cfg)            # extract.run builds the encoder through this name
    for n in names:
        sub = rows_for(n, df, cfg).reset_index(drop=True)
        if sub.empty:
            print(f"{n}: no clips")
            continue
        extract.run(cfg, n, sub)


if __name__ == "__main__":
    main()
