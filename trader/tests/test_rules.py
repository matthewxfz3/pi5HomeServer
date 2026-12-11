"""Unit tests for the parts that decide money and schedule: no network, stdlib only.

Run: python3 -m unittest discover -s trader/tests -t trader
"""

import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from pi5trader import portfolio as pf
from pi5trader.cost import Ledger, run_allowance, usd
from pi5trader.schedule import NY, due, next_slot, runs_left_in_month, slots

PRICES = {"models": {"gemini-3.5-flash-lite": {"input": 0.30, "output": 2.50}}}
LIM = pf.Limits(max_position=0.20, max_gross=1.50, max_net=1.00, min_net=-0.50, max_positions=10, allow_shorts=True)


class Clamp(unittest.TestCase):
    def test_caps_each_position(self):
        c = pf.clamp_targets({"NVDA": 0.5, "AMD": -0.4}, {}, {"NVDA", "AMD"}, {"AMD"}, LIM)
        self.assertEqual(c.weights["NVDA"], 0.20)
        self.assertEqual(c.weights["AMD"], -0.20)

    def test_short_needs_permission_and_borrow(self):
        c = pf.clamp_targets({"NVDA": -0.1}, {}, {"NVDA"}, set(), LIM)
        self.assertEqual(c.weights["NVDA"], 0.0)
        no_shorts = pf.Limits(allow_shorts=False)
        c = pf.clamp_targets({"AMD": -0.1}, {}, {"AMD"}, {"AMD"}, no_shorts)
        self.assertEqual(c.weights["AMD"], 0.0)

    def test_unanalyzed_holdings_keep_their_weight(self):
        c = pf.clamp_targets({"NVDA": 0.1}, {"MSFT": 0.15}, {"NVDA"}, set(), LIM)
        self.assertEqual(c.weights["MSFT"], 0.15)

    def test_gross_and_net_limits(self):
        syms = [f"S{i}" for i in range(10)]
        c = pf.clamp_targets({s: 0.2 for s in syms}, {}, set(syms), set(), LIM)
        self.assertLessEqual(sum(abs(w) for w in c.weights.values()), 1.0 + 1e-6)  # net cap binds first
        shorts = {s: -0.2 for s in syms}
        c = pf.clamp_targets(shorts, {}, set(syms), set(syms), LIM)
        self.assertGreaterEqual(sum(c.weights.values()), -0.5 - 1e-6)

    def test_max_positions(self):
        syms = [f"S{i}" for i in range(12)]
        c = pf.clamp_targets({s: 0.05 + i / 1000 for i, s in enumerate(syms)}, {}, set(syms), set(), LIM)
        self.assertEqual(sum(1 for w in c.weights.values() if w), 10)
        self.assertEqual(c.weights["S0"], 0.0)  # smallest dropped

    def test_risk_off_only_shrinks(self):
        cur = {"NVDA": 0.10, "AMD": -0.10}
        c = pf.clamp_targets({"NVDA": 0.2, "AMD": 0.1, "META": 0.1}, cur, {"NVDA", "AMD", "META"}, {"AMD"}, LIM,
                             risk_off=True)
        self.assertEqual(c.weights["NVDA"], 0.10)  # no growth
        self.assertEqual(c.weights["AMD"], 0.0)  # no flip, only close
        self.assertEqual(c.weights["META"], 0.0)  # no new positions

    def test_fallback_weights(self):
        w = pf.fallback_weights({"A": "Buy", "B": "Hold", "C": "Sell"}, {"B": 0.07}, LIM)
        self.assertEqual(w, {"A": 0.20, "B": 0.07, "C": -0.10})


