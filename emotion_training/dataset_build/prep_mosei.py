"""Handbook C3: CMU-MOSEI -> interim manifest (steps EM-1 .. EM-6).

Two modes, chosen automatically:
  skeleton  no CMU_MOSEI_Labels.csd on disk. Inventories the 22,856 raw clips and keeps the
            sentiment-only label.csv columns, with has_emotion=false and the flag
            mosei_labels_pending, so media_qc.py can already run. Never freezable.
  full      the .csd is present. Joins each clip to its label interval (index + duration
            check, handbook EM-4), converts the 6 emotion intensities to one class (C3 rules),
            and diffs the split against the official fold file when that is present too.

Expected inputs (all under F:\\__Downloads\\dataset\\emotion\\CMU_MOSEI\\):
  label.csv                       video_id, clip_id, text, label (=sentiment, -3..3), mode
  Raw/<video_id>/<clip_id>.mp4    clips named by segment index
  labels/CMU_MOSEI_Labels.csd     HDF5: <root>/data/<video_id>/{features (m x 7), intervals (m x 2)}
  labels/cmu_mosei_std_folds.py   standard_train_fold / standard_valid_fold / standard_test_fold
"""
import csv
import subprocess
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

import numpy as np

from common import (BUILD, EMO_RAW, b, blank_row, git_commit, js, now_iso, read_csv, rel, write_csv)

DUR_CACHE = BUILD / "mosei_durations.csv"
SENT_TOL = 0.01      # label.csv sentiment vs csd sentiment, the independent check on a match

ROOT = EMO_RAW / "CMU_MOSEI"
CSD = ROOT / "labels" / "CMU_MOSEI_Labels.csd"
FOLDS = ROOT / "labels" / "cmu_mosei_std_folds.py"
CLASSES = ["angry", "disgust", "fear", "happy", "neutral", "sad", "surprise"]
EMO_ORDER = ["happy", "sad", "anger", "surprise", "disgust", "fear"]      # SDK vector indices 1..6
HARMONISED = {"happy": "happy", "sad": "sad", "anger": "angry", "surprise": "surprise",
              "disgust": "disgust", "fear": "fear"}
SPLIT = {"train": "train", "valid": "val", "val": "val", "test": "test"}

T = 0.23            # presence threshold (C3, Palotti et al.); V-E1 histogram decides what it means
MARGIN = 0.33       # one rater step; dominant class must beat the runner-up by this much
IOU_ACCEPT = 0.8     # handbook EM-5; clip-vs-interval IoU from durations (clip lies inside its interval)
IOU_WEAK = 0.5


def load_labels():
    import h5py
    seq = {}
    with h5py.File(CSD, "r") as h:
        root = h if "data" in h else h[next(iter(h.keys()))]
        data = root["data"]
        for vid in data:
            seq[vid] = (data[vid]["features"][()], data[vid]["intervals"][()])
    return seq


