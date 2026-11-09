"""Tables and figures for the extras, each next to its Phase 1 twin. Reads Phase 1's results (run Phase 1's
evaluate.py first: it scores every prediction file, the extras' too).

  python report_extras.py          -> out_dir/results/extras.md, out_dir/figures/extras/*.png

Sections (each only if its runs exist):
  fine-tuned vs frozen (paired over folds x seeds, Wilcoxon), late fusion, dialogue context (@ctxN vs @ctx0 vs plain),
  Whisper transcripts (trained on ASR; trained on gold and tested on ASR; WER), noise and occlusion (test variants),
  MELD active-speaker faces (external variant asd), MAE-DFER next to the other video encoders.
Differences are test macro-F1 unless stated; "paired" = the same seed and fold in both runs."""
import argparse
import re

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402

from common import load  # noqa: E402
import preds_io  # noqa: E402  (Phase 1)

NOISE = re.compile(r"^(white|babble)_snr(-?\d+)$")


def md(df, title, note=""):
    if df is None or df.empty:
        return ""
    head = "| " + " | ".join(map(str, df.columns)) + " |\n|" + "---|" * len(df.columns) + "\n"
    body = "".join("| " + " | ".join("" if (isinstance(v, float) and np.isnan(v)) else (f"{v:.3f}" if isinstance(v, float) else str(v))
                                     for v in r) + " |\n" for r in df.itertuples(index=False))
    return f"### {title}\n\n" + (note + "\n\n" if note else "") + head + body + "\n"


class R:
    def __init__(self, cfg):
        res = cfg["out"] / "results"
        if not (res / "summary.csv").exists():
            raise SystemExit("run Phase 1's evaluate.py first (it scores the extras' predictions too)")
        self.S = pd.read_csv(res / "summary.csv", keep_default_na=False)
        self.S["mean"] = pd.to_numeric(self.S["mean"], errors="coerce")
        self.S["std"] = pd.to_numeric(self.S["std"], errors="coerce")
        L = pd.read_csv(res / "metrics_long.csv", keep_default_na=False, low_memory=False)
        L["value"] = pd.to_numeric(L["value"], errors="coerce")
        self.L = L
        self.runs = preds_io.runs(cfg)
        self.meta = {r: preds_io.meta(cfg, r) for r in self.runs}

    def val(self, run, metric="f1_macro", split="test", variant="", corpus="all"):
        x = self.S[(self.S["run"] == run) & (self.S["split"] == split) & (self.S["variant"] == variant)
                   & (self.S["corpus"] == corpus) & (self.S["metric"] == metric)]
        return (float(x["mean"].iloc[0]), float(x["std"].iloc[0])) if len(x) else (np.nan, np.nan)

    def fmt(self, run, **k):
        m, s = self.val(run, **k)
        return "" if np.isnan(m) else (f"{m:.3f}" if np.isnan(s) else f"{m:.3f} ± {s:.3f}")

    def paired(self, a, b, metric="f1_macro", split="test", va="", vb="", corpus="all"):
        """-> mean difference a - b over shared (seed, fold), its std, n, Wilcoxon p."""
        def per(run, v):
            x = self.L[(self.L["run"] == run) & (self.L["split"] == split) & (self.L["variant"] == v)
                       & (self.L["corpus"] == corpus) & (self.L["metric"] == metric)]
            return x.groupby(["seed", "fold"])["value"].mean()
        d = (per(a, va) - per(b, vb)).dropna()
        p = np.nan
        if len(d) >= 5 and (d != 0).any():
            from scipy.stats import wilcoxon
            p = float(wilcoxon(d).pvalue)
        return (float(d.mean()) if len(d) else np.nan), (float(d.std()) if len(d) > 1 else np.nan), len(d), p

    def twin(self, run, swap):
        """The run with the same setup but encoders changed by swap {modality: encoder or None}."""
        m = self.meta[run]
        want = dict(m["encoders"]) | swap
        want = {k: v for k, v in want.items() if v}
        keys = ("kind", "fusion", "head", "loss", "loco", "train_frac", "extra")
        for r, o in self.meta.items():
            if r != run and o.get("encoders") == want and all(o.get(k) == m.get(k) for k in keys):
                return r
        return None


