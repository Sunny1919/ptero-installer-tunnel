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

# Domain name / IP
export FQDN=""

# Default MySQL credentials
export MYSQL_DB=""
export MYSQL_USER=""
export MYSQL_PASSWORD=""

# Environment
export timezone=""
export email=""
export telemetry=""

# Initial admin account
export user_email=""
export user_username=""
export user_firstname=""
export user_lastname=""
export user_password=""

# Assume SSL, will fetch different config if true
export ASSUME_SSL=false
export CONFIGURE_LETSENCRYPT=false

# Cloudflare Tunnel
export CONFIGURE_CF_TUNNEL=true
export CF_TUNNEL_MODE="token"
export CF_TUNNEL_TOKEN=""
export CF_TUNNEL_NAME=""
export CF_EDGE_IP_VERSION="6"
export CF_PROTOCOL="http2"
export PANEL_LOCAL_PORT="80"

# Firewall
export CONFIGURE_FIREWALL=false

if [ -z "${INSTALL_SETTINGS:-}" ]; then
  INSTALL_SETTINGS=$(mktemp)
  export INSTALL_SETTINGS
  trap 'rm -f "$INSTALL_SETTINGS"' EXIT
fi
check_install_settings

# ------------ User input functions ------------ #

ask_assume_ssl() {
  output "Let's Encrypt is not going to be automatically configured by this script (user opted out)."
  output "You can assume SSL to use an nginx HTTPS configuration with your own certificate."
  output "Place your certificate at /etc/ssl/$FQDN.pem and its private key at /etc/ssl/$FQDN.key before starting nginx."
  output "After installation, run nginx -t && systemctl restart nginx once both certificate files are in place."
  echo -n "* Assume SSL or not? (y/N): "
  read -r ASSUME_SSL_INPUT

  is_yes "$ASSUME_SSL_INPUT" && ASSUME_SSL=true
  true
}

ask_cloudflare_tunnel() {
  output ""
  output "Cloudflare Tunnel mode lets you run Pterodactyl without a public IPv4 address"
  output "and without opening ports 80/443 or configuring Let's Encrypt on this VPS."
  echo -n "* Use Cloudflare Tunnel for this Panel? (Y/n): "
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

  while true; do
    echo -n "* Local Nginx port for Cloudflare Tunnel [80]: "
    read -r port_input
    PANEL_LOCAL_PORT="${port_input:-80}"
    valid_cf_port "$PANEL_LOCAL_PORT" && break
  done

  output ""
  output "Select Cloudflare Tunnel setup method:"
  output "[0] Dashboard Tunnel Token (recommended - paste token from Zero Trust Dashboard)"
  output "[1] Local CLI Login (cloudflared tunnel login + auto DNS + /etc/cloudflared/config.yml)"
  output "[2] Skip cloudflared setup (you already run cloudflared or will configure it manually)"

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
    output "Get your token from Cloudflare Zero Trust -> Networks -> Tunnels -> Create a tunnel."
    password_input CF_TUNNEL_TOKEN "Paste Cloudflare Tunnel Token: " "Tunnel token cannot be empty"
  elif [ "$CF_TUNNEL_MODE" == "local" ]; then
    while true; do
      required_input CF_TUNNEL_NAME "Cloudflare Tunnel name [pterodactyl]: " "" "pterodactyl"
      valid_cf_tunnel_name "$CF_TUNNEL_NAME" && break
    done
  fi
}

ask_telemetry() {
  output "Pterodactyl Panel collects anonymous telemetry data to help steer the development."
  output "More Info: https://docs.pterodactyl.io/v$PANEL_MAJOR_VERSION/panel/additional-configuration#telemetry"
  echo -n "* Enable sending anonymous telemetry data? (yes/no) [yes]: "
  read -r telemetry_input

  if [[ -z "$telemetry_input" ]] || is_yes "$telemetry_input"; then
    telemetry="true"
  else
    telemetry="false"
  fi
}

check_FQDN_SSL() {
  SSL_AVAILABLE=false
  if ! is_ip_address "$FQDN" && [ "$FQDN" != localhost ]; then
    SSL_AVAILABLE=true
  else
    warning "* Let's Encrypt will not be available for IP addresses."
    output "To use Let's Encrypt, you must use a valid domain name."
  fi
}

