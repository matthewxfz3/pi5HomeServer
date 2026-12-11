#!/usr/bin/env bats
load helper

setup() {
  setup_common
  export PI5_MODE=node PI5_ROOT="$T/root"
  fill_secrets
}

@test "tunnel-stats: one sample counts connections, online sessions, traffic and tunnel DNS" {
  shim ss 'printf "ESTAB 0 0 10.0.0.5:443 1.2.3.4:5000\nESTAB 0 0 10.0.0.5:443 1.2.3.4:5001\nESTAB 0 0 10.0.0.5:443 5.6.7.8:6000\n"'
  # Xray's JSON API prints int64 counters as strings.
  shim docker 'case "$*" in
    *statsquery*) echo "{\"stat\":[{\"name\":\"user>>>phone>>>traffic>>>uplink\",\"value\":\"1000\"},{\"name\":\"user>>>phone>>>traffic>>>downlink\",\"value\":\"3000\"},{\"name\":\"user>>>laptop>>>traffic>>>downlink\"}]}";;
    *statsonline*) echo "{\"stat\":{\"name\":\"x\",\"value\":2}}";;
    *pihole-FTL*) [[ "$*" == *"client='"'"'10.0.0.5'"'"'"* ]] && echo 17;;
    esac'
  fn "LAN_IP=10.0.0.5; tstats_sample"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]{10}\ 3\ 4\ 1000\ 3000\ 17$ ]]
}

@test "tunnel-stats: Xray or Pi-hole down gives zeros, not a crash" {
  shim ss 'exit 1'
  shim docker 'exit 1'
  fn "LAN_IP=10.0.0.5; tstats_sample"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]{10}\ 0\ 0\ 0\ 0\ 0$ ]]
}

@test "tunnel-stats: keeps the last 6 hours and serves them as JSON" {
  fn "for i in \$(seq 1 400); do tstats_record \"\$((1700000000 + i * 60)) \$i 1 10 20 5\"; done; cmd_tunnel_stats"
  [ "$status" -eq 0 ]
  [ "$(jq '.points | length' <<<"$output")" = 360 ]
  [ "$(jq -c '[.points[0][1], .now.conns, .now.dns, .updated]' <<<"$output")" = "[41,400,5,1700024000]" ]
  [ "$(wc -l <"$T/root/run/pi5-stats/tunnel.tsv" | tr -d ' ')" = 360 ]
}
