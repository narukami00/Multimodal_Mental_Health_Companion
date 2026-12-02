"""All of Phase 1 in one command: sweep steps 1-8, choosing each later step's settings the way the README says (best
validation macro-F1, never test).

  python run_phase1.py                 everything (features on every GPU at once, then steps 2-8)
  python run_phase1.py --start 4       resume from step 4 (choices are recomputed from the finished runs)
  python run_phase1.py --limit 5       the quick test (out_dir/smoke)
  python run_phase1.py --dry-run       print the commands only
  python run_phase1.py --start 3 --clean   choose only among runs no encoder of which saw a test corpus (flagged runs
                                       are skipped); choices go to results/phase1_choices_clean.json

Choices, from the runs' val split (variant "", all corpora), mean over seeds x folds:
  after step 3: the encoder set   (fusion concat / gated, head mlp, loss ce)
  after step 4: the fusion type   (on that set, head mlp, loss ce)
  after step 5: the head and loss (on that set and fusion)
They are printed and saved to out_dir/results/phase1_choices.json. Every command's output is in out_dir/logs/."""
import argparse
import json
import os
import queue
from argparse import Namespace
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

import preds_io
import sweep
from data import load_cfg
from evaluate import per_file


def val_f1(cfg, run):
    v = [per_file(cfg, preds_io.load(p))["all"]["f1_macro"]
         for _, _, split, variant, p in preds_io.files(cfg, run) if split == "val" and not variant]
    v = [x for x in v if x == x]
    return float(np.mean(v)) if v else None


def best(cfg, keep, what, clean=False):
    """-> run.json of the finished run with the highest val macro-F1 among those keep(meta) accepts."""
    scored = []
    for r in preds_io.runs(cfg):
        m = preds_io.meta(cfg, r)
        if m.get("kind") != "fusion" or m.get("loco") or m.get("train_frac", 1) < 1 or not keep(m):
            continue
        if clean and m.get("contaminated_on"):
            continue
        f = val_f1(cfg, r)
        if f is not None:
            scored.append((f, r, m))
    if not scored:
        raise SystemExit(f"no finished run to choose the {what} from (check out_dir/logs)")
    scored.sort(key=lambda t: -t[0])
    print(f"\n== {what}: candidates by val macro-F1")
    for f, r, _ in scored:
        print(f"   {f:.4f}  {r}")
    print(f"== chosen: {scored[0][1]}\n", flush=True)
    return scored[0][2]


def run_step(cfg, a, step, choice):
    cmds = sweep.commands(cfg, Namespace(step=step, limit=a.limit, **choice))
    print(f"\n######## step {step}: {len(cmds)} commands", flush=True)
    if a.dry_run:
        print("\n".join(cmds))
        return
    # every step uses all GPUs (training queues on cached features; 256 GB RAM hosts 2 processes), except step 8:
    # plots.py and maps.py read the tables evaluate.py writes, so they must run after it, one at a time
    gpus = a.gpus[:1] if step == 8 else a.gpus
    free = queue.Queue()
    for g in gpus:
        free.put(g)
    failed = []

    def one(cmd):
        g = free.get()
        try:
            env = dict(os.environ, CUDA_VISIBLE_DEVICES=str(g)) if g is not None else None
            print(f"[gpu {g}] {cmd}", flush=True)
            if sweep.execute(cmd, env).returncode:
                failed.append(cmd)
                print(f"  -> failed: {cmd}", flush=True)
        finally:
            free.put(g)

    with ThreadPoolExecutor(len(gpus)) as ex:
        list(ex.map(one, cmds))
    print(f"######## step {step} done: {len(cmds) - len(failed)} ok, {len(failed)} failed", flush=True)
    for c in failed:
        print(f"   failed: {c}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--start", type=int, default=1, help="first step to run (1-8)")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--gpus", help="comma-separated GPU ids for step 1 (default: all visible)")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--clean", action="store_true", help="never choose a flagged (contaminated) run")
    a = ap.parse_args()
    cfg = load_cfg()
    if a.limit:
        cfg["out"] = cfg["out"] / "smoke"
    if a.gpus:
        a.gpus = [int(g) for g in a.gpus.split(",")]
    else:
        import torch
        a.gpus = list(range(torch.cuda.device_count())) or [None]
    c = {"set": "generic", "fusion": "concat", "head": "mlp", "loss": "ce"}
    out = cfg["out"] / "results"
    out.mkdir(parents=True, exist_ok=True)

    def choose(what):
        rules = {"set": (lambda m: m.get("set") in cfg["sets"] and m.get("fusion") in ("concat", "gated")
                         and m.get("head") == "mlp" and m.get("loss") == "ce", "encoder set"),
                 "fusion": (lambda m: m.get("set") == c["set"] and m.get("head") == "mlp" and m.get("loss") == "ce",
                            "fusion"),
                 "head_loss": (lambda m: m.get("set") == c["set"] and m.get("fusion") == c["fusion"], "head and loss")}
        try:
            m = best(cfg, *rules[what], clean=a.clean)
        except SystemExit as e:
            if not a.dry_run:
                raise
            print(f"(dry run: {e}; using {c})")
            return
        c.update({"head": m["head"], "loss": m["loss"]} if what == "head_loss" else {what: m[what]})
        (out / ("phase1_choices_clean.json" if a.clean else "phase1_choices.json")).write_text(json.dumps(c, indent=2), encoding="utf-8")

    need = {4: ["set"], 5: ["set", "fusion"], 6: ["set", "fusion", "head_loss"]}
    chosen = set()
    for step in range(a.start, 9):
        for what in need.get(step, []):                  # made after the step that produces its candidates
            if what not in chosen:
                choose(what)
                chosen.add(what)
        run_step(cfg, a, step, c)
    print(f"\nPhase 1 finished. Choices: {c}\nReport: {out / 'report.md'}\nLogs: {Path(cfg['out_dir']) / 'logs'}")


if __name__ == "__main__":
    main()
