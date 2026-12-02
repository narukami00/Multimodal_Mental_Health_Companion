import numpy as np, os, sys
R=sys.argv[1]
runs={"baseline":"late-ftctx-wavlm_large_clip_b16_roberta_large","plain LoRA":"omni-q25o7b-lora-plain"}
A=0.1
def qhat(s,a=A):
    n=len(s); return np.quantile(s,min(1,np.ceil((n+1)*(1-a))/n),method="higher")
def lac(P): return 1-P   # score per class
def aps(P,rng):
    o=np.argsort(-P,1); Ps=np.take_along_axis(P,o,1); c=np.cumsum(Ps,1)
    u=rng.random((len(P),1)); sc=c-u*Ps; S=np.empty_like(P); np.put_along_axis(S,o,sc,1); return S
def evaluate(Sv,yv,cv,St,yt,mode):
    sv=Sv[np.arange(len(yv)),yv]
    if mode=="pooled": q=np.full(St.shape[1],qhat(sv))
    elif mode=="class":   # Mondrian per class
        q=np.array([qhat(sv[yv==k]) if (yv==k).sum()>10 else qhat(sv) for k in range(St.shape[1])])
    elif mode=="worst-corpus":
        q=np.full(St.shape[1],max(qhat(sv[cv==c]) for c in np.unique(cv)))
    elif mode=="class x worst-corpus":
        q=np.array([max([qhat(sv[(yv==k)&(cv==c)]) for c in np.unique(cv) if ((yv==k)&(cv==c)).sum()>10] or [qhat(sv[yv==k])]) for k in range(St.shape[1])])
    S=St<=q[None,:]; hit=S[np.arange(len(yt)),yt]
    per=[hit[yt==k].mean() for k in range(St.shape[1]) if (yt==k).any()]
    return hit.mean(), S.sum(1).mean(), min(per)
rng=np.random.default_rng(0)
for name,run in runs.items():
    out={}
    for f in range(5):
        v=np.load(f"{R}/{run}/s0_f{f}_val.npz"); 
        for sp in ("test","external"):
            t=np.load(f"{R}/{run}/s0_f{f}_{sp}.npz")
            for score in ("LAC","APS"):
                Sv=lac(v["probs_cal"]) if score=="LAC" else aps(v["probs_cal"],rng)
                St=lac(t["probs_cal"]) if score=="LAC" else aps(t["probs_cal"],rng)
                for mode in ("pooled","class","worst-corpus","class x worst-corpus"):
                    out.setdefault((sp,score,mode),[]).append(evaluate(Sv,v["y"],v["corpus"],St,t["y"],mode))
    print(f"\n== {name}: coverage / mean set size / worst-class coverage (target 0.90), mean of 5 folds")
    for k,vals in out.items():
        c,s,w=np.mean(vals,0); print(f"  {k[0]:8s} {k[1]} {k[2]:22s} cov {c:.3f}  size {s:.2f}  worst-class {w:.3f}")
