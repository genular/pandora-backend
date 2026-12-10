#!/bin/bash

BACKEND_DIR="/var/www/genular/pandora-backend"
FRONTEND_DIR="/var/www/genular/pandora"
CONFIG_FILE="${BACKEND_DIR}/config.yml"
ENV_RUNTIME_OVERRIDE="${PANDORA_RUNTIME_PATH:-}"

# Resolve data and private runtime directories (sibling /mnt/runtime, or /mnt/usrdata/runtime when mounted)
if mountpoint -q /mnt/usrdata; then
    DATA_DIR="/mnt/usrdata"
    RUNTIME_DIR="${ENV_RUNTIME_OVERRIDE:-/mnt/usrdata/runtime}"
else
    DATA_DIR="/mnt/data"
    RUNTIME_DIR="${ENV_RUNTIME_OVERRIDE:-/mnt/runtime}"
fi
export PANDORA_RUNTIME_PATH="$RUNTIME_DIR"

ensure_runtime_tree() {
    local base_dir="$1"
    mkdir -p \
        "${base_dir}" \
        "${base_dir}/downloads" \
        "${base_dir}/plots_cache" \
        "${base_dir}/php_cache" \
        "${base_dir}/php_sessions" \
        "${base_dir}/uploads" \
        "${base_dir}/locks" \
        "${base_dir}/extract"
    chown -R genular:www-data "${base_dir}"
    chmod 2770 \
        "${base_dir}" \
        "${base_dir}/downloads" \
        "${base_dir}/plots_cache" \
        "${base_dir}/php_cache" \
        "${base_dir}/php_sessions" \
        "${base_dir}/uploads" \
        "${base_dir}/locks" \
        "${base_dir}/extract"
}

ensure_runtime_tree "$RUNTIME_DIR"
if [ "$RUNTIME_DIR" != "/mnt/runtime" ]; then
    ensure_runtime_tree "/mnt/runtime"
fi

# Ensure PHP session directory and hardened PHP-FPM defaults (also covers older base images)
mkdir -p /var/lib/php/sessions
chown -hR root:www-data /var/lib/php
chmod 0755 /var/lib/php
chmod 1733 /var/lib/php/sessions

if [ -d /etc/php/8.2/fpm ] && [ ! -f /etc/php/8.2/fpm/conf.d/99-pandora.ini ]; then
    mkdir -p /etc/php/8.2/fpm/conf.d
    cat > /etc/php/8.2/fpm/conf.d/99-pandora.ini <<'__PHP_INI__'
