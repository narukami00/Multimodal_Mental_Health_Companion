"""Launch the local control panel from an isolated environment."""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import shutil
import threading
import time
import urllib.request
import venv
import webbrowser

ROOT = Path(__file__).resolve().parents[1]


def open_panel():
    url = "http://127.0.0.1:8787"
    for _ in range(40):
        try:
            with urllib.request.urlopen(url + "/api/config", timeout=1) as response:
                if response.status == 200:
                    webbrowser.open(url)
                    return
        except OSError:
            time.sleep(0.5)


def install_voice():
    """Fetch sherpa-onnx Kokoro v1.0 only when requested. Never overwrite a voice."""
    name = "kokoro-multi-lang-v1_0"
    parent = ROOT / "companion_server" / "models" / "tts"
    parent.mkdir(parents=True, exist_ok=True)
    target = parent / name
    files = {"model.onnx", "tokens.txt", "voices.bin", "lexicon-us-en.txt"}
    if target.exists():
        if not all((target / f).is_file() for f in files) or not (target / "espeak-ng-data").is_dir():
            raise SystemExit(f"Existing voice folder looks incomplete. Check {target}")
        return
    url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/" + name + ".tar.bz2"
    print("Downloading the optional Kokoro voice from sherpa-onnx ...", flush=True)
    with tempfile.TemporaryDirectory(dir=parent) as tmp:
        staging = Path(tmp)
        total = 0
        with urllib.request.urlopen(url, timeout=120) as response, tarfile.open(fileobj=response, mode="r|bz2") as archive:
            for member in archive:
                parts = member.name.removeprefix("./").split("/")
                if not member.isfile() or len(parts) < 2 or parts[0] != name:
                    continue
                if parts[1] not in files and parts[1] != "espeak-ng-data":
                    continue
                if any(part in ("", ".", "..") or ":" in part or chr(92) in part for part in parts):
                    raise ValueError("Unexpected voice archive path")
                total += member.size
                if total > 1024 ** 3:
                    raise ValueError("Unexpected voice archive size")
                dest = staging.joinpath(*parts)
                dest.parent.mkdir(exist_ok=True, parents=True)
                with archive.extractfile(member) as src, dest.open("xb") as out:
                    shutil.copyfileobj(src, out)
        candidate = staging / name
        if not all((candidate / f).is_file() for f in files) or not (candidate / "espeak-ng-data").is_dir():
            raise ValueError("Unexpected voice archive contents")
        candidate.rename(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--voice", action="store_true", help="Download the optional local Kokoro voice")
    mode.add_argument("--demo", action="store_true", help="Model-free protocol demonstration")
    parser.add_argument("--no-browser", action="store_true")
    args = parser.parse_args()
    folder = ROOT / (".solace-venv-demo" if args.demo else ".solace-venv")
    python = folder / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
    requirements = ROOT / "companion_server" / ("requirements-ci.txt" if args.demo else "requirements.txt")
    if not python.exists():
        venv.create(folder, with_pip=True)
    stamp = folder / ".dependencies"
    digest = hashlib.sha256(requirements.read_bytes()).hexdigest()
    if not stamp.exists() or stamp.read_text() != digest:
        subprocess.run([str(python), "-m", "pip", "install", "-r", str(requirements)], check=True)
        stamp.write_text(digest)
    if args.voice:
        install_voice()
    env = dict(os.environ, SOLACE_PANEL_PYTHON=str(python), SOLACE_PANEL_DEMO=str(int(args.demo)))
    if not args.no_browser:
        threading.Thread(target=open_panel, daemon=True).start()
    return subprocess.call([str(python), "-m", "solace_control.app"], env=env, cwd=ROOT)


if __name__ == "__main__":
    sys.exit(main())
