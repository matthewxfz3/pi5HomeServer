# shellcheck shell=bash
# Pi: debug bundle, bench.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

cmd_debug() {
  [[ "${1:-}" == bundle ]] || die "usage: pi5 debug bundle"
  need_root debug
  local dir ts file k v f content
  ts=$(date +%Y%m%d-%H%M%S)
  dir=$(mktemp -d)
  log "Collecting diagnostics"
  {
    DOC_QUIET=0
    cmd_doctor || true
  } >"$dir/doctor.txt" 2>&1
  PI5_MONITOR=1 cmd_status >"$dir/status.txt" 2>&1 || true
  cmd_config show >"$dir/config.txt" 2>&1 || true
  compose ps -a >"$dir/compose-ps.txt" 2>&1 || true
  compose logs --tail 300 >"$dir/compose-logs.txt" 2>&1 || true
  journalctl -b -p warning -n 300 --no-pager >"$dir/journal-warnings.txt" 2>&1 || true
  journalctl -u pi5-setup -n 300 --no-pager -o cat >"$dir/last-setup.txt" 2>&1 || true
  ufw status verbose >"$dir/ufw.txt" 2>&1 || true
  iptables -S DOCKER-USER >>"$dir/ufw.txt" 2>&1 || true
  {
    ip -br addr
    ip route
  } >"$dir/network.txt" 2>&1 || true
  {
    free -m
    cat /proc/swaps
    zramctl 2>/dev/null
    df -h
  } >"$dir/resources.txt" 2>&1 || true
  dmesg 2>/dev/null | tail -150 >"$dir/dmesg.txt" || true
  {
    vc get_throttled
    vc measure_temp
    cat "$(boot_config)" 2>/dev/null
  } >"$dir/hardware.txt" 2>&1 || true
  # Redact every secret value.
  for k in $(conf_keys); do
    is_secret_key "$k" || continue
    v=${!k-}
    [[ -n "$v" ]] || continue
    for f in "$dir"/*.txt; do
      content=$(cat "$f")
      printf '%s\n' "${content//"$v"/<redacted:$k>}" >"$f"
    done
  done
  file="/tmp/pi5-debug-$ts.tar.gz"
  tar -czf "$file" -C "$dir" .
  rm -rf "$dir"
  ok "bundle: $file (secrets redacted)"
  printf 'PI5_FETCH:%s\n' "$file"
}

cmd_bench() {
  log "Resources"
  free -m | awk '/^Mem:/{printf "    RAM used %d MB of %d MB\n",$3,$2}'
  printf '    load %s, temp %s°C\n' "$(cut -d' ' -f1-3 /proc/loadavg)" "$(cpu_temp)"
  log "Pi-hole query latency (5 queries)"
  local i total=0 t
  for i in 1 2 3 4 5; do
    t=$(dig +time=2 +tries=1 "example$i.com" @"$LAN_IP" 2>/dev/null | awk '/Query time/{print $4}')
    total=$((total + ${t:-0}))
  done
  printf '    average %s ms\n' $((total / 5))
  log "Internet throughput from the Pi (the tunnel cannot be faster than UPLOAD)"
  local down up
  down=$(curl -s -o /dev/null -m 30 -w '%{speed_download}' 'https://speed.cloudflare.com/__down?bytes=50000000' || echo 0)
  up=$(head -c 20000000 /dev/zero | curl -s -o /dev/null -m 30 -w '%{speed_upload}' --data-binary @- https://speed.cloudflare.com/__up || echo 0)
  awk -v d="$down" -v u="$up" 'BEGIN{printf "    download %.1f Mbit/s\n    upload   %.1f Mbit/s\n", d*8/1e6, u*8/1e6}'
}
