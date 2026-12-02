"""Handbook C7 + C10 + F1: merge, QC verdicts, counts, leakage audit, datasheet, checksums.

  python merge_emotion.py                       preview into _build/emotion/preview/ (always allowed)
  python merge_emotion.py --release 1.0.0       write release/emotion/v1.0.0/ (write-once, gated)

QC thresholds live here (not in media_qc.py) so they can change without re-measuring.
"""
import argparse
import csv
import hashlib
import json
import re
import subprocess
from collections import Counter

import pandas as pd

from common import (BUILD, BUILD_VERSION, CLASSES, COLUMNS, COLUMNS_V2, DATA_ROOT, DOCS, LABEL_MAP_VERSION, RELEASE,
                    VALIDATION, git_commit, js, now_iso, read_csv, write_csv)

CORPORA = ["mosei", "cremad", "ravdess", "meld"]   # --v2 appends "iemocap" (see main)
TOO_SHORT_S, TOO_LONG_S = 0.5, 30.0
AV_FLAG_S, AV_DROP_S = 0.2, 1.0
LOW_SPEECH, CLIPPING = 0.2, 0.001
SHARE_FLAG = 0.70
# flags that move qc_status to "flag"; the rest are informational (kept for the datasheet)
QC_FLAGS = {"decode_warn", "av_dur_mismatch", "low_speech", "clipping", "too_long", "too_short", "flv_no_audio",
            "low_face", "multi_face",
            "mosei_weak_match", "cremad_repaired_audio_2020", "meld_audio_disturbance_suspect",
            "meld_desync_reported", "neutral_sentiment_conflict", "partner_overlap_gt50", "dim_out_of_range"}

IEM_LICENCE = "USC IEMOCAP release agreement: research use only, no redistribution (EULA to be filed in docs/)"
IEM_LABEL_MAP = [
    ("IEM-NEU/ANG/SAD/HAP/SUR/FEA/DIS", "iemocap", "neu/ang/sad/hap/sur/fea/dis", "neutral/angry/sad/happy/surprise/fear/disgust",
     "exact", "train_pool", "", "ground truth = evaluator majority; split by whole session"),
    ("IEM-EXC", "iemocap", "exc (excited)", "happy", "merge", "train_pool", "", "user decision; flag excited_merged"),
    ("IEM-FRU", "iemocap", "fru (frustrated)", "", "no hard label", "reserve", "", "raw code and votes kept; 9-class variant is a filter"),
    ("IEM-OTHER", "iemocap", "oth", "", "no hard label", "reserve", "", ""),
    ("IEM-NOCONS", "iemocap", "xxx (no majority)", "", "no hard label", "reserve", "", "raw votes kept in emo_scores_raw"),
]

LICENCE = {
    "mosei": "CC BY-SA 4.0 (HF mirror card) / CC-BY-NC-4.0 for video (audEERING): treat as non-commercial",
    "cremad": "ODbL 1.0 (database) + DbCL 1.0 (contents)",
    "ravdess": "CC BY-NC-SA 4.0",
    "meld": "GPL-3.0 repo; clips are copyrighted TV content: local test use only",
}
LABEL_MAP = [
    ("MOSEI-NEU", "mosei", "all six = 0", "neutral", "derived", "train_pool", "", "flag if |sentiment| >= 1"),
    ("MOSEI-SINGLE", "mosei", "one value >= T", "that class", "rule", "train_pool", "T=0.23", ""),
    ("MOSEI-DOM", "mosei", ">= 2 values >= T, margin >= 0.33", "top class", "rule", "train_pool", "T=0.23", ""),
    ("MOSEI-AMBIG", "mosei", ">= 2 values >= T, margin < 0.33", "", "drop", "reserve", "T=0.23", ""),
    ("MOSEI-WEAK", "mosei", "0 < all values < T", "", "drop", "reserve", "T=0.23", ""),
    ("CREMAD-FEA", "cremad", "FEA", "fear", "exact", "train_pool", "", "crowd multimodal vote = F"),
    ("CREMAD-NEU", "cremad", "NEU", "neutral", "exact", "train_pool", "", "crowd multimodal vote = N"),
    ("CREMAD-RESERVE", "cremad", "ANG/DIS/HAP/SAD", "angry/disgust/happy/sad", "exact", "reserve", "", ""),
    ("RAV-SUR", "ravdess", "08", "surprise", "exact", "train_pool", "", ""),
    ("RAV-NEU", "ravdess", "01", "neutral", "exact", "train_pool", "", ""),
    ("RAV-CALM", "ravdess", "02", "neutral", "merge", "train_pool", "", "team decision; flag calm_merged"),
    ("RAV-RESERVE", "ravdess", "03-07", "happy/sad/angry/fear/disgust", "exact", "reserve", "", ""),
    ("MELD-ALL", "meld", "Neutral/Joy/Sadness/Anger/Fear/Disgust/Surprise",
     "neutral/happy/sad/angry/fear/disgust/surprise", "exact", "standby_test", "", ""),
]


def f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


FACE_LOW, FACE_MULTI = 0.5, 0.5   # single-face ratio < 0.5 -> low_face; multi-face ratio > 0.5 -> multi_face


