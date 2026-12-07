"""Export a trained v1 recipe into the emotion service's artifact format (drop-in for demo model v0).

Inputs:  probe_cache/v1/service/<final>/heads_s*.pt + ref_stats_v1.npz   (train_v1.py --final --name <final>)
         probe_cache/v1/results/<ablation>.json                          (same recipe trained on train only: its
                                                                           val-fitted temperatures and val metrics)
         probe_cache/v1/results/<final>.json                             (test metrics)
Outputs (--out, default the repo's emotion_server/artifacts, which is gitignored):
  heads_s<k>.pt   {"state": NetVA state_dict (natural-domain bias folded in), "dims": [audio, text, face]}
  temps.json      {pattern: {l7, lv, la}}
  ref_stats.npz   v0 key layout (<enc>_mosei_mu/sd): here the GLOBAL training mean/sd, which the service shrinks
                  towards each user's own running mean (UserBaselineTracker), matching --norm speaker training
  model_card.json version, recipe, metrics, file sizes and sha256
and rewrites emotion_server/artifact_manifest.json with the new sizes/hashes (committed; weights are not).
Run (venv): emb/Scripts/python export_v1.py --final v1_final --ablation v1_best --version emotion-v1
"""
import argparse
import hashlib
import json
import shutil
from datetime import date
from pathlib import Path

import numpy as np

from bench_common import CACHE

REPO_EMO = Path(__file__).resolve().parents[2] / "emotion_server"  # this repository
WAVLM_DIM = 3 * 2 * 1024  # 3 WavLM layers x (mean, std) x 1024; the rest of the audio vector is Whisper


def _finite(o):
    """NaN/inf (e.g. a validation F1 that does not exist for a pattern) become null, so the card is strict JSON."""
    if isinstance(o, dict):
        return {k: _finite(v) for k, v in o.items()}
    if isinstance(o, (list, tuple)):
        return [_finite(v) for v in o]
    if isinstance(o, (float, np.floating)):
        return float(o) if np.isfinite(o) else None
    return o


def sha(p):
    with open(p, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--final", required=True)
    ap.add_argument("--ablation", required=True)
    ap.add_argument("--version", default="emotion-v1")
    ap.add_argument("--out", default=str(REPO_EMO / "artifacts"))
    ap.add_argument("--user-baseline", default="on", choices=["on", "off"],
                    help="whether the service should subtract each conversation's running mean (UserBaselineTracker)")
    a = ap.parse_args()
    src = CACHE / "v1" / "service" / a.final
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    heads = sorted(src.glob("heads_s*.pt"))
    assert heads, f"no heads in {src}"
    for h in heads:
        shutil.copy2(h, out / h.name)
    abl = json.loads((CACHE / "v1" / "results" / f"{a.ablation}.json").read_text())
    fin = json.loads((CACHE / "v1" / "results" / f"{a.final}.json").read_text())
    (out / "temps.json").write_text(json.dumps(abl["temps"], indent=1))
    s = np.load(src / "ref_stats_v1.npz")
    np.savez(out / "ref_stats.npz",
             wavlm_mosei_mu=s["A_mu"][:WAVLM_DIM], wavlm_mosei_sd=s["A_sd"][:WAVLM_DIM],
             whisper_mosei_mu=s["A_mu"][WAVLM_DIM:], whisper_mosei_sd=s["A_sd"][WAVLM_DIM:],
             text_mosei_mu=s["T_mu"], text_mosei_sd=s["T_sd"], face_mosei_mu=s["V_mu"], face_mosei_sd=s["V_sd"])
    files = [f"heads_s{k}.pt" for k in range(len(heads))] + ["temps.json", "ref_stats.npz"]
    arts = [{"path": f, "size_bytes": (out / f).stat().st_size, "sha256": sha(out / f)} for f in files]
    cold = CACHE / "v1" / "results" / f"{a.final}_coldstart.json"
    card = dict(version=a.version, built=str(date.today()), recipe=fin["args"], ablation_run=a.ablation,
                user_baseline=a.user_baseline, val_metrics=abl["mean"], test_metrics=fin["mean"],
                test_by_calibration=json.loads(cold.read_text()) if cold.exists() else None, artifacts=arts)
    (out / "model_card.json").write_text(json.dumps(_finite(card), indent=1, default=float, allow_nan=False))
    manifest = {"format_version": 1, "model_version": a.version,
                "note": "Only identifiers/checksums; weights and private datasets are not included. Rebuilt "
                        f"{date.today()} with train_v1.py (recipe in model_card.json next to the weights).",
                "artifacts": arts}
    (REPO_EMO / "artifact_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps({"out": str(out), "artifacts": arts}, indent=1))


if __name__ == "__main__":
    main()
