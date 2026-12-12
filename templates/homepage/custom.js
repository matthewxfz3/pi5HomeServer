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

  // --- Trading agent (ENABLE_TRADER): status.json of the trader container, via Homepage's proxy ---
  const TRADER = /^(yes|y|true|1)$/i.test("{{ENABLE_TRADER}}");

  async function loadTrader() {
    if (!TRADER) return null;
    try {
      const r = await fetch("/api/services/proxy?group=Trading&service=" + encodeURIComponent("AI agent (paper)") + "&index=0");
      if (!r.ok) return { down: `status HTTP ${r.status}` };
      const j = await r.json();
      return j && j.health ? j : { down: "no status from the agent" };
    } catch (e) {
      return { down: e.message };
    }
  }

  // Health of the agent itself: errors (red), warnings (amber), or a quiet "ok" line.
  function healthBox(t) {
    const h = t.health || {}, live = h.live || {};
    if (h.level === "ok" || (!h.level && h.ok)) {
      const run = live.running ? `running ${esc(live.running.id)} since ${hhmm(Date.parse(live.running.since))}` : "agent ok";
      const beat = live.heartbeat ? ` · last check ${hhmm(Date.parse(live.heartbeat))}` : "";
      return `<div class="pi5-muted pi5-health"><span class="pi5-dot ok"></span>${run}${beat}</div>`;
    }
    const cls = h.level === "error" ? "bad" : "warn";
    const items = h.errors || h.warnings ? (h.errors || []).concat(h.warnings || []) : h.problems || [];
    return `<div class="pi5-alert ${cls}"><div class="pi5-alert-head">${h.level === "error" ? "Agent error" : "Agent needs attention"}</div>
      ${items.map((p) => `<div>${esc(p)}</div>`).join("")}
      <div class="pi5-muted pi5-note">details: pi5 trader status · pi5 trader logs</div></div>`;
  }

  function warningList(r) {
    const w = r.warnings || [];
    if (!w.length) return "";
    const rows = w
      .map((x) => `<div class="pi5-row pi5-row-warn"><span class="pi5-num">${x.count}×</span>
        <span class="pi5-state ${x.level === "ERROR" ? "bad" : "warn"}">${esc(String(x.level).toLowerCase())}</span>
        <span class="pi5-muted pi5-reason" title="${esc(x.msg)}">${esc(x.msg)}</span></div>`)
      .join("");
    return `<details class="pi5-warns"><summary class="pi5-muted">${r.warning_count} log warnings</summary>${rows}</details>`;
  }

  const money = (v) => (v == null ? "–" : `$${Number(v).toLocaleString(undefined, { maximumFractionDigits: 0 })}`);
  const pct = (v) => (v == null ? "–" : `${v > 0 ? "+" : ""}${Number(v).toFixed(2)}%`);
  const sign = (v) => (v == null ? "" : v > 0 ? "ok" : v < 0 ? "bad" : "");

  // Equity vs SPY, both rebased to 100 at the first run.
  function curveChart(t) {
    const eq = t.equity_curve || [], spy = t.spy_index || [];
    if (eq.length < 2) {
      return `<div class="pi5-chart"><div class="pi5-chart-head"><span>Equity vs SPY</span>
        <span class="pi5-muted">builds up after the first market days</span></div></div>`;
    }
    const base = eq[0][1];
    const a = eq.map(([d, v]) => [Date.parse(d), (100 * v) / base]);
    const b = spy.map(([d, v]) => [Date.parse(d), v]);
    const all = a.concat(b);
    const t0 = Math.min(...all.map((p) => p[0])), t1 = Math.max(...all.map((p) => p[0]));
    const lo = Math.floor(Math.min(...all.map((p) => p[1])) - 1), hi = Math.ceil(Math.max(...all.map((p) => p[1])) + 1);
    const W = 600, H = 120;
    const x = (t) => ((t - t0) / Math.max(1, t1 - t0)) * W;
    const y = (v) => H - ((v - lo) / (hi - lo)) * H;
    const line = (pts) => pts.map((p) => `${x(p[0]).toFixed(1)},${y(p[1]).toFixed(1)}`).join(" ");
    return `<div class="pi5-chart"><div class="pi5-chart-head"><span>Equity vs SPY (start = 100)</span>
        <span><span class="pi5-key"></span>agent ${a[a.length - 1][1].toFixed(1)}
        &nbsp;<span class="pi5-key pi5-key-b"></span>SPY ${b.length ? b[b.length - 1][1].toFixed(1) : "–"}</span></div>
      <div class="pi5-plot pi5-plot-tall"><span class="pi5-y pi5-y-hi">${hi}</span><span class="pi5-y pi5-y-lo">${lo}</span>
        <svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">
          <polyline points="${line(b)}" class="pi5-line pi5-line-b" vector-effect="non-scaling-stroke"/>
          <polyline points="${line(a)}" class="pi5-line" vector-effect="non-scaling-stroke"/></svg></div>
      <div class="pi5-x"><span>${esc(eq[0][0])}</span><span>${esc(eq[eq.length - 1][0])}</span></div></div>`;
  }

  function positionRows(t) {
    if (!t.positions.length) return `<div class="pi5-muted">no positions yet</div>`;
    return t.positions
      .map((p) => `<div class="pi5-row pi5-row-pos"><span class="pi5-dot ${p.side === "short" ? "warn" : "ok"}"></span>
        <span class="pi5-name">${esc(p.symbol)}</span><span>${esc(p.side)}</span><span class="pi5-num">${p.qty}</span>
        <span class="pi5-num">${money(p.market_value)}</span><span class="pi5-num">${p.weight_pct ?? "–"}%</span>
        <span class="pi5-num pi5-state ${sign(p.unrealized_pl)}">${pct(p.unrealized_pl_pct)}</span></div>`)
      .join("");
  }

  function runBlocks(t) {
    const runs = (t.runs || []).slice(0, 6);
    if (!runs.length) {
      const nxt = t.schedule.next_run ? hhmm(Date.parse(t.schedule.next_run)) : "";
      return `<div class="pi5-muted">no runs yet · next: ${esc(t.schedule.next_kind || "")} ${nxt}</div>`;
    }
    return runs
      .map((r) => {
        const rows = (r.decisions || [])
          .map((d) => `<div class="pi5-row pi5-row-act"><span class="pi5-name">${esc(d.symbol)}</span>
            <span class="pi5-sig-${esc(String(d.signal).toLowerCase())}">${esc(d.signal)}</span><span>${esc(d.action || "")}</span>
            <span class="pi5-num">${(100 * (d.from || 0)).toFixed(0)}% → ${(100 * (d.target || 0)).toFixed(0)}%</span>
            <span class="pi5-muted pi5-reason" title="${esc(d.summary || "")}">${esc(d.reason || d.summary || "")}</span></div>`)
          .join("");
        const orders = r.orders || [];
        const sent = orders.filter((o) => o.status && o.status !== "not-sent" && o.status !== "error").length;
        const notes = (r.notes || []).length ? `<div class="pi5-muted pi5-note">${esc(r.notes.join(" · "))}</div>` : "";
        const err = r.error ? `<div class="pi5-state bad">${esc(r.error)}</div>` : "";
        const st = r.status === "error" ? "bad" : r.status === "ok" ? "" : "warn";
        return `<div class="pi5-run"><div class="pi5-run-head"><span>${esc(r.id)}${r.dry_run ? " (dry run)" : ""}</span>
            <span class="pi5-muted"><span class="pi5-state ${st}">${esc(r.status)}</span> · ${orders.length} orders${sent ? `, ${sent} sent` : ""} · $${(r.usd || 0).toFixed(2)}</span></div>
            ${err}${rows}${notes}${warningList(r)}</div>`;
      })
      .join("");
  }

  function traderHtml(t) {
    if (t.down) {
      return `<h2 class="pi5-h">Trading agent · paper</h2><div class="pi5-alert bad"><div class="pi5-alert-head">Agent not answering</div>
        <div>${esc(t.down)}</div><div class="pi5-muted pi5-note">pi5 logs trader · pi5 restart trader</div></div>`;
    }
    if (!t.account || !t.cost || !t.schedule) {
      return `<h2 class="pi5-h">Trading agent · paper</h2>${healthBox(t)}`;
    }
    const a = t.account, c = t.cost;
    const used = Math.min(100, c.budget_used_pct || 0);
    const barCls = c.halted ? "bad" : used > 80 ? "warn" : "";
    const when = t.schedule.next_run
      ? new Date(t.schedule.next_run).toLocaleString([], { weekday: "short", hour: "2-digit", minute: "2-digit" })
      : "-";
    const problems = healthBox(t);
    return `<h2 class="pi5-h">Trading agent · paper <span class="pi5-muted">· ${esc(t.model)} · next ${esc(t.schedule.next_kind || "-")} run ${esc(when)}</span></h2>
      ${problems}
      <div class="pi5-grid pi5-grid-4">
        <div class="pi5-chart"><div class="pi5-muted">Equity</div><div class="pi5-big">${money(a.equity)}</div>
          <div class="pi5-sub">cash ${money(a.cash)}</div></div>
        <div class="pi5-chart"><div class="pi5-muted">Today</div><div class="pi5-big pi5-state ${sign(a.day_pl)}">${pct(a.day_pl_pct)}</div>
          <div class="pi5-sub">${money(a.day_pl)}</div></div>
        <div class="pi5-chart"><div class="pi5-muted">Since ${esc(a.start_date || "start")}</div>
          <div class="pi5-big pi5-state ${sign(a.total_pl)}">${pct(a.total_pl_pct)}</div><div class="pi5-sub">SPY ${pct(a.spy_pct)}</div></div>
        <div class="pi5-chart"><div class="pi5-muted">Gemini spend (this month)</div>
          <div class="pi5-big">$${c.month_usd.toFixed(2)} <span class="pi5-muted">/ $${c.budget_usd}</span></div>
          <div class="pi5-bar"><span style="width:${used}%" class="${barCls}"></span></div>
          <div class="pi5-sub">today $${c.today_usd.toFixed(2)} · total $${c.total_usd.toFixed(2)} · ${c.calls} calls</div></div>
      </div>
      <div class="pi5-grid pi5-grid-2">${curveChart(t)}
        <div class="pi5-card"><div class="pi5-chart-head"><span>Positions</span>
          <span class="pi5-muted">long ${money(a.long_value)} · short ${money(a.short_value)}</span></div>${positionRows(t)}</div></div>
      <h2 class="pi5-h">Agent actions</h2><div class="pi5-card">${runBlocks(t)}</div>`;
  }

  async function refresh() {
    const el = panel();
    const trader = await loadTrader();
    const tradingHtml = trader ? traderHtml(trader) : "";
    if (trader) {
      const tp = tradePanel();
      if (!tp.querySelector("details[open]")) {
        tp.innerHTML = tradingHtml;
        hover(tp);
      }
    }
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
        (e.message === "auth"
          ? `<div class="pi5-muted">Health and history need BESZEL_AUTO_LOGIN=yes in pi5.local.conf (then: pi5 setup stack).</div>`
          : `<div class="pi5-muted">Beszel not reachable at ${esc(BESZEL)} (${esc(e.message)}).</div>`);
    }
  }

  // --- "Trading agent" tab (ENABLE_TRADER): the account and actions (status.json), then the run log
  // (log.json of the trader, via Homepage's proxy) ---------------------------------------------
  const isLogTab = () => decodeURIComponent(location.hash || "").toLowerCase().replace(/\s+/g, "-") === "#trading-agent";
  let logDoc = null, logSel = null, logBusy = false;

  async function loadLog() {
    const r = await fetch("/api/services/proxy?group=" + encodeURIComponent("Agent log") +
      "&service=" + encodeURIComponent("Trading agent log") + "&index=0");
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    return r.json();
  }

  function logPanel() {
    let el = document.getElementById("pi5-log");
    if (!el) {
      el = document.createElement("section");
      el.id = "pi5-log";
      el.className = "pi5-panel-like";
      el.addEventListener("click", (ev) => {
        const b = ev.target.closest("[data-run]");
        if (b) {
          logSel = b.dataset.run;
          renderLog();
        }
        if (ev.target.closest("[data-reload]")) refreshLog(true);
      });
    }
    const anchor = document.getElementById("footer");
    if (anchor && el.nextSibling !== anchor) anchor.parentNode.insertBefore(el, anchor);
    return el;
  }

  // Account, positions and actions: above the run log, on the same tab.
  function tradePanel() {
    const lp = logPanel();
    let el = document.getElementById("pi5-trade");
    if (!el) {
      el = document.createElement("section");
      el.id = "pi5-trade";
      el.className = "pi5-panel-like";
      el.style.display = isLogTab() ? "" : "none";
    }
    if (lp.parentNode && el.nextSibling !== lp) lp.parentNode.insertBefore(el, lp);
    return el;
  }

  // --- Markdown for the agents' reports: escaped first, so the reports can't inject HTML;
  // links only for http(s). Headings, bold/italic, code, lists, tables, quotes, rules, fences.
  function mdInline(s) {
    const codes = [];
    s = s.replace(/`([^`]+)`/g, (_, c) => `\u0000${codes.push(c) - 1}\u0000`);
    s = s
      .replace(/\*\*(.+?)\*\*/g, "<b>$1</b>")
      .replace(/__(.+?)__/g, "<b>$1</b>")
      .replace(/(^|[^*\w])\*(?!\s)(.+?)\*(?!\w)/g, "$1<i>$2</i>")
      .replace(/(^|[^_\w])_(?!\s)(.+?)_(?!\w)/g, "$1<i>$2</i>")
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>');
    return s.replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${codes[i]}</code>`);
  }

  function md(text) {
    const lines = esc(String(text || "")).replace(/\r/g, "").split("\n");
    const out = [], lists = [];
    let para = [];
    const flush = () => {
      if (para.length) out.push(`<p>${mdInline(para.join(" "))}</p>`);
      para = [];
    };
    const closeLists = (indent) => {
      while (lists.length && lists[lists.length - 1].indent > indent) out.push(`</li></${lists.pop().type}>`);
    };
    const cells = (l) => l.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => mdInline(c.trim()));
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      let m;
      if (/^\s*```/.test(line)) {
        flush(); closeLists(-1);
        const code = [];
        while (++i < lines.length && !/^\s*```/.test(lines[i])) code.push(lines[i]);
        out.push(`<pre>${code.join("\n")}</pre>`);
      } else if (!line.trim()) {
        flush();
      } else if ((m = line.match(/^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$/))) {
        flush(); closeLists(-1);
        out.push(`<div class="md-h md-h${Math.min(m[1].length, 4)}">${mdInline(m[2])}</div>`);
      } else if (/^\s{0,3}([-*_])(\s*\1){2,}\s*$/.test(line)) {
        flush(); closeLists(-1);
        out.push("<hr>");
      } else if (/^\s*\|/.test(line) && /^\s*\|?\s*:?-{2,}/.test(lines[i + 1] || "")) {
        flush(); closeLists(-1);
        const head = cells(line), rows = [];
        i++;
        while (i + 1 < lines.length && /^\s*\|/.test(lines[i + 1])) rows.push(cells(lines[++i]));
        out.push(`<div class="md-table"><table><thead><tr>${head.map((c) => `<th>${c}</th>`).join("")}</tr></thead><tbody>${rows
          .map((r) => `<tr>${r.map((c) => `<td>${c}</td>`).join("")}</tr>`).join("")}</tbody></table></div>`);
      } else if ((m = line.match(/^(\s*)([-*+]|\d+[.)])\s+(.*)$/))) {
        flush();
        const indent = m[1].replace(/\t/g, "    ").length, type = /\d/.test(m[2]) ? "ol" : "ul";
        closeLists(indent);
        const top = lists[lists.length - 1];
        if (top && top.indent === indent && top.type === type) out.push("</li><li>");
        else {
          if (top && top.indent === indent) out.push(`</li></${lists.pop().type}>`);
          out.push(`<${type}><li>`);
          lists.push({ type, indent });
        }
        out.push(mdInline(m[3]));
      } else if ((m = line.match(/^\s*&gt;\s?(.*)$/))) {
        flush(); closeLists(-1);
        out.push(`<blockquote>${mdInline(m[1])}</blockquote>`);
      } else if (lists.length && /^\s+\S/.test(line)) {
        out.push(" " + mdInline(line.trim()));
      } else {
        closeLists(-1);
        para.push(line.trim());
      }
    }
    flush(); closeLists(-1);
    return out.join("");
  }

  const fmtPct = (v) => (v == null ? "–" : `${v > 0 ? "+" : ""}${Number(v).toFixed(2)}%`);
  const usd4 = (v) => (v == null ? "–" : `$${Number(v).toFixed(v < 1 ? 4 : 2)}`);
  const when = (iso) => (iso ? new Date(iso).toLocaleString([], { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" }) : "–");
  const STAGES = {
    market: "Market analyst", sentiment: "Social / sentiment analyst", news: "News analyst",
    fundamentals: "Fundamentals analyst", bull: "Bull researcher", bear: "Bear researcher",
    research_manager: "Research manager (plan)", trader: "Trader", risk_aggressive: "Risk: aggressive",
    risk_conservative: "Risk: conservative", risk_neutral: "Risk: neutral", final_decision: "Portfolio manager (final)",
  };

  function scoreHtml(sc) {
    const sig = Object.entries(sc.by_signal || {})
      .map(([s, b]) => `<div class="pi5-row pi5-row-sig"><span class="pi5-sig-${esc(s.toLowerCase())}">${esc(s)}</span>
        <span class="pi5-num">${b.n}</span><span class="pi5-num">${b.hit_pct}%</span><span class="pi5-num">${fmtPct(b.avg_ret_pct)}</span></div>`)
      .join("");
    const rows = (sc.rows || []).slice(0, 40)
      .map((r) => `<div class="pi5-row pi5-row-score"><span class="pi5-muted">${esc(when(r.when))}</span>
        <span class="pi5-name">${esc(r.symbol)}</span><span class="pi5-sig-${esc(String(r.signal).toLowerCase())}">${esc(r.signal)}</span>
        <span class="pi5-num">${r.price ?? "–"} → ${r.now ?? "–"}</span><span class="pi5-num pi5-state ${r.ret_pct > 0 ? "ok" : r.ret_pct < 0 ? "bad" : ""}">${fmtPct(r.ret_pct)}</span>
        <span class="pi5-state ${r.verdict === "right" ? "ok" : r.verdict === "wrong" ? "bad" : ""}">${esc(r.verdict || "–")}</span></div>`)
      .join("");
    return `<div class="pi5-grid pi5-grid-2">
      <div class="pi5-card"><div class="pi5-chart-head"><span>Scorecard · last ${sc.days} days</span>
        <span>hit rate <b>${sc.hit_pct == null ? "–" : sc.hit_pct + "%"}</b></span></div>
        <div class="pi5-row pi5-row-sig pi5-muted"><span>signal</span><span class="pi5-num">calls</span><span class="pi5-num">right</span><span class="pi5-num">avg move</span></div>
        ${sig || `<div class="pi5-muted">no priced calls yet</div>`}
        <div class="pi5-muted pi5-note">A call is right when the stock moved its way since the decision (Hold: moved less than 2%).
        ${sc.unpriced ? `${sc.unpriced} older calls have no decision price.` : ""}</div></div>
      <div class="pi5-card pi5-scroll"><div class="pi5-chart-head"><span>Calls, newest first</span></div>${rows || `<div class="pi5-muted">none yet</div>`}</div></div>`;
  }

  function runList(runs) {
    return runs
      .map((r) => `<button class="pi5-runbtn ${r.id === logSel ? "sel" : ""}" data-run="${esc(r.id)}">
        <span class="pi5-dot ${r.status === "ok" ? "ok" : r.status === "error" ? "bad" : "warn"}"></span>
        <span>${esc(r.id)}${r.dry_run ? " · dry" : ""}</span><span class="pi5-muted">${usd4(r.usd)}</span></button>`)
      .join("");
  }

  function kv(label, val) {
    return `<div><span class="pi5-muted">${label}</span> ${val}</div>`;
  }

  function runDetail(r) {
    const ab = r.account_before || {}, aa = r.account_after || {};
    const picks = (r.picks || []).map((p) => `<div class="pi5-row pi5-row-pick"><span class="pi5-name">${esc(p.symbol)}</span>
        <span class="pi5-muted pi5-wrap">${esc(p.reason || "")}</span></div>`).join("");
    const dec = (r.decisions || []).map((d) => `<div class="pi5-row pi5-row-dec"><span class="pi5-name">${esc(d.symbol)}</span>
        <span class="pi5-sig-${esc(String(d.signal).toLowerCase())}">${esc(d.signal)}</span>
        <span class="pi5-num">${(100 * (d.from || 0)).toFixed(1)}% → ${(100 * (d.proposed || 0)).toFixed(1)}% → <b>${(100 * (d.target || 0)).toFixed(1)}%</b></span>
        <span class="pi5-num">${d.price ?? "–"}</span><span>${esc(d.action || "")}</span>
        <span class="pi5-muted pi5-wrap">${esc(d.reason || "")}<br>${esc(d.summary || "")}</span></div>`).join("");
    const ord = (r.orders || []).map((o) => `<div class="pi5-row pi5-row-ord"><span class="pi5-name">${esc(o.symbol)}</span>
        <span>${esc(o.side)}</span><span class="pi5-num">${o.qty != null ? o.qty + " sh" : "$" + o.notional}</span>
        <span class="pi5-state ${o.status === "error" ? "bad" : ""}">${esc(o.status || "")}</span>
        <span class="pi5-num">${o.filled_avg_price ?? ""}</span><span class="pi5-muted">${esc(o.error || o.note || "")}</span></div>`).join("");
    const u = r.usage || {};
    const stages = Object.entries(u.by_stage || {}).map(([k, v]) => `${esc(k)} ${v.calls} calls ${usd4(v.usd)}`).join(" · ");
    const tick = Object.entries(u.by_ticker || {}).map(([k, v]) => `${esc(k)} ${v.calls} calls ${usd4(v.usd)}`).join(" · ");
    const reports = Object.entries(r.reports || {}).map(([sym, rep]) => `<details class="pi5-rep"><summary><b>${esc(sym)}</b>
        <span class="pi5-muted">research reports (${Object.keys(rep).length})</span></summary>
        ${Object.entries(rep).map(([k, v]) => `<details><summary>${esc(STAGES[k] || k)}</summary><div class="pi5-md">${md(v)}</div></details>`).join("")}
      </details>`).join("");
    const warns = (r.warnings || []).map((w) => `<div class="pi5-row pi5-row-warn"><span class="pi5-num">${w.count}×</span>
        <span class="pi5-state ${w.level === "ERROR" ? "bad" : "warn"}">${esc(String(w.level).toLowerCase())}</span>
        <span class="pi5-muted pi5-wrap">${esc(w.msg)}</span></div>`).join("");
    const b = r.budget || {};
    return `<div class="pi5-card">
      <div class="pi5-chart-head"><span><b>${esc(r.id)}</b>${r.dry_run ? " (dry run)" : ""} · ${esc(r.status)}</span>
        <span class="pi5-muted">${esc(when(r.started))} → ${esc(when(r.finished))}</span></div>
      ${r.error ? `<div class="pi5-alert bad">${esc(r.error)}</div>` : ""}
      <div class="pi5-kv">${kv("cost", usd4(r.usd))}${kv("allowance", usd4(b.allowance))}${kv("month so far", usd4(b.month_spent))}
        ${kv("runs left", b.runs_left ?? "–")}${kv("equity before", money(ab.equity))}${kv("after", money(aa.equity))}
        ${kv("tokens", `${u.in ?? "–"} in / ${u.out ?? "–"} out, ${u.calls ?? "–"} calls`)}</div>
      ${stages ? `<div class="pi5-muted pi5-note">by stage: ${stages}</div>` : ""}
      ${tick ? `<div class="pi5-muted pi5-note">by stock: ${tick}</div>` : ""}
      <h3 class="pi5-h3">1 · Picks</h3>${picks || `<div class="pi5-muted">none</div>`}
      <h3 class="pi5-h3">2-4 · Ratings and targets <span class="pi5-muted">(now → proposed → after limits)</span></h3>${dec || `<div class="pi5-muted">none</div>`}
      <h3 class="pi5-h3">5 · Orders</h3>${ord || `<div class="pi5-muted">none</div>`}
      ${(r.notes || []).length ? `<h3 class="pi5-h3">Notes</h3><div class="pi5-muted">${r.notes.map(esc).join("<br>")}</div>` : ""}
      ${warns ? `<h3 class="pi5-h3">Log warnings (${r.warning_count})</h3>${warns}` : ""}
      ${reports ? `<h3 class="pi5-h3">Research reports</h3>${reports}` : `<div class="pi5-muted pi5-note">full reports are kept for the newest runs only</div>`}
      ${(r.log || []).length ? `<details class="pi5-rep"><summary>Run log (${r.log.length} lines)</summary><pre>${esc(r.log.join("\n"))}</pre></details>` : ""}
    </div>`;
  }

  function renderLog() {
    const el = logPanel();
    if (!logDoc) return;
    const runs = logDoc.runs || [];
    if (!logSel || !runs.some((r) => r.id === logSel)) logSel = runs[0] ? runs[0].id : null;
    const sel = runs.find((r) => r.id === logSel);
    el.innerHTML = `<h2 class="pi5-h">Trading agent log <span class="pi5-muted">· updated ${esc(when(logDoc.updated))}</span>
        <button class="pi5-linkbtn" data-reload>reload</button></h2>
      ${scoreHtml(logDoc.scorecard || {})}
      <h2 class="pi5-h">Runs</h2>
      <div class="pi5-logwrap"><div class="pi5-card pi5-runlist">${runList(runs) || `<div class="pi5-muted">no runs yet</div>`}</div>
        <div>${sel ? runDetail(sel) : ""}</div></div>
      <details class="pi5-card pi5-rep"><summary>Scheduler log (last ${(logDoc.recent_log || []).length} lines)</summary>
        <pre>${esc((logDoc.recent_log || []).join("\n"))}</pre></details>`;
  }

  async function refreshLog(force) {
    if (!isLogTab() || logBusy) return;
    // Don't re-render under the reader: keep open reports until they reload by hand.
    if (!force && logDoc && document.querySelector("#pi5-log details[open]")) return;
    logBusy = true;
    try {
      logDoc = await loadLog();
      renderLog();
    } catch (e) {
      logPanel().innerHTML = `<div class="pi5-alert bad">Agent log not available (${esc(e.message)}): pi5 logs trader</div>`;
    } finally {
      logBusy = false;
    }
  }

  function applyTab() {
    const log = isLogTab();
    const main = document.getElementById("pi5-panel");
    if (main) main.style.display = log ? "none" : "";
    const lp = document.getElementById("pi5-log");
    if (lp) lp.style.display = log ? "" : "none";
    const tp = document.getElementById("pi5-trade");
    if (tp) tp.style.display = log ? "" : "none";
    if (log) {
      logPanel().style.display = "";
      refreshLog(false);
    }
  }

  const start = () => {
    refresh().then(applyTab);
    setInterval(refresh, REFRESH_MS);
    setInterval(() => refreshLog(false), 5 * REFRESH_MS);
    window.addEventListener("hashchange", applyTab);
    new MutationObserver(() => {
      if (!document.getElementById("footer")) return;
      if (!document.getElementById("pi5-panel")?.isConnected) {
        panel();
        applyTab();
      }
      if (logDoc && isLogTab() && !document.getElementById("pi5-log")?.isConnected) logPanel();
      if (TRADER && isLogTab() && !document.getElementById("pi5-trade")?.isConnected) tradePanel();
    }).observe(document.body, { childList: true, subtree: true });
  };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