def apply_face(r, fq):
    """E-QC6: record the single-face ratio; flag (never drop). MELD is multi-party by design: record only."""
    if fq and fq["single_ratio"] == "" and "no frames" in fq.get("error", ""):
        # the annotated time lies beyond the end of the video (IEMOCAP Ses03M_impro07_F023): no pixels exist for this
        # utterance, so has_video must be false. Audio and text stay valid.
        r["has_video"], r["video_kind"], r["video_relpath"] = "false", "none", ""
        r["qc_flags"] = ";".join(filter(None, [r["qc_flags"], "video_frames_unreadable"]))
        if r["role"] != "excluded" and r["qc_status"] == "pass":
            r["qc_status"] = "flag"
        return r
    if not fq or fq["single_ratio"] == "":
        return r
    r["qc_face_ratio"] = fq["single_ratio"]
    if r["corpus"] != "meld":
        flags = [x for x in r["qc_flags"].split(";") if x]
        if float(fq["single_ratio"]) < FACE_LOW:
            flags.append("low_face")
        if float(fq["multi_ratio"]) > FACE_MULTI:
            flags.append("multi_face")
        r["qc_flags"] = ";".join(dict.fromkeys(flags))
        if r["role"] != "excluded" and r["qc_status"] == "pass" and any(x in QC_FLAGS for x in flags):
            r["qc_status"] = "flag"
    return r


def apply_qc_iemocap(r, q, d):
    """IEMOCAP: audio QC from the sentence wav (q), video QC from the shared dialog avi (d). source_sha256 is the
    wav's hash so that 'identical file' checks work per utterance; the dialog hash goes to meta_raw."""
    flags = [x for x in r["qc_flags"].split(";") if x]
    new_drop = ""
    if q is None or d is None:
        flags.append("qc_missing")
        new_drop = "qc_missing"
    else:
        r.update(source_sha256=q["source_sha256"], duration_s=q["ann_dur_s"], audio_sr=q["audio_sr"],
                 audio_channels=q["audio_channels"], video_fps=d["video_fps"], video_w=d["video_w"], video_h=d["video_h"],
                 codec=d["codec"], qc_av_dur_diff_s=q["ann_dur_diff_s"], qc_speech_ratio=q["speech_ratio"],
                 qc_clip_ratio=q["clip_ratio"])
        meta = json.loads(r["meta_raw"])
        meta.update(dialog_sha256=d["source_sha256"], wav_dur_s=q["wav_dur_s"])
        r["meta_raw"] = js(meta)
        ok = q["decode_ok"] == "true" and d["decode_ok"] == "true"
        r["qc_decode_ok"] = "true" if ok else "false"
        if not ok:
            flags.append("decode_fail")
            new_drop = "decode_fail"
        elif q["decode_msgs"] or d["decode_msgs"]:
            flags.append("decode_warn")
        if d["has_video_stream"] != "true":
            flags.append("stream_missing_video")
            new_drop = new_drop or "stream_missing_video"
        dur = f(q["ann_dur_s"])
        if dur is not None and dur < TOO_SHORT_S:
            flags.append("too_short")
            new_drop = new_drop or "too_short"
        if dur is not None and dur > TOO_LONG_S:
            flags.append("too_long")
        dd = f(q["ann_dur_diff_s"])
        if dd is not None and dd > AV_FLAG_S:
            flags.append("av_dur_mismatch")
            if dd > AV_DROP_S:
                new_drop = new_drop or "av_dur_mismatch_gt1s"
        sp, cl = f(q["speech_ratio"]), f(q["clip_ratio"])
        if sp is not None and sp < LOW_SPEECH:
            flags.append("low_speech")
        if cl is not None and cl > CLIPPING:
            flags.append("clipping")
    r["qc_flags"] = ";".join(dict.fromkeys(flags))
    if new_drop:
        r["drop_reason"], r["role"] = new_drop, "excluded"
    if r["role"] == "excluded":
        r["qc_status"] = "drop"
    elif any(x in QC_FLAGS for x in flags):
        r["qc_status"] = "flag"
    else:
        r["qc_status"] = "pass"
    return r


def apply_qc(r, q):
    flags = [x for x in r["qc_flags"].split(";") if x]
    drop = r["drop_reason"]
    new_drop = ""
    if q is None:
        if r["orig_relpath"]:
            flags.append("qc_missing")
            new_drop = "qc_missing"
    else:
        r.update(source_sha256=q["source_sha256"], duration_s=q["duration_s"], audio_sr=q["audio_sr"],
                 audio_channels=q["audio_channels"], video_fps=q["video_fps"], video_w=q["video_w"],
                 video_h=q["video_h"], codec=q["codec"], qc_av_dur_diff_s=q["av_dur_diff_s"],
                 qc_speech_ratio=q["speech_ratio"], qc_clip_ratio=q["clip_ratio"])
        ok = q["decode_ok"] == "true" and q["wav_decode_ok"] in ("", "true")
        r["qc_decode_ok"] = "true" if ok else "false"
        has_a, has_v = q["has_audio_stream"] == "true", q["has_video_stream"] == "true"
        strict = r["corpus"] != "meld"  # MELD video/audio problems are flagged but kept (E-QC2)
        if not ok:
            flags.append("decode_fail")
            new_drop = new_drop or "decode_fail"
        elif q["decode_msgs"]:
            flags.append("decode_warn")
        if r["corpus"] == "cremad":
            if not has_a:
                flags.append("flv_no_audio")  # audio comes from the WAV for CREMA-D
            if q["wav_decode_ok"] == "false" or not q["audio_sr"]:
                flags.append("stream_missing_audio")
                new_drop = new_drop or "stream_missing_audio"
        elif not has_a:
            flags.append("stream_missing_audio")
            if strict:
                new_drop = new_drop or "stream_missing_audio"
        if not has_v:
            flags.append("stream_missing_video")
            if strict:
                new_drop = new_drop or "stream_missing_video"
        d = f(q["duration_s"])
        if d is not None and d < TOO_SHORT_S:
            flags.append("too_short")
            if strict:  # MELD standby: flag only, so the official test set stays intact
                new_drop = new_drop or "too_short"
        if d is not None and d > TOO_LONG_S:
            flags.append("too_long")
        dd = f(q["av_dur_diff_s"])
        if dd is not None and dd > AV_FLAG_S:
            flags.append("av_dur_mismatch")
            if dd > AV_DROP_S and strict:
                new_drop = new_drop or "av_dur_mismatch_gt1s"
        sp, cl = f(q["speech_ratio"]), f(q["clip_ratio"])
        if sp is not None and sp < LOW_SPEECH:
            flags.append("low_speech")
        if cl is not None and cl > CLIPPING:
            flags.append("clipping")
    r["qc_flags"] = ";".join(dict.fromkeys(flags))
    if new_drop and not drop:
        r["drop_reason"], r["role"] = new_drop, "excluded"
    if r["role"] == "excluded":
        r["qc_status"] = "drop"
    elif any(x in QC_FLAGS for x in flags):
        r["qc_status"] = "flag"
    else:
        r["qc_status"] = "pass"
    return r


