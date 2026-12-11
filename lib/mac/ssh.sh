# shellcheck shell=bash
# Mac: SSH transport to the Pi (alias, key, push, remote commands). bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

SSH_OPTS=(-o AddressFamily=inet -o ControlMaster=auto -o "ControlPath=$HOME/.ssh/cm-pi5-%r@%h:%p"
  -o ControlPersist=10m -o ServerAliveInterval=15 -o ConnectTimeout=10)

# ssh_key : the private key the Mac uses for the Pi (SSH_KEY, ~ expanded).
ssh_key() {
  local k=${SSH_KEY:-~/.ssh/id_pi5}
  printf '%s\n' "${k/#\~/$HOME}"
}

# key_opts : ssh options that pin SSH_KEY (once it exists), so no other key or agent prompt interferes.
key_opts() {
  local k
  k=$(ssh_key)
  if [[ -f "$k" ]]; then printf '%s\n' -i "$k" -o IdentitiesOnly=yes; fi
}

# key_usable : the key works without a prompt (no passphrase, or already in the agent).
key_usable() {
  local k fp
  k=$(ssh_key)
  [[ -f "$k" ]] || return 1
  if ssh-keygen -y -P '' -f "$k" >/dev/null 2>&1; then return 0; fi
  fp=$(ssh-keygen -lf "$k.pub" 2>/dev/null | awk '{print $2}')
  [[ -n "$fp" && "$(ssh-add -l 2>/dev/null || true)" == *"$fp"* ]]
}

has_alias() { grep -qs '^Host pi5$' "$HOME/.ssh/config"; }

# alias_field <Field> : a value from the 'Host pi5' block of ~/.ssh/config.
alias_field() {
  awk -v k="$1" '$1=="Host"{inblk=($2=="pi5")} inblk && $1==k {print $2; exit}' "$HOME/.ssh/config" 2>/dev/null || true
}

ssh_target() {
  if has_alias; then
    printf 'pi5\n'
  else
    printf '%s@%s\n' "$PI_USER" "$PI_HOST"
  fi
}

# Every forwarded command goes through the 'pi5' alias: make sure it exists.
ensure_alias() {
  if ! has_alias; then cmd_connect >/dev/null || die "cannot reach the Pi (run: pi5 connect)"; fi
}

remote_raw() { ssh "${SSH_OPTS[@]}" "$(ssh_target)" "$@"; }

# remote <pi5 args...> : run pi5 on the Pi as root.
remote() {
  local q tty=""
  q=$(printf '%q ' "$@")
  if [[ -t 0 && -t 1 ]]; then tty="-t"; fi
  # shellcheck disable=SC2086
  ssh "${SSH_OPTS[@]}" $tty "$(ssh_target)" \
    "sudo env PI5_SSH_CONNECTION=\"\$SSH_CONNECTION\" NO_COLOR=${NO_COLOR:-} $PI5_REMOTE_DIR/pi5 $q"
}

push_stamp() { printf '%s/.config/pi5/push-%s.stamp\n' "$HOME" "$(ssh_target | tr '@/' '__')"; }

