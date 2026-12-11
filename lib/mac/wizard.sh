# shellcheck shell=bash
# Mac: guided setup, Part 1 (SD card) to final validation. Resumable. bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

WIZ_STATE="${PI5_WIZARD_STATE:-$HOME/.config/pi5/wizard.state}"

WIZ_STEPS="mac answers flash boot reserve install check port phone validate"

wiz_done() { grep -qx "$1" "$WIZ_STATE" 2>/dev/null; }

wiz_mark() {
  mkdir -p "$(dirname "$WIZ_STATE")"
  printf '%s\n' "$1" >>"$WIZ_STATE"
}

wiz_title() {
  case $1 in
  mac) echo "Prepare this Mac" ;;
  answers) echo "Your settings" ;;
  flash) echo "Part 1: Flash the SD card" ;;
  boot) echo "Part 2: First boot" ;;
  reserve) echo "Reserve the Pi's IP on your router" ;;
  install) echo "Install pi5HomeServer on the Pi" ;;
  check) echo "Health check" ;;
  port) echo "Forward port ${XRAY_PORT} on your router" ;;
  phone) echo "Connect your phone" ;;
  validate) echo "Final validation" ;;
  esac
}

wait_for_ssh() {
  local target=$1 secs=${2:-180} t=0
  while ! reachable "$target"; do
    if [[ $t -ge $secs ]]; then return 1; fi
    sleep 5
    t=$((t + 5))
  done
}

reachable() {
  if [[ "$1" == pi5 ]]; then
    ssh_works pi5 "$(alias_field Port)"
  else
    ssh_works "$1" "$SSH_PORT" || ssh_works "$1" 22
  fi
}

# Wait for the Pi with a spinner (gum spin needs a real command: re-enter pi5).
spin_wait_ssh() {
  ui_spin "Waiting for $1 to answer on SSH (up to $(($2 / 60)) min)..." "$PI5_DIR/pi5" __wait-ssh "$1" "$2"
}

pubkey_path() {
  local k
  k="$(ssh_key).pub"
  [[ -f "$k" ]] || return 1
  printf '%s\n' "$k"
}

