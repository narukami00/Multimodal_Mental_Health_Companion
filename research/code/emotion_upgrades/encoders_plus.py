"""New encoder names on top of Phase 1's registry. Each writes ordinary feature folders (out_dir/features/<name>), so
Phase 1's train.py trains on them unchanged (python train.py --modality text --encoder roberta_large@ctx3 ...).

  <text>@ctx<N>             utterance + N previous dialogue turns, utterance tokens pooled (context.py); @ctx0 = baseline
  <text>@asr                Whisper transcript instead of the gold text (asr.py first)
  <audio>@white_snr<dB>     white noise at that SNR            } test-time perturbations, extracted for the
  <audio>@babble_snr<dB>    other speakers mixed at that SNR   } cross-validation clips only (swap_eval.py uses them)
  <video>@occl_<region>     face occluded after detection: upper | lower | random
  <video>@asd               MELD: the active speaker's face instead of the largest one (asd.py first)
  maedfer_b                 MAE-DFER face-video encoder (upgrades.yaml maedfer: repo + checkpoint)

Perturbed, ASD and ASR variants reuse the base encoder's own code: the module-level media loaders inside Phase 1's
encoders.py are swapped for the duration of one clip (common.patched), so the model, the preprocessing and the pooling
are exactly the base encoder's."""
import re
import sys

import numpy as np
import pandas as pd
import torch

from common import patched, rng_for, split_name                          # first: puts Phase 1's folder on sys.path
import encoders as P1                       # Phase 1
from data import load_audio, window

NOISE = re.compile(r"^(white|babble)_snr(-?\d+)$")
OCCL = re.compile(r"^occl_(upper|lower|random)$")


class Wrapped(P1.Encoder):
    def __init__(self, name, base, cfg, note):
        super().__init__(name)
        self.base, self.cfg = base, cfg
        self.modality, self.kind = base.modality, base.kind
        self.ckpt, self.licence, self.contaminated = base.ckpt, base.licence, base.contaminated
        self.note = (base.note + "; " if base.note else "") + note

    def load(self):
        self.base.load()
        self.n_params = getattr(self.base, "n_params", None)

    def info(self):
        return super().info() | {"base_encoder": self.base.name}


# ---------------- text ----------------
class ContextText(Wrapped):
    """Pools the utterance's tokens only; context tokens are attended to but not pooled."""

    def __init__(self, name, base, cfg, turns):
        if not isinstance(base, P1.HFText):
            raise SystemExit(f"{name}: dialogue context needs a transformers text encoder, not {base.name}")
        super().__init__(name, base, cfg, f"{turns} previous dialogue turns as context; utterance tokens pooled")
        self.turns = turns

    def load(self):
        super().load()
        from context import build
        self.ctx = build(self.cfg, self.turns)
        self.base.tok.truncation_side = "left"           # cut the oldest context first, never the utterance
        sep = getattr(self.base.tok, "sep_token", None) or "\n"
        self.sep = f" {sep} "

    @torch.inference_mode()
    def encode(self, row, cfg):
        b = self.base
        target = str(row["text"]).strip()
        c = self.ctx.get(str(row["sample_id"]))
        prefix = f"{c[0]}{self.sep}{c[1]}: " if c else ""
        text = prefix + target
        enc = b.tok(text, truncation=True, max_length=max(b.max_len, cfg["up"]["context"]["max_len"]),
                    return_offsets_mapping=True, return_tensors="pt")
        off = enc.pop("offset_mapping")[0]
        keep = (off[:, 1] > len(prefix)) & (off[:, 1] > off[:, 0])  # tokens of the utterance (special tokens: (0, 0))
        if not keep.any():
            raise ValueError("no utterance tokens left after truncation")
        enc = enc.to(P1.DEV)
        hs = b.m(**enc, output_hidden_states=True).hidden_states
        return P1.masked_mean(hs, keep[None].to(P1.DEV), b.stride), None


