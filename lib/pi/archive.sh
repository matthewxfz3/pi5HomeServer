# shellcheck shell=bash
# Pi: `pi5 archive`: move old history from the SD card to a Google Drive folder (ENABLE_GDRIVE).
#
# - rclone signs in as you (OAuth client + token from pi5.local.conf; a service account cannot
#   store files in a personal Drive). Config: $PI5_STATE_DIR/rclone.conf (root, 600).
# - A daily timer (pi5-archive.timer) runs `pi5 archive run`: files older than GDRIVE_KEEP_DAYS
#   (1 day when the disk is above GDRIVE_DISK_HIGH_PCT) are uploaded oldest first and removed
#   locally, within what is left of the GDRIVE_DAILY_UPLOAD_GB allowance for the day.
# - Gentle on Google: GDRIVE_TPS API calls/s, GDRIVE_BWLIMIT bytes/s, 2 transfers at a time.
# - The folder is mounted read-only at GDRIVE_MOUNT (pi5-gdrive.service) for browsing:
#   read-only, so nothing can upload around the daily cap.

GDRIVE_REMOTE=gd
GDRIVE_DIRS="data/trader/runs data/trader/tradingagents/logs"

gdrive_conf() { printf '%s/rclone.conf' "$PI5_STATE_DIR"; }
gdrive_status_file() { printf '%s/gdrive.json' "$PI5_STATE_DIR"; }
gdrive_ledger() { printf '%s/gdrive-uploads' "$PI5_STATE_DIR"; }

# rclone with this repo's config and the load limits.
rc() {
  rclone --config "$(gdrive_conf)" --tpslimit "${GDRIVE_TPS:-4}" --tpslimit-burst 1 \
    --bwlimit "${GDRIVE_BWLIMIT:-8M}" --transfers 2 --checkers 2 --drive-chunk-size 8M \
    --retries 3 --low-level-retries 5 "$@"
}

rclone_conf_body() {
  printf '[%s]\ntype = drive\nscope = drive\nclient_id = %s\nclient_secret = %s\nroot_folder_id = %s\ntoken = %s\n' \
    "$GDRIVE_REMOTE" "$GOOGLE_DRIVE_CLIENT_ID" "$GOOGLE_DRIVE_CLIENT_SECRET" "$GOOGLE_DRIVE_FOLDER_ID" \
    "$GOOGLE_DRIVE_TOKEN"
}

# rclone refreshes the access token and saves it back into its config, so the file differs from
# the rendered one after the first hour. Rewrite it only when something else changed (client,
# folder, or a new sign-in = a different refresh token); otherwise setup would report a change
# every time and put back a stale access token.
write_rclone_conf() {
  local f new old_rt new_rt
  f=$(gdrive_conf)
  new=$(rclone_conf_body)
  LAST_CHANGED=0
  if [[ -f "$f" ]]; then
    old_rt=$(sed -n 's/^token = //p' "$f" | jq -r '.refresh_token // empty' 2>/dev/null || true)
    new_rt=$(jq -r '.refresh_token // empty' <<<"$GOOGLE_DRIVE_TOKEN" 2>/dev/null || true)
    if [[ -n "$old_rt" && "$old_rt" == "$new_rt" ]] &&
      [[ "$(grep -v '^token = ' "$f")" == "$(grep -v '^token = ' <<<"$new")" ]]; then
      return 0
    fi
  fi
  put_file "$f" 600 < <(printf '%s\n' "$new")
}

# Bytes uploaded today (local date), from the ledger: "YYYY-MM-DD bytes" per run.
uploaded_today() {
  local f
  f=$(gdrive_ledger)
  [[ -f "$f" ]] || {
    echo 0
    return 0
  }
  awk -v d="$(date +%F)" '$1 == d { s += $2 } END { printf "%.0f\n", s + 0 }' "$f"
}

gb_bytes() { awk -v g="$1" 'BEGIN { printf "%.0f\n", g * 1024 * 1024 * 1024 }'; }

disk_pct() { df -P "$1" | awk 'NR == 2 { sub("%", "", $5); print $5 }'; }

