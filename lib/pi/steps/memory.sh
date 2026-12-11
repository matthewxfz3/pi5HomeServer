# shellcheck shell=bash
# Pi: setup step "memory": step_memory (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_memory="zram swappiness"

step_memory() {
  # Raspberry Pi OS (trixie) rpi-swap defaults to "zram+file": idle pages get written back to
  # /var/swap on the SD card by a timer. Keep swap in RAM only.
  if [[ -d "$(p /etc/rpi)" ]] && unit_exists rpi-zram-writeback.service; then
    put_file "$(p /etc/rpi/swap.conf.d/90-pi5.conf)" 644 <<'EOF'
# pi5HomeServer: compressed swap in RAM only, no writeback to the SD card.
[Main]
Mechanism=zram
EOF
    if [[ $LAST_CHANGED -eq 1 ]]; then mark_reboot; fi
  fi
  if grep -q '^/dev/zram' /proc/swaps; then
    ok "zram swap active (provided by the OS)"
  else
    if unit_exists dphys-swapfile.service; then
      dphys-swapfile swapoff 2>/dev/null || true
      systemctl disable --now dphys-swapfile >/dev/null 2>&1 || true
      changed "disabled SD-card swap file (dphys-swapfile)"
    fi
    apt_install systemd-zram-generator
    put_file "$(p /etc/systemd/zram-generator.conf)" 644 <<EOF
[zram0]
zram-size = ram * ${ZRAM_PERCENT} / 100
compression-algorithm = ${ZRAM_ALGO}
swap-priority = 100
EOF
    systemctl daemon-reload
    systemctl start systemd-zram-setup@zram0.service 2>/dev/null || mark_reboot
  fi
  if unit_exists dphys-swapfile.service && systemctl is-enabled --quiet dphys-swapfile 2>/dev/null; then
    dphys-swapfile swapoff 2>/dev/null || true
    systemctl disable --now dphys-swapfile >/dev/null 2>&1 || true
    changed "disabled SD-card swap file (zram is used instead)"
  fi
  write_sysctl
  ok "memory tuned"
}

check_zram() {
  host_only zram || return 0
  local other
  if grep -q '^/dev/zram' "$(p /proc/swaps)" 2>/dev/null; then
    other=$(awk 'NR>1 && $1 !~ /^\/dev\/zram/ {print $1}' "$(p /proc/swaps)")
    local bd
    bd=$(cat "$(p /sys/block/zram0/backing_dev)" 2>/dev/null || true)
    if [[ -n "$other" ]]; then
      report WARN zram "zram active, but SD-card swap also active: $other" "pi5 setup memory"
    elif [[ -n "$bd" && "$bd" != none ]]; then
      report WARN zram "zram writes idle pages back to the SD card ($bd)" "pi5 setup memory, then reboot"
    else
      report PASS zram "$(awk '/^\/dev\/zram/{printf "%s %d MB", $1, $3/1024}' "$(p /proc/swaps)")"
    fi
  else
    report FAIL zram "no zram swap" "pi5 setup memory (then reboot)"
  fi
}

check_swappiness() {
  host_only swappiness || return 0
  local v
  v=$(sysctl -n vm.swappiness 2>/dev/null || true)
  if [[ "$v" == "$SWAPPINESS" ]]; then report PASS swappiness "$v"; else
    report FAIL swappiness "is ${v:-?}, want $SWAPPINESS" "pi5 setup memory"
  fi
}
