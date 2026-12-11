# shellcheck shell=bash
# Configuration: load, resolve "auto" values, validate, edit pi5.local.conf. Shared; bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

load_conf() {
  [[ -f "$PI5_CONF" ]] || die "missing $PI5_CONF"
  set -a
  # shellcheck source=pi5.conf
  . "$PI5_CONF"
  if [[ -f "$PI5_LOCAL_CONF" ]]; then
    # shellcheck disable=SC1090
    . "$PI5_LOCAL_CONF"
  fi
  set +a
  COMPOSE_PROFILES=""
  if is_yes "${ENABLE_BESZEL:-}"; then COMPOSE_PROFILES="beszel"; fi
  if is_yes "${ENABLE_KUMA:-}"; then COMPOSE_PROFILES="${COMPOSE_PROFILES:+$COMPOSE_PROFILES,}kuma"; fi
  if is_yes "${ENABLE_HOMEPAGE:-}"; then COMPOSE_PROFILES="${COMPOSE_PROFILES:+$COMPOSE_PROFILES,}homepage"; fi
  if is_yes "${ENABLE_TRADER:-}"; then COMPOSE_PROFILES="${COMPOSE_PROFILES:+$COMPOSE_PROFILES,}trader"; fi
  local svc
  for svc in ${EXTRA_SERVICES:-}; do COMPOSE_PROFILES="${COMPOSE_PROFILES:+$COMPOSE_PROFILES,}$svc"; done
  export COMPOSE_PROFILES
  # Beszel's AUTO_LOGIN takes the email of the account to sign in as.
  BESZEL_AUTO_LOGIN_USER=""
  if is_yes "${BESZEL_AUTO_LOGIN:-}"; then BESZEL_AUTO_LOGIN_USER=${BESZEL_USER:-}; fi
  export BESZEL_AUTO_LOGIN_USER
  if is_yes "${BLOCK_DOH:-}"; then PIHOLE_SPECIAL_DOMAINS=true; else PIHOLE_SPECIAL_DOMAINS=false; fi
  export PIHOLE_SPECIAL_DOMAINS
}

