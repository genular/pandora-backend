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

if [ -n "${PANDORA_RUNTIME_PATH:-}" ]; then
    RUNTIME_DIR="${PANDORA_RUNTIME_PATH%/}"
elif mountpoint -q /mnt/usrdata 2>/dev/null && [ -d /mnt/usrdata/runtime ]; then
    RUNTIME_DIR="/mnt/usrdata/runtime"
elif [ -d /mnt/runtime ]; then
    RUNTIME_DIR="/mnt/runtime"
else
    RUNTIME_DIR="$(cd "${BACKEND_DIR}/.." && pwd)/runtime"
fi

LOCK_DIR="${RUNTIME_DIR}/locks"
if [ "$(id -u)" -eq 0 ] && id -u genular >/dev/null 2>&1 && getent group www-data >/dev/null 2>&1; then
    install -d -m 2770 -o genular -g www-data "$LOCK_DIR" 2>/dev/null || mkdir -p "$LOCK_DIR"
else
    mkdir -p "$LOCK_DIR" 2>/dev/null || true
    chmod 2770 "$LOCK_DIR" 2>/dev/null || true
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

RSCRIPT_BIN="${PANDORA_RSCRIPT_BIN:-/usr/bin/Rscript}"
if [ ! -x "$RSCRIPT_BIN" ]; then
    RSCRIPT_BIN="$(command -v Rscript)"
fi

exec "$RSCRIPT_BIN" --vanilla "${BACKEND_DIR}/cron/main.R" cron_analysis --slot="$SLOT"
