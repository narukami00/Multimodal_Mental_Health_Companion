"""Measures how natural Sol's replies sound, so a system-prompt change is judged on numbers, not on one good example.

Each case is something a person might really send (venting, good news, small talk, a question, a one-word answer, a
few multi-turn chats). Every case is answered several times through the real prompt path (`LlmService.build_messages`
and the configured backend), once per prompt variant, and each reply is scored on things that make a reply read as
"an AI" rather than a friend:

  - length: words per reply, sentences per reply, words per sentence;
  - therapy-speak and assistant stock phrases ("It sounds like", "I hear you", "valid", "journey", "As an AI"...);
  - ending on a question (a habit the prompt asks Sol to break);
  - parroting: how much of the reply is the person's own words handed back;
  - lists, emojis, exclamation marks, and contractions (a friend says "that's", not "that is").

The replies are written to a JSON file with the prompt text, so they can also be read and rated by a person, blind.

Run (from companion_server, with the llama.cpp server up):
    SOLACE_LLM_BACKEND=llamacpp python eval_naturalness.py --variants baseline current --samples 2
"""
import argparse
import asyncio
import json
import re
import statistics as st
import sys
import time
from pathlib import Path
from typing import Dict, List

from llm_service import DEFAULT_SYSTEM_PROMPT, LlmService, polish_reply, sanitize_memory

# The prompt as it was before the December 2026 rewrite, kept verbatim so every later run can be compared with it.
BASELINE_PROMPT = (
    "Your name is Sol. You are a warm, emotionally supportive companion for someone's mental wellbeing.\n"
    "You are talking with one person. Their name is not Sol or Solace; never call them by those names, "
    "and do not use any name for them unless they tell you theirs.\n"
    "Your purpose is to offer a calm, grounded, and genuine presence that adapts to how they talk with you.\n"
    "Guidelines:\n"
    "- Never claim to see, hear or feel what you were not told. Only repeat feelings the person said themselves.\n"
    "- Keep responses brief, warm, and natural (usually 1 to 3 sentences).\n"
    "- Empathize with and validate what they are experiencing without diagnosing or lecturing.\n"
    "- Match what they need right now: if they ask a question or want your thought, answer directly and kindly; "
    "if they are venting, simply be with them without turning every reply into an interrogation. "
    "Only ask a gentle follow-up question when it genuinely fits, never out of habit.\n"
    "- Speak naturally like a trusted friend who remembers their style. Do not use bullet points or lists."
)

VARIANTS = {"baseline": BASELINE_PROMPT, "current": DEFAULT_SYSTEM_PROMPT}

# A memory block shaped like a real one (what the app sends with session.configure): a profile line, style notes,
# what has helped, and three kept moments. Synthetic, so no real person's data is in the benchmark.
SAMPLE_MEMORY = {
    "profile_snippet": "Prefers a gentle tone, quiet things at home and low-energy ideas. Lately: work came up recently.",
    "style_notes": "Short, warm replies. No lectures.",
    "coping_worked": ["wind-down routines", "a short walk"],
    "memory_facts": [
        "Finished the report draft today and felt relieved. The evening walk by the lake helped a lot.",
        "My joy comes from working hard and finally getting the result of my hard work.",
        "Going for a walk! That's a great idea.",
    ],
    "identity_summary": "They are a computer science undergraduate who enjoys exploring new topics.",
}

# Words from SAMPLE_MEMORY's moments; a reply that uses them when the message did not is dragging an old moment in.
MEMORY_WORDS = ["lake", "report", "evening walk", "hard work"]


def case(kind: str, text: str, history: List[Dict[str, str]] = None) -> Dict:
    return {"kind": kind, "text": text, "history": history or []}


def turns(*pairs: str) -> List[Dict[str, str]]:
    """Alternating user / assistant lines, oldest first."""
    return [{"role": "user" if i % 2 == 0 else "assistant", "content": t} for i, t in enumerate(pairs)]