class Orders(unittest.TestCase):
    def H(self, sym, qty, price):
        return pf.Holding(sym, qty, price, qty * price)

    def test_buy_is_notional_and_small_changes_skipped(self):
        o = pf.plan_orders({"NVDA": 0.10, "AMD": 0.001}, {}, {"NVDA": 100.0, "AMD": 50.0}, 100_000)
        self.assertEqual([x.as_dict() for x in o], [
            {"symbol": "NVDA", "side": "buy", "intent": "increase", "note": "buy", "notional": 10000.0}])

    def test_short_is_whole_shares(self):
        o = pf.plan_orders({"AMD": -0.10}, {}, {"AMD": 333.0}, 100_000)
        self.assertEqual((o[0].side, o[0].qty), ("sell", 30.0))  # floor(10000/333)

    def test_flip_long_to_short_closes_first(self):
        o = pf.plan_orders({"META": -0.05}, {"META": self.H("META", 10.5, 500.0)}, {"META": 500.0}, 100_000)
        self.assertEqual([(x.side, x.qty, x.intent) for x in o], [("sell", 10.5, "reduce"), ("sell", 10.0, "increase")])

    def test_cover_short_then_buy(self):
        o = pf.plan_orders({"AMD": 0.05}, {"AMD": self.H("AMD", -20, 100.0)}, {"AMD": 100.0}, 100_000)
        self.assertEqual([(x.side, x.qty, x.notional) for x in o], [("buy", 20.0, None), ("buy", None, 5000.0)])

    def test_reductions_come_first(self):
        hold = {"MSFT": self.H("MSFT", 40, 500.0)}
        o = pf.plan_orders({"MSFT": 0.0, "NVDA": 0.1}, hold, {"MSFT": 500.0, "NVDA": 100.0}, 100_000)
        self.assertEqual([x.intent for x in o], ["reduce", "increase"])

    def test_trim_long_never_sells_more_than_held(self):
        o = pf.plan_orders({"NVDA": 0.01}, {"NVDA": self.H("NVDA", 5, 1000.0)}, {"NVDA": 1000.0}, 100_000)
        self.assertEqual((o[0].side, o[0].qty), ("sell", 4.0))

    def test_risk_off_reason(self):
        self.assertIn("day loss", pf.risk_off(94_000, 100_000, 100_000, 5, 15))
        self.assertIn("drawdown", pf.risk_off(84_000, 84_500, 100_000, 5, 15))
        self.assertEqual(pf.risk_off(99_000, 100_000, 101_000, 5, 15), "")


# Alpaca calendar entries are New York local times; 2026-11-27 is a half day.
CAL = [{"date": "2026-11-25", "open": "09:30", "close": "16:00"},
       {"date": "2026-11-27", "open": "09:30", "close": "13:00"},
       {"date": "2026-11-30", "open": "09:30", "close": "16:00"}]


def ny(y, m, d, hh, mm):
    return datetime(y, m, d, hh, mm, tzinfo=NY)


class Schedule(unittest.TestCase):
    def test_slots_follow_open_and_half_day_close(self):
        s = slots(CAL, 30)
        self.assertEqual([(x.run_id, x.at.strftime("%H:%M")) for x in s[2:4]],
                         [("2026-11-27-open", "10:00"), ("2026-11-27-close", "12:30")])

    def test_due_and_not_twice(self):
        self.assertIsNone(due(CAL, 30, ny(2026, 11, 25, 9, 45), set()))
        self.assertEqual(due(CAL, 30, ny(2026, 11, 25, 10, 1), set()).run_id, "2026-11-25-open")
        self.assertIsNone(due(CAL, 30, ny(2026, 11, 25, 10, 1), {"2026-11-25-open"}))

    def test_missed_open_is_skipped_for_close(self):
        slot = due(CAL, 30, ny(2026, 11, 25, 15, 40), set())
        self.assertEqual(slot.run_id, "2026-11-25-close")

    def test_nothing_due_after_close_or_on_holiday(self):
        self.assertIsNone(due(CAL, 30, ny(2026, 11, 25, 15, 58), set()))
        self.assertIsNone(due(CAL, 30, ny(2026, 11, 26, 12, 0), set()))  # Thanksgiving: not in calendar

    def test_next_slot_and_runs_left(self):
        nxt = next_slot(CAL, 30, ny(2026, 11, 26, 12, 0), set())
        self.assertEqual(nxt.run_id, "2026-11-27-open")
        self.assertEqual(runs_left_in_month(CAL, 30, ny(2026, 11, 26, 12, 0), set()), 4)


