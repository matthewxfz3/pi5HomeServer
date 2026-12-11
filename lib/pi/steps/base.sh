# shellcheck shell=bash
# Pi: setup step "base": step_base (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_base="headless"

step_base() {
  # shellcheck disable=SC1091
  . /etc/os-release
  info "OS: ${PRETTY_NAME:-unknown} ($(uname -m))"
  if [[ "$(uname -m)" != aarch64 ]]; then warn "expected a 64-bit OS (aarch64); use Raspberry Pi OS Lite (64-bit)"; fi
  if [[ "$(systemctl get-default 2>/dev/null || true)" == graphical.target ]] ||
    [[ "$(dpkg-query -W -f='${Status}' lightdm 2>/dev/null || true)" == *"ok installed"* ]]; then
    if [[ -n "$PI5_CI" ]]; then warn "desktop detected (ignored in CI)"; else
      die "a desktop is installed. Re-flash with Raspberry Pi OS Lite (64-bit) to save RAM."
    fi
  fi
  if [[ "$(hostname)" != "$HOSTNAME" ]]; then
    hostnamectl set-hostname "$HOSTNAME"
    sed -i -E "s/^127\.0\.1\.1\s+.*/127.0.1.1\t$HOSTNAME/" /etc/hosts
    changed "hostname -> $HOSTNAME"
  fi
  if [[ "$(timedatectl show -p Timezone --value 2>/dev/null || true)" != "$TZ" ]]; then
    timedatectl set-timezone "$TZ"
    changed "timezone -> $TZ"
  fi
  apt_install ca-certificates curl jq btop ufw bind9-dnsutils ethtool rsync qrencode unattended-upgrades
  put_file /etc/apt/apt.conf.d/20auto-upgrades 644 <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
  if [[ "$NET_MODE" == static ]]; then configure_static_ip; fi
  if [[ "$(cat /sys/class/net/eth0/carrier 2>/dev/null || echo 0)" != 1 ]]; then
    warn "Ethernet is not connected. Wi-Fi works, but Ethernet gives the tunnel better speed and stability."
  fi
  ok "base ready"
}

configure_static_ip() {
  have nmcli || die "NET_MODE=static needs NetworkManager (nmcli)"
  local con want cur
  con=$(nmcli -g GENERAL.CONNECTION device show "$LAN_IF" 2>/dev/null || true)
  [[ -n "$con" ]] || die "no NetworkManager connection on $LAN_IF"
  want="manual|$LAN_IP/${LAN_CIDR#*/}|$GATEWAY"
  cur="$(nmcli -g ipv4.method con show "$con")|$(nmcli -g ipv4.addresses con show "$con")|$(nmcli -g ipv4.gateway con show "$con")"
  if [[ "$cur" != "$want" ]]; then
    nmcli con mod "$con" ipv4.method manual ipv4.addresses "$LAN_IP/${LAN_CIDR#*/}" \
      ipv4.gateway "$GATEWAY" ipv4.dns "$GATEWAY"
    mark_reboot
    changed "static IP $LAN_IP on '$con' (applies after reboot)"
  fi
}

check_headless() {
  host_only headless || return 0
  local t
  t=$(systemctl get-default 2>/dev/null || true)
  if [[ "$t" == multi-user.target ]]; then report PASS headless "$t"; else
    report FAIL headless "default target is $t" "use Raspberry Pi OS Lite, or: sudo systemctl set-default multi-user.target"
  fi
}
