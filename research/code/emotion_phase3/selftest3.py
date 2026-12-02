"""CPU end-to-end check of Phase 3 on fake predictions and features (no data, no GPU): python selftest3.py
Builds a temporary out_dir with the runs phase3.yaml expects, runs steps 1-5 through sweep3.py and checks the outputs."""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import pandas as pd
import yaml

HERE = Path(__file__).parent
K = 7
CORP = {"cremad": ("audio", "video"), "ravdess": ("audio", "video"), "iemocap": ("audio", "text"),
        "mosei": ("audio", "video", "text")}


def clips(rng):
    rows = []
    for c in CORP:
        for spk in range(10):
            for i in range(25):
                rows.append({"sample_id": f"{c}_{spk}_{i}", "corpus": c, "group": f"{c}:{spk}", "fold": spk % 5,
                             "y": int(rng.integers(K)), "split": "cv"})
    for i in range(150):
        rows.append({"sample_id": f"meld_{i}", "corpus": "meld", "group": f"meld:{i % 30}", "fold": -1,
                     "y": int(rng.integers(K)), "split": "external"})
    df = pd.DataFrame(rows)
    df["val"] = (df.groupby("group").cumcount() % 7 == 0) & (df.split == "cv")
    return df


def probs(y, rng, strength):
    z = rng.normal(0, 1, (len(y), K)) + strength * np.eye(K)[y]
    p = np.exp(z) / np.exp(z).sum(1, keepdims=True)
    return p.astype(np.float32)


def save(out, run, s, f, split, d, p, emb=None, variant=""):
    dd = out / "preds" / run
    dd.mkdir(parents=True, exist_ok=True)
    extra = {"emb": emb.astype(np.float16)} if emb is not None else {}
    np.savez(dd / f"s{s}_f{f}_{split}{'__' + variant if variant else ''}.npz",
             ids=np.array(d.sample_id.tolist(), dtype=str), y=d.y.to_numpy(), corpus=np.array(d.corpus.tolist(), dtype=str),
             group=np.array(d.group.tolist(), dtype=str), probs=p, probs_cal=p, **extra)


def meta(out, run, **kw):
    (out / "preds" / run / "run.json").write_text(json.dumps({"run": run, **kw}), encoding="utf-8")


def build(out, rng):
    df = clips(rng)
    cv, ex = df[df.split == "cv"], df[df.split == "external"]
    uni = {"ft-audio-wavlm_large-mlp-ce": ("audio", 2.0), "ft-video-clip_b16-mlp-ce": ("video", 1.5),
           "ft-text-roberta_large-mlp-ce": ("text", 1.0), "uni-audio-wavlm_large-mlp-ce": ("audio", 1.8),
           "uni-video-clip_b16-mlp-ce": ("video", 1.2), "uni-text-roberta_large-mlp-ce": ("text", 0.8),
           "uni-text-roberta_large@ctx3-mlp-ce": ("text", 1.1)}
    for run, (m, st) in uni.items():
        seeds = [0, 1] if "ctx3" in run else [0]
        for s in seeds:
            for f in range(5):
                for split, d in (("val", cv[(cv.fold != f) & cv.val]), ("test", cv[cv.fold == f]), ("external", ex)):
                    d = d[d.corpus.map(lambda c: c == "meld" or m in CORP[c])]
                    save(out, run, s, f, split, d, probs(d.y.to_numpy(), rng, st), rng.normal(size=(len(d), 16)) + d.y.to_numpy()[:, None])
        meta(out, run, kind="unimodal", modalities=[m], encoders={m: run.split("-")[2]}, folds=list(range(5)),
             head="mlp", loss="ce")
    fr = "fus-generic-late-cosine-wce"
    for f in range(5):
        for split, d in (("val", cv[(cv.fold != f) & cv.val]), ("test", cv[cv.fold == f]), ("external", ex)):
            emb = rng.normal(size=(len(d), 16)) + d.y.to_numpy()[:, None] + 3 * pd.factorize(d.corpus)[0][:, None]
            save(out, fr, 0, f, split, d, probs(d.y.to_numpy(), rng, 2.2), emb)
            if split == "test":
                for v, st in (("babble_snr0", 0.8), ("miss_50", 1.4)):
                    save(out, fr, 0, f, split, d, probs(d.y.to_numpy(), rng, st), variant=v)
    meta(out, fr, kind="fusion", modalities=["audio", "video", "text"], folds=list(range(5)))
    for c in CORP:
        lo = f"{fr}-loco_{c}"
        save(out, lo, 0, 0, "val", cv[(cv.corpus != c) & cv.val], probs(cv[(cv.corpus != c) & cv.val].y.to_numpy(), rng, 2.2))
        save(out, lo, 0, 0, "test", cv[cv.corpus == c], probs(cv[cv.corpus == c].y.to_numpy(), rng, 0.7))
        meta(out, lo, kind="fusion", loco=c, folds=[0])
    for enc, kind, S in (("wavlm_large", "layers", 4), ("clip_b16", "frames", 3)):
        m = "audio" if kind == "layers" else "video"
        d = cv[cv.corpus.map(lambda c: m in CORP[c])]
        fd = out / "features" / enc
        fd.mkdir(parents=True, exist_ok=True)
        x = rng.normal(size=(len(d), S, 32)) + d.y.to_numpy()[:, None, None] + pd.factorize(d.corpus)[0][:, None, None]
        np.savez(fd / "shard_00000.npz", ids=np.array(d.sample_id.tolist(), dtype=str), feats=x.astype(np.float16),
                 mask=np.ones((len(d), S), bool))
        (fd / "meta.json").write_text(json.dumps({"kind": kind, "modality": m}), encoding="utf-8")


