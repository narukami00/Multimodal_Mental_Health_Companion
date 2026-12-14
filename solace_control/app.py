"""Solace Server Control Panel — local-only FastAPI backend (127.0.0.1:8787)."""
from __future__ import annotations

import asyncio
import os
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Dict
from urllib.parse import urlsplit

from fastapi import FastAPI, HTTPException, Query, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse, Response
from fastapi.staticfiles import StaticFiles

from .config import (
    CONFIG_PATH,
    REPO_ROOT,
    discover_defaults,
    discovery_catalog,
    load_config,
    rotate_pairing_token,
    save_config,
)
from .network_manager import (
    build_setup_checks,
    disable_tailscale_https,
    enable_tailscale_https,
    get_system_metrics,
    get_tailscale_status,
)
from .process_manager import SERVICE_NAMES, ProcessManager
from .qr import qr_svg

STATIC_DIR = Path(__file__).resolve().parent / "static"
_LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})


def _verify_local_origin(request: Request) -> None:
    """Block cross-site browser requests from mutating or reading the local control panel."""
    host = (request.headers.get("host") or "").strip()
    if host:
        hname = (urlsplit(f"http://{host}").hostname or "").lower()
        if hname not in _LOOPBACK_HOSTS:
            raise HTTPException(403, "loopback host required")
    origin = (request.headers.get("origin") or "").strip()
    if origin:
        oname = (urlsplit(origin).hostname or "").lower()
        if oname not in _LOOPBACK_HOSTS:
            raise HTTPException(403, "cross-origin request refused")


def _is_local_ws(websocket: WebSocket) -> bool:
    """Block Cross-Site WebSocket Hijacking (CSWSH) from non-loopback browser tabs."""
    host = (websocket.headers.get("host") or "").strip()
    if host:
        hname = (urlsplit(f"http://{host}").hostname or "").lower()
        if hname not in _LOOPBACK_HOSTS:
            return False
    origin = (websocket.headers.get("origin") or "").strip()
    if origin:
        oname = (urlsplit(origin).hostname or "").lower()
        if oname not in _LOOPBACK_HOSTS:
            return False
    return True


