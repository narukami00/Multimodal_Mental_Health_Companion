"""Train heads / fusion models on cached features, over seeds, and save per-clip predictions.

Unimodal (step 2):   python train.py --modality audio --encoder wavlm_large --head mlp --loss ce
Encoder set (3, 4):  python train.py --set generic --fusion concat --head mlp --loss ce
Custom set:          python train.py --audio wavlm_large --video clip_b16 --text roberta_large --fusion gated
Heads x losses (5):  ... --head cosine --loss focal+sc
Robustness (6):      add --robust (each modality subset removed, shared and imbalanced missing rates, on test)
Cross-corpus:        add --loco cremad   (train without that corpus, test on all of it)
Learning curve:      add --train-frac 0.25
Cross-validation:    with split.mode = cv (default) every command trains all 5 speaker-grouped folds;
                     --fold k runs only fold k (e.g. to spread the folds over several sessions)
MELD, once, at the end:  rerun the same command with --meld (loads the saved models, predicts the held-out set)
Smoke test:          add --limit 5 (2 seeds, 3 epochs, out_dir/smoke)

Saves out_dir/preds/<run>/... (see preds_io.py), the model weights out_dir/models/<run>/s<seed>_f<fold>.pt,
and the training history out_dir/models/<run>/history_s<seed>_f<fold>.csv."""
import argparse
import itertools
import json
import time

import numpy as np
import pandas as pd
import torch
from sklearn.metrics import f1_score

import preds_io
from data import MODS, assign_splits, cv_folds, load_cfg, smoke, table
from features import assemble
from losses import Criterion
from models import EmotionModel

DEV = "cuda" if torch.cuda.is_available() else "cpu"


def run_name(a, encs):
    if a.modality:
        name = f"uni-{a.modality}-{encs[a.modality]}-{a.head}-{a.loss}"
    else:
        tag = a.set or "custom-" + "+".join(encs[m] for m in MODS if encs.get(m))
        name = f"fus-{tag}-{a.fusion}-{a.head}-{a.loss}"
    if a.loco:
        name += f"-loco_{a.loco}"
    if a.train_frac < 1:
        name += f"-frac{int(round(a.train_frac * 100))}"
    return name.replace("+", "_")


def batches(idx, bs, rng=None):
    idx = rng.permutation(idx) if rng is not None else idx
    for s in range(0, len(idx), bs):
        yield idx[s:s + bs]


def to_dev(X, Mk, P, b):
    return ({m: torch.as_tensor(X[m][b], dtype=torch.float32, device=DEV) for m in X},
            {m: torch.as_tensor(Mk[m][b], device=DEV) for m in Mk}, torch.as_tensor(P[b], device=DEV))


def drop_present(P, p, rng, rates=None):
    """Hide each present modality with probability p (or rates[j] per modality); keep >= 1 per clip."""
    P = P.copy()
    r = np.asarray(rates if rates is not None else [p] * P.shape[1])
    hide = (rng.random(P.shape) < r[None]) & P
    newP = P & ~hide
    empty = ~newP.any(1) & P.any(1)
    for i in np.flatnonzero(empty):
        newP[i, rng.choice(np.flatnonzero(P[i]))] = True
    return newP


@torch.no_grad()
def predict(model, X, Mk, P, idx, bs=256):
    model.eval()
    L, Z, G = [], [], []
    for b in batches(idx, bs):
        x, mk, pr = to_dev(X, Mk, P, b)
        logits, _, z, g = model(x, mk, pr)
        L.append(logits.float().cpu())
        Z.append(z.float().cpu())
        if g is not None:
            G.append(g.float().cpu())
    model.train()
    return torch.cat(L), torch.cat(Z), (torch.cat(G) if G else None)


