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


def normalize(text: str) -> str:
    """NFC, lowercase, curly apostrophes straightened; keep letters, COMBINING MARKS and digits of any script plus space and
    apostrophe (Python's \\w drops Bangla vowel signs such as া and ে, which split every Bangla word); collapse spaces."""
    text = unicodedata.normalize("NFC", text).lower().replace("’", "'").replace("‘", "'")
    text = "".join(ch if ch == "'" or ch.isspace() or unicodedata.category(ch)[0] in "LMN" else " " for ch in text)
    return re.sub(r"\s+", " ", text).strip()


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
