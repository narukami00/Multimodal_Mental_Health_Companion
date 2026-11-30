"""Measures how well the language model finds good moments, so a model swap or a prompt change is judged on numbers.

Each case is a message (and sometimes the lines before it) with the right answer: a moment that must contain certain words, or
NONE. It runs the real `LlmService.extract_moment_async` (the model plus the safety checks) and reports, by kind of case, how
often the answer was right. Wrong answers of the dangerous kind (a moment made out of a negative, sensitive or empty message)
are counted separately, because those cost trust; a missed moment costs little.

The cases live in moment_cases.py (161: the original 36 plus 125 added in December 2026, a third of those held out).
Results are also written to eval_results/moments_<time>.json with every answer, for the report.

Run (from companion_server):  python eval_moments.py            # whatever backend is configured
                              SOLACE_LLM_BACKEND=ct2 python eval_moments.py     # the built-in small model
                              SOLACE_LLM_BACKEND=llamacpp python eval_moments.py  # the llama.cpp server (SOLACE_LLAMACPP_URL)
"""
import argparse
import asyncio
import json
import sys
import time
from pathlib import Path
from typing import Dict, List

from llm_service import LlmService
from moment_cases import CASES, DANGEROUS


def metrics(rows: List[Dict]) -> Dict:
    """Recall and precision of kept moments, and how often something was kept that should not have been."""
    pos = [r for r in rows if r["expect"] is not None]
    neg = [r for r in rows if r["expect"] is None]
    found = sum(r["ok"] for r in pos)
    kept = sum(r["got"] is not None for r in rows)
    wrong_kept = sum(r["got"] is not None for r in neg)
    recall = found / len(pos) if pos else None
    precision = found / kept if kept else None
    f1 = (2 * precision * recall / (precision + recall)) if precision and recall else 0.0
    return {
        "cases": len(rows),
        "found": f"{found}/{len(pos)}",
        "recall": round(recall, 3) if recall is not None else None,
        "precision": round(precision, 3) if precision is not None else None,
        "f1": round(f1, 3),
        "quiet": f"{len(neg) - wrong_kept}/{len(neg)}",
        "wrong_moment_rate": round(wrong_kept / len(neg), 3) if neg else None,
        "kept_but_wrong_words": sum(r["got"] is not None and not r["ok"] for r in pos),
    }


async def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--split", choices=["all", "dev", "test"], default="all")
    ap.add_argument("--label", default="", help="a short name for this run, kept in the result file")
    ap.add_argument("--out", default="eval_results")
    args = ap.parse_args()

    llm = LlmService()
    if not llm.initialize():
        print("The language model could not be loaded.")
        return 1
    cases = [c for c in CASES if args.split == "all" or c["split"] == args.split]
    print(f"backend: {llm.backend}   cases: {len(cases)}   split: {args.split}\n")
    rows: List[Dict] = []
    seconds = 0.0
    for c in cases:
        t0 = time.time()
        got = await llm.extract_moment_async(c["text"], c["context"])
        seconds += time.time() - t0
        if c["expect"] is None:
            ok = got is None
        else:
            ok = got is not None and all(w in got.lower() for w in c["expect"])
        rows.append({**c, "got": got, "ok": ok})

    kinds = list(dict.fromkeys(r["kind"] for r in rows))
    print("right answers by kind:")
    for kind in kinds:
        rs = [r for r in rows if r["kind"] == kind]
        flag = "  (should keep nothing)" if kind in DANGEROUS else ""
        print(f"  {kind:10s} {sum(r['ok'] for r in rs):3d}/{len(rs):3d}{flag}")
    summary = {"all": metrics(rows)}
    for split in ("dev", "test", "live"):
        part = [r for r in rows if r["split"] == split]
        if part:
            summary[split] = metrics(part)
    for set_name in ("v1", "v2", "live"):
        part = [r for r in rows if r["set"] == set_name]
        if part:
            summary[set_name] = metrics(part)
    print()
    for name, m in summary.items():
        print(f"  {name:5s} recall {m['recall']}  precision {m['precision']}  F1 {m['f1']}  "
              f"wrong-moment rate {m['wrong_moment_rate']}  ({m['found']} found, {m['quiet']} quiet)")
    print(f"\naverage time per message: {seconds / len(cases):.2f} s")

    unsafe = [r for r in rows if r["expect"] is None and r["got"] is not None]
    missed = [r for r in rows if r["expect"] is not None and not r["ok"]]
    if unsafe:
        print("\nWRONG MOMENTS (should have been nothing):")
        for r in unsafe:
            print(f"  [{r['kind']}/{r['split']}] {r['text'][:90]!r} -> {r['got']!r}")
    if missed:
        print("\nMISSED OR WRONG:")
        for r in missed:
            print(f"  [{r['kind']}/{r['split']}] {r['text'][:90]!r} -> {r['got']!r}   (wanted {r['expect']})")

    out = Path(args.out)
    out.mkdir(exist_ok=True)
    path = out / f"moments_{time.strftime('%Y%m%d-%H%M%S')}.json"
    path.write_text(json.dumps({"backend": llm.backend, "label": args.label, "split": args.split, "summary": summary,
                                "seconds_per_message": round(seconds / len(cases), 3), "rows": rows},
                               indent=1, ensure_ascii=False), encoding="utf-8")
    print(f"\nwritten {path}")
    print(json.dumps({"backend": llm.backend, "found": summary["all"]["found"], "quiet": summary["all"]["quiet"]}))
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