class ASRText(Wrapped):
    def __init__(self, name, base, cfg):
        super().__init__(name, base, cfg, f"Whisper transcript ({cfg['up']['asr']['model']}) instead of the gold text")

    def load(self):
        super().load()
        f = self.cfg["out"] / "asr" / "transcripts.csv"
        if not f.exists():
            raise SystemExit(f"{f} not found: run asr.py first")
        t = pd.read_csv(f, dtype=str, keep_default_na=False)
        self.text = dict(zip(t["sample_id"], t["asr_text"]))

    def encode(self, row, cfg):
        t = self.text.get(str(row["sample_id"]))
        if t is None:
            raise ValueError("no ASR transcript for this clip (asr.py)")
        if not t.strip():
            raise ValueError("empty ASR transcript")
        return self.base.encode(_with_text(row, t), cfg)


def _with_text(row, t):
    r = row.copy()
    r["text"] = t
    return r


# ---------------- audio noise ----------------
def mix_at_snr(wav, noise, snr_db):
    ps, pn = float(np.mean(wav ** 2)), float(np.mean(noise ** 2))
    if ps <= 1e-12 or pn <= 1e-12:
        return wav
    out = wav + noise * np.sqrt(ps / (pn * 10 ** (snr_db / 10)))
    peak = np.abs(out).max()
    return (out / peak * 0.99 if peak > 1 else out).astype(np.float32)


class NoisyAudio(Wrapped):
    def __init__(self, name, base, cfg, kind, snr):
        super().__init__(name, base, cfg, f"test-time {kind} noise at {snr} dB SNR")
        self.kind, self.snr = kind, snr

    def load(self):
        super().load()
        if self.kind == "babble":
            from data import table
            pc = self.cfg["up"]["perturb"]
            df = table(self.cfg)
            pool = df[df["has_audio"]].sample(min(pc["babble_pool"], int(df["has_audio"].sum())), random_state=0)
            self.pool = []
            for _, r in pool.iterrows():
                try:
                    w = load_audio(r, self.cfg)
                    self.pool.append((str(r["group"]), w / (np.sqrt(np.mean(w ** 2)) + 1e-8)))
                except Exception:
                    continue
            if len(self.pool) < 2:
                raise SystemExit("babble noise: could not load enough clips for the babble pool")

    def noise(self, row, n):
        g = rng_for(row["sample_id"], self.name)
        if self.kind == "white":
            return g.standard_normal(n).astype(np.float32)
        own = str(row.get("group", ""))
        cand = [w for s, w in self.pool if s != own] or [w for _, w in self.pool]
        out = np.zeros(n, np.float32)
        for j in g.choice(len(cand), min(self.cfg["up"]["perturb"]["babble_talkers"], len(cand)), replace=False):
            w = cand[j]
            w = np.tile(w, int(np.ceil(n / len(w))) + 1)
            s = g.integers(0, len(w) - n + 1)
            out += w[s:s + n]
        return out

    def encode(self, row, cfg):
        def noisy(r, c, sr=16000):
            w = load_audio(r, c, sr)
            return mix_at_snr(w, self.noise(r, len(w)), self.snr)
        with patched(P1, load_audio=noisy):
            return self.base.encode(row, cfg)


