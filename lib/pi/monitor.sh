# shellcheck shell=bash
# Pi: status, monitor, logs.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

vc() { if have vcgencmd; then vcgencmd "$@" 2>/dev/null || true; fi; }

cpu_temp() {
  local t
  t=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || true)
  if [[ -n "$t" ]]; then printf '%s\n' $((t / 1000)); fi
}

public_ip() { curl -fsS -m 5 https://api.ipify.org 2>/dev/null || true; }

cmd_status() {
  local model temp thr
  model=$({ tr -d '\0' </proc/device-tree/model; } 2>/dev/null || uname -m) # not a Pi: CI
  temp=$(cpu_temp)
  thr=$(vc get_throttled)
  printf '%s%s%s  %s  up %s\n' "$C_BLD" "$(hostname)" "$C_OFF" "$model" "$(uptime -p 2>/dev/null | sed 's/^up //')"
  printf 'CPU      load %s   temp %s°C   %s\n' "$(cut -d' ' -f1-3 /proc/loadavg)" "${temp:-?}" "${thr:-}"
  free -m | awk '/^Mem:/{printf "Memory   %d/%d MB used, %d MB available\n",$3,$2,$7} /^Swap:/{printf "Swap     %d/%d MB used\n",$3,$2}'
  if have zramctl; then zramctl --noheadings -o NAME,DISKSIZE,DATA,COMPR 2>/dev/null | awk '{printf "zram     %s size %s, %s stored, %s compressed\n",$1,$2,$3,$4}'; fi
  df -h / | awk 'NR==2{printf "Disk     %s/%s used (%s)\n",$3,$2,$5}'
  printf 'Network  %s %s  (gateway %s)\n' "$LAN_IF" "$LAN_IP" "$GATEWAY"
  if have docker; then
    printf '\n'
    docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' 2>/dev/null || true
    docker ps -a --format '{{.Names}}: {{.Status}}' 2>/dev/null | sed 's/^/  /' || true
  fi
  printf '\n'
  if [[ -z "${PI5_MONITOR:-}" ]]; then
    local pub ddns host
    pub=$(public_ip)
    host=$(public_host)
    printf 'Public   %s' "${pub:-unknown}"
    if [[ -n "$host" ]]; then
      ddns=$(dig +short "$host" @8.8.8.8 2>/dev/null | tail -1 || true)
      if [[ "$ddns" == "$pub" ]]; then printf '  (%s ✓)\n' "$host"; else printf '  (%s -> %s ✗)\n' "$host" "${ddns:-?}"; fi
    else
      printf '\n'
    fi
  fi
  printf 'Heartbeat %s\n' "$(cat "$PI5_STATE_DIR/heartbeat" 2>/dev/null || echo 'never')"
  if [[ -f "$PI5_REBOOT_FLAG" ]]; then warn "reboot required"; fi
}

cmd_monitor() {
  local every=${1:-5}
  export PI5_MONITOR=1
  while :; do
    clear
    cmd_status
    printf '\n(refresh every %ss, Ctrl-C to exit)\n' "$every"
    sleep "$every"
  done
}

cmd_logs() {
  local svc=${1:-} follow=""
  if [[ "$svc" == -f ]]; then
    follow=-f
    svc=${2:-}
  elif [[ "${2:-}" == -f ]]; then
    follow=-f
  fi
  case "$svc" in
  "") compose logs --tail 50 $follow ;;
  setup | update | heartbeat | ddns | tunnel-stats) journalctl -u "pi5-$svc" -n 100 --no-pager -o cat $follow ;;
  ssh | fail2ban | docker) journalctl -u "$svc" -n 100 --no-pager $follow ;;
  *) compose logs --tail 100 $follow "$svc" ;;
  esac
}
