"""Model = per-modality branch (slot pooling -> projection) + fusion + head.

Branch: slots (B, S, D) with a slot mask -> pooled (B, D) -> projection (B, d).
  pool  mean   masked mean over slots (default for frames / vectors)
        wsum   learned softmax weights over slots (default for layers: the SUPERB weighted layer sum)
        attn   learned query, attention pooling over slots
Fusion (on the per-modality vectors, with a presence mask; an absent modality uses a learned "missing" vector):
  none         single modality (unimodal runs)
  concat       [e_a; e_v; e_t] -> head                                                       F1 early fusion
  late         one head per modality, logits averaged over the present modalities            F2
  gated        softmax gate over present modalities, weighted sum -> head                    F3 (gates = attribution)
  lmf          low-rank multimodal (tensor) fusion, Liu et al. 2018                           F4
  transformer  [CLS, e_a, e_v, e_t] + modality embeddings -> 2-layer transformer, absent masked  F5 (MBT/MulT-lite)
  moe          experts: one per modality + one cross-modal (concat) expert; router over
               present experts; logits = gated sum                                            F6 (gates = attribution)
Heads: linear | mlp | attn (attention pooling + mlp) | cosine (normalised prototypes x scale).
Every fusion model also returns per-modality auxiliary logits (for the auxiliary loss) and the fused embedding."""
import torch
import torch.nn as nn
import torch.nn.functional as F

FUSIONS = ("none", "concat", "late", "gated", "lmf", "transformer", "moe")
HEADS = ("linear", "mlp", "attn", "cosine")


class SlotPool(nn.Module):
    def __init__(self, kind, S, D):
        super().__init__()
        self.kind = kind
        if kind == "wsum":
            self.w = nn.Parameter(torch.zeros(S))
        if kind == "attn":
            self.q = nn.Parameter(torch.randn(D) * 0.02)
            self.ln = nn.LayerNorm(D)

    def forward(self, x, m):
        """x (B, S, D), m (B, S) bool -> (B, D). Rows with no valid slot give zeros."""
        mf = m.float()
        if self.kind == "mean":
            return (x * mf[..., None]).sum(1) / mf.sum(1, keepdim=True).clamp(min=1)
        if self.kind == "wsum":
            w = self.w[None].expand_as(mf).masked_fill(~m, float("-inf"))
            a = torch.nan_to_num(w.softmax(-1), nan=0.0)
            return torch.einsum("bs,bsd->bd", a, x)
        s = (self.ln(x) @ self.q) / x.shape[-1] ** 0.5
        a = torch.nan_to_num(s.masked_fill(~m, float("-inf")).softmax(-1), nan=0.0)
        return torch.einsum("bs,bsd->bd", a, x)

    def weights(self):
        return self.w.softmax(0).detach().cpu().numpy() if self.kind == "wsum" else None


class Branch(nn.Module):
    def __init__(self, S, D, d, pool, dropout, linear_probe=False):
        super().__init__()
        self.pool = SlotPool(pool, S, D)
        self.proj = nn.LayerNorm(D) if linear_probe else nn.Sequential(nn.LayerNorm(D), nn.Linear(D, d), nn.GELU(),
                                                                       nn.Dropout(dropout))
        self.out_dim = D if linear_probe else d

    def forward(self, x, m):
        return self.proj(self.pool(x, m))


class Head(nn.Module):
    def __init__(self, kind, d, k, dropout, scale=20.0):
        super().__init__()
        self.kind = kind
        if kind == "linear":
            self.net = nn.Linear(d, k)
        elif kind in ("mlp", "attn"):
            self.net = nn.Sequential(nn.LayerNorm(d), nn.Linear(d, 256), nn.GELU(), nn.Dropout(dropout), nn.Linear(256, k))
        else:
            self.proto = nn.Parameter(torch.randn(k, d) * 0.02)
            self.scale = scale

    def forward(self, z):
        if self.kind == "cosine":
            return self.scale * F.normalize(z, dim=-1) @ F.normalize(self.proto, dim=-1).T
        return self.net(z)


