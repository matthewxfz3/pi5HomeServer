# shellcheck shell=bash
# Pi: setup step "archive": step_archive (apply) and the doctor checks that verify it.
# Google Drive archive (ENABLE_GDRIVE): rclone config, read-only mount, daily archive timer.
# The work itself is in lib/pi/archive.sh.

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_archive="gdrive"

GDRIVE_UNITS="pi5-gdrive.service pi5-archive.service pi5-archive.timer"

step_archive() {
  local u units_changed=0 conf_changed
  if ! is_yes "${ENABLE_GDRIVE:-}"; then
    systemctl disable --quiet --now pi5-archive.timer pi5-gdrive.service 2>/dev/null || true
    ok "Drive archive off (ENABLE_GDRIVE=no)"
    return 0
  fi
  apt_install rclone fuse3 jq python3
  write_rclone_conf
  conf_changed=$LAST_CHANGED
  RCLONE_CONF=$(gdrive_conf)
  export PI5_DIR RCLONE_CONF GDRIVE_MOUNT GDRIVE_ARCHIVE_AT
  for u in $GDRIVE_UNITS; do
    put_file "$(p "/etc/systemd/system/$u")" 644 < <(render "$PI5_DIR/templates/$u")
    if [[ $LAST_CHANGED -eq 1 ]]; then units_changed=1; fi
  done
  if [[ $units_changed -eq 1 ]]; then systemctl daemon-reload; fi
  # One cheap call to fail early on a bad sign-in or folder ID; creates the Pi's folder.
  rc mkdir "$GDRIVE_REMOTE:$HOSTNAME" ||
    die "cannot write to the Drive folder: check GOOGLE_DRIVE_FOLDER_ID / GOOGLE_DRIVE_TOKEN (pi5 archive status)"
  mkdir -p "$GDRIVE_MOUNT"
  systemctl enable --quiet --now pi5-gdrive.service pi5-archive.timer
  if [[ $units_changed -eq 1 || $conf_changed -eq 1 ]]; then systemctl restart pi5-gdrive.service; fi
  publish_gdrive_status
  ok "Drive archive: $GDRIVE_MOUNT (read-only), daily at $GDRIVE_ARCHIVE_AT, at most ${GDRIVE_DAILY_UPLOAD_GB} GB/day"
}

check_gdrive() {
  is_yes "${ENABLE_GDRIVE:-}" || return 0
  host_only gdrive || return 0
  local f last age
  if mountpoint -q "$GDRIVE_MOUNT"; then
    report PASS gdrive-mount "$GDRIVE_MOUNT (read-only)"
  else
    report FAIL gdrive-mount "$GDRIVE_MOUNT not mounted" "journalctl -u pi5-gdrive ; pi5 setup archive"
  fi
  if ! systemctl is-active --quiet pi5-archive.timer; then
    report FAIL gdrive-archive "daily timer not active" "pi5 setup archive"
    return 0
  fi
  f=$(gdrive_status_file)
  if [[ ! -f "$f" ]]; then
    report PASS gdrive-archive "no run yet; daily at $GDRIVE_ARCHIVE_AT"
    return 0
  fi
  last=$(jq -r '.last_run' "$f")
  age=$(($(date +%s) - $(date -d "$last" +%s 2>/dev/null || echo 0)))
  if [[ "$(jq -r '.ok' "$f")" != true ]]; then
    report FAIL gdrive-archive "last run $last failed: $(jq -r '.error' "$f")" "journalctl -u pi5-archive ; pi5 archive run"
  elif [[ $age -gt $((26 * 3600)) ]]; then
    report WARN gdrive-archive "no run since $last" "journalctl -u pi5-archive"
  else
    report PASS gdrive-archive "$(jq -r '"last run moved \(.files_moved) files (\(.bytes_moved) B); today \(.uploaded_today) of \(.daily_cap) B; \(.deferred_files) waiting"' "$f")"
  fi
}
