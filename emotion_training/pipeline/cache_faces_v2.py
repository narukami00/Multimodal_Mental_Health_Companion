"""Face pipeline v2 (follows the face consult memo): per-frame face features at 5 fps with a quality log. NO centre-crop
fallback: a frame without a usable face is simply missing (NaN row, usable=0).

Per frame:  YuNet detector (OpenCV Zoo, 5 landmarks) -> face choice (size x continuity x centrality; a miss is bridged by
the last box for <=2 frames and flagged tracked=1) -> 5-point similarity alignment to 224x224 -> EmotiEffLib EfficientNet-B0
(8 AffectNet logits [Anger, Contempt, Disgust, Fear, Happiness, Neutral, Sadness, Surprise] + 1280-d penultimate
embedding) ; MediaPipe Face Landmarker on a margin crop of the original frame (52 blendshapes + head pose yaw/pitch/roll).
usable = detected (not tracked) & face height >= 64 px & |yaw|<=45 & |pitch|<=35 (pose from MediaPipe; if MediaPipe finds
no face the frame is not usable).
IEMOCAP: video is a shared dialog avi; the speaker panel crop from meta_raw is applied first and only [start_s,end_s] is read.
Output (resumable per block of 500 clips): probe_cache/face_v2/<tag>/<corpus>_<bbb>.npz with
  ids [n], offs [n+1] (clip i = rows offs[i]:offs[i+1]), vec [rows, len(COLS)] float32, emb [rows, 1280] float16, cols.
Run (face venv): face/Scripts/python cache_faces_v2.py --ids-csv ids.csv --tag decision [--workers 5] [--limit 20]
  --ids-csv: csv with sample_id (decision subset = the clips of the old face benchmark); or --corpora mosei,... for all
  non-excluded rows with video.
"""
import argparse
import json
import os
import time
from multiprocessing import Pool
from pathlib import Path

import cv2
import numpy as np
import pandas as pd

from bench_common import CACHE as _CACHE, MODELS as _MODELS, ROOT as _ROOT  # noqa: E402  machine paths (local.env)

ROOT = _ROOT.as_posix() + "/"
MAN = ROOT + "release/emotion/v2.0.0/manifest.csv"
OUT = (_CACHE / "face_v2").as_posix() + "/"
YUNET = (_MODELS / "face/face_detection_yunet_2023mar.onnx").as_posix()
LANDMARKER = (_MODELS / "face/face_landmarker.task").as_posix()
B0 = (_MODELS / "face/enet_b0_8_best_afew_tf_statedict.pt").as_posix()
FPS, BLOCK, SIZE = 5.0, 500, 224
# minimum face height (px, in the frame/panel actually read) for usable=1; IEMOCAP faces are ~40-60 px tall in the speaker panel
# (visually checked: boxes are correct), so 64 px would reject 98% of its frames. face_h is stored for post-hoc thresholds.
MIN_H = {"iemocap": 40}
ORDER = ["cremad", "ravdess", "iemocap", "mosei", "meld"]
EMO = ["Anger", "Contempt", "Disgust", "Fear", "Happiness", "Neutral", "Sadness", "Surprise"]
COLS = (["t", "found", "tracked", "usable", "mp_ok", "det_score", "face_h", "blur", "bright", "n_faces", "bx", "by", "bw", "bh",
         "yaw", "pitch", "roll"] + ["lg_" + e for e in EMO] + ["bs_%d" % i for i in range(52)])
# ArcFace 112 template (image-left eye, image-right eye, nose, left mouth, right mouth), x2 and shrunk to leave margin
TEMPLATE = ((np.float32([[38.29, 51.70], [73.53, 51.50], [56.03, 71.74], [41.55, 92.37], [70.73, 92.20]]) * 2 - 112) * 0.85 + 112)
_S = {}