cmd_push() {
  local target stamp
  target=$(ssh_target)
  stamp=$(push_stamp)
  if [[ ! -f "$PI5_LOCAL_CONF" ]]; then warn "no pi5.local.conf yet (run: pi5 init)"; fi
  log "Pushing $PI5_DIR -> $target:$PI5_REMOTE_DIR"
  remote_raw "command -v rsync >/dev/null || sudo apt-get $APT_LOCK_WAIT install -y -qq rsync >/dev/null" || # lint:allow apt (runs on the Pi before pi5 is there)
    die "cannot reach the Pi over SSH (run: pi5 connect)"
  rsync -az --delete -e "ssh ${SSH_OPTS[*]}" \
    --rsync-path="sudo mkdir -p $PI5_REMOTE_DIR && sudo rsync" \
    --exclude '.git/' --exclude 'data/' --exclude 'backups/' --exclude '.github/' \
    --exclude 'tests/' --exclude 'scripts/' --exclude '.githooks/' --exclude '.DS_Store' --exclude '*.tar.gz' \
    --exclude '.config/' --exclude '.claude/' --exclude '__pycache__/' \
    "$PI5_DIR/" "$target:$PI5_REMOTE_DIR/"
  # The code is root's; data/ and backups/ are not touched: containers own their files there
  # (the trader runs as uid 1000 and fails if its files become root's).
  remote_raw "sudo find $PI5_REMOTE_DIR -mindepth 1 \\( -path $PI5_REMOTE_DIR/data -o -path $PI5_REMOTE_DIR/backups \\) -prune -o -exec chown root:root {} + &&
    sudo chown root:root $PI5_REMOTE_DIR && sudo chmod 755 $PI5_REMOTE_DIR/pi5 &&
    { [ ! -f $PI5_REMOTE_DIR/pi5.local.conf ] || sudo chmod 600 $PI5_REMOTE_DIR/pi5.local.conf; }"
  mkdir -p "$(dirname "$stamp")"
  : >"$stamp"
  ok "pushed"
}

# Push only if something changed since the last push to this target.
auto_push() {
  local stamp
  stamp=$(push_stamp)
  if [[ ! -f "$stamp" ]] || [[ -n "$(find "$PI5_DIR" \( -name .git -o -name data -o -name backups -o -name tests \) -prune \
    -o -type f -newer "$stamp" -print)" ]]; then
    cmd_push
  fi
}

# Find candidate addresses for the Pi on the LAN (Raspberry Pi MAC prefixes).
arp_candidates() {
  arp -an 2>/dev/null | grep -iE ' (2c:cf:67|d8:3a:dd|88:a2:9e|dc:a6:32|e4:5f:1|b8:27:eb|28:cd:c1):' |
    sed -E 's/.*\(([0-9.]+)\).*/\1/' || true
}

# ssh_works <user@host|alias> [port]
ssh_works() {
  local probe=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o AddressFamily=inet)
  # shellcheck disable=SC2046 # key_opts prints separate words on purpose
  ssh "${probe[@]}" $(key_opts) -p "${2:-22}" "$1" true >/dev/null 2>&1 # lint:allow ssh-opts (probe: any host/port, short timeout)
}

# Ports to try: the configured one first, then 22 (a fresh Pi before setup).
ssh_ports() { if [[ "$SSH_PORT" == 22 ]]; then echo 22; else echo "$SSH_PORT 22"; fi; }

write_alias() {
  local host=$1 port=$2
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  ensure_block "$HOME/.ssh/config" "Host pi5
  HostName $host
  Port $port
  User $PI_USER
  IdentityFile $(ssh_key)
  IdentitiesOnly yes
  AddressFamily inet
  ControlMaster auto
  ControlPath ~/.ssh/cm-pi5-%r@%h:%p
  ControlPersist 10m
  ServerAliveInterval 15" 600
}

# After setup moves sshd to SSH_PORT, point the alias at the new port.
sync_ssh_port() {
  local cur host
  has_alias || return 0
  cur=$(alias_field Port)
  [[ "$cur" != "$SSH_PORT" ]] || return 0
  host=$(alias_field HostName)
  if ssh_works "$PI_USER@$host" "$SSH_PORT"; then
    write_alias "$host" "$SSH_PORT"
    ok "SSH moved to port $SSH_PORT; 'ssh pi5' updated"
  fi
}

