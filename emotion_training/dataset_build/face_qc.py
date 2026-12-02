"""Handbook E-QC6: face presence on sampled frames (record only; flags are applied in merge_emotion.py).

Detector: OpenCV Haar frontal-face cascade shipped with opencv-python (no download). It is a weak
detector (misses profile and tilted faces), so the ratios are a coarse screen, never a drop rule.
For each clip: 5 frames evenly spaced in the middle 80% of the video, downscaled to 320 px wide.
Writes _build/emotion/face_qc.csv (resumable). Run after a preview merge:  python face_qc.py [--workers 8]
"""
import argparse
import csv
from multiprocessing import Pool

import cv2

from common import BUILD, DATA_ROOT, read_csv

OUT = BUILD / "face_qc.csv"
FIELDS = ["sample_id", "n_frames", "single_ratio", "any_ratio", "multi_ratio", "error"]
N_FRAMES = 5
_cascade = None


def _init():
    global _cascade
    cv2.setNumThreads(1)
    _cascade = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")


def measure(args):
    sid, relpath = args
    out = dict.fromkeys(FIELDS, "")
    out["sample_id"] = sid
    try:
        cap = cv2.VideoCapture(str(DATA_ROOT / relpath))
        n = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
        idx = [int(n * (0.1 + 0.8 * i / (N_FRAMES - 1))) for i in range(N_FRAMES)] if n >= N_FRAMES else [0]
        counts = []
        for i in idx:
            cap.set(cv2.CAP_PROP_POS_FRAMES, i)
            ok, frame = cap.read()
            if not ok:
                continue
            h, w = frame.shape[:2]
            if w > 320:
                frame = cv2.resize(frame, (320, int(h * 320 / w)))
            g = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
            counts.append(len(_cascade.detectMultiScale(g, 1.1, 5, minSize=(30, 30))))
        cap.release()
        if not counts:
            out["error"] = "no frames read"
            return out
        k = len(counts)
        out.update(n_frames=k, single_ratio=round(sum(c == 1 for c in counts) / k, 3),
                   any_ratio=round(sum(c >= 1 for c in counts) / k, 3),
                   multi_ratio=round(sum(c > 1 for c in counts) / k, 3))
    except Exception as e:
        out["error"] = f"{type(e).__name__}: {e}"
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    rows = read_csv(BUILD / "preview" / "manifest.csv")
    done = {r["sample_id"] for r in read_csv(OUT)} if OUT.exists() else set()
    todo = [(r["sample_id"], r["video_relpath"]) for r in rows
            if r["role"] != "excluded" and r["video_relpath"] and r["sample_id"] not in done]
    if a.limit:
        todo = todo[: a.limit]
    print(f"{len(done)} done, {len(todo)} to do", flush=True)
    new = not OUT.exists()
    with open(OUT, "a", newline="", encoding="utf-8") as f, Pool(a.workers, initializer=_init) as pool:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        if new:
            w.writeheader()
        for i, r in enumerate(pool.imap_unordered(measure, todo, chunksize=16), 1):
            w.writerow(r)
            if i % 500 == 0:
                f.flush()
                print(f"  {i}/{len(todo)}", flush=True)
    print("done")


if __name__ == "__main__":
    main()