mac_tz() { readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||' || true; }

brew_offer() { # brew_offer <what> <brew args...>
  local what=$1
  shift
  if ! have brew || [[ -n "${PI5_YES:-}" ]]; then
    warn "$what is missing. Install it with: brew install $*"
    return 1
  fi
  if ui_confirm "Install $what now? (brew install $*)"; then brew install "$@"; else return 1; fi
}

wiz_mac() {
  local key
  for key in ssh rsync; do have "$key" || die "'$key' is missing"; done
  if x25519_openssl >/dev/null; then ok "OpenSSL with X25519 (REALITY keys)"; else
    brew_offer "OpenSSL 3" openssl || return 1
  fi
  if have qrencode; then ok "qrencode (QR codes for your phone)"; else brew_offer "qrencode" qrencode || true; fi
  if [[ -d "/Applications/Raspberry Pi Imager.app" ]]; then ok "Raspberry Pi Imager"; else
    brew_offer "Raspberry Pi Imager" --cask raspberry-pi-imager || info "fine if you flash the card on another computer"
  fi
  key=$(ssh_key)
  if [[ ! -f "$key" ]]; then
    info "The Pi needs its own SSH key ($key): it goes on the SD card so you log in without a password."
    ui_confirm "Create it now (ssh-keygen -t ed25519 -f $key -N \"\")?" || return 1
    ssh-keygen -q -t ed25519 -f "$key" -C pi5HomeServer -N ""
  fi
  if key_usable; then ok "SSH key: $key (works without a prompt)"; else
    warn "$key has a passphrase that isn't loaded, so pi5 can't use it unattended."
    info "Load it once into the macOS Keychain: ssh-add --apple-use-keychain $key"
    ui_confirm "Run that now?" && ssh-add --apple-use-keychain "$key" && key_usable || return 1
  fi
}

wiz_answers() {
  ensure_local_conf
  load_conf
  local v tz updater
  ui_md <<EOF
These go into **pi5.local.conf** on this Mac (never committed). The same
values are used in Raspberry Pi Imager in the next step.
EOF
  v=$(ui_input "Username for the Pi" "$PI_USER")
  [[ "$v" == "$PI_USER" ]] || set_conf_var PI_USER "$v"
  v=$(ui_input "Hostname for the Pi" "$HOSTNAME")
  [[ "$v" == "$HOSTNAME" ]] || set_conf_var HOSTNAME "$v"
  [[ "$PI_HOST" == "$HOSTNAME.local" ]] || set_conf_var PI_HOST "$HOSTNAME.local"
  tz=$(mac_tz)
  v=$(ui_input "Time zone" "${tz:-$TZ}")
  [[ "$v" == "$TZ" ]] || set_conf_var TZ "$v"
  v=$(ui_input "DuckDNS subdomain (just the name, e.g. myhome)" "${DUCKDNS_SUBDOMAIN:-}")
  [[ -z "$v" || "$v" == "${DUCKDNS_SUBDOMAIN:-}" ]] || set_conf_var DUCKDNS_SUBDOMAIN "${v%.duckdns.org}"
  updater=$(ui_choose "Who keeps DuckDNS pointing at your home IP?" \
    "My router/gateway already does" "The Pi should do it (needs the DuckDNS token)")
  case "$updater" in
  My*) [[ "$ENABLE_DUCKDNS" == no ]] || set_conf_var ENABLE_DUCKDNS no ;;
  *)
    set_conf_var ENABLE_DUCKDNS yes
    v=$(ui_input "DuckDNS token" "${DUCKDNS_TOKEN:-}")
    [[ -z "$v" ]] || set_conf_var DUCKDNS_TOKEN "$v"
    ;;
  esac
  v=$(ui_input "Healthchecks.io ping URL (Enter to skip)" "${HEALTHCHECK_URL:-}")
  [[ -z "$v" || "$v" == "${HEALTHCHECK_URL:-}" ]] || set_conf_var HEALTHCHECK_URL "$v"
  PI5_YES=1 cmd_init </dev/null >/dev/null
  load_conf
  validate_config >/dev/null 2>&1 || {
    validate_config || true
    return 1
  }
  ok "settings saved; secrets generated (REALITY keys, device UUIDs, Pi-hole password)"
}

wiz_flash() {
  local key
  key=$(pubkey_path) || return 1
  if have pbcopy; then
    pbcopy <"$key"
    ok "your SSH public key is on the clipboard (paste it in Imager's SSH settings)"
  fi
  ui_md <<EOF
Insert the microSD card into this Mac, then in **Raspberry Pi Imager**:

| Imager setting | Choose / enter |
| --- | --- |
| Device | **Raspberry Pi 5** |
| Operating system | Raspberry Pi OS (other) → **Raspberry Pi OS Lite (64-bit)** |
| Storage | your microSD card (check the size!) |
| Hostname | **$HOSTNAME** |
| Username | **$PI_USER** + any strong password (you'll log in with your key) |
| Wireless LAN | your Wi-Fi name + password, **country** e.g. US |
| Locale / time zone | **$TZ** |
| SSH | **Enable SSH → Allow public-key authentication only** → paste (⌘V) |

Then **Write**, wait for verification to finish, and eject the card.
EOF
  case "$(ui_choose "How do you want to flash the card?" "Use Raspberry Pi Imager (shown above)" "Flash it for me from here (./pi5 flash)")" in
  Flash*)
    cmd_flash
    return
    ;;
  esac
  if ui_confirm "Open Raspberry Pi Imager now?"; then open -a "Raspberry Pi Imager" 2>/dev/null || warn "could not open Imager"; fi
  ui_done "Did Imager finish with 'Write Successful' (verification included)?"
}

