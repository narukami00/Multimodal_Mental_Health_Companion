"""Shared Phase 4 helpers: Phase 1 data access (same manifest, windows, folds), the omni model, one clip -> inputs,
and label scoring from next-token probabilities (a full distribution over the 7 classes, so calibration works)."""
import os
import sys
from pathlib import Path

import numpy as np
import yaml

HERE = Path(__file__).parent
OM = yaml.safe_load(open(os.environ.get("OMNI_CONFIG") or HERE / "omni.yaml", encoding="utf-8"))
_P1 = Path(OM["phase1_dir"])
P1DIR = _P1 if _P1.is_absolute() else (HERE / _P1).resolve()
sys.path.insert(0, str(P1DIR))
os.environ.setdefault("CUDA_DEVICE_ORDER", "PCI_BUS_ID")
os.environ.setdefault("CUDA_VISIBLE_DEVICES", str(OM.get("gpu", 1)))

import data as P1  # noqa: E402  (Phase 1: table, splits, load_audio, load_frames)


def load_cfg():
    cfg = P1.load_cfg()
    cfg["om"] = OM
    return cfg


def phase1_parts(cfg):
    """-> {fold: {"val": set, "test": set, "external": set}} of sample ids, read from a finished Phase 1 run's
    prediction files (seed 0). Re-splitting here would differ: StratifiedGroupKFold shuffles differently across
    scikit-learn versions, and the omni env has a newer one than the env that made the Phase 1 folds."""
    import preds_io
    run = cfg["om"]["fold_index_run"]
    parts = {}
    for s, f, sp, v, p in preds_io.files(cfg, run):
        if s == 0 and not v:
            parts.setdefault(f, {})[sp] = set(preds_io.load(p)["ids"].astype(str))
    if not parts:
        raise SystemExit(f"no prediction files for {run} (fold_index_run): cannot reproduce the Phase 1 folds")
    return parts


def load_model(cfg):
    import torch
    from transformers import Qwen2_5OmniProcessor, Qwen2_5OmniThinkerForConditionalGeneration
    m = cfg["om"]["model"]
    model = Qwen2_5OmniThinkerForConditionalGeneration.from_pretrained(
        m["path"], torch_dtype=getattr(torch, m["dtype"]), attn_implementation=m["attn"], device_map="cuda:0").eval()
    proc = Qwen2_5OmniProcessor.from_pretrained(m["path"])
    return model, proc


def label_token_ids(proc, classes):
    """Full token sequence of each class word as the answer starts (capitalised: the model answers "Neutral.").
    Lower-case first tokens are not used: 'fear' starts with the byte 'f', which any f-word shares."""
    tok = proc.tokenizer
    return {c: tok.encode(c.capitalize(), add_special_tokens=False) for c in classes}


def resize_frames(frames, short):
    from PIL import Image
    out = []
    for f in frames:
        im = Image.fromarray(f)
        w, h = im.size
        s = short / min(w, h)
        out.append(np.asarray(im.resize((max(28, round(w * s)), max(28, round(h * s))))))
    return np.stack(out)


def clip_inputs(row, cfg, mode="avt"):
    """-> dict(frames (T,H,W,3) or None, audio (n,) float32 or None, text str or None) for one manifest row.
    Only the modalities in mode are loaded (decoding video is the slow part)."""
    om = cfg["om"]["input"]
    c = dict(cfg, max_seconds=om["max_seconds"])
    out = {"frames": None, "audio": None, "text": None}
    if "v" in mode and row.get("has_video", False):
        try:
            out["frames"] = resize_frames(P1.load_frames(row, c, n=om["n_frames"]), om["frame_short_side"])
        except Exception as e:                                      # noqa: BLE001  missing / broken video: no video
            print("  no video:", row["sample_id"], repr(e)[:100])
    if "a" in mode and row.get("has_audio", False):
        try:
            out["audio"] = P1.load_audio(row, c)
        except Exception as e:                                      # noqa: BLE001
            print("  no audio:", row["sample_id"], repr(e)[:100])
    if "t" in mode and om["use_text"] and row.get("has_text", False):
        out["text"] = str(row["text"])
    return out


