"""Settings from the environment (set by compose.yml from pi5.conf / pi5.local.conf)."""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path

# Paper endpoint only. There is deliberately no setting for the live endpoint.
ALPACA_PAPER_URL = "https://paper-api.alpaca.markets"
ALPACA_DATA_URL = "https://data.alpaca.markets"

# Starting universe for the stock picker (it may propose others in the AI domain).
SEED_UNIVERSE = (
    "NVDA MSFT GOOGL META AMZN ANT AMD AVGO TSM PLTR ORCL ARM MU ASML CRM NOW SNOW SMCI"
).split()


def _yes(name: str, default: str) -> bool:
    return os.environ.get(name, default).strip().lower() in ("yes", "true", "1", "on")


def _num(name: str, default: float) -> float:
    raw = os.environ.get(name, "")
    return float(raw) if raw.strip() else float(default)


@dataclass
class Settings:
    alpaca_key: str = ""
    alpaca_secret: str = ""
    google_key: str = ""
    model: str = "gemini-3.5-flash-lite"
    max_picks: int = 5
    budget_usd: float = 50.0
    max_position_pct: float = 20.0
    max_gross_pct: float = 150.0
    max_net_pct: float = 100.0
    min_net_pct: float = -50.0
    max_positions: int = 10
    allow_shorts: bool = True
    pause: bool = False
    run_offset_min: int = 30
    min_order_usd: float = 200.0
    daily_loss_halt_pct: float = 5.0
    drawdown_halt_pct: float = 15.0
    status_port: int = 9102
    data_dir: Path = field(default_factory=lambda: Path("/data"))

    @classmethod
    def from_env(cls) -> "Settings":
        return cls(
            alpaca_key=os.environ.get("ALPACA_API_KEY", ""),
            alpaca_secret=os.environ.get("ALPACA_SECRET_KEY", ""),
            google_key=os.environ.get("GOOGLE_API_KEY", ""),
            model=os.environ.get("GEMINI_MODEL", "") or "gemini-3.5-flash-lite",
            max_picks=int(_num("TRADER_MAX_PICKS", 5)),
            budget_usd=_num("TRADER_BUDGET_USD", 50),
            max_position_pct=_num("TRADER_MAX_POSITION_PCT", 20),
            max_gross_pct=_num("TRADER_MAX_GROSS_PCT", 150),
            allow_shorts=_yes("TRADER_ALLOW_SHORTS", "yes"),
            pause=_yes("TRADER_PAUSE", "no"),
            run_offset_min=int(_num("TRADER_RUN_OFFSET_MIN", 30)),
            status_port=int(_num("TRADER_STATUS_PORT", 9102)),
            data_dir=Path(os.environ.get("TRADER_DATA", "/data")),
        )

    # Runtime pause: `pi5 trader pause` creates this file; analysis continues, orders are not sent.
    @property
    def pause_file(self) -> Path:
        return self.data_dir / "PAUSE"

    @property
    def paused(self) -> bool:
        return self.pause or self.pause_file.exists()

    def missing(self) -> list[str]:
        out = []
        if not self.alpaca_key:
            out.append("ALPACA_API_KEY")
        if not self.alpaca_secret:
            out.append("ALPACA_API_SECRET")
        if not self.google_key:
            out.append("GEMINI_KEY")
        return out
