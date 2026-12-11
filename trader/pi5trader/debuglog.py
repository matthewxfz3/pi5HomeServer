"""log.json: everything needed to debug how the agent decides, for Homepage's "Agent log" tab.

- runs: the last runs in full (picks, ratings, targets, orders, notes, warnings, budget, accounts),
  with Gemini usage per stage and stock from the ledger; the newest DETAIL_RUNS also carry each
  stock's TradingAgents reports and the run's own log lines.
- scorecard: every real decision of the last SCORE_DAYS days, priced now: did the call pay off?
"""

from __future__ import annotations

import json
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path

RUNS = 12
DETAIL_RUNS = 3
REPORT_CHARS = 8000
LOG_LINES = 400
SCORE_DAYS = 30
FLAT_PCT = 2.0  # a Hold is "right" when the stock moved less than this

BULL = {"BUY", "OVERWEIGHT"}
BEAR = {"SELL", "UNDERWEIGHT"}


def _read(p: Path):
    try:
        return json.loads(p.read_text())
    except (OSError, json.JSONDecodeError):
        return None


def run_files(runs_dir: Path) -> list[Path]:
    """Run records, newest first (by time: names sort close < manual < open)."""
    return sorted(runs_dir.glob("*.json"), key=lambda f: f.stat().st_mtime, reverse=True)


def usage_by_run(usage_path: Path, run_ids: set[str]) -> dict[str, dict]:
    """Per run: calls, tokens and $ by stage and by stock."""
    out: dict[str, dict] = {}
    try:
        f = usage_path.open()
    except OSError:
        return out
    with f:
        for line in f:
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            rid = r.get("run")
            if rid not in run_ids:
                continue
            u = out.setdefault(rid, {"calls": 0, "in": 0, "out": 0, "usd": 0.0,
                                     "by_stage": defaultdict(lambda: {"calls": 0, "usd": 0.0}),
                                     "by_ticker": defaultdict(lambda: {"calls": 0, "usd": 0.0})})
            usd = r.get("usd") or 0.0
            u["calls"] += 1
            u["in"] += r.get("in") or 0
            u["out"] += r.get("out") or 0
            u["usd"] += usd
            for key, name in (("by_stage", r.get("stage") or "-"), ("by_ticker", r.get("ticker") or "")):
                if key == "by_ticker" and not name:
                    continue
                u[key][name]["calls"] += 1
                u[key][name]["usd"] += usd
    for u in out.values():
        u["usd"] = round(u["usd"], 4)
        for key in ("by_stage", "by_ticker"):
            u[key] = {k: {"calls": v["calls"], "usd": round(v["usd"], 4)} for k, v in u[key].items()}
    return out


def details(run_dir: Path) -> dict:
    """Reports per stock (each trimmed) and the run's log tail."""
    reports = {}
    if run_dir.is_dir():
        for f in sorted(run_dir.glob("*.json")):
            rep = _read(f) or {}
            reports[f.stem] = {k: (v if len(v) <= REPORT_CHARS else v[:REPORT_CHARS] + "\n… (trimmed)")
                               for k, v in rep.items() if isinstance(v, str)}
    log_tail = []
    try:
        log_tail = (run_dir / "log.txt").read_text().splitlines()[-LOG_LINES:]
    except OSError:
        pass
    return {"reports": reports, "log": log_tail}


def verdict(signal: str, ret_pct: float | None) -> str | None:
    """right | wrong | None (unknown) for one decision, judged on the move since."""
    if ret_pct is None:
        return None
    s = (signal or "").upper()
    if s in BULL:
        return "right" if ret_pct > 0 else "wrong"
    if s in BEAR:
        return "right" if ret_pct < 0 else "wrong"
    if s == "HOLD":
        return "right" if abs(ret_pct) < FLAT_PCT else "wrong"
    return None


def scorecard(records: list[dict], now_prices: dict[str, float], now: datetime) -> dict:
    """Every real (not dry-run) decision of the last SCORE_DAYS days that has a decision price."""
    cutoff = now - timedelta(days=SCORE_DAYS)
    rows = []
    for r in records:
        if r.get("dry_run"):
            continue
        try:
            started = datetime.fromisoformat(r["started"])
        except (KeyError, ValueError):
            continue
        if started < cutoff:
            continue
        for d in r.get("decisions", []):
            p0, p1 = d.get("price"), now_prices.get(d.get("symbol"))
            ret = round(100 * (p1 / p0 - 1), 2) if p0 and p1 else None
            rows.append({"run": r["id"], "when": r["started"], "symbol": d.get("symbol"), "signal": d.get("signal"),
                         "target": d.get("target"), "price": p0, "now": p1, "ret_pct": ret,
                         "verdict": verdict(d.get("signal"), ret)})
    by_signal: dict[str, dict] = {}
    for row in rows:
        if row["ret_pct"] is None:
            continue
        b = by_signal.setdefault(row["signal"], {"n": 0, "right": 0, "sum_ret": 0.0})
        b["n"] += 1
        b["right"] += row["verdict"] == "right"
        b["sum_ret"] += row["ret_pct"]
    summary = {s: {"n": b["n"], "hit_pct": round(100 * b["right"] / b["n"], 1),
                   "avg_ret_pct": round(b["sum_ret"] / b["n"], 2)} for s, b in by_signal.items()}
    judged = [r for r in rows if r["verdict"]]
    return {"days": SCORE_DAYS, "rows": rows, "by_signal": summary,
            "hit_pct": round(100 * sum(r["verdict"] == "right" for r in judged) / len(judged), 1) if judged else None,
            "unpriced": sum(1 for r in rows if r["price"] is None)}


def build_log(data_dir: Path, latest_prices, now: datetime | None = None, recent_lines: list[str] | None = None) -> dict:
    """latest_prices: callable(list[str]) -> {symbol: price} (the broker's), or None offline."""
    now = now or datetime.now(timezone.utc)
    files = run_files(data_dir / "runs")
    records = [r for r in (_read(f) for f in files[:200]) if isinstance(r, dict)]
    shown = records[:RUNS]
    usage = usage_by_run(data_dir / "usage.jsonl", {r.get("id") for r in shown})
    runs = []
    for i, r in enumerate(shown):
        r = dict(r)
        r["usage"] = usage.get(r.get("id"))
        if i < DETAIL_RUNS:
            r.update(details(data_dir / "runs" / r.get("id", "")))
        runs.append(r)
    symbols = sorted({d.get("symbol") for r in records for d in r.get("decisions", []) if d.get("price")})
    prices = {}
    if latest_prices and symbols:
        try:
            prices = latest_prices(symbols)
        except Exception:
            prices = {}
    return {"updated": now.isoformat(timespec="seconds"), "runs": runs,
            "scorecard": scorecard(records, prices, now), "recent_log": (recent_lines or [])[-LOG_LINES:]}
