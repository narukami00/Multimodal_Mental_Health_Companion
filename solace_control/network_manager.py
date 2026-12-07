"""Tailscale HTTPS, USB ADB tunnel, GPU/RAM telemetry, and interactive setup readiness checks."""
from __future__ import annotations

import ctypes
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from typing import Any, Dict, List, Optional
from urllib.parse import quote

_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def _run_cmd(args: List[str], timeout: float = 4.0) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(
            args,
            capture_output=True,
            text=True,
            timeout=timeout,
            creationflags=_NO_WINDOW,
        )
        return proc.returncode, (proc.stdout or "").strip(), (proc.stderr or "").strip()
    except FileNotFoundError:
        return 127, "", "not_found"
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except Exception as exc:
        return 1, "", str(exc)


def get_tailscale_status(companion_port: int = 8000) -> Dict[str, Any]:
    exe = shutil.which("tailscale")
    if not exe:
        return {
            "installed": False,
            "running": False,
            "dns_name": "",
            "ipv4": "",
            "https_url": "",
            "pairing_uri": "",
            "serve_active": False,
            "serve_target": "",
            "tailnet_name": "",
            "error": "Tailscale CLI not found in PATH",
        }

    rc, out, err = _run_cmd([exe, "status", "--json"], timeout=4.0)
    if rc != 0:
        return {
            "installed": True,
            "running": False,
            "dns_name": "",
            "ipv4": "",
            "https_url": "",
            "pairing_uri": "",
            "serve_active": False,
            "serve_target": "",
            "tailnet_name": "",
            "error": err or out or "Tailscale is not connected",
        }

    dns_name = ""
    ipv4 = ""
    tailnet_name = ""
    backend_state = ""
    try:
        data = json.loads(out)
        backend_state = str(data.get("BackendState") or "")
        self_node = data.get("Self") or {}
        raw_dns = str(self_node.get("DNSName") or "").rstrip(".")
        dns_name = raw_dns
        ips = self_node.get("TailscaleIPs") or []
        for ip in ips:
            if isinstance(ip, str) and "." in ip:
                ipv4 = ip
                break
        current_tailnet = data.get("CurrentTailnet") or {}
        tailnet_name = str(current_tailnet.get("MagicDNSSuffix") or current_tailnet.get("Name") or "")
    except Exception:
        pass

    running = backend_state.lower() == "running" or bool(dns_name)
    https_url = f"https://{dns_name}" if dns_name else ""
    pairing_uri = f"solace://connect?url={quote(https_url, safe='')}" if https_url else ""

    # Inspect `tailscale serve status --json` (falls back to plain text if older CLI).
    serve_active = False
    serve_target = ""
    src_rc, src_out, _ = _run_cmd([exe, "serve", "status", "--json"], timeout=4.0)
    if src_rc == 0 and src_out:
        try:
            sdata = json.loads(src_out)
            web = sdata.get("Web") or {}
            for host_key, cfg in web.items():
                handlers = (cfg or {}).get("Handlers") or {}
                for _path, handler in handlers.items():
                    proxy = str((handler or {}).get("Proxy") or "")
                    if proxy:
                        serve_target = proxy
                        if f":{companion_port}" in proxy:
                            serve_active = True
                            if not dns_name and ":" in host_key:
                                dns_name = host_key.split(":", 1)[0]
                                https_url = f"https://{dns_name}"
                                pairing_uri = f"solace://connect?url={quote(https_url, safe='')}"
        except Exception:
            pass
    if not serve_active:
        p_rc, p_out, _ = _run_cmd([exe, "serve", "status"], timeout=4.0)
        if p_rc == 0 and f":{companion_port}" in p_out and "https://" in p_out.lower():
            serve_active = True
            serve_target = f"http://127.0.0.1:{companion_port}"

    return {
        "installed": True,
        "running": running,
        "backend_state": backend_state,
        "dns_name": dns_name,
        "ipv4": ipv4,
        "https_url": https_url,
        "pairing_uri": pairing_uri,
        "serve_active": serve_active,
        "serve_target": serve_target,
        "tailnet_name": tailnet_name,
        "error": "",
    }


