#!/bin/bash

set -e

######################################################################################
#                                                                                    #
# Cloudflare Tunnel helpers for pterodactyl-installer (IPv6-only / no-IPv4 VPS)      #
#                                                                                    #
#   This program is free software: you can redistribute it and/or modify             #
#   it under the terms of the GNU General Public License as published by             #
#   the Free Software Foundation, either version 3 of the License, or                #
#   (at your option) any later version.                                              #
#                                                                                    #
######################################################################################

cloudflare_lib_loaded() {
  return 0
}

# Detect whether the host has outbound IPv4 connectivity
detect_ipv4_status() {
  if curl -4 -fsS --max-time 4 "https://1.1.1.1/cdn-cgi/trace" >/dev/null 2>&1; then
    echo "true"
  else
    echo "false"
  fi
}

default_cf_edge_ip_version() {
  local has_ipv4
  has_ipv4=$(detect_ipv4_status)
  if [ "$has_ipv4" == "false" ]; then
    echo "6"
  else
    echo "auto"
  fi
}

valid_cf_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )) || {
    error "Port must be a number between 1 and 65535."
    return 1
  }
}

valid_cf_tunnel_name() {
  [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,62}$ ]] || {
    error "Tunnel name must be 1-63 characters using letters, numbers, dots, underscores, or hyphens."
    return 1
  }
}

valid_cf_edge_ip_version() {
  [[ "$1" =~ ^(auto|4|6)$ ]] || {
    error "Edge IP version must be auto, 4, or 6."
    return 1
  }
}

valid_cf_protocol() {
  [[ "$1" =~ ^(http2|quic|auto)$ ]] || {
    error "Protocol must be http2, quic, or auto."
    return 1
  }
}

valid_cf_mode() {
  [[ "$1" =~ ^(token|local|manual)$ ]] || {
    error "Cloudflare Tunnel mode must be token, local, or manual."
    return 1
  }
}

install_cloudflared_binary_fallback() {
  local cf_arch="amd64"
  case "${ARCH:-amd64}" in
  amd64) cf_arch="amd64" ;;
  arm64) cf_arch="arm64" ;;
  *)
    error "Unsupported architecture for cloudflared binary fallback: ${ARCH:-unknown}"
    return 1
    ;;
  esac

  output "Downloading cloudflared binary directly from GitHub releases..."
  curl -fL --retry 3 -o /usr/local/bin/cloudflared \
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${cf_arch}"
  chmod 755 /usr/local/bin/cloudflared
  ln -sf /usr/local/bin/cloudflared /usr/bin/cloudflared
}

install_cloudflared() {
  if command -v cloudflared >/dev/null 2>&1; then
    output "cloudflared is already installed ($(cloudflared --version 2>&1 | head -n1))."
    return 0
  fi

  output "Installing cloudflared..."
  local installed=false

  case "$OS" in
  ubuntu | debian)
    install_packages "ca-certificates curl gnupg" true
    mkdir -p --mode=0755 /usr/share/keyrings
    if curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg | tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null; then
      echo 'deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main' | tee /etc/apt/sources.list.d/cloudflared.list >/dev/null
      if update_repos true && install_packages "cloudflared"; then
        installed=true
      fi
    fi
    ;;
  rocky | almalinux)
    if curl -fsSL https://pkg.cloudflare.com/cloudflared.repo | tee /etc/yum.repos.d/cloudflared.repo >/dev/null; then
      if install_packages "cloudflared"; then
        installed=true
      fi
    fi
    ;;
  esac

  if [ "$installed" == false ]; then
    warning "Repository install for cloudflared failed; trying direct binary download..."
    install_cloudflared_binary_fallback
  fi

  command -v cloudflared >/dev/null 2>&1 || {
    error "Failed to install cloudflared."
    return 1
  }

  success "cloudflared installed ($(cloudflared --version 2>&1 | head -n1))!"
}