def _init():
    import timm
    import torch
    import mediapipe as mp
    from mediapipe.tasks import python as mpt
    from mediapipe.tasks.python import vision
    cv2.setNumThreads(1)
    torch.set_num_threads(1)
    _S["yunet"] = cv2.FaceDetectorYN.create(YUNET, "", (320, 320), 0.6, 0.3, 5000)
    net = timm.create_model("tf_efficientnet_b0", pretrained=False, num_classes=8)
    net.load_state_dict(torch.load(B0, map_location="cpu"))
    # FACE_B0_CUDA=1 runs B0 on the GPU (frees the CPU for YuNet/MediaPipe; same weights, float32)
    _S["dev"] = "cuda" if os.environ.get("FACE_B0_CUDA") == "1" and torch.cuda.is_available() else "cpu"
    _S["b0"] = net.to(_S["dev"]).eval()
    opts = vision.FaceLandmarkerOptions(base_options=mpt.BaseOptions(model_asset_path=LANDMARKER),
                                        running_mode=vision.RunningMode.IMAGE, num_faces=1,
                                        output_face_blendshapes=True, output_facial_transformation_matrixes=True)
    _S["mp"] = vision.FaceLandmarker.create_from_options(opts)
    _S["mpm"] = mp
    _S["torch"] = torch


def euler(m):
    """yaw, pitch, roll (deg) from a MediaPipe 4x4 facial transformation matrix."""
    r = np.asarray(m)[:3, :3]
    r = r / np.linalg.norm(r, axis=0, keepdims=True)
    pitch = np.degrees(np.arcsin(-np.clip(r[1, 2], -1, 1)))
    yaw = np.degrees(np.arctan2(r[0, 2], r[2, 2]))
    roll = np.degrees(np.arctan2(r[1, 0], r[1, 1]))
    return yaw, pitch, roll


def iou(a, b):
    ax2, ay2, bx2, by2 = a[0] + a[2], a[1] + a[3], b[0] + b[2], b[1] + b[3]
    iw, ih = max(0, min(ax2, bx2) - max(a[0], b[0])), max(0, min(ay2, by2) - max(a[1], b[1]))
    inter = iw * ih
    return inter / (a[2] * a[3] + b[2] * b[3] - inter + 1e-9)


def frames(row):
    """Yield (t_seconds, BGR frame) at ~FPS over the clip (IEMOCAP: the utterance window, speaker panel only)."""
    crop = None
    start, end = 0.0, None
    if row["corpus"] == "iemocap":
        crop = json.loads(row["meta_raw"])["crop"]
        start, end = float(row["start_s"]), float(row["end_s"])
    cap = cv2.VideoCapture(ROOT + row["video_relpath"])
    vfps = cap.get(cv2.CAP_PROP_FPS) or 25.0
    n = cap.get(cv2.CAP_PROP_FRAME_COUNT)
    if end is None:
        end = n / vfps if n > 0 else 1e9
    step = max(1, int(round(vfps / FPS)))
    i0 = int(start * vfps)
    cap.set(cv2.CAP_PROP_POS_FRAMES, i0)
    i = i0
    while i / vfps <= end + 1e-6:
        if not cap.grab():
            break
        if (i - i0) % step == 0:
            ok, fr = cap.retrieve()
            if ok:
                if crop:
                    fr = fr[crop["y"]:crop["y"] + crop["h"], crop["x"]:crop["x"] + crop["w"]]
                yield (i - i0) / vfps, fr
        i += 1
    cap.release()


