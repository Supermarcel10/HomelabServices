# Homelab Services

## Cluster Spcifications

A total of 3 runners form this cluster.

Their names are:
- Calisto
- Europa
- Ganymede

Specifications:
- Raspberry Pi 5 8GiB
- No SD Card
- 4TiB NVMe @ Gen 3 speeds (limited by RPi5 PCIe bus)
- 1Gbps Ethernet connetion
- PoE powered

## Inventory

TBD

## CI/CD

Two thin GitHub Actions workflows (`.github/workflows/`) call the frozen
script interfaces -- all logic lives in `scripts/`, never in YAML.

- `verify.yml` runs automatically on every pull request and on pushes to
  `main`. It installs Nix and runs `./scripts/verify.sh` with no secrets,
  no tailnet, and no cluster access.
- `sync.yml` is manual only (`workflow_dispatch`). Inputs: `service`
  (default `all`), `target` tailnet host (default `calisto`), and `dry_run`
  (default `true`). Dry-run is always passed to `./scripts/sync.sh`
  (`--dry-run --only <service> --remote <host>`) unless the dispatch sets
  `dry_run=false`, which maps to `--no-dry-run` for a real apply.

Required repository secrets (names only; values are never logged):

- `TAILSCALE_AUTHKEY` -- joins the runner to the tailnet.
- `SSH_PRIVATE_KEY` -- key for `ssh worker@<target>` (`--remote` mode).
