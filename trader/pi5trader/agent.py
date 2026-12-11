"""LLM steps: pick stocks, rate each with TradingAgents, propose target weights.

Every Gemini call goes through CostCallback, so the ledger (and the dashboard's
dollar figure) covers TradingAgents' own calls as well as ours.
"""

from __future__ import annotations

import json
import re
from datetime import date
from pathlib import Path
from typing import Any

from langchain_core.callbacks import BaseCallbackHandler

from .cost import Ledger
from .settings import SEED_UNIVERSE, Settings


class CostCallback(BaseCallbackHandler):
    # A failed ledger write must stop the run (LangChain otherwise only logs callback errors),
    # or the budget guard never sees what was spent.
    raise_error = True

    def __init__(self, ledger: Ledger, model: str, run: str):
        super().__init__()
        self.ledger, self.model, self.run = ledger, model, run
        self.stage, self.ticker = "", ""
        self.spent = 0.0

    def on_llm_end(self, response, **kwargs: Any) -> None:
        for gens in getattr(response, "generations", []) or []:
            for g in gens:
                msg = getattr(g, "message", None)
                um = getattr(msg, "usage_metadata", None) if msg is not None else None
                if not um:
                    continue
                cached = (um.get("input_token_details") or {}).get("cache_read", 0) or 0
                self.spent += self.ledger.add(
                    run=self.run, stage=self.stage, ticker=self.ticker, model=self.model,
                    tokens_in=um.get("input_tokens", 0), tokens_out=um.get("output_tokens", 0), cached_in=cached)


def _chat(settings: Settings, cb: CostCallback):
    from langchain_google_genai import ChatGoogleGenerativeAI

    return ChatGoogleGenerativeAI(model=settings.model, google_api_key=settings.google_key,
                                  callbacks=[cb], timeout=120, max_retries=2)


def _json_from(text: str):
    """The first JSON object/array in an LLM reply (models wrap it in prose or fences)."""
    m = re.search(r"```(?:json)?\s*(.+?)```", text, re.S)
    body = m.group(1) if m else text
    start = min([i for i in (body.find("{"), body.find("[")) if i >= 0], default=-1)
    if start < 0:
        raise ValueError("no JSON in reply")
    return json.JSONDecoder().raw_decode(body[start:])[0]


def _text(reply) -> str:
    c = getattr(reply, "content", reply)
    if isinstance(c, list):
        return "".join(p.get("text", "") if isinstance(p, dict) else str(p) for p in c)
    return str(c)


# --- 1. stock picking ------------------------------------------------------------------
def pick(settings: Settings, cb: CostCallback, held: list[str], recent: list[dict], today: date) -> list[dict]:
    cb.stage, cb.ticker = "pick", ""
    prompt = f"""You run an AI-sector equity portfolio (paper money) and choose which US-listed stocks
to research today ({today.isoformat()}). Focus on companies whose business is driven by AI:
model developers, chips and semiconductor equipment, cloud and data-center infrastructure,
and AI software. Long and short ideas are both welcome.

Starting universe (you may propose other US-listed AI-domain stocks): {", ".join(SEED_UNIVERSE)}
Current holdings (they are re-researched anyway, do not repeat them): {", ".join(held) or "none"}
Recent decisions: {json.dumps(recent[-12:])}

Pick up to {settings.max_picks} tickers with the best expected opportunity (either direction) right now.
Reply with JSON only: {{"picks": [{{"symbol": "NVDA", "reason": "one short sentence"}}]}}"""
    reply = _chat(settings, cb).invoke(prompt)
    data = _json_from(_text(reply))
    out, seen = [], set(held)
    for p in data.get("picks", []):
        sym = str(p.get("symbol", "")).upper().strip()
        if re.fullmatch(r"[A-Z]{1,5}(\.[A-Z])?", sym) and sym not in seen:
            seen.add(sym)
            out.append({"symbol": sym, "reason": str(p.get("reason", ""))[:200]})
    return out[: settings.max_picks]


