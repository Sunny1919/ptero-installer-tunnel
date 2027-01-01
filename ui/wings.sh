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
######################################################################################

# Check if script is loaded, load if not or fail otherwise.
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

# ------------------ Variables ----------------- #

# Install mariadb
export INSTALL_MARIADB=false

# Firewall
export CONFIGURE_FIREWALL=false

# SSL (Let's Encrypt)
export CONFIGURE_LETSENCRYPT=false
export FQDN=""
export EMAIL=""

# Cloudflare Tunnel
export CONFIGURE_CF_TUNNEL=false
export CF_TUNNEL_MODE="token"
export CF_TUNNEL_TOKEN=""
export CF_TUNNEL_NAME=""
export CF_EDGE_IP_VERSION="6"
export CF_PROTOCOL="http2"
export WINGS_LOCAL_PORT="8080"
export WINGS_FQDN=""
export PANEL_INSTALLED_CF_TOKEN=false

# Database host
export CONFIGURE_DBHOST=false
export CONFIGURE_DB_FIREWALL=false
export MYSQL_DBHOST_HOST="127.0.0.1"
export MYSQL_DBHOST_USER="pterodactyluser"
export MYSQL_DBHOST_PASSWORD=""

# Read previous choices, made during panel installation, if exists
if [ -n "${INSTALL_SETTINGS:-}" ] && [ -s "${INSTALL_SETTINGS:-}" ]; then
  if ! load_install_settings; then
    error "Invalid INSTALL_SETTINGS file."
    exit 1
  fi
fi

# ------------ User input functions ------------ #

ask_database_user() {
  echo -n "* Do you want to automatically configure a user for database hosts? (y/N): "
  read -r CONFIRM_DBHOST

  if is_yes "$CONFIRM_DBHOST"; then
    ask_database_external
    CONFIGURE_DBHOST=true
  fi
}

ask_database_external() {
  echo -n "* Do you want to configure MySQL to be accessed externally? (y/N): "
  read -r CONFIRM_DBEXTERNAL

  if is_yes "$CONFIRM_DBEXTERNAL"; then
    while true; do
      echo -n "* Enter the panel address (blank for any address): "
      read -r CONFIRM_DBEXTERNAL_HOST
      [ -z "$CONFIRM_DBEXTERNAL_HOST" ] && break
      valid_hostname "$CONFIRM_DBEXTERNAL_HOST" && break
    done
    if [ "$CONFIRM_DBEXTERNAL_HOST" == "" ]; then
      MYSQL_DBHOST_HOST="%"
    else
      MYSQL_DBHOST_HOST="${CONFIRM_DBEXTERNAL_HOST#[}"
      MYSQL_DBHOST_HOST="${MYSQL_DBHOST_HOST%]}"
    fi
    [ "$CONFIGURE_FIREWALL" == true ] && ask_database_firewall
    return 0
  fi
}

ask_database_firewall() {
  warning "Allow incoming traffic to port 3306 (MySQL) can potentially be a security risk, unless you know what you are doing!"
  echo -n "* Would you like to allow incoming traffic to port 3306? (y/N): "
  read -r CONFIRM_DB_FIREWALL
  if is_yes "$CONFIRM_DB_FIREWALL"; then
    CONFIGURE_DB_FIREWALL=true
  fi
}

