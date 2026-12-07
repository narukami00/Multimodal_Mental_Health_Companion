"""Tests for Sol-initiated conversations opened from a journal entry (`journal.open`)."""
import asyncio
import json
from types import SimpleNamespace

import pytest

from llm_service import LlmService
from session import Session


class _FakeWs:
    def __init__(self):
        self.sent = []

    async def send_text(self, text: str):
        self.sent.append(json.loads(text))

    async def send_bytes(self, data: bytes):
        pass


class _FakeLlm:
    model_id = "fake-llm"

    def __init__(self):
        self.calls = []
        self._real = LlmService(model_id="fake-llm")

    def build_messages(self, user_message, **kwargs):
        msgs = self._real.build_messages(user_message, **kwargs)
        self.calls.append({"user_message": user_message, "kwargs": kwargs, "messages": msgs})
        return msgs

    async def generate_stream_async(self, messages, max_new_tokens=120, cancel=None):
        yield "That sounds like a lot to carry today. What part of it is still sitting heaviest on your mind?"

    def fallback_suggestions(self, generated, user_text):
        return ["Tell me more"]


class _FakeTts:
    name = "mock"
    is_ready = False
    default_sample_rate = 24000


class _FakeEmotion:
    enabled = True
    usable = True
    called = False

    async def text(self, *args, **kwargs):
        self.called = True
        return None

    async def reset(self, *args, **kwargs):
        pass


@pytest.mark.asyncio
async def test_journal_open_prompts_sol_with_confirmed_mood_and_no_extra_emotion_call():
    ws = _FakeWs()
    llm = _FakeLlm()
    emo = _FakeEmotion()
    sess = Session(ws, stt=SimpleNamespace(), llm=llm, tts=_FakeTts(), session_id="s_journal", emotion=emo)

    await sess._h_journal_open({
        "turn_id": "jopen_1",
        "text": "I felt drained after the presentation even though it went okay.",
        "mood": "Tender",
    })
    await asyncio.gather(*list(sess._tasks))

    # Emotion server was NOT called behind the user's back
    assert emo.called is False
    # LLM received journal_opener + confirmed mood
    assert len(llm.calls) == 1
    sys_prompt = llm.calls[0]["messages"][0]["content"]
    assert "opened this new chat from a journal entry" in sys_prompt
    assert "They confirmed they were feeling: Tender." in sys_prompt
    assert "presentation" in llm.calls[0]["messages"][-1]["content"]

    # Streamed llm_start + llm_done cleanly, with NO fake `echo` message
    types_sent = [m["type"] for m in ws.sent]
    assert "echo" not in types_sent
    assert "llm_start" in types_sent
    assert "llm_done" in types_sent
    # Conversation history now holds the journal context + Sol's opener for follow-up turns
    assert len(sess.history) == 2
    assert sess.history[0]["role"] == "user"
    assert sess.history[1]["role"] == "assistant"


@pytest.mark.asyncio
async def test_journal_open_without_confirmed_mood_omits_mood_line():
    ws = _FakeWs()
    llm = _FakeLlm()
    sess = Session(ws, stt=SimpleNamespace(), llm=llm, tts=_FakeTts(), session_id="s_nomood", emotion=_FakeEmotion())

    await sess._h_journal_open({
        "turn_id": "jopen_2",
        "text": "Quiet morning walk before work.",
    })
    await asyncio.gather(*list(sess._tasks))

    sys_prompt = llm.calls[0]["messages"][0]["content"]
    assert "They confirmed they were feeling:" not in sys_prompt


@pytest.mark.asyncio
async def test_journal_open_still_runs_safety_gate_before_llm():
    ws = _FakeWs()
    llm = _FakeLlm()
    sess = Session(ws, stt=SimpleNamespace(), llm=llm, tts=_FakeTts(), session_id="s_crisis", emotion=_FakeEmotion())

    await sess._h_journal_open({
        "turn_id": "jopen_crisis",
        "text": "I want to kill myself tonight.",
        "mood": "Wobbly",
    })
    await asyncio.gather(*list(sess._tasks))

    # Urgent crisis text must trigger safety.alert and NEVER invoke the LLM!
    assert len(llm.calls) == 0
    assert any(m.get("type") == "safety.alert" for m in ws.sent)
    assert any(m.get("type") == "llm_done" for m in ws.sent)


@pytest.mark.asyncio
async def test_journal_open_rejects_empty_text():
    ws = _FakeWs()
    llm = _FakeLlm()
    sess = Session(ws, stt=SimpleNamespace(), llm=llm, tts=_FakeTts(), session_id="s_empty", emotion=_FakeEmotion())

    await sess._h_journal_open({"turn_id": "jopen_empty", "text": "   "})
    assert len(llm.calls) == 0
    assert ws.sent[0]["type"] == "error"
    assert ws.sent[0]["code"] == "empty_journal"
