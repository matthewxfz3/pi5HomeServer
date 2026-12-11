"""One trading run: budget -> pick -> rate -> allocate -> clamp -> orders -> record."""

from __future__ import annotations

import json
import logging
import os
import traceback
from datetime import date, datetime, timezone
from pathlib import Path

from . import portfolio as pf
from .broker import Alpaca
from .cost import Ledger, load_prices, run_allowance
from .health import WarningLog
from .schedule import NY, runs_left_in_month
from .settings import Settings

log = logging.getLogger("pi5trader")


class State:
    """state.json: completed run ids, start equity/date, peak equity."""

    def __init__(self, path: Path):
        self.path = path
        try:
            self.d = json.loads(path.read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            self.d = {}
        self.d.setdefault("done", [])

    @property
    def done(self) -> set[str]:
        return set(self.d["done"])

    def mark(self, run_id: str) -> None:
        if run_id not in self.d["done"]:
            self.d["done"] = (self.d["done"] + [run_id])[-200:]
        self.save()

    def save(self) -> None:
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.d, indent=1))
        os.replace(tmp, self.path)


def _write_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1, default=str))
    os.replace(tmp, path)


def preflight(data: Path) -> None:
    """Fail before any paid call if the agent cannot write its records, its cost ledger or
    TradingAgents' cache/memory (e.g. files left owned by root): unrecorded spend is invisible
    to the budget guard."""
    for d in (data, data / "runs"):
        d.mkdir(parents=True, exist_ok=True)
    bad = [str(p) for p in (data, data / "runs", data / "usage.jsonl", data / "state.json")
           if p.exists() and not os.access(p, os.W_OK)]
    ta = data / "tradingagents"
    if ta.exists():
        for root, dirs, files in os.walk(ta):
            bad += [os.path.join(root, n) for n in dirs + files if not os.access(os.path.join(root, n), os.W_OK)]
            if len(bad) > 5:
                break
    if bad:
        raise PermissionError(f"not writable by the agent (run: pi5 setup stack): {', '.join(bad[:5])}")


class RunLog(logging.Handler):
    """Every INFO+ line logged during a run (minus per-request HTTP noise), capped."""

    QUIET = ("httpx", "httpcore", "urllib3", "yfinance", "google_genai", "google")

    def __init__(self, cap: int = 3000) -> None:
        super().__init__(logging.INFO)
        self.cap, self.lines, self.dropped = cap, [], 0
        self.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s"))

    def emit(self, record: logging.LogRecord) -> None:
        if record.levelno < logging.WARNING and record.name.startswith(self.QUIET):
            return
        if len(self.lines) >= self.cap:
            self.dropped += 1
            return
        try:
            self.lines.append(self.format(record))
        except Exception:
            pass

    def text(self) -> str:
        tail = f"\n... {self.dropped} more lines dropped" if self.dropped else ""
        return "\n".join(self.lines) + tail + "\n"


def save_details(d: Path, reports: dict, log_text: str) -> None:
    """runs/<id>/<SYMBOL>.json (each TradingAgents stage's report) and runs/<id>/log.txt."""
    d.mkdir(parents=True, exist_ok=True)
    for sym, rep in reports.items():
        _write_json(d / f"{sym}.json", rep)
    (d / "log.txt").write_text(log_text)


def holdings_from(positions: list[dict]) -> dict[str, pf.Holding]:
    out = {}
    for p in positions:
        if p.get("asset_class", "us_equity") != "us_equity":
            continue
        out[p["symbol"]] = pf.Holding(p["symbol"], float(p["qty"]), float(p["current_price"]), float(p["market_value"]))
    return out


