"""Async subprocess supervisor for Solace's three local engines: Emotion, LLM, and Companion."""
from __future__ import annotations

import asyncio
from collections import deque
from dataclasses import dataclass, field
import os
from pathlib import Path
import subprocess
import time
from typing import Any, Deque, Dict, List, Optional

import httpx

from .config import REPO_ROOT
from .network_manager import enable_tailscale_https, get_tailscale_status

_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
SERVICE_NAMES = ("emotion", "llm", "companion")


@dataclass
class ManagedService:
    name: str
    label: str
    proc: Optional[asyncio.subprocess.Process] = None
    started_at: Optional[float] = None
    last_exit_code: Optional[int] = None
    status: str = "stopped"  # stopped | starting | running | external | error
    healthy: bool = False
    external: bool = False
    health_detail: Dict[str, Any] = field(default_factory=dict)
    logs: Deque[Dict[str, Any]] = field(default_factory=lambda: deque(maxlen=400))
    reader_tasks: List[asyncio.Task] = field(default_factory=list)


class ProcessManager:
    """Supervises Emotion (:8766), LLM (:8081), and Companion (:8000) cleanly."""

    def __init__(self, repo_root: Path = REPO_ROOT) -> None:
        self.repo_root = repo_root
        self.services: Dict[str, ManagedService] = {
            "emotion": ManagedService("emotion", "Emotion Engine"),
            "llm": ManagedService("llm", "Language Model (llama.cpp)"),
            "companion": ManagedService("companion", "Companion Server"),
        }
        self.control_logs: Deque[Dict[str, Any]] = deque(maxlen=200)
        self._locks: Dict[str, asyncio.Lock] = {k: asyncio.Lock() for k in SERVICE_NAMES}
        self._all_lock = asyncio.Lock()
        self._http = httpx.AsyncClient(timeout=2.0)

    def _append_log(self, service_name: str, line: str, level: str = "info") -> None:
        entry = {"ts": int(time.time() * 1000), "level": level, "line": line.rstrip("\r\n")}
        if service_name == "control":
            self.control_logs.append(entry)
        elif service_name in self.services:
            self.services[service_name].logs.append(entry)

    async def _pump_stream(self, name: str, stream: Optional[asyncio.StreamReader]) -> None:
        if stream is None:
            return
        try:
            while True:
                raw = await stream.readline()
                if not raw:
                    break
                text = raw.decode("utf-8", errors="replace").rstrip("\r\n")
                if text:
                    lvl = "error" if ("ERROR" in text or "Traceback" in text) else ("warn" if "WARNING" in text else "info")
                    self._append_log(name, text, lvl)
        except asyncio.CancelledError:
            pass
        except Exception as exc:
            self._append_log(name, f"[log stream ended: {exc}]", "warn")

    def _build_command(self, name: str, cfg: Dict[str, Any]) -> tuple[List[str], Path, Dict[str, str]]:
        env = os.environ.copy()
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"

        if name == "emotion":
            emo_dir = Path(cfg.get("emotion_dir") or (self.repo_root / "emotion_server"))
            py = cfg.get("emotion_python") or "python"
            port = str(int(cfg.get("emotion_port", 8766)))
            env["EMOTION_FACE"] = "1" if cfg.get("emotion_face_enabled", True) else "0"
            if cfg.get("emotion_models_dir"):
                env["SOLACE_EMOTION_MODELS_DIR"] = cfg["emotion_models_dir"]
            cmd = [py, "-m", "uvicorn", "emotion_api:app", "--host", "127.0.0.1", "--port", port]
            return cmd, emo_dir, env

        if name == "llm":
            exe = cfg.get("llama_server_exe") or ""
            gguf = cfg.get("llm_model_file") or ""
            if not exe or not Path(exe).is_file():
                raise RuntimeError("llama-server executable not found. Configure its path in Configuration -> LLM Engine.")
            if not gguf or not Path(gguf).is_file():
                raise RuntimeError("LLM .gguf model file not found. Select a model in Configuration -> LLM Engine.")
            vendor_dir = Path.home() / ".lmstudio" / "extensions" / "backends" / "vendor" / "win-llama-cuda-vendor-v2"
            if vendor_dir.is_dir():
                env["PATH"] = f"{vendor_dir}{os.pathsep}{env.get('PATH', '')}"
            cmd = [
                exe,
                "-m", gguf,
                "-ngl", str(int(cfg.get("llama_ngl", 99))),
                "-c", str(int(cfg.get("llama_ctx", 4096))),
                "--host", "127.0.0.1",
                "--port", str(int(cfg.get("llm_port", 8081))),
                "--jinja",
            ]
            return cmd, Path(exe).parent, env

        if name == "companion":
            comp_dir = self.repo_root / "companion_server"
            py = cfg.get("companion_python") or "python"
            host = cfg.get("companion_host") or "0.0.0.0"
            port = str(int(cfg.get("companion_port", 8000)))
            emo_on = bool(cfg.get("emotion_enabled", True))
            env["SOLACE_EMOTION"] = "1" if emo_on else "0"
            env["SOLACE_EMOTION_URL"] = f"http://127.0.0.1:{int(cfg.get('emotion_port', 8766))}"
            env["SOLACE_EMOTION_FACE"] = "1" if (emo_on and cfg.get("emotion_face_enabled", True)) else "0"
            if cfg.get("llm_use_llamacpp", True):
                env["SOLACE_LLAMACPP_URL"] = f"http://127.0.0.1:{int(cfg.get('llm_port', 8081))}"
            else:
                env.pop("SOLACE_LLAMACPP_URL", None)
            if cfg.get("llm_fallback_hf_model"):
                env["SOLACE_LLM_MODEL"] = cfg["llm_fallback_hf_model"]
            if cfg.get("stt_model"):
                if cfg["stt_model"] == "mock":
                    env["SOLACE_STT"] = "mock"
                else:
                    env.pop("SOLACE_STT", None)
                    env["SOLACE_WHISPER_MODEL"] = cfg["stt_model"]
            env["SOLACE_TTS"] = cfg.get("tts_engine") or "auto"
            env["SOLACE_TTS_LOCAL_ONLY"] = "1" if cfg.get("tts_local_only", True) else "0"
            env["SOLACE_TTS_THREADS"] = str(int(cfg.get("tts_threads", 6)))
            if cfg.get("kokoro_dir") and Path(cfg["kokoro_dir"]).is_dir():
                env["SOLACE_KOKORO_DIR"] = cfg["kokoro_dir"]
            if cfg.get("phone_stt_dir") and Path(cfg["phone_stt_dir"]).is_dir():
                env["SOLACE_PHONE_STT_DIR"] = cfg["phone_stt_dir"]
            if cfg.get("phone_face_dir") and Path(cfg["phone_face_dir"]).is_dir():
                env["SOLACE_PHONE_FACE_DIR"] = cfg["phone_face_dir"]

            auth_mode = cfg.get("auth_mode") or "single_user"
            env["SOLACE_AUTH_MODE"] = auth_mode
            if auth_mode == "single_user":
                token = str(cfg.get("pairing_token") or "").strip()
                if len(token) < 32:
                    raise RuntimeError("Single-User pairing key is missing. Open Configure and click Rotate Key.")
                env["SOLACE_PAIRING_TOKEN"] = token
                env.pop("SOLACE_FIREBASE_PROJECT_ID", None)
                env.pop("FIREBASE_AUTH_EMULATOR_HOST", None)
            else:
                env.pop("SOLACE_PAIRING_TOKEN", None)
                env["SOLACE_FIREBASE_CHECK_REVOKED"] = "1" if cfg.get("firebase_check_revoked", False) else "0"
                pid = str(cfg.get("firebase_project_id") or "").strip()
                if not pid:
                    raise RuntimeError(
                        "Firebase Project ID is empty. Enter it in Configure, or switch Auth Mode to Single-User Personal."
                    )
                env["SOLACE_FIREBASE_PROJECT_ID"] = pid
                if auth_mode == "emulator" and cfg.get("firebase_emulator_host"):
                    env["FIREBASE_AUTH_EMULATOR_HOST"] = cfg["firebase_emulator_host"]
                else:
                    env.pop("FIREBASE_AUTH_EMULATOR_HOST", None)
            if cfg.get("cors_origins"):
                env["SOLACE_CORS_ORIGINS"] = cfg["cors_origins"]

            cmd = [py, "-m", "uvicorn", "main:app", "--host", host, "--port", port]
            return cmd, comp_dir, env

        raise ValueError(f"Unknown service: {name}")

    def _health_url(self, name: str, cfg: Dict[str, Any]) -> str:
        if name == "emotion":
            return f"http://127.0.0.1:{int(cfg.get('emotion_port', 8766))}/healthz"
        if name == "llm":
            return f"http://127.0.0.1:{int(cfg.get('llm_port', 8081))}/health"
        return f"http://127.0.0.1:{int(cfg.get('companion_port', 8000))}/healthz"

    async def probe_health(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        svc = self.services[name]
        # Never mutate managed process handles while start/stop/restart holds the service lock.
        proc = svc.proc
        if not self._locks[name].locked() and proc is not None and proc.returncode is not None:
            svc.last_exit_code = proc.returncode
            svc.proc = None
            svc.started_at = None
            proc = None
            if svc.status in ("starting", "running"):
                svc.status = "error" if svc.last_exit_code not in (0, -15, 15) else "stopped"
                self._append_log(name, f"[process exited with code {svc.last_exit_code}]", "warn")

        url = self._health_url(name, cfg)
        healthy = False
        detail: Dict[str, Any] = {}
        try:
            resp = await self._http.get(url)
            if resp.status_code == 200:
                healthy = True
                try:
                    detail = resp.json()
                except Exception:
                    detail = {"status": "ok"}
            elif resp.status_code == 503:
                # llama-server returns 503 while loading weights
                try:
                    detail = resp.json()
                except Exception:
                    detail = {"status": "loading"}
        except Exception:
            healthy = False

        svc.healthy = healthy
        svc.health_detail = detail
        current_proc = svc.proc
        if current_proc is not None and current_proc.returncode is None:
            svc.external = False
            svc.status = "running" if healthy else "starting"
        elif healthy:
            svc.external = True
            svc.status = "external"
        else:
            svc.external = False
            if svc.status not in ("error",):
                svc.status = "stopped"

        return self.service_snapshot(name, cfg)

    async def probe_all(self, cfg: Dict[str, Any]) -> Dict[str, Dict[str, Any]]:
        results = await asyncio.gather(*(self.probe_health(n, cfg) for n in SERVICE_NAMES))
        return {r["name"]: r for r in results}

    def service_snapshot(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        svc = self.services[name]
        port_key = {"emotion": "emotion_port", "llm": "llm_port", "companion": "companion_port"}[name]
        uptime_s = int(max(0.0, time.monotonic() - svc.started_at)) if svc.started_at else 0
        return {
            "name": svc.name,
            "label": svc.label,
            "port": int(cfg.get(port_key, 8000)),
            "status": svc.status,
            "healthy": svc.healthy,
            "external": svc.external,
            "pid": svc.proc.pid if (svc.proc and svc.proc.returncode is None) else None,
            "uptime_s": uptime_s,
            "last_exit_code": svc.last_exit_code,
            "health": svc.health_detail,
            "log_count": len(svc.logs),
        }

    async def _start_unlocked(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        await self.probe_health(name, cfg)
        svc = self.services[name]
        if svc.proc is not None and svc.proc.returncode is None:
            return {"ok": True, "message": f"{svc.label} is already running.", "service": self.service_snapshot(name, cfg)}
        if svc.external and svc.healthy:
            return {
                "ok": True,
                "message": f"{svc.label} is already answering on port (started externally).",
                "service": self.service_snapshot(name, cfg),
            }

        try:
            cmd, cwd, env = self._build_command(name, cfg)
        except RuntimeError as exc:
            svc.status = "error"
            self._append_log(name, f"[cannot start] {exc}", "error")
            return {"ok": False, "message": str(exc), "service": self.service_snapshot(name, cfg)}

        self._append_log(name, f"[starting] {' '.join(cmd)}", "info")
        self._append_log("control", f"Starting {svc.label} on port {self.service_snapshot(name, cfg)['port']}", "info")
        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                cwd=str(cwd),
                env=env,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT,
                creationflags=_NO_WINDOW,
            )
        except Exception as exc:
            svc.status = "error"
            self._append_log(name, f"[spawn failed] {exc}", "error")
            return {"ok": False, "message": f"Failed to launch {svc.label}: {exc}", "service": self.service_snapshot(name, cfg)}

        svc.proc = proc
        svc.started_at = time.monotonic()
        svc.last_exit_code = None
        svc.status = "starting"
        svc.external = False
        svc.reader_tasks = [asyncio.create_task(self._pump_stream(name, proc.stdout))]
        return {"ok": True, "message": f"{svc.label} starting (PID {proc.pid}).", "service": self.service_snapshot(name, cfg)}

    async def start(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        if name not in self.services:
            raise ValueError(f"Unknown service: {name}")
        async with self._locks[name]:
            return await self._start_unlocked(name, cfg)

    async def _stop_unlocked(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        svc = self.services[name]
        proc = svc.proc
        if proc is not None and proc.returncode is None:
            pid = proc.pid
            self._append_log(name, f"[stopping PID {pid}]", "info")
            self._append_log("control", f"Stopping {svc.label} (PID {pid})", "info")
            try:
                proc.terminate()
                await asyncio.wait_for(proc.wait(), timeout=6.0)
            except asyncio.TimeoutError:
                proc.kill()
                await proc.wait()
            except ProcessLookupError:
                pass
            for t in svc.reader_tasks:
                t.cancel()
            svc.reader_tasks.clear()
            svc.last_exit_code = proc.returncode
            svc.proc = None
            svc.started_at = None
            svc.healthy = False
            svc.status = "stopped"
            return {"ok": True, "message": f"{svc.label} stopped.", "service": self.service_snapshot(name, cfg)}

        await self.probe_health(name, cfg)
        if svc.external:
            return {
                "ok": False,
                "message": f"{svc.label} was started outside the Control Panel. Stop it from its own terminal, or close that window first.",
                "service": self.service_snapshot(name, cfg),
            }
        svc.status = "stopped"
        return {"ok": True, "message": f"{svc.label} is already stopped.", "service": self.service_snapshot(name, cfg)}

    async def stop(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        if name not in self.services:
            raise ValueError(f"Unknown service: {name}")
        async with self._locks[name]:
            return await self._stop_unlocked(name, cfg)

    async def restart(self, name: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
        if name not in self.services:
            raise ValueError(f"Unknown service: {name}")
        # Hold the per-service lock across the full stop -> sleep -> start sequence
        # so concurrent stop_all / double-restart calls cannot interleave mid-restart.
        async with self._locks[name]:
            stop_res = await self._stop_unlocked(name, cfg)
            if not stop_res["ok"] and self.services[name].external:
                return stop_res
            await asyncio.sleep(0.35)
            return await self._start_unlocked(name, cfg)

    async def start_all(self, cfg: Dict[str, Any]) -> Dict[str, Any]:
        async with self._all_lock:
            results: Dict[str, Any] = {}
            tasks = []
            if cfg.get("emotion_enabled", True):
                tasks.append(("emotion", self.start("emotion", cfg)))
            if cfg.get("llm_use_llamacpp", True):
                tasks.append(("llm", self.start("llm", cfg)))
            for name, coro in tasks:
                results[name] = await coro
            # Wait briefly so llama.cpp / emotion bind ports before companion starts checking them.
            await asyncio.sleep(0.5)
            results["companion"] = await self.start("companion", cfg)
            # Silently ensure Tailscale Desktop forwards HTTPS -> companion port if signed in.
            port = int(cfg.get("companion_port", 8000))
            ts = await asyncio.to_thread(get_tailscale_status, port)
            if ts.get("running") and not ts.get("serve_active"):
                await asyncio.to_thread(enable_tailscale_https, port)
            ok = all(r.get("ok") for r in results.values())
            return {"ok": ok, "results": results}

    async def stop_all(self, cfg: Dict[str, Any]) -> Dict[str, Any]:
        async with self._all_lock:
            results: Dict[str, Any] = {}
            for name in ("companion", "llm", "emotion"):
                results[name] = await self.stop(name, cfg)
            return {"ok": True, "results": results}

    def get_logs(self, name: str, limit: int = 200) -> List[Dict[str, Any]]:
        limit = max(1, min(400, limit))
        if name == "control":
            return list(self.control_logs)[-limit:]
        if name in self.services:
            return list(self.services[name].logs)[-limit:]
        return []

    async def fetch_consent_monitor(self, cfg: Dict[str, Any]) -> Dict[str, Any]:
        port = int(cfg.get("companion_port", 8000))
        url = f"http://127.0.0.1:{port}/internal/consent_monitor"
        try:
            resp = await self._http.get(url, headers={"Host": f"127.0.0.1:{port}"})
            if resp.status_code == 200:
                data = resp.json()
                data["reachable"] = True
                return data
        except Exception:
            pass
        return {
            "reachable": False,
            "active_count": 0,
            "active_sessions": [],
            "events": [],
            "server_time": int(time.time() * 1000),
        }

    async def aclose(self) -> None:
        # Cleanly stop only processes spawned by this control panel.
        for name in ("companion", "llm", "emotion"):
            svc = self.services[name]
            if svc.proc is not None and svc.proc.returncode is None:
                try:
                    svc.proc.terminate()
                    await asyncio.wait_for(svc.proc.wait(), timeout=4.0)
                except Exception:
                    try:
                        svc.proc.kill()
                    except Exception:
                        pass
                svc.proc = None
            for t in svc.reader_tasks:
                t.cancel()
        await self._http.aclose()
