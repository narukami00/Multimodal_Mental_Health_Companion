/* Solace Server Control Panel — Client Controller */
(() => {
  const state = {
    snapshot: null,
    activeTab: "overview",
    activeLog: "companion",
    guideAudience: "personal",
    configDirty: false,
    pendingRestart: new Set(),
    modalTargets: [],
    lastQrUrl: "",
    ws: null,
  };

  // Map each config key to the service(s) that must restart when that key changes.
  // Keys omitted from this map (like organization_name or deployment_mode) apply live with zero restart!
  const RESTART_IMPACT = {
    emotion_enabled: ["emotion", "companion"],
    emotion_face_enabled: ["emotion", "companion"],
    emotion_port: ["emotion", "companion"],
    emotion_python: ["emotion"],
    emotion_models_dir: ["emotion"],
    llm_use_llamacpp: ["llm", "companion"],
    llm_model_file: ["llm"],
    llama_server_exe: ["llm"],
    llama_ngl: ["llm"],
    llama_ctx: ["llm"],
    llm_port: ["llm", "companion"],
    llm_fallback_hf_model: ["companion"],
    stt_model: ["companion"],
    tts_engine: ["companion"],
    tts_local_only: ["companion"],
    tts_threads: ["companion"],
    kokoro_dir: ["companion"],
    phone_stt_dir: ["companion"],
    phone_face_dir: ["companion"],
    auth_mode: ["companion"],
    firebase_project_id: ["companion"],
    firebase_emulator_host: ["companion"],
    companion_port: ["companion"],
    cors_origins: ["companion"],
  };

  const SERVICE_LABELS = {
    emotion: "Emotion Engine",
    llm: "Language Model (llama.cpp)",
    companion: "Companion Server",
  };

  const $ = (sel) => document.querySelector(sel);
  const $$ = (sel) => Array.from(document.querySelectorAll(sel));

  let toastTimer = null;
  function toast(msg, isError = false) {
    const el = $("#toast");
    el.textContent = msg;
    el.className = "toast show" + (isError ? " err" : "");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove("show"), 3600);
  }

  function esc(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function fmtUptime(sec) {
    if (!sec || sec <= 0) return "";
    if (sec < 60) return `${sec}s`;
    const m = Math.floor(sec / 60);
    const s = sec % 60;
    if (m < 60) return `${m}m ${s}s`;
    const h = Math.floor(m / 60);
    return `${h}h ${m % 60}m`;
  }

  function fmtTime(ms) {
    if (!ms) return "";
    const d = new Date(ms);
    return d.toLocaleTimeString([], { hour12: false, hour: "2-digit", minute: "2-digit", second: "2-digit" });
  }

  async function api(url, opts = {}) {
    const res = await fetch(url, {
      headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
      ...opts,
    });
    const text = await res.text();
    let data = {};
    try { data = text ? JSON.parse(text) : {}; } catch { data = { detail: text }; }
    if (!res.ok) {
      throw new Error(data.detail || data.message || `HTTP ${res.status}`);
    }
    return data;
  }

  async function copyText(val, label) {
    if (!val) {
      toast(`Nothing to copy for ${label}`, true);
      return;
    }
    try {
      await navigator.clipboard.writeText(val);
      toast(`Copied ${label}`);
    } catch {
      const ta = document.createElement("textarea");
      ta.value = val;
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      ta.remove();
      toast(`Copied ${label}`);
    }
  }

  /* Navigation */
  function switchTab(tab) {
    state.activeTab = tab;
    $$(".nav-btn").forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
    $$(".panel").forEach((p) => p.classList.toggle("active", p.id === `tab-${tab}`));
    if (tab === "overview") refreshLogs();
  }

  $$(".nav-btn").forEach((btn) => {
    btn.addEventListener("click", () => switchTab(btn.dataset.tab));
  });

  $("#btn-goto-pairing").addEventListener("click", () => switchTab("pairing"));

  /* Guide Audience Switcher */
  function renderAudienceNote() {
    const box = $("#guide-audience-callout");
    if (state.guideAudience === "organization") {
      box.innerHTML =
        `<strong>Organization / Group Hosting Mode:</strong> Run Solace on one dedicated workstation or clinic server with a GPU. ` +
        `Invite group members via Tailscale ACLs (sharing only this server node) or front port 8000 with an internal HTTPS reverse proxy. ` +
        `Share the <strong>HTTPS URL or QR code</strong> from Phone Pairing — each member signs in with their own Firebase account, stores their own journals on their own phone, and controls their own privacy toggles independently.`;
    } else {
      box.innerHTML =
        `<strong>Personal Self-Hosting Mode:</strong> Run Solace on your own PC or laptop. Your voice, language model, and optional emotion inference stay completely on your machine, reachable securely from your phone anywhere via <strong>Tailscale HTTPS (port 443)</strong> — or over a direct USB cable with zero network required.`;
    }
  }
  $$("#guide-audience-tabs .tab-chip").forEach((chip) => {
    chip.addEventListener("click", () => {
      state.guideAudience = chip.dataset.audience;
      $$("#guide-audience-tabs .tab-chip").forEach((c) => c.classList.toggle("active", c === chip));
      renderAudienceNote();
    });
  });
  renderAudienceNote();

  /* Rendering Live Snapshot */
  function renderSnapshot(snap) {
    state.snapshot = snap;
    const cfg = snap.config || {};
    const svcs = snap.services || {};
    const net = snap.network || {};
    const ts = net.tailscale || {};
    const usb = net.usb || {};
    const metrics = snap.metrics || {};
    const consent = snap.consent_monitor || {};
    const checks = snap.setup_checks || [];

    // Brand subtitle
    $("#sidebar-org-name").textContent = cfg.organization_name || "Local Control Panel";

    // Sidebar badges
    const runningCount = ["emotion", "llm", "companion"].filter((k) => svcs[k]?.healthy).length;
    const svcBadge = $("#nav-services-badge");
    svcBadge.textContent = `${runningCount}/3`;
    svcBadge.className = "nav-badge" + (runningCount === 3 ? "" : " warn");

    const tsBadge = $("#nav-ts-badge");
    tsBadge.textContent = ts.serve_active ? "443 ON" : (ts.running ? "Ready" : "Off");
    tsBadge.className = "nav-badge" + (ts.serve_active ? "" : " warn");

    const sessBadge = $("#nav-sessions-badge");
    sessBadge.textContent = String(consent.active_count || 0);
    sessBadge.className = "nav-badge" + ((consent.active_count || 0) > 0 ? "" : " warn");

    const okChecks = checks.filter((c) => c.ok).length;
    const chkBadge = $("#nav-checks-badge");
    chkBadge.textContent = `${okChecks}/${checks.length}`;
    chkBadge.className = "nav-badge" + (okChecks === checks.length ? "" : " warn");

    // Telemetry: GPU
    if (metrics.gpu) {
      const g = metrics.gpu;
      $("#gpu-vram-val").textContent = `${(g.vram_used_mb / 1024).toFixed(1)} / ${(g.vram_total_mb / 1024).toFixed(1)} GB`;
      $("#gpu-vram-bar").style.width = `${Math.min(100, g.vram_percent)}%`;
      $("#gpu-name-sub").textContent = `${g.name} · ${g.utilization_pct}% load`;
      $("#gpu-temp-pill").textContent = `${g.temp_c}°C`;
      $("#gpu-temp-pill").className = "pill " + (g.temp_c > 82 ? "err" : "ok");
    } else {
      $("#gpu-vram-val").textContent = "CPU / No NVIDIA GPU";
      $("#gpu-vram-bar").style.width = "0%";
      $("#gpu-name-sub").textContent = "Vulkan or CPU fallback available";
      $("#gpu-temp-pill").textContent = "CPU";
      $("#gpu-temp-pill").className = "pill";
    }

    // Telemetry: RAM
    const ram = metrics.ram || {};
    if (ram.total_mb > 0) {
      $("#ram-val").textContent = `${(ram.used_mb / 1024).toFixed(1)} / ${(ram.total_mb / 1024).toFixed(1)} GB`;
      $("#ram-bar").style.width = `${Math.min(100, ram.percent)}%`;
      $("#ram-pct-pill").textContent = `${ram.percent}%`;
      $("#ram-pct-pill").className = "pill " + (ram.percent > 88 ? "warn" : "ok");
    }
    $("#py-sub").textContent = `Python ${metrics.python || "?"} · ${cfg.deployment_mode === "organization" ? "Org Host" : "Personal Host"}`;

    // Telemetry: Route
    const activeUrl = ts.serve_active && ts.https_url
      ? ts.https_url
      : (usb.tunnel_active ? `http://127.0.0.1:${cfg.companion_port || 8000}` : (ts.https_url || "Not enabled"));
    $("#route-url-val").textContent = activeUrl;
    const rp = $("#route-status-pill");
    if (ts.serve_active) {
      rp.textContent = "Tailscale HTTPS · 443";
      rp.className = "pill ok";
    } else if (usb.tunnel_active) {
      rp.textContent = "USB Tunnel · 8000";
      rp.className = "pill ok";
    } else if (ts.running) {
      rp.textContent = "HTTPS Not Started";
      rp.className = "pill warn";
    } else {
      rp.textContent = "Local Only";
      rp.className = "pill";
    }

    // Service Cards
    renderServiceCard("emotion", svcs.emotion, cfg);
    renderServiceCard("llm", svcs.llm, cfg);
    renderServiceCard("companion", svcs.companion, cfg);

    // Phone Pairing Tab
    renderPairing(ts, usb, cfg);

    // Live Privacy Monitor Tab
    renderPrivacy(consent);

    // Setup Guide Checks
    renderSetupChecks(checks);

    // Config Form (populate only when not actively edited)
    if (!state.configDirty) {
      populateConfigForm(cfg, snap.catalog || {});
    }
  }

  function renderServiceCard(name, svc, cfg) {
    if (!svc) return;
    const portEl = $(`#port-${name}`);
    const statusEl = $(`#status-${name}`);
    const metaEl = $(`#meta-${name}`);

    const hostPrefix = name === "companion" ? (cfg.companion_host || "0.0.0.0") : "127.0.0.1";
    portEl.textContent = `${hostPrefix}:${svc.port}`;

    const stMap = {
      running: ["Healthy", "ok"],
      external: ["Running (External)", "ok"],
      starting: ["Starting…", "warn"],
      error: ["Error", "err"],
      stopped: ["Stopped", ""],
    };
    const [label, cls] = stMap[svc.status] || ["Stopped", ""];
    statusEl.textContent = svc.uptime_s ? `${label} · ${fmtUptime(svc.uptime_s)}` : label;
    statusEl.className = "pill " + cls;

    const pills = [];
    const h = svc.health || {};
    if (name === "emotion") {
      pills.push(`<span class="pill ${cfg.emotion_face_enabled ? "plum" : ""}">Face: ${cfg.emotion_face_enabled ? "ON" : "OFF"}</span>`);
      if (h.device) pills.push(`<span class="pill">${esc(h.device)}</span>`);
    } else if (name === "llm") {
      const mName = (cfg.llm_model_file || "").split(/[\\/]/).pop() || "No GGUF selected";
      pills.push(`<span class="pill coral">${esc(mName)}</span>`);
      pills.push(`<span class="pill">-ngl ${esc(cfg.llama_ngl)} · ctx ${esc(cfg.llama_ctx)}</span>`);
    } else if (name === "companion") {
      pills.push(`<span class="pill">STT: ${esc(cfg.stt_model || "base.en")}${h.stt_device ? " (" + esc(h.stt_device) + ")" : ""}</span>`);
      pills.push(`<span class="pill">TTS: ${esc(h.tts_engine || cfg.tts_engine || "auto")}</span>`);
      if (h.llm_model) pills.push(`<span class="pill ok">LLM: ${esc(h.llm_model)}</span>`);
    }
    if (state.pendingRestart.has(name) && (svc.status === "running" || svc.status === "external" || svc.status === "starting")) {
      pills.unshift(`<span class="pill warn">Restart needed to apply config</span>`);
    }
    metaEl.innerHTML = pills.join("");
  }

  function renderPairing(ts, usb, cfg) {
    const pill = $("#ts-detail-pill");
    if (ts.serve_active) {
      pill.textContent = "HTTPS Active (Port 443)";
      pill.className = "pill ok";
    } else if (ts.running) {
      pill.textContent = "Tailscale Connected · Serve Off";
      pill.className = "pill warn";
    } else if (ts.installed) {
      pill.textContent = "Tailscale Disconnected";
      pill.className = "pill err";
    } else {
      pill.textContent = "Tailscale Not Installed";
      pill.className = "pill err";
    }

    $("#ts-https-url").textContent = ts.https_url || "Connect Tailscale & enable MagicDNS";
    $("#ts-pairing-uri").textContent = ts.pairing_uri || "Available once MagicDNS is active";
    $("#ts-dns-val").textContent = ts.dns_name || "--";
    $("#ts-ip-val").textContent = ts.ipv4 || "--";
    $("#ts-target-val").textContent = ts.serve_target || `http://127.0.0.1:${cfg.companion_port || 8000}`;

    const qrValue = ts.https_url || "";
    if (qrValue && qrValue !== state.lastQrUrl) {
      state.lastQrUrl = qrValue;
      $("#qr-frame").innerHTML = `<img src="/api/qr.svg?text=${encodeURIComponent(qrValue)}" alt="Solace Tailscale HTTPS QR Code" />`;
    } else if (!qrValue && state.lastQrUrl !== "") {
      state.lastQrUrl = "";
      $("#qr-frame").innerHTML = `<span style="font-size:12.5px; color:var(--ink-muted); font-weight:700;">Enable Tailscale to generate QR</span>`;
    }

    // USB
    const usbPill = $("#usb-pill");
    if (usb.tunnel_active) {
      usbPill.textContent = `USB Tunnel Active · :${usb.tunnel_port}`;
      usbPill.className = "pill ok";
    } else if ((usb.online_count || 0) > 0) {
      usbPill.textContent = `${usb.online_count} Phone(s) Ready to Link`;
      usbPill.className = "pill warn";
    } else {
      usbPill.textContent = "No Phone Plugged In";
      usbPill.className = "pill";
    }
    const devBox = $("#usb-devices-list");
    const devs = usb.devices || [];
    if (devs.length === 0) {
      devBox.innerHTML = `<span class="pill">No ADB devices detected</span>`;
    } else {
      devBox.innerHTML = devs.map((d) =>
        `<span class="pill ${d.state === "device" ? "ok" : "warn"}">${esc(d.model)} (${esc(d.serial)} · ${esc(d.state)})</span>`
      ).join("");
    }
  }

  function renderPrivacy(consent) {
    const reachPill = $("#consent-reach-pill");
    if (consent.reachable) {
      reachPill.textContent = "Loopback Feed Live";
      reachPill.className = "pill ok";
    } else {
      reachPill.textContent = "Companion Offline";
      reachPill.className = "pill warn";
    }

    const sessions = consent.active_sessions || [];
    $("#active-sessions-count").textContent = `${sessions.length} active`;
    const listEl = $("#active-sessions-list");
    if (sessions.length === 0) {
      listEl.innerHTML = `<div class="card-soft" style="font-size:13px; color:var(--ink-muted); font-weight:700;">No phone connected right now.</div>`;
    } else {
      listEl.innerHTML = sessions.map((s) => {
        const c = s.consents || {};
        return `
          <div class="session-card">
            <div style="display:flex; align-items:center; justify-content:space-between; gap:8px;">
              <strong>Session ${esc(s.session)}</strong>
              <span class="pill ${s.in_call ? "coral" : "ok"}">${s.in_call ? "Live Call · " + esc(s.phase) : "Chat"} · ${fmtUptime(s.connected_s) || "0s"}</span>
            </div>
            <div class="consent-grid">
              <span class="pill ${c.emotion ? "ok" : ""}">Notice Sound: ${c.emotion ? "ON" : "OFF"}</span>
              <span class="pill ${c.face ? "plum" : ""}">Notice Face: ${c.face ? "ON" : "OFF"}</span>
              <span class="pill ${c.memory_profile ? "ok" : ""}">Share Profile: ${c.memory_profile ? "ON" : "OFF"}</span>
              <span class="pill ${c.tts ? "ok" : ""}">Speak Replies: ${c.tts ? "ON" : "OFF"}</span>
            </div>
          </div>`;
      }).join("");
    }

    const events = consent.events || [];
    const evEl = $("#consent-events-list");
    if (events.length === 0) {
      evEl.innerHTML = `<div class="card-soft" style="font-size:13px; color:var(--ink-muted); font-weight:700;">No consent events recorded yet. Toggle permissions in the Solace app to watch live enforcement.</div>`;
    } else {
      evEl.innerHTML = events.slice(0, 40).map((e) => {
        const cls = e.action.includes("refused") || e.action.includes("revoked")
          ? "coral"
          : (e.action.includes("allowed") || e.action === "connected" ? "ok" : "");
        return `
          <div class="event-row">
            <span class="event-time">${fmtTime(e.ts)}</span>
            <span class="pill ${cls}">${esc(e.kind)} · ${esc(e.action)}</span>
            <span style="font-weight:700; color:var(--ink);">${esc(e.session)}</span>
            <span style="color:var(--ink-soft); font-weight:600; flex:1;">${esc(e.detail)}</span>
          </div>`;
      }).join("");
    }
  }

  function renderSetupChecks(checks) {
    const grid = $("#setup-checks-grid");
    const okCount = checks.filter((c) => c.ok).length;
    const pill = $("#guide-ready-pill");
    pill.textContent = `${okCount} / ${checks.length} Ready`;
    pill.className = "pill " + (okCount === checks.length ? "ok" : "warn");

    grid.innerHTML = checks.map((c) => `
      <div class="check-item ${c.ok ? "ok" : ""}">
        <div class="check-badge">${c.ok ? "✓" : "!"}</div>
        <div>
          <div style="font-size:13.5px; font-weight:900;">${esc(c.title)}</div>
          <div style="font-size:12px; font-weight:600; color:var(--ink-soft); margin-top:2px;">${esc(c.detail)}</div>
        </div>
      </div>
    `).join("");
  }

  function populateConfigForm(cfg, catalog) {
    const form = $("#config-form");
    if (!form) return;

    // GGUF Select
    const ggufSel = $("#cfg-gguf-select");
    const ggufs = catalog.gguf_models || [];
    const ggufOpts = ggufs.map((m) => `<option value="${esc(m.path)}">${esc(m.name)} (${m.size_mb} MB)</option>`);
    if (cfg.llm_model_file && !ggufs.some((m) => m.path === cfg.llm_model_file)) {
      ggufOpts.unshift(`<option value="${esc(cfg.llm_model_file)}">${esc(cfg.llm_model_file)} (custom)</option>`);
    }
    if (ggufOpts.length === 0) {
      ggufOpts.push(`<option value="">No .gguf files found in LLM Models Directory</option>`);
    }
    ggufSel.innerHTML = ggufOpts.join("");

    // llama-server backends
    const llamaSel = $("#cfg-llama-select");
    const backends = catalog.llama_backends || [];
    const backOpts = backends.map((b) => `<option value="${esc(b.path)}">${esc(b.label)}</option>`);
    if (cfg.llama_server_exe && !backends.some((b) => b.path === cfg.llama_server_exe)) {
      backOpts.unshift(`<option value="${esc(cfg.llama_server_exe)}">${esc(cfg.llama_server_exe)} (custom)</option>`);
    }
    if (backOpts.length === 0) {
      backOpts.push(`<option value="">No llama-server executable found</option>`);
    }
    llamaSel.innerHTML = backOpts.join("");

    // STT models
    const sttSel = $("#cfg-stt-select");
    sttSel.innerHTML = (catalog.stt_models || ["base.en"]).map((m) => `<option value="${esc(m)}">${esc(m)}</option>`).join("");

    // TTS engines
    const ttsSel = $("#cfg-tts-select");
    ttsSel.innerHTML = (catalog.tts_engines || []).map((t) => `<option value="${esc(t.id)}">${esc(t.label)}</option>`).join("");

    // Auth modes
    const authSel = $("#cfg-auth-select");
    authSel.innerHTML = (catalog.auth_modes || []).map((a) => `<option value="${esc(a.id)}">${esc(a.label)}</option>`).join("");

    // Assign values
    for (const el of form.elements) {
      if (!el.name || !(el.name in cfg)) continue;
      if (el.type === "checkbox") {
        el.checked = Boolean(cfg[el.name]);
      } else {
        el.value = cfg[el.name] ?? "";
      }
    }
  }

  /* Live Logs */
  async function refreshLogs() {
    try {
      const data = await api(`/api/logs/${state.activeLog}?limit=200`);
      const box = $("#log-box");
      const lines = data.lines || [];
      if (lines.length === 0) {
        box.textContent = `No logs captured yet for "${state.activeLog}". Start this service from the panel to stream live output.`;
        return;
      }
      const atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
      box.innerHTML = lines.map((l) =>
        `<div class="log-line ${esc(l.level)}"><span class="log-ts">${fmtTime(l.ts)}</span>${esc(l.line)}</div>`
      ).join("");
      if (atBottom) box.scrollTop = box.scrollHeight;
    } catch {
      // ignore transient errors
    }
  }

  $$("#log-tabs .tab-chip").forEach((chip) => {
    chip.addEventListener("click", () => {
      state.activeLog = chip.dataset.log;
      $$("#log-tabs .tab-chip").forEach((c) => c.classList.toggle("active", c === chip));
      refreshLogs();
    });
  });

  /* Service Buttons */
  $$("[data-svc][data-act]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const svc = btn.dataset.svc;
      const act = btn.dataset.act;
      btn.disabled = true;
      try {
        const res = await api(`/api/services/${svc}/${act}`, { method: "POST" });
        if (res.ok !== false && (act === "restart" || act === "stop")) {
          state.pendingRestart.delete(svc);
        }
        toast(res.message || `${svc} ${act} requested`, res.ok === false);
        await pollOnce();
        await refreshLogs();
      } catch (e) {
        toast(e.message, true);
      } finally {
        btn.disabled = false;
      }
    });
  });

  $("#btn-start-all").addEventListener("click", async () => {
    const b = $("#btn-start-all");
    b.disabled = true;
    try {
      const res = await api("/api/services/all/start", { method: "POST" });
      toast(res.ok ? "Starting Solace engines…" : "Some services could not start — check logs", !res.ok);
      await pollOnce();
      await refreshLogs();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  $("#btn-stop-all").addEventListener("click", async () => {
    const b = $("#btn-stop-all");
    b.disabled = true;
    try {
      await api("/api/services/all/stop", { method: "POST" });
      toast("Stopped managed Solace engines.");
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  /* Tailscale & USB Actions */
  $("#btn-ts-enable").addEventListener("click", async () => {
    const b = $("#btn-ts-enable");
    b.disabled = true;
    try {
      const res = await api("/api/network/tailscale/enable", { method: "POST" });
      toast(res.message || "Tailscale HTTPS updated", !res.ok);
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  $("#btn-ts-disable").addEventListener("click", async () => {
    const b = $("#btn-ts-disable");
    b.disabled = true;
    try {
      const res = await api("/api/network/tailscale/disable", { method: "POST" });
      toast(res.message || "Tailscale HTTPS disabled", !res.ok);
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  $("#btn-usb-link").addEventListener("click", async () => {
    const b = $("#btn-usb-link");
    b.disabled = true;
    try {
      const res = await api("/api/network/usb/link", { method: "POST" });
      toast(res.message || "USB link updated", !res.ok);
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  $("#btn-copy-https").addEventListener("click", () => {
    copyText(state.snapshot?.network?.tailscale?.https_url || "", "HTTPS URL");
  });
  $("#btn-copy-pairing").addEventListener("click", () => {
    copyText(state.snapshot?.network?.tailscale?.pairing_uri || "", "Pairing link");
  });
  $("#btn-copy-quick-url").addEventListener("click", () => {
    const ts = state.snapshot?.network?.tailscale;
    const url = ts?.https_url || `http://127.0.0.1:${state.snapshot?.config?.companion_port || 8000}`;
    copyText(url, "Server URL");
  });

  /* Config Form */
  $("#config-form").addEventListener("input", () => {
    state.configDirty = true;
  });

  function closeRestartModal() {
    $("#restart-modal").classList.remove("open");
    state.modalTargets = [];
  }

  function openRestartModal(targets, hasExternal) {
    state.modalTargets = targets;
    $("#restart-modal-services").innerHTML = targets
      .map((name) => `<span class="pill coral">${esc(SERVICE_LABELS[name] || name)}</span>`)
      .join("");
    $("#restart-modal-body").textContent = hasExternal
      ? "Your configuration has been saved. One or more affected engines were started outside this Control Panel — restart managed engines below and manually restart external ones."
      : "Your configuration has been saved. Because you changed model or engine settings while services are running, the engine(s) below need a restart to apply your changes:";
    $("#restart-modal").classList.add("open");
  }

  $("#btn-modal-later").addEventListener("click", () => {
    state.modalTargets.forEach((s) => state.pendingRestart.add(s));
    closeRestartModal();
    toast("Saved! Affected service cards are marked 'Restart needed'.");
    if (state.snapshot) renderSnapshot(state.snapshot);
  });

  $("#btn-modal-restart").addEventListener("click", async () => {
    const targets = [...state.modalTargets];
    const btn = $("#btn-modal-restart");
    btn.disabled = true;
    try {
      const restarted = [];
      const warnings = [];
      for (const name of targets) {
        const res = await api(`/api/services/${name}/restart`, { method: "POST" });
        if (res.ok) {
          state.pendingRestart.delete(name);
          restarted.push(SERVICE_LABELS[name] || name);
        } else {
          warnings.push(res.message || `${name} could not restart`);
        }
      }
      closeRestartModal();
      if (warnings.length) {
        toast(warnings[0], true);
      } else {
        toast(`Restarting: ${restarted.join(", ")}`);
      }
      await pollOnce();
      await refreshLogs();
    } catch (e) {
      toast(e.message, true);
    } finally {
      btn.disabled = false;
    }
  });

  $("#restart-modal").addEventListener("click", (ev) => {
    if (ev.target === $("#restart-modal")) {
      state.modalTargets.forEach((s) => state.pendingRestart.add(s));
      closeRestartModal();
      if (state.snapshot) renderSnapshot(state.snapshot);
    }
  });

  $("#btn-save-cfg").addEventListener("click", async () => {
    const form = $("#config-form");
    const prevCfg = state.snapshot?.config || {};
    const svcs = state.snapshot?.services || {};
    const payload = {};
    const impacted = new Set();

    for (const el of form.elements) {
      if (!el.name) continue;
      let val;
      if (el.type === "checkbox") {
        val = el.checked;
      } else if (el.type === "number") {
        val = Number(el.value);
      } else {
        val = el.value;
      }
      payload[el.name] = val;
      if (prevCfg[el.name] !== val && RESTART_IMPACT[el.name]) {
        RESTART_IMPACT[el.name].forEach((s) => impacted.add(s));
      }
    }

    try {
      await api("/api/config", { method: "PUT", body: JSON.stringify(payload) });
      state.configDirty = false;
      await pollOnce();

      // Only prompt to restart services that are ACTUALLY currently running!
      const runningImpacted = [...impacted].filter((name) => {
        const st = svcs[name]?.status;
        return st === "running" || st === "starting" || st === "external";
      });

      if (runningImpacted.length === 0) {
        toast(
          impacted.size > 0
            ? "Configuration saved! Changes will apply when you start the server."
            : "Configuration saved and applied live — no restart needed."
        );
      } else {
        const hasExternal = runningImpacted.some((n) => svcs[n]?.external);
        openRestartModal(runningImpacted, hasExternal);
      }
    } catch (e) {
      toast(e.message, true);
    }
  });

  $("#btn-reset-cfg").addEventListener("click", async () => {
    try {
      await api("/api/config/reset", { method: "POST" });
      state.configDirty = false;
      toast("Auto-detected local defaults restored.");
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    }
  });

  $("#btn-export-cfg").addEventListener("click", () => {
    if (!state.snapshot?.config) return;
    const blob = new Blob([JSON.stringify(state.snapshot.config, null, 2)], { type: "application/json" });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = "solace-server-config.json";
    a.click();
    URL.revokeObjectURL(a.href);
    toast("Exported solace-server-config.json");
  });

  /* Live WebSocket + Fallback Polling */
  async function pollOnce() {
    try {
      const snap = await api("/api/state");
      renderSnapshot(snap);
    } catch {
      // handled by ws dot
    }
  }

  function connectWs() {
    const proto = location.protocol === "https:" ? "wss" : "ws";
    const ws = new WebSocket(`${proto}://${location.host}/ws/live`);
    state.ws = ws;
    ws.onopen = () => {
      $("#ws-live-dot").className = "dot ok";
      $("#ws-live-text").textContent = "Control Panel Live";
    };
    ws.onmessage = (ev) => {
      try {
        const msg = JSON.parse(ev.data);
        if (msg.type === "state" && msg.data) {
          renderSnapshot(msg.data);
          if (state.activeTab === "overview") refreshLogs();
        }
      } catch {
        // ignore
      }
    };
    ws.onclose = () => {
      $("#ws-live-dot").className = "dot warn";
      $("#ws-live-text").textContent = "Reconnecting…";
      setTimeout(connectWs, 2500);
    };
    ws.onerror = () => ws.close();
  }

  pollOnce().then(refreshLogs);
  connectWs();
})();
