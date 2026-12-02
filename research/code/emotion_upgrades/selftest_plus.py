"""End-to-end check of every extra on CPU, without real data or downloads (Whisper-tiny is used for asr.py if it can be
downloaded; otherwise transcripts are faked and the rest still runs).

  python selftest_plus.py            (temporary folder, deleted; prints SELFTEST_PLUS PASSED)
  python selftest_plus.py --keep DIR keep the fake data, features, predictions, figures and reports in DIR

Fake data: IEMOCAP-, CREMA-D-, MOSEI- and MELD-like corpora with real dialogue structure (IEMOCAP sessions / dialogues,
MELD dialogues held out), tones / colours / words that depend on the emotion (so the models can learn something), and
tiny random transformers encoders (wav2vec2-style audio, DINOv2-style faces, RoBERTa-style text) saved locally and
registered in Phase 1's encoder registry. Not covered: MAE-DFER (needs its repository and checkpoint), MediaPipe face
detection and the ASD track selection on real faces (asd.py's linking / scoring is unit-checked; ASD crops are checked
from a hand-written box file), LoRA (peft)."""
import json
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
CLASSES = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
WORDS = {"neutral": "okay fine", "happy": "great wonderful", "sad": "miserable lonely", "angry": "furious outraged",
         "fear": "scared terrified", "disgust": "gross disgusting", "surprise": "wow unexpected"}
COLOURS = ["gray", "yellow", "blue", "red", "purple", "green", "orange"]


def tone(path, c, sec, rng):
    t = np.arange(int(sec * 16000)) / 16000
    w = 0.3 * np.sin(2 * np.pi * (200 + 80 * c) * t) + 0.02 * rng.standard_normal(len(t))
    path.parent.mkdir(parents=True, exist_ok=True)
    sf.write(path, w.astype(np.float32), 16000)


