"""Portfolio rules: signals -> target weights -> hard limits -> orders. Pure functions (unit-tested).

Weights are fractions of account equity; negative means short. The LLM proposes
weights, but only what passes clamp_targets() is ever traded.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

# TradingAgents' five-tier ratings, as a fallback when the portfolio LLM call fails.
SIGNAL_FALLBACK = {"buy": 1.0, "overweight": 0.5, "hold": None, "underweight": -0.25, "sell": -0.5}


@dataclass
class Limits:
    max_position: float = 0.20  # |weight| per stock
    max_gross: float = 1.50  # sum |weight|
    max_net: float = 1.00  # sum weight, upper bound
    min_net: float = -0.50  # sum weight, lower bound
    max_positions: int = 10
    allow_shorts: bool = True


@dataclass
class Holding:
    symbol: str
    qty: float  # signed: negative = short
    price: float
    market_value: float  # signed


@dataclass
class Order:
    symbol: str
    side: str  # buy | sell
    qty: float | None = None
    notional: float | None = None
    intent: str = "increase"  # reduce (closes/shrinks risk) | increase
    note: str = ""

    def as_dict(self) -> dict:
        d = {"symbol": self.symbol, "side": self.side, "intent": self.intent, "note": self.note}
        if self.qty is not None:
            d["qty"] = self.qty
        if self.notional is not None:
            d["notional"] = round(self.notional, 2)
        return d


def fallback_weights(signals: dict[str, str], current: dict[str, float], limits: Limits) -> dict[str, float]:
    """Map ratings to weights when the portfolio manager LLM gives no usable answer."""
    out = {}
    for sym, sig in signals.items():
        scale = SIGNAL_FALLBACK.get(str(sig).lower())
        out[sym] = current.get(sym, 0.0) if scale is None else scale * limits.max_position
    return out


@dataclass
class Clamped:
    weights: dict[str, float]
    notes: list[str] = field(default_factory=list)


def clamp_targets(
    proposed: dict[str, float],
    current: dict[str, float],
    analyzed: set[str],
    shortable: set[str],
    limits: Limits,
    risk_off: bool = False,
) -> Clamped:
    """Apply the hard limits. Holdings that were not analyzed this run keep their weight."""
    notes: list[str] = []
    w: dict[str, float] = {}
    for sym in set(current) | set(proposed):
        if sym not in analyzed:
            w[sym] = current.get(sym, 0.0)
            continue
        x = float(proposed.get(sym, current.get(sym, 0.0)) or 0.0)
        if not math.isfinite(x):
            x = 0.0
        if x < 0 and (not limits.allow_shorts or sym not in shortable):
            notes.append(f"{sym}: short not allowed, flat instead")
            x = 0.0
        if abs(x) > limits.max_position:
            notes.append(f"{sym}: {x:+.0%} capped at {limits.max_position:.0%}")
            x = math.copysign(limits.max_position, x)
        if risk_off:
            cur = current.get(sym, 0.0)
            # Only shrink toward zero: no new positions, no growth, no flipping sides.
            if cur == 0 or (x * cur) < 0:
                x = 0.0
            elif abs(x) > abs(cur):
                x = cur
        w[sym] = x

    # Too many positions: keep the largest |weight| (unanalyzed holdings always stay).
    live = [s for s, x in w.items() if abs(x) > 1e-9]
    if len(live) > limits.max_positions:
        keep = set(s for s in live if s not in analyzed)
        ranked = sorted((s for s in live if s in analyzed), key=lambda s: -abs(w[s]))
        for s in ranked:
            if len(keep) < limits.max_positions:
                keep.add(s)
        for s in live:
            if s not in keep:
                notes.append(f"{s}: dropped (max {limits.max_positions} positions)")
                w[s] = 0.0

    adjustable = [s for s in w if s in analyzed]

    def _scale(syms, factor):
        for s in syms:
            w[s] *= factor

    # Gross exposure cap: scale the analyzed positions down together.
    gross = sum(abs(x) for x in w.values())
    if gross > limits.max_gross + 1e-9:
        fixed = sum(abs(w[s]) for s in w if s not in analyzed)
        room = max(0.0, limits.max_gross - fixed)
        adj = sum(abs(w[s]) for s in adjustable)
        if adj > 0:
            _scale(adjustable, min(1.0, room / adj))
            notes.append(f"gross {gross:.0%} scaled to {limits.max_gross:.0%}")

    # Net exposure bounds: trim the side that pushes past the bound.
    net = sum(w.values())
    if net > limits.max_net + 1e-9:
        longs = [s for s in adjustable if w[s] > 0]
        tot = sum(w[s] for s in longs)
        if tot > 0:
            _scale(longs, max(0.0, (tot - (net - limits.max_net)) / tot))
            notes.append(f"net {net:+.0%} trimmed to {limits.max_net:+.0%}")
    elif net < limits.min_net - 1e-9:
        shorts = [s for s in adjustable if w[s] < 0]
        tot = -sum(w[s] for s in shorts)
        if tot > 0:
            _scale(shorts, max(0.0, (tot - (limits.min_net - net)) / tot))
            notes.append(f"net {net:+.0%} trimmed to {limits.min_net:+.0%}")

    return Clamped({s: round(x, 6) for s, x in w.items()}, notes)


def plan_orders(
    targets: dict[str, float],
    holdings: dict[str, Holding],
    prices: dict[str, float],
    equity: float,
    min_order_usd: float = 200.0,
) -> list[Order]:
    """Orders that move holdings to target weights. Risk-reducing orders come first.

    Longs are bought by dollar amount (fractional); shorts are whole shares
    (Alpaca has no fractional shorting). Crossing from long to short (or back)
    is two orders: close, then open.
    """
    reduce: list[Order] = []
    increase: list[Order] = []
    for sym, tw in sorted(targets.items()):
        h = holdings.get(sym)
        price = prices.get(sym) or (h.price if h else 0.0)
        if not price or price <= 0:
            continue
        cur_qty = h.qty if h else 0.0
        cur_val = h.market_value if h else 0.0
        target_val = tw * equity

        if cur_qty > 0 and target_val <= 0:  # close the long first
            reduce.append(Order(sym, "sell", qty=_round_qty(cur_qty), intent="reduce", note="close long"))
            cur_qty, cur_val = 0.0, 0.0
        elif cur_qty < 0 and target_val >= 0:  # cover the short first
            reduce.append(Order(sym, "buy", qty=_round_qty(-cur_qty), intent="reduce", note="cover short"))
            cur_qty, cur_val = 0.0, 0.0

        delta = target_val - cur_val
        if target_val > 0:  # long side
            if delta > 0 and delta >= min_order_usd:
                increase.append(Order(sym, "buy", notional=round(delta, 2), note="buy"))
            elif delta < 0 and -delta >= min_order_usd:
                qty = min(cur_qty, _round_qty(-delta / price))
                if qty > 0:
                    reduce.append(Order(sym, "sell", qty=qty, intent="reduce", note="trim long"))
        elif target_val < 0:  # short side, whole shares
            want = -math.floor(-target_val / price)  # negative whole shares
            diff = want - cur_qty  # negative: short more; positive: cover some
            if diff < 0 and -diff * price >= min_order_usd:
                increase.append(Order(sym, "sell", qty=float(-diff), note="short"))
            elif diff > 0 and diff * price >= min_order_usd:
                reduce.append(Order(sym, "buy", qty=float(diff), intent="reduce", note="trim short"))
    return reduce + increase


def _round_qty(q: float) -> float:
    return math.floor(abs(q) * 1e6) / 1e6


def weights_of(holdings: dict[str, Holding], equity: float) -> dict[str, float]:
    if equity <= 0:
        return {}
    return {s: h.market_value / equity for s, h in holdings.items()}


def risk_off(equity: float, last_equity: float, peak_equity: float, daily_halt_pct: float, dd_halt_pct: float) -> str:
    """A reason to only reduce risk today, or '' if trading normally."""
    if last_equity > 0 and (equity - last_equity) / last_equity <= -daily_halt_pct / 100:
        return f"day loss {(equity - last_equity) / last_equity:.1%} ≥ {daily_halt_pct:.0f}%"
    if peak_equity > 0 and (equity - peak_equity) / peak_equity <= -dd_halt_pct / 100:
        return f"drawdown {(equity - peak_equity) / peak_equity:.1%} ≥ {dd_halt_pct:.0f}%"
    return ""
