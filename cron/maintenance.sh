#!/bin/bash

LOG_FILE="/var/log/pandora-cron.log"
MAX_SIZE=$((100 * 1024 * 1024))  # 100 MB in bytes

# Check if log file exists and truncate if necessary
if [ -f "$LOG_FILE" ]; then
    log_size=$(wc -c < "$LOG_FILE")  # Get the current file size in bytes

    if [ "$log_size" -gt "$MAX_SIZE" ]; then
        cp /dev/null "$LOG_FILE" 2>/dev/null
        echo "===> MAINTENANCE $(date) - Truncating $LOG_FILE because it exceeded $MAX_SIZE bytes"
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR_BACKEND="$(cd "$SCRIPT_DIR/.." && pwd)"
if [ ! -d "$APP_DIR_BACKEND" ]; then
    APP_DIR_BACKEND="/var/www/genular/pandora-backend"
    if [ ! -d "$APP_DIR_BACKEND" ]; then
        APP_DIR_BACKEND="/mnt/genular/pandora-backend"
        echo "===> MAINTENANCE $(date) - Default backend directory not found. Using $APP_DIR_BACKEND instead."
    fi
fi

APP_DIR_FRONTEND="$(cd "$APP_DIR_BACKEND/.." && pwd)/pandora-frontend"
if [ ! -d "$APP_DIR_FRONTEND" ]; then
    APP_DIR_FRONTEND="/var/www/genular/pandora"
    if [ ! -d "$APP_DIR_FRONTEND" ]; then
        APP_DIR_FRONTEND="/mnt/genular/pandora"
        echo "===> MAINTENANCE $(date) - Default frontend directory not found. Using $APP_DIR_FRONTEND instead."
    fi
fi

# Remove hs_err files from backend directory if it exists
if [ -d "$APP_DIR_BACKEND" ]; then
    # Find files and count them
    file_count=$(find "$APP_DIR_BACKEND" -maxdepth 1 -name 'hs_err_pid*.log' | wc -l)

    # Only proceed if file count is greater than zero
    if [ "$file_count" -gt 0 ]; then
        # Delete the files
        find "$APP_DIR_BACKEND" -maxdepth 1 -name 'hs_err_pid*.log' -exec rm {} \;

        # Echo statement confirming deletion
        echo "===> MAINTENANCE $(date) - Removed $file_count Java error logs from backend directory"
    fi
fi

