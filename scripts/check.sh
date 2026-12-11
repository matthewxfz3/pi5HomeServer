#!/usr/bin/env bash
# scripts/check.sh: everything CI checks, in one command.
#   scripts/check.sh          shellcheck + shfmt + project lint + bats
#   scripts/check.sh --fast   skip bats (used by the pre-commit hook)
set -euo pipefail
cd "$(dirname "$0")/.."

fast=0
if [[ "${1:-}" == --fast ]]; then fast=1; fi
# Every shell file is checked on its own: `shellcheck -x pi5` only *reads* the modules it
# sources, it does not report problems inside them. lib/.shellcheckrc covers cross-module names.
files=$(find pi5 lib scripts .githooks -type f \( -name pi5 -o -name '*.sh' -o -name pre-commit \) | sort)

need() { command -v "$1" >/dev/null || {
  echo "missing $1: brew install $2" >&2
  exit 1
}; }
need shellcheck shellcheck
need shfmt shfmt

echo "==> shellcheck"
# shellcheck disable=SC2086 # file list
shellcheck -x $files
echo "==> shfmt"
# shellcheck disable=SC2086
shfmt -i 2 -d $files
echo "==> lint"
scripts/lint.sh
if [[ $fast -eq 0 ]]; then
  need bats bats-core
  echo "==> bats"
  bats tests/
fi
echo "check: ok"
