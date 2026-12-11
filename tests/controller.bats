#!/usr/bin/env bats
load helper

setup() {
  setup_common
  export HOME="$T/home"
  mkdir -p "$HOME/.ssh"
  # Fake ssh: logs args; with SSH_OK_PORT set, port probes (-p N) succeed only on that port.
  shim ssh 'echo "ssh $*" >>"'"$T"'/ssh.log"
if [[ -n "${SSH_OK_PORT:-}" && " $* " == *" -p "* && " $* " != *" -p $SSH_OK_PORT "* ]]; then exit 255; fi
exit "${SSH_RC:-0}"'
  shim rsync 'echo "rsync $*" >>"'"$T"'/rsync.log"'
}

@test "mode: macOS is controller, Linux is node, PI5_MODE overrides" {
  shim uname 'echo Darwin'
  fn 'detect_mode'
  [ "$output" = controller ]
  shim uname 'echo Linux'
  fn 'detect_mode'
  [ "$output" = node ]
  PI5_MODE=controller fn 'detect_mode'
  [ "$output" = controller ]
}

@test "forwards Pi commands over SSH with sudo and the SSH session info" {
  PI5_MODE=controller run "$REPO/pi5" status
  [ "$status" -eq 0 ]
  grep -q 'sudo env PI5_SSH_CONNECTION="$SSH_CONNECTION"' "$T/ssh.log"
  grep -q '/opt/pi5HomeServer/pi5 status' "$T/ssh.log"
  grep -q ' pi5 sudo env' "$T/ssh.log" # through the 'pi5' alias
}

@test "arguments are quoted for the remote shell" {
  PI5_MODE=controller run "$REPO/pi5" logs 'pihole; rm -rf /' -f
  grep -qF 'pi5 logs pihole\;\ rm\ -rf\ / -f' "$T/ssh.log"
}

@test "pushes once, then only when files change" {
  PI5_MODE=controller run "$REPO/pi5" doctor
  [ "$(grep -c '^rsync' "$T/rsync.log")" -eq 1 ]
  PI5_MODE=controller run "$REPO/pi5" doctor
  [ "$(grep -c '^rsync' "$T/rsync.log")" -eq 1 ]
  grep -q -- "--exclude data/" "$T/rsync.log"
  # Pretend the last push was long ago: files are now newer, so it pushes again.
  touch -t 200001010000 "$HOME/.config/pi5/push-pi5.stamp"
  PI5_MODE=controller run "$REPO/pi5" doctor
  [ "$(grep -c '^rsync' "$T/rsync.log")" -eq 2 ]
}

@test "connect writes one 'Host pi5' block, idempotently" {
  PI5_MODE=controller run "$REPO/pi5" connect
  [ "$status" -eq 0 ]
  PI5_MODE=controller run "$REPO/pi5" connect
  [ "$status" -eq 0 ]
  [ "$(grep -c '^Host pi5$' "$HOME/.ssh/config")" -eq 1 ]
  grep -q 'HostName pi5.local' "$HOME/.ssh/config"
  grep -q 'AddressFamily inet' "$HOME/.ssh/config"
  [ "$(file_mode "$HOME/.ssh/config")" = 600 ]
}

@test "connect finds a fresh Pi on 22, then follows sshd to SSH_PORT" {
  SSH_OK_PORT=22 PI5_MODE=controller run "$REPO/pi5" connect
  [ "$status" -eq 0 ]
  [[ "$output" == *"still on 22"* ]]
  grep -q '^  Port 22$' "$HOME/.ssh/config"
  # setup has moved sshd: only 52022 answers now
  SSH_OK_PORT=52022 PI5_MODE=controller fn 'sync_ssh_port'
  [ "$status" -eq 0 ]
  [[ "$output" == *"SSH moved to port 52022"* ]]
  grep -q '^  Port 52022$' "$HOME/.ssh/config"
  [ "$(grep -c '^Host pi5$' "$HOME/.ssh/config")" -eq 1 ]
}

@test "forwarded commands create the ssh alias first if missing" {
  PI5_MODE=controller run "$REPO/pi5" status
  [ "$status" -eq 0 ]
  grep -q '^Host pi5$' "$HOME/.ssh/config"
}

@test "connect explains what to check when the Pi is not found" {
  shim arp 'exit 0'
  SSH_RC=255 PI5_MODE=controller run "$REPO/pi5" connect
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not log in"* && "$output" == *"Wi-Fi name/password"* ]]
}

# --- Wi-Fi auto decision ------------------------------------------------------
wifi() {
  mkdir -p "$T/root/sys/class/net/eth0"
  echo "$1" >"$T/root/sys/class/net/eth0/carrier"
  shim ip '
if [[ "$*" == *"dev eth0"* ]]; then [[ "'"$1"'" == 1 ]] && echo "2: eth0 inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0"; exit 0; fi
echo "2: eth0 inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0"
echo "3: wlan0 inet 10.0.0.6/24 brd 10.0.0.255 scope global wlan0"'
  run bash -c "export PI5_ROOT='$T/root' PI5_SSH_CONNECTION='$2'; source '$REPO/pi5'; load_conf; DISABLE_WIFI=${3:-auto}; wifi_decision"
}

@test "wifi: DISABLE_WIFI=yes / no are honoured" {
  wifi 0 "" yes
  [ "$output" = yes ]
  wifi 1 "" no
  [[ "$output" == no:* ]]
}

@test "wifi auto: keep Wi-Fi when Ethernet is down" {
  wifi 0 "10.0.0.2 5000 10.0.0.6 22"
  [ "$output" = "no:Ethernet is not connected" ]
}

@test "wifi auto: keep Wi-Fi when the SSH session arrives over wlan0" {
  wifi 1 "10.0.0.2 5000 10.0.0.6 22"
  [[ "$output" == "no:your SSH session is using Wi-Fi"* ]]
}