def video(ffmpeg, path, colour, sec=2.0, src=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    src = f"{src}=" if src else f"color=c={colour}:"
    subprocess.run([ffmpeg, "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                    f"{src}size=64x64:rate=10:duration={sec}", "-c:v", "mpeg4", str(path)], check=True)


def fake_data(root, ffmpeg):
    rng = np.random.default_rng(0)
    rows = []
    base = dict(split="train", role="", qc_status="ok", has_audio=True, has_video=True, has_text=True)
    # IEMOCAP: 5 sessions x 2 dialogues x 6 turns (turn 2 unlabelled: dropped from training, still context)
    for s in range(1, 6):
        for d in range(2):
            dlg = f"Ses0{s}F_impro0{d}"
            for i in range(6):
                spk = "F" if i % 2 == 0 else "M"
                c = (s + d + i) % 7
                sid = f"iemocap_{dlg}_{spk}{i:03d}"
                tone(root / "iemocap" / f"{sid}.wav", c, 1.5, rng)
                rows.append(base | dict(sample_id=sid, corpus="iemocap", group_id=f"Ses0{s}{spk}", session=f"Ses0{s}",
                                        emo_label="xxx" if i == 2 else CLASSES[c], text=f"turn {i} {WORDS[CLASSES[c]]}",
                                        audio_relpath=f"iemocap/{sid}.wav", video_relpath="", dialog_start_s=float(i * 2)))
    # CREMA-D: 10 actors x 7 emotions, audio + face video, fixed sentence
    for a in range(10):
        for c in range(7):
            sid = f"cremad_{1001 + a}_{c}"
            tone(root / "cremad" / f"{sid}.wav", c, 1.5, rng)
            video(ffmpeg, root / "cremad" / f"{sid}.mp4", COLOURS[c])
            rows.append(base | dict(sample_id=sid, corpus="cremad", group_id=str(1001 + a), emo_label=CLASSES[c],
                                    text="It's eleven o'clock", audio_relpath=f"cremad/{sid}.wav", video_relpath=f"cremad/{sid}.mp4"))
    # MOSEI: 10 videos x 4 segments (windows inside one file)
    for v in range(10):
        cs = [(v + k) % 7 for k in range(4)]
        tone(root / "mosei" / f"v{v}.wav", cs[0], 8.0, rng)
        video(ffmpeg, root / "mosei" / f"v{v}.mp4", COLOURS[cs[0]], 8.0)
        for k, c in enumerate(cs):
            rows.append(base | dict(sample_id=f"mosei_v{v}_{k:03d}", corpus="mosei", group_id=f"v{v}", emo_label=CLASSES[c],
                                    text=f"segment {WORDS[CLASSES[c]]}", audio_relpath=f"mosei/v{v}.wav",
                                    video_relpath=f"mosei/v{v}.mp4", start_s=2.0 * k, end_s=2.0 * k + 2))
    # MELD test: 3 dialogues x 5 utterances, held out
    for d in range(3):
        for u in range(5):
            c = (d * 2 + u) % 7
            sid = f"meld_test_dia{d}_utt{u}"
            tone(root / "meld" / f"{sid}.wav", c, 1.5, rng)
            video(ffmpeg, root / "meld" / f"{sid}.mp4", COLOURS[c], src="testsrc")      # varied image: crops differ
            rows.append(base | dict(sample_id=sid, corpus="meld", role="standby_test", group_id=["Ross", "Rachel", "Joey"][u % 3],
                                    emo_label=CLASSES[c], text=f"{WORDS[CLASSES[c]]} really", audio_relpath=f"meld/{sid}.wav",
                                    video_relpath=f"meld/{sid}.mp4", meld_dialogue=d, meld_utterance=u))
    df = pd.DataFrame(rows)
    df.to_csv(root / "manifest.csv", index=False)
    return df


def tiny_models(d, df):
    import torch
    from tokenizers import Tokenizer, models, pre_tokenizers, processors
    from transformers import (BitImageProcessor, Dinov2Config, Dinov2Model, PreTrainedTokenizerFast, RobertaConfig,
                              RobertaModel, Wav2Vec2Config, Wav2Vec2FeatureExtractor, Wav2Vec2Model)
    torch.manual_seed(0)
    words = sorted({w for t in df["text"] for w in str(t).lower().replace("'", " ").split()} | {"a", "b", "c", ":"} |
                   {w for t in WORDS.values() for w in t.split()})
    vocab = {t: i for i, t in enumerate(["<s>", "<pad>", "</s>", "<unk>", "<mask>"] + [w for w in words])}
    tk = Tokenizer(models.WordLevel(vocab, unk_token="<unk>"))
    tk.pre_tokenizer = pre_tokenizers.Whitespace()
    tk.post_processor = processors.TemplateProcessing(single="<s> $A </s>", pair="<s> $A </s> $B </s>",
                                                      special_tokens=[("<s>", 0), ("</s>", 2)])
    tok = PreTrainedTokenizerFast(tokenizer_object=tk, bos_token="<s>", eos_token="</s>", sep_token="</s>", cls_token="<s>",
                                  pad_token="<pad>", unk_token="<unk>", mask_token="<mask>")
    tok.save_pretrained(d / "text")
    RobertaModel(RobertaConfig(vocab_size=len(vocab), hidden_size=32, num_hidden_layers=2, num_attention_heads=2,
                               intermediate_size=64, max_position_embeddings=600, pad_token_id=1)).save_pretrained(d / "text")
    Wav2Vec2FeatureExtractor(feature_size=1, sampling_rate=16000, padding_value=0.0, do_normalize=True,
                             return_attention_mask=True).save_pretrained(d / "audio")
    Wav2Vec2Model(Wav2Vec2Config(hidden_size=32, num_hidden_layers=2, num_attention_heads=2, intermediate_size=64,
                                 conv_dim=(16,) * 7, num_conv_pos_embeddings=16, num_conv_pos_embedding_groups=4,
                                 feat_extract_norm="layer", do_stable_layer_norm=True)).save_pretrained(d / "audio")
    BitImageProcessor(size={"shortest_edge": 64}, crop_size={"height": 56, "width": 56}).save_pretrained(d / "video")
    Dinov2Model(Dinov2Config(hidden_size=32, num_hidden_layers=2, num_attention_heads=2, intermediate_size=64,
                             image_size=56, patch_size=14)).save_pretrained(d / "video")


def register(d):
    import encoders as P1
    P1.REGISTRY["tiny_audio"] = lambda: P1.HFSpeech("tiny_audio", str(d / "audio"))
    P1.REGISTRY["tiny_video"] = lambda: P1.FrameEnc("tiny_video", str(d / "video"), "dinov2")
    P1.REGISTRY["tiny_text"] = lambda: P1.HFText("tiny_text", str(d / "text"))


def call(module, *args):
    sys.argv = [module.__name__ + ".py", *map(str, args)]
    module.main()


def main():
    keep = sys.argv[sys.argv.index("--keep") + 1] if "--keep" in sys.argv else None
    import imageio_ffmpeg
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        tmp = Path(keep) if keep else Path(tmp)
        tmp.mkdir(parents=True, exist_ok=True)
        root, out = tmp / "data", tmp / "out"
        df = fake_data(root, ffmpeg)
        up = yaml.safe_load(open(HERE / "upgrades.yaml", encoding="utf-8"))
        p1 = (HERE / up["phase1_dir"]).resolve()
        cfg = yaml.safe_load(open(p1 / "config.yaml", encoding="utf-8"))
        cfg.update(data_root=str(root), out_dir=str(out), manifests=["manifest.csv"])
        cfg["video"].update(face_detector="none", n_frames=4, fps=4, size=64)
        cfg["split"].update(n_folds=3)
        cfg["train"].update(seeds=[0], epochs=3, batch=16, patience=2)
        cfg["eval"]["n_boot"] = 20
        cfg["sets"] = {"tiny": {"audio": "tiny_audio", "video": "tiny_video", "text": "tiny_text"}}
        (tmp / "config.yaml").write_text(yaml.safe_dump(cfg), encoding="utf-8")
        up["phase1_dir"] = str(p1)
        up["winners"] = {"audio": "tiny_audio", "video": "tiny_video", "text": "tiny_text", "head": "mlp", "loss": "ce",
                         "fusion": "gated", "fusion_run": "fus-tiny-gated-mlp-ce"}
        up["finetune"].update(seeds=[0], epochs=2, patience=2, batch=4, grad_accum=2, workers=0)
        up["perturb"].update(snr_db=[10, 0], babble_pool=8)
        up["saliency"].update(ig_steps=8, max_clips=6, per_class=1, min_word_count=1)
        up["asr"].update(model="openai/whisper-tiny", batch=16, max_new_tokens=8)
        (tmp / "upgrades.yaml").write_text(yaml.safe_dump(up), encoding="utf-8")
        os.environ.update(EMOTION_CONFIG=str(tmp / "config.yaml"), UPGRADES_CONFIG=str(tmp / "upgrades.yaml"),
                          MPLBACKEND="Agg", PYTHONIOENCODING="utf-8", EMOTION_NO_LOG="1")
        tiny_models(tmp / "models", df)
        sys.path.insert(0, str(HERE))
        import common  # noqa: F401  (puts Phase 1 on the path)
        register(tmp / "models")
        import asd, asr, context, evaluate, extract, extract_plus, finetune, late_fuse, report_extras, saliency, swap_eval, sweep_plus, train
        from data import load_cfg, table

        # ---- Phase 1 baseline runs on the tiny encoders ----
        call(extract, "--encoder", "tiny_audio", "tiny_video", "tiny_text")
        for m in ("audio", "video", "text"):
            call(train, "--modality", m, "--encoder", f"tiny_{m}", "--head", "mlp", "--loss", "ce")
        call(train, "--set", "tiny", "--fusion", "gated", "--head", "mlp", "--loss", "ce")
        call(train, "--set", "tiny", "--fusion", "gated", "--head", "mlp", "--loss", "ce", "--meld")
        for m in ("audio", "video", "text"):
            call(train, "--name", f"uni-{m}-tiny_{m}-mlp-ce", "--modality", m, "--encoder", f"tiny_{m}", "--meld")
        print("ok: Phase 1 runs on tiny encoders")

        # ---- 2. dialogue context ----
        c = load_cfg() | {"up": common.UP}
        ctx = context.build(c, 2)
        assert ctx["iemocap_Ses01F_impro00_M001"][0].startswith("A: turn 0") and ctx["iemocap_Ses01F_impro00_M001"][1:] == ("B", 1)
        assert ctx["iemocap_Ses01F_impro00_F004"][2] == 2 and "turn 3" in ctx["iemocap_Ses01F_impro00_F004"][0]
        assert "iemocap_Ses01F_impro00_F000" not in ctx and "mosei_v0_001" not in ctx            # first turn; no dialogue
        assert ctx["meld_test_dia1_utt2"][0].count(": ") == 2 and "meld_test_dia1_utt0" not in ctx      # no cross-dialogue
        assert "turn 2" in ctx["iemocap_Ses01F_impro00_M003"][0]                                  # unlabelled turn as context
        assert "Ross" not in ctx["meld_test_dia0_utt3"][0]                                        # speakers are letters
        call(context, "--turns", "2", "--show", "2")
        call(extract_plus, "--encoder", "tiny_text@ctx0", "tiny_text@ctx2")
        ids0, F0, _, _ = extract.load_features(c, "tiny_text@ctx0")
        ids2, F2, _, m2 = extract.load_features(c, "tiny_text@ctx2")
        f0, f2 = dict(zip(ids0, F0)), dict(zip(ids2, F2))
        assert np.allclose(f0["mosei_v0_001"], f2["mosei_v0_001"])            # no dialogue: identical to @ctx0
        assert not np.allclose(f0["iemocap_Ses01F_impro00_M001"], f2["iemocap_Ses01F_impro00_M001"])
        assert m2["base_encoder"] == "tiny_text" and "context" in m2["note"]
        call(train, "--modality", "text", "--encoder", "tiny_text@ctx2", "--head", "mlp", "--loss", "ce")
        call(train, "--audio", "tiny_audio", "--video", "tiny_video", "--text", "tiny_text@ctx2", "--fusion", "gated",
             "--head", "mlp", "--loss", "ce")
        call(train, "--modality", "text", "--encoder", "tiny_text@ctx0", "--head", "mlp", "--loss", "ce")
        print("ok: dialogue context")

        # ---- 3. Whisper transcripts ----
        try:
            call(asr, "--limit", "0")
            print("ok: asr.py ran Whisper-tiny")
        except Exception as e:                                                # offline: fake transcripts
            print("Whisper-tiny not available, faking transcripts:", repr(e)[:120])
            t = table(c)
            t = t[t["has_audio"] & ~t["corpus"].isin(c["text_skip_corpora"])]
            (out / "asr").mkdir(parents=True, exist_ok=True)
            pd.DataFrame({"sample_id": t["sample_id"], "corpus": t["corpus"], "asr_text": t["text"].str.split().str[1:].str.join(" "),
                          "gold_text": t["text"]}).to_csv(out / "asr" / "transcripts.csv", index=False)
            asr.wer_table(pd.read_csv(out / "asr" / "transcripts.csv", dtype=str, keep_default_na=False)).to_csv(out / "asr" / "wer.csv", index=False)
        tr = pd.read_csv(out / "asr" / "transcripts.csv", dtype=str, keep_default_na=False)
        assert len(tr) == len(df[~df["corpus"].isin(["cremad"]) & (df["emo_label"] != "xxx")]) and (out / "asr" / "wer.csv").exists()
        if (tr["asr_text"].str.strip() == "").all():                         # Whisper hears no words in sine tones
            tr["asr_text"] = tr["gold_text"].str.split().str[1:].str.join(" ")
            tr.to_csv(out / "asr" / "transcripts.csv", index=False)
        call(extract_plus, "--encoder", "tiny_text@asr")
        call(train, "--modality", "text", "--encoder", "tiny_text@asr", "--head", "mlp", "--loss", "ce")
        call(swap_eval, "--run", "uni-text-tiny_text-mlp-ce", "--swap", "text=tiny_text@asr", "--variant", "asr")
        print("ok: Whisper transcripts")

        # ---- 4. noise and occlusion ----
        call(extract_plus, "--perturb")
        for n in ("tiny_audio@white_snr10", "tiny_audio@babble_snr0", "tiny_video@occl_upper", "tiny_video@occl_random"):
            ids, F, M, meta = extract.load_features(c, n)
            assert len(ids) and not any(i.startswith("meld") for i in ids), n            # cross-validation clips only
        cl = dict(zip(*extract.load_features(c, "tiny_audio")[:2]))
        no = dict(zip(*extract.load_features(c, "tiny_audio@white_snr0")[:2]))
        k = next(iter(no))
        assert not np.allclose(cl[k], no[k])
        call(swap_eval, "--run", "fus-tiny-gated-mlp-ce", "--perturb")
        call(swap_eval, "--run", "uni-video-tiny_video-mlp-ce", "--perturb")
        names = {p.name for p in (out / "preds" / "fus-tiny-gated-mlp-ce").glob("*__*.npz")}
        for v in ("white_snr10", "white_snr0", "babble_snr10", "babble_snr0", "occl_upper", "occl_lower", "occl_random"):
            assert f"s0_f0_test__{v}.npz" in names, (v, names)
        print("ok: noise and occlusion")

        # ---- 7. active speaker (hand-written ASD track for one MELD clip) ----
        assert asd.link([[(0, 0, 10, 10), (50, 50, 10, 10)], [(1, 0, 10, 10), (51, 50, 10, 10)]], 0.3)[0]["f"] == [0, 1]
        (out / "asd" / "boxes").mkdir(parents=True, exist_ok=True)
        pd.DataFrame({"time_s": np.arange(0, 2, 0.1), "x": 0.0, "y": 0.0, "w": 24.0, "h": 24.0}).to_csv(
            out / "asd" / "boxes" / "meld_test_dia0_utt1.csv", index=False)
        call(extract_plus, "--encoder", "tiny_video@asd")
        ids, F, _, _ = extract.load_features(c, "tiny_video@asd")
        assert all(i.startswith("meld") for i in ids)
        base = dict(zip(*extract.load_features(c, "tiny_video")[:2]))
        a = dict(zip(ids, F))
        assert not np.allclose(a["meld_test_dia0_utt1"], base["meld_test_dia0_utt1"])     # cropped to the speaker box
        assert np.allclose(a["meld_test_dia0_utt2"], base["meld_test_dia0_utt2"], atol=1e-2)  # no track: largest face
        call(swap_eval, "--run", "fus-tiny-gated-mlp-ce", "--swap", "video=tiny_video@asd", "--split", "external", "--variant", "asd")
        assert (out / "preds" / "fus-tiny-gated-mlp-ce" / "s0_f0_external__asd.npz").exists()
        print("ok: active-speaker faces")

        # ---- 1. fine-tuning + late fusion ----
        for m in ("audio", "video", "text"):
            call(finetune, "--modality", m, "--encoder", f"tiny_{m}", "--head", "mlp", "--loss", "ce")
        call(finetune, "--modality", "audio", "--encoder", "tiny_audio", "--head", "mlp", "--loss", "ce", "--meld")
        fr = preds_io_files(c, "ft-audio-tiny_audio-mlp-ce")
        assert {"s0_f0_val.npz", "s0_f0_test.npz", "s0_f2_test.npz", "s0_f0_external.npz"} <= fr, fr
        te_ft = sorted(np.concatenate([np.load(out / "preds" / "ft-audio-tiny_audio-mlp-ce" / f"s0_f{f}_test.npz")["ids"] for f in range(3)]))
        te_fz = sorted(np.concatenate([np.load(out / "preds" / "uni-audio-tiny_audio-mlp-ce" / f"s0_f{f}_test.npz")["ids"] for f in range(3)]))
        assert te_ft == te_fz, "fine-tuned and frozen runs must test the same clips"
        assert any((out / "ft_cache").iterdir())
        call(late_fuse, "--runs", "ft-audio-tiny_audio-mlp-ce", "ft-video-tiny_video-mlp-ce", "ft-text-tiny_text-mlp-ce", "--name", "late-ft")
        call(late_fuse, "--runs", "uni-audio-tiny_audio-mlp-ce", "uni-video-tiny_video-mlp-ce", "uni-text-tiny_text-mlp-ce", "--name", "late-frozen")
        lf = np.load(out / "preds" / "late-frozen" / "s0_f0_external.npz")
        assert np.allclose(lf["probs"].sum(1), 1) and len(lf["ids"]) == 15
        print("ok: fine-tuning and late fusion")

        # ---- 5. saliency ----
        call(saliency, "--run", "uni-text-tiny_text-mlp-ce")
        call(saliency, "--run", "uni-audio-tiny_audio-mlp-ce", "--max-clips", "3")
        s = out / "figures" / "saliency"
        for f in ("uni-text-tiny_text-mlp-ce/examples.html", "uni-text-tiny_text-mlp-ce/top_words.png",
                  "uni-text-tiny_text-mlp-ce/words.csv", "uni-audio-tiny_audio-mlp-ce/time_profile.png"):
            assert (s / f).exists(), f
        assert list((s / "uni-audio-tiny_audio-mlp-ce").glob("examples_*.png"))
        print("ok: saliency")

        # ---- reports ----
        call(evaluate, "--no-ci")
        call(report_extras)
        rep = (out / "results" / "extras.md").read_text(encoding="utf-8")
        for t in ("1. Fine-tuning", "Late fusion", "2. Dialogue context", "3. Whisper transcripts", "4. Noise and face occlusion",
                  "6. MELD with the active speaker"):
            assert t in rep, (t, rep[:3000])
        assert (out / "figures" / "extras" / "noise_occlusion_fus-tiny-gated-mlp-ce.png").exists()
        main_rep = (out / "results" / "report.md").read_text(encoding="utf-8")
        assert "ft-audio-tiny_audio-mlp-ce" in main_rep and "occl_upper" in main_rep
        for step in range(1, 9):
            call(sweep_plus, "--step", step)
        print(rep)
    print("SELFTEST_PLUS PASSED")


def preds_io_files(c, run):
    return {p.name for p in (c["out"] / "preds" / run).glob("*.npz")}


if __name__ == "__main__":
    main()
