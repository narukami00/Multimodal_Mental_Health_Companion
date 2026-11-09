"""Dialogue context: the previous turns of each utterance, for IEMOCAP and MELD (and MOSEI, if listed).

  python context.py --turns 3          writes out_dir/context/context_3.csv and prints examples (to check by eye)

Used by the text encoders named <encoder>@ctx<N> (extract_plus.py). The encoder reads
    "A: <turn -N> B: <turn -N+1> ... <sep> B:" + " " + <utterance>
and pools ONLY the utterance's tokens, so the embedding stays the utterance's, informed by what came before.
<encoder>@ctx0 pools the same way with no previous turns: it is the fair no-context baseline (same pooling).
Speakers become letters by first appearance (A, B, ...): names would let the model learn speaker identities.
Turns come from the manifest itself, labelled or not (IEMOCAP xxx / frustrated turns and MELD's other rows count),
and never from the future. Corpora without dialogues get no context (their @ctxN features equal @ctx0)."""
import argparse
import re
import string

import pandas as pd

from common import load, manifest_all


def _dialogues(df, corpora):
    """-> DataFrame sample_id, corpus, dialog, order, speaker, text for the corpora with dialogues."""
    parts = []
    sid = df["sample_id"].astype(str)
    if "dialog_id" in df and "turn" in df:                          # generic columns (own manifests)
        m = df["dialog_id"].notna() & df["corpus"].isin(corpora)
        parts.append(pd.DataFrame({"dialog": df.loc[m, "dialog_id"].astype(str), "order": df.loc[m, "turn"]}, index=df.index[m]))
    if "iemocap" in corpora:
        m = df["corpus"].eq("iemocap") & sid.str.startswith("iemocap_")
        order = df["dialog_start_s"] if "dialog_start_s" in df else df.get("start_s")
        parts.append(pd.DataFrame({"dialog": sid[m].str[len("iemocap_"):].str.rsplit("_", n=1).str[0],
                                   "order": order[m]}, index=df.index[m]))
    if "meld" in corpora and "meld_dialogue" in df:
        m = df["corpus"].eq("meld")
        kind = sid[m].map(lambda s: (re.match(r"^meld_(.+)_dia\d+_utt\d+$", s) or [None, ""])[1])
        parts.append(pd.DataFrame({"dialog": kind + ":" + df.loc[m, "meld_dialogue"].astype(str),
                                   "order": df.loc[m, "meld_utterance"]}, index=df.index[m]))
    if "mosei" in corpora:
        m = df["corpus"].eq("mosei")
        order = df["dialog_start_s"].fillna(df["start_s"]) if "dialog_start_s" in df else df["start_s"]
        parts.append(pd.DataFrame({"dialog": sid[m].str.rsplit("_", n=1).str[0], "order": order[m]},
                                  index=df.index[m]))
    if not parts:
        return pd.DataFrame(columns=["sample_id", "corpus", "dialog", "order", "speaker", "text"])
    d = pd.concat(parts)
    d = d[~d.index.duplicated()]
    d["sample_id"] = sid[d.index]
    d["corpus"] = df.loc[d.index, "corpus"].astype(str)
    d["speaker"] = df.loc[d.index, "group_id"].astype(str) if "group_id" in df else ""
    d["text"] = df.loc[d.index, "text"].fillna("").astype(str).str.strip()
    d["order"] = pd.to_numeric(d["order"], errors="coerce")
    d["dialog"] = d["corpus"] + ":" + d["dialog"].astype(str)
    return d.sort_values(["dialog", "order", "sample_id"])


def build(cfg, turns):
    """-> {sample_id: (context string ending in the target speaker's letter, number of previous turns)}."""
    d = _dialogues(manifest_all(cfg), cfg["up"]["context"]["corpora"])
    out = {}
    if not turns:
        return out
    for _, g in d.groupby("dialog", sort=False):
        rows = list(g[["sample_id", "speaker", "text"]].itertuples(index=False))
        for i, (sid, spk, _) in enumerate(rows):
            prev = [r for r in rows[:i] if r.text][-turns:]
            if not prev:
                continue
            letters = {}
            for s in [r.speaker for r in prev] + [spk]:
                letters.setdefault(s, string.ascii_uppercase[len(letters) % 26])
            ctx = " ".join(f"{letters[r.speaker]}: {r.text}" for r in prev)
            out[sid] = (ctx, letters[spk], len(prev))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--turns", type=int, default=3)
    ap.add_argument("--show", type=int, default=5)
    a = ap.parse_args()
    cfg = load()
    ctx = build(cfg, a.turns)
    d = pd.DataFrame([(k, c, s, n) for k, (c, s, n) in ctx.items()], columns=["sample_id", "context", "speaker", "n_turns"])
    out = cfg["out"] / "context"
    out.mkdir(parents=True, exist_ok=True)
    d.to_csv(out / f"context_{a.turns}.csv", index=False, encoding="utf-8")
    d["corpus"] = d["sample_id"].str.split("_").str[0]
    print(d.groupby("corpus")["n_turns"].describe()[["count", "mean"]].to_string())
    for _, r in d.sample(min(a.show, len(d)), random_state=0).iterrows():
        print(f"\n{r['sample_id']}:\n  {r['context']} || {r['speaker']}: <utterance>")
    print(f"\n-> {out / f'context_{a.turns}.csv'}")


if __name__ == "__main__":
    main()
