"""Raw corpus folders -> manifest rows (one per clip). Used by prepare.py; nothing on disk is changed here.

Every builder is called as builder(root, gen, rel, opts) and returns (rows, jobs):
  root  the corpus download folder (searched recursively, so the exact unzip layout does not matter)
  gen   folder for audio that prepare.py takes out of video files
  rel   path -> string stored in the manifest (relative to data_root when possible)
  rows  list of dicts in the manifest format (see prepare.COLS)
  jobs  list of (source media, destination .wav): audio prepare.py converts to 16 kHz mono with ffmpeg

Labels are written the way each corpus spells them (lower case: "calm", "fearful", "exc", "joy", ...). config.yaml
`label_map` turns them into the 7 classes, so a choice like calm -> neutral lives in one place. MOSEI is the
exception: it has no single label, so its rule (prepare.mosei in config.yaml) is applied here."""
import hashlib
import os
import re
from pathlib import Path

VIDEO_EXT = (".mp4", ".flv", ".avi", ".mov", ".mkv")       # earlier = preferred when one clip exists in several


def walk(root, exts):
    """Every file under root with one of these suffixes (macOS '._' copies and __MACOSX folders skipped)."""
    out = []
    for d, dirs, names in os.walk(root):
        dirs[:] = [x for x in dirs if not x.startswith((".", "__MACOSX"))]
        out += [Path(d) / n for n in names if n.lower().endswith(exts) and not n.startswith("._")]
    return sorted(out)


def index(paths, rank=lambda p: 0):
    """stem -> path; when a stem appears twice the lower rank wins."""
    best = {}
    for p in paths:
        if p.stem not in best or rank(p) < rank(best[p.stem]):
            best[p.stem] = p
    return best


def video_rank(p):
    return VIDEO_EXT.index(p.suffix.lower()) if p.suffix.lower() in VIDEO_EXT else len(VIDEO_EXT)


def safe(s):
    """File-name-safe id (sample ids also name the OpenFace CSVs)."""
    return re.sub(r"[^A-Za-z0-9_.-]", "_", str(s).strip())


def hashed_split(corpus, group, val=0.15, test=0.15):
    """Fixed speaker-level train / val / test for corpora without an official split. Only split.mode: manifest uses
    it; 5-fold cross-validation (the default) makes its own folds."""
    h = int(hashlib.md5(f"{corpus}:{group}".encode()).hexdigest(), 16) % 10000 / 10000
    return "test" if h < test else "val" if h < test + val else "train"


def fix_text(s):
    """MELD's CSVs carry Windows-1252 mojibake (e.g. 'â€™' for an apostrophe). ftfy fixes it best if installed."""
    if not isinstance(s, str):
        return ""
    try:
        import ftfy
        return " ".join(ftfy.fix_text(s, uncurl_quotes=False).split())     # same text as the fallback below
    except ImportError:
        pass
    for enc in ("cp1252", "latin-1"):
        try:
            s = s.encode(enc).decode("utf-8")
            break
        except (UnicodeEncodeError, UnicodeDecodeError):
            continue
    s = "".join(bytes([ord(c)]).decode("cp1252", "replace") if 0x80 <= ord(c) <= 0x9F else c for c in s)
    return " ".join(s.split())


def _csv_rows(path):
    import pandas as pd
    return pd.read_csv(path, encoding="utf-8", encoding_errors="replace", low_memory=False)


# ---------------- CREMA-D: AudioWAV/1001_DFA_ANG_XX.wav, VideoFlash/1001_DFA_ANG_XX.flv (or .mp4) ----------------
CREMAD_RE = re.compile(r"^(\d{4})_([A-Z]{3})_([A-Z]{3})_([A-Z]{2})$")
CREMAD_EMO = {"ANG": "angry", "DIS": "disgust", "FEA": "fear", "HAP": "happy", "NEU": "neutral", "SAD": "sad"}
CREMAD_SENT = {"IEO": "It's eleven o'clock.", "TIE": "That is exactly what happened.", "IOM": "I'm on my way to the meeting.",
               "IWW": "I wonder what this is about.", "TAI": "The airplane is almost full.",
               "MTI": "Maybe tomorrow it will be cold.", "IWL": "I would like a new alarm clock.",
               "ITH": "I think I have a doctor's appointment.", "DFA": "Don't forget a jacket.",
               "ITS": "I think I've seen this before.", "TSI": "The surface is slick.",
               "WSI": "We'll stop in a couple of minutes."}


