#!/usr/bin/env bats
# Structure rules: keep the codebase's conventions true as features are added.
# See docs/ARCHITECTURE.md and CONTRIBUTING.md.
load helper

setup() {
  setup_common
}

@test "every setup step has its own file, a step_ function and doctor checks that exist" {
  fn 'for s in $PI5_SETUP_STEPS; do
        [[ -f "$PI5_DIR/lib/pi/steps/$s.sh" ]] || echo "MISSING FILE lib/pi/steps/$s.sh"
        declare -F "step_$s" >/dev/null || echo "MISSING FUNCTION step_$s"
        v="STEP_CHECKS_$s"; [[ -n "${!v-}" ]] || echo "MISSING STEP_CHECKS_$s"
        for c in ${!v-}; do declare -F "check_$c" >/dev/null || echo "MISSING check_$c (listed by $s)"; done
      done'
  [ "$status" -eq 0 ]
  [ -z "$output" ] || {
    echo "$output"
    false
  }
}

@test "every check_ function is run by doctor (listed by a step or SYSTEM_CHECKS)" {
  fn 'all=" $(doctor_checks) "
      for f in $(declare -F | awk "{print \$3}" | grep "^check_"); do
        [[ "$all" == *" ${f#check_} "* ]] || echo "ORPHAN $f"
      done'
  [ -z "$output" ] || {
    echo "$output"
    false
  }
}

@test "every step file holds only its own step" {
  for f in "$REPO"/lib/pi/steps/*.sh; do
    s=$(basename "$f" .sh)
    others=$(grep -oE '^step_[a-z_]+\(\)' "$f" | grep -v "^step_$s()" || true)
    [ -z "$others" ] || {
      echo "$f defines $others"
      false
    }
  done
}

@test "every module under lib/ is sourced by pi5" {
  while IFS= read -r f; do
    rel=${f#"$REPO"/}
    grep -q "source \"\$PI5_DIR/$rel\"" "$REPO/pi5" || {
      echo "not sourced: $rel"
      false
    }
  done < <(find "$REPO/lib" -name '*.sh')
}

@test "every command in help is dispatched" {
  cmds=$(PI5_MODE=controller "$REPO/pi5" help | awk '/^  [a-z]/ {print $1}' | tr '|' '\n' | sort -u)
  for c in $cmds; do
    grep -qE "^  ([a-z_|_ -]*[| ])?$c( |\)|\|)" "$REPO/lib/cli.sh" || {
      echo "help lists '$c' but no dispatch case handles it"
      false
    }
  done
}

@test "pi5 works with an empty environment (systemd units, cron, env -i)" {
  run env -i /bin/bash "$REPO/pi5" version
  [ "$status" -eq 0 ]
  fill_secrets
  run env -i /bin/bash -c "PI5_MODE=controller PI5_LOCAL_CONF='$PI5_LOCAL_CONF' '$REPO/pi5' config check"
  [ "$status" -eq 0 ]
}

@test "setup verifies the steps it ran with their doctor checks" {
  fn 'step_memory() { :; }; check_zram() { report PASS zram ok; }; check_swappiness() { report FAIL swappiness bad; }
      run_steps memory'
  [ "$status" -eq 0 ]
  [[ "$output" == *"verify: zram swappiness"* && "$output" == *"PASS  zram"* && "$output" == *"FAIL  swappiness"* ]]
  [[ "$output" == *"verify: 1 pass, 0 warn, 1 fail"* && "$output" == *"setup finished"* ]]
}
