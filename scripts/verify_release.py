#!/usr/bin/env python3
"""Run local model-free checks corresponding to the public CI jobs.

Install the companion CI dependencies and Flutter first. Docker Compose smoke
is a separate CI job and is not started by this script. The historical teacher
checks are opt-in and require emotion_server/requirements-ci.txt.
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


@dataclass
class CheckResult:
    name: str
    status: str  # PASS | FAIL | SKIPPED
    duration_s: float
    detail: str = ""


def _resolve_bin(name: str) -> str:
    if platform.system() == "Windows":
        for ext in (".bat", ".cmd", ".exe"):
            found = shutil.which(f"{name}{ext}")
            if found:
                return found
    return shutil.which(name) or name


def _run(
    name: str,
    cmd: list[str],
    cwd: Path,
    env: dict[str, str] | None = None,
) -> CheckResult:
    print(f"\n=== [{name}] ({cwd.relative_to(ROOT) if cwd != ROOT else '.'}) ===")
    print("+", " ".join(cmd))
    t0 = time.monotonic()
    try:
        proc = subprocess.run(cmd, cwd=str(cwd), env={**os.environ, **env} if env else None)
    except OSError as exc:
        return CheckResult(name=name, status="FAIL", duration_s=time.monotonic() - t0, detail=str(exc))
    dt = time.monotonic() - t0
    status = "PASS" if proc.returncode == 0 else "FAIL"
    return CheckResult(name=name, status=status, duration_s=dt, detail=f"exit={proc.returncode}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--skip-flutter-tests",
        action="store_true",
        help="Run flutter analyze but skip flutter test for a quick smoke check.",
    )
    parser.add_argument(
        "--legacy", action="store_true",
        help="Also run the historical emotion server unit and mock endpoint checks.",
    )
    parser.add_argument(
        "--verify-assets",
        action="store_true",
        help="Also run emotion_server/check_assets.py --verify-hashes --face.",
    )
    args = parser.parse_args()

    flutter_bin = _resolve_bin("flutter")
    py_bin = sys.executable
    results: list[CheckResult] = []

    results.append(_run("Companion model-free tests", [py_bin, "-m", "pytest", "-q"], ROOT / "companion_server"))
    results.append(_run("Personal pairing and control panel", [py_bin, "-m", "pytest", "-q", "solace_control"], ROOT))
    results.append(_run("Memory and priority-gate benchmark smoke", [py_bin, "benchmark_memory.py", "--step-ms", "15"], ROOT / "companion_server"))

    if args.legacy:
        results.append(_run("Legacy emotion server unit tests", [py_bin, "-m", "unittest", "discover", "-s", ".", "-p", "test_*.py"], ROOT / "emotion_server"))
        smoke = """from fastapi.testclient import TestClient
import emotion_api
with TestClient(emotion_api.app) as client:
    h = client.get('/healthz')
    assert h.status_code == 200 and h.json()['mock'] is True, h.text
    r = client.post('/v1/emotion/text', json={'session_id': 'ci', 'text': 'Feeling calmer today'})
    assert r.status_code == 200, r.text
"""
        results.append(_run("Legacy emotion server mock endpoints", [py_bin, "-c", smoke], ROOT / "emotion_server", {"EMOTION_MOCK": "1"}))
    else:
        results.append(CheckResult("Legacy emotion server checks", "SKIPPED", 0.0, "Pass --legacy to run historical teacher checks."))

    if args.verify_assets:
        results.append(_run("Legacy emotion server asset manifest", [py_bin, "check_assets.py", "--verify-hashes", "--face"], ROOT / "emotion_server"))
    else:
        results.append(CheckResult("Legacy emotion server asset manifest", "SKIPPED", 0.0, "Pass --verify-assets with configured legacy assets."))

    results.append(_run("Flutter dependencies", [flutter_bin, "pub", "get"], ROOT / "mobile_application"))
    results.append(_run("Flutter static analysis", [flutter_bin, "analyze"], ROOT / "mobile_application"))
    if args.skip_flutter_tests:
        results.append(CheckResult("Flutter test suite", "SKIPPED", 0.0, "Skipped via --skip-flutter-tests."))
    else:
        results.append(_run("Flutter test suite", [flutter_bin, "test"], ROOT / "mobile_application"))
    print("Docker Compose mock smoke is a separate CI job; not run by this script.")

    print("\n================ VERIFICATION SUMMARY ================")
    failed = 0
    for r in results:
        if r.status == "FAIL":
            failed += 1
        note = f" ({r.detail})" if r.detail else ""
        print(f"[{r.status:7s}] {r.name:<48s} {r.duration_s:6.1f}s{note}")

    return 1 if failed > 0 else 0


if __name__ == "__main__":
    raise SystemExit(main())