def one_clip(row):
    torch, mp = _S["torch"], _S["mpm"]
    det, lm = _S["yunet"], _S["mp"]
    vec, crops, valid = [], [], []
    prev, miss = None, 99
    for t, fr in frames(row):
        h, w = fr.shape[:2]
        det.setInputSize((w, h))
        _, fs = det.detect(fr)
        rec = dict.fromkeys(COLS, np.nan)
        rec.update(t=t, found=0, tracked=0, usable=0, mp_ok=0, n_faces=0 if fs is None else len(fs))
        face = None
        if fs is not None and len(fs):
            def key(f):
                b = f[:4]
                cen = 1 - 0.5 * np.hypot((b[0] + b[2] / 2) / w - 0.5, (b[1] + b[3] / 2) / h - 0.5)
                return b[2] * b[3] * (0.5 + (iou(prev[:4], b) if prev is not None else 0.5)) * cen
            face = max(fs, key=key)
            rec.update(found=1, det_score=float(face[14]))
            prev, miss = face, 0
        elif prev is not None and miss < 2:  # bridge a detector miss with the last face for <= 2 sampled frames (0.4 s)
            face = prev
            miss += 1
            rec.update(tracked=1)
        else:
            miss += 1
        if face is not None:
            x, y, bw, bh = [float(v) for v in face[:4]]
            rec.update(bx=x / w, by=y / h, bw=bw / w, bh=bh / h, face_h=bh)
            lmk = face[4:14].reshape(5, 2).astype(np.float32)
            M, _ = cv2.estimateAffinePartial2D(lmk, TEMPLATE, method=cv2.LMEDS)
            if M is not None:
                al = cv2.warpAffine(fr, M, (SIZE, SIZE), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
                g = cv2.cvtColor(al, cv2.COLOR_BGR2GRAY)
                rec.update(blur=float(cv2.Laplacian(g, cv2.CV_64F).var()), bright=float(g.mean()))
                # MediaPipe on a margin crop of the original frame (keeps true head pose)
                cx, cy, s = x + bw / 2, y + bh / 2, max(bw, bh) * 1.5
                x0, y0, x1, y1 = int(max(0, cx - s / 2)), int(max(0, cy - s / 2)), int(min(w, cx + s / 2)), int(min(h, cy + s / 2))
                sub = np.ascontiguousarray(cv2.cvtColor(fr[y0:y1, x0:x1], cv2.COLOR_BGR2RGB))
                if sub.size:
                    res = lm.detect(mp.Image(image_format=mp.ImageFormat.SRGB, data=sub))
                    if res.face_blendshapes:
                        for k, c in enumerate(res.face_blendshapes[0]):
                            rec["bs_%d" % k] = c.score
                        yaw, pitch, roll = euler(res.facial_transformation_matrixes[0])
                        rec.update(mp_ok=1, yaw=yaw, pitch=pitch, roll=roll)
                if not rec["tracked"] and rec["mp_ok"] and bh >= MIN_H.get(row["corpus"], 64) and abs(rec["yaw"]) <= 45 and abs(rec["pitch"]) <= 35:
                    rec["usable"] = 1
                crops.append(cv2.cvtColor(al, cv2.COLOR_BGR2RGB))
                valid.append(len(vec))
        vec.append([rec[c] for c in COLS])
        if len(vec) >= 64:
            break
    vec = np.array(vec, np.float32).reshape(-1, len(COLS))
    emb = np.zeros((len(vec), 1280), np.float16)
    if crops:
        x = torch.tensor(np.stack(crops), dtype=torch.float32).permute(0, 3, 1, 2) / 255.0
        x = (x - torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1)) / torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1)
        with torch.no_grad():
            net = _S["b0"]
            e = net.forward_head(net.forward_features(x.to(_S["dev"])), pre_logits=True)
            lg = net.classifier(e)
        emb[valid] = e.cpu().numpy().astype(np.float16)
        c0 = COLS.index("lg_Anger")
        vec[valid, c0:c0 + 8] = lg.cpu().numpy()
    return row["sample_id"], vec, emb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ids-csv")
    ap.add_argument("--corpora", default="")
    ap.add_argument("--tag", required=True)
    ap.add_argument("--workers", type=int, default=5)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    man = pd.read_csv(MAN, dtype=str, keep_default_na=False)
    man = man[(man.role != "excluded") & (man.has_video == "true")]
    if a.ids_csv:
        man = man[man.sample_id.isin(set(pd.read_csv(a.ids_csv, dtype=str).sample_id))]
    if a.corpora:
        man = man[man.corpus.isin(a.corpora.split(","))]
    out = Path(OUT + a.tag)
    out.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    with Pool(a.workers, initializer=_init) as pool:
        for c in [c for c in ORDER if c in set(man.corpus)]:
            d = man[man.corpus == c]
            d = d.head(a.limit) if a.limit else d
            rows = d.to_dict("records")
            for b in range(0, len(rows), BLOCK):
                f = out / f"{c}_{b // BLOCK:03d}.npz"
                chunk = rows[b:b + BLOCK]
                if f.exists() and len(np.load(f, allow_pickle=False)["ids"]) == len(chunk):
                    continue
                res = pool.map(one_clip, chunk, chunksize=4)
                offs = np.cumsum([0] + [len(r[1]) for r in res])
                np.savez(f, ids=np.array([r[0] for r in res]), offs=offs, cols=np.array(COLS),
                         vec=np.concatenate([r[1] for r in res]), emb=np.concatenate([r[2] for r in res]))
                print(c, "block", b // BLOCK, f"{min(b + BLOCK, len(rows))}/{len(rows)}", round(time.time() - t0), "s", flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
