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
export TMPDIR="${RUNTIME_DIR}/tmp"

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
        "${base_dir}/extract" \
        "${base_dir}/tmp"
    chown -R genular:www-data "${base_dir}"
    chmod 2770 \
        "${base_dir}" \
        "${base_dir}/downloads" \
        "${base_dir}/plots_cache" \
        "${base_dir}/php_cache" \
        "${base_dir}/php_sessions" \
        "${base_dir}/uploads" \
        "${base_dir}/locks" \
        "${base_dir}/extract" \
        "${base_dir}/tmp"
}

ensure_runtime_tree "$RUNTIME_DIR"
if [ "$RUNTIME_DIR" != "/mnt/runtime" ]; then
    ensure_runtime_tree "/mnt/runtime"
fi

# Atomically publish startup phase milestones for GET /backend/system/ready (0640 genular:www-data)
write_startup_state() {
    local stage="$1"
    local storage_done="$2"
    local config_done="$3"
    local migrations_done="$4"
    local ready="$5"
    local now_iso target_dir tmp_file
    now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "")"
    for target_dir in "$RUNTIME_DIR" "/mnt/runtime"; do
        [ -n "$target_dir" ] || continue
        [ -d "$target_dir" ] || continue
        tmp_file="$(mktemp "${target_dir}/.startup_state.XXXXXX" 2>/dev/null)" || continue
        printf '{"stage":"%s","storage_done":%s,"config_done":%s,"migrations_done":%s,"ready":%s,"updated_at":"%s"}\n' \
            "$stage" "$storage_done" "$config_done" "$migrations_done" "$ready" "$now_iso" > "$tmp_file"
        chown genular:www-data "$tmp_file" 2>/dev/null || true
        chmod 0640 "$tmp_file" 2>/dev/null || true
        mv -f "$tmp_file" "${target_dir}/startup_state.json" 2>/dev/null || rm -f "$tmp_file"
        if [ "$RUNTIME_DIR" = "/mnt/runtime" ]; then
            break
        fi
    done
}

# Reset any stale readiness marker carried over on a persistent runtime volume before starting services
write_startup_state "starting" false false false false

# Temporary HTTP 503 waiting page served on the frontend port strictly while Webpack rebuilds for custom URLs
BOOT_PAGE_PID=""
BOOT_PAGE_DIR="/tmp/pandora_boot_wait"

parse_url_port() {
    local url="$1"
    local default_port="$2"
    local parsed
    parsed="$(printf '%s' "$url" | sed -nE 's|^https?://[^/:]+:([0-9]+)(/.*)?$|\1|p')"
    if [ -n "$parsed" ] && [ "$parsed" -ge 1 ] && [ "$parsed" -le 65535 ] 2>/dev/null; then
        printf '%s' "$parsed"
    else
        printf '%s' "$default_port"
    fi
}

stop_boot_page() {
    local i
    if [ -n "$BOOT_PAGE_PID" ]; then
        if kill -0 "$BOOT_PAGE_PID" 2>/dev/null; then
            kill "$BOOT_PAGE_PID" 2>/dev/null || true
            for i in $(seq 1 20); do
                if ! kill -0 "$BOOT_PAGE_PID" 2>/dev/null; then
                    break
                fi
                sleep 0.1
            done
            if kill -0 "$BOOT_PAGE_PID" 2>/dev/null; then
                kill -9 "$BOOT_PAGE_PID" 2>/dev/null || true
            fi
        fi
        wait "$BOOT_PAGE_PID" 2>/dev/null || true
        BOOT_PAGE_PID=""
    fi
    rm -rf "$BOOT_PAGE_DIR" 2>/dev/null || true
}

