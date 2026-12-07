"""Configuration management and local environment auto-discovery for Solace Server Control Panel."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sys
import tempfile
import threading
from typing import Any, Dict, List, Optional

REPO_ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = Path(__file__).resolve().parent / "config.json"
_CONFIG_LOCK = threading.RLock()


def _write_config_atomic(config_path: Path, data: Dict[str, Any]) -> None:
    """Atomically persist config.json so concurrent readers never see a half-written file."""
    config_path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(data, indent=2)
    fd, tmp_name = tempfile.mkstemp(prefix=".solace_cfg_", suffix=".tmp", dir=str(config_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, config_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _parse_env_file(path: Path) -> Dict[str, str]:
    out: Dict[str, str] = {}
    if not path.is_file():
        return out
    try:
        for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            out[key.strip()] = val.strip().strip('"').strip("'")
    except OSError:
        pass
    return out


def _read_firebase_project_id(repo_root: Path) -> str:
    gs = repo_root / "mobile_application" / "android" / "app" / "google-services.json"
    if gs.is_file():
        try:
            data = json.loads(gs.read_text(encoding="utf-8"))
            pid = (data.get("project_info") or {}).get("project_id")
            if isinstance(pid, str) and pid.strip():
                return pid.strip()
        except Exception:
            pass
    return os.environ.get("SOLACE_FIREBASE_PROJECT_ID", "").strip()


def _version_tuple(name: str) -> tuple:
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", name)
    if not m:
        return (0, 0, 0)
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)))


def _backend_priority(name: str) -> int:
    low = name.lower()
    if "cuda" in low:
        return 3
    if "vulkan" in low:
        return 2
    if "avx2" in low:
        return 1
    return 0


def discover_llama_backends() -> List[Dict[str, str]]:
    """Find installed llama-server executables (LM Studio backends + PATH)."""
    found: List[Dict[str, str]] = []
    seen = set()

    lm_backends = Path.home() / ".lmstudio" / "extensions" / "backends"
    if lm_backends.is_dir():
        dirs = [p for p in lm_backends.iterdir() if p.is_dir() and p.name.startswith("llama.cpp-")]
        dirs.sort(key=lambda p: (_backend_priority(p.name), _version_tuple(p.name)), reverse=True)
        for d in dirs:
            exe = d / ("llama-server.exe" if os.name == "nt" else "llama-server")
            if exe.is_file():
                key = str(exe).lower()
                if key not in seen:
                    seen.add(key)
                    found.append({"label": d.name, "path": str(exe)})

    on_path = shutil.which("llama-server")
    if on_path:
        key = str(Path(on_path)).lower()
        if key not in seen:
            seen.add(key)
            found.append({"label": "PATH (llama-server)", "path": on_path})

    return found


def scan_gguf_models(models_dir: str) -> List[Dict[str, Any]]:
    """Scan a directory (and 1 level deep) for .gguf LLM weights."""
    out: List[Dict[str, Any]] = []
    if not models_dir:
        return out
    root = Path(models_dir)
    if not root.is_dir():
        return out
    candidates: List[Path] = []
    try:
        for item in root.iterdir():
            if item.is_file() and item.suffix.lower() == ".gguf":
                candidates.append(item)
            elif item.is_dir():
                for child in item.iterdir():
                    if child.is_file() and child.suffix.lower() == ".gguf":
                        candidates.append(child)
    except OSError:
        return out

    candidates.sort(key=lambda p: p.name.lower())
    for p in candidates:
        try:
            size_mb = round(p.stat().st_size / (1024 * 1024), 1)
        except OSError:
            size_mb = 0.0
        out.append({
            "name": p.name,
            "path": str(p),
            "size_mb": size_mb,
        })
    return out


def generate_pairing_token() -> str:
    """Generate a 256-bit URL-safe random pairing key for Single-User mode."""
    return "solace_k_" + secrets.token_urlsafe(32)


def _is_strong_pairing_token(token: Any) -> bool:
    if not isinstance(token, str):
        return False
    t = token.strip()
    return len(t) >= 32 and not any(ch.isspace() for ch in t) and len(set(t)) >= 12


def discover_defaults(repo_root: Path = REPO_ROOT) -> Dict[str, Any]:
    """Build sensible auto-discovered defaults for any host (and this machine)."""
    local_env = _parse_env_file(repo_root / "emotion_server" / "local.env")
    emo_dir = repo_root / "emotion_server"
    emo_venv = emo_dir / (".venv/Scripts/python.exe" if os.name == "nt" else ".venv/bin/python")
    emo_python = local_env.get("SOLACE_EMOTION_PYTHON") or (str(emo_venv) if emo_venv.is_file() else sys.executable)
    emo_models = local_env.get("SOLACE_EMOTION_MODELS_DIR") or ""
    if not emo_models and Path(r"F:\__Downloads\models").is_dir():
        emo_models = r"F:\__Downloads\models"

    llm_models_dir = ""
    for candidate in (
        os.environ.get("SOLACE_LLM_MODELS_DIR", ""),
        str(repo_root / "models" / "llm"),
        str(repo_root / "models"),
        r"F:\__Downloads\envs\llm_models",
        str(Path.home() / ".lmstudio" / "models"),
        str(Path.home() / "models"),
    ):
        if candidate and Path(candidate).is_dir() and scan_gguf_models(candidate):
            llm_models_dir = candidate
            break
    if not llm_models_dir:
        for fallback_dir in (
            str(repo_root / "models" / "llm"),
            r"F:\__Downloads\envs\llm_models",
            str(Path.home() / ".lmstudio" / "models"),
        ):
            if Path(fallback_dir).is_dir():
                llm_models_dir = fallback_dir
                break

    ggufs = scan_gguf_models(llm_models_dir)
    llm_model_file = ggufs[0]["path"] if ggufs else ""

    backends = discover_llama_backends()
    llama_exe = backends[0]["path"] if backends else ""

    kokoro_dir = ""
    for c in (
        os.environ.get("SOLACE_KOKORO_DIR", ""),
        str(repo_root / "companion_server" / "models" / "kokoro"),
        str(repo_root / "models" / "kokoro"),
        r"F:\__Downloads\envs\tts_models\kokoro-multi-lang-v1_0",
    ):
        if c and (Path(c) / "model.onnx").is_file():
            kokoro_dir = c
            break

    phone_stt_dir = ""
    for c in (
        os.environ.get("SOLACE_PHONE_STT_DIR", ""),
        str(repo_root / "models" / "phone_stt"),
        r"F:\__Downloads\envs\stt_models\sherpa-onnx-whisper-base.en",
    ):
        if c and Path(c).is_dir():
            phone_stt_dir = c
            break

    phone_face_dir = ""
    for c in (
        os.environ.get("SOLACE_PHONE_FACE_DIR", ""),
        str(repo_root / "models" / "phone_face"),
        r"F:\__Downloads\envs\face_phone_models",
    ):
        if c and Path(c).is_dir():
            phone_face_dir = c
            break

    fb_project_id = _read_firebase_project_id(repo_root)
    env_auth_mode = os.environ.get("SOLACE_AUTH_MODE", "").strip()
    default_auth_mode = env_auth_mode if env_auth_mode in ("single_user", "firebase", "emulator") else (
        "firebase" if fb_project_id else "single_user"
    )
    env_pairing = os.environ.get("SOLACE_PAIRING_TOKEN", "").strip()

    return {
        # Hosting & Access
        "deployment_mode": "personal",  # "personal" | "organization"
        "organization_name": "Solace Self-Hosted",
        "auth_mode": default_auth_mode,
        "pairing_token": env_pairing if _is_strong_pairing_token(env_pairing) else generate_pairing_token(),
        "firebase_project_id": fb_project_id,
        "firebase_check_revoked": bool(os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()),
        "firebase_emulator_host": os.environ.get("FIREBASE_AUTH_EMULATOR_HOST", "127.0.0.1:9099"),
        "companion_host": "0.0.0.0",
        "companion_port": 8000,
        "companion_python": sys.executable,
        "cors_origins": "",
        # Emotion Engine (auto-disabled on fresh machines until emotion model weights exist)
        "emotion_enabled": bool(emo_models and Path(emo_models).is_dir()),
        "emotion_face_enabled": True,
        "emotion_port": 8766,
        "emotion_dir": str(emo_dir),
        "emotion_python": emo_python,
        "emotion_models_dir": emo_models,
        # LLM Engine (llama.cpp)
        "llm_use_llamacpp": bool(llama_exe and llm_model_file),
        "llm_port": 8081,
        "llm_models_dir": llm_models_dir,
        "llm_model_file": llm_model_file,
        "llama_server_exe": llama_exe,
        "llama_ngl": 99,
        "llama_ctx": 4096,
        "llm_fallback_hf_model": "Qwen/Qwen2.5-0.5B-Instruct",
        # Speech (STT & TTS)
        "stt_model": "base.en",
        "tts_engine": "auto",  # auto | kokoro | piper | local | mock
        "tts_local_only": True,
        "tts_threads": 6,
        "kokoro_dir": kokoro_dir,
        "phone_stt_dir": phone_stt_dir,
        "phone_face_dir": phone_face_dir,
    }


ALLOWED_CONFIG_KEYS = frozenset(discover_defaults().keys())


def load_config(config_path: Path = CONFIG_PATH, repo_root: Path = REPO_ROOT) -> Dict[str, Any]:
    with _CONFIG_LOCK:
        defaults = discover_defaults(repo_root)
        needs_persist = False
        if config_path.is_file():
            try:
                stored = json.loads(config_path.read_text(encoding="utf-8"))
                if isinstance(stored, dict):
                    for k, v in stored.items():
                        if k in defaults:
                            defaults[k] = v
            except Exception:
                # Corrupted config.json: fall back cleanly to discovered defaults.
                needs_persist = True
        else:
            needs_persist = True

        if not _is_strong_pairing_token(defaults.get("pairing_token")):
            defaults["pairing_token"] = generate_pairing_token()
            needs_persist = True
        if defaults.get("auth_mode") not in ("single_user", "firebase", "emulator"):
            defaults["auth_mode"] = "firebase" if defaults.get("firebase_project_id") else "single_user"
            needs_persist = True

        if needs_persist:
            try:
                _write_config_atomic(config_path, defaults)
            except OSError:
                pass
        return defaults


def rotate_pairing_token(config_path: Path = CONFIG_PATH, repo_root: Path = REPO_ROOT) -> Dict[str, Any]:
    with _CONFIG_LOCK:
        current = load_config(config_path, repo_root)
        current["pairing_token"] = generate_pairing_token()
        _write_config_atomic(config_path, current)
        return current


def save_config(updates: Dict[str, Any], config_path: Path = CONFIG_PATH, repo_root: Path = REPO_ROOT) -> Dict[str, Any]:
    with _CONFIG_LOCK:
        current = load_config(config_path, repo_root)
        int_fields = {"companion_port", "emotion_port", "llm_port", "llama_ngl", "llama_ctx", "tts_threads"}
        bool_fields = {"emotion_enabled", "emotion_face_enabled", "llm_use_llamacpp", "tts_local_only", "firebase_check_revoked"}
        for key, val in updates.items():
            if key not in ALLOWED_CONFIG_KEYS or key == "pairing_token":
                continue
            if key in int_fields:
                try:
                    current[key] = int(val)
                except (TypeError, ValueError):
                    continue
            elif key in bool_fields:
                current[key] = bool(val)
            else:
                current[key] = "" if val is None else str(val).strip()

        if current.get("auth_mode") not in ("single_user", "firebase", "emulator"):
            current["auth_mode"] = "single_user"
        if not _is_strong_pairing_token(current.get("pairing_token")):
            current["pairing_token"] = generate_pairing_token()

        # Clamp ports to valid user range
        for pkey, default_port in (("companion_port", 8000), ("emotion_port", 8766), ("llm_port", 8081)):
            if not (1024 <= current[pkey] <= 65535):
                current[pkey] = default_port
        current["llama_ngl"] = max(0, min(999, current["llama_ngl"]))
        current["llama_ctx"] = max(512, min(32768, current["llama_ctx"]))
        current["tts_threads"] = max(1, min(32, current["tts_threads"]))

        _write_config_atomic(config_path, current)
        return current


def discovery_catalog(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Return discovered GGUF models, llama-server binaries, and curated presets."""
    return {
        "gguf_models": scan_gguf_models(cfg.get("llm_models_dir", "")),
        "llama_backends": discover_llama_backends(),
        "stt_models": ["tiny.en", "base.en", "small.en", "medium.en", "mock"],
        "tts_engines": [
            {"id": "auto", "label": "Auto (Kokoro → Piper → fallback)"},
            {"id": "kokoro", "label": "Kokoro-82M (warm neural local)"},
            {"id": "piper", "label": "Piper VITS (ultra-fast local)"},
            {"id": "local", "label": "Strict Local Only"},
            {"id": "mock", "label": "Mock Tone (testing / zero-weight)"},
        ],
        "auth_modes": [
            {"id": "single_user", "label": "Single-User Personal (QR Pairing Key — no Firebase needed)"},
            {"id": "firebase", "label": "Multi-User / Organization (Firebase Auth)"},
            {"id": "emulator", "label": "Local Firebase Emulator (Dev / offline lab)"},
        ],
    }
