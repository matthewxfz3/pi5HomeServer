"""Agent health for status.json, the Docker healthcheck, Homepage and `pi5 doctor`.

level: ok | warn | error. error = the agent is not doing its job (scheduler failing, a run
failed, a run missed or stuck, status stale); warn = it works but needs a look (paused, budget
reached, unpriced Gemini calls). The Docker healthcheck turns the container unhealthy on error.
"""

from __future__ import annotations

import logging
import re
import threading
from datetime import datetime, timedelta, timezone

from .schedule import NY, slots

MISSED_AFTER = timedelta(minutes=20)  # a slot not done this long after its time counts as missed
STUCK_AFTER = timedelta(minutes=45)  # a run takes ~5 min; longer than this is stuck
STALE_AFTER = timedelta(minutes=15)  # scheduler heartbeat older than this (and no run going) = dead loop

_SHAPE = re.compile(r"0x[0-9a-f]+|[0-9a-f]{12,}|\d+(?:\.\d+)?")


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class WarningLog(logging.Handler):
    """Counts WARNING+ log records by message shape (numbers and hashes folded together)."""

    def __init__(self) -> None:
        super().__init__(logging.WARNING)
        self._items: dict[str, dict] = {}
        self._mu = threading.Lock()

    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = record.getMessage().splitlines()[0][:300]
        except Exception:  # never let logging break a run
            msg = str(record.msg)[:300]
        key = _SHAPE.sub("#", msg)[:200]
        with self._mu:
            e = self._items.setdefault(key, {"msg": msg, "level": record.levelname, "count": 0, "first": _now()})
            e["count"] += 1
            e["last"] = _now()
            if record.levelno >= logging.ERROR:
                e["level"] = record.levelname

    @property
    def total(self) -> int:
        with self._mu:
            return sum(e["count"] for e in self._items.values())

    def top(self, n: int = 8) -> list[dict]:
        with self._mu:
            items = [dict(e) for e in self._items.values()]
        items.sort(key=lambda e: (e["level"] != "ERROR", -e["count"]))
        return items[:n]


class Live:
    """What the scheduler loop is doing right now (it lives in memory only)."""

    def __init__(self) -> None:
        self.started = datetime.now(timezone.utc)
        self.heartbeat = self.started
        self.running: dict | None = None  # {"id", "since"}
        self.error = ""  # last scheduler error, "" when the last loop was clean
        self.error_since: str | None = None
        self.error_count = 0
        self.refresh_error = ""  # the last status refresh (Alpaca account/positions) failed

    def beat(self) -> None:
        self.heartbeat = datetime.now(timezone.utc)

    def fail(self, err: str) -> None:
        if not self.error:
            self.error_since = _now()
        self.error, self.error_count = err, self.error_count + 1

    def clear(self) -> None:
        self.error, self.error_since, self.error_count = "", None, 0

    def as_dict(self) -> dict:
        return {"started": self.started.isoformat(timespec="seconds"),
                "heartbeat": self.heartbeat.isoformat(timespec="seconds"),
                "running": self.running, "error": self.error, "error_since": self.error_since,
                "error_count": self.error_count, "refresh_error": self.refresh_error}


def missed_slots(calendar: list[dict], offset_min: int, now: datetime, done: set[str],
                 running_id: str | None = None) -> list[str]:
    """Today's scheduled slots whose time is well past but that never ran."""
    today = now.astimezone(NY).date()
    return [s.run_id for s in slots(calendar, offset_min)
            if s.day == today and s.at + MISSED_AFTER <= now and s.run_id not in done and s.run_id != running_id]


def assess(*, now: datetime, live: dict | None, runs: list[dict], missed: list[str], cost: dict,
           paused: bool, budget_usd: float) -> dict:
    errors: list[str] = []
    warns: list[str] = []
    live = live or {}
    running = live.get("running")
    if live.get("error"):
        n = live.get("error_count", 1)
        times = f" ({n}x since {live.get('error_since')})" if n > 1 else ""
        errors.append(f"scheduler failing{times}: {live['error']}")
    if running:
        since = datetime.fromisoformat(running["since"])
        if now - since > STUCK_AFTER:
            errors.append(f"run {running['id']} stuck: running for {int((now - since).total_seconds() // 60)} min")
    elif live.get("heartbeat") and now - datetime.fromisoformat(live["heartbeat"]) > STALE_AFTER:
        errors.append(f"scheduler stalled: no heartbeat since {live['heartbeat']}")
    real = [r for r in runs if not r.get("dry_run")]
    if real and real[0].get("status") == "error":
        errors.append(f"last run {real[0]['id']} failed: {real[0].get('error')}")
    for m in missed:
        errors.append(f"run {m} missed (did not run on schedule)")
    if live.get("refresh_error"):
        warns.append(f"account numbers may be stale: status refresh failing: {live['refresh_error']}")
    if cost.get("halted"):
        warns.append(f"Gemini budget ${budget_usd:.0f}/month reached: no analysis or trading until next month")
    if cost.get("unpriced_calls"):
        warns.append(f"{cost['unpriced_calls']} Gemini calls have no price: add the model to trader/prices.json")
    if paused:
        warns.append("paused: orders are logged, not sent (pi5 trader resume)")
    level = "error" if errors else "warn" if warns else "ok"
    if errors or warns:
        summary = (errors or warns)[0]
        summary = summary if len(summary) <= 60 else summary[:57] + "..."
    elif running:
        summary = f"running {running['id']}"
    else:
        summary = "ok"
    return {"ok": not errors and not warns, "level": level, "summary": summary,
            "problems": errors + warns, "errors": errors, "warnings": warns, "paused": paused,
            "live": live}
