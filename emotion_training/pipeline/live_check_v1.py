"""Live check of the RUNNING emotion service (127.0.0.1:8766) with held-out public test clips and typed sentences.

Audio path: 3 CREMA-D + 3 RAVDESS TEST-split clips per class (angry, happy, sad, neutral) -> POST /audio (int16 PCM) ->
POST /finalize with the clip's sentence -> top class, valence, latency.  Text path: a few typed sentences -> POST /text.
Writes probe_cache/logs/live_check_v1.json.  Uses only public corpus clips (no user data).
Run (venv): emb/Scripts/python live_check_v1.py
"""
import json
import subprocess
import time
import urllib.request

import numpy as np
import pandas as pd

from bench_common import CACHE, ROOT

URL = "http://127.0.0.1:8766/v1/emotion"
MAN = ROOT / "release/emotion/v2.0.0/manifest.csv"
TEXTS = ["I finally got the job, I can't stop smiling!", "I miss her so much, the house feels empty.",
         "Why does everyone keep ignoring what I say? I'm sick of it.", "I had toast for breakfast and then went to class.",
         "I'm scared about the results tomorrow, I can't sleep."]


def post(path, body=None, raw=None, params=""):
    data = raw if raw is not None else json.dumps(body).encode()
    req = urllib.request.Request(f"{URL}/{path}{params}", data=data, method="POST",
                                 headers={"Content-Type": "application/octet-stream" if raw is not None else "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read() or b"{}")


def pcm16(rel):
    p = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(ROOT / rel), "-ac", "1", "-ar", "16000", "-f", "s16le", "pipe:1"],
                       capture_output=True)
    return p.stdout


def top(est):
    if not est:
        return None, None
    l7, lv = est.get("l7") or {}, est.get("lv") or {}
    return (max(l7, key=l7.get) if l7 else None), (max(lv, key=lv.get) if lv else None)


def main():
    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    rows = []
    for corpus in ("cremad", "ravdess"):
        d = man[(man.corpus == corpus) & (man.split == "test") & (man.has_audio == "true") & (man.role != "excluded")]
        for lab in ("angry", "happy", "sad", "neutral"):
            for _, r in d[d.emo_label == lab].sample(3, random_state=0).iterrows():
                sid, tid = f"live-{r.sample_id}", "t1"
                post("reset", {"session_id": sid})
                t0 = time.time()
                post("audio", raw=pcm16(r.audio_relpath), params=f"?session_id={sid}&turn_id={tid}&sample_rate=16000")
                res = post("finalize", {"session_id": sid, "turn_id": tid, "text": r.text, "use_audio": True, "max_audio_wait_ms": 5000})
                c7, cv = top(res.get("estimate"))
                rows.append(dict(path="audio+text", corpus=corpus, sample_id=r.sample_id, label=lab, pred=c7, valence=cv,
                                 pattern=(res.get("estimate") or {}).get("pattern"), ms=round((time.time() - t0) * 1000),
                                 model_version=res.get("model_version"), cue=bool(res.get("cue"))))
                print(rows[-1], flush=True)
    for t in TEXTS:
        t0 = time.time()
        res = post("text", {"session_id": "live-text", "text": t})
        c7, cv = top(res.get("estimate"))
        rows.append(dict(path="text", text=t, pred=c7, valence=cv, ms=round((time.time() - t0) * 1000)))
        print(rows[-1], flush=True)
    a = [r for r in rows if r["path"] == "audio+text"]
    acc = float(np.mean([r["pred"] == r["label"] for r in a]))
    print(f"audio+text top-1 agreement on {len(a)} held-out acted clips: {acc:.2f}; median latency {np.median([r['ms'] for r in a]):.0f} ms")
    (CACHE / "logs" / "live_check_v1.json").write_text(json.dumps(dict(rows=rows, acc=acc), indent=1))


if __name__ == "__main__":
    main()
