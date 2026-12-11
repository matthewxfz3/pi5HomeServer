# shellcheck shell=bash
# Mac: `pi5 flash`, Raspberry Pi OS Lite + cloud-init settings onto an SD card. bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# ---------------------------------------------------------------------------
# Flash the SD card from the command line (./pi5 flash): Raspberry Pi OS Lite
# 64-bit + cloud-init settings, the same files Raspberry Pi Imager writes.
# ---------------------------------------------------------------------------
PI5_OS_LIST="${PI5_OS_LIST:-https://downloads.raspberrypi.com/os_list_imagingutility_v4.json}"

IMAGER_BIN="${PI5_IMAGER_BIN:-/Applications/Raspberry Pi Imager.app/Contents/MacOS/rpi-imager}"

# imager_write <image> <diskN> <user-data> <network-config> : the only way to call Imager.
# Quirks: it wants /dev/diskN (the name it lists), not /dev/rdiskN; it needs root for the disk.
imager_write() {
  local args=(--cli --disable-eject --cloudinit-userdata "$3" --cloudinit-networkconfig "$4" "$1" "/dev/$2")
  sudo "$IMAGER_BIN" "${args[@]}" # lint:allow imager
}

# yq_str <value> : a YAML double-quoted string.
yq_str() {
  local v=${1//\\/\\\\}
  printf '"%s"' "${v//\"/\\\"}"
}

# cloudinit_userdata <pubkey-file> : user-data for PI_USER / HOSTNAME / TZ, key-only SSH.
cloudinit_userdata() {
  local key
  key=$(head -1 "$1")
  cat <<EOT
#cloud-config
# Written by pi5HomeServer (./pi5 flash)
hostname: $HOSTNAME
manage_etc_hosts: true
timezone: $TZ
users:
  - name: $PI_USER
    groups: users,adm,dialout,audio,netdev,video,plugdev,cdrom,games,input,gpio,spi,i2c,render,sudo
    shell: /bin/bash
    lock_passwd: true
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - $(yq_str "$key")
enable_ssh: true
ssh_pwauth: false
EOT
}

# cloudinit_network <ssid> <password> <country> : NetworkManager Wi-Fi via netplan.
cloudinit_network() {
  cat <<EOT
network:
  version: 2
  wifis:
    renderer: NetworkManager
    wlan0:
      dhcp4: true
      optional: true
      regulatory-domain: $(yq_str "$3")
      access-points:
        $(yq_str "$1"):
          password: $(yq_str "$2")
EOT
}

# External physical disks: "diskN<TAB>size<TAB>name".
sd_candidates() {
  local d
  for d in $(diskutil list external physical 2>/dev/null | awk '/^\/dev\/disk[0-9]+/{sub("/dev/","",$1); print $1}'); do
    diskutil info "$d" 2>/dev/null | awk -v d="$d" -F': *' '
      /Disk Size/ {split($2,a," "); size=a[1]" "a[2]}
      /Media Name/ {name=$2}
      END {printf "%s\t%s\t%s\n", d, size, name}'
  done
}

# os_lite_entry : "url<TAB>init_format" of Raspberry Pi OS Lite (64-bit) from the official list.
os_lite_entry() {
  http_get -m 30 "$PI5_OS_LIST" | python3 -I -c '
import json, sys
def walk(items):
    for i in items:
        if "subitems" in i:
            r = walk(i["subitems"])
            if r: return r
        elif i.get("name") == "Raspberry Pi OS Lite (64-bit)" and "pi5-64bit" in i.get("devices", []):
            return i
e = walk(json.load(sys.stdin)["os_list"])
print(e["url"] + "\t" + e.get("init_format", "")) if e else sys.exit(1)'
}

# fetch_os_image : download (or reuse) the image and check its published SHA-256; prints the path.
fetch_os_image() {
  local entry url fmt dir file want
  entry=$(os_lite_entry) || die "could not read the Raspberry Pi OS list ($PI5_OS_LIST)"
  url=${entry%%$'\t'*}
  fmt=${entry#*$'\t'}
  [[ "$fmt" == cloudinit-rpi ]] || die "this OS release uses '$fmt' settings, not cloud-init: flash with Raspberry Pi Imager instead"
  dir="$HOME/.cache/pi5"
  file="$dir/$(basename "$url")"
  mkdir -p "$dir"
  want=$(http_get -m 30 "$url.sha256" | awk '{print $1}')
  [[ ${#want} -eq 64 ]] || die "could not read the image checksum ($url.sha256)"
  if [[ ! -f "$file" ]] || [[ "$(shasum -a 256 "$file" | awk '{print $1}')" != "$want" ]]; then
    info "downloading $(basename "$url") (about 550 MB)" >&2
    http_get --no-silent --progress-bar -m 1800 -o "$file.part" "$url" >&2 || die "download failed"
    mv "$file.part" "$file"
    [[ "$(shasum -a 256 "$file" | awk '{print $1}')" == "$want" ]] || {
      rm -f "$file"
      die "checksum mismatch: download corrupted, try again"
    }
  fi
  ok "image verified: $(basename "$file") (sha256 ${want:0:12}…)" >&2
  printf '%s\n' "$file"
}

cmd_flash() {
  local key disks line disk choice img tmp ssid pass country vol
  [[ "$(uname -s)" == Darwin ]] || die "'pi5 flash' runs on a Mac; elsewhere use Raspberry Pi Imager"
  [[ -x "$IMAGER_BIN" ]] || die "Raspberry Pi Imager not found: brew install --cask raspberry-pi-imager"
  [[ -z "${PI5_YES:-}" ]] || die "'pi5 flash' erases a disk, so it needs a person at the keyboard"
  key=$(pubkey_path) || die "no SSH key: ssh-keygen -t ed25519"
  disks=$(sd_candidates)
  [[ -n "$disks" ]] || die "no SD card found: insert it into this Mac (or a USB reader) and try again"
  local opts=()
  while IFS=$'\t' read -r disk sz name; do opts+=("$disk  ${sz}  ${name}"); done <<<"$disks"
  choice=$(ui_choose "Which disk is the SD card? EVERYTHING on it will be erased." "${opts[@]}")
  disk=${choice%% *}
  diskutil list "$disk" | sed 's/^/    /'
  ui_confirm "Erase /dev/$disk (${choice#*  }) and install Raspberry Pi OS Lite?" no ||
    die "cancelled: nothing was written"
  img=$(fetch_os_image)

  ssid=$(ipconfig getsummary en0 2>/dev/null | awk -F' : ' '/ SSID :/{print $2; exit}' || true)
  [[ "$ssid" != "<redacted>" ]] || ssid=""
  ssid=$(ui_input "Wi-Fi network name (SSID) the Pi should join" "$ssid")
  [[ -n "$ssid" ]] || die "a Wi-Fi name is needed for the first boot"
  if ui_gum; then pass=$(gum input --password --prompt "Wi-Fi password: " --width 60); else
    read -r -s -p "    Wi-Fi password (hidden): " pass </dev/tty
    printf '\n'
  fi
  country=$(defaults read -g AppleLocale 2>/dev/null | sed -n 's/.*_\([A-Z][A-Z]\).*/\1/p')
  country=$(ui_input "Wi-Fi country code" "${country:-US}")

  tmp=$(mktemp -d)
  chmod 700 "$tmp"
  cloudinit_userdata "$key" >"$tmp/user-data"
  cloudinit_network "$ssid" "$pass" "$country" >"$tmp/network-config"
  pass=""
  log "Writing /dev/$disk (needs your Mac password for sudo; takes 3-8 minutes)"
  diskutil unmountDisk "/dev/$disk" >/dev/null 2>&1 || true
  if ! imager_write "$img" "$disk" "$tmp/user-data" "$tmp/network-config"; then
    rm -rf "$tmp"
    die "writing the card failed (see above)"
  fi
  rm -rf "$tmp"

  # Check what landed on the card before it goes into the Pi.
  diskutil mountDisk "/dev/$disk" >/dev/null 2>&1 || true
  sleep 2
  vol=/Volumes/bootfs
  if [[ -f "$vol/user-data" && -f "$vol/network-config" ]]; then
    grep -q "^hostname: $HOSTNAME\$" "$vol/user-data" && ok "card: hostname $HOSTNAME"
    grep -q "name: $PI_USER\$" "$vol/user-data" && ok "card: user $PI_USER, password login off"
    grep -qF "$(awk '{print $2}' "$key")" "$vol/user-data" && ok "card: your SSH key ($(basename "$key"))"
    grep -qF "$(yq_str "$ssid")" "$vol/network-config" && ok "card: Wi-Fi '$ssid' ($country)"
  else
    warn "could not find the settings on the card's boot partition ($vol)"
  fi
  diskutil eject "/dev/$disk" >/dev/null 2>&1 || true
  ok "card ready and ejected: put it in the Pi"
}
