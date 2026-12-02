"""Step 0: raw corpus downloads -> one checked manifest that every other script reads. Run once, before extract.py.

  python prepare.py                       every corpus in config `prepare.raw`: build, take audio out of videos,
                                          merge, check every clip, write the report
  python prepare.py --corpus cremad meld  rebuild only these (the other corpora's CSVs from earlier runs are kept)
  python prepare.py --check               only merge + checks + report (e.g. after changing label_map or qc settings)
  python prepare.py --fast                checks open each file but skip decoding (no silence / frame check)
  python prepare.py --limit 20            trial run: 20 clips per corpus, written to <out_subdir>_smoke
  python prepare.py --openface PATH/TO/FeatureExtraction   optional: per-clip OpenFace CSVs for the classic face encoder

Output in data_root/<prepare.out_subdir>/:
  <corpus>.csv         rows found for that corpus (before checks)
  manifest.csv         all corpora after the checks: point config `manifests` at it
  qc.csv               every check, per clip (file durations, which modality failed and why)
  class_counts.csv     clips per corpus x class, after label_map and the checks
  data_report.md       the summary to read before training (counts, speakers, modalities, drops, warnings)
  <corpus>/audio/      16 kHz mono WAVs taken out of video files (MELD, MOSEI or RAVDESS when no WAV is shipped)
Raw files are never changed. Reruns skip audio that was already converted."""
import argparse
import os
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import pandas as pd

from data import assign_splits, load_cfg, map_label, table
from prepare_corpora import BUILDERS

COLS = ["sample_id", "corpus", "split", "role", "group_id", "session", "gender", "emo_label", "emo_label_raw",
        "label_note", "text", "audio_relpath", "video_relpath", "start_s", "end_s", "duration_s",
        "has_audio", "has_video", "has_text", "qc_status", "qc_note"]


def _filled(x):
    return isinstance(x, str) and x.strip() != "" and x.strip().lower() != "nan"


def _num(x, default=None):
    try:
        x = float(x)
        return default if np.isnan(x) else x
    except (TypeError, ValueError):
        return default


def prep_dir(cfg, limit=0):
    p = cfg["prepare"]
    return Path(cfg["data_root"]) / (p.get("out_subdir", "_prepared") + ("_smoke" if limit else ""))


def relativiser(cfg):
    root = os.path.abspath(cfg["data_root"])

    def rel(p):
        a = os.path.abspath(p)
        try:
            r = os.path.relpath(a, root)
        except ValueError:                                         # another drive on Windows
            return Path(a).as_posix()
        return Path(a).as_posix() if r.startswith("..") else Path(r).as_posix()
    return rel


def find_ffmpeg(cfg):
    exe = cfg["prepare"].get("ffmpeg") or shutil.which("ffmpeg")
    if not exe:
        try:
            import imageio_ffmpeg
            exe = imageio_ffmpeg.get_ffmpeg_exe()
        except Exception:
            pass
    return exe