MIN_DUP_WORDS = 8
SPLIT_PRIORITY = {"test": 0, "val": 1, "train": 2}


def norm_text(t):
    t = re.sub(r"&gt;|&amp;|&lt;", " ", t.lower())
    return " ".join(re.sub(r"[^a-z0-9 ]", "", t).split())


def dedupe_cross_split(rows):
    """Identical content (same file hash, or same long MOSEI transcript) in several of train/val/test is
    leakage. Keep the copy in the highest-priority split (test > val > train); exclude the others."""
    live = [r for r in rows if r["role"] in ("train_pool", "reserve") and r["split"] in SPLIT_PRIORITY
            and r["corpus"] != "meld"]
    keys = {}
    for r in live:
        ks = []
        if r["source_sha256"]:
            ks.append("h:" + r["source_sha256"])
        if r["corpus"] == "mosei":
            nt = norm_text(r["text"])
            if len(nt.split()) >= MIN_DUP_WORDS:
                ks.append("t:" + nt)
        for k in ks:
            keys.setdefault(k, []).append(r)
    n = 0
    for k, grp in keys.items():
        best = min(SPLIT_PRIORITY[r["split"]] for r in grp)
        if len({r["split"] for r in grp}) < 2:
            continue
        for r in grp:
            if SPLIT_PRIORITY[r["split"]] > best and r["role"] != "excluded":
                r["role"], r["qc_status"] = "excluded", "drop"
                r["drop_reason"] = "duplicate_content_cross_split"
                r["qc_flags"] = ";".join(filter(None, [r["qc_flags"], "dup_cross_split"]))
                n += 1
    return n


def flag_script_repeats(rows):
    """IEMOCAP scripts are performed in every session, so the same line can sit in train and test. Mark those
    utterances (informational: audio and video are different performances; only the TEXT modality is affected)."""
    live = [r for r in rows if r["corpus"] == "iemocap" and r["role"] in ("train_pool", "reserve")]
    by = {}
    for r in live:
        nt = norm_text(r["text"])
        if len(nt.split()) >= MIN_DUP_WORDS:
            by.setdefault(nt, []).append(r)
    n = 0
    for grp in by.values():
        if len({r["split"] for r in grp}) > 1:
            for r in grp:
                r["qc_flags"] = ";".join(filter(None, [r["qc_flags"], "text_repeat_cross_split"]))
                n += 1
    return n


def md_table(df):
    cols = list(df.columns)
    out = ["| " + " | ".join(map(str, cols)) + " |", "|" + "---|" * len(cols)]
    for _, row in df.iterrows():
        out.append("| " + " | ".join(str(v) for v in row) + " |")
    return "\n".join(out)


