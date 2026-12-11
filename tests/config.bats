#!/usr/bin/env bats
load helper

setup() {
  setup_common
  export PI5_MODE=controller
}

@test "local config overrides defaults" {
  conf SSH_PORT=2222
  run "$REPO/pi5" config get SSH_PORT
  [ "$status" -eq 0 ]
  [ "$output" = 2222 ]
}

@test "defaults validate (secrets only warn)" {
  run "$REPO/pi5" config check
  [ "$status" -eq 0 ]
  [[ "$output" == *"config OK"* ]]
}

@test "strict validation fails without secrets" {
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"PIHOLE_PASS is not set"* ]]
}

@test "strict validation passes with secrets" {
  fill_secrets
  run "$REPO/pi5" config check --strict
  [ "$status" -eq 0 ]
}

@test "rejects a bad IP" {
  conf LAN_IP=300.1.1.1
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"LAN_IP is not a valid IPv4"* ]]
}

@test "rejects a bad CIDR" {
  conf LAN_CIDR=10.0.0.0/33
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"LAN_CIDR"* ]]
}

@test "rejects a port conflict" {
  conf PIHOLE_WEB_PORT=443
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"PIHOLE_WEB_PORT=443 conflicts"* ]]
}

@test "rejects port 53 (reserved for DNS)" {
  conf SSH_PORT=53
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
}

@test "rejects bad booleans and enums" {
  conf BLOCK_DOH=maybe DISABLE_WIFI=sometimes
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"BLOCK_DOH must be yes or no"* ]]
  [[ "$output" == *"DISABLE_WIFI must be auto"* ]]
}

@test "LAN_PORTS: validated and checked for conflicts" {
  conf 'LAN_PORTS="8123/tcp 1883 abc"'
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"LAN_PORTS entry 'abc'"* ]]
  : >"$PI5_LOCAL_CONF"
  conf 'LAN_PORTS="443/tcp"'
  run "$REPO/pi5" config check
  [[ "$output" == *"'443/tcp' conflicts"* ]]
}

@test "homepage needs beszel; beszel needs its password and an email login" {
  conf ENABLE_HOMEPAGE=yes
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"ENABLE_HOMEPAGE=yes needs ENABLE_BESZEL=yes"* ]]
  fill_secrets
  conf ENABLE_BESZEL=yes BESZEL_USER=admin
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"BESZEL_USER must be an email"* && "$output" == *"BESZEL_PASS is not set"* ]]
  conf BESZEL_USER=admin@pi5.lan BESZEL_PASS=pw456
  run "$REPO/pi5" config check --strict
  [ "$status" -eq 0 ]
}

@test "BESZEL_AUTO_LOGIN=yes signs in as BESZEL_USER; off by default" {
  fn 'echo "[$BESZEL_AUTO_LOGIN_USER]"'
  [ "$output" = "[]" ]
  conf BESZEL_AUTO_LOGIN=yes BESZEL_USER=me@home.lan
  fn 'echo "[$BESZEL_AUTO_LOGIN_USER]"'
  [ "$output" = "[me@home.lan]" ]
}

@test "ports used internally (socket proxy, beszel agent, Xray API, tunnel stats) are reserved" {
  conf ENABLE_BESZEL=yes ENABLE_HOMEPAGE=yes HOMEPAGE_PORT=2375
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"HOMEPAGE_PORT=2375 conflicts"* ]]
  : >"$PI5_LOCAL_CONF"
  conf PIHOLE_WEB_PORT=10085
  run "$REPO/pi5" config check
  [[ "$output" == *"PIHOLE_WEB_PORT=10085 conflicts"* ]]
}

@test "init generates BESZEL_PASS" {
  conf DUCKDNS_SUBDOMAIN=myhome
  run "$REPO/pi5" init
  [ "$status" -eq 0 ]
  grep -qE '^BESZEL_PASS=[A-Za-z0-9]{20}$' "$PI5_LOCAL_CONF"
}

@test "trader: needs the Alpaca and Gemini keys and sane limits" {
  fill_secrets
  conf ENABLE_TRADER=yes
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"ALPACA_API_KEY is not set"* && "$output" == *"GEMINI_KEY is not set"* ]]
  conf ALPACA_API_KEY=PKTEST ALPACA_API_SECRET=sec GEMINI_KEY=gk TRADER_MAX_GROSS_PCT=300
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"TRADER_MAX_GROSS_PCT must be 1-200"* ]]
  conf TRADER_MAX_GROSS_PCT=150
  run "$REPO/pi5" config check --strict
  [ "$status" -eq 0 ]
}

