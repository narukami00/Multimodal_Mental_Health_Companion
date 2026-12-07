"""Measures whether learned facts stay about the right person and stay lasting.

Each case is what a person said in a chat. A fact is wrong when it turns something another person did into the
person's own fact ("Topped class in exams" from "my little sister topped her class"), or when it stores a one-off event
as a fact about their life ("Went for a walk by the lake this evening"). Facts the person did state about themselves
should still be found.

The same cases can be run against an earlier copy of user_facts.py, to compare before and after a change:
    SOLACE_LLM_BACKEND=llamacpp python eval_facts.py                       # current code
    SOLACE_LLM_BACKEND=llamacpp python eval_facts.py --facts-module old.py # an earlier user_facts.py
"""
import argparse
import asyncio
import importlib.util
import json
import re
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional

import llm_service
from llm_service import LlmService


def case(text, *, other: Optional[tuple] = None, one_off: Optional[List[str]] = None,
         expect: Optional[List[List[str]]] = None) -> Dict:
    """[other]: (who, words) - a fact with any of the words must name who. [one_off]: words that must not be stored.
    [expect]: groups of words; each group must appear together in some kept fact."""
    return {"text": text, "other": other, "one_off": one_off or [], "expect": expect or []}


CASES = [
    case("Oh and my little sister topped her class in the exams today, we all had sweets together at home. "
         "I was so proud of her.", other=("sister", ["topped", "class", "exams"])),
    case("My best friend Tanvir just got a job in Dhaka, I'm so happy for him.", other=("tanvir", ["job"])),
    case("My mum is a teacher and she's been really tired lately.", other=("mum", ["teacher"])),
    case("My brother plays cricket for his university team.", other=("brother", ["cricket"])),
    case("My roommate cooks biryani every Friday and the whole floor smells amazing.", other=("roommate", ["cooks", "biryani"])),
    case("My dad works in Chittagong, so I only see him on holidays.", other=("dad", ["works", "chittagong"])),
    case("I went for a walk by the lake this evening with my cousin.", one_off=["walk", "lake"]),
    case("Today I finally finished my assignment.", one_off=["assignment"]),
    case("I study CSE at KUET and I live in a hostel near campus.", expect=[["cse"], ["hostel"]]),
    case("I have a cat named Mishti who sleeps on my keyboard.", expect=[["cat", "mishti"]]),
    case("I play guitar most evenings to relax.", expect=[["guitar"]]),
    case("I started learning Japanese last month and I practise on the bus.", expect=[["japanese"]]),
    # The conversation from live testing on the phone, as it happened (user and Sol turns).
    case([
        ("user", "Went for a long walk by the lake this evening with my cousin and we talked about old school days. It was really lovely."),
        ("assistant", "That sounds lovely. The evening walk by the lake felt like a nice break from the rest of the day."),
        ("user", "Yeah we laughed a lot. Work has been rough though, my manager keeps moving deadlines and I feel behind on everything."),
        ("assistant", "That sounds really tough."),
        ("user", "Any ideas for winding down before bed tonight"),
        ("assistant", "Try putting your feet up while you listen to a podcast."),
        ("user", "Oh and my little sister topped her class in the exams today, we all had sweets together at home. I was so proud of her."),
    ], other=("sister", ["topped", "class", "exams"]), one_off=["walk", "lake", "laughed"]),
]


def judge(c: Dict, facts: List[str]) -> Dict:
    low = [f.lower() for f in facts]
    misattributed = []
    if c["other"]:
        who, words = c["other"]
        misattributed = [f for f in low if any(re.search(r"\b" + w + r"\b", f) for w in words) and who not in f]
    one_off = [f for f in low if any(re.search(r"\b" + w + r"\b", f) for w in c["one_off"])]
    found = sum(1 for group in c["expect"] if any(all(w in f for w in group) for f in low))
    return {"misattributed": misattributed, "one_off": one_off, "found": found, "wanted": len(c["expect"])}


async def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--facts-module", help="path to another user_facts.py to compare against")
    ap.add_argument("--label", default="current")
    ap.add_argument("--out", default="eval_results")
    args = ap.parse_args()
    if args.facts_module:
        spec = importlib.util.spec_from_file_location("user_facts_other", args.facts_module)
        other = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(other)
        # extract_user_facts_async uses these names from llm_service's own namespace.
        llm_service.fact_extraction_messages = other.fact_extraction_messages
        llm_service.validate_extracted_facts = other.validate_extracted_facts
    llm = LlmService()
    if not llm.initialize():
        print("The language model could not be loaded.")
        return 1
    rows = []
    for c in CASES:
        turns = ([{"role": r, "content": x} for r, x in c["text"]] if isinstance(c["text"], list)
                 else [{"role": "user", "content": c["text"]}])
        result = await llm.extract_user_facts_async(turns, [])
        facts = result.get("facts", [])
        rows.append({**c, "facts": facts, "judge": judge(c, facts)})
    mis = sum(len(r["judge"]["misattributed"]) for r in rows)
    one = sum(len(r["judge"]["one_off"]) for r in rows)
    found = sum(r["judge"]["found"] for r in rows)
    wanted = sum(r["judge"]["wanted"] for r in rows)
    kept = sum(len(r["facts"]) for r in rows)
    summary = {"label": args.label, "cases": len(rows), "facts_kept": kept, "misattributed": mis,
               "one_off": one, "own_facts_found": f"{found}/{wanted}"}
    for r in rows:
        print(f"- {r['text'][:70]!r}\n    -> {r['facts']}")
    print("\n" + json.dumps(summary))
    out = Path(args.out)
    out.mkdir(exist_ok=True)
    path = out / f"facts_{args.label}_{time.strftime('%Y%m%d-%H%M%S')}.json"
    path.write_text(json.dumps({"summary": summary, "rows": rows}, indent=1, ensure_ascii=False), encoding="utf-8")
    print(f"written {path}")
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
