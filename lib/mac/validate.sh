# shellcheck shell=bash
# Mac: `pi5 validate`, end-to-end acceptance tests. bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# ---------------------------------------------------------------------------
# Final validation (also: ./pi5 validate)
# ---------------------------------------------------------------------------
VAL_REPORT=""

val() { # val <PASS|FAIL|SKIP> <check> <detail>
  VAL_REPORT="$VAL_REPORT| $1 | $2 | $3 |"$'\n'
  case "$1" in
  PASS) ok "$2: $3" ;;
  FAIL) warn "$2: $3" ;;
  *) info "skipped: $2 ($3)" ;;
  esac
}

# val_ask <check> <question> : record the user's own observation.
val_ask() {
  local a
  if [[ -n "${PI5_YES:-}" ]]; then
    val SKIP "$1" "needs you to check by hand"
    return
  fi
  a=$(ui_choose "$2" "Yes" "No" "Skip for now")
  case "$a" in
  Yes) val PASS "$1" "confirmed by you" ;;
  No) val FAIL "$1" "not working" ;;
  *) val SKIP "$1" "not tested" ;;
  esac
}

cmd_validate() {
  local host before f fails report
  host=$(public_host)
  VAL_REPORT=""
  ui_title "Final validation" "Proves the whole setup end to end. Each test asks before it runs."

  if remote doctor --quiet >/dev/null 2>&1; then val PASS "doctor" "0 failing checks"; else
    val FAIL "doctor" "run ./pi5 doctor for details"
  fi

  ui_md <<EOF
**Exposure test.** From a machine **outside** your home network (a cloud VM, or a phone
app like *Network Analyzer* on cellular) run:

    nmap -Pn -p 22,53,443,8080,${SSH_PORT} ${host:-<your DuckDNS name>}

Only **${XRAY_PORT}** should be open.
EOF
  val_ask "exposure" "Was only port ${XRAY_PORT} open from outside?"
  val_ask "tunnel" "On cellular through the tunnel, did ifconfig.me show your home IP with ads gone?"

  if ui_confirm "Reboot test: reboot the Pi and check it recovers (~1 min)?"; then
    if reboot_and_wait && remote doctor --quiet >/dev/null 2>&1; then val PASS "reboot" "came back healthy"; else
      val FAIL "reboot" "not healthy after reboot: ./pi5 doctor"
    fi
  else val SKIP "reboot" "declined"; fi

  if [[ -z "${HEALTHCHECK_URL:-}" ]]; then
    val SKIP "alerting" "HEALTHCHECK_URL not set"
  elif ui_confirm "Alert test: stop Pi-hole for a moment and send a heartbeat?"; then
    remote_raw "sudo docker stop pihole" >/dev/null 2>&1 || true
    remote heartbeat >/dev/null 2>&1 || true
    if remote_raw "grep -q FAIL /var/lib/pi5/heartbeat" 2>/dev/null; then
      val PASS "alert-sent" "failure reported to Healthchecks.io"
    else
      val FAIL "alert-sent" "heartbeat did not report the failure"
    fi
    remote up >/dev/null 2>&1 || true
    sleep 10
    remote heartbeat >/dev/null 2>&1 || true
    val_ask "alert-received" "Did Healthchecks.io show the failure (and then recover)?"
  else val SKIP "alerting" "declined"; fi

  if ui_confirm "Watchdog test: crash the kernel on purpose; the Pi should reboot itself?" no; then
    remote_raw "sudo nohup sh -c 'sleep 2; echo c > /proc/sysrq-trigger' >/dev/null 2>&1 &" || true
    ssh "${SSH_OPTS[@]}" -O exit "$(ssh_target)" >/dev/null 2>&1 || true
    sleep 30
    if spin_wait_ssh pi5 240; then val PASS "watchdog" "rebooted itself after a kernel crash"; else
      val FAIL "watchdog" "did not come back: power-cycle it, then ./pi5 doctor"
    fi
  else val SKIP "watchdog" "declined (optional)"; fi

  before=$(find "$PI5_DIR/backups" -name 'pi5-backup-*.tar.gz' 2>/dev/null | wc -l | tr -d ' ')
  remote_fetch backup >/dev/null 2>&1 || true
  if [[ "$(find "$PI5_DIR/backups" -name 'pi5-backup-*.tar.gz' 2>/dev/null | wc -l | tr -d ' ')" -gt "${before:-0}" ]]; then
    f=$(find "$PI5_DIR/backups" -name 'pi5-backup-*.tar.gz' 2>/dev/null | sort | tail -1)
    val PASS "backup" "saved $(basename "$f") (keep it safe: it holds your secrets)"
  else
    val FAIL "backup" "./pi5 backup did not produce a file"
  fi

  if ui_confirm "Speed test: measure upload speed (the tunnel's top speed)?"; then
    remote bench || true
    val PASS "bench" "see the upload figure above"
  else val SKIP "bench" "declined"; fi

  fails=$(grep -c '^| FAIL' <<<"$VAL_REPORT" || true)
  report="$HOME/.config/pi5/validation-$(date +%Y%m%d-%H%M%S).md"
  mkdir -p "$(dirname "$report")"
  {
    printf '# pi5HomeServer validation, %s\n\n| Result | Check | Detail |\n| --- | --- | --- |\n' "$(date '+%F %T')"
    printf '%s' "$VAL_REPORT"
  } >"$report"
  ui_md <"$report"
  info "report saved: $report"
  [[ "$fails" -eq 0 ]]
}
