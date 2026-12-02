"""Phase 5: reliability-aware LoRA on Qwen2.5-Omni. Same folds, same 6,000 training clips per fold, same LoRA, prompt
and scoring as plain LoRA (lora.py), so every fold is a paired comparison. Three additions, each switchable (ablations):

  1. aug   modality dropout + corruption during training: with p_drop one available modality is removed; with
           p_corrupt one is degraded (audio: white noise at 0-10 dB SNR; video: blur + darkening + pixel noise;
           text: half of the words dropped).
  2. gate  per-modality reliability gate on the audio and video tokens: a small MLP on the mean-pooled encoder tokens
           gives g in (0, 1) per clip, which scales that modality's tokens before the language model. Reliability
           comes from the input features, not the output confidence (Phase 3 gate pilot: output confidence fails
           under shift). Corrupted modalities get an auxiliary loss pushing g towards 0. Gates are saved per clip.
  3. swap  counterfactual swap consistency: with p_swap the clip is also shown with its audio or video taken from a
           clip of the SAME emotion from a DIFFERENT corpus (keeps the label, breaks corpus / speaker cues, which
           Phase 3's probes found in the features). Loss: CE on the swapped clip + KL to the clean prediction.

  python reliable.py                        full method, all folds
  python reliable.py --folds 0 --no-swap    an ablation (run name gets the suffix, e.g. omni-q25o7b-lora-reliable-noswap)
Outputs: out_dir/preds/omni-q25o7b-lora-<name>/s0_f<k>_{val,test,external}.npz (probs, probs_cal, gates = [audio, video],
NaN where absent); work files in out_dir/omni/lora_<name>/. Resumes from checkpoints like lora.py."""
import argparse
import json
import math
import time

import numpy as np

from lora import MODE, add_lora, first_tokens, logits7, trainable
from omni_common import P1, build, clip_inputs, load_cfg, load_model, phase1_parts
import preds_io                                                     # Phase 1
from zeroshot import fit_temp, temp

MODS = ("audio", "video")


# ---------------- 1. corruption / dropout of the raw inputs ----------------
def corrupt(x, m, rng):
    x = dict(x)
    if m == "audio":
        a = x["audio"].astype(np.float32)
        snr = rng.uniform(0, 10)
        p = float(np.mean(a ** 2)) + 1e-8
        x["audio"] = (a + rng.normal(0, math.sqrt(p / 10 ** (snr / 10)), a.shape)).astype(np.float32)
    elif m == "video":
        from PIL import Image, ImageFilter
        out = []
        for f in x["frames"]:
            im = Image.fromarray(f).filter(ImageFilter.GaussianBlur(rng.uniform(3, 8)))
            g = np.asarray(im).astype(np.float32) * rng.uniform(0.25, 0.6) + rng.normal(0, 12, f.shape)
            out.append(np.clip(g, 0, 255).astype(np.uint8))
        x["frames"] = np.stack(out)
    else:
        w = x["text"].split()
        keep = [t for t in w if rng.random() > 0.5]
        x["text"] = " ".join(keep) if keep else (w[0] if w else "")
    return x


def present(x):
    return [m for m, k in (("audio", "audio"), ("video", "frames"), ("text", "text")) if x[k] is not None]


def augment(x, rc, rng):
    """-> (x', corrupted modality or None). One of: drop one modality, corrupt one, or leave clean."""
    have = present(x)
    u = rng.random()
    if u < rc["p_drop"] and len(have) >= 2:
        m = have[rng.integers(len(have))]
        x = dict(x)
        x["frames" if m == "video" else m] = None
        return x, None
    if u < rc["p_drop"] + rc["p_corrupt"] and have:
        m = have[rng.integers(len(have))]
        return corrupt(x, m, rng), m
    return x, None


# ---------------- 2. reliability gate on audio / video tokens ----------------
class Gate:
    """Forward hooks on the frozen audio and vision encoders: tokens * g, g = sigmoid(MLP(mean token))."""

    def __init__(self, model, dim):
        import torch
        nn = torch.nn
        self.mlp = nn.ModuleDict({m: nn.Sequential(nn.Linear(dim, 64), nn.GELU(), nn.Linear(64, 1)) for m in MODS})
        for m in MODS:
            nn.init.zeros_(self.mlp[m][2].weight)
            nn.init.constant_(self.mlp[m][2].bias, 4.0)              # g = 0.98 at start: the pretrained input
        self.mlp = self.mlp.to(model.device).float()
        self.last = {}
        base = model.get_base_model()
        base.audio_tower.register_forward_hook(self._hook("audio"))
        base.visual.register_forward_hook(self._hook("video"))

    def _hook(self, m):
        def h(_mod, _inp, out):
            import torch
            if isinstance(out, torch.Tensor):
                keys, t = None, out
            elif isinstance(out, tuple):
                keys, t = None, out[0]
            else:                                                   # ModelOutput: newer versions put the merged
                keys = [k for k in ("pooler_output", "last_hidden_state") if getattr(out, k, None) is not None]
                t = getattr(out, keys[0])                           # tokens in pooler_output, older ones in lhs
            g = torch.sigmoid(self.mlp[m](t.float().reshape(-1, t.shape[-1]).mean(0)))[0]
            self.last[m] = g
            if keys is not None:
                for k in keys:
                    v = getattr(out, k)
                    setattr(out, k, v * g.to(v.dtype))
                    if k in out:
                        out[k] = getattr(out, k)
                return out
            s = t * g.to(t.dtype)
            return (s,) + tuple(out[1:]) if isinstance(out, tuple) else s
        return h

    def values(self):
        return [float(self.last[m]) if m in self.last else np.nan for m in MODS]

    def params(self):
        return list(self.mlp.parameters())