def leakage(df):
    res = []

    def add(cid, name, bad, detail, must_zero=True):
        res.append({"check": cid, "name": name, "violations": bad, "detail": detail,
                    "status": ("PASS" if bad == 0 else "FAIL") if must_zero else "REPORT"})

    labelled = df[df.role.isin(["train_pool", "reserve"]) & df.split.isin(["train", "val", "test"])]
    g = labelled.groupby("group_id").split.nunique()
    bad = g[g > 1]
    add("L1", "group_id in more than one split (train/val/test)", len(bad), ",".join(bad.index[:10]))
    withhash = df[df.source_sha256 != ""]
    dup = withhash[withhash.duplicated("source_sha256", keep=False)]
    cross = dup.groupby("source_sha256").corpus.nunique()
    add("L4a", "identical source files (SHA-256) in more than one corpus", int((cross > 1).sum()),
        ",".join(dup[dup.source_sha256.isin(cross[cross > 1].index)].sample_id[:6]))
    live = df[df.role.isin(["train_pool", "reserve"]) & df.split.isin(["train", "val", "test"])]
    lh = live[live.source_sha256 != ""]
    sp = lh.groupby("source_sha256").split.nunique()
    add("L4b", "identical source files in more than one of train/val/test (after dedupe)", int((sp > 1).sum()), "")
    mt = live[(live.corpus == "mosei")].assign(nt=lambda x: x.text.map(norm_text))
    mt = mt[mt.nt.str.split().str.len() >= MIN_DUP_WORDS]
    st = mt.groupby("nt").split.nunique()
    add("L5b", f"MOSEI transcripts (>= {MIN_DUP_WORDS} words) in more than one split (after dedupe)", int((st > 1).sum()), "")
    md = dup[dup.corpus == "meld"]
    add("L4c", "MELD standby files duplicated inside MELD (report only)", int(md.source_sha256.nunique()),
        "known property of the show's repeated scenes; MELD is never trained on", False)
    ie = live[live.corpus == "iemocap"].assign(nt=lambda x: x.text.map(norm_text))
    if len(ie):
        ie = ie[ie.nt.str.split().str.len() >= MIN_DUP_WORDS]
        s = ie.groupby("nt").split.nunique()
        rep = ie[ie.nt.isin(s[s > 1].index)]
        add("L5c", f"IEMOCAP transcripts (>= {MIN_DUP_WORDS} words) shared by more than one split (scripts repeat across sessions)",
            int((s > 1).sum()), f"{len(rep)} utterances affected ({len(rep) / len(ie):.1%} of long utterances); report only", False)
    sb = df[(df.role == "standby_test") & (df.split != "external")]
    add("L10", "standby rows outside split=external", len(sb), "")
    sp = df[(df.split == "external") & (~df.role.isin(["standby_test", "excluded"]))]
    add("L10b", "split=external rows that are not standby", len(sp), "")
    add("L5", "near-duplicate audio (Chromaprint)", 0, "NOT RUN: fpcalc not installed; open item", False)
    add("L6", "MAS vs MOSEI YouTube ID overlap", 0, "NOT RUN: MAS not obtained yet (stress head)", False)
    mism = df[(df.has_emotion == "true") != (df.emo_label != "")]
    add("E-QC8a", "has_emotion disagrees with emo_label being non-empty", len(mism), "")
    badlab = df[(df.emo_label != "") & ~df.emo_label.isin(CLASSES)]
    add("E-QC8b", "emo_label outside the 7-class vocabulary", len(badlab), "")
    mask = df[(df.has_depression != "false") | (df.has_stress != "false")]
    add("E-QC12a", "has_depression/has_stress not false", len(mask), "")
    txt = df[df.corpus.isin(["cremad", "ravdess"]) & (df.has_text != "false")]
    add("E-QC12b", "CREMA-D/RAVDESS rows with has_text true", len(txt), "")
    add("L11", "corpus-ID probe hand-off", 0,
        "dataset provides `corpus` and `split`; training team logs a linear probe with the first model", False)
    return pd.DataFrame(res)


def share_table(df):
    tp = df[(df.role == "train_pool") & (df.split == "train")]
    t = tp.groupby(["emo_label", "corpus"]).size().unstack(fill_value=0)
    share = t.div(t.sum(axis=1), axis=0)
    out = []
    for lab in t.index:
        top = share.loc[lab].idxmax()
        out.append({"class": lab, **{c: int(t.loc[lab, c]) for c in t.columns},
                    "total": int(t.loc[lab].sum()), "top_corpus": top,
                    "top_share": round(float(share.loc[lab, top]), 3),
                    "flag_gt_70pct": bool(share.loc[lab, top] > SHARE_FLAG)})
    return pd.DataFrame(out)


