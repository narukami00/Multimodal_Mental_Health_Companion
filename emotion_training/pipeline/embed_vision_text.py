"""Layer-wise features for vision (face crops) and text encoders, same layout as embed_audio_models.py.

Vision models (input: probe_cache/faces/<corpus>_faces.npy, 3 frames per clip, features averaged over frames):
  dinov2-small, clip-vit-base-patch32 (vision tower), vit-face-expression, egemma-vision (EmbeddingGemma 2 vision tower)
Text models (MOSEI transcripts only; CREMA-D/RAVDESS have fixed sentences):
  all-MiniLM-L6-v2, distilroberta-base, egemma-text (EmbeddingGemma 2 text tower, classification prefix)
Per input: mean over tokens of every hidden state -> [L+1, D] (EmbeddingGemma: [L, D] plus the final 768-d vector in _F.npy).
Run (venv): emb/Scripts/python embed_vision_text.py --models dinov2-small,all-MiniLM-L6-v2
"""
import argparse
import time

import numpy as np
import pandas as pd
import torch
from PIL import Image
from transformers import AutoImageProcessor, AutoModel, AutoTokenizer, CLIPVisionModel

from bench_common import CACHE, MODELS, manifest, select

VISION = ["dinov2-small", "clip-vit-base-patch32", "vit-face-expression", "egemma-vision"]
TEXT = ["all-MiniLM-L6-v2", "distilroberta-base", "egemma-text"]


def egemma():
    from sentence_transformers import SentenceTransformer
    return SentenceTransformer(str(MODELS / "embeddinggemma-2"), model_kwargs={"torch_dtype": torch.float32}, device="cuda")


def tok_mean(out):
    o = out[0] if isinstance(out, tuple) else out
    return o.detach().float().reshape(-1, o.shape[-1]).mean(0)


def vision_runner(name):
    if name == "egemma-vision":
        m = egemma()
        store = {}
        for i, l in enumerate(m[0].auto_model.vision_tower.encoder.layers):
            l.register_forward_hook(lambda mod, inp, out, i=i: store.__setitem__(i, tok_mean(out)))

        def run(frames):
            hs, fs = [], []
            for f in frames:
                store.clear()
                fs.append(m.encode({"image": Image.fromarray(f)}, normalize_embeddings=True))
                hs.append(torch.stack([store[i] for i in range(16)]).cpu().numpy())
            return np.mean(hs, 0), np.mean(fs, 0)
        return run
    path = str(MODELS / name)
    proc = AutoImageProcessor.from_pretrained(path)
    model = (CLIPVisionModel if name.startswith("clip") else AutoModel).from_pretrained(path, torch_dtype=torch.float32).cuda().eval()

    def run(frames):
        x = proc(images=[Image.fromarray(f) for f in frames], return_tensors="pt").pixel_values.cuda()
        hs = model(pixel_values=x, output_hidden_states=True).hidden_states
        return torch.stack([h.mean(1).mean(0) for h in hs]).float().cpu().numpy(), None
    return run


def text_runner(name):
    if name == "egemma-text":
        m = egemma()
        store = {}
        for i, l in enumerate(m[0].auto_model.language_model.layers):
            l.register_forward_hook(lambda mod, inp, out, i=i: store.__setitem__(i, tok_mean(out)))

        def run(text):
            store.clear()
            f = m.encode("task: classification | query: " + text, normalize_embeddings=True)
            return torch.stack([store[i] for i in range(24)]).cpu().numpy(), f
        return run
    path = str(MODELS / name)
    tok = AutoTokenizer.from_pretrained(path)
    model = AutoModel.from_pretrained(path, torch_dtype=torch.float32).cuda().eval()

    def run(text):
        x = tok(text, return_tensors="pt", truncation=True, max_length=128).to("cuda")
        hs = model(**x, output_hidden_states=True).hidden_states
        return torch.stack([h[0].mean(0) for h in hs]).float().cpu().numpy(), None
    return run


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", default=",".join(VISION + TEXT))
    ap.add_argument("--only", default="cremad,ravdess,mosei")
    a = ap.parse_args()
    man = manifest()
    texts = man.set_index("sample_id")["text"]
    for name in a.models.split(","):
        is_vis = name in VISION
        corpora = [c for c in a.only.split(",") if is_vis or c == "mosei"]
        out = CACHE / name
        out.mkdir(parents=True, exist_ok=True)
        todo = [c for c in corpora if not (out / f"{c}_H.npy").exists()]
        if not todo:
            print("skip", name, flush=True)
            continue
        run = vision_runner(name) if is_vis else text_runner(name)
        with torch.no_grad():
            for c in todo:
                if is_vis:
                    faces = np.load(CACHE / "faces" / f"{c}_faces.npy", mmap_mode="r")
                    meta = pd.read_csv(CACHE / "faces" / f"{c}_faces_meta.csv")
                    items = [faces[i] for i in range(len(meta))]
                else:
                    meta = select(man, c, 300, need="has_text")
                    items = [texts[s] or "." for s in meta.sample_id]
                H, F, t = [], [], time.time()
                for i, it in enumerate(items):
                    h, f = run(np.asarray(it)) if is_vis else run(it)
                    H.append(h)
                    if f is not None:
                        F.append(f)
                    if i % 600 == 0:
                        print(name, c, i, round(time.time() - t), "s", flush=True)
                np.save(out / f"{c}_H.npy", np.stack(H).astype(np.float16))
                if F:
                    np.save(out / f"{c}_F.npy", np.stack(F).astype(np.float16))
                meta[["sample_id", "emo_label", "split", "group_id"]].to_csv(out / f"{c}_ids.csv", index=False)
                print("saved", name, c, len(H), H[0].shape, flush=True)
        del run
        torch.cuda.empty_cache()
    print("done", flush=True)


if __name__ == "__main__":
    main()