# ---------------- build ----------------
def build(cfg, corpus, limit=0):
    """One corpus -> <prep>/<corpus>.csv (and its audio WAVs)."""
    raw = cfg["prepare"]["raw"].get(corpus)
    root = Path(raw) if Path(raw).is_absolute() else Path(cfg["data_root"]) / raw
    if not root.is_dir():
        raise SystemExit(f"{corpus}: folder not found: {root} (fix prepare.raw.{corpus} in config.yaml, or set it to null)")
    out = prep_dir(cfg, limit)
    gen = out / corpus / "audio"
    opts = dict(cfg["prepare"], heldout_role=cfg["heldout_role"])
    t0 = time.time()
    rows, jobs = BUILDERS[corpus](root, gen, relativiser(cfg), opts)
    if not rows:
        raise SystemExit(f"{corpus}: no clips found under {root}. Is this the right folder?")
    df = pd.DataFrame(rows)
    if limit:                                                       # spread the trial clips over the whole corpus
        df = df.iloc[np.unique(np.linspace(0, len(df) - 1, min(limit, len(df))).round().astype(int))]
    print(f"{corpus}: {len(df)} clips found in {time.time() - t0:.0f} s")
    rel = relativiser(cfg)
    need = {rel(dst) for dst in {j[1] for j in jobs}} & set(df["audio_relpath"])
    jobs = {dst: src for src, dst in jobs if rel(dst) in need}
    failed = {rel(d): e for d, e in convert_audio(cfg, jobs).items()}
    err = df["audio_relpath"].map(failed)
    df["qc_note"] = err.map(lambda e: f"audio extraction failed: {e}" if isinstance(e, str) else "")   # kept by the checks
    df.loc[err.notna(), "audio_relpath"] = ""
    df["corpus"] = corpus
    if "role" not in df:
        df["role"] = "train"
    df["role"] = df["role"].fillna("train")
    df["has_audio"] = df["audio_relpath"].map(_filled)
    df["has_video"] = df["video_relpath"].map(_filled)
    df["has_text"] = df["text"].map(_filled)
    dup = df["sample_id"][df["sample_id"].duplicated()]
    if not dup.empty:
        raise SystemExit(f"{corpus}: duplicate sample ids, e.g. {dup.head(3).tolist()}")
    df = df[[c for c in COLS if c in df] + [c for c in df if c not in COLS]]
    out.mkdir(parents=True, exist_ok=True)
    df.to_csv(out / f"{corpus}.csv", index=False, encoding="utf-8")
    print(f"{corpus}: wrote {out / f'{corpus}.csv'}")


