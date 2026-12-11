"""Alpaca REST client, paper endpoint only (hard-coded: see settings.ALPACA_PAPER_URL)."""

from __future__ import annotations

import time
from datetime import date

import requests

from .settings import ALPACA_DATA_URL, ALPACA_PAPER_URL


class BrokerError(RuntimeError):
    pass


class Alpaca:
    def __init__(self, key: str, secret: str, session: requests.Session | None = None):
        self.s = session or requests.Session()
        self.s.headers.update({"APCA-API-KEY-ID": key, "APCA-API-SECRET-KEY": secret})

    def _req(self, method: str, url: str, **kw):
        for attempt in range(3):
            try:
                r = self.s.request(method, url, timeout=20, **kw)
            except requests.RequestException as exc:
                if attempt == 2:
                    raise BrokerError(f"{method} {url}: {exc}") from exc
                time.sleep(2 * (attempt + 1))
                continue
            if r.status_code == 429 or r.status_code >= 500:
                if attempt < 2:
                    time.sleep(2 * (attempt + 1))
                    continue
            if r.status_code >= 400:
                raise BrokerError(f"{method} {url.split('?')[0]}: HTTP {r.status_code} {r.text[:300]}")
            return r.json() if r.text else None
        raise BrokerError(f"{method} {url}: retries exhausted")

    def get(self, path: str, **params):
        return self._req("GET", f"{ALPACA_PAPER_URL}{path}", params=params or None)

    def data(self, path: str, **params):
        return self._req("GET", f"{ALPACA_DATA_URL}{path}", params=params or None)

    # --- account -----------------------------------------------------------------
    def account(self) -> dict:
        return self.get("/v2/account")

    def positions(self) -> list[dict]:
        return self.get("/v2/positions")

    def asset(self, symbol: str) -> dict | None:
        try:
            return self.get(f"/v2/assets/{symbol}")
        except BrokerError:
            return None

    def clock(self) -> dict:
        return self.get("/v2/clock")

    def calendar(self, start: date, end: date) -> list[dict]:
        return self.get("/v2/calendar", start=start.isoformat(), end=end.isoformat())

    def portfolio_history(self, **params) -> dict:
        return self.get("/v2/account/portfolio/history", **params)

    def latest_prices(self, symbols: list[str]) -> dict[str, float]:
        if not symbols:
            return {}
        out = {}
        res = self.data("/v2/stocks/trades/latest", symbols=",".join(symbols), feed="iex")
        for sym, t in (res or {}).get("trades", {}).items():
            if t and t.get("p"):
                out[sym] = float(t["p"])
        return out

    def daily_bars(self, symbol: str, start: date) -> list[dict]:
        res = self.data(f"/v2/stocks/{symbol}/bars", timeframe="1Day", start=start.isoformat(),
                        feed="iex", adjustment="all", limit=1000)
        return (res or {}).get("bars") or []

    # --- orders ------------------------------------------------------------------
    def order_by_client_id(self, client_order_id: str) -> dict | None:
        try:
            return self.get("/v2/orders:by_client_order_id", client_order_id=client_order_id)
        except BrokerError:
            return None

    def submit(self, symbol: str, side: str, client_order_id: str, qty: float | None = None,
               notional: float | None = None) -> dict:
        existing = self.order_by_client_id(client_order_id)
        if existing:  # idempotent: a re-run never places the same order twice
            return existing
        body = {"symbol": symbol, "side": side, "type": "market", "time_in_force": "day",
                "client_order_id": client_order_id}
        if notional is not None:
            body["notional"] = f"{notional:.2f}"
        else:
            body["qty"] = f"{qty:g}"
        return self._req("POST", f"{ALPACA_PAPER_URL}/v2/orders", json=body)

    def wait_final(self, order_id: str, timeout_s: int = 60) -> dict:
        end = time.time() + timeout_s
        o = {}
        while time.time() < end:
            o = self.get(f"/v2/orders/{order_id}")
            if o.get("status") in ("filled", "canceled", "rejected", "expired", "done_for_day"):
                return o
            time.sleep(2)
        return o