# Resolve "auto" network values on the node.
resolve_net() {
  local route cidr
  route=$(ip -4 route show default 2>/dev/null || true)
  if [[ "${LAN_IF:-auto}" == auto ]]; then
    LAN_IF=$(awk '{for (i=1;i<NF;i++) if ($i=="dev") {print $(i+1); exit}}' <<<"$route")
  fi
  if [[ "${GATEWAY:-auto}" == auto ]]; then
    GATEWAY=$(awk '{print $3; exit}' <<<"$route")
  fi
  if [[ -n "$LAN_IF" && ("${LAN_IP:-auto}" == auto || "${LAN_CIDR:-auto}" == auto) ]]; then
    cidr=$(ip -o -4 addr show dev "$LAN_IF" 2>/dev/null | awk '{print $4; exit}' || true)
    if [[ -n "$cidr" ]]; then
      if [[ "$LAN_IP" == auto ]]; then LAN_IP=${cidr%/*}; fi
      if [[ "$LAN_CIDR" == auto ]]; then LAN_CIDR=$(cidr_network "$cidr"); fi
    fi
  fi
  export LAN_IF LAN_IP LAN_CIDR GATEWAY
}

public_host() {
  if [[ "${PUBLIC_HOST:-auto}" != auto ]]; then
    printf '%s\n' "$PUBLIC_HOST"
  elif [[ -n "${DUCKDNS_SUBDOMAIN:-}" ]]; then
    printf '%s.duckdns.org\n' "$DUCKDNS_SUBDOMAIN"
  fi
}

conf_keys() {
  local files=("$PI5_CONF")
  if [[ -f "$PI5_LOCAL_CONF" ]]; then files+=("$PI5_LOCAL_CONF"); fi
  grep -hoE '^[A-Za-z_][A-Za-z0-9_]*=' "${files[@]}" | tr -d '=' | awk '!seen[$0]++'
}

is_secret_key() {
  local k=$1 re1='(_TOKEN|_PASS|_PRIVATE_KEY|_SHORT_ID|_API_KEY|_API_SECRET|_SECRET|^GEMINI_KEY)$' re2='_UUID(_|$)'
  [[ "$k" =~ $re1 || "$k" =~ $re2 || "$k" == HEALTHCHECK_URL ]]
}

mask_value() {
  if [[ -z "$1" ]]; then printf '(unset)'; else printf '****%s' "${1: -4}"; fi
}

quote_conf() {
  if [[ "$1" =~ ^[A-Za-z0-9._/:@%+,=-]*$ ]]; then
    printf '%s' "$1"
  else
    printf "'%s'" "${1//\'/\'\\\'\'}"
  fi
}

# set_conf_var <KEY> <value> [file] : replace or append KEY=value.
set_conf_var() {
  local key=$1 val=$2 file=${3:-$PI5_LOCAL_CONF} line tmp
  line="$key=$(quote_conf "$val")"
  tmp=$(mktemp)
  if grep -q "^$key=" "$file" 2>/dev/null; then
    awk -v k="$key=" -v l="$line" 'index($0,k)==1{print l; next} {print}' "$file" >"$tmp"
  else
    cat "$file" >"$tmp" 2>/dev/null || true
    printf '%s\n' "$line" >>"$tmp"
  fi
  cat "$tmp" >"$file"
  rm -f "$tmp"
  printf -v "$key" '%s' "$val"
  export "${key?}"
}

# shellcheck disable=SC2086 # split the space-separated list
client_names() { printf '%s\n' ${XRAY_CLIENTS:-}; }

# num_in <value> <min> <max> : a (decimal) number within [min, max].
num_in() {
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  awk -v v="$1" -v lo="$2" -v hi="$3" 'BEGIN { exit !(v >= lo && v <= hi) }'
}

# validate_config [--strict] : prints problems; returns 1 on any error.
validate_config() {
  local strict=${1:-} errs=0 k v ports=" " c u
  _err() {
    printf '%sERROR%s %s\n' "$C_RED" "$C_OFF" "$*" >&2
    errs=$((errs + 1))
  }
  _miss() {
    if [[ -n "$strict" ]]; then _err "$1 is not set (run: pi5 init)"; else warn "$1 is not set (run: pi5 init)"; fi
  }

  for k in BLOCK_DOH ENABLE_DUCKDNS SSH_PASSWORD_AUTH ENABLE_FAIL2BAN TCP_BBR DISABLE_BT WATCHDOG ENABLE_BESZEL BESZEL_AUTO_LOGIN ENABLE_KUMA ENABLE_HOMEPAGE ENABLE_TRADER TRADER_ALLOW_SHORTS TRADER_PAUSE ENABLE_GDRIVE GDRIVE_BACKUPS; do
    v=${!k-}
    [[ "$v" == yes || "$v" == no ]] || _err "$k must be yes or no (got '$v')"
  done
  [[ "${DISABLE_WIFI-}" =~ ^(auto|yes|no)$ ]] || _err "DISABLE_WIFI must be auto, yes or no"
  [[ "${NET_MODE-}" =~ ^(dhcp-reservation|static)$ ]] || _err "NET_MODE must be dhcp-reservation or static"
  [[ "${JOURNAL_STORAGE-}" =~ ^(persistent|volatile)$ ]] || _err "JOURNAL_STORAGE must be persistent or volatile"

  for k in LAN_IP GATEWAY; do
    v=${!k-}
    [[ "$v" == auto ]] || valid_ip "$v" || _err "$k is not a valid IPv4 address: '$v'"
  done
  v=${LAN_CIDR-}
  [[ "$v" == auto ]] || valid_cidr "$v" || _err "LAN_CIDR is not valid CIDR (e.g. 10.0.0.0/24): '$v'"
  if [[ "${NET_MODE-}" == static ]]; then
    for k in LAN_IF LAN_IP LAN_CIDR GATEWAY; do
      [[ "${!k-}" != auto ]] || _err "NET_MODE=static requires an explicit $k"
    done
  fi

  local port_keys="XRAY_PORT SSH_PORT PIHOLE_WEB_PORT" lp
  if is_yes "${ENABLE_BESZEL-}"; then port_keys="$port_keys BESZEL_PORT"; fi
  if is_yes "${ENABLE_KUMA-}"; then port_keys="$port_keys KUMA_PORT"; fi
  if is_yes "${ENABLE_HOMEPAGE-}"; then port_keys="$port_keys HOMEPAGE_PORT"; fi
  # 127.0.0.1 only: 2375 docker-socket-proxy, 45876 beszel-agent, 10085 Xray API, 9101 tunnel stats,
  # 9102 trader status
  ports=" 53 2375 45876 10085 9101 9102 "
  for k in $port_keys; do
    v=${!k-}
    if ! [[ "$v" =~ ^[0-9]+$ ]] || [[ $v -lt 1 || $v -gt 65535 ]]; then
      _err "$k must be a port number 1-65535 (got '$v')"
    elif [[ "$ports" == *" $v "* ]]; then
      _err "$k=$v conflicts with another port (53, 2375, 9101, 9102, 10085 and 45876 are reserved)"
    else
      ports="$ports$v "
    fi
  done
  for lp in ${LAN_PORTS:-}; do
    if ! [[ "$lp" =~ ^[0-9]+(/(tcp|udp))?$ ]]; then
      _err "LAN_PORTS entry '$lp' must be PORT or PORT/tcp or PORT/udp"
    elif [[ "$ports" == *" ${lp%/*} "* ]]; then
      _err "LAN_PORTS entry '$lp' conflicts with a port pi5 already uses"
    fi
  done

  for k in PIHOLE_DB_DAYS ZRAM_PERCENT SWAPPINESS WATCHDOG_SEC TEMP_WARN DISK_WARN MEM_XRAY MEM_PIHOLE DOCKER_LOG_FILES; do
    [[ "${!k-}" =~ ^[0-9]+$ ]] || _err "$k must be a whole number (got '${!k-}')"
  done
  [[ "${ZRAM_PERCENT-0}" =~ ^[0-9]+$ && ${ZRAM_PERCENT:-0} -ge 1 && ${ZRAM_PERCENT:-0} -le 100 ]] || _err "ZRAM_PERCENT must be 1-100"
  [[ "${REALITY_DEST-}" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || _err "REALITY_DEST must be host:port"

  [[ -n "${XRAY_CLIENTS-}" ]] || _err "XRAY_CLIENTS must list at least one client name"
  for c in $(client_names); do
    [[ "$c" =~ ^[a-z0-9_]+$ ]] || _err "client name '$c' may only use a-z, 0-9 and _"
  done

  # Secrets
  [[ -n "${PIHOLE_PASS-}" ]] || _miss PIHOLE_PASS
  [[ -n "${REALITY_PRIVATE_KEY-}" ]] || _miss REALITY_PRIVATE_KEY
  [[ -n "${REALITY_PUBLIC_KEY-}" ]] || _miss REALITY_PUBLIC_KEY
  if [[ -z "${REALITY_SHORT_ID-}" ]]; then
    _miss REALITY_SHORT_ID
  elif ! [[ "$REALITY_SHORT_ID" =~ ^([0-9a-f]{2}){1,8}$ ]]; then
    _err "REALITY_SHORT_ID must be 2-16 hex characters (even length)"
  fi
  for c in $(client_names); do
    k="XRAY_UUID_$c"
    u=${!k-}
    if [[ -z "$u" ]]; then
      _miss "$k"
    elif ! [[ "$u" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
      _err "$k is not a valid lowercase UUID"
    fi
  done
  if [[ "${PUBLIC_HOST:-auto}" == auto && -z "${DUCKDNS_SUBDOMAIN-}" ]]; then
    _miss DUCKDNS_SUBDOMAIN
  fi
  if is_yes "${ENABLE_DUCKDNS-}"; then
    [[ -n "${DUCKDNS_TOKEN-}" ]] || _miss DUCKDNS_TOKEN
  fi
  if is_yes "${ENABLE_BESZEL-}"; then
    [[ "${BESZEL_USER-}" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || _err "BESZEL_USER must be an email address (got '${BESZEL_USER-}')"
    [[ -n "${BESZEL_PASS-}" ]] || _miss BESZEL_PASS
  fi
  if is_yes "${ENABLE_TRADER-}"; then
    for k in ALPACA_API_KEY ALPACA_API_SECRET GEMINI_KEY; do
      [[ -n "${!k-}" ]] || _miss "$k"
    done
    for k in TRADER_BUDGET_USD TRADER_MAX_PICKS TRADER_MAX_POSITION_PCT TRADER_MAX_GROSS_PCT TRADER_RUN_OFFSET_MIN MEM_TRADER; do
      [[ "${!k-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || _err "$k must be a number (got '${!k-}')"
    done
    num_in "${TRADER_MAX_POSITION_PCT-}" 1 100 || _err "TRADER_MAX_POSITION_PCT must be 1-100"
    num_in "${TRADER_MAX_GROSS_PCT-}" 1 200 || _err "TRADER_MAX_GROSS_PCT must be 1-200 (the overnight margin limit is 200)"
  fi
  if is_yes "${ENABLE_GDRIVE-}"; then
    for k in GOOGLE_DRIVE_CLIENT_ID GOOGLE_DRIVE_CLIENT_SECRET GOOGLE_DRIVE_FOLDER_ID GOOGLE_DRIVE_TOKEN; do
      [[ -n "${!k-}" ]] || _miss "$k"
    done
    if [[ -n "${GOOGLE_DRIVE_TOKEN-}" && "$GOOGLE_DRIVE_TOKEN" != *refresh_token* ]]; then
      _err "GOOGLE_DRIVE_TOKEN has no refresh_token: get one with: rclone authorize drive <client_id> <client_secret>"
    fi
    num_in "${GDRIVE_DAILY_UPLOAD_GB-}" 1 750 || _err "GDRIVE_DAILY_UPLOAD_GB must be 1-750 (Google's daily upload limit is 750 GB)"
    num_in "${GDRIVE_KEEP_DAYS-}" 1 3650 || _err "GDRIVE_KEEP_DAYS must be 1-3650"
    num_in "${GDRIVE_DISK_HIGH_PCT-}" 50 95 || _err "GDRIVE_DISK_HIGH_PCT must be 50-95"
    num_in "${GDRIVE_TPS-}" 1 10 || _err "GDRIVE_TPS must be 1-10"
    [[ "${GDRIVE_BWLIMIT-}" =~ ^([0-9]+(\.[0-9]+)?[KMG]?|off)$ ]] || _err "GDRIVE_BWLIMIT must be like 8M or off (got '${GDRIVE_BWLIMIT-}')"
    [[ "${GDRIVE_ARCHIVE_AT-}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || _err "GDRIVE_ARCHIVE_AT must be HH:MM (got '${GDRIVE_ARCHIVE_AT-}')"
    [[ "${GDRIVE_MOUNT-}" == /* && "${GDRIVE_MOUNT-}" != / ]] || _err "GDRIVE_MOUNT must be an absolute path (got '${GDRIVE_MOUNT-}')"
  fi
  if is_yes "${ENABLE_HOMEPAGE-}" && ! is_yes "${ENABLE_BESZEL-}"; then
    _err "ENABLE_HOMEPAGE=yes needs ENABLE_BESZEL=yes (Homepage shows CPU, RAM and disk from Beszel)"
  fi
  if [[ -z "${HEALTHCHECK_URL-}" ]]; then
    warn "HEALTHCHECK_URL is not set: no alert if the Pi goes offline"
  fi
  unset -f _err _miss
  [[ $errs -eq 0 ]]
}
