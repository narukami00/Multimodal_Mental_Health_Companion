"""Encoder registry. Every encoder turns one clip into a fixed-size array of "slots" plus a slot mask:
  layers  one slot per hidden layer (mean + std over time for audio, masked mean over tokens for text);
          the model later learns a weighted sum over layers (SUPERB protocol)
  frames  one slot per face frame (video.n_frames); mask = a face was found in that frame
  vector  a single slot (clip-level encoders, handcrafted features)
encode(row, cfg) -> (feat (S, D) float32, mask (S,) bool or None).

Checkpoint names follow the research report; several were not checked on their model cards ("verify").
contaminated = corpora the encoder saw (with or without labels) during its own training: report those runs in a
flagged row, never as clean results on those corpora. licence = what matters for the app (research use is fine)."""
import functools
import math

import numpy as np
import torch

from data import load_audio, load_frames
from faces import crop_faces

DEV = "cuda" if torch.cuda.is_available() else "cpu"


def _np(x):
    return x.detach().float().cpu().numpy()


def mean_std(hidden_states, n=None):
    """tuple of (1, T, D) -> (L, 2D): per layer mean and std over the first n time steps."""
    out = []
    for h in hidden_states:
        h = h[0, :n].float()
        out.append(torch.cat([h.mean(0), h.std(0, unbiased=False)]))
    return _np(torch.stack(out))


def masked_mean(hidden_states, mask, stride=1):
    m = mask[0].unsqueeze(-1).float()
    hs = list(hidden_states)
    idx = sorted(set(range(0, len(hs), stride)) | {len(hs) - 1})
    return _np(torch.stack([(hs[i][0].float() * m).sum(0) / m.sum(0).clamp(min=1) for i in idx]))


def image_features(model, px):
    f = model.get_image_features(pixel_values=px)
    return f if torch.is_tensor(f) else (f.pooler_output if getattr(f, "pooler_output", None) is not None
                                         else f.last_hidden_state[:, 0])


class Encoder:
    modality, kind, ckpt, licence, contaminated, note = "", "", "", "verify on the model card", (), ""

    def __init__(self, name):
        self.name = name

    def info(self):
        return {"name": self.name, "modality": self.modality, "kind": self.kind, "ckpt": self.ckpt,
                "licence": self.licence, "contaminated": list(self.contaminated), "note": self.note,
                "params": getattr(self, "n_params", None)}

    def _count(self, *mods):
        self.n_params = int(sum(p.numel() for m in mods for p in m.parameters()))


# ---------------- audio ----------------
class HFSpeech(Encoder):
    modality, kind = "audio", "layers"

    def __init__(self, name, ckpt, licence="verify (MIT / Apache expected)"):
        super().__init__(name)
        self.ckpt, self.licence = ckpt, licence

    def load(self):
        from transformers import AutoFeatureExtractor, AutoModel
        self.fe = AutoFeatureExtractor.from_pretrained(self.ckpt)
        self.m = AutoModel.from_pretrained(self.ckpt).to(DEV).eval()
        self._count(self.m)

    @torch.inference_mode()
    def encode(self, row, cfg):
        wav = load_audio(row, cfg)
        x = self.fe(wav, sampling_rate=16000, return_tensors="pt")
        hs = self.m(input_values=x["input_values"].to(DEV), output_hidden_states=True).hidden_states
        return mean_std(hs), None


class WhisperEnc(Encoder):
    modality, kind, ckpt, licence = "audio", "layers", "openai/whisper-large-v3", "Apache-2.0 (verify)"
    note = "encoder only; the 30 s padding is cropped before pooling"

    def load(self):
        from transformers import WhisperFeatureExtractor, WhisperModel
        self.fe = WhisperFeatureExtractor.from_pretrained(self.ckpt)
        self.dtype = torch.float16 if DEV == "cuda" else torch.float32
        self.m = WhisperModel.from_pretrained(self.ckpt, torch_dtype=self.dtype).encoder.to(DEV).eval()
        self._count(self.m)

    @torch.inference_mode()
    def encode(self, row, cfg):
        wav = load_audio(row, cfg)
        x = self.fe(wav, sampling_rate=16000, return_tensors="pt").input_features.to(DEV, self.dtype)
        hs = self.m(x, output_hidden_states=True).hidden_states
        n = min(hs[0].shape[1], max(1, math.ceil(len(wav) / 16000 * 50)))      # 50 frames per second of real audio
        return mean_std(hs, n), None


