"""Phase 4 smoke test: does Qwen2.5-Omni (Thinker, text output) run on our clips on GPU 1?

  python smoke.py              2 clips per corpus (CREMA-D, RAVDESS, IEMOCAP, MOSEI, MELD)
  python smoke.py --n 5        5 per corpus

For each clip: the modalities given, the true label, the model's free answer, the class probabilities from the
next-token distribution, and the probability mass on the 7 class words (should be high: the model follows the
format). Ends with seconds per clip and peak GPU memory, which size the full zero-shot run."""
import argparse
import time

import numpy as np

from omni_common import P1, build, class_probs, clip_inputs, label_token_ids, load_cfg, load_model


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=2)
    a = ap.parse_args()
    import torch
    cfg = load_cfg()
    df = P1.table(cfg)
    rows = df.groupby("corpus").sample(n=a.n, random_state=0)
    print(f"GPU: {torch.cuda.get_device_name(0)}  (CUDA_VISIBLE_DEVICES={__import__('os').environ.get('CUDA_VISIBLE_DEVICES')})")
    t0 = time.time()
    model, proc = load_model(cfg)
    print(f"model loaded in {time.time() - t0:.0f}s, {torch.cuda.memory_allocated() / 2**30:.1f} GB")
    ids = label_token_ids(proc, cfg["classes"])
    print("class word tokens (capitalised):", ids, "-> extra passes for", [c for c, v in ids.items() if len(v) > 1])
    torch.cuda.reset_peak_memory_stats()
    times, right, diffs = [], 0, []
    for _, r in rows.iterrows():
        x = clip_inputs(r, cfg)
        mods = "".join(k[0] for k, v in (("audio", x["audio"]), ("video", x["frames"]), ("text", x["text"])) if v is not None)
        t = time.time()
        inp = build(proc, cfg, x)
        p, mass = class_probs(model, inp, ids)                     # fast: KV cache for multi-token words
        times.append(time.time() - t)
        p_slow, _ = class_probs(model, inp, ids, fast=False)       # reference: full re-run per word
        diffs.append(float(np.abs(p - p_slow).max()))
        with torch.no_grad():
            g = model.generate(**{k: v.to(model.device) for k, v in inp.items()}, max_new_tokens=5, do_sample=False)
        ans = proc.batch_decode(g[:, inp["input_ids"].shape[1]:], skip_special_tokens=True)[0].strip()
        pred = cfg["classes"][int(np.argmax(p))]
        right += pred == r["label"]
        top = sorted(zip(cfg["classes"], p), key=lambda z: -z[1])[:3]
        print(f"{r['corpus']:8s} {mods:3s} true={r['label']:8s} pred={pred:8s} answer={ans!r:12s} "
              f"mass={mass:.2f} tokens={inp['input_ids'].shape[1]} fast-vs-slow={diffs[-1]:.4f} "
              f"top={[(c, round(float(v), 2)) for c, v in top]}")
    print(f"\n{right}/{len(rows)} right; {np.mean(times):.2f} s per clip (incl. generate); "
          f"peak GPU {torch.cuda.max_memory_allocated() / 2**30:.1f} GB")
    print("smoke: OK")


if __name__ == "__main__":
    main()
