"""One face pipeline for every visual encoder: detect, crop a square around the largest face (with margin), resize.

Detector (video.face_detector):
  mediapipe  MediaPipe face detection (Apache-2.0, fine for the app). Uses the Tasks API (mediapipe >= 0.10.30 removed
             the old "solutions" API); the old API is used if that is what is installed. The Tasks model file
             (blaze_face_short_range.tflite) is downloaded once to out_dir/face_model/ unless video.face_model points
             to it. If MediaPipe is configured but cannot run, extraction STOPS (it would otherwise lose all faces).
  none       centre square of every frame (no detection); every frame counts as a face.
A frame where the detector finds no face gets the centre crop and has_face = False (masked out in pooling).
Limit: the LARGEST face is used. In MELD (several people on screen) that is not always the speaker; the research
report's fix is active-speaker detection (MELD-FAIR: SCRFD + TalkNet-ASD), not implemented here."""
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image

MODEL_URL = ("https://storage.googleapis.com/mediapipe-models/face_detector/blaze_face_short_range/float16/latest/"
             "blaze_face_short_range.tflite")
_DET = None


class _Tasks:
    def __init__(self, path):
        import mediapipe as mp
        from mediapipe.tasks import python as mpt
        from mediapipe.tasks.python import vision
        self.mp = mp
        opts = vision.FaceDetectorOptions(base_options=mpt.BaseOptions(model_asset_path=str(path)),
                                          min_detection_confidence=0.5)
        self.det = vision.FaceDetector.create_from_options(opts)

    def boxes(self, fr):
        img = self.mp.Image(image_format=self.mp.ImageFormat.SRGB, data=np.ascontiguousarray(fr))
        return [(d.bounding_box.origin_x, d.bounding_box.origin_y, d.bounding_box.width, d.bounding_box.height)
                for d in self.det.detect(img).detections]


class _Legacy:
    def __init__(self):
        import mediapipe as mp
        self.det = mp.solutions.face_detection.FaceDetection(model_selection=1, min_detection_confidence=0.5)

    def boxes(self, fr):
        h, w = fr.shape[:2]
        res = self.det.process(fr)
        return [(d.location_data.relative_bounding_box.xmin * w, d.location_data.relative_bounding_box.ymin * h,
                 d.location_data.relative_bounding_box.width * w, d.location_data.relative_bounding_box.height * h)
                for d in (res.detections or [])]


def _detector(cfg):
    global _DET
    v = cfg["video"]
    if v.get("face_detector", "none") != "mediapipe":
        return None
    if _DET is None:
        errors = []
        try:
            path = v.get("face_model") or Path(cfg.get("out_dir", ".")) / "face_model" / "blaze_face_short_range.tflite"
            path = Path(path)
            if not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                urllib.request.urlretrieve(MODEL_URL, path)
            _DET = _Tasks(path)
        except Exception as e:
            errors.append(f"Tasks API: {e!r}")
            try:
                _DET = _Legacy()
            except Exception as e2:
                errors.append(f"solutions API: {e2!r}")
        if _DET is None:
            raise SystemExit("video.face_detector is mediapipe but MediaPipe cannot run:\n  " + "\n  ".join(errors)
                             + "\nInstall mediapipe (and download the model file to video.face_model if the download "
                               "is blocked), or set video.face_detector: none to use centre crops.")
    return _DET


def square(box, w, h, margin):
    x, y, bw, bh = box
    cx, cy, s = x + bw / 2, y + bh / 2, max(bw, bh) * margin
    s = max(1.0, min(s, w, h))
    x0 = int(round(min(max(cx - s / 2, 0), w - s)))
    y0 = int(round(min(max(cy - s / 2, 0), h - s)))
    return x0, y0, int(round(s))


def crop_faces(frames, cfg):
    """frames (n, H, W, 3) uint8 -> (n, size, size, 3) uint8, has_face (n,) bool."""
    v = cfg["video"]
    det = _detector(cfg)
    out, has = [], []
    for fr in frames:
        h, w = fr.shape[:2]
        boxes = det.boxes(fr) if det is not None else []
        if boxes:
            x0, y0, s = square(max(boxes, key=lambda b: b[2] * b[3]), w, h, v["margin"])
        else:
            s = min(h, w)
            x0, y0 = (w - s) // 2, (h - s) // 2
        crop = Image.fromarray(fr[y0:y0 + s, x0:x0 + s]).resize((v["size"], v["size"]), Image.BILINEAR)
        out.append(np.asarray(crop))
        has.append(bool(boxes) or det is None)          # no detector configured: centre crops count as faces
    return np.stack(out), np.array(has, bool)


if __name__ == "__main__":
    assert square((10, 10, 20, 40), 100, 100, 1.25) == (0, 5, 50)
    assert square((90, 90, 20, 20), 100, 100, 1.0) == (80, 80, 20)
    fr = np.zeros((3, 120, 160, 3), np.uint8)
    c, h = crop_faces(fr, {"video": {"face_detector": "none", "size": 64, "margin": 1.25}})
    assert c.shape == (3, 64, 64, 3) and h.all()
    print("faces.py ok")