def main():
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    rng = np.random.default_rng(0)
    with tempfile.TemporaryDirectory() as t:
        t = Path(t)
        out = t / "out"
        build(out, rng)
        conf = t / "config.yaml"
        conf.write_text(yaml.safe_dump({"out_dir": str(out), "classes": ["neutral", "happy", "sad", "angry", "fear",
                                                                          "disgust", "surprise"],
                                        "split": {"mode": "cv", "n_folds": 5}}), encoding="utf-8")
        p3 = yaml.safe_load(open(HERE / "phase3.yaml", encoding="utf-8"))
        p3["upgrades_dir"] = str((HERE / p3["upgrades_dir"]).resolve())
        p3["probes"]["min_clips_per_speaker"] = 10
        (t / "phase3.yaml").write_text(yaml.safe_dump(p3), encoding="utf-8")
        env = {**os.environ, "EMOTION_CONFIG": str(conf), "PHASE3_CONFIG": str(t / "phase3.yaml"), "EMOTION_NO_LOG": "1"}
        for runs, name in ((["ft-audio-wavlm_large-mlp-ce", "ft-video-clip_b16-mlp-ce", "ft-text-roberta_large-mlp-ce"],
                            "late-ft-wavlm_large_clip_b16_roberta_large"),
                           (["uni-audio-wavlm_large-mlp-ce", "uni-video-clip_b16-mlp-ce", "uni-text-roberta_large-mlp-ce"],
                            "late-frozen-wavlm_large_clip_b16_roberta_large")):
            r = subprocess.run([sys.executable, str(Path(p3["upgrades_dir"]) / "late_fuse.py"), "--runs", *runs, "--name", name],
                               env=env, capture_output=True, text=True)
            assert r.returncode == 0, r.stderr[-2000:]
        r = subprocess.run([sys.executable, str(HERE / "sweep3.py"), "--all"], env=env, capture_output=True, text=True)
        print(r.stdout[-3000:])
        if r.stderr.strip():
            print(r.stderr[-4000:])
        assert "(0 failed)" in r.stdout and "failed with" not in r.stdout, "a step failed"
        res = out / "results" / "phase3"
        for f in ("baseline.json", "baseline.md", "probes.csv", "probes.md", "swaps.csv", "disagreement.csv",
                  "swaps.md", "calibration.csv", "calibration.md", "gate.md", "gate.csv", "phase3.md"):
            assert (res / f).exists(), f"missing {f}"
        for f in ("probes.png", "swaps.png", "risk_coverage.png", "coverage.png"):
            assert (out / "figures" / "phase3" / f).exists(), f"missing figure {f}"
        cal = pd.read_csv(res / "calibration.csv")
        assert {"test", "external", "test__babble_snr0", "loco_mosei"} <= set(cal.condition), set(cal.condition)
        ins = cal[(cal.condition == "test") & (cal.corpus == "all")]["coverage"].mean()
        lf = cal[(cal.run == "late-ft-wavlm_large_clip_b16_roberta_large") & (cal.condition == "test") & (cal.corpus == "all")]
        assert lf["ece"].mean() < 0.08, f"late fusion not recalibrated: ECE {lf['ece'].mean():.3f}"
        assert 0.8 < ins < 0.98, f"in-corpus conformal coverage {ins}"
        sw = pd.read_csv(res / "swaps.csv")
        assert set(sw.modality) == {"audio", "video", "text"}, set(sw.modality)
        pr = pd.read_csv(res / "probes.csv")
        assert len(pr) >= 4 and pr["corpus"].notna().all(), pr
        g = pd.read_csv(res / "gate.csv")
        assert set(g.method) >= {"fixed", "equal", "maxconf", "entropy", "gate", "oracle"}, set(g.method)
        assert (out / "preds" / "gate-ftctx-wavlm_large_clip_b16_roberta_large" / "run.json").exists()
        print((res / "gate.md").read_text(encoding="utf-8")[:2500])
        print((res / "phase3.md").read_text(encoding="utf-8")[:3000])
        print("\nselftest3: all checks passed")


if __name__ == "__main__":
    main()
