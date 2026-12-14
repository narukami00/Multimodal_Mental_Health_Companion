"""Unit & adversarial tests for the Solace Server Control Panel backend."""
from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient
import pytest

from solace_control.app import create_app
from solace_control.config import load_config, rotate_pairing_token, save_config, scan_gguf_models
from solace_control.network_manager import _build_pairing_uri
from solace_control.process_manager import ProcessManager
from solace_control.qr import encode_qr_matrix, qr_svg


def test_qr_encoder_generates_valid_finder_patterns_and_svg():
    for sample in (
        "https://desktop-cdej4vj.tailc05ab0.ts.net",
        "solace://connect?url=https%3A%2F%2Fdesktop-cdej4vj.tailc05ab0.ts.net&key=solace_k_abcdefghijklmnopqrstuvwxyz1234567890",
        "http://127.0.0.1:8000",
    ):
        matrix = encode_qr_matrix(sample)
        n = len(matrix)
        assert n >= 21 and (n - 17) % 4 == 0
        assert all(len(row) == n for row in matrix)
        assert all(matrix[0][c] == 1 for c in range(7))
        assert all(matrix[6][c] == 1 for c in range(7))
        assert matrix[3][3] == 1
        assert matrix[n - 8][8] == 1

    svg = qr_svg("https://desktop-cdej4vj.tailc05ab0.ts.net")
    assert svg.startswith("<svg ")
    assert "</svg>" in svg
    assert "<rect " in svg


def test_config_persistence_corrupt_recovery_and_key_rotation(tmp_path: Path):
    models_dir = tmp_path / "models"
    models_dir.mkdir()
    fake_gguf = models_dir / "Qwen3.5-2B-Q4_K_M.gguf"
    fake_gguf.write_bytes(b"GGUF" + b"\x00" * 1024)

    found = scan_gguf_models(str(models_dir))
    assert len(found) == 1
    assert found[0]["name"] == "Qwen3.5-2B-Q4_K_M.gguf"

    # Corrupted config.json must recover gracefully with a strong auto-generated pairing_token
    cfg_path = tmp_path / "config.json"
    cfg_path.write_text("{not valid json!!!", encoding="utf-8")
    recovered = load_config(config_path=cfg_path, repo_root=tmp_path)
    assert recovered["auth_mode"] == "single_user"
    assert recovered["companion_host"] == "127.0.0.1"
    assert len(recovered["pairing_token"]) >= 32

    # save_config must never allow external payload to clobber pairing_token
    orig_token = recovered["pairing_token"]
    saved = save_config(
        {
            "stt_model": "small.en",
            "tts_engine": "kokoro",
            "firebase_project_id": "demo-project-123",
            "companion_port": 99999,  # invalid -> clamped to 8000
            "llama_ngl": 40,
            "pairing_token": "weak",
            "unknown_ignored_key": "nope",
        },
        config_path=cfg_path,
        repo_root=tmp_path,
    )
    assert saved["pairing_token"] == orig_token
    assert saved["companion_port"] == 8000
    assert "unknown_ignored_key" not in saved

    # Explicit rotation generates a new distinct strong key
    rotated = rotate_pairing_token(config_path=cfg_path, repo_root=tmp_path)
    assert rotated["pairing_token"] != orig_token
    assert len(rotated["pairing_token"]) >= 32


