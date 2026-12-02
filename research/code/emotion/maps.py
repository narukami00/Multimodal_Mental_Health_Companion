"""Maps and heatmaps. PNGs + JSON in out_dir/figures/maps/.

  python maps.py embed <run>          t-SNE (and UMAP if umap-learn is installed) of the run's test embeddings,
                                      coloured by emotion and by corpus; silhouette and 5-NN accuracy for both
                                      (high corpus scores = the space separates datasets, not just emotions)
  python maps.py features <encoder>   the same on the raw cached encoder features, plus a speaker-ID probe
                                      (how much speaker identity the features carry)
  python maps.py gates <run>          class x modality heatmap of the fusion gate weights (gated / moe runs)
  python maps.py layers               learned layer weights per encoder (weighted layer sum), averaged over seeds
  python maps.py crosscorpus          leave-one-corpus-out macro-F1 vs in-domain, per corpus
add --smoke for the smoke-test outputs. Saliency maps on faces: gradcam.py."""
import argparse
import json

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402
import seaborn as sns  # noqa: E402
from sklearn.linear_model import LogisticRegression  # noqa: E402
from sklearn.manifold import TSNE  # noqa: E402
from sklearn.metrics import silhouette_score  # noqa: E402
from sklearn.model_selection import StratifiedKFold, cross_val_score  # noqa: E402
from sklearn.neighbors import KNeighborsClassifier  # noqa: E402
from sklearn.preprocessing import StandardScaler  # noqa: E402

import preds_io  # noqa: E402
from data import load_cfg  # noqa: E402

MAX_POINTS = 4000


def out_dir(cfg):
    d = cfg["out"] / "figures" / "maps"
    d.mkdir(parents=True, exist_ok=True)
    return d


def scores(Z, labels):
    """Silhouette and 5-fold 5-NN accuracy of a labelling in an embedding (with chance level)."""
    labels = np.asarray(labels)
    u, c = np.unique(labels, return_counts=True)
    if len(u) < 2:
        return {}
    folds = int(min(5, c.min()))
    r = {"silhouette": float(silhouette_score(Z, labels, sample_size=min(len(Z), 3000), random_state=0)),
         "chance": float(c.max() / c.sum())}
    if folds >= 2:
        r["knn5_acc"] = float(cross_val_score(KNeighborsClassifier(5), Z, labels,
                                              cv=StratifiedKFold(folds, shuffle=True, random_state=0)).mean())
    return r


