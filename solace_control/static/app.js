/* Solace Server Control Panel — Interactive Controller */
(() => {
  const $ = (sel) => document.querySelector(sel);
  const $$ = (sel) => Array.from(document.querySelectorAll(sel));

  const state = {
    snapshot: null,
    activeTab: "core",
    activeLog: "companion",
    selectedNode: "companion",
    guideAudience: "personal",
    guideStep: 1,
    configDirty: false,
    pendingRestart: new Set(),
    modalTargets: [],
    lastQrUrl: "",
    lastFlushEventId: 0,
    logSeq: 0,
    gpuHistory: [],
    ramHistory: [],
    ws: null,
  };

  // Config keys that require restarting specific engine(s).
  // Omitted keys (organization_name, deployment_mode) apply live with zero restart.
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
    firebase_check_revoked: ["companion"],
    firebase_emulator_host: ["companion"],
    companion_port: ["companion"],
    cors_origins: ["companion"],
  };

  const SERVICE_LABELS = {
    emotion: "Emotion Engine (:8766)",
    llm: "Language Model (:8081)",
    companion: "Companion Gateway (:8000)",
  };

  /* -----------------------------------------------------------------------
   * Helpers
   * --------------------------------------------------------------------- */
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
    if (m < 60) return `${m}m ${sec % 60}s`;
    return `${Math.floor(m / 60)}h ${m % 60}m`;
  }

  function fmtTime(ms) {
    if (!ms) return "";
    return new Date(ms).toLocaleTimeString([], { hour12: false, hour: "2-digit", minute: "2-digit", second: "2-digit" });
  }

  async function api(url, opts = {}) {
    const res = await fetch(url, {
      headers: { "Content-Type": "application/json", ...(opts.headers || {}) },
      ...opts,
    });
    const text = await res.text();
    let data = {};
    try { data = text ? JSON.parse(text) : {}; } catch { data = { detail: text }; }
    if (!res.ok) throw new Error(data.detail || data.message || `HTTP ${res.status}`);
    return data;
  }

  async function copyText(val, label) {
    if (!val) {
      toast(`Nothing available to copy for ${label}`, true);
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

  /* -----------------------------------------------------------------------
   * Theme (Sunlit Paper Light / Forest Twilight Dark)
   * --------------------------------------------------------------------- */
  function applyTheme(theme) {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("solace-theme", theme);
    const isDark = theme === "dark";
    $("#theme-icon-sun").style.display = isDark ? "block" : "none";
    $("#theme-icon-moon").style.display = isDark ? "none" : "block";
  }

  applyTheme(localStorage.getItem("solace-theme") || "dark");
  $("#btn-theme-toggle").addEventListener("click", () => {
    const cur = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
    applyTheme(cur);
  });

  /* -----------------------------------------------------------------------
   * Canvas Engines (Living Sol Blob + Topology + Forest Fireflies)
   * --------------------------------------------------------------------- */
  const heroStage = new window.SolaceCanvas.SolaceHeroStage($("#hero-canvas"), $("#hero-stage"));
  new window.SolaceCanvas.ForestAtmosphere($("#atmosphere-canvas"));

  /* -----------------------------------------------------------------------
   * Navigation
   * --------------------------------------------------------------------- */
  function switchTab(tab) {
    state.activeTab = tab;
    $$(".nav-item").forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
    $$(".panel").forEach((p) => p.classList.toggle("active", p.id === `tab-${tab}`));
    if (tab === "core") {
      requestAnimationFrame(() => heroStage.resize());
      refreshLogs();
    }
  }

  $$(".nav-item").forEach((btn) => btn.addEventListener("click", () => switchTab(btn.dataset.tab)));
  $("#brand-home").addEventListener("click", (e) => {
    e.preventDefault();
    switchTab("core");
  });
  $("#btn-node-pair").addEventListener("click", (e) => {
    e.stopPropagation();
    switchTab("pairing");
  });

  // Clicking an orbital topology node highlights it and switches the live console stream
  $$(".topo-node").forEach((node) => {
    node.addEventListener("click", () => {
      const key = node.dataset.node;
      state.selectedNode = key;
      $$(".topo-node").forEach((n) => n.classList.toggle("selected", n === node));
      if (key === "companion" || key === "llm" || key === "emotion") {
        setActiveLog(key);
      } else if (key === "phone") {
        switchTab("pairing");
      }
    });
  });

  function setActiveLog(name) {
    state.activeLog = name;
    $$("#log-tabs .console-tab").forEach((c) => c.classList.toggle("active", c.dataset.log === name));
    refreshLogs();
  }

  $$("#log-tabs .console-tab").forEach((chip) => {
    chip.addEventListener("click", () => setActiveLog(chip.dataset.log));
  });

  /* -----------------------------------------------------------------------
   * Interactive Guide Walkthrough (Distinct Personal vs Organization flows)
   * --------------------------------------------------------------------- */
  const GUIDE_FLOWS = {
    personal: [
      {
        num: "01",
        tag: "SINGLE-USER",
        title: "Zero-Firebase Single-User Setup",
        desc: "Fresh installs default to Single-User Personal mode with an auto-generated 256-bit QR key. Drop any GGUF model or Kokoro voice folder in Configure whenever you want.",
        caption: "STEP 01 · SINGLE-USER HOST",
      },
      {
        num: "02",
        tag: "PRIVATE VPN",
        title: "Connect PC & Phone with Tailscale",
        desc: "Install free Tailscale on this PC and your phone, sign in to the same account, and turn on MagicDNS & HTTPS Certificates once in Tailscale Admin.",
        caption: "STEP 02 · TAILSCALE HTTPS",
      },
      {
        num: "03",
        tag: "ENGINES",
        title: "Wake Solace on the Core Screen",
        desc: "Click Wake Solace. Your local engines warm up and Tailscale automatically links encrypted HTTPS to your server.",
        caption: "STEP 03 · WAKE SOLACE",
      },
      {
        num: "04",
        tag: "SCAN QR",
        title: "Scan the QR Code in Solace",
        desc: "Open Solace → Chat → Connection → Scan QR and point at the Pairing tab. Pairs your address and private 256-bit key in one scan.",
        caption: "STEP 04 · QR PAIRING",
      },
      {
        num: "05",
        tag: "PRIVACY",
        title: "Verify Live Privacy & RAM Flushes",
        desc: "Toggle Notice how I sound or Notice my face on your phone and watch the 4-arc Consent Ring & RAM flush update in real time.",
        caption: "STEP 05 · LIVE PRIVACY",
      },
    ],
    organization: [
      {
        num: "01",
        tag: "FIREBASE",
        title: "Set Up Firebase Auth (Multi-User)",
        desc: "Register com.sysmentalhealth.solace_mobile in Firebase, enable Email/Password + Google Sign-In, add Android SHA-1 & SHA-256 signing fingerprints, place google-services.json in android/app/, and select Multi-User (Firebase Auth) in Configure.",
        caption: "STEP 01 · FIREBASE CONSOLE",
      },
      {
        num: "02",
        tag: "NETWORK",
        title: "Expose Server via Tailscale ACLs or Org TLS",
        desc: "Share only this workstation node to group members via Tailscale ACLs (with HTTPS Certificates enabled), or front port 8000 with your organization's HTTPS reverse proxy.",
        caption: "STEP 02 · GROUP ACCESS",
      },
      {
        num: "03",
        tag: "CAPACITY",
        title: "Tune Shared GPU & Models, Then Wake Solace",
        desc: "Choose your shared GGUF weights and GPU layers (-ngl) in Configure (toggle Server Face off if VRAM is tight), then click Wake Solace.",
        caption: "STEP 03 · SHARED HOST",
      },
      {
        num: "04",
        tag: "ONBOARD",
        title: "Share the Pairing QR with Group Members",
        desc: "Each member installs Solace, signs in with their own Firebase account, and scans the Pairing QR. Journals & history stay strictly on each person's phone.",
        caption: "STEP 04 · MEMBER SIGN-IN",
      },
      {
        num: "05",
        tag: "AUDIT",
        title: "Monitor Consent Live Without Seeing User Data",
        desc: "Use the Privacy tab to audit anonymized session consent flags (#xxxx) and RAM flushes — user transcripts, messages, and identities never appear here.",
        caption: "STEP 05 · ZERO-PII AUDIT",
      },
    ],
  };

  function renderGuideSteps() {
    const steps = GUIDE_FLOWS[state.guideAudience] || GUIDE_FLOWS.personal;
    const list = $("#walkthrough-steps");
    list.innerHTML = steps
      .map(
        (s, idx) => `
        <button class="walk-step ${state.guideStep === idx + 1 ? "active" : ""}" data-step="${idx + 1}">
          <span class="walk-num">${s.num}</span>
          <div>
            <div class="walk-title">${esc(s.title)}</div>
            <p class="walk-desc">${esc(s.desc)}</p>
          </div>
          <span class="spec-k">${s.tag}</span>
        </button>`
      )
      .join("");
    list.querySelectorAll(".walk-step").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.guideStep = Number(btn.dataset.step);
        renderGuideSteps();
        renderPhonePreview();
      });
    });
  }

  function renderPhonePreview() {
    const step = state.guideStep;
    const isOrg = state.guideAudience === "organization";
    const steps = GUIDE_FLOWS[state.guideAudience] || GUIDE_FLOWS.personal;
    const tsUrl = state.snapshot?.network?.tailscale?.https_url || "https://your-pc.tailnet.ts.net";
    $("#phone-preview-caption").textContent = (steps[step - 1] && steps[step - 1].caption) || "";

    const personalScreens = {
      1: `
        <div style="font-weight:800; font-size:13px;">Single-User Ready</div>
        <div class="phone-card">
          <div style="font-weight:800; margin-bottom:4px;">No Firebase Needed</div>
          <div style="color:#6f614e; line-height:1.5;">
            ✓ 256-bit QR Pairing Key<br/>
            ✓ Auto-detected Local LLM<br/>
            ✓ Whisper STT + Local TTS
          </div>
        </div>
        <div class="phone-card" style="background:#f7f2e7; font-size:11px; color:#6f614e;">
          Want to swap GGUF weights or Kokoro voices? Pick them in <strong>Configure</strong>.
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="config">Open Configure &rarr;</button>
        </div>
      `,
      2: `
        <div style="display:flex; justify-content:space-between; align-items:center;">
          <strong style="font-size:13px;">Tailscale App</strong>
          <span style="font-size:11px; font-weight:800; color:#2f8f6f;">● Active</span>
        </div>
        <div class="phone-card">
          <div style="font-weight:800;">Private HTTPS Link</div>
          <div style="font-family:var(--font-mono); font-size:10px; color:#6f614e; margin-top:4px; overflow-wrap:anywhere;">${esc(tsUrl)}</div>
          <div style="font-size:10.5px; color:#2f8f6f; font-weight:700; margin-top:6px;">Encrypted end-to-end</div>
        </div>
        <div class="phone-card" style="background:#f7f2e7; font-size:11px; color:#6f614e;">
          Enable <strong>MagicDNS</strong> &amp; <strong>HTTPS Certificates</strong> once in Tailscale Admin.
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="pairing">Open Pairing &rarr;</button>
        </div>
      `,
      3: `
        <div style="text-align:center; padding-top:8px;">
          <div class="phone-pulse-ring"></div>
          <div style="font-weight:800; font-size:13.5px; margin-top:8px;">Sol is Waking Up</div>
          <div style="font-size:11px; color:#6f614e; margin-top:2px;">Local engines starting cleanly</div>
        </div>
        <div class="phone-card" style="display:flex; flex-direction:column; gap:5px; font-family:var(--font-mono); font-size:10.5px;">
          <div><span style="color:#2f8f6f;">●</span> Companion Gateway · Ready</div>
          <div><span style="color:#2f8f6f;">●</span> Language Model · Ready</div>
          <div><span style="color:#2f8f6f;">●</span> Tailscale HTTPS · Ready</div>
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="core">Go to Core &rarr;</button>
        </div>
      `,
      4: `
        <div style="display:flex; justify-content:space-between; align-items:center;">
          <strong style="font-size:13px;">Connection</strong>
          <span style="font-size:10.5px; font-weight:800; color:#2f8f6f;">Live · 12 ms</span>
        </div>
        <div class="phone-card" style="text-align:center; background:#ffeae1; border-color:#ffcdb9; color:#a53c17; font-weight:800;">
          Scan QR Code
        </div>
        <div class="phone-card">
          <div style="font-weight:800; color:#1f6951;">Single-User key saved</div>
          <div style="font-family:var(--font-mono); font-size:9.5px; color:#6f614e; margin-top:3px; overflow-wrap:anywhere;">${esc(tsUrl)}</div>
        </div>
        <div style="margin-top:auto;">
          <div class="phone-btn">Connected</div>
        </div>
      `,
      5: `
        <div style="font-weight:800; font-size:13px;">Permissions &amp; privacy</div>
        <div class="phone-card" style="display:flex; flex-direction:column; gap:7px;">
          <div style="display:flex; justify-content:space-between;"><span>Notice how I sound</span><strong style="color:#2f8f6f;">ON</strong></div>
          <div style="display:flex; justify-content:space-between;"><span>Notice my face</span><strong style="color:#938472;">OFF</strong></div>
          <div style="display:flex; justify-content:space-between;"><span>Share profile with Sol</span><strong style="color:#2f8f6f;">ON</strong></div>
        </div>
        <div class="phone-card" style="background:#e6f6ef; border-color:#b8e6d2; color:#1d654d; font-weight:700; font-size:11px;">
          ✓ Face OFF &rarr; Server emotion RAM flushed immediately
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="privacy">Open Live Privacy &rarr;</button>
        </div>
      `,
    };

    const orgScreens = {
      1: `
        <div style="font-weight:800; font-size:13px;">Firebase Checklist</div>
        <div class="phone-card" style="line-height:1.55; color:#5a4d3d;">
          <strong>1. Auth Providers:</strong><br/>
          ✓ Email / Password enabled<br/>
          ✓ Google Sign-In enabled<br/>
          <strong>2. Android App Setup:</strong><br/>
          ✓ Package <code style="font-size:9.5px;">com.sysmentalhealth.solace_mobile</code><br/>
          ✓ SHA-1 &amp; SHA-256 added<br/>
          ✓ <code style="font-size:9.5px;">google-services.json</code> placed
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="config">Select Firebase Mode &rarr;</button>
        </div>
      `,
      2: `
        <div style="font-weight:800; font-size:13px;">Group Access Policy</div>
        <div class="phone-card" style="line-height:1.5; color:#5a4d3d;">
          Share only this server node via <strong>Tailscale ACLs</strong> or an internal HTTPS proxy on port 443.
        </div>
        <div class="phone-card" style="background:#f7f2e7; font-family:var(--font-mono); font-size:9.5px; overflow-wrap:anywhere;">
          ${esc(tsUrl)}
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="pairing">Open Pairing &rarr;</button>
        </div>
      `,
      3: `
        <div style="font-weight:800; font-size:13px;">Shared GPU Budget</div>
        <div class="phone-card" style="line-height:1.55; color:#5a4d3d;">
          • Turn off Server Face if VRAM &lt; 8 GB<br/>
          • Export JSON config to replicate across clinic machines
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="core">Go to Core &rarr;</button>
        </div>
      `,
      4: `
        <div style="font-weight:800; font-size:13px;">Member Onboarding</div>
        <div class="phone-card" style="line-height:1.5; color:#5a4d3d;">
          1. Member signs into Solace with their own Google or Email account.<br/>
          2. Scans the shared Pairing QR.<br/>
          3. Journals stay 100% private on their own phone.
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="pairing">Show Shared QR &rarr;</button>
        </div>
      `,
      5: `
        <div style="font-weight:800; font-size:13px;">Zero-PII Clinic Audit</div>
        <div class="phone-card" style="line-height:1.5; color:#5a4d3d;">
          Admins see anonymized tags (<code style="font-size:10px;">#4f9c</code>) and consent toggles only &mdash; never user identities, chat text, or voice recordings.
        </div>
        <div style="margin-top:auto;">
          <button class="phone-btn" data-jump="privacy">Open Live Privacy &rarr;</button>
        </div>
      `,
    };

    const screen = $("#phone-screen");
    screen.innerHTML = (isOrg ? orgScreens : personalScreens)[step] || "";
    screen.querySelectorAll("[data-jump]").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.jump));
    });

    $("#guide-audience-tip").innerHTML = isOrg
      ? "Each member signs in with their own account and controls their own privacy toggles."
      : "Next time, double-click <code>launch_solace_gui.bat</code> to open directly in your browser.";
  }

  $$("#guide-mode-tabs .console-tab").forEach((chip) => {
    chip.addEventListener("click", () => {
      state.guideAudience = chip.dataset.audience;
      state.guideStep = 1;
      $$("#guide-mode-tabs .console-tab").forEach((c) => c.classList.toggle("active", c === chip));
      renderGuideSteps();
      renderPhonePreview();
    });
  });

  renderGuideSteps();
  renderPhonePreview();

  /* -----------------------------------------------------------------------
   * Snapshot Renderer
   * --------------------------------------------------------------------- */
  function setRadial(arcId, pctId, pct) {
    const clamped = Math.max(0, Math.min(100, Number(pct) || 0));
    const circ = 238.76;
    const offset = circ * (1 - clamped / 100);
    $(arcId).style.strokeDashoffset = offset.toFixed(2);
    $(pctId).textContent = `${Math.round(clamped)}%`;
  }

  function renderSpark(lineId, areaId, history) {
    const { line, area } = window.SolaceCanvas.buildSparklinePaths(history, 180, 38);
    $(lineId).setAttribute("d", line);
    $(areaId).setAttribute("d", area);
  }

  function setLed(id, cls) {
    const el = $(id);
    if (el) el.className = "led" + (cls ? ` ${cls}` : "");
  }

  function renderConsentRing(session, recentlyFlushed) {
    const c = session.consents || {};
    // 4 quadrant arcs around r=48 (circumference 301.59; each quadrant = 62px + 13.4px gap)
    const arcs = [
      { key: "emotion", label: "SOUND", on: !!c.emotion, color: "#ffb534", rot: -84 },
      { key: "face", label: "FACE", on: !!c.face, color: "#9b8eff", rot: 6 },
      { key: "memory_profile", label: "PROFILE", on: !!c.memory_profile, color: "#44c496", rot: 96 },
      { key: "tts", label: "VOICE", on: !!c.tts, color: "#ff7f50", rot: 186 },
    ];
    const circ = 2 * Math.PI * 48; // 301.59
    const arcLen = 60;

    const svgArcs = arcs
      .map((a) => {
        const dashOffset = a.on ? circ - arcLen : circ - 4;
        return `
          <circle cx="66" cy="66" r="48" fill="none" stroke="var(--hairline)" stroke-width="8"
            stroke-dasharray="${arcLen} ${circ}" stroke-linecap="round" transform="rotate(${a.rot} 66 66)" />
          <circle class="consent-arc" cx="66" cy="66" r="48" stroke="${a.color}"
            stroke-dasharray="${circ}" stroke-dashoffset="${dashOffset.toFixed(1)}"
            opacity="${a.on ? "1" : "0.18"}" transform="rotate(${a.rot} 66 66)" />
        `;
      })
      .join("");

    const specRows = arcs
      .map(
        (a) => `
        <div class="spec-row">
          <span class="spec-k" style="color:${a.on ? a.color : "var(--ink-muted)"}">${a.label}</span>
          <span class="spec-v" style="color:${a.on ? "var(--ink)" : "var(--ink-muted)"}">${a.on ? "GRANTED" : "OFF"}</span>
        </div>`
      )
      .join("");

    return `
      <div class="ring-session-card ${recentlyFlushed ? "flushed" : ""}">
        <svg class="consent-ring-svg" viewBox="0 0 132 132">
          ${svgArcs}
          <text x="66" y="63" text-anchor="middle" fill="var(--ink)" font-family="var(--font-mono)" font-size="14" font-weight="800">${esc(session.session)}</text>
          <text x="66" y="79" text-anchor="middle" fill="var(--ink-muted)" font-family="var(--font-mono)" font-size="9.5" font-weight="700">${session.in_call ? "LIVE CALL" : "CHAT"}</text>
        </svg>
        <div class="spec-list" style="border-top:none; padding-top:0;">
          <div class="spec-row" style="margin-bottom:4px;">
            <span class="spec-k">CONNECTED</span>
            <span class="spec-v">${fmtUptime(session.connected_s) || "0s"}</span>
          </div>
          ${specRows}
        </div>
      </div>
    `;
  }

  function renderSnapshot(snap) {
    state.snapshot = snap;
    const cfg = snap.config || {};
    const svcs = snap.services || {};
    const net = snap.network || {};
    const ts = net.tailscale || {};
    const metrics = snap.metrics || {};
    const consent = snap.consent_monitor || {};
    const checks = snap.setup_checks || [];

    $("#top-org-name").textContent = cfg.organization_name || "Local Server Control";

    // Topbar indicators
    const healthyCount = ["emotion", "llm", "companion"].filter((k) => svcs[k]?.healthy).length;
    const anyStarting = ["emotion", "llm", "companion"].some((k) => svcs[k]?.status === "starting");
    $("#nav-count-core").textContent = `${healthyCount}/3`;
    $("#nav-dot-core").className = "nav-dot" + (healthyCount > 0 ? " on" : (anyStarting ? " warn" : ""));
    $("#nav-dot-pairing").className = "nav-dot" + (ts.serve_active ? " on" : (ts.running ? " warn" : ""));

    const activeSessions = consent.active_count || 0;
    $("#nav-count-privacy").textContent = String(activeSessions);
    $("#nav-dot-privacy").className = "nav-dot" + (activeSessions > 0 ? " on" : "");

    const okChecks = checks.filter((c) => c.ok).length;
    $("#nav-count-guide").textContent = `${okChecks}/${checks.length}`;

    // Determine Sol Blob Mode & Hero HUD
    const inCall = (consent.active_sessions || []).some((s) => s.in_call);
    let blobMode = "dormant";
    let kicker = "SOLACE CORE · DORMANT";
    let title = "Server Standing By";
    if (inCall || activeSessions > 0) {
      blobMode = "active";
      kicker = inCall ? "SOLACE CORE · LIVE CALL" : "SOLACE CORE · CONNECTED";
      title = inCall ? "Active Voice Session" : `${activeSessions} Phone Connected`;
    } else if (svcs.companion?.healthy) {
      blobMode = "online";
      kicker = "SOLACE CORE · ONLINE";
      title = "Ready for Phone Pairing";
    } else if (anyStarting || healthyCount > 0) {
      blobMode = "starting";
      kicker = "SOLACE CORE · WARMING UP";
      title = "Loading Local Models…";
    }
    $("#blob-kicker").textContent = kicker;
    $("#blob-title").textContent = title;

    const missingFirebase = cfg.auth_mode === "firebase" && !cfg.firebase_project_id;
    $("#blob-hint").textContent = missingFirebase
      ? "Set your Firebase Project ID in Configure — or switch to Single-User Personal mode"
      : "Drag or tap Sol · Click any orbital engine to inspect its console stream";

    // Feed living blob + animated topology canvas
    heroStage.updateState({
      mode: blobMode,
      topology: {
        phone: {
          state: ts.serve_active ? "online" : "stopped",
          active: activeSessions > 0,
        },
        companion: {
          state: svcs.companion?.status || "stopped",
          active: activeSessions > 0,
        },
        llm: {
          state: svcs.llm?.status || "stopped",
          active: activeSessions > 0 && !!svcs.llm?.healthy,
        },
        emotion: {
          state: svcs.emotion?.status || "stopped",
          active: (consent.active_sessions || []).some((s) => s.consents?.emotion),
        },
      },
    });

    // Orbital Node 1: Phone Link (Tailscale HTTPS)
    setLed("#led-phone", ts.serve_active ? "ok" : "warn");
    $("#st-phone").textContent = ts.serve_active ? "Ready" : "Setup Needed";
    $("#st-phone").className = "node-status-text " + (ts.serve_active ? "ok" : "warn");
    $("#sp-phone-route").textContent = ts.dns_name || "Not linked yet";
    $("#sp-phone-port").textContent = ts.serve_active ? "Encrypted HTTPS" : "Open Pairing";
    $("#sp-phone-sess").textContent = `${activeSessions} connected`;

    // Orbital Nodes 2-4: Engines
    updateEngineNode("companion", svcs.companion, cfg);
    updateEngineNode("llm", svcs.llm, cfg);
    updateEngineNode("emotion", svcs.emotion, cfg);

    // Telemetry: GPU Radial + Sparkline
    if (metrics.gpu) {
      const g = metrics.gpu;
      setRadial("#arc-gpu", "#pct-gpu", g.vram_percent);
      $("#val-gpu").textContent = `${(g.vram_used_mb / 1024).toFixed(1)} / ${(g.vram_total_mb / 1024).toFixed(1)} GB`;
      $("#sub-gpu").textContent = `${g.name} · ${g.utilization_pct}% load · ${g.temp_c}°C`;
      state.gpuHistory.push(g.vram_percent);
      if (state.gpuHistory.length > 40) state.gpuHistory.shift();
      renderSpark("#spark-gpu-line", "#spark-gpu-area", state.gpuHistory);
    } else {
      setRadial("#arc-gpu", "#pct-gpu", 0);
      $("#pct-gpu").textContent = "CPU";
      $("#val-gpu").textContent = "No NVIDIA GPU";
      $("#sub-gpu").textContent = "Vulkan or CPU fallback active";
    }

    // Telemetry: RAM Radial + Sparkline
    const ram = metrics.ram || {};
    if (ram.total_mb > 0) {
      setRadial("#arc-ram", "#pct-ram", ram.percent);
      $("#val-ram").textContent = `${(ram.used_mb / 1024).toFixed(1)} / ${(ram.total_mb / 1024).toFixed(1)} GB`;
      $("#sub-ram").textContent = `Python ${metrics.python || "?"} · ${cfg.deployment_mode === "organization" ? "Organization Host" : "Personal Host"}`;
      state.ramHistory.push(ram.percent);
      if (state.ramHistory.length > 40) state.ramHistory.shift();
      renderSpark("#spark-ram-line", "#spark-ram-area", state.ramHistory);
    }

    // Pairing Tab — calm Ready-to-Pair view OR single-step guided onboarding for new users
    const readyBox = $("#pairing-ready-box");
    const setupBox = $("#pairing-setup-box");
    const setupSteps = $("#ts-setup-steps");
    const setupActionWrap = $("#ts-setup-action-wrap");

    if (ts.serve_active && ts.https_url) {
      setLed("#ts-led", "ok");
      $("#ts-status-text").textContent = "Ready to Pair";
      $("#ts-status-text").className = "node-status-text ok";
      readyBox.style.display = "flex";
      setupBox.style.display = "none";
      $("#ts-https-url").textContent = ts.https_url;
      const modeNote = $("#pairing-mode-note");
      if (modeNote) {
        modeNote.innerHTML = cfg.auth_mode === "single_user"
          ? `<strong>Single-User Mode:</strong> Your QR code and copied link include your private 256-bit pairing key — no Google or Firebase sign-in required.`
          : `<strong>Multi-User Mode (Firebase):</strong> Each user signs into their own Solace account after scanning the QR code.`;
      }
    } else if (!ts.installed) {
      setLed("#ts-led", "warn");
      $("#ts-status-text").textContent = "Install Tailscale";
      $("#ts-status-text").className = "node-status-text warn";
      readyBox.style.display = "none";
      setupBox.style.display = "flex";
      $("#ts-setup-title").textContent = "Install Tailscale to pair your phone";
      setupSteps.innerHTML = `
        <li>Download and install free <a href="https://tailscale.com/download" target="_blank" rel="noreferrer" style="color:var(--coral); font-weight:700;">Tailscale Desktop</a> on this PC and sign in.</li>
        <li>Install the <strong>Tailscale</strong> app on your Android phone and sign in to the same account.</li>
        <li>Open <a href="https://login.tailscale.com/admin/dns" target="_blank" rel="noreferrer" style="color:var(--coral); font-weight:700;">Tailscale DNS Settings</a> and turn on <strong>MagicDNS</strong> and <strong>HTTPS Certificates</strong> (one-time).</li>
      `;
      setupActionWrap.style.display = "none";
    } else if (!ts.running) {
      setLed("#ts-led", "warn");
      $("#ts-status-text").textContent = "Sign In to Tailscale";
      $("#ts-status-text").className = "node-status-text warn";
      readyBox.style.display = "none";
      setupBox.style.display = "flex";
      $("#ts-setup-title").textContent = "Sign in to Tailscale Desktop";
      setupSteps.innerHTML = `
        <li>Click the <strong>Tailscale</strong> icon in your Windows system tray (bottom-right) and sign in.</li>
        <li>Make sure Tailscale is also turned on in your phone.</li>
        <li>This page will detect it automatically and show your QR code.</li>
      `;
      setupActionWrap.style.display = "none";
    } else {
      setLed("#ts-led", "warn");
      $("#ts-status-text").textContent = "Finish 1-Time HTTPS Setup";
      $("#ts-status-text").className = "node-status-text warn";
      readyBox.style.display = "none";
      setupBox.style.display = "flex";
      $("#ts-setup-title").textContent = "One last step to enable QR pairing";
      setupSteps.innerHTML = `
        <li>Open <a href="https://login.tailscale.com/admin/dns" target="_blank" rel="noreferrer" style="color:var(--coral); font-weight:700;">Tailscale DNS Settings</a> and make sure <strong>MagicDNS</strong> &amp; <strong>HTTPS Certificates</strong> are switched on.</li>
        <li>Click <strong>Finish HTTPS Setup</strong> below &mdash; Tailscale will remember this automatically from now on.</li>
      `;
      setupActionWrap.style.display = "flex";
    }

    const qrFrame = $("#qr-frame");
    qrFrame.classList.toggle("live", !!ts.serve_active);
    const qrVal = ts.serve_active ? (ts.pairing_uri || ts.https_url || "") : "";
    if (qrVal && qrVal !== state.lastQrUrl) {
      state.lastQrUrl = qrVal;
      $("#qr-slot").innerHTML = `<img src="/api/qr.svg?text=${encodeURIComponent(qrVal)}" alt="Solace Pairing QR Code" />`;
    } else if (!qrVal && state.lastQrUrl !== "") {
      state.lastQrUrl = "";
      $("#qr-slot").textContent = "QR appears once Tailscale is ready";
    }

    // Privacy Tab (4-Arc Consent Rings + Shockwave)
    setLed("#priv-led", consent.reachable ? "ok" : "warn");
    $("#priv-status-text").textContent = consent.reachable ? "Loopback Feed Live" : "Companion Offline";
    $("#priv-status-text").className = "node-status-text " + (consent.reachable ? "ok" : "warn");
    $("#priv-active-count").textContent = `${activeSessions} ACTIVE SESSION${activeSessions === 1 ? "" : "S"}`;

    const events = consent.events || [];
    const latestFlush = events.find((e) => e.action === "revoked_flushed");
    const flushNow = latestFlush && latestFlush.id > state.lastFlushEventId;
    if (latestFlush) state.lastFlushEventId = latestFlush.id;

    const sessions = consent.active_sessions || [];
    const ringsBox = $("#consent-rings-box");
    if (sessions.length === 0) {
      ringsBox.innerHTML = `<div style="font-size:13px; color:var(--ink-muted); padding:16px 0;">No phone connected. Connect Solace to inspect live 4-arc consent telemetry.</div>`;
    } else {
      ringsBox.innerHTML = sessions.map((s) => renderConsentRing(s, flushNow)).join("");
    }

    const evBox = $("#consent-events-list");
    if (events.length === 0) {
      evBox.innerHTML = `<div style="font-size:13px; color:var(--ink-muted); padding:16px 0;">Toggle permissions in the mobile app to watch real-time enforcement and RAM flushes here.</div>`;
    } else {
      evBox.innerHTML = events
        .slice(0, 45)
        .map((e) => {
          const isWarn = e.action.includes("refused") || e.action.includes("revoked");
          return `
            <div class="event-item">
              <span class="ev-time">${fmtTime(e.ts)}</span>
              <span class="ev-kind ${isWarn ? "warn" : "ok"}">${esc(e.kind)}.${esc(e.action)}</span>
              <span class="ev-sess">${esc(e.session)}</span>
              <span class="ev-detail">${esc(e.detail)}</span>
            </div>`;
        })
        .join("");
    }

    // Guide Live Readiness Panel (progress bar + clean rows with 1-click jump links)
    const jumpMap = {
      llm: ["config", "Configure →"],
      emotion: ["config", "Configure →"],
      voice: ["config", "Configure →"],
      auth: ["config", "Configure →"],
      tailscale_https: ["pairing", "Pairing →"],
      companion: ["core", "Core →"],
    };
    const pctReady = checks.length ? Math.round((okChecks / checks.length) * 100) : 0;
    $("#guide-ready-summary").textContent = `${okChecks} / ${checks.length} READY`;
    const readyBar = $("#guide-ready-bar");
    if (readyBar) readyBar.style.width = `${pctReady}%`;

    const checksGrid = $("#setup-checks-grid");
    checksGrid.innerHTML = checks
      .map((c) => {
        const jump = !c.ok && jumpMap[c.id] ? jumpMap[c.id] : null;
        return `
          <div class="check-tile">
            <div class="check-left">
              <span class="led ${c.ok ? "ok" : "warn"}"></span>
              <div class="check-body">
                <div class="check-title">${esc(c.title)}</div>
                <div class="check-detail" title="${esc(c.detail)}">${esc(c.detail)}</div>
              </div>
            </div>
            ${jump ? `<button class="check-jump" data-jump-tab="${jump[0]}">${jump[1]}</button>` : ""}
          </div>`;
      })
      .join("");
    checksGrid.querySelectorAll("[data-jump-tab]").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.jumpTab));
    });

    // Config Form
    if (!state.configDirty) populateConfigForm(cfg, snap.catalog || {});
    renderPhonePreview();
  }

  function updateEngineNode(name, svc, cfg) {
    if (!svc) return;
    const map = {
      running: ["Healthy", "ok"],
      external: ["External", "ok"],
      starting: ["Starting…", "warn"],
      error: ["Error", "err"],
      stopped: ["Stopped", ""],
    };
    const [label, cls] = map[svc.status] || ["Stopped", ""];
    setLed(`#led-${name}`, cls);
    const stEl = $(`#st-${name}`);
    stEl.textContent = svc.uptime_s ? `${label} · ${fmtUptime(svc.uptime_s)}` : label;
    stEl.className = "node-status-text " + cls;

    const rf = $(`#rf-${name}`);
    if (rf) {
      const running = svc.status === "running" || svc.status === "starting" || svc.status === "external";
      rf.classList.toggle("show", running && state.pendingRestart.has(name));
    }

    const h = svc.health || {};
    if (name === "companion") {
      $("#sp-comp-port").textContent = `:${svc.port}`;
      $("#sp-comp-stt").textContent = `${cfg.stt_model || "base.en"} · ${h.tts_engine || cfg.tts_engine || "auto"}`;
      $("#sp-comp-auth").textContent =
        cfg.auth_mode === "single_user"
          ? "Single-User (QR)"
          : (cfg.auth_mode === "emulator" ? "Emulator" : (cfg.firebase_project_id || "Missing ID"));
    } else if (name === "llm") {
      const fname = (cfg.llm_model_file || "").split(/[\\/]/).pop() || "Fallback HF";
      $("#sp-llm-model").textContent = cfg.llm_use_llamacpp ? fname : "HF Fallback";
      $("#sp-llm-ngl").textContent = `-ngl ${cfg.llama_ngl} · ${cfg.llama_ctx} ctx`;
      $("#sp-llm-port").textContent = `127.0.0.1:${svc.port}`;
    } else if (name === "emotion") {
      $("#sp-emo-face").textContent = cfg.emotion_face_enabled ? "Enabled" : "Off (VRAM save)";
      $("#sp-emo-dev").textContent = h.device || (cfg.emotion_enabled ? "Local GPU" : "Disabled");
      $("#sp-emo-port").textContent = `127.0.0.1:${svc.port}`;
    }
  }

  function populateConfigForm(cfg, catalog) {
    const form = $("#config-form");
    if (!form) return;

    const ggufSel = $("#cfg-gguf-select");
    const ggufs = catalog.gguf_models || [];
    const ggufOpts = ggufs.map((m) => `<option value="${esc(m.path)}">${esc(m.name)} (${m.size_mb} MB)</option>`);
    if (cfg.llm_model_file && !ggufs.some((m) => m.path === cfg.llm_model_file)) {
      ggufOpts.unshift(`<option value="${esc(cfg.llm_model_file)}">${esc(cfg.llm_model_file)}</option>`);
    }
    if (!ggufOpts.length) ggufOpts.push(`<option value="">No .gguf models found in folder</option>`);
    ggufSel.innerHTML = ggufOpts.join("");

    const llamaSel = $("#cfg-llama-select");
    const backends = catalog.llama_backends || [];
    const backOpts = backends.map((b) => `<option value="${esc(b.path)}">${esc(b.label)}</option>`);
    if (cfg.llama_server_exe && !backends.some((b) => b.path === cfg.llama_server_exe)) {
      backOpts.unshift(`<option value="${esc(cfg.llama_server_exe)}">${esc(cfg.llama_server_exe)}</option>`);
    }
    if (!backOpts.length) backOpts.push(`<option value="">No llama-server found</option>`);
    llamaSel.innerHTML = backOpts.join("");

    $("#cfg-stt-select").innerHTML = (catalog.stt_models || ["base.en"]).map((m) => `<option value="${esc(m)}">${esc(m)}</option>`).join("");
    $("#cfg-tts-select").innerHTML = (catalog.tts_engines || []).map((t) => `<option value="${esc(t.id)}">${esc(t.label)}</option>`).join("");
    $("#cfg-auth-select").innerHTML = (catalog.auth_modes || []).map((a) => `<option value="${esc(a.id)}">${esc(a.label)}</option>`).join("");

    for (const el of form.elements) {
      if (!el.name || !(el.name in cfg)) continue;
      if (el.type === "checkbox") el.checked = Boolean(cfg[el.name]);
      else el.value = cfg[el.name] ?? "";
    }
    const hint = $("#cfg-key-hint");
    if (hint && cfg.pairing_token_hint) {
      hint.textContent = `Active key: ${cfg.pairing_token_hint} · embedded automatically in QR`;
    }
    syncAuthFields();
  }

  function syncAuthFields() {
    const mode = $("#cfg-auth-select")?.value || "single_user";
    const isSingle = mode === "single_user";
    const isEmu = mode === "emulator";
    $("#cfg-single-user-wrap").style.display = isSingle ? "flex" : "none";
    $("#cfg-fb-project-wrap").style.display = isSingle ? "none" : "flex";
    $("#cfg-fb-revoked-wrap").style.display = mode === "firebase" ? "flex" : "none";
    $("#cfg-fb-emu-wrap").style.display = isEmu ? "flex" : "none";
  }

  $("#cfg-auth-select").addEventListener("change", syncAuthFields);

  $("#btn-rotate-key").addEventListener("click", async () => {
    const b = $("#btn-rotate-key");
    b.disabled = true;
    try {
      const res = await api("/api/config/rotate_key", { method: "POST" });
      await pollOnce();
      if (res.needs_restart) {
        openRestartModal(["companion"], !!state.snapshot?.services?.companion?.external);
      } else {
        toast("New 256-bit pairing key generated! QR code updated.");
      }
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  /* -----------------------------------------------------------------------
   * Logs
   * --------------------------------------------------------------------- */
  async function refreshLogs() {
    const seq = ++state.logSeq;
    const requestedLog = state.activeLog;
    try {
      const data = await api(`/api/logs/${requestedLog}?limit=200`);
      if (seq !== state.logSeq || requestedLog !== state.activeLog) return;
      const box = $("#log-box");
      const lines = data.lines || [];
      if (!lines.length) {
        box.textContent = `No logs captured yet for "${state.activeLog}". Wake Solace or start this engine to stream live output.`;
        return;
      }
      const atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
      box.innerHTML = lines
        .map((l) => `<div class="log-line ${esc(l.level)}"><span class="log-ts">${fmtTime(l.ts)}</span>${esc(l.line)}</div>`)
        .join("");
      if (atBottom) box.scrollTop = box.scrollHeight;
    } catch {
      // ignore transient errors
    }
  }

  /* -----------------------------------------------------------------------
   * Service Actions
   * --------------------------------------------------------------------- */
  $$("[data-svc][data-act]").forEach((btn) => {
    btn.addEventListener("click", async (ev) => {
      ev.stopPropagation();
      const svc = btn.dataset.svc;
      const act = btn.dataset.act;
      btn.disabled = true;
      try {
        const res = await api(`/api/services/${svc}/${act}`, { method: "POST" });
        if (res.ok !== false && (act === "restart" || act === "stop")) {
          state.pendingRestart.delete(svc);
        }
        heroStage.sim.pulse(0.8);
        toast(res.message || `${svc} ${act}`, res.ok === false);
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
      heroStage.sim.pulse(1.2);
      const res = await api("/api/services/all/start", { method: "POST" });
      toast(res.ok ? "Waking Solace engines…" : "Some engines could not start — check console", !res.ok);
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
      state.pendingRestart.clear();
      toast("Stopped managed Solace engines.");
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  /* -----------------------------------------------------------------------
   * Tailscale 1-Time HTTPS Setup & Copy Link
   * --------------------------------------------------------------------- */
  $("#btn-ts-enable").addEventListener("click", async () => {
    const b = $("#btn-ts-enable");
    b.disabled = true;
    try {
      const res = await api("/api/network/tailscale/enable", { method: "POST" });
      toast(res.ok ? "Tailscale HTTPS ready! You can scan the QR code now." : (res.message || "Could not finish HTTPS setup"), !res.ok);
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      b.disabled = false;
    }
  });

  $("#btn-copy-https").addEventListener("click", () => {
    const ts = state.snapshot?.network?.tailscale;
    const isSingle = state.snapshot?.config?.auth_mode === "single_user";
    copyText(isSingle ? (ts?.pairing_uri || ts?.https_url || "") : (ts?.https_url || ""), isSingle ? "Single-User pairing link" : "Server link");
  });

  /* -----------------------------------------------------------------------
   * Config Save + Smart Restart Confirmation Modal
   * --------------------------------------------------------------------- */
  $("#config-form").addEventListener("input", () => { state.configDirty = true; });
  $("#config-form").addEventListener("change", () => { state.configDirty = true; });

  function closeRestartModal() {
    $("#restart-modal").classList.remove("open");
    state.modalTargets = [];
  }

  function openRestartModal(targets, hasExternal) {
    state.modalTargets = targets;
    $("#restart-modal-services").innerHTML = targets.map((n) => `<div>● ${esc(SERVICE_LABELS[n] || n)}</div>`).join("");
    $("#restart-modal-body").textContent = hasExternal
      ? "Configuration saved. One or more affected engines were started externally — restart managed engines below and restart external ones manually."
      : "Configuration saved. The running engine(s) below need a restart for your new model or server settings to take effect:";
    $("#restart-modal").classList.add("open");
  }

  $("#btn-modal-later").addEventListener("click", () => {
    state.modalTargets.forEach((s) => state.pendingRestart.add(s));
    closeRestartModal();
    toast("Saved. Affected engines are marked 'Restart required'.");
    if (state.snapshot) renderSnapshot(state.snapshot);
  });

  $("#btn-modal-restart").addEventListener("click", async () => {
    const targets = [...state.modalTargets];
    const btn = $("#btn-modal-restart");
    btn.disabled = true;
    try {
      const restarted = [];
      const warns = [];
      for (const name of targets) {
        const res = await api(`/api/services/${name}/restart`, { method: "POST" });
        if (res.ok) {
          state.pendingRestart.delete(name);
          restarted.push(SERVICE_LABELS[name] || name);
        } else {
          warns.push(res.message || `${name} failed`);
        }
      }
      closeRestartModal();
      toast(warns.length ? warns[0] : `Restarting: ${restarted.join(", ")}`, !!warns.length);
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
    const saveBtn = $("#btn-save-cfg");
    saveBtn.disabled = true;
    const form = $("#config-form");
    const prev = state.snapshot?.config || {};
    const payload = {};
    const impacted = new Set();

    for (const el of form.elements) {
      if (!el.name) continue;
      const val = el.type === "checkbox" ? el.checked : (el.type === "number" ? Number(el.value) : el.value);
      payload[el.name] = val;
      if (prev[el.name] !== val && RESTART_IMPACT[el.name]) {
        RESTART_IMPACT[el.name].forEach((s) => impacted.add(s));
      }
    }

    try {
      await api("/api/config", { method: "PUT", body: JSON.stringify(payload) });
      state.configDirty = false;
      await pollOnce();

      const latestSvcs = state.snapshot?.services || {};
      const runningImpacted = [...impacted].filter((name) => {
        const st = latestSvcs[name]?.status;
        return st === "running" || st === "starting" || st === "external";
      });

      if (!runningImpacted.length) {
        toast(
          impacted.size > 0
            ? "Saved! New settings will apply next time you wake Solace."
            : "Saved and applied live — no restart needed."
        );
      } else {
        openRestartModal(runningImpacted, runningImpacted.some((n) => latestSvcs[n]?.external));
      }
    } catch (e) {
      toast(e.message, true);
    } finally {
      saveBtn.disabled = false;
    }
  });

  $("#btn-reset-cfg").addEventListener("click", async () => {
    const resetBtn = $("#btn-reset-cfg");
    resetBtn.disabled = true;
    try {
      await api("/api/config/reset", { method: "POST" });
      state.configDirty = false;
      toast("Auto-detected local defaults restored.");
      await pollOnce();
    } catch (e) {
      toast(e.message, true);
    } finally {
      resetBtn.disabled = false;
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

  /* -----------------------------------------------------------------------
   * Live WebSocket + Initial Poll
   * --------------------------------------------------------------------- */
  async function pollOnce() {
    try {
      renderSnapshot(await api("/api/state"));
    } catch {
      // handled by ws status
    }
  }

  function connectWs() {
    const proto = location.protocol === "https:" ? "wss" : "ws";
    const ws = new WebSocket(`${proto}://${location.host}/ws/live`);
    state.ws = ws;
    ws.onopen = () => {
      setLed("#ws-led", "ok");
      $("#ws-label").textContent = "127.0.0.1 · LIVE";
    };
    ws.onmessage = (ev) => {
      try {
        const msg = JSON.parse(ev.data);
        if (msg.type === "state" && msg.data) {
          renderSnapshot(msg.data);
          if (state.activeTab === "core") refreshLogs();
        }
      } catch {
        // ignore
      }
    };
    ws.onclose = () => {
      setLed("#ws-led", "warn");
      $("#ws-label").textContent = "RECONNECTING";
      setTimeout(connectWs, 2500);
    };
    ws.onerror = () => ws.close();
  }

  pollOnce().then(refreshLogs);
  connectWs();
})();