@test "wifi auto: turn Wi-Fi off when Ethernet is up and SSH uses eth0" {
  wifi 1 "10.0.0.2 5000 10.0.0.5 22"
  [ "$output" = yes ]
}

@test "wifi auto: turn Wi-Fi off on a local console with Ethernet up" {
  wifi 1 ""
  [ "$output" = yes ]
}

# --- Wizard --------------------------------------------------------------------
@test "wizard resumes after the last completed step and stops on failure" {
  printf 'mac\nanswers\n' >"$PI5_WIZARD_STATE"
  stub='for s in $WIZ_STEPS; do eval "wiz_$s() { echo RAN:$s; }"; done; wiz_install() { echo RAN:install; return 1; };'
  PI5_MODE=controller fn "$stub cmd_wizard"
  [ "$status" -ne 0 ]
  [[ "$output" != *"RAN:mac"* && "$output" != *"RAN:answers"* ]]
  [[ "$output" == *"RAN:flash"* && "$output" == *"RAN:boot"* && "$output" == *"RAN:reserve"* ]]
  [[ "$output" == *"RAN:install"* && "$output" != *"RAN:check"* ]]
  [ "$(cat "$PI5_WIZARD_STATE")" = "$(printf 'mac\nanswers\nflash\nboot\nreserve')" ]
  stub2='for s in $WIZ_STEPS; do eval "wiz_$s() { echo RAN:$s; }"; done;'
  PI5_MODE=controller fn "$stub2 cmd_wizard"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RAN:install"* && "$output" == *"RAN:validate"* && "$output" != *"RAN:boot"* ]]
  [[ "$output" == *"All done"* ]]
}

@test "wizard covers Part 1 through final validation" {
  fn 'echo "$WIZ_STEPS"'
  [ "$output" = "mac answers flash boot reserve install check port phone validate" ]
}

@test "ui helpers return defaults unattended (PI5_YES)" {
  fn 'ui_input "Name" "pi"; ui_choose "Pick" first second; ui_confirm "ok?" && echo Y; ui_confirm "crash?" no || echo N'
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'pi\nfirst\nY\nN')" ]
}

@test "ui helpers fall back to plain prompts without gum" {
  shim gum 'echo GUM-CALLED; exit 1'
  PI5_YES= PI5_NO_GUM=1 run bash -c "source '$REPO/pi5'; load_conf; ui_title hello; printf 'x\n' | ui_md"
  [ "$status" -eq 0 ]
  [[ "$output" == *hello* && "$output" == *"    x"* && "$output" != *GUM-CALLED* ]]
}

@test "validation records manual checks as SKIP when unattended" {
  fn 'val_ask exposure "open?"; val PASS doctor fine; printf "%s" "$VAL_REPORT"'
  [[ "$output" == *"| SKIP | exposure |"* && "$output" == *"| PASS | doctor | fine |"* ]]
}

@test "no arguments without a terminal shows help" {
  PI5_MODE=controller run "$REPO/pi5"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Run with no arguments for the interactive menu"* ]]
}

# --- Flash ---------------------------------------------------------------------
@test "flash: cloud-init files carry user, host, key and quoted Wi-Fi" {
  printf 'ssh-ed25519 AAAAtestkey me@mac\n' >"$T/key.pub"
  conf PI_USER=matt HOSTNAME=homepi TZ=Asia/Shanghai
  fn "cloudinit_userdata '$T/key.pub'; cloudinit_network 'My \"Net\"' 'p\\w' CN"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hostname: homepi"* && "$output" == *"name: matt"* && "$output" == *"timezone: Asia/Shanghai"* ]]
  [[ "$output" == *'- "ssh-ed25519 AAAAtestkey me@mac"'* && "$output" == *"enable_ssh: true"* && "$output" == *"ssh_pwauth: false"* ]]
  [[ "$output" == *'"My \"Net\"":'* && "$output" == *'password: "p\\w"'* && "$output" == *'regulatory-domain: "CN"'* ]]
}

@test "flash refuses to run unattended" {
  shim uname 'echo Darwin'
  PI5_MODE=controller PI5_IMAGER_BIN=/bin/echo fn 'cmd_flash'
  [ "$status" -ne 0 ]
  [[ "$output" == *"needs a person"* ]]
}

@test "runs without HOME (systemd-run units have none)" {
  run env -u HOME "$REPO/pi5" version
  [ "$status" -eq 0 ]
  [[ "$output" == "pi5 "* ]]
}

@test "push: code becomes root's, but data/ and backups/ keep their owners; local credentials are not copied" {
  r="$T/remote"
  mkdir -p "$r/lib" "$r/data/trader/runs" "$r/backups" "$HOME/.config/pi5"
  touch "$r/pi5" "$r/lib/core.sh" "$r/data/trader/state.json" "$r/data/trader/runs/a.json" "$r/backups/b.tar.gz"
  conf "PI5_REMOTE_DIR=$r"
  # Fake Pi: run the remote command here, with sudo as a no-op and chown logged.
  shim ssh 'cmd="${*: -1}"; case "$cmd" in *chown*|*rsync*) bash -c "$cmd";; esac; exit 0'
  shim sudo '"$@"'
  shim chown 'printf "%s\n" "$@" >>"'"$T"'/chown.log"'
  fn "cmd_push"
  [ "$status" -eq 0 ]
  grep -q "$r/lib/core.sh" "$T/chown.log"
  grep -q "^$r\$" "$T/chown.log"
  ! grep -q "/data" "$T/chown.log"
  ! grep -q "/backups" "$T/chown.log"
  grep -q -- "--exclude .config/" "$T/rsync.log"
}
