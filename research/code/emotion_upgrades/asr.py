"""Whisper transcripts for every clip that has audio and text (the realistic text input of a deployed system).

  python asr.py                 -> out_dir/asr/transcripts.csv (resumes), wer.csv (word error rate vs the gold text)
  python asr.py --limit 5       smoke test

Transcribes the same window the other encoders see (the clip's first max_seconds). CREMA-D / RAVDESS are skipped like
their gold text (text_skip_corpora). WER uses a simple normaliser (lower case, no punctuation, single spaces), so it is
comparable across corpora here but not exactly Whisper's published normaliser; report it as such."""
import argparse
import csv
import re

import numpy as np
import pandas as pd
import torch

from common import load
from data import load_audio, smoke, table

DEV = "cuda" if torch.cuda.is_available() else "cpu"


def norm(s):
    s = re.sub(r"[^\w\s']", " ", str(s).lower()).replace("_", " ")
    return " ".join(s.split())


def edits(ref, hyp):
    """Word-level Levenshtein distance."""
    r, h = ref.split(), hyp.split()
    d = np.arange(len(h) + 1)
    for i in range(1, len(r) + 1):
        prev, d[0] = d.copy(), i
        for j in range(1, len(h) + 1):
            d[j] = min(prev[j] + 1, d[j - 1] + 1, prev[j - 1] + (r[i - 1] != h[j - 1]))
    return int(d[len(h)]), len(r)


def wer_table(t):
    rows = []
    t = t.assign(e=[edits(norm(g), norm(a)) for g, a in zip(t["gold_text"], t["asr_text"])])
    for corp, g in list(t.groupby("corpus")) + [("all", t)]:
        e = np.array(g["e"].tolist())
        rows.append({"corpus": corp, "clips": len(g), "wer": e[:, 0].sum() / max(e[:, 1].sum(), 1),
                     "empty_transcripts": int((g["asr_text"].str.strip() == "").sum())})
    return pd.DataFrame(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    ac = cfg["up"]["asr"]
    df = smoke(table(cfg), a.limit)
    df = df[df["has_audio"] & df["text"].notna() & ~df["corpus"].isin(cfg["text_skip_corpora"])]
    out = cfg["out"] / "asr"
    out.mkdir(parents=True, exist_ok=True)
    f = out / "transcripts.csv"
    done = set(pd.read_csv(f, dtype=str)["sample_id"]) if f.exists() else set()
    todo = df[~df["sample_id"].astype(str).isin(done)]
    print(f"{len(df)} clips, {len(todo)} to transcribe with {ac['model']}")
    if len(todo):
        from transformers import WhisperForConditionalGeneration, WhisperProcessor
        dtype = torch.float16 if DEV == "cuda" else torch.float32
        proc = WhisperProcessor.from_pretrained(ac["model"])
        model = WhisperForConditionalGeneration.from_pretrained(ac["model"], torch_dtype=dtype).to(DEV).eval()
        new = not f.exists()
        fh = open(f, "a", newline="", encoding="utf-8")
        w = csv.writer(fh)
        if new:
            w.writerow(["sample_id", "corpus", "asr_text", "gold_text"])
        rows = list(todo.iterrows())
        for s in range(0, len(rows), ac["batch"]):
            batch, wavs = [], []
            for _, r in rows[s:s + ac["batch"]]:
                try:
                    wavs.append(load_audio(r, cfg))
                    batch.append(r)
                except Exception as e:
                    print("skip", r["sample_id"], repr(e)[:100])
            if not batch:
                continue
            x = proc(wavs, sampling_rate=16000, return_tensors="pt", return_attention_mask=True)
            with torch.inference_mode():
                ids = model.generate(x.input_features.to(DEV, dtype), attention_mask=x.attention_mask.to(DEV),
                                     language=ac["language"], task="transcribe",
                                     max_new_tokens=ac.get("max_new_tokens", 128))
            for r, t in zip(batch, proc.batch_decode(ids, skip_special_tokens=True)):
                w.writerow([r["sample_id"], r["corpus"], t.strip(), str(r["text"]).strip()])
            fh.flush()
            print(f"{min(s + ac['batch'], len(rows))}/{len(rows)}", flush=True)
        fh.close()
    t = pd.read_csv(f, dtype=str, keep_default_na=False)
    W = wer_table(t)
    W.to_csv(out / "wer.csv", index=False)
    print(W.to_string(index=False, float_format=lambda v: f"{v:.3f}"))


if __name__ == "__main__":
    assert edits("a b c", "a x c") == (1, 3) and edits("a b", "") == (2, 2) and edits("", "a") == (1, 0)
    assert norm("Hello, World!  It's") == "hello world it's"
    main()