start_boot_page() {
    local frontend_url="$1"
    local boot_port
    boot_port="$(parse_url_port "$frontend_url" 3010)"
    rm -rf "$BOOT_PAGE_DIR" 2>/dev/null || true
    mkdir -p "$BOOT_PAGE_DIR" 2>/dev/null || return 0
    cat > "${BOOT_PAGE_DIR}/index.html" <<'__BOOT_HTML__'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="5">
<title>Starting PANDORA...</title>
<style>
  * { box-sizing: border-box; }
  html {
    margin: 0;
    min-height: 100%;
    background: radial-gradient(circle at 50% 0%, #111827 0%, #000000 65%);
    background-color: #000000;
  }
  body {
    margin: 0;
    width: 100%;
    min-height: 100vh;
    min-height: 100dvh;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Oxygen, Ubuntu, Cantarell, sans-serif;
    background: transparent;
    color: #0f172a;
    display: flex;
    align-items: center;
    justify-content: center;
    padding: 24px 16px;
  }
  .wrap { width: 100%; max-width: 440px; text-align: center; }
  .logo {
    margin: 0;
    font-size: 42px;
    font-weight: 800;
    letter-spacing: 0.12em;
    color: #ffffff;
  }
  .tagline {
    margin: 6px 0 22px;
    font-size: 13px;
    color: rgba(226, 232, 240, 0.85);
  }
  .card {
    background: #ffffff;
    border-radius: 12px;
    border: 1px solid rgba(226, 232, 240, 0.9);
    padding: 28px 24px 24px;
    box-shadow: 0 18px 44px rgba(0, 0, 0, 0.45);
    text-align: center;
  }
  .spinner {
    width: 38px;
    height: 38px;
    margin: 0 auto 14px;
    border-radius: 50%;
    border: 3px solid #dbeafe;
    border-top-color: #2563eb;
    animation: spin 0.9s linear infinite;
  }
  h2 {
    margin: 0 0 8px;
    font-size: 18px;
    font-weight: 700;
    color: #0f172a;
  }
  p {
    margin: 0 0 18px;
    font-size: 13.5px;
    line-height: 1.5;
    color: #475569;
  }
  .footer {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    padding-top: 14px;
    border-top: 1px solid #e2e8f0;
    font-size: 12px;
    color: #64748b;
  }
  .btn {
    display: inline-block;
    padding: 6px 12px;
    border-radius: 6px;
    border: 1px solid #cbd5e1;
    background: #f8fafc;
    color: #1e293b;
    font-size: 12px;
    font-weight: 600;
    text-decoration: none;
    white-space: nowrap;
  }
  .btn:hover { background: #f1f5f9; border-color: #94a3b8; }
  @keyframes spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) {
    .spinner { animation: none; border-color: #2563eb; }
  }
</style>
</head>
<body>
  <main class="wrap" role="status" aria-live="polite">
    <h1 class="logo">PANDORA</h1>
    <div class="tagline">Interactive Biomedical Data Analysis &amp; Machine Learning</div>
    <section class="card">
      <div class="spinner" aria-hidden="true"></div>
      <h2>Preparing web interface&hellip;</h2>
      <p>Configuring PANDORA for your custom URL. This happens only on the first launch (typically 1&ndash;2 minutes) and will reload automatically.</p>
      <div class="footer">
        <span>Checking again every 5 seconds</span>
        <a class="btn" href="">Refresh now</a>
      </div>
    </section>
  </main>
</body>
</html>
__BOOT_HTML__
    cat > "${BOOT_PAGE_DIR}/router.php" <<'__BOOT_PHP__'
<?php
$path = (string) parse_url((string) ($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH);
header('Cache-Control: no-store, no-cache, must-revalidate');
header('Pragma: no-cache');
header('X-Content-Type-Options: nosniff');
header('X-Frame-Options: DENY');
header('Referrer-Policy: strict-origin-when-cross-origin');
if ($path === '/favicon.ico') {
    http_response_code(204);
    exit;
}
http_response_code(503);
header('Retry-After: 5');
header('Content-Type: text/html; charset=utf-8');
if (strtoupper((string) ($_SERVER['REQUEST_METHOD'] ?? 'GET')) !== 'HEAD') {
    readfile(__DIR__ . '/index.html');
}
__BOOT_PHP__
    if [ -x /usr/bin/php8.2 ]; then
        /usr/bin/php8.2 -S "0.0.0.0:${boot_port}" "${BOOT_PAGE_DIR}/router.php" >/dev/null 2>&1 &
        BOOT_PAGE_PID=$!
        trap stop_boot_page EXIT INT TERM
        echo "Serving temporary startup page on port ${boot_port} during custom URL webpack build..."
    fi
}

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
        set -a
        # shellcheck disable=SC1091
        . /etc/pandora-pool.env
        set +a
    fi
fi

# Remove any legacy phpinfo probe, stray Rplots.pdf, or stray public download archives on startup
rm -f /var/www/html/genular-info.php "${BACKEND_DIR}/Rplots.pdf"
rm -f "${BACKEND_DIR}/server/backend/public/downloads/"*.tar.gz

# Atomically write compiled/web/runtime-config.js so custom SERVER_*_URL overrides apply immediately without rebuilding Webpack
write_runtime_frontend_config() {
    local web_dir="${FRONTEND_DIR}/compiled/web"
    local target_file="${web_dir}/runtime-config.js"
    local tmp_file
    [ -d "$web_dir" ] || return 0
    tmp_file="$(mktemp "${web_dir}/.runtime-config.XXXXXX" 2>/dev/null)" || return 0
    if [ -x /usr/bin/php8.2 ] && /usr/bin/php8.2 -r '
        $entries = [
            "frontend" => $argv[1] ?? "",
            "backend" => $argv[2] ?? "",
            "homepage" => $argv[3] ?? "",
        ];
        $server = [];
        foreach ($entries as $key => $raw) {
            $val = trim((string) $raw);
            if ($val === "") {
                continue;
            }
            if (preg_match("#\Ahttps?://[^\s<>\"\x27]+\z#i", $val) || (strpos($val, "/") === 0 && strpos($val, "//") !== 0 && !preg_match("/[\s<>\"\x27]/", $val))) {
                $server[$key] = ($val === "/") ? "/" : rtrim($val, "/");
            }
        }
        $payload = empty($server) ? new \stdClass() : ["server" => $server];
        $json = json_encode(
            $payload,
            JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT | JSON_UNESCAPED_SLASHES
        );
        if (!is_string($json)) {
            exit(1);
        }
        echo "window.__PANDORA_RUNTIME_CONFIG__ = " . $json . ";\n";
    ' "${SERVER_FRONTEND_URL:-}" "${SERVER_BACKEND_URL:-}" "${SERVER_HOMEPAGE_URL:-}" > "$tmp_file"; then
        chown genular:www-data "$tmp_file" 2>/dev/null || true
        chmod 0644 "$tmp_file" 2>/dev/null || true
        mv -f "$tmp_file" "$target_file" 2>/dev/null || rm -f "$tmp_file"
        rm -f "${target_file}.gz" 2>/dev/null || true
    else
        rm -f "$tmp_file" 2>/dev/null || true
    fi
}

# Inject custom SERVER_*_URL values via runtime-config.js whenever the baked bundle supports it;
# only run yarn webpack:web:prod if the bundle is missing, predates runtime-config.js, or PANDORA_FORCE_FRONTEND_REBUILD=true.
BUILD_URLS_STAMP="${FRONTEND_DIR}/compiled/web/.pandora_build_urls"
FRONTEND_INDEX="${FRONTEND_DIR}/compiled/web/index.html"
FORCE_REBUILD="${PANDORA_FORCE_FRONTEND_REBUILD:-false}"
NEED_WEBPACK_REBUILD=0
if [ ! -f "$FRONTEND_INDEX" ]; then
    NEED_WEBPACK_REBUILD=1
elif [ "$FORCE_REBUILD" = "true" ] || [ "$FORCE_REBUILD" = "1" ]; then
    NEED_WEBPACK_REBUILD=1
elif [ -n "$SERVER_FRONTEND_URL" ] && [ -n "$SERVER_BACKEND_URL" ] && [ -n "$SERVER_HOMEPAGE_URL" ]; then
    DESIRED_BUILD_URLS="${SERVER_FRONTEND_URL}|${SERVER_BACKEND_URL}|${SERVER_HOMEPAGE_URL}"
    CURRENT_BUILD_URLS=""
    if [ -f "$BUILD_URLS_STAMP" ]; then
        CURRENT_BUILD_URLS="$(head -n 1 "$BUILD_URLS_STAMP" | tr -d '\r\n')"
    fi
    if [ "$CURRENT_BUILD_URLS" != "$DESIRED_BUILD_URLS" ] && ! grep -q 'runtime-config\.js' "$FRONTEND_INDEX" 2>/dev/null; then
        NEED_WEBPACK_REBUILD=1
    fi
fi

if [ "$NEED_WEBPACK_REBUILD" -eq 1 ]; then
    BUILD_FRONTEND_URL="${SERVER_FRONTEND_URL:-http://localhost:3010}"
    BUILD_BACKEND_URL="${SERVER_BACKEND_URL:-http://localhost:3011}"
    BUILD_HOMEPAGE_URL="${SERVER_HOMEPAGE_URL:-http://localhost:3010}"
    echo "Running yarn webpack:web:prod to build frontend bundle..."
    write_startup_state "frontend_build" false false false false
    start_boot_page "$BUILD_FRONTEND_URL"

    cd "$FRONTEND_DIR" || exit 1
    if yarn run webpack:web:prod \
        --isDemoServer=false \
        --server_frontend="$BUILD_FRONTEND_URL" \
        --server_backend="$BUILD_BACKEND_URL" \
        --server_homepage="$BUILD_HOMEPAGE_URL"; then
        mkdir -p "${FRONTEND_DIR}/compiled/web"
        printf '%s|%s|%s\n' "$BUILD_FRONTEND_URL" "$BUILD_BACKEND_URL" "$BUILD_HOMEPAGE_URL" > "$BUILD_URLS_STAMP"
        write_runtime_frontend_config
        chown -hR genular:www-data "/var/www/genular"
        stop_boot_page
    else
        stop_boot_page
        echo "ERROR: yarn webpack:web:prod failed." >&2
        exit 1
    fi
else
    write_runtime_frontend_config
    echo "Applied frontend SERVER_*_URL via runtime-config.js (skipping yarn webpack rebuild)."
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
    write_startup_state "config" false false false false
    cd "${BACKEND_DIR}/server/backend/" || exit 1
    MERGED_POST_CFG="$(mktemp /tmp/pandora_post_install.XXXXXX.json 2>/dev/null || echo "")"
    if [ -n "$MERGED_POST_CFG" ] && /usr/bin/php8.2 -r '
        $baseFile = $argv[1];
        $dataDir = rtrim((string) $argv[2], "/");
        $outFile = $argv[3];
        $cfg = [];
        if ($baseFile !== "" && is_readable($baseFile)) {
            $decoded = json_decode((string) file_get_contents($baseFile), true);
            if (is_array($decoded)) {
                $cfg = $decoded;
            }
        }
        if ($dataDir !== "") {
            $cfg["default"]["storage"]["local"]["data_path"] = $dataDir;
        }
        file_put_contents($outFile, json_encode($cfg, JSON_UNESCAPED_SLASHES));
    ' "/tmp/configuration.json" "$DATA_DIR" "$MERGED_POST_CFG" 2>/dev/null; then
        chmod 0600 "$MERGED_POST_CFG" 2>/dev/null || true
        echo "Running composer post-install (data_path=${DATA_DIR})..."
        COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /usr/bin/php8.2 /usr/local/bin/composer post-install "$MERGED_POST_CFG"
        rm -f "$MERGED_POST_CFG"
    else
        rm -f "$MERGED_POST_CFG" 2>/dev/null || true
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

# Ensure any temporary build-time listener is released before Nginx starts under supervisord
stop_boot_page
trap - EXIT INT TERM
write_startup_state "storage" false false false false

# Start Supervisor
exec /usr/bin/supervisord -n -c /etc/supervisor/conf.d/supervisord.conf
