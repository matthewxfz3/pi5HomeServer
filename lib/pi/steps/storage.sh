# shellcheck shell=bash
# Pi: setup step "storage": step_storage (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_storage="noatime journald"

fstab_noatime() {
  local f new
  f=$(p /etc/fstab)
  [[ -f "$f" ]] || return 0
  new=$(awk -v OFS='\t' '!/^[[:space:]]*#/ && $2=="/" && $4 !~ /(^|,)noatime(,|$)/ {$4=$4",noatime"} {print}' "$f")
  if [[ "$new" != "$(cat "$f")" ]]; then
    if [[ ! -f "$f.pi5.bak" ]]; then cp -p "$f" "$f.pi5.bak"; fi
    put_file "$f" 644 < <(printf '%s\n' "$new")
    if [[ -z "$PI5_ROOT" ]]; then mount -o remount,noatime / || mark_reboot; fi
  fi
}

step_storage() {
  fstab_noatime
  put_file "$(p /etc/systemd/journald.conf.d/pi5.conf)" 644 <<EOF
[Journal]
Storage=${JOURNAL_STORAGE}
SystemMaxUse=${JOURNAL_MAX}
RuntimeMaxUse=${JOURNAL_MAX}
EOF
  if [[ $LAST_CHANGED -eq 1 && -z "$PI5_ROOT" ]]; then systemctl restart systemd-journald; fi
  ok "storage tuned (noatime, journald <= $JOURNAL_MAX)"
}

check_noatime() {
  host_only noatime || return 0
  local o
  o=$(findmnt -no OPTIONS / 2>/dev/null || true)
  if [[ ",$o," == *,noatime,* ]]; then report PASS noatime "root mounted noatime"; else
    report WARN noatime "root options: ${o:-?}" "pi5 setup storage"
  fi
}

check_journald() {
  host_only journald || return 0
  if [[ -f "$(p /etc/systemd/journald.conf.d/pi5.conf)" ]]; then
    report PASS journald "$JOURNAL_STORAGE, max $JOURNAL_MAX ($(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -1 || echo '?') used)"
  else
    report FAIL journald "log cap not configured" "pi5 setup storage"
  fi
}
