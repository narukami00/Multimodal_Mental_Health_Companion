"""Unit tests for the Solace Server Control Panel backend."""
from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from solace_control.app import create_app
from solace_control.config import load_config, save_config, scan_gguf_models
from solace_control.process_manager import ProcessManager
from solace_control.qr import encode_qr_matrix, qr_svg


def test_qr_encoder_generates_valid_finder_patterns_and_svg():
    for sample in (
        "https://desktop-cdej4vj.tailc05ab0.ts.net",
        "solace://connect?url=https%3A%2F%2Fdesktop-cdej4vj.tailc05ab0.ts.net",
        "http://127.0.0.1:8000",
    ):
        matrix = encode_qr_matrix(sample)
        n = len(matrix)
        assert n >= 21 and (n - 17) % 4 == 0
        assert all(len(row) == n for row in matrix)
        # Top-left 7x7 finder outer border is dark and center 3x3 is dark
        assert all(matrix[0][c] == 1 for c in range(7))
        assert all(matrix[6][c] == 1 for c in range(7))
        assert matrix[3][3] == 1
        # Bottom-left dark module always set at (n - 8, 8)
        assert matrix[n - 8][8] == 1

    svg = qr_svg("https://desktop-cdej4vj.tailc05ab0.ts.net")
    assert svg.startswith("<svg ")
    assert "</svg>" in svg
    assert "<rect " in svg


def test_config_persistence_and_gguf_scanning(tmp_path: Path):
    models_dir = tmp_path / "models"
    models_dir.mkdir()
    fake_gguf = models_dir / "Qwen3.5-2B-Q4_K_M.gguf"
    fake_gguf.write_bytes(b"GGUF" + b"\x00" * 1024)

    found = scan_gguf_models(str(models_dir))
    assert len(found) == 1
    assert found[0]["name"] == "Qwen3.5-2B-Q4_K_M.gguf"

    cfg_path = tmp_path / "config.json"
    saved = save_config(
        {
            "stt_model": "small.en",
            "tts_engine": "kokoro",
            "firebase_project_id": "demo-project-123",
            "companion_port": 99999,  # invalid -> clamped to 8000
            "llama_ngl": 40,
            "unknown_ignored_key": "nope",
        },
        config_path=cfg_path,
    )
    assert saved["stt_model"] == "small.en"
    assert saved["tts_engine"] == "kokoro"
    assert saved["firebase_project_id"] == "demo-project-123"
    assert saved["companion_port"] == 8000
    assert saved["llama_ngl"] == 40
    assert "unknown_ignored_key" not in saved

    reloaded = load_config(config_path=cfg_path)
    assert reloaded["firebase_project_id"] == "demo-project-123"
    assert reloaded["stt_model"] == "small.en"


def test_process_manager_builds_companion_env_correctly(tmp_path: Path):
    pm = ProcessManager(repo_root=tmp_path)
    cfg = {
        "companion_python": "python",
        "companion_host": "0.0.0.0",
        "companion_port": 8000,
        "emotion_enabled": True,
        "emotion_face_enabled": False,
        "emotion_port": 8766,
        "llm_use_llamacpp": True,
        "llm_port": 8081,
        "stt_model": "base.en",
        "tts_engine": "kokoro",
        "tts_local_only": True,
        "tts_threads": 4,
        "auth_mode": "firebase",
        "firebase_project_id": "solace-self-care-ada87",
    }
    cmd, cwd, env = pm._build_command("companion", cfg)
    assert cmd[:4] == ["python", "-m", "uvicorn", "main:app"]
    assert cwd == tmp_path / "companion_server"
    assert env["SOLACE_EMOTION"] == "1"
    assert env["SOLACE_EMOTION_FACE"] == "0"
    assert env["SOLACE_LLAMACPP_URL"] == "http://127.0.0.1:8081"
    assert env["SOLACE_WHISPER_MODEL"] == "base.en"
    assert env["SOLACE_TTS"] == "kokoro"
    assert env["SOLACE_FIREBASE_PROJECT_ID"] == "solace-self-care-ada87"
    assert env["SOLACE_FIREBASE_CHECK_REVOKED"] == "0"


def test_control_panel_api_and_csrf_protection(tmp_path: Path):
    cfg_path = tmp_path / "config.json"
    app = create_app(config_path=cfg_path)
    client = TestClient(app)

    r_cfg = client.get("/api/config", headers={"Host": "127.0.0.1:8787"})
    assert r_cfg.status_code == 200
    assert "config" in r_cfg.json()

    # Cross-origin mutation must be refused
    r_bad = client.put(
        "/api/config",
        json={"stt_model": "tiny.en"},
        headers={"Host": "127.0.0.1:8787", "Origin": "https://evil.example"},
    )
    assert r_bad.status_code == 403

    # Loopback mutation succeeds
    r_ok = client.put(
        "/api/config",
        json={"stt_model": "tiny.en", "organization_name": "Campus Wellness Clinic"},
        headers={"Host": "127.0.0.1:8787", "Origin": "http://127.0.0.1:8787"},
    )
    assert r_ok.status_code == 200
    assert r_ok.json()["config"]["stt_model"] == "tiny.en"
    assert r_ok.json()["config"]["organization_name"] == "Campus Wellness Clinic"

    # QR SVG endpoint works
    r_qr = client.get("/api/qr.svg?text=https://desktop-cdej4vj.tailc05ab0.ts.net", headers={"Host": "127.0.0.1:8787"})
    assert r_qr.status_code == 200
    assert "image/svg+xml" in r_qr.headers["content-type"]
    assert "<svg" in r_qr.text

    # Web GUI HTML + static assets served
    r_idx = client.get("/", headers={"Host": "127.0.0.1:8787"})
    assert r_idx.status_code == 200
    assert "Solace Server" in r_idx.text
    assert "Interactive Setup Walkthrough" in r_idx.text
    assert client.get("/static/styles.css", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/solace-canvas.js", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/app.js", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/solace-mark.png", headers={"Host": "127.0.0.1:8787"}).status_code == 200