archive_run() {
  local dry=0 cap used rem pct keep pressure=no list sel n moved=0 failed=0 err="" rel sz dirs=() d
  local pruned=0 about used_remote="" total_remote="" started
  if [[ "${1:-}" == --dry-run ]]; then dry=1; fi
  is_yes "${ENABLE_GDRIVE:-}" || die "the Drive archive is off: set ENABLE_GDRIVE=yes in pi5.local.conf, then: pi5 setup archive"
  [[ -f "$(gdrive_conf)" ]] || die "no rclone config: run pi5 setup archive"
  started=$(date -Is)
  cap=$(gb_bytes "$GDRIVE_DAILY_UPLOAD_GB")
  used=$(uploaded_today)
  rem=$((cap - used))
  if [[ $rem -lt 0 ]]; then rem=0; fi
  pct=$(disk_pct "$PI5_DIR")
  keep=$GDRIVE_KEEP_DAYS
  if [[ "$pct" -ge "$GDRIVE_DISK_HIGH_PCT" ]]; then
    keep=1
    pressure=yes
  fi
  for d in $GDRIVE_DIRS; do dirs+=(--dir "$d"); done
  if is_yes "${GDRIVE_BACKUPS:-}"; then dirs+=(--dir backups); fi
  list=$(mktemp)
  sel=$(python3 "$PI5_DIR/lib/pi/archive_select.py" --root "$PI5_DIR" "${dirs[@]}" \
    --keep-days "$keep" --cap-bytes "$rem" --out "$list")
  n=$(jq -r .selected_files <<<"$sel")
  log "Drive archive: $n files ($(jq -r .selected_bytes <<<"$sel") bytes) older than $keep days; disk ${pct}%; uploaded today $used of $cap bytes"
  if [[ $dry -eq 1 ]]; then
    cat "$list"
    jq . <<<"$sel"
    rm -f "$list"
    return 0
  fi

  if [[ "$n" -gt 0 ]]; then
    # Sizes before the move: a file gone from the Pi afterwards was uploaded (rclone move deletes
    # the local copy only after the upload is verified).
    local sizes
    sizes=$(mktemp)
    while IFS= read -r rel; do
      printf '%s\t%s\n' "$(wc -c <"$PI5_DIR/$rel" | tr -d ' ')" "$rel"
    done <"$list" >"$sizes"
    if ! rc move "$PI5_DIR" "$GDRIVE_REMOTE:$HOSTNAME" --files-from "$list" --no-traverse \
      --max-transfer "$rem" --cutoff-mode cautious --log-level NOTICE; then
      err="rclone move failed (see: journalctl -u pi5-archive)"
    fi
    while IFS=$'\t' read -r sz rel; do
      if [[ -e "$PI5_DIR/$rel" ]]; then failed=$((failed + 1)); else moved=$((moved + sz)); fi
    done <"$sizes"
    rm -f "$sizes"
    mkdir -p "$(dirname "$(gdrive_ledger)")"
    printf '%s %s\n' "$(date +%F)" "$moved" >>"$(gdrive_ledger)"
    for d in $GDRIVE_DIRS; do
      if [[ -d "$PI5_DIR/$d" ]]; then find "$PI5_DIR/$d" -mindepth 1 -type d -empty -delete 2>/dev/null || true; fi
    done
  fi
  rm -f "$list"

  # TradingAgents' market-data cache is re-downloadable: prune it locally, no upload.
  if [[ -d "$PI5_DIR/data/trader/tradingagents/cache" ]]; then
    pruned=$(find "$PI5_DIR/data/trader/tradingagents/cache" -type f -mtime +"$GDRIVE_KEEP_DAYS" -print -delete 2>/dev/null | wc -l | tr -d ' ')
  fi

  # One API call for the Drive's usage.
  if about=$(rc about "$GDRIVE_REMOTE:" --json 2>/dev/null); then
    used_remote=$(jq -r '.used // empty' <<<"$about")
    total_remote=$(jq -r '.total // empty' <<<"$about")
  fi

  local doc
  doc=$(jq -n --arg started "$started" --arg finished "$(date -Is)" --arg err "$err" --arg pressure "$pressure" \
    --argjson sel "$sel" --argjson moved "$moved" --argjson failed "$failed" --argjson pruned "$pruned" \
    --argjson today "$(uploaded_today)" --argjson cap "$cap" --argjson pct "$(disk_pct "$PI5_DIR")" \
    --argjson keep "$keep" --arg used_remote "$used_remote" --arg total_remote "$total_remote" \
    --arg folder "$HOSTNAME" '{
      last_run: $finished, started: $started, ok: ($err == ""), error: $err, keep_days: $keep,
      disk_pressure: ($pressure == "yes"), disk_pct: $pct,
      files_moved: (($sel.selected_files) - $failed), bytes_moved: $moved, files_failed: $failed,
      deferred_files: $sel.deferred_files, deferred_bytes: $sel.deferred_bytes,
      uploaded_today: $today, daily_cap: $cap, cache_files_pruned: $pruned, remote_folder: $folder,
      drive_used: (if $used_remote == "" then null else ($used_remote | tonumber) end),
      drive_total: (if $total_remote == "" then null else ($total_remote | tonumber) end)}')
  put_status "$doc"
  if [[ -n "$err" ]]; then die "$err"; fi
  ok "Drive archive: moved $((n - failed)) files ($moved bytes), $(jq -r .deferred_files <<<"$sel") wait for tomorrow's allowance, pruned $pruned cache files"
}

# Saved in the state dir; also published for Homepage via pi5-stats-http (127.0.0.1:9101).
put_status() {
  local f
  f=$(gdrive_status_file)
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$1" >"$f"
  publish_gdrive_status
}

publish_gdrive_status() {
  local d f
  d=$(p /run/pi5-stats)
  f=$(gdrive_status_file)
  if [[ -d "$d" && -f "$f" ]]; then
    jq --argjson mounted "$(if mountpoint -q "$GDRIVE_MOUNT" 2>/dev/null; then echo true; else echo false; fi)" \
      '. + {mounted: $mounted}' "$f" >"$d/gdrive.json.tmp" && mv "$d/gdrive.json.tmp" "$d/gdrive.json"
  fi
}

cmd_archive() {
  local sub=${1:-status}
  shift || true
  case "$sub" in
  run) archive_run "$@" ;;
  status)
    is_yes "${ENABLE_GDRIVE:-}" || die "the Drive archive is off (ENABLE_GDRIVE=no)"
    printf 'mount     %s %s\n' "$GDRIVE_MOUNT" "$(if mountpoint -q "$GDRIVE_MOUNT"; then echo "(mounted, read-only)"; else echo "(NOT mounted)"; fi)"
    printf 'today     %s of %s bytes uploaded\n' "$(uploaded_today)" "$(gb_bytes "$GDRIVE_DAILY_UPLOAD_GB")"
    printf 'next run  %s\n' "$(systemctl show -p NextElapseUSecRealtime --value pi5-archive.timer 2>/dev/null || echo -)"
    if [[ -f "$(gdrive_status_file)" ]]; then jq . "$(gdrive_status_file)"; else echo "no archive run yet"; fi
    ;;
  *) die "usage: pi5 archive status|run [--dry-run]" ;;
  esac
}