class EmotionModel(nn.Module):
    def __init__(self, spec, k, fusion, head, cfg):
        """spec: {modality: {"S": slots, "D": dim, "kind": layers|frames|vector}} in a fixed order."""
        super().__init__()
        assert fusion in FUSIONS and head in HEADS, (fusion, head)
        t, fc = cfg["train"], cfg["fusion"]
        self.mods, self.fusion, self.k = list(spec), fusion, k
        if fusion == "none":
            assert len(self.mods) == 1, "fusion 'none' takes one modality"
        d, p = t["d_model"], t["dropout"]
        probe = head == "linear" and fusion == "none"
        self.branch = nn.ModuleDict()
        for m, s in spec.items():
            pool = "attn" if head == "attn" else ("wsum" if s["kind"] == "layers" else "mean")
            self.branch[m] = Branch(s["S"], s["D"], d, pool, p, linear_probe=probe)
        dm = self.branch[self.mods[0]].out_dim
        self.missing = nn.ParameterDict({m: nn.Parameter(torch.zeros(dm)) for m in self.mods})
        scale = cfg["head"]["cosine_scale"]
        M = len(self.mods)
        if fusion in ("none", "gated", "transformer"):
            self.head = Head(head, dm, k, p, scale)
        if fusion == "concat":
            self.head = Head(head, M * dm, k, p, scale)
        if fusion == "gated":
            self.gate = nn.Linear(dm, 1)
        if fusion == "lmf":
            r = fc["lmf_rank"]
            self.factors = nn.ParameterDict({m: nn.Parameter(torch.randn(r, dm + 1, dm) * (dm ** -0.5)) for m in self.mods})
            self.fw = nn.Parameter(torch.ones(r) / r)
            self.head = Head(head, dm, k, p, scale)
        if fusion == "transformer":
            self.cls = nn.Parameter(torch.zeros(dm))
            self.mod_type = nn.Parameter(torch.randn(M, dm) * 0.02)
            layer = nn.TransformerEncoderLayer(dm, fc["xf_heads"], 2 * dm, p, batch_first=True, norm_first=True)
            self.xf = nn.TransformerEncoder(layer, fc["xf_layers"], norm=nn.LayerNorm(dm), enable_nested_tensor=False)
        if fusion in ("late", "moe"):
            self.experts = nn.ModuleDict({m: Head(head, dm, k, p, scale) for m in self.mods})
        if fusion == "moe":
            self.cross = Head(head, M * dm, k, p, scale)
            self.router = nn.Linear(M * dm, M + 1)
        self.aux = nn.ModuleDict({m: nn.Linear(dm, k) for m in self.mods}) if fusion not in ("none", "late", "moe") else None

    def forward(self, X, Mk, present):
        """X {m: (B, S, D)}, Mk {m: (B, S) bool}, present (B, M) bool.
        -> logits (B, k), aux {m: (B, k)}, emb (B, d), gates (B, n) or None."""
        E = []
        for j, m in enumerate(self.mods):
            e = self.branch[m](X[m], Mk[m])
            E.append(torch.where(present[:, j:j + 1], e, self.missing[m].expand_as(e)))
        E = torch.stack(E, 1)                                                     # (B, M, d)
        B, M, _ = E.shape
        gates, aux = None, {}
        f = self.fusion
        if f == "none":
            z = E[:, 0]
            logits = self.head(z)
        elif f == "concat":
            z = E.reshape(B, -1)
            logits = self.head(z)
        elif f == "gated":
            s = self.gate(torch.tanh(E)).squeeze(-1).masked_fill(~present, float("-inf"))
            gates = s.softmax(-1)
            z = torch.einsum("bm,bmd->bd", gates, E)
            logits = self.head(z)
        elif f == "lmf":
            ones = torch.ones(B, 1, device=E.device, dtype=E.dtype)
            prod = None
            for j, m in enumerate(self.mods):
                zm = torch.einsum("bi,rio->bro", torch.cat([E[:, j], ones], -1), self.factors[m])   # (B, r, d)
                prod = zm if prod is None else prod * zm
            z = torch.einsum("r,brd->bd", self.fw, prod)
            logits = self.head(z)
        elif f == "transformer":
            tok = torch.cat([self.cls.expand(B, 1, -1), E + self.mod_type[None]], 1)
            pad = torch.cat([torch.zeros(B, 1, dtype=torch.bool, device=E.device), ~present], 1)
            z = self.xf(tok, src_key_padding_mask=pad)[:, 0]
            logits = self.head(z)
        else:                                                                      # late / moe
            L = torch.stack([self.experts[m](E[:, j]) for j, m in enumerate(self.mods)], 1)   # (B, M, k)
            aux = {m: L[:, j] for j, m in enumerate(self.mods)}
            pm = present.float()
            if f == "late":
                logits = (L * pm[..., None]).sum(1) / pm.sum(1, keepdim=True).clamp(min=1)
                z = (E * pm[..., None]).sum(1) / pm.sum(1, keepdim=True).clamp(min=1)
            else:
                cat = E.reshape(B, -1)
                Lx = torch.cat([L, self.cross(cat)[:, None]], 1)                   # (B, M+1, k)
                ok = torch.cat([present, torch.ones(B, 1, dtype=torch.bool, device=E.device)], 1)
                gates = self.router(cat).masked_fill(~ok, float("-inf")).softmax(-1)
                logits = torch.einsum("be,bek->bk", gates, Lx)
                z = cat
        if self.aux is not None:
            aux = {m: self.aux[m](E[:, j]) for j, m in enumerate(self.mods)}
        return logits, aux, z, gates

    def layer_weights(self):
        return {m: w.tolist() for m in self.mods if (w := self.branch[m].pool.weights()) is not None}


