// Managed by `pi5 setup stack` (templates/homepage): edits here are overwritten.
// Adds a panel below the services: container health, 6-hour tunnel usage (Xray card's
// data, recorded by pi5-tunnel-stats, fetched through Homepage) and 6-hour CPU / memory /
// disk / temperature charts from the Beszel hub on this Pi (needs BESZEL_AUTO_LOGIN=yes:
// the browser never gets a password).
(() => {
  const SYSTEM = "{{HOSTNAME}}";
  const BESZEL = `${location.protocol}//${location.hostname}:{{BESZEL_PORT}}`;
  const HOURS = 6;
  const REFRESH_MS = 60 * 1000;
  const STALE_MS = 3 * 60 * 1000; // container not reported for this long: treat as down
  const HEALTH = ["running", "starting", "healthy", "unhealthy"]; // Beszel: 0 = no health check
  const TUNNEL = [
    { key: "conns", label: "Tunnel connections", unit: "", zero: true, dp: 0 },
    { key: "online", label: "Online sessions", unit: "", zero: true, dp: 0 },
    { key: "traffic", label: "Traffic (MB / min)", unit: " MB", zero: true },
    { key: "dns", label: "DNS queries / min", unit: "", zero: true, dp: 0 },
  ];
  const METRICS = [
    { key: "cpu", label: "CPU", unit: "%", pct: true },
    { key: "mem", label: "Memory", unit: "%", pct: true },
    { key: "disk", label: "Disk", unit: "%", pct: true },
    { key: "temp", label: "Temperature", unit: "°C", pct: false },
  ];

  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const pbTime = (ms) => new Date(ms).toISOString().replace("T", " ");
  // PocketBase dates are "YYYY-MM-DD HH:MM:SS.sssZ"; Beszel's containers.updated is epoch ms.
  const parse = (v) => (typeof v === "number" ? v : Date.parse(String(v).replace(" ", "T")));
  const hhmm = (ms) => new Date(ms).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });

  async function api(path, params) {
    const q = new URLSearchParams(params).toString();
    const r = await fetch(`${BESZEL}/api/collections/${path}/records?${q}`, { credentials: "omit" });
    if (r.status === 401 || r.status === 403) throw new Error("auth");
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    return r.json();
  }

  async function load() {
    const sys = (await api("systems", { filter: `name='${SYSTEM}'`, perPage: 1 })).items[0];
    if (!sys) throw new Error(`${SYSTEM} is not in Beszel`);
    const now = Date.now();
    const since = now - HOURS * 3600 * 1000;
    const stats = await api("system_stats", {
      filter: `system='${sys.id}' && created>='${pbTime(since)}' && (type='1m' || type='10m')`,
      fields: "created,type,stats",
      sort: "created",
      perPage: 500,
    });
    // 10-minute averages for the window, 1-minute points after the last average.
    const ten = stats.items.filter((r) => r.type === "10m");
    const last10 = ten.length ? parse(ten[ten.length - 1].created) : 0;
    const rows = ten.concat(stats.items.filter((r) => r.type === "1m" && parse(r.created) > last10));
    const points = rows.map((r) => {
      const s = r.stats || {};
      const temps = Object.values(s.t || {});
      return {
        t: parse(r.created),
        cpu: s.cpu,
        mem: s.mp,
        disk: s.dp,
        temp: s.t && s.t.cpu_thermal !== undefined ? s.t.cpu_thermal : temps.length ? Math.max(...temps) : undefined,
      };
    });
    const cs = await api("containers", { filter: `system='${sys.id}'`, perPage: 200 });
    const newest = {};
    for (const c of cs.items) {
      if (!newest[c.name] || parse(c.updated) > parse(newest[c.name].updated)) newest[c.name] = c;
    }
    const containers = Object.values(newest).sort((a, b) => a.name.localeCompare(b.name));
    return { sys, points, containers, since, now };
  }

  function chart(m, data, since, now) {
    const pts = data.filter((p) => typeof p[m.key] === "number");
    const W = 300, H = 80;
    if (!pts.length) return `<div class="pi5-chart"><div class="pi5-chart-head"><span>${m.label}</span><span>no data yet</span></div></div>`;
    const vals = pts.map((p) => p[m.key]);
    const max = Math.max(...vals), min = Math.min(...vals);
    let lo = m.pct || m.zero ? 0 : Math.floor(min - 5);
    let hi = m.pct ? Math.min(100, Math.max(5, Math.ceil(max * 1.25))) : m.zero ? Math.max(5, Math.ceil(max * 1.25)) : Math.ceil(max + 5);
    if (hi <= lo) hi = lo + 1;
    const x = (t) => ((t - since) / (now - since)) * W;
    const y = (v) => H - ((v - lo) / (hi - lo)) * H;
    const line = pts.map((p) => `${x(p.t).toFixed(1)},${y(p[m.key]).toFixed(1)}`).join(" ");
    const area = `${x(pts[0].t).toFixed(1)},${H} ${line} ${x(pts[pts.length - 1].t).toFixed(1)},${H}`;
    const cur = vals[vals.length - 1];
    const dp = m.dp ?? 1;
    const enc = encodeURIComponent(JSON.stringify(pts.map((p) => [p.t, p[m.key]])));
    return `<div class="pi5-chart" data-pts="${enc}" data-unit="${esc(m.unit)}" data-dp="${dp}" data-since="${since}" data-now="${now}">
      <div class="pi5-chart-head"><span>${m.label}</span><span class="pi5-val">${cur.toFixed(dp)}${m.unit}</span></div>
      <div class="pi5-plot">
        <span class="pi5-y pi5-y-hi">${hi}${m.unit}</span><span class="pi5-y pi5-y-lo">${lo}${m.unit}</span>
        <svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">
          <polygon points="${area}" class="pi5-area"/>
          <polyline points="${line}" class="pi5-line" vector-effect="non-scaling-stroke"/>
          <line class="pi5-cursor" x1="0" x2="0" visibility="hidden" y1="0" y2="${H}" vector-effect="non-scaling-stroke"/>
        </svg>
      </div>
      <div class="pi5-x"><span>-${HOURS}h</span><span>-${HOURS / 2}h</span><span>now</span></div>
      <div class="pi5-sub">min ${min.toFixed(dp)} · max ${max.toFixed(dp)}${m.unit}</div>
    </div>`;
  }

  function containerRows(list, now) {
    if (!list.length) return `<div class="pi5-muted">no containers reported</div>`;
    return list
      .map((c) => {
        const stale = now - parse(c.updated) > STALE_MS;
        const state = stale ? "not reporting" : HEALTH[c.health] || "running";
        const cls = stale || c.health === 3 ? "bad" : c.health === 1 ? "warn" : "ok";
        return `<div class="pi5-row"><span class="pi5-dot ${cls}"></span><span class="pi5-name">${esc(c.name)}</span>
          <span class="pi5-state ${cls}">${esc(state)}</span><span class="pi5-muted">${esc(stale ? "" : c.status || "")}</span>
          <span class="pi5-num">${stale ? "" : `${(c.cpu || 0).toFixed(1)}% cpu`}</span>
          <span class="pi5-num">${stale ? "" : `${Math.round(c.memory || 0)} MB`}</span></div>`;
      })
      .join("");
  }

  function hover(panel) {
    panel.querySelectorAll(".pi5-chart[data-pts]").forEach((el) => {
      const pts = JSON.parse(decodeURIComponent(el.dataset.pts));
      const since = +el.dataset.since, now = +el.dataset.now, unit = el.dataset.unit, dp = +el.dataset.dp;
      const svg = el.querySelector("svg"), cur = el.querySelector(".pi5-cursor"), val = el.querySelector(".pi5-val");
      const latest = val.textContent;
      svg.addEventListener("mousemove", (e) => {
        const r = svg.getBoundingClientRect();
        const t = since + ((e.clientX - r.left) / r.width) * (now - since);
        let best = pts[0];
        for (const p of pts) if (Math.abs(p[0] - t) < Math.abs(best[0] - t)) best = p;
        const cx = ((best[0] - since) / (now - since)) * 300;
        cur.setAttribute("x1", cx);
        cur.setAttribute("x2", cx);
        cur.setAttribute("visibility", "visible");
        val.textContent = `${hhmm(best[0])}  ${best[1].toFixed(dp)}${unit}`;
      });
      svg.addEventListener("mouseleave", () => {
        cur.setAttribute("visibility", "hidden");
        val.textContent = latest;
      });
    });
  }

  function panel() {
    let el = document.getElementById("pi5-panel");
    if (!el) {
      el = document.createElement("section");
      el.id = "pi5-panel";
      el.innerHTML = `<div class="pi5-muted">loading health and history…</div>`;
    }
    // Keep it after the services, even if Homepage re-renders.
    const anchor = document.getElementById("footer");
    if (anchor && el.nextSibling !== anchor) anchor.parentNode.insertBefore(el, anchor);
    return el;
  }

  // Tunnel history: Homepage's proxy returns the Xray card's JSON (served on the Pi's 127.0.0.1).
  async function loadTunnel(since) {
    try {
      const r = await fetch("/api/services/proxy?group=Services&service=Xray&index=0");
      if (!r.ok) return null;
      const j = await r.json();
      return (j.points || [])
        .map(([t, conns, online, up, down, dns]) => ({ t: t * 1000, conns, online, traffic: (up + down) / 1048576, dns }))
        .filter((p) => p.t >= since);
    } catch (e) {
      return null;
    }
  }

  async function refresh() {
    const el = panel();
    try {
      const d = await load();
      const tunnel = await loadTunnel(d.since);
      const tunnelHtml = tunnel
        ? `<h2 class="pi5-h">Tunnel · last ${HOURS} hours</h2>
           <div class="pi5-grid">${TUNNEL.map((m) => chart(m, tunnel, d.since, d.now)).join("")}</div>`
        : "";
      el.innerHTML = `
        <h2 class="pi5-h">Containers</h2><div class="pi5-card">${containerRows(d.containers, d.now)}</div>
        ${tunnelHtml}
        <h2 class="pi5-h">Server · last ${HOURS} hours <span class="pi5-muted">· updated ${hhmm(d.now)}</span></h2>
        <div class="pi5-grid">${METRICS.map((m) => chart(m, d.points, d.since, d.now)).join("")}</div>`;
      hover(el);
    } catch (e) {
      el.innerHTML =
        e.message === "auth"
          ? `<div class="pi5-muted">Health and history need BESZEL_AUTO_LOGIN=yes in pi5.local.conf (then: pi5 setup stack).</div>`
          : `<div class="pi5-muted">Beszel not reachable at ${esc(BESZEL)} (${esc(e.message)}).</div>`;
    }
  }

  const start = () => {
    refresh();
    setInterval(refresh, REFRESH_MS);
    new MutationObserver(() => {
      if (document.getElementById("footer") && !document.getElementById("pi5-panel")?.isConnected) panel();
    }).observe(document.body, { childList: true, subtree: true });
  };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
