# shellcheck shell=bash
# Pi: update, backup, restore.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

cmd_update() {
  need_root update
  if can_detach; then
    run_detached pi5-update update --foreground
    return
  fi
  log "Updating containers"
  compose pull --quiet
  compose up -d --remove-orphans
  docker image prune -f >/dev/null
  ok "containers updated (OS packages update automatically via unattended-upgrades)"
}

cmd_backup() {
  need_root backup
  local dest=${1:-$PI5_DIR/backups} ts file d items=(pi5.local.conf)
  ts=$(date +%Y%m%d-%H%M%S)
  mkdir -p "$dest"
  file="$dest/pi5-backup-$ts.tar.gz"
  for d in data/xray data/pihole data/beszel data/uptime-kuma data/trader; do
    if [[ -d "$PI5_DIR/$d" ]]; then items+=("$d"); fi
  done
  tar -czf "$file" -C "$PI5_DIR" --exclude 'data/pihole/pihole-FTL.db*' --exclude 'data/trader/tradingagents/cache' "${items[@]}"
  chmod 600 "$file"
  ok "backup: $file ($(du -h "$file" | cut -f1))"
  if [[ -n "${BACKUP_DEST:-}" ]]; then
    rsync -a "$file" "$BACKUP_DEST/" && ok "copied to $BACKUP_DEST"
  fi
  printf 'PI5_FETCH:%s\n' "$file"
}

cmd_restore() {
  need_root restore
  local file=${1:-}
  [[ -f "$file" ]] || die "usage: pi5 restore <backup.tar.gz>"
  log "Restoring $file"
  compose down || true
  tar -xzf "$file" -C "$PI5_DIR"
  chmod 600 "$PI5_DIR/pi5.local.conf"
  load_conf
  resolve_net
  compose up -d
  ok "restored; run 'pi5 doctor' to verify"
}