# ---------------- video occlusion ----------------
def occlude(faces, region, g, frac, fill):
    f = faces.copy()
    n, h, w = f.shape[:3]
    if region == "upper":
        f[:, : h // 2] = fill
    elif region == "lower":
        f[:, h // 2:] = fill
    else:                                                     # one random square per clip, same place in every frame
        s = int(round(np.sqrt(frac) * min(h, w)))
        y0, x0 = g.integers(0, h - s + 1), g.integers(0, w - s + 1)
        f[:, y0:y0 + s, x0:x0 + s] = fill
    return f


class OccludedVideo(Wrapped):
    def __init__(self, name, base, cfg, region):
        if base.name == "openface_au":
            raise SystemExit("openface_au reads precomputed CSVs: occlusion cannot be applied")
        super().__init__(name, base, cfg, f"face occluded ({region}) after detection: same crop, encoder sees the occluder")
        self.region = region

    def encode(self, row, cfg):
        pc = cfg["up"]["perturb"]
        orig = P1.crop_faces

        def crop(frames, c):
            faces, has = orig(frames, c)
            return occlude(faces, self.region, rng_for(row["sample_id"], self.name), pc["random_frac"], pc["fill"]), has
        with patched(P1, crop_faces=crop):
            return self.base.encode(row, cfg)


# ---------------- active speaker (MELD) ----------------
def load_frames_timed(row, cfg, n=None):
    """Phase 1's load_frames, also returning each frame's time (needed to look up the speaker's box)."""
    import av
    from data import resolve
    v = cfg["video"]
    n = n or v["n_frames"]
    start, end = window(row, cfg)
    want = start + np.arange(max(1, int((end - start) * v["fps"]))) / v["fps"]
    frames, times, i = [], [], 0
    with av.open(str(resolve(cfg, row["video_relpath"]))) as c:
        s = c.streams.video[0]
        if start > 0:
            c.seek(int(start / s.time_base), stream=s, backward=True)
        for fr in c.decode(s):
            if fr.time is None:
                continue
            while i < len(want) and fr.time >= want[i] - 1e-3:
                frames.append(fr.to_ndarray(format="rgb24"))
                times.append(float(fr.time))
                i += 1
            if i >= len(want):
                break
    if not frames:
        raise ValueError(f"no frames decoded: {row['sample_id']}")
    pick = np.linspace(0, len(frames) - 1, n).round().astype(int)
    return np.stack([frames[j] for j in pick]), np.array([times[j] for j in pick])


class ASDVideo(Wrapped):
    def __init__(self, name, base, cfg):
        if base.name == "openface_au":
            raise SystemExit("openface_au reads precomputed CSVs: run OpenFace on the ASD crops instead")
        super().__init__(name, base, cfg, "active-speaker face (asd.py) instead of the largest face")

    def encode(self, row, cfg):
        from PIL import Image
        import faces as F1
        f = cfg["out"] / "asd" / "boxes" / f"{row['sample_id']}.csv"
        if not f.exists():                                    # <= 1 face track: the largest face is the speaker's
            return self.base.encode(row, cfg)
        box = pd.read_csv(f)
        state = {}

        def frames_fn(r, c, n=None):
            fr, t = load_frames_timed(r, c, n)
            state["t"] = t
            return fr

        def crop(frames, c):
            v = c["video"]
            out, has = [], []
            for fr, t in zip(frames, state["t"]):
                j = int(np.abs(box["time_s"].to_numpy() - t).argmin())
                if abs(box["time_s"].iloc[j] - t) <= cfg["up"]["asd"]["max_gap_s"]:
                    h, w = fr.shape[:2]
                    x0, y0, s = F1.square(tuple(box.iloc[j][["x", "y", "w", "h"]]), w, h, v["margin"])
                    out.append(np.asarray(Image.fromarray(fr[y0:y0 + s, x0:x0 + s]).resize((v["size"], v["size"]), Image.BILINEAR)))
                    has.append(True)
                else:                                         # speaker not visible here: Phase 1's largest face
                    c1, h1 = F1.crop_faces(fr[None], c)
                    out.append(c1[0])
                    has.append(bool(h1[0]))
            return np.stack(out), np.array(has, bool)
        with patched(P1, load_frames=frames_fn, crop_faces=crop):
            return self.base.encode(row, cfg)


# ---------------- MAE-DFER ----------------
class MAEDFEREnc(P1.Encoder):
    modality, kind = "video", "vector"
    licence = "MIT (repository); check the checkpoint's terms"
    contaminated = ()                                         # self-supervised on VoxCeleb2 only (no emotion labels)
    note = "MAE-DFER (Sun et al., ACM MM 2023): LGI-Former ViT-B, 16 face frames at 160 px, VoxCeleb2 self-supervised"

    def __init__(self, name, cfg):
        super().__init__(name)
        self.mc = cfg["up"]["maedfer"]
        self.ckpt = str(self.mc.get("checkpoint"))

    def load(self):
        mc = self.mc
        if not mc.get("repo") or not mc.get("checkpoint"):
            raise SystemExit("maedfer_b: set maedfer.repo (git clone https://github.com/sunlicai/MAE-DFER) and "
                             "maedfer.checkpoint (VoxCeleb2 checkpoint-49.pth) in upgrades.yaml")
        sys.path.insert(0, str(mc["repo"]))
        import modeling_finetune
        # Call the repository's model function directly: timm >= 1.0's create_model adds a pretrained_cfg argument
        # that the repository's old VisionTransformer does not accept.
        self.m = getattr(modeling_finetune, mc["model"])(
            pretrained=False, num_classes=7, all_frames=mc["frames"],
            tubelet_size=mc["tubelet"], use_mean_pooling=True, attn_type="local_global",
            lg_region_size=list(mc["lg_region_size"]), lg_classify_token_type="region",
            depth=mc["depth"])
        ck = torch.load(mc["checkpoint"], map_location="cpu", weights_only=False)
        for k in ("model", "module"):
            if isinstance(ck, dict) and k in ck:
                ck = ck[k]
                break
        sd = {}
        for k, v in ck.items():
            for p in ("backbone.", "encoder."):
                if k.startswith(p):
                    k = k[len(p):]
                    break
            sd[k] = v
        res = self.m.load_state_dict(sd, strict=False)
        blocks = [k for k in self.m.state_dict() if k.startswith("blocks.")]
        missing = [k for k in res.missing_keys if k.startswith(("blocks.", "patch_embed."))]
        if missing or not blocks:
            raise SystemExit(f"maedfer_b: checkpoint does not fit the model ({len(missing)} backbone weights missing, "
                             f"e.g. {missing[:3]}); check maedfer.model / depth / lg_region_size")
        self.m = self.m.to(P1.DEV).eval()
        self._count(self.m)
        self.mean = torch.tensor([0.485, 0.456, 0.406], device=P1.DEV).view(1, 3, 1, 1, 1)
        self.std = torch.tensor([0.229, 0.224, 0.225], device=P1.DEV).view(1, 3, 1, 1, 1)

    def forward_faces(self, faces):
        """faces (B, T, H, W, 3) uint8 tensor/array -> (B, D). Also used by finetune.py (with gradients)."""
        x = torch.as_tensor(np.asarray(faces), device=P1.DEV).float().div(255).permute(0, 4, 1, 2, 3)   # B,3,T,H,W
        s = self.mc["size"]
        if x.shape[-1] != s:
            B, C, T = x.shape[:3]
            x = torch.nn.functional.interpolate(x.reshape(B, C * T, *x.shape[-2:]), size=(s, s), mode="bilinear",
                                                align_corners=False).reshape(B, C, T, s, s)
        return self.m.forward_features((x - self.mean) / self.std)

    @torch.inference_mode()
    def encode(self, row, cfg):
        faces, has = P1.crop_faces(P1.load_frames(row, cfg, n=self.mc["frames"]), cfg)
        return P1._np(self.forward_faces(faces[None])), np.array([has.any()])


def get_plus(name, cfg):
    base_name, tag = split_name(name)
    base = MAEDFEREnc(base_name, cfg) if base_name == "maedfer_b" else P1.get(base_name)
    if not tag:
        return base
    if m := re.match(r"^ctx(\d+)$", tag):
        return ContextText(name, base, cfg, int(m.group(1)))
    if tag == "asr":
        if base.modality != "text":
            raise SystemExit(f"{name}: @asr needs a text encoder")
        return ASRText(name, base, cfg)
    if m := NOISE.match(tag):
        if base.modality != "audio":
            raise SystemExit(f"{name}: noise needs an audio encoder")
        return NoisyAudio(name, base, cfg, m.group(1), int(m.group(2)))
    if m := OCCL.match(tag):
        if base.modality != "video":
            raise SystemExit(f"{name}: occlusion needs a video encoder")
        return OccludedVideo(name, base, cfg, m.group(1))
    if tag == "asd":
        if base.modality != "video":
            raise SystemExit(f"{name}: @asd needs a video encoder")
        return ASDVideo(name, base, cfg)
    raise SystemExit(f"unknown variant @{tag} in {name} (ctx<N>, asr, white_snr<dB>, babble_snr<dB>, occl_<region>, asd)")


def perturb_names(cfg, audio=None, video=None):
    """Every test-time condition of upgrades.yaml perturb for the given base encoders."""
    pc = cfg["up"]["perturb"]
    out = []
    if audio:
        out += [f"{audio}@{k}_snr{s}" for k in pc["noise"] for s in pc["snr_db"]]
    if video:
        out += [f"{video}@occl_{r}" for r in pc["occlusion"]]
    return out