def cremad(root, gen, rel, opts):
    every = walk(root, (".wav",) + VIDEO_EXT + (".csv",))
    wavs = index([p for p in every if p.suffix.lower() == ".wav" and CREMAD_RE.match(p.stem)])
    vids = index([p for p in every if p.suffix.lower() in VIDEO_EXT and CREMAD_RE.match(p.stem)], video_rank)
    sex, votes = {}, {}
    for p in every:
        if p.name == "VideoDemographics.csv":                    # ActorID, Age, Sex, Race, Ethnicity
            d = _csv_rows(p)
            sex = {str(a): str(s).lower() for a, s in zip(d["ActorID"], d["Sex"])}
        elif p.name == "summaryTable.csv":                       # perceived labels (crowd votes), kept for analysis
            d = _csv_rows(p)
            if {"FileName", "VoiceVote", "FaceVote", "MultiModalVote"} <= set(d.columns):
                votes = {str(f): (v, fa, m) for f, v, fa, m in zip(d["FileName"], d["VoiceVote"], d["FaceVote"], d["MultiModalVote"])}
    rows, jobs = [], []
    for stem in sorted(set(wavs) | set(vids)):
        actor, sent, emo, level = CREMAD_RE.match(stem).groups()
        if emo not in CREMAD_EMO:
            continue
        sid = f"cremad_{stem}"
        audio = wavs.get(stem)
        if audio is None and stem in vids:                        # no WAV: take the audio out of the video
            audio = gen / f"{sid}.wav"
            jobs.append((vids[stem], audio))
        v = votes.get(stem, ("", "", ""))
        rows.append(dict(sample_id=sid, corpus="cremad", group_id=actor, gender=sex.get(actor, ""),
                         emo_label=CREMAD_EMO[emo], emo_label_raw=emo, text=CREMAD_SENT.get(sent, ""),
                         audio_relpath=rel(audio) if audio else "", video_relpath=rel(vids[stem]) if stem in vids else "",
                         split=hashed_split("cremad", actor), cremad_sentence=sent, cremad_level=level,
                         cremad_vote_voice=v[0], cremad_vote_face=v[1], cremad_vote_av=v[2]))
    return rows, jobs


# ---------------- RAVDESS: Actor_01/03-01-05-01-02-01-01.wav (03 = audio only), 01-01-...mp4 (01 = audio+video) -----
RAVDESS_RE = re.compile(r"^(0[1-3])-(0[12])-(0[1-8])-(0[12])-(0[12])-(0[12])-(\d{2})$")
RAVDESS_EMO = {"01": "neutral", "02": "calm", "03": "happy", "04": "sad", "05": "angry", "06": "fearful",
               "07": "disgust", "08": "surprised"}
RAVDESS_SENT = {"01": "Kids are talking by the door.", "02": "Dogs are sitting by the door."}