def datasheet(df, share, qc_rep, leak, version, notes):
    src = []
    for c in CORPORA:
        d = df[df.corpus == c]
        if d.empty:
            continue
        drops = Counter(d[d.role == "excluded"].drop_reason.str.split(":").str[0])
        src.append({"corpus": c, "release": d.corpus_release.iloc[0], "licence": LICENCE[c],
                    "groups": d.group_id.nunique(), "rows": len(d),
                    "train_pool": int((d.role == "train_pool").sum()), "reserve": int((d.role == "reserve").sum()),
                    "standby": int((d.role == "standby_test").sum()),
                    "excluded": int((d.role == "excluded").sum()),
                    "drops": "; ".join(f"{k} x{v}" for k, v in drops.most_common(4))})
    return f"""---
title: emotion head dataset (emotion_v{version})
license: research-only, non-redistributable media (most restrictive of: CC BY-NC-SA 4.0, CC-BY-NC-4.0, ODbL, GPL-3.0 TV content)
task_categories: [audio-classification, video-classification, text-classification]
modalities: [audio, video, text]
build_version: {version}
label_map_version: {LABEL_MAP_VERSION}
build_commit: {git_commit()}
built_at: {now_iso()}
---

# Datasheet: emotion head, v{version}

Generated by `scripts/emotion_v1/merge_emotion.py` from the manifests in `_build/emotion/`. Numbers in this
file are computed; prose marked **TODO** needs a human before the release is frozen.

## 1. Motivation
Emotion head of a three-head (emotion, depression, stress) omni-model. Seven classes:
neutral, happy, sad, angry, fear, disgust, surprise.

Owner: {notes['owner']['owner']}. Contact: {notes['owner']['contact']}. Funding: {notes['owner']['funding']}.

## 2. Composition
{notes.get('status_note', '')}

### Sources (rows by role)
{md_table(pd.DataFrame(src))}

### Corpus x class share in the training split (train_pool, split=train)
Classes where one corpus supplies more than {int(SHARE_FLAG * 100)}% are flagged: corpus identity predicts the label there.

{md_table(share)}

### Modality availability
All train_pool and standby rows have audio and video. Text exists for MOSEI and MELD only
(`has_text=false` for CREMA-D and RAVDESS: fixed sentences carry no emotion information).
Missing labels are empty cells with `has_emotion=false`; no row encodes "missing" as neutral.

### Full counts
`counts.csv` (rows and distinct groups, by role, corpus, split and class).

## 3. Collection process
Original collection, as published (see the papers: Cao et al. 2014 CREMA-D; Livingstone and Russo 2018 RAVDESS;
Poria et al. 2019 MELD; Zadeh et al. 2018 CMU-MOSEI):
- CREMA-D: 91 actors reading 12 sentences in six emotions, crowd-rated.
- RAVDESS: 24 actors, two sentences, audio-visual speech used here.
- MELD: utterances from the TV series Friends, labelled by three annotators.
- CMU-MOSEI: YouTube monologues; three MTurk workers rated each sentence for six emotions on a 0-3 scale.

Consent and ethics statements per corpus, and how and when the team obtained each one, come from the owner:

{notes['owner_sources']}

Acquisition records: `docs/raw_inventory.csv`.

## 4. Preprocessing, cleaning, labelling
- Raw data was never modified. Every row records the SHA-256 of its source file.
- Label map: `label_map.csv` (version {LABEL_MAP_VERSION}); every labelled row has a `rule_id`.
- CREMA-D: fear and neutral only enter `train_pool`, filtered to clips whose audio-visual crowd majority equals the
  intended emotion (votes recomputed from `finishedResponses.csv`: the mirror has no `processedResults/`). Other
  emotions are `reserve`. Four files that do not match their filename are excluded; the 28 files repaired in 2020 are
  kept and flagged `cremad_repaired_audio_2020`.
- RAVDESS: audio-visual speech only. surprise and neutral are `train_pool`; calm is merged into neutral (team
  decision, flag `calm_merged` makes the "calm excluded" ablation a filter); other emotions are `reserve`.
- MELD: all rows `standby_test`, `split=external`, never trained or tuned on. Corrupt/missing clips excluded.
- QC thresholds: duration < {TOO_SHORT_S}s dropped, > {TOO_LONG_S}s flagged; |audio-video| > {AV_FLAG_S}s flagged, > {AV_DROP_S}s
  dropped (not MELD); speech ratio < {LOW_SPEECH} and clipping > {CLIPPING:.1%} flagged. Speech ratio is a heuristic energy VAD.
{notes['face_note']}
{notes['cremad_note']}
{notes['mosei_note']}
{notes['iemocap_note']}

### QC outcomes
{md_table(qc_rep)}

## 5. Uses
Intended: research on the emotion head. Not intended: clinical use, commercial deployment, individual-level decisions.
Known shortcuts: corpus identity (acted fear/surprise vs in-the-wild MOSEI); MOSEI label noise (Krippendorff alpha 0.02
fear, 0.09 surprise); no speaker IDs in MOSEI (video is the group); calm to neutral is a team decision with no published standard.

### Leakage audit
{md_table(leak)}

## 6. Distribution
Not distributed. Only scripts, ID/timestamp manifests and split files may be shared, and only where source terms allow.

## 7. Maintenance
Versioning: major = label map / threshold / split protocol change; minor = corpus or rows added; patch = QC fixes.
Owner and contact: {notes['owner']['owner']} / {notes['owner']['contact']}. Change log: v{version} first build.

## Appendix: facts verified during this build, and what is still open
{notes['verified']}
"""


def legacy_diff(df):
    lm = {}
    for r in read_csv(DATA_ROOT / "manifest.csv"):
        if r["corpus"] == "CMU_MOSEI":
            lm[f"mosei__{r['group']}__{r['sample_id'][len(r['group']) + 1:]}"] = r["split"]
        elif r["corpus"] == "CREMA-D":
            lm[f"cremad__{r['sample_id']}"] = r["split"]
        elif r["corpus"] == "RAVDESS" and r["note"] == "speech":
            lm[f"ravdess__{r['sample_id']}"] = r["split"]
    d = df[df.sample_id.isin(lm)].assign(legacy=lambda x: x.sample_id.map(lm))
    return d[d.split != d.legacy][["sample_id", "split", "legacy"]]


OWNER_FILE = DOCS / "datasheet_owner.json"
PLACEHOLDER = "NEEDS_OWNER_INPUT"


def load_owner():
    """Owner, contact, funding and per-corpus consent/acquisition text come from the team, never from this script."""
    o = {"owner": PLACEHOLDER, "contact": PLACEHOLDER, "funding": PLACEHOLDER}
    sources = {c: PLACEHOLDER for c in CORPORA}
    if OWNER_FILE.exists():
        j = json.loads(OWNER_FILE.read_text(encoding="utf-8"))
        o.update({k: j[k] for k in o if k in j})
        sources.update(j.get("sources", {}))
    o["sources"] = sources
    return o


def pct(a, b):
    return f"{100 * a / b:.1f}%" if b else "n/a"


