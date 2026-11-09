"""Active-speaker faces for MELD (several people on screen): which face track is talking.

  python asd.py                  -> out_dir/asd/boxes/<sample_id>.csv (time_s, x, y, w, h of the speaker's face),
                                    out_dir/asd/summary.csv (per clip: tracks, method, score, differs from largest face)
  python asd.py --show 20        also draws 20 clips to out_dir/asd/check/ (green = chosen, red = largest): look at them
  python asd.py --limit 5        smoke test

Method (lightweight audio-visual synchrony, no extra model):
  1. faces detected at asd.fps with Phase 1's detector (MediaPipe), linked into tracks by box overlap (IoU);
  2. per track, mouth motion = mean absolute change of the mouth region (asd.mouth_band of the face box) between frames;
  3. the audio loudness (RMS) at the same frames; the track whose mouth motion correlates best with the loudness
     is the speaker ("sync"); without usable audio, the track with the most mouth motion ("motion").
Clips with a single face track get no file: their features stay the largest face (the same face).
This is a proxy for a trained active-speaker model (MELD-FAIR uses TalkNet-ASD). To use TalkNet instead, write its
chosen track into the same boxes/<sample_id>.csv format; extract_plus.py <video>@asd reads whatever is there."""
import argparse

import numpy as np
import pandas as pd
from PIL import Image, ImageDraw

from common import load
from data import load_audio, resolve, smoke, table, window


def decode(row, cfg, fps):
    import av
    start, end = window(row, cfg)
    want = start + np.arange(max(1, int((end - start) * fps))) / fps
    frames, times, i = [], [], 0
    with av.open(str(resolve(cfg, row["video_relpath"]))) as c:
        s = c.streams.video[0]
        if start > 0:
            c.seek(int(start / s.time_base), stream=s, backward=True)
        for fr in c.decode(s):
            if fr.time is None:
                continue
            while i < len(want) and fr.time >= want[i] - 1e-3:
                frames.append(fr.to_ndarray(format="rgb24"))
                times.append(float(fr.time))
                i += 1
            if i >= len(want):
                break
    return frames, np.array(times)


def iou(a, b):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    inter = ix * iy
    return inter / max(aw * ah + bw * bh - inter, 1e-9)


def link(dets, thr, max_gap=2):
    """dets: per frame a list of boxes -> tracks [{'f': [frame idx], 'b': [box]}] (greedy, best overlap first)."""
    tracks = []
    for i, boxes in enumerate(dets):
        live = [t for t in tracks if i - t["f"][-1] <= max_gap]
        pairs = sorted(((iou(t["b"][-1], b), ti, bi) for ti, t in enumerate(live) for bi, b in enumerate(boxes)), reverse=True)
        used_t, used_b = set(), set()
        for v, ti, bi in pairs:
            if v < thr or ti in used_t or bi in used_b:
                continue
            live[ti]["f"].append(i)
            live[ti]["b"].append(boxes[bi])
            used_t.add(ti)
            used_b.add(bi)
        tracks += [{"f": [i], "b": [b]} for bi, b in enumerate(boxes) if bi not in used_b]
    return tracks


def mouth(fr, box, band):
    x, y, w, h = box
    H, W = fr.shape[:2]
    y0, y1 = int(max(0, y + band[0] * h)), int(min(H, y + band[1] * h))
    x0, x1 = int(max(0, x)), int(min(W, x + w))
    if y1 - y0 < 2 or x1 - x0 < 2:
        return None
    return np.asarray(Image.fromarray(fr[y0:y1, x0:x1]).convert("L").resize((32, 16)), np.float32)


def motion(frames, t, band):
    """-> per track frame: mouth change since the previous frame (nan when not consecutive)."""
    out = np.full(len(t["f"]), np.nan)
    prev = None
    for k, (i, b) in enumerate(zip(t["f"], t["b"])):
        m = mouth(frames[i], b, band)
        if m is not None and prev is not None and prev[0] == i - 1:
            out[k] = np.abs(m - prev[1]).mean()
        prev = (i, m) if m is not None else None
    return out


def loudness(row, cfg, times, fps):
    start, _ = window(row, cfg)
    wav = load_audio(row, cfg)
    half = int(16000 / fps / 2)
    c = ((times - start) * 16000).astype(int)
    return np.array([np.sqrt(np.mean(wav[max(0, i - half):i + half] ** 2)) if 0 <= i < len(wav) else np.nan for i in c])