wiz_boot() {
  ui_md <<EOF
1. Put the card in the Pi.
2. Plug **Ethernet** into your router (recommended).
3. Connect the **27W power supply** last.

First boot resizes the card and joins Wi-Fi: about **2–3 minutes**.
EOF
  ui_done "Is the Pi powered on?" || return 1
  if ! spin_wait_ssh "$PI_USER@$PI_HOST" 300; then
    warn "$PI_HOST did not answer yet; trying other ways to find it"
  fi
  cmd_connect || return 1
  # Validate Part 1: the card was flashed with the right settings.
  local facts host arch target os bad=0
  facts=$(remote_raw 'hostname; uname -m; systemctl get-default; . /etc/os-release; echo "$PRETTY_NAME"' 2>/dev/null) || return 1
  host=$(sed -n 1p <<<"$facts")
  arch=$(sed -n 2p <<<"$facts")
  target=$(sed -n 3p <<<"$facts")
  os=$(sed -n 4p <<<"$facts")
  if [[ "$host" == "$HOSTNAME" ]]; then ok "hostname $host"; else
    warn "hostname is '$host', expected '$HOSTNAME' (fine, but update HOSTNAME in pi5.local.conf)"
  fi
  if [[ "$arch" == aarch64 ]]; then ok "64-bit OS ($os)"; else
    warn "OS is $arch, not 64-bit: re-flash with Raspberry Pi OS Lite (64-bit)"
    bad=1
  fi
  if [[ "$target" == multi-user.target ]]; then ok "Lite (no desktop)"; else
    warn "a desktop is installed: re-flash with Raspberry Pi OS Lite to save RAM"
    bad=1
  fi
  ok "SSH key login works"
  [[ $bad -eq 0 ]]
}

wiz_reserve() {
  log "The Pi's network interfaces"
  remote_raw 'for i in eth0 wlan0; do
      [ -e /sys/class/net/$i ] || continue
      mac=$(cat /sys/class/net/$i/address); ip4=$(ip -4 -o addr show dev $i | awk "{print \$4}")
      printf "      %-6s MAC %s  IP %s\n" "$i" "$mac" "${ip4:-not connected}"
    done'
  ui_md <<EOF
In your router (Xfinity app → **WiFi → Connected devices → $HOSTNAME → Reserve IP**),
reserve the **current IP** of the interface you'll keep using:

- **eth0** if Ethernet is plugged in (recommended: Wi-Fi gets switched off later)
- otherwise **wlan0**

Details: docs/router-xfinity.md
EOF
  ui_done "Is the IP reservation saved?"
}

wiz_install() {
  cmd_push
  local rc=0
  remote setup || rc=$?
  sync_ssh_port # setup may have moved sshd before failing
  [[ $rc -eq 0 ]] || return 1
  if remote_raw "test -e /run/pi5-reboot-required"; then
    if ui_confirm "Reboot now to apply boot settings (radios, watchdog)?"; then
      reboot_and_wait || return 1
    fi
  fi
}

reboot_and_wait() {
  ssh "${SSH_OPTS[@]}" -O exit "$(ssh_target)" >/dev/null 2>&1 || true
  remote_raw "sudo systemctl reboot" >/dev/null 2>&1 || true
  sleep 20
  spin_wait_ssh pi5 240 || {
    warn "the Pi did not come back; check power and network"
    return 1
  }
  ok "Pi is back"
  # Containers need a minute after boot before their health checks pass.
  info "waiting for containers to finish starting (up to 3 min)"
  remote_raw 'for i in $(seq 36); do
      sudo docker ps --format "{{.Status}}" 2>/dev/null | grep -q "health: starting" || exit 0; sleep 5
    done; exit 1' || warn "some containers are still starting; doctor may show them as WARN"
}

wiz_check() {
  remote doctor || {
    warn "some checks failed: each has a 'fix:' line above. Fix it, then run './pi5' to resume."
    return 1
  }
}