class Emotion2Vec(Encoder):
    modality, kind, ckpt, licence = "audio", "vector", "emotion2vec/emotion2vec_plus_large", "MIT code; training data unclear"
    contaminated = ("iemocap", "meld", "mosei", "cremad", "ravdess")
    note = "pretrained on IEMOCAP/MELD/MOSEI audio and fine-tuned on EmoBox labels: flagged row only; never use its logits"

    def load(self):
        from funasr import AutoModel
        self.m = AutoModel(model=self.ckpt, hub="hf", disable_update=True)
        self.n_params = None

    def encode(self, row, cfg):
        wav = load_audio(row, cfg)
        res = self.m.generate(wav, granularity="utterance", extract_embedding=True)
        return np.asarray(res[0]["feats"], np.float32).reshape(1, -1), None


class EGeMAPS(Encoder):
    modality, kind, ckpt, licence = "audio", "vector", "opensmile eGeMAPSv02 functionals", "openSMILE: free for research; commercial licence needed"

    def load(self):
        import opensmile
        self.s = opensmile.Smile(feature_set=opensmile.FeatureSet.eGeMAPSv02,
                                 feature_level=opensmile.FeatureLevel.Functionals)
        self.n_params = 0

    def encode(self, row, cfg):
        wav = load_audio(row, cfg)
        return self.s.process_signal(wav, 16000).to_numpy(np.float32).reshape(1, -1), None


# ---------------- video (faces) ----------------
class FrameEnc(Encoder):
    modality, kind = "video", "frames"

    def __init__(self, name, ckpt, family, licence="verify"):
        super().__init__(name)
        self.ckpt, self.family, self.licence = ckpt, family, licence

    def load(self):
        from transformers import AutoImageProcessor, AutoModel, CLIPModel, CLIPProcessor
        if self.family == "clip":
            self.p, self.m = CLIPProcessor.from_pretrained(self.ckpt), CLIPModel.from_pretrained(self.ckpt)
        else:
            self.p, self.m = AutoImageProcessor.from_pretrained(self.ckpt), AutoModel.from_pretrained(self.ckpt)
        self.m = self.m.to(DEV).eval()
        self._count(self.m)

    def features(self, faces):
        """faces (n, H, W, 3) uint8 -> (n, D) tensor. Also used by gradcam.py (with gradients)."""
        px = self.p(images=list(faces), return_tensors="pt")["pixel_values"].to(DEV)
        return self.forward_px(px)

    def forward_px(self, px):
        if self.family in ("clip", "siglip"):
            return image_features(self.m, px)
        return self.m(pixel_values=px).pooler_output                         # DINOv2: CLS after the final norm

    @torch.inference_mode()
    def encode(self, row, cfg):
        faces, has = crop_faces(load_frames(row, cfg), cfg)
        return _np(self.features(faces)), has


class VideoMAEEnc(Encoder):
    modality, kind, ckpt, licence = "video", "vector", "MCG-NJU/videomae-base", "CC BY-NC 4.0 (verify)"
    note = "generic video control (Kinetics self-supervised); 16 face frames"

    def load(self):
        from transformers import VideoMAEImageProcessor, VideoMAEModel
        self.p, self.m = VideoMAEImageProcessor.from_pretrained(self.ckpt), VideoMAEModel.from_pretrained(self.ckpt)
        self.m = self.m.to(DEV).eval()
        self._count(self.m)

    @torch.inference_mode()
    def encode(self, row, cfg):
        faces, has = crop_faces(load_frames(row, cfg, n=16), cfg)
        px = self.p(list(faces), return_tensors="pt")["pixel_values"].to(DEV)
        return _np(self.m(pixel_values=px).last_hidden_state.mean(1)), np.array([has.any()])


