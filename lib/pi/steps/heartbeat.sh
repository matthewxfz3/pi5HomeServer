# shellcheck shell=bash
# Pi: setup step "heartbeat": step_heartbeat (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_heartbeat="heartbeat ddns"

step_heartbeat() {
  local u units_changed=0
  export PI5_DIR
  for u in pi5-heartbeat.service pi5-heartbeat.timer pi5-ddns.service pi5-ddns.timer; do
    put_file "$(p /etc/systemd/system/$u)" 644 < <(render "$PI5_DIR/templates/$u")
    if [[ $LAST_CHANGED -eq 1 ]]; then units_changed=1; fi
  done
  if [[ $units_changed -eq 1 ]]; then systemctl daemon-reload; fi
  systemctl enable --quiet --now pi5-heartbeat.timer
  if is_yes "$ENABLE_DUCKDNS"; then
    systemctl enable --quiet --now pi5-ddns.timer
    cmd_ddns || warn "DuckDNS update failed (check DUCKDNS_SUBDOMAIN/DUCKDNS_TOKEN)"
  else
    systemctl disable --quiet --now pi5-ddns.timer 2>/dev/null || true
  fi
  if [[ -z "${HEALTHCHECK_URL:-}" ]]; then
    warn "HEALTHCHECK_URL not set: doctor runs every $HEARTBEAT_INTERVAL, but nobody is alerted if the Pi dies"
  fi
  ok "heartbeat every $HEARTBEAT_INTERVAL"
}

check_ddns() {
  host_only ddns || return 0
  local host pub got updater=router
  host=$(public_host)
  if [[ -z "$host" ]]; then
    report SKIP ddns "no PUBLIC_HOST / DUCKDNS_SUBDOMAIN"
    return 0
  fi
  if is_yes "$ENABLE_DUCKDNS"; then updater=pi5; fi
  pub=$(public_ip)
  got=$(dig +short "$host" @8.8.8.8 2>/dev/null | tail -1 || true)
  if [[ -n "$pub" && "$got" == "$pub" ]]; then
    report PASS ddns "$host -> $pub (updated by $updater)"
  elif [[ $updater == router ]]; then
    report FAIL ddns "$host -> ${got:-?}, public IP ${pub:-?}" "check DuckDNS on your router (or set ENABLE_DUCKDNS=yes)"
  else
    report FAIL ddns "$host -> ${got:-?}, public IP ${pub:-?}" "pi5 logs ddns ; pi5 ddns"
  fi
}

check_heartbeat() {
  host_only heartbeat || return 0
  if systemctl is-active --quiet pi5-heartbeat.timer; then
    report PASS heartbeat-timer "every $HEARTBEAT_INTERVAL"
  else
    report FAIL heartbeat-timer "timer not active" "pi5 setup heartbeat"
  fi
  if [[ -z "${HEALTHCHECK_URL:-}" ]]; then
    report WARN healthchecks "HEALTHCHECK_URL not set" "add it to pi5.local.conf on your Mac, then: pi5 setup heartbeat"
  fi
}

# net_recover : no default route (e.g. a Wi-Fi re-key failed and NetworkManager gave up with
# "no-secrets", which it never retries by itself): bring the saved connections back up.
net_recover() {
  have nmcli || return 0
  [[ -z "$(ip -4 route show default 2>/dev/null)" ]] || return 0
  local con type auto
  warn "no default route: reconnecting the network"
  while IFS=: read -r con type auto; do
    [[ "$auto" == yes && ("$type" == 802-3-ethernet || "$type" == 802-11-wireless) ]] || continue
    if nmcli --wait 45 connection up "$con" >/dev/null 2>&1; then
      ok "network back: $con"
      return 0
    fi
  done < <(nmcli -g NAME,TYPE,AUTOCONNECT connection show 2>/dev/null)
  warn "could not reconnect (no saved connection came up)"
}

cmd_heartbeat() {
  local out rc=0 ts
  net_recover
  # /run is emptied by a reboot: re-serve the Drive card's status (and a current "mounted").
  if is_yes "${ENABLE_GDRIVE:-}"; then publish_gdrive_status || true; fi
  out=$(cmd_doctor --quiet 2>&1) || rc=$?
  ts=$(date '+%F %T')
  mkdir -p "$PI5_STATE_DIR"
  if [[ $rc -eq 0 ]]; then printf '%s ok\n' "$ts" >"$PI5_STATE_DIR/heartbeat"; else
    printf '%s FAIL\n' "$ts" >"$PI5_STATE_DIR/heartbeat"
  fi
  printf '%s\n' "$out"
  if [[ -z "${HEALTHCHECK_URL:-}" ]]; then return 0; fi
  if [[ $rc -eq 0 ]]; then
    curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "$out" "$HEALTHCHECK_URL" || warn "Healthchecks.io ping failed"
  else
    curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "$out" "$HEALTHCHECK_URL/fail" || warn "Healthchecks.io ping failed"
  fi
}

cmd_ddns() {
  is_yes "$ENABLE_DUCKDNS" || return 0
  [[ -n "${DUCKDNS_SUBDOMAIN:-}" && -n "${DUCKDNS_TOKEN:-}" ]] || die "DUCKDNS_SUBDOMAIN/DUCKDNS_TOKEN not set"
  local res
  # Pass the URL via stdin so the token never shows up in `ps`.
  res=$(printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip="\n' "$DUCKDNS_SUBDOMAIN" "$DUCKDNS_TOKEN" |
    curl -fsS -m 15 --retry 2 -K - 2>&1 || true)
  mkdir -p "$PI5_STATE_DIR"
  printf '%s %s\n' "$(date '+%F %T')" "$res" >"$PI5_STATE_DIR/ddns"
  if [[ "$res" == OK ]]; then ok "DuckDNS updated: $DUCKDNS_SUBDOMAIN.duckdns.org"; else
    die "DuckDNS update failed: $res"
  fi
}
