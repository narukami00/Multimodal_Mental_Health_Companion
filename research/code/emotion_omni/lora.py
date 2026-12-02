"""Phase 4.2: plain LoRA on Qwen2.5-Omni (Thinker), trained on the Phase 1 training folds; the fair omni baseline
that Phase 5 (reliability-aware LoRA) is compared against, fold by fold.

  python lora.py                      every fold in omni.yaml lora.folds (default 0-4), one after another
  python lora.py --folds 0            fold 0 only
  python lora.py --balanced --context 3   balanced sampling + 3 previous dialogue turns in the prompt
                                          (run name omni-q25o7b-lora-balanced-ctx3)

What is trained: LoRA adapters on the language model only (attention + MLP of every layer); the audio (Whisper) and
vision encoders stay frozen. Input = audio + video + transcript, the same prompt as zero-shot. Loss = cross-entropy over
the 7 class words' first-token logits at the answer position (the first tokens are distinct, checked at start), so
training and scoring use one forward pass per clip. Training data: lora.train_clips clips drawn at random from the
fold's training part (all of Phase 1's non-val, non-test, non-MELD clips), 1 epoch.

Resume: an interrupted run restarts from its last checkpoint (every lora.ckpt_every clips) and skips finished folds
and finished evaluation splits. Outputs: out_dir/preds/omni-q25o7b-lora-<name>/s0_f<k>_{val,test,external}.npz (probs,
and probs_cal with a temperature fitted on val), readable by Phase 1 / 3 tools; work files in out_dir/omni/lora_<name>/."""
import argparse
import json
import math
import time

import numpy as np

from omni_common import P1, P1DIR, build, clip_inputs, load_cfg, load_model, phase1_parts
import preds_io                                                     # Phase 1
from zeroshot import fit_temp, temp

MODE = "avt"


def load_context(cfg, turns):
    """{sample_id: (previous turns as "A: ... B: ...", target speaker letter, n)} for IEMOCAP and MELD, built by
    Phase 2's context.py (the same 3-turn context the encoder baseline's text model used; past turns only)."""
    import sys
    up = P1DIR.parent / "emotion_upgrades"
    if not (up / "context.py").exists():
        raise SystemExit(f"--context needs Phase 2's emotion_upgrades folder next to Phase 1's: {up} not found")
    sys.path.insert(0, str(up))
    import context
    from common import UP
    m = context.build({**cfg, "up": UP}, turns)
    by = {}
    for k in m:
        by[k.split("_")[0]] = by.get(k.split("_")[0], 0) + 1
    print(f"context: {turns} previous turns, clips with context per corpus {by}", flush=True)
    return m


def clip_x(r, cfg):
    """clip_inputs + the clip's dialogue context (if --context and the clip has a transcript and previous turns)."""
    x = clip_inputs(r, cfg, MODE)
    c = cfg.get("ctx_map", {}).get(str(r["sample_id"]))
    if c and x["text"] is not None:
        x["context"] = c[:2]
    return x


def first_tokens(proc, classes):
    ids = [proc.tokenizer.encode(c.capitalize(), add_special_tokens=False)[0] for c in classes]
    if len(set(ids)) != len(ids):
        raise SystemExit(f"class words share a first token: {dict(zip(classes, ids))}")
    return ids


def add_lora(model, lc):
    import torch
    from peft import LoraConfig, get_peft_model
    tgt = r"model\.layers\.\d+\.(self_attn\.(q_proj|k_proj|v_proj|o_proj)|mlp\.(gate_proj|up_proj|down_proj))"
    model = get_peft_model(model, LoraConfig(r=lc["r"], lora_alpha=lc["alpha"], lora_dropout=lc["dropout"],
                                             target_modules=tgt, bias="none"))
    names = [n for n, p in model.named_parameters() if p.requires_grad]
    if not names or any(("audio_tower" in n) or ("visual" in n) for n in names):
        raise SystemExit(f"LoRA landed in the wrong place: {len(names)} trainable tensors, e.g. {names[:3]}")
    for n, p in model.named_parameters():
        if p.requires_grad:
            p.data = p.data.float()                                 # fp32 adapters + optimizer, bf16 base
    n_tr = sum(p.numel() for p in model.parameters() if p.requires_grad)
    print(f"LoRA: {len(names)} tensors, {n_tr / 1e6:.1f}M trainable parameters (language model only)", flush=True)
    model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
    model.config.use_cache = False
    return model


def logits7(model, inputs, tok7, keep):
    inp = {k: v.to(model.device) for k, v in inputs.items()}
    kw = {"logits_to_keep": 1} if keep else {}
    return model(**inp, use_cache=False, **kw).logits[0, -1, tok7].float()


def trainable(model):
    return {n: p for n, p in model.named_parameters() if p.requires_grad}


