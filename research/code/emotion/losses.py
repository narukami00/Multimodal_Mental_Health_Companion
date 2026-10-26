"""Losses (L1-L5 of the plan). Names: ce, ls, wce, focal, la; add "+sc" for supervised contrastive on the embedding.
  ce     cross-entropy
  ls     cross-entropy with label smoothing                                           L1
  wce    class-weighted cross-entropy (1 / sqrt(frequency), mean 1)                    L2
  focal  focal loss, gamma                                                             L3
  la     logit adjustment: + tau * log(prior) added to the logits in training only     L4
  +sc    + supervised contrastive loss on the normalised fused embedding               L5"""
import numpy as np
import torch
import torch.nn.functional as F

BASE = ("ce", "ls", "wce", "focal", "la")


def parse(name):
    base, _, extra = name.partition("+")
    if base not in BASE or extra not in ("", "sc"):
        raise SystemExit(f"unknown loss {name}; use one of {BASE}, optionally with +sc")
    return base, extra == "sc"


def class_weights(y, k):
    c = np.bincount(np.asarray(y), minlength=k).astype(float)
    w = 1 / np.sqrt(np.maximum(c, 1))
    return torch.tensor(w / w.mean(), dtype=torch.float32)


def log_prior(y, k):
    c = np.bincount(np.asarray(y), minlength=k).astype(float) + 1
    return torch.tensor(np.log(c / c.sum()), dtype=torch.float32)


def supcon(z, y, temp):
    """Supervised contrastive loss (Khosla et al. 2020) over a batch; anchors without a positive are skipped."""
    z = F.normalize(z.float(), dim=-1)
    sim = z @ z.T / temp
    eye = torch.eye(len(y), dtype=torch.bool, device=z.device)
    sim = sim.masked_fill(eye, float("-inf"))
    pos = (y[:, None] == y[None]) & ~eye
    logp = sim.log_softmax(1).masked_fill(~pos, 0.0)
    n = pos.sum(1)
    ok = n > 0
    if not ok.any():
        return z.sum() * 0
    return -(logp.sum(1)[ok] / n[ok]).mean()


class Criterion:
    def __init__(self, name, y_train, k, cfg, device):
        self.base, self.sc = parse(name)
        lc = cfg["loss"]
        self.ls = lc["label_smoothing"] if self.base == "ls" else 0.0
        self.w = class_weights(y_train, k).to(device) if self.base == "wce" else None
        self.gamma = lc["focal_gamma"]
        self.adj = lc["logit_adj_tau"] * log_prior(y_train, k).to(device) if self.base == "la" else None
        self.scw, self.temp = lc["supcon_weight"], lc["supcon_temp"]

    def one(self, logits, y):
        if self.adj is not None:
            logits = logits + self.adj
        if self.base == "focal":
            lp = logits.log_softmax(-1)
            pt = lp.gather(1, y[:, None]).squeeze(1)
            return (-(1 - pt.exp()) ** self.gamma * pt).mean()
        return F.cross_entropy(logits, y, weight=self.w, label_smoothing=self.ls)

    def __call__(self, logits, y, aux=None, aux_mask=None, aux_weight=0.0, emb=None):
        loss = self.one(logits, y)
        if aux and aux_weight > 0:
            parts = [self.one(a[aux_mask[:, j]], y[aux_mask[:, j]]) for j, a in enumerate(aux.values())
                     if aux_mask[:, j].any()]
            if parts:
                loss = loss + aux_weight * sum(parts) / len(parts)
        if self.sc and emb is not None:
            loss = loss + self.scw * supcon(emb, y, self.temp)
        return loss


if __name__ == "__main__":
    torch.manual_seed(0)
    cfg = {"loss": {"label_smoothing": 0.1, "focal_gamma": 2.0, "logit_adj_tau": 1.0, "supcon_weight": 0.2, "supcon_temp": 0.1}}
    y = torch.tensor([0, 1, 1, 2, 2, 2])
    lg = torch.randn(6, 3, requires_grad=True)
    for n in ("ce", "ls", "wce", "focal", "la", "focal+sc"):
        c = Criterion(n, y.numpy(), 3, cfg, "cpu")
        l = c(lg, y, aux={"a": lg}, aux_mask=torch.ones(6, 1, dtype=torch.bool), aux_weight=0.3, emb=torch.randn(6, 4))
        assert torch.isfinite(l), n
        l.backward()
    assert torch.isclose(Criterion("focal", y.numpy(), 3, {"loss": cfg["loss"] | {"focal_gamma": 0.0}}, "cpu").one(lg, y),
                         F.cross_entropy(lg, y))                                 # gamma 0 = CE
    assert supcon(torch.randn(4, 3), torch.tensor([0, 1, 2, 3]), 0.1).item() == 0  # no positives
    print("losses.py ok")
