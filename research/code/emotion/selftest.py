"""Check the whole analysis side without a GPU or data: fake predictions -> evaluate -> stats -> plots -> maps.

  python selftest.py              (writes into a temporary folder and deletes it; prints PASSED at the end)
  python selftest.py --keep DIR   keep the fake outputs in DIR to look at the figures
Also runs the self-checks of data.py, faces.py, metrics.py; models.py / losses.py / encoders.py need torch."""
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
CLASSES = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]


def fake_run(out, name, meta, quality, seeds=(0, 1, 2), variants=(), external=False, gates=0, rng=None):
    d = out / "preds" / name
    d.mkdir(parents=True, exist_ok=True)
    (d / "run.json").write_text(json.dumps(meta))
    n = 400
    corpus = np.array(["cremad"] * 150 + ["ravdess"] * 100 + ["mosei"] * 150)
    y = rng.integers(0, 7, n)
    y[corpus == "cremad"] = rng.integers(0, 6, 150)                  # CREMA-D has no surprise
    group = np.array([f"{c}:spk{i % 12}" for i, c in enumerate(corpus)])
    ids = np.array([f"clip{i:04d}" for i in range(n)])
    mdir = out / "models" / name
    mdir.mkdir(parents=True, exist_ok=True)
    folds = range(5)
    for s in seeds:
        for fold in folds:
            r = np.random.default_rng(abs(hash((name, s, fold))) % 2**32)
            te, va = np.arange(n) % 5 == fold, np.arange(n) % 5 == (fold + 1) % 5     # disjoint test folds
            for split, var in [("val", ""), ("test", "")] + [("test", v) for v in variants] + ([("external", "")] if external else []):
                rows = va if split == "val" else (te if split == "test" else np.ones(n, bool))
                q = quality * (0.6 if var.startswith(("miss", "mods")) else 1) * (1 + 0.1 * (fold - 2) / 2)
                logits = r.normal(0, 1, (n, 7)) + q * 3 * np.eye(7)[y]
                P = np.exp(logits) / np.exp(logits).sum(1, keepdims=True)
                extra = {"probs_cal": (P ** 0.8) / (P ** 0.8).sum(1, keepdims=True), "emb": r.normal(0, 1, (n, 16)) + np.eye(7, 16)[y] * 2}
                if gates:
                    g = r.random((n, gates))
                    extra["gates"] = g / g.sum(1, keepdims=True)
                sid = ids if split != "external" else np.char.add("meld", ids)
                cor = corpus if split != "external" else np.array(["meld"] * n)
                np.savez(d / f"s{s}_f{fold}_{split}{'__' + var if var else ''}.npz", ids=sid[rows], y=y[rows], corpus=cor[rows],
                         group=group[rows], probs=P[rows].astype(np.float32), **{k: v[rows] for k, v in extra.items()})
            pd.DataFrame({"epoch": range(10), "train_loss": np.linspace(2, 1, 10), "val_macro_f1": np.linspace(.2, .5, 10)}
                         ).to_csv(mdir / f"history_s{s}_f{fold}.csv", index=False)
            if meta["kind"] != "baseline":
                (mdir / f"layer_weights_s{s}_f{fold}.json").write_text(json.dumps({m: list(np.ones(5) / 5) for m in meta["modalities"]}))


