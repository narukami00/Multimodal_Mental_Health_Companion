"""Manifests, labels, splits and media loading. Nothing on disk is changed.

table(cfg) -> one row per clip with: sample_id, corpus, split (train/val/test/external), y (class index), group,
has_audio / has_video / has_text (after the skip rules), media paths, text, window."""
import hashlib
import os
import re
import sys
import time
from pathlib import Path

import numpy as np
import pandas as pd
import yaml

for _s in (sys.stdout, sys.stderr):              # Windows consoles default to cp1252: no Δ, ±, ×, ...
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, ValueError):
        pass

HERE = Path(__file__).parent
MODS = ("audio", "video", "text")
BOOL_COLS = ["has_audio", "has_video", "has_text", "has_emotion"]


class _Tee:
    """Writes to the console and to the log file."""
    def __init__(self, stream, fh):
        self.stream, self.fh = stream, fh

    def write(self, s):
        self.stream.write(s)
        try:
            self.fh.write(s)
        except ValueError:                       # log closed at interpreter exit
            pass
        return len(s)

    def flush(self):
        self.stream.flush()
        try:
            self.fh.flush()
        except ValueError:
            pass

    def __getattr__(self, name):
        return getattr(self.stream, name)


def _start_log(cfg):
    """Every script's console output -> out_dir/logs/<time>_<script>_<args>.log, and the config it ran with ->
    out_dir/logs/config_<hash>.yaml (named in the log's first line). Off with EMOTION_NO_LOG=1."""
    script = Path(sys.argv[0]).stem if sys.argv and sys.argv[0] not in ("", "-c") else ""
    if not script or os.environ.get("EMOTION_NO_LOG") or getattr(sys, "_emotion_log", None):
        return
    d = cfg["out"] / "logs"
    d.mkdir(parents=True, exist_ok=True)
    text = Path(cfg["_path"]).read_text(encoding="utf-8")
    conf = d / f"config_{hashlib.md5(text.encode()).hexdigest()[:8]}.yaml"
    if not conf.exists():
        conf.write_text(text, encoding="utf-8")
    name = re.sub(r"[^A-Za-z0-9_.+-]+", "_", "_".join([script] + sys.argv[1:]))[:120]
    fh = open(d / f"{time.strftime('%Y%m%d-%H%M%S')}_{name}.log", "a", encoding="utf-8", buffering=1)
    fh.write(f"# {' '.join(sys.argv)}  (config: {conf.name})\n")
    sys._emotion_log = fh
    sys.stdout, sys.stderr = _Tee(sys.stdout, fh), _Tee(sys.stderr, fh)


def load_cfg(path=None):
    """config.yaml next to this file, or the file named by the EMOTION_CONFIG environment variable."""
    path = path or os.environ.get("EMOTION_CONFIG") or HERE / "config.yaml"
    cfg = yaml.safe_load(open(path, encoding="utf-8"))
    cfg["_path"] = str(path)
    cfg["out"] = Path(cfg["out_dir"])
    cfg["out"].mkdir(parents=True, exist_ok=True)
    _start_log(cfg)
    return cfg


def resolve(cfg, rel):
    return Path(cfg["data_root"]) / str(rel).replace("\\", "/")


def _filled(x):
    return isinstance(x, str) and x.strip() != "" and x.strip().lower() != "nan"


def map_label(raw, cfg):
    if not isinstance(raw, str):
        return None
    r = raw.strip().lower()
    if r in cfg["classes"]:
        return r
    return cfg["label_map"].get(r)


def table(cfg):
    parts = []
    for m in cfg["manifests"]:
        d = pd.read_csv(resolve(cfg, m), low_memory=False)
        for c in BOOL_COLS:
            if c in d:
                d[c] = d[c].astype(str).str.strip().str.lower().isin(["true", "1", "yes"])
        parts.append(d)
    df = pd.concat(parts, ignore_index=True)
    if "role" in df:
        df = df[df["role"].ne("excluded")]
    if "qc_status" in df:
        df = df[df["qc_status"].ne("drop")]
    lab = pd.Series([None] * len(df), index=df.index, dtype=object)
    for c in cfg["label_columns"]:
        if c in df:
            lab = lab.where(lab.notna(), df[c].map(lambda r: map_label(r, cfg)))
    df = df.assign(label=lab)
    df = df[df["label"].notna()].copy()
    df["y"] = df["label"].map({c: i for i, c in enumerate(cfg["classes"])}).astype(int)
    if "role" in df:
        df.loc[df["role"] == cfg["heldout_role"], "split"] = "external"
    gc = cfg.get("group_column")
    df["group"] = (df[gc].where(df[gc].notna(), df["sample_id"]) if gc and gc in df else df["sample_id"]).astype(str)
    for corp, col in (cfg.get("group_column_by_corpus") or {}).items():   # e.g. IEMOCAP: session -> leave-one-session-out
        m = df["corpus"] == corp
        if col in df and m.any():
            df.loc[m, "group"] = df.loc[m, col].where(df.loc[m, col].notna(), df.loc[m, "sample_id"]).astype(str)
    df["group"] = df["corpus"].astype(str) + ":" + df["group"]
    dup = df["sample_id"][df["sample_id"].duplicated()]
    assert dup.empty, f"sample_id in more than one manifest row: {dup.head().tolist()}"
    for m in MODS:
        df[f"has_{m}"] = [available(r, cfg)[m] for _, r in df.iterrows()]
    return df.reset_index(drop=True)


