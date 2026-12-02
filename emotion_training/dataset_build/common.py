"""Shared helpers for the emotion_v1 build (Dataset preparation handbook, Parts B and C)."""
import csv
import hashlib
import json
import os
import subprocess
from datetime import datetime, timezone
from pathlib import Path

def _dataset_dir():
    """DATA_ROOT or SOLACE_DATASET_DIR from the environment, else SOLACE_DATASET_DIR in the repo's emotion_server/local.env."""
    for key in ("DATA_ROOT", "SOLACE_DATASET_DIR"):
        if os.environ.get(key):
            return os.environ[key]
    env = Path(__file__).resolve().parents[2] / "emotion_server" / "local.env"
    if env.is_file():
        for line in env.read_text(encoding="utf-8").splitlines():
            k, _, v = line.partition("=")
            if k.strip() == "SOLACE_DATASET_DIR" and v.strip():
                return v.strip()
    raise SystemExit("Set SOLACE_DATASET_DIR (environment or emotion_server/local.env); see emotion_training/README.md")


DATA_ROOT = Path(_dataset_dir())
EMO_RAW = DATA_ROOT / "emotion"
BUILD = DATA_ROOT / "_build" / "emotion"
RELEASE = DATA_ROOT / "release" / "emotion"
VALIDATION = DATA_ROOT / "_validation"
DOCS = DATA_ROOT / "docs"

BUILD_VERSION = "1.0.0"
LABEL_MAP_VERSION = "1"

CLASSES = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]

COLUMNS = [
    # identity and provenance
    "sample_id", "head", "role", "corpus", "corpus_release", "unit", "parent_id",
    "orig_relpath", "orig_id", "start_s", "end_s", "source_sha256", "person_id", "group_id",
    "session_id", "agent_type", "gender", "age", "language", "meta_raw",
    # media and modality
    "has_audio", "has_video", "has_text", "audio_kind", "video_kind", "audio_relpath",
    "video_relpath", "features_relpath", "text", "transcript_source", "duration_s",
    "audio_sr", "audio_channels", "video_fps", "video_w", "video_h", "codec",
    # labels
    "has_emotion", "has_depression", "has_stress", "emo_label", "emo_label_raw",
    "emo_scores_raw", "emo_agreement", "emo_intensity_raw", "emo_classes_available", "valence",
    "phq8_total", "phq8_items", "dep_binary", "dep_instrument", "dep_label_raw",
    "stress_binary", "stress_level", "stress_fraction", "stress_instrument", "stress_label_raw",
    "label_source", "rule_id",
    # split, QC, build
    "split", "split_source", "split_seed", "fold", "qc_status", "qc_flags", "drop_reason",
    "qc_decode_ok", "qc_av_dur_diff_s", "qc_speech_ratio", "qc_clip_ratio", "qc_face_ratio",
    "qc_match_score", "build_version", "label_map_version", "build_commit", "built_at",
]


# v2.0.0 schema: v1 columns plus dimensional ratings (IEMOCAP). v1.0.0 keeps COLUMNS unchanged.
# dim_* are rescaled to -1..1 as (x-3)/2 and clipped; the raw 1-5 averages stay in dim_raw.
COLUMNS_V2 = COLUMNS + ["has_dim", "dim_valence", "dim_arousal", "dim_dominance", "dim_source", "dim_raw"]


def blank_row(**kw):
    row = {c: "" for c in COLUMNS}
    row.update(head="emotion", unit="clip", has_depression="false", has_stress="false",
               qc_status="pass", build_version=BUILD_VERSION, label_map_version=LABEL_MAP_VERSION)
    for k, v in kw.items():
        if k not in row:
            raise KeyError(k)
        row[k] = v
    return row


def b(x):
    return "true" if x else "false"


def js(x):
    return json.dumps(x, ensure_ascii=False, sort_keys=True)


def rel(p):
    """Path relative to DATA_ROOT with forward slashes (stored in every manifest)."""
    return Path(p).resolve().relative_to(DATA_ROOT.resolve()).as_posix()


def abspath(relpath):
    return DATA_ROOT / relpath


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def write_csv(path, rows, columns=COLUMNS):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=columns, extrasaction="raise")
        w.writeheader()
        w.writerows(rows)


def read_csv(path):
    """Every column as a string (never let a parser coerce IDs such as 01-01-08 or 81406)."""
    with open(path, newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def sha256_file(path, chunk=1 << 22):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            buf = f.read(chunk)
            if not buf:
                break
            h.update(buf)
    return h.hexdigest()


def git_commit():
    """build_commit: the git commit of scripts/ if it is a repo, else a hash of the emotion_v1 sources."""
    try:
        out = subprocess.run(["git", "-C", str(DATA_ROOT / "scripts"), "rev-parse", "--short", "HEAD"],
                             capture_output=True, text=True, timeout=10).stdout.strip()
        if out:
            return out
    except Exception:
        pass
    h = hashlib.sha256()
    for p in sorted(Path(__file__).parent.glob("*.py")):
        h.update(p.name.encode() + p.read_bytes())
    return "scripts-sha256:" + h.hexdigest()[:12]


def legacy_splits():
    """Split assignment of the legacy v0 manifest, keyed by (corpus, speaker/group)."""
    rows = read_csv(DATA_ROOT / "manifest.csv")
    out = {}
    for r in rows:
        if r["corpus"] not in ("CREMA-D", "RAVDESS", "CMU_MOSEI"):
            continue  # MELD groups ("dia0") restart per split in v0; MELD is standby-only anyway
        out.setdefault((r["corpus"], r["group"]), set()).add(r["split"])
    bad = {k: v for k, v in out.items() if len(v) > 1}
    if bad:
        raise RuntimeError(f"legacy manifest has groups in several splits: {list(bad)[:5]}")
    return {k: next(iter(v)) for k, v in out.items()}