def ravdess(root, gen, rel, opts):
    takes = {}                                                    # take id (without the modality code) -> {modality: path}
    for p in walk(root, (".wav",) + VIDEO_EXT):
        m = RAVDESS_RE.match(p.stem)
        if m:
            takes.setdefault("-".join(m.groups()[1:]), {})[m.group(1)] = p
    rows, jobs = [], []
    for take in sorted(takes):
        vocal, emo, intensity, statement, rep, actor = take.split("-")
        if vocal == "02" and not opts.get("ravdess_song"):        # song takes are off unless asked for
            continue
        f = takes[take]
        sid = f"ravdess_{take}"
        audio = f.get("03") if f.get("03", Path()).suffix.lower() == ".wav" else None
        video = f.get("01") or f.get("02")                        # 01 has audio + video; 02 is video only
        if audio is None and f.get("01") is not None:
            audio = gen / f"{sid}.wav"
            jobs.append((f["01"], audio))
        rows.append(dict(sample_id=sid, corpus="ravdess", group_id=f"actor{actor}",
                         gender="male" if int(actor) % 2 else "female",
                         emo_label=RAVDESS_EMO[emo], emo_label_raw=emo, text=RAVDESS_SENT[statement],
                         audio_relpath=rel(audio) if audio else "", video_relpath=rel(video) if video else "",
                         split=hashed_split("ravdess", actor), ravdess_intensity="strong" if intensity == "02" else "normal",
                         ravdess_vocal="song" if vocal == "02" else "speech", ravdess_repetition=rep))
    return rows, jobs


# ---------------- IEMOCAP: Session1..5/dialog/EmoEvaluation/*.txt, sentences/wav/<dialog>/<utt>.wav -----------------
IEMO_EVAL = re.compile(r"^\[(\d+\.?\d*)\s*-\s*(\d+\.?\d*)\]\t(\S+)\t(\S+)\t\[([^\]]*)\]")
IEMO_TRANS = re.compile(r"^(Ses\S+)\s+\[(\d+\.?\d*)-(\d+\.?\d*)\]:\s*(.*)$")


def iemocap(root, gen, rel, opts):
    sessions = sorted({p for p in list(root.glob("Session[1-5]")) + list(root.glob("*/Session[1-5]")) if p.is_dir()})
    if not sessions:
        raise SystemExit(f"IEMOCAP: no Session1..Session5 folders under {root}")
    rows = []
    for sess in sessions:
        text = {}
        for t in sorted((sess / "dialog" / "transcriptions").glob("*.txt")):
            for line in t.read_text(encoding="utf-8", errors="replace").splitlines():
                m = IEMO_TRANS.match(line.strip())
                if m:
                    text[m.group(1)] = m.group(4).strip()
        for ev in sorted((sess / "dialog" / "EmoEvaluation").glob("*.txt")):    # top level only (not Categorical/)
            if ev.name.startswith("."):
                continue
            for line in ev.read_text(encoding="utf-8", errors="replace").splitlines():
                m = IEMO_EVAL.match(line)
                if not m:
                    continue
                start, end, utt, emo, vad = m.groups()
                dialog = utt.rsplit("_", 1)[0]
                speaker = utt[:5] + utt.rsplit("_", 1)[1][0]      # Ses01 + F/M: the actor who speaks this turn
                wav = sess / "sentences" / "wav" / dialog / f"{utt}.wav"
                avi = sess / "dialog" / "avi" / "DivX" / f"{dialog}.avi"
                val, act, dom = (list(map(str.strip, vad.split(","))) + ["", "", ""])[:3]
                rows.append(dict(sample_id=f"iemocap_{utt}", corpus="iemocap", group_id=speaker, session=utt[:5],
                                 gender="female" if speaker.endswith("F") else "male",
                                 emo_label=emo.lower(), emo_label_raw=emo, text=text.get(utt, ""),
                                 audio_relpath=rel(wav) if wav.exists() else "",
                                 video_relpath="",                # split-screen dialogue video: see video_dialog_relpath
                                 split=hashed_split("iemocap", speaker),
                                 iemocap_type="script" if "_script" in utt else "impro",
                                 iemocap_valence=val, iemocap_arousal=act, iemocap_dominance=dom,
                                 video_dialog_relpath=rel(avi) if avi.exists() else "",
                                 dialog_start_s=float(start), dialog_end_s=float(end)))
    return rows, []


# ---------------- CMU-MOSEI: raw videos + segmented transcripts + CMU_MOSEI_Labels.csd ------------------------------
MOSEI_TXT = re.compile(r"^(.+?)___(\d+)___(-?\d+\.?\d*)___(-?\d+\.?\d*)___(.*)$")
MOSEI_EMO = {"happy": "happy", "sad": "sad", "anger": "angry", "surprise": "surprise", "disgust": "disgust", "fear": "fear"}


