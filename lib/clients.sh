# shellcheck shell=bash
# VLESS share links and QR codes. Shared; bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

client_link() {
  local name=$1 host k uuid
  host=$(public_host)
  [[ -n "$host" ]] || die "no public host: set DUCKDNS_SUBDOMAIN or PUBLIC_HOST"
  k="XRAY_UUID_$name"
  uuid=${!k-}
  [[ -n "$uuid" ]] || die "no UUID for client '$name' (run: pi5 init)"
  printf 'vless://%s@%s:%s?encryption=none&flow=%s&security=reality&sni=%s&fp=%s&pbk=%s&sid=%s&type=tcp&headerType=none#pi5-%s\n' \
    "$uuid" "$host" "$XRAY_PORT" "$XRAY_FLOW" "$REALITY_SNI" "$REALITY_FINGERPRINT" \
    "$REALITY_PUBLIC_KEY" "$REALITY_SHORT_ID" "$name"
}

cmd_client() {
  local names="${1:-$(client_names)}" n link
  for n in $names; do
    link=$(client_link "$n")
    log "Client: $n"
    printf '%s\n' "$link"
    if have qrencode && [[ -t 1 ]]; then
      qrencode -t ansiutf8 -m 1 "$link"
    elif [[ -t 1 ]]; then
      info "(install qrencode to show a QR code)"
    fi
  done
  info "Import into: Streisand/Shadowrocket (iOS), v2rayNG (Android), v2rayN/Nekoray (desktop). See docs/clients.md"
}