def hidden_dim(model):
    c = model.config
    for path in (("audio_config", "output_dim"), ("vision_config", "out_hidden_size"), ("text_config", "hidden_size")):
        v = getattr(getattr(c, path[0], None), path[1], None)
        if v:
            return int(v)
    return int(c.hidden_size)


# ---------------- 3. donors for the label-preserving cross-corpus swap ----------------
def donor_index(pool):
    """(label, modality) -> {corpus: [rows]} over the whole training part of the fold."""
    idx = {}
    for _, r in pool.iterrows():
        for m, col in (("audio", "has_audio"), ("video", "has_video")):
            if bool(r[col]):
                idx.setdefault((int(r["y"]), m), {}).setdefault(r["corpus"], []).append(r)
    return idx


def swap(x, r, idx, cfg, rng):
    """x with its audio or video replaced by the same modality of a same-emotion clip from another corpus, or None."""
    opts = [m for m in MODS if x["frames" if m == "video" else m] is not None]
    rng.shuffle(opts)
    for m in opts:
        pools = [v for c, v in idx.get((int(r["y"]), m), {}).items() if c != r["corpus"]]
        if not pools:
            continue
        pool = pools[rng.integers(len(pools))]
        d = clip_inputs(pool[rng.integers(len(pool))], cfg, "a" if m == "audio" else "v")
        k = "frames" if m == "video" else "audio"
        if d[k] is not None:
            y = dict(x)
            y[k] = d[k]
            return y
    return None


# ---------------- training / scoring ----------------
def save_state(model, gate):
    return {"adapter": {k: v.detach().cpu() for k, v in trainable(model).items()},
            "gate": {k: v.detach().cpu() for k, v in gate.mlp.state_dict().items()} if gate else None}


def load_state(model, gate, s):
    model.load_state_dict(s["adapter"], strict=False)
    if gate and s.get("gate"):
        gate.mlp.load_state_dict(s["gate"])


