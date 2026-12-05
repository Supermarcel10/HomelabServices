#!/usr/bin/env bash
#
# sync.sh — manual workload propagation entrypoint (dry-run by default).
#
# Applies the manifests under clusters/rpi5-k3s in dependency order:
#   1. shared   (shared contract / VPN pattern; no-op until manifests land)
#   2. storage  (distributed storage / Longhorn contract)
#   3. apps     (everything else)
#
# Safety:
#   - Dry-run is the default. Nothing mutates unless --no-dry-run/--apply
#     is passed explicitly.
#   - --local uses KUBECONFIG from the environment (its value is never
#     printed) and foundryctl from the devShell.
#   - --remote applies via `ssh worker@<host>` with the remote foundryctl;
#     no kubeconfig or key material ever leaves the machine in logs.
#   - An empty clusters/ tree is a clean `nothing to apply` exit 0.
#
# Usage:
#   scripts/sync.sh [--dry-run] [--only all|<svc>] [--remote <host> | --local]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CLUSTER_ROOT="${CLUSTER_ROOT:-${REPO_ROOT}/clusters/rpi5-k3s}"

DRY_RUN=true
ONLY="all"
MODE="local"
REMOTE_HOST=""
MODE_EXPLICIT=false

# Dependency order: shared contract first, then storage, then apps.
ORDER_GROUPS=(shared storage apps)

# Services known from docs/services-catalog.md plus the ordering groups.
# Used to reject typos early, even when clusters/ is still empty.
KNOWN_SERVICES=(
	shared
	storage
	apps
	vpn
	distributed-storage
	longhorn
	unifi-controller
	unifi
	home-assistant
	calendar
	contacts
	files-store
	photos
	dns-filtering
	dns
	notes-vault-sync
	observability
	fitness
)

log_info() {
	printf '%s\n' "$*" >&2
}

log_error() {
	printf 'ERROR: %s\n' "$*" >&2
}

usage() {
	cat <<'EOF'
Usage: scripts/sync.sh [OPTIONS]

Propagate workloads in clusters/rpi5-k3s to the cluster.
Safe by default: dry-run is ON unless explicitly disabled.

Options:
  --dry-run            Show what would be applied without changing anything.
                       This is the default; running with no args dry-runs.
  --no-dry-run,
  --apply              Actually apply changes. Requires explicit opt-in.
                       (Used by automation only with dry_run=false.)
  --only all|<svc>     Apply all services in dependency order (default: all),
                       or filter to a single service name (a directory name
                       under clusters/rpi5-k3s, e.g. --only home-assistant).
                       Unknown service names are a usage error.
  --remote <host>      Apply on the tailnet host via `ssh worker@<host>`
                       using the remote foundryctl. Fails closed when SSH
                       is unreachable. No kubeconfig or keys are printed.
  --local              Apply locally using KUBECONFIG from the environment
                       and foundryctl from the devShell. (default mode)
  --help               Show this help and exit.

Apply order: shared (contract/VPN pattern) -> storage -> apps.

Examples:
  scripts/sync.sh                              # dry-run everything, locally
  scripts/sync.sh --only all                   # same as above
  scripts/sync.sh --only home-assistant        # dry-run one service
  scripts/sync.sh --remote calisto             # dry-run via Pi over tailnet
  scripts/sync.sh --no-dry-run --local         # REAL apply, locally
  scripts/sync.sh --apply --remote calisto --only storage
                                               # REAL apply of storage remotely

Environment:
  KUBECONFIG   Used for --local applies (path is never printed).
  CLUSTER_ROOT Overrides the manifest root (default: clusters/rpi5-k3s).
EOF
}

is_known_service() {
	local candidate="$1"
	local known
	for known in "${KNOWN_SERVICES[@]}"; do
		if [[ "${known}" == "${candidate}" ]]; then
			return 0
		fi
	done
	return 1
}

has_manifests() {
	local dir="$1"
	[[ -d "${dir}" ]] || return 1
	[[ -n "$(find "${dir}" -maxdepth 3 \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null)" ]]
}