def test_process_manager_builds_firebase_and_single_user_env_and_preflight(tmp_path: Path):
    pm = ProcessManager(repo_root=tmp_path)

    # Firebase mode with project ID
    fb_cfg = {
        "companion_python": "python",
        "companion_host": "0.0.0.0",
        "companion_port": 8000,
        "llm_use_llamacpp": True,
        "llm_port": 8081,
        "stt_model": "base.en",
        "tts_engine": "kokoro",
        "tts_local_only": True,
        "tts_threads": 4,
        "auth_mode": "firebase",
        "firebase_project_id": "solace-self-care-ada87",
    }
    cmd, cwd, env = pm._build_command("companion", fb_cfg)
    assert cmd[:4] == ["python", "-m", "uvicorn", "main:app"]
    assert cwd == tmp_path / "companion_server"
    assert env["SOLACE_AUTH_MODE"] == "firebase"
    assert env["SOLACE_FIREBASE_PROJECT_ID"] == "solace-self-care-ada87"
    assert env["SOLACE_FIREBASE_CHECK_REVOKED"] == "0"
    assert "SOLACE_PAIRING_TOKEN" not in env

    # Firebase mode WITHOUT project ID fails pre-flight cleanly
    with pytest.raises(RuntimeError, match="Firebase Project ID is empty"):
        pm._build_command("companion", {**fb_cfg, "firebase_project_id": ""})

    # Single-User mode passes SOLACE_PAIRING_TOKEN and strips Firebase env vars
    su_cfg = {
        **fb_cfg,
        "auth_mode": "single_user",
        "pairing_token": "solace_k_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
    }
    _c, _w, su_env = pm._build_command("companion", su_cfg)
    assert su_env["SOLACE_AUTH_MODE"] == "single_user"
    assert su_env["SOLACE_PAIRING_TOKEN"] == su_cfg["pairing_token"]
    assert "SOLACE_FIREBASE_PROJECT_ID" not in su_env


def test_pairing_uri_includes_key_only_in_single_user_mode():
    tok = "solace_k_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    su_uri = _build_pairing_uri("https://home.ts.net", auth_mode="single_user", pairing_token=tok)
    assert "&key=" in su_uri
    assert tok in su_uri

    fb_uri = _build_pairing_uri("https://clinic.ts.net", auth_mode="firebase", pairing_token=tok)
    assert "&key=" not in fb_uri
    assert tok not in fb_uri


def test_control_panel_api_loopback_hardening_and_rotation(tmp_path: Path):
    cfg_path = tmp_path / "config.json"
    app = create_app(config_path=cfg_path, repo_root=tmp_path)
    client = TestClient(app)

    # Non-loopback Host header rejected even on GET endpoints (prevents pairing key exfiltration)
    assert client.get("/api/config", headers={"Host": "desktop.tail.ts.net"}).status_code == 403
    assert client.get("/api/state", headers={"Host": "evil.example"}).status_code == 403
    assert client.get("/api/qr.svg", headers={"Host": "evil.example"}).status_code == 403

    r_cfg = client.get("/api/config", headers={"Host": "127.0.0.1:8787"})
    assert r_cfg.status_code == 200
    cfg_body = r_cfg.json()["config"]
    assert "pairing_token" not in cfg_body  # raw secret redacted from generic config API
    assert cfg_body["has_pairing_token"] is True

    # Cross-origin mutation refused
    assert client.put(
        "/api/config",
        json={"stt_model": "tiny.en"},
        headers={"Host": "127.0.0.1:8787", "Origin": "https://evil.example"},
    ).status_code == 403

    # Rotate key endpoint works on loopback
    r_rot = client.post(
        "/api/config/rotate_key",
        headers={"Host": "127.0.0.1:8787", "Origin": "http://127.0.0.1:8787"},
    )
    assert r_rot.status_code == 200
    assert r_rot.json()["ok"] is True

    # Web GUI HTML + static assets served
    r_idx = client.get("/", headers={"Host": "127.0.0.1:8787"})
    assert r_idx.status_code == 200
    assert "Solace Server" in r_idx.text
    assert client.get("/static/styles.css", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/solace-canvas.js", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/app.js", headers={"Host": "127.0.0.1:8787"}).status_code == 200
    assert client.get("/static/solace-mark.png", headers={"Host": "127.0.0.1:8787"}).status_code == 200

    # PUT /api/config and POST /api/config/reset must NEVER leak raw pairing_token
    r_put = client.put(
        "/api/config",
        json={"stt_model": "small.en"},
        headers={"Host": "127.0.0.1:8787", "Origin": "http://127.0.0.1:8787"},
    )
    assert r_put.status_code == 200
    assert "pairing_token" not in r_put.json()["config"]
    assert r_put.json()["config"]["has_pairing_token"] is True

    r_reset = client.post(
        "/api/config/reset",
        headers={"Host": "127.0.0.1:8787", "Origin": "http://127.0.0.1:8787"},
    )
    assert r_reset.status_code == 200
    assert "pairing_token" not in r_reset.json()["config"]
    assert r_reset.json()["config"]["has_pairing_token"] is True

    # /api/logs must enforce loopback origin/host
    assert client.get("/api/logs/control", headers={"Host": "evil.example"}).status_code == 403
    assert client.get(
        "/api/logs/control",
        headers={"Host": "127.0.0.1:8787", "Origin": "https://evil.example"},
    ).status_code == 403
    assert client.get("/api/logs/control", headers={"Host": "127.0.0.1:8787"}).status_code == 200

    # /ws/live must reject cross-origin WebSocket hijacking (CSWSH)
    with pytest.raises(Exception):
        with client.websocket_connect(
            "/ws/live",
            headers={"Host": "127.0.0.1:8787", "Origin": "https://evil.example"},
        ):
            pass


