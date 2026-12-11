"""status.json for the dashboard and `pi5 doctor`, served on 127.0.0.1 only."""

from __future__ import annotations

import json
import os
import threading
from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from .broker import Alpaca
from .cost import Ledger, load_prices
from .health import assess, missed_slots
from .schedule import NY, next_slot
from .settings import Settings


def _f(x, nd=2):
    try:
        return round(float(x), nd)
    except (TypeError, ValueError):
        return None


def load_runs(data_dir: Path) -> list[dict]:
    """The last 10 run records, newest first, trimmed for the dashboard."""
    runs = []
    # by time, not name: "close" sorts before "open" and "manual" between them
    for f in sorted((data_dir / "runs").glob("*.json"), key=lambda f: f.stat().st_mtime)[-10:]:
        try:
            r = json.loads(f.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        runs.append({k: r.get(k) for k in ("id", "kind", "dry_run", "started", "finished", "status", "usd",
                                           "notes", "error", "warning_count")} | {
            "warnings": (r.get("warnings") or [])[:8],
            "picks": [p["symbol"] for p in r.get("picks", [])],
            "decisions": [{k: d.get(k) for k in ("symbol", "signal", "action", "from", "target", "reason",
                                                   "summary")} for d in r.get("decisions", [])],
            "orders": [{k: o.get(k) for k in ("symbol", "side", "qty", "notional", "status", "filled_avg_price",
                                               "note", "error")} for o in r.get("orders", [])],
        })
    runs.reverse()
    return runs


def build(settings: Settings, broker: Alpaca, state: dict, calendar: list[dict], now: datetime,
          live: dict | None = None) -> dict:
    ledger = Ledger(settings.data_dir / "usage.jsonl", load_prices())
    acct = broker.account()
    equity, last_eq = float(acct["equity"]), float(acct["last_equity"])
    positions = []
    for p in broker.positions():
        positions.append({
            "symbol": p["symbol"], "side": p["side"], "qty": _f(p["qty"], 4),
            "avg_entry": _f(p["avg_entry_price"]), "price": _f(p["current_price"]),
            "market_value": _f(p["market_value"]), "unrealized_pl": _f(p["unrealized_pl"]),
            "unrealized_pl_pct": _f(float(p["unrealized_plpc"]) * 100),
            "weight_pct": _f(100 * float(p["market_value"]) / equity) if equity else None,
        })
    positions.sort(key=lambda p: -abs(p["market_value"] or 0))

    start_date = state.get("start_date")
    start_equity = float(state.get("start_equity") or equity)
    curve, spy = [], []
    if start_date:
        sd = date.fromisoformat(start_date)
        try:
            h = broker.portfolio_history(period="1A", timeframe="1D", intraday_reporting="market_hours")
            for ts, eq in zip(h.get("timestamp") or [], h.get("equity") or []):
                d = datetime.fromtimestamp(ts, NY).date()
                if eq and d >= sd:
                    curve.append([d.isoformat(), round(eq, 2)])
        except Exception:
            pass
        today = now.astimezone(NY).date().isoformat()
        if not curve or curve[-1][0] != today:
            curve.append([today, round(equity, 2)])
        try:
            bars = broker.daily_bars("SPY", sd - timedelta(days=5))
            closes = [(b["t"][:10], b["c"]) for b in bars]
            base = next((c for d, c in closes if d >= start_date), None) or (closes[0][1] if closes else None)
            if base:
                spy = [[d, round(100 * c / base, 2)] for d, c in closes if d >= start_date]
        except Exception:
            pass

    runs = load_runs(settings.data_dir)

    nxt = next_slot(calendar, settings.run_offset_min, now, set(state.get("done", [])))
    cost = ledger.summary(now, settings.budget_usd)
    done = set(state.get("done", []))
    health = health_of(settings, calendar, now, done, runs, cost, live)
    spy_ret = (spy[-1][1] - 100) if spy else None
    return {
        "updated": now.isoformat(timespec="seconds"),
        "paper": True,
        "model": settings.model,
        "account": {
            "equity": _f(equity), "cash": _f(acct["cash"]), "buying_power": _f(acct["buying_power"]),
            "long_value": _f(acct["long_market_value"]), "short_value": _f(acct["short_market_value"]),
            "day_pl": _f(equity - last_eq), "day_pl_pct": _f(100 * (equity - last_eq) / last_eq) if last_eq else None,
            "start_equity": _f(start_equity), "start_date": start_date,
            "total_pl": _f(equity - start_equity), "total_pl_pct": _f(100 * (equity / start_equity - 1)),
            "spy_pct": _f(spy_ret),
        },
        "positions": positions,
        "equity_curve": curve,
        "spy_index": spy,
        "runs": runs,
        "cost": cost,
        "schedule": {"next_run": nxt.at.isoformat() if nxt else None, "next_kind": nxt.kind if nxt else None,
                     "offset_min": settings.run_offset_min},
        "limits": {"max_position_pct": settings.max_position_pct, "max_gross_pct": settings.max_gross_pct,
                   "allow_shorts": settings.allow_shorts, "budget_usd": settings.budget_usd},
        "health": health,
    }


def health_of(settings: Settings, calendar: list[dict], now: datetime, done: set[str], runs: list[dict],
              cost: dict, live: dict | None) -> dict:
    running_id = ((live or {}).get("running") or {}).get("id")
    return assess(now=now, live=live, runs=runs, cost=cost, paused=settings.paused, budget_usd=settings.budget_usd,
                  missed=missed_slots(calendar, settings.run_offset_min, now, done, running_id))


class StatusStore:
    """The served document. set() also saves it (every few minutes); set_health() swaps only the
    health part, in memory, so errors and run progress show up at once without SD-card writes."""

    def __init__(self, path: Path):
        self.path = path
        self._lock = threading.Lock()
        try:
            self.doc = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            self.doc = {}
        self.doc["health"] = {"ok": False, "level": "warn", "summary": "starting", "problems": ["starting"],
                              "errors": [], "warnings": ["starting"]}
        self.body = json.dumps(self.doc, default=str).encode()
        self.log_body = b'{"runs": [], "scorecard": {"rows": [], "by_signal": {}}, "recent_log": []}'

    def set_log(self, doc: dict) -> None:
        """log.json for the Agent log tab: memory only (it is rebuilt from runs/ and the ledger)."""
        body = json.dumps(doc, default=str).encode()
        with self._lock:
            self.log_body = body

    def get_log(self) -> bytes:
        with self._lock:
            return self.log_body

    def set(self, doc: dict, persist: bool = True) -> None:
        body = json.dumps(doc, default=str).encode()
        with self._lock:
            self.doc, self.body = doc, body
        if persist:
            tmp = self.path.with_suffix(".tmp")
            tmp.write_bytes(body)
            os.replace(tmp, self.path)

    def set_health(self, health: dict) -> None:
        with self._lock:
            doc = dict(self.doc)
        doc["health"] = health
        doc["health_updated"] = utcnow().isoformat(timespec="seconds")
        self.set(doc, persist=False)

    def get(self) -> bytes:
        with self._lock:
            return self.body


def serve(store: StatusStore, port: int) -> ThreadingHTTPServer:
    class H(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802
            path = self.path.split("?")[0]
            if path in ("/", "/status.json"):
                body = store.get()
            elif path == "/log.json":
                body = store.get_log()
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    # 0.0.0.0 inside the container; compose publishes it on the Pi's 127.0.0.1 only.
    srv = ThreadingHTTPServer(("0.0.0.0", port), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def utcnow() -> datetime:
    return datetime.now(timezone.utc)