def enable_tailscale_https(companion_port: int = 8000) -> Dict[str, Any]:
    exe = shutil.which("tailscale")
    if not exe:
        return {"ok": False, "message": "Tailscale CLI is not installed on this machine.", "status": get_tailscale_status(companion_port)}
    rc, out, err = _run_cmd([exe, "serve", "--bg", str(int(companion_port))], timeout=10.0)
    status = get_tailscale_status(companion_port)
    if rc != 0:
        msg = err or out or "Failed to enable Tailscale HTTPS serve."
        return {"ok": False, "message": msg, "status": status}
    return {
        "ok": True,
        "message": f"Tailscale HTTPS active: {status.get('https_url') or 'port 443'} -> 127.0.0.1:{companion_port}",
        "status": status,
    }


def disable_tailscale_https(companion_port: int = 8000) -> Dict[str, Any]:
    exe = shutil.which("tailscale")
    if not exe:
        return {"ok": False, "message": "Tailscale CLI is not installed.", "status": get_tailscale_status(companion_port)}
    rc, out, err = _run_cmd([exe, "serve", "--https=443", "off"], timeout=8.0)
    if rc != 0:
        rc, out, err = _run_cmd([exe, "serve", "reset"], timeout=8.0)
    status = get_tailscale_status(companion_port)
    return {
        "ok": rc == 0,
        "message": "Tailscale HTTPS serve disabled." if rc == 0 else (err or out or "Failed to disable Tailscale serve."),
        "status": status,
    }


def get_adb_status(companion_port: int = 8000) -> Dict[str, Any]:
    exe = shutil.which("adb")
    if not exe:
        return {"installed": False, "devices": [], "tunnel_active": False, "tunnel_port": companion_port}
    rc, out, _ = _run_cmd([exe, "devices", "-l"], timeout=3.0)
    devices: List[Dict[str, str]] = []
    if rc == 0:
        for line in out.splitlines()[1:]:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) >= 2:
                serial, state = parts[0], parts[1]
                model = ""
                for tok in parts[2:]:
                    if tok.startswith("model:"):
                        model = tok.split(":", 1)[1].replace("_", " ")
                devices.append({"serial": serial, "state": state, "model": model or "Android device"})

    tunnel_active = False
    online = [d for d in devices if d["state"] == "device"]
    if online:
        r_rc, r_out, _ = _run_cmd([exe, "-s", online[0]["serial"], "reverse", "--list"], timeout=3.0)
        if r_rc == 0 and f"tcp:{companion_port}" in r_out:
            tunnel_active = True

    return {
        "installed": True,
        "devices": devices,
        "online_count": len(online),
        "tunnel_active": tunnel_active,
        "tunnel_port": companion_port,
    }


def link_usb_phone(companion_port: int = 8000) -> Dict[str, Any]:
    exe = shutil.which("adb")
    if not exe:
        return {"ok": False, "message": "ADB (Android Platform Tools) not found in PATH.", "status": get_adb_status(companion_port)}
    status = get_adb_status(companion_port)
    online = [d for d in status["devices"] if d["state"] == "device"]
    if not online:
        return {"ok": False, "message": "No authorized Android phone detected over USB. Enable USB Debugging and trust this PC.", "status": status}
    errors = []
    for dev in online:
        rc, _o, err = _run_cmd([exe, "-s", dev["serial"], "reverse", f"tcp:{companion_port}", f"tcp:{companion_port}"], timeout=5.0)
        if rc != 0:
            errors.append(f"{dev['serial']}: {err}")
    updated = get_adb_status(companion_port)
    if errors:
        return {"ok": False, "message": "; ".join(errors), "status": updated}
    return {
        "ok": True,
        "message": f"USB tunnel active on {len(online)} device(s) -> 127.0.0.1:{companion_port}",
        "status": updated,
    }


