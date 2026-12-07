"""Handbook C2 + C10: full decode, ffprobe, SHA-256 and audio measurements for every media file.

Writes _build/emotion/media_qc.csv, keyed by sample_id. Resumable: sample_ids already in the
file are skipped, so the job can be stopped and restarted. Raw measurements only; the QC
thresholds are applied later in merge_emotion.py so they can change without a re-run.

Usage: python media_qc.py [--workers 8] [--only cremad,ravdess,meld,mosei]
"""
import argparse
import csv
import json
import math
import os
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

import numpy as np

from common import BUILD, abspath, read_csv, sha256_file

OUT = BUILD / "media_qc.csv"
FIELDS = ["sample_id", "source_sha256", "has_audio_stream", "has_video_stream", "duration_s",
          "audio_dur_s", "video_dur_s", "audio_sr", "audio_channels", "video_fps", "video_w",
          "video_h", "codec", "decode_ok", "decode_msgs", "wav_decode_ok", "wav_dur_s",
          "av_dur_diff_s", "speech_ratio", "clip_ratio", "rms_dbfs", "error"]
CORPORA = ["cremad", "ravdess", "meld", "mosei"]
lock = threading.Lock()


def run(cmd, timeout=300):
    return subprocess.run(cmd, capture_output=True, timeout=timeout)


def probe(path):
    p = run(["ffprobe", "-v", "error", "-show_entries",
             "stream=codec_type,codec_name,sample_rate,channels,width,height,avg_frame_rate,r_frame_rate,duration,nb_frames"
             ":format=duration", "-of", "json", str(path)])
    if p.returncode != 0:
        return None, p.stderr.decode("utf-8", "replace").strip()[:300]
    return json.loads(p.stdout or b"{}"), ""


def fnum(x):
    try:
        v = float(x)
        return v if math.isfinite(v) else None
    except (TypeError, ValueError):
        return None


def fps(s):
    for key in ("avg_frame_rate", "r_frame_rate"):
        try:
            a, b = s.get(key, "0/0").split("/")
            if float(b) and float(a):
                return round(float(a) / float(b), 3)
        except ValueError:
            pass
    return None


