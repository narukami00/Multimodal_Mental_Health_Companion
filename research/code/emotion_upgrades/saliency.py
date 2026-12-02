"""Saliency maps for audio and text (Phase 1 has Grad-CAM for faces): which words and which moments drove the emotion.
Works on trained unimodal runs of Phase 1's train.py (frozen encoder + trained head), one seed and fold.

  python saliency.py --run uni-text-roberta_large-mlp-ce          integrated gradients over the input word embeddings
  python saliency.py --run uni-audio-wavlm_large-mlp-ce           occlusion: silence a short window, measure the drop
  options: --seed 0 --fold 0 --max-clips N

Text (transformers text encoders, also <encoder>@asr): integrated gradients (Sundararajan et al. 2017) from a baseline of
pad embeddings (special tokens kept) to the input, on the probability of the target emotion; token scores are summed
into words. The completeness gap (sum of scores vs the probability change) is reported as a sanity check.
Audio (any audio encoder): a saliency_window_s window slides in hop steps; each position is replaced by silence and the
clip re-encoded; saliency(t) = mean drop of the target probability over the windows covering t.

Outputs (out_dir/figures/saliency/<run>/):
  text   examples.html (words coloured for the true and the predicted emotion, correct and wrong clips),
         top_words.png + top_words.csv (mean score per word and emotion, correctly classified test clips), words.csv
  audio  examples_<emotion>.png (mel spectrogram + saliency for the true / predicted emotion),
         time_profile.png (mean saliency over relative time per emotion), energy.csv (saliency vs loudness)"""
import argparse
import html
import re

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402
import torch  # noqa: E402

from common import load, load_head, patched  # noqa: E402
import encoders as P1  # noqa: E402  (Phase 1)
import preds_io  # noqa: E402
from data import load_audio, table  # noqa: E402
from encoders_plus import ASRText, get_plus  # noqa: E402

DEV = P1.DEV