def build_notes(df, pending, owner):
    n = {"owner": owner, "status_note": "**Preview build: MOSEI emotion labels pending; not a release.**" if pending else ""}
    n["owner_sources"] = "\n".join(f"- {c}: {owner['sources'].get(c, PLACEHOLDER)}" for c in CORPORA)
    # faces
    v = df[(df.role != "excluded") & (df.video_relpath != "")]
    measured = v[v.qc_face_ratio != ""]
    lines = [f"- Face presence (E-QC6): OpenCV Haar frontal-face detector on 5 sampled frames per clip; coarse screen only "
             f"(misses profile and tilted faces), flags never drop rows. Measured {len(measured)} of {len(v)} clips."]
    for c in CORPORA:
        s = measured[measured.corpus == c]
        if len(s):
            fr = pd.to_numeric(s.qc_face_ratio)
            lines.append(f"  - {c}: mean single-face ratio {fr.mean():.2f}; `low_face` {int(s.qc_flags.str.contains('low_face').sum())}, "
                         f"`multi_face` {int(s.qc_flags.str.contains('multi_face').sum())}"
                         + (" (MELD: record only, multi-party by design)" if c == "meld" else ""))
    n["face_note"] = "\n".join(lines)
    # CREMA-D
    c = df[df.corpus == "cremad"]
    parts = []
    for lab in ("fear", "neutral"):
        s = c[c.emo_label == lab]
        parts.append(f"{lab} {int((s.role == 'train_pool').sum())} of {len(s)} clips kept ({pct((s.role == 'train_pool').sum(), len(s))})")
    n["cremad_note"] = ("- CREMA-D crowd filter (audio-visual majority equals intended emotion; votes recomputed from "
                        "`finishedResponses.csv`): " + "; ".join(parts) + ".")
    # MOSEI
    m = df[df.corpus == "mosei"]
    if len(m):
        matched = int((m.start_s != "").sum())
        iou = pd.to_numeric(m.qc_match_score, errors="coerce")
        sd = pd.to_numeric(m.meta_raw.map(lambda s: json.loads(s).get("sent_diff")), errors="coerce").dropna()
        rules = m[m.rule_id != ""].rule_id.value_counts().to_dict()
        why = m[m.drop_reason != ""].drop_reason.str.replace(r"_[0-9.]+$", "", regex=True).value_counts().to_dict()
        hist = BUILD / "mosei_value_histogram.csv"
        vals = sorted({float(r["value"]) for r in read_csv(hist)}) if hist.exists() else []
        n["mosei_note"] = (
            f"- MOSEI join (EM-1..EM-6): the raw clip_id is the rank of a segment in time order, not an index into the label "
            f"file (which stores a video's segments in arbitrary order). Segments are sorted by start time and paired with "
            f"clips in clip_id order (alignment fallback for the few videos with unequal counts), then verified. "
            f"{matched} of {len(m)} clips matched; clip-vs-interval IoU median {iou.median():.3f}; label.csv sentiment equals "
            f"the label-file sentiment on {pct((sd <= 0.01).sum(), len(sd))} of matched clips; "
            f"{int(m.qc_flags.str.contains('mosei_weak_match').sum())} weak matches flagged; exclusions: {why}.\n"
            f"- MOSEI label values (V-E1): {len(vals)} distinct emotion values, multiples of 1/6 (smallest non-zero "
            f"{vals[1] if len(vals) > 1 else 'n/a'}); the full histogram is in `mosei_value_histogram.csv`. With T=0.23, "
            f"values of 1/6 count as absent, so T differs from 'any value > 0'. Rules applied (rows): {rules}.\n"
            f"- Cross-split duplicates: identical files or long identical MOSEI transcripts in several splits are kept only in "
            f"the highest-priority split (test > val > train): {int(m.qc_flags.str.contains('dup_cross_split').sum())} MOSEI clips excluded.")
    else:
        n["mosei_note"] = ""
    ie = df[df.corpus == "iemocap"]
    if len(ie):
        raw = ie.emo_label_raw.value_counts().to_dict()
        n["iemocap_note"] = (
            f"- IEMOCAP ({len(ie)} utterances, 10 actors in 5 dyads, scripted and improvised): split by whole session "
            f"(sessions 1-3 train, 4 val, 5 test; `fold` = session). Ground truth = evaluator majority; **excited -> happy** "
            f"(`excited_merged`, {raw.get('exc', 0)} clips); frustrated ({raw.get('fru', 0)}), other ({raw.get('oth', 0)}) and "
            f"no-consensus ({raw.get('xxx', 0)}) keep their raw code and every evaluator's votes but get no hard label. "
            f"Video exists only per dialog (split screen): utterance video = dialog avi + start/end, speaker crop = rule in "
            f"`meta_raw.crop`; `source_sha256` is the sentence wav's hash (dialog hash in `meta_raw.dialog_sha256`). "
            f"Valence/arousal/dominance ratings (1-5, evaluator averages) are rescaled to -1..1 in `dim_*` (raw in `dim_raw`). "
            f"{int(ie.qc_flags.str.contains('partner_overlap_gt50').sum())} utterances overlap partner speech by more than 50% "
            f"(`partner_overlap_gt50`); the Haar face detector misses many marker-wearing, downward-looking faces, so `low_face` "
            f"is frequent.")
    else:
        n["iemocap_note"] = ""
    n["verified"] = "\n".join([
        "- V-E1 verified: MOSEI emotion values are multiples of 1/6, not pure thirds.",
        "- V-E2 verified: official folds hold 2,249 / 300 / 678 videos; 3,224 of the 3,225 on-disk videos are in a fold "
        "(`-NFrJFQijFE` is in none and is excluded); label.csv splits agree with the folds.",
        "- V-E3 verified: raw MOSEI clips are named by time-order rank, not by start/end time.",
        "- V-E4 verified: CREMA-D has 7,442 clips, 1,271 per ANG/DIS/FEA/HAP/SAD and 1,087 NEU. The mirror has no "
        "`processedResults/` (no `summaryTable.csv`), so votes were recomputed; README lists 28 repaired and 4 mislabelled files.",
        "- V-E5 partly verified: MELD missing dev clip is `dia110_utt7`; test clips are in `output_repeated_splits_test`. "
        "Speaker overlap across MELD splits was not checked (open, report-only).",
        "- Open: Chromaprint near-duplicate audio (L5, `fpcalc` not installed; transcript and hash duplicate checks were run instead); "
        "licence texts as actually received (V-X1); MOSEI licence is ambiguous (CC BY-SA 4.0 on the HF mirror card vs CC-BY-NC-4.0 for video): treated as non-commercial."])
    return n