def clip_durations(labels):
    """Video-stream duration of every raw clip via ffprobe (headers only), cached on disk."""
    cache = {}
    if DUR_CACHE.exists():
        cache = {r["clip"]: float(r["dur_s"]) for r in read_csv(DUR_CACHE) if r["dur_s"]}
    todo = [r for r in labels if f"{r['video_id']}/{r['clip_id']}" not in cache]

    def probe(r):
        p = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                            "stream=duration", "-of", "csv=p=0",
                            str(ROOT / "Raw" / r["video_id"] / f"{r['clip_id']}.mp4")],
                           capture_output=True, text=True)
        try:
            return f"{r['video_id']}/{r['clip_id']}", float(p.stdout.strip())
        except ValueError:
            return f"{r['video_id']}/{r['clip_id']}", None

    if todo:
        print(f"probing {len(todo)} clip durations ...", flush=True)
        with ThreadPoolExecutor(8) as ex:
            for k, d in ex.map(probe, todo):
                if d is not None:
                    cache[k] = d
        with open(DUR_CACHE, "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(["clip", "dur_s"])
            w.writerows(sorted(cache.items()))
    return cache


def align(dc, ds, sc, ss, offset, skip=1.5):
    """Monotone alignment of clips (dur dc, sentiment sc) to time-ordered segments (ds, ss).
    Used only for the few videos where clip and segment counts differ. Returns [(i, j)]."""
    n, m = len(dc), len(ds)
    D = np.zeros((n + 1, m + 1))
    D[:, 0] = np.arange(n + 1) * skip
    D[0, :] = np.arange(m + 1) * skip
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            c = abs(dc[i - 1] - ds[j - 1] - offset) + (2.0 if abs(sc[i - 1] - ss[j - 1]) > SENT_TOL else 0.0)
            D[i, j] = min(D[i - 1, j - 1] + c, D[i - 1, j] + skip, D[i, j - 1] + skip)
    i, j, pairs = n, m, []
    while i > 0 and j > 0:
        c = abs(dc[i - 1] - ds[j - 1] - offset) + (2.0 if abs(sc[i - 1] - ss[j - 1]) > SENT_TOL else 0.0)
        if np.isclose(D[i, j], D[i - 1, j - 1] + c):
            pairs.append((i - 1, j - 1)); i -= 1; j -= 1
        elif np.isclose(D[i, j], D[i - 1, j] + skip):
            i -= 1
        else:
            j -= 1
    return pairs[::-1]


def match_labels(labels, seq, durs):
    """EM-4 for this release. The raw clip_id is the rank of the segment in TIME order, while the
    .csd stores a video's segments in arbitrary order, so sorting the segments by start time and
    pairing them with the clips in clip_id order recovers the match. The public raw release is
    known to be misaligned, so every pair is verified (duration and sentiment) before it is used.
    Returns {(video, clip_id): (segment index in the .csd, method)}."""
    by = {}
    for r in labels:
        by.setdefault(r["video_id"], []).append(r)
    # global offset between clip length and interval length, from videos whose counts agree
    diffs = []
    for vid, clips in by.items():
        if vid in seq and len(seq[vid][0]) == len(clips):
            order = np.argsort(seq[vid][1][:, 0], kind="stable")
            for r, k in zip(sorted(clips, key=lambda r: int(r["clip_id"])), order):
                d = durs.get(f"{vid}/{r['clip_id']}")
                if d is not None:
                    diffs.append(d - float(seq[vid][1][k][1] - seq[vid][1][k][0]))
    offset = float(np.median(diffs))
    out = {}
    for vid, clips in by.items():
        clips = sorted(clips, key=lambda r: int(r["clip_id"]))
        if vid not in seq:
            continue
        feats, ivals = seq[vid]
        order = np.argsort(ivals[:, 0], kind="stable")
        if len(clips) == len(order):
            for r, k in zip(clips, order):
                out[(vid, r["clip_id"])] = (int(k), "rank")
        else:
            dc = [durs.get(f"{vid}/{r['clip_id']}", np.nan) for r in clips]
            ds = [float(ivals[k][1] - ivals[k][0]) for k in order]
            pairs = align(dc, ds, [float(r["label"]) for r in clips], [float(feats[k][0]) for k in order], offset)
            for i, j in pairs:
                out[(vid, clips[i]["clip_id"])] = (int(order[j]), "align")
    return out, offset


def load_folds():
    if not FOLDS.exists():
        return None
    ns = {}
    exec(compile(FOLDS.read_text(encoding="utf-8"), str(FOLDS), "exec"), ns)  # plain list assignments
    return {"train": set(ns["standard_train_fold"]), "val": set(ns["standard_valid_fold"]),
            "test": set(ns["standard_test_fold"])}


def convert(vec):
    """vec = (sentiment, happy, sad, anger, surprise, disgust, fear). Returns (rule, label, flags)."""
    sent, s = float(vec[0]), [float(x) for x in vec[1:7]]
    flags = []
    if all(x == 0 for x in s):
        if abs(sent) >= 1:
            flags.append("neutral_sentiment_conflict")
        return "MOSEI-NEU", "neutral", flags
    hits = sorted(((v, n) for v, n in zip(s, EMO_ORDER) if v >= T), reverse=True)
    if not hits:
        return "MOSEI-WEAK", "", flags
    if len(hits) == 1:
        return "MOSEI-SINGLE", HARMONISED[hits[0][1]], flags
    if hits[0][0] - hits[1][0] >= MARGIN - 1e-9:
        flags.append("multilabel_resolved")
        return "MOSEI-DOM", HARMONISED[hits[0][1]], flags
    return "MOSEI-AMBIG", "", flags


def main():
    labels = read_csv(ROOT / "label.csv")
    assert len(labels) == 22856, f"expected 22,856 MOSEI clips, label.csv has {len(labels)}"
    commit, stamp = git_commit(), now_iso()
    seq = load_labels() if CSD.exists() else None
    folds = load_folds() if seq is not None else None
    matches, offset = {}, 0.0
    if seq is not None:
        durs = clip_durations(labels)
        matches, offset = match_labels(labels, seq, durs)
        print(f"matched {len(matches)}/{len(labels)} clips to csd segments "
              f"({sum(m == 'align' for _, m in matches.values())} by alignment); "
              f"median clip-minus-interval duration offset {offset:.3f} s")
    mode = "full" if seq is not None else "skeleton"
    print("mode:", mode, "| fold file:", "present" if folds else "absent")

    rows, hist, stats = [], Counter(), Counter()
    sent_diffs, dur_diffs = [], []
    vid_fold = {}
    for r in labels:
        vid, cid = r["video_id"], r["clip_id"]
        path = ROOT / "Raw" / vid / f"{cid}.mp4"
        if not path.exists():
            raise FileNotFoundError(path)
        sid = f"mosei__{vid}__{cid}"
        # video IDs may contain "__" (e.g. FcAgbLF6__s): parse on the FIRST and LAST "__" only
        assert sid.split("__", 1)[1].rsplit("__", 1) == [vid, cid], sid
        sentiment_v0 = float(r["label"])
        split = SPLIT[r["mode"]]
        flags, role, drop, rule, label, scores = [], "reserve", "", "", "", ""
        has_emo, match_score, label_source = False, "", ""
        meta_extra = {}
        row = blank_row(
            sample_id=sid, corpus="mosei", orig_relpath=rel(path), orig_id=f"{vid}/{cid}",
            person_id=f"mosei:vid:{vid}", group_id=f"mosei:vid:{vid}", language="en",
            has_audio="true", has_video="true", has_text="true", audio_kind="raw", video_kind="raw",
            audio_relpath=rel(path), video_relpath=rel(path), text=r["text"], transcript_source="human",
            emo_classes_available=js(CLASSES), valence=f"{sentiment_v0 / 3:.6f}",
            split=split, split_source="official", build_commit=commit, built_at=stamp,
        )
        if seq is None:
            flags.append("mosei_labels_pending")
            row["corpus_release"] = "mosei_raw_clips+label.csv(sentiment only)"
        else:
            row["corpus_release"] = "mosei_raw_clips+CMU_MOSEI_Labels.csd"
            if folds is not None:
                in_fold = [k for k, v in folds.items() if vid in v]
                vid_fold[vid] = in_fold
                if len(in_fold) != 1:
                    flags.append("mosei_no_fold")
                    drop = "mosei_no_fold"
                elif in_fold[0] != split:
                    flags.append("mosei_fold_mismatch")
                    split = row["split"] = in_fold[0]  # the official fold file wins over label.csv
            hit = matches.get((vid, cid))
            if hit is None:
                flags.append("mosei_unlabelled")
                drop = drop or "mosei_no_label_interval"
            else:
                idx, method = hit
                feats, ivals = seq[vid]
                clip_dur = durs.get(f"{vid}/{cid}", float("nan"))
                ds = float(ivals[idx][1] - ivals[idx][0]) + offset  # expected clip length incl. container padding
                resid = clip_dur - ds
                sdiff = abs(float(feats[idx][0]) - sentiment_v0)
                iou = min(clip_dur, ds) / max(clip_dur, ds) if clip_dur == clip_dur else 0.0
                match_score = f"{iou:.4f}"
                dur_diffs.append(iou)
                sent_diffs.append(sdiff)
                sent_ok = sdiff <= SENT_TOL
                meta_extra.update(match_method=method, dur_resid_s=round(resid, 4), sent_diff=round(sdiff, 4),
                                  csd_segment_index=idx, iou=round(iou, 4))
                if iou < IOU_WEAK or (iou < IOU_ACCEPT and not sent_ok):
                    flags.append("mosei_unlabelled")
                    drop = drop or f"mosei_low_iou_{iou:.2f}"
                else:
                    if iou < IOU_ACCEPT or not sent_ok:
                        flags.append("mosei_weak_match")
                    vec = feats[idx]
                    for n, v in zip(EMO_ORDER, vec[1:7]):
                        hist[(n, round(float(v), 4))] += 1
                    rule, label, f2 = convert(vec)
                    flags += f2
                    scores = js({"sentiment": float(vec[0]), **{n: float(v) for n, v in zip(EMO_ORDER, vec[1:7])}})
                    row["valence"] = f"{float(vec[0]) / 3:.6f}"
                    row["start_s"], row["end_s"] = f"{float(ivals[idx][0]):.4f}", f"{float(ivals[idx][1]):.4f}"
                    row["emo_label_raw"] = rule
                    label_source = "crowd_majority"
                    if label:
                        has_emo, role = True, "train_pool"
        if drop:
            role = "excluded"
        row.update(role=role, has_emotion=b(has_emo), emo_label=label, rule_id=rule,
                   emo_scores_raw=scores, qc_match_score=match_score, label_source=label_source,
                   qc_flags=";".join(flags), drop_reason=drop,
                   meta_raw=js({"video_id": vid, "clip_index": int(cid), "label_csv_sentiment": sentiment_v0,
                                "label_csv_mode": r["mode"], "annotation_v0": r["annotation"], **meta_extra}))
        if role == "excluded":
            row["qc_status"] = "drop"
        rows.append(row)
        stats[(role, rule or "-")] += 1

    write_csv(BUILD / "mosei.csv", rows)
    print("MOSEI rows", len(rows), "| by (role, rule):", sorted(stats.items()))
    print(" splits:", Counter(r["split"] for r in rows))
    if seq is not None:
        values = sorted({v for (_, v) in hist})
        thirds = all(abs(v * 3 - round(v * 3)) < 1e-3 for v in values)
        print(f" V-E1: {len(values)} distinct emotion values; pure multiples of 1/3: {thirds}; smallest non-zero:",
              [v for v in values if v > 0][:6])
        with open(BUILD / "mosei_value_histogram.csv", "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["emotion", "value", "count"])
            for (n, v), c in sorted(hist.items()):
                w.writerow([n, v, c])
        if dur_diffs:
            d = np.array([x for x in dur_diffs if x == x])
            print(f" EM-4 IoU: median {np.median(d):.3f}  p5 {np.percentile(d, 5):.3f}  min {d.min():.2f}; "
                  f"accepted>= {IOU_ACCEPT}: {(d >= IOU_ACCEPT).sum()}, weak>= {IOU_WEAK}: "
                  f"{((d >= IOU_WEAK) & (d < IOU_ACCEPT)).sum()}, rejected: {(d < IOU_WEAK).sum()}")
            sd = np.array(sent_diffs)
            print(f" sentiment cross-check |csd - label.csv|: median {np.median(sd):.4f}  "
                  f"share within 0.01: {(sd <= 0.01).mean():.1%}")
        if folds is not None:
            print(" folds: videos on disk in no fold:", sum(len(v) != 1 for v in vid_fold.values()),
                  "| clips whose label.csv mode disagreed with the fold file:",
                  sum("mosei_fold_mismatch" in r["qc_flags"] for r in rows),
                  "| fold sizes", {k: len(v) for k, v in folds.items()})


if __name__ == "__main__":
    main()
