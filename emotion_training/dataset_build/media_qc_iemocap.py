"""Media QC for IEMOCAP (v2.0.0). media_qc.py assumes one media file per row; IEMOCAP has one sentence wav per
utterance but ONE dialog video shared by many utterances, so the two are measured separately.

  utterance rows  (_build/emotion/media_qc_iemocap.csv): SHA-256, probe, full decode and audio measurements of the
                  sentence wav; |wav duration - (end_s - start_s)| as the audio/annotation agreement.
  dialog rows     (_build/emotion/media_qc_iemocap_dialogs.csv): SHA-256, probe and full decode of each dialog avi
                  (video + audio), video duration and fps.
Resumable. Run: python media_qc_iemocap.py [--workers 4]
"""
import argparse
import csv
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

from common import BUILD, abspath, read_csv, sha256_file
from media_qc import _r, audio_stats, decode, fnum, fps, probe, streams

UTT_OUT = BUILD / "media_qc_iemocap.csv"
DLG_OUT = BUILD / "media_qc_iemocap_dialogs.csv"
UTT_F = ["sample_id", "source_sha256", "audio_sr", "audio_channels", "wav_dur_s", "ann_dur_s", "ann_dur_diff_s",
         "decode_ok", "decode_msgs", "speech_ratio", "clip_ratio", "rms_dbfs", "error"]
DLG_F = ["orig_relpath", "source_sha256", "has_video_stream", "has_audio_stream", "video_dur_s", "audio_dur_s",
         "video_fps", "video_w", "video_h", "codec", "decode_ok", "decode_msgs", "error"]
lock = threading.Lock()


def utt(row):
    o = dict.fromkeys(UTT_F, "")
    o["sample_id"] = row["sample_id"]
    try:
        p = abspath(row["audio_relpath"])
        o["source_sha256"] = sha256_file(p)
        info, err = probe(p)
        if info is None:
            o.update(decode_ok="false", error=f"ffprobe: {err}")
            return o
        a, _, fdur = streams(info)
        sr = int(a["sample_rate"]) if a and a.get("sample_rate") else None
        rc, msg, pcm = decode(p, False, a is not None)
        o.update(decode_ok=str(rc == 0).lower(), decode_msgs=msg, audio_sr=sr or "",
                 audio_channels=a.get("channels", "") if a else "")
        dur = (fnum(a.get("duration")) if a else None) or fdur
        if pcm is not None and sr:
            dur = len(pcm) / sr
            s, c, r = audio_stats(pcm, sr)
            o.update(speech_ratio=_r(s), clip_ratio=_r(c, 6), rms_dbfs=_r(r, 2))
        ann = float(row["end_s"]) - float(row["start_s"])
        o.update(wav_dur_s=_r(dur), ann_dur_s=_r(ann), ann_dur_diff_s=_r(abs(dur - ann)) if dur else "")
    except Exception as e:
        o.update(decode_ok="false", error=f"{type(e).__name__}: {e}")
    return o


def dlg(relpath):
    o = dict.fromkeys(DLG_F, "")
    o["orig_relpath"] = relpath
    try:
        p = abspath(relpath)
        o["source_sha256"] = sha256_file(p)
        info, err = probe(p)
        if info is None:
            o.update(decode_ok="false", error=f"ffprobe: {err}")
            return o
        a, v, fdur = streams(info)
        o.update(has_video_stream=str(v is not None).lower(), has_audio_stream=str(a is not None).lower())
        if v:
            o.update(video_fps=fps(v) or "", video_w=v.get("width", ""), video_h=v.get("height", ""),
                     codec=v.get("codec_name", ""), video_dur_s=_r(fnum(v.get("duration")) or fdur))
        rc, msg, pcm = decode(p, v is not None, a is not None)
        o.update(decode_ok=str(rc == 0).lower(), decode_msgs=msg)
        if pcm is not None and a and a.get("sample_rate"):
            o["audio_dur_s"] = _r(len(pcm) / int(a["sample_rate"]))
    except Exception as e:
        o.update(decode_ok="false", error=f"{type(e).__name__}: {e}")
    return o


def run(todo, fn, path, fields, key, workers, label):
    done = {r[key] for r in read_csv(path)} if path.exists() else set()
    todo = [t for t in todo if t[key] not in done]
    print(label, "to do:", len(todo), flush=True)
    new = not path.exists()
    with open(path, "a", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        if new:
            w.writeheader()
        with ThreadPoolExecutor(workers) as ex:
            for i, fu in enumerate(as_completed([ex.submit(fn, t) for t in todo]), 1):
                with lock:
                    w.writerow(fu.result())
                    if i % 500 == 0:
                        f.flush()
                        print(" ", label, i, "/", len(todo), flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=4)
    a = ap.parse_args()
    rows = read_csv(BUILD / "iemocap.csv")
    dialogs = [{"orig_relpath": d} for d in sorted({r["orig_relpath"] for r in rows})]
    run(dialogs, lambda t: dlg(t["orig_relpath"]), DLG_OUT, DLG_F, "orig_relpath", a.workers, "dialogs")
    run(rows, utt, UTT_OUT, UTT_F, "sample_id", a.workers, "utterances")
    print("done", flush=True)


if __name__ == "__main__":
    main()
