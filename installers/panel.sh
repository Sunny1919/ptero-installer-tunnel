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
FQDN="${FQDN:-localhost}"

# Default MySQL credentials
MYSQL_DB="${MYSQL_DB:-panel}"
MYSQL_USER="${MYSQL_USER:-pterodactyl}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-$(gen_passwd 64)}"

# Environment
timezone="${timezone:-Asia/Ho_Chi_Minh}"
telemetry="${telemetry:-true}"

# Assume SSL, will fetch different config if true
ASSUME_SSL="${ASSUME_SSL:-false}"
CONFIGURE_LETSENCRYPT="${CONFIGURE_LETSENCRYPT:-false}"

# Cloudflare Tunnel
CONFIGURE_CF_TUNNEL="${CONFIGURE_CF_TUNNEL:-false}"
CF_TUNNEL_MODE="${CF_TUNNEL_MODE:-token}"
CF_TUNNEL_TOKEN="${CF_TUNNEL_TOKEN:-}"
CF_TUNNEL_NAME="${CF_TUNNEL_NAME:-pterodactyl}"
CF_EDGE_IP_VERSION="${CF_EDGE_IP_VERSION:-6}"
CF_PROTOCOL="${CF_PROTOCOL:-http2}"
PANEL_LOCAL_PORT="${PANEL_LOCAL_PORT:-80}"
PANEL_INSTALLED_CF_TOKEN=false

# Firewall
CONFIGURE_FIREWALL="${CONFIGURE_FIREWALL:-false}"

# Must be assigned to work, no default values
email="${email:-}"
user_email="${user_email:-}"
user_username="${user_username:-}"
user_firstname="${user_firstname:-}"
user_lastname="${user_lastname:-}"
user_password="${user_password:-}"

missing=()

for var in email user_email user_username user_firstname user_lastname user_password; do
  if [[ -z "${!var}" ]]; then
    missing+=("$var")
  fi
done

