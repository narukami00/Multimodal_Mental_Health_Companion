"""ONE-SHOT MELD standby-test evaluation of the frozen demo model (see docs/PREREG_meld_run.md, written before this ran).
Frozen artefacts: probe_cache/service/{heads_s0-4.pt, temps.json, ref_stats.npz}.  Only MELD official-test rows are scored; nothing is
fitted on MELD (the secondary 'own_stats' normalisation uses label-free feature mean/sd of the same test rows).
Features: audio WavLM-large{12,16,19}+Whisper-small{7,9,12} mean+std (10752), text EmbeddingGemma{16,18,21} (3072), face 1400 (face_v2/full).
Output: probe_cache/service/meld_eval.json + stdout tables.   Run (venv): emb/Scripts/python eval_meld.py
"""
import json
import os
import time
from pathlib import Path

import numpy as np
import torch

from bench_common import CACHE
from fusion3 import face_matrix
from fusion_data import load_model, manifest
from fusion_train import BANDS
from va_head import NetVA

# SOLACE_EVAL_SERVICE: another frozen artefact folder in the same layout (e.g. emotion_server/artifacts for emotion-v1,
# whose ref_stats.npz holds the global training reference under the <enc>_mosei_* keys, i.e. exactly what is served).
SERVICE = Path(os.environ["SOLACE_EVAL_SERVICE"]) if os.environ.get("SOLACE_EVAL_SERVICE") else CACHE / "service"
CLASSES7 = ["neutral", "happy", "sad", "angry", "fear", "disgust", "surprise"]
SENT = {"negative": 0, "neutral": 1, "positive": 2}
PATTERNS = ["A", "T", "V", "AT", "AV", "TV", "ATV"]
dev = "cuda" if torch.cuda.is_available() else "cpu"


def features():
    mw, XW = load_model("wavlm-large", ["meld"], BANDS["wavlm-large"])
    ms, XS = load_model("whisper-small", ["meld"], BANDS["whisper-small"])
    mt, XT = load_model("egemma-text", ["meld"], BANDS["egemma-text"])
    assert (mw.sample_id.values == ms.sample_id.values).all() and (mw.sample_id.values == mt.sample_id.values).all()
    man = manifest().set_index("sample_id").loc[mw.sample_id]
    raw = [json.loads(s) for s in man.meta_raw]
    keep = np.array([r.get("meld_split") == "test" for r in raw]) & (man.role.values != "excluded")
    meta = mw[keep].reset_index(drop=True)
    meta["dialogue_id"] = [r["dialogue_id"] for r, k in zip(raw, keep) if k]
    meta["sentiment"] = [SENT.get(r.get("sentiment"), -1) for r, k in zip(raw, keep) if k]
    A = np.concatenate([XW.reshape(len(XW), -1), XS.reshape(len(XS), -1)], 1)[keep]
    T = XT.reshape(len(XT), -1)[keep]
    has_text = (man.text.str.strip().str.len().values > 0)[keep]
    V, hV = face_matrix(meta)
    return meta, A, T, V, hV, has_text


def normalise(A, T, V, mode):
    S = np.load(SERVICE / "ref_stats.npz")
    if mode == "ref_mosei":
        mu = {"A": np.concatenate([S["wavlm_mosei_mu"], S["whisper_mosei_mu"]]), "T": S["text_mosei_mu"], "V": S["face_mosei_mu"]}
        sd = {"A": np.concatenate([S["wavlm_mosei_sd"], S["whisper_mosei_sd"]]), "T": S["text_mosei_sd"], "V": S["face_mosei_sd"]}
    else:  # label-free own statistics of the scored rows
        mu = {k: np.nanmean(x, 0) for k, x in zip("ATV", (A, T, V))}
        sd = {k: np.nanstd(x, 0) + 1e-5 for k, x in zip("ATV", (A, T, V))}
    return [np.nan_to_num((x - mu[k]) / sd[k]).astype(np.float32) for k, x in zip("ATV", (A, T, V))]


@torch.no_grad()
def predict(X, H):
    nets, temps = [], json.loads((SERVICE / "temps.json").read_text())
    for s in range(5):
        ck = torch.load(SERVICE / f"heads_s{s}.pt", map_location="cpu")
        n = NetVA(ck["dims"])
        n.load_state_dict(ck["state"])
        nets.append(n.to(dev).eval())
    Xt = [torch.tensor(x) for x in X]
    out = {}
    for p in PATTERNS:
        ms = [torch.tensor(((m in p) & h).astype(np.float32)) for m, h in zip("ATV", H)]
        res = {}
        for j, h in enumerate(("l7", "lv", "la")):
            Ls = []
            for n in nets:
                parts = [n([x[i:i + 512].to(dev) for x in Xt], [m[i:i + 512].to(dev) for m in ms])[j].cpu()
                         for i in range(0, len(Xt[0]), 512)]
                Ls.append(torch.cat(parts))
            res[h] = torch.softmax(torch.stack(Ls).mean(0) / temps[p][h], -1).numpy()
        out[p] = res
    return out