def _raw(kind):
    """Blank / missing *_kind means raw media; anything else (e.g. features) is not usable by the encoders."""
    return not _filled(kind) or kind.strip().lower() == "raw"


def available(row, cfg):
    corpus = str(row.get("corpus", ""))
    return {
        "audio": bool(row.get("has_audio", True)) and _raw(row.get("audio_kind")) and _filled(row.get("audio_relpath")),
        "video": bool(row.get("has_video", True)) and _raw(row.get("video_kind"))
        and _filled(row.get("video_relpath")) and corpus not in cfg["video_skip_corpora"],
        "text": bool(row.get("has_text", True)) and _filled(row.get("text")) and corpus not in cfg["text_skip_corpora"],
    }


def cv_folds(cfg, loco=None):
    """Folds a run trains: all of them in cv mode; one (0) for the manifest split or leave-one-corpus-out."""
    if cfg["split"]["mode"] == "manifest" or loco:
        return [0]
    return list(range(int(cfg["split"]["n_folds"])))


_WARNED = set()


def _fold_of(g, k, corpus):
    """Fold id per row of one corpus: StratifiedGroupKFold over speakers (falls back to clips, with a warning)."""
    from sklearn.model_selection import KFold, StratifiedGroupKFold
    f = np.full(len(g), -1)
    n_groups = g["group"].nunique()
    no_ids = (g["group"] == g["corpus"].astype(str) + ":" + g["sample_id"].astype(str)).all()
    if no_ids and corpus not in _WARNED:
        print(f"WARNING: {corpus} has no speaker ids (group_column): its folds are clip-level, so the same speaker "
              "can be in train and test")
        _WARNED.add(corpus)
    if n_groups >= k:
        splitter = StratifiedGroupKFold(k, shuffle=True, random_state=0).split(g, g["y"], g["group"])
    elif len(g) >= k:
        if corpus not in _WARNED:
            print(f"WARNING: {corpus} has only {n_groups} speakers for {k} folds: splitting by clip")
            _WARNED.add(corpus)
        splitter = KFold(k, shuffle=True, random_state=0).split(g)
    else:
        return f                                   # fewer clips than folds (smoke test): always training data
    for i, (_, te) in enumerate(splitter):
        f[te] = i
    return f


def assign_splits(df, cfg, fold=0, loco=None):
    """-> copy of df with column `part` in {train, val, test, external, unused}.
    manifest  the manifest's split column.
    cv        k-fold cross-validation per corpus, grouped by speaker (no speaker in two folds), stratified by emotion:
              fold `fold` is the test set; from the other folds, a speaker-grouped val_frac is held out for early
              stopping and temperature scaling; the rest is training data. The held-out set (MELD) is never in a fold.
              Every clip is a test clip in exactly one fold, so the k test sets together cover the whole dataset.
    loco=<corpus>: that corpus (all its rows) is the test set and is never trained on."""
    d = df.copy()
    mode = cfg["split"]["mode"]
    if mode == "manifest":
        d["part"] = d["split"].where(d["split"].isin(["train", "val", "test", "external"]), "unused")
    elif mode in ("cv", "group_kfold"):
        from sklearn.model_selection import GroupShuffleSplit
        k = int(cfg["split"]["n_folds"])
        vf = float(cfg["split"].get("val_frac", 0.15))
        d["part"] = np.where(d["split"] == "external", "external", "unused")
        for c, g in d[d["split"] != "external"].groupby("corpus"):
            f = _fold_of(g, k, c)
            part = np.where(f == fold % k, "test", "train").astype(object)
            rest = np.flatnonzero(part == "train")
            if len(rest) >= 2 and g["group"].iloc[rest].nunique() >= 2:
                _, va = next(GroupShuffleSplit(1, test_size=vf, random_state=fold).split(rest, groups=g["group"].iloc[rest]))
                part[rest[va]] = "val"
            d.loc[g.index, "part"] = part
    else:
        raise SystemExit(f"split.mode must be manifest or cv, not {mode}")
    if loco:
        if loco not in set(d["corpus"]):
            raise SystemExit(f"--loco {loco}: no such corpus ({sorted(set(d['corpus']))})")
        inside = d["corpus"] == loco
        d.loc[inside & (d["part"] != "external"), "part"] = "test"
        d.loc[~inside & (d["part"] == "test"), "part"] = "unused"      # in-domain test sets are not this run's test
    return d