# Insert/update --edge-ip-version and --protocol on cloudflared.service ExecStart.
# Default protocol is http2 for better stability and throughput on high-latency / NAT VPS routes.
configure_cloudflared_service_flags() {
  local edge_ver="${1:-6}"
  local protocol="${2:-http2}"
  local service_file="/etc/systemd/system/cloudflared.service"

  [ -f "$service_file" ] || {
    warning "cloudflared.service not found at $service_file; skipping flag update."
    return 0
  }

  # Remove previous flags first to keep updates idempotent
  sed -i -E 's/--edge-ip-version[= ][^ ]+ //g' "$service_file"
  sed -i -E 's/--protocol[= ][^ ]+ //g' "$service_file"

  if [ "$protocol" != "auto" ]; then
    sed -i -E "s|^(ExecStart=[^ ]+) |\1 --protocol ${protocol} |" "$service_file"
  fi
  if [ "$edge_ver" != "auto" ]; then
    sed -i -E "s|^(ExecStart=[^ ]+) |\1 --edge-ip-version ${edge_ver} |" "$service_file"
  fi

  systemctl daemon-reload
}

# Backwards-compatible wrapper
configure_cloudflared_service_edge_version() {
  configure_cloudflared_service_flags "${1:-6}" "${2:-http2}"
}

# Enable tuned PHP OPcache for faster Pterodactyl Panel response times
configure_php_opcache() {
  local ini_path=""
  case "$OS" in
  ubuntu | debian)
    [ -d /etc/php/8.3/fpm/conf.d ] && ini_path="/etc/php/8.3/fpm/conf.d/99-pterodactyl-opcache.ini"
    ;;
  rocky | almalinux)
    [ -d /etc/php.d ] && ini_path="/etc/php.d/99-pterodactyl-opcache.ini"
    ;;
  esac

  [ -n "$ini_path" ] || return 0

  output "Tuning PHP OPcache ($ini_path)..."
  cat >"$ini_path" <<'EOF'
opcache.enable=1
opcache.enable_cli=0
opcache.memory_consumption=128
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=20000
opcache.validate_timestamps=1
opcache.revalidate_freq=60
opcache.save_comments=1
EOF

  case "$OS" in
  ubuntu | debian)
    systemctl restart php8.3-fpm >/dev/null 2>&1 || true
    ;;
  rocky | almalinux)
    systemctl restart php-fpm >/dev/null 2>&1 || true
    ;;
  esac
  success "PHP OPcache tuned!"
}

# Ensure Nginx caches /assets/ at Cloudflare Edge (idempotent)
ensure_nginx_assets_cache() {
  local conf=""
  case "$OS" in
  ubuntu | debian) conf="/etc/nginx/sites-available/pterodactyl.conf" ;;
  rocky | almalinux) conf="/etc/nginx/conf.d/pterodactyl.conf" ;;
  esac

  [ -f "$conf" ] || return 0
  if grep -qE "location[[:space:]]+\^~[[:space:]]+/assets/" "$conf"; then
    if ! grep -q "immutable" "$conf"; then
      sed -i '/location \^~ \/assets\/ {/a\
        access_log off;\
        expires 30d;\
        add_header Cache-Control "public, max-age=2592000, immutable";' "$conf"
    fi
  else
    # shellcheck disable=SC2016
    sed -i '/    location ~ \\.php\$ {/i\
    location ^~ /assets/ {\n\
        location ~ /\\. { deny all; }\n\
        access_log off;\n\
        expires 30d;\n\
        add_header Cache-Control "public, max-age=2592000, immutable";\n\
        try_files $uri =404;\n\
    }\n' "$conf"
  fi

  nginx -t && systemctl reload nginx
  success "Nginx /assets/ edge caching ensured!"
}