main() {
  # check if we can detect an already existing installation
  if [ -d "/var/www/pterodactyl" ]; then
    error "An existing Panel installation was detected. This script only supports fresh installations."
    output "You can remove existing installations by running the uninstall script."
    output "You can upgrade your existing installation using the following guide: https://docs.pterodactyl.io/v2/upgrading/upgrading-from-v1"
    exit 1
  fi

  ask_panel_version
  welcome "panel"

  check_os_x86_64

  # set database credentials
  output "Database configuration."
  output ""
  output "This will be the credentials used for communication between the MySQL"
  output "database and the panel. You do not need to create the database"
  output "before running this script, the script will do that for you."
  output ""

  while true; do
    required_input MYSQL_DB "Database name (panel): " "" "panel"
    valid_database_identifier "$MYSQL_DB" && break
  done

  while true; do
    required_input MYSQL_USER "Database username (pterodactyl): " "" "pterodactyl"
    valid_database_identifier "$MYSQL_USER" && break
  done

  # MySQL password input
  rand_pw=$(gen_passwd 64)
  while true; do
    password_input MYSQL_PASSWORD "Password (press enter to use randomly generated password): " "MySQL password cannot be empty" "$rand_pw"
    valid_panel_database_password "$MYSQL_PASSWORD" && break
  done

  timezone_list=$(fetch_file "configs/valid_timezones.txt")
  readarray -t valid_timezones <<<"$timezone_list"
  output "List of valid timezones here $(hyperlink "https://www.php.net/manual/en/timezones.php")"

  while [ -z "$timezone" ]; do
    echo -n "* Select timezone [Asia/Ho_Chi_Minh]: "
    read -r timezone_input

    array_contains_element "$timezone_input" "${valid_timezones[@]}" && timezone="$timezone_input"
    [ -z "$timezone_input" ] && timezone="Asia/Ho_Chi_Minh"
    [ -n "$timezone" ] || error "Invalid timezone. Try again."
  done

  email_input email "Provide the email address that will be used for Pterodactyl (and Let's Encrypt if enabled): " "Email cannot be empty or invalid"

  # Initial admin account
  email_input user_email "Email address for the initial admin account [$email]: " "Email cannot be empty or invalid" "$email"
  while true; do
    required_input user_username "Username for the initial admin account: " "Username cannot be empty"
    valid_admin_username "$user_username" && break
  done
  while true; do
    required_input user_firstname "First name for the initial admin account: " "Name cannot be empty"
    valid_admin_name "$user_firstname" && break
  done
  while true; do
    required_input user_lastname "Last name for the initial admin account: " "Name cannot be empty"
    valid_admin_name "$user_lastname" && break
  done
  while true; do
    password_input user_password "Password for the initial admin account: " "Password cannot be empty"
    valid_admin_password "$user_password" && break
  done

  print_brake 72

  # Ask Cloudflare Tunnel mode first so we can validate FQDN properly
  ask_cloudflare_tunnel

  # set FQDN
  while true; do
    echo -n "* Set the FQDN of this panel (panel.example.com): "
    read -r FQDN
    if ! valid_hostname "$FQDN"; then
      continue
    fi
    if [ "$CONFIGURE_CF_TUNNEL" == true ] && { is_ip_address "$FQDN" || [ "$FQDN" == localhost ]; }; then
      error "Cloudflare Tunnel requires a domain name (e.g. panel.example.com), not an IP address or localhost."
      continue
    fi
    break
  done
  FQDN="${FQDN%.}"
  [[ "$FQDN" != *:* || "$FQDN" == '['*']' ]] || FQDN="[$FQDN]"

  # Check if SSL is available (non-tunnel mode)
  check_FQDN_SSL

  # Ask if firewall is needed
  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    output "With Cloudflare Tunnel enabled, only port 22 (SSH) will be opened if firewall is configured."
  fi
  ask_firewall CONFIGURE_FIREWALL

  # Only ask about Let's Encrypt / Assume SSL if NOT using Cloudflare Tunnel
  if [ "$CONFIGURE_CF_TUNNEL" == false ] && [ "$SSL_AVAILABLE" == true ]; then
    ask_letsencrypt
    [ "$CONFIGURE_LETSENCRYPT" == false ] && ask_assume_ssl
    if [ "$CONFIGURE_LETSENCRYPT" == true ] || [ "$ASSUME_SSL" == true ]; then
      verify_fqdn "$FQDN"
    fi
  fi

  # ask telemetry preference
  ask_telemetry

  # summary
  summary

  # confirm installation
  echo -e -n "\n* Initial configuration completed. Continue with installation? (y/N): "
  read -r CONFIRM
  if is_yes "$CONFIRM"; then
    run_installer "panel"
    load_install_settings
  else
    error "Installation aborted."
    exit 1
  fi
}

