"""Detect and crop the speaker's face once, so every vision encoder in the benchmark sees identical inputs.

Per clip: 3 frames at 25/50/75% of the video; Haar frontal-face detector (same cascade as the face-QC pass) on a
320 px-wide copy; largest face, box expanded by 25%, cropped from the full-resolution frame, resized to 224x224 RGB.
If no face is found in a frame, a centre square crop is used and found=0 is recorded (so models can be scored with
and without those frames). Same clip selection as the audio benchmark (needs video).
Run (venv): emb/Scripts/python cache_faces.py [--only cremad,ravdess,mosei] [--workers 4]
Output: probe_cache/faces/<corpus>_faces.npy (uint8 [N,3,224,224,3]) + <corpus>_faces_meta.csv (sample_id, found0..2)
"""
import argparse
import time
from multiprocessing import Pool

import cv2
import numpy as np
import pandas as pd

from bench_common import CACHE, ROOT, manifest, select

CASCADE = cv2.data.haarcascades + "haarcascade_frontalface_default.xml"  # ships with opencv-python
_det = None


def _init():
    global _det
    cv2.setNumThreads(1)
    _det = cv2.CascadeClassifier(CASCADE)
    assert not _det.empty(), "cascade failed to load"


def crop_one(args):
    sid, relpath = args
    cap = cv2.VideoCapture(str(ROOT / relpath))
    n = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
    idx = [int(n * f) for f in (0.25, 0.5, 0.75)] if n >= 3 else [0, 0, 0]
    out, found = [], []
    last = None
    for i in idx:
        cap.set(cv2.CAP_PROP_POS_FRAMES, i)
        ok, fr = cap.read()
        if not ok:
            fr = last
        if fr is None:
            out.append(np.zeros((224, 224, 3), np.uint8))
            found.append(0)
            continue
        last = fr
        h, w = fr.shape[:2]
        s = 320 / w if w > 320 else 1.0
        g = cv2.cvtColor(cv2.resize(fr, (int(w * s), int(h * s))) if s != 1.0 else fr, cv2.COLOR_BGR2GRAY)
        faces = _det.detectMultiScale(g, 1.1, 5, minSize=(30, 30))
        if len(faces):
            x, y, fw, fh = max(faces, key=lambda b: b[2] * b[3])
            x, y, fw, fh = [v / s for v in (x, y, fw, fh)]
            cx, cy, side = x + fw / 2, y + fh / 2, max(fw, fh) * 1.25
            found.append(1)
        else:
            cx, cy, side = w / 2, h / 2, min(h, w)
            found.append(0)
        x0, y0 = int(max(0, cx - side / 2)), int(max(0, cy - side / 2))
        x1, y1 = int(min(w, cx + side / 2)), int(min(h, cy + side / 2))
        crop = fr[y0:y1, x0:x1]
        crop = cv2.resize(crop, (224, 224)) if crop.size else np.zeros((224, 224, 3), np.uint8)
        out.append(cv2.cvtColor(crop, cv2.COLOR_BGR2RGB))
    cap.release()
    return sid, np.stack(out), found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="cremad,ravdess,mosei")
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--per-class", type=int, default=300)
    a = ap.parse_args()
    man = manifest()
    outdir = CACHE / "faces"
    outdir.mkdir(parents=True, exist_ok=True)
    for c in a.only.split(","):
        if (outdir / f"{c}_faces.npy").exists():
            print("skip", c, flush=True)
            continue
        d = select(man, c, a.per_class, need="has_video")
        print(c, len(d), flush=True)
        t = time.time()
        res = []
        with Pool(a.workers, initializer=_init) as pool:
            for i, r in enumerate(pool.imap(crop_one, list(zip(d.sample_id, d.video_relpath)), chunksize=8), 1):
                res.append(r)
                if i % 300 == 0:
                    print(c, i, round(time.time() - t), "s", flush=True)
        np.save(outdir / f"{c}_faces.npy", np.stack([r[1] for r in res]))
        meta = pd.DataFrame({"sample_id": [r[0] for r in res], **{f"found{k}": [r[2][k] for r in res] for k in range(3)}})
        meta = meta.merge(d[["sample_id", "emo_label", "split", "group_id"]], on="sample_id")
        meta.to_csv(outdir / f"{c}_faces_meta.csv", index=False)
        print("saved", c, len(res), "face found rate", round(float(np.mean([f for r in res for f in r[2]])), 3), flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
