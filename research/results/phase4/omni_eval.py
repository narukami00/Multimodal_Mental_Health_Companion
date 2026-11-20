import sys, os
import numpy as np, pandas as pd
from sklearn.metrics import f1_score, balanced_accuracy_score, confusion_matrix
from scipy.stats import wilcoxon
R = sys.argv[1]; C = ["neutral","happy","sad","angry","fear","disgust","surprise"]
O="omni-q25o7b-zs-avt"; B="late-ftctx-wavlm_large_clip_b16_roberta_large"
L=lambda run,f,sp: dict(np.load(os.path.join(R,run,f"s0_f{f}_{sp}.npz")))
# every omni score, keyed by clip (fold-independent: zero-shot)
om={}
for f in range(5):
    for sp in ("val","test","external"):
        d=L(O,f,sp)
        for i,s in enumerate(d["ids"]): om[s]=d["probs"][i]
def temp(P,T):
    z=np.log(np.clip(P,1e-12,1))/T; z=np.exp(z-z.max(1,keepdims=True)); return z/z.sum(1,keepdims=True)
def fitT(P,y):
    Ts=np.exp(np.linspace(np.log(.1),np.log(10),300))
    return Ts[np.argmin([-np.log(temp(P,t)[np.arange(len(y)),y]+1e-12).mean() for t in Ts])]
def ece(P,y,b=15):
    c,ok=P.max(1),P.argmax(1)==y; e=0
    for lo,hi in zip(np.linspace(0,1,b+1)[:-1],np.linspace(0,1,b+1)[1:]):
        m=(c>lo)&(c<=hi)
        if m.any(): e+=m.mean()*abs(ok[m].mean()-c[m].mean())
    return e
def conf(Pv,yv,P,y,a=0.1):
    s=1-Pv[np.arange(len(yv)),yv]; n=len(s); q=np.quantile(s,min(1,np.ceil((n+1)*(1-a))/n),method="higher")
    S=P>=1-q; hit=S[np.arange(len(y)),y]
    return hit.mean(), S.sum(1).mean()
rows,pc,allp=[],[],{"test":[],"external":[]}
for f in range(5):
    bv=L(B,f,"val"); kv=np.array([s in om for s in bv["ids"]])
    Pv_o=np.stack([om[s] for s in bv["ids"][kv]]); yv=bv["y"][kv]; T=fitT(Pv_o,yv)
    Pv_oc=temp(Pv_o,T); Pv_b=bv["probs_cal"][kv]; Pv_e=(Pv_oc+Pv_b)/2
    for sp in ("test","external"):
        b=L(B,f,sp); k=np.array([s in om for s in b["ids"]]); y=b["y"][k]; corp=b["corpus"][k]
        Po=np.stack([om[s] for s in b["ids"][k]]); Poc=temp(Po,T); Pb=b["probs"][k]; Pbc=b["probs_cal"][k]; Pe=(Poc+Pbc)/2
        for name,P,Pc,Pvc in (("omni zero-shot",Po,Poc,Pv_oc),("baseline late-ftctx",Pb,Pbc,Pv_b),("avg(omni, baseline)",Pe,Pe,Pv_e)):
            yh=P.argmax(1); cv,ss=conf(Pvc,yv,Pc,y)
            rows.append({"split":sp,"model":name,"fold":f,"n":len(y),"T":T if name.startswith("omni") else np.nan,
                "macro_f1":f1_score(y,yh,average="macro",labels=range(7),zero_division=0),"uar":balanced_accuracy_score(y,yh),
                "acc":(yh==y).mean(),"wf1":f1_score(y,yh,average="weighted",zero_division=0),"ece_raw":ece(P,y),"ece_cal":ece(Pc,y),"cov90":cv,"set":ss})
            if sp=="test":
                for c in np.unique(corp):
                    m=corp==c; pc.append({"model":name,"corpus":c,"fold":f,"macro_f1":f1_score(y[m],yh[m],average="macro",zero_division=0),"uar":balanced_accuracy_score(y[m],yh[m])})
        allp[sp].append((y,Po.argmax(1),Pb.argmax(1)))
df=pd.DataFrame(rows); pcd=pd.DataFrame(pc); pd.set_option("display.width",250)
print(df.groupby(["split","model"])[["n","macro_f1","uar","acc","wf1","ece_raw","ece_cal","cov90","set"]].mean().round(3).to_string())
print("omni temperature per fold:", df[df.model=="omni zero-shot"].groupby("fold").T.first().round(2).tolist())
print(); print(pcd.groupby(["corpus","model"])[["macro_f1","uar"]].mean().unstack().round(3).to_string())
for sp in ("test","external"):
    for other in ("baseline late-ftctx",):
        a=df[(df.split==sp)&(df.model=="omni zero-shot")].sort_values("fold").uar.values; b=df[(df.split==sp)&(df.model==other)].sort_values("fold").uar.values
        e=df[(df.split==sp)&(df.model=="avg(omni, baseline)")].sort_values("fold").uar.values
        print(f"{sp}: UAR omni-base per fold {np.round(a-b,3)}; avg-base {np.round(e-b,3)}")
for sp in ("test","external"):
    y=np.concatenate([t[0] for t in allp[sp]]); po=np.concatenate([t[1] for t in allp[sp]]); pb=np.concatenate([t[2] for t in allp[sp]])
    if sp=="external": y,po,pb=y[:len(y)//5],po[:len(po)//5],pb[:len(pb)//5]
    sh=lambda v: {c:round(float(x),3) for c,x in zip(C,np.bincount(v,minlength=7)/len(v))}
    rec=lambda v: {c:round(float(x),3) for c,x in zip(C,np.diag(confusion_matrix(y,v,labels=range(7)))/np.maximum(np.bincount(y,minlength=7),1))}
    print(f"\n{sp}: true share {sh(y)}\n  omni pred share {sh(po)}\n  base pred share {sh(pb)}\n  omni recall {rec(po)}\n  base recall {rec(pb)}")
    print(f"  both right {np.mean((po==y)&(pb==y)):.3f} | only omni {np.mean((po==y)&(pb!=y)):.3f} | only baseline {np.mean((po!=y)&(pb==y)):.3f} | neither {np.mean((po!=y)&(pb!=y)):.3f}")
df.to_csv(os.path.join(R,"omni_vs_baseline.csv"),index=False); pcd.to_csv(os.path.join(R,"omni_vs_baseline_percorpus.csv"),index=False)
