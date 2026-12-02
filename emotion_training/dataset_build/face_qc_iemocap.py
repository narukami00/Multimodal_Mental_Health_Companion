"""Face presence for IEMOCAP utterances (E-QC6), measured in the SPEAKER'S panel of the shared dialog video.

For each utterance: 5 frames evenly spaced inside [start_s, end_s] of the dialog avi, cropped to the speaker's panel
(crop stored in meta_raw by prep_iemocap.py: the mocap-wearing actor is the LEFT panel), Haar frontal-face detector.
Records single/any/multi-face ratios exactly like face_qc.py; flags are applied in the merge, never drop rows.
Work is grouped by dialog so each avi is opened once. Resumable per dialog.
Run (global python, needs opencv with the Haar cascade): python face_qc_iemocap.py [--workers 4]
"""
import argparse
import csv
import json
from collections import defaultdict
from multiprocessing import Pool

import cv2

from common import BUILD, DATA_ROOT, read_csv

OUT = BUILD / "face_qc_iemocap.csv"
FIELDS = ["sample_id", "n_frames", "single_ratio", "any_ratio", "multi_ratio", "error"]
N_FRAMES = 5
_cascade = None


def _init():
    global _cascade
    cv2.setNumThreads(1)
    _cascade = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
    assert not _cascade.empty()


def one_dialog(args):
    relpath, utts = args
    out = []
    cap = cv2.VideoCapture(str(DATA_ROOT / relpath))
    fps = cap.get(cv2.CAP_PROP_FPS) or 29.97
    for u in utts:
        o = dict.fromkeys(FIELDS, "")
        o["sample_id"] = u["sample_id"]
        try:
            c = json.loads(u["meta_raw"])["crop"]
            s, e = float(u["start_s"]), float(u["end_s"])
            counts = []
            for k in range(N_FRAMES):
                t = s + (e - s) * (0.1 + 0.8 * k / (N_FRAMES - 1))
                cap.set(cv2.CAP_PROP_POS_FRAMES, int(t * fps))
                ok, fr = cap.read()
                if not ok:
                    continue
                g = cv2.cvtColor(fr[c["y"]:c["y"] + c["h"], c["x"]:c["x"] + c["w"]], cv2.COLOR_BGR2GRAY)
                counts.append(len(_cascade.detectMultiScale(g, 1.1, 5, minSize=(30, 30))))
            if not counts:
                o["error"] = "no frames read"
            else:
                n = len(counts)
                o.update(n_frames=n, single_ratio=round(sum(x == 1 for x in counts) / n, 3),
                         any_ratio=round(sum(x >= 1 for x in counts) / n, 3),
                         multi_ratio=round(sum(x > 1 for x in counts) / n, 3))
        except Exception as ex:
            o["error"] = f"{type(ex).__name__}: {ex}"
        out.append(o)
    cap.release()
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=4)
    a = ap.parse_args()
    rows = read_csv(BUILD / "iemocap.csv")
    done = {r["sample_id"] for r in read_csv(OUT)} if OUT.exists() else set()
    by = defaultdict(list)
    for r in rows:
        if r["sample_id"] not in done:
            by[r["orig_relpath"]].append(r)
    print(len(done), "done;", sum(len(v) for v in by.values()), "utterances in", len(by), "dialogs to do", flush=True)
    new = not OUT.exists()
    with open(OUT, "a", newline="", encoding="utf-8") as f, Pool(a.workers, initializer=_init) as pool:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        if new:
            w.writeheader()
        for i, res in enumerate(pool.imap_unordered(one_dialog, list(by.items())), 1):
            w.writerows(res)
            f.flush()
            if i % 10 == 0:
                print(" dialogs", i, "/", len(by), flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()