class MarlinEnc(Encoder):
    modality, kind, ckpt, licence = "video", "vector", "marlin_vit_base_ytf (pip marlin-pytorch)", "CC BY-NC 4.0: research only"
    note = "face-video MAE; API from the marlin-pytorch README (verify in the smoke test)"

    def load(self):
        from marlin_pytorch import Marlin
        self.m = Marlin.from_online("marlin_vit_base_ytf").to(DEV).eval()
        self._count(self.m)

    @torch.inference_mode()
    def encode(self, row, cfg):
        faces, has = crop_faces(load_frames(row, cfg, n=16), cfg)
        x = torch.as_tensor(faces, dtype=torch.float32, device=DEV).permute(3, 0, 1, 2)[None] / 255.0   # (1,3,16,H,W)
        f = self.m.extract_features(x, keep_seq=True)
        return _np(f.reshape(-1, f.shape[-1]).mean(0, keepdim=True)), np.array([has.any()])


class HSEmotionEnc(Encoder):
    modality, kind, ckpt, licence = "video", "frames", "hsemotion enet_b2_7", "Apache-2.0 code; AffectNet-trained weights: research only"
    note = "emotion-supervised on AffectNet (not one of our corpora)"

    def load(self):
        from hsemotion.facial_emotions import HSEmotionRecognizer
        orig = torch.load                       # hsemotion pickles a whole timm model: torch >= 2.6 needs weights_only=False
        torch.load = functools.partial(orig, weights_only=False)
        try:
            self.fer = HSEmotionRecognizer(model_name="enet_b2_7", device=DEV)
        finally:
            torch.load = orig
        self.n_params = None

    @torch.inference_mode()
    def encode(self, row, cfg):
        faces, has = crop_faces(load_frames(row, cfg), cfg)
        return np.stack([np.asarray(self.fer.extract_features(f), np.float32).reshape(-1) for f in faces]), has


class OpenFaceAU(Encoder):
    modality, kind, ckpt, licence = "video", "frames", "OpenFace 2.0 FeatureExtraction CSVs", "academic (verify)"
    note = "action-unit intensities/presence, gaze and head pose; reads <openface_dir>/<sample_id>.csv"
    COLS = ("AU", "gaze_angle", "pose_R")

    def load(self):
        self.n_params = 0

    def encode(self, row, cfg):
        import pandas as pd
        from data import window
        if not cfg.get("openface_dir"):
            raise ValueError("openface_dir is not set in config.yaml")
        d = pd.read_csv(f"{cfg['openface_dir']}/{row['sample_id']}.csv")
        d.columns = [c.strip() for c in d.columns]
        start, end = window(row, cfg)
        if "timestamp" in d:
            inside = d[(d["timestamp"] >= start) & (d["timestamp"] <= end)]
            # CSVs made from already-cut clips start at 0: then the whole file is the clip
            d = inside if len(inside) or d["timestamp"].max() >= start else d[d["timestamp"] <= end - start]
        if d.empty:
            raise ValueError("no OpenFace rows in the clip window")
        cols = [c for c in d.columns if c.startswith(self.COLS)]
        pick = np.linspace(0, len(d) - 1, cfg["video"]["n_frames"]).round().astype(int)
        sub = d.iloc[pick]
        ok = (sub["success"] == 1).to_numpy() if "success" in sub else np.ones(len(sub), bool)
        return sub[cols].to_numpy(np.float32), ok


# ---------------- text ----------------
class HFText(Encoder):
    modality, kind = "text", "layers"

    def __init__(self, name, ckpt, licence="verify", contaminated=(), stride=1, max_len=128, llm=False, note=""):
        super().__init__(name)
        self.ckpt, self.licence, self.contaminated = ckpt, licence, tuple(contaminated)
        self.stride, self.max_len, self.llm, self.note = stride, max_len, llm, note

    def load(self):
        from transformers import AutoModel, AutoTokenizer
        self.tok = AutoTokenizer.from_pretrained(self.ckpt)
        kw = {"torch_dtype": torch.bfloat16} if self.llm else {}
        self.m = AutoModel.from_pretrained(self.ckpt, **kw).to(DEV).eval()
        self._count(self.m)

    @torch.inference_mode()
    def encode(self, row, cfg):
        enc = self.tok(str(row["text"]), truncation=True, max_length=self.max_len, return_tensors="pt").to(DEV)
        hs = self.m(**enc, output_hidden_states=True).hidden_states
        return masked_mean(hs, enc["attention_mask"], self.stride), None


