# shellcheck shell=bash
# Secret generation and `pi5 init` / `pi5 config`. Shared; bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

rand_alnum() {
  local s
  s=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9')
  printf '%s\n' "${s:0:${1:-20}}"
}

gen_uuid() {
  if [[ -r /proc/sys/kernel/random/uuid ]]; then
    cat /proc/sys/kernel/random/uuid
  elif have uuidgen; then
    uuidgen | tr 'A-F' 'a-f'
  else
    local h
    h=$(openssl rand -hex 16)
    printf '%s-%s-4%s-a%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" "${h:17:3}" "${h:20:12}"
  fi
}

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# x25519_openssl : first OpenSSL that supports X25519 (macOS LibreSSL does not).
x25519_openssl() {
  local o d
  d=$(mktemp -d)
  for o in openssl /opt/homebrew/bin/openssl /opt/homebrew/opt/openssl@3/bin/openssl \
    /usr/local/bin/openssl /usr/local/opt/openssl@3/bin/openssl; do
    if have "$o" && "$o" genpkey -algorithm x25519 -out "$d/t.pem" >/dev/null 2>&1; then
      rm -rf "$d"
      printf '%s\n' "$o"
      return 0
    fi
  done
  rm -rf "$d"
  return 1
}

# gen_x25519 : prints "<private> <public>" as base64url (Xray format).
gen_x25519() {
  local dir o priv="" pub=""
  o=$(x25519_openssl) || die "your openssl cannot make X25519 keys. On macOS run: brew install openssl  (then retry)"
  dir=$(mktemp -d)
  "$o" genpkey -algorithm x25519 -out "$dir/k.pem" 2>/dev/null
  priv=$("$o" pkey -in "$dir/k.pem" -outform DER | tail -c 32 | b64url)
  pub=$("$o" pkey -in "$dir/k.pem" -pubout -outform DER | tail -c 32 | b64url)
  rm -rf "$dir"
  [[ ${#priv} -eq 43 && ${#pub} -eq 43 ]] || die "X25519 key generation with $o failed"
  printf '%s %s\n' "$priv" "$pub"
}

ensure_local_conf() {
  if [[ ! -f "$PI5_LOCAL_CONF" ]]; then
    cp "$PI5_DIR/pi5.local.conf.example" "$PI5_LOCAL_CONF"
    chmod 600 "$PI5_LOCAL_CONF"
    changed "created ${PI5_LOCAL_CONF}"
  fi
}

# ask <KEY> <prompt> : prompt for a value if interactive and KEY is empty.
ask() {
  local key=$1 prompt=$2 val=""
  if [[ -n "${!key-}" || -n "${PI5_YES:-}" || ! -t 0 ]]; then return 0; fi
  val=$(ui_input "$prompt" "")
  if [[ -n "$val" ]]; then set_conf_var "$key" "$val"; fi
}

cmd_init() {
  log "Initialising $PI5_LOCAL_CONF"
  ensure_local_conf
  load_conf
  local c k keys
  if [[ -z "${PIHOLE_PASS:-}" ]]; then
    set_conf_var PIHOLE_PASS "$(rand_alnum 20)"
    changed "generated PIHOLE_PASS"
  fi
  if [[ -z "${BESZEL_PASS:-}" ]]; then
    set_conf_var BESZEL_PASS "$(rand_alnum 20)"
    changed "generated BESZEL_PASS"
  fi
  if [[ -z "${REALITY_PRIVATE_KEY:-}" || -z "${REALITY_PUBLIC_KEY:-}" ]]; then
    keys=$(gen_x25519)
    set_conf_var REALITY_PRIVATE_KEY "${keys% *}"
    set_conf_var REALITY_PUBLIC_KEY "${keys#* }"
    changed "generated REALITY key pair"
  fi
  if [[ -z "${REALITY_SHORT_ID:-}" ]]; then
    set_conf_var REALITY_SHORT_ID "$(openssl rand -hex 8)"
    changed "generated REALITY_SHORT_ID"
  fi
  for c in $(client_names); do
    k="XRAY_UUID_$c"
    if [[ -z "${!k-}" ]]; then
      set_conf_var "$k" "$(gen_uuid)"
      changed "generated $k"
    fi
  done
  if [[ "${PUBLIC_HOST:-auto}" == auto ]]; then
    ask DUCKDNS_SUBDOMAIN "DuckDNS subdomain (just 'myhome' for myhome.duckdns.org)"
  fi
  if is_yes "${ENABLE_DUCKDNS:-}"; then
    if [[ -z "${DUCKDNS_TOKEN:-}" && -t 0 && -z "${PI5_YES:-}" ]]; then
      info "ENABLE_DUCKDNS=yes: the Pi updates DuckDNS (set it to no if your router already does)."
    fi
    ask DUCKDNS_TOKEN "DuckDNS token (from https://www.duckdns.org)"
  fi
  if [[ -z "${HEALTHCHECK_URL:-}" && -t 0 && -z "${PI5_YES:-}" ]]; then
    info "Healthchecks.io: create a free check (period 5 min, grace 10 min), copy its ping URL."
  fi
  ask HEALTHCHECK_URL "Healthchecks.io ping URL (Enter to skip)"
  chmod 600 "$PI5_LOCAL_CONF"
  ok "config ready (secrets masked):"
  cmd_config show | grep -E '^(DUCKDNS|HEALTHCHECK|PIHOLE_PASS|BESZEL_PASS|REALITY|XRAY_UUID)' | sed 's/^/      /' || true
  validate_config >/dev/null 2>&1 || true
}

cmd_config() {
  local sub=${1:-show} k v
  case "$sub" in
  show)
    for k in $(conf_keys); do
      v=${!k-}
      if is_secret_key "$k"; then v=$(mask_value "$v"); fi
      printf '%-22s %s\n' "$k" "$v"
    done
    ;;
  check)
    if validate_config "${2:-}"; then ok "config OK"; else die "config has errors"; fi
    ;;
  get)
    [[ -n "${2:-}" ]] || die "usage: pi5 config get KEY"
    printf '%s\n' "${!2-}"
    ;;
  *) die "usage: pi5 config show|check [--strict]|get KEY" ;;
  esac
}
