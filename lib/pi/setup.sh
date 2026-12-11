# shellcheck shell=bash
# Pi: setup framework (step runner, verify, detached systemd job) and shared step helpers.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# apt waits for the dpkg lock: a fresh Pi runs unattended-upgrades right after first boot.
# apt_get <args...> : the only way to call apt-get (waits for the dpkg lock, never prompts).
apt_get() {
  # shellcheck disable=SC2086 # APT_LOCK_WAIT is two words on purpose
  DEBIAN_FRONTEND=noninteractive apt-get $APT_LOCK_WAIT "$@" # lint:allow apt
}

# apt_install <pkg...> : install what is missing. Use real package names, not virtual
# ones (dnsutils -> bind9-dnsutils): dpkg never reports a virtual package installed.
apt_install() {
  local pkg missing=()
  for pkg in "$@"; do
    if [[ "$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)" != *"ok installed"* ]]; then
      missing+=("$pkg")
    fi
  done
  if [[ ${#missing[@]} -eq 0 ]]; then return 0; fi
  if pgrep -x unattended-upgr >/dev/null 2>&1 || pgrep -f unattended-upgrade >/dev/null 2>&1; then
    info "automatic OS updates are running; waiting for them to finish (up to 15 min)"
  fi
  if [[ $APT_UPDATED -eq 0 ]]; then
    apt_get update -qq
    APT_UPDATED=1
  fi
  apt_get install -y -qq --no-install-recommends "${missing[@]}" >/dev/null
  changed "installed ${missing[*]}"
}

unit_exists() { [[ -n "$(systemctl list-unit-files "$1" --no-legend 2>/dev/null || true)" ]]; }

boot_config() {
  local f
  for f in /boot/firmware/config.txt /boot/config.txt; do
    if [[ -f "$(p "$f")" ]]; then
      p "$f"
      return 0
    fi
  done
  return 0
}

# boot_cmdline_add <token...> : append kernel parameters to cmdline.txt (one line) if missing.
# Keeps a one-time backup and marks a reboot when it changes anything.
boot_cmdline_add() {
  local f t line
  f=$(p /boot/firmware/cmdline.txt)
  [[ -f "$f" ]] || f=$(p /boot/cmdline.txt)
  [[ -f "$f" ]] || return 0
  line=$(head -1 "$f")
  for t in "$@"; do
    [[ " $line " == *" $t "* ]] || line="$line $t"
  done
  if [[ "$line" != "$(head -1 "$f")" ]]; then
    if [[ ! -f "$f.pi5.bak" ]]; then cp -p "$f" "$f.pi5.bak"; fi
    put_file "$f" 755 < <(printf '%s\n' "$line")
    mark_reboot
  fi
}

write_sysctl() {
  local content="# Managed by pi5HomeServer
vm.swappiness = ${SWAPPINESS}
vm.page-cluster = 0"
  if is_yes "$TCP_BBR"; then
    content="$content
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr"
  fi
  if is_yes "$TCP_BBR"; then
    put_file "$(p /etc/modules-load.d/pi5.conf)" 644 < <(printf 'tcp_bbr\n')
    if [[ $LAST_CHANGED -eq 1 && -z "$PI5_ROOT" ]]; then modprobe tcp_bbr || warn "tcp_bbr module not available"; fi
  fi
  put_file "$(p /etc/sysctl.d/99-pi5.conf)" 644 < <(printf '%s\n' "$content")
  if [[ $LAST_CHANGED -eq 1 && -z "$PI5_ROOT" ]]; then sysctl -q -p /etc/sysctl.d/99-pi5.conf; fi
}

compose() {
  docker compose -f "$PI5_DIR/compose.yml" --project-directory "$PI5_DIR" -p pi5 "$@"
}

# verify_steps <step...> : run the doctor checks that belong to these steps. Advisory:
# some only pass after a reboot, and `pi5 doctor` is the gate (wizard, heartbeat).
verify_steps() {
  local checks
  checks=$(doctor_checks "$@")
  [[ -n "$checks" ]] || return 0
  printf '\n'
  log "verify: $checks"
  # shellcheck disable=SC2086 # word list
  run_checks $checks
  info "verify: $DOC_PASS pass, $DOC_WARN warn, $DOC_FAIL fail$(if [[ -f "$PI5_REBOOT_FLAG" ]]; then printf ' (reboot pending: some may pass only after it)'; fi)"
}

run_steps() {
  local s
  mkdir -p "$PI5_STATE_DIR"
  for s in "$@"; do
    printf '\n'
    log "setup: $s"
    "step_$s"
  done
  verify_steps "$@"
  printf '\n'
  ok "setup finished: $CHANGES change(s)"
  if [[ -f "$PI5_REBOOT_FLAG" ]]; then warn "reboot required to apply boot settings: sudo reboot"; fi
}

# run_detached <unit> <pi5 args...> : run in a transient systemd unit so an
# SSH drop does not kill it, while streaming its log.
run_detached() {
  local unit=$1 jpid rc=0
  shift
  if systemctl is-active --quiet "$unit"; then die "$unit is already running; watch it with: pi5 setup --attach"; fi
  journalctl -f -n0 -o cat -u "$unit" &
  jpid=$!
  sleep 0.5
  systemd-run --quiet --wait --collect --unit="$unit" \
    --setenv=PI5_FOREGROUND=1 --setenv=PI5_SSH_CONNECTION="${PI5_SSH_CONNECTION:-}" \
    --setenv=PI5_CI="$PI5_CI" --setenv=NO_COLOR=1 \
    "$PI5_DIR/pi5" "$@" || rc=$?
  sleep 1
  kill "$jpid" 2>/dev/null || true
  wait "$jpid" 2>/dev/null || true
  return $rc
}

attach_unit() {
  local unit=$1 jpid
  if systemctl is-active --quiet "$unit"; then
    journalctl -f -n 200 -o cat -u "$unit" &
    jpid=$!
    while systemctl is-active --quiet "$unit"; do sleep 2; done
    sleep 1
    kill "$jpid" 2>/dev/null || true
  else
    info "$unit is not running; last run:"
    journalctl -n 200 -o cat -u "$unit" --no-pager || true
  fi
}

can_detach() {
  [[ -z "${PI5_FOREGROUND:-}" && -z "$PI5_ROOT" && -d /run/systemd/system ]] && have systemd-run
}

cmd_setup() {
  local steps=() s
  for s in "$@"; do
    case "$s" in
    --attach)
      attach_unit pi5-setup
      return
      ;;
    --foreground) PI5_FOREGROUND=1 ;;
    -*) die "unknown option $s" ;;
    *)
      [[ " $PI5_SETUP_STEPS " == *" $s "* ]] || die "unknown step '$s' (steps: $PI5_SETUP_STEPS)"
      steps+=("$s")
      ;;
    esac
  done
  if [[ ${#steps[@]} -eq 0 ]]; then read -r -a steps <<<"$PI5_SETUP_STEPS"; fi
  need_root setup
  if can_detach; then
    run_detached pi5-setup setup "${steps[@]}"
  else
    run_steps "${steps[@]}"
  fi
}
