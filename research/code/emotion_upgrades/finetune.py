"""Fine-tune a winning encoder end to end (encoder unfrozen + the same head as its frozen run), with the same folds,
seeds, loss, early stopping, temperature scaling and prediction files as Phase 1's train.py.

  python finetune.py --modality audio --encoder wavlm_large --head mlp --loss ce
  python finetune.py --modality text  --encoder roberta_large            (head / loss default to upgrades.yaml winners)
  python finetune.py --modality video --encoder clip_b16 --fold 0        one fold (spread folds over sessions)
  python finetune.py ... --meld                                          MELD once, with the saved models
  python finetune.py ... --limit 5                                       smoke test (1 epoch, seed 0, out_dir/smoke)

Run name ft-<modality>-<encoder>-<head>-<loss>; its frozen twin is uni-<modality>-<encoder>-<head>-<loss>.
Same clips as the frozen run: a clip counts if the frozen features of this encoder have it (e.g. a face was found).
Encoder -> head, exactly as in the frozen pipeline, but differentiable:
  audio  WavLM / HuBERT / Whisper encoder: every hidden layer, mean + std over the valid frames -> learned layer sum
  text   transformers text encoders: every (stride-th) layer, mean over tokens -> learned layer sum
  video  CLIP / SigLIP2 / DINOv2 per face frame -> mean over frames; VideoMAE / MAE-DFER on 16 face frames
Not supported: emotion2vec, eGeMAPS, OpenFace (not trainable here), MARLIN (its package's training API is unverified).
LLM text encoders (qwen3_4b) are tuned with LoRA (pip install peft); the others fully, with the CNN front-end of
WavLM / HuBERT kept frozen. Saved models hold only the trained weights (+ the checkpoint name)."""
import argparse
import io
import json
import math
import os
import time

import numpy as np
import pandas as pd
import torch
from sklearn.metrics import f1_score
from torch.utils.data import DataLoader, Dataset

from common import load                          # first: puts Phase 1's folder on sys.path
import encoders as P1                                         # Phase 1
import preds_io
from data import MODS, assign_splits, cv_folds, load_audio, smoke, table
from encoders_plus import MAEDFEREnc, get_plus
from extract import feat_dir, load_features
from faces import crop_faces
from losses import Criterion
from models import EmotionModel
from train import fit_temperature

DEV = P1.DEV


def family(enc):
    for cls, fam in ((P1.WhisperEnc, "whisper"), (P1.HFSpeech, "speech"), (P1.HFText, "text"), (P1.FrameEnc, "frames"),
                     (P1.VideoMAEEnc, "videomae"), (MAEDFEREnc, "maedfer")):
        if isinstance(enc, cls):
            return fam
    raise SystemExit(f"{enc.name}: fine-tuning supports WavLM / HuBERT / Whisper, transformers text encoders, "
                     "CLIP / SigLIP2 / DINOv2, VideoMAE and MAE-DFER")


# ---------------- media (cached once: the window cut, the face crops) ----------------
class Clips(Dataset):
    def __init__(self, rows, cfg, fam, n_frames):
        self.rows = rows.reset_index(drop=True)
        self.cfg, self.fam, self.n = cfg, fam, n_frames
        v, ft = cfg["video"], cfg["up"]["finetune"]
        self.cache = ft["cache"]
        if fam in ("speech", "whisper"):
            self.dir = cfg["out"] / "ft_cache" / f"audio_{cfg['max_seconds']}s"
        elif fam != "text":
            self.dir = cfg["out"] / "ft_cache" / (f"faces_n{n_frames}_s{v['size']}_{v['face_detector']}_m{v['margin']}"
                                                  f"_fps{v['fps']}_{cfg['max_seconds']}s")
        if fam != "text" and self.cache:
            self.dir.mkdir(parents=True, exist_ok=True)

    def __len__(self):
        return len(self.rows)

    def _save(self, path, **arrays):
        tmp = path.with_suffix(f".{os.getpid()}.tmp.npz")
        np.savez(tmp, **arrays)
        os.replace(tmp, path)

    def item(self, r):
        sid = str(r["sample_id"])
        if self.fam == "text":
            return str(r["text"])
        if self.fam in ("speech", "whisper"):
            f = self.dir / f"{sid}.npz"
            if self.cache and f.exists():
                return np.load(f)["a"].astype(np.float32) / 32767
            w = load_audio(r, self.cfg)
            if self.cache:
                self._save(f, a=(np.clip(w, -1, 1) * 32767).astype(np.int16))
            return w
        f = self.dir / f"{sid}.npz"
        if self.cache and f.exists():
            z = np.load(f)
            buf, cut = z["jpg"].tobytes(), np.concatenate([[0], np.cumsum(z["len"])])
            from PIL import Image
            faces = np.stack([np.asarray(Image.open(io.BytesIO(buf[cut[i]:cut[i + 1]])).convert("RGB")) for i in range(len(z["len"]))])
            return faces, z["has"]
        faces, has = crop_faces(P1.load_frames(r, self.cfg, n=self.n), self.cfg)
        if self.cache:
            from PIL import Image
            parts = []
            for fc in faces:
                b = io.BytesIO()
                Image.fromarray(fc).save(b, format="JPEG", quality=95)
                parts.append(b.getvalue())
            self._save(f, jpg=np.frombuffer(b"".join(parts), np.uint8), len=np.array([len(p) for p in parts]), has=has)
        return faces, has

    def __getitem__(self, i):
        r = self.rows.iloc[i]
        try:
            return i, self.item(r), int(r["y"])
        except Exception as e:
            print("skip", r["sample_id"], repr(e)[:120], flush=True)
            return i, None, int(r["y"])


