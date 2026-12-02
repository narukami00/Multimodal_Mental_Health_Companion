"""The extras as commands, in order, for the winners in upgrades.yaml. Prints them (default) or runs them (--go).

  python sweep_plus.py --step 0     class imbalance on the winning fusion: CE, CE + oversampling, class-balanced focal,
                                    SMOTE on pooled features, per-class F1 table (results/imbalance.md)
  python sweep_plus.py --step 1     fine-tune the winning encoder of each modality, then late-fuse (fine-tuned and frozen)
  python sweep_plus.py --step 2     dialogue context: features @ctx0 / @ctx<N>, unimodal + fusion runs
  python sweep_plus.py --step 3     Whisper transcripts: asr.py, features @asr, runs trained on ASR, gold->ASR test
  python sweep_plus.py --step 4     noise and occlusion: perturbed test features, re-predict the winning runs
  python sweep_plus.py --step 5     saliency maps for the winning audio and text runs
  python sweep_plus.py --step 6     MAE-DFER: features, unimodal heads, fusion with it
  python sweep_plus.py --step 7     MELD active-speaker faces: asd.py, features @asd, re-predict MELD
  python sweep_plus.py --step 8     MELD once for the new runs, then Phase 1's evaluate / plots and report_extras.py
  python sweep_plus.py --all        steps 0-8 in order (implies --go)
add --go to run; --limit 5 passes the smoke-test flag on; --turns N sets the context length (default 3).
Phase 1's own commands (train.py, evaluate.py, plots.py) are called from its folder (upgrades.yaml phase1_dir)."""
import argparse
import os
import sys
from pathlib import Path

from common import HERE, UP, load                          # first: puts Phase 1's folder on sys.path
import preds_io                                              # Phase 1
from sweep import execute, q                                 # Phase 1: OS-aware quoting and running


