#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Project 'pterodactyl-installer' (Cloudflare Tunnel Edition)                        #
# Upgrade Pterodactyl Panel from v1.x to v2.x                                        #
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

export UPGRADE_OPTIMIZE_CF=true
export CF_PROTOCOL="http2"

main() {
  welcome ""

  if [ ! -d "/var/www/pterodactyl" ] || [ ! -f "/var/www/pterodactyl/.env" ]; then
    error "No existing Pterodactyl Panel installation found at /var/www/pterodactyl."
    exit 1
  fi

  local current_ver
  current_ver=$(grep -oE "'version'[[:space:]]*=>[[:space:]]*'[^']+'" /var/www/pterodactyl/config/app.php 2>/dev/null | head -n1 | sed -E "s/.*'([^']+)'$/\1/" || echo "unknown")

  print_brake 66
  output "Upgrade Pterodactyl Panel: v1.x -> v2.x"
  output "Detected current version: $current_ver"
  output ""
  output "What this script does:"
  output "  1. Backs up database (.sql), .env, and full /var/www/pterodactyl folder."
  output "  2. Installs php8.3-intl (if missing) & builds Panel v2 in a parallel folder."
  output "     (Never unpacks v2 directly on top of v1!)"
  output "  3. Runs database migrations & seeds, swaps directories, updates Nginx /assets/."
  output "  4. Tunes PHP OPcache and keeps cloudflared running on HTTP/2 if present."
  print_brake 66

  if [[ "$current_ver" == 2.* ]]; then
    error "Panel appears to already be on v2 ($current_ver). Aborting."
    exit 1
  fi

  warning "Pterodactyl v2 has breaking changes (e.g. Nest API endpoints removed, billing modules may need updates)."
  warning "If no stable v2.x release tag exists yet, this script builds from 2.0-develop (pre-release)."
  echo -n "* Have you reviewed the risks and want to proceed? (y/N): "
  read -r CONFIRM
  if ! is_yes "$CONFIRM"; then
    error "Upgrade aborted."
    exit 1
  fi

  if [ -f /etc/systemd/system/cloudflared.service ]; then
    echo -n "* Also switch cloudflared to HTTP/2 and optimize OPcache + /assets/ cache? (Y/n): "
    read -r OPT_INPUT
    if [[ -z "$OPT_INPUT" ]] || is_yes "$OPT_INPUT"; then
      UPGRADE_OPTIMIZE_CF=true
    else
      UPGRADE_OPTIMIZE_CF=false
    fi
  fi

  run_installer "upgrade_v2"
}

main
