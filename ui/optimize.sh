#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Optimize existing Cloudflare Tunnel + Pterodactyl Panel installation               #
#                                                                                    #
######################################################################################

fn_exists() { declare -F "$1" >/dev/null; }
if ! fn_exists lib_loaded; then
  if [ -n "${LOCAL_INSTALL_DIR:-}" ] && [ -f "$LOCAL_INSTALL_DIR/lib/lib.sh" ]; then
    # shellcheck source=lib/lib.sh
    source "$LOCAL_INSTALL_DIR/lib/lib.sh"
  else
    # shellcheck source=lib/lib.sh
    source /tmp/lib.sh || source <(curl -sSL "$GITHUB_BASE_URL/$GITHUB_SOURCE"/lib/lib.sh)
  fi
  ! fn_exists lib_loaded && echo "* ERROR: Could not load lib script" && exit 1
fi

export CF_PROTOCOL="http2"
export CF_EDGE_IP_VERSION="auto"

main() {
  welcome ""

  print_brake 66
  output "Optimize Cloudflare Tunnel & Pterodactyl Panel Speed"
  output ""
  output "This will apply safe, reversible speed optimizations:"
  output "  1. Switch cloudflared to your selected protocol (default: http2)"
  output "  2. Tune PHP OPcache (128 MB, validate_timestamps=1, revalidate_freq=60)"
  output "  3. Add Nginx /assets/ Cache-Control header for Cloudflare Edge caching"
  print_brake 66

  if [ -f /etc/systemd/system/cloudflared.service ]; then
    while true; do
      echo -n "* cloudflared --protocol (http2 recommended, quic, or auto) [http2]: "
      read -r proto_input
      CF_PROTOCOL="${proto_input:-http2}"
      valid_cf_protocol "$CF_PROTOCOL" && break
    done

    local cur_edge="auto"
    if grep -q -- '--edge-ip-version 6' /etc/systemd/system/cloudflared.service; then
      cur_edge="6"
    elif grep -q -- '--edge-ip-version 4' /etc/systemd/system/cloudflared.service; then
      cur_edge="4"
    fi

    while true; do
      echo -n "* cloudflared --edge-ip-version (6, 4, or auto) [$cur_edge]: "
      read -r edge_input
      CF_EDGE_IP_VERSION="${edge_input:-$cur_edge}"
      valid_cf_edge_ip_version "$CF_EDGE_IP_VERSION" && break
    done
  else
    warning "No cloudflared.service found; skipping cloudflared protocol tuning."
  fi

  echo -n "* Apply optimizations now? (Y/n): "
  read -r CONFIRM
  if [[ -z "$CONFIRM" ]] || is_yes "$CONFIRM"; then
    run_installer "optimize"
  else
    error "Optimization aborted."
    exit 1
  fi
}

main