@test "config show masks API keys and secrets" {
  conf ALPACA_API_KEY=PKVISIBLEKEY1234 ALPACA_API_SECRET=supersecretvalue9876 GEMINI_KEY=AIzaGeminiKey5555 # gitleaks:allow (fake test values)
  run "$REPO/pi5" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *PKVISIBLEKEY* && "$output" != *supersecret* && "$output" != *AIzaGemini* ]]
  [[ "$output" == *"****9876"* ]]
}

@test "router-managed DuckDNS needs the name but no token" {
  conf PIHOLE_PASS=pw REALITY_PRIVATE_KEY=a REALITY_PUBLIC_KEY=b REALITY_SHORT_ID=ab \
    XRAY_UUID_phone=11111111-2222-4333-8444-555555555555 XRAY_UUID_laptop=66666666-7777-4888-9999-000000000000
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"DUCKDNS_SUBDOMAIN is not set"* && "$output" != *"DUCKDNS_TOKEN"* ]]
  conf DUCKDNS_SUBDOMAIN=myhome
  run "$REPO/pi5" config check --strict
  [ "$status" -eq 0 ]
  conf ENABLE_DUCKDNS=yes
  run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"DUCKDNS_TOKEN is not set"* ]]
}

@test "SSH defaults to a non-22 port" {
  run "$REPO/pi5" config get SSH_PORT
  [ "$output" = 52022 ]
}

@test "static networking needs explicit addresses" {
  conf NET_MODE=static
  run "$REPO/pi5" config check
  [ "$status" -ne 0 ]
  [[ "$output" == *"NET_MODE=static requires"* ]]
}

@test "config show masks secrets" {
  fill_secrets
  run "$REPO/pi5" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *"tok-abcdef"* ]]
  [[ "$output" == *"****3456"* ]]
  [[ "$output" != *"11111111-2222"* ]]
  [[ "$output" == *"SSH_PASSWORD_AUTH      no"* ]] # not treated as a secret
}

@test "help lists every command" {
  run "$REPO/pi5" help
  [ "$status" -eq 0 ]
  for c in wizard init connect push setup config up down restart update backup restore client \
    status monitor top logs doctor debug shell bench ssh tunnel; do
    grep -Eq "^  ([a-z]+\|)*$c([ |]|\$)" <<<"$output" || { echo "missing: $c"; return 1; }
  done
}

@test "unknown command exits non-zero" {
  run "$REPO/pi5" frobnicate
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown command"* ]]
}

@test "node-only refusal: wizard on the Pi" {
  PI5_MODE=node run "$REPO/pi5" wizard
  [ "$status" -ne 0 ]
  [[ "$output" == *"runs on your Mac"* ]]
}

@test "init generates valid secrets and is idempotent" {
  rm -f "$PI5_LOCAL_CONF"
  run "$REPO/pi5" init </dev/null
  [ "$status" -eq 0 ]
  # shellcheck disable=SC1090
  . "$PI5_LOCAL_CONF"
  [ ${#REALITY_PRIVATE_KEY} -eq 43 ]
  [ ${#REALITY_PUBLIC_KEY} -eq 43 ]
  [[ "$REALITY_SHORT_ID" =~ ^[0-9a-f]{16}$ ]]
  [[ "$XRAY_UUID_phone" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
  [ "$(file_mode "$PI5_LOCAL_CONF")" = 600 ]
  before=$(cat "$PI5_LOCAL_CONF")
  run "$REPO/pi5" init </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"~ generated"* ]]
  [ "$(cat "$PI5_LOCAL_CONF")" = "$before" ]
}

@test "client link contains REALITY parameters" {
  fill_secrets
  run "$REPO/pi5" client phone
  [ "$status" -eq 0 ]
  [[ "$output" == *"vless://11111111-2222-4333-8444-555555555555@myhome.duckdns.org:443?"* ]]
  [[ "$output" == *"security=reality"* && "$output" == *"flow=xtls-rprx-vision"* ]]
  [[ "$output" == *"pbk=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"* && "$output" == *"sid=0123456789abcdef"* ]]
}

@test "set_conf_var replaces and appends safely" {
  conf FOO=old
  fn "set_conf_var FOO new; set_conf_var BAR 'has space'; cat \"\$PI5_LOCAL_CONF\""
  [ "$status" -eq 0 ]
  [[ "$output" == *"FOO=new"* ]]
  [[ "$output" != *"FOO=old"* ]]
  [[ "$output" == *"BAR='has space'"* ]]
}