def mosei_label(x, o):
    """One class per segment from MOSEI's six intensities (0-3, averaged over annotators). -> (class or None, note).
    All six at or below neutral_max -> neutral (MOSEI has no neutral label); else the strongest emotion if it reaches
    min_intensity and beats the runner-up by more than min_margin; else dropped as weak or ambiguous."""
    ranked = sorted(((x[k], k) for k in MOSEI_EMO if k in x), reverse=True)
    if len(ranked) < 2:
        return None, "mosei: emotion columns missing"
    (top, k), (second, _) = ranked[0], ranked[1]
    if top <= o.get("neutral_max", 0.0):
        return "neutral", "mosei: no emotion -> neutral"
    if top < o.get("min_intensity", 0.33):
        return None, "mosei: dropped, weak (top intensity below min_intensity)"
    if top == second or top - second < o.get("min_margin", 0.0):
        return None, "mosei: dropped, ambiguous (tie or small margin)"
    return MOSEI_EMO[k], f"mosei: {k}"


def _mosei_labels(path, order):
    """-> list of (video_id, start, end, {name: value}) from the SDK's .csd (HDF5) or from a CSV with columns
    video_id, start, end and the emotion names."""
    out = []
    if path.suffix.lower() == ".csd":
        import h5py
        with h5py.File(path, "r") as f:
            top = next(f[k] for k in f if isinstance(f[k], h5py.Group) and "data" in f[k])
            for key, g in top["data"].items():
                vid = re.sub(r"\[\d+\]$", "", key)
                for (s, e), x in zip(g["intervals"][()], g["features"][()]):
                    out.append((vid, float(s), float(e), dict(zip(order, map(float, x)))))
    else:
        d = _csv_rows(path)
        d.columns = [c.strip().lower() for c in d.columns]
        vcol = next(c for c in ("video_id", "video", "id") if c in d)
        scol = next(c for c in ("start", "start_s", "start_time") if c in d)
        ecol = next(c for c in ("end", "end_s", "end_time") if c in d)
        names = [c for c in order if c in d]
        for r in d.itertuples(index=False):
            r = r._asdict()
            out.append((str(r[vcol]), float(r[scol]), float(r[ecol]), {n: float(r[n]) for n in names}))
    return out


def _mosei_folds(root):
    """Official video-level folds: a cmu_mosei_std_folds.py under root (read as data, not run), else the CMU
    Multimodal SDK if it is installed (pip install mmsdk)."""
    import ast
    names = {"standard_train_fold": "train", "standard_valid_fold": "val", "standard_test_fold": "test"}
    for p in walk(root, ("cmu_mosei_std_folds.py",)):
        out = {}
        for node in ast.parse(p.read_text(encoding="utf-8", errors="replace")).body:
            if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", None) in names:
                out.update({str(v): names[node.targets[0].id] for v in ast.literal_eval(node.value)})
        if out:
            return out
    try:
        from mmsdk.mmdatasdk.dataset.standard_datasets.CMU_MOSEI import cmu_mosei_std_folds as f
        return {**{v: "train" for v in f.standard_train_fold}, **{v: "val" for v in f.standard_valid_fold},
                **{v: "test" for v in f.standard_test_fold}}
    except Exception:
        return {}


def _mosei_clips(root):
    """Pre-cut layout (MMSA release): <video_id>/<clip_id>.mp4 plus label.csv with video_id, clip_id, text, label
    (sentiment). -> {video_id: [(clip_id, path, text, sentiment)] sorted by clip_id}, or {} for the other layout."""
    for p in walk(root, (".csv",)):
        if p.name.lower() != "label.csv":
            continue
        d = _csv_rows(p)
        if not {"video_id", "clip_id", "text"} <= set(d.columns):
            continue
        clips = {(q.parent.name, q.stem): q for q in walk(root, VIDEO_EXT)}
        out = {}
        for r in d.itertuples(index=False):
            r = r._asdict()
            vid, cid = str(r["video_id"]), int(r["clip_id"])
            sent = float(r["label"]) if "label" in r and r["label"] == r["label"] else None
            out.setdefault(vid, []).append((cid, clips.get((vid, str(cid))), fix_text(r["text"]), sent))
        return {v: sorted(c, key=lambda t: t[0]) for v, c in out.items()}
    return {}


