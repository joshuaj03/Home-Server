#!/usr/bin/env bash
set -euo pipefail

# Updates host-level VPN and encrypted-DNS components that Watchtower
# cannot update from inside Docker: tailscale/tailscaled and stubby.

run_priv() {
  if [[ ${EUID} -eq 0 ]]; then
    "$@"
  else
    sudo -n "$@"
  fi
}

pkg_version() {
  dpkg-query -W -f='${Version}' "$1" 2>/dev/null || true
}

update_tailscale() {
  if ! command -v tailscale >/dev/null 2>&1; then
    echo "==> Tailscale CLI not found; skipping."
    return 0
  fi

  local before_pkg after_pkg before_ts_ts after_ts_ts
  before_pkg="$(pkg_version tailscale)"
  before_ts_ts="$(systemctl show -p ActiveEnterTimestamp --value tailscaled.service 2>/dev/null || true)"

  echo "==> Checking Tailscale & tailscaled updates (current: $(tailscale version | head -n 1))..."
  if ! run_priv tailscale update --yes; then
    echo "ERROR: tailscale update failed." >&2
    return 1
  fi

  after_pkg="$(pkg_version tailscale)"
  after_ts_ts="$(systemctl show -p ActiveEnterTimestamp --value tailscaled.service 2>/dev/null || true)"

  if [[ "${after_pkg}" != "${before_pkg}" && "${after_ts_ts}" == "${before_ts_ts}" ]] || ! systemctl is-active --quiet tailscaled.service; then
    echo "==> Restarting tailscaled.service..."
    run_priv systemctl restart tailscaled.service
  fi

  echo "    Tailscale active version: $(tailscale version | head -n 1) (tailscaled: $(systemctl is-active tailscaled.service 2>/dev/null || echo unknown))"
}

update_apt_network_packages() {
  local pkgs=() pkg
  for pkg in stubby tailscale-archive-keyring; do
    if dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "install ok installed"; then
      pkgs+=("${pkg}")
    fi
  done

  if [[ ${#pkgs[@]} -eq 0 ]]; then
    return 0
  fi

  local before_stubby after_stubby
  before_stubby="$(pkg_version stubby)"

  echo "==> Checking APT updates for host DNS/repo packages (${pkgs[*]})..."
  run_priv apt-get update -qq
  run_priv env DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade "${pkgs[@]}"

  after_stubby="$(pkg_version stubby)"
  if [[ -n "${after_stubby}" ]]; then
    if [[ "${after_stubby}" != "${before_stubby}" ]] || ! systemctl is-active --quiet stubby.service; then
      echo "==> Restarting stubby.service..."
      run_priv systemctl restart stubby.service
    fi
    echo "    stubby version: ${after_stubby} ($(systemctl is-active stubby.service 2>/dev/null || echo unknown))"
  fi
}

main() {
  local failures=0

  update_tailscale || failures=$((failures + 1))
  update_apt_network_packages || failures=$((failures + 1))

  if [[ ${failures} -gt 0 ]]; then
    echo "==> Host update completed with ${failures} error(s)." >&2
    return 1
  fi

  echo "==> Host network & DNS components are up to date."
}

main "$@"