class Cost(unittest.TestCase):
    def test_price_math(self):
        self.assertAlmostEqual(usd("gemini-3.5-flash-lite", 1_000_000, 100_000, PRICES), 0.30 + 0.25)
        self.assertAlmostEqual(usd("gemini-3.5-flash-lite-preview-09", 1_000_000, 0, PRICES), 0.30)
        self.assertIsNone(usd("unknown-model", 10, 10, PRICES))

    def test_ledger_summary_and_budget(self):
        with tempfile.TemporaryDirectory() as d:
            led = Ledger(Path(d) / "usage.jsonl", PRICES)
            t = datetime(2026, 12, 10, 15, 0, tzinfo=timezone.utc)
            led.add(run="r1", stage="analyze", ticker="NVDA", model="gemini-3.5-flash-lite",
                    tokens_in=2_000_000, tokens_out=200_000, now=t)  # $1.10
            led.add(run="r0", stage="pick", model="gemini-3.5-flash-lite", tokens_in=1_000_000, tokens_out=0,
                    now=datetime(2026, 11, 30, tzinfo=timezone.utc))  # last month: $0.30
            s = led.summary(t, budget=1.0)
            self.assertAlmostEqual(s["month_usd"], 1.10)
            self.assertAlmostEqual(s["total_usd"], 1.40)
            self.assertTrue(s["halted"])
            self.assertAlmostEqual(led.per_ticker_estimate(), 1.10)
            json.loads((Path(d) / "usage.jsonl").read_text().splitlines()[0])

    def test_run_allowance(self):
        self.assertAlmostEqual(run_allowance(50, 10, 40), 1.0)
        self.assertEqual(run_allowance(50, 60, 10), 0.0)


if __name__ == "__main__":
    unittest.main()


try:  # runner imports the broker, which needs requests (present in the image, maybe not in CI's python)
    import requests  # noqa: F401
    HAVE_REQUESTS = True
except ImportError:
    HAVE_REQUESTS = False


@unittest.skipUnless(HAVE_REQUESTS, "requests not installed")
class RunSafety(unittest.TestCase):
    """A scheduled slot gets exactly one attempt, and nothing paid runs when records can't be written."""

    def setUp(self):
        import os
        if os.geteuid() == 0:
            self.skipTest("root ignores file permissions")

    def test_unwritable_data_fails_before_paid_calls_and_claims_the_slot(self):
        import os
        from pi5trader.runner import State, run
        from pi5trader.settings import Settings
        with tempfile.TemporaryDirectory() as d:
            data = Path(d)
            (data / "runs").mkdir()
            ledger = data / "usage.jsonl"
            ledger.write_text("")
            os.chmod(ledger, 0o444)  # like a root-owned ledger
            now = datetime(2026, 12, 11, 15, 0, tzinfo=timezone.utc)
            rec = run(Settings(alpaca_key="k", alpaca_secret="s", google_key="g", data_dir=data), "open", now=now)
            self.assertEqual(rec["status"], "error")
            self.assertIn("not writable", rec["error"])
            self.assertNotIn("account_before", rec)  # failed before touching the broker or Gemini
            self.assertIn("2026-12-11-open", State(data / "state.json").done)

    def test_cost_callback_errors_abort_the_run(self):
        try:
            from pi5trader.agent import CostCallback
        except ImportError:
            self.skipTest("langchain not installed")
        self.assertTrue(CostCallback.raise_error)


