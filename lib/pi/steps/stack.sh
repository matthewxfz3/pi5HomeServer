# shellcheck shell=bash
# Pi: setup step "stack": step_stack (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_stack="containers pihole xray"

build_clients_json() {
  local c k first=1 out="["
  for c in $(client_names); do
    k="XRAY_UUID_$c"
    if [[ $first -eq 0 ]]; then out="$out,"; fi
    out="$out{\"id\":\"${!k}\",\"flow\":\"$XRAY_FLOW\",\"email\":\"$c\"}"
    first=0
  done
  printf '%s]\n' "$out"
}

pihole_lists() {
  is_yes "$BLOCK_DOH" || return 0
  local want have_sum sql="" line
  want=$(cat "$PI5_DIR/templates/doh-adlists.txt" "$PI5_DIR/templates/doh-deny.txt" | cksum)
  have_sum=$(cat "$PI5_STATE_DIR/pihole-lists.sum" 2>/dev/null || true)
  [[ "$want" != "$have_sum" ]] || return 0
  while read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    sql="$sql INSERT OR IGNORE INTO adlist (address, enabled, comment) VALUES ('$line', 1, 'pi5HomeServer');"
  done <"$PI5_DIR/templates/doh-adlists.txt"
  while read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    sql="$sql INSERT OR IGNORE INTO domainlist (type, domain, enabled, comment) VALUES (1, '$line', 1, 'pi5HomeServer');"
  done <"$PI5_DIR/templates/doh-deny.txt"
  if [[ -n "$sql" ]]; then docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "$sql"; fi
  docker exec pihole pihole -g >/dev/null 2>&1 || warn "gravity update failed; retry later: pi5 shell pihole, then: pihole -g"
  mkdir -p "$PI5_STATE_DIR"
  printf '%s\n' "$want" >"$PI5_STATE_DIR/pihole-lists.sum"
  changed "Pi-hole: DoH/Private Relay blocklists applied"
}

wait_healthy() {
  local name=$1 secs=${2:-120} t=0 st
  while :; do
    st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$name" 2>/dev/null || echo missing)
    if [[ "$st" == healthy || "$st" == running ]]; then return 0; fi
    if [[ $t -ge $secs ]]; then
      warn "$name is '$st' after ${secs}s"
      return 1
    fi
    sleep 3
    t=$((t + 3))
  done
}

step_stack() {
  validate_config --strict || die "fix the config first: run 'pi5 init' on your Mac, then 'pi5 push'"
  apt_install jq curl dnsutils
  valid_ip "$LAN_IP" || die "LAN_IP unknown ('$LAN_IP')"
  mkdir -p "$PI5_DIR/data/xray" "$PI5_DIR/data/pihole"
  XRAY_CLIENTS_JSON=$(build_clients_json)
  export XRAY_CLIENTS_JSON
  local xray_changed cfg
  cfg=$(render "$PI5_DIR/templates/xray.json.tmpl" | jq .) || die "rendered Xray config is not valid JSON"
  put_file "$PI5_DIR/data/xray/config.json" 644 < <(printf '%s\n' "$cfg")
  xray_changed=$LAST_CHANGED
  log "Starting containers (first run downloads images; this can take a few minutes)"
  compose up -d --remove-orphans --quiet-pull
  if [[ $xray_changed -eq 1 ]]; then compose restart xray >/dev/null; fi
  wait_healthy pihole 180 || true
  pihole_lists
  ok "stack running: $(docker ps --format '{{.Names}}' | tr '\n' ' ')"
}

check_containers() {
  local want="xray pihole" c st mem
  if is_yes "$ENABLE_BESZEL"; then want="$want beszel beszel-agent"; fi
  if is_yes "$ENABLE_KUMA"; then want="$want uptime-kuma"; fi
  for c in $want; do
    st=$(docker inspect -f '{{.State.Status}}{{if .State.Health}}/{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null || echo missing)
    case "$st" in
    running | running/healthy)
      mem=$(docker stats --no-stream --format '{{.MemPerc}} ({{.MemUsage}})' "$c" 2>/dev/null || true)
      if [[ "${mem%%.*}" =~ ^[0-9]+$ && ${mem%%.*} -ge 90 ]]; then
        report WARN "container:$c" "memory near limit: $mem" "raise MEM_* in pi5.local.conf, then: pi5 setup stack"
      else
        report PASS "container:$c" "$st, mem $mem"
      fi
      ;;
    running/starting)
      # Health checks need a minute after boot; Docker flips a stuck one to "unhealthy" (FAIL).
      report WARN "container:$c" "still starting (health check pending)" "wait a minute, then: pi5 doctor"
      ;;
    *) report FAIL "container:$c" "$st" "pi5 logs $c ; pi5 restart $c" ;;
    esac
  done
}

check_pihole() {
  local a b days
  a=$(dig +short +time=2 +tries=1 google.com @"$LAN_IP" 2>/dev/null | tail -1 || true)
  if valid_ip "$a"; then report PASS dns-resolve "google.com -> $a"; else
    report FAIL dns-resolve "Pi-hole at $LAN_IP did not answer" "pi5 logs pihole"
  fi
  # Test with a domain that is really on the loaded blocklists.
  local n d
  n=$(docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "SELECT count(*) FROM gravity" 2>/dev/null | tr -d '\r' || true)
  d=$(docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "SELECT domain FROM gravity LIMIT 1" 2>/dev/null | tr -d '\r' || true)
  if [[ -z "$d" ]]; then
    report FAIL dns-block "no blocklists loaded" "pi5 shell pihole, then: pihole -g"
  else
    b=$(dig +short +time=2 +tries=1 "$d" @"$LAN_IP" 2>/dev/null | tail -1 || true)
    if [[ "$b" == 0.0.0.0 || "$b" == "::" ]]; then
      report PASS dns-block "$d blocked (${n:-?} domains on blocklists)"
    else
      report FAIL dns-block "$d -> ${b:-no answer} (should be 0.0.0.0)" "pi5 logs pihole"
    fi
  fi
  if curl -fsS -o /dev/null -m 5 "http://$LAN_IP:$PIHOLE_WEB_PORT/admin/" 2>/dev/null; then
    report PASS pihole-web "http://$LAN_IP:$PIHOLE_WEB_PORT/admin (LAN only)"
  else
    report WARN pihole-web "admin UI not answering on $LAN_IP:$PIHOLE_WEB_PORT" "pi5 logs pihole"
  fi
  days=$(docker exec pihole pihole-FTL --config database.maxDBdays 2>/dev/null | tr -d '\r' || true)
  if [[ "$days" == "$PIHOLE_DB_DAYS" ]]; then report PASS pihole-retention "$days days"; else
    report WARN pihole-retention "maxDBdays=${days:-?}, want $PIHOLE_DB_DAYS" "pi5 setup stack"
  fi
}

check_xray() {
  if [[ -n "$(ss -Htln "sport = :$XRAY_PORT" 2>/dev/null || true)" ]]; then
    report PASS xray "listening on :$XRAY_PORT"
  else
    report FAIL xray "nothing listening on :$XRAY_PORT" "pi5 logs xray"
  fi
  if curl -sS -o /dev/null --tlsv1.3 -m 8 "https://$REALITY_SNI" 2>/dev/null; then
    report PASS reality-dest "$REALITY_SNI speaks TLS 1.3"
  else
    report FAIL reality-dest "$REALITY_SNI unreachable over TLS 1.3" "pick another REALITY_DEST/REALITY_SNI"
  fi
}