def collate(b):
    b = [x for x in b if x[1] is not None]
    return [x[0] for x in b], [x[1] for x in b], torch.tensor([x[2] for x in b], dtype=torch.long)


# ---------------- encoder forward (differentiable versions of Phase 1's encode) ----------------
def masked_mean_std(h, n):
    """h (B, T, D), n (B,) valid lengths -> (B, 2D) mean and std over the valid frames."""
    m = (torch.arange(h.shape[1], device=h.device)[None] < n[:, None]).float()[..., None]
    c = m.sum(1).clamp(min=1)
    mu = (h * m).sum(1) / c
    sd = (((h - mu[:, None]) ** 2 * m).sum(1) / c).clamp(min=1e-8).sqrt()
    return torch.cat([mu, sd], -1)


def encode_batch(enc, fam, items, train, cfg):
    """-> feats (B, S, D) float, mask (B, S) bool."""
    if fam == "speech":
        x = enc.fe(items, sampling_rate=16000, padding=True, return_attention_mask=True, return_tensors="pt")
        am = x["attention_mask"].to(DEV)
        out = enc.m(input_values=x["input_values"].to(DEV), attention_mask=am if enc.fe.return_attention_mask else None,
                    output_hidden_states=True)
        base = getattr(enc.m, "base_model", enc.m)
        n = base._get_feat_extract_output_lengths(am.sum(1)).long()
        f = torch.stack([masked_mean_std(h.float(), n) for h in out.hidden_states], 1)
        return f, torch.ones(f.shape[:2], dtype=torch.bool, device=DEV)
    if fam == "whisper":
        x = enc.fe(items, sampling_rate=16000, return_tensors="pt").input_features.to(DEV)
        hs = enc.m(x, output_hidden_states=True).hidden_states
        n = torch.tensor([min(hs[0].shape[1], max(1, math.ceil(len(w) / 16000 * 50))) for w in items], device=DEV)
        f = torch.stack([masked_mean_std(h.float(), n) for h in hs], 1)
        return f, torch.ones(f.shape[:2], dtype=torch.bool, device=DEV)
    if fam == "text":
        t = enc.tok(items, padding=True, truncation=True, max_length=enc.max_len, return_tensors="pt").to(DEV)
        hs = enc.m(**t, output_hidden_states=True).hidden_states
        m = t["attention_mask"][..., None].float()
        idx = sorted(set(range(0, len(hs), enc.stride)) | {len(hs) - 1})
        f = torch.stack([(hs[i].float() * m).sum(1) / m.sum(1).clamp(min=1) for i in idx], 1)
        return f, torch.ones(f.shape[:2], dtype=torch.bool, device=DEV)
    faces = np.stack([f for f, _ in items])                                         # (B, n, H, W, 3)
    has = torch.as_tensor(np.stack([h for _, h in items]), device=DEV)
    if train and cfg["up"]["finetune"]["video_flip"]:
        flip = np.random.random(len(faces)) < 0.5
        faces[flip] = faces[flip][:, :, :, ::-1]
    B, n = faces.shape[:2]
    if fam == "frames":
        px = enc.p(images=list(faces.reshape(B * n, *faces.shape[2:])), return_tensors="pt")["pixel_values"].to(DEV)
        return enc.forward_px(px).float().reshape(B, n, -1), has
    if fam == "videomae":
        px = enc.p([list(v) for v in faces], return_tensors="pt")["pixel_values"].to(DEV)
        return enc.m(pixel_values=px).last_hidden_state.float().mean(1, keepdim=True), has.any(1, keepdim=True)
    return enc.forward_faces(faces).float()[:, None], has.any(1, keepdim=True)        # maedfer