def macro_f1(y, p, k):
    f = []
    for c in range(k):
        if not (y == c).any():
            continue
        tp = ((y == c) & (p == c)).sum()
        f.append(2 * tp / ((y == c).sum() + (p == c).sum()))
    return float(np.mean(f))


def ece(P, y, bins=15):
    conf, pred = P.max(1), P.argmax(1)
    e = 0.0
    for lo in np.linspace(0, 1, bins, endpoint=False):
        m = (conf > lo) & (conf <= lo + 1 / bins)
        if m.any():
            e += m.mean() * abs((pred[m] == y[m]).mean() - conf[m].mean())
    return float(e)


def resamples(groups, n=1000, seed=0):
    """cluster-bootstrap index sets (clusters = dialogues); same resamples reused for every pattern => paired."""
    rng = np.random.default_rng(seed)
    ug = np.unique(groups)
    idx = [np.where(groups == g)[0] for g in ug]
    return [np.concatenate([idx[i] for i in rng.integers(0, len(ug), len(ug))]) for _ in range(n)]


def ci(v):
    return [float(np.percentile(v, 2.5)), float(np.percentile(v, 97.5))]


def report(name, meta, P, H):
    all3 = H[0] & H[1] & H[2]
    m3 = meta[all3].reset_index(drop=True)
    y7 = np.array([CLASSES7.index(c) for c in m3.emo_label])
    ys = m3.sentiment.values
    R = resamples(m3.dialogue_id.values)
    res = {}
    print(f"\n=== normalisation: {name}   test clips={len(meta)}  A={H[0].sum()} T={H[1].sum()} V={H[2].sum()}  paired set (all 3)={all3.sum()}")
    print(f"majority-class accuracy on paired set {np.bincount(y7).max() / len(y7):.3f}")
    print("pattern  F1-7 [95% CI]         acc    ECE7  | valence acc  F1-3 [95% CI]")
    boots = {}
    for p in PATTERNS:
        p7, pv = P[p]["l7"][all3].argmax(1), P[p]["lv"][all3].argmax(1)
        b = np.array([macro_f1(y7[s], p7[s], 7) for s in R])
        bv = np.array([macro_f1(ys[s], pv[s], 3) for s in R])
        boots[p] = b
        ok = ys >= 0
        res[p] = dict(f1_7=macro_f1(y7, p7, 7), ci7=ci(b), acc7=float((y7 == p7).mean()), ece7=ece(P[p]["l7"][all3], y7),
                      acc_val=float((ys[ok] == pv[ok]).mean()), f1_val=macro_f1(ys[ok], pv[ok], 3), ci_val=ci(bv),
                      recall={c: float((p7[y7 == i] == i).mean()) for i, c in enumerate(CLASSES7) if (y7 == i).any()},
                      pred_share={c: float((p7 == i).mean()) for i, c in enumerate(CLASSES7)})
        r = res[p]
        print(f"{p:5s}   {r['f1_7']:.3f} [{r['ci7'][0]:.3f},{r['ci7'][1]:.3f}]  {r['acc7']:.3f}  {r['ece7']:.3f} |  {r['acc_val']:.3f}      "
              f"{r['f1_val']:.3f} [{r['ci_val'][0]:.3f},{r['ci_val'][1]:.3f}]")
    print("ATV per-class recall:", {k: round(v, 2) for k, v in res["ATV"]["recall"].items()})
    print("ATV prediction share:", {k: round(v, 2) for k, v in res["ATV"]["pred_share"].items()})
    print("paired F1-7 difference, ATV minus pattern (same resamples):")
    for p in PATTERNS[:-1]:
        d = boots["ATV"] - boots[p]
        res[p]["d_vs_ATV"] = [float(d.mean())] + ci(d)
        print(f"  ATV - {p:3s} {d.mean():+.3f} [{np.percentile(d, 2.5):+.3f},{np.percentile(d, 97.5):+.3f}]")
    conf, pred = P["ATV"]["l7"][all3].max(1), P["ATV"]["l7"][all3].argmax(1)
    curve = []
    for q in (1.0, 0.8, 0.6, 0.4, 0.2):
        k = conf >= np.quantile(conf, 1 - q)
        curve.append(dict(coverage=q, f1_7=macro_f1(y7[k], pred[k], 7), acc=float((y7[k] == pred[k]).mean())))
    print("ATV coverage -> (F1-7, acc):", [(c["coverage"], round(c["f1_7"], 3), round(c["acc"], 3)) for c in curve])
    res["coverage_curve_ATV"] = curve
    return res


def main():
    t0 = time.time()
    meta, A, T, V, hV, has_text = features()
    H = [~np.isnan(A).any(1), (~np.isnan(T).any(1)) & has_text, hV]
    print("MELD test rows", len(meta), "present A/T/V", [int(h.sum()) for h in H], round(time.time() - t0), "s", flush=True)
    out = {}
    for mode in ("ref_mosei", "own_stats"):
        out[mode] = report(mode, meta, predict(normalise(A, T, V, mode), H), H)
    dest = Path(os.environ.get("SOLACE_EVAL_OUT", SERVICE / "meld_eval.json"))
    dest.write_text(json.dumps(out, indent=1))
    print("saved meld_eval.json", round(time.time() - t0), "s")


if __name__ == "__main__":
    main()
