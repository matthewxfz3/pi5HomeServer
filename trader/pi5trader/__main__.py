"""python -m pi5trader serve | run-now [--dry-run] [--kind open|close] [--max-tickers N] | status

`serve` is the container's long-running process: a scheduler that runs at market
open + offset and close - offset, picks up run requests from `pi5 trader run-now`
(a file in the data dir, so a dropped SSH session cannot kill a run half-way),
and refreshes status.json every few minutes.
"""

from __future__ import annotations

import argparse
import collections
import json
import logging
import sys
import time
from datetime import timedelta

from .broker import Alpaca
from .cost import Ledger, load_prices
from .debuglog import build_log
from .health import Live
from .runner import State, run
from .schedule import NY, due
from .settings import Settings
from .status import StatusStore, build, health_of, load_runs, serve, utcnow

log = logging.getLogger("pi5trader")
REFRESH_S = 300


class Recent(logging.Handler):
    """The scheduler's last lines (INFO+, HTTP noise filtered by the root handler's filter), for log.json."""

    def __init__(self, n: int = 400) -> None:
        super().__init__(logging.INFO)
        self.lines: collections.deque[str] = collections.deque(maxlen=n)
        self.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))

    def emit(self, record: logging.LogRecord) -> None:
        try:
            self.lines.append(self.format(record))
        except Exception:
            pass


# One INFO line per Gemini/HTTP request drowns the log; libraries reset their logger levels,
# so filter at the handler instead.
QUIET = ("httpx", "httpcore", "urllib3", "yfinance", "google_genai", "google")


def _keep(rec: logging.LogRecord) -> bool:
    return rec.levelno >= logging.WARNING or not rec.name.startswith(QUIET)


def _request_file(settings: Settings):
    return settings.data_dir / "run-request.json"


def cmd_serve(settings: Settings) -> int:
    missing = settings.missing()
    if missing:
        log.error("missing settings: %s (pi5.local.conf, then pi5 setup stack)", ", ".join(missing))
        return 2
    settings.data_dir.mkdir(parents=True, exist_ok=True)
    (settings.data_dir / "runs").mkdir(exist_ok=True)
    broker = Alpaca(settings.alpaca_key, settings.alpaca_secret)
    store = StatusStore(settings.data_dir / "status.json")
    serve(store, settings.status_port)
    log.info("pi5trader up: paper account, model %s, budget $%.0f/month, status on :%d",
             settings.model, settings.budget_usd, settings.status_port)
    live = Live()
    recent = Recent()
    recent.addFilter(_keep)
    logging.getLogger().addHandler(recent)
    calendar: list[dict] = []
    cal_day = None
    last_refresh = 0.0
    attempted: set[str] = set()

    def publish(full: bool) -> None:
        """full: rebuild everything (Alpaca calls, saved to disk); else only the health part, in memory."""
        now = utcnow()
        state = State(settings.data_dir / "state.json")
        if full:
            try:
                store.set(build(settings, broker, state.d, calendar, now, live.as_dict()))
                live.refresh_error = ""
                try:
                    store.set_log(build_log(settings.data_dir, broker.latest_prices, now, list(recent.lines)))
                except Exception as exc:  # the debug page must never take the agent down
                    log.warning("log.json build failed: %s", exc)
                return
            except Exception as exc:  # Alpaca down etc.: keep the old numbers, say they are stale
                live.refresh_error = f"{type(exc).__name__}: {exc}"[:300]
                log.warning("status refresh failed: %s", live.refresh_error)
        try:
            cost = Ledger(settings.data_dir / "usage.jsonl", load_prices()).summary(now, settings.budget_usd)
        except Exception:
            cost = (store.doc.get("cost") or {})
        store.set_health(health_of(settings, calendar, now, state.done, load_runs(settings.data_dir), cost,
                                   live.as_dict()))

    def run_once(run_id: str, **kw) -> None:
        live.running = {"id": run_id, "since": utcnow().isoformat(timespec="seconds")}
        publish(False)  # the dashboard shows "running ..." at once
        try:
            run(settings, **kw)
        finally:
            live.running = None

    while True:
        live.beat()
        full = time.time() - last_refresh > REFRESH_S
        try:
            now = utcnow()
            today = now.astimezone(NY).date()
            if cal_day != today:
                calendar = broker.calendar(today - timedelta(days=1), today + timedelta(days=40))
                cal_day = today
            state = State(settings.data_dir / "state.json")
            req = _request_file(settings)
            if req.exists():
                try:
                    r = json.loads(req.read_text() or "{}")
                except json.JSONDecodeError:
                    r = {}
                req.unlink(missing_ok=True)
                kind = r.get("kind") or ("open" if now.astimezone(NY).hour < 13 else "close")
                run_once(f"manual {kind}{' (dry run)' if r.get('dry_run') else ''}", kind=kind,
                         dry_run=bool(r.get("dry_run")), max_tickers=r.get("max_tickers"), scheduled=False)
                full = True
            else:
                slot = due(calendar, settings.run_offset_min, now, state.done | attempted)
                if slot:
                    attempted.add(slot.run_id)  # backstop: one attempt per slot even if state.json cannot be saved
                    run_once(slot.run_id, kind=slot.kind)
                    full = True
            live.clear()
        except Exception as exc:  # keep the scheduler alive; surface the problem on the dashboard at once
            live.fail(f"{type(exc).__name__}: {exc}"[:300])
            log.error("scheduler: %s", live.error)
            publish(False)
            time.sleep(60)
            continue
        publish(full)
        if full:
            last_refresh = time.time()
        time.sleep(20)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s", stream=sys.stdout)
    for h in logging.getLogger().handlers:
        h.addFilter(_keep)
    ap = argparse.ArgumentParser(prog="pi5trader")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("serve")
    rn = sub.add_parser("run-now", help="ask the running scheduler to run once now")
    rn.add_argument("--dry-run", action="store_true")
    rn.add_argument("--kind", choices=("open", "close"))
    rn.add_argument("--max-tickers", type=int)
    sub.add_parser("status")
    args = ap.parse_args(argv)
    settings = Settings.from_env()
    if args.cmd == "serve":
        return cmd_serve(settings)
    if args.cmd == "run-now":
        _request_file(settings).write_text(json.dumps(
            {"kind": args.kind, "dry_run": args.dry_run, "max_tickers": args.max_tickers}))
        print("run requested; the scheduler starts it within 20 s")
        return 0
    if args.cmd == "status":
        print((settings.data_dir / "status.json").read_text())
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