def main():
    for f in ("data.py", "faces.py", "metrics.py"):
        subprocess.run([sys.executable, str(HERE / f)], check=True)
    rng = np.random.default_rng(0)
    keep = sys.argv[sys.argv.index("--keep") + 1] if "--keep" in sys.argv else None
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(keep) if keep else Path(tmp)
        tmp.mkdir(parents=True, exist_ok=True)
        cfg = yaml.safe_load(open(HERE / "config.yaml"))
        cfg["out_dir"] = str(tmp / "out")
        cfg["eval"]["n_boot"] = 50
        cfg["split"]["mode"] = "cv"
        yaml.safe_dump(cfg, open(tmp / "config.yaml", "w"))
        out = tmp / "out"
        em = lambda n, m, **k: {"name": n, "modality": m, "kind": "layers", "params": k.get("p", 3e8),
                                "sec_per_clip": k.get("t", 0.1), "contaminated": k.get("c", [])}
        uni = lambda m, e, h, **k: {"kind": "unimodal", "modalities": [m], "encoders": {m: e}, "set": None, "fusion": "none",
                                    "head": h, "loss": "ce", "loco": k.get("loco"), "train_frac": k.get("frac", 1),
                                    "encoder_meta": {m: em(e, m, **k)}, "contaminated_on": k.get("c", [])}
        for e, q, p in (("wavlm_large", .5, 3e8), ("whisper_large_v3", .55, 6e8), ("egemaps", .2, 1)):
            for h in ("linear", "mlp", "attn"):
                fake_run(out, f"uni-audio-{e}-{h}-ce", uni("audio", e, h, p=p), q + (h == "mlp") * .03, rng=rng)
        fake_run(out, "uni-audio-emotion2vec_plus_large-mlp-ce", uni("audio", "emotion2vec_plus_large", "mlp", c=["cremad"]), .7, rng=rng)
        fake_run(out, "uni-video-clip_b16-mlp-ce", uni("video", "clip_b16", "mlp"), .4, rng=rng)
        fake_run(out, "uni-text-roberta_large-mlp-ce", uni("text", "roberta_large", "mlp"), .3, rng=rng)
        fus = lambda f, h="mlp", l="ce", **k: {"kind": "fusion", "modalities": ["audio", "video", "text"], "set": "generic",
                                              "encoders": {"audio": "wavlm_large", "video": "clip_b16", "text": "roberta_large"},
                                              "fusion": f, "head": h, "loss": l, "loco": k.get("loco"), "train_frac": k.get("frac", 1),
                                              "encoder_meta": {}, "contaminated_on": []}
        for f, q in (("concat", .6), ("gated", .62), ("moe", .63), ("late", .5)):
            fake_run(out, f"fus-generic-{f}-mlp-ce", fus(f), q, gates=3 if f == "gated" else (4 if f == "moe" else 0),
                     variants=("mods_a", "mods_av", "mods_at", "mods_v", "mods_t", "mods_vt", "miss_30", "miss_70", "miss_imbalanced") if f == "gated" else (),
                     external=True, rng=rng)
        for h in ("mlp", "cosine"):
            for l in ("ls", "focal"):
                fake_run(out, f"fus-generic-gated-{h}-{l}", fus("gated", h, l), .6, rng=rng)
        for c in ("cremad", "mosei"):
            fake_run(out, f"fus-generic-gated-mlp-ce-loco_{c}", fus("gated", loco=c), .3, rng=rng)
        fake_run(out, "fus-generic-gated-mlp-ce-frac25", fus("gated", frac=.25), .45, rng=rng)
        fake_run(out, "fus-generic-concat-logreg-sk", fus("concat", "logreg", "-") | {"kind": "baseline"}, .4, seeds=(0,), rng=rng)
        env = dict(os.environ, EMOTION_CONFIG=str(tmp / "config.yaml"), MPLBACKEND="Agg")
        steps = [["evaluate.py"],
                 ["stats.py", "pairs", "--runs", "fus-generic-concat-mlp-ce", "fus-generic-gated-mlp-ce", "fus-generic-moe-mlp-ce"],
                 ["stats.py", "friedman", "--prefix", "uni-audio-"],
                 ["plots.py", "all"], ["plots.py", "delta", "fus-generic-gated-mlp-ce", "uni-audio-wavlm_large-mlp-ce"],
                 ["maps.py", "embed", "fus-generic-gated-mlp-ce"], ["maps.py", "gates", "fus-generic-moe-mlp-ce"],
                 ["maps.py", "layers"], ["maps.py", "crosscorpus"]]
        for s in steps:
            r = subprocess.run([sys.executable, str(HERE / s[0])] + s[1:], env=env, capture_output=True, text=True)
            if r.returncode:
                print(r.stdout[-2000:], r.stderr[-3000:])
                raise SystemExit(f"FAILED: {' '.join(s)}")
            print("ok:", " ".join(s))
        rep = (out / "results" / "report.md").read_text()
        for t in ("Cross-validation: test macro-F1 per fold", "5-fold cross-validation", "Unimodal: audio", "Encoder sets, fusion", "Calibration", "per corpus", "Cross-corpus", "Robustness",
                  "MELD", "FLAGGED", "Learning curve"):
            assert t in rep, t
        figs = {p.relative_to(out / "figures").as_posix() for p in (out / "figures").rglob("*.png")}
        need = ["fus-generic-gated-mlp-ce/confusion.png", "fus-generic-gated-mlp-ce/confusion_cremad.png",
                "fus-generic-gated-mlp-ce/roc_pr.png", "fus-generic-gated-mlp-ce/reliability.png",
                "fus-generic-gated-mlp-ce/per_class.png", "fus-generic-gated-mlp-ce/learning_curves.png",
                "fus-generic-gated-mlp-ce/confusion_MELD.png", "compare/encoders_audio.png", "compare/fusion.png",
                "compare/pareto.png", "compare/ablation_fus-generic-gated-mlp-ce.png", "compare/missing_fus-generic-gated-mlp-ce.png",
                "compare/train_fraction.png", "compare/meld.png", "compare/cv_folds.png", "compare/heads_losses_generic_gated.png",
                "compare/delta_fus-generic-gated-mlp-ce__uni-audio-wavlm_large-mlp-ce.png",
                "maps/fus-generic-gated-mlp-ce_tsne_emotion.png", "maps/fus-generic-gated-mlp-ce_tsne_corpus.png",
                "maps/gates_fus-generic-moe-mlp-ce_emotion.png", "maps/layer_weights.png", "maps/crosscorpus_loco.png"]
        missing = [f for f in need if f not in figs]
        assert not missing, missing
        assert (out / "results" / "stats" / "cd_uni-audio.png").exists()
        print(f"{len(figs)} figures, report and statistics written")
    print("SELFTEST PASSED")


if __name__ == "__main__":
    main()