def train_fold(model, gate, proc, cfg, rows, idx, tok7, keep, wd, f, use):
    import torch
    F = torch.nn.functional
    lc, rc = cfg["om"]["lora"], cfg["om"]["reliable"]
    final = wd / "adapter.pt"
    if final.exists():
        load_state(model, gate, torch.load(final))
        print(f"fold {f}: trained adapter found, skipping training", flush=True)
        return
    params = list(trainable(model).values()) + (gate.params() if gate else [])
    groups = [{"params": list(trainable(model).values()), "lr": lc["lr"]}]
    if gate:
        groups.append({"params": gate.params(), "lr": rc["gate_lr"]})
    opt = torch.optim.AdamW(groups, weight_decay=0.0)
    n_steps = math.ceil(len(rows) * lc["epochs"] / lc["accum"])
    warm = max(1, int(0.05 * n_steps))
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1.0, (s + 1) / warm) *
                                              0.5 * (1 + math.cos(math.pi * min(1.0, s / n_steps))))
    order = [r for _ in range(lc["epochs"]) for r in rows]
    start, ck = 0, wd / "ckpt.pt"
    if ck.exists():
        s = torch.load(ck)
        load_state(model, gate, s)
        opt.load_state_dict(s["opt"])
        sched.load_state_dict(s["sched"])
        start = s["next"]
        print(f"fold {f}: resuming training at clip {start}/{len(order)}", flush=True)
    model.train()
    for n, m in model.named_modules():
        if "audio_tower" in n or "visual" in n:
            m.eval()
    t0, n_done, n_swap, n_aug, logs = time.time(), 0, 0, 0, {"ce": [], "kl": [], "gate": []}
    opt.zero_grad(set_to_none=True)
    for i in range(start, len(order)):
        r = order[i]
        rng = np.random.default_rng([f, i])                         # same draws after a resume
        x = clip_inputs(r, cfg, MODE)
        if all(v is None for v in x.values()):
            continue
        y = torch.tensor([int(r["y"])], device=model.device)
        xs = swap(x, r, idx, cfg, rng) if use["swap"] and rng.random() < rc["p_swap"] else None
        try:
            if xs is None and use["aug"]:
                x, bad = augment(x, rc, rng)
                n_aug += bad is not None
            else:
                bad = None
            if gate:
                gate.last = {}
            z = logits7(model, build(proc, cfg, x), tok7, keep)
            if gate and n_done == 0:                                # the hooks must have fired, else stop now
                miss = [m for m in present(x) if m in MODS and m not in gate.last]
                if miss:
                    raise SystemExit(f"gate hook did not fire for {miss}: encoder output format not handled")
                print(f"  gate hooks OK on {present(x)}: {gate.values()}", flush=True)
            loss = F.cross_entropy(z[None], y)
            logs["ce"].append(float(loss))
            if gate and bad in gate.last:                           # corrupted modality: gate towards 0
                lg = F.binary_cross_entropy(gate.last[bad].clamp(1e-4, 1 - 1e-4)[None], torch.zeros(1, device=z.device))
                loss = loss + rc["lambda_gate"] * lg
                logs["gate"].append(float(lg))
            (loss / lc["accum"]).backward()
            if xs is not None:                                      # counterfactual pass: same label, other corpus
                p0 = torch.softmax(z.detach(), 0)
                zs = logits7(model, build(proc, cfg, xs), tok7, keep)
                kl = F.kl_div(torch.log_softmax(zs, 0), p0, reduction="sum")
                ((F.cross_entropy(zs[None], y) + rc["lambda_kl"] * kl) / lc["accum"]).backward()
                logs["kl"].append(float(kl))
                n_swap += 1
        except torch.cuda.OutOfMemoryError:
            opt.zero_grad(set_to_none=True)
            torch.cuda.empty_cache()
            print("  OOM, skipped:", r["sample_id"], flush=True)
            continue
        n_done += 1
        if (i + 1) % lc["accum"] == 0 or i == len(order) - 1:
            torch.nn.utils.clip_grad_norm_(params, 1.0)
            opt.step()
            sched.step()
            opt.zero_grad(set_to_none=True)
        if (i + 1) % lc["log_every"] == 0:
            el, k = time.time() - t0, lc["log_every"]
            gv = gate.values() if gate else []
            print(f"  fold {f} train {i + 1}/{len(order)}  ce {np.mean(logs['ce'][-k:]):.3f}  "
                  f"kl {np.mean(logs['kl'][-k:]) if logs['kl'] else 0:.3f}  swaps {n_swap} corrupt {n_aug}  "
                  f"gate a/v {np.round(gv, 2).tolist()}  {el / n_done:.2f} s/clip  about "
                  f"{(len(order) - i - 1) * el / n_done / 3600:.1f} h of training left  "
                  f"peak GPU {torch.cuda.max_memory_allocated() / 2**30:.1f} GB", flush=True)
        if (i + 1) % lc["ckpt_every"] == 0 and (i + 1) % lc["accum"] == 0:
            torch.save({**save_state(model, gate), "opt": opt.state_dict(), "sched": sched.state_dict(), "next": i + 1}, ck)
    torch.save(save_state(model, gate), final)
    ck.unlink(missing_ok=True)
    print(f"fold {f}: trained on {n_done} clips ({n_swap} with a swap pass, {n_aug} corrupted) in "
          f"{(time.time() - t0) / 3600:.2f} h", flush=True)


def score(model, gate, proc, cfg, rows, tok7, keep, path, f, split):
    import torch
    if path.exists():
        z = np.load(path)
        return z["probs"], z["gates"]
    model.eval()
    P, G, t0 = [], [], time.time()
    with torch.no_grad():
        for j, r in enumerate(rows):
            x = clip_inputs(r, cfg, MODE)
            if gate:
                gate.last = {}
            try:
                P.append(torch.softmax(logits7(model, build(proc, cfg, x), tok7, keep), 0).cpu().numpy())
            except torch.cuda.OutOfMemoryError:
                torch.cuda.empty_cache()
                print("  OOM at eval, uniform probs:", r["sample_id"], flush=True)
                P.append(np.full(7, 1 / 7, np.float32))
            G.append(gate.values() if gate else [np.nan, np.nan])
            if (j + 1) % 500 == 0:
                print(f"  fold {f} eval {split} {j + 1}/{len(rows)}  {(time.time() - t0) / (j + 1):.2f} s/clip", flush=True)
    P, G = np.array(P, np.float32), np.array(G, np.float32)
    np.savez(path, probs=P, gates=G)
    return P, G


