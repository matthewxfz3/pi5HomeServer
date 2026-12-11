# shellcheck shell=bash
# Pi: doctor framework and system-wide checks. Step checks live with their step in steps/.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

DOC_PASS=0 DOC_WARN=0 DOC_FAIL=0 DOC_SKIP=0 DOC_QUIET=0 DOC_CI=0

report() {
  local st=$1 name=$2 detail=${3:-} hint=${4:-} color
  case "$st" in
  PASS)
    DOC_PASS=$((DOC_PASS + 1))
    color=$C_GRN
    ;;
  WARN)
    DOC_WARN=$((DOC_WARN + 1))
    color=$C_YEL
    ;;
  FAIL)
    DOC_FAIL=$((DOC_FAIL + 1))
    color=$C_RED
    ;;
  SKIP)
    DOC_SKIP=$((DOC_SKIP + 1))
    color=$C_DIM
    ;;
  esac
  if [[ $DOC_QUIET -eq 1 && ("$st" == PASS || "$st" == SKIP) ]]; then return 0; fi
  printf '%s%-4s%s  %-20s %s\n' "$color" "$st" "$C_OFF" "$name" "$detail"
  if [[ -n "$hint" && "$st" != PASS && "$st" != SKIP ]]; then printf '      fix: %s\n' "$hint"; fi
}

# host_only <name> : skip checks that need a real, fully set-up Pi when in CI.
host_only() {
  if [[ $DOC_CI -eq 1 ]]; then
    report SKIP "$1" "(CI)"
    return 1
  fi
}

check_power() {
  host_only power || return 0
  local thr temp
  thr=$(vc get_throttled)
  temp=$(cpu_temp)
  if [[ -z "$thr" ]]; then report SKIP throttling "vcgencmd not available"; elif [[ "$thr" == "throttled=0x0" ]]; then
    report PASS throttling "0x0"
  else
    report FAIL throttling "$thr" "use the official 27W PSU and the Active Cooler"
  fi
  if [[ -z "$temp" ]]; then report SKIP temperature "unknown"; elif [[ $temp -lt $TEMP_WARN ]]; then
    report PASS temperature "${temp}°C"
  else
    report WARN temperature "${temp}°C (>= ${TEMP_WARN})" "check the Active Cooler and airflow"
  fi
}

check_governor() {
  host_only governor || return 0
  local g
  g=$(cat "$(p /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)" 2>/dev/null || true)
  case "$g" in
  ondemand | schedutil) report PASS governor "$g" ;;
  "") report SKIP governor "unknown" ;;
  *) report WARN governor "$g" "keep the default (ondemand) so the Pi clocks down when idle" ;;
  esac
}

check_lan_ip() {
  if valid_ip "$LAN_IP" && [[ "$(ip -o -4 addr show 2>/dev/null || true)" == *" $LAN_IP/"* ]]; then
    report PASS lan-ip "$LAN_IP on $LAN_IF ($LAN_CIDR)"
  else
    report FAIL lan-ip "LAN_IP=$LAN_IP is not on this host" "set LAN_IP=auto, or fix the DHCP reservation"
  fi
}

check_disk() {
  local pct
  pct=$(df -P / | awk 'NR==2{gsub("%","",$5); print $5}')
  if [[ $pct -lt $DISK_WARN ]]; then report PASS disk "${pct}% used"; else
    report WARN disk "${pct}% used" "docker system prune ; pi5 logs to find noisy services"
  fi
}

check_reboot() {
  if [[ -f "$PI5_REBOOT_FLAG" ]]; then report WARN reboot "reboot pending" "sudo reboot"; else report PASS reboot "none pending"; fi
}

# Checks not tied to one setup step (hardware, network, disk, pending reboot).
SYSTEM_CHECKS="power governor lan_ip disk reboot"

# doctor_checks [step...] : checks for the given steps (default: all), in setup order,
# then the system checks when no steps are given.
doctor_checks() {
  local s v out="" steps="${*:-$PI5_SETUP_STEPS}"
  for s in $steps; do
    v="STEP_CHECKS_$s"
    out="$out ${!v-}"
  done
  if [[ $# -eq 0 ]]; then out="$out $SYSTEM_CHECKS"; fi
  # shellcheck disable=SC2086 # collapse whitespace
  echo $out
}

# run_checks <check...> : run checks and tally; never exits on a failing check.
run_checks() {
  local c
  DOC_PASS=0 DOC_WARN=0 DOC_FAIL=0 DOC_SKIP=0
  if [[ -n "$PI5_CI" ]]; then DOC_CI=1; fi
  for c in "$@"; do "check_$c" || true; done
}

cmd_doctor() {
  local a
  for a in "$@"; do
    case "$a" in
    --quiet) DOC_QUIET=1 ;;
    --ci) DOC_CI=1 ;;
    *) die "usage: pi5 doctor [--quiet] [--ci]" ;;
    esac
  done
  if [[ $DOC_QUIET -eq 0 ]]; then log "pi5 doctor ($(hostname), $(date '+%F %T'))"; fi
  # shellcheck disable=SC2086 # word list; DOCTOR_CHECKS overrides (tests, debugging)
  run_checks ${DOCTOR_CHECKS:-$(doctor_checks)}
  printf '%s%d pass, %d warn, %d fail%s\n' "$C_BLD" "$DOC_PASS" "$DOC_WARN" "$DOC_FAIL" "$C_OFF"
  [[ $DOC_FAIL -eq 0 ]]
}