def train_fold(model, proc, cfg, rows, tok7, keep, wd, f):
    import torch
    lc = cfg["om"]["lora"]
    final = wd / "adapter.pt"
    if final.exists():
        model.load_state_dict(torch.load(final), strict=False)
        print(f"fold {f}: trained adapter found, skipping training", flush=True)
        return
    params = list(trainable(model).values())
    opt = torch.optim.AdamW(params, lr=lc["lr"], weight_decay=0.0)
    n_steps = math.ceil(len(rows) * lc["epochs"] / lc["accum"])
    warm = max(1, int(0.05 * n_steps))
    sched = torch.optim.lr_scheduler.LambdaLR(opt, lambda s: min(1.0, (s + 1) / warm) *
                                              0.5 * (1 + math.cos(math.pi * min(1.0, s / n_steps))))
    order = [r for _ in range(lc["epochs"]) for r in rows]
    start = 0
    ck = wd / "ckpt.pt"
    if ck.exists():
        s = torch.load(ck)
        model.load_state_dict(s["adapter"], strict=False)
        opt.load_state_dict(s["opt"])
        sched.load_state_dict(s["sched"])
        start = s["next"]
        print(f"fold {f}: resuming training at clip {start}/{len(order)}", flush=True)
    model.train()
    for n, m in model.named_modules():                              # frozen encoders: no dropout / batch-stat changes
        if "audio_tower" in n or "visual" in n:
            m.eval()
    y_all = torch.tensor([int(r["y"]) for r in order])
    t0, run_loss, n_done, skipped = time.time(), [], 0, 0
    opt.zero_grad(set_to_none=True)
    for i in range(start, len(order)):
        r = order[i]
        x = clip_x(r, cfg)
        if all(v is None for v in x.values()):
            continue
        try:
            z = logits7(model, build(proc, cfg, x), tok7, keep)
            loss = torch.nn.functional.cross_entropy(z[None], y_all[i:i + 1].to(z.device))
            (loss / lc["accum"]).backward()
            run_loss.append(float(loss))
        except torch.cuda.OutOfMemoryError:
            opt.zero_grad(set_to_none=True)
            torch.cuda.empty_cache()
            skipped += 1
            print("  OOM, skipped:", r["sample_id"], flush=True)
            continue
        n_done += 1
        if (i + 1) % lc["accum"] == 0 or i == len(order) - 1:
            torch.nn.utils.clip_grad_norm_(params, 1.0)
            opt.step()
            sched.step()
            opt.zero_grad(set_to_none=True)
        if (i + 1) % lc["log_every"] == 0:
            el = time.time() - t0
            print(f"  fold {f} train {i + 1}/{len(order)}  loss {np.mean(run_loss[-lc['log_every']:]):.3f}  "
                  f"lr {sched.get_last_lr()[0]:.2e}  {el / n_done:.2f} s/clip  about "
                  f"{(len(order) - i - 1) * el / n_done / 3600:.1f} h of training left  "
                  f"peak GPU {torch.cuda.max_memory_allocated() / 2**30:.1f} GB", flush=True)
        if (i + 1) % lc["ckpt_every"] == 0 and (i + 1) % lc["accum"] == 0:
            torch.save({"adapter": {k: v.detach().cpu() for k, v in trainable(model).items()},
                        "opt": opt.state_dict(), "sched": sched.state_dict(), "next": i + 1}, ck)
    torch.save({k: v.detach().cpu() for k, v in trainable(model).items()}, final)
    ck.unlink(missing_ok=True)
    print(f"fold {f}: trained on {n_done} clips ({skipped} OOM) in {(time.time() - t0) / 3600:.2f} h", flush=True)


def score(model, proc, cfg, rows, tok7, keep, path, f, split):
    import torch
    if path.exists():
        return np.load(path)["probs"]
    model.eval()
    P, t0 = [], time.time()
    with torch.no_grad():
        for j, r in enumerate(rows):
            x = clip_x(r, cfg)
            try:
                P.append(torch.softmax(logits7(model, build(proc, cfg, x), tok7, keep), 0).cpu().numpy())
            except torch.cuda.OutOfMemoryError:
                torch.cuda.empty_cache()
                print("  OOM at eval, uniform probs:", r["sample_id"], flush=True)
                P.append(np.full(7, 1 / 7, np.float32))
            if (j + 1) % 500 == 0:
                el = time.time() - t0
                print(f"  fold {f} eval {split} {j + 1}/{len(rows)}  {el / (j + 1):.2f} s/clip", flush=True)
    P = np.array(P, np.float32)
    np.savez(path, probs=P)
    return P


