# shellcheck shell=bash
# Pi: setup step "stack": step_stack (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_stack="containers pihole xray beszel homepage tunnel_stats trader"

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

# --- Beszel (ENABLE_BESZEL) -----------------------------------------------------
beszel_url() { printf 'http://%s:%s\n' "$LAN_IP" "$BESZEL_PORT"; }

# beszel_auth : prints "<token> <user id>" for BESZEL_USER, or fails.
beszel_auth() {
  local body
  body=$(jq -nc --arg i "$BESZEL_USER" --arg p "$BESZEL_PASS" '{identity:$i,password:$p}')
  curl -fsS -m 10 -X POST -H 'content-type: application/json' -d "$body" \
    "$(beszel_url)/api/collections/users/auth-with-password" 2>/dev/null |
    jq -re '"\(.token) \(.record.id)"'
}

# beszel_system : prints this Pi's system record (JSON) from the hub, or fails.
beszel_system() {
  local tok=$1
  curl -fsS -m 10 -G -H "Authorization: $tok" --data-urlencode "filter=name='$HOSTNAME'" \
    "$(beszel_url)/api/collections/systems/records" 2>/dev/null | jq -ce '.items[0] // empty'
}

# The hub creates its SSH key on first start; the agent trusts its public half
# (KEY_FILE), then the Pi is added to the hub as a system at 127.0.0.1:45876.
beszel_setup() {
  local t=0 auth tok uid body
  while [[ ! -s "$PI5_DIR/data/beszel/id_ed25519" ]] || ! curl -fsS -m 3 -o /dev/null "$(beszel_url)/api/health" 2>/dev/null; do
    if [[ $t -ge 90 ]]; then
      warn "Beszel hub not up after 90s: pi5 logs beszel"
      return 0
    fi
    sleep 3
    t=$((t + 3))
  done
  put_file "$PI5_DIR/data/beszel-agent/hub.pub" 644 < <(ssh-keygen -y -f "$PI5_DIR/data/beszel/id_ed25519")
  if [[ $LAST_CHANGED -eq 1 ]]; then compose restart beszel-agent >/dev/null; fi
  if ! auth=$(beszel_auth); then
    warn "Beszel: cannot log in as $BESZEL_USER. The login is created on the hub's first start only;"
    warn "  to start over: pi5 down, then delete $PI5_DIR/data/beszel, then pi5 setup stack"
    return 0
  fi
  tok=${auth% *}
  uid=${auth#* }
  if beszel_system "$tok" >/dev/null; then return 0; fi
  body=$(jq -nc --arg n "$HOSTNAME" --arg u "$uid" '{name:$n,host:"127.0.0.1",port:"45876",users:[$u]}')
  if curl -fsS -m 10 -o /dev/null -X POST -H "Authorization: $tok" -H 'content-type: application/json' \
    -d "$body" "$(beszel_url)/api/collections/systems/records"; then
    changed "Beszel: added $HOSTNAME to the hub"
  else
    warn "Beszel: could not add $HOSTNAME to the hub; add it in the UI (host 127.0.0.1, port 45876)"
  fi
}

# --- Homepage (ENABLE_HOMEPAGE) --------------------------------------------------
homepage_config() {
  local f n=0
  # The Trading card appears only with ENABLE_TRADER=yes (services.yaml: {{HOMEPAGE_TRADER_GROUP}}).
  # With the trader, Homepage gets two tabs: Home (server and services) and "Trading agent"
  # (its cards, plus the account, actions and run log that custom.js renders there).
  HOMEPAGE_TRADER_GROUP="" HOMEPAGE_TRADER_LAYOUT="" HOMEPAGE_TAB_HOME=""
  if is_yes "${ENABLE_TRADER:-}"; then
    HOMEPAGE_TRADER_GROUP=$(render "$PI5_DIR/templates/homepage-trader.yaml")
    HOMEPAGE_TAB_HOME=$'\n    tab: Home'
    HOMEPAGE_TRADER_LAYOUT=$'  Trading:\n    style: row\n    columns: 1\n    tab: Trading agent\n  Agent log:\n    style: row\n    columns: 1\n    tab: Trading agent'
  fi
  export HOMEPAGE_TRADER_GROUP HOMEPAGE_TRADER_LAYOUT HOMEPAGE_TAB_HOME
  HOMEPAGE_GDRIVE_SERVICE=""
  if is_yes "${ENABLE_GDRIVE:-}"; then HOMEPAGE_GDRIVE_SERVICE=$(render "$PI5_DIR/templates/homepage-gdrive.yaml"); fi
  export HOMEPAGE_GDRIVE_SERVICE
  mkdir -p "$PI5_DIR/data/homepage"
  for f in "$PI5_DIR"/templates/homepage/*; do
    put_file "$PI5_DIR/data/homepage/${f##*/}" 644 < <(render "$f")
    n=$((n + LAST_CHANGED))
  done
  [[ $n -eq 0 ]]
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
  apt_install jq curl bind9-dnsutils openssh-client
  valid_ip "$LAN_IP" || die "LAN_IP unknown ('$LAN_IP')"
  mkdir -p "$PI5_DIR/data/xray" "$PI5_DIR/data/pihole"
  if is_yes "$ENABLE_BESZEL"; then mkdir -p "$PI5_DIR/data/beszel" "$PI5_DIR/data/beszel-agent"; fi
  if is_yes "$ENABLE_TRADER"; then
    mkdir -p "$PI5_DIR/data/trader"
    # Everything under it belongs to the container's user (uid 1000); a root-owned file there makes
    # every run fail. Only touch files that are wrong, so a second run changes nothing.
    if [ -n "$(find "$PI5_DIR/data/trader" \( ! -uid 1000 -o ! -gid 1000 \) -print -quit)" ]; then
      find "$PI5_DIR/data/trader" \( ! -uid 1000 -o ! -gid 1000 \) -exec chown -h 1000:1000 {} +
      changed "data/trader ownership fixed (uid 1000)"
    fi
    log "Building the trading agent image (first build takes several minutes)"
    compose build --quiet trader
  fi
  XRAY_CLIENTS_JSON=$(build_clients_json)
  export XRAY_CLIENTS_JSON
  local xray_changed cfg
  cfg=$(render "$PI5_DIR/templates/xray.json.tmpl" | jq .) || die "rendered Xray config is not valid JSON"
  put_file "$PI5_DIR/data/xray/config.json" 644 < <(printf '%s\n' "$cfg")
  xray_changed=$LAST_CHANGED
  local homepage_changed=0
  if is_yes "$ENABLE_HOMEPAGE" && ! homepage_config; then homepage_changed=1; fi
  log "Starting containers (first run downloads images; this can take a few minutes)"
  compose up -d --remove-orphans --quiet-pull
  if [[ $xray_changed -eq 1 ]]; then compose restart xray >/dev/null; fi
  if [[ $homepage_changed -eq 1 ]]; then compose restart homepage >/dev/null; fi
  local unlimited
  if memory_cgroup_on && unlimited=$(unlimited_containers) && [[ -n "$unlimited" ]]; then
    # shellcheck disable=SC2086 # one argument per service (container_name == service name)
    compose up -d --force-recreate --quiet-pull $unlimited
    changed "memory limits applied to: ${unlimited% }"
  fi
  if is_yes "$ENABLE_BESZEL"; then beszel_setup; fi
  tstats_units
  wait_healthy pihole 180 || true
  pihole_lists
  ok "stack running: $(docker ps --format '{{.Names}}' | tr '\n' ' ')"
}

