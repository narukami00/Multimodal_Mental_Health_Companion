"""Phase 3 as commands, in order. Prints them (default) or runs them (--go); --all runs steps 1-6.

  python sweep3.py --step 1   (re)build the late fusions (frozen, fine-tuned, fine-tuned + context text), each with a
                              temperature fitted on val, then lock the baseline (results/phase3/baseline.md)
  python sweep3.py --step 2   shortcut probes: corpus / speaker / emotion from frozen features and trained embeddings
  python sweep3.py --step 3   modality swaps and disagreement on the late fusions
  python sweep3.py --step 4   calibration, abstention and conformal coverage under shift
  python sweep3.py --step 5   one report: results/phase3/phase3.md
  python sweep3.py --step 6   reliability-gate pilot (per-clip modality weights vs fixed), then the report again
  python sweep3.py --all      steps 1-6

Everything runs on the CPU from saved predictions and features; no GPU is used. Each step continues after a failure
and the summary line says how many commands failed."""
import argparse
import os
import sys

from common3 import HERE, P3, UPD
from sweep import execute, q                                   # Phase 1 (on sys.path via common3)


def commands(step):
    py = q(sys.executable)
    me = lambda s: f"{py} {q(HERE / s)}"
    if step == 1:
        fuse = [f"{py} {q(UPD / 'late_fuse.py')} --runs {' '.join(f['runs'])} --name {f['name']}" for f in P3["fusions"]]
        return fuse + [me("lock_baseline.py")]
    if step == 6:
        return [me("gate.py"), me("report3.py")]
    return [me({2: "probes.py", 3: "swaps.py", 4: "calibration.py", 5: "report3.py"}[step])]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--step", type=int, choices=range(1, 7))
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--go", action="store_true")
    a = ap.parse_args()
    if a.step is None and not a.all:
        ap.error("give --step N or --all")
    os.environ["CUDA_DEVICE_ORDER"] = "PCI_BUS_ID"              # nothing here needs a GPU; if anything did, GPU 1 only
    os.environ["CUDA_VISIBLE_DEVICES"] = str(P3.get("gpu", 1))
    for step in (range(1, 7) if a.all else [a.step]):
        print(f"\n######## phase 3 step {step}", flush=True)
        failed = 0
        for cmd in commands(step):
            print(cmd, flush=True)
            if not (a.go or a.all):
                continue
            r = execute(cmd)
            if r.returncode:
                failed += 1
                print(f"  -> failed with code {r.returncode}; continuing", flush=True)
        print(f"######## phase 3 step {step} done ({failed} failed)", flush=True)


if __name__ == "__main__":
    main()