def choose(frames, times, tracks, row, cfg):
    a = cfg["up"]["asd"]
    env = None
    if row.get("has_audio"):
        try:
            env = loudness(row, cfg, times, a["fps"])
        except Exception:
            env = None
    best, method, score = None, "motion", np.nan
    scores = []
    for t in tracks:
        mo = motion(frames, t, a["mouth_band"])
        corr = np.nan
        if env is not None:
            e = env[t["f"]]
            ok = np.isfinite(mo) & np.isfinite(e)
            if ok.sum() >= a["min_track"] and mo[ok].std() > 0 and e[ok].std() > 0:
                corr = float(np.corrcoef(mo[ok], e[ok])[0, 1])
        scores.append((corr, float(np.nanmean(mo)) if np.isfinite(mo).any() else 0.0))
    if any(np.isfinite(c) for c, _ in scores):
        best = int(np.nanargmax([c if np.isfinite(c) else -np.inf for c, _ in scores]))
        method, score = "sync", scores[best][0]
    else:
        best = int(np.argmax([m for _, m in scores]))
        score = scores[best][1]
    return best, method, score


def draw(frames, tracks, best, largest, path):
    t = tracks[best]
    i = t["f"][len(t["f"]) // 2]
    img = Image.fromarray(frames[i])
    d = ImageDraw.Draw(img)
    for k, tr in enumerate(tracks):
        if i in tr["f"]:
            x, y, w, h = tr["b"][tr["f"].index(i)]
            col = "lime" if k == best else ("red" if k == largest else "gray")
            d.rectangle([x, y, x + w, y + h], outline=col, width=4 if k == best else 2)
    img.save(path, quality=85)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--show", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    ac = cfg["up"]["asd"]
    import faces as F1
    det = F1._detector(cfg)
    if det is None:
        raise SystemExit("asd.py needs a face detector: set video.face_detector: mediapipe in config.yaml")
    df = smoke(table(cfg), a.limit)
    df = df[df["corpus"].isin(ac["corpora"]) & df["has_video"]]
    out = cfg["out"] / "asd"
    (out / "boxes").mkdir(parents=True, exist_ok=True)
    (out / "check").mkdir(exist_ok=True)
    sf = out / "summary.csv"
    old = pd.read_csv(sf) if sf.exists() else pd.DataFrame(columns=["sample_id"])
    done = set(old["sample_id"].astype(str))
    rows, shown = [], 0
    for n, (_, r) in enumerate(df.iterrows()):
        sid = str(r["sample_id"])
        if sid in done:
            continue
        rec = {"sample_id": sid, "n_frames": 0, "n_tracks": 0, "method": "none", "score": np.nan, "differs_from_largest": False}
        try:
            frames, times = decode(r, cfg, ac["fps"])
            rec["n_frames"] = len(frames)
            dets = [det.boxes(fr) for fr in frames]
            tracks = [t for t in link(dets, ac["iou"]) if len(t["f"]) >= ac["min_track"]]
            rec["n_tracks"] = len(tracks)
            if len(tracks) >= 2:
                best, rec["method"], rec["score"] = choose(frames, times, tracks, r, cfg)
                largest = int(np.argmax([np.mean([b[2] * b[3] for b in t["b"]]) for t in tracks]))
                rec["differs_from_largest"] = best != largest
                t = tracks[best]
                pd.DataFrame({"time_s": times[t["f"]], "x": [b[0] for b in t["b"]], "y": [b[1] for b in t["b"]],
                              "w": [b[2] for b in t["b"]], "h": [b[3] for b in t["b"]]}).to_csv(out / "boxes" / f"{sid}.csv", index=False)
                if shown < a.show:
                    draw(frames, tracks, best, largest, out / "check" / f"{sid}.jpg")
                    shown += 1
            else:
                rec["method"] = "single" if tracks else "no_face"
        except Exception as e:
            rec["method"] = f"error: {e!r}"[:200]
        rows.append(rec)
        if len(rows) % 100 == 0:
            print(f"{n + 1}/{len(df)}", flush=True)
    S = pd.concat([old, pd.DataFrame(rows)], ignore_index=True)
    S.to_csv(sf, index=False)
    multi = S[S["n_tracks"] >= 2]
    print(f"{len(S)} clips: {len(multi)} with >= 2 face tracks; the chosen speaker differs from the largest face in "
          f"{int(multi['differs_from_largest'].astype(bool).sum())}; methods: {S['method'].str.split(':').str[0].value_counts().to_dict()}")
    print(f"-> {out}")


if __name__ == "__main__":
    t = link([[(0, 0, 10, 10), (50, 50, 10, 10)], [(1, 0, 10, 10), (51, 50, 10, 10)], [(2, 1, 10, 10)]], 0.3)
    assert len(t) == 2 and t[0]["f"] == [0, 1, 2] and t[1]["f"] == [0, 1]
    assert abs(iou((0, 0, 10, 10), (5, 0, 10, 10)) - 1 / 3) < 1e-9
    main()
