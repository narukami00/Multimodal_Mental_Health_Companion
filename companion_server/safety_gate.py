"""Deterministic crisis-language gate for the companion server.

Runs on every final user text (typed or transcribed), independently of the optional emotion service: it never reads an emotion
estimate, so an estimate (or a dead service) cannot weaken it.  Returns a level only, never the matched words.
Phrases live in `safety_phrases.json` (single source, meant to be shared with the app's screener).
"""
import json
import os
import re
import unicodedata
from pathlib import Path
from typing import Optional

URGENT = "urgent_support"
SUPPORT = "support_suggested"
COOLDOWN_TURNS = 3  # after an urgent turn, the next turns also get no emotion cue

_PATH = Path(os.environ.get("SOLACE_SAFETY_PHRASES", Path(__file__).with_name("safety_phrases.json")))
_DATA = json.loads(_PATH.read_text(encoding="utf-8"))
DEFAULT_COUNTRY: str = _DATA["default_country"]


def crisis_reply(country: Optional[str] = None, spoken: bool = False) -> str:
    """The fixed supportive text for an urgent turn: the country's local resources, or a generic text without numbers when the
    country is unknown. `spoken=True` writes the numbers out as words so the voice reads them digit by digit."""
    entry = _DATA["countries"].get((country or DEFAULT_COUNTRY).upper()) or _DATA["generic"]
    return entry["spoken" if spoken else "reply"]


ENABLED = os.environ.get("SOLACE_SAFETY_GATE", "on").lower() != "off"


_APOSTROPHES = frozenset("’‘ʼ′`´")


def normalize(text: str) -> str:
    """NFKC (fullwidth and compatibility forms fold to plain letters), lowercase, apostrophe look-alikes straightened, and
    FORMAT characters (zero-width space/joiners, soft hyphen, word joiner, BOM: category Cf) DELETED so they cannot split a
    phrase. Keep letters, COMBINING MARKS and digits of any script plus space and apostrophe (Python's \\w drops Bangla vowel
    signs such as া and ে, which split every Bangla word); every other character becomes a space; collapse spaces."""
    out = []
    for ch in unicodedata.normalize("NFKC", text).lower():
        if ch in _APOSTROPHES:
            out.append("'")
        elif unicodedata.category(ch) == "Cf":
            continue
        elif ch == "'" or ch.isspace() or unicodedata.category(ch)[0] in "LMN":
            out.append(ch)
        else:
            out.append(" ")
    return re.sub(r"\s+", " ", "".join(out)).strip()


# phrases go through the same normalisation, so a phrase and a message can never differ only in form
_URGENT = tuple(p for p in (normalize(x) for x in _DATA["urgent"]) if p)
_SUPPORT = tuple(p for p in (normalize(x) for x in _DATA["support"]) if p)


def assess(text: str) -> Optional[str]:
    """'urgent_support', 'support_suggested' or None."""
    if not ENABLED or not text:
        return None
    t = normalize(text)
    if any(p in t for p in _URGENT):
        return URGENT
    if any(p in t for p in _SUPPORT):
        return SUPPORT
    return None
