"""IEMOCAP -> interim manifest for emotion v2.0.0 (not part of v1.0.0).

Decisions (user, 2026-10-05): train_pool split by whole session; excited -> happy (flag excited_merged);
frustrated, other and no-consensus (xxx) keep their raw label but get no hard label (role reserve).
Not covered by the handbook, so every choice here is recorded in docs/decision_log.md.

Layout used: <root>/SessionN/dialog/{EmoEvaluation,transcriptions,avi/DivX}/ and SessionN/sentences/wav/<dialog>/<utt>.wav
Video exists only per dialog (split screen, 720x480): the markered actor is always in the LEFT panel, so a speaker's
face crop is a rule (stored in meta_raw.crop), and no media is written (start_s/end_s cut the dialog avi).
"""
import re
from collections import Counter

import pandas as pd

from common import (BUILD, COLUMNS_V2, EMO_RAW, b, blank_row, git_commit, js, now_iso, rel, write_csv)

ROOT = EMO_RAW / "IEMOCAP_full_release" / "IEMOCAP_full_release"
HDR = re.compile(r"^\[(\d+\.\d+) - (\d+\.\d+)\]\t(\S+)\t(\w+)\t\[([\d.]+), ([\d.]+), ([\d.]+)\]")
CAT = re.compile(r"^C-([EFM]\d):\t([^\t]*);\t")
ATTR = re.compile(r"^A-([EFM]\d):\tval\s+([\d.]+);\s*act\s+([\d.]+);\s*dom\s+([\d.]+);")
TRANS = re.compile(r"^(\S+) \[[\d.]+-[\d.]+\]: (.*)$")
CODE = {"Neutral": "neu", "Anger": "ang", "Happiness": "hap", "Sadness": "sad", "Frustration": "fru",
        "Excited": "exc", "Fear": "fea", "Surprise": "sur", "Disgust": "dis", "Other": "oth"}
# raw ground-truth code -> (harmonised label or "", rule_id)
MAP = {"neu": ("neutral", "IEM-NEU"), "ang": ("angry", "IEM-ANG"), "sad": ("sad", "IEM-SAD"),
       "hap": ("happy", "IEM-HAP"), "exc": ("happy", "IEM-EXC"), "sur": ("surprise", "IEM-SUR"),
       "fea": ("fear", "IEM-FEA"), "dis": ("disgust", "IEM-DIS"),
       "fru": ("", "IEM-FRU"), "oth": ("", "IEM-OTHER"), "xxx": ("", "IEM-NOCONS")}
CLASSES = ["angry", "disgust", "fear", "happy", "neutral", "sad", "surprise"]
SPLIT = {1: "train", 2: "train", 3: "train", 4: "val", 5: "test"}   # whole sessions; fold = session number
# measured on 13 dialogs (all 720x480): content rows 121..359, left panel x 6..354, right panel x 363..713
CROP = {"left": {"x": 6, "y": 121, "w": 348, "h": 238}, "right": {"x": 364, "y": 121, "w": 348, "h": 238}}
OVERLAP_FLAG = 0.5


def sc(x):  # 1..5 -> -1..1, clipped (a handful of averages fall outside 1..5)
    return max(-1.0, min(1.0, (float(x) - 3) / 2))


def parse_dialog(path):
    utts, cur = [], None
    for line in open(path, encoding="latin-1"):
        m = HDR.match(line)
        if m:
            cur = dict(start=float(m[1]), end=float(m[2]), utt=m[3], gt=m[4], V=float(m[5]), A=float(m[6]),
                       D=float(m[7]), votes={}, selfv={}, dims={})
            utts.append(cur)
            continue
        if cur is None:
            continue
        c = CAT.match(line)
        if c:
            labs = [x.strip() for x in c[2].split(";") if x.strip()]
            (cur["votes"] if c[1][0] == "E" else cur["selfv"])[c[1]] = labs
            continue
        a = ATTR.match(line)
        if a and a[1][0] == "E":
            cur["dims"][a[1]] = [float(a[2]), float(a[3]), float(a[4])]
    return utts


