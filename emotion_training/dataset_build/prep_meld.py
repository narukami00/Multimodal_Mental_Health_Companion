"""Handbook C9: MELD standby test (steps MS-1 .. MS-6). Never trained on, never tuned on."""
import csv
import json
from collections import Counter

from common import BUILD, EMO_RAW, blank_row, git_commit, js, now_iso, rel, write_csv

ROOT = EMO_RAW / "MELD.Raw"
CLIPS = {"train": ROOT / "train" / "train_splits",
         "dev": ROOT / "dev" / "dev_splits_complete",
         "test": ROOT / "test" / "output_repeated_splits_test"}
CSVS = {"train": ROOT / "train" / "train_sent_emo.csv",
        "dev": ROOT / "dev_sent_emo.csv",
        "test": ROOT / "test_sent_emo.csv"}
MAP = {"neutral": "neutral", "joy": "happy", "sadness": "sad", "anger": "angry",
       "fear": "fear", "disgust": "disgust", "surprise": "surprise"}
MAIN_CAST = {"Chandler", "Joey", "Monica", "Phoebe", "Rachel", "Ross"}
CORRUPT = {("train", 125, 3)}            # team status: undecodable
DESYNC_DIALOGUES = {241, 757, 485}       # MELD issue #9 (split not stated there; flagged in all splits)
SUSPECT_BYTES = 2.5 * 1024 * 1024        # large train files with reported audio disturbances
CLASSES = sorted(set(MAP.values()))


def main():
    commit, stamp = git_commit(), now_iso()
    rows, unresolved = [], []
    for split, folder in CLIPS.items():
        with open(CSVS[split], newline="", encoding="utf-8") as f:
            for r in csv.DictReader(f):
                d, u = int(r["Dialogue_ID"]), int(r["Utterance_ID"])
                path = folder / f"dia{d}_utt{u}.mp4"
                emo_raw = r["Emotion"].strip()
                key = f"{split}_dia{d}_utt{u}"
                exists = path.exists()
                if not exists:
                    unresolved.append(key)  # MS-1: logged, never dropped silently
                flags, role, drop = ["meld_multiparty_video"], "standby_test", ""
                size = path.stat().st_size if exists else 0
                if (split, d, u) in CORRUPT:
                    flags.append("meld_corrupt")
                if split == "train" and size > SUSPECT_BYTES:
                    flags.append("meld_audio_disturbance_suspect")
                if d in DESYNC_DIALOGUES:
                    flags.append("meld_desync_reported")
                if not exists:
                    role, drop = "excluded", "meld_missing_clip"
                elif "meld_corrupt" in flags:
                    role, drop = "excluded", "meld_corrupt"
                speaker = r["Speaker"].strip()
                row = blank_row(
                    sample_id=f"meld__{key}", role=role, corpus="meld", corpus_release="MELD.Raw",
                    orig_relpath=rel(path) if exists else "", orig_id=key,
                    person_id=f"meld:{speaker}", group_id=f"meld:{speaker}", language="en",
                    session_id=f"s{r['Season']}e{r['Episode']}",
                    meta_raw=js({"meld_split": split, "dialogue_id": d, "utterance_id": u,
                                 "season": r["Season"], "episode": r["Episode"],
                                 "start": r["StartTime"], "end": r["EndTime"],
                                 "sentiment": r["Sentiment"], "sr_no": r["Sr No."],
                                 "meld_main_cast": speaker in MAIN_CAST, "file_bytes": size}),
                    has_audio="true", has_video="true", has_text="true", audio_kind="raw", video_kind="raw",
                    audio_relpath=rel(path) if exists else "", video_relpath=rel(path) if exists else "",
                    text=r["Utterance"], transcript_source="human",
                    has_emotion="true", emo_label=MAP[emo_raw.lower()], emo_label_raw=emo_raw,
                    emo_classes_available=js(CLASSES), label_source="crowd_majority", rule_id="MELD-ALL",
                    split="external", split_source="official",
                    qc_flags=";".join(flags), drop_reason=drop, build_commit=commit, built_at=stamp,
                )
                if role == "excluded":
                    row["qc_status"] = "drop"
                rows.append(row)
    write_csv(BUILD / "meld.csv", rows)
    by = Counter((json.loads(r["meta_raw"])["meld_split"], r["role"]) for r in rows)
    print("MELD rows", len(rows), "| unresolved:", unresolved)
    print(" rows per (meld_split, role):", sorted(by.items()))
    usable = sum(r["role"] == "standby_test" for r in rows)
    print(f" usable standby rows: {usable} (handbook: 13,706)")
    print(" flags:", Counter(f for r in rows for f in r["qc_flags"].split(";") if f))


if __name__ == "__main__":
    main()