class FT(torch.nn.Module):
    def __init__(self, enc, fam, head, mod, cfg):
        super().__init__()
        self.enc, self.fam, self.head, self.mod, self.cfg = enc, fam, head, mod, cfg
        self.enc_m = enc.m                                     # registered: .parameters() / state_dict() see it

    def forward(self, items, train=False):
        f, m = encode_batch(self.enc, self.fam, items, train, self.cfg)
        B = f.shape[0]
        logits, _, z, _ = self.head({self.mod: f}, {self.mod: m}, torch.ones(B, 1, dtype=torch.bool, device=f.device))
        return logits.float(), z.float()


def build(enc_name, mod, head, cfg, spec=None, sample=None):
    ft = cfg["up"]["finetune"]
    enc = get_plus(enc_name, cfg)
    if enc.modality != mod:
        raise SystemExit(f"{enc_name} is a {enc.modality} encoder")
    fam = family(enc)
    enc.load()
    if fam == "whisper":
        enc.m, enc.dtype = enc.m.float(), torch.float32
    lora = ft["lora"] if ft["lora"] != "auto" else (fam == "text" and enc.llm)
    if fam == "text" and enc.llm and not lora:
        enc.m = enc.m.float()
    if fam == "text" and enc.tok.pad_token is None:
        enc.tok.pad_token = enc.tok.eos_token
    for k in ("layerdrop", "encoder_layerdrop"):              # LayerDrop skips layers in training, so the number of
        if getattr(enc.m.config, k, 0):                        # hidden states would change from batch to batch (24 vs 25)
            setattr(enc.m.config, k, 0.0)
    if fam == "speech" and ft["freeze_feature_encoder"] and hasattr(enc.m, "freeze_feature_encoder"):
        enc.m.freeze_feature_encoder()
    if lora:
        from peft import LoraConfig, get_peft_model
        enc.m = get_peft_model(enc.m, LoraConfig(r=ft["lora_r"], lora_alpha=2 * ft["lora_r"], lora_dropout=0.05,
                                                 target_modules="all-linear"))
    if ft["grad_checkpointing"] and hasattr(enc.m, "gradient_checkpointing_enable"):
        try:
            enc.m.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
        except (TypeError, ValueError):
            pass
    if spec is None:                                           # slot count and size from one clip
        with torch.no_grad():
            f, _ = encode_batch(enc, fam, [sample], False, cfg)
        kind = {"speech": "layers", "whisper": "layers", "text": "layers", "frames": "frames"}.get(fam, "vector")
        spec = {mod: {"S": int(f.shape[1]), "D": int(f.shape[2]), "kind": kind}}
    model = FT(enc, fam, EmotionModel(spec, len(cfg["classes"]), "none", head, cfg), mod, cfg).to(DEV)
    return model, spec, bool(lora)


def trained_state(model):
    return {k: v.detach().cpu().clone() for k, v in model.named_parameters() if v.requires_grad}


