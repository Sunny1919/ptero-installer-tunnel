#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Project 'pterodactyl-installer' (Cloudflare Tunnel Edition)                        #
# Safe parallel-directory upgrade for Pterodactyl Panel v1.x -> v2.x                 #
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

UPGRADE_OPTIMIZE_CF="${UPGRADE_OPTIMIZE_CF:-true}"
CF_PROTOCOL="${CF_PROTOCOL:-http2}"
PANEL_DIR="/var/www/pterodactyl"
STAGE_DIR="/var/www/pterodactyl-v2-tmp"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_ROOT="/root/pterodactyl-v1-backup-${TIMESTAMP}"
V1_ARCHIVE_DIR="/var/www/pterodactyl-v1-backup-${TIMESTAMP}"
SWAPPED=false
MAINTENANCE_ON=false

# Safely read a key from Laravel .env without executing shell substitutions
read_env_value() {
  local key="$1"
  local file="$2"
  local line val
  line=$(grep -E "^${key}=" "$file" | tail -n1 || true)
  val="${line#*=}"
  # Strip matching outer single or double quotes
  if [[ "$val" =~ ^\".*\"$ ]]; then
    val="${val#\"}"
    val="${val%\"}"
  elif [[ "$val" =~ ^\'.*\'$ ]]; then
    val="${val#\'}"
    val="${val%\'}"
  fi
  printf '%s' "$val"
}

cleanup_on_error() {
  local exit_code=$?
  if [ "$exit_code" -ne 0 ]; then
    error "Upgrade failed (exit code $exit_code)!"
    if [ "$SWAPPED" == false ]; then
      rm -rf "$STAGE_DIR" || true
      if [ "$MAINTENANCE_ON" == true ] && [ -d "$PANEL_DIR" ]; then
        output "Bringing existing v1 Panel back online..."
        (cd "$PANEL_DIR" && "$PHP_BIN" artisan up) || true
      fi
      output "Your existing v1 Panel at $PANEL_DIR was NOT overwritten."
    else
      output "To roll back manually:"
      output "  mv $PANEL_DIR ${PANEL_DIR}-v2-failed && mv $V1_ARCHIVE_DIR $PANEL_DIR"
      output "  mariadb -u root <database> < $BACKUP_ROOT/database.sql"
      output "  cd $PANEL_DIR && $PHP_BIN artisan up"
    fi
  fi
}
trap cleanup_on_error EXIT

resolve_v2_source() {
  ensure_jq
  local stable_tag=""
  stable_tag=$(get_latest_release "pterodactyl/panel" 2 2>/dev/null || true)

  if [ -n "$stable_tag" ]; then
    V2_IS_ARCHIVE=false
    V2_VERSION="$stable_tag"
    V2_DL_URL="https://github.com/pterodactyl/panel/releases/download/${stable_tag}/panel.tar.gz"
    output "Found stable Panel v2 release: $V2_VERSION"
  else
    local response commit
    response=$(curl -fsSL https://api.github.com/repos/pterodactyl/panel/commits/2.0-develop)
    commit=$(jq -er '.sha' <<<"$response")
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || {
      error "Failed to resolve valid 2.0-develop commit SHA."
      return 1
    }
    V2_IS_ARCHIVE=true
    V2_VERSION="2.0-develop@${commit}"
    V2_DL_URL="https://github.com/pterodactyl/panel/archive/${commit}.tar.gz"
    output "No stable v2 release tag found yet -> using $V2_VERSION (requires Node.js 22 build)."
  fi
}

install_v2_deps() {
  output "Checking PHP intl extension and required tools..."
  case "$OS" in
  ubuntu | debian)
    install_packages "php8.3-intl curl tar unzip git" true
    ;;
  rocky | almalinux)
    install_packages "php-intl curl tar unzip git" true
    ;;
  esac

  if ! [ -x /usr/local/bin/composer ]; then
    output "Installing Composer 2..."
    curl -fsSL https://getcomposer.org/installer | "$PHP_BIN" -- --2 --install-dir=/usr/local/bin --filename=composer
  fi

  if [ "$V2_IS_ARCHIVE" == true ]; then
    local need_node=true
    if command -v node >/dev/null 2>&1; then
      local node_major
      node_major=$(node -v | sed -E 's/^v([0-9]+).*/\1/')
      if (( node_major >= 22 )); then
        need_node=false
        output "Node.js $(node -v) already satisfies >= 22."
      fi
    fi
    if [ "$need_node" == true ]; then
      output "Installing Node.js 22 for Panel v2 frontend build..."
      case "$OS" in
      ubuntu | debian)
        curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
        ;;
      rocky | almalinux)
        curl -fsSL https://rpm.nodesource.com/setup_22.x | bash -
        ;;
      esac
      install_packages "nodejs"
    fi
  fi
}

backup_v1() {
  output "Backing up Panel v1 (.env & database) to $BACKUP_ROOT..."
  mkdir -p "$BACKUP_ROOT"
  chmod 700 "$BACKUP_ROOT"
  cp "$PANEL_DIR/.env" "$BACKUP_ROOT/.env"

  local db_host db_port db_name db_user db_pass dump_bin
  db_host=$(read_env_value "DB_HOST" "$PANEL_DIR/.env")
  db_port=$(read_env_value "DB_PORT" "$PANEL_DIR/.env")
  db_name=$(read_env_value "DB_DATABASE" "$PANEL_DIR/.env")
  db_user=$(read_env_value "DB_USERNAME" "$PANEL_DIR/.env")
  db_pass=$(read_env_value "DB_PASSWORD" "$PANEL_DIR/.env")
  db_host="${db_host:-127.0.0.1}"
  db_port="${db_port:-3306}"

  if command -v mariadb-dump >/dev/null 2>&1; then
    dump_bin="mariadb-dump"
  else
    dump_bin="mysqldump"
  fi

  if [ -n "$db_name" ]; then
    MYSQL_PWD="$db_pass" "$dump_bin" -h "$db_host" -P "$db_port" -u "$db_user" "$db_name" >"$BACKUP_ROOT/database.sql" ||
      "$dump_bin" -u root "$db_name" >"$BACKUP_ROOT/database.sql"
    chmod 600 "$BACKUP_ROOT/database.sql"
    success "Database backup saved to $BACKUP_ROOT/database.sql"
  fi
}

build_v2_stage() {
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"

  output "Downloading Pterodactyl Panel $V2_VERSION into $STAGE_DIR..."
  if [ "$V2_IS_ARCHIVE" == true ]; then
    curl -fL "$V2_DL_URL" -o "$STAGE_DIR/panel.tar.gz"
    tar -xzf "$STAGE_DIR/panel.tar.gz" --strip-components=1 -C "$STAGE_DIR"
    rm -f "$STAGE_DIR/panel.tar.gz"
  else
    curl -fL "$V2_DL_URL" -o "$STAGE_DIR/panel.tar.gz"
    tar -xzf "$STAGE_DIR/panel.tar.gz" -C "$STAGE_DIR"
    rm -f "$STAGE_DIR/panel.tar.gz"
  fi

  cp "$BACKUP_ROOT/.env" "$STAGE_DIR/.env"
  chmod -R 755 "$STAGE_DIR/storage/"* "$STAGE_DIR/bootstrap/cache/"

  # Ensure TRUSTED_PROXIES is set when running behind Cloudflare Tunnel
  if [ -f /etc/systemd/system/cloudflared.service ]; then
    if grep -qE '^TRUSTED_PROXIES=' "$STAGE_DIR/.env"; then
      sed -i 's|^TRUSTED_PROXIES=.*|TRUSTED_PROXIES=*|' "$STAGE_DIR/.env"
    else
      printf '\nTRUSTED_PROXIES=*\n' >>"$STAGE_DIR/.env"
    fi
  fi

  cd "$STAGE_DIR"
  export COMPOSER_ALLOW_SUPERUSER=1
  output "Installing Composer dependencies..."
  "$PHP_BIN" /usr/local/bin/composer install --no-dev --optimize-autoloader
  "$PHP_BIN" /usr/local/bin/composer check-platform-reqs --no-dev

  if [ "$V2_IS_ARCHIVE" == true ]; then
    output "Building Panel v2 frontend assets (this may take a few minutes)..."
    npm ci --include=dev
    npm run build:production
  fi

  output "Running database migrations and seeding..."
  "$PHP_BIN" artisan migrate --seed --force
  "$PHP_BIN" artisan config:clear
  "$PHP_BIN" artisan view:clear

  case "$OS" in
  debian | ubuntu)
    chown -R www-data:www-data "$STAGE_DIR"
    ;;
  rocky | almalinux)
    chown -R nginx:nginx "$STAGE_DIR"
    ;;
  esac
}