def standby_card(df, version):
    s = df[df.corpus == "meld"]
    ok = s[s.role == "standby_test"]
    split = ok.meta_raw.map(lambda x: json.loads(x)["meld_split"])
    dist = ok[split == "test"].emo_label.value_counts().to_dict()
    flags = Counter(f for x in s.qc_flags for f in x.split(";") if f)
    return f"""# Standby card: MELD (emotion_v{version})

Role: `standby_test`, `split=external`. **Never used for training, validation, tuning or threshold selection.**
Source: MELD.Raw (Poria et al. 2019), Friends TV dialogue; clips are copyrighted, local test use only.

- Rows: {len(s)} in the CSVs; {len(ok)} usable (official test {int((split == 'test').sum())}, dev {int((split == 'dev').sum())}, train {int((split == 'train').sum())}).
- Excluded: {dict(Counter(s[s.role == 'excluded'].drop_reason))}.
- Label map: one-to-one (Joy to happy, Sadness to sad, Anger to angry; others unchanged), rule `MELD-ALL`.
- Official test distribution used here: {dist}. Fear and disgust per-class results will be unstable; label agreement Fleiss kappa 0.43.
- Flags: {dict(flags)}. `meld_multiparty_video` is on every row: speaker localisation and face cropping are pipeline tasks.
- Short clips (< 0.5 s) are flagged `too_short`, not dropped, to keep the official test set intact.
- Duplicate files inside MELD (repeated scenes) are reported by leakage check L4c.
"""