def commands(cfg, a):
    w = UP["winners"]
    py = q(sys.executable)
    p1 = lambda s: f"{py} {q(Path(UP['phase1_dir']) / s)}"
    me = lambda s: f"{py} {q(HERE / s)}"
    lim = f" --limit {a.limit}" if a.limit else ""
    hl = f"--head {w['head']} --loss {q(w['loss'])}"
    A, V, T, F = w["audio"], w["video"], w["text"], w["fusion"]
    uni = lambda m, e: f"uni-{m}-{e}-{w['head']}-{w['loss']}".replace("+", "_")
    fhl = f"--head {w.get('fusion_head', w['head'])} --loss {q(w.get('fusion_loss', w['loss']))}"   # the winning fusion's
    fus = lambda a_, v_, t_: f"{p1('train.py')} --audio {a_} --video {v_} --text {t_} --fusion {F} {fhl}{lim}"
    c = []
    if a.step == 0:
        c += [f"{me('imbalance.py')} --train {t}{lim}" for t in ("ce", "ros", "cbfocal")]
        c += [f"{me('imbalance.py')} --smote{lim}", f"{me('imbalance.py')} --report{lim}"]
    if a.step == 1:
        c += [f"{me('finetune.py')} --modality {m} --encoder {e} {hl}{lim}" for m, e in (("audio", A), ("video", V), ("text", T))]
        ft = [f"ft-{m}-{e}-{w['head']}-{w['loss']}".replace("+", "_") for m, e in (("audio", A), ("video", V), ("text", T))]
        c.append(f"{me('late_fuse.py')} --runs {' '.join(ft)} --name late-ft-{A}_{V}_{T}{lim}")
        c.append(f"{me('late_fuse.py')} --runs {uni('audio', A)} {uni('video', V)} {uni('text', T)} --name late-frozen-{A}_{V}_{T}{lim}")
    if a.step == 2:
        n = a.turns
        c.append(f"{me('context.py')} --turns {n}")
        c.append(f"{me('extract_plus.py')} --encoder {T}@ctx0 {T}@ctx{n}{lim}")
        c += [f"{p1('train.py')} --modality text --encoder {T}@ctx{k} {hl}{lim}" for k in (0, n)]
        c += [fus(A, V, f"{T}@ctx{k}") for k in (0, n)]
    if a.step == 3:
        c.append(f"{me('asr.py')}{lim}")
        c.append(f"{me('extract_plus.py')} --encoder {T}@asr{lim}")
        c.append(f"{p1('train.py')} --modality text --encoder {T}@asr {hl}{lim}")
        c.append(fus(A, V, f"{T}@asr"))
        c += [f"{me('swap_eval.py')} --run {r} --swap text={T}@asr --variant asr{lim}" for r in (uni("text", T), w["fusion_run"])]
    if a.step == 4:
        c.append(f"{me('extract_plus.py')} --perturb{lim}")
        c += [f"{me('swap_eval.py')} --run {r} --perturb{lim}" for r in (w["fusion_run"], uni("audio", A), uni("video", V))]
    if a.step == 5:
        c += [f"{me('saliency.py')} --run {uni(m, e)}{lim}" for m, e in (("text", T), ("audio", A))]
    if a.step == 6:
        c.append(f"{me('extract_plus.py')} --encoder maedfer_b{lim}")
        c += [f"{p1('train.py')} --modality video --encoder maedfer_b --head {h} --loss ce{lim}" for h in ("linear", "mlp", "attn")]
        c.append(f"{p1('train.py')} --modality video --encoder maedfer_b {hl}{lim}")
        c.append(fus(A, "maedfer_b", T))
    if a.step == 7:
        c.append(f"{me('asd.py')} --show 20{lim}")
        c.append(f"{me('extract_plus.py')} --encoder {V}@asd{lim}")
        c += [f"{me('swap_eval.py')} --run {r} --swap video={V}@asd --split external --variant asd{lim}"
              for r in (w["fusion_run"], uni("video", V))]
    if a.step == 8:
        for r in preds_io.runs(cfg):
            m = preds_io.meta(cfg, r)
            if m.get("extra") == "finetune":
                e = m["encoders"][m["modalities"][0]]
                c.append(f"{me('finetune.py')} --modality {m['modalities'][0]} --encoder {e} --head {m['head']} "
                         f"--loss {q(m['loss'])} --meld{lim}")
            elif not m.get("extra") and m["kind"] in ("unimodal", "fusion") and not m.get("loco") \
                    and m.get("train_frac", 1) == 1 and any("@" in e or e.startswith("maedfer") for e in m["encoders"].values()):
                arg = (f"--modality {m['modalities'][0]} --encoder {m['encoders'][m['modalities'][0]]}" if m["kind"] == "unimodal"
                       else " ".join(f"--{k} {v}" for k, v in m["encoders"].items()) + f" --fusion {m['fusion']}")
                c.append(f"{p1('train.py')} --name {r} {arg} --head {m['head']} --loss {q(m['loss'])} --meld{lim}")
        c += [x for x in commands(cfg, argparse.Namespace(**(vars(a) | {"step": 1}))) if "late_fuse.py" in x]   # + MELD
        sm = " --smoke" if a.limit else ""
        c += [f"{p1('evaluate.py')}{sm}", f"{p1('plots.py')} all{sm}", f"{me('report_extras.py')}{sm}"]
    return c


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--step", type=int)
    ap.add_argument("--all", action="store_true", help="steps 0-8 in order")
    ap.add_argument("--turns", type=int, default=3)
    ap.add_argument("--go", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    if a.step is None and not a.all:
        ap.error("give --step N or --all")
    if UP.get("gpu") is not None:                            # every command (they inherit the environment) on one GPU
        os.environ["CUDA_VISIBLE_DEVICES"] = str(UP["gpu"])
    cfg = load(a.limit)
    for step in (range(9) if a.all else [a.step]):
        print(f"\n######## step {step}", flush=True)
        failed = 0
        for cmd in commands(cfg, argparse.Namespace(**(vars(a) | {"step": step}))):   # step 8 lists runs made by 0-7
            print(cmd, flush=True)
            if not (a.go or a.all):
                continue
            r = execute(cmd)
            if r.returncode:
                failed += 1
                print(f"  -> failed with code {r.returncode}; continuing", flush=True)
        print(f"######## step {step} done ({failed} failed)", flush=True)
    return


if __name__ == "__main__":
    main()
