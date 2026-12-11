# shellcheck shell=bash
# Help and command dispatch (Mac and Pi). bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

usage() {
  cat <<EOF
pi5 $PI5_VERSION: set up, operate, monitor and debug pi5HomeServer (Raspberry Pi 5)

Run it on your Mac: commands are forwarded to the Pi over SSH.

Run with no arguments for the interactive menu (uses gum if installed).

Setup
  wizard [--reset]        guided setup: SD card (Part 1) to final validation (resumable)
  validate                final end-to-end validation (exposure, reboot, alerts, backup)
  flash                   write Raspberry Pi OS Lite + your settings to an SD card
  init                    create pi5.local.conf and generate secrets
  connect [host]          find the Pi and configure 'ssh pi5'
  push                    copy this repo + config to the Pi
  setup [step...]         install/configure (steps: $PI5_SETUP_STEPS)
  setup --attach          watch a running (or the last) setup
  config show|check|get   show config (secrets masked), validate, read a key

Operate
  up|down|restart [svc]   start/stop containers (xray, pihole, ...)
  update                  pull latest images and restart
  backup [dir]            back up config + data (copied back to ./backups)
  restore <file>          restore a backup
  client [name]           VLESS link + QR code for your devices

Monitor
  status                  one-screen summary
  monitor [secs]          live status
  top                     btop
  logs [svc] [-f]         container or service logs (svc: xray, pihole, setup, heartbeat, ddns, ssh)
  tunnel-stats            tunnel connections, traffic, DNS: last 6 h (JSON; ENABLE_HOMEPAGE)
  trader [sub]            paper-trading agent: status|run-now [--dry-run]|pause|resume|logs
  archive [sub]           Google Drive archive: status|run [--dry-run] (ENABLE_GDRIVE)

Debug
  doctor [--quiet]        health checks with fixes
  debug bundle            collect redacted diagnostics
  shell <svc>             shell inside a container
  bench                   RAM, DNS latency, upload/download speed
  ssh                     interactive shell on the Pi
  tunnel                  open Pi-hole admin at http://localhost:${PIHOLE_WEB_PORT:-8080} via SSH

Config: pi5.conf (defaults) + pi5.local.conf (secrets, overrides). Guide: docs/SETUP.md
EOF
}

controller_main() {
  local cmd=$1 o
  shift
  for o in $(key_opts); do SSH_OPTS+=("$o"); done
  case "$cmd" in
  init) cmd_init "$@" ;;
  config) cmd_config "$@" ;;
  client) cmd_client "$@" ;;
  wizard) cmd_wizard "$@" ;;
  menu) cmd_menu ;;
  flash) cmd_flash ;;
  __wait-ssh) wait_for_ssh "$@" ;;
  validate)
    ensure_alias
    auto_push
    cmd_validate
    ;;
  connect) cmd_connect "$@" ;;
  push) cmd_push ;;
  ssh)
    ensure_alias
    exec ssh "${SSH_OPTS[@]}" "$(ssh_target)" "$@"
    ;;
  tunnel)
    ensure_alias
    cmd_tunnel
    ;;
  backup | debug)
    ensure_alias
    auto_push
    remote_fetch "$cmd" "$@"
    ;;
  restore)
    ensure_alias
    controller_restore "$@"
    ;;
  update)
    ensure_alias
    controller_update "$@"
    ;;
  setup)
    ensure_alias
    auto_push
    local rc=0
    remote setup "$@" || rc=$?
    sync_ssh_port
    return $rc
    ;;
  up | down | restart | status | monitor | top | logs | doctor | shell | bench | heartbeat | ddns | tunnel-stats | trader | archive)
    ensure_alias
    auto_push
    remote "$cmd" "$@"
    ;;
  *) die "unknown command '$cmd' (see: pi5 help)" ;;
  esac
}

node_main() {
  local cmd=$1
  shift
  resolve_net
  case "$cmd" in
  init) cmd_init "$@" ;;
  config) cmd_config "$@" ;;
  client) cmd_client "$@" ;;
  setup) cmd_setup "$@" ;;
  up) compose up -d "$@" ;;
  down) compose down "$@" ;;
  restart) compose restart "$@" ;;
  update) cmd_update ;;
  backup) cmd_backup "$@" ;;
  restore) cmd_restore "$@" ;;
  status) cmd_status ;;
  monitor) cmd_monitor "$@" ;;
  top) if have btop; then exec btop; else exec top; fi ;;
  logs) cmd_logs "$@" ;;
  doctor) cmd_doctor "$@" ;;
  heartbeat) cmd_heartbeat ;;
  ddns) cmd_ddns ;;
  tunnel-stats) cmd_tunnel_stats "$@" ;;
  trader) cmd_trader "$@" ;;
  archive) cmd_archive "$@" ;;
  debug) cmd_debug "$@" ;;
  shell)
    [[ -n "${1:-}" ]] || die "usage: pi5 shell <container>"
    exec docker exec -it "$1" sh
    ;;
  bench) cmd_bench ;;
  wizard | menu | flash | validate | connect | push | ssh | tunnel) die "'$cmd' runs on your Mac, not on the Pi" ;;
  *) die "unknown command '$cmd' (see: pi5 help)" ;;
  esac
}

main() {
  local cmd=${1:-}
  if [[ $# -gt 0 ]]; then shift; fi
  if [[ -z "$cmd" ]]; then
    cmd=help
    if [[ -t 0 && -t 1 && -z "${PI5_YES:-}" && "$(detect_mode)" == controller ]]; then cmd=menu; fi
  fi
  case "$cmd" in
  help | -h | --help)
    load_conf 2>/dev/null || true
    usage
    return 0
    ;;
  version | -v | --version)
    printf 'pi5 %s\n' "$PI5_VERSION"
    return 0
    ;;
  esac
  load_conf
  if [[ "$(detect_mode)" == controller ]]; then
    controller_main "$cmd" "$@"
  else
    node_main "$cmd" "$@"
  fi
}
