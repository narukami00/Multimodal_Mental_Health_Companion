"""Handbook C5: RAVDESS -> interim manifest (steps ER-1 .. ER-6).

Audio-visual speech only (modality 01, vocal channel 01). Song and audio-only files stay out.
"""
import re
from collections import Counter

from common import BUILD, EMO_RAW, b, blank_row, git_commit, js, legacy_splits, now_iso, rel, write_csv

ROOT = EMO_RAW / "RAVDESS"
NAME_RE = re.compile(r"^01-01-(0[1-8])-(0[12])-(0[12])-(0[12])-(\d{2})\.mp4$")
EMO_NAME = {"01": "neutral", "02": "calm", "03": "happy", "04": "sad", "05": "angry",
            "06": "fear", "07": "disgust", "08": "surprise"}
CLASSES = ["angry", "disgust", "fear", "happy", "neutral", "sad", "surprise"]


def main():
    files = sorted(ROOT.glob("Video_Speech_Actor_*/Actor_*/*.mp4"))
    files = [f for f in files if not f.name.startswith("._")]
    rows, odd, video_only = [], [], 0
    commit, stamp = git_commit(), now_iso()
    legacy = legacy_splits()
    for f in files:
        m = NAME_RE.match(f.name)
        if not m:
            if f.name.startswith("02-01-"):
                video_only += 1  # video-only speech: excluded by handbook ER-1
            else:
                odd.append(f.name)  # anything unexpected is never silently included
            continue
        emo, inten, stmt, rep, actor = m.groups()
        label = EMO_NAME[emo]
        flags, role, rule, harmonised = [], "reserve", "RAV-RESERVE", label
        if emo == "08":
            role, rule = "train_pool", "RAV-SUR"
        elif emo == "01":
            role, rule = "train_pool", "RAV-NEU"
        elif emo == "02":
            role, rule, harmonised = "train_pool", "RAV-CALM", "neutral"
            flags.append("calm_merged")
        rows.append(blank_row(
            sample_id=f"ravdess__{f.stem}", role=role, corpus="ravdess",
            corpus_release="ravdess_zenodo_1188976_video_speech",
            orig_relpath=rel(f), orig_id=f.stem,
            person_id=f"ravdess:{actor}", group_id=f"ravdess:{actor}",
            gender="m" if int(actor) % 2 else "f", language="en",
            meta_raw=js({"statement": stmt, "repetition": rep, "actor": actor, "intensity_code": inten,
                         "emotion_code": emo, "vocal_channel": "speech", "modality": "av"}),
            has_audio="true", has_video="true", has_text="false", audio_kind="raw", video_kind="raw",
            audio_relpath=rel(f), video_relpath=rel(f), transcript_source="none",
            has_emotion="true", emo_label=harmonised, emo_label_raw="calm" if emo == "02" else label,
            emo_intensity_raw=inten, emo_classes_available=js(CLASSES), label_source="gold_source",
            rule_id=rule, split=legacy[("RAVDESS", f"R{actor}")], split_source="derived",
            qc_flags=";".join(flags), build_commit=commit, built_at=stamp,
        ))
    assert not odd, f"unexpected files under Video_Speech_*: {odd[:5]}"
    assert len(rows) == 1440, f"expected 1,440 RAVDESS AV speech clips, found {len(rows)}"
    write_csv(BUILD / "ravdess.csv", rows)
    print("RAVDESS rows", len(rows), f"(video-only 02-01-* files skipped: {video_only})")
    print(" role x label:", sorted(Counter((r["role"], r["emo_label"]) for r in rows).items()))
    print(" splits:", Counter(r["split"] for r in rows),
          "| test surprise clips:", sum(r["rule_id"] == "RAV-SUR" and r["split"] == "test" for r in rows))


if __name__ == "__main__":
    main()
