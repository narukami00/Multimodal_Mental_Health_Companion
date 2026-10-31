"""The experiment plan as commands. Prints them (default) or runs them one by one (--go).
Rerunning a training command retrains that run; to resume, run only the commands you still need.

  python sweep.py --step 1                               extract every encoder in config.yaml
  python sweep.py --step 2                               unimodal: every encoder x heads (linear, mlp, attn), CE,
                                                         plus logistic-regression baselines
  python sweep.py --step 3                               every encoder set x fusion (concat, gated)
  python sweep.py --step 4 --set generic                 all 6 fusion types on one set
  python sweep.py --step 5 --set generic --fusion gated  4 heads x 5 losses (+ focal+sc) on one set and fusion
  python sweep.py --step 6 --set generic --fusion gated  robustness (reuses the finished run's models),
                                                         leave-one-corpus-out, learning curve
  python sweep.py --step 7                               MELD once, for every finished run
  python sweep.py --step 8                               evaluate, statistics, plots, maps
add --go to run them; add --limit 5 to pass the smoke-test flag to every command."""
import argparse
import os
import shlex
import subprocess
import sys

from data import load_cfg, table

HEADS = ["linear", "mlp", "attn", "cosine"]
LOSSES = ["ls", "wce", "focal", "la", "focal+sc"]
FUSIONS = ["concat", "late", "gated", "lmf", "transformer", "moe"]
WIN = os.name == "nt"


def q(s):
    """Quote one argument for this OS's command line (Windows: double quotes only when needed; shlex would mangle
    backslashes)."""
    return subprocess.list2cmdline([str(s)]) if WIN else shlex.quote(str(s))


def execute(cmd, env=None):
    return subprocess.run(cmd if WIN else shlex.split(cmd), env=env)


def commands(cfg, a):
    py = q(sys.executable)
    lim = f" --limit {a.limit}" if a.limit else ""
    c = []
    if a.step == 1:
        c += [f"{py} extract.py --encoder {e}{lim}" for es in cfg["encoders"].values() for e in es]
    if a.step == 2:
        for mod, es in cfg["encoders"].items():
            for e in es:
                c += [f"{py} train.py --modality {mod} --encoder {e} --head {h} --loss ce{lim}" for h in ("linear", "mlp", "attn")]
                c.append(f"{py} baselines.py --modality {mod} --encoder {e} --model logreg{lim}")
    if a.step == 3:
        for s in cfg["sets"]:
            c += [f"{py} train.py --set {s} --fusion {f} --head mlp --loss ce{lim}" for f in ("concat", "gated")]
    if a.step == 4:
        c += [f"{py} train.py --set {a.set} --fusion {f} --head mlp --loss ce{lim}" for f in FUSIONS]
    if a.step == 5:
        c += [f"{py} train.py --set {a.set} --fusion {a.fusion} --head {h} --loss {l}{lim}" for h in HEADS for l in LOSSES]
    if a.step == 6:
        base = f"{py} train.py --set {a.set} --fusion {a.fusion} --head {a.head} --loss {a.loss}"
        c.append(base + " --robust" + lim)
        corpora = sorted(set(table(cfg).query("split != 'external'")["corpus"]))
        c += [f"{base} --loco {k}{lim}" for k in corpora]
        c += [f"{base} --train-frac {f}{lim}" for f in (0.1, 0.25, 0.5)]
    if a.step == 7:
        import preds_io
        for r in preds_io.runs(cfg):
            m = preds_io.meta(cfg, r)
            if m.get("loco") or m.get("train_frac", 1) < 1:
                continue
            if m["kind"] == "baseline":
                arg = (f"--modality {m['modalities'][0]} --encoder {m['encoders'][m['modalities'][0]]}"
                       if len(m["modalities"]) == 1 else f"--set {m['set']}")
                c.append(f"{py} baselines.py {arg} --model {m['head']} --meld{lim}")
            else:
                c.append(f"{py} train.py --name {r} " + (
                    f"--modality {m['modalities'][0]} --encoder {m['encoders'][m['modalities'][0]]}" if m["kind"] == "unimodal"
                    else (f"--set {m['set']}" if m.get("set") else " ".join(f"--{k} {v}" for k, v in m["encoders"].items()))
                    + f" --fusion {m['fusion']}")
                    + f" --head {m['head']} --loss {q(m['loss'])} --meld{lim}")
    if a.step == 8:
        sm = " --smoke" if a.limit else ""
        c += [f"{py} evaluate.py{sm}", f"{py} plots.py all{sm}", f"{py} maps.py layers{sm}"]
    return c


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--step", type=int, required=True)
    ap.add_argument("--set", default="generic")
    ap.add_argument("--fusion", default="concat")
    ap.add_argument("--head", default="mlp")
    ap.add_argument("--loss", default="ce")
    ap.add_argument("--go", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load_cfg()
    if a.limit:
        cfg["out"] = cfg["out"] / "smoke"
    for cmd in commands(cfg, a):
        print(cmd, flush=True)
        if a.go:
            r = execute(cmd)
            if r.returncode:
                print(f"  -> failed with code {r.returncode}; continuing", flush=True)


if __name__ == "__main__":
    main()
