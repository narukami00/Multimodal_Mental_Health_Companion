"""Saliency maps on faces (Grad-CAM) for a trained unimodal VIDEO run whose encoder is a frame-level ViT
(clip_b16, siglip2_b16, dinov2_b): which face regions push the prediction toward each emotion.

  pip install grad-cam
  python gradcam.py --run uni-video-clip_b16-mlp-ce --per-class 6      (seed 0 model, test clips)

The chain is: face crop -> the frozen encoder -> the trained video branch + head (one frame) -> emotion logits.
Grad-CAM uses the last transformer block's first LayerNorm (tokens reshaped to the patch grid; the CLS token is
dropped). For each emotion: up to --per-class test clips of that emotion (middle frame), correct and wrong ones,
each overlaid with the map for the TRUE class and for the PREDICTED class.
Output: out_dir/figures/gradcam/<run>/<emotion>.png"""
import argparse

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import torch  # noqa: E402
import torch.nn as nn  # noqa: E402

import preds_io  # noqa: E402
from data import assign_splits, load_cfg, load_frames, table  # noqa: E402
from encoders import DEV, get  # noqa: E402
from faces import crop_faces  # noqa: E402
from models import EmotionModel  # noqa: E402


class FaceToLogits(nn.Module):
    def __init__(self, enc, model):
        super().__init__()
        self.enc, self.model = enc, model
        self.enc_m = enc.m                                   # registered so Grad-CAM sees the parameters

    def forward(self, px):
        f = self.enc.forward_px(px).float()                  # (B, D)
        B = f.shape[0]
        x = {"video": f[:, None]}
        mk = {"video": torch.ones(B, 1, dtype=torch.bool, device=f.device)}
        logits, _, _, _ = self.model(x, mk, torch.ones(B, 1, dtype=torch.bool, device=f.device))
        return logits


def target_layer(enc):
    if enc.family in ("clip", "siglip"):
        return enc.m.vision_model.encoder.layers[-1].layer_norm1
    return enc.m.encoder.layer[-1].norm1                    # DINOv2


def reshape_tokens(t):
    t = t[0] if isinstance(t, (tuple, list)) else t
    n = t.shape[1]
    side = int(np.sqrt(n))
    extra = n - side * side                                  # CLS (and any register) tokens come first
    g = t[:, extra:, :].reshape(t.shape[0], side, side, t.shape[2])
    return g.permute(0, 3, 1, 2)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--fold", type=int, default=0)
    ap.add_argument("--per-class", type=int, default=6)
    a = ap.parse_args()
    from pytorch_grad_cam import GradCAM
    from pytorch_grad_cam.utils.image import show_cam_on_image
    from pytorch_grad_cam.utils.model_targets import ClassifierOutputTarget

    cfg = load_cfg()
    meta = preds_io.meta(cfg, a.run)
    if meta["modalities"] != ["video"]:
        raise SystemExit("Grad-CAM needs a unimodal video run")
    enc = get(meta["encoders"]["video"])
    if getattr(enc, "family", None) not in ("clip", "siglip", "dinov2"):
        raise SystemExit(f"{enc.name} is not a frame-level ViT encoder (clip_b16, siglip2_b16, dinov2_b)")
    enc.load()
    ck = torch.load(cfg["out"] / "models" / a.run / f"s{a.seed}_f{a.fold}.pt", map_location=DEV, weights_only=False)
    model = EmotionModel(ck["spec"], len(cfg["classes"]), "none", ck["head"], cfg).to(DEV)
    model.load_state_dict(ck["state"])
    net = FaceToLogits(enc, model).eval()
    cam = GradCAM(model=net, target_layers=[target_layer(enc)], reshape_transform=reshape_tokens)

    d = preds_io.load(next(p for s, f, sp, v, p in preds_io.files(cfg, a.run)
                           if s == a.seed and f == a.fold and sp == "test" and not v))
    df = assign_splits(table(cfg), cfg, a.fold, meta.get("loco"))
    df = df.set_index(df["sample_id"].astype(str))
    pred = d["probs"].argmax(1)
    out = cfg["out"] / "figures" / "gradcam" / a.run
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(0)
    classes = cfg["classes"]
    for c, name in enumerate(classes):
        ix = np.flatnonzero(d["y"] == c)
        if not len(ix):
            continue
        right, wrong = ix[pred[ix] == c], ix[pred[ix] != c]
        pick = list(rng.permutation(right)[: (a.per_class + 1) // 2]) + list(rng.permutation(wrong)[: a.per_class // 2])
        tiles = []
        for i in pick:
            row = df.loc[str(d["ids"][i])]
            try:
                faces, has = crop_faces(load_frames(row, cfg), cfg)
            except Exception as e:
                print("skip", d["ids"][i], repr(e)[:120])
                continue
            face = faces[len(faces) // 2]
            px = enc.p(images=[face], return_tensors="pt")["pixel_values"].to(DEV)
            ip = getattr(enc.p, "image_processor", enc.p)          # overlay on what the model saw (DINOv2 crops)
            img = (px[0].permute(1, 2, 0).cpu().numpy() * np.array(ip.image_std) + np.array(ip.image_mean)).clip(0, 1)
            img = img.astype(np.float32)
            maps = []
            for t in (c, int(pred[i])):
                g = cam(input_tensor=px, targets=[ClassifierOutputTarget(t)])[0]
                g = np.asarray(torch.nn.functional.interpolate(torch.tensor(g)[None, None], size=img.shape[:2],
                                                               mode="bilinear")[0, 0])
                maps.append(show_cam_on_image(img, g, use_rgb=True))
            tiles.append(((img * 255).astype(np.uint8), maps, classes[int(pred[i])]))
        if not tiles:
            continue
        fig, ax = plt.subplots(len(tiles), 3, figsize=(7.5, 2.5 * len(tiles)), squeeze=False)
        for r, (face, maps, pn) in enumerate(tiles):
            for col, (im, tt) in enumerate(((face, "face"), (maps[0], f"map for true: {name}"), (maps[1], f"map for predicted: {pn}"))):
                ax[r, col].imshow(im)
                ax[r, col].set_title(tt, fontsize=8, color="k" if col < 2 or pn == name else "tab:red")
                ax[r, col].axis("off")
        fig.suptitle(f"Grad-CAM, true emotion = {name}\n{a.run}", fontsize=9)
        fig.tight_layout()
        fig.savefig(out / f"{name}.png", dpi=150)
        plt.close(fig)
        print(name, len(tiles), "clips")
    print("Grad-CAM ->", out)


if __name__ == "__main__":
    main()