def keep_mods(x, mode):
    """Drop the modalities not in mode (letters a / v / t), e.g. mode 'at' = audio + text only."""
    return {"frames": x["frames"] if "v" in mode else None, "audio": x["audio"] if "a" in mode else None,
            "text": x["text"] if "t" in mode else None}


def build(proc, cfg, x):
    """One clip -> processor inputs. Media are passed as arrays (our own windows and frames)."""
    p = cfg["om"]["prompt"]
    content = []
    if x["frames"] is not None:
        content.append({"type": "video"})
    if x["audio"] is not None:
        content.append({"type": "audio"})
    if x["text"] is None:
        q = p["question"]
    elif x.get("context"):                                          # (previous turns, target speaker letter)
        ctx, spk = x["context"]
        q = (f"Previous turns of the conversation: {ctx}\n"
             f'Transcript of this clip (speaker {spk}): "{x["text"]}"\n{p["question"]}')
    else:
        q = f'Transcript: "{x["text"]}"\n{p["question"]}'
    content.append({"type": "text", "text": q})
    conv = [{"role": "system", "content": [{"type": "text", "text": p["system"]}]},
            {"role": "user", "content": content}]
    text = proc.apply_chat_template(conv, add_generation_prompt=True, tokenize=False)
    kw = {"text": [text], "return_tensors": "pt", "padding": True}
    if x["frames"] is not None:
        kw["videos"] = [x["frames"]]
        secs = cfg["om"]["input"]["max_seconds"]
        kw["fps"] = [len(x["frames"]) / secs]
    if x["audio"] is not None:
        kw["audio"] = [x["audio"]]
        kw["sampling_rate"] = 16000
    try:
        return proc(**kw)
    except TypeError:                                               # older / newer processor without fps kwarg
        kw.pop("fps", None)
        return proc(**kw)


def class_probs(model, inputs, seqs, fast=True):
    """log P(class word | prompt) for every class, the whole word -> (k,) probabilities over the classes (sum 1), and
    the total mass the model puts on the 7 words (how well it follows the answer format).
    fast: the clip is encoded once and its KV cache reused for the remaining tokens of multi-token words (as in
    generate); fast=False re-runs the whole prompt per word (the slow reference; smoke.py --check compares them)."""
    import copy

    import torch
    inp = {k: v.to(model.device) for k, v in inputs.items()}
    with torch.no_grad():
        out = model(**inp, use_cache=fast)
        lp0 = torch.log_softmax(out.logits[0, -1].float(), -1)
        L = inp["input_ids"].shape[1]
        per = []
        for s in seqs.values():
            lp = lp0[s[0]]
            if len(s) > 1 and fast:
                ext = torch.tensor([s[:-1]], device=model.device)
                am = torch.cat([inp["attention_mask"], torch.ones_like(ext)], 1)
                o = model(input_ids=ext, attention_mask=am, past_key_values=copy.deepcopy(out.past_key_values),
                          cache_position=torch.arange(L, L + ext.shape[1], device=model.device), use_cache=True)
                lps = torch.log_softmax(o.logits[0].float(), -1)
                lp = lp + sum(lps[j, s[j + 1]] for j in range(len(s) - 1))
            elif len(s) > 1:
                ext = torch.tensor([s[:-1]], device=model.device)
                ids = torch.cat([inp["input_ids"], ext], 1)
                am = torch.cat([inp["attention_mask"], torch.ones_like(ext)], 1)
                logits = model(**{**inp, "input_ids": ids, "attention_mask": am}).logits[0, -len(s) + 1:].float()
                lps = torch.log_softmax(logits, -1)
                lp = lp + sum(lps[j, s[j + 1]] for j in range(len(s) - 1))
            per.append(lp)
        per = torch.stack(per)
    return torch.softmax(per, 0).cpu().numpy(), float(per.exp().sum())