REGISTRY = {
    # audio
    "wavlm_large": lambda: HFSpeech("wavlm_large", "microsoft/wavlm-large"),
    "wavlm_base_plus": lambda: HFSpeech("wavlm_base_plus", "microsoft/wavlm-base-plus"),
    "hubert_large": lambda: HFSpeech("hubert_large", "facebook/hubert-large-ll60k"),
    "whisper_large_v3": lambda: WhisperEnc("whisper_large_v3"),
    "emotion2vec_plus_large": lambda: Emotion2Vec("emotion2vec_plus_large"),
    "egemaps": lambda: EGeMAPS("egemaps"),
    # video
    "clip_b16": lambda: FrameEnc("clip_b16", "openai/clip-vit-base-patch16", "clip", "MIT (verify)"),
    "siglip2_b16": lambda: FrameEnc("siglip2_b16", "google/siglip2-base-patch16-224", "siglip", "Apache-2.0 (verify)"),
    "dinov2_b": lambda: FrameEnc("dinov2_b", "facebook/dinov2-base", "dinov2", "Apache-2.0 (verify)"),
    "videomae_b": lambda: VideoMAEEnc("videomae_b"),
    "marlin_b": lambda: MarlinEnc("marlin_b"),
    "hsemotion_b2": lambda: HSEmotionEnc("hsemotion_b2"),
    "openface_au": lambda: OpenFaceAU("openface_au"),
    # text
    "roberta_large": lambda: HFText("roberta_large", "FacebookAI/roberta-large", "MIT (verify)"),
    "deberta_v3_large": lambda: HFText("deberta_v3_large", "microsoft/deberta-v3-large", "MIT (verify)"),
    "bge_large": lambda: HFText("bge_large", "BAAI/bge-large-en-v1.5", "MIT (verify)"),
    "minilm": lambda: HFText("minilm", "sentence-transformers/all-MiniLM-L6-v2", "Apache-2.0 (verify)"),
    "qwen3_4b": lambda: HFText("qwen3_4b", "Qwen/Qwen3-4B", "Apache-2.0 (verify)", stride=2, max_len=256, llm=True,
                               note="every 2nd hidden layer + the last; emotion peaks at 50-75% depth"),
    "goemotions_roberta": lambda: HFText("goemotions_roberta", "SamLowe/roberta-base-go_emotions", "MIT (verify)",
                                         note="fine-tuned on GoEmotions (Reddit); training data not verified"),
    "jhartmann_distilroberta": lambda: HFText("jhartmann_distilroberta", "j-hartmann/emotion-english-distilroberta-base",
                                              "verify", contaminated=("meld",),
                                              note="MELD is in its training data: flagged row only"),
}


def get(name):
    if name not in REGISTRY:
        raise SystemExit(f"unknown encoder {name}; known: {sorted(REGISTRY)}")
    return REGISTRY[name]()


if __name__ == "__main__":
    hs = tuple(torch.randn(1, 10, 4) for _ in range(3))
    assert mean_std(hs).shape == (3, 8) and mean_std(hs, 5).shape == (3, 8)
    m = torch.tensor([[1, 1, 0]])
    hs = tuple(torch.randn(1, 3, 4) for _ in range(7))
    assert masked_mean(hs, m).shape == (7, 4) and masked_mean(hs, m, stride=2).shape == (4, 4)
    for n in REGISTRY:
        e = get(n)
        assert e.modality in ("audio", "video", "text") and e.kind in ("layers", "frames", "vector"), n
    print("encoders.py ok:", len(REGISTRY), "encoders")