setup_cloudflared_token() {
  local token="$1"
  local edge_ver="${2:-6}"
  local protocol="${3:-http2}"

  [ -n "$token" ] || {
    error "Cloudflare Tunnel token cannot be empty."
    return 1
  }

  # Remove existing service if present so reinstall/update succeeds cleanly
  if [ -f /etc/systemd/system/cloudflared.service ]; then
    systemctl stop cloudflared >/dev/null 2>&1 || true
    cloudflared service uninstall >/dev/null 2>&1 || true
  fi

  output "Installing cloudflared systemd service with tunnel token (protocol: $protocol)..."
  # On IPv6-only VPS, service install can fail during initial start before flags are added.
  cloudflared service install "$token" || true

  if [ ! -f /etc/systemd/system/cloudflared.service ]; then
    local cf_bin
    cf_bin=$(command -v cloudflared)
    cat >/etc/systemd/system/cloudflared.service <<EOF
[Unit]
Description=cloudflared
After=network-online.target
Wants=network-online.target

[Service]
TimeoutStartSec=0
Type=notify
ExecStart=${cf_bin} --no-autoupdate tunnel run --token ${token}
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
    chmod 600 /etc/systemd/system/cloudflared.service
  fi

  configure_cloudflared_service_flags "$edge_ver" "$protocol"
  systemctl enable cloudflared >/dev/null 2>&1 || true
  if systemctl restart cloudflared; then
    success "cloudflared tunnel service is running (protocol: $protocol, edge-ip-version: $edge_ver)!"
  else
    warning "cloudflared failed to start immediately. Check logs with: journalctl -u cloudflared -n 50 --no-pager"
  fi
}

ensure_cloudflared_login() {
  if [ -f /root/.cloudflared/cert.pem ]; then
    output "Found existing Cloudflare Tunnel certificate at /root/.cloudflared/cert.pem."
    return 0
  fi

  output "Opening Cloudflare Tunnel login flow..."
  output "Copy the URL below into your browser, authorize your domain, then return here."
  cloudflared tunnel login

  [ -f /root/.cloudflared/cert.pem ] || {
    error "Cloudflare login did not create /root/.cloudflared/cert.pem."
    return 1
  }
  success "Cloudflare Tunnel login completed!"
}

get_cloudflared_tunnel_id() {
  local name="$1"
  local edge_ver="${2:-auto}"
  local list_json

  if [ "$edge_ver" != "auto" ]; then
    list_json=$(cloudflared --edge-ip-version "$edge_ver" tunnel list -o json 2>/dev/null) || return 1
  else
    list_json=$(cloudflared tunnel list -o json 2>/dev/null) || return 1
  fi

  jq -r --arg name "$name" '.[] | select(.name == $name) | .id' <<<"$list_json" | head -n1
}

ensure_cloudflared_tunnel() {
  local name="$1"
  local edge_ver="${2:-auto}"
  local tid=""

  ensure_jq
  tid=$(get_cloudflared_tunnel_id "$name" "$edge_ver" || true)

  if [ -z "$tid" ]; then
    output "Creating Cloudflare Tunnel '$name'..."
    if [ "$edge_ver" != "auto" ]; then
      cloudflared --edge-ip-version "$edge_ver" tunnel create "$name"
    else
      cloudflared tunnel create "$name"
    fi
    tid=$(get_cloudflared_tunnel_id "$name" "$edge_ver" || true)
  else
    output "Reusing existing Cloudflare Tunnel '$name' ($tid)."
  fi

  [ -n "$tid" ] || {
    error "Could not determine tunnel ID for '$name'."
    return 1
  }

  CF_TUNNEL_ID="$tid"
  export CF_TUNNEL_ID
}

