# shellcheck shell=bash
# Pi: setup step "ssh": step_ssh (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_ssh="ssh"

step_ssh() {
  if [[ "$SSH_PASSWORD_AUTH" == no ]]; then
    if ! grep -qsE '^(ssh|ecdsa|sk-)' /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; then
      die "no SSH public key installed; refusing to disable password login (you would be locked out)"
    fi
  fi
  if [[ "$(ufw status 2>/dev/null || true)" == *"Status: active"* ]] && valid_cidr "$LAN_CIDR"; then
    ufw allow from "$LAN_CIDR" to any port "$SSH_PORT" proto tcp comment 'pi5 ssh' >/dev/null
  fi
  put_file /etc/ssh/sshd_config.d/10-pi5.conf 644 <<EOF
# Managed by pi5HomeServer
Port ${SSH_PORT}
PasswordAuthentication ${SSH_PASSWORD_AUTH}
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
X11Forwarding no
MaxAuthTries 4
EOF
  local sshd_changed=$LAST_CHANGED
  if [[ $sshd_changed -eq 1 ]] && ! sshd -t; then
    rm -f /etc/ssh/sshd_config.d/10-pi5.conf
    die "sshd rejected the config; reverted"
  fi
  # Socket-activated sshd (ssh.socket) ignores Port: move the socket instead.
  if systemctl is-active --quiet ssh.socket 2>/dev/null; then
    put_file /etc/systemd/system/ssh.socket.d/pi5.conf 644 < <(printf '[Socket]\nListenStream=\nListenStream=%s\n' "$SSH_PORT")
    if [[ $LAST_CHANGED -eq 1 ]]; then
      systemctl daemon-reload
      systemctl restart ssh.socket
    fi
  elif [[ $sshd_changed -eq 1 ]]; then
    systemctl reload ssh 2>/dev/null || systemctl reload sshd
  fi
  sleep 1
  if [[ -z "$(ss -Htln "sport = :$SSH_PORT" 2>/dev/null || true)" ]]; then
    die "sshd is not listening on port $SSH_PORT. Your current session stays open: check 'journalctl -u ssh'"
  fi
  if is_yes "$ENABLE_FAIL2BAN"; then
    apt_install fail2ban python3-systemd
    put_file /etc/fail2ban/jail.d/pi5.local 644 <<EOF
# Managed by pi5HomeServer
[sshd]
enabled  = true
backend  = systemd
port     = ${SSH_PORT}
maxretry = 5
findtime = 10m
bantime  = 1h
EOF
    systemctl enable --quiet fail2ban
    if [[ $LAST_CHANGED -eq 1 ]]; then systemctl restart fail2ban; fi
  fi
  ok "ssh hardened (port $SSH_PORT, keys only, no root login)"
}

check_ssh() {
  host_only ssh || return 0
  if [[ -n "$(ss -Htln "sport = :$SSH_PORT" 2>/dev/null || true)" ]]; then
    report PASS ssh "listening on port $SSH_PORT"
  else
    report FAIL ssh "not listening on port $SSH_PORT" "pi5 setup ssh (from a session that is still open)"
  fi
  if [[ "$SSH_PORT" != 22 && -n "$(ss -Htln "sport = :22" 2>/dev/null || true)" ]]; then
    report WARN ssh-port-22 "sshd still listens on 22" "pi5 setup ssh"
  fi
}
