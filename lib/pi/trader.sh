# shellcheck shell=bash
# Pi: `pi5 trader`: the AI-sector paper-trading agent (ENABLE_TRADER; code in trader/).
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

TRADER_STATUS_URL=http://127.0.0.1:9102/status.json

trader_status_json() { curl -fsS -m 5 "$TRADER_STATUS_URL" 2>/dev/null; }

cmd_trader() {
  local sub=${1:-status}
  shift || true
  is_yes "$ENABLE_TRADER" || die "the trading agent is off: set ENABLE_TRADER=yes in pi5.local.conf, then: pi5 setup stack"
  case "$sub" in
  status)
    local j
    j=$(trader_status_json) || die "trader not answering on $TRADER_STATUS_URL: pi5 logs trader"
    jq -r '
      "Health   \(.health.level // "?")\(if .health.live.running then "  (running \(.health.live.running.id) since \(.health.live.running.since))" else "" end)",
      "Account  equity $\(.account.equity)  today \(.account.day_pl_pct)%  since \(.account.start_date // "start") \(.account.total_pl_pct)% (SPY \(.account.spy_pct // "?")%)",
      "Gemini   $\(.cost.month_usd) of $\(.cost.budget_usd) this month, $\(.cost.total_usd) total\(if .cost.halted then "  BUDGET REACHED" else "" end)",
      "Next     \(.schedule.next_kind // "-") run at \(.schedule.next_run // "-")\(if .health.paused then "  (PAUSED)" else "" end)",
      "",
      "Positions:", ((.positions // [])[] | "  \(.symbol)\t\(.side)\t\(.qty)\t$\(.market_value)\t\(.unrealized_pl_pct)%"),
      "",
      "Last run: \(.runs[0].id // "none") \(.runs[0].status // "")\(if (.runs[0].warning_count // 0) > 0 then ", \(.runs[0].warning_count) log warnings" else "" end)",
      (.runs[0].decisions // [] | .[] | "  \(.symbol)\t\(.signal)\t\(.action)\t-> \(.target)\t\(.reason)"),
      (.runs[0].warnings // [] | .[] | "  \(.count)x \(.level)\t\(.msg)"),
      "",
      ((.health.errors // .health.problems // [])[] | "ERROR    \(.)"),
      ((.health.warnings // [])[] | "WARN     \(.)")' <<<"$j"
    ;;
  run-now)
    docker exec -u 1000:1000 trader python -m pi5trader run-now "$@"
    info "following the log until the run finishes (Ctrl-C stops watching, not the run)"
    timeout 3600 docker logs -f --since 1s trader 2>&1 | sed -u '/RUN DONE/q' || true
    ;;
  pause)
    touch "$PI5_DIR/data/trader/PAUSE"
    ok "paused: runs still analyse, but no orders are sent (pi5 trader resume)"
    ;;
  resume)
    rm -f "$PI5_DIR/data/trader/PAUSE"
    ok "resumed: orders will be sent"
    ;;
  logs) compose logs --tail 200 "$@" trader ;;
  *) die "usage: pi5 trader status|run-now [--dry-run] [--max-tickers N] [--kind open|close]|pause|resume|logs [-f]" ;;
  esac
}

check_trader() {
  is_yes "$ENABLE_TRADER" || return 0
  local j
  if ! j=$(trader_status_json); then
    report FAIL trader "status not answering on $TRADER_STATUS_URL" "pi5 logs trader"
    return 0
  fi
  if [[ "$(jq -r '.paper' <<<"$j")" != true ]]; then
    report FAIL trader "not confirmed as a paper account" "pi5 logs trader"
  elif [[ "$(jq -r '.health.level // empty' <<<"$j")" == error ]]; then
    report FAIL trader "$(jq -r '.health.errors | join("; ")' <<<"$j")" "pi5 trader status ; pi5 trader logs"
  elif [[ "$(jq -r '.health.ok' <<<"$j")" == true ]]; then
    report PASS trader "$(jq -r '"equity $\(.account.equity), Gemini $\(.cost.month_usd)/$\(.cost.budget_usd) this month, next \(.schedule.next_kind // "-") run \(.schedule.next_run // "-")"' <<<"$j")"
  else
    report WARN trader "$(jq -r '.health.problems | join("; ")' <<<"$j")" "pi5 trader status ; pi5 logs trader"
  fi
}