# Resolve private runtime directory (compatible with host and Docker installs)
resolve_runtime_dir() {
    if [ -n "${PANDORA_RUNTIME_PATH:-}" ]; then
        printf '%s' "${PANDORA_RUNTIME_PATH}"
        return 0
    fi
    local config_file="$APP_DIR_BACKEND/config.yml"
    local autoload_file="$APP_DIR_BACKEND/server/backend/vendor/autoload.php"
    local php_bin=""
    local resolved=""
    if command -v php8.2 >/dev/null 2>&1; then
        php_bin="php8.2"
    elif command -v php >/dev/null 2>&1; then
        php_bin="php"
    fi
    if [ -r "$config_file" ] && [ -r "$autoload_file" ] && [ -n "$php_bin" ]; then
        resolved=$("$php_bin" -r '
            require $argv[1];
            try {
                $cfg = (new \Noodlehaus\Config($argv[2]))->all();
                $storage = $cfg["default"]["storage"] ?? [];
                $rp = isset($storage["runtime_path"]) && is_string($storage["runtime_path"]) ? trim($storage["runtime_path"]) : "";
                if ($rp !== "" && stripos($rp, "PLACEHOLDER") !== 0) {
                    echo rtrim($rp, "/");
                    exit(0);
                }
                $dp = isset($storage["local"]["data_path"]) && is_string($storage["local"]["data_path"]) ? rtrim(trim($storage["local"]["data_path"]), "/") : "";
                if ($dp !== "" && stripos($dp, "PLACEHOLDER") !== 0) {
                    $parent = dirname($dp);
                    if ($parent !== "." && $parent !== "") {
                        echo ($parent === "/" ? "" : $parent) . "/runtime";
                    }
                }
            } catch (\Throwable $e) {
            }
        ' "$autoload_file" "$config_file" 2>/dev/null)
    elif [ -r "$config_file" ] && command -v python3 >/dev/null 2>&1; then
        resolved=$(python3 -c '
import os, sys
try:
    import yaml
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        cfg = yaml.safe_load(fh) or {}
    storage = (cfg.get("default") or {}).get("storage") or {}
    rp = storage.get("runtime_path")
    if isinstance(rp, str) and rp.strip() and not rp.strip().upper().startswith("PLACEHOLDER"):
        print(rp.strip().rstrip("/"), end="")
    else:
        dp = (storage.get("local") or {}).get("data_path")
        if isinstance(dp, str) and dp.strip() and not dp.strip().upper().startswith("PLACEHOLDER"):
            parent = os.path.dirname(dp.strip().rstrip("/"))
            if parent and parent != ".":
                print(("" if parent == "/" else parent) + "/runtime", end="")
except Exception:
    pass
' "$config_file" 2>/dev/null)
    fi
    if [ -n "$resolved" ]; then
        printf '%s' "$resolved"
        return 0
    fi
    if mountpoint -q /mnt/usrdata 2>/dev/null && [ -d /mnt/usrdata/runtime ]; then
        printf '%s' "/mnt/usrdata/runtime"
    elif [ -d /mnt/runtime ]; then
        printf '%s' "/mnt/runtime"
    elif [ -d "$APP_DIR_BACKEND/runtime" ]; then
        printf '%s' "$APP_DIR_BACKEND/runtime"
    fi
}

cleanup_expired_dir() {
    local target_dir="$1"
    local max_age_min="$2"
    if [ -d "$target_dir" ] && [ ! -L "$target_dir" ]; then
        local expired_count
        expired_count=$(find "$target_dir" -xdev -mindepth 1 -type f ! -name 'index.html' ! -name '.htaccess' -mmin "+${max_age_min}" | wc -l)
        if [ "$expired_count" -gt 0 ]; then
            find "$target_dir" -xdev -mindepth 1 -type f ! -name 'index.html' ! -name '.htaccess' -mmin "+${max_age_min}" -delete
            echo "===> MAINTENANCE $(date) - Removed $expired_count expired file(s) from $target_dir"
        fi
        find "$target_dir" -xdev -mindepth 1 -type d -empty -mmin "+${max_age_min}" -delete 2>/dev/null || true
    fi
}

RUNTIME_DIR="$(resolve_runtime_dir)"
RUNTIME_DIR="${RUNTIME_DIR%/}"
case "$RUNTIME_DIR" in
    ""|"/"|"/tmp"|"/var"|"/mnt"|"/home"|"/etc"|"/usr"|"/root")
        ;;
    /*)
        if [ -d "$RUNTIME_DIR" ] && [ ! -L "$RUNTIME_DIR" ]; then
            cleanup_expired_dir "$RUNTIME_DIR/downloads" 120
            cleanup_expired_dir "$RUNTIME_DIR/uploads" 1440
            cleanup_expired_dir "$RUNTIME_DIR/extract" 120
        fi
        ;;
esac

# Remove any stale archive files left in public/downloads
PUBLIC_DOWNLOADS_DIR="$APP_DIR_BACKEND/server/backend/public/downloads"
if [ -d "$PUBLIC_DOWNLOADS_DIR" ] && [ ! -L "$PUBLIC_DOWNLOADS_DIR" ]; then
    stale_archives=$(find "$PUBLIC_DOWNLOADS_DIR" -xdev -maxdepth 1 -type f -name '*.tar.gz' -mmin +120 | wc -l)
    if [ "$stale_archives" -gt 0 ]; then
        find "$PUBLIC_DOWNLOADS_DIR" -xdev -maxdepth 1 -type f -name '*.tar.gz' -mmin +120 -delete
        echo "===> MAINTENANCE $(date) - Removed $stale_archives stale archive(s) from $PUBLIC_DOWNLOADS_DIR"
    fi
fi


## # Update git repositories if UPDATE exists
## UPDATE_FILE="$APP_DIR_BACKEND/server/backend/public/assets/UPDATE"
## if [ -f "$UPDATE_FILE" ]; then
##     echo "===> MAINTENANCE $(date) - Update required, updating git repositories..."
## 
##     source $UPDATE_FILE
## 
##     if [ "$IS_DOCKER" = "true" ]; then
##         echo "===> MAINTENANCE $(date) - Update Docker image START"
##         # Update Frontend repository
##         if cd "$APP_DIR_FRONTEND"; then
##             echo "===> MAINTENANCE $(date) - Update frontend start"
##             current_branch=$(git rev-parse --abbrev-ref HEAD)
##             sudo -u genular git checkout . && sudo -u genular git fetch && sudo -u genular git checkout "$current_branch" && sudo -u genular git pull origin "$current_branch" && \
##             sudo -u genular yarn install --check-files && \
##             sudo -u genular yarn run webpack:web:prod --isDemoServer=false --server_frontend=$FRONTEND_URL --server_backend=$BACKEND_URL --server_homepage=$FRONTEND_URL
## 
##             echo "===> MAINTENANCE $(date) - Updated Frontend repository successfully."
##         else
##             echo "===> MAINTENANCE $(date) - Failed to change directory to $APP_DIR_FRONTEND"
##         fi
## 
##         # Update Backend repository
##         if cd "$APP_DIR_BACKEND/server/backend"; then
##             echo "===> MAINTENANCE $(date) - Update backend start"
##             current_branch=$(git rev-parse --abbrev-ref HEAD)
##             sudo -u genular git checkout . && sudo -u genular git fetch && sudo -u genular git checkout "$current_branch" && sudo -u genular git pull origin "$current_branch" && \
##             sudo -u genular /usr/bin/php8.2 /usr/local/bin/composer install --ignore-platform-reqs && \
##             sudo -u genular /usr/bin/php8.2 /usr/local/bin/composer post-install /tmp/configuration.json
##             echo "===> MAINTENANCE $(date) - Updated Backend repository successfully."
##         else
##             echo "===> MAINTENANCE $(date) - Failed to change directory to $APP_DIR_BACKEND/server/backend"
##         fi
## 
##         ## Restart pm2 processes
##         pm2 restart all
##     fi
##     
##     # Delete the UPDATE file after updates
##     rm -f "$UPDATE_FILE"
##     echo "===> MAINTENANCE $(date) - Deleted the UPDATE file"
## fi