# Safely add or replace a hostname ingress rule in /etc/cloudflared/config.yml
# preserving all existing hostnames (e.g., Panel rule stays intact when adding Wings).
upsert_cloudflared_ingress() {
  local tunnel_id="$1"
  local hostname="$2"
  local service_url="$3"
  local config_file="/etc/cloudflared/config.yml"
  local creds_file="/root/.cloudflared/${tunnel_id}.json"

  mkdir -p /etc/cloudflared

  if [ ! -f "$config_file" ]; then
    cat >"$config_file" <<EOF
tunnel: ${tunnel_id}
credentials-file: ${creds_file}

ingress:
  - hostname: ${hostname}
    service: ${service_url}
  - service: http_status:404
EOF
    chmod 600 "$config_file"
    return 0
  fi

  # Update tunnel and credentials-file if missing or different
  local tmp_file
  tmp_file=$(mktemp)

  awk -v host="$hostname" -v svc="$service_url" -v tid="$tunnel_id" -v creds="$creds_file" '
    BEGIN {
      in_ingress = 0
      skip_entry = 0
      wrote_entry = 0
      saw_tunnel = 0
      saw_creds = 0
      saw_ingress = 0
      re_host = host
      gsub(/[.[\]^$()*+?{}|\\]/, "\\\\&", re_host)
    }
    /^tunnel:/ {
      print "tunnel: " tid
      saw_tunnel = 1
      next
    }
    /^credentials-file:/ {
      print "credentials-file: " creds
      saw_creds = 1
      next
    }
    /^ingress:/ {
      if (!saw_tunnel) { print "tunnel: " tid; saw_tunnel = 1 }
      if (!saw_creds) { print "credentials-file: " creds; saw_creds = 1 }
      print "ingress:"
      in_ingress = 1
      saw_ingress = 1
      next
    }
    in_ingress == 1 {
      # Skip existing block for the same hostname
      if ($0 ~ "^[[:space:]]*-[[:space:]]*hostname:[[:space:]]*" re_host "[[:space:]]*$") {
        skip_entry = 1
        next
      }
      if (skip_entry == 1) {
        if ($0 ~ "^[[:space:]]*-[[:space:]]") {
          skip_entry = 0
        } else {
          next
        }
      }
      # Insert/replace our rule just before the catch-all rule
      if ($0 ~ "^[[:space:]]*-[[:space:]]*service:[[:space:]]*http_status:404") {
        if (!wrote_entry) {
          print "  - hostname: " host
          print "    service: " svc
          wrote_entry = 1
        }
        print $0
        next
      }
      print $0
      next
    }
    { print $0 }
    END {
      if (!saw_tunnel) print "tunnel: " tid
      if (!saw_creds) print "credentials-file: " creds
      if (!saw_ingress) {
        print ""
        print "ingress:"
        print "  - hostname: " host
        print "    service: " svc
        print "  - service: http_status:404"
      } else if (!wrote_entry) {
        print "  - hostname: " host
        print "    service: " svc
        print "  - service: http_status:404"
      }
    }
  ' "$config_file" >"$tmp_file"

  mv "$tmp_file" "$config_file"
  chmod 600 "$config_file"
}

setup_cloudflared_local() {
  local tunnel_name="$1"
  local hostname="$2"
  local service_url="$3"
  local edge_ver="${4:-6}"
  local protocol="${5:-http2}"

  ensure_cloudflared_login
  ensure_cloudflared_tunnel "$tunnel_name" "$edge_ver"

  if [ ! -f "/root/.cloudflared/${CF_TUNNEL_ID}.json" ]; then
    error "Credentials file /root/.cloudflared/${CF_TUNNEL_ID}.json not found! If this tunnel was created in the Dashboard, use 'token' mode instead."
    return 1
  fi

  output "Routing DNS ${hostname} -> tunnel ${tunnel_name} (${CF_TUNNEL_ID})..."
  if [ "$edge_ver" != "auto" ]; then
    cloudflared --edge-ip-version "$edge_ver" tunnel route dns --overwrite-dns "$CF_TUNNEL_ID" "$hostname" ||
      warning "Failed to automatically create DNS record for ${hostname}. Create a CNAME pointing to ${CF_TUNNEL_ID}.cfargotunnel.com manually."
  else
    cloudflared tunnel route dns --overwrite-dns "$CF_TUNNEL_ID" "$hostname" ||
      warning "Failed to automatically create DNS record for ${hostname}. Create a CNAME pointing to ${CF_TUNNEL_ID}.cfargotunnel.com manually."
  fi

  upsert_cloudflared_ingress "$CF_TUNNEL_ID" "$hostname" "$service_url"

  local cf_bin
  cf_bin=$(command -v cloudflared)
  cat >/etc/systemd/system/cloudflared.service <<EOF
[Unit]
Description=cloudflared
After=network-online.target
Wants=network-online.target

[Service]
TimeoutStartSec=0
Type=notify
ExecStart=${cf_bin} --no-autoupdate --config /etc/cloudflared/config.yml tunnel run
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  configure_cloudflared_service_flags "$edge_ver" "$protocol"
  systemctl enable cloudflared >/dev/null 2>&1 || true
  if systemctl restart cloudflared; then
    success "cloudflared configured for ${hostname} -> ${service_url} (protocol: $protocol, edge-ip-version: $edge_ver)!"
  else
    warning "cloudflared failed to start immediately. Check logs with: journalctl -u cloudflared -n 50 --no-pager"
  fi
}