def delta_row(R_, a, b, label, **k):
    d, s, n, p = R_.paired(a, b, **k)
    return {"comparison": label, "run": a, "twin": b, "run F1": R_.fmt(a), "twin F1": R_.fmt(b),
            "Δ macro-F1 (paired)": "" if np.isnan(d) else f"{d:+.3f} ± {s:.3f}" if not np.isnan(s) else f"{d:+.3f}",
            "pairs": n, "Wilcoxon p": "" if np.isnan(p) else f"{p:.3g}"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--smoke", action="store_true")
    a = ap.parse_args()
    cfg = load(1 if a.smoke else 0)
    R_ = R(cfg)
    figs = cfg["out"] / "figures" / "extras"
    figs.mkdir(parents=True, exist_ok=True)
    out = ["# Extras (after the first run)", "", "Test results, mean ± std over folds x seeds; Δ = paired over the same "
           "seed and fold. Choose on validation, report test.", ""]

    # 1. fine-tuning
    rows = []
    for r, m in R_.meta.items():
        if m.get("extra") == "finetune" and m.get("frozen_baseline") in R_.meta:
            rows.append(delta_row(R_, r, m["frozen_baseline"], f"fine-tuned vs frozen {m['encoders'][m['modalities'][0]]}"))
            rows[-1]["MELD weighted-F1 (ft / frozen)"] = (f"{R_.fmt(r, metric='f1_weighted', split='external')} / "
                                                          f"{R_.fmt(m['frozen_baseline'], metric='f1_weighted', split='external')}")
    out.append(md(pd.DataFrame(rows), "1. Fine-tuning the winners",
                  "Same head, loss, folds and clips as the frozen run; only the encoder is trained."))

    # late fusion
    rows = []
    for r, m in R_.meta.items():
        if m.get("extra") == "late_fuse":
            w = pd.DataFrame(m.get("weights", {})).T.mean()
            rows.append({"run": r, "test macro-F1": R_.fmt(r), "UAR": R_.fmt(r, metric="uar"),
                         "MELD weighted-F1": R_.fmt(r, metric="f1_weighted", split="external"),
                         "mean weights": ", ".join(f"{k.split('-')[1]} {v:.2f}" for k, v in w.items())})
    out.append(md(pd.DataFrame(rows), "Late fusion of unimodal runs (fine-tuned and frozen)"))

    # 2. context
    rows = []
    for r, m in R_.meta.items():
        t = m.get("encoders", {}).get("text") or ""
        mm = re.match(r"^(.+)@ctx(\d+)$", t)
        if mm and mm.group(2) != "0":
            for tw in (R_.twin(r, {"text": f"{mm.group(1)}@ctx0"}), R_.twin(r, {"text": mm.group(1)})):
                if tw:
                    row = delta_row(R_, r, tw, f"{mm.group(2)} turns of context")
                    for c in ("iemocap", "meld"):
                        row[f"{c} F1 (run / twin)"] = f"{R_.fmt(r, corpus=c)} / {R_.fmt(tw, corpus=c)}"
                    row["MELD weighted-F1 (run / twin)"] = (f"{R_.fmt(r, metric='f1_weighted', split='external')} / "
                                                            f"{R_.fmt(tw, metric='f1_weighted', split='external')}")
                    rows.append(row)
    out.append(md(pd.DataFrame(rows), "2. Dialogue context",
                  "Twin @ctx0 = same pooling without previous turns (the fair baseline); the plain twin is Phase 1's text. "
                  "Only IEMOCAP and MELD have dialogues, so look at their columns."))

    # 3. ASR
    rows = []
    for r, m in R_.meta.items():
        for mod, e in m.get("encoders", {}).items():
            if e.endswith("@asr") and (tw := R_.twin(r, {mod: e[:-4]})):
                rows.append(delta_row(R_, r, tw, "trained and tested on Whisper text vs gold"))
        for v, info in m.get("swap_variants", {}).items():
            if info.get("features", "").endswith("@asr") and info.get("split") == "test":
                d, s, n, p = R_.paired(r, r, va=v, vb="")
                rows.append({"comparison": "trained on gold, tested on Whisper text", "run": f"{r} [{v}]", "twin": r,
                             "run F1": R_.fmt(r, variant=v), "twin F1": R_.fmt(r), "Δ macro-F1 (paired)": f"{d:+.3f}",
                             "pairs": n, "Wilcoxon p": "" if np.isnan(p) else f"{p:.3g}"})
    wer = cfg["out"] / "asr" / "wer.csv"
    note = ""
    if wer.exists():
        W = pd.read_csv(wer)
        note = "Word error rate of the transcripts: " + ", ".join(f"{c} {w:.1%}" for c, w in zip(W["corpus"], W["wer"]))
    out.append(md(pd.DataFrame(rows), "3. Whisper transcripts instead of gold text", note))

    # 4. noise and occlusion
    V = R_.S[(R_.S["split"] == "test") & (R_.S["corpus"] == "all") & (R_.S["metric"] == "f1_macro")]
    cond = sorted({v for v in V["variant"] if NOISE.match(v) or v.startswith("occl_")},
                  key=lambda v: (v.split("_")[0], -int(NOISE.match(v).group(2)) if NOISE.match(v) else 0))
    runs = sorted({r for r in V[V["variant"].isin(cond)]["run"]})
    if runs:
        T = pd.DataFrame([{"run": r, "clean": R_.fmt(r)} | {v: R_.fmt(r, variant=v) for v in cond} for r in runs])
        out.append(md(T, "4. Noise and face occlusion (trained clean, tested perturbed)",
                      "white / babble noise at the SNR in dB; occl_upper = eyes covered, occl_lower = mouth, occl_random = "
                      "a random square. Faces are detected on the clean frame, so only the encoder sees the occluder."))
        for r in runs:
            fig, axes = plt.subplots(1, 2, figsize=(10, 3.8))
            clean = R_.val(r)[0]
            for kind in ("white", "babble"):
                pts = sorted((int(NOISE.match(v).group(2)), *R_.val(r, variant=v)) for v in cond if v.startswith(kind + "_"))
                if pts:
                    x, y, s = map(np.array, zip(*pts))
                    axes[0].errorbar(x, y, yerr=np.nan_to_num(s), marker="o", capsize=3, label=kind)
            if not np.isnan(clean):
                axes[0].axhline(clean, color="gray", ls="--", label="clean")
            axes[0].set_xlabel("SNR (dB)")
            axes[0].set_ylabel("test macro-F1")
            axes[0].invert_xaxis()
            axes[0].legend(fontsize=8)
            axes[0].set_title("audio noise", fontsize=9)
            occ = [v for v in cond if v.startswith("occl_")]
            if occ:
                vals = [R_.val(r, variant=v) for v in occ]
                axes[1].bar(["clean"] + [v[5:] for v in occ], [clean] + [m for m, _ in vals],
                            yerr=[0] + [np.nan_to_num(s) for _, s in vals], color=["gray"] + ["#C44E52"] * len(occ), capsize=3)
            axes[1].set_title("face occlusion", fontsize=9)
            fig.suptitle(r, fontsize=9)
            fig.tight_layout()
            fig.savefig(figs / f"noise_occlusion_{r}.png", dpi=150)
            plt.close(fig)

    # 5. MAE-DFER and the other video encoders
    vid = [r for r, m in R_.meta.items() if m.get("kind") == "unimodal" and m.get("modalities") == ["video"]
           and not m.get("loco") and m.get("train_frac", 1) == 1]
    if any(R_.meta[r]["encoders"]["video"].startswith("maedfer_b") for r in vid):
        vid.sort(key=lambda r: -R_.val(r)[0] if not np.isnan(R_.val(r)[0]) else 0)
        T = pd.DataFrame([{"run": r, "encoder": R_.meta[r]["encoders"]["video"], "test macro-F1": R_.fmt(r),
                           "UAR": R_.fmt(r, metric="uar"), "val macro-F1": R_.fmt(r, split="val")} for r in vid])
        out.append(md(T, "5. MAE-DFER next to the other video encoders (unimodal, best first)"))
    rows = []
    for r, m in R_.meta.items():
        v = m.get("encoders", {}).get("video") or ""
        for other in dict.fromkeys([cfg["up"]["winners"]["video"], "marlin_b"]):
            if v.startswith("maedfer_b") and m.get("kind") == "fusion" and (tw := R_.twin(r, {"video": other})):
                rows.append(delta_row(R_, r, tw, f"fusion with MAE-DFER vs with {other}"))
    out.append(md(pd.DataFrame(rows), "MAE-DFER inside the fusion"))

    # 6. active speaker
    rows = []
    E = R_.S[(R_.S["split"] == "external") & (R_.S["variant"] == "asd")]
    for r in sorted(set(E["run"])):
        rows.append({"run": r, "MELD weighted-F1, largest face": R_.fmt(r, metric="f1_weighted", split="external"),
                     "MELD weighted-F1, active speaker": R_.fmt(r, metric="f1_weighted", split="external", variant="asd"),
                     "macro-F1 largest / ASD": f"{R_.fmt(r, split='external')} / {R_.fmt(r, split='external', variant='asd')}",
                     "Δ weighted-F1 (paired)": f"{R_.paired(r, r, metric='f1_weighted', split='external', va='asd')[0]:+.3f}"})
    note = ""
    sf = cfg["out"] / "asd" / "summary.csv"
    if sf.exists():
        A = pd.read_csv(sf)
        multi = A[A["n_tracks"] >= 2]
        note = (f"{len(A)} MELD clips: {len(multi)} with two or more face tracks; the chosen speaker differs from the largest "
                f"face in {int(multi['differs_from_largest'].astype(bool).sum())}. Clips with one face are unchanged.")
    out.append(md(pd.DataFrame(rows), "6. MELD with the active speaker's face", note))

    res = cfg["out"] / "results" / "extras.md"
    res.write_text("\n".join(x for x in out if x), encoding="utf-8")
    print(f"-> {res}\n-> {figs}")


if __name__ == "__main__":
    main()
