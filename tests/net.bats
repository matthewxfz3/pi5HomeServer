#!/usr/bin/env bats
load helper

setup() { setup_common; }

@test "valid_ip" {
  fn 'valid_ip 10.0.0.1 && valid_ip 255.255.255.255 && ! valid_ip 256.1.1.1 && ! valid_ip 1.2.3 && ! valid_ip auto'
  [ "$status" -eq 0 ]
}

@test "cidr_network" {
  fn 'cidr_network 10.0.0.23/24; cidr_network 192.168.1.77/16; cidr_network 172.20.5.9/32'
  [ "${lines[0]}" = 10.0.0.0/24 ]
  [ "${lines[1]}" = 192.168.0.0/16 ]
  [ "${lines[2]}" = 172.20.5.9/32 ]
}

@test "ip_in_cidr" {
  fn 'ip_in_cidr 10.0.0.99 10.0.0.0/24 && ! ip_in_cidr 10.0.1.1 10.0.0.0/24 && ip_in_cidr 8.8.8.8 0.0.0.0/0'
  [ "$status" -eq 0 ]
}

@test "net_recover: no default route -> brings up the first saved connection that works; route present -> no-op" {
  shim nmcli 'echo "$*" >>"$T/nmcli.log"
case "$*" in
  "-g NAME,TYPE,AUTOCONNECT connection show") printf "%s\n" "lo:loopback:no" "Wired connection 1:802-3-ethernet:yes" "home-wifi:802-11-wireless:yes" ;;
  *"connection up Wired connection 1") exit 4 ;;
  *"connection up home-wifi") exit 0 ;;
esac'
  shim ip 'exit 0'
  export T
  fn net_recover
  [ "$status" -eq 0 ]
  [[ "$output" == *"network back: home-wifi"* ]]
  grep -q "connection up Wired connection 1" "$T/nmcli.log"
  ! grep -q "connection up lo" "$T/nmcli.log"
  rm "$T/nmcli.log"
  shim ip 'echo "default via 10.0.0.1 dev wlan0"'
  fn net_recover
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -f "$T/nmcli.log" ]
}