if (( ${#missing[@]} > 0 )); then
  for m in "${missing[@]}"; do
    error "${m} is required"
  done
  exit 1
fi

validate_panel_version
valid_database_identifier "$MYSQL_DB"
valid_database_identifier "$MYSQL_USER"
valid_panel_database_password "$MYSQL_PASSWORD"
valid_admin_username "$user_username"
valid_admin_name "$user_firstname"
valid_admin_name "$user_lastname"
valid_admin_password "$user_password"
valid_hostname "$FQDN"

if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
  CONFIGURE_LETSENCRYPT=false
  ASSUME_SSL=false
  valid_cf_mode "$CF_TUNNEL_MODE"
  valid_cf_port "$PANEL_LOCAL_PORT"
  if is_ip_address "$FQDN" || [ "$FQDN" == localhost ]; then
    error "Cloudflare Tunnel requires a domain name, not an IP address or localhost."
    exit 1
  fi
  if [ "$CF_TUNNEL_MODE" != "manual" ]; then
    valid_cf_edge_ip_version "$CF_EDGE_IP_VERSION"
    valid_cf_protocol "$CF_PROTOCOL"
  fi
  if [ "$CF_TUNNEL_MODE" == "token" ] && [ -z "$CF_TUNNEL_TOKEN" ]; then
    error "CF_TUNNEL_TOKEN is required when CF_TUNNEL_MODE=token."
    exit 1
  fi
  if [ "$CF_TUNNEL_MODE" == "local" ]; then
    valid_cf_tunnel_name "$CF_TUNNEL_NAME"
  fi
fi

if [ -d /var/www/pterodactyl ]; then
  error "An existing Panel installation was detected. This script only supports fresh installations."
  output "Upgrade guide: https://docs.pterodactyl.io/v2/upgrading/upgrading-from-v1"
  exit 1
fi
get_latest_versions panel

# --------- Main installation functions -------- #

install_composer() {
  output "Installing composer.."
  curl -fsSL https://getcomposer.org/installer | "$PHP_BIN" -- --2 --install-dir=/usr/local/bin --filename=composer
  success "Composer installed!"
}

ptdl_dl() {
  output "Downloading pterodactyl panel files .. "
  mkdir -p /var/www/pterodactyl
  cd /var/www/pterodactyl || exit

  output "Installing Panel $PTERODACTYL_PANEL_VERSION"
  curl -fLo panel.tar.gz "$PANEL_DL_URL"
  if [ "$PANEL_MAJOR_VERSION" == "2" ]; then
    tar -xzvf panel.tar.gz --strip-components=1
  else
    tar -xzvf panel.tar.gz
  fi
  chmod -R 755 storage/* bootstrap/cache/

  cp .env.example .env

  success "Downloaded pterodactyl panel files!"
}

install_composer_deps() {
  output "Installing composer dependencies.."
  export COMPOSER_ALLOW_SUPERUSER=1
  "$PHP_BIN" /usr/local/bin/composer install --no-dev --optimize-autoloader
  "$PHP_BIN" /usr/local/bin/composer check-platform-reqs --no-dev
  success "Installed composer dependencies!"

  if [ "$PANEL_MAJOR_VERSION" == "2" ]; then
    output "Building Panel v2 frontend.."
    npm ci --include=dev
    npm run build:production
    success "Built Panel frontend!"
  fi
}

# Configure environment
configure() {
  output "Configuring environment.."

  local app_url="http://$FQDN"
  [ "$ASSUME_SSL" == true ] && app_url="https://$FQDN"
  [ "$CONFIGURE_LETSENCRYPT" == true ] && app_url="https://$FQDN"
  [ "$CONFIGURE_CF_TUNNEL" == true ] && app_url="https://$FQDN"

  # Generate encryption key
  "$PHP_BIN" artisan key:generate --force

  # Fill in environment:setup automatically
  "$PHP_BIN" artisan p:environment:setup \
    --author="$email" \
    --url="$app_url" \
    --timezone="$timezone" \
    --cache="redis" \
    --session="redis" \
    --queue="redis" \
    --redis-host="localhost" \
    --redis-pass="null" \
    --redis-port="6379" \
    --telemetry="$telemetry" \
    --settings-ui=true

  # Ensure Laravel trusts Cloudflare Tunnel reverse proxy headers (HTTPS & client IP)
  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    if grep -qE '^TRUSTED_PROXIES=' .env; then
      sed -i 's|^TRUSTED_PROXIES=.*|TRUSTED_PROXIES=*|' .env
    else
      printf '\nTRUSTED_PROXIES=*\n' >>.env
    fi
    "$PHP_BIN" artisan config:clear
  fi

  # Fill in environment:database credentials automatically
  "$PHP_BIN" artisan p:environment:database \
    --host="127.0.0.1" \
    --port="3306" \
    --database="$MYSQL_DB" \
    --username="$MYSQL_USER" \
    --password="$MYSQL_PASSWORD"

  # configures database
  "$PHP_BIN" artisan migrate --seed --force

  # Create user account
  "$PHP_BIN" artisan p:user:make \
    --email="$user_email" \
    --username="$user_username" \
    --name-first="$user_firstname" \
    --name-last="$user_lastname" \
    --password="$user_password" \
    --admin=1

  success "Configured environment!"
}

# set the correct folder permissions depending on OS and webserver
set_folder_permissions() {
  case "$OS" in
  debian | ubuntu)
    chown -R www-data:www-data ./*
    ;;
  rocky | almalinux)
    chown -R nginx:nginx ./*
    ;;
  esac
}

insert_cronjob() {
  output "Installing cronjob.. "

  {
    crontab -l 2>/dev/null || true
    echo "* * * * * $PHP_BIN /var/www/pterodactyl/artisan schedule:run >> /dev/null 2>&1"
  } | crontab -
  case "$OS" in
  ubuntu | debian)
    systemctl enable --now cron
    ;;
  rocky | almalinux)
    systemctl enable --now crond
    ;;
  esac

  success "Cronjob installed!"
}

install_pteroq() {
  output "Installing pteroq service.."

  fetch_file "configs/pteroq.service" /etc/systemd/system/pteroq.service
  sed -i -e "s@redis-server.service@${CACHE_SERVICE}.service@g" -e "s@/usr/bin/php @$PHP_BIN @g" /etc/systemd/system/pteroq.service

  case "$OS" in
  debian | ubuntu)
    sed -i -e "s@<user>@www-data@g" /etc/systemd/system/pteroq.service
    ;;
  rocky | almalinux)
    sed -i -e "s@<user>@nginx@g" /etc/systemd/system/pteroq.service
    ;;
  esac

  systemctl daemon-reload
  systemctl enable pteroq.service
  systemctl start pteroq

  success "Installed pteroq!"
}

# -------- OS specific install functions ------- #

enable_services() {
  systemctl enable --now "$CACHE_SERVICE"
  case "$OS" in
  ubuntu | debian)
    systemctl enable --now php8.3-fpm
    ;;
  esac
  systemctl enable nginx
  systemctl enable mariadb
  systemctl start mariadb
}

selinux_allow() {
  setsebool -P httpd_can_network_connect 1 || true
  setsebool -P httpd_execmem 1 || true
  setsebool -P httpd_unified 1 || true
}

php_fpm_conf() {
  fetch_file "configs/www-pterodactyl.conf" /etc/php-fpm.d/www-pterodactyl.conf

  systemctl enable php-fpm
  systemctl start php-fpm
}

ubuntu_dep() {
  install_packages "software-properties-common apt-transport-https ca-certificates gnupg"
  add-apt-repository universe -y
  case "$OS_VER_MAJOR" in
  22)
    LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php
    ;;
  26)
    debian_dep
    ;;
  esac
}

debian_dep() {
  install_packages "dirmngr ca-certificates apt-transport-https lsb-release gnupg"
  mkdir -p /etc/apt/keyrings
  curl -fsSL https://packages.sury.org/php/apt.gpg | gpg --dearmor --yes -o /etc/apt/keyrings/php.gpg
  echo "deb [signed-by=/etc/apt/keyrings/php.gpg] https://packages.sury.org/php/ $(lsb_release -sc) main" | tee /etc/apt/sources.list.d/php.list
}

alma_rocky_dep() {
  install_packages "policycoreutils selinux-policy selinux-policy-targeted epel-release"
  if [ "$OS_VER_MAJOR" != "10" ]; then
    install_packages "https://rpms.remirepo.net/enterprise/remi-release-$OS_VER_MAJOR.rpm"
    dnf module enable -y php:remi-8.3
    if ! command -v mariadbd >/dev/null 2>&1; then
      dnf module enable -y mariadb:10.11
    fi
  fi
}

dep_install() {
  output "Installing dependencies for $OS $OS_VER..."

  update_repos

  [ "$CONFIGURE_FIREWALL" == true ] && install_firewall && firewall_ports

  case "$OS" in
  ubuntu | debian)
    if [ "$OS" == "ubuntu" ]; then
      ubuntu_dep
      if [ "$OS_VER_MAJOR" == "22" ] && ! command -v mariadbd >/dev/null 2>&1; then
        curl -fsSL "$MARIADB_URL" | bash -s -- --mariadb-server-version=mariadb-10.11 --skip-maxscale --skip-tools
      fi
    else
      debian_dep
    fi

    update_repos

    install_packages "php8.3 php8.3-{cli,common,gd,mysql,mbstring,bcmath,xml,fpm,curl,zip,intl} \
      mariadb-common mariadb-server mariadb-client \
      nginx \
      redis-server \
      zip unzip tar \
      git cron"

    [ "$CONFIGURE_LETSENCRYPT" == true ] && install_packages "certbot python3-certbot-nginx"
    ;;
  rocky | almalinux)
    alma_rocky_dep

    install_packages "php php-{common,fpm,cli,mysqlnd,gd,mbstring,pdo,zip,bcmath,xml,opcache,process,sodium,intl} \
      mariadb mariadb-server \
      nginx \
      $CACHE_SERVICE \
      zip unzip tar \
      git cronie"

    [ "$CONFIGURE_LETSENCRYPT" == true ] && install_packages "certbot python3-certbot-nginx"

    selinux_allow
    php_fpm_conf
    ;;
  esac

  local setup_url
  if [ "$PANEL_MAJOR_VERSION" == "2" ]; then
    case "$OS" in
    ubuntu | debian)
      setup_url="https://deb.nodesource.com/setup_22.x"
      ;;
    rocky | almalinux)
      setup_url="https://rpm.nodesource.com/setup_22.x"
      ;;
    esac
    curl -fsSL "$setup_url" | bash -
    install_packages "nodejs"
  fi
  enable_services

  success "Dependencies installed!"
}

# --------------- Other functions -------------- #

firewall_ports() {
  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    output "Opening port: 22 (SSH) - 80/443 stay closed (Cloudflare Tunnel)"
    firewall_allow_ports "22"
  else
    output "Opening ports: 22 (SSH), 80 (HTTP) and 443 (HTTPS)"
    firewall_allow_ports "22 80 443"
  fi

  success "Firewall ports opened!"
}

letsencrypt() {
  FAILED=false

  output "Configuring Let's Encrypt..."

  certbot --nginx --redirect --no-eff-email --email "$email" -d "$FQDN" || FAILED=true

  if [ ! -d "/etc/letsencrypt/live/$FQDN/" ] || [ "$FAILED" == true ]; then
    warning "The process of obtaining a Let's Encrypt certificate failed!"
    echo -n "* Still assume SSL? (y/N): "
    read -r CONFIGURE_SSL

    if is_yes "$CONFIGURE_SSL"; then
      ASSUME_SSL=true
      CONFIGURE_LETSENCRYPT=false
      configure_nginx
    else
      ASSUME_SSL=false
      CONFIGURE_LETSENCRYPT=false
      sed -i "s@^APP_URL=.*@APP_URL=http://$FQDN@" .env
      "$PHP_BIN" artisan config:clear
      "$PHP_BIN" artisan queue:restart
      configure_nginx
    fi
  else
    success "The process of obtaining a Let's Encrypt certificate succeeded!"
  fi
}

# ------ Webserver configuration functions ----- #

configure_nginx() {
  output "Configuring nginx .."

  if [ "$CONFIGURE_CF_TUNNEL" == true ]; then
    DL_FILE="nginx_cf_tunnel.conf"
  elif [ "$ASSUME_SSL" == true ] && [ "$CONFIGURE_LETSENCRYPT" == false ]; then
    DL_FILE="nginx_ssl.conf"
  else
    DL_FILE="nginx.conf"
  fi

  case "$OS" in
  ubuntu | debian)
    PHP_SOCKET="/run/php/php8.3-fpm.sock"
    CONFIG_PATH_AVAIL="/etc/nginx/sites-available"
    CONFIG_PATH_ENABL="/etc/nginx/sites-enabled"
    ;;
  rocky | almalinux)
    PHP_SOCKET="/var/run/php-fpm/pterodactyl.sock"
    CONFIG_PATH_AVAIL="/etc/nginx/conf.d"
    CONFIG_PATH_ENABL="$CONFIG_PATH_AVAIL"
    ;;
  esac

  rm -rf "$CONFIG_PATH_ENABL"/default

  fetch_file "configs/$DL_FILE" "$CONFIG_PATH_AVAIL"/pterodactyl.conf

  sed -i -e "s@<domain>@${FQDN}@g" "$CONFIG_PATH_AVAIL"/pterodactyl.conf
  sed -i -e "s@<php_socket>@${PHP_SOCKET}@g" "$CONFIG_PATH_AVAIL"/pterodactyl.conf
  sed -i -e "s@<local_port>@${PANEL_LOCAL_PORT}@g" "$CONFIG_PATH_AVAIL"/pterodactyl.conf

  if [ "$PANEL_MAJOR_VERSION" == "2" ] && ! grep -qE "location[[:space:]]+\^~[[:space:]]+/assets/" "$CONFIG_PATH_AVAIL"/pterodactyl.conf; then
    # ^~ prevents asset paths from falling through to the PHP handler.
    # shellcheck disable=SC2016
    sed -i '/    location ~ \\.php\$ {/i\
    location ^~ /assets/ {\n\
        location ~ /\\. { deny all; }\n\
        access_log off;\n\
        expires 30d;\n\
        add_header Cache-Control "public, max-age=2592000, immutable";\n\
        try_files $uri =404;\n\
    }\n' "$CONFIG_PATH_AVAIL"/pterodactyl.conf
  fi

  case "$OS" in
  ubuntu | debian)
    ln -sf "$CONFIG_PATH_AVAIL"/pterodactyl.conf "$CONFIG_PATH_ENABL"/pterodactyl.conf
    ;;
  esac

  if [ "$CONFIGURE_CF_TUNNEL" == true ] || { [ "$ASSUME_SSL" == false ] && [ "$CONFIGURE_LETSENCRYPT" == false ]; }; then
    nginx -t
    systemctl restart nginx
  fi

  success "Nginx configured!"
}

configure_cloudflare_tunnel() {
  [ "$CONFIGURE_CF_TUNNEL" == true ] || return 0

  case "$CF_TUNNEL_MODE" in
  token)
    install_cloudflared
    setup_cloudflared_token "$CF_TUNNEL_TOKEN" "$CF_EDGE_IP_VERSION" "$CF_PROTOCOL"
    PANEL_INSTALLED_CF_TOKEN=true
    ;;
  local)
    install_cloudflared
    setup_cloudflared_local "$CF_TUNNEL_NAME" "$FQDN" "http://127.0.0.1:$PANEL_LOCAL_PORT" "$CF_EDGE_IP_VERSION" "$CF_PROTOCOL"
    ;;
  manual)
    output "Skipping cloudflared setup (manual mode)."
    output "Route https://$FQDN -> http://127.0.0.1:$PANEL_LOCAL_PORT in your existing tunnel."
    ;;
  esac
}

# --------------- Main functions --------------- #

perform_install() {
  output "Starting installation.. this might take a while!"
  dep_install
  check_database_connection
  install_composer
  ptdl_dl
  install_composer_deps
  create_db_user "$MYSQL_USER" "$MYSQL_PASSWORD"
  create_db "$MYSQL_DB" "$MYSQL_USER"
  configure
  set_folder_permissions
  insert_cronjob
  install_pteroq
  configure_php_opcache
  configure_nginx
  [ "$CONFIGURE_LETSENCRYPT" == true ] && letsencrypt
  [ "$CONFIGURE_CF_TUNNEL" == true ] && configure_cloudflare_tunnel

  if [ -n "${INSTALL_SETTINGS:-}" ]; then
    check_install_settings
    {
      printf 'CONFIGURE_FIREWALL=%s\nCONFIGURE_LETSENCRYPT=%s\nASSUME_SSL=%s\nFQDN=%s\nEMAIL=%s\nPANEL_MAJOR_VERSION=%s\n' \
        "$CONFIGURE_FIREWALL" "$CONFIGURE_LETSENCRYPT" "$ASSUME_SSL" "$FQDN" "$email" "$PANEL_MAJOR_VERSION"
      printf 'CONFIGURE_CF_TUNNEL=%s\nCF_TUNNEL_MODE=%s\nCF_TUNNEL_NAME=%s\nCF_EDGE_IP_VERSION=%s\nCF_PROTOCOL=%s\nPANEL_LOCAL_PORT=%s\nPANEL_INSTALLED_CF_TOKEN=%s\n' \
        "$CONFIGURE_CF_TUNNEL" "$CF_TUNNEL_MODE" "$CF_TUNNEL_NAME" "$CF_EDGE_IP_VERSION" "$CF_PROTOCOL" "$PANEL_LOCAL_PORT" "$PANEL_INSTALLED_CF_TOKEN"
    } >"$INSTALL_SETTINGS"
  fi

  return 0
}

# ------------------- Install ------------------ #

perform_install