# Build the ordered apply plan (directories) in the global PLAN array.
discover_plan() {
	PLAN=()
	if [[ ! -d "${CLUSTER_ROOT}" ]]; then
		return 0
	fi
	if [[ "${ONLY}" != "all" ]]; then
		while IFS= read -r dir; do
			PLAN+=("${dir}")
		done < <(find "${CLUSTER_ROOT}" -maxdepth 3 -type d -name "${ONLY}" -print 2>/dev/null | sort)
		return 0
	fi
	local group group_dir sub
	for group in "${ORDER_GROUPS[@]}"; do
		group_dir="${CLUSTER_ROOT}/${group}"
		[[ -d "${group_dir}" ]] || continue
		local found_sub=false
		while IFS= read -r sub; do
			if has_manifests "${sub}"; then
				PLAN+=("${sub}")
				found_sub=true
			fi
		done < <(find "${group_dir}" -mindepth 1 -maxdepth 1 -type d -print 2>/dev/null | sort)
		if [[ "${found_sub}" == false ]] && has_manifests "${group_dir}"; then
			PLAN+=("${group_dir}")
		fi
	done
}

print_dry_run_banner() {
	cat >&2 <<'EOF'
==============================================================
  DRY-RUN — no changes will be applied (default safe mode).
  Pass --no-dry-run / --apply to perform a REAL apply.
==============================================================
EOF
}

check_ssh() {
	local host="$1"
	if ! command -v ssh >/dev/null 2>&1; then
		log_error "ssh client not found; cannot use --remote."
		return 1
	fi
	if ! ssh -o BatchMode=yes -o ConnectTimeout=10 "worker@${host}" true 2>/dev/null; then
		log_error "SSH to 'worker@${host}' failed (host unreachable or access denied). Refusing to continue."
		return 1
	fi
}

print_local_tool_versions() {
	if command -v foundryctl >/dev/null 2>&1; then
		foundryctl --version 2>/dev/null || log_info "foundryctl version unknown"
	else
		log_info "warning: foundryctl not found; run inside 'nix develop' for versioned applies"
	fi
	if command -v kubectl >/dev/null 2>&1; then
		kubectl version --client=true 2>/dev/null || true
	fi
}

apply_path_local() {
	local path="$1"
	if [[ "${DRY_RUN}" == true ]]; then
		log_info "[DRY-RUN] kubectl apply --dry-run=client -R -f ${path}"
		kubectl apply --dry-run=client -R -f "${path}"
	else
		log_info "[APPLY] foundryctl apply -f ${path}"
		foundryctl apply -f "${path}"
	fi
}

apply_path_remote() {
	local path="$1"
	local rel="${path#"${REPO_ROOT}"/}"
	local cmd="foundryctl apply -f ${rel}"
	if [[ "${DRY_RUN}" == true ]]; then
		cmd="foundryctl apply --dry-run ${rel}"
		log_info "[DRY-RUN] ssh worker@${REMOTE_HOST} ${cmd}"
	else
		log_info "[APPLY] ssh worker@${REMOTE_HOST} ${cmd}"
	fi
	ssh -o BatchMode=yes -o ConnectTimeout=30 "worker@${REMOTE_HOST}" "${cmd}"
}