perform_upgrade() {
  resolve_v2_source
  install_v2_deps

  output "Putting Panel v1 into maintenance mode..."
  (cd "$PANEL_DIR" && "$PHP_BIN" artisan down) || true
  MAINTENANCE_ON=true

  backup_v1
  build_v2_stage

  output "Swapping directories ($PANEL_DIR -> $V1_ARCHIVE_DIR, $STAGE_DIR -> $PANEL_DIR)..."
  mv "$PANEL_DIR" "$V1_ARCHIVE_DIR"
  mv "$STAGE_DIR" "$PANEL_DIR"
  SWAPPED=true

  ensure_nginx_assets_cache
  if [ "$UPGRADE_OPTIMIZE_CF" == true ]; then
    configure_php_opcache
    if [ -f /etc/systemd/system/cloudflared.service ]; then
      local cur_edge="auto"
      if grep -q -- '--edge-ip-version 6' /etc/systemd/system/cloudflared.service; then
        cur_edge="6"
      elif grep -q -- '--edge-ip-version 4' /etc/systemd/system/cloudflared.service; then
        cur_edge="4"
      fi
      configure_cloudflared_service_flags "$cur_edge" "$CF_PROTOCOL"
      systemctl restart cloudflared || warning "Failed to restart cloudflared; check journalctl -u cloudflared"
    fi
  fi

  systemctl restart pteroq || true
  (cd "$PANEL_DIR" && "$PHP_BIN" artisan queue:restart && "$PHP_BIN" artisan up)
  MAINTENANCE_ON=false

  print_brake 66
  success "Panel upgraded to $V2_VERSION!"
  output "Backups kept safely at:"
  output "  - Database + .env: $BACKUP_ROOT"
  output "  - Old v1 files:    $V1_ARCHIVE_DIR"
  output ""
  output "Next steps:"
  output "  1. Check your Panel and review Admin -> Eggs / Tags."
  output "  2. Delete $V1_ARCHIVE_DIR once you confirm everything is stable."
  output ""
  output "Quick rollback command (if ever needed):"
  output "  mv $PANEL_DIR ${PANEL_DIR}-v2-old && mv $V1_ARCHIVE_DIR $PANEL_DIR && systemctl restart pteroq"
  print_brake 66
}

perform_upgrade
