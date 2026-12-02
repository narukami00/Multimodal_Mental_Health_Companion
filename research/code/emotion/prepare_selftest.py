"""Checks prepare.py end to end on tiny fake copies of the five corpora (their real folder layouts and file formats).
No real data or GPU needed; needs ffmpeg (or pip install imageio-ffmpeg) to make the fake videos.

  python prepare_selftest.py"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import pandas as pd
import soundfile as sf
import yaml

HERE = Path(__file__).parent
SR = 16000


def wav(p, sec=1.5, silent=False):
    p.parent.mkdir(parents=True, exist_ok=True)
    t = np.arange(int(sec * SR)) / SR
    sf.write(p, np.zeros_like(t) if silent else 0.3 * np.sin(2 * np.pi * 220 * t), SR)


def mp4(ffmpeg, p, sec=2.0, audio=True):
    p.parent.mkdir(parents=True, exist_ok=True)
    cmd = [ffmpeg, "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", f"testsrc=size=64x64:rate=10:duration={sec}"]
    if audio:
        cmd += ["-f", "lavfi", "-i", f"sine=frequency=330:duration={sec}", "-c:a", "aac"]
    subprocess.run(cmd + ["-c:v", "mpeg4", "-shortest", str(p)], check=True)


def fake(root, ffmpeg):
    # CREMA-D: 6 actors x 6 emotions, WAVs + a few FLV-era videos (mp4 here) + demographics
    c = root / "CREMA-D"
    for a in range(1001, 1007):
        for e in ("ANG", "DIS", "FEA", "HAP", "NEU", "SAD"):
            wav(c / "AudioWAV" / f"{a}_DFA_{e}_XX.wav", silent=(a == 1006 and e == "SAD"))
    mp4(ffmpeg, c / "VideoMP4" / "1001_DFA_ANG_XX.mp4")
    (c / "VideoDemographics.csv").write_text("ActorID,Age,Sex,Race,Ethnicity\n" +
                                             "".join(f"{a},30,{'Male' if a % 2 else 'Female'},x,y\n" for a in range(1001, 1007)))
    # RAVDESS: 6 actors x 8 emotions audio-only WAVs; one take only as a silent-track video (audio must be extracted)
    r = root / "RAVDESS"
    for a in range(1, 7):
        for e in range(1, 9):
            wav(r / f"Actor_{a:02d}" / f"03-01-{e:02d}-01-01-01-{a:02d}.wav")
    mp4(ffmpeg, r / "Video_Speech_Actor_01" / "Actor_01" / "01-01-03-01-01-01-01.mp4")
    mp4(ffmpeg, r / "Video_Speech_Actor_01" / "Actor_01" / "01-01-04-02-01-01-01.mp4", audio=False)   # no 03 file, no audio
    wav(r / "Actor_01" / "03-02-03-01-01-01-01.wav")                                                  # song: skipped
    # IEMOCAP: 2 sessions, one dialogue each
    for s in (1, 2):
        sess = root / "IEMOCAP_full_release" / f"Session{s}"
        dlg = f"Ses0{s}F_impro01"
        ev, tr = [], []
        for i, (spk, emo) in enumerate([("F", "neu"), ("M", "ang"), ("F", "exc"), ("M", "fru"), ("F", "sad"), ("M", "xxx")]):
            utt = f"{dlg}_{spk}{i:03d}"
            wav(sess / "sentences" / "wav" / dlg / f"{utt}.wav")
            ev.append(f"[{i * 2:.4f} - {i * 2 + 1.5:.4f}]\t{utt}\t{emo}\t[2.5000, 3.0000, 2.0000]")
            tr.append(f"{utt} [{i * 2:07.4f}-{i * 2 + 1.5:07.4f}]: Utterance number {i}.")
        (sess / "dialog" / "EmoEvaluation").mkdir(parents=True, exist_ok=True)
        (sess / "dialog" / "EmoEvaluation" / f"{dlg}.txt").write_text("% header\n\n" + "\n\n".join(ev) + "\n")
        (sess / "dialog" / "transcriptions").mkdir(parents=True, exist_ok=True)
        (sess / "dialog" / "transcriptions" / f"{dlg}.txt").write_text("\n".join(tr) + "\n")
    # MOSEI: 3 videos (one without the official WAV), .csd labels, segmented transcripts
    m = root / "CMU_MOSEI"
    import h5py
    labs = {"vidA": [(0.0, 2.0, [1, 2.0, 0, 0, 0, 0, 0]), (2.0, 4.0, [0, 0, 0, 0, 0, 0, 0])],
            "vid-B": [(0.5, 2.5, [0, 0, 1.0, 1.0, 0, 0, 0]), (2.5, 4.0, [0, 0.1, 0, 0, 0, 0, 0])],
            "vidC": [(0.0, 3.0, [0, 0, 0, 0, 0, 0, 1.33])]}
    m.mkdir(parents=True)
    with h5py.File(m / "CMU_MOSEI_Labels.csd", "w") as f:
        for vid, segs in labs.items():
            g = f.create_group(f"All Labels/data/{vid}")
            g["intervals"] = np.array([[s, e] for s, e, _ in segs])
            g["features"] = np.array([x for _, _, x in segs], dtype=np.float32)
    for vid, segs in labs.items():
        mp4(ffmpeg, m / "Raw" / "Videos" / "Full" / "Combined" / f"{vid}.mp4", sec=4.5)
        if vid != "vidC":
            wav(m / "Raw" / "Audio" / "Full" / "WAV_16000" / f"{vid}.wav", sec=4.5)
        t = m / "Raw" / "Transcript" / "Segmented" / "Combined" / f"{vid}.txt"
        t.parent.mkdir(parents=True, exist_ok=True)
        t.write_text("".join(f"{vid}___{i}___{s:.3f}___{e:.3f}___segment {i} of {vid}\n" for i, (s, e, _) in enumerate(segs)))
    # MELD: test (held out) + train CSVs; one clip missing; mojibake in the text
    d = root / "MELD.Raw"
    d.mkdir(parents=True)
    head = "Sr No.,Utterance,Speaker,Emotion,Sentiment,Dialogue_ID,Utterance_ID,Season,Episode,StartTime,EndTime\n"
    utter = "I donâ€™t know"
    (d / "test_sent_emo.csv").write_text(head + "".join(
        f'{i},"{utter} {i}",{sp},{em},neutral,0,{i},1,1,0,1\n'
        for i, (sp, em) in enumerate([("Ross", "joy"), ("Rachel", "neutral"), ("Monica", "sadness"), ("Joey", "anger")])),
        encoding="utf-8")
    (d / "train_sent_emo.csv").write_text(head + '1,"Hi.",Ross,surprise,positive,0,0,1,1,0,1\n', encoding="utf-8")
    for i in range(3):                                        # dia0_utt3 has no clip
        mp4(ffmpeg, d / "test" / "output_repeated_splits_test" / f"dia0_utt{i}.mp4")
    mp4(ffmpeg, d / "train" / "train_splits" / "dia0_utt0.mp4")


def fake_mosei_clips(m, ffmpeg):
    """MOSEI in the pre-cut layout (MMSA release): Raw/<video>/<clip>.mp4, label.csv with text and sentiment, the .csd
    in labels/ with its segments out of time order, and the official folds file."""
    import h5py
    labs = {"vidX": [(30.0, 34.0, [1.0, 0, 0, 0, 0, 0, 0]), (2.0, 6.0, [0, 2.0, 0, 0, 0, 0, 0]),
                     (10.0, 13.0, [-1.0, 0, 1.5, 0, 0, 0, 0])],
            "vidY": [(0.0, 2.0, [0, 0, 0, 0, 0, 0, 0]), (3.0, 5.0, [0, 0, 0, 0, 0, 0, 0])]}
    (m / "labels").mkdir(parents=True)
    with h5py.File(m / "labels" / "CMU_MOSEI_Labels.csd", "w") as f:
        for vid, segs in labs.items():
            g = f.create_group(f"All Labels/data/{vid}")
            g["intervals"] = np.array([[s, e] for s, e, _ in segs])
            g["features"] = np.array([x for _, _, x in segs], dtype=np.float32)
    (m / "labels" / "cmu_mosei_std_folds.py").write_text("standard_train_fold=['vidY']\nstandard_valid_fold=[]\n"
                                                         "standard_test_fold=['vidX']\n")
    clips = [("vidX", 1, "happy words", 0.0), ("vidX", 4, "sad words", -1.0), ("vidX", 7, "late words", 1.0),
             ("vidY", 0, "only clip", 0.0)]                   # vidY: 2 label segments, 1 clip -> not paired
    (m / "label.csv").write_text("video_id,clip_id,text,label,annotation,mode\n" +
                                 "".join(f"{v},{c},{t},{s},x,train\n" for v, c, t, s in clips))
    for v, c, _, _ in clips:
        mp4(ffmpeg, m / "Raw" / v / f"{c}.mp4", sec=1.0)
    (m / "Raw" / "vidX" / "._1.mp4").write_bytes(b"\0")       # macOS copy: ignored


def main():
    try:
        import imageio_ffmpeg
        ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    except Exception:
        import shutil
        ffmpeg = shutil.which("ffmpeg") or sys.exit("needs ffmpeg or imageio-ffmpeg")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "data"
        fake(root, ffmpeg)
        cfg = yaml.safe_load(open(HERE / "config.yaml", encoding="utf-8"))
        cfg.update(data_root=str(root), out_dir=str(Path(tmp) / "out"))
        cfg["prepare"].update(workers=4, ffmpeg=ffmpeg)            # the fake folders' names, not config.yaml's
        cfg["prepare"]["raw"] = {"mosei": "CMU_MOSEI", "cremad": "CREMA-D", "ravdess": "RAVDESS",
                                 "iemocap": "IEMOCAP_full_release", "meld": "MELD.Raw"}
        cfg["prepare"]["mosei"]["labels"] = "CMU_MOSEI_Labels.csd"
        cfg_path = Path(tmp) / "config.yaml"
        cfg_path.write_text(yaml.safe_dump(cfg), encoding="utf-8")
        env = dict(os.environ, EMOTION_CONFIG=str(cfg_path), PYTHONIOENCODING="utf-8")
        run = subprocess.run([sys.executable, str(HERE / "prepare.py")], env=env, capture_output=True, text=True)
        print(run.stdout[-3000:], run.stderr[-3000:])
        assert run.returncode == 0, "prepare.py failed"

        out = root / "_prepared"
        df = pd.read_csv(out / "manifest.csv", keep_default_na=False)
        by = df.set_index("sample_id")
        n = df["corpus"].value_counts()
        assert n["cremad"] == 36 and n["ravdess"] == 49 and n["iemocap"] == 12 and n["mosei"] == 5 and n["meld"] == 5, n
        # CREMA-D: speaker, video, demographics, silent clip dropped
        assert by.loc["cremad_1001_DFA_ANG_XX", "video_relpath"].endswith("1001_DFA_ANG_XX.mp4")
        assert by.loc["cremad_1002_DFA_HAP_XX", "gender"] == "female"
        assert by.loc["cremad_1006_DFA_SAD_XX", "qc_status"] == "drop" and "silent" in by.loc["cremad_1006_DFA_SAD_XX", "qc_note"]
        # RAVDESS: audio-only WAV + AV video paired into one take; a take with no WAV and a silent video -> extraction
        # failure recorded, video kept
        take = by.loc["ravdess_01-03-01-01-01-01"]
        assert take["audio_relpath"].endswith("03-01-03-01-01-01-01.wav") and take["video_relpath"].endswith("01-01-03-01-01-01-01.mp4")
        assert take["has_video"] in (True, "True")
        bad = by.loc["ravdess_01-04-02-01-01-01"]
        assert bad["audio_relpath"] == "" and "extraction failed" in bad["qc_note"] and bad["qc_status"] == "warn", bad
        assert not any(df["sample_id"].str.startswith("ravdess_02-")), "song takes should be skipped"
        # IEMOCAP: speaker = session + gender, transcript joined, no video
        u = by.loc["iemocap_Ses01F_impro01_M001"]
        assert u["group_id"] == "Ses01M" and u["session"] == "Ses01" and u["text"] == "Utterance number 1." and u["video_relpath"] == ""
        # MOSEI: the single-label rule, windows, transcript match, extracted WAV for the video without one
        assert by.loc["mosei_vidA_000", "emo_label"] == "happy" and by.loc["mosei_vidA_001", "emo_label"] == "neutral"
        assert by.loc["mosei_vid-B_000", "emo_label"] == "" and "ambiguous" in by.loc["mosei_vid-B_000", "label_note"]
        assert by.loc["mosei_vid-B_001", "emo_label"] == "" and "weak" in by.loc["mosei_vid-B_001", "label_note"]
        assert by.loc["mosei_vidC_000", "emo_label"] == "fear" and by.loc["mosei_vidC_000", "audio_relpath"] == "_prepared/mosei/audio/vidC.wav"
        assert float(by.loc["mosei_vid-B_000", "start_s"]) == 0.5 and by.loc["mosei_vidA_001", "text"] == "segment 1 of vidA"
        # MELD: test held out, train excluded, missing clip -> text only, mojibake fixed
        t0 = by.loc["meld_test_dia0_utt0"]
        assert t0["role"] == cfg["heldout_role"] and t0["text"].startswith("I don’t know") and t0["group_id"] == "Ross", t0["text"]
        assert by.loc["meld_train_dia0_utt0", "role"] == "excluded"
        t3 = by.loc["meld_test_dia0_utt3"]
        assert t3["video_relpath"] == "" and t3["audio_relpath"] == "" and t3["qc_status"] == "ok"
        # report, class counts, and data.py reading the manifest (with the label_map applied)
        rep = (out / "data_report.md").read_text(encoding="utf-8")
        assert "data.py reads the manifest" in rep and "FAILED" not in rep, rep
        cc = pd.read_csv(out / "class_counts.csv", index_col=0)
        assert cc.loc["ravdess", "neutral"] == 12 and cc.loc["iemocap", "happy"] == 2 and cc.loc["meld", "happy"] == 1, cc
        os.environ["EMOTION_CONFIG"] = str(cfg_path)
        os.environ["EMOTION_NO_LOG"] = "1"                     # an open log would block deleting the temp folder
        sys.path.insert(0, str(HERE))
        from data import load_cfg, table
        t = table(load_cfg())
        assert set(t["corpus"]) == {"cremad", "ravdess", "iemocap", "mosei", "meld"}
        assert (t.loc[t["corpus"] == "meld", "split"] == "external").all() and "meld_train_dia0_utt0" not in set(t["sample_id"])
        assert not t.loc[t["corpus"] == "cremad", "has_text"].any() and not t.loc[t["corpus"] == "iemocap", "has_video"].any()
        assert set(t.loc[t["corpus"] == "iemocap", "group"]) == {"iemocap:Ses01", "iemocap:Ses02"}
        # --check alone reproduces the manifest; --limit writes a separate smoke folder
        for extra in (["--check"], ["--limit", "3", "--corpus", "cremad", "mosei"]):
            r = subprocess.run([sys.executable, str(HERE / "prepare.py")] + extra, env=env, capture_output=True, text=True)
            assert r.returncode == 0, r.stderr[-2000:]
        assert len(pd.read_csv(root / "_prepared_smoke" / "manifest.csv")) == 6
        # MOSEI in the pre-cut clip layout: segments paired with clips by time order, whole clip used, audio from clip
        import prepare_corpora as pc
        mc = Path(tmp) / "mosei_clips"
        fake_mosei_clips(mc, ffmpeg)
        rows, jobs = pc.mosei(mc, mc / "_gen", lambda p: p.relative_to(mc).as_posix(), {"mosei": {}})
        mb = pd.DataFrame(rows).set_index("sample_id")
        x = mb.loc[["mosei_vidX_000", "mosei_vidX_001", "mosei_vidX_002"]]
        assert list(x["mosei_clip_id"]) == [1, 4, 7] and list(x["text"]) == ["happy words", "sad words", "late words"]
        assert list(x["emo_label"]) == ["happy", "sad", "neutral"] and list(x["dialog_start_s"]) == [2.0, 10.0, 30.0]
        assert x["video_relpath"].iloc[1] == "Raw/vidX/4.mp4" and x["audio_relpath"].iloc[1] == "_gen/mosei_vidX_001.wav"
        assert "start_s" not in mb and (x["split"] == "test").all() and len(jobs) == 3
        assert (mb.loc[["mosei_vidY_000", "mosei_vidY_001"], "emo_label"] == "").all()
        assert "2 label segments but 1 clips" in mb.loc["mosei_vidY_000", "label_note"]
        print(rep)
    print("prepare_selftest ok")


if __name__ == "__main__":
    main()