def smoke(df, limit):
    if not limit:
        return df
    return df.groupby(["corpus", "split"], group_keys=False).head(limit).reset_index(drop=True)


# ---------------- media ----------------
def window(row, cfg):
    start = row.get("start_s")
    start = 0.0 if start is None or pd.isna(start) else float(start)
    end = row.get("end_s")
    if end is None or pd.isna(end):
        dur = row.get("duration_s")
        end = start + (float(dur) if dur is not None and not pd.isna(dur) else cfg["max_seconds"])
    return start, min(float(end), start + cfg["max_seconds"])


def load_audio(row, cfg, sr=16000):
    import librosa
    start, end = window(row, cfg)
    wav, _ = librosa.load(resolve(cfg, row["audio_relpath"]), sr=sr, mono=True, offset=start, duration=end - start)
    if len(wav) < sr // 10:
        raise ValueError(f"audio shorter than 0.1 s: {row['sample_id']}")
    return wav.astype(np.float32)


def load_frames(row, cfg, n=None):
    """n uniformly spaced RGB frames (uint8, (n, H, W, 3)) inside the clip window, read at video.fps."""
    import av
    v = cfg["video"]
    n = n or v["n_frames"]
    start, end = window(row, cfg)
    want = start + np.arange(max(1, int((end - start) * v["fps"]))) / v["fps"]
    frames, i = [], 0
    with av.open(str(resolve(cfg, row["video_relpath"]))) as c:
        s = c.streams.video[0]
        if start > 0:
            c.seek(int(start / s.time_base), stream=s, backward=True)
        for fr in c.decode(s):
            if fr.time is None:
                continue
            while i < len(want) and fr.time >= want[i] - 1e-3:
                frames.append(fr.to_ndarray(format="rgb24"))
                i += 1
            if i >= len(want):
                break
    if not frames:
        raise ValueError(f"no frames decoded: {row['sample_id']}")
    pick = np.linspace(0, len(frames) - 1, n).round().astype(int)
    return np.stack([frames[j] for j in pick])


if __name__ == "__main__":
    cfg = {"classes": ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"],
           "label_map": {"calm": "neutral", "exc": "happy"}}
    assert map_label("Calm", cfg) == "neutral" and map_label("sad", cfg) == "sad" and map_label("frustrated", cfg) is None
    rng = np.random.default_rng(0)
    n = 600
    df = pd.DataFrame({"sample_id": [f"c{i}" for i in range(n)], "corpus": np.repeat(["cremad", "ravdess", "mosei"], 200),
                       "split": "train", "y": rng.integers(0, 7, n)})
    df["group"] = df["corpus"] + ":spk" + (np.arange(n) % 20).astype(str)
    df.loc[:9, "split"] = "external"
    c = {"split": {"mode": "cv", "n_folds": 5, "val_frac": 0.15}}
    assert cv_folds(c) == [0, 1, 2, 3, 4] and cv_folds(c, "cremad") == [0] and cv_folds({"split": {"mode": "manifest"}}) == [0]
    tests = []
    for k in range(5):
        p = assign_splits(df, c, k)
        assert (p.loc[:9, "part"] == "external").all()
        for part_a, part_b in (("train", "test"), ("val", "test"), ("train", "val")):
            assert not set(p.loc[p["part"] == part_a, "group"]) & set(p.loc[p["part"] == part_b, "group"]), (k, part_a, part_b)
        frac = (p["part"] == "val").sum() / (p["part"].isin(["train", "val"])).sum()
        assert 0.05 < frac < 0.3, frac
        tests.append(set(p.loc[p["part"] == "test", "sample_id"]))
    assert all(not (tests[i] & tests[j]) for i in range(5) for j in range(i + 1, 5))      # test folds are disjoint
    assert set().union(*tests) == set(df.loc[10:, "sample_id"])                            # and cover every clip
    lo = assign_splits(df, c, 0, "cremad")
    assert set(lo.loc[lo["part"] == "test", "corpus"]) == {"cremad"} and not (lo.loc[lo["corpus"] == "cremad", "part"] == "train").any()
    print("data.py ok")
