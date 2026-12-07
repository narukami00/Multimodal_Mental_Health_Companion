/* Solace Visual Physics & Topology Engine
 * Faithful Canvas 2D port of Solace's Verlet liquid jelly (blob_simulation.dart + companion_blob.dart),
 * integrated with an animated orbital system topology and ambient Forest fireflies.
 */
(() => {
  const TAU = Math.PI * 2;

  /* -----------------------------------------------------------------------
   * 1. Verlet Liquid Jelly Physics (ported from BlobSimulation, 44 vertices)
   * --------------------------------------------------------------------- */
  class SolaceBlobSim {
    constructor(restRadius = 112, pointCount = 44) {
      this.restRadius = restRadius;
      this.n = pointCount;
      this.x = new Float64Array(pointCount);
      this.y = new Float64Array(pointCount);
      this.px = new Float64Array(pointCount);
      this.py = new Float64Array(pointCount);

      this.time = 0;
      this.mode = "dormant"; // dormant | starting | online | active
      this.energy = 0.15;
      this.targetEnergy = 0.15;
      this.inflation = 0.92;
      this.targetInflation = 0.92;

      this.pointer = { x: 0, y: 0, inside: false, down: false, grabIdx: -1 };
      this.ripples = []; // { t, strength }
      this.droplets = []; // { x, y, vx, vy, r, life, maxLife }

      this._seedRing(0.92);
    }

    _seedRing(scale = 1.0) {
      const r = this.restRadius * scale;
      for (let i = 0; i < this.n; i++) {
        const a = (i / this.n) * TAU;
        const cx = Math.cos(a) * r;
        const cy = Math.sin(a) * r;
        this.x[i] = cx;
        this.y[i] = cy;
        this.px[i] = cx;
        this.py[i] = cy;
      }
    }

    setMode(mode) {
      if (this.mode !== mode) {
        this.mode = mode;
        if (mode === "online" || mode === "active" || mode === "starting") {
          this.pulse(0.9);
        }
      }
      if (mode === "dormant") {
        this.targetEnergy = 0.14;
        this.targetInflation = 0.90;
      } else if (mode === "starting") {
        this.targetEnergy = 0.65;
        this.targetInflation = 1.02;
      } else if (mode === "online") {
        this.targetEnergy = 0.95;
        this.targetInflation = 1.0;
      } else {
        this.targetEnergy = 1.35;
        this.targetInflation = 1.06;
      }
    }

    pulse(strength = 1.0) {
      this.ripples.push({ t: 0, strength });
      // Gentle radial kick
      const kick = 2.1 * strength;
      for (let i = 0; i < this.n; i++) {
        const d = Math.hypot(this.x[i], this.y[i]) || 1;
        this.x[i] += (this.x[i] / d) * kick * (0.7 + 0.3 * Math.sin(i * 1.7));
        this.y[i] += (this.y[i] / d) * kick * (0.7 + 0.3 * Math.sin(i * 1.7));
      }
    }

    emitDroplets(cx, cy, count = 5) {
      for (let i = 0; i < count; i++) {
        const ang = Math.random() * TAU;
        const spd = 1.2 + Math.random() * 2.4;
        this.droplets.push({
          x: cx + Math.cos(ang) * 8,
          y: cy + Math.sin(ang) * 8,
          vx: Math.cos(ang) * spd,
          vy: Math.sin(ang) * spd - 0.5,
          r: 3 + Math.random() * 4.5,
          life: 0,
          maxLife: 0.7 + Math.random() * 0.55,
        });
      }
    }

    pointerMove(localX, localY) {
      this.pointer.x = localX;
      this.pointer.y = localY;
      const dist = Math.hypot(localX, localY);
      this.pointer.inside = dist < this.restRadius * 1.35;
    }

    pointerDown(localX, localY) {
      this.pointerMove(localX, localY);
      const dist = Math.hypot(localX, localY);
      if (dist > this.restRadius * 1.35) return false;
      this.pointer.down = true;
      let best = 0;
      let bestD = Infinity;
      for (let i = 0; i < this.n; i++) {
        const d = Math.hypot(this.x[i] - localX, this.y[i] - localY);
        if (d < bestD) {
          bestD = d;
          best = i;
        }
      }
      this.pointer.grabIdx = best;
      this.pulse(0.55);
      return true;
    }

    pointerUp() {
      if (this.pointer.down) {
        this.emitDroplets(this.pointer.x * 0.85, this.pointer.y * 0.85, 4);
      }
      this.pointer.down = false;
      this.pointer.grabIdx = -1;
    }

    step(dt) {
      const clamped = Math.min(dt, 0.033);
      this.energy += (this.targetEnergy - this.energy) * Math.min(1, clamped * 3.5);
      this.inflation += (this.targetInflation - this.inflation) * Math.min(1, clamped * 2.8);

      // Update ripples & droplets
      for (let i = this.ripples.length - 1; i >= 0; i--) {
        this.ripples[i].t += clamped;
        if (this.ripples[i].t > 1.4) this.ripples.splice(i, 1);
      }
      for (let i = this.droplets.length - 1; i >= 0; i--) {
        const d = this.droplets[i];
        d.life += clamped;
        d.x += d.vx;
        d.y += d.vy;
        d.vx *= 0.96;
        d.vy *= 0.96;
        if (d.life >= d.maxLife) this.droplets.splice(i, 1);
      }

      const substeps = 2;
      const subDt = clamped / substeps;
      for (let s = 0; s < substeps; s++) {
        this._substep(subDt);
      }
    }

    _substep(dt) {
      this.time += dt * (0.35 + this.energy * 0.95);
      const t = this.time;
      const n = this.n;

      // Irrational-frequency wander (never visibly repeats)
      const wanderAmp = 9.0 * Math.min(1.2, this.energy + 0.12);
      const anchorX = (Math.sin(t * 0.71) * 0.55 + Math.sin(t * 1.37 + 1.2) * 0.45) * wanderAmp;
      const anchorY = (Math.cos(t * 0.63 + 0.4) * 0.55 + Math.sin(t * 1.19 + 2.5) * 0.45) * wanderAmp;

      // Breathing modulation
      const breath =
        1.0 +
        (0.018 + 0.022 * this.energy) * Math.sin(t * 1.618) +
        (0.010 * this.energy) * Math.sin(t * 2.718 + 0.7);
      const activeRadius = this.restRadius * this.inflation * breath;

      // 1. Verlet integration + organic surface undulation
      const damping = 0.982;
      for (let i = 0; i < n; i++) {
        const vx = (this.x[i] - this.px[i]) * damping;
        const vy = (this.y[i] - this.py[i]) * damping;
        this.px[i] = this.x[i];
        this.py[i] = this.y[i];

        const a = (i / n) * TAU;
        // Organic non-looping surface wave along the membrane
        const wave =
          (Math.sin(a * 3 + t * 1.9) * 0.55 +
            Math.cos(a * 5 - t * 1.31) * 0.30 +
            Math.sin(a * 2 + t * 2.41) * 0.35) *
          (0.11 * this.energy);

        this.x[i] += vx + Math.cos(a) * wave;
        this.y[i] += vy + Math.sin(a) * wave;
      }

      // Subtle hover attraction when pointer is near (but not grabbed)
      if (this.pointer.inside && !this.pointer.down) {
        for (let i = 0; i < n; i++) {
          const dx = this.pointer.x - this.x[i];
          const dy = this.pointer.y - this.y[i];
          const d = Math.hypot(dx, dy);
          if (d < this.restRadius * 0.62 && d > 1) {
            const pull = (1 - d / (this.restRadius * 0.62)) * 0.28;
            this.x[i] += (dx / d) * pull;
            this.y[i] += (dy / d) * pull;
          }
        }
      }

      // 2. Constraint relaxation (4 passes, matching BlobSimulation)
      const restEdge = 2 * activeRadius * Math.sin(Math.PI / n);
      const restBend = 2 * activeRadius * Math.sin((2 * Math.PI) / n);
      const targetArea = Math.PI * activeRadius * activeRadius;
      const edgeStiff = 0.72;
      const bendStiff = 0.30;
      const areaStiff = 0.16;

      for (let iter = 0; iter < 4; iter++) {
        // Centroid anchor spring
        let cx = 0;
        let cy = 0;
        for (let i = 0; i < n; i++) {
          cx += this.x[i];
          cy += this.y[i];
        }
        cx /= n;
        cy /= n;
        const ax = (anchorX - cx) * 0.012;
        const ay = (anchorY - cy) * 0.012;
        for (let i = 0; i < n; i++) {
          this.x[i] += ax;
          this.y[i] += ay;
        }

        // Grabbed vertex constraint (clamped reach so skin stretches cleanly without tearing)
        if (this.pointer.down && this.pointer.grabIdx >= 0) {
          const g = this.pointer.grabIdx;
          const maxReach = activeRadius * (1.0 + 0.30);
          let tx = this.pointer.x;
          let ty = this.pointer.y;
          const td = Math.hypot(tx - cx, ty - cy);
          if (td > maxReach) {
            tx = cx + ((tx - cx) / td) * maxReach;
            ty = cy + ((ty - cy) / td) * maxReach;
          }
          for (let offset = -3; offset <= 3; offset++) {
            const idx = (g + offset + n) % n;
            const w = Math.exp(-(offset * offset) / 4.2) * 0.35;
            this.x[idx] += (tx - this.x[idx]) * w;
            this.y[idx] += (ty - this.y[idx]) * w;
          }
        }

        // Edge length constraints (1st neighbor)
        for (let i = 0; i < n; i++) {
          const j = (i + 1) % n;
          const dx = this.x[j] - this.x[i];
          const dy = this.y[j] - this.y[i];
          const d = Math.hypot(dx, dy) || 1e-6;
          const corr = ((d - restEdge) / d) * 0.5 * edgeStiff;
          this.x[i] += dx * corr;
          this.y[i] += dy * corr;
          this.x[j] -= dx * corr;
          this.y[j] -= dy * corr;
        }

        // Bending constraints (2nd neighbor)
        for (let i = 0; i < n; i++) {
          const j = (i + 2) % n;
          const dx = this.x[j] - this.x[i];
          const dy = this.y[j] - this.y[i];
          const d = Math.hypot(dx, dy) || 1e-6;
          const corr = ((d - restBend) / d) * 0.5 * bendStiff;
          this.x[i] += dx * corr;
          this.y[i] += dy * corr;
          this.x[j] -= dx * corr;
          this.y[j] -= dy * corr;
        }

        // Area preservation constraint (keeps it behaving like a pressurized liquid bubble)
        let area = 0;
        let perim = 0;
        for (let i = 0; i < n; i++) {
          const j = (i + 1) % n;
          area += this.x[i] * this.y[j] - this.x[j] * this.y[i];
          perim += Math.hypot(this.x[j] - this.x[i], this.y[j] - this.y[i]);
        }
        area = Math.abs(area) * 0.5;
        if (perim > 1) {
          const push = ((targetArea - area) / perim) * areaStiff;
          for (let i = 0; i < n; i++) {
            const prev = (i - 1 + n) % n;
            const next = (i + 1) % n;
            const ex = this.x[next] - this.x[prev];
            const ey = this.y[next] - this.y[prev];
            const len = Math.hypot(ex, ey) || 1;
            // Outward normal
            const nx = ey / len;
            const ny = -ex / len;
            this.x[i] += nx * push;
            this.y[i] += ny * push;
          }
        }
      }
    }

    /* Smooth closed quadratic-midpoint spline path at given scale around centroid */
    tracePath(ctx, cx, cy, scale = 1.0) {
      const n = this.n;
      let mx0 = 0;
      let my0 = 0;
      for (let i = 0; i < n; i++) {
        mx0 += this.x[i];
        my0 += this.y[i];
      }
      mx0 /= n;
      my0 /= n;

      const px = (i) => cx + mx0 + (this.x[i] - mx0) * scale;
      const py = (i) => cy + my0 + (this.y[i] - my0) * scale;

      ctx.beginPath();
      const sx = (px(n - 1) + px(0)) * 0.5;
      const sy = (py(n - 1) + py(0)) * 0.5;
      ctx.moveTo(sx, sy);
      for (let i = 0; i < n; i++) {
        const next = (i + 1) % n;
        const x1 = px(i);
        const y1 = py(i);
        const midX = (x1 + px(next)) * 0.5;
        const midY = (y1 + py(next)) * 0.5;
        ctx.quadraticCurveTo(x1, y1, midX, midY);
      }
      ctx.closePath();
    }
  }

  /* -----------------------------------------------------------------------
   * 2. Integrated Hero Stage: Animated Topology Filaments + Living Sol Blob
   * --------------------------------------------------------------------- */
  class SolaceHeroStage {
    constructor(canvas, container) {
      this.canvas = canvas;
      this.ctx = canvas.getContext("2d");
      this.container = container;
      this.sim = new SolaceBlobSim(104, 44);
      this.width = 0;
      this.height = 0;
      this.dpr = Math.min(window.devicePixelRatio || 1, 2);
      this.center = { x: 0, y: 0 };
      this.lastTs = performance.now();
      this.topology = {
        phone: { state: "off", active: false },
        companion: { state: "stopped", active: false },
        llm: { state: "stopped", active: false },
        emotion: { state: "stopped", active: false },
      };
      this.packets = [
        { node: "phone", t: 0.1, dir: 1, speed: 0.34 },
        { node: "phone", t: 0.6, dir: -1, speed: 0.28 },
        { node: "companion", t: 0.2, dir: 1, speed: 0.38 },
        { node: "companion", t: 0.72, dir: -1, speed: 0.30 },
        { node: "llm", t: 0.15, dir: 1, speed: 0.35 },
        { node: "llm", t: 0.65, dir: -1, speed: 0.32 },
        { node: "emotion", t: 0.3, dir: 1, speed: 0.30 },
        { node: "emotion", t: 0.8, dir: -1, speed: 0.26 },
      ];
      this.nodeAnchors = {};
      this._bindEvents();
      this.resize();
      this._loop = this._loop.bind(this);
      requestAnimationFrame(this._loop);
    }

    _bindEvents() {
      const toLocal = (ev) => {
        const rect = this.canvas.getBoundingClientRect();
        return {
          x: ev.clientX - rect.left - this.center.x,
          y: ev.clientY - rect.top - this.center.y,
        };
      };

      this.canvas.addEventListener("pointermove", (ev) => {
        const p = toLocal(ev);
        this.sim.pointerMove(p.x, p.y);
        this.canvas.style.cursor = this.sim.pointer.down
          ? "grabbing"
          : (this.sim.pointer.inside ? "grab" : "default");
      });

      this.canvas.addEventListener("pointerdown", (ev) => {
        const p = toLocal(ev);
        if (this.sim.pointerDown(p.x, p.y)) {
          this.canvas.setPointerCapture(ev.pointerId);
          this.canvas.style.cursor = "grabbing";
        }
      });

      const release = () => {
        this.sim.pointerUp();
        this.canvas.style.cursor = this.sim.pointer.inside ? "grab" : "default";
      };
      this.canvas.addEventListener("pointerup", release);
      this.canvas.addEventListener("pointercancel", release);
      this.canvas.addEventListener("pointerleave", () => {
        if (!this.sim.pointer.down) {
          this.sim.pointer.inside = false;
        }
      });

      window.addEventListener("resize", () => this.resize());
    }

    resize() {
      const rect = this.container.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      this.width = rect.width;
      this.height = rect.height;
      this.canvas.width = Math.round(rect.width * this.dpr);
      this.canvas.height = Math.round(rect.height * this.dpr);
      this.ctx.setTransform(this.dpr, 0, 0, this.dpr, 0, 0);
      this.center = { x: rect.width * 0.5, y: rect.height * 0.5 };
      this._measureAnchors();
    }

    _measureAnchors() {
      const base = this.container.getBoundingClientRect();
      ["phone", "companion", "llm", "emotion"].forEach((key) => {
        const el = this.container.querySelector(`[data-node="${key}"]`);
        if (!el) return;
        const r = el.getBoundingClientRect();
        const cx = r.left - base.left + r.width * 0.5;
        const cy = r.top - base.top + r.height * 0.5;
        // Connect on the inner edge facing the center blob
        const onLeft = cx < this.center.x;
        this.nodeAnchors[key] = {
          x: onLeft ? r.right - base.left - 4 : r.left - base.left + 4,
          y: cy,
          onLeft,
        };
      });
    }

    updateState({ mode, topology }) {
      this.sim.setMode(mode);
      if (topology) this.topology = topology;
      this._measureAnchors();
    }

    _isDark() {
      return document.documentElement.dataset.theme === "dark";
    }

    _palette() {
      const dark = this._isDark();
      const mode = this.sim.mode;
      if (mode === "dormant") {
        return dark
          ? {
              aura1: "rgba(155, 145, 130, 0.14)",
              aura2: "rgba(110, 102, 92, 0.05)",
              c0: "rgba(218, 210, 198, 0.36)",
              c1: "rgba(156, 146, 134, 0.30)",
              c2: "rgba(110, 102, 94, 0.28)",
              c3: "rgba(82, 76, 70, 0.34)",
              inner0: "rgba(220, 212, 200, 0.16)",
              inner1: "rgba(160, 150, 138, 0.10)",
              heart0: "rgba(190, 178, 162, 0.14)",
              rim: "rgba(255, 248, 235, 0.22)",
            }
          : {
              aura1: "rgba(176, 162, 144, 0.18)",
              aura2: "rgba(150, 138, 122, 0.06)",
              c0: "rgba(244, 238, 228, 0.72)",
              c1: "rgba(202, 190, 174, 0.58)",
              c2: "rgba(164, 152, 138, 0.50)",
              c3: "rgba(130, 120, 108, 0.52)",
              inner0: "rgba(255, 250, 240, 0.32)",
              inner1: "rgba(210, 198, 182, 0.20)",
              heart0: "rgba(178, 164, 148, 0.22)",
              rim: "rgba(255, 255, 255, 0.58)",
            };
      }
      if (mode === "starting") {
        return {
          aura1: "rgba(255, 181, 52, 0.28)",
          aura2: "rgba(255, 145, 72, 0.12)",
          c0: "rgba(255, 246, 214, 0.76)",
          c1: "rgba(255, 196, 78, 0.62)",
          c2: "rgba(255, 148, 72, 0.52)",
          c3: "rgba(228, 106, 48, 0.56)",
          inner0: "rgba(255, 245, 214, 0.44)",
          inner1: "rgba(255, 188, 66, 0.30)",
          heart0: "rgba(255, 146, 70, 0.36)",
          rim: dark ? "rgba(255, 238, 200, 0.46)" : "rgba(255, 255, 255, 0.72)",
        };
      }
      if (mode === "active") {
        return {
          aura1: "rgba(255, 165, 62, 0.34)",
          aura2: "rgba(63, 186, 142, 0.16)",
          c0: "rgba(255, 246, 220, 0.78)",
          c1: "rgba(255, 186, 62, 0.64)",
          c2: "rgba(255, 122, 74, 0.56)",
          c3: "rgba(232, 92, 52, 0.60)",
          inner0: "rgba(255, 248, 224, 0.48)",
          inner1: "rgba(255, 186, 58, 0.34)",
          heart0: "rgba(255, 118, 72, 0.42)",
          rim: dark ? "rgba(255, 242, 212, 0.55)" : "rgba(255, 255, 255, 0.80)",
        };
      }
      // online: signature Solace translucent backlit amber-coral jelly
      return {
        aura1: dark ? "rgba(255, 181, 52, 0.28)" : "rgba(255, 181, 52, 0.24)",
        aura2: dark ? "rgba(255, 127, 80, 0.14)" : "rgba(255, 127, 80, 0.11)",
        c0: "rgba(255, 243, 214, 0.70)",
        c1: "rgba(255, 181, 52, 0.58)",
        c2: "rgba(255, 127, 80, 0.50)",
        c3: "rgba(232, 96, 52, 0.52)",
        inner0: "rgba(255, 243, 214, 0.42)",
        inner1: "rgba(255, 181, 52, 0.30)",
        heart0: "rgba(255, 127, 80, 0.34)",
        rim: dark ? "rgba(255, 240, 208, 0.42)" : "rgba(255, 255, 255, 0.70)",
      };
    }

    _bezierPoint(p0, p1, p2, p3, t) {
      const u = 1 - t;
      const tt = t * t;
      const uu = u * u;
      const uuu = uu * u;
      const ttt = tt * t;
      return {
        x: uuu * p0.x + 3 * uu * t * p1.x + 3 * u * tt * p2.x + ttt * p3.x,
        y: uuu * p0.y + 3 * uu * t * p1.y + 3 * u * tt * p2.y + ttt * p3.y,
      };
    }

    _drawTopology(dt) {
      const ctx = this.ctx;
      const dark = this._isDark();
      const cx = this.center.x;
      const cy = this.center.y;

      // Subtle concentric orbital guide rings behind Sol
      ctx.save();
      ctx.strokeStyle = dark ? "rgba(255, 238, 210, 0.055)" : "rgba(92, 74, 52, 0.065)";
      ctx.lineWidth = 1;
      for (const rad of [146, 198]) {
        ctx.beginPath();
        ctx.arc(cx, cy, rad, 0, TAU);
        ctx.stroke();
      }
      ctx.restore();

      const curves = {};
      for (const [key, anchor] of Object.entries(this.nodeAnchors)) {
        const info = this.topology[key] || { state: "stopped", active: false };
        const isOn = info.state === "running" || info.state === "external" || info.state === "online";
        const isStarting = info.state === "starting";

        const angle = Math.atan2(anchor.y - cy, anchor.x - cx);
        const start = {
          x: cx + Math.cos(angle) * 112,
          y: cy + Math.sin(angle) * 112,
        };
        const end = { x: anchor.x, y: anchor.y };
        const dx = end.x - start.x;
        const c1 = { x: start.x + dx * 0.48, y: start.y };
        const c2 = { x: end.x - dx * 0.44, y: end.y };
        curves[key] = { start, c1, c2, end, isOn, isStarting, active: info.active };

        ctx.save();
        ctx.beginPath();
        ctx.moveTo(start.x, start.y);
        ctx.bezierCurveTo(c1.x, c1.y, c2.x, c2.y, end.x, end.y);
        if (isOn) {
          const grad = ctx.createLinearGradient(start.x, start.y, end.x, end.y);
          if (key === "phone" && info.active) {
            grad.addColorStop(0, "rgba(255, 142, 83, 0.58)");
            grad.addColorStop(1, "rgba(63, 186, 142, 0.70)");
          } else if (key === "emotion") {
            grad.addColorStop(0, "rgba(255, 165, 72, 0.42)");
            grad.addColorStop(1, "rgba(139, 122, 248, 0.56)");
          } else {
            grad.addColorStop(0, "rgba(255, 181, 52, 0.52)");
            grad.addColorStop(1, "rgba(255, 127, 80, 0.58)");
          }
          ctx.strokeStyle = grad;
          ctx.lineWidth = info.active ? 2.4 : 1.75;
        } else if (isStarting) {
          ctx.strokeStyle = "rgba(255, 181, 52, 0.45)";
          ctx.setLineDash([5, 6]);
          ctx.lineWidth = 1.6;
        } else {
          ctx.strokeStyle = dark ? "rgba(255, 240, 215, 0.10)" : "rgba(92, 74, 52, 0.13)";
          ctx.setLineDash([3, 6]);
          ctx.lineWidth = 1.15;
        }
        ctx.stroke();

        // Anchor terminal dot
        ctx.beginPath();
        ctx.arc(end.x, end.y, isOn ? 4 : 3, 0, TAU);
        ctx.fillStyle = isOn
          ? (key === "phone" ? "#3fba8e" : (key === "emotion" ? "#9183fa" : "#ff8f52"))
          : (dark ? "rgba(255, 240, 215, 0.20)" : "rgba(92, 74, 52, 0.22)");
        ctx.fill();
        ctx.restore();
      }

      // Stream glowing signal packets along active/starting filaments
      for (const p of this.packets) {
        const c = curves[p.node];
        if (!c || (!c.isOn && !c.isStarting)) continue;
        const speedMul = c.active ? 1.55 : (c.isStarting ? 0.65 : 0.95);
        p.t += dt * p.speed * speedMul * p.dir;
        if (p.t > 1) p.t -= 1;
        if (p.t < 0) p.t += 1;

        const pt = this._bezierPoint(c.start, c.c1, c.c2, c.end, p.t);
        const col = p.node === "phone"
          ? "63, 198, 150"
          : (p.node === "emotion" ? "148, 134, 255" : "255, 178, 72");

        ctx.save();
        const glow = ctx.createRadialGradient(pt.x, pt.y, 0, pt.x, pt.y, 11);
        glow.addColorStop(0, `rgba(${col}, 0.95)`);
        glow.addColorStop(0.4, `rgba(${col}, 0.35)`);
        glow.addColorStop(1, `rgba(${col}, 0)`);
        ctx.fillStyle = glow;
        ctx.beginPath();
        ctx.arc(pt.x, pt.y, 11, 0, TAU);
        ctx.fill();

        ctx.fillStyle = "#fffdf8";
        ctx.beginPath();
        ctx.arc(pt.x, pt.y, 2.3, 0, TAU);
        ctx.fill();
        ctx.restore();
      }
    }

    _drawBlob() {
      const ctx = this.ctx;
      const cx = this.center.x;
      const cy = this.center.y;
      const pal = this._palette();
      const reach = this.sim.restRadius * this.sim.inflation;
      const lightX = cx - reach * 0.28;
      const lightY = cy - reach * 0.30;

      // 0. Ripple shockwaves (on state change or poke)
      for (const rip of this.sim.ripples) {
        const p = rip.t / 1.4;
        const r = reach * (0.95 + p * 0.95);
        const alpha = (1 - p) * 0.34 * rip.strength;
        ctx.save();
        ctx.beginPath();
        ctx.arc(cx, cy, r, 0, TAU);
        ctx.strokeStyle = `rgba(255, 175, 72, ${alpha.toFixed(3)})`;
        ctx.lineWidth = 2 * (1 - p) + 0.5;
        ctx.stroke();
        ctx.restore();
      }

      // 1. Soft radial aura behind the liquid body
      ctx.save();
      const auraR = reach * 1.75;
      const aura = ctx.createRadialGradient(cx, cy, reach * 0.15, cx, cy, auraR);
      aura.addColorStop(0, pal.aura1);
      aura.addColorStop(0.52, pal.aura2);
      aura.addColorStop(1, "rgba(255, 127, 80, 0)");
      ctx.fillStyle = aura;
      ctx.beginPath();
      ctx.arc(cx, cy, auraR, 0, TAU);
      ctx.fill();
      ctx.restore();

      // 2. Outer translucent membrane
      ctx.save();
      this.sim.tracePath(ctx, cx, cy, 1.0);
      const skinGrad = ctx.createRadialGradient(lightX, lightY, reach * 0.08, cx, cy, reach * 1.18);
      skinGrad.addColorStop(0.0, pal.c0);
      skinGrad.addColorStop(0.38, pal.c1);
      skinGrad.addColorStop(0.74, pal.c2);
      skinGrad.addColorStop(1.0, pal.c3);
      ctx.fillStyle = skinGrad;
      ctx.fill();

      // 3. Backlit inner layer (screen-blended, matching _JellyPainter)
      ctx.save();
      ctx.globalCompositeOperation = "screen";
      this.sim.tracePath(ctx, cx, cy, 0.80);
      const innerGrad = ctx.createRadialGradient(cx - reach * 0.16, cy - reach * 0.16, 4, cx, cy, reach * 0.82);
      innerGrad.addColorStop(0.0, pal.inner0);
      innerGrad.addColorStop(0.55, pal.inner1);
      innerGrad.addColorStop(1.0, "rgba(255, 181, 52, 0)");
      ctx.fillStyle = innerGrad;
      ctx.fill();

      // 4. Warm core heart (0.46x)
      this.sim.tracePath(ctx, cx, cy, 0.48);
      const heartGrad = ctx.createRadialGradient(cx - reach * 0.08, cy - reach * 0.08, 2, cx, cy, reach * 0.52);
      heartGrad.addColorStop(0.0, pal.heart0);
      heartGrad.addColorStop(0.65, "rgba(232, 96, 52, 0.12)");
      heartGrad.addColorStop(1.0, "rgba(232, 96, 52, 0)");
      ctx.fillStyle = heartGrad;
      ctx.fill();
      ctx.restore();

      // 5. Crisp wet specular sheen clipped to body
      ctx.save();
      this.sim.tracePath(ctx, cx, cy, 1.0);
      ctx.clip();
      ctx.translate(cx - reach * 0.32, cy - reach * 0.36);
      ctx.rotate(-0.46);
      const sheen = ctx.createRadialGradient(0, 0, 2, 0, 0, reach * 0.34);
      sheen.addColorStop(0, "rgba(255, 253, 248, 0.68)");
      sheen.addColorStop(0.55, "rgba(255, 250, 238, 0.20)");
      sheen.addColorStop(1, "rgba(255, 250, 238, 0)");
      ctx.fillStyle = sheen;
      ctx.beginPath();
      ctx.ellipse(0, 0, reach * 0.34, reach * 0.18, 0, 0, TAU);
      ctx.fill();
      ctx.restore();

      // 6. Delicate luminous liquid rim
      this.sim.tracePath(ctx, cx, cy, 1.0);
      ctx.strokeStyle = pal.rim;
      ctx.lineWidth = 1.5;
      ctx.stroke();
      ctx.restore();

      // 7. Release droplets
      for (const d of this.sim.droplets) {
        const a = Math.max(0, 1 - d.life / d.maxLife);
        ctx.save();
        ctx.globalAlpha = a * 0.72;
        ctx.fillStyle = "#ffb534";
        ctx.beginPath();
        ctx.arc(cx + d.x, cy + d.y, d.r * a, 0, TAU);
        ctx.fill();
        ctx.restore();
      }
    }

    _loop(ts) {
      const dt = Math.min(0.05, (ts - this.lastTs) / 1000);
      this.lastTs = ts;

      if (this.width > 0 && this.height > 0) {
        this.sim.step(dt);
        this.ctx.clearRect(0, 0, this.width, this.height);
        this._drawTopology(dt);
        this._drawBlob();
      }
      requestAnimationFrame(this._loop);
    }
  }

  /* -----------------------------------------------------------------------
   * 3. Ambient Forest Sky Fireflies (Dark Mode) / Warm Dust Motes (Light)
   * --------------------------------------------------------------------- */
  class ForestAtmosphere {
    constructor(canvas) {
      this.canvas = canvas;
      this.ctx = canvas.getContext("2d");
      this.motes = [];
      this.dpr = Math.min(window.devicePixelRatio || 1, 1.5);
      this.resize();
      for (let i = 0; i < 34; i++) {
        this.motes.push({
          x: Math.random() * this.w,
          y: Math.random() * this.h,
          vx: (Math.random() - 0.5) * 0.24,
          vy: -0.06 - Math.random() * 0.18,
          r: 1.2 + Math.random() * 2.4,
          phase: Math.random() * TAU,
          spd: 0.6 + Math.random() * 1.1,
        });
      }
      window.addEventListener("resize", () => this.resize());
      this._tick = this._tick.bind(this);
      requestAnimationFrame(this._tick);
    }

    resize() {
      this.w = window.innerWidth;
      this.h = window.innerHeight;
      this.canvas.width = Math.round(this.w * this.dpr);
      this.canvas.height = Math.round(this.h * this.dpr);
      this.ctx.setTransform(this.dpr, 0, 0, this.dpr, 0, 0);
    }

    _tick(ts) {
      const t = ts * 0.001;
      const dark = document.documentElement.dataset.theme === "dark";
      const ctx = this.ctx;
      ctx.clearRect(0, 0, this.w, this.h);

      for (const m of this.motes) {
        m.x += m.vx + Math.sin(t * 0.4 + m.phase) * 0.12;
        m.y += m.vy;
        if (m.y < -10) {
          m.y = this.h + 10;
          m.x = Math.random() * this.w;
        }
        if (m.x < -10) m.x = this.w + 10;
        if (m.x > this.w + 10) m.x = -10;

        const twinkle = 0.25 + 0.75 * (0.5 + 0.5 * Math.sin(t * m.spd + m.phase));
        const alpha = dark ? twinkle * 0.42 : twinkle * 0.16;
        const grad = ctx.createRadialGradient(m.x, m.y, 0, m.x, m.y, m.r * (dark ? 4.2 : 2.6));
        if (dark) {
          grad.addColorStop(0, `rgba(255, 214, 118, ${alpha.toFixed(3)})`);
          grad.addColorStop(0.5, `rgba(255, 166, 77, ${(alpha * 0.35).toFixed(3)})`);
          grad.addColorStop(1, "rgba(255, 166, 77, 0)");
        } else {
          grad.addColorStop(0, `rgba(222, 142, 76, ${alpha.toFixed(3)})`);
          grad.addColorStop(1, "rgba(222, 142, 76, 0)");
        }
        ctx.fillStyle = grad;
        ctx.beginPath();
        ctx.arc(m.x, m.y, m.r * (dark ? 4.2 : 2.6), 0, TAU);
        ctx.fill();
      }
      requestAnimationFrame(this._tick);
    }
  }

  /* -----------------------------------------------------------------------
   * 4. Sparkline SVG Path Helper (rolling 40-point telemetry)
   * --------------------------------------------------------------------- */
  function buildSparklinePaths(values, width = 180, height = 38) {
    if (!values || values.length < 2) {
      return { line: `M0 ${height - 2} L${width} ${height - 2}`, area: "" };
    }
    const maxIdx = values.length - 1;
    const pts = values.map((v, i) => {
      const clamped = Math.max(0, Math.min(100, Number(v) || 0));
      const x = (i / maxIdx) * width;
      const y = height - 3 - (clamped / 100) * (height - 8);
      return [x, y];
    });
    const line = pts.map(([x, y], i) => `${i === 0 ? "M" : "L"}${x.toFixed(1)} ${y.toFixed(1)}`).join(" ");
    const area = `${line} L${width} ${height} L0 ${height} Z`;
    return { line, area };
  }

  window.SolaceCanvas = {
    SolaceHeroStage,
    ForestAtmosphere,
    buildSparklinePaths,
  };
})();