def convert_audio(cfg, jobs):
    """{dst: src} -> 16 kHz mono PCM WAVs with ffmpeg, in parallel; existing outputs are kept. -> {dst: error}."""
    todo = {Path(d): Path(s) for d, s in jobs.items() if not Path(d).exists()}
    if not todo:
        return {}
    exe = find_ffmpeg(cfg)
    if not exe:
        raise SystemExit("ffmpeg is needed to take audio out of video files. Install it (https://ffmpeg.org) or "
                         "pip install imageio-ffmpeg, or set prepare.ffmpeg in config.yaml")
    print(f"converting audio of {len(todo)} files with {exe}")

    def one(item):
        dst, src = item
        dst.parent.mkdir(parents=True, exist_ok=True)
        tmp = dst.with_name(dst.stem + ".part.wav")
        r = subprocess.run([exe, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", str(src), "-vn",
                            "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(tmp)], capture_output=True, text=True)
        if r.returncode or not tmp.exists() or tmp.stat().st_size <= 44:   # 44 bytes = a WAV header with no audio
            tmp.unlink(missing_ok=True)
            err = (r.stderr or "").strip()
            if not err or "does not contain any stream" in err:
                return dst, "the video has no audio stream"
            return dst, err.splitlines()[0][:200]
        os.replace(tmp, dst)
        return dst, None

    failed, done = {}, 0
    with ThreadPoolExecutor(int(cfg["prepare"].get("workers", 8))) as ex:
        for dst, err in ex.map(one, todo.items()):
            done += 1
            if err:
                failed[dst] = err
            if done % 500 == 0 or done == len(todo):
                print(f"  audio {done}/{len(todo)} ({len(failed)} failed)", flush=True)
    return failed


# ---------------- checks ----------------
def probe(row, cfg, deep):
    """Open (and with deep, decode) each modality of one clip. -> dict of results."""
    q = cfg["prepare"].get("qc") or {}
    root = Path(cfg["data_root"])
    start, end = _num(row.get("start_s"), 0.0), _num(row.get("end_s"))
    r = {"sample_id": row["sample_id"], "audio_ok": False, "video_ok": False, "audio_file_s": None, "video_file_s": None,
         "audio_dbfs": None}
    notes = []
    if _filled(row.get("qc_note")):
        notes.append(row["qc_note"])
    if row.get("has_audio") and _filled(row.get("audio_relpath")):
        p = root / row["audio_relpath"]
        try:
            import soundfile as sf
            info = sf.info(str(p))
            r["audio_file_s"] = dur = info.frames / info.samplerate
            if dur < start + 0.1:
                notes.append("audio: clip window outside the file")
            else:
                r["audio_ok"] = True
                if deep:
                    stop = min(end if end is not None else dur, start + cfg["max_seconds"], dur)
                    x, _ = sf.read(str(p), start=int(start * info.samplerate), stop=int(stop * info.samplerate),
                                   dtype="float32", always_2d=True)
                    r["audio_dbfs"] = db = round(float(20 * np.log10(np.sqrt(np.mean(x ** 2)) + 1e-12)), 1) if x.size else -240.0
                    if db < q.get("silence_dbfs", -60):
                        r["audio_ok"] = False
                        notes.append(f"audio: silent ({db} dBFS)")
        except Exception as e:
            notes.append(f"audio: unreadable ({type(e).__name__})" if p.exists() else "audio: file missing")
    if row.get("has_video") and _filled(row.get("video_relpath")):
        p = root / row["video_relpath"]
        if not p.exists():
            notes.append("video: file missing")
        else:
            try:
                import av
                with av.open(str(p)) as c:
                    if not c.streams.video:
                        raise ValueError("no video stream")
                    s = c.streams.video[0]
                    dur = float(s.duration * s.time_base) if s.duration else (c.duration / 1e6 if c.duration else None)
                    r["video_file_s"] = dur
                    if dur is not None and dur < start + 0.1:
                        raise ValueError("clip window outside the file")
                    if deep:
                        if start > 0:
                            c.seek(int(start / s.time_base), stream=s, backward=True)
                        if next(c.decode(s), None) is None:
                            raise ValueError("no frame decoded")
                    r["video_ok"] = True
            except ImportError:
                r["video_ok"] = True                                # PyAV missing: existence is all we can check
            except Exception as e:
                notes.append(f"video: {e}"[:120])
    known = [d for d in (r["audio_file_s"], r["video_file_s"]) if d is not None]
    clip = (end if end is not None else (min(known) if known else None))
    r["duration_s"] = round(clip - start, 3) if clip is not None else None
    if r["duration_s"] is not None:
        if r["duration_s"] < q.get("min_seconds", 0.5):
            notes.append(f"short clip ({r['duration_s']} s)")
        elif r["duration_s"] > q.get("max_seconds_warn", 30):
            notes.append(f"long clip ({r['duration_s']} s; only the first {cfg['max_seconds']} s are used)")
    r["notes"] = "; ".join(notes)
    return r


def check(cfg, limit=0, deep=True):
    """Merge every corpus CSV, run the checks, write manifest.csv, qc.csv, class_counts.csv and data_report.md."""
    out = prep_dir(cfg, limit)
    corpora = [c for c, v in cfg["prepare"]["raw"].items() if v and (out / f"{c}.csv").exists()]
    if not corpora:
        raise SystemExit(f"nothing to check in {out}: run python prepare.py first")
    df = pd.concat([pd.read_csv(out / f"{c}.csv", low_memory=False, keep_default_na=False, na_values=[""])
                    for c in corpora], ignore_index=True)
    for c in ("has_audio", "has_video", "has_text"):
        df[c] = df[c].astype(str).str.lower().isin(["true", "1", "yes"])
    for c in ("role", "qc_note", "label_note", "text", "audio_relpath", "video_relpath"):
        df[c] = df[c].fillna("").astype(str) if c in df else ""
    print(f"checking {len(df)} clips ({'decoding' if deep else 'opening'} files, {cfg['prepare'].get('workers', 8)} threads)")
    t0, res = time.time(), []
    with ThreadPoolExecutor(int(cfg["prepare"].get("workers", 8))) as ex:
        for i, r in enumerate(ex.map(lambda row: probe(row, cfg, deep), df.to_dict("records")), 1):
            res.append(r)
            if i % 2000 == 0 or i == len(df):
                print(f"  {i}/{len(df)} ({time.time() - t0:.0f} s)", flush=True)
    qc = pd.DataFrame(res)
    df["has_audio"] &= qc["audio_ok"].to_numpy()
    df["has_video"] &= qc["video_ok"].to_numpy()
    df["duration_s"] = qc["duration_s"].to_numpy()
    usable = (df["has_audio"]
              | (df["has_video"] & ~df["corpus"].isin(cfg["video_skip_corpora"]))
              | (df["has_text"] & ~df["corpus"].isin(cfg["text_skip_corpora"])))
    df["qc_note"] = qc["notes"].to_numpy()
    df["qc_status"] = np.where(~usable, "drop", np.where(df["qc_note"] != "", "warn", "ok"))
    df.loc[~usable, "qc_note"] = ("no usable modality; " + df.loc[~usable, "qc_note"]).str.rstrip("; ")
    df = df[[c for c in COLS if c in df] + [c for c in df if c not in COLS]]
    df.to_csv(out / "manifest.csv", index=False, encoding="utf-8")
    qc.insert(1, "corpus", df["corpus"].to_numpy())
    qc.to_csv(out / "qc.csv", index=False, encoding="utf-8")
    report(cfg, df, out)


# ---------------- report ----------------
def _table(d):
    cols = [str(c) for c in d.columns]
    lines = ["| " + " | ".join([d.index.name or ""] + cols) + " |", "|" + "---|" * (len(cols) + 1)]
    lines += ["| " + " | ".join([str(i)] + [str(v) for v in row]) + " |" for i, row in zip(d.index, d.to_numpy())]
    return "\n".join(lines)


def report(cfg, df, out):
    classes, k = cfg["classes"], int(cfg["split"]["n_folds"])
    lab = df["emo_label"].map(lambda r: map_label(r, cfg))
    lab = lab.where(lab.notna(), df["emo_label_raw"].map(lambda r: map_label(r, cfg)))
    kept = df[lab.notna() & (df["qc_status"] != "drop") & (df["role"] != "excluded")].assign(label=lab)
    usable = lambda m, skip: kept[f"has_{m}"] & ~kept["corpus"].isin(cfg[skip]) if skip else kept[f"has_{m}"]
    counts = pd.crosstab(kept["corpus"], kept["label"]).reindex(columns=classes, fill_value=0)
    counts["total"] = counts.sum(1)
    counts.loc["all"] = counts.sum()
    counts.index.name = "corpus"
    counts.to_csv(out / "class_counts.csv", encoding="utf-8")

    rows, warn = [], []
    for c, g in df.groupby("corpus", sort=False):
        kg = kept[kept["corpus"] == c]
        gcol = (cfg.get("group_column_by_corpus") or {}).get(c, "group_id")     # what the folds group by
        gcol = gcol if gcol in kg else "group_id"
        unl = g[lab.loc[g.index].isna()]
        top = unl["emo_label"].fillna("(none)").replace("", "(none)").value_counts().head(4)
        rows.append({"corpus": c, "clips found": len(g), "used (7 classes)": len(kg),
                     "no class (label_map)": len(unl) - int((unl["qc_status"] == "drop").sum()),
                     "dropped by checks": int((g["qc_status"] == "drop").sum()),
                     "excluded (role)": int((g["role"] == "excluded").sum()),
                     "speakers": kg["group_id"].nunique(), "fold groups": f"{kg[gcol].nunique()} ({gcol})",
                     "audio": int(usable("audio", None)[kg.index].sum()),
                     "video": int(usable("video", "video_skip_corpora")[kg.index].sum()),
                     "text": int(usable("text", "text_skip_corpora")[kg.index].sum()),
                     "all three": int((usable("audio", None) & usable("video", "video_skip_corpora")
                                       & usable("text", "text_skip_corpora"))[kg.index].sum()),
                     "unmapped labels": ", ".join(f"{i} ({n})" for i, n in top.items())})
        if kg.empty:
            warn.append(f"{c}: no usable clips")
            continue
        held = (kg["role"] == cfg["heldout_role"]).all()
        if not held and kg[gcol].nunique() < k:
            warn.append(f"{c}: only {kg[gcol].nunique()} groups ({gcol}) for {k} folds: folds will be clip-level")
        if kg["group_id"].replace("", np.nan).isna().any():
            warn.append(f"{c}: {int(kg['group_id'].replace('', np.nan).isna().sum())} clips without a speaker id")
        few = [f"{cl} ({counts.loc[c, cl]})" for cl in classes if 0 < counts.loc[c, cl] < k]
        if few and not held:
            warn.append(f"{c}: fewer clips than folds for {', '.join(few)}: some test folds will miss these classes")
        absent = [cl for cl in classes if counts.loc[c, cl] == 0]
        if absent:
            warn.append(f"{c}: no clips of {', '.join(absent)} (macro-F1 on {c} averages over the classes present)")
    summary = pd.DataFrame(rows).set_index("corpus")
    issues = df.loc[df["qc_note"] != "", "qc_note"].str.split("; ").explode()
    issues = issues.str.replace(r"\(.*?\)", "(..)", regex=True).value_counts().head(15)

    # the real test: does data.py read the new manifest, and do the folds keep speakers apart?
    m_rel = relativiser(cfg)(out / "manifest.csv")
    split_lines = []
    try:
        t = table(dict(cfg, manifests=[m_rel]))
        grouped = [c for c, g in t[t["split"] != "external"].groupby("corpus") if g["group"].nunique() >= k]
        for f in range(k):
            p = assign_splits(t, cfg, f)
            for c in grouped:                       # corpora with too few speakers fall back to clip-level folds (warned)
                pc = p[p["corpus"] == c]
                for a, b in (("train", "test"), ("val", "test"), ("train", "val")):
                    assert not set(pc.loc[pc["part"] == a, "group"]) & set(pc.loc[pc["part"] == b, "group"]), \
                        f"{c} fold {f}: {a} and {b} share a speaker"
            if f == 0:
                split_lines.append(_table(p.groupby(["corpus", "part"]).size().unstack(fill_value=0).rename_axis("corpus")))
        split_lines.insert(0, f"data.py reads the manifest: {len(t)} clips. All {k} folds checked for "
                              f"{', '.join(grouped) or 'no corpus (too few speakers)'}: no speaker in two of train / val / "
                              "test. Fold 0:")
    except Exception as e:
        split_lines = [f"**FAILED:** {type(e).__name__}: {e}"]
        warn.append("data.py could not use the manifest (see Splits)")
    if m_rel not in [str(m).replace("\\", "/") for m in cfg["manifests"]]:
        warn.append(f"config.yaml `manifests` does not list {m_rel} yet: training will not see this data")

    mosei = df.loc[(df["corpus"] == "mosei") & (df["label_note"] != ""), "label_note"].value_counts()
    o = cfg["prepare"].get("mosei") or {}
    text = [f"# Data report", "", f"Made {time.strftime('%Y-%m-%d %H:%M')} from `{out}`. Classes: {', '.join(classes)}.",
            "", "## Corpora", "", _table(summary), "",
            "Modality columns count clips the encoders will use (after `video_skip_corpora` / `text_skip_corpora`).", "",
            "## Clips per class (used clips)", "", _table(counts), ""]
    if len(mosei):
        text += ["## MOSEI single-label rule", "",
                 f"neutral if every intensity <= {o.get('neutral_max', 0.0)}; otherwise the strongest emotion if it is "
                 f">= {o.get('min_intensity', 0.33)} and beats the runner-up by >= {o.get('min_margin', 0.0)}; else dropped. "
                 "Report this rule in the paper.", "", _table(mosei.rename("segments").to_frame().rename_axis("outcome")), ""]
    text += ["## Problems found by the checks", "",
             _table(issues.rename("clips").to_frame().rename_axis("problem")) if len(issues) else "None.", "",
             "Per clip: `qc.csv`. `drop` = no usable modality left; `warn` = usable, but look at the note.", "",
             "## Splits", ""] + split_lines + ["", "## Warnings", ""] + ([f"- {w}" for w in warn] or ["None."])
    (out / "data_report.md").write_text("\n".join(text) + "\n", encoding="utf-8")
    print("\n" + _table(counts) + "\n")
    for w in warn:
        print("WARNING:", w)
    print(f"\nmanifest: {out / 'manifest.csv'}\nreport:   {out / 'data_report.md'}")


# ---------------- OpenFace (optional, for the classic face encoder) ----------------
def openface(cfg, exe, limit=0):
    """Runs OpenFace FeatureExtraction once per video file, then writes <openface_dir>/<sample_id>.csv per clip
    (rows inside the clip window, original timestamps kept: the openface_au encoder slices by them)."""
    out = prep_dir(cfg, limit)
    df = pd.read_csv(out / "manifest.csv", low_memory=False)
    df = df[df["has_video"].astype(str).str.lower().isin(["true", "1"]) & ~df["corpus"].isin(cfg["video_skip_corpora"])
            & df["qc_status"].ne("drop")]
    dest = Path(cfg.get("openface_dir") or out / "openface")
    raw = out / "openface_raw"
    dest.mkdir(parents=True, exist_ok=True)
    raw.mkdir(parents=True, exist_ok=True)
    groups = list(df.groupby("video_relpath"))
    print(f"OpenFace on {len(groups)} video files ({len(df)} clips) -> {dest}")

    def one(item):
        src, g = item
        if all((dest / f"{s}.csv").exists() for s in g["sample_id"]):
            return 0
        key = g["sample_id"].iloc[0]
        f = raw / f"{key}.csv"
        if not f.exists():
            subprocess.run([exe, "-f", str(Path(cfg["data_root"]) / src), "-out_dir", str(raw), "-of", key,
                            "-aus", "-gaze", "-pose"], capture_output=True)
        if not f.exists():
            return len(g)
        d = pd.read_csv(f)
        d.columns = [c.strip() for c in d.columns]
        for r in g.itertuples(index=False):
            s, e = _num(r.start_s, 0.0), _num(r.end_s)
            sl = d[(d["timestamp"] >= s - 0.25) & ((d["timestamp"] <= e + 0.25) if e is not None else True)]
            sl.to_csv(dest / f"{r.sample_id}.csv", index=False)
        return 0

    with ThreadPoolExecutor(max(1, int(cfg["prepare"].get("workers", 8)) // 2)) as ex:
        failed = sum(ex.map(one, groups))
    print(f"done; {failed} clips without OpenFace output")
    if not cfg.get("openface_dir"):
        print(f"set `openface_dir: \"{dest.as_posix()}\"` in config.yaml")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--corpus", nargs="*", help="build only these (default: every corpus in prepare.raw)")
    ap.add_argument("--check", action="store_true", help="only merge, check and report")
    ap.add_argument("--fast", action="store_true", help="open files without decoding them")
    ap.add_argument("--limit", type=int, default=0, help="trial run with N clips per corpus")
    ap.add_argument("--openface", metavar="EXE", help="path to OpenFace FeatureExtraction; needs manifest.csv")
    a = ap.parse_args()
    cfg = load_cfg()
    if "prepare" not in cfg:
        raise SystemExit("config.yaml has no `prepare` section")
    if a.openface:
        return openface(cfg, a.openface, a.limit)
    if not a.check:
        names = a.corpus or [c for c, v in cfg["prepare"]["raw"].items() if v]
        unknown = [n for n in names if n not in BUILDERS]
        if unknown:
            raise SystemExit(f"unknown corpus {unknown}; known: {sorted(BUILDERS)}")
        for n in names:
            if not cfg["prepare"]["raw"].get(n):
                raise SystemExit(f"prepare.raw.{n} is not set in config.yaml")
            build(cfg, n, a.limit)
    check(cfg, a.limit, deep=not a.fast)


if __name__ == "__main__":
    main()