# Install a helper script so after the user deploys /etc/pterodactyl/config.yml from the Panel,
# one command configures Wings to run cleanly behind Cloudflare Tunnel (no SSL on localhost).
install_wings_cf_helper() {
  local local_port="${1:-8080}"
  cat >/usr/local/bin/ptero-wings-cf <<EOF
#!/bin/bash
set -e

CONFIG_FILE="/etc/pterodactyl/config.yml"
LOCAL_PORT="\${1:-${local_port}}"

if [ ! -f "\$CONFIG_FILE" ]; then
  echo "* ERROR: \$CONFIG_FILE not found!"
  echo "* First paste your node config from the Panel or run the auto-deploy command."
  exit 1
fi

if ! [[ "\$LOCAL_PORT" =~ ^[0-9]+\$ ]] || (( 10#\$LOCAL_PORT < 1 || 10#\$LOCAL_PORT > 65535 )); then
  echo "* ERROR: Invalid port '\$LOCAL_PORT'."
  exit 1
fi

cp "\$CONFIG_FILE" "\${CONFIG_FILE}.bak.\$(date +%Y%m%d%H%M%S)"

# Update api.host -> 127.0.0.1, api.port -> LOCAL_PORT, api.ssl.enabled -> false
# Leave all other sections untouched.
awk -v port="\$LOCAL_PORT" '
  BEGIN { in_api = 0; in_ssl = 0; in_trusted = 0 }
  /^[^[:space:]#]/ {
    in_api = (\$0 ~ /^api:[[:space:]]*\$/)
    in_ssl = 0
    in_trusted = 0
    print \$0
    next
  }
  in_api == 1 {
    if (\$0 ~ /^  ssl:[[:space:]]*\$/) {
      in_ssl = 1
      in_trusted = 0
      print \$0
      next
    }
    if (\$0 ~ /^  trusted_proxies:/) {
      in_trusted = 1
      in_ssl = 0
      print "  trusted_proxies:"
      print "    - 127.0.0.1"
      print "    - \"::1\""
      next
    }
    if (in_trusted == 1) {
      if (\$0 ~ /^    -/) next
      in_trusted = 0
    }
    if (in_ssl == 1) {
      if (\$0 ~ /^    enabled:/) {
        print "    enabled: false"
        next
      }
      if (\$0 ~ /^  [a-zA-Z_]/) {
        in_ssl = 0
      } else {
        print \$0
        next
      }
    }
    if (\$0 ~ /^  host:/) {
      print "  host: 127.0.0.1"
      next
    }
    if (\$0 ~ /^  port:/) {
      print "  port: " port
      next
    }
  }
  { print \$0 }
' "\$CONFIG_FILE" >"\${CONFIG_FILE}.tmp"

mv "\${CONFIG_FILE}.tmp" "\$CONFIG_FILE"
chmod 600 "\$CONFIG_FILE"

echo "* Updated \$CONFIG_FILE for Cloudflare Tunnel:"
echo "  - api.host: 127.0.0.1"
echo "  - api.port: \$LOCAL_PORT"
echo "  - api.ssl.enabled: false"
echo "  - api.trusted_proxies: [127.0.0.1, ::1]"
echo "* Restarting wings..."
systemctl restart wings || echo "* Note: Start wings manually with 'sudo wings' to verify first."
echo "* Done!"
EOF
  chmod 755 /usr/local/bin/ptero-wings-cf
}