def _mosei_pair(labels, clips):
    """Label segments (from the .csd) <-> pre-cut clips of one video. The clip ids follow time order, so the k-th
    segment by start time is the k-th clip by id; kept only when the counts agree and every sentiment matches."""
    if len(labels) != len(clips):
        return None, f"mosei: {len(labels)} label segments but {len(clips)} clips in label.csv"
    for (_, _, _, x), (_, _, _, sent) in zip(labels, clips):
        if sent is not None and "sentiment" in x and abs(x["sentiment"] - sent) > 0.02:
            return None, "mosei: label segments and clips disagree on sentiment"
    return list(zip(labels, clips)), ""


def mosei(root, gen, rel, opts):
    o = opts.get("mosei") or {}
    order = o.get("label_order", ["sentiment", "happy", "sad", "anger", "surprise", "disgust", "fear"])
    lp = Path(o.get("labels") or "CMU_MOSEI_Labels.csd")
    lp = lp if lp.is_absolute() else root / lp
    if not lp.exists():
        found = [p for p in walk(root, (".csd",)) if "label" in p.name.lower()]
        if not found:
            raise SystemExit(f"MOSEI: label file not found ({lp}). Download CMU_MOSEI_Labels.csd (CMU Multimodal SDK) "
                             "or give a CSV in prepare.mosei.labels.")
        lp = found[0]
    labels = _mosei_labels(lp, order)
    folds = _mosei_folds(root)
    clips = _mosei_clips(root)
    if clips:
        return _mosei_from_clips(labels, clips, folds, gen, rel, o)
    every = walk(root, (".wav", ".txt") + VIDEO_EXT)
    vids = index([p for p in every if p.suffix.lower() in VIDEO_EXT],
                 lambda p: (0 if "combined" in str(p).lower() else 1, video_rank(p)))
    wavs = index([p for p in every if p.suffix.lower() == ".wav"], lambda p: 0 if "16000" in str(p) else 1)
    segs = {}
    for p in every:
        if p.suffix.lower() == ".txt" and "transcript" in str(p).lower():
            for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
                m = MOSEI_TXT.match(line.strip())
                if m:
                    segs.setdefault(m.group(1), []).append((float(m.group(3)), float(m.group(4)), m.group(5).strip()))
    tol = float(o.get("match_tol", 0.5))
    rows, jobs, seen = [], [], {}
    for vid, s, e, x in sorted(labels, key=lambda t: (t[0], t[1])):
        k = seen[vid] = seen.get(vid, -1) + 1
        sid = f"mosei_{safe(vid)}_{k:03d}"
        cand = [(abs(a - s) + abs(b - e), t) for a, b, t in segs.get(vid, [])]
        best = min(cand, default=(None, ""))
        text = best[1] if best[0] is not None and best[0] <= tol else ""
        audio = wavs.get(vid)
        if audio is None and vid in vids:
            audio = gen / f"{safe(vid)}.wav"                       # one WAV per video, shared by its segments
            jobs.append((vids[vid], audio))
        lab, note = mosei_label(x, o)
        rows.append(dict(sample_id=sid, corpus="mosei", group_id=safe(vid),
                         emo_label=lab or "", emo_label_raw=lab or "", label_note=note, text=text,
                         audio_relpath=rel(audio) if audio else "", video_relpath=rel(vids[vid]) if vid in vids else "",
                         start_s=round(s, 3), end_s=round(e, 3), dialog_start_s=round(s, 3),
                         split=folds.get(vid) or hashed_split("mosei", vid),
                         **{f"mosei_{n}": round(v, 4) for n, v in x.items()}))
    return rows, jobs