def write_raw_inventory(df):
    p = DOCS / "raw_inventory.csv"
    if p.exists():
        return
    DOCS.mkdir(exist_ok=True)
    rows = [["item", "path", "source", "first_seen_or_downloaded", "size_bytes", "sha256", "note"]]
    rows.append(["CMU_MOSEI_Labels.csd", "emotion/CMU_MOSEI/labels/CMU_MOSEI_Labels.csd",
                 "https://huggingface.co/datasets/reeha-parkar/cmu-mosei-comp-seq (data/CMU_MOSEI_Labels.csd)", "2026-10-04",
                 "23254352", "fba2589e91b6f325e82a524e0ce958efd565715f9aec1a490c4a542f5073fb4e", "unofficial HF mirror"])
    rows.append(["cmu_mosei_std_folds.py", "emotion/CMU_MOSEI/labels/cmu_mosei_std_folds.py",
                 "https://github.com/CMU-MultiComp-Lab/CMU-MultimodalSDK (cmu_mosei_std_folds.py)", "2026-10-04", "46028",
                 "4e13a2f538cf02ab56144eb2a91ca48a4024ce64faaae790ab9ff1c3f399b473", "official SDK file"])
    for c, folder in [("mosei", "emotion/CMU_MOSEI/Raw"), ("cremad", "emotion/crema-d-mirror"),
                      ("ravdess", "emotion/RAVDESS"), ("meld", "emotion/MELD.Raw")]:
        rows.append([f"{c} (extracted corpus)", folder, "pre-existing on disk; original archive not kept here",
                     "before 2026-10-03 (team status file)", "", "",
                     f"{int((df.corpus == c).sum())} rows in the manifest; per-file SHA-256 is in manifest `source_sha256`"])
    with open(p, "w", newline="", encoding="utf-8") as f:
        csv.writer(f).writerows(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--release", metavar="VERSION")
    ap.add_argument("--v2", action="store_true", help="include IEMOCAP and the dimensional columns (emotion v2.0.0)")
    args = ap.parse_args()
    version = args.release or ("2.0.0" if args.v2 else BUILD_VERSION)
    commit, stamp = git_commit(), now_iso()
    cols = COLUMNS
    if args.v2:
        CORPORA.append("iemocap")
        LICENCE["iemocap"] = IEM_LICENCE
        LABEL_MAP.extend(IEM_LABEL_MAP)
        cols = COLUMNS_V2

    rows = []
    for c in CORPORA:
        p = BUILD / f"{c}.csv"
        if p.exists():
            rows += read_csv(p)
    for r in rows:  # v1 corpora have no dimensional ratings
        for k in cols:
            r.setdefault(k, "false" if k == "has_dim" else "")
    qc_path = BUILD / "media_qc.csv"
    qc = {r["sample_id"]: r for r in read_csv(qc_path)} if qc_path.exists() else {}
    iq_path, id_path = BUILD / "media_qc_iemocap.csv", BUILD / "media_qc_iemocap_dialogs.csv"
    iq = {r["sample_id"]: r for r in read_csv(iq_path)} if iq_path.exists() else {}
    idl = {r["orig_relpath"]: r for r in read_csv(id_path)} if id_path.exists() else {}
    rows = [apply_qc_iemocap(r, iq.get(r["sample_id"]), idl.get(r["orig_relpath"])) if r["corpus"] == "iemocap"
            else apply_qc(r, qc.get(r["sample_id"])) for r in rows]
    face = {}
    for fp in (BUILD / "face_qc.csv", BUILD / "face_qc_iemocap.csv"):
        if fp.exists():
            face.update({r["sample_id"]: r for r in read_csv(fp)})
    rows = [apply_face(r, face.get(r["sample_id"])) for r in rows]
    n_dedup = dedupe_cross_split(rows)
    print(f"cross-split duplicate rows excluded: {n_dedup}")
    print(f"IEMOCAP utterances flagged text_repeat_cross_split: {flag_script_repeats(rows)}")
    for r in rows:
        r.update(build_commit=commit, built_at=stamp, build_version=version)
    dups = [k for k, v in Counter(r["sample_id"] for r in rows).items() if v > 1]
    assert not dups, f"duplicate sample_ids: {dups[:5]}"

    df = pd.DataFrame(rows, columns=cols).fillna("")
    pending = int(df.qc_flags.str.contains("mosei_labels_pending").sum())
    counts = (df.assign(emo_label=df.emo_label.replace("", "(none)"))
              .groupby(["role", "corpus", "split", "emo_label"])
              .agg(rows=("sample_id", "size"), groups=("group_id", "nunique")).reset_index())
    share = share_table(df)
    qc_rep = (df[df.qc_flags != ""].assign(code=lambda d: d.qc_flags.str.split(";")).explode("code")
              .groupby(["corpus", "code"]).size().reset_index(name="rows"))
    drops = (df[df.role == "excluded"].assign(code=lambda d: d.drop_reason.str.split(":").str[0])
             .groupby(["corpus", "code"]).size().reset_index(name="rows_excluded"))
    qc_rep = qc_rep.merge(drops, on=["corpus", "code"], how="outer").fillna(0)
    qc_rep[["rows", "rows_excluded"]] = qc_rep[["rows", "rows_excluded"]].astype(int)
    leak = leakage(df)
    diff = legacy_diff(df)

    owner = load_owner()
    notes = build_notes(df, pending, owner)
    out = BUILD / ("preview_v2" if args.v2 else "preview") if not args.release else RELEASE / f"v{version}"
    if args.release:
        if out.exists():
            raise SystemExit(f"{out} already exists: releases are write-once")
        problems = []
        if pending:
            problems.append(f"{pending} MOSEI rows still have mosei_labels_pending")
        failed = list(leak[leak.status == "FAIL"].check)
        if failed:
            problems.append(f"leakage checks failed: {failed}")
        vid = df[(df.role != "excluded") & (df.video_relpath != "")]
        missing_face = int((vid.qc_face_ratio == "").sum())
        if missing_face:
            problems.append(f"face pass incomplete: {missing_face} clips without qc_face_ratio (run face_qc.py)")
        blanks = [k for k in ("owner", "contact", "funding") if owner[k] == PLACEHOLDER] + \
                 [f"sources.{c}" for c in CORPORA if owner["sources"][c] == PLACEHOLDER]
        if blanks:
            problems.append(f"datasheet owner info missing ({', '.join(blanks)}): fill {OWNER_FILE}")
        if problems:
            raise SystemExit("cannot freeze: " + "; ".join(problems))
    out.mkdir(parents=True, exist_ok=True)
    write_raw_inventory(df)
    (out / "standby_meld.md").write_text(standby_card(df, version), encoding="utf-8")

    write_csv(out / "manifest.csv", df.to_dict("records"), columns=cols)
    df[["sample_id", "role", "corpus", "group_id", "split", "split_source", "split_seed"]].to_csv(
        out / "splits.csv", index=False)
    with open(out / "label_map.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        w.writerow(["rule_id", "corpus", "raw_label", "harmonised_label", "mapping_type", "role", "threshold",
                    "rationale", "version"])
        for lm_row in LABEL_MAP:
            w.writerow([*lm_row, LABEL_MAP_VERSION])
    counts.to_csv(out / "counts.csv", index=False)
    share.to_csv(out / "corpus_class_share.csv", index=False)
    qc_rep.to_csv(out / "qc_report.csv", index=False)
    diff.to_csv(out / "legacy_split_diff.csv", index=False)
    (out / "DATASHEET.md").write_text(datasheet(df, share, qc_rep, leak, version, notes), encoding="utf-8")
    VALIDATION.mkdir(exist_ok=True)
    tag = "v" + version if args.release else ("preview_v2" if args.v2 else "preview")
    leak.to_csv(VALIDATION / f"leakage_emotion_{tag}.csv", index=False)

    if args.release:
        lines = [f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}" for p in sorted(out.iterdir())]
        (out / "CHECKSUMS.sha256").write_text("\n".join(lines) + "\n")
        for p in out.iterdir():
            subprocess.run(["attrib", "+R", str(p)], capture_output=True)

    print("wrote", out)
    print(df.groupby("role").size().to_string())
    print("\nleakage:\n", leak[["check", "violations", "status"]].to_string(index=False))
    print("\ncorpus share (train split):\n", share.to_string(index=False))
    print("\nlegacy split diff rows:", len(diff))


if __name__ == "__main__":
    main()
