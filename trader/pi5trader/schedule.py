"""When to run: market open + offset and market close - offset, on Alpaca's trading calendar.

Pure functions over the calendar Alpaca returns ([{"date","open","close"}] in New York time),
so holidays and half-days come from the exchange, not from code.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

NY = ZoneInfo("America/New_York")
KINDS = ("open", "close")


@dataclass(frozen=True)
class Slot:
    day: date
    kind: str  # open | close
    at: datetime  # tz-aware
    close: datetime  # that day's market close

    @property
    def run_id(self) -> str:
        return f"{self.day.isoformat()}-{self.kind}"


def _at(day: str, hhmm: str) -> datetime:
    h, m = (int(x) for x in hhmm.split(":")[:2])
    d = date.fromisoformat(day)
    return datetime(d.year, d.month, d.day, h, m, tzinfo=NY)


def slots(calendar: list[dict], offset_min: int) -> list[Slot]:
    out = []
    for c in calendar:
        o, cl = _at(c["date"], c["open"]), _at(c["date"], c["close"])
        d = date.fromisoformat(c["date"])
        out.append(Slot(d, "open", o + timedelta(minutes=offset_min), cl))
        out.append(Slot(d, "close", cl - timedelta(minutes=offset_min), cl))
    return sorted(out, key=lambda s: s.at)


def due(calendar: list[dict], offset_min: int, now: datetime, done: set[str], grace_min: int = 5) -> Slot | None:
    """The slot to run now, if any: its time has passed, it is not done, and the market
    is still open for long enough to trade (a missed open run is skipped once the close
    run is due, so a restart never runs both back to back)."""
    candidates = [s for s in slots(calendar, offset_min) if s.at <= now < s.close - timedelta(minutes=grace_min)]
    pending = [s for s in candidates if s.run_id not in done]
    if not pending:
        return None
    latest = pending[-1]
    return latest


def next_slot(calendar: list[dict], offset_min: int, now: datetime, done: set[str]) -> Slot | None:
    for s in slots(calendar, offset_min):
        if s.run_id not in done and s.close > now and s.at >= now - timedelta(minutes=1):
            return s
    return None


def runs_left_in_month(calendar: list[dict], offset_min: int, now: datetime, done: set[str]) -> int:
    """Market runs still to come this month (the current one included), for budget pacing."""
    n = 0
    for s in slots(calendar, offset_min):
        if s.day.year == now.year and s.day.month == now.month and s.run_id not in done and s.close > now:
            n += 1
    return max(1, n)