def main():
    import torch
    ap = argparse.ArgumentParser()
    ap.add_argument("--folds", type=int, nargs="*")
    ap.add_argument("--name", default="plain")
    ap.add_argument("--balanced", action="store_true",
                    help="draw the training clips evenly over (corpus, emotion) cells instead of at random")
    ap.add_argument("--context", type=int, default=0, metavar="N",
                    help="add the N previous dialogue turns' transcripts to the prompt (IEMOCAP, MELD); baseline used 3")
    a = ap.parse_args()
    if a.balanced and a.name == "plain":
        a.name = "balanced"
    if a.context:
        a.name += f"-ctx{a.context}"
    cfg = load_cfg()
    if a.context:
        cfg["ctx_map"] = load_context(cfg, a.context)
    lc = cfg["om"]["lora"]
    folds = a.folds if a.folds else lc["folds"]
    run = f"omni-q25o7b-lora-{a.name}"
    df = P1.table(cfg)
    df = df[df["has_audio"] | df["has_video"] | df["has_text"]]
    sid = df["sample_id"].astype(str)
    p1 = phase1_parts(cfg)
    base_dir = cfg["out"] / "omni" / f"lora_{a.name}"
    todo = [f for f in folds if not (preds_io.run_dir(cfg, run) / f"s0_f{f}_external.npz").exists()]
    print(f"{run}: folds {folds}, to do {todo}", flush=True)
    if not todo:
        return
    model, proc = load_model(cfg)
    import inspect
    keep = "logits_to_keep" in inspect.signature(model.forward).parameters
    tok7 = first_tokens(proc, cfg["classes"])
    model = add_lora(model, lc)
    init = {k: v.detach().cpu().clone() for k, v in trainable(model).items()}   # fresh adapter for every fold
    for f in todo:
        wd = base_dir / f"f{f}"
        wd.mkdir(parents=True, exist_ok=True)
        model.load_state_dict(init, strict=False)
        held = p1[f]["val"] | p1[f]["test"] | p1[f]["external"]
        tr = df[(df["split"] != "external") & ~sid.isin(held)]
        if a.balanced:                                              # each (corpus, emotion) cell equally likely
            w = 1.0 / tr.groupby(["corpus", "y"])["y"].transform("size")
            tr = tr.sample(min(lc["train_clips"], len(tr)), weights=w, random_state=f)
        else:
            tr = tr.sample(min(lc["train_clips"], len(tr)), random_state=f)
        va = df[sid.isin(p1[f]["val"])]
        va = va.sample(min(lc["val_clips"], len(va)), random_state=f)
        parts = {"val": va, "test": df[sid.isin(p1[f]["test"])], "external": df[sid.isin(p1[f]["external"])]}
        print(f"fold {f}: train {len(tr)} (of the training part), val {len(va)}, test {len(parts['test'])}, "
              f"MELD {len(parts['external'])}; train corpora {tr['corpus'].value_counts().to_dict()}; train emotions "
              f"{ {cfg['classes'][k]: int(v) for k, v in tr['y'].value_counts().sort_index().items()} }", flush=True)
        torch.cuda.reset_peak_memory_stats()
        train_fold(model, proc, cfg, [r for _, r in tr.iterrows()], tok7, keep, wd, f)
        P = {s: score(model, proc, cfg, [r for _, r in d.iterrows()], tok7, keep, wd / f"eval_{s}.npz", f, s)
             for s, d in parts.items()}
        T = fit_temp(P["val"], parts["val"]["y"].to_numpy())
        for s, d in parts.items():
            preds_io.save(cfg, run, 0, f, s, d, P[s], temp(P[s], T))
        acc = {s: float((P[s].argmax(1) == parts[s]["y"].to_numpy()).mean()) for s in P}
        print(f"fold {f} done: T={T:.2f}  accuracy {json.dumps({k: round(v, 3) for k, v in acc.items()})}", flush=True)
    done = sorted(int(p.name.split("_f")[1].split("_")[0]) for p in preds_io.run_dir(cfg, run).glob("s0_f*_external.npz"))
    preds_io.write_meta(cfg, run, {
        "run": run, "kind": "fusion", "extra": "omni_lora", "modalities": ["audio", "video", "text"],
        "encoders": {m: "qwen2.5-omni-7b" for m in ("audio", "video", "text")}, "set": None, "fusion": "omni",
        "head": "lora-firsttoken", "loss": "ce", "sampling": "corpus x emotion balanced" if a.balanced else "random",
        "context_turns": a.context, "loco": None, "train_frac": None, "split_mode": cfg["split"]["mode"],
        "folds": done, "contaminated_on": ["meld"], "lora": lc, "prompt": cfg["om"]["prompt"], "input": cfg["om"]["input"]})
    print(f"{run} -> {preds_io.run_dir(cfg, run)}  folds {done}", flush=True)


if __name__ == "__main__":
    main()