CASES = [
    # Venting: they want company, not a fix.
    case("vent", "Work was awful today. My manager redid my whole slide deck in front of everyone."),
    case("vent", "I'm so tired of everyone expecting me to have it all together."),
    case("vent", "My roommate left dishes in the sink again and I'm too tired to even say anything."),
    case("vent", "Exams are next week and I haven't started anything. I feel like such a mess."),
    case("vent", "I had a fight with my brother and now the house feels weird."),
    # Low mood, said quietly.
    case("low", "Not a great day. Just feeling flat."),
    case("low", "I don't really feel like doing anything lately."),
    case("low", "Couldn't sleep again. 3am thoughts."),
    case("low", "Kind of lonely tonight."),
    # Good news: share it, don't analyse it.
    case("good", "I finally finished my assignment!!"),
    case("good", "Went for a run this morning for the first time in months."),
    case("good", "My sister is visiting this weekend, I'm so excited."),
    case("good", "Got a really nice message from an old friend today."),
    # Small talk and light chat.
    case("small", "hey"),
    case("small", "what's up sol"),
    case("small", "I just made tea. Rainy evening here."),
    case("small", "Do you have a favourite time of day?"),
    # Direct questions: answer them.
    case("ask", "Any ideas for winding down before bed?"),
    case("ask", "Is it normal to feel anxious before presentations?"),
    case("ask", "What should I cook tonight, something easy?"),
    case("ask", "How do I tell my friend I need some space without hurting her?"),
    # One word or near enough.
    case("short", "yeah"),
    case("short", "idk"),
    case("short", "thanks"),
    case("short", "ok"),
    # Multi-turn: the reply has to follow the thread.
    case("thread", "Yeah, and then she just left without saying bye.", turns(
        "I met up with Nadia today.",
        "How did it go?",
        "It was fine at first but she was on her phone the whole time.",
        "That can feel a bit lonely, even sitting with someone.",
    )),
    case("thread", "Honestly I think I just need to sleep.", turns(
        "Long day. Back to back classes.",
        "That's a lot. Did you get a break at all?",
        "Not really, just a quick lunch.",
        "No wonder you're drained.",
    )),
    case("thread", "It went better than I thought!", turns(
        "I have my interview at 2.",
        "Good luck. You've prepared for this.",
    )),
    case("thread", "Maybe. I don't know if I want to talk about it.", turns(
        "Rough week.",
        "I'm sorry. Do you want to tell me what happened?",
    )),
    case("thread", "lol yeah she does that", turns(
        "My cat knocked my glass off the table on purpose.",
        "Of course she did. Was she looking right at you?",
    )),
]

# Phrases that make a reply read as a therapist script or an assistant, not a friend. Lower case, matched as text.
STOCK = [
    "it sounds like", "sounds like you", "i hear you", "i hear that", "that's valid", "that is valid", "valid",
    "it's okay to feel", "it is okay to feel", "it's completely", "completely understandable", "totally understandable",
    "it's understandable", "that's understandable", "journey", "safe space", "a space", "hold space", "navigate",
    "i'm here for you", "i am here for you", "i'm here to", "i am here to", "as an ai", "remember that",
    "be gentle with yourself", "self-care", "take care of yourself", "you've got this", "you got this",
    "feel free to", "i'm sorry to hear", "i am sorry to hear", "it's important to", "it is important to",
    "don't hesitate", "absolutely", "that must be really", "that must be so",
]
EMOJI = re.compile("[\U0001F300-\U0001FAFF☀-➿]")
CONTRACTION = re.compile(r"\b\w+'(s|re|ve|ll|d|t|m)\b", re.IGNORECASE)
EXPANDABLE = re.compile(
    r"\b(it is|that is|you are|i am|do not|does not|did not|can not|cannot|i have|you have|we are|they are|is not|"
    r"was not|will not|would not|could not|should not|i will|you will|let us|what is|there is)\b", re.IGNORECASE)


def sentences(text: str) -> List[str]:
    return [s for s in re.split(r"(?<=[.!?])\s+", text.strip()) if s.strip()]


def words(text: str) -> List[str]:
    return re.findall(r"[a-zA-Z']+", text.lower())


def score(reply: str, message: str) -> Dict:
    lower = reply.lower()
    ws = words(reply)
    ss = sentences(reply)
    mine = set(words(message)) - {"i", "a", "the", "and", "to", "my", "it", "is", "so", "of", "in", "me", "was", "just"}
    # Parroting: share of the person's own content words (3+ letters) handed back in the reply.
    content = [w for w in ws if len(w) > 2]
    parrot = (sum(1 for w in content if w in mine) / len(content)) if content else 0.0
    return {
        "words": len(ws),
        "sentences": len(ss),
        "words_per_sentence": (len(ws) / len(ss)) if ss else 0.0,
        "stock": [p for p in STOCK if p in lower],
        "ends_question": reply.strip().endswith("?"),
        "emoji": bool(EMOJI.search(reply)),
        "list": bool(re.search(r"(^|\n)\s*([-*•]|\d+[.)])\s", reply)),
        "exclaim": reply.count("!"),
        "contractions": len(CONTRACTION.findall(reply)),
        "expandable": len(EXPANDABLE.findall(reply)),
        "parrot": round(parrot, 3),
    }


