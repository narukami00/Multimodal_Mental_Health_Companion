"""Pytest collection rules for the companion server.

`python -m pytest` runs every model-free suite. Two kinds of test files need more than that and are left out unless
asked for:

* live-server scripts that talk to a companion already running on 127.0.0.1:8000 (SOLACE_LIVE_TESTS=1), and
* tests that load real speech models or a local recording (SOLACE_MODEL_TESTS=1).

test_cuda_libs.py needs ctranslate2 (installed with faster-whisper) and is skipped where it is missing.
"""
from __future__ import annotations

import importlib.util
import os

LIVE_SERVER_TESTS = [
    "test_audio_stream.py",
    "test_call_stream.py",
    "test_client.py",
    "test_duplex_turn.py",
    "test_phase3_vad_stt.py",
    "test_phase4_llm_streaming.py",
    "test_tts_stream.py",
]
MODEL_TESTS = ["test_stt_service.py"]

collect_ignore: list[str] = []
if os.environ.get("SOLACE_LIVE_TESTS") != "1":
    collect_ignore += LIVE_SERVER_TESTS
if os.environ.get("SOLACE_MODEL_TESTS") != "1":
    collect_ignore += MODEL_TESTS
if importlib.util.find_spec("ctranslate2") is None:
    collect_ignore.append("test_cuda_libs.py")