def _mosei_from_clips(labels, clips, folds, gen, rel, o):
    """Rows for the pre-cut layout: each clip file is its own segment (whole file used, so no start_s / end_s), its
    text comes from label.csv, its audio is taken out of the clip. The segment times in the video stay in
    dialog_start_s / dialog_end_s (order of segments for dialogue context)."""
    by = {}
    for vid, s, e, x in labels:
        by.setdefault(vid, []).append((vid, s, e, x))
    rows, jobs = [], []
    for vid in sorted(by):
        segs = sorted(by[vid], key=lambda t: (t[1], t[2]))
        pairs, why = _mosei_pair(segs, clips[vid]) if vid in clips else (None, "mosei: video not in label.csv")
        for k, (lab_seg, clip) in enumerate(pairs or [(t, None) for t in segs]):
            _, s, e, x = lab_seg
            sid = f"mosei_{safe(vid)}_{k:03d}"
            path = clip[1] if clip else None
            audio = gen / f"{sid}.wav" if path else None
            if path:
                jobs.append((path, audio))
            lab, note = mosei_label(x, o) if pairs else (None, why)
            rows.append(dict(sample_id=sid, corpus="mosei", group_id=safe(vid),
                             emo_label=lab or "", emo_label_raw=lab or "", label_note=note,
                             text=clip[2] if clip else "", audio_relpath=rel(audio) if audio else "",
                             video_relpath=rel(path) if path else "", dialog_start_s=round(s, 3),
                             dialog_end_s=round(e, 3), mosei_clip_id=clip[0] if clip else "",
                             split=folds.get(vid) or hashed_split("mosei", vid),
                             **{f"mosei_{n}": round(v, 4) for n, v in x.items()}))
    return rows, jobs


# ---------------- MELD: {train,dev,test}_sent_emo.csv + dia<D>_utt<U>.mp4 in train/dev/test clip folders -----------
def _meld_kind(p):
    for part in reversed(p.parts[:-1]):                           # innermost folder naming a split wins
        for k in ("test", "dev", "train"):
            if k in part.lower():
                return k
    return None


def meld(root, gen, rel, opts):
    every = walk(root, (".csv",) + VIDEO_EXT)
    clips = {}
    for p in every:
        if p.suffix.lower() in VIDEO_EXT and re.match(r"^dia\d+_utt\d+$", p.stem):
            clips.setdefault((_meld_kind(p), p.stem), p)
    csvs = {p.name.split("_")[0].lower(): p for p in every if p.name.lower().endswith("_sent_emo.csv")}
    if "test" not in csvs:
        raise SystemExit(f"MELD: test_sent_emo.csv not found under {root}")
    use_train = bool((opts.get("meld") or {}).get("use_train"))
    rows, jobs = [], []
    for kind in ("train", "dev", "test"):
        if kind not in csvs:
            continue
        d = _csv_rows(csvs[kind])
        for r in d.itertuples(index=False):
            r = r._asdict()
            dia, utt = int(r["Dialogue_ID"]), int(r["Utterance_ID"])
            sid = f"meld_{kind}_dia{dia}_utt{utt}"
            clip = clips.get((kind, f"dia{dia}_utt{utt}"))
            audio = gen / f"{sid}.wav" if clip else None
            if clip:
                jobs.append((clip, audio))
            role = opts["heldout_role"] if kind == "test" else ("train" if use_train else "excluded")
            rows.append(dict(sample_id=sid, corpus="meld", group_id=safe(r["Speaker"]), role=role,
                             emo_label=str(r["Emotion"]).strip().lower(), emo_label_raw=r["Emotion"],
                             text=fix_text(r["Utterance"]), audio_relpath=rel(audio) if audio else "",
                             video_relpath=rel(clip) if clip else "", split={"dev": "val"}.get(kind, kind),
                             meld_dialogue=dia, meld_utterance=utt, meld_sentiment=r.get("Sentiment", ""),
                             meld_season=r.get("Season", ""), meld_episode=r.get("Episode", "")))
    return rows, jobs


BUILDERS = {"cremad": cremad, "ravdess": ravdess, "iemocap": iemocap, "mosei": mosei, "meld": meld}