def pick(d, k, per_class, rng):
    pred = d["probs"].argmax(1)
    out = []
    for c in range(k):
        ix = np.flatnonzero(d["y"] == c)
        right, wrong = ix[pred[ix] == c], ix[pred[ix] != c]
        out += list(rng.permutation(right)[: (per_class + 1) // 2]) + list(rng.permutation(wrong)[: per_class // 2])
    return out


# ---------------- text ----------------
class TextIG:
    def __init__(self, enc, model, steps):
        self.enc, self.model, self.steps = enc, model, steps
        enc.m.requires_grad_(False)
        self.E = enc.m.get_input_embeddings()
        tok = enc.tok
        self.pad = tok.pad_token_id if tok.pad_token_id is not None else (tok.unk_token_id or 0)

    def logits(self, emb, attn):
        e = self.enc
        hs = e.m(inputs_embeds=emb.to(self.E.weight.dtype), attention_mask=attn, output_hidden_states=True).hidden_states
        m = attn[..., None].float()
        idx = sorted(set(range(0, len(hs), e.stride)) | {len(hs) - 1})
        f = torch.stack([(hs[i].float() * m).sum(1) / m.sum(1).clamp(min=1) for i in idx], 1)
        B, S = f.shape[:2]
        return self.model({"text": f}, {"text": torch.ones(B, S, dtype=torch.bool, device=f.device)},
                          torch.ones(B, 1, dtype=torch.bool, device=f.device))[0].float()

    def words(self, text, targets):
        """-> list of words, {target: per-word scores}, {target: completeness gap}."""
        t = self.enc.tok(text, truncation=True, max_length=self.enc.max_len, return_tensors="pt", return_offsets_mapping=True)
        off = t.pop("offset_mapping")[0].numpy()
        ids, attn = t["input_ids"].to(DEV), t["attention_mask"].to(DEV)
        special = off[:, 1] <= off[:, 0]
        b_ids = ids.clone()
        b_ids[0, torch.as_tensor(~special, device=DEV)] = self.pad
        with torch.no_grad():
            x, x0 = self.E(ids).float(), self.E(b_ids).float()
            p1 = self.logits(x, attn).softmax(-1)[0]
            p0 = self.logits(x0, attn).softmax(-1)[0]
        alphas = (torch.arange(self.steps, device=DEV) + 0.5) / self.steps
        spans = [(m.start(), m.end()) for m in re.finditer(r"\S+", text)]
        tok_word = np.array([next((wi for wi, (s, e) in enumerate(spans) if s <= o[0] < e), -1) if not sp else -1
                             for o, sp in zip(off, special)])
        scores, gaps = {}, {}
        for c in targets:
            g = torch.zeros_like(x[0])
            for ch in alphas.split(8):
                xa = (x0 + ch[:, None, None] * (x - x0)).requires_grad_(True)
                p = self.logits(xa, attn.expand(len(ch), -1)).softmax(-1)[:, c].sum()
                g += torch.autograd.grad(p, xa)[0].sum(0)
            a = ((x - x0)[0] * g / self.steps).sum(-1).detach().cpu().numpy()
            w = np.zeros(len(spans))
            np.add.at(w, tok_word[tok_word >= 0], a[tok_word >= 0])
            scores[c] = w
            gaps[c] = float(abs(a.sum() - float(p1[c] - p0[c])))
        return [text[s:e] for s, e in spans], scores, gaps


def colour(words, s):
    m = np.abs(s).max() or 1
    out = []
    for w, v in zip(words, s):
        a = min(abs(v) / m, 1)
        rgb = "214,39,40" if v > 0 else "31,119,180"
        out.append(f'<span style="background: rgba({rgb},{a:.2f}); padding: 1px 2px">{html.escape(w)}</span>')
    return " ".join(out)


def run_text(cfg, a, enc, model, d, df, out, classes):
    sc = cfg["up"]["saliency"]
    asr = None
    if isinstance(enc, ASRText):
        asr, enc = enc.text, enc.base
    if not isinstance(enc, P1.HFText):
        raise SystemExit("text saliency needs a transformers text encoder (or <encoder>@asr)")
    ig = TextIG(enc, model, sc["ig_steps"])
    text_of = lambda sid: asr.get(sid, "") if asr is not None else str(df.loc[sid, "text"])
    rng = np.random.default_rng(0)
    pred = d["probs"].argmax(1)
    parts = ["<html><head><meta charset='utf-8'><title>Text saliency</title></head><body style='font-family:sans-serif'>",
             f"<h2>{html.escape(a.run)}: integrated gradients</h2><p>red = pushes toward the emotion, blue = against it</p>"]
    gaps = []
    chosen = pick(d, len(classes), sc["per_class"], rng)
    for c, name in enumerate(classes):
        ix = [i for i in chosen if d["y"][i] == c]
        if not ix:
            continue
        parts.append(f"<h3>true: {name}</h3>")
        for i in ix:
            sid = str(d["ids"][i])
            words, s, g = ig.words(text_of(sid), sorted({c, int(pred[i])}))
            gaps += list(g.values())
            ok = "correct" if pred[i] == c else f"WRONG, predicted {classes[int(pred[i])]}"
            parts.append(f"<p><b>{html.escape(sid)}</b> ({ok})<br>for {name}: {colour(words, s[c])}"
                         + (f"<br>for {classes[int(pred[i])]}: {colour(words, s[int(pred[i])])}" if pred[i] != c else "") + "</p>")
    parts.append("</body></html>")
    (out / "examples.html").write_text("\n".join(parts), encoding="utf-8")
    right = np.flatnonzero(pred == d["y"])
    right = rng.permutation(right)[: a.max_clips or sc["max_clips"]]
    long = []
    for n, i in enumerate(right):
        c = int(d["y"][i])
        words, s, g = ig.words(text_of(str(d["ids"][i])), [c])
        gaps.append(g[c])
        long += [(str(d["ids"][i]), classes[c], re.sub(r"[^\w']", "", w.lower()), float(v)) for w, v in zip(words, s[c])]
        if (n + 1) % 200 == 0:
            print(f"{n + 1}/{len(right)} clips", flush=True)
    W = pd.DataFrame(long, columns=["sample_id", "emotion", "word", "score"])
    W = W[W["word"] != ""]
    W.to_csv(out / "words.csv", index=False)
    agg = W.groupby(["emotion", "word"])["score"].agg(["mean", "count"]).reset_index()
    agg = agg[agg["count"] >= sc["min_word_count"]]
    top = agg.sort_values("mean", ascending=False).groupby("emotion").head(12)
    top.to_csv(out / "top_words.csv", index=False)
    present = [c for c in classes if c in set(top["emotion"])]
    if present:
        fig, axes = plt.subplots(1, len(present), figsize=(2.6 * len(present), 4.2), squeeze=False)
        for ax, c in zip(axes[0], present):
            t = top[top["emotion"] == c].iloc[::-1]
            ax.barh(t["word"], t["mean"], color="#4C72B0")
            ax.set_title(c, fontsize=10)
            ax.tick_params(labelsize=8)
        fig.suptitle(f"Words that raise each emotion (integrated gradients, correct test clips)\n{a.run}", fontsize=9)
        fig.tight_layout()
        fig.savefig(out / "top_words.png", dpi=150)
        plt.close(fig)
    print(f"completeness gap: median {np.median(gaps):.4f}, 95th pct {np.percentile(gaps, 95):.4f} "
          f"(near 0 = enough ig_steps)")


# ---------------- audio ----------------
def audio_probs(enc, model, wav, row, cfg):
    with patched(P1, load_audio=lambda r, c, sr=16000: wav):
        f, m = enc.encode(row, cfg)
    x = torch.as_tensor(np.asarray(f, np.float16).astype(np.float32), device=DEV)[None]
    mk = torch.ones(x.shape[:2], dtype=torch.bool, device=DEV) if m is None else torch.as_tensor(m, device=DEV)[None]
    with torch.no_grad():
        return model({"audio": x}, {"audio": mk}, torch.ones(1, 1, dtype=torch.bool, device=DEV))[0].softmax(-1)[0].cpu().numpy()


def occlusion(enc, model, wav, row, cfg):
    """-> times (centres of hop steps), saliency (n_steps, k) = mean drop of each class probability."""
    sc = cfg["up"]["saliency"]
    win, hop = int(sc["audio_window_s"] * 16000), int(sc["audio_hop_s"] * 16000)
    full = audio_probs(enc, model, wav, row, cfg)
    starts = list(range(0, max(1, len(wav) - win + 1), hop))
    n = int(np.ceil(len(wav) / hop))
    acc, cnt = np.zeros((n, len(full))), np.zeros(n)
    for s in starts:
        w = wav.copy()
        w[s:s + win] = 0
        drop = full - audio_probs(enc, model, w, row, cfg)
        a, b = s // hop, min(n, (s + win + hop - 1) // hop)
        acc[a:b] += drop
        cnt[a:b] += 1
    return (np.arange(n) + 0.5) * hop / 16000, acc / np.maximum(cnt, 1)[:, None], full


def run_audio(cfg, a, enc, model, d, df, out, classes):
    import librosa
    sc = cfg["up"]["saliency"]
    rng = np.random.default_rng(0)
    pred = d["probs"].argmax(1)
    chosen = pick(d, len(classes), sc["per_class"], rng)
    for c, name in enumerate(classes):
        ix = [i for i in chosen if d["y"][i] == c]
        if not ix:
            continue
        fig, axes = plt.subplots(len(ix), 1, figsize=(8, 2.2 * len(ix)), squeeze=False)
        for ax, i in zip(axes[:, 0], ix):
            row = df.loc[str(d["ids"][i])]
            wav = load_audio(row, cfg)
            t, s, _ = occlusion(enc, model, wav, row, cfg)
            mel = librosa.power_to_db(librosa.feature.melspectrogram(y=wav, sr=16000, n_mels=64), ref=np.max)
            ax.imshow(mel, origin="lower", aspect="auto", cmap="magma", extent=[0, len(wav) / 16000, 0, 64])
            ax.set_yticks([])
            tw = ax.twinx()
            tw.plot(t, s[:, c], color="cyan", lw=1.6, label=f"true: {name}")
            p = int(pred[i])
            if p != c:
                tw.plot(t, s[:, p], color="white", lw=1.2, ls="--", label=f"predicted: {classes[p]}")
            tw.axhline(0, color="gray", lw=0.5)
            tw.legend(loc="upper right", fontsize=7)
            ax.set_title(f"{d['ids'][i]} ({'correct' if p == c else 'wrong'})", fontsize=8)
        axes[-1, 0].set_xlabel("seconds")
        fig.suptitle(f"Audio occlusion saliency, true = {name}\n{a.run}", fontsize=9)
        fig.tight_layout()
        fig.savefig(out / f"examples_{name}.png", dpi=130)
        plt.close(fig)
        print(name, len(ix), "clips")
    right = rng.permutation(np.flatnonzero(pred == d["y"]))[: a.max_clips or sc["max_clips"]]
    bins = 20
    prof = {c: [] for c in classes}
    energy = []
    for n, i in enumerate(right):
        c = int(d["y"][i])
        row = df.loc[str(d["ids"][i])]
        try:
            wav = load_audio(row, cfg)
        except Exception:
            continue
        t, s, _ = occlusion(enc, model, wav, row, cfg)
        sal = s[:, c]
        prof[classes[c]].append(np.interp(np.linspace(0, 1, bins), np.linspace(0, 1, len(sal)), sal))
        hop = int(sc["audio_hop_s"] * 16000)
        rms = np.array([np.sqrt(np.mean(wav[k * hop:(k + 1) * hop] ** 2)) for k in range(len(sal))])
        if len(sal) > 3 and sal.std() > 0 and rms.std() > 0:
            energy.append((classes[c], float(np.corrcoef(sal, rms)[0, 1])))
        if (n + 1) % 100 == 0:
            print(f"{n + 1}/{len(right)} clips", flush=True)
    fig, ax = plt.subplots(figsize=(6, 4))
    for c, v in prof.items():
        if v:
            ax.plot(np.linspace(0, 100, bins), np.mean(v, 0), label=f"{c} (n={len(v)})")
    ax.set_xlabel("position in the clip (%)")
    ax.set_ylabel("mean probability drop when silenced")
    ax.legend(fontsize=7)
    ax.set_title(f"Where in the clip the evidence is\n{a.run}", fontsize=9)
    fig.tight_layout()
    fig.savefig(out / "time_profile.png", dpi=150)
    plt.close(fig)
    E = pd.DataFrame(energy, columns=["emotion", "corr_saliency_loudness"])
    E.groupby("emotion")["corr_saliency_loudness"].agg(["mean", "std", "count"]).to_csv(out / "energy.csv")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--fold", type=int, default=0)
    ap.add_argument("--max-clips", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load(a.limit)
    meta = preds_io.meta(cfg, a.run)
    if meta.get("kind") != "unimodal" or meta.get("extra") or meta["modalities"][0] not in ("audio", "text"):
        raise SystemExit("saliency.py needs a unimodal audio or text run of Phase 1's train.py")
    mod = meta["modalities"][0]
    path = cfg["out"] / "models" / a.run / f"s{a.seed}_f{a.fold}.pt"
    model, _, _ = load_head(cfg, path, DEV)
    model.requires_grad_(False)
    enc = get_plus(meta["encoders"][mod], cfg)
    enc.load()
    d = preds_io.load(next(p for s, f, sp, v, p in preds_io.files(cfg, a.run) if s == a.seed and f == a.fold
                           and sp == "test" and not v))
    df = table(cfg)
    df = df.set_index(df["sample_id"].astype(str), drop=False)
    out = cfg["out"] / "figures" / "saliency" / a.run
    out.mkdir(parents=True, exist_ok=True)
    (run_text if mod == "text" else run_audio)(cfg, a, enc, model, d, df, out, cfg["classes"])
    print("saliency ->", out)


if __name__ == "__main__":
    main()
