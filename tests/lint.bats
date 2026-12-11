#!/usr/bin/env bats
# The project lint rules (scripts/lint.sh) must pass on the repo and catch each
# class of bug they exist for.
load helper

setup() {
  setup_common
  L="$T/tree"
  mkdir -p "$L/lib/mac" "$L/lib/pi/steps"
  printf '#!/usr/bin/env bash\n' >"$L/pi5"
}

lint_with() { # lint_with <file> <line> : lint a tree holding one offending line
  printf '%s\n' "$2" >"$L/$1"
  LINT_ROOT="$L" run "$REPO/scripts/lint.sh"
}

@test "lint passes on the repo" {
  run "$REPO/scripts/lint.sh"
  [ "$status" -eq 0 ]
}

@test "lint: raw apt-get is rejected (dpkg lock)" {
  lint_with lib/pi/steps/x.sh '  apt-get install -y foo'
  [ "$status" -ne 0 ] && [[ "$output" == *"[apt]"* ]]
}

@test "lint: curl without a time limit is rejected" {
  lint_with lib/pi/x.sh '  x=$(curl -fsS https://example.com)'
  [ "$status" -ne 0 ] && [[ "$output" == *"[curl]"* ]]
  lint_with lib/pi/x.sh '  x=$(curl -fsS -m 5 https://example.com)'
  [ "$status" -eq 0 ]
}

@test "lint: Pi code may not prompt or read HOME" {
  lint_with lib/pi/x.sh '  f="$HOME/.cache"'
  [ "$status" -ne 0 ] && [[ "$output" == *"[pi-interactive]"* ]]
  lint_with lib/pi/x.sh '  ui_confirm "go?"'
  [ "$status" -ne 0 ]
  lint_with lib/pi/x.sh '  h=${HOME:-/root}'
  [ "$status" -ne 0 ]
  lint_with lib/pi/x.sh '  url="http://$LAN_IP:$HOMEPAGE_PORT"'
  [ "$status" -eq 0 ]
}

@test "lint: Mac code must stay bash 3.2" {
  lint_with lib/mac/x.sh '  declare -A m'
  [ "$status" -ne 0 ] && [[ "$output" == *"[bash32]"* ]]
  lint_with lib/x.sh '  v=${name,,}'
  [ "$status" -ne 0 ]
}

@test "lint: put_file in a pipeline is rejected; allow markers work" {
  lint_with lib/pi/x.sh '  printf x | put_file /etc/x 644'
  [ "$status" -ne 0 ] && [[ "$output" == *"[pipe-put_file]"* ]]
  lint_with lib/pi/x.sh '  printf x | put_file /etc/x 644 # lint:allow pipe-put_file (test)'
  [ "$status" -eq 0 ]
}
