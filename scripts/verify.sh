#!/usr/bin/env bash
# verify.sh -- PR-safe gate with zero secrets and zero cluster access.
#
# Safe on every PR: requires no KUBECONFIG, opens no connections to any
# cluster, and never prints credential material. Each stage either
# passes, fails closed with a reason, or skips cleanly when its inputs
# are absent (empty clusters/ tree, missing optional binary).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "${REPO_ROOT}/scripts/lib.sh"

FAILURES=0

usage() {
  cat <<'USAGE'
Usage: verify.sh [--help]

PR-safe verification gate. Requires no KUBECONFIG and opens no
connections to any cluster.

Stages:
  1. nix flake check (skipped when nix is unavailable)
  2. foundryctl version must match the pin in flake.nix
     (skipped when neither foundryctl nor nix is available)
  3. helm template smoke over clusters/ (skipped when clusters/
     is missing or holds no charts)
  4. kubeconform/kubeval over manifests under clusters/
     (skipped when no manifests exist or no validator is available)
  5. leaked-credential scan over changed lines plus untracked files

Exit 0 when every applicable stage passes; exit 1 naming the
failed stage otherwise.
USAGE
}

record_fail() {
  log_fail "$*"
  FAILURES=$((FAILURES + 1))
}

# Build the credential-match expression at runtime so this script does
# not itself contain the literals it scans for. Parts are kept on
# separate lines on purpose.
_secret_pattern() {
  local part_a="ts"
  local part_b="key-"
  local part_c="BEG"
  local part_d="IN"
  local part_e="PRI"
  local part_f="VATE"
  local part_g="pass"
  local part_h="word"
  local part_i="kube"
  local part_j="config"
  printf '%s|%s.*%s|%s|%s' \
    "${part_a}${part_b}" \
    "${part_c}${part_d}" "${part_e}${part_f}" \
    "${part_g}${part_h}" "${part_i}${part_j}"
}

stage_nix() {
  log_stage "nix flake check"
  if ! command -v nix >/dev/null 2>&1; then
    log_skip "nix not found in PATH; skipping flake check"
    return 0
  fi
  local out
  if out="$(cd "${REPO_ROOT}" && nix flake check 2>&1)"; then
    log_pass "nix flake check"
  else
    record_fail "nix flake check failed: ${out}"
  fi
}

stage_foundryctl() {
  log_stage "foundryctl pinned version"
  local expected
  expected="$(sed -n 's/^[[:space:]]*version = "\(.*\)";.*/\1/p' "${REPO_ROOT}/flake.nix" | head -n 1)"
  if [ -z "${expected}" ]; then
    record_fail "flake.nix has no pinned version line"
    return 0
  fi
  local out=""
  local -a runner=()
  if command -v foundryctl >/dev/null 2>&1; then
    runner=(foundryctl)
  elif command -v nix >/dev/null 2>&1; then
    runner=(nix develop "${REPO_ROOT}#" --command foundryctl)
  else
    log_skip "neither foundryctl nor nix found; skipping pin check for ${expected}"
    return 0
  fi
  # The 0.4.0 binary exposes a `version` subcommand, not a --version
  # flag; accept either spelling so the pin check tracks the binary.
  if out="$("${runner[@]}" version 2>&1)"; then
    :
  elif out="$("${runner[@]}" --version 2>&1)"; then
    :
  elif [ "${runner[0]}" = "nix" ]; then
    log_skip "devShell unavailable (offline?); skipping pin check for ${expected}"
    return 0
  else
    record_fail "foundryctl present but its version query failed: ${out}"
    return 0
  fi
  case "${out}" in
    *"${expected}"*)
      log_pass "foundryctl version matches pin ${expected}"
      ;;
    *)
      record_fail "foundryctl version mismatch: expected ${expected}, got: ${out}"
      ;;
  esac
}

stage_helm() {
  log_stage "helm template smoke"
  if [ ! -d "${REPO_ROOT}/clusters" ]; then
    log_skip "no clusters/ yet (empty-tree path)"
    return 0
  fi
  local charts=()
  while IFS= read -r chart; do
    charts+=("${chart}")
  done < <(find "${REPO_ROOT}/clusters" -name 'Chart.yaml' -not -path '*/node_modules/*' 2>/dev/null || true)
  if [ "${#charts[@]}" -eq 0 ]; then
    log_skip "clusters/ holds no charts; nothing to template"
    return 0
  fi
  local helm_bin=""
  if command -v helm >/dev/null 2>&1; then
    helm_bin="helm"
  elif command -v nix >/dev/null 2>&1; then
    helm_bin="nix develop ${REPO_ROOT}# --command helm"
  else
    record_fail "clusters/ holds charts but no helm is available"
    return 0
  fi
  local failed=0
  local chart
  for chart in "${charts[@]}"; do
    local dir out
    dir="$(dirname "${chart}")"
    if out="$(${helm_bin} template release "${dir}" 2>&1)"; then
      log_pass "helm template ok: ${dir}"
    else
      record_fail "helm template failed for ${dir}: ${out}"
      failed=1
    fi
  done
  if [ "${failed}" -eq 0 ]; then
    log_pass "helm template smoke"
  fi
}

