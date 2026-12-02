"""Side-by-side table of train_v1 runs: macro-F1 per corpus for its full modality pattern, plus summary scores.

acted = mean(CREMA-D AV, RAVDESS AV); natural = mean(MOSEI AT, IEMOCAP AT, MELD AT); valence = mean valence F1 (AT) on the
natural corpora.  AT is used for the natural corpora because face is not extracted for MOSEI/MELD yet.
Run (venv): emb/Scripts/python compare_v1.py a0_v0 a1_meld ... [--out table.csv]
"""
import argparse
import json

import pandas as pd

from bench_common import CACHE

COLS = [("cremad", "AV"), ("ravdess", "AV"), ("cremad", "A"), ("ravdess", "A"), ("iemocap", "ATV"), ("iemocap", "AT"),
        ("mosei", "AT"), ("meld", "AT"), ("mosei", "A"), ("meld", "A"), ("mosei", "T"), ("meld", "T")]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("runs", nargs="+")
    ap.add_argument("--out")
    a = ap.parse_args()
    rows = []
    for name in a.runs:
        r = json.loads((CACHE / "v1" / "results" / f"{name}.json").read_text())
        m = {(x["corpus"], x["pattern"]): x for x in r["mean"]}
        row = {"run": name}
        for c, p in COLS:
            row[f"{c}_{p}"] = m.get((c, p), {}).get("f1")
        row["acted"] = (row["cremad_AV"] + row["ravdess_AV"]) / 2
        row["natural"] = (row["mosei_AT"] + row["iemocap_AT"] + row["meld_AT"]) / 3
        row["valence"] = sum(m[(c, "AT")]["val_f1"] for c in ("mosei", "iemocap", "meld")) / 3
        row["meld_AT_wf1"] = m.get(("meld", "AT"), {}).get("wf1")
        rows.append(row)
    df = pd.DataFrame(rows).set_index("run")
    pd.set_option("display.width", 250)
    lead = ["acted", "natural", "valence", "meld_AT_wf1"]
    print(df[lead + [c for c in df.columns if c not in lead]].round(3).to_string())
    if a.out:
        df.round(4).to_csv(a.out)


if __name__ == "__main__":
    main()
