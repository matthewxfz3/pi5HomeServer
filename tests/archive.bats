#!/usr/bin/env bats
load helper

setup() {
  setup_common
  export PI5_MODE=node PI5_ROOT="$T/root"
  fill_secrets
}

drive_conf() {
  conf ENABLE_GDRIVE=yes GOOGLE_DRIVE_CLIENT_ID=cid.apps.googleusercontent.com GOOGLE_DRIVE_CLIENT_SECRET=csecret \
    GOOGLE_DRIVE_FOLDER_ID=1folderid
  conf "GOOGLE_DRIVE_TOKEN='{\"access_token\":\"a1\",\"refresh_token\":\"r1\",\"expiry\":\"x\"}'"
}

# mkfile <path> <bytes> <age in days>
mkfile() {
  mkdir -p "$(dirname "$1")"
  head -c "$2" /dev/zero >"$1"
  touch -t "$(date -v-"$3"d +%Y%m%d%H%M 2>/dev/null || date -d "$3 days ago" +%Y%m%d%H%M)" "$1"
}

@test "archive select: only files older than keep-days, oldest first, stops at the day's cap" {
  r="$T/data"
  mkfile "$r/runs/a.json" 100 40
  mkfile "$r/runs/a/NVDA.json" 300 35
  mkfile "$r/runs/b.json" 100 31
  mkfile "$r/runs/new.json" 100 2
  mkfile "$r/logs/x.json" 50 60
  run python3 "$REPO/lib/pi/archive_select.py" --root "$r" --dir runs --dir logs --keep-days 30 --cap-bytes 449 --out "$T/list"
  [ "$status" -eq 0 ]
  # oldest first: x (60 d), a (40 d), a/NVDA (35 d, would pass the cap: stop; b waits too)
  [ "$(cat "$T/list")" = "$(printf 'logs/x.json\nruns/a.json')" ]
  [[ "$output" == *'"eligible_files": 4'* && "$output" == *'"selected_bytes": 150'* && "$output" == *'"deferred_files": 2'* ]]
}

@test "archive select: cap 0 (allowance used up) selects nothing" {
  mkfile "$T/data/runs/a.json" 100 40
  run python3 "$REPO/lib/pi/archive_select.py" --root "$T/data" --dir runs --keep-days 30 --cap-bytes 0 --out "$T/list"
  [ "$status" -eq 0 ]
  [ ! -s "$T/list" ]
  [[ "$output" == *'"deferred_files": 1'* ]]
}

@test "archive: today's uploads count against the cap; other days do not" {
  mkdir -p "$PI5_STATE_DIR"
  printf '%s 1000\n%s 500\n2001-01-01 999999\n' "$(date +%F)" "$(date +%F)" >"$PI5_STATE_DIR/gdrive-uploads"
  fn "uploaded_today; gb_bytes 256"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 1500 ]
  [ "${lines[1]}" = 274877906944 ]
}

@test "archive: rclone config rewritten only for a new sign-in, not for rclone's own token refresh" {
  drive_conf
  fn "write_rclone_conf; echo changed=\$LAST_CHANGED"
  [[ "$output" == *changed=1* ]]
  f="$PI5_STATE_DIR/rclone.conf"
  grep -q '^root_folder_id = 1folderid$' "$f"
  [ "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" = 600 ]
  # rclone refreshed the access token in place: same refresh token -> leave it
  sed -i.bak 's/"a1"/"a2-refreshed"/' "$f"
  fn "write_rclone_conf; echo changed=\$LAST_CHANGED"
  [[ "$output" == *changed=0* ]]
  grep -q a2-refreshed "$f"
  # signed in again (new refresh token) -> rewrite
  conf "GOOGLE_DRIVE_TOKEN='{\"access_token\":\"a9\",\"refresh_token\":\"r2\"}'"
  fn "write_rclone_conf; echo changed=\$LAST_CHANGED"
  [[ "$output" == *changed=1* ]]
  grep -q '"r2"' "$f"
}

@test "config: Drive archive needs the sign-in and sane limits" {
  conf ENABLE_GDRIVE=yes
  PI5_MODE=controller run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"GOOGLE_DRIVE_TOKEN is not set"* && "$output" == *"GOOGLE_DRIVE_FOLDER_ID is not set"* ]]
  drive_conf
  conf GDRIVE_DAILY_UPLOAD_GB=800 GDRIVE_BWLIMIT=fast
  PI5_MODE=controller run "$REPO/pi5" config check --strict
  [ "$status" -ne 0 ]
  [[ "$output" == *"GDRIVE_DAILY_UPLOAD_GB must be 1-750"* && "$output" == *"GDRIVE_BWLIMIT must be like 8M"* ]]
  conf GDRIVE_DAILY_UPLOAD_GB=256 GDRIVE_BWLIMIT=8M
  PI5_MODE=controller run "$REPO/pi5" config check --strict
  [ "$status" -eq 0 ]
}

@test "config show masks the Drive client secret and token" {
  drive_conf
  PI5_MODE=controller run "$REPO/pi5" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *csecret* && "$output" != *'"r1"'* ]]
}
