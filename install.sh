#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Project 'pterodactyl-installer' (Cloudflare Tunnel Edition)                        #
#                                                                                    #
# Based on pterodactyl-installer (C) 2018 - 2026, Vilhelm Prytz                      #
# Modified to support Cloudflare Tunnel (cloudflared) for VPS without public IPv4.   #
#                                                                                    #
#   This program is free software: you can redistribute it and/or modify             #
#   it under the terms of the GNU General Public License as published by             #
#   the Free Software Foundation, either version 3 of the License, or                #
#   (at your option) any later version.                                              #
#                                                                                    #
#   This program is distributed in the hope that it will be useful,                  #
#   but WITHOUT ANY WARRANTY; without even the implied warranty of                   #
#   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the                    #
#   GNU General Public License for more details.                                     #
#                                                                                    #
#   You should have received a copy of the GNU General Public License                #
#   along with this program.  If not, see <https://www.gnu.org/licenses/>.           #
#                                                                                    #
# https://github.com/pterodactyl-installer/pterodactyl-installer/blob/master/LICENSE #
#                                                                                    #
# This script is not associated with the official Pterodactyl Project.               #
#                                                                                    #
######################################################################################

export GITHUB_SOURCE="${GITHUB_SOURCE:-master}"
export SCRIPT_RELEASE="${SCRIPT_RELEASE:-v1.4.0-cf}"
export GITHUB_BASE_URL="${GITHUB_BASE_URL:-https://raw.githubusercontent.com/Sunny1919/ptero-installer-tunnel}"

LOG_PATH="/var/log/pterodactyl-installer.log"

# check for curl
if ! [ -x "$(command -v curl)" ]; then
  echo "* curl is required in order for this script to work."
  echo "* install using apt (Debian and derivatives) or yum/dnf (CentOS/Rocky/AlmaLinux)"
  exit 1
fi

# Detect local clone execution so IPv6-only VPS can run offline without raw.githubusercontent.com
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if [ -n "$SCRIPT_PATH" ] && [ -f "$SCRIPT_PATH" ]; then
  SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
  if [ -f "$SCRIPT_DIR/lib/lib.sh" ] && [ -f "$SCRIPT_DIR/lib/cloudflare.sh" ] && [ -d "$SCRIPT_DIR/ui" ] && [ -d "$SCRIPT_DIR/installers" ]; then
    export LOCAL_INSTALL_DIR="$SCRIPT_DIR"
  fi
fi

if [ -n "${LOCAL_INSTALL_DIR:-}" ]; then
  # shellcheck source=lib/lib.sh
  source "$LOCAL_INSTALL_DIR/lib/lib.sh"
else
  # Always remove lib.sh before downloading it
  [ -f /tmp/lib.sh ] && rm -rf /tmp/lib.sh
  curl -fsSL -o /tmp/lib.sh "$GITHUB_BASE_URL/$GITHUB_SOURCE/lib/lib.sh"
  # shellcheck source=lib/lib.sh
  source /tmp/lib.sh
fi

execute() {
  if [[ -n $2 ]]; then
    INSTALL_SETTINGS=$(mktemp)
    export INSTALL_SETTINGS
    trap 'rm -f "$INSTALL_SETTINGS"' EXIT
  fi
  echo -e "\n\n* pterodactyl-installer (Cloudflare Tunnel Edition) $(date) \n\n" >>"$LOG_PATH"

  [[ "$1" == *"canary"* ]] && export GITHUB_SOURCE="master" && export SCRIPT_RELEASE="canary-cf"
  update_lib_source
  run_ui "${1//_canary/}" |& tee -a "$LOG_PATH"

  if [[ -n $2 ]]; then
    echo -e -n "* Installation of $1 completed. Do you want to proceed to $2 installation? (y/N): "
    read -r CONFIRM
    if is_yes "$CONFIRM"; then
      execute "$2"
    else
      error "Installation of $2 aborted."
      exit 1
    fi
  fi
}

welcome ""

if [ -n "${LOCAL_INSTALL_DIR:-}" ]; then
  output "Mode: Local repository ($LOCAL_INSTALL_DIR)"
else
  output "Mode: Remote ($GITHUB_BASE_URL/$GITHUB_SOURCE)"
fi

if [ "$(detect_ipv4_status)" == "false" ]; then
  warning "No outbound IPv4 detected! Cloudflare Tunnel with --edge-ip-version 6 is recommended."
fi

done=false
while [ "$done" == false ]; do
  options=(
    "Install the panel (Cloudflare Tunnel + HTTP/2 optimized)"
    "Install Wings (Cloudflare Tunnel + HTTP/2 optimized)"
    "Install both [0] and [1] on the same machine (wings script runs after panel)"
    "Upgrade existing Panel from v1 to v2 (automatic backup + parallel build)"
    "Optimize existing Panel & Cloudflare Tunnel (HTTP/2 + OPcache + /assets/ cache)"
    $'Uninstall panel, wings or cloudflared\n'

    "Install panel with canary version of the script (may be broken!)"
    "Install Wings with canary version of the script (may be broken!)"
    "Install both [6] and [7] on the same machine (wings script runs after panel)"
    "Uninstall panel, wings or cloudflared with canary version of the script (may be broken!)"
  )

  actions=(
    "panel"
    "wings"
    "panel;wings"
    "upgrade_v2"
    "optimize"
    "uninstall"

    "panel_canary"
    "wings_canary"
    "panel_canary;wings_canary"
    "uninstall_canary"
  )

  output "What would you like to do?"

  for i in "${!options[@]}"; do
    output "[$i] ${options[$i]}"
  done

  echo -n "* Input 0-$((${#actions[@]} - 1)): "
  read -r action

  [ -z "$action" ] && error "Input is required" && continue

  if [[ ! "$action" =~ ^[0-9]$ ]] || (( action >= ${#actions[@]} )); then
    error "Invalid option"
    continue
  fi
  done=true
  IFS=";" read -r i1 i2 <<<"${actions[$action]}"
  execute "$i1" "$i2"
done

# Remove temporary lib.sh when running in remote mode
[ -z "${LOCAL_INSTALL_DIR:-}" ] && rm -rf /tmp/lib.sh /tmp/cloudflare.sh || true