check_containers() {
  local want="xray pihole" c st mem
  if is_yes "$ENABLE_BESZEL"; then want="$want beszel beszel-agent"; fi
  if is_yes "$ENABLE_KUMA"; then want="$want uptime-kuma"; fi
  if is_yes "$ENABLE_HOMEPAGE"; then want="$want homepage homepage-socket"; fi
  if is_yes "$ENABLE_TRADER"; then want="$want trader"; fi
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

check_beszel() {
  is_yes "$ENABLE_BESZEL" || return 0
  local auth sys st
  if ! auth=$(beszel_auth); then
    report FAIL beszel "hub at $(beszel_url) refused login for $BESZEL_USER" "pi5 logs beszel ; pi5 setup stack"
    return 0
  fi
  if ! sys=$(beszel_system "${auth% *}"); then
    report FAIL beszel "$HOSTNAME is not added to the hub" "pi5 setup stack"
    return 0
  fi
  st=$(jq -r .status <<<"$sys")
  case "$st" in
  up) report PASS beszel "$(jq -r '"agent up: cpu \(.info.cpu)%, mem \(.info.mp)%, disk \(.info.dp)%"' <<<"$sys")" ;;
  pending) report WARN beszel "agent not connected yet (first contact takes up to a minute)" "wait, then: pi5 doctor" ;;
  *) report FAIL beszel "agent is '$st'" "pi5 logs beszel-agent ; pi5 setup stack" ;;
  esac
}

check_homepage() {
  is_yes "$ENABLE_HOMEPAGE" || return 0
  local url="http://$LAN_IP:$HOMEPAGE_PORT"
  if curl -fsS -o /dev/null -m 10 "$url/" 2>/dev/null; then
    report PASS homepage "$url (LAN only)"
  else
    report FAIL homepage "dashboard not answering on $url" "pi5 logs homepage"
  fi
}