@torch.no_grad()
def predict(model, loader, n, bf16):
    model.eval()
    L, Z, got = torch.zeros(n, len(model.cfg["classes"])), None, np.zeros(n, bool)
    for pos, items, _ in loader:
        if not items:
            continue
        with torch.autocast("cuda", dtype=torch.bfloat16, enabled=bf16):
            lg, z = model(items)
        if Z is None:
            Z = torch.zeros(n, z.shape[1])
        L[pos], Z[pos], got[pos] = lg.cpu(), z.cpu(), True
    return L, Z, got


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--modality", required=True, choices=MODS)
    ap.add_argument("--encoder", required=True)
    ap.add_argument("--head")
    ap.add_argument("--loss")
    ap.add_argument("--seeds", nargs="*", type=int)
    ap.add_argument("--fold", type=int)
    ap.add_argument("--meld", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    ft, w = cfg["up"]["finetune"], cfg["up"]["winners"]
    head, loss = a.head or w["head"], a.loss or w["loss"]
    run = f"ft-{a.modality}-{a.encoder}-{head}-{loss}".replace("+", "_")
    seeds = [0] if a.limit and a.seeds is None else (a.seeds or ft["seeds"])
    epochs = 1 if a.limit else ft["epochs"]
    bf16 = ft["bf16"] and DEV == "cuda"
    k = len(cfg["classes"])

    base = smoke(table(cfg), a.limit)
    use = base[f"has_{a.modality}"].to_numpy().copy()
    if (feat_dir(cfg, a.encoder) / "meta.json").exists():     # the frozen run's clips: those with valid features
        ids, _, M, _ = load_features(cfg, a.encoder)
        ok = set(np.asarray(ids)[M.any(1)].astype(str))
        use &= base["sample_id"].astype(str).isin(ok).to_numpy()
    y = base["y"].to_numpy(np.int64)
    mdir = cfg["out"] / "models" / run
    mdir.mkdir(parents=True, exist_ok=True)
    probe = get_plus(a.encoder, cfg)
    fam = family(probe)
    n_frames = cfg["up"]["maedfer"]["frames"] if fam == "maedfer" else (16 if fam == "videomae" else cfg["video"]["n_frames"])
    folds = [a.fold] if a.fold is not None else cv_folds(cfg)
    workers = 0 if fam == "text" else ft["workers"]

    def loader(ix, shuffle, bs):
        ds = Clips(base.iloc[ix], cfg, fam, n_frames)
        return DataLoader(ds, batch_size=bs, shuffle=shuffle, num_workers=workers, collate_fn=collate,
                          persistent_workers=workers > 0)

    meta = {"run": run, "kind": "unimodal", "extra": "finetune", "modalities": [a.modality], "encoders": {a.modality: a.encoder},
            "set": None, "fusion": "none", "head": head, "loss": loss, "loco": None, "train_frac": 1,
            "split_mode": cfg["split"]["mode"], "folds": folds, "n": {}, "contaminated_on": [],
            "frozen_baseline": f"uni-{a.modality}-{a.encoder}-{head}-{loss}".replace("+", "_"), "finetune": ft,
            "encoder_meta": {a.modality: probe.info()}, "config": {kk: cfg[kk] for kk in ("train", "loss", "head", "split")}}
    flagged = set()
    for fold in folds:
        df = assign_splits(base, cfg, fold)
        part = df["part"].to_numpy()
        idx = {s: np.flatnonzero((part == s) & use) for s in ("train", "val", "test", "external")}
        for s in ("train", "val", "test"):
            if not len(idx[s]):
                raise SystemExit(f"fold {fold}: no {s} clips with {a.modality}")
        flagged |= set(probe.contaminated) & (set(df["corpus"].iloc[idx["test"]]) | set(df["corpus"].iloc[idx["external"]]))
        meta["n"][f"fold{fold}"] = {s: int(len(v)) for s, v in idx.items()}
        print(f"{run} fold {fold}: train {len(idx['train'])} val {len(idx['val'])} test {len(idx['test'])}", flush=True)
        for seed in seeds:
            torch.manual_seed(seed)
            np.random.seed(seed)
            path = mdir / f"ft_s{seed}_f{fold}.pt"
            if a.meld:
                if not path.exists():
                    raise SystemExit(f"{path} not found: fine-tune first (same command without --meld)")
                ck = torch.load(path, map_location="cpu", weights_only=False)
                model, _, _ = build(a.encoder, a.modality, head, cfg, spec=ck["spec"])
                model.load_state_dict(ck["trained"], strict=False)
                ex = idx["external"]
                if not len(ex):
                    raise SystemExit("no external (held-out) clips")
                L, Z, got = predict(model, loader(ex, False, 2 * ft["batch"]), len(ex), bf16)
                preds_io.save(cfg, run, seed, fold, "external", df.iloc[ex[got]], L[got].softmax(-1),
                              (L[got] / ck["T"]).softmax(-1), Z[got])
                del model
                continue
            probe_ds = Clips(base.iloc[idx["train"][:20]], cfg, fam, n_frames)
            first = next((x for x in (probe_ds[i][1] for i in range(len(probe_ds))) if x is not None), None)
            if first is None:
                raise SystemExit("could not load any training clip (see the skip messages)")
            model, spec, lora = build(a.encoder, a.modality, head, cfg, sample=first)
            meta["trainable_params"] = int(sum(p.numel() for p in model.parameters() if p.requires_grad))
            meta["lora"] = lora
            crit = Criterion(loss, y[idx["train"]], k, cfg, DEV)
            enc_p = [p for n_, p in model.named_parameters() if p.requires_grad and not n_.startswith("head.")]
            opt = torch.optim.AdamW([{"params": enc_p, "lr": ft["lr_encoder"]},
                                     {"params": list(model.head.parameters()), "lr": ft["lr_head"]}],
                                    weight_decay=ft["weight_decay"])
            tr = loader(idx["train"], True, ft["batch"])
            va = loader(idx["val"], False, 2 * ft["batch"])
            total = max(1, epochs * math.ceil(len(tr) / ft["grad_accum"]))
            warm = max(1, int(ft["warmup"] * total))
            sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min((s + 1) / warm, max(0.0, (total - s) / max(1, total - warm))))
            best, state, bad, hist, t0 = -1.0, None, 0, [], time.time()
            for ep in range(epochs):
                model.train()
                tot, nb = 0.0, 0
                opt.zero_grad()
                for step, (pos, items, yb) in enumerate(tr):
                    if not items:
                        continue
                    with torch.autocast("cuda", dtype=torch.bfloat16, enabled=bf16):
                        lg, z = model(items, train=True)
                    l = crit(lg, yb.to(DEV), emb=z) / ft["grad_accum"]
                    l.backward()
                    tot, nb = tot + l.item() * ft["grad_accum"], nb + 1
                    if (step + 1) % ft["grad_accum"] == 0 or step + 1 == len(tr):
                        torch.nn.utils.clip_grad_norm_([p for p in model.parameters() if p.requires_grad], 1.0)
                        opt.step()
                        sched.step()
                        opt.zero_grad()
                L, _, got = predict(model, va, len(idx["val"]), bf16)
                vf1 = f1_score(y[idx["val"]][got], L[got].argmax(1).numpy(), average="macro", zero_division=0)
                hist.append({"epoch": ep, "train_loss": tot / max(nb, 1), "val_macro_f1": vf1, "sec": round(time.time() - t0)})
                print(f"  fold {fold} seed {seed} epoch {ep}: loss {tot / max(nb, 1):.3f} val macro-F1 {vf1:.3f}", flush=True)
                if vf1 > best:
                    best, bad, state = vf1, 0, trained_state(model)
                else:
                    bad += 1
                    if bad >= ft["patience"]:
                        break
            model.load_state_dict(state, strict=False)
            Lv, Zv, gv = predict(model, va, len(idx["val"]), bf16)
            T = fit_temperature(Lv[gv], y[idx["val"]][gv])
            vi = idx["val"][gv]
            preds_io.save(cfg, run, seed, fold, "val", df.iloc[vi], Lv[gv].softmax(-1), (Lv[gv] / T).softmax(-1), Zv[gv])
            te = idx["test"]
            Lt, Zt, gt = predict(model, loader(te, False, 2 * ft["batch"]), len(te), bf16)
            preds_io.save(cfg, run, seed, fold, "test", df.iloc[te[gt]], Lt[gt].softmax(-1), (Lt[gt] / T).softmax(-1), Zt[gt])
            pd.DataFrame(hist).to_csv(mdir / f"history_s{seed}_f{fold}.csv", index=False)
            lw = model.head.layer_weights()
            if lw:
                (mdir / f"layer_weights_s{seed}_f{fold}.json").write_text(json.dumps(lw), encoding="utf-8")
            if ft["save_models"]:
                torch.save({"trained": {kk: v.to(torch.bfloat16) if v.is_floating_point() else v for kk, v in state.items()},
                            "T": T, "spec": spec, "encoder": a.encoder, "head": head, "lora": lora}, path)
            print(f"  fold {fold} seed {seed}: best val macro-F1 {best:.3f}, T={T:.2f}, {len(hist)} epochs, "
                  f"{time.time() - t0:.0f}s", flush=True)
            del model, opt
            if DEV == "cuda":
                torch.cuda.empty_cache()
    meta["contaminated_on"] = sorted(flagged)
    if not a.meld:
        old = preds_io.run_dir(cfg, run) / "run.json"
        if a.fold is not None and old.exists():
            o = preds_io.meta(cfg, run)
            meta["folds"] = sorted(set(o.get("folds", [])) | set(meta["folds"]))
            meta["n"] = o.get("n", {}) | meta["n"]
        preds_io.write_meta(cfg, run, meta)
    print(f"{run} done -> {preds_io.run_dir(cfg, run)}")


if __name__ == "__main__":
    main()