def _get_ram_metrics() -> Dict[str, Any]:
    if os.name == "nt":
        try:
            class _MEMORYSTATUSEX(ctypes.Structure):
                _fields_ = [
                    ("dwLength", ctypes.c_ulong),
                    ("dwMemoryLoad", ctypes.c_ulong),
                    ("ullTotalPhys", ctypes.c_ulonglong),
                    ("ullAvailPhys", ctypes.c_ulonglong),
                    ("ullTotalPageFile", ctypes.c_ulonglong),
                    ("ullAvailPageFile", ctypes.c_ulonglong),
                    ("ullTotalVirtual", ctypes.c_ulonglong),
                    ("ullAvailVirtual", ctypes.c_ulonglong),
                    ("sullAvailExtendedVirtual", ctypes.c_ulonglong),
                ]

            stat = _MEMORYSTATUSEX()
            stat.dwLength = ctypes.sizeof(_MEMORYSTATUSEX)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(stat)):
                total_mb = int(stat.ullTotalPhys / (1024 * 1024))
                used_mb = int((stat.ullTotalPhys - stat.ullAvailPhys) / (1024 * 1024))
                return {"used_mb": used_mb, "total_mb": total_mb, "percent": int(stat.dwMemoryLoad)}
        except Exception:
            pass
    try:
        meminfo = Path("/proc/meminfo").read_text(encoding="utf-8")
        vals = {}
        for line in meminfo.splitlines():
            if ":" in line:
                k, v = line.split(":", 1)
                vals[k.strip()] = int(v.strip().split()[0])
        total_mb = vals.get("MemTotal", 0) // 1024
        avail_mb = vals.get("MemAvailable", 0) // 1024
        used_mb = max(0, total_mb - avail_mb)
        pct = int(round(used_mb * 100 / total_mb)) if total_mb else 0
        return {"used_mb": used_mb, "total_mb": total_mb, "percent": pct}
    except Exception:
        return {"used_mb": 0, "total_mb": 0, "percent": 0}


def get_system_metrics() -> Dict[str, Any]:
    gpu: Optional[Dict[str, Any]] = None
    nvidia_smi = shutil.which("nvidia-smi")
    if nvidia_smi:
        rc, out, _ = _run_cmd(
            [
                nvidia_smi,
                "--query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu",
                "--format=csv,noheader,nounits",
            ],
            timeout=2.5,
        )
        if rc == 0 and out:
            line = out.splitlines()[0]
            parts = [p.strip() for p in line.split(",")]
            if len(parts) >= 5:
                try:
                    used = int(float(parts[1]))
                    total = int(float(parts[2]))
                    gpu = {
                        "name": parts[0],
                        "vram_used_mb": used,
                        "vram_total_mb": total,
                        "vram_percent": int(round(used * 100 / total)) if total > 0 else 0,
                        "utilization_pct": int(float(parts[3])),
                        "temp_c": int(float(parts[4])),
                    }
                except ValueError:
                    pass
    return {
        "gpu": gpu,
        "ram": _get_ram_metrics(),
        "python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
        "platform": sys.platform,
    }