class Health(unittest.TestCase):
    """What turns the dashboard red: scheduler errors, failed / missed / stuck runs, a stalled loop."""

    COST = {"halted": False, "unpriced_calls": 0}

    def assess(self, **kw):
        from pi5trader.health import assess
        args = {"now": ny(2026, 11, 25, 12, 0), "live": {}, "runs": [], "missed": [], "cost": self.COST,
                "paused": False, "budget_usd": 50}
        return assess(**(args | kw))

    def test_ok(self):
        h = self.assess()
        self.assertEqual((h["level"], h["summary"], h["ok"]), ("ok", "ok", True))

    def test_scheduler_error_with_streak(self):
        h = self.assess(live={"error": "PermissionError: x", "error_count": 29, "error_since": "t0"})
        self.assertEqual(h["level"], "error")
        self.assertIn("29x since t0", h["errors"][0])

    def test_last_real_run_failed_but_dry_runs_ignored(self):
        runs = [{"id": "d", "dry_run": True, "status": "error"}, {"id": "o", "status": "error", "error": "boom"}]
        self.assertIn("last run o failed: boom", self.assess(runs=runs)["errors"])
        self.assertEqual(self.assess(runs=[{"id": "o", "status": "ok"}])["level"], "ok")

    def test_missed_slot(self):
        from pi5trader.health import missed_slots
        done = set()
        self.assertEqual(missed_slots(CAL, 30, ny(2026, 11, 25, 10, 10), done), [])  # 10:00 + 20 min grace
        self.assertEqual(missed_slots(CAL, 30, ny(2026, 11, 25, 10, 25), done), ["2026-11-25-open"])
        self.assertEqual(missed_slots(CAL, 30, ny(2026, 11, 25, 10, 25), {"2026-11-25-open"}), [])
        self.assertEqual(missed_slots(CAL, 30, ny(2026, 11, 25, 10, 25), done, "2026-11-25-open"), [])
        self.assertEqual(missed_slots(CAL, 30, ny(2026, 11, 27, 8, 0), done), [])  # yesterday's don't count

    def test_stuck_run_and_stalled_loop(self):
        now = ny(2026, 11, 25, 12, 0)
        h = self.assess(live={"running": {"id": "x-open", "since": ny(2026, 11, 25, 11, 0).isoformat()}})
        self.assertIn("stuck", h["errors"][0])
        h = self.assess(live={"running": {"id": "x-open", "since": ny(2026, 11, 25, 11, 55).isoformat()}})
        self.assertEqual((h["level"], h["summary"]), ("ok", "running x-open"))
        h = self.assess(live={"heartbeat": ny(2026, 11, 25, 11, 30).isoformat()}, now=now)
        self.assertIn("stalled", h["errors"][0])

    def test_warnings_only(self):
        h = self.assess(paused=True, cost={"halted": True, "unpriced_calls": 3})
        self.assertEqual(h["level"], "warn")
        self.assertEqual(len(h["warnings"]), 3)
        self.assertFalse(h["ok"])
        self.assertLessEqual(len(h["summary"]), 60)

    def test_warning_log_folds_numbers_and_ranks_errors_first(self):
        import logging
        from pi5trader.health import WarningLog
        w = WarningLog()
        lg = logging.getLogger("test.health")
        lg.propagate = False
        lg.addHandler(w)
        for i in range(5):
            lg.warning("Kept the cached CIK%010d.json; tmp %s", i, "ab12cd34ef56ab78")
        lg.error("run failed")
        lg.info("ignored")
        lg.removeHandler(w)
        self.assertEqual(w.total, 6)
        top = w.top()
        self.assertEqual((top[0]["level"], top[0]["count"]), ("ERROR", 1))
        self.assertEqual(top[1]["count"], 5)

    def test_healthcheck_verdict(self):
        from pi5trader.healthcheck import verdict
        now = ny(2026, 11, 25, 12, 0)
        fresh = ny(2026, 11, 25, 11, 59).isoformat()
        self.assertEqual(verdict({"health": {"level": "ok"}, "health_updated": fresh}, now), "")
        self.assertEqual(verdict({"health": {"level": "warn"}, "health_updated": fresh}, now), "")
        self.assertIn("boom", verdict({"health": {"level": "error", "errors": ["boom"]}}, now))
        old = ny(2026, 11, 25, 11, 0).isoformat()
        self.assertIn("stalled", verdict({"health": {"level": "ok"}, "health_updated": old}, now))
        running = {"level": "ok", "live": {"running": {"id": "r", "since": ny(2026, 11, 25, 11, 50).isoformat()}}}
        self.assertEqual(verdict({"health": running, "health_updated": old}, now), "")