wiz_port() {
  local ip host
  ip=$(remote config get LAN_IP | tr -d '\r')
  host=$(public_host)
  ui_md <<EOF
Forward **TCP ${XRAY_PORT}** to the Pi (**$ip**):

Xfinity app → **WiFi → View WiFi equipment → Advanced settings → Port forwarding → Add**
→ device **$HOSTNAME** → Manual setup → **TCP, port ${XRAY_PORT}**.

Forward **only this port**. Never forward SSH (${SSH_PORT}) or DNS (53).
Leave forwards for your other servers as they are.
EOF
  ui_done "Is the port forward saved?" || return 1
  if [[ -n "$host" ]] && have nc && nc -z -G 5 -w 5 "$host" "$XRAY_PORT" >/dev/null 2>&1; then
    ok "$host:$XRAY_PORT is reachable"
  else
    warn "can't reach $host:$XRAY_PORT from inside your network (many routers don't loop back)."
    info "The next step tests from your phone on cellular, which is the real test."
  fi
}

wiz_phone() {
  local home_ip
  cmd_client
  home_ip=$(curl -fsS -m 5 https://api.ipify.org 2>/dev/null || echo "your home IP")
  ui_md <<EOF
1. Install a client: iPhone **Streisand** / **Shadowrocket**, Android **v2rayNG**.
2. Scan the QR code above (one per device).
3. Turn **Wi-Fi off** on the phone (use cellular) and connect.
4. Open **https://ifconfig.me**: it should show **$home_ip**.
5. Open a news site: ads should be gone.
EOF
  if ui_confirm "Did ifconfig.me show $home_ip over cellular?"; then return 0; fi
  ui_md <<'EOF'
**Not yet? Check in this order:**
- the router forwards TCP 443 to the Pi's reserved IP
- `./pi5 doctor` shows PASS for xray, firewall, ddns
- the phone really is on cellular, not Wi-Fi
- the app imported the link unchanged (flow xtls-rprx-vision, security reality)
EOF
  return 1
}

wiz_validate() { cmd_validate; }

cmd_wizard() {
  if [[ "${1:-}" == --reset ]]; then rm -f "$WIZ_STATE"; fi
  local s i=0 total
  # shellcheck disable=SC2086
  total=$(set -- $WIZ_STEPS && echo $#)
  if ! have gum && [[ -t 0 && -t 1 && -z "${PI5_YES:-}" ]] && have brew; then
    if ui_confirm "Install gum for a nicer guided mode? (brew install gum)"; then brew install gum; fi
  fi
  ui_title "pi5HomeServer guided setup" "From a blank SD card to a validated home server." \
    "Progress is saved: run ./pi5 again to resume (or: ./pi5 wizard --reset)."
  for s in $WIZ_STEPS; do
    i=$((i + 1))
    if wiz_done "$s"; then
      ok "[$i/$total] $(wiz_title "$s")"
      continue
    fi
    ui_title "Step $i/$total · $(wiz_title "$s")"
    if ! "wiz_$s"; then
      warn "paused at step $i. Fix the issue above, then run './pi5' to resume here."
      return 1
    fi
    wiz_mark "$s"
  done
  ui_title "All done 🎉" "Daily use: ./pi5 status · doctor · top · logs · update · backup"
}

# cmd_menu : what './pi5' with no arguments opens on the Mac.
cmd_menu() {
  local c
  c=$(ui_choose "pi5HomeServer: what would you like to do?" \
    "Guided setup (Part 1 → final validation)" "Final validation" "Status" "Health check (doctor)" \
    "Live monitor" "Help" "Quit")
  case "$c" in
  Guided*) cmd_wizard ;;
  Final*) controller_main validate ;;
  Status) controller_main status ;;
  Health*) controller_main doctor ;;
  Live*) controller_main monitor ;;
  Help) usage ;;
  *) return 0 ;;
  esac
}
