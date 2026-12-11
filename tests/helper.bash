# Shared helpers for pi5 bats tests.
setup_common() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  T="$BATS_TEST_TMPDIR"
  export PI5_LOCAL_CONF="$T/local.conf" PI5_STATE_DIR="$T/state" PI5_REBOOT_FLAG="$T/reboot-required"
  export NO_COLOR=1 PI5_YES=1 PI5_WIZARD_STATE="$T/wizard.state"
  SHIMS="$T/shims"
  mkdir -p "$SHIMS"
  export PATH="$SHIMS:$PATH"
  : >"$PI5_LOCAL_CONF"
}

# shim <name> <bash body> : fake command placed first on PATH.
shim() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$SHIMS/$1"
  chmod +x "$SHIMS/$1"
}

# conf <lines...> : append to the local config.
conf() { printf '%s\n' "$@" >>"$PI5_LOCAL_CONF"; }

# fn <bash code> : source pi5 (no main), load config, run code.
fn() { run bash -c "source '$REPO/pi5'; load_conf; $1"; }

# Valid secrets so strict validation passes.
fill_secrets() {
  conf PIHOLE_PASS=pw123 \
    REALITY_PRIVATE_KEY=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
    REALITY_PUBLIC_KEY=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb \
    REALITY_SHORT_ID=0123456789abcdef \
    XRAY_UUID_phone=11111111-2222-4333-8444-555555555555 \
    XRAY_UUID_laptop=66666666-7777-4888-9999-000000000000 \
    DUCKDNS_SUBDOMAIN=myhome HEALTHCHECK_URL=https://hc-ping.com/abc
  conf DUCKDNS_TOKEN=tok-abcdef-123456 # gitleaks:allow (fake test value)
}

# file_mode <path> : octal permissions, portable. GNU stat first: on Linux `stat -f` means
# "filesystem status" and succeeds with the wrong output, so the BSD form must come second.
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
