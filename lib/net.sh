# shellcheck shell=bash
# IPv4 math in pure bash. Shared; bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

valid_ip() {
  local ip=$1 o
  [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
    [[ $((10#$o)) -le 255 ]] || return 1
  done
}

valid_cidr() {
  local bits=${1#*/}
  [[ "$1" == */* ]] && valid_ip "${1%/*}" && [[ "$bits" =~ ^[0-9]{1,2}$ ]] && [[ $bits -le 32 ]]
}

ip2int() {
  local IFS=. a b c d
  read -r a b c d <<<"$1"
  printf '%s\n' $(((a << 24) + (b << 16) + (c << 8) + d))
}

int2ip() {
  local n=$1
  printf '%s.%s.%s.%s\n' $(((n >> 24) & 255)) $(((n >> 16) & 255)) $(((n >> 8) & 255)) $((n & 255))
}

cidr_mask() {
  local bits=$1
  if [[ $bits -eq 0 ]]; then printf '0\n'; else printf '%s\n' $(((0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF)); fi
}

cidr_network() {
  local ip=${1%/*} bits=${1#*/} mask
  mask=$(cidr_mask "$bits")
  printf '%s/%s\n' "$(int2ip $(($(ip2int "$ip") & mask)))" "$bits"
}

ip_in_cidr() {
  local ip=$1 net=${2%/*} bits=${2#*/} mask
  valid_ip "$ip" && valid_cidr "$2" || return 1
  mask=$(cidr_mask "$bits")
  [[ $(($(ip2int "$ip") & mask)) -eq $(($(ip2int "$net") & mask)) ]]
}