cmd_connect() {
  local host=${1:-$PI_HOST} h port found="" fport=""
  log "Looking for the Pi ($PI_USER@$host)"
  for h in "$host" $(if valid_ip "${LAN_IP:-}"; then printf '%s' "$LAN_IP"; fi) $(arp_candidates); do
    for port in $(ssh_ports); do
      info "trying $PI_USER@$h port $port"
      if ssh_works "$PI_USER@$h" "$port"; then
        found=$h
        fport=$port
        break 2
      fi
    done
  done
  if [[ -z "$found" ]]; then
    warn "could not log in to the Pi over SSH. Check:"
    info "- The Pi has finished booting (first boot takes 2-3 minutes; the green LED stops flickering)."
    info "- Wi-Fi name/password/country in Raspberry Pi Imager were correct (re-flash if unsure)."
    info "- Your Mac is on the same network (not a guest network)."
    info "- The username matches PI_USER=$PI_USER, and Imager had your public key (~/.ssh/id_ed25519.pub)."
    info "- Re-flashed the card? Forget old host keys: ssh-keygen -R $host; ssh-keygen -R '[$host]:$SSH_PORT'"
    info "- Try the IP from your router's device list: pi5 connect <ip>"
    return 1
  fi
  write_alias "$found" "$fport"
  if [[ -f "$PI5_LOCAL_CONF" && "$found" != "$PI_HOST" ]]; then set_conf_var PI_HOST "$found"; fi
  ok "connected: 'ssh pi5' now logs in to $PI_USER@$found (port $fport)"
  if [[ "$fport" != "$SSH_PORT" ]]; then info "SSH is still on $fport; 'pi5 setup' moves it to $SSH_PORT"; fi
}

cmd_tunnel() {
  local ip args
  ip=$(remote config get LAN_IP | tr -d '\r')
  valid_ip "$ip" || die "could not read LAN_IP from the Pi"
  args=(-L "${PIHOLE_WEB_PORT}:${ip}:${PIHOLE_WEB_PORT}")
  if is_yes "$ENABLE_BESZEL"; then args+=(-L "${BESZEL_PORT}:${ip}:${BESZEL_PORT}"); fi
  if is_yes "$ENABLE_KUMA"; then args+=(-L "${KUMA_PORT}:${ip}:${KUMA_PORT}"); fi
  if is_yes "$ENABLE_HOMEPAGE"; then args+=(-L "${HOMEPAGE_PORT}:${ip}:${HOMEPAGE_PORT}"); fi
  log "SSH tunnel open (Ctrl-C to close)"
  info "Pi-hole admin: http://localhost:${PIHOLE_WEB_PORT}/admin  (password: PIHOLE_PASS in pi5.local.conf)"
  if is_yes "$ENABLE_BESZEL"; then info "Beszel:        http://localhost:${BESZEL_PORT}"; fi
  if is_yes "$ENABLE_KUMA"; then info "Uptime Kuma:   http://localhost:${KUMA_PORT}"; fi
  if is_yes "$ENABLE_HOMEPAGE"; then info "Homepage:      http://localhost:${HOMEPAGE_PORT}"; fi
  info "command: ssh -N ${args[*]} $(ssh_target)"
  ssh "${SSH_OPTS[@]}" -N "${args[@]}" "$(ssh_target)"
}

# Run a command remotely and copy back any file it announces with PI5_FETCH:<path>.
remote_fetch() {
  local out f dest="$PI5_DIR/backups"
  out=$(mktemp)
  remote "$@" | tee "$out"
  mkdir -p "$dest"
  while read -r f; do
    [[ -n "$f" ]] || continue
    remote_raw "sudo cat '$f'" >"$dest/$(basename "$f")"
    ok "copied to $dest/$(basename "$f")"
  done < <(grep -o 'PI5_FETCH:[^[:space:]]*' "$out" | cut -d: -f2- || true)
  rm -f "$out"
}

controller_restore() {
  local file=${1:-}
  [[ -f "$file" ]] || die "usage: pi5 restore <backup.tar.gz>"
  auto_push
  ssh "${SSH_OPTS[@]}" "$(ssh_target)" "cat > /tmp/pi5-restore.tar.gz" <"$file"
  remote restore /tmp/pi5-restore.tar.gz
}

controller_update() {
  if git -C "$PI5_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 &&
    git -C "$PI5_DIR" remote get-url origin >/dev/null 2>&1; then
    log "git pull (fast-forward only)"
    git -C "$PI5_DIR" pull --ff-only || warn "git pull failed; continuing with local copy"
  fi
  cmd_push
  remote update "$@"
}