def decode(path, has_v, has_a):
    """One full decode: video to null, audio to a mono s16le pipe. Returns (rc, stderr, samples)."""
    cmd = ["ffmpeg", "-nostdin", "-v", "error", "-i", str(path)]
    if has_v:
        cmd += ["-map", "0:v:0", "-f", "null", os.devnull]
    if has_a:
        cmd += ["-map", "0:a:0", "-ac", "1", "-f", "s16le", "pipe:1"]
    if not (has_v or has_a):
        return 1, "no decodable streams", None
    p = run(cmd)
    pcm = np.frombuffer(p.stdout[: len(p.stdout) // 2 * 2], dtype="<i2") if has_a else None
    return p.returncode, p.stderr.decode("utf-8", "replace").strip()[:300], pcm


def audio_stats(pcm, sr):
    if pcm is None or len(pcm) == 0 or not sr:
        return None, None, None
    x = pcm.astype(np.float32)
    clip = float(np.mean(np.abs(x) >= 32700))
    n = int(sr * 0.03)
    frames = len(x) // n
    if frames == 0:
        return None, clip, None
    fr = x[: frames * n].reshape(frames, n)
    db = 20 * np.log10(np.sqrt(np.mean(fr ** 2, axis=1)) / 32768.0 + 1e-9)
    ref = float(np.percentile(db, 95))
    speech = float(np.mean(db > max(-50.0, ref - 30.0)))  # heuristic energy VAD, raw ratio kept
    rms = 20 * np.log10(np.sqrt(np.mean(x ** 2)) / 32768.0 + 1e-9)
    return speech, clip, float(rms)


def streams(info):
    ss = (info or {}).get("streams", [])
    a = next((s for s in ss if s.get("codec_type") == "audio"), None)
    v = next((s for s in ss if s.get("codec_type") == "video"), None)
    return a, v, fnum(((info or {}).get("format") or {}).get("duration"))


def _r(x, nd=4):
    return "" if x is None else round(x, nd)


def measure(row):
    out = {k: "" for k in FIELDS}
    out["sample_id"] = row["sample_id"]
    src = abspath(row["orig_relpath"])
    wav = abspath(row["audio_relpath"]) if row["corpus"] == "cremad" and row["audio_relpath"] else None
    try:
        out["source_sha256"] = sha256_file(src)
        info, err = probe(src)
        if info is None:
            out.update(decode_ok="false", error=f"ffprobe: {err}")
            return out
        a, v, fdur = streams(info)
        out["has_audio_stream"], out["has_video_stream"] = str(a is not None).lower(), str(v is not None).lower()
        vdur = fnum(v.get("duration")) if v else None
        adur = fnum(a.get("duration")) if a else None
        if v:
            out.update(video_fps=fps(v) or "", video_w=v.get("width", ""), video_h=v.get("height", ""),
                       codec=v.get("codec_name", ""))
        sr = int(a["sample_rate"]) if a and a.get("sample_rate") else None
        # CREMA-D audio comes from the WAV; everything else from the container
        if wav is not None:
            winfo, werr = probe(wav)
            wa, _, wfmt = streams(winfo)
            if winfo is None or wa is None:
                out.update(wav_decode_ok="false", error=f"wav probe: {werr or 'no audio stream'}")
            else:
                sr, adur = int(wa["sample_rate"]), fnum(wa.get("duration")) or wfmt
                out["wav_dur_s"] = _r(adur)
                rc, msg, pcm = decode(wav, False, True)
                out["wav_decode_ok"] = str(rc == 0).lower()
                if rc != 0:
                    out["error"] = f"wav decode: {msg}"
                s, c, r = audio_stats(pcm, sr)
                out.update(speech_ratio=_r(s), clip_ratio=_r(c, 6), rms_dbfs=_r(r, 2),
                           audio_channels=wa.get("channels", ""))
                if pcm is not None and sr:
                    adur = len(pcm) / sr
        elif a:
            out["audio_channels"] = a.get("channels", "")
        out["audio_sr"] = sr or ""
        rc, msg, pcm = decode(src, v is not None, a is not None and wav is None)
        out["decode_ok"], out["decode_msgs"] = str(rc == 0).lower(), msg
        if wav is None and pcm is not None and sr:
            adur = len(pcm) / sr
            s, c, r = audio_stats(pcm, sr)
            out.update(speech_ratio=_r(s), clip_ratio=_r(c, 6), rms_dbfs=_r(r, 2))
        vdur = vdur or fdur
        out["video_dur_s"] = _r(vdur)
        out["audio_dur_s"] = _r(adur)
        out["duration_s"] = _r(vdur or adur or fdur)
        if vdur and adur:
            out["av_dur_diff_s"] = _r(abs(vdur - adur))
    except Exception as e:  # keep the pool alive; the row is reported as a decode failure
        out.update(decode_ok="false", error=f"{type(e).__name__}: {e}")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--only", default=",".join(CORPORA))
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()

    done = set()
    if OUT.exists():
        done = {r["sample_id"] for r in read_csv(OUT)}
    todo = []
    for c in args.only.split(","):
        p = BUILD / f"{c}.csv"
        if not p.exists():
            print(f"skip {c}: {p.name} not built yet")
            continue
        todo += [r for r in read_csv(p) if r["orig_relpath"] and r["sample_id"] not in done]
    if args.limit:
        todo = todo[: args.limit]
    print(f"{len(done)} already done, {len(todo)} to measure with {args.workers} workers", flush=True)
    new_file = not OUT.exists()
    with open(OUT, "a", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        if new_file:
            w.writeheader()
        with ThreadPoolExecutor(args.workers) as ex:
            futs = [ex.submit(measure, r) for r in todo]
            for i, fu in enumerate(as_completed(futs), 1):
                with lock:
                    w.writerow(fu.result())
                    if i % 250 == 0:
                        f.flush()
                        print(f"  {i}/{len(todo)}", flush=True)
    print("done")


if __name__ == "__main__":
    main()
