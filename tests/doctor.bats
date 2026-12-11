#!/usr/bin/env bats
load helper

setup() {
  setup_common
  export PI5_MODE=node
}

# doc <checks> [extra code] : run selected doctor checks.
doc() { fn "DOCTOR_CHECKS='$1'; ${2:-}cmd_doctor"; }

@test "bbr: pass when bbr+fq, fail otherwise" {
  shim sysctl 'case "$2" in net.ipv4.tcp_congestion_control) echo bbr;; net.core.default_qdisc) echo fq;; esac'
  doc bbr
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  bbr"* ]]
  shim sysctl 'case "$2" in net.ipv4.tcp_congestion_control) echo cubic;; net.core.default_qdisc) echo pfifo_fast;; esac'
  doc bbr
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  bbr"* && "$output" == *"fix: pi5 setup tune"* ]]
}

@test "swappiness must match config" {
  shim sysctl 'echo 60'
  doc swappiness
  [ "$status" -eq 1 ]
  [[ "$output" == *"is 60, want 100"* ]]
}

@test "throttling: 0x0 passes, anything else fails" {
  shim vcgencmd 'echo throttled=0x0'
  doc power
  [[ "$output" == *"PASS  throttling"* ]]
  shim vcgencmd 'echo throttled=0x50005'
  doc power
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  throttling"*"27W"* ]]
}

@test "firewall: only XRAY_PORT may be open to Anywhere (comments tolerated)" {
  conf LAN_CIDR=10.0.0.0/24
  shim ufw 'cat <<OUT
Status: active

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW       10.0.0.0/24                # pi5 ssh
443/tcp                    ALLOW       Anywhere                   # pi5 xray (public)
53                         ALLOW       10.0.0.0/24                # pi5 dns
443/tcp (v6)               ALLOW       Anywhere (v6)              # pi5 xray (public)
OUT'
  shim iptables 'echo "-A DOCKER-USER -s 10.0.0.0/24 -j RETURN"'
  doc firewall
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  firewall"* && "$output" == *"PASS  docker-user"* ]]
  shim ufw 'printf "Status: active\n\n22/tcp ALLOW Anywhere # oops\n443/tcp ALLOW Anywhere\n"'
  doc firewall
  [ "$status" -eq 1 ]
  [[ "$output" == *"open to anywhere: 22"* ]]
}

@test "radios: Wi-Fi WARN (not FAIL) when Ethernet is down" {
  shim pinctrl 'case "$2" in BT_ON) echo "45: op dl | lo // BT_ON";; WL_ON) echo "44: op dh | hi // WL_ON";; esac'
  shim ip 'exit 0'
  mkdir -p "$T/root/sys/class/net/eth0"
  echo 0 >"$T/root/sys/class/net/eth0/carrier"
  run bash -c "export PI5_ROOT='$T/root'; source '$REPO/pi5'; load_conf; DOCTOR_CHECKS=radios; cmd_doctor"
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  bluetooth"* ]]
  [[ "$output" == *"WARN  wifi"*"Ethernet is not connected"* ]]
}

@test "--ci skips hardware checks" {
  doc "zram power radios watchdog" "DOC_CI=1; "
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP  zram"* && "$output" == *"0 fail"* ]]
}

@test "--quiet prints only problems" {
  shim sysctl 'case "$2" in vm.swappiness) echo 100;; esac'
  fn "DOCTOR_CHECKS='swappiness reboot'; cmd_doctor --quiet"
  [ "$status" -eq 0 ]
  [[ "$output" != *"PASS"* ]]
  [[ "$output" == *"2 pass, 0 warn, 0 fail"* ]]
}

@test "heartbeat: pings the URL when healthy, /fail with details when not" {
  conf HEALTHCHECK_URL=https://hc.example/abc
  shim curl 'echo "$@" >>"'"$T"'/curl.log"'
  shim sysctl 'echo 100'
  fn "DOCTOR_CHECKS=swappiness; cmd_heartbeat"
  [ "$status" -eq 0 ]
  grep -q 'https://hc.example/abc$' "$T/curl.log"
  ! grep -q '/fail' "$T/curl.log"
  grep -q ' ok$' "$PI5_STATE_DIR/heartbeat"

  : >"$T/curl.log"
  shim sysctl 'echo 1'
  fn "DOCTOR_CHECKS=swappiness; cmd_heartbeat"
  grep -q 'https://hc.example/abc/fail$' "$T/curl.log"
  grep -q 'is 1, want 100' "$T/curl.log" # failure details are sent in the body
  grep -q ' FAIL$' "$PI5_STATE_DIR/heartbeat"
}

@test "heartbeat without URL just records locally" {
  shim curl 'echo called >>"'"$T"'/curl.log"'
  shim sysctl 'echo 100'
  fn "DOCTOR_CHECKS=swappiness; cmd_heartbeat"
  [ "$status" -eq 0 ]
  [ ! -f "$T/curl.log" ]
}

@test "ddns: router-updated name is checked against the public IP" {
  conf DUCKDNS_SUBDOMAIN=myhome
  shim curl 'echo 203.0.113.7'
  shim dig 'echo 203.0.113.7'
  doc ddns
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  ddns"*"(updated by router)"* ]]
  shim dig 'echo 198.51.100.1'
  doc ddns
  [ "$status" -eq 1 ]
  [[ "$output" == *"check DuckDNS on your router"* ]]
}

@test "ssh: must listen on SSH_PORT, warn if still on 22" {
  shim ss 'if [[ "$*" == *":52022"* || "$*" == *":22"* ]]; then echo "LISTEN 0 128 0.0.0.0:x"; fi'
  doc ssh
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  ssh"*"52022"* && "$output" == *"WARN  ssh-port-22"* ]]
  shim ss 'exit 0'
  doc ssh
  [ "$status" -eq 1 ]
}