def main():
    commit, stamp = git_commit(), now_iso()
    rows, flags_count = [], Counter()
    for ev in sorted(ROOT.glob("Session*/dialog/EmoEvaluation/Ses*.txt")):
        dialog = ev.stem
        sess = int(ev.parts[-4].replace("Session", ""))
        sdir = ROOT / f"Session{sess}"
        utts = parse_dialog(ev)
        text = {}
        for line in open(sdir / "dialog" / "transcriptions" / f"{dialog}.txt", encoding="latin-1"):
            m = TRANS.match(line)
            if m:
                text[m[1]] = m[2].strip()
        avi = sdir / "dialog" / "avi" / "DivX" / f"{dialog}.avi"
        assert avi.exists(), avi
        marker = dialog[5]  # F or M: the actor wearing mocap markers, always in the left panel
        for u in utts:
            spk = u["utt"].rsplit("_", 1)[1][0]
            wav = sdir / "sentences" / "wav" / dialog / f"{u['utt']}.wav"
            assert wav.exists(), wav
            dur = u["end"] - u["start"]
            ov = sum(max(0.0, min(u["end"], o["end"]) - max(u["start"], o["start"]))
                     for o in utts if o["utt"].rsplit("_", 1)[1][0] != spk)
            ov_frac = min(1.0, ov / dur) if dur > 0 else 0.0
            label, rule = MAP[u["gt"]]
            flags = []
            if u["gt"] == "exc":
                flags.append("excited_merged")
            if ov_frac > OVERLAP_FLAG:
                flags.append("partner_overlap_gt50")
            if not all(1 <= v <= 5 for v in (u["V"], u["A"], u["D"])):
                flags.append("dim_out_of_range")
            firsts = [CODE.get(v[0], "?") for v in u["votes"].values() if v]
            agree = (sum(f == u["gt"] for f in firsts) / len(firsts)) if firsts and u["gt"] != "xxx" else None
            panel = "left" if spk == marker else "right"
            role = "train_pool" if label else "reserve"
            row = blank_row(
                sample_id=f"iemocap__{u['utt']}", role=role, corpus="iemocap",
                corpus_release="iemocap_full_release_2014-08", orig_relpath=rel(avi), orig_id=u["utt"],
                start_s=f"{u['start']:.4f}", end_s=f"{u['end']:.4f}", person_id=f"iemocap:Ses{sess:02d}{spk}",
                group_id=f"iemocap:ses{sess:02d}", session_id=dialog, gender=spk.lower(), language="en",
                meta_raw=js({"dialog": dialog, "session": sess, "speaker": spk, "markered_actor": marker,
                             "panel": panel, "crop": CROP[panel], "crop_note": "measured on 13 dialogs, 720x480",
                             "kind": "impro" if "impro" in dialog else "script",
                             "partner_overlap_frac": round(ov_frac, 3), "sentence_wav": rel(wav)}),
                has_audio="true", has_video="true", has_text="true", audio_kind="raw", video_kind="raw",
                audio_relpath=rel(wav), video_relpath=rel(avi), text=text.get(u["utt"], ""),
                transcript_source="human", duration_s=f"{dur:.4f}",
                has_emotion=b(bool(label)), emo_label=label, emo_label_raw=u["gt"],
                emo_scores_raw=js({"evaluators": u["votes"], "self": u["selfv"], "n_evaluators": len(u["votes"])}),
                emo_agreement="" if agree is None else f"{agree:.4f}",
                emo_classes_available=js(CLASSES), label_source="crowd_majority", rule_id=rule,
                split=SPLIT[sess], split_source="derived", fold=str(sess),
                qc_flags=";".join(flags), build_commit=commit, built_at=stamp,
            )
            row.update(has_dim="true", dim_valence=f"{sc(u['V']):.4f}", dim_arousal=f"{sc(u['A']):.4f}",
                       dim_dominance=f"{sc(u['D']):.4f}", dim_source="iemocap_avg_of_evaluators",
                       dim_raw=js({"V": u["V"], "A": u["A"], "D": u["D"], "scale": "1-5", "per_evaluator": u["dims"]}))
            rows.append(row)
            flags_count.update(flags)
    ids = Counter(r["sample_id"] for r in rows)
    assert max(ids.values()) == 1 and len(rows) == 10039, f"expected 10,039 unique utterances, got {len(rows)}"
    write_csv(BUILD / "iemocap.csv", rows, columns=COLUMNS_V2)
    df = pd.DataFrame(rows)
    print("IEMOCAP rows", len(df), "| flags:", dict(flags_count))
    print(df.groupby(["role", "emo_label_raw"]).size().unstack(0).fillna(0).astype(int).to_string())
    print("train_pool by split x label:")
    print(df[df.role == "train_pool"].groupby(["split", "emo_label"]).size().unstack(0).fillna(0).astype(int).to_string())


if __name__ == "__main__":
    main()
