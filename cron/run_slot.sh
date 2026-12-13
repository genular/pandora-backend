#!/usr/bin/env bash
# Acquire an exclusive non-blocking per-slot kernel flock on an explicit file descriptor
# and exec the thin cron/main.R supervisor so PID ownership matches the locked process.
# Isolated child ML workers launched via cron/exec_isolated.sh close all FDs > 2 before exec,
# guaranteeing orphaned worker processes can never hold the slot lock open.
#
# Usage: cron/run_slot.sh [slot_number]

set -euo pipefail

SLOT="${1:-${PANDORA_CRON_SLOT:-1}}"
if ! [[ "$SLOT" =~ ^[0-9]+$ ]] || [ "$SLOT" -lt 1 ]; then
    SLOT=1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

resolve_runtime_dir() {
    if [ -n "${PANDORA_RUNTIME_PATH:-}" ]; then
        printf '%s' "${PANDORA_RUNTIME_PATH%/}"
        return 0
    fi
    local config_file="${BACKEND_DIR}/config.yml"
    local autoload_file="${BACKEND_DIR}/server/backend/vendor/autoload.php"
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
        ' "$autoload_file" "$config_file" 2>/dev/null || true)
    fi
    if [ -n "$resolved" ]; then
        printf '%s' "${resolved%/}"
    elif mountpoint -q /mnt/usrdata 2>/dev/null && [ -d /mnt/usrdata/runtime ]; then
        printf '%s' "/mnt/usrdata/runtime"
    elif [ -d /mnt/runtime ]; then
        printf '%s' "/mnt/runtime"
    else
        printf '%s' "$(cd "${BACKEND_DIR}/.." && pwd)/runtime"
    fi
}

RUNTIME_DIR="$(resolve_runtime_dir)"

LOCK_DIR="${RUNTIME_DIR}/locks"
TMP_DIR="${RUNTIME_DIR}/tmp"
if [ "$(id -u)" -eq 0 ] && id -u genular >/dev/null 2>&1 && getent group www-data >/dev/null 2>&1; then
    install -d -m 2770 -o genular -g www-data "$LOCK_DIR" "$TMP_DIR" 2>/dev/null || mkdir -p "$LOCK_DIR" "$TMP_DIR"
else
    mkdir -p "$LOCK_DIR" "$TMP_DIR" 2>/dev/null || true
    chmod 2770 "$LOCK_DIR" "$TMP_DIR" 2>/dev/null || true
fi

LOCK_FILE="${LOCK_DIR}/pandora_cron_slot_${SLOT}.lock"
exec {PANDORA_SLOT_LOCK_FD}>"$LOCK_FILE"
chmod 0660 "$LOCK_FILE" 2>/dev/null || true
if ! flock -n "$PANDORA_SLOT_LOCK_FD"; then
    exit 0
fi

export PANDORA_CRON_SLOT="$SLOT"
export PANDORA_RUNTIME_PATH="$RUNTIME_DIR"
export PANDORA_SLOT_LOCK_FD
export TMPDIR="$TMP_DIR"

RSCRIPT_BIN="${PANDORA_RSCRIPT_BIN:-/usr/bin/Rscript}"
if [ ! -x "$RSCRIPT_BIN" ]; then
    RSCRIPT_BIN="$(command -v Rscript)"
fi

MAX_DRAIN_ITERS="${PANDORA_CRON_MAX_DRAIN:-50}"
if ! [[ "$MAX_DRAIN_ITERS" =~ ^[0-9]+$ ]] || [ "$MAX_DRAIN_ITERS" -lt 1 ]; then
    MAX_DRAIN_ITERS=50
fi

ACTIVE_CHILD_PID=""
STOP_SIGNAL=""

forward_stop_signal() {
    local sig="$1"
    STOP_SIGNAL="$sig"
    if [ -n "$ACTIVE_CHILD_PID" ] && kill -0 "$ACTIVE_CHILD_PID" 2>/dev/null; then
        kill "-${sig}" "$ACTIVE_CHILD_PID" 2>/dev/null || true
        wait "$ACTIVE_CHILD_PID" 2>/dev/null || true
    fi
    if [ "$sig" = "INT" ]; then
        exit 130
    fi
    exit 143
}

trap 'forward_stop_signal TERM' TERM
trap 'forward_stop_signal INT' INT

iter=0
final_rc=0
while [ "$iter" -lt "$MAX_DRAIN_ITERS" ]; do
    iter=$((iter + 1))
    if [ ! -d "$TMP_DIR" ]; then
        mkdir -p "$TMP_DIR" 2>/dev/null || true
        chmod 2770 "$TMP_DIR" 2>/dev/null || true
    fi

    rc=0
    "$RSCRIPT_BIN" --vanilla "${BACKEND_DIR}/cron/main.R" cron_analysis --slot="$SLOT" &
    ACTIVE_CHILD_PID=$!
    wait "$ACTIVE_CHILD_PID" || rc=$?
    ACTIVE_CHILD_PID=""

    if [ -n "$STOP_SIGNAL" ]; then
        break
    fi

    # Exit code 20 indicates queue completed or cooperatively yielded and more claimable work exists
    if [ "$rc" -eq 20 ]; then
        if [ "$iter" -lt "$MAX_DRAIN_ITERS" ]; then
            sleep 0.2
            continue
        fi
        final_rc=0
        break
    fi

    if [ "$rc" -eq 0 ]; then
        final_rc=0
    else
        final_rc="$rc"
    fi
    break
done

exit "$final_rc"
