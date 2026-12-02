"""How often does the LIVE service end up 'Unsure', and is it right when it does commit?  (127.0.0.1:8766)

Held-out TEST clips (the deployed heads saw train+val): MOSEI test, IEMOCAP session 5, MELD test - each sent as a fresh
single-turn session (worst case:
no history), once with audio+transcript (/audio + /finalize) and once as typed text (/text).  For every call it records the
calibrated valence/arousal probabilities and the service's decision (mood / tier / suppressed), and the valence label.
The app shows 'Unsure' when decision.mood is null or not one of its mood words (e.g. 'mixed signals').
Writes probe_cache/logs/probe_unsure.json (rows) for threshold analysis (analyse_unsure.py).
Run (venv): emb/Scripts/python probe_unsure.py [--per 300]
"""
import argparse
import json
import subprocess
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import pandas as pd

from bench_common import CACHE, ROOT
from train_v1 import meld_sentiment
from va_head import coarse

URL = "http://127.0.0.1:8766/v1/emotion"
MAN = ROOT / "release/emotion/v2.0.0/manifest.csv"
APP_MOODS = {"upbeat", "calm or content", "low or tired", "tense or upset", "even", "neutral"}


def post(path, body=None, raw=None, params=""):
    data = raw if raw is not None else json.dumps(body).encode()
    req = urllib.request.Request(f"{URL}/{path}{params}", data=data, method="POST",
                                 headers={"Content-Type": "application/octet-stream" if raw is not None else "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read() or b"{}")


def pcm16(rel):
    return subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(ROOT / rel), "-t", "30", "-ac", "1", "-ar", "16000",
                           "-f", "s16le", "pipe:1"], capture_output=True).stdout


def summarise(res):
    est, dec = res.get("estimate") or {}, res.get("decision") or {}
    return dict(lv=est.get("lv"), la=est.get("la"), pattern=est.get("pattern"), mood=dec.get("mood"), tier=dec.get("tier"),
                suppressed=dec.get("suppressed"), app_unsure=dec.get("mood") not in APP_MOODS)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--per", type=int, default=300)
    a = ap.parse_args()
    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    man = man[(man.role != "excluded") & (man.has_audio == "true") & (man.has_text == "true")]
    ms = meld_sentiment()
    num = lambda s: pd.to_numeric(s, errors="coerce")  # noqa: E731
    picks = []
    # TEST splits: the deployed heads were trained on train+val (and MELD train+dev), so only test turns are unseen
    for corpus in ("mosei", "iemocap", "meld"):
        if corpus == "meld":
            d = man[(man.corpus == "meld") & man.sample_id.str.startswith("meld__test")]
            v = d.sample_id.map(ms).fillna(-1)
        else:
            d = man[(man.corpus == corpus) & (man.split == "test")]
            v = pd.Series(coarse(num(d.valence if corpus == "mosei" else d.dim_valence).values), index=d.index)
        d = d.assign(vlab=v.values)
        d = d[d.vlab >= 0].sample(min(a.per, int((d.vlab >= 0).sum())), random_state=0)
        picks.append(d)
    rows = pd.concat(picks)
    with ThreadPoolExecutor(4) as ex:
        audio = list(ex.map(pcm16, rows.audio_relpath))
    out, t0 = [], time.time()
    names = ["negative", "neutral", "positive"]
    for (_, r), pcm in zip(rows.iterrows(), audio):
        base = dict(sample_id=r.sample_id, corpus=r.corpus, person=r.person_id, vlab=names[int(r.vlab)], emo=r.emo_label,
                    words=len(r.text.split()))
        sid = f"probe-{r.sample_id}"
        post("reset", {"session_id": sid})
        if len(pcm) >= 3200:
            post("audio", raw=pcm, params=f"?session_id={sid}&turn_id=t1&sample_rate=16000")
            res = post("finalize", {"session_id": sid, "turn_id": "t1", "text": r.text, "use_audio": True, "max_audio_wait_ms": 8000})
            out.append(dict(base, path="voice", **summarise(res)))
        post("reset", {"session_id": sid + "-t"})
        res = post("text", {"session_id": sid + "-t", "text": r.text})
        out.append(dict(base, path="text", **summarise(res)))
        if len(out) % 100 < 2:
            print(len(out), "calls", round(time.time() - t0), "s", flush=True)
    (CACHE / "logs" / "probe_unsure.json").write_text(json.dumps(out, indent=1))
    df = pd.DataFrame(out)
    print(df.groupby(["path", "corpus"]).app_unsure.mean().round(3).to_string())
    print(df.groupby(["path"]).suppressed.value_counts(dropna=False).to_string())


if __name__ == "__main__":
    main()