ask_wings_cloudflare_tunnel() {
  # If Panel already configured Cloudflare Tunnel in the same session, inherit settings
  if [ -s "${INSTALL_SETTINGS:-}" ] && [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    output "Inherited Cloudflare Tunnel mode ($CF_TUNNEL_MODE) from Panel installation."
  else
    output ""
    output "Cloudflare Tunnel mode routes Wings Daemon API/WebSocket over HTTPS via cloudflared"
    output "without public IPv4, Let's Encrypt, or exposing port 8080 directly."
    echo -n "* Configure Wings for Cloudflare Tunnel? (Y/n): "
    read -r CF_INPUT

    if [[ -z "$CF_INPUT" ]] || is_yes "$CF_INPUT"; then
      CONFIGURE_CF_TUNNEL=true
    else
      CONFIGURE_CF_TUNNEL=false
      return 0
    fi

    local default_edge
    default_edge=$(default_cf_edge_ip_version)
    if [ "$default_edge" == "6" ]; then
      output "No outbound IPv4 detected -> defaulting cloudflared --edge-ip-version to 6."
    fi

    output ""
    output "Select Cloudflare Tunnel setup method for Wings:"
    output "[0] Dashboard Tunnel Token (recommended)"
    output "[1] Local CLI Login (cloudflared tunnel login + auto DNS + /etc/cloudflared/config.yml)"
    output "[2] Skip cloudflared setup (already running on this VPS / manual setup)"

    while true; do
      echo -n "* Input 0-2 [0]: "
      read -r mode_input
      mode_input="${mode_input:-0}"
      case "$mode_input" in
      0) CF_TUNNEL_MODE="token"; break ;;
      1) CF_TUNNEL_MODE="local"; break ;;
      2) CF_TUNNEL_MODE="manual"; break ;;
      *) error "Invalid option. Enter 0, 1, or 2." ;;
      esac
    done

    if [ "$CF_TUNNEL_MODE" != "manual" ]; then
      while true; do
        echo -n "* cloudflared --edge-ip-version (6 for IPv6-only, 4 for IPv4, or auto) [$default_edge]: "
        read -r edge_input
        CF_EDGE_IP_VERSION="${edge_input:-$default_edge}"
        valid_cf_edge_ip_version "$CF_EDGE_IP_VERSION" && break
      done
      while true; do
        echo -n "* cloudflared --protocol (http2 recommended, quic, or auto) [http2]: "
        read -r proto_input
        CF_PROTOCOL="${proto_input:-http2}"
        valid_cf_protocol "$CF_PROTOCOL" && break
      done
    fi

    if [ "$CF_TUNNEL_MODE" == "token" ]; then
      output ""
      output "Get your token from Cloudflare Zero Trust -> Networks -> Tunnels."
      password_input CF_TUNNEL_TOKEN "Paste Cloudflare Tunnel Token: " "Tunnel token cannot be empty"
    elif [ "$CF_TUNNEL_MODE" == "local" ]; then
      while true; do
        required_input CF_TUNNEL_NAME "Cloudflare Tunnel name [pterodactyl]: " "" "pterodactyl"
        valid_cf_tunnel_name "$CF_TUNNEL_NAME" && break
      done
    fi
  fi

  # Ask Wings subdomain (MUST be different from Panel subdomain!)
  while true; do
    echo -n "* Set the FQDN for this Wings node (e.g. node.example.com): "
    read -r WINGS_FQDN
    if ! valid_hostname "$WINGS_FQDN"; then
      continue
    fi
    if is_ip_address "$WINGS_FQDN" || [ "$WINGS_FQDN" == localhost ]; then
      error "Cloudflare Tunnel requires a domain name (e.g. node.example.com), not an IP address or localhost."
      continue
    fi
    WINGS_FQDN="${WINGS_FQDN%.}"
    if [ -n "$FQDN" ] && [ "$WINGS_FQDN" == "$FQDN" ]; then
      error "Wings FQDN must be different from the Panel FQDN ($FQDN) when using Cloudflare Tunnel."
      continue
    fi
    break
  done

  while true; do
    echo -n "* Local Wings API port for Cloudflare Tunnel [8080]: "
    read -r wport_input
    WINGS_LOCAL_PORT="${wport_input:-8080}"
    valid_cf_port "$WINGS_LOCAL_PORT" && break
  done
}

####################
## MAIN FUNCTIONS ##
####################

main() {
  if [ -d "/etc/pterodactyl" ]; then
    warning "The script has detected that you already have Pterodactyl wings on your system! You cannot run the script multiple times, it will fail!"
    echo -e -n "* Are you sure you want to proceed? (y/N): "
    read -r CONFIRM_PROCEED
    if ! is_yes "$CONFIRM_PROCEED"; then
      error "Installation aborted!"
      exit 1
    fi
  fi

  welcome "wings"

  check_virt

  echo "* "
  echo "* The installer will install Docker, required dependencies for Wings"
  echo "* as well as Wings itself. But it's still required to create the node"
  echo "* on the panel and then place the configuration file on the node manually after"
  echo "* the installation has finished. Read more about this process on the"
  echo "* official documentation: $(hyperlink "https://docs.pterodactyl.io/v${PANEL_MAJOR_VERSION:-1}/wings/installing#configuring-wings")"
  echo "* "
  echo -e "* ${COLOR_RED}Note${COLOR_NC}: this script will not start Wings automatically (will install systemd service, not start it)."
  echo -e "* ${COLOR_RED}Note${COLOR_NC}: this script will not enable swap (for docker)."
  print_brake 42

  [ -s "${INSTALL_SETTINGS:-}" ] || ask_firewall CONFIGURE_FIREWALL

  ask_database_user

  if [ "$CONFIGURE_DBHOST" == true ]; then
    { type -P mariadb >/dev/null 2>&1 || type -P mysql >/dev/null 2>&1; } && HAS_MYSQL=true || HAS_MYSQL=false

    if [ "$HAS_MYSQL" == false ]; then
      INSTALL_MARIADB=true
    fi

    while true; do
      required_input MYSQL_DBHOST_USER "Database host username (pterodactyluser): " "" "pterodactyluser"
      valid_database_identifier "$MYSQL_DBHOST_USER" && break
    done

    password_input MYSQL_DBHOST_PASSWORD "Database host password: " "Password cannot be empty"
  fi

  ask_wings_cloudflare_tunnel

  if [ "$CONFIGURE_CF_TUNNEL" == false ] && [ ! -s "${INSTALL_SETTINGS:-}" ]; then
    warning "You cannot use Let's Encrypt with your hostname as an IP address! It must be a FQDN (e.g. node.example.org)."
    ask_letsencrypt
  fi

  if [ "$CONFIGURE_CF_TUNNEL" == false ] && [ "$CONFIGURE_LETSENCRYPT" == true ]; then
    while [ "$CONFIGURE_LETSENCRYPT" == true ] && [ -z "$FQDN" ]; do
      echo -n "* Set the FQDN to use for Let's Encrypt (node.example.com): "
      read -r FQDN

      ASK=false

      [ -z "$FQDN" ] && error "FQDN cannot be empty" && continue
      if ! valid_hostname "$FQDN"; then
        FQDN=""
        continue
      fi
      if is_ip_address "$FQDN" || [ "$FQDN" == localhost ]; then
        error "Let's Encrypt requires a public hostname, not an IP address or localhost."
        FQDN=""
        continue
      fi
      FQDN="${FQDN%.}"
      verify_fqdn "$FQDN" || ASK=true

      [ "$ASK" == true ] && FQDN=""
      [ "$ASK" == true ] && echo -e -n "* Do you still want to automatically configure HTTPS using Let's Encrypt? (y/N): "
      [ "$ASK" == true ] && read -r CONFIRM_SSL

      if ! is_yes "$CONFIRM_SSL" && [ "$ASK" == true ]; then
        CONFIGURE_LETSENCRYPT=false
        FQDN=""
      fi
    done
  fi

  if [ "$CONFIGURE_CF_TUNNEL" == false ] && [ "$CONFIGURE_LETSENCRYPT" == true ] && ! valid_email "$EMAIL"; then
    email_input EMAIL "Enter email address for Let's Encrypt: " "Email cannot be empty or invalid"
  fi

  echo -n "* Proceed with installation? (y/N): "

  read -r CONFIRM
  if is_yes "$CONFIRM"; then
    run_installer "wings"
  else
    error "Installation aborted."
    exit 1
  fi
}