if __name__ == "__main__":
    torch.manual_seed(0)
    cfg = {"train": {"d_model": 16, "dropout": 0.1}, "fusion": {"lmf_rank": 3, "xf_layers": 1, "xf_heads": 2},
           "head": {"cosine_scale": 10.0}}
    spec = {"audio": {"S": 5, "D": 12, "kind": "layers"}, "video": {"S": 4, "D": 10, "kind": "frames"},
            "text": {"S": 3, "D": 8, "kind": "layers"}}
    B = 6
    X = {m: torch.randn(B, s["S"], s["D"]) for m, s in spec.items()}
    Mk = {m: torch.ones(B, s["S"], dtype=torch.bool) for m, s in spec.items()}
    Mk["video"][0] = False                                              # a clip with no face in any frame
    present = torch.tensor([[1, 1, 1], [1, 0, 1], [1, 1, 0], [0, 1, 0], [1, 0, 0], [0, 0, 1]], dtype=torch.bool)
    for f in FUSIONS[1:]:
        for h in HEADS:
            mdl = EmotionModel(spec, 7, f, h, cfg)
            logits, aux, z, g = mdl(X, Mk, present)
            assert logits.shape == (B, 7) and torch.isfinite(logits).all(), (f, h)
            if g is not None:
                assert torch.allclose(g.sum(1), torch.ones(B)), f
                assert (g[:, :3][~present] == 0).all(), f                   # absent modalities get no weight
            (logits.sum() + sum(a.sum() for a in aux.values())).backward()
    for m, s in spec.items():
        for h in HEADS:
            mdl = EmotionModel({m: s}, 7, "none", h, cfg)
            logits, _, z, _ = mdl({m: X[m]}, {m: Mk[m]}, torch.ones(B, 1, dtype=torch.bool))
            assert logits.shape == (B, 7)
    mdl = EmotionModel(spec, 7, "late", "mlp", cfg)
    lg, aux, _, _ = mdl(X, Mk, present)
    assert torch.allclose(lg[4], aux["audio"][4])                       # only audio present -> its own logits
    print("models.py ok")