def build_setup_checks(
    cfg: Dict[str, Any],
    tailscale: Dict[str, Any],
    adb: Dict[str, Any],
    services: Dict[str, Any],
    metrics: Dict[str, Any],
) -> List[Dict[str, Any]]:
    """Compute live green/amber checklist items for the interactive Setup Guide."""
    emo_py = Path(cfg.get("emotion_python") or "")
    emo_api = Path(cfg.get("emotion_dir") or "") / "emotion_api.py"
    gguf_ok = bool(cfg.get("llm_model_file") and Path(cfg["llm_model_file"]).is_file())
    llama_ok = bool(cfg.get("llama_server_exe") and Path(cfg["llama_server_exe"]).is_file())
    kokoro_ok = bool(cfg.get("kokoro_dir") and (Path(cfg["kokoro_dir"]) / "model.onnx").is_file())
    firebase_ok = bool(cfg.get("firebase_project_id")) or cfg.get("auth_mode") == "emulator"
    comp_running = bool((services.get("companion") or {}).get("healthy"))

    return [
        {
            "id": "hardware",
            "title": "Host Runtime & GPU",
            "ok": True,
            "detail": (
                f"Python {metrics['python']} · {metrics['gpu']['name']} ({metrics['gpu']['vram_total_mb']} MB VRAM)"
                if metrics.get("gpu")
                else f"Python {metrics['python']} · CPU mode (no NVIDIA GPU detected)"
            ),
        },
        {
            "id": "llm",
            "title": "Local Language Model (GGUF + llama.cpp)",
            "ok": (gguf_ok and llama_ok) or not cfg.get("llm_use_llamacpp"),
            "detail": (
                f"{Path(cfg['llm_model_file']).name} ready"
                if (gguf_ok and llama_ok)
                else ("Using built-in HuggingFace fallback" if not cfg.get("llm_use_llamacpp") else "Select a .gguf model & llama-server binary in Configuration")
            ),
        },
        {
            "id": "emotion",
            "title": "Emotion Engine Environment",
            "ok": (emo_api.is_file() and (cfg.get("emotion_python") == "python" or emo_py.is_file())) or not cfg.get("emotion_enabled"),
            "detail": (
                "Emotion venv & service ready"
                if emo_api.is_file()
                else "Emotion service disabled or path not configured"
            ),
        },
        {
            "id": "voice",
            "title": "Local Voice (Kokoro TTS + Whisper STT)",
            "ok": kokoro_ok or cfg.get("tts_engine") in ("piper", "mock"),
            "detail": (
                f"Kokoro ONNX found · STT: {cfg.get('stt_model')}"
                if kokoro_ok
                else f"Kokoro dir not set (using {cfg.get('tts_engine')} fallback) · STT: {cfg.get('stt_model')}"
            ),
        },
        {
            "id": "auth",
            "title": "Authentication (Firebase Project ID)",
            "ok": firebase_ok,
            "detail": (
                f"Firebase project: {cfg.get('firebase_project_id')}"
                if cfg.get("auth_mode") != "emulator" and cfg.get("firebase_project_id")
                else ("Local Firebase Emulator mode" if cfg.get("auth_mode") == "emulator" else "Missing SOLACE_FIREBASE_PROJECT_ID — set in Configuration")
            ),
        },
        {
            "id": "tailscale_https",
            "title": "Tailscale HTTPS Tunnel (Port 443)",
            "ok": bool(tailscale.get("serve_active")),
            "detail": (
                f"Live at {tailscale.get('https_url')} (port 443)"
                if tailscale.get("serve_active")
                else (
                    f"Tailscale connected ({tailscale.get('dns_name')}) — click 'Enable Tailscale HTTPS' in Phone Pairing"
                    if tailscale.get("running")
                    else "Install & sign in to Tailscale, enable MagicDNS + HTTPS Certificates in Tailscale Admin"
                )
            ),
        },
        {
            "id": "companion",
            "title": "Companion Server Online",
            "ok": comp_running,
            "detail": (
                f"Healthy on port {cfg.get('companion_port')} — ready for phone connections"
                if comp_running
                else "Click 'Start All Services' on the Dashboard"
            ),
        },
        {
            "id": "usb",
            "title": "USB Cable Fallback (Optional)",
            "ok": bool(adb.get("tunnel_active")),
            "detail": (
                f"ADB reverse active on port {adb.get('tunnel_port')}"
                if adb.get("tunnel_active")
                else (
                    f"{adb.get('online_count', 0)} phone(s) plugged in — click 'Link USB' if pairing over cable"
                    if adb.get("online_count", 0) > 0
                    else "Optional: plug in Android phone with USB debugging for cable-only mode"
                )
            ),
        },
    ]