main() {
	while [[ $# -gt 0 ]]; do
		case "$1" in
		--help | -h)
			usage
			return 0
			;;
		--dry-run)
			DRY_RUN=true
			shift
			;;
		--no-dry-run | --apply)
			DRY_RUN=false
			shift
			;;
		--only)
			if [[ $# -lt 2 ]]; then
				log_error "--only requires a value: --only all|<svc>"
				usage
				return 2
			fi
			ONLY="$2"
			shift 2
			;;
		--only=*)
			ONLY="${1#--only=}"
			if [[ -z "${ONLY}" ]]; then
				log_error "--only requires a non-empty value."
				usage
				return 2
			fi
			shift
			;;
		--remote)
			if [[ $# -lt 2 ]]; then
				log_error "--remote requires a host: --remote <tailnet-host>"
				usage
				return 2
			fi
			if [[ "${MODE_EXPLICIT}" == true && "${MODE}" == "local" ]]; then
				log_error "--remote and --local are mutually exclusive."
				usage
				return 2
			fi
			MODE="remote"
			MODE_EXPLICIT=true
			REMOTE_HOST="$2"
			shift 2
			;;
		--remote=*)
			REMOTE_HOST="${1#--remote=}"
			if [[ -z "${REMOTE_HOST}" ]]; then
				log_error "--remote requires a non-empty host."
				usage
				return 2
			fi
			if [[ "${MODE_EXPLICIT}" == true && "${MODE}" == "local" ]]; then
				log_error "--remote and --local are mutually exclusive."
				usage
				return 2
			fi
			MODE="remote"
			MODE_EXPLICIT=true
			shift
			;;
		--local)
			if [[ "${MODE_EXPLICIT}" == true && "${MODE}" == "remote" ]]; then
				log_error "--remote and --local are mutually exclusive."
				usage
				return 2
			fi
			MODE="local"
			MODE_EXPLICIT=true
			shift
			;;
		--dry-run=* | --no-dry-run=* | --apply=*)
			log_error "flag '$1' does not take a value."
			usage
			return 2
			;;
		--*)
			log_error "unknown flag '$1'."
			usage
			return 2
			;;
		*)
			log_error "unexpected argument '$1'."
			usage
			return 2
			;;
		esac
	done

	if [[ "${ONLY}" != "all" ]] && ! is_known_service "${ONLY}"; then
		# Also accept a service that already has a directory on disk, so
		# newly landed manifests work before this list is updated.
		if [[ ! -d "${CLUSTER_ROOT}" ]] || [[ -z "$(find "${CLUSTER_ROOT}" -maxdepth 3 -type d -name "${ONLY}" -print -quit 2>/dev/null)" ]]; then
			log_error "unknown service '${ONLY}'. Use --only all or a known service name."
			usage
			return 2
		fi
	fi

	if [[ "${DRY_RUN}" == true ]]; then
		print_dry_run_banner
	else
		log_info "REAL APPLY mode (--no-dry-run): changes WILL be applied."
	fi

	if [[ "${MODE}" == "remote" ]]; then
		log_info "Remote mode: target worker@${REMOTE_HOST} (kubeconfig stays on the Pi; nothing secret is printed)."
		if ! check_ssh "${REMOTE_HOST}"; then
			return 1
		fi
	else
		if [[ -n "${KUBECONFIG:-}" ]]; then
			log_info "Local mode: KUBECONFIG is set (path hidden, never printed)."
		else
			log_info "Local mode: KUBECONFIG is not set; using kubectl defaults."
		fi
	fi

	discover_plan

	if [[ "${#PLAN[@]}" -eq 0 ]]; then
		if [[ "${ONLY}" == "all" ]]; then
			log_info "nothing to apply: no manifests under ${CLUSTER_ROOT} yet."
		else
			log_info "nothing to apply for service '${ONLY}': no manifests under ${CLUSTER_ROOT} yet."
		fi
		return 0
	fi

	if [[ "${MODE}" == "local" ]]; then
		print_local_tool_versions
		if [[ "${DRY_RUN}" == true ]] && ! command -v kubectl >/dev/null 2>&1; then
			log_error "kubectl not found; run inside 'nix develop'."
			return 1
		fi
		if [[ "${DRY_RUN}" == false ]] && ! command -v foundryctl >/dev/null 2>&1; then
			log_error "foundryctl not found; run inside 'nix develop'."
			return 1
		fi
	fi

	local path
	if [[ "${MODE}" == "remote" ]]; then
		for path in "${PLAN[@]}"; do
			apply_path_remote "${path}"
		done
	else
		for path in "${PLAN[@]}"; do
			apply_path_local "${path}"
		done
	fi

	if [[ "${DRY_RUN}" == true ]]; then
		log_info "DRY-RUN complete: no changes were applied."
	else
		log_info "Apply complete."
	fi
}

main "$@"