summary() {
  print_brake 62
  output "Pterodactyl panel $PTERODACTYL_PANEL_VERSION with nginx on $OS"
  output "Database name: $MYSQL_DB"
  output "Database user: $MYSQL_USER"
  output "Database password: (censored)"
  output "Timezone: $timezone"
  output "Email: $email"
  output "User email: $user_email"
  output "Username: $user_username"
  output "First name: $user_firstname"
  output "Last name: $user_lastname"
  output "User password: (censored)"
  output "Hostname/FQDN: $FQDN"
  output "Use Cloudflare Tunnel? $CONFIGURE_CF_TUNNEL"
  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    output "CF Tunnel mode: $CF_TUNNEL_MODE"
    output "CF local Nginx port: 127.0.0.1:$PANEL_LOCAL_PORT"
    [ "$CF_TUNNEL_MODE" != "manual" ] && output "CF edge-ip-version: $CF_EDGE_IP_VERSION"
    [ "$CF_TUNNEL_MODE" != "manual" ] && output "CF protocol: $CF_PROTOCOL"
    [ "$CF_TUNNEL_MODE" == "token" ] && output "CF Tunnel token: (censored)"
    [ "$CF_TUNNEL_MODE" == "local" ] && output "CF Tunnel name: $CF_TUNNEL_NAME"
  else
    output "Configure Let's Encrypt? $CONFIGURE_LETSENCRYPT"
    output "Assume SSL? $ASSUME_SSL"
  fi
  output "Configure Firewall? $CONFIGURE_FIREWALL"
  output "Telemetry: $telemetry"
  print_brake 62
}

goodbye() {
  print_brake 62
  output "Panel installation completed"
  output ""

  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    output "Your panel URL is: $(hyperlink "https://$FQDN")"
    output "Local Nginx origin: http://127.0.0.1:$PANEL_LOCAL_PORT (loopback only)"
    output ""
    if [ "$CF_TUNNEL_MODE" == "token" ]; then
      output "IMPORTANT - Add this Public Hostname in Cloudflare Zero Trust:"
      output "  Subdomain/Domain: $FQDN"
      output "  Service Type:     HTTP"
      output "  Service URL:      127.0.0.1:$PANEL_LOCAL_PORT"
    elif [ "$CF_TUNNEL_MODE" == "local" ]; then
      output "Cloudflare Tunnel '$CF_TUNNEL_NAME' ingress written to /etc/cloudflared/config.yml"
      output "Route: https://$FQDN -> http://127.0.0.1:$PANEL_LOCAL_PORT"
    else
      output "Point your existing Cloudflare Tunnel to: http://127.0.0.1:$PANEL_LOCAL_PORT"
    fi
    output ""
    output "Cloudflare Dashboard checklist:"
    output "  1. SSL/TLS mode: Full or Full (strict) (NOT Flexible)."
    output "  2. Do NOT put a Cloudflare Access login wall on /api/* or Wings will break."
    output "  3. Ports 80/443 do NOT need to be open on your VPS firewall."
  else
    [ "$CONFIGURE_LETSENCRYPT" == true ] && output "Your panel should be accessible from $(hyperlink "https://$FQDN")"
    if [ "$ASSUME_SSL" == true ] && [ "$CONFIGURE_LETSENCRYPT" == false ]; then
      output "You have opted in to use SSL, but not via Let's Encrypt automatically. Your panel will not work until SSL has been configured."
      output "Place your certificate at /etc/ssl/$FQDN.pem and its private key at /etc/ssl/$FQDN.key, then run nginx -t && systemctl restart nginx."
    fi
    [ "$ASSUME_SSL" == false ] && [ "$CONFIGURE_LETSENCRYPT" == false ] && output "Your panel should be accessible from $(hyperlink "http://$FQDN")"
    [ "$CONFIGURE_FIREWALL" == false ] && echo -e "* ${COLOR_RED}Note${COLOR_NC}: If you haven't configured the firewall: 80/443 (HTTP/HTTPS) is required to be open!"
  fi

  output ""
  output "Installation is using nginx on $OS"
  output "Thank you for using this script."
  print_brake 62
}

# run script
main
goodbye