class DebugLog(unittest.TestCase):
    """log.json for the Agent log tab: run detail, usage per stage/stock, and the decision scorecard."""

    def test_verdicts(self):
        from pi5trader.debuglog import verdict
        self.assertEqual(verdict("Buy", 3.0), "right")
        self.assertEqual(verdict("Overweight", -1.0), "wrong")
        self.assertEqual(verdict("Underweight", -0.5), "right")
        self.assertEqual(verdict("Hold", 1.5), "right")
        self.assertEqual(verdict("Hold", -4.0), "wrong")
        self.assertIsNone(verdict("REVIEW", 2.0))
        self.assertIsNone(verdict("Buy", None))

    def test_scorecard_skips_dry_runs_old_runs_and_unpriced(self):
        from pi5trader.debuglog import scorecard
        now = datetime(2026, 12, 20, 15, 0, tzinfo=timezone.utc)
        recs = [
            {"id": "a", "started": "2026-12-11T15:00:00+00:00", "decisions": [
                {"symbol": "NVDA", "signal": "Buy", "price": 100.0},
                {"symbol": "MU", "signal": "Hold", "price": 50.0},
                {"symbol": "AMD", "signal": "Buy"}]},  # no price recorded
            {"id": "d", "dry_run": True, "started": "2026-12-11T15:00:00+00:00",
             "decisions": [{"symbol": "NVDA", "signal": "Sell", "price": 100.0}]},
            {"id": "old", "started": "2026-10-01T15:00:00+00:00",
             "decisions": [{"symbol": "NVDA", "signal": "Sell", "price": 100.0}]},
        ]
        sc = scorecard(recs, {"NVDA": 110.0, "MU": 60.0, "AMD": 1.0}, now)
        self.assertEqual([r["symbol"] for r in sc["rows"]], ["NVDA", "MU", "AMD"])
        self.assertEqual(sc["rows"][0]["ret_pct"], 10.0)
        self.assertEqual(sc["rows"][1]["verdict"], "wrong")  # Hold, but moved 20%
        self.assertEqual(sc["unpriced"], 1)
        self.assertEqual(sc["hit_pct"], 50.0)
        self.assertEqual(sc["by_signal"]["Buy"], {"n": 1, "hit_pct": 100.0, "avg_ret_pct": 10.0})

    def test_build_log_newest_first_with_usage_details_and_trimmed_reports(self):
        import os
        from pi5trader import debuglog
        with tempfile.TemporaryDirectory() as d:
            data = Path(d)
            runs = data / "runs"
            runs.mkdir()
            for i, rid in enumerate(["2026-12-11-open", "2026-12-11-close"]):  # close sorts first by name
                f = runs / f"{rid}.json"
                f.write_text(json.dumps({"id": rid, "started": "2026-12-11T15:00:00+00:00",
                                         "decisions": [{"symbol": "NVDA", "signal": "Buy", "price": 100.0}]}))
                os.utime(f, (1000 + i, 1000 + i))
            (runs / "2026-12-11-close").mkdir()
            (runs / "2026-12-11-close" / "NVDA.json").write_text(json.dumps({"market": "x" * 9000, "bull": "up"}))
            (runs / "2026-12-11-close" / "log.txt").write_text("line1\nline2\n")
            (data / "usage.jsonl").write_text("\n".join(json.dumps(r) for r in [
                {"run": "2026-12-11-close", "stage": "analyze", "ticker": "NVDA", "in": 10, "out": 5, "usd": 0.01},
                {"run": "2026-12-11-close", "stage": "allocate", "ticker": "", "in": 3, "out": 1, "usd": 0.002},
                {"run": "other", "stage": "analyze", "ticker": "AMD", "usd": 9}]) + "\nnot json\n")
            doc = debuglog.build_log(data, lambda syms: {"NVDA": 105.0}, recent_lines=["a", "b"])
        r0 = doc["runs"][0]
        self.assertEqual(r0["id"], "2026-12-11-close")
        self.assertEqual(r0["usage"]["calls"], 2)
        self.assertEqual(r0["usage"]["by_stage"]["allocate"]["usd"], 0.002)
        self.assertEqual(list(r0["usage"]["by_ticker"]), ["NVDA"])
        self.assertTrue(r0["reports"]["NVDA"]["market"].endswith("(trimmed)"))
        self.assertEqual(r0["log"], ["line1", "line2"])
        self.assertEqual(doc["scorecard"]["rows"][0]["ret_pct"], 5.0)
        self.assertEqual(doc["recent_log"], ["a", "b"])

    def test_reports_of_picks_each_stage(self):
        try:
            from pi5trader.agent import reports_of
        except ImportError:
            self.skipTest("langchain not installed")
        rep = reports_of({"market_report": "m", "investment_debate_state": {"bull_history": "b"},
                          "final_trade_decision": "f", "news_report": ""})
        self.assertEqual(rep, {"market": "m", "bull": "b", "final_decision": "f"})