def project(Z):
    Z = StandardScaler().fit_transform(Z)
    out = {"tsne": TSNE(2, init="pca", perplexity=min(30, max(5, len(Z) // 50)), random_state=0).fit_transform(Z)}
    try:
        import umap
        out["umap"] = umap.UMAP(random_state=0).fit_transform(Z)
    except ImportError:
        pass
    return out, Z


def scatter(P2, colour, title, path, order=None):
    fig, ax = plt.subplots(figsize=(6.5, 5.5))
    order = [o for o in (order or sorted(set(colour))) if o in set(colour)]
    sns.scatterplot(x=P2[:, 0], y=P2[:, 1], hue=colour, hue_order=order, s=6, linewidth=0, alpha=0.7, ax=ax, palette="tab10")
    ax.set(xticks=[], yticks=[], title=title)
    ax.legend(fontsize=7, markerscale=2, loc="best")
    fig.tight_layout()
    fig.savefig(path, dpi=200)
    plt.close(fig)


def embed_map(cfg, name, Z, y, corpus, classes):
    rng = np.random.default_rng(0)
    if len(Z) > MAX_POINTS:
        ix = rng.choice(len(Z), MAX_POINTS, replace=False)
        Z, y, corpus = Z[ix], y[ix], corpus[ix]
    proj, Zs = project(Z.astype(np.float32))
    lab = np.array([classes[i] for i in y])
    s = {"emotion": scores(Zs, lab), "corpus": scores(Zs, corpus), "n": int(len(Z))}
    d = out_dir(cfg)
    for meth, P2 in proj.items():
        scatter(P2, lab, f"{name}: {meth.upper()} by emotion\nsilhouette {s['emotion'].get('silhouette', np.nan):.2f}",
                d / f"{name}_{meth}_emotion.png", classes)
        if len(np.unique(corpus)) > 1:
            scatter(P2, corpus, f"{name}: {meth.upper()} by corpus\nsilhouette {s['corpus'].get('silhouette', np.nan):.2f}",
                    d / f"{name}_{meth}_corpus.png")
    (d / f"{name}_scores.json").write_text(json.dumps(s, indent=2), encoding="utf-8")
    print(json.dumps(s, indent=2))


def first_test_file(cfg, run):
    for seed, fold, split, variant, p in preds_io.files(cfg, run):
        if split == "test" and not variant:
            return preds_io.load(p)
    raise SystemExit(f"no test predictions for {run}")


def gates(cfg, run):
    m = preds_io.meta(cfg, run)
    d = first_test_file(cfg, run)
    if "gates" not in d:
        raise SystemExit(f"{run} has no gate weights (only gated / moe fusion has them)")
    names = m["modalities"] + (["cross"] if d["gates"].shape[1] > len(m["modalities"]) else [])
    G = pd.DataFrame(d["gates"], columns=names)
    G["emotion"] = [cfg["classes"][i] for i in d["y"]]
    G["corpus"] = d["corpus"]
    for by in ("emotion", "corpus"):
        M = G.groupby(by)[names].mean()
        fig, ax = plt.subplots(figsize=(1.2 * len(names) + 2, 0.45 * len(M) + 1.5))
        sns.heatmap(M, annot=True, fmt=".2f", cmap="magma", vmin=0, vmax=1, ax=ax)
        ax.set(title=f"Mean fusion weight per {by}\n{run}", xlabel="modality / expert")
        fig.tight_layout()
        fig.savefig(out_dir(cfg) / f"gates_{run}_{by}.png", dpi=200)
        plt.close(fig)


def layers(cfg):
    rows = {}
    for run in preds_io.runs(cfg):
        m = preds_io.meta(cfg, run)
        files = sorted((cfg["out"] / "models" / run).glob("layer_weights_*.json"))
        for mod in m["modalities"]:
            W = [json.loads(f.read_text())[mod] for f in files if mod in json.loads(f.read_text())]
            if W:
                key = f"{m['encoders'][mod]} ({mod})"
                rows.setdefault(key, []).append(np.mean(W, 0))
    if not rows:
        raise SystemExit("no layer weights saved yet (train runs with layer-type encoders first)")
    width = max(len(v[0]) for v in rows.values())
    M = pd.DataFrame({k: np.pad(np.mean(v, 0), (0, width - len(v[0])), constant_values=np.nan) for k, v in rows.items()}).T
    fig, ax = plt.subplots(figsize=(0.3 * width + 3, 0.5 * len(M) + 1.5))
    sns.heatmap(M, cmap="viridis", ax=ax, cbar_kws={"label": "weight"})
    ax.set(xlabel="layer (0 = embeddings / first stored layer)", title="Learned layer weights (mean over runs and seeds)")
    fig.tight_layout()
    fig.savefig(out_dir(cfg) / "layer_weights.png", dpi=200)
    plt.close(fig)


def crosscorpus(cfg):
    S = pd.read_csv(cfg["out"] / "results" / "summary.csv")
    S["variant"] = S["variant"].fillna("")
    f = S[(S["split"] == "test") & (S["variant"] == "") & (S["metric"] == "f1_macro")]
    rows = []
    for run in preds_io.runs(cfg):
        m = preds_io.meta(cfg, run)
        if not m.get("loco"):
            continue
        base = run.rsplit("-loco_", 1)[0]
        c = m["loco"]
        lo = f[(f["run"] == run) & (f["corpus"] == "all")]["mean"]
        ind = f[(f["run"] == base) & (f["corpus"] == c)]["mean"]
        rows.append({"base": base, "corpus": c, "loco": float(lo.iloc[0]) if len(lo) else np.nan,
                     "in_domain": float(ind.iloc[0]) if len(ind) else np.nan})
    if not rows:
        raise SystemExit("no --loco runs yet")
    D = pd.DataFrame(rows)
    D.to_csv(out_dir(cfg) / "crosscorpus.csv", index=False)
    for col, title in (("loco", "trained without it"), ("in_domain", "trained with it (in-domain)")):
        M = D.pivot(index="base", columns="corpus", values=col)
        fig, ax = plt.subplots(figsize=(1.3 * M.shape[1] + 3, 0.5 * len(M) + 1.6))
        sns.heatmap(M, annot=True, fmt=".2f", cmap="rocket", vmin=0, vmax=1, ax=ax)
        ax.set(title=f"Macro-F1 on each corpus, {title}", xlabel="test corpus", ylabel="")
        fig.tight_layout()
        fig.savefig(out_dir(cfg) / f"crosscorpus_{col}.png", dpi=200)
        plt.close(fig)


def speaker_probe(Z, groups, min_clips=5):
    g = pd.Series(groups)
    keep = g.map(g.value_counts()) >= min_clips
    if keep.sum() < 50 or g[keep].nunique() < 2:
        return {}
    Zk, gk = StandardScaler().fit_transform(Z[keep.to_numpy()]), g[keep].to_numpy()
    folds = int(min(5, pd.Series(gk).value_counts().min()))
    acc = cross_val_score(LogisticRegression(max_iter=2000), Zk, gk, cv=StratifiedKFold(folds, shuffle=True, random_state=0))
    return {"speaker_probe_acc": float(acc.mean()), "speaker_chance": float(pd.Series(gk).value_counts(normalize=True).max()),
            "n_speakers": int(len(np.unique(gk)))}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["embed", "features", "gates", "layers", "crosscorpus"])
    ap.add_argument("name", nargs="?")
    ap.add_argument("--smoke", action="store_true")
    a = ap.parse_args()
    cfg = load_cfg()
    if a.smoke:
        cfg["out"] = cfg["out"] / "smoke"
    if a.mode == "embed":
        d = first_test_file(cfg, a.name)
        if "emb" not in d:
            raise SystemExit(f"{a.name} saved no embeddings")
        embed_map(cfg, a.name, d["emb"].astype(np.float32), d["y"], d["corpus"], cfg["classes"])
    elif a.mode == "features":
        from data import table
        from extract import load_features
        ids, F, M, meta = load_features(cfg, a.name)
        df = table(cfg)
        df = df.set_index(df["sample_id"].astype(str))
        ok = np.isin(ids, df.index)
        ids, F, M = ids[ok], F[ok].astype(np.float32), M[ok]
        Z = F.mean(1) if meta["kind"] == "layers" else (F * M[..., None]).sum(1) / np.maximum(M.sum(1, keepdims=True), 1)
        rows = df.loc[ids]
        embed_map(cfg, f"features_{a.name}", Z, rows["y"].to_numpy(), rows["corpus"].astype(str).to_numpy(), cfg["classes"])
        sp = speaker_probe(Z, rows["group"].to_numpy())
        (out_dir(cfg) / f"features_{a.name}_speaker_probe.json").write_text(json.dumps(sp, indent=2), encoding="utf-8")
        print("speaker probe:", sp)
    elif a.mode == "gates":
        gates(cfg, a.name)
    elif a.mode == "layers":
        layers(cfg)
    else:
        crosscorpus(cfg)
    print("maps ->", out_dir(cfg))


if __name__ == "__main__":
    main()