@test "zram: warns when idle pages are written back to the SD card" {
  R="$T/root"
  mkdir -p "$R/proc" "$R/sys/block/zram0"
  printf 'Filename Type Size Used Priority\n/dev/zram0 partition 2097136 0 100\n' >"$R/proc/swaps"
  echo /dev/loop0 >"$R/sys/block/zram0/backing_dev"
  export PI5_ROOT="$R"
  doc zram
  [[ "$output" == *"WARN  zram"*"back to the SD card"* ]]
  echo none >"$R/sys/block/zram0/backing_dev"
  doc zram
  [[ "$output" == *"PASS  zram"* ]]
}

@test "ethernet: link without the LAN on eth0 is a warning, not a pass" {
  R="$T/root"
  mkdir -p "$R/sys/class/net/eth0"
  echo 1 >"$R/sys/class/net/eth0/carrier"
  echo 1000 >"$R/sys/class/net/eth0/speed"
  export PI5_ROOT="$R"
  doc ethernet "LAN_IF=wlan0; "
  [[ "$output" == *"WARN  ethernet"*"via wlan0"* ]]
  doc ethernet "LAN_IF=eth0; "
  [[ "$output" == *"PASS  ethernet"*"1000Mb/s"* ]]
}

@test "containers: starting is a warning, unhealthy or missing is a failure" {
  shim docker 'case "$1" in inspect) case "${@: -1}" in xray) echo running;; pihole) echo "${PIHOLE_ST:-running/starting}";; esac;; stats) echo "1.0% (5MiB / 128MiB)";; esac'
  doc containers
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN  container:pihole"*"still starting"* && "$output" == *"PASS  container:xray"* ]]
  PIHOLE_ST=running/unhealthy doc containers
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL  container:pihole"*"running/unhealthy"* ]]
}

@test "mem-limits: fail when the memory cgroup is off, pass when on" {
  R="$T/root"
  mkdir -p "$R/sys/fs/cgroup" "$R/boot/firmware"
  echo "cpuset cpu io pids" >"$R/sys/fs/cgroup/cgroup.controllers"
  echo "console=tty1 root=PARTUUID=x rootwait" >"$R/boot/firmware/cmdline.txt"
  export PI5_ROOT="$R"
  doc mem_limits
  [ "$status" -eq 1 ] && [[ "$output" == *"FAIL  mem-limits"* ]]
  echo "console=tty1 rootwait cgroup_enable=memory" >"$R/boot/firmware/cmdline.txt"
  doc mem_limits
  [[ "$output" == *"WARN  mem-limits"*"until reboot"* ]]
  echo "cpuset cpu io memory pids" >"$R/sys/fs/cgroup/cgroup.controllers"
  shim docker 'case "$1" in ps) echo id1 id2;; inspect) echo "134217728 /xray"; echo "${PIHOLE_MEM:-268435456} /pihole";; esac'
  doc mem_limits
  [[ "$output" == *"PASS  mem-limits"* ]]
  # Containers created while the cgroup was off keep no limit after the reboot.
  PIHOLE_MEM=0 doc mem_limits
  [ "$status" -eq 1 ] && [[ "$output" == *"FAIL  mem-limits"*"no memory limit on: pihole ("* ]]
}

@test "beszel: pass when the agent is up, warn while pending, fail on bad login; silent when off" {
  conf ENABLE_BESZEL=yes BESZEL_PASS=pw
  shim curl 'case "$*" in
    *auth-with-password*) [[ -n "${BZ_LOGIN_FAIL:-}" ]] && exit 22; echo "{\"token\":\"t\",\"record\":{\"id\":\"u1\"}}";;
    *systems/records*) echo "{\"items\":[{\"name\":\"pi5\",\"status\":\"${BZ_ST:-up}\",\"info\":{\"cpu\":1.5,\"mp\":9.6,\"dp\":2.3}}]}";;
    esac'
  doc beszel "LAN_IP=10.0.0.5; "
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS  beszel"*"cpu 1.5%, mem 9.6%, disk 2.3%"* ]]
  BZ_ST=pending doc beszel "LAN_IP=10.0.0.5; "
  [[ "$output" == *"WARN  beszel"* ]]
  BZ_ST=down doc beszel "LAN_IP=10.0.0.5; "
  [ "$status" -eq 1 ] && [[ "$output" == *"FAIL  beszel"*"'down'"* ]]
  BZ_LOGIN_FAIL=1 doc beszel "LAN_IP=10.0.0.5; "
  [ "$status" -eq 1 ] && [[ "$output" == *"FAIL  beszel"*"refused login"* ]]
  : >"$PI5_LOCAL_CONF"
  doc beszel "LAN_IP=10.0.0.5; "
  [ "$status" -eq 0 ] && [[ "$output" != *beszel* ]]
}

@test "homepage: pass when the dashboard answers, fail when not" {
  conf ENABLE_BESZEL=yes ENABLE_HOMEPAGE=yes
  shim curl '[[ -z "${HP_DOWN:-}" ]]'
  doc homepage "LAN_IP=10.0.0.5; "
  [ "$status" -eq 0 ] && [[ "$output" == *"PASS  homepage"*"http://10.0.0.5:3000"* ]]
  HP_DOWN=1 doc homepage "LAN_IP=10.0.0.5; "
  [ "$status" -eq 1 ] && [[ "$output" == *"FAIL  homepage"*"pi5 logs homepage"* ]]
}