; PANDORA hardened PHP-FPM defaults
display_errors = Off
display_startup_errors = Off
expose_php = Off
cgi.fix_pathinfo = 0
post_max_size = 128M
upload_max_filesize = 128M
session.cookie_httponly = 1
session.cookie_samesite = Lax
session.use_strict_mode = 1
session.save_path = "/var/lib/php/sessions"
; Enable session.cookie_secure = 1 when serving strictly over HTTPS/TLS
; (left disabled by default because standalone Docker listens on http://localhost:3010)
; session.cookie_secure = 1
__PHP_INI__
    chmod 0644 /etc/php/8.2/fpm/conf.d/99-pandora.ini
fi

# Keep MariaDB bound strictly to loopback
if [ -f /etc/mysql/mariadb.conf.d/50-server.cnf ]; then
    sed -i 's/^[[:space:]]*skip-bind-address/# skip-bind-address/' /etc/mysql/mariadb.conf.d/50-server.cnf
    if grep -qE '^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=' /etc/mysql/mariadb.conf.d/50-server.cnf; then
        sed -i -E 's/^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=.*/bind-address\t\t= 127.0.0.1/' /etc/mysql/mariadb.conf.d/50-server.cnf
    else
        sed -i '/^\[mysqld\]/a bind-address\t\t= 127.0.0.1' /etc/mysql/mariadb.conf.d/50-server.cnf
    fi
fi

# Sync hardened & tuned global Nginx config if inherited base image lacks PANDORA_NGINX_TUNED_V2
HARDENED_NGINX_CONF="${BACKEND_DIR}/documentation/docker_images/base_image/configs/etc/nginx/nginx.conf"
if [ -f "$HARDENED_NGINX_CONF" ] && [ -f /etc/nginx/nginx.conf ] && ! grep -q '# PANDORA_NGINX_TUNED_V2' /etc/nginx/nginx.conf; then
    cp "$HARDENED_NGINX_CONF" /etc/nginx/nginx.conf
    chown root:root /etc/nginx/nginx.conf
    chmod 0644 /etc/nginx/nginx.conf
fi

# Apply cgroup-aware worker pool and Nginx/PHP-FPM/MariaDB/cron sizing
POOL_SCRIPT="/usr/local/bin/configure_runtime_pool.sh"
if [ ! -x "$POOL_SCRIPT" ] && [ -f "${BACKEND_DIR}/documentation/docker_images/configure_runtime_pool.sh" ]; then
    POOL_SCRIPT="${BACKEND_DIR}/documentation/docker_images/configure_runtime_pool.sh"
fi
if [ -f "$POOL_SCRIPT" ]; then
    PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /bin/bash "$POOL_SCRIPT"
    if [ -r /etc/pandora-pool.env ]; then
        RESOLVED_POOL_TZ="$(/bin/bash -c '. /etc/pandora-pool.env && printf "%s" "${TZ:-}"' 2>/dev/null || true)"
        if [ -n "$RESOLVED_POOL_TZ" ]; then
            export TZ="$RESOLVED_POOL_TZ"
        fi
    fi
fi

# Remove any legacy phpinfo probe or stray public download archives on startup
rm -f /var/www/html/genular-info.php
rm -f "${BACKEND_DIR}/server/backend/public/downloads/"*.tar.gz

# Rebuild frontend bundle only when specified SERVER_*_URL values differ from the baked stamp
BUILD_URLS_STAMP="${FRONTEND_DIR}/compiled/web/.pandora_build_urls"
if [ -n "$SERVER_FRONTEND_URL" ] && [ -n "$SERVER_BACKEND_URL" ] && [ -n "$SERVER_HOMEPAGE_URL" ]; then
    DESIRED_BUILD_URLS="${SERVER_FRONTEND_URL}|${SERVER_BACKEND_URL}|${SERVER_HOMEPAGE_URL}"
    CURRENT_BUILD_URLS=""
    if [ -f "$BUILD_URLS_STAMP" ]; then
        CURRENT_BUILD_URLS="$(head -n 1 "$BUILD_URLS_STAMP" | tr -d '\r\n')"
    fi
    if [ "$CURRENT_BUILD_URLS" = "$DESIRED_BUILD_URLS" ] && [ -f "${FRONTEND_DIR}/compiled/web/index.html" ]; then
        echo "Frontend build URLs unchanged. Skipping yarn webpack rebuild."
    else
        echo "Running yarn with specified environment variables..."

        cd "$FRONTEND_DIR" || exit 1
        if yarn run webpack:web:prod \
            --isDemoServer=false \
            --server_frontend="$SERVER_FRONTEND_URL" \
            --server_backend="$SERVER_BACKEND_URL" \
            --server_homepage="$SERVER_HOMEPAGE_URL"; then
            mkdir -p "${FRONTEND_DIR}/compiled/web"
            printf '%s\n' "$DESIRED_BUILD_URLS" > "$BUILD_URLS_STAMP"
            chown -hR genular:www-data "/var/www/genular"
        else
            echo "ERROR: yarn webpack:web:prod failed." >&2
            exit 1
        fi
    fi
else
    echo "Environment variables for yarn not specified. Skipping yarn run."
fi

# Ensure config.yml exists and contains generated non-placeholder salt, secret, app_key, and runtime_path
NEEDS_CONFIG_INIT=0
if [ ! -f "$CONFIG_FILE" ] && [ -f "${BACKEND_DIR}/config.example.yml" ]; then
    cp "${BACKEND_DIR}/config.example.yml" "$CONFIG_FILE"
    chown genular:www-data "$CONFIG_FILE"
    chmod 0640 "$CONFIG_FILE"
    NEEDS_CONFIG_INIT=1
fi

if [ -f "$CONFIG_FILE" ]; then
    if ! /usr/bin/php8.2 -r '
        $configFile = $argv[1];
        $autoload = $argv[2];
        if (!is_readable($configFile) || !is_readable($autoload)) {
            exit(1);
        }
        require $autoload;
        try {
            $cfg = (new \Noodlehaus\Config($configFile))->all();
        } catch (\Throwable $e) {
            exit(1);
        }
        $def = $cfg["default"] ?? [];
        $requiredSecrets = [
            $def["salt"] ?? "",
            $def["secret"] ?? "",
            $def["security"]["app_key"] ?? "",
        ];
        foreach ($requiredSecrets as $val) {
            if (!is_string($val)) {
                exit(1);
            }
            $trimmed = trim($val);
            if ($trimmed === "" || stripos($trimmed, "PLACEHOLDER") === 0 || strtoupper($trimmed) === "SECRET_PLACEHOLDER") {
                exit(1);
            }
        }
        $rp = $def["storage"]["runtime_path"] ?? "";
        if (!is_string($rp) || trim($rp) === "") {
            exit(1);
        }
        exit(0);
    ' "$CONFIG_FILE" "${BACKEND_DIR}/server/backend/vendor/autoload.php" >/dev/null 2>&1; then
        NEEDS_CONFIG_INIT=1
    fi
fi

# Run composer post-install when initializing/repairing config.yml or when URL/security overrides are provided
SHOULD_RUN_POST_INSTALL=0
if [ "$NEEDS_CONFIG_INIT" -eq 1 ] \
    || { [ -n "$SERVER_FRONTEND_URL" ] && [ -n "$SERVER_BACKEND_URL" ] && [ -n "$SERVER_HOMEPAGE_URL" ]; } \
    || [ -n "$PANDORA_APP_KEY" ] \
    || [ -n "$PANDORA_TRUSTED_PROXIES" ] \
    || [ -n "$PANDORA_TRUST_CLOUDFLARE_HEADERS" ] \
    || [ -n "$ENV_RUNTIME_OVERRIDE" ] \
    || { [ -f /etc/nginx/sites-available/genular.conf ] && ! grep -q '# PANDORA_HARDENED_VHOST_V2' /etc/nginx/sites-available/genular.conf; } \
    || { [ -f /etc/nginx/sites-available/default ] && ! grep -q '# PANDORA_HARDENED_VHOST_V2' /etc/nginx/sites-available/default; }; then
    SHOULD_RUN_POST_INSTALL=1
fi

if [ "$SHOULD_RUN_POST_INSTALL" -eq 1 ]; then
    cd "${BACKEND_DIR}/server/backend/" || exit 1
    if [ -f /tmp/configuration.json ]; then
        echo "Running composer post-install with configuration.json..."
        COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /usr/bin/php8.2 /usr/local/bin/composer post-install /tmp/configuration.json
    else
        echo "Running composer post-install with defaults..."
        COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /usr/bin/php8.2 /usr/local/bin/composer post-install '{}'
    fi
fi

# Enforce strict permissions on configuration and Nginx site files
if [ -f "$CONFIG_FILE" ]; then
    chown genular:www-data "$CONFIG_FILE"
    chmod 0640 "$CONFIG_FILE"
fi
for site_conf in /etc/nginx/sites-available/genular.conf /etc/nginx/sites-available/default; do
    if [ -f "$site_conf" ]; then
        chown root:www-data "$site_conf"
        chmod 0640 "$site_conf"
    fi
done

# Start Supervisor
exec /usr/bin/supervisord -n -c /etc/supervisor/conf.d/supervisord.conf
