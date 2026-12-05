#!/usr/bin/env bash
# Shared logging helpers for HomelabServices scripts.
#
# Logging and usage-text helpers only. No sync, apply, verify, or
# workflow logic lives here by contract (W1 owns this file for
# logging; W2 must not depend on it for apply logic).
set -euo pipefail

_LIB_USE_COLOR="auto"
if [ "${NO_COLOR:-}" != "" ]; then
  _LIB_USE_COLOR="never"
fi

_lib_supports_color() {
  if [ "${_LIB_USE_COLOR}" = "never" ]; then
    return 1
  fi
  [ -t 1 ] || [ -t 2 ]
}

lib_log() {
  local level="$1"
  local color="$2"
  shift 2
  if _lib_supports_color; then
    # shellcheck disable=SC2059
    printf "\033[${color}[%s]\033[0m %s\n" "${level}" "$*"
  else
    printf '[%s] %s\n' "${level}" "$*"
  fi
}

log_stage() {
  lib_log "STAGE" "1;34" "$*"
}

log_pass() {
  lib_log "PASS" "1;32" "$*"
}

log_skip() {
  lib_log "SKIP" "1;33" "$*"
}

log_fail() {
  lib_log "FAIL" "1;31" "$*"
}

die() {
  log_fail "$*"
  exit 1
}
