# shellcheck shell=bash
# Pi: setup step "tune": step_tune (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_tune="bbr ethernet radios watchdog services"

# wifi_decision : prints "yes" or "no:<reason>" for DISABLE_WIFI.
wifi_decision() {
  case "$DISABLE_WIFI" in
  yes)
    echo yes
    return
    ;;
  no)
    echo "no:DISABLE_WIFI=no"
    return
    ;;
  esac
  local carrier eth_ip server_ip iface
  carrier=$(cat "$(p /sys/class/net/eth0/carrier)" 2>/dev/null || echo 0)
  eth_ip=$(ip -o -4 addr show dev eth0 2>/dev/null | awk '{print $4; exit}' || true)
  if [[ "$carrier" != 1 || -z "$eth_ip" ]]; then
    echo "no:Ethernet is not connected"
    return
  fi
  server_ip=$(awk '{print $3}' <<<"${PI5_SSH_CONNECTION:-}")
  if [[ -n "$server_ip" ]]; then
    iface=$(ip -o -4 addr show 2>/dev/null | awk -v ip="$server_ip" '{split($4,a,"/"); if (a[1]==ip) print $2}' || true)
    if [[ "$iface" == wlan0 ]]; then
      echo "no:your SSH session is using Wi-Fi (reconnect over Ethernet, then re-run: pi5 setup tune)"
      return
    fi
  fi
  echo yes
}

# wifi_harden : the Wi-Fi connection in use gets no power saving (brcmfmac drops links with it)
# and unlimited reconnect attempts. Takes effect on its next (re)connect.
wifi_harden() {
  if [[ -n "$PI5_ROOT" ]] || ! have nmcli; then return 0; fi
  local con
  con=$(nmcli -g GENERAL.CONNECTION device show wlan0 2>/dev/null || true)
  [[ -n "$con" ]] || return 0
  if [[ "$(nmcli -g 802-11-wireless.powersave,connection.autoconnect-retries connection show "$con" | paste -sd' ')" != "disable 0" ]]; then
    nmcli connection modify "$con" 802-11-wireless.powersave disable connection.autoconnect-retries 0
    changed "Wi-Fi '$con': power saving off, reconnects without limit"
  fi
}

step_tune() {
  write_sysctl
  local cfg lines="[all]" wifi s
  cfg=$(boot_config)
  wifi=$(wifi_decision)
  if [[ -n "$cfg" ]]; then
    if is_yes "$DISABLE_BT"; then lines="$lines"$'\n'"dtoverlay=disable-bt"; fi
    if [[ "$wifi" == yes ]]; then lines="$lines"$'\n'"dtoverlay=disable-wifi"; fi
    if is_yes "$WATCHDOG"; then lines="$lines"$'\n'"dtparam=watchdog=on"; fi
    ensure_block "$cfg" "$lines" 755
    if [[ $LAST_CHANGED -eq 1 ]]; then mark_reboot; fi
  else
    info "no /boot/firmware/config.txt (not a Raspberry Pi?): skipping boot settings"
  fi
  if [[ "$wifi" == yes ]]; then ok "Wi-Fi will be off after reboot"; else
    info "Wi-Fi stays on: ${wifi#no:}"
    wifi_harden
  fi

  if is_yes "$WATCHDOG"; then
    put_file "$(p /etc/systemd/system.conf.d/pi5-watchdog.conf)" 644 <<EOF
[Manager]
RuntimeWatchdogSec=${WATCHDOG_SEC}s
RebootWatchdogSec=2min
EOF
    if [[ $LAST_CHANGED -eq 1 && -z "$PI5_ROOT" ]]; then systemctl daemon-reexec; fi
  elif [[ -f "$(p /etc/systemd/system.conf.d/pi5-watchdog.conf)" ]]; then
    rm -f "$(p /etc/systemd/system.conf.d/pi5-watchdog.conf)"
    changed "watchdog disabled"
  fi

  local svcs="$DISABLE_SERVICES"
  if is_yes "$DISABLE_BT"; then svcs="$svcs bluetooth hciuart"; fi
  for s in $svcs; do
    if unit_exists "$s.service" && { systemctl is-enabled --quiet "$s" 2>/dev/null || systemctl is-active --quiet "$s"; }; then
      systemctl disable --now "$s" >/dev/null 2>&1 || true
      changed "disabled $s"
    fi
  done

  local avahi
  avahi=$(p /etc/avahi/avahi-daemon.conf)
  if [[ -f "$avahi" ]]; then
    ini_set "$avahi" server use-ipv6 no
    local c1=$LAST_CHANGED
    ini_set "$avahi" server allow-interfaces eth0,wlan0
    if [[ $c1 -eq 1 || $LAST_CHANGED -eq 1 ]] && [[ -z "$PI5_ROOT" ]]; then systemctl restart avahi-daemon || true; fi
  fi
  ok "tuned (BBR, watchdog, radios, services)"
}