def fit_temperature(logits, y):
    """Temperature scaling on validation logits (Guo et al. 2017)."""
    t = torch.zeros(1, requires_grad=True)
    yt = torch.as_tensor(y)
    opt = torch.optim.LBFGS([t], lr=0.1, max_iter=100)

    def closure():
        opt.zero_grad()
        loss = torch.nn.functional.cross_entropy(logits / t.exp(), yt)
        loss.backward()
        return loss

    opt.step(closure)
    return float(t.exp().clamp(0.05, 20))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--modality", choices=MODS)
    ap.add_argument("--encoder")
    ap.add_argument("--set")
    ap.add_argument("--audio")
    ap.add_argument("--video")
    ap.add_argument("--text")
    ap.add_argument("--fusion", default="concat")
    ap.add_argument("--head", default="mlp", choices=["linear", "mlp", "attn", "cosine"])
    ap.add_argument("--loss", default="ce")
    ap.add_argument("--seeds", nargs="*", type=int)
    ap.add_argument("--fold", type=int, help="run only this fold (default: every cross-validation fold)")
    ap.add_argument("--loco")
    ap.add_argument("--train-frac", type=float, default=1.0)
    ap.add_argument("--robust", action="store_true")
    ap.add_argument("--meld", action="store_true")
    ap.add_argument("--name")
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    cfg = load_cfg()
    if a.limit:
        cfg["out"] = cfg["out"] / "smoke"
    t = cfg["train"]
    if a.modality:
        if not a.encoder:
            raise SystemExit("--modality needs --encoder")
        encs, fusion = {a.modality: a.encoder}, "none"
    else:
        encs = dict(cfg["sets"][a.set]) if a.set else {"audio": a.audio, "video": a.video, "text": a.text}
        encs = {m: e for m, e in encs.items() if e}
        if len(encs) < 2:
            raise SystemExit("fusion needs at least two modalities (--set NAME or --audio/--video/--text)")
        fusion = a.fusion
    run = a.name or run_name(a, encs)
    if not (a.meld or a.robust or a.fold is not None) and preds_io.skip_done(cfg, run, cv_folds(cfg, a.loco)):
        return
    seeds = ([0, 1] if a.limit else t["seeds"]) if a.seeds is None else a.seeds
    epochs = 3 if a.limit else t["epochs"]

    base = smoke(table(cfg), a.limit)
    X, Mk, P, spec, metas = assemble(cfg, base, encs)            # features are loaded once; only the split changes
    mods = list(spec)
    usable = P.any(1)
    y = base["y"].to_numpy(np.int64)
    k = len(cfg["classes"])
    mdir = cfg["out"] / "models" / run
    mdir.mkdir(parents=True, exist_ok=True)
    fold_list = [a.fold] if a.fold is not None else cv_folds(cfg, a.loco)
    meta = {"run": run, "kind": "unimodal" if fusion == "none" else "fusion", "modalities": mods, "encoders": encs,
            "set": a.set, "fusion": fusion, "head": a.head, "loss": a.loss, "loco": a.loco, "train_frac": a.train_frac,
            "split_mode": cfg["split"]["mode"], "folds": fold_list, "encoder_meta": metas, "contaminated_on": [],
            "n": {}, "config": {k_: cfg[k_] for k_ in ("train", "loss", "head", "fusion", "split")}}
    flagged = set()

    for fold in fold_list:
        df = assign_splits(base, cfg, fold, a.loco)
        part = df["part"].to_numpy()
        idx = {s: np.flatnonzero((part == s) & usable) for s in ("train", "val", "test", "external")}
        if a.train_frac < 1:
            r = np.random.default_rng(fold)
            idx["train"] = np.sort(r.choice(idx["train"], max(1, int(len(idx["train"]) * a.train_frac)), replace=False))
        for s in ("train", "val", "test"):
            if not len(idx[s]):
                raise SystemExit(f"fold {fold}: no {s} clips with {mods} (check the split / --loco / features)")
        test_corpora = set(df["corpus"].iloc[idx["test"]]) | set(df["corpus"].iloc[idx["external"]])
        flagged |= {c for m in metas.values() for c in m.get("contaminated", [])} & test_corpora
        meta["n"][f"fold{fold}"] = {s: int(len(v)) for s, v in idx.items()}
        print(f"{run} fold {fold}: train {len(idx['train'])} val {len(idx['val'])} test {len(idx['test'])}"
              + (f"  FLAGGED (encoder saw {sorted(flagged)})" if flagged else ""))

        for seed in seeds:
            torch.manual_seed(seed)
            rng = np.random.default_rng(seed)
            model = EmotionModel(spec, k, fusion, a.head, cfg).to(DEV)
            path = mdir / f"s{seed}_f{fold}.pt"
            if a.meld:
                if not path.exists():
                    raise SystemExit(f"{path} not found: train this run first (same command without --meld)")
                ck = torch.load(path, map_location=DEV, weights_only=False)
                model.load_state_dict(ck["state"])
                ex = idx["external"]
                if not len(ex):
                    raise SystemExit("no external (held-out) clips with these modalities")
                lg, z, g = predict(model, X, Mk, P, ex)
                preds_io.save(cfg, run, seed, fold, "external", df.iloc[ex], lg.softmax(-1), (lg / ck["T"]).softmax(-1),
                              z, g)
                continue
            meta["trainable_params"] = int(sum(p.numel() for p in model.parameters() if p.requires_grad))
            reuse = a.robust and path.exists()      # --robust on a finished run: reuse its models, add the variants
            if reuse:
                ck = torch.load(path, map_location=DEV, weights_only=False)
                model.load_state_dict(ck["state"])
                T, best, hist, t0 = ck["T"], float("nan"), [], time.time()
            else:
                crit = Criterion(a.loss, y[idx["train"]], k, cfg, DEV)
                opt = torch.optim.AdamW(model.parameters(), lr=t["lr"], weight_decay=t["weight_decay"])
                best, state, bad, hist, t0 = -1.0, None, 0, [], time.time()
                for ep in range(epochs):
                    tot, nb = 0.0, 0
                    for b in batches(idx["train"], t["batch"], rng):
                        Pb = drop_present(P[b], t["modality_dropout"], rng) if fusion != "none" else P[b]
                        x, mk, _ = to_dev(X, Mk, P, b)
                        pr = torch.as_tensor(Pb, device=DEV)
                        yb = torch.as_tensor(y[b], device=DEV)
                        logits, aux, z, _ = model(x, mk, pr)
                        loss = crit(logits, yb, aux, pr, t["aux_weight"] if fusion != "none" else 0.0, z)
                        opt.zero_grad()
                        loss.backward()
                        torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                        opt.step()
                        tot, nb = tot + loss.item(), nb + 1
                    lg, _, _ = predict(model, X, Mk, P, idx["val"])
                    vf1 = f1_score(y[idx["val"]], lg.argmax(1).numpy(), average="macro", zero_division=0)
                    hist.append({"epoch": ep, "train_loss": tot / max(nb, 1), "val_macro_f1": vf1})
                    if vf1 > best:
                        best, bad = vf1, 0
                        state = {kk: v.detach().clone() for kk, v in model.state_dict().items()}
                    else:
                        bad += 1
                        if bad >= t["patience"]:
                            break
                model.load_state_dict(state)
                lv, zv, gv = predict(model, X, Mk, P, idx["val"])
                T = fit_temperature(lv, y[idx["val"]])
                torch.save({"state": state, "T": T, "spec": spec, "fusion": fusion, "head": a.head, "encoders": encs}, path)
                pd.DataFrame(hist).to_csv(mdir / f"history_s{seed}_f{fold}.csv", index=False)
                preds_io.save(cfg, run, seed, fold, "val", df.iloc[idx["val"]], lv.softmax(-1), (lv / T).softmax(-1), zv, gv)
                te = idx["test"]
                lt, zt, gt = predict(model, X, Mk, P, te)
                preds_io.save(cfg, run, seed, fold, "test", df.iloc[te], lt.softmax(-1), (lt / T).softmax(-1), zt, gt)
            te = idx["test"]
            if a.robust and fusion != "none":
                for r in range(1, len(mods)):
                    for sub in itertools.combinations(range(len(mods)), r):           # keep only these modalities
                        Pk = P[te].copy()
                        Pk[:, [j for j in range(len(mods)) if j not in sub]] = False
                        ok = Pk.any(1)
                        if not ok.any():
                            continue
                        PP = P.copy()
                        PP[te] = Pk
                        lg, z, g = predict(model, X, Mk, PP, te[ok])
                        tag = "mods_" + "".join(mods[j][0] for j in sub)
                        preds_io.save(cfg, run, seed, fold, "test", df.iloc[te[ok]], lg.softmax(-1), (lg / T).softmax(-1),
                                      variant=tag)
                rr = np.random.default_rng(1000 + seed)
                conds = [(f"miss_{int(p * 100)}", p, None) for p in cfg["robust"]["rates"]]
                conds.append(("miss_imbalanced", 0, [cfg["robust"]["imbalanced"].get(m, 0) for m in mods]))
                for tag, p, rates in conds:
                    PP = P.copy()
                    PP[te] = drop_present(P[te], p, rr, rates)
                    lg, z, g = predict(model, X, Mk, PP, te)
                    preds_io.save(cfg, run, seed, fold, "test", df.iloc[te], lg.softmax(-1), (lg / T).softmax(-1),
                                  variant=tag)
            lw = model.layer_weights()
            if lw:
                (mdir / f"layer_weights_s{seed}_f{fold}.json").write_text(json.dumps(lw), encoding="utf-8")
            print(f"  fold {fold} seed {seed}: best val macro-F1 {best:.3f}, T={T:.2f}, {len(hist)} epochs, {time.time() - t0:.0f}s")
    meta["contaminated_on"] = sorted(flagged)
    if not a.meld:
        old = preds_io.run_dir(cfg, run) / "run.json"
        if a.fold is not None and old.exists():              # folds run one at a time: keep the others' records
            o = preds_io.meta(cfg, run)
            meta["folds"] = sorted(set(o.get("folds", [])) | set(meta["folds"]))
            meta["n"] = o.get("n", {}) | meta["n"]
            meta["contaminated_on"] = sorted(set(o.get("contaminated_on", [])) | flagged)
        preds_io.write_meta(cfg, run, meta)
    print(f"{run} done -> {preds_io.run_dir(cfg, run)}")


if __name__ == "__main__":
    main()
