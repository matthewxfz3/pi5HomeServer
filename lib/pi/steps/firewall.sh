# shellcheck shell=bash
# Pi: setup step "firewall": step_firewall (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_firewall="firewall exposure"

firewall_after_rules() {
  cat <<EOF
# DOCKER-USER: Docker-published ports bypass UFW. Only the LAN and Docker's own
# networks may open new connections to containers.
*filter
:DOCKER-USER - [0:0]
-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
-A DOCKER-USER -s ${LAN_CIDR} -j RETURN
-A DOCKER-USER -s 172.16.0.0/12 -j RETURN
-A DOCKER-USER -s 127.0.0.0/8 -j RETURN
-A DOCKER-USER -m conntrack --ctstate NEW -j DROP
-A DOCKER-USER -j RETURN
COMMIT
EOF
}

step_firewall() {
  apt_install ufw
  valid_cidr "$LAN_CIDR" || die "LAN_CIDR is unknown ('$LAN_CIDR'); set it in pi5.local.conf"
  local conn=${PI5_SSH_CONNECTION:-} client before after
  client=${conn%% *}
  if [[ -n "$client" ]]; then
    if valid_ip "$client"; then
      if [[ "$client" != 127.* ]] && ! ip_in_cidr "$client" "$LAN_CIDR"; then
        die "your SSH client ($client) is outside LAN_CIDR ($LAN_CIDR): enabling the firewall would lock you out"
      fi
    elif [[ "$client" != fe80:* ]]; then
      die "your SSH session uses IPv6 ($client). Reconnect over IPv4 ('pi5 connect' sets AddressFamily inet)"
    fi
  fi
  before=$(ufw show added 2>/dev/null || true)
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw allow from "$LAN_CIDR" to any port "$SSH_PORT" proto tcp comment 'pi5 ssh' >/dev/null
  ufw allow from fe80::/10 to any port "$SSH_PORT" proto tcp comment 'pi5 ssh link-local' >/dev/null
  ufw allow "$XRAY_PORT/tcp" comment 'pi5 xray (public)' >/dev/null
  ufw allow from "$LAN_CIDR" to any port 53 comment 'pi5 dns' >/dev/null
  ufw allow from "$LAN_CIDR" to any port "$PIHOLE_WEB_PORT" proto tcp comment 'pi5 pihole web' >/dev/null
  ufw allow from "$LAN_CIDR" to any port 5353 proto udp comment 'pi5 mdns' >/dev/null
  if is_yes "$ENABLE_BESZEL"; then ufw allow from "$LAN_CIDR" to any port "$BESZEL_PORT" proto tcp comment 'pi5 beszel' >/dev/null; fi
  if is_yes "$ENABLE_KUMA"; then ufw allow from "$LAN_CIDR" to any port "$KUMA_PORT" proto tcp comment 'pi5 kuma' >/dev/null; fi
  if is_yes "$ENABLE_HOMEPAGE"; then ufw allow from "$LAN_CIDR" to any port "$HOMEPAGE_PORT" proto tcp comment 'pi5 homepage' >/dev/null; fi
  local lp
  for lp in ${LAN_PORTS:-}; do
    if [[ "$lp" == */* ]]; then
      ufw allow from "$LAN_CIDR" to any port "${lp%/*}" proto "${lp#*/}" comment 'pi5 lan service' >/dev/null
    else
      ufw allow from "$LAN_CIDR" to any port "$lp" comment 'pi5 lan service' >/dev/null
    fi
  done
  after=$(ufw show added 2>/dev/null || true)
  if [[ "$before" != "$after" ]]; then changed "ufw rules updated"; fi
  ensure_block /etc/ufw/after.rules "$(firewall_after_rules)" 640
  if [[ "$(ufw status)" != *"Status: active"* ]]; then
    ufw --force enable >/dev/null
    changed "ufw enabled"
  elif [[ $LAST_CHANGED -eq 1 ]]; then
    ufw reload >/dev/null
  fi
  ok "firewall: only ${XRAY_PORT}/tcp open to the internet; SSH/DNS/web from $LAN_CIDR only"
}

check_firewall() {
  host_only firewall || return 0
  local st open
  st=$(ufw status 2>/dev/null || true)
  if [[ "$st" != *"Status: active"* ]]; then
    report FAIL firewall "ufw inactive" "pi5 setup firewall"
    return 0
  fi
  # Rules whose source ("From") is Anywhere; comments may follow the source.
  open=$(awk '{ for (i = 2; i <= NF; i++) if ($i == "ALLOW") { j = i + 1; if ($j == "IN") j++
           if ($j == "Anywhere") print $1; break } }' <<<"$st" | sed 's,/.*,,' | sort -u | grep -vx "$XRAY_PORT" || true)
  if [[ -n "$open" ]]; then
    report FAIL firewall "open to anywhere: $(echo "$open" | tr '\n' ' ')" "only $XRAY_PORT should be public; remove with: sudo ufw status numbered / ufw delete N"
  else
    report PASS firewall "only ${XRAY_PORT}/tcp public"
  fi
  if [[ "$(iptables -S DOCKER-USER 2>/dev/null || true)" == *"-s $LAN_CIDR -j RETURN"* ]]; then
    report PASS docker-user "Docker ports limited to LAN"
  else
    report WARN docker-user "DOCKER-USER rule missing" "pi5 setup firewall (needs Docker running)"
  fi
}

check_exposure() {
  local pub
  pub=$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E '0\.0\.0\.0:|\[::\]:|:::' || true)
  if [[ -z "$pub" ]]; then report PASS exposure "no container publishes on 0.0.0.0"; else
    report FAIL exposure "$pub" "bind ports to \${LAN_IP} in compose.yml"
  fi
}
