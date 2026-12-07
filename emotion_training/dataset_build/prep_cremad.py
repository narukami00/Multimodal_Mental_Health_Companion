"""Handbook C4: CREMA-D -> interim manifest (steps EC-1 .. EC-8).

The mirror on disk has no processedResults/ folder, so the crowd votes are recomputed from
finishedResponses.csv by the same recipe as processFinishedResponses.R (drop practice and
repeated answers, drop responses whose first click took > 10 s), tallied per clip and per
presentation type (1 voice, 2 face, 3 audio-visual).
"""
import re
from collections import Counter, defaultdict

import pandas as pd

from common import BUILD, EMO_RAW, b, blank_row, git_commit, js, legacy_splits, now_iso, rel, write_csv

ROOT = EMO_RAW / "crema-d-mirror"
NAME_RE = re.compile(r"^(\d{4})_([A-Z]{3})_([A-Z]{3})_([A-Z]{2})$")
EMO = {"ANG": "angry", "DIS": "disgust", "FEA": "fear", "HAP": "happy", "NEU": "neutral", "SAD": "sad"}
VOTE_LETTER = {"ANG": "A", "DIS": "D", "FEA": "F", "HAP": "H", "NEU": "N", "SAD": "S"}
SELECTED = {"FEA": "CREMAD-FEA", "NEU": "CREMAD-NEU"}  # team decision: fear + neutral

# README: files whose audio was missing until 2020-12-16 and was repaired (28), and four files
# that do not match their filename. The 4 are excluded; the 28 are kept but flagged, and the
# media QC pass confirms the audio is really there.
REPAIRED_2020 = """1005_IWW_DIS_XX 1007_IWL_HAP_XX 1037_DFA_ANG_XX 1037_WSI_DIS_XX 1037_WSI_FEA_XX
1037_WSI_SAD_XX 1039_IWL_SAD_XX 1039_WSI_SAD_XX 1045_ITS_HAP_XX 1045_WSI_DIS_XX 1046_TIE_HAP_XX
1058_IEO_SAD_HI 1061_TIE_ANG_XX 1063_IEO_DIS_HI 1067_IEO_FEA_LO 1068_IEO_SAD_MD 1070_IWL_SAD_XX
1071_WSI_ANG_XX 1072_WSI_ANG_XX 1073_MTI_SAD_XX 1075_IWW_DIS_XX 1075_WSI_DIS_XX 1076_ITH_HAP_XX
1076_ITH_NEU_XX 1076_TAI_NEU_XX 1079_IWL_ANG_XX 1079_TAI_DIS_XX 1091_IWW_FEA_XX""".split()
MISMATCHED = {
    "1076_MTI_NEU_XX": "very short, no audio",
    "1076_MTI_SAD_XX": "error picture, no audio, very short",
    "1064_TIE_SAD_XX": "file has no duration",
    "1064_IEO_DIS_MD": "about 1 minute long, contains all displays",
}


def tabulate_votes():
    fr = pd.read_csv(ROOT / "finishedResponses.csv", dtype=str)
    fe = pd.read_csv(ROOT / "finishedEmoResponses.csv", dtype=str)
    key = ["sessionNums", "queryType", "questNum"]
    slow = fe[fe["ttr"].astype(float) > 10000][key].drop_duplicates()
    slow["_slow"] = 1
    fr = fr.merge(slow, on=key, how="left")
    n_slow = int(fr["_slow"].notna().sum())
    fr = fr[fr["_slow"].isna() & ~fr["clipName"].str.endswith("practice")]
    votes = defaultdict(lambda: defaultdict(Counter))  # clip -> querytype -> Counter(letter)
    for clip, qt, emo in zip(fr["clipName"], fr["queryType"], fr["respEmo"]):
        votes[clip][qt][emo] += 1
    return votes, n_slow, len(fr)


def top_vote(counter):
    """Return (letter or 'tie', agreement, n). A tie for first place has no majority vote."""
    n = sum(counter.values())
    if n == 0:
        return "", None, 0
    ranked = counter.most_common()
    if len(ranked) > 1 and ranked[0][1] == ranked[1][1]:
        return "tie", ranked[0][1] / n, n
    return ranked[0][0], ranked[0][1] / n, n