def test_config_concurrent_reads_and_writes_never_corrupt_or_reset_pairing_token(tmp_path: Path):
    import concurrent.futures

    cfg_path = tmp_path / "config.json"
    initial = load_config(cfg_path, tmp_path)
    original_token = initial["pairing_token"]

    def writer(i: int):
        save_config({"organization_name": f"Clinic {i}", "llama_ngl": 20 + (i % 10)}, cfg_path, tmp_path)

    def reader(_: int):
        loaded = load_config(cfg_path, tmp_path)
        assert loaded["pairing_token"] == original_token

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        futs = []
        for idx in range(40):
            futs.append(pool.submit(writer, idx))
            futs.append(pool.submit(reader, idx))
        for f in futs:
            f.result()

    final = load_config(cfg_path, tmp_path)
    assert final["pairing_token"] == original_token


@pytest.mark.asyncio
async def test_process_manager_restart_is_atomic_under_lock(tmp_path: Path):
    import asyncio

    pm = ProcessManager(repo_root=tmp_path)
    events = []

    async def fake_stop_unlocked(name, cfg):
        events.append("stop_start")
        await asyncio.sleep(0.05)
        events.append("stop_end")
        return {"ok": True, "message": "stopped", "service": pm.service_snapshot(name, cfg)}

    async def fake_start_unlocked(name, cfg):
        events.append("start_start")
        await asyncio.sleep(0.02)
        events.append("start_end")
        return {"ok": True, "message": "started", "service": pm.service_snapshot(name, cfg)}

    pm._stop_unlocked = fake_stop_unlocked  # type: ignore[method-assign]
    pm._start_unlocked = fake_start_unlocked  # type: ignore[method-assign]
    cfg = load_config(tmp_path / "config.json", tmp_path)

    t1 = asyncio.create_task(pm.restart("companion", cfg))
    await asyncio.sleep(0.01)
    t2 = asyncio.create_task(pm.stop("companion", cfg))
    await asyncio.gather(t1, t2)

    # Full restart (stop -> start) must complete atomically before the queued stop runs!
    assert events == ["stop_start", "stop_end", "start_start", "start_end", "stop_start", "stop_end"]
    await pm.aclose()


def test_personal_default_even_with_firebase_files(tmp_path, monkeypatch):
    monkeypatch.delenv("SOLACE_AUTH_MODE", raising=False)
    monkeypatch.setenv("SOLACE_FIREBASE_PROJECT_ID", "existing-project")
    path = tmp_path / "config.json"
    cfg = load_config(path, tmp_path)
    assert cfg["auth_mode"] == "single_user"
    assert "emotion_enabled" not in cfg
    save_config({"auth_mode": "firebase"}, config_path=path, repo_root=tmp_path)
    assert load_config(path, tmp_path)["auth_mode"] == "firebase"


def test_qr_uses_local_settings_instead_of_a_secret_query(tmp_path, monkeypatch):
    import importlib
    panel = importlib.import_module("solace_control.app")
    path = tmp_path / "config.json"
    expected = load_config(path, tmp_path)["pairing_token"]

    def status(port, *, auth_mode, pairing_token):
        assert pairing_token == expected
        return {"serve_active": True, "pairing_uri": _build_pairing_uri(
            "https://home.ts.net", auth_mode=auth_mode, pairing_token=pairing_token)}

    monkeypatch.setattr(panel, "get_tailscale_status", status)
    client = TestClient(panel.create_app(config_path=path, repo_root=tmp_path), base_url="http://127.0.0.1")
    result = client.get("/api/qr.svg")
    assert result.status_code == 200
    assert result.headers["cache-control"] == "no-store"
    assert expected not in result.text