check_bbr() {
  host_only bbr || return 0
  local cc q
  cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)
  q=$(sysctl -n net.core.default_qdisc 2>/dev/null || true)
  if ! is_yes "$TCP_BBR"; then report SKIP bbr "TCP_BBR=no"; elif [[ "$cc" == bbr && "$q" == fq ]]; then
    report PASS bbr "bbr + fq"
  else
    report FAIL bbr "congestion=$cc qdisc=$q" "pi5 setup tune"
  fi
}

check_ethernet() {
  host_only ethernet || return 0
  local carrier speed
  carrier=$(cat "$(p /sys/class/net/eth0/carrier)" 2>/dev/null || echo 0)
  if [[ "$carrier" == 1 && "$LAN_IF" != eth0 ]]; then
    # Outcome, not link: a cable to a laptop has carrier but no router behind it.
    report WARN ethernet "cable has a link but the LAN is reached via $LAN_IF (no router on eth0?)" \
      "plug eth0 into the router, then: pi5 setup tune && sudo reboot"
  elif [[ "$carrier" == 1 ]]; then
    speed=$(cat "$(p /sys/class/net/eth0/speed)" 2>/dev/null || echo '?')
    if [[ "$speed" == 1000 ]]; then report PASS ethernet "link up, ${speed}Mb/s"; else
      report WARN ethernet "link up at ${speed}Mb/s (expected 1000)" "try another cable or router port"
    fi
  else
    report WARN ethernet "not connected (using Wi-Fi)" "plug in Ethernet, then: pi5 setup tune && sudo reboot"
  fi
}

pin_level() { pinctrl get "$1" 2>/dev/null | grep -oE '\| (lo|hi)' | awk '{print $2}' || true; }

check_radios() {
  host_only radios || return 0
  if ! have pinctrl; then
    report SKIP radios "pinctrl not available"
    return 0
  fi
  local bt wl
  bt=$(pin_level BT_ON)
  wl=$(pin_level WL_ON)
  if ! is_yes "$DISABLE_BT"; then report SKIP bluetooth "DISABLE_BT=no"; elif [[ "$bt" == lo ]]; then
    report PASS bluetooth "off"
  else
    report WARN bluetooth "still powered (BT_ON=$bt)" "pi5 setup tune, then reboot"
  fi
  if [[ "$wl" == lo ]]; then report PASS wifi "off (Ethernet in use)"; elif [[ "$(wifi_decision)" == yes ]]; then
    report WARN wifi "still on; will turn off after reboot" "sudo reboot (or: pi5 setup tune)"
  else
    report WARN wifi "on: $(wifi_decision | cut -d: -f2-)" "Ethernet recommended for the tunnel"
  fi
}

check_watchdog() {
  host_only watchdog || return 0
  if ! is_yes "$WATCHDOG"; then
    report SKIP watchdog "WATCHDOG=no"
    return 0
  fi
  local v
  v=$(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null || true)
  if [[ -e "$(p /dev/watchdog0)" && -n "$v" && "$v" != 0 && "$v" != infinity ]]; then
    report PASS watchdog "/dev/watchdog0, systemd pings every ${v}"
  else
    report FAIL watchdog "device or systemd runtime watchdog missing (${v:-unset})" "pi5 setup tune, then reboot"
  fi
}

check_services() {
  host_only services || return 0
  local s bad=""
  for s in $DISABLE_SERVICES; do
    if systemctl is-active --quiet "$s" 2>/dev/null; then bad="$bad $s"; fi
  done
  if [[ -z "$bad" ]]; then report PASS services "unused services off"; else
    report WARN services "still running:$bad" "pi5 setup tune"
  fi
}
