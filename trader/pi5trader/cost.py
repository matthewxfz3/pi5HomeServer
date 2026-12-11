"""Gemini spend in dollars: tokens x published price, kept in an append-only ledger.

Google has no API that reports spend per key, so this is an estimate from
usage_metadata; AI Studio's Spend page is the bill of record.
"""

from __future__ import annotations

import json
import threading
from datetime import datetime, timezone
from pathlib import Path

PRICES_FILE = Path(__file__).resolve().parent.parent / "prices.json"


def load_prices(path: Path = PRICES_FILE) -> dict:
    return json.loads(path.read_text())


def price_for(model: str, prices: dict) -> dict | None:
    models = prices.get("models", {})
    if model in models:
        return models[model]
    # "gemini-3.5-flash-lite-preview-06" -> longest known prefix
    best = max((m for m in models if model.startswith(m)), key=len, default=None)
    return models.get(best) if best else None


def usd(model: str, tokens_in: int, tokens_out: int, prices: dict, cached_in: int = 0) -> float | None:
    p = price_for(model, prices)
    if p is None:
        return None
    cached_rate = p.get("cached_input", p["input"])
    fresh = max(0, tokens_in - cached_in)
    return (fresh * p["input"] + cached_in * cached_rate + tokens_out * p["output"]) / 1_000_000


class Ledger:
    """usage.jsonl: one line per LLM call {ts, run, ticker, stage, model, in, out, cached, usd}."""

    def __init__(self, path: Path, prices: dict):
        self.path = path
        self.prices = prices
        self._lock = threading.Lock()

    def add(self, *, run: str, stage: str, model: str, tokens_in: int, tokens_out: int, cached_in: int = 0,
            ticker: str = "", now: datetime | None = None) -> float:
        cost = usd(model, tokens_in, tokens_out, self.prices, cached_in)
        rec = {
            "ts": (now or datetime.now(timezone.utc)).isoformat(timespec="seconds"),
            "run": run, "ticker": ticker, "stage": stage, "model": model,
            "in": tokens_in, "out": tokens_out, "cached": cached_in,
            "usd": round(cost, 6) if cost is not None else None,
        }
        with self._lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            with self.path.open("a") as f:
                f.write(json.dumps(rec) + "\n")
        return cost or 0.0

    def records(self) -> list[dict]:
        try:
            lines = self.path.read_text().splitlines()
        except FileNotFoundError:
            return []
        out = []
        for line in lines:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                continue
        return out

    def summary(self, now: datetime, budget: float) -> dict:
        recs = self.records()
        day = now.astimezone(timezone.utc).date().isoformat()
        month = day[:7]
        total = sum(r.get("usd") or 0 for r in recs)
        today = sum(r.get("usd") or 0 for r in recs if r["ts"][:10] == day)
        this_month = sum(r.get("usd") or 0 for r in recs if r["ts"][:7] == month)
        unpriced = sum(1 for r in recs if r.get("usd") is None)
        return {
            "today_usd": round(today, 4), "month_usd": round(this_month, 4), "total_usd": round(total, 4),
            "budget_usd": budget, "budget_left_usd": round(max(0.0, budget - this_month), 4),
            "budget_used_pct": round(100 * this_month / budget, 1) if budget else None,
            "halted": bool(budget) and this_month >= budget,
            "calls": len(recs), "tokens_in": sum(r.get("in", 0) for r in recs),
            "tokens_out": sum(r.get("out", 0) for r in recs), "unpriced_calls": unpriced,
        }

    def per_ticker_estimate(self, default: float = 0.10, window: int = 10) -> float:
        """Average cost of recent per-ticker analyses, for pacing the budget."""
        by_key: dict[tuple[str, str], float] = {}
        for r in self.records():
            if r.get("stage") == "analyze" and r.get("ticker"):
                k = (r["run"], r["ticker"])
                by_key[k] = by_key.get(k, 0.0) + (r.get("usd") or 0.0)
        vals = list(by_key.values())[-window:]
        return sum(vals) / len(vals) if vals else default


def run_allowance(budget: float, month_spent: float, runs_left: int) -> float:
    """This run's share of what is left of the monthly budget."""
    return max(0.0, budget - month_spent) / max(1, runs_left)