def _public_config(cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Return a copy of config with raw pairing_token stripped and replaced by safe metadata."""
    public_cfg = dict(cfg)
    tok = str(public_cfg.pop("pairing_token", "") or "")
    public_cfg["has_pairing_token"] = len(tok) >= 32
    public_cfg["pairing_token_hint"] = f"{tok[:10]}…{tok[-4:]}" if len(tok) >= 16 else ""
    return public_cfg


def create_app(config_path: Path = CONFIG_PATH, repo_root: Path = REPO_ROOT) -> FastAPI:
    pm = ProcessManager(repo_root=repo_root)

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        yield
        await pm.aclose()

    app = FastAPI(title="Solace Server Control Panel", version="0.2.0", lifespan=lifespan)
    app.state.pm = pm
    app.state.config_path = config_path
    app.state.repo_root = repo_root

    async def build_state() -> Dict[str, Any]:
        cfg = load_config(config_path, repo_root)
        port = int(cfg.get("companion_port", 8000))
        auth_mode = str(cfg.get("auth_mode") or "single_user")
        pairing_token = str(cfg.get("pairing_token") or "")
        services, tailscale, metrics, consent = await asyncio.gather(
            pm.probe_all(cfg),
            asyncio.to_thread(get_tailscale_status, port, auth_mode=auth_mode, pairing_token=pairing_token),
            asyncio.to_thread(get_system_metrics),
            pm.fetch_consent_monitor(cfg),
        )
        checks = build_setup_checks(cfg, tailscale, services, metrics)
        # Never leak raw pairing_token in generic config payload; Pairing QR reads tailscale.pairing_uri only.
        public_cfg = _public_config(cfg)
        return {
            "demo": os.environ.get("SOLACE_PANEL_DEMO") == "1",
            "config": public_cfg,
            "catalog": discovery_catalog(cfg),
            "services": services,
            "network": {
                "tailscale": tailscale,
            },
            "metrics": metrics,
            "consent_monitor": consent,
            "setup_checks": checks,
            "control_logs": pm.get_logs("control", 40),
        }

    @app.get("/")
    async def index():
        idx = STATIC_DIR / "index.html"
        if not idx.is_file():
            return Response("<h1>Solace Control Panel</h1><p>Static UI missing.</p>", media_type="text/html")
        return FileResponse(idx)

    @app.get("/api/state")
    async def api_state(request: Request):
        _verify_local_origin(request)
        return await build_state()

    @app.get("/api/config")
    async def api_get_config(request: Request):
        _verify_local_origin(request)
        cfg = load_config(config_path, repo_root)
        return {"config": _public_config(cfg), "catalog": discovery_catalog(cfg)}

    @app.post("/api/config/rotate_key")
    async def api_rotate_key(request: Request):
        _verify_local_origin(request)
        updated = rotate_pairing_token(config_path, repo_root)
        comp = pm.services["companion"]
        running = (comp.proc is not None and comp.proc.returncode is None) or comp.external
        tok = str(updated.get("pairing_token") or "")
        return {
            "ok": True,
            "needs_restart": running,
            "pairing_token_hint": f"{tok[:10]}…{tok[-4:]}" if len(tok) >= 16 else "",
        }

    @app.put("/api/config")
    async def api_put_config(payload: Dict[str, Any], request: Request):
        _verify_local_origin(request)
        restart_targets = payload.pop("_restart", None)
        updated = save_config(payload, config_path, repo_root)
        restarted: Dict[str, Any] = {}
        if isinstance(restart_targets, list):
            for name in restart_targets:
                if name in SERVICE_NAMES and pm.services[name].proc is not None:
                    restarted[name] = await pm.restart(name, updated)
        return {"ok": True, "config": _public_config(updated), "catalog": discovery_catalog(updated), "restarted": restarted}

    @app.post("/api/config/reset")
    async def api_reset_config(request: Request):
        _verify_local_origin(request)
        if config_path.is_file():
            config_path.unlink()
        cfg = load_config(config_path, repo_root)
        return {"ok": True, "config": _public_config(cfg), "catalog": discovery_catalog(cfg)}

    @app.post("/api/services/all/{action}")
    async def api_services_all(action: str, request: Request):
        _verify_local_origin(request)
        cfg = load_config(config_path, repo_root)
        if action == "start":
            return await pm.start_all(cfg)
        if action == "stop":
            return await pm.stop_all(cfg)
        raise HTTPException(400, f"Unsupported action: {action}")

    @app.post("/api/services/{name}/{action}")
    async def api_service_action(name: str, action: str, request: Request):
        _verify_local_origin(request)
        if name not in SERVICE_NAMES:
            raise HTTPException(404, f"Unknown service: {name}")
        cfg = load_config(config_path, repo_root)
        if action == "start":
            return await pm.start(name, cfg)
        if action == "stop":
            return await pm.stop(name, cfg)
        if action == "restart":
            return await pm.restart(name, cfg)
        raise HTTPException(400, f"Unsupported action: {action}")

    @app.get("/api/logs/{name}")
    async def api_logs(name: str, request: Request, limit: int = Query(default=200, ge=1, le=400)):
        _verify_local_origin(request)
        if name not in (*SERVICE_NAMES, "control"):
            raise HTTPException(404, f"Unknown log stream: {name}")
        return {"service": name, "lines": pm.get_logs(name, limit)}

    @app.post("/api/network/tailscale/{action}")
    async def api_tailscale_action(action: str, request: Request):
        _verify_local_origin(request)
        cfg = load_config(config_path, repo_root)
        port = int(cfg.get("companion_port", 8000))
        if action == "enable":
            return await asyncio.to_thread(enable_tailscale_https, port)
        if action == "disable":
            return await asyncio.to_thread(disable_tailscale_https, port)
        raise HTTPException(400, f"Unsupported action: {action}")

    @app.get("/api/qr.svg")
    async def api_qr_svg(request: Request):
        _verify_local_origin(request)
        # Never put the bearer key into a URL, browser history or access logs.
        cfg = load_config(config_path, repo_root)
        status = await asyncio.to_thread(
            get_tailscale_status, int(cfg["companion_port"]),
            auth_mode=cfg["auth_mode"], pairing_token=cfg["pairing_token"])
        text = status.get("pairing_uri")
        if not status.get("serve_active") or not text:
            raise HTTPException(409, "Enable Tailscale HTTPS first")
        try:
            svg = qr_svg(text)
        except ValueError as exc:
            raise HTTPException(400, str(exc)) from None
        return Response(content=svg, media_type="image/svg+xml", headers={"Cache-Control": "no-store"})

    @app.websocket("/ws/live")
    async def ws_live(websocket: WebSocket):
        if not _is_local_ws(websocket):
            await websocket.close(code=4403)
            return
        await websocket.accept()
        try:
            while True:
                snapshot = await build_state()
                await websocket.send_json({"type": "state", "data": snapshot})
                await asyncio.sleep(2.0)
        except WebSocketDisconnect:
            pass
        except Exception:
            pass

    if STATIC_DIR.is_dir():
        app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")

    return app


app = create_app()


if __name__ == "__main__":
    import uvicorn

    # Strictly loopback-only: the admin control panel must never be exposed on LAN/Tailscale.
    uvicorn.run(app, host="127.0.0.1", port=8787, log_level="info")