def main():
    import torch
    ap = argparse.ArgumentParser()
    ap.add_argument("--folds", type=int, nargs="*")
    ap.add_argument("--no-aug", action="store_true")
    ap.add_argument("--no-gate", action="store_true")
    ap.add_argument("--no-swap", action="store_true")
    a = ap.parse_args()
    use = {"aug": not a.no_aug, "gate": not a.no_gate, "swap": not a.no_swap}
    if not any(use.values()):
        raise SystemExit("everything switched off: that is plain LoRA (lora.py)")
    name = "reliable" + "".join(f"-no{k}" for k, v in use.items() if not v)
    cfg = load_cfg()
    lc, rc = cfg["om"]["lora"], cfg["om"]["reliable"]
    folds = a.folds if a.folds else lc["folds"]
    run = f"omni-q25o7b-lora-{name}"
    df = P1.table(cfg)
    df = df[df["has_audio"] | df["has_video"] | df["has_text"]]
    sid = df["sample_id"].astype(str)
    p1 = phase1_parts(cfg)
    base_dir = cfg["out"] / "omni" / f"lora_{name}"
    todo = [f for f in folds if not (preds_io.run_dir(cfg, run) / f"s0_f{f}_external.npz").exists()]
    print(f"{run}: components {use}, folds {folds}, to do {todo}", flush=True)
    if not todo:
        return
    model, proc = load_model(cfg)
    import inspect
    keep = "logits_to_keep" in inspect.signature(model.forward).parameters
    tok7 = first_tokens(proc, cfg["classes"])
    dim = hidden_dim(model)
    model = add_lora(model, lc)
    gate = Gate(model, dim) if use["gate"] else None
    if gate:
        print(f"gate: audio + video, token dim {dim}, {sum(p.numel() for p in gate.params())} parameters", flush=True)
    init = save_state(model, gate)                                  # fresh adapter + gate for every fold
    for f in todo:
        wd = base_dir / f"f{f}"
        wd.mkdir(parents=True, exist_ok=True)
        load_state(model, gate, init)
        held = p1[f]["val"] | p1[f]["test"] | p1[f]["external"]
        pool = df[(df["split"] != "external") & ~sid.isin(held)]    # the fold's whole training part
        tr = pool.sample(min(lc["train_clips"], len(pool)), random_state=f)   # = plain LoRA's clips
        va = df[sid.isin(p1[f]["val"])]
        va = va.sample(min(lc["val_clips"], len(va)), random_state=f)
        parts = {"val": va, "test": df[sid.isin(p1[f]["test"])], "external": df[sid.isin(p1[f]["external"])]}
        print(f"fold {f}: train {len(tr)}, val {len(va)}, test {len(parts['test'])}, MELD {len(parts['external'])}; "
              f"swap donors from {len(pool)} training-part clips", flush=True)
        torch.cuda.reset_peak_memory_stats()
        train_fold(model, gate, proc, cfg, [r for _, r in tr.iterrows()], donor_index(pool) if use["swap"] else {},
                   tok7, keep, wd, f, use)
        out = {s: score(model, gate, proc, cfg, [r for _, r in d.iterrows()], tok7, keep, wd / f"eval_{s}.npz", f, s)
               for s, d in parts.items()}
        T = fit_temp(out["val"][0], parts["val"]["y"].to_numpy())
        for s, d in parts.items():
            preds_io.save(cfg, run, 0, f, s, d, out[s][0], temp(out[s][0], T), gates=out[s][1])
        acc = {s: round(float((out[s][0].argmax(1) == parts[s]["y"].to_numpy()).mean()), 3) for s in out}
        gm = {s: np.round(np.nanmean(out[s][1], 0), 2).tolist() for s in out} if gate else {}
        print(f"fold {f} done: T={T:.2f}  accuracy {json.dumps(acc)}  mean gate a/v {json.dumps(gm)}", flush=True)
    done = sorted(int(p.name.split("_f")[1].split("_")[0]) for p in preds_io.run_dir(cfg, run).glob("s0_f*_external.npz"))
    preds_io.write_meta(cfg, run, {
        "run": run, "kind": "fusion", "extra": "omni_lora_reliable", "modalities": ["audio", "video", "text"],
        "encoders": {m: "qwen2.5-omni-7b" for m in ("audio", "video", "text")}, "set": None, "fusion": "omni",
        "head": "lora-firsttoken" + ("+gate" if use["gate"] else ""), "loss": "ce" + ("+swapkl" if use["swap"] else ""),
        "loco": None, "train_frac": None, "split_mode": cfg["split"]["mode"], "folds": done, "contaminated_on": ["meld"],
        "components": use, "lora": lc, "reliable": rc, "gates": list(MODS), "prompt": cfg["om"]["prompt"],
        "input": cfg["om"]["input"]})
    print(f"{run} -> {preds_io.run_dir(cfg, run)}  folds {done}", flush=True)


if __name__ == "__main__":
    main()
