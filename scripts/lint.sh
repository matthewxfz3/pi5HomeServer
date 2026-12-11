#!/usr/bin/env bash
# scripts/lint.sh: project rules that shellcheck can't know about.
#
# Each rule exists because breaking it caused (or nearly caused) a real bug on a Pi.
# To allow a deliberate exception, end the line with:  # lint:allow <rule>
# (and say why). Run: scripts/lint.sh   (also part of scripts/check.sh and CI)
# shellcheck disable=SC2016,SC2001 # patterns are literal regexes
set -euo pipefail
cd "${LINT_ROOT:-$(dirname "$0")/..}" # LINT_ROOT: lint another tree (tests)

fails=0
SHARED_MAC=(pi5 lib/*.sh lib/mac/*.sh) # must run on macOS bash 3.2
PI=(lib/pi/*.sh lib/pi/steps/*.sh)     # runs on the Pi (bash 5), often with no terminal
ALL=("${SHARED_MAC[@]}" "${PI[@]}")

# rule <name> <why> <grep -E pattern> <exclude -E pattern or ""> <files...> : report
# lines matching pattern that are not comments, don't match exclude, and don't carry
# '# lint:allow <name>'.
rule() {
  local name=$1 why=$2 pat=$3 excl=${4:-} hits
  shift 4
  hits=$(grep -nE "$pat" "$@" 2>/dev/null | grep -vE "^[^:]+:[0-9]+:[[:space:]]*#" |
    grep -v "lint:allow $name" || true)
  if [[ -n "$excl" && -n "$hits" ]]; then hits=$(grep -vE "$excl" <<<"$hits" || true); fi
  if [[ -n "$hits" ]]; then
    printf 'lint [%s] %s\n%s\n\n' "$name" "$why" "$(sed 's/^/    /' <<<"$hits")"
    fails=$((fails + 1))
  fi
}

rule apt "call apt_get/apt_install: they wait for the dpkg lock (fresh Pis run unattended-upgrades)" \
  '(^|[^_a-z-])apt-get ' "" "${ALL[@]}"

rule curl "every curl needs a time limit (-m N); downloads that must succeed use http_get (retries)" \
  '(^[[:space:]]*|[;&|(][[:space:]]*|\$\([[:space:]]*)curl ' '( -m [0-9]| --max-time )' "${ALL[@]}"

rule imager "call imager_write: it holds the Imager CLI quirks (/dev/diskN, sudo)" \
  '"\$IMAGER_BIN" --' "" lib/mac/*.sh

rule pipe-put_file "feed put_file with '< <(...)' or a heredoc: in a pipeline its change count is lost" \
  '\|[[:space:]]*put_file' "" "${ALL[@]}"

rule pi-interactive "Pi code runs in systemd units with no terminal: no prompts, ui_*, /dev/tty or HOME" \
  '(ui_(confirm|input|choose|done|spin)|/dev/tty|read -r -p|\$HOME([^A-Za-z0-9_]|$)|\$\{HOME[}:-])' "" "${PI[@]}"

rule bash32 "Mac/shared code must run on macOS bash 3.2: no assoc arrays, mapfile, case-modifying expansions, |&, &>>" \
  '(declare -A|local -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^)|\|&|&>>|\$\{[A-Za-z_]+@[QEPAa]\})' "" "${SHARED_MAC[@]}"

rule ssh-opts "ssh to the Pi goes through remote/remote_raw or \"\${SSH_OPTS[@]}\" (pinned key, port, timeouts)" \
  '(^|[;&|(][[:space:]]*|^[[:space:]]+|exec )ssh ' 'SSH_OPTS' lib/mac/*.sh

if [[ $fails -gt 0 ]]; then
  printf 'lint: %d rule(s) broken. See docs/ARCHITECTURE.md#rules\n' "$fails"
  exit 1
fi
echo "lint: ok"
