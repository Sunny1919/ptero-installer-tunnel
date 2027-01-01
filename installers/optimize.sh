#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Apply Cloudflare Tunnel HTTP/2 + PHP OPcache + Nginx static asset caching          #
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

CF_PROTOCOL="${CF_PROTOCOL:-http2}"
CF_EDGE_IP_VERSION="${CF_EDGE_IP_VERSION:-auto}"

valid_cf_protocol "$CF_PROTOCOL"
valid_cf_edge_ip_version "$CF_EDGE_IP_VERSION"

perform_optimize() {
  if [ -f /etc/systemd/system/cloudflared.service ]; then
    output "Updating cloudflared flags (protocol: $CF_PROTOCOL, edge-ip-version: $CF_EDGE_IP_VERSION)..."
    configure_cloudflared_service_flags "$CF_EDGE_IP_VERSION" "$CF_PROTOCOL"
    if systemctl restart cloudflared; then
      success "cloudflared restarted with protocol=$CF_PROTOCOL, edge-ip-version=$CF_EDGE_IP_VERSION!"
    else
      warning "cloudflared failed to restart. Check: journalctl -u cloudflared -n 50 --no-pager"
    fi
  fi

  configure_php_opcache
  ensure_nginx_assets_cache

  print_brake 62
  success "Optimization completed!"
  output "Verify cloudflared protocol:"
  output "  journalctl -u cloudflared -n 20 --no-pager | grep -iE 'Registered|protocol'"
  output "Verify static caching:"
  output "  Check DevTools -> Network -> /assets/*.js -> cf-cache-status: HIT"
  print_brake 62
}

perform_optimize