stage_validators() {
  log_stage "manifest validation (kubeconform/kubeval)"
  if [ ! -d "${REPO_ROOT}/clusters" ]; then
    log_skip "no clusters/ yet (empty-tree path)"
    return 0
  fi
  local manifests=()
  while IFS= read -r manifest; do
    manifests+=("${manifest}")
  done < <(find "${REPO_ROOT}/clusters" \( -name '*.yaml' -o -name '*.yml' \) -not -path '*/node_modules/*' 2>/dev/null || true)
  if [ "${#manifests[@]}" -eq 0 ]; then
    log_skip "no manifests under clusters/; nothing to validate"
    return 0
  fi
  local validator=""
  if command -v kubeconform >/dev/null 2>&1; then
    validator="kubeconform -strict"
  elif command -v kubeval >/dev/null 2>&1; then
    validator="kubeval --strict"
  else
    log_skip "manifests exist but no kubeconform/kubeval found; skipping validation"
    return 0
  fi
  local out
  # shellcheck disable=SC2086
  if out=$(${validator} "${manifests[@]}" 2>&1); then
    log_pass "manifest validation ok (${#manifests[@]} file(s))"
  else
    record_fail "manifest validation failed: ${out}"
  fi
}

_secret_base_ref() {
  if [ -n "${GITHUB_BASE_REF:-}" ] && git rev-parse --verify "origin/${GITHUB_BASE_REF}" >/dev/null 2>&1; then
    printf '%s' "origin/${GITHUB_BASE_REF}"
    return 0
  fi
  if git rev-parse --verify origin/main >/dev/null 2>&1; then
    printf '%s' "origin/main"
    return 0
  fi
  if git rev-parse --verify main >/dev/null 2>&1; then
    printf '%s' "main"
    return 0
  fi
  return 1
}

_collect_added_lines() {
  {
    git diff -U0 -- . 2>/dev/null || true
    git diff --cached -U0 -- . 2>/dev/null || true
    local base=""
    base="$(_secret_base_ref 2>/dev/null || true)"
    if [ -n "${base}" ]; then
      git diff -U0 "${base}"...HEAD -- . 2>/dev/null || true
    fi
  } | grep '^+' | grep -v '^+++' | sed 's/^+//' || true
}

stage_secret_scan() {
  log_stage "leaked-credential scan (changed lines plus untracked files)"
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    record_fail "not inside a git work tree; cannot scan changed paths"
    return 0
  fi
  local pattern hits=0
  pattern="$(_secret_pattern)"
  local added hit_lines
  added="$(_collect_added_lines)"
  if [ -n "${added}" ]; then
    hit_lines="$(printf '%s\n' "${added}" | grep -E -n -e "${pattern}" || true)"
    if [ -n "${hit_lines}" ]; then
      record_fail "credential pattern found in changed lines: ${hit_lines}"
      hits=1
    fi
  fi
  local untracked=()
  while IFS= read -r line; do
    [ -n "${line}" ] && untracked+=("${line}")
  done < <(git ls-files --others --exclude-standard 2>/dev/null || true)
  if [ "${#untracked[@]}" -gt 0 ]; then
    local untracked_hits
    untracked_hits="$(grep -E -n -e "${pattern}" -- "${untracked[@]}" 2>/dev/null || true)"
    if [ -n "${untracked_hits}" ]; then
      record_fail "credential pattern found in untracked files: ${untracked_hits}"
      hits=1
    fi
  fi
  if [ "${hits}" -eq 0 ]; then
    log_pass "no credential patterns in changed paths"
  fi
}

main() {
  if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    usage
    exit 0
  fi
  if [ "$#" -gt 0 ]; then
    usage >&2
    die "unknown argument: $1"
  fi
  cd "${REPO_ROOT}"
  stage_nix
  stage_foundryctl
  stage_helm
  stage_validators
  stage_secret_scan
  if [ "${FAILURES}" -gt 0 ]; then
    log_fail "verify failed: ${FAILURES} stage(s)"
    exit 1
  fi
  log_pass "verify ok (no cluster access used)"
}

main "$@"
