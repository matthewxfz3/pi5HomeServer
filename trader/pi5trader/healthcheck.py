"""Docker HEALTHCHECK: unhealthy when the agent reports an error, or its scheduler stopped updating.

Homepage's container dot, the dashboard's container list and `pi5 doctor` all read Docker's health,
so an agent that is up but not trading shows red there, not just in its own panel.
"""

from __future__ import annotations

import json
import sys
import urllib.request
from datetime import datetime, timezone

from .health import STALE_AFTER, STUCK_AFTER


def verdict(doc: dict, now: datetime) -> str:
    """'' when healthy, else the reason."""
    h = doc.get("health") or {}
    live = h.get("live") or {}
    if h.get("level") == "error":
        return "; ".join(h.get("errors") or ["error"])
    running = live.get("running")
    if running:
        if now - datetime.fromisoformat(running["since"]) > STUCK_AFTER:
            return f"run {running['id']} stuck"
        return ""
    stamp = doc.get("health_updated") or doc.get("updated")
    if stamp and now - datetime.fromisoformat(stamp) > STALE_AFTER:
        return f"scheduler stalled: status not updated since {stamp}"
    return ""


def main() -> int:
    try:
        with urllib.request.urlopen("http://127.0.0.1:9102/status.json", timeout=4) as r:
            doc = json.load(r)
    except Exception as exc:
        print(f"status not answering: {exc}")
        return 1
    why = verdict(doc, datetime.now(timezone.utc))
    print(why or "ok")
    return 1 if why else 0


if __name__ == "__main__":
    sys.exit(main())