def recent_decisions(runs_dir: Path, n: int = 12) -> list[dict]:
    out = []
    for f in sorted(runs_dir.glob("*.json"), key=lambda f: f.stat().st_mtime)[-6:]:
        try:
            r = json.loads(f.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        for d in r.get("decisions", []):
            out.append({"run": r["id"], "symbol": d["symbol"], "signal": d.get("signal"), "target": d.get("target")})
    return out[-n:]


def run(settings: Settings, kind: str, dry_run: bool = False, max_tickers: int | None = None,
        now: datetime | None = None, scheduled: bool = True) -> dict:
    """scheduled=False (pi5 trader run-now) gets its own id, so it neither marks the day's
    scheduled slot done nor collides with that slot's order ids."""
    now = now or datetime.now(timezone.utc)
    day = now.astimezone(NY).date()
    run_id = f"{day.isoformat()}-{kind}" if scheduled else f"{day.isoformat()}-manual-{now.astimezone(NY):%H%M}"
    if dry_run:
        run_id += "-dry"
    data = settings.data_dir
    runs_dir = data / "runs"
    state = State(data / "state.json")
    ledger = Ledger(data / "usage.jsonl", load_prices())
    broker = Alpaca(settings.alpaca_key, settings.alpaca_secret)
    rec: dict = {"id": run_id, "kind": kind, "dry_run": dry_run, "started": now.isoformat(timespec="seconds"),
                 "model": settings.model, "status": "running", "picks": [], "decisions": [], "orders": [],
                 "notes": []}
    log.info("RUN START %s", run_id)
    wlog = WarningLog()  # every warning/error logged during the run goes into its record
    lines = RunLog()  # and every line, into runs/<id>/log.txt for the Agent log page
    for h in (wlog, lines):
        logging.getLogger().addHandler(h)
    try:
        if scheduled and not dry_run:
            # Claim the slot before any paid call: whatever happens below, it is never retried.
            state.mark(f"{day.isoformat()}-{kind}")
        preflight(data)
        _run(settings, broker, ledger, state, rec, kind, day, now, dry_run, max_tickers, runs_dir)
        rec["status"] = rec.get("status") if rec.get("status") != "running" else "ok"
    except Exception as exc:  # recorded for the dashboard and doctor, then re-raised to the log
        rec["status"] = "error"
        rec["error"] = f"{type(exc).__name__}: {exc}"
        log.error("run %s failed:\n%s", run_id, traceback.format_exc())
    finally:
        for h in (wlog, lines):
            logging.getLogger().removeHandler(h)
    rec["warning_count"], rec["warnings"] = wlog.total, wlog.top()
    try:
        save_details(runs_dir / run_id, rec.pop("_reports", {}), lines.text())
    except OSError as exc:
        log.error("run %s: cannot save its details: %s", run_id, exc)
    rec["finished"] = datetime.now(timezone.utc).isoformat(timespec="seconds")
    try:
        _write_json(runs_dir / f"{run_id}.json", rec)
    except OSError as exc:
        log.error("run %s: cannot save its record: %s", run_id, exc)
    log.info("RUN DONE %s status=%s cost=$%.4f orders=%d", run_id, rec["status"], rec.get("usd", 0),
             len(rec["orders"]))
    return rec


def _run(settings, broker, ledger, state, rec, kind, day, now, dry_run, max_tickers, runs_dir):
    from .agent import Analyst, CostCallback, pick, propose_weights

    acct = broker.account()
    if acct.get("status") != "ACTIVE":
        raise RuntimeError(f"account status {acct.get('status')}")
    equity, last_equity = float(acct["equity"]), float(acct["last_equity"])
    state.d.setdefault("start_equity", equity)
    state.d.setdefault("start_date", day.isoformat())
    state.d["peak_equity"] = max(float(state.d.get("peak_equity", equity)), equity)
    state.save()
    rec["account_before"] = {k: acct[k] for k in ("equity", "cash", "last_equity", "long_market_value",
                                                   "short_market_value", "buying_power")}

    # Budget pacing
    cal = broker.calendar(day, _month_end(day))
    runs_left = runs_left_in_month(cal, settings.run_offset_min, now, state.done)
    summ = ledger.summary(now, settings.budget_usd)
    allowance = run_allowance(settings.budget_usd, summ["month_usd"], runs_left)
    rec["budget"] = {"month_spent": summ["month_usd"], "runs_left": runs_left, "allowance": round(allowance, 4)}
    if summ["halted"]:
        rec["status"] = "budget-halted"
        rec["notes"].append(f"monthly Gemini budget ${settings.budget_usd:.0f} reached")
        return

    cb = CostCallback(ledger, settings.model, rec["id"])
    positions = broker.positions()
    holdings = holdings_from(positions)
    held = sorted(holdings, key=lambda s: -abs(holdings[s].market_value))

    # 1. pick
    try:
        rec["picks"] = pick(settings, cb, held, recent_decisions(runs_dir), day)
    except Exception as exc:
        rec["notes"].append(f"picker failed ({exc}); researching holdings only")
    candidates = []
    for p in rec["picks"]:
        a = broker.asset(p["symbol"])
        if a and a.get("tradable") and a.get("status") == "active" and a.get("class") == "us_equity" \
                and a.get("exchange") != "OTC":
            p["shortable"] = bool(a.get("shortable") and a.get("easy_to_borrow"))
            candidates.append(p)
        else:
            rec["notes"].append(f"{p['symbol']}: not tradable on Alpaca, skipped")
    shortable = {p["symbol"] for p in candidates if p["shortable"]}
    for s in held:
        a = broker.asset(s)
        if a and a.get("shortable") and a.get("easy_to_borrow"):
            shortable.add(s)

    # 2. rate, within this run's share of the budget
    queue = held + [p["symbol"] for p in candidates]
    if max_tickers:
        queue = queue[:max_tickers]
    analyst = Analyst(settings, cb)
    est = ledger.per_ticker_estimate()
    ratings = []
    for sym in queue:
        if cb.spent + est > allowance and ratings:
            rec["notes"].append(f"budget: stopped before {sym} (run allowance ${allowance:.2f})")
            break
        if summ["month_usd"] + cb.spent >= settings.budget_usd:
            rec["notes"].append("budget: monthly cap reached mid-run")
            break
        try:
            r = analyst.rate(sym, day, float(acct["cash"]), positions)
            rec.setdefault("_reports", {})[sym] = r.pop("reports", {})
            ratings.append(r)
            log.info("rated %s: %s ($%.4f)", sym, r["signal"], r["usd"])
        except Exception as exc:
            rec["notes"].append(f"{sym}: analysis failed ({type(exc).__name__}: {exc})")
    if not ratings:
        rec["status"] = "no-ratings"
        rec["usd"] = round(cb.spent, 4)
        return

    # 3. allocate, 4. clamp
    weights_now = pf.weights_of(holdings, equity)
    limits = pf.Limits(settings.max_position_pct / 100, settings.max_gross_pct / 100, settings.max_net_pct / 100,
                       settings.min_net_pct / 100, settings.max_positions, settings.allow_shorts)
    risk_note = pf.risk_off(equity, last_equity, float(state.d["peak_equity"]), settings.daily_loss_halt_pct,
                            settings.drawdown_halt_pct)
    rated = {r["symbol"] for r in ratings if r["signal"].upper() != "REVIEW"}
    try:
        prop = propose_weights(settings, cb, ratings, acct, weights_now, shortable, risk_note)
        proposed, reasons = prop["targets"], prop["reasons"]
    except Exception as exc:
        rec["notes"].append(f"portfolio manager failed ({exc}); using rating fallback")
        proposed = pf.fallback_weights({r["symbol"]: r["signal"] for r in ratings}, weights_now, limits)
        reasons = {}
    proposed = {s: w for s, w in proposed.items() if s in rated}
    clamped = pf.clamp_targets(proposed, weights_now, rated, shortable, limits, risk_off=bool(risk_note))
    rec["notes"] += clamped.notes
    if risk_note:
        rec["notes"].append(f"risk-off: {risk_note}")

    # Price at decision time, for the Agent log's scorecard (was the call right?)
    prices = broker.latest_prices(sorted(set(clamped.weights) | {r["symbol"] for r in ratings}))
    for r in ratings:
        s = r["symbol"]
        rec["decisions"].append({
            "price": prices.get(s),
            "symbol": s, "signal": r["signal"], "summary": r["summary"], "usd": r["usd"],
            "from": round(weights_now.get(s, 0.0), 4), "proposed": round(proposed.get(s, weights_now.get(s, 0.0)), 4),
            "target": round(clamped.weights.get(s, 0.0), 4), "reason": reasons.get(s, ""),
            "action": _action(weights_now.get(s, 0.0), clamped.weights.get(s, 0.0)),
        })

    # 5. orders
    orders = pf.plan_orders({s: w for s, w in clamped.weights.items() if s in rated}, holdings, prices, equity,
                            settings.min_order_usd)
    clock = broker.clock()
    send = not dry_run and not settings.paused and clock.get("is_open")
    if not send:
        why = "dry run" if dry_run else "paused" if settings.paused else "market closed"
        rec["notes"].append(f"orders not sent: {why}")
    for i, o in enumerate(orders):
        od = o.as_dict()
        if send:
            try:
                coid = f"pi5-{rec['id']}-{o.symbol}-{i}"
                res = broker.submit(o.symbol, o.side, coid, qty=o.qty, notional=o.notional)
                if o.intent == "reduce":  # free the buying power / side before the next order
                    res = broker.wait_final(res["id"], 60)
                od.update(id=res.get("id"), status=res.get("status"), filled_qty=res.get("filled_qty"),
                          filled_avg_price=res.get("filled_avg_price"))
            except Exception as exc:
                od.update(status="error", error=str(exc)[:300])
        else:
            od["status"] = "not-sent"
        rec["orders"].append(od)
        log.info("order %s", od)

    rec["usd"] = round(cb.spent, 4)
    try:
        a2 = broker.account()
        rec["account_after"] = {k: a2[k] for k in ("equity", "cash", "long_market_value", "short_market_value")}
    except Exception:
        pass


def _month_end(d: date) -> date:
    nxt = date(d.year + (d.month == 12), d.month % 12 + 1, 1)
    return date.fromordinal(nxt.toordinal() - 1)


def _action(cur: float, tgt: float) -> str:
    if abs(tgt - cur) < 0.002:
        return "hold"
    if cur == 0:
        return "open long" if tgt > 0 else "open short"
    if tgt == 0:
        return "close long" if cur > 0 else "cover short"
    if (cur > 0) != (tgt > 0):
        return "flip to long" if tgt > 0 else "flip to short"
    if abs(tgt) > abs(cur):
        return "add" if cur > 0 else "short more"
    return "trim" if cur > 0 else "cover some"