function goodbye {
  echo ""
  print_brake 70
  echo "* Wings installation completed"
  echo "*"
  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    echo "* === CLOUDFLARE TUNNEL SETUP FOR WINGS ==="
    echo "* 1. Create the Node in your Pterodactyl Panel with:"
    echo "*      FQDN:                 $WINGS_FQDN"
    echo "*      Communicate Over SSL: Use SSL Connection"
    echo "*      Behind Proxy:         Behind Proxy"
    echo "*      Daemon Port:          443"
    echo "*"
    if [ "$CF_TUNNEL_MODE" == "token" ]; then
      echo "* 2. In Cloudflare Zero Trust -> Tunnels, add Public Hostname:"
      echo "*      Subdomain/Domain: $WINGS_FQDN"
      echo "*      Service Type:     HTTP"
      echo "*      Service URL:      127.0.0.1:$WINGS_LOCAL_PORT"
    elif [ "$CF_TUNNEL_MODE" == "local" ]; then
      echo "* 2. Ingress added to /etc/cloudflared/config.yml:"
      echo "*      https://$WINGS_FQDN -> http://127.0.0.1:$WINGS_LOCAL_PORT"
    else
      echo "* 2. Point your Cloudflare Tunnel route:"
      echo "*      https://$WINGS_FQDN -> http://127.0.0.1:$WINGS_LOCAL_PORT"
    fi
    echo "*"
    echo "* 3. Paste /etc/pterodactyl/config.yml from Panel (or run Auto Deploy), then run:"
    echo "*      ptero-wings-cf $WINGS_LOCAL_PORT"
    echo "*    This sets api.host=127.0.0.1, api.port=$WINGS_LOCAL_PORT, ssl.enabled=false,"
    echo "*    trusted_proxies=[127.0.0.1, ::1], and restarts Wings."
    echo "*"
    echo -e "* ${COLOR_YELLOW}IMPORTANT${COLOR_NC}: Cloudflare Tunnel (free) only tunnels HTTP/HTTPS/WebSockets"
    echo "*            (Daemon API, Console, File Manager)."
    echo "*            Game server TCP/UDP ports & SFTP (2022) require IPv6 direct"
    echo "*            or a TCP/UDP relay (e.g. Playit.gg, FRP, WireGuard)."
  else
    echo "* To continue, you need to configure Wings to run with your panel"
    echo "* Please refer to the official guide, $(hyperlink "https://docs.pterodactyl.io/v${PANEL_MAJOR_VERSION:-1}/wings/installing#configuring-wings")"
    echo "* "
    echo "* You can either copy the configuration file from the panel manually to /etc/pterodactyl/config.yml"
    echo "* or, you can use the \"auto deploy\" button from the panel and simply paste the command in this terminal"
    echo "* "
    echo "* You can then start Wings manually to verify that it's working"
    echo "* sudo wings"
    echo "* Once verified, press CTRL+C and run: systemctl start wings"
    [ "$CONFIGURE_FIREWALL" == false ] && echo -e "* ${COLOR_RED}Note${COLOR_NC}: If you haven't configured your firewall, ports 8080 and 2022 needs to be open."
  fi
  echo "*"
  echo -e "* ${COLOR_RED}Note${COLOR_NC}: It is recommended to enable swap (for Docker, read more about it in official documentation)."
  print_brake 70
  echo ""
}

# run script
main
goodbye