def main():
    wavs = {p.stem for p in (ROOT / "AudioWAV").glob("*.wav") if not p.name.startswith("._")}
    flvs = {p.stem for p in (ROOT / "VideoFlash").glob("*.flv") if not p.name.startswith("._")}
    stray = sorted(p.name for p in (ROOT / "VideoFlash").iterdir() if p.suffix != ".flv")
    names = sorted(wavs | flvs)
    assert len(names) == 7442, f"expected 7,442 CREMA-D clips, found {len(names)}"

    votes, n_slow, n_votes = tabulate_votes()
    demo = pd.read_csv(ROOT / "VideoDemographics.csv", dtype=str).set_index("ActorID")
    legacy = legacy_splits()
    commit, stamp = git_commit(), now_iso()

    rows, crowd_stats = [], Counter()
    for name in names:
        m = NAME_RE.match(name)
        if not m:
            raise ValueError(f"unparseable CREMA-D name {name}")
        actor, sent, emo, level = m.groups()
        d = demo.loc[actor]
        per_type = votes.get(name, {})
        mm_vote, mm_agree, mm_n = top_vote(per_type.get("3", Counter()))
        pooled = Counter()
        for c in per_type.values():
            pooled.update(c)
        pooled_vote, _, pooled_n = top_vote(pooled)
        intended = VOTE_LETTER[emo]

        flags, role, drop, rule = [], "reserve", "", "CREMAD-RESERVE"
        if name not in wavs or name not in flvs:
            flags.append("cremad_pair_missing")
        if name in MISMATCHED:
            flags.append("cremad_known_issue")
            role, drop = "excluded", f"cremad_known_issue: {MISMATCHED[name]}"
        if name in REPAIRED_2020:
            flags.append("cremad_repaired_audio_2020")
        agrees = mm_vote == intended
        if not agrees:
            flags.append("crowd_disagrees")
        if emo in SELECTED:
            rule = SELECTED[emo]
            if role != "excluded":
                role = "train_pool" if agrees else "reserve"
        crowd_stats[(emo, "agree" if agrees else "disagree")] += 1

        scores = {"multimodal": dict(per_type.get("3", {})), "voice": dict(per_type.get("1", {})),
                  "face": dict(per_type.get("2", {})), "pooled_vote": pooled_vote}
        r = blank_row(
            sample_id=f"cremad__{name}", role=role, corpus="cremad",
            corpus_release="crema-d-mirror_gitlab_2020-12-16fix_votes_recomputed",
            orig_relpath=rel(ROOT / "VideoFlash" / f"{name}.flv"), orig_id=name,
            person_id=f"cremad:{actor}", group_id=f"cremad:{actor}",
            gender={"Male": "m", "Female": "f"}.get(d["Sex"], "unknown"), age=d["Age"], language="en",
            meta_raw=js({"sentence": sent, "race": d["Race"], "ethnicity": d["Ethnicity"],
                         "sex_raw": d["Sex"], "crowd_filter": "multimodal_sole_majority",
                         "pooled_responses": pooled_n}),
            has_audio=b(name in wavs), has_video=b(name in flvs), has_text="false",
            audio_kind="raw" if name in wavs else "none", video_kind="raw" if name in flvs else "none",
            audio_relpath=rel(ROOT / "AudioWAV" / f"{name}.wav") if name in wavs else "",
            video_relpath=rel(ROOT / "VideoFlash" / f"{name}.flv") if name in flvs else "",
            transcript_source="none",
            has_emotion="true", emo_label=EMO[emo], emo_label_raw=emo, emo_scores_raw=js(scores),
            emo_agreement="" if mm_agree is None else f"{mm_agree:.4f}", emo_intensity_raw=level,
            emo_classes_available=js(sorted(EMO.values())), label_source="gold_source", rule_id=rule,
            split=legacy[("CREMA-D", f"C{actor}")], split_source="derived",
            qc_flags=";".join(flags), drop_reason=drop,
            build_commit=commit, built_at=stamp,
        )
        if role == "excluded":
            r["qc_status"] = "drop"
        rows.append(r)

    write_csv(BUILD / "cremad.csv", rows)
    by_role = Counter((r["emo_label"], r["role"]) for r in rows)
    print(f"CREMA-D rows {len(rows)}; stray non-flv in VideoFlash: {stray}")
    print(f"votes: {n_votes} kept responses, {n_slow} dropped as slow (>10 s)")
    for emo in SELECTED:
        a, d_ = crowd_stats[(emo, "agree")], crowd_stats[(emo, "disagree")]
        print(f"crowd filter {emo}: {a} agree / {d_} disagree ({a / (a + d_):.1%} kept)")
    for k in sorted(by_role):
        print(" ", k, by_role[k])
    print("splits (rows):", Counter(r["split"] for r in rows))


if __name__ == "__main__":
    main()
