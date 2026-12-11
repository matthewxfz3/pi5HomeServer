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
