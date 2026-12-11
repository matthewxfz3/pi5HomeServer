# shellcheck shell=bash
# Pi: tunnel usage history for the dashboard (ENABLE_HOMEPAGE). Once a minute it records
# Xray connections, online sessions, traffic and tunnel DNS queries; the last 6 hours
# live in RAM (/run) and are served on 127.0.0.1 only, for Homepage.

XRAY_API=127.0.0.1:10085 # templates/xray.json.tmpl "api"
TSTATS_PORT=9101         # templates/pi5-stats-http.service
TSTATS_POINTS=360        # 6 h of 1-minute samples

tstats_dir() { p /run/pi5-stats; }

xray_api() { docker exec xray xray api "$@" --server="$XRAY_API" 2>/dev/null; }

# tstats_sample : prints "<epoch> <conns> <online> <up bytes> <down bytes> <dns queries>".
tstats_sample() {
  local ts conns online=0 up down dns c n traffic
  ts=$(date +%s)
  # Established TCP sessions on the tunnel port (clients and REALITY probes alike).
  conns=$({ ss -Htn state established "( sport = :$XRAY_PORT )" 2>/dev/null || true; } | wc -l | tr -d ' ')
  # Traffic since the previous sample: -reset zeroes the counters.
  traffic=$(xray_api statsquery -pattern 'user>>>' -reset || true)
  [[ -n "$traffic" ]] || traffic='{}'
  up=$(jq -r '[.stat[]? | select(.name | endswith(">>>uplink")) | (.value // 0 | tonumber)] | add // 0' <<<"$traffic" 2>/dev/null || echo 0)
  down=$(jq -r '[.stat[]? | select(.name | endswith(">>>downlink")) | (.value // 0 | tonumber)] | add // 0' <<<"$traffic" 2>/dev/null || echo 0)
  for c in $(client_names); do
    n=$(xray_api statsonline -email "$c" | jq -r '.stat.value // 0' 2>/dev/null || echo 0)
    online=$((online + ${n:-0}))
  done
  # Tunnel DNS reaches Pi-hole from the Pi's own address (the Pi itself resolves via the
  # router). Pi-hole writes its database once a minute, so count the minute before last.
  dns=$(docker exec pihole pihole-FTL sqlite3 /etc/pihole/pihole-FTL.db \
    "SELECT count(*) FROM queries WHERE client='$LAN_IP' AND timestamp >= $((ts - 120)) AND timestamp < $((ts - 60))" 2>/dev/null | tr -d '\r' || true)
  [[ "$dns" =~ ^[0-9]+$ ]] || dns=0
  printf '%s %s %s %s %s %s\n' "$ts" "${conns:-0}" "$online" "${up:-0}" "${down:-0}" "$dns"
}

# tstats_record <line> : append a sample, keep the last TSTATS_POINTS, rewrite tunnel.json.
tstats_record() {
  local dir tsv tmp
  dir=$(tstats_dir)
  tsv="$dir/tunnel.tsv"
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.tmp.XXXXXX")
  {
    cat "$tsv" 2>/dev/null || true
    printf '%s\n' "$1"
  } | tail -n "$TSTATS_POINTS" >"$tmp"
  mv "$tmp" "$tsv"
  tmp=$(mktemp "$dir/.tmp.XXXXXX")
  jq -Rn '[inputs | split(" ") | map(tonumber)] as $p | ($p[-1] // [0,0,0,0,0,0]) as $l |
    { updated: $l[0], columns: ["t","conns","online","up","down","dns"],
      now: { conns: $l[1], online: $l[2], up: $l[3], down: $l[4], dns: $l[5] },
      points: $p }' "$tsv" >"$tmp"
  chmod 644 "$tmp"
  mv "$tmp" "$dir/tunnel.json"
}

# pi5 tunnel-stats [--daemon] : print the recorded history (JSON), or sample once a minute.
cmd_tunnel_stats() {
  if [[ "${1:-}" == --daemon ]]; then
    while :; do
      tstats_record "$(tstats_sample)"
      sleep 60
    done
  fi
  cat "$(tstats_dir)/tunnel.json" 2>/dev/null || die "no tunnel stats yet (needs ENABLE_HOMEPAGE=yes; pi5 setup stack)"
}

# Called by step_stack: start or stop the sampler and the localhost-only server.
tstats_units() {
  local u changed=0
  export PI5_DIR TSTATS_PORT
  for u in pi5-tunnel-stats.service pi5-stats-http.service; do
    put_file "$(p /etc/systemd/system/$u)" 644 < <(render "$PI5_DIR/templates/$u")
    changed=$((changed + LAST_CHANGED))
  done
  if [[ $changed -gt 0 ]]; then systemctl daemon-reload; fi
  if is_yes "$ENABLE_HOMEPAGE"; then
    systemctl enable --quiet --now pi5-stats-http.service pi5-tunnel-stats.service
    # Always restart the sampler: it runs this repo's code, which setup may just have updated.
    systemctl restart pi5-tunnel-stats.service
    if [[ $changed -gt 0 ]]; then systemctl restart pi5-stats-http.service; fi
  else
    systemctl disable --quiet --now pi5-tunnel-stats.service pi5-stats-http.service 2>/dev/null || true
  fi
}

check_tunnel_stats() {
  is_yes "$ENABLE_HOMEPAGE" || return 0
  local j age
  j=$(curl -fsS -m 5 "http://127.0.0.1:$TSTATS_PORT/tunnel.json" 2>/dev/null || true)
  age=$(($(date +%s) - $(jq -r '.updated // 0' <<<"${j:-null}" 2>/dev/null || echo 0)))
  if [[ -z "$j" ]]; then
    report FAIL tunnel-stats "nothing served on 127.0.0.1:$TSTATS_PORT" "pi5 logs tunnel-stats ; pi5 setup stack"
  elif [[ $age -gt 180 ]]; then
    report WARN tunnel-stats "last sample ${age}s ago" "pi5 logs tunnel-stats"
  else
    report PASS tunnel-stats "$(jq -r '.now | "\(.conns) connections, \(.online) online, \(.dns) DNS/min"' <<<"$j")"
  fi
}