# --- 2. per-stock rating (TradingAgents) ------------------------------------------------
class Analyst:
    def __init__(self, settings: Settings, cb: CostCallback):
        from tradingagents.default_config import build_default_config
        from tradingagents.graph.trading_graph import TradingAgentsGraph

        base = settings.data_dir / "tradingagents"
        cfg = build_default_config()
        cfg.update({
            "llm_provider": "google",
            "deep_think_llm": settings.model,
            "quick_think_llm": settings.model,
            "max_debate_rounds": 1,
            "max_risk_discuss_rounds": 1,
            "results_dir": str(base / "logs"),
            "data_cache_dir": str(base / "cache"),
            "memory_log_path": str(base / "memory" / "trading_memory.md"),
            "memory_log_max_entries": 500,
            "checkpoint_enabled": False,
        })
        self.cb = cb
        self.graph = TradingAgentsGraph(config=cfg, callbacks=[cb])

    def rate(self, symbol: str, day: date, cash: float, positions: list[dict]) -> dict:
        from tradingagents.portfolio import PortfolioContext, Position

        self.cb.stage, self.cb.ticker = "analyze", symbol
        before = self.cb.spent
        book = PortfolioContext(cash=cash, currency="USD", positions=[
            Position(ticker=p["symbol"], quantity=float(p["qty"]), average_price=float(p["avg_entry_price"]))
            for p in positions])
        state, signal = self.graph.propagate(symbol, day.isoformat(), portfolio=book)
        decision = str(state.get("final_trade_decision", ""))
        return {"symbol": symbol, "signal": str(signal), "summary": _summary(decision),
                "usd": round(self.cb.spent - before, 4), "reports": reports_of(state)}


# What each TradingAgents stage said, for the Agent log page (saved per run, ~50 KB per stock).
REPORT_FIELDS = (
    ("market", ("market_report",)),
    ("sentiment", ("sentiment_report",)),
    ("news", ("news_report",)),
    ("fundamentals", ("fundamentals_report",)),
    ("bull", ("investment_debate_state", "bull_history")),
    ("bear", ("investment_debate_state", "bear_history")),
    ("research_manager", ("investment_plan",)),
    ("trader", ("trader_investment_plan",)),
    ("risk_aggressive", ("risk_debate_state", "aggressive_history")),
    ("risk_conservative", ("risk_debate_state", "conservative_history")),
    ("risk_neutral", ("risk_debate_state", "neutral_history")),
    ("final_decision", ("final_trade_decision",)),
)


def reports_of(state) -> dict[str, str]:
    out = {}
    for name, path in REPORT_FIELDS:
        v = state
        for k in path:
            v = v.get(k) if isinstance(v, dict) else None
        if v:
            out[name] = str(v)
    return out


def _summary(decision: str, limit: int = 400) -> str:
    text = re.sub(r"[#*_`>]+", "", decision)
    text = re.sub(r"\s+", " ", text).strip()
    return text[:limit] + ("…" if len(text) > limit else "")


# --- 3. portfolio manager ---------------------------------------------------------------
def propose_weights(settings: Settings, cb: CostCallback, ratings: list[dict], account: dict,
                    weights_now: dict[str, float], shortable: set[str], risk_note: str) -> dict:
    cb.stage, cb.ticker = "allocate", ""
    prompt = f"""You are the portfolio manager of an AI-sector paper-trading account.
Equity ${float(account["equity"]):,.0f}, cash ${float(account["cash"]):,.0f}.
Current weights (fraction of equity, negative = short): {json.dumps({k: round(v, 4) for k, v in weights_now.items()})}
Research team ratings today (Buy/Overweight/Hold/Underweight/Sell) with their reasoning:
{json.dumps([{k: r[k] for k in ("symbol", "signal", "summary")} for r in ratings], indent=1)}

Hard limits (enforced after you answer): |weight| <= {settings.max_position_pct / 100:.2f} per stock,
gross exposure <= {settings.max_gross_pct / 100:.2f}, net exposure between {settings.min_net_pct / 100:.2f} and
{settings.max_net_pct / 100:.2f}, at most {settings.max_positions} positions,
shorts {"allowed only for: " + ", ".join(sorted(shortable)) if settings.allow_shorts else "not allowed"}.
{("RISK-OFF today (" + risk_note + "): only reduce or close positions.") if risk_note else ""}

Set a target weight for every rated stock (0 = no position). Keep turnover sensible: only change a
position when the research gives a reason to. Reply with JSON only:
{{"targets": {{"NVDA": 0.15}}, "reasons": {{"NVDA": "one short sentence"}}}}"""
    reply = _chat(settings, cb).invoke(prompt)
    data = _json_from(_text(reply))
    targets = {str(k).upper(): float(v) for k, v in (data.get("targets") or {}).items()}
    reasons = {str(k).upper(): str(v)[:200] for k, v in (data.get("reasons") or {}).items()}
    return {"targets": targets, "reasons": reasons}


def memory_path(settings: Settings) -> Path:
    return settings.data_dir / "tradingagents" / "memory" / "trading_memory.md"
