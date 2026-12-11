# shellcheck shell=bash
# Core: environment bootstrap, output, tool wrappers, idempotent file helpers. Shared; bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# bootstrap_env : the environment contract. pi5 runs from login shells, sudo, ssh and
# systemd units (no HOME, minimal PATH). Normalise here, once, before anything reads them.
bootstrap_env() {
  HOME=${HOME:-~} # systemd units have no HOME: fall back to the passwd entry
  PATH=${PATH:-/usr/bin:/bin}
  case ":$PATH:" in
  *:/usr/sbin:*) ;;
  *) PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin" ;; # sysctl, ufw, ethtool for non-root shells
  esac
  export HOME PATH
}

# ---- Tool wrappers: each external tool's quirks live in exactly one place. ----
# scripts/lint.sh rejects direct use outside these wrappers.

# apt waits for the dpkg lock: a fresh Pi runs unattended-upgrades right after first boot.
APT_LOCK_WAIT="-o DPkg::Lock::Timeout=900"

# http_get <curl args...> : download that must succeed; retries transient network errors.
# Callers add -m <seconds> for the overall limit.
http_get() {
  curl -fsSL --connect-timeout 10 --retry 3 --retry-delay 2 --retry-all-errors "$@" # lint:allow curl
}

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RED=$'\033[31m' C_GRN=$'\033[32m' C_YEL=$'\033[33m' C_BLU=$'\033[34m' C_DIM=$'\033[2m' C_BLD=$'\033[1m' C_OFF=$'\033[0m'
else
  C_RED="" C_GRN="" C_YEL="" C_BLU="" C_DIM="" C_BLD="" C_OFF=""
fi

log() { printf '%s==>%s %s%s%s\n' "$C_BLU" "$C_OFF" "$C_BLD" "$*" "$C_OFF"; }

info() { printf '    %s\n' "$*"; }

ok() { printf '    %s✓%s %s\n' "$C_GRN" "$C_OFF" "$*"; }

warn() { printf '%sWARN%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }

die() {
  printf '%sERROR%s %s\n' "$C_RED" "$C_OFF" "$*" >&2
  exit 1
}

changed() {
  CHANGES=$((CHANGES + 1))
  LAST_CHANGED=1
  printf '    %s~%s %s\n' "$C_YEL" "$C_OFF" "$*"
}

p() { printf '%s%s' "$PI5_ROOT" "$1"; }

have() { command -v "$1" >/dev/null 2>&1; }

is_yes() { [[ "${1:-}" == yes ]]; }

need_root() {
  if [[ -z "$PI5_ROOT" && "$(id -u)" -ne 0 ]]; then
    die "this command needs root: sudo $0 ${*:-}"
  fi
}

mark_reboot() {
  mkdir -p "$(dirname "$PI5_REBOOT_FLAG")"
  : >"$PI5_REBOOT_FLAG"
}

detect_mode() {
  if [[ -n "${PI5_MODE:-}" ]]; then
    printf '%s\n' "$PI5_MODE"
  elif [[ "$(uname -s)" == Darwin ]]; then
    printf 'controller\n'
  else
    printf 'node\n'
  fi
}

# put_file <dest> [mode] < content : write only if content differs.
# Sets LAST_CHANGED=1 when the file was written. Call with `< <(...)`,
# never through a pipe (a pipe would run it in a subshell).
put_file() {
  local dest=$1 mode=${2:-644} tmp
  LAST_CHANGED=0
  tmp=$(mktemp)
  cat >"$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"
    return 0
  fi
  mkdir -p "$(dirname "$dest")"
  cp "$tmp" "$dest"
  chmod "$mode" "$dest" 2>/dev/null || true # no-op on FAT (/boot/firmware)
  rm -f "$tmp"
  changed "wrote ${dest#"$PI5_ROOT"}"
}

PI5_BLOCK_BEGIN="# >>> pi5HomeServer >>>"

PI5_BLOCK_END="# <<< pi5HomeServer <<<"

# ensure_block <file> <content> [mode] : own exactly one marked block at file end.
ensure_block() {
  local file=$1 block=$2 mode=${3:-644} stripped="" new
  if [[ -f "$file" ]]; then
    stripped=$(awk -v b="$PI5_BLOCK_BEGIN" -v e="$PI5_BLOCK_END" \
      '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$file")
  fi
  if [[ -n "$stripped" ]]; then
    new="$stripped"$'\n'"$PI5_BLOCK_BEGIN"$'\n'"$block"$'\n'"$PI5_BLOCK_END"
  else
    new="$PI5_BLOCK_BEGIN"$'\n'"$block"$'\n'"$PI5_BLOCK_END"
  fi
  put_file "$file" "$mode" < <(printf '%s\n' "$new")
}

# ini_set <file> <section> <key> <value> : set key in an INI section (avahi).
ini_set() {
  local file=$1 section=$2 key=$3 value=$4 new
  new=$(awk -v s="[$section]" -v k="$key" -v v="$value" '
    function flush() { if (insec && !done) { print k "=" v; done=1 } }
    /^\[/ { flush(); insec = ($0 == s) }
    insec && ($0 ~ "^#?[ \t]*" k "[ \t]*=") { if (!done) { print k "=" v; done=1 }; next }
    { print }
    END { flush() }' "$file")
  put_file "$file" 644 < <(printf '%s\n' "$new")
}

# render <template> : replace {{VAR}} with the value of $VAR.
render() {
  local content var val
  content=$(cat "$1")
  for var in $(grep -o '{{[A-Za-z0-9_]*}}' "$1" | sort -u | tr -d '{}'); do
    # Homepage substitutes {{HOMEPAGE_VAR_*}} from its own env: keeps secrets out of files.
    [[ "$var" == HOMEPAGE_VAR_* ]] && continue
    val=${!var-}
    content=${content//"{{$var}}"/$val}
  done
  printf '%s\n' "$content"
}