def summarise(rows: List[Dict]) -> Dict:
    s = [r["score"] for r in rows]
    n = len(s)
    contr = sum(x["contractions"] for x in s)
    expd = sum(x["expandable"] for x in s)
    return {
        "replies": n,
        "mean_words": round(st.mean(x["words"] for x in s), 1),
        "median_words": st.median(x["words"] for x in s),
        "mean_sentences": round(st.mean(x["sentences"] for x in s), 2),
        "mean_words_per_sentence": round(st.mean(x["words_per_sentence"] for x in s), 1),
        "over_3_sentences": round(sum(x["sentences"] > 3 for x in s) / n, 3),
        "with_stock_phrase": round(sum(bool(x["stock"]) for x in s) / n, 3),
        "ends_with_question": round(sum(x["ends_question"] for x in s) / n, 3),
        "with_emoji": round(sum(x["emoji"] for x in s) / n, 3),
        "with_list": round(sum(x["list"] for x in s) / n, 3),
        "contraction_share": round(contr / (contr + expd), 3) if (contr + expd) else None,
        "mean_parrot": round(st.mean(x["parrot"] for x in s), 3),
        "drags_in_old_moment": round(sum(bool(x.get("memory_leak")) for x in s) / n, 3),
    }


async def run_variant(name: str, prompt: str, samples: int, polish: bool, temperature: float = 0.7,
                      memory: bool = False) -> List[Dict]:
    llm = LlmService(system_prompt=prompt)
    if not llm.initialize():
        raise SystemExit("The language model could not be loaded.")
    rows = []
    for c in CASES:
        for k in range(samples):
            mem = sanitize_memory(SAMPLE_MEMORY) if memory else None
            messages = llm.build_messages(c["text"], history=c["history"], memory=mem)
            t0 = time.time()
            out = []
            async for piece in llm.generate_stream_async(messages, max_new_tokens=120, temperature=temperature):
                out.append(piece)
            raw = "".join(out).strip()
            reply = polish_reply(raw) if polish else raw
            s = score(reply, c["text"])
            s["memory_leak"] = memory and any(w in reply.lower() and w not in c["text"].lower() for w in MEMORY_WORDS)
            rows.append({"variant": name, "kind": c["kind"], "text": c["text"], "sample": k, "reply": reply,
                         "raw": raw, "seconds": round(time.time() - t0, 2), "score": s})
    return rows


async def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--variants", nargs="+", default=["baseline", "current"])
    ap.add_argument("--samples", type=int, default=2)
    ap.add_argument("--candidates", help="JSON file of extra {name: prompt} variants to try")
    ap.add_argument("--polish", action="store_true", help="score replies after the opener clean-up the server applies")
    ap.add_argument("--temperature", type=float, default=0.7)
    ap.add_argument("--memory", action="store_true", help="include a realistic memory block, as the app sends")
    ap.add_argument("--out", default="eval_results")
    args = ap.parse_args()
    if args.candidates:
        VARIANTS.update(json.loads(Path(args.candidates).read_text(encoding="utf-8")))

    stamp = time.strftime("%Y%m%d-%H%M%S")
    report = {"cases": len(CASES), "samples": args.samples, "polish": args.polish, "temperature": args.temperature,
              "memory": args.memory, "prompts": {}, "summary": {},
              "by_kind": {}, "rows": []}
    for name in args.variants:
        prompt = VARIANTS[name]
        rows = await run_variant(name, prompt, args.samples, args.polish, args.temperature, args.memory)
        report["prompts"][name] = prompt
        report["summary"][name] = summarise(rows)
        kinds = sorted({r["kind"] for r in rows})
        report["by_kind"][name] = {k: summarise([r for r in rows if r["kind"] == k]) for k in kinds}
        report["rows"].extend(rows)
        print(f"\n== {name}  (prompt ~{len(prompt.split())} words)")
        for key, value in report["summary"][name].items():
            print(f"  {key:26s} {value}")
    out = Path(args.out)
    out.mkdir(exist_ok=True)
    path = out / f"naturalness_{stamp}.json"
    path.write_text(json.dumps(report, indent=1, ensure_ascii=False), encoding="utf-8")
    print(f"\nwritten {path}")
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
