#!/usr/bin/env bats
load helper

setup() {
  setup_common
  cp "$REPO/tests/fixtures/config.txt" "$T/config.txt"
  cp "$REPO/tests/fixtures/fstab" "$T/fstab"
  cp "$REPO/tests/fixtures/avahi-daemon.conf" "$T/avahi.conf"
}

@test "ensure_block appends one marked block and is idempotent" {
  fn "ensure_block '$T/config.txt' \$'[all]\ndtoverlay=disable-bt'"
  [ "$status" -eq 0 ]
  first=$(cat "$T/config.txt")
  fn "ensure_block '$T/config.txt' \$'[all]\ndtoverlay=disable-bt'; echo LAST_CHANGED=\$LAST_CHANGED"
  [[ "$output" == *"LAST_CHANGED=0"* ]]
  [ "$(cat "$T/config.txt")" = "$first" ]
  [ "$(grep -c '>>> pi5HomeServer >>>' "$T/config.txt")" -eq 1 ]
  grep -q '^dtoverlay=vc4-kms-v3d$' "$T/config.txt" # original content kept
  [ "$(tail -1 "$T/config.txt")" = "# <<< pi5HomeServer <<<" ]
}

@test "ensure_block replaces an old block" {
  fn "ensure_block '$T/config.txt' 'dtoverlay=disable-bt'; ensure_block '$T/config.txt' 'dtparam=watchdog=on'"
  ! grep -q disable-bt "$T/config.txt"
  grep -q 'dtparam=watchdog=on' "$T/config.txt"
}

@test "fstab_noatime adds noatime once and keeps a backup" {
  mkdir -p "$T/root/etc"
  cp "$T/fstab" "$T/root/etc/fstab"
  run bash -c "export PI5_ROOT='$T/root'; source '$REPO/pi5'; load_conf; fstab_noatime; fstab_noatime"
  [ "$status" -eq 0 ]
  grep -E '\s/\s' "$T/root/etc/fstab" | grep -q 'defaults,noatime'
  [ "$(grep -c noatime "$T/root/etc/fstab")" -eq 1 ]
  cmp -s "$T/fstab" "$T/root/etc/fstab.pi5.bak"
  ! grep -q noatime <(grep boot "$T/root/etc/fstab")
}

@test "fstab_noatime leaves an already-noatime fstab untouched" {
  mkdir -p "$T/root/etc"
  sed 's/ext4    defaults/ext4    defaults,noatime/' "$T/fstab" >"$T/root/etc/fstab"
  run bash -c "export PI5_ROOT='$T/root'; source '$REPO/pi5'; load_conf; fstab_noatime"
  [ "$status" -eq 0 ]
  [ ! -f "$T/root/etc/fstab.pi5.bak" ]
}

@test "ini_set sets keys inside the right section and is idempotent" {
  fn "ini_set '$T/avahi.conf' server allow-interfaces eth0,wlan0; ini_set '$T/avahi.conf' server use-ipv6 no; ini_set '$T/avahi.conf' server allow-interfaces eth0,wlan0"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^allow-interfaces=eth0,wlan0$' "$T/avahi.conf")" -eq 1 ]
  ! grep -q '^#allow-interfaces' "$T/avahi.conf"
  grep -q '^use-ipv6=no$' "$T/avahi.conf"
  # still in [server], before [wide-area]
  [ "$(awk '/allow-interfaces/{print NR}' "$T/avahi.conf")" -lt "$(awk '/wide-area\]/{print NR}' "$T/avahi.conf")" ]
}

@test "xray template renders to valid JSON with all clients" {
  fill_secrets
  fn "LAN_IP=10.0.0.5; XRAY_CLIENTS_JSON=\$(build_clients_json); render '$REPO/templates/xray.json.tmpl' | jq -c '[.inbounds[0].port, (.inbounds[0].settings.clients|length), .dns.servers[0], .inbounds[0].streamSettings.realitySettings.shortIds[0]]'"
  [ "$status" -eq 0 ]
  [ "$output" = '[443,2,"10.0.0.5","0123456789abcdef"]' ]
}

@test "xray: Pi-hole-blocked targets (0.0.0.0) go to the block outbound, not freedom" {
  # With AsIs routing, sniffed domains never matched IP rules, so connections to 0.0.0.0 reached
  # freedom, which (Xray 25+) holds them open ~60 s: ad-heavy sites hung over the tunnel.
  fill_secrets
  fn "LAN_IP=10.0.0.5; XRAY_CLIENTS_JSON=\$(build_clients_json); render '$REPO/templates/xray.json.tmpl' |
      jq -r '.routing.domainStrategy, ([.routing.rules[] | select(.ip != null and (.ip | index(\"0.0.0.0/8\"))) | .outboundTag] | first), ([.outbounds[] | select(.protocol==\"blackhole\") | .tag] | first)'"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'IPIfNonMatch\nblock\nblock')" ]
}

@test "put_file reports change only when content differs" {
  fn "put_file '$T/f' 600 < <(echo a); echo C1=\$LAST_CHANGED; put_file '$T/f' 600 < <(echo a); echo C2=\$LAST_CHANGED"
  [[ "$output" == *"C1=1"* && "$output" == *"C2=0"* ]]
}

@test "boot_cmdline_add appends missing kernel params once, keeps one line and a backup" {
  mkdir -p "$T/root/boot/firmware"
  echo "console=tty1 root=PARTUUID=x rootwait" >"$T/root/boot/firmware/cmdline.txt"
  export PI5_ROOT="$T/root"
  fn 'boot_cmdline_add cgroup_enable=memory cgroup_memory=1; boot_cmdline_add cgroup_enable=memory; echo C=$CHANGES'
  [ "$status" -eq 0 ]
  [[ "$output" == *"C=1"* ]]
  [ "$(cat "$T/root/boot/firmware/cmdline.txt")" = "console=tty1 root=PARTUUID=x rootwait cgroup_enable=memory cgroup_memory=1" ]
  [ "$(wc -l <"$T/root/boot/firmware/cmdline.txt" | tr -d ' ')" = 1 ]
  [ -f "$T/root/boot/firmware/cmdline.txt.pi5.bak" ]
}

@test "homepage templates: pi5 values filled in, HOMEPAGE_VAR_* secrets left for Homepage, valid YAML" {
  fill_secrets
  conf BESZEL_PASS=bz-secret-123
  fn "LAN_IP=10.0.0.5; for f in '$REPO'/templates/homepage/*; do render \"\$f\"; echo '---'; done"
  [ "$status" -eq 0 ]
  [[ "$output" == *"url: http://10.0.0.5:8090"* && "$output" == *"url: http://10.0.0.5:8080"* ]]
  [[ "$output" == *'password: "{{HOMEPAGE_VAR_BESZEL_PASS}}"'* && "$output" == *'key: "{{HOMEPAGE_VAR_PIHOLE_PASS}}"'* ]]
  [[ "$output" != *bz-secret-123* && "$output" != *pw123* ]] # no secret lands in a file
  [[ "$output" == *'const SYSTEM = "pi5";'* && "$output" == *'${location.hostname}:8090'* ]] # custom.js
  [ -z "$(grep -o '{{[A-Za-z0-9_]*}}' <<<"$output" | grep -v HOMEPAGE_VAR_)" ]
  if command -v yq >/dev/null; then
    for f in "$REPO"/templates/homepage/*.yaml; do
      fn "LAN_IP=10.0.0.5; render '$f'" && yq -e '.' <<<"$output" >/dev/null
    done
  fi
}
