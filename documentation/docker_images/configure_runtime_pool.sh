#!/bin/bash
# Idempotent, cgroup v2/v1-aware runtime pool and service auto-sizing helper for PANDORA containers.
# Generates Nginx upstreams, PHP-FPM pool/ini drop-ins, MariaDB tuning drop-in,
# multi-slot cron fragment, <runtime>/worker_pool.json, and /etc/pandora-pool.env atomically.

set -euo pipefail

OUT_ROOT="${PANDORA_OUTPUT_ROOT:-}"
OUT_ROOT="${OUT_ROOT%/}"

max_int() {
    if [ "$1" -ge "$2" ]; then
        printf '%d' "$1"
    else
        printf '%d' "$2"
    fi
}

min_int() {
    if [ "$1" -le "$2" ]; then
        printf '%d' "$1"
    else
        printf '%d' "$2"
    fi
}

detect_mem_mib() {
    if [ -n "${PANDORA_DETECTED_MEM_MIB:-}" ] && [[ "${PANDORA_DETECTED_MEM_MIB}" =~ ^[0-9]+$ ]] && [ "$((10#${PANDORA_DETECTED_MEM_MIB}))" -ge 1 ]; then
        printf '%d' "$((10#${PANDORA_DETECTED_MEM_MIB}))"
        return 0
    fi
    if [ -n "${PANDORA_DETECTED_MEM_GIB:-}" ] && [[ "${PANDORA_DETECTED_MEM_GIB}" =~ ^[0-9]+$ ]] && [ "$((10#${PANDORA_DETECTED_MEM_GIB}))" -ge 1 ]; then
        printf '%d' "$(( (10#${PANDORA_DETECTED_MEM_GIB}) * 1024 ))"
        return 0
    fi

    local host_kb host_bytes cg_raw eff_bytes
    host_kb="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)"
    if [ -z "$host_kb" ] || ! [[ "$host_kb" =~ ^[0-9]+$ ]]; then
        printf '8192'
        return 0
    fi
    host_bytes="$(awk -v kb="$host_kb" 'BEGIN { printf "%.0f", kb * 1024 }')"
    eff_bytes="$host_bytes"

    if [ -r /sys/fs/cgroup/memory.max ]; then
        cg_raw="$(tr -d '[:space:]' < /sys/fs/cgroup/memory.max 2>/dev/null || true)"
        if [[ "$cg_raw" =~ ^[0-9]+$ ]]; then
            eff_bytes="$(awk -v cg="$cg_raw" -v host="$host_bytes" 'BEGIN { if (cg > 0 && cg < host) printf "%.0f", cg; else printf "%.0f", host }')"
        fi
    elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
        cg_raw="$(tr -d '[:space:]' < /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null || true)"
        if [[ "$cg_raw" =~ ^[0-9]+$ ]]; then
            eff_bytes="$(awk -v cg="$cg_raw" -v host="$host_bytes" 'BEGIN { if (cg > 0 && cg < host) printf "%.0f", cg; else printf "%.0f", host }')"
        fi
    fi

    awk -v b="$eff_bytes" 'BEGIN { m = int(b / 1048576); if (m < 1) m = 1; printf "%d", m }'
}

detect_cpus() {
    if [ -n "${PANDORA_DETECTED_CPUS:-}" ] && [[ "${PANDORA_DETECTED_CPUS}" =~ ^[0-9]+$ ]] && [ "$((10#${PANDORA_DETECTED_CPUS}))" -ge 1 ]; then
        printf '%d' "$((10#${PANDORA_DETECTED_CPUS}))"
        return 0
    fi

    local host_cpus quota period cg_cpus eff_cpus
    host_cpus="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '2')"
    if ! [[ "$host_cpus" =~ ^[0-9]+$ ]] || [ "$host_cpus" -lt 1 ]; then
        host_cpus=2
    fi
    eff_cpus="$host_cpus"

    if [ -r /sys/fs/cgroup/cpu.max ]; then
        read -r quota period _ < /sys/fs/cgroup/cpu.max 2>/dev/null || true
        if [[ "${quota:-}" =~ ^[0-9]+$ ]] && [[ "${period:-}" =~ ^[0-9]+$ ]] && [ "$((10#${period}))" -gt 0 ]; then
            cg_cpus=$(( (10#${quota}) / (10#${period}) ))
            cg_cpus="$(max_int 1 "$cg_cpus")"
            eff_cpus="$(min_int "$host_cpus" "$cg_cpus")"
        fi
    elif [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ] && [ -r /sys/fs/cgroup/cpu/cpu.cfs_period_us ]; then
        quota="$(tr -d '[:space:]' < /sys/fs/cgroup/cpu/cpu.cfs_quota_us 2>/dev/null || true)"
        period="$(tr -d '[:space:]' < /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null || true)"
        if [[ "$quota" =~ ^[0-9]+$ ]] && [[ "$period" =~ ^[0-9]+$ ]] && [ "$((10#${quota}))" -gt 0 ] && [ "$((10#${period}))" -gt 0 ]; then
            cg_cpus=$(( (10#${quota}) / (10#${period}) ))
            cg_cpus="$(max_int 1 "$cg_cpus")"
            eff_cpus="$(min_int "$host_cpus" "$cg_cpus")"
        fi
    fi

    printf '%d' "$eff_cpus"
}

resolve_int() {
    local var_name="$1"
    local default_val="$2"
    local min_val="$3"
    local max_val="${4:-}"
    local raw="${!var_name:-}"

    if [ -z "$raw" ]; then
        printf '%d' "$default_val"
        return 0
    fi
    if ! [[ "$raw" =~ ^[0-9]+$ ]]; then
        echo "[configure_runtime_pool] Warning: ignoring invalid integer ${var_name}='${raw}'; using ${default_val}" >&2
        printf '%d' "$default_val"
        return 0
    fi
    local parsed=$((10#${raw}))
    if [ "$parsed" -lt "$min_val" ]; then
        echo "[configure_runtime_pool] Warning: clamping ${var_name}=${parsed} to minimum ${min_val}" >&2
        parsed="$min_val"
    elif [ -n "$max_val" ] && [ "$parsed" -gt "$max_val" ]; then
        echo "[configure_runtime_pool] Warning: clamping ${var_name}=${parsed} to maximum ${max_val}" >&2
        parsed="$max_val"
    fi
    printf '%d' "$parsed"
}

resolve_size() {
    local var_name="$1"
    local default_val="$2"
    local raw="${!var_name:-}"

    if [ -z "$raw" ]; then
        printf '%s' "$default_val"
        return 0
    fi
    if ! [[ "$raw" =~ ^[1-9][0-9]*[KMGkmg]?$ ]]; then
        echo "[configure_runtime_pool] Warning: ignoring invalid size ${var_name}='${raw}'; using ${default_val}" >&2
        printf '%s' "$default_val"
        return 0
    fi
    printf '%s' "${raw^^}"
}

resolve_bool() {
    local var_name="$1"
    local default_val="$2"
    local raw="${!var_name:-}"

    if [ -z "$raw" ]; then
        printf '%s' "$default_val"
        return 0
    fi
    case "${raw,,}" in
        true|1|yes)  printf 'true' ;;
        false|0|no)  printf 'false' ;;
        *)
            echo "[configure_runtime_pool] Warning: ignoring invalid boolean ${var_name}='${raw}'; using ${default_val}" >&2
            printf '%s' "$default_val"
            ;;
    esac
}

sanitize_fpm_value() {
    printf '%s' "$1" | tr -d '\r\n"'\''' | sed 's/\\/\\\\/g'
}

sq_escape() {
    printf '%s' "$1" | tr -d '\r\n' | sed "s/'/'\\\\''/g"
}

ZONEINFO_DIR="${PANDORA_ZONEINFO_DIR:-/usr/share/zoneinfo}"
ZONEINFO_DIR="${ZONEINFO_DIR%/}"
LOCALTIME_PATH="${PANDORA_LOCALTIME_PATH:-/etc/localtime}"
TIMEZONE_FILE="${PANDORA_TIMEZONE_FILE:-/etc/timezone}"

normalize_tz_id() {
    local cand="$1"
    cand="$(printf '%s' "$cand" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ -z "$cand" ] || [ "$cand" = ":/etc/localtime" ] || [ "$cand" = "/etc/localtime" ]; then
        return 1
    fi
    cand="${cand#:}"
    cand="${cand#"${ZONEINFO_DIR}/"}"
    cand="${cand#posix/}"
    cand="${cand#right/}"
    cand="${cand#/}"
    cand="${cand%/}"
    if [ -z "$cand" ] || [[ "$cand" == *".."* ]] || ! [[ "$cand" =~ ^[A-Za-z0-9._+/=-]{1,64}$ ]]; then
        return 1
    fi
    if [ -f "${ZONEINFO_DIR}/${cand}" ]; then
        printf '%s' "$cand"
        return 0
    fi
    return 1
}

is_mountpoint_entry() {
    local target="$1"
    local mounts_file="${PANDORA_MOUNTS_FILE:-/proc/mounts}"
    [ -n "$target" ] && [ -r "$mounts_file" ] && awk -v t="$target" '$2 == t { found = 1 } END { exit !found }' "$mounts_file"
}

detect_system_timezone() {
    local cand target zi_real lt_size f rel fallback_etc="" fallback_mounted=""

    if [ -n "${TZ:-}" ]; then
        if cand="$(normalize_tz_id "$TZ")"; then
            printf '%s' "$cand"
            return 0
        fi
    fi

    zi_real="$(readlink -f "$ZONEINFO_DIR" 2>/dev/null || printf '%s' "$ZONEINFO_DIR")"
    zi_real="${zi_real%/}"

    # Resolve symlink target; note Docker mounts `-v /etc/localtime:/etc/localtime:ro` onto the symlink's
    # target path inside the container, so its filename can reflect the stale image default while its bytes match the host.
    if [ -L "$LOCALTIME_PATH" ]; then
        target="$(readlink -f "$LOCALTIME_PATH" 2>/dev/null || true)"
        if [ -n "$target" ] && [[ "$target" == "${zi_real}/"* ]]; then
            if cand="$(normalize_tz_id "${target#"${zi_real}/"}")"; then
                if is_mountpoint_entry "$target"; then
                    fallback_mounted="$cand"
                else
                    printf '%s' "$cand"
                    return 0
                fi
            fi
        fi
    fi

    if [ -r "$TIMEZONE_FILE" ]; then
        cand="$(head -n 1 "$TIMEZONE_FILE" 2>/dev/null || true)"
        if cand="$(normalize_tz_id "$cand")"; then
            local cand_path="${zi_real}/${cand}"
            if ! is_mountpoint_entry "$cand_path"; then
                if [ ! -f "$LOCALTIME_PATH" ] || cmp -s "$LOCALTIME_PATH" "$cand_path" 2>/dev/null; then
                    printf '%s' "$cand"
                    return 0
                fi
            elif [ -z "$fallback_mounted" ]; then
                fallback_mounted="$cand"
            fi
        fi
    fi

    if [ -f "$LOCALTIME_PATH" ] && [ -r "$LOCALTIME_PATH" ] && [ -d "$zi_real" ]; then
        lt_size="$(wc -c < "$LOCALTIME_PATH" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$lt_size" =~ ^[0-9]+$ ]] && [ "$lt_size" -gt 0 ]; then
            while IFS= read -r f; do
                if is_mountpoint_entry "$f"; then
                    continue
                fi
                rel="${f#"${zi_real}/"}"
                case "$rel" in
                    posix/*|right/*|localtime|posixrules|*.tab|*.zi|*.list|+VERSION)
                        continue
                        ;;
                esac
                if cmp -s "$LOCALTIME_PATH" "$f" 2>/dev/null; then
                    if cand="$(normalize_tz_id "$rel")"; then
                        if [[ "$cand" == */* ]] && [[ "$cand" != Etc/* ]]; then
                            printf '%s' "$cand"
                            return 0
                        elif [ -z "$fallback_etc" ]; then
                            fallback_etc="$cand"
                        fi
                    fi
                fi
            done < <(find "$zi_real" -type f -size "${lt_size}c" 2>/dev/null | LC_ALL=C sort)
            if [ -n "$fallback_etc" ]; then
                printf '%s' "$fallback_etc"
                return 0
            fi
        fi
    fi

    if [ -n "$fallback_mounted" ]; then
        printf '%s' "$fallback_mounted"
        return 0
    fi

    printf 'UTC'
}

RESOLVED_TZ="$(detect_system_timezone)"
export TZ="$RESOLVED_TZ"

# Sync container /etc/localtime and /etc/timezone only when NOT bind-mounted from the host (never mutate host mounts)
if [ -z "$OUT_ROOT" ] && [ "$(id -u)" -eq 0 ] && [ -f "${ZONEINFO_DIR}/${RESOLVED_TZ}" ]; then
    lt_resolved_target="$(readlink -f "$LOCALTIME_PATH" 2>/dev/null || true)"
    if ! is_mountpoint_entry "$LOCALTIME_PATH" && ! is_mountpoint_entry "$lt_resolved_target"; then
        if [ ! -e "$LOCALTIME_PATH" ] || ! cmp -s "$LOCALTIME_PATH" "${ZONEINFO_DIR}/${RESOLVED_TZ}" 2>/dev/null; then
            ln -sfn "${ZONEINFO_DIR}/${RESOLVED_TZ}" "$LOCALTIME_PATH" 2>/dev/null || true
        fi
    fi
    if ! is_mountpoint_entry "$TIMEZONE_FILE"; then
        current_tz_file="$(head -n 1 "$TIMEZONE_FILE" 2>/dev/null | tr -d '\r\n' || true)"
        if [ "$current_tz_file" != "$RESOLVED_TZ" ]; then
            printf '%s\n' "$RESOLVED_TZ" > "$TIMEZONE_FILE" 2>/dev/null || true
            chmod 0644 "$TIMEZONE_FILE" 2>/dev/null || true
        fi
    fi
    # Remove legacy hardcoded image-build timezone entry if inherited from an older base image
    r_home_dir="$(command -v R >/dev/null 2>&1 && R RHOME 2>/dev/null || true)"
    for renv in /etc/R/Renviron /usr/local/lib/R/etc/Renviron "${r_home_dir:+${r_home_dir}/etc/Renviron}" /home/genular/.Renviron; do
        if [ -n "$renv" ] && [ -f "$renv" ] && [ -w "$renv" ] && grep -qx 'TZ="Europe/Amsterdam"' "$renv" 2>/dev/null; then
            sed -i '/^TZ="Europe\/Amsterdam"$/d' "$renv" 2>/dev/null || true
        fi
    done
fi

# Port allocation contract shared byte-for-byte with ecosystem.config(.example).js:
#   build_ports <count> <overflow_base> [legacy_ports...]
build_ports() {
    local count="$1"
    local overflow_base="$2"
    shift 2
    local legacy=("$@")
    local ports=()
    local i=0
    local next_overflow="$overflow_base"

    while [ "${#ports[@]}" -lt "$count" ]; do
        if [ "$i" -lt "${#legacy[@]}" ]; then
            ports+=("${legacy[$i]}")
            i=$((i + 1))
        else
            ports+=("$next_overflow")
            next_overflow=$((next_overflow + 1))
        fi
    done

    if [ "${#ports[@]}" -gt 0 ]; then
        printf '%s' "${ports[*]}"
    fi
}

write_atomic() {
    local dest="$1"
    local mode="$2"
    local owner_group="${3:-}"
    local dir tmp

    dir="$(dirname "$dest")"
    mkdir -p "$dir"
    tmp="$(mktemp "${dir}/.pandora-tmp.XXXXXX")"
    cat > "$tmp"
    chmod "$mode" "$tmp"
    if [ -z "$OUT_ROOT" ] && [ "$(id -u)" -eq 0 ] && [ -n "$owner_group" ]; then
        chown "$owner_group" "$tmp"
    fi
    mv -f "$tmp" "$dest"
}

# Resolve runtime directory
if [ -n "${PANDORA_RUNTIME_PATH:-}" ]; then
    RUNTIME_DIR="$(printf '%s' "$PANDORA_RUNTIME_PATH" | tr -d '\r\n')"
elif mountpoint -q /mnt/usrdata 2>/dev/null; then
    RUNTIME_DIR="/mnt/usrdata/runtime"
else
    RUNTIME_DIR="/mnt/runtime"
fi
RUNTIME_DIR="${RUNTIME_DIR%/}"
if [ -z "$RUNTIME_DIR" ]; then
    RUNTIME_DIR="/mnt/runtime"
fi

RUNTIME_TMP_DIR="${RUNTIME_DIR}/tmp"
mkdir -p "${OUT_ROOT}${RUNTIME_TMP_DIR}" "${OUT_ROOT}${RUNTIME_DIR}/locks"
chmod 2770 "${OUT_ROOT}${RUNTIME_TMP_DIR}" "${OUT_ROOT}${RUNTIME_DIR}/locks" 2>/dev/null || true
if [ -z "$OUT_ROOT" ] && [ "$(id -u)" -eq 0 ] && id -u genular >/dev/null 2>&1 && getent group www-data >/dev/null 2>&1; then
    chown genular:www-data "${OUT_ROOT}${RUNTIME_TMP_DIR}" "${OUT_ROOT}${RUNTIME_DIR}/locks" 2>/dev/null || true
fi

MEM_MIB="$(detect_mem_mib)"
MEM_GIB="$(( (MEM_MIB + 512) / 1024 ))"
if [ "$MEM_GIB" -lt 1 ]; then
    MEM_GIB=1
fi
CPU_COUNT="$(detect_cpus)"

# Unified 6-tier hardware & cgroup v1/v2 resource calculator (shared byte-for-byte with ecosystem.config(.example).js)
if [ "$MEM_MIB" -le 6144 ]; then
    # Tier 0 (<= 6 GiB)
    POOL_TIER_INDEX=0
    DEF_ANALYSIS_WORKERS=1
    DEF_ANALYSIS_MAX_CORES=1
    DEF_PLOTS_FAST_WORKERS=1
    DEF_PLOTS_FAST_MAX_CORES=1
    DEF_PLOTS_HEAVY_WORKERS=1
    DEF_PLOTS_HEAVY_MAX_CORES=1
    DEF_DT_THREADS=1
    DEF_R_DB_POOL_MAX=3
    DEF_R_LRU_MAX_MB=128
    DEF_SOFT_MEM_MB=1100
    DEF_R_MAX_MEMORY_RESTART="1536M"
    DEF_CRON_SLOTS=1
    DEF_CRON_MAX_CORES=1
    DEF_CRON_WORKER_MEM_MB=1800
    DEF_PHP_FPM_MAX_CHILDREN=10
    DEF_PHP_MEMORY_LIMIT="512M"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="256M"
    DEF_MARIADB_MAX_CONNECTIONS=100
elif [ "$MEM_MIB" -le 10240 ]; then
    # Tier 1 (6..10 GiB, e.g. 4c/8GB lab PC)
    POOL_TIER_INDEX=1
    DEF_ANALYSIS_WORKERS=1
    DEF_ANALYSIS_MAX_CORES=1
    DEF_PLOTS_FAST_WORKERS=2
    DEF_PLOTS_FAST_MAX_CORES=1
    DEF_PLOTS_HEAVY_WORKERS=1
    DEF_PLOTS_HEAVY_MAX_CORES="$(min_int 2 "$(max_int 1 $((CPU_COUNT / 2)))")"
    DEF_DT_THREADS=1
    DEF_R_DB_POOL_MAX=3
    DEF_R_LRU_MAX_MB=192
    DEF_SOFT_MEM_MB=1400
    DEF_R_MAX_MEMORY_RESTART="1920M"
    DEF_CRON_SLOTS=1
    DEF_CRON_MAX_CORES="$(max_int 1 "$(min_int 2 $((CPU_COUNT - 2)))")"
    DEF_CRON_WORKER_MEM_MB=2600
    DEF_PHP_FPM_MAX_CHILDREN=14
    DEF_PHP_MEMORY_LIMIT="512M"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="512M"
    DEF_MARIADB_MAX_CONNECTIONS=140
elif [ "$MEM_MIB" -le 20480 ]; then
    # Tier 2 (10..20 GiB, e.g. 8c/16GB lab PC)
    POOL_TIER_INDEX=2
    DEF_ANALYSIS_WORKERS=2
    DEF_ANALYSIS_MAX_CORES=2
    DEF_PLOTS_FAST_WORKERS=3
    DEF_PLOTS_FAST_MAX_CORES=1
    DEF_PLOTS_HEAVY_WORKERS=2
    DEF_PLOTS_HEAVY_MAX_CORES=2
    DEF_DT_THREADS=1
    DEF_R_DB_POOL_MAX=4
    DEF_R_LRU_MAX_MB=256
    DEF_SOFT_MEM_MB=2000
    DEF_R_MAX_MEMORY_RESTART="2816M"
    DEF_CRON_SLOTS=2
    DEF_CRON_MAX_CORES="$(max_int 1 "$(min_int 3 $(( (CPU_COUNT * 35) / 100 )))")"
    DEF_CRON_WORKER_MEM_MB=3600
    DEF_PHP_FPM_MAX_CHILDREN=20
    DEF_PHP_MEMORY_LIMIT="768M"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="1G"
    DEF_MARIADB_MAX_CONNECTIONS=200
elif [ "$MEM_MIB" -le 49152 ]; then
    # Tier 3 (20..48 GiB, e.g. 16c/32GB PC)
    POOL_TIER_INDEX=3
    DEF_ANALYSIS_WORKERS=2
    DEF_ANALYSIS_MAX_CORES=3
    DEF_PLOTS_FAST_WORKERS=4
    DEF_PLOTS_FAST_MAX_CORES=2
    DEF_PLOTS_HEAVY_WORKERS=2
    DEF_PLOTS_HEAVY_MAX_CORES="$(min_int 4 "$(max_int 2 $((CPU_COUNT / 4)))")"
    DEF_DT_THREADS=2
    DEF_R_DB_POOL_MAX=4
    DEF_R_LRU_MAX_MB=384
    DEF_SOFT_MEM_MB=3000
    DEF_R_MAX_MEMORY_RESTART="4G"
    DEF_CRON_SLOTS=2
    DEF_CRON_MAX_CORES="$(max_int 2 "$(min_int 4 $(( (CPU_COUNT * 35) / 100 )))")"
    DEF_CRON_WORKER_MEM_MB=7200
    DEF_PHP_FPM_MAX_CHILDREN=28
    DEF_PHP_MEMORY_LIMIT="1G"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="2G"
    DEF_MARIADB_MAX_CONNECTIONS=260
elif [ "$MEM_MIB" -le 98304 ]; then
    # Tier 4 (48..96 GiB, e.g. 32c/64GB workstation)
    POOL_TIER_INDEX=4
    DEF_ANALYSIS_WORKERS=3
    DEF_ANALYSIS_MAX_CORES=4
    DEF_PLOTS_FAST_WORKERS=6
    DEF_PLOTS_FAST_MAX_CORES=2
    DEF_PLOTS_HEAVY_WORKERS=3
    DEF_PLOTS_HEAVY_MAX_CORES=4
    DEF_DT_THREADS=2
    DEF_R_DB_POOL_MAX=4
    DEF_R_LRU_MAX_MB=512
    DEF_SOFT_MEM_MB=4500
    DEF_R_MAX_MEMORY_RESTART="6G"
    DEF_CRON_SLOTS=3
    DEF_CRON_MAX_CORES="$(max_int 2 "$(min_int 6 $(( (CPU_COUNT * 22) / 100 )))")"
    DEF_CRON_WORKER_MEM_MB=9500
    DEF_PHP_FPM_MAX_CHILDREN=36
    DEF_PHP_MEMORY_LIMIT="1536M"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="4G"
    DEF_MARIADB_MAX_CONNECTIONS=350
else
    # Tier 5 (> 96 GiB, e.g. 64c+/128GB+ server)
    POOL_TIER_INDEX=5
    DEF_ANALYSIS_WORKERS=4
    DEF_ANALYSIS_MAX_CORES=4
    DEF_PLOTS_FAST_WORKERS=8
    DEF_PLOTS_FAST_MAX_CORES=2
    DEF_PLOTS_HEAVY_WORKERS=4
    DEF_PLOTS_HEAVY_MAX_CORES=6
    DEF_DT_THREADS=2
    DEF_R_DB_POOL_MAX=4
    DEF_R_LRU_MAX_MB=512
    DEF_SOFT_MEM_MB=6000
    DEF_R_MAX_MEMORY_RESTART="8G"
    DEF_CRON_SLOTS="$(min_int 6 "$(max_int 4 $((CPU_COUNT / 10)))")"
    DEF_CRON_MAX_CORES="$(max_int 2 "$(min_int 8 $(( (CPU_COUNT * 12) / 100 )))")"
    DEF_CRON_WORKER_MEM_MB=0
    DEF_PHP_FPM_MAX_CHILDREN=48
    DEF_PHP_MEMORY_LIMIT="2G"
    DEF_MARIADB_INNODB_BUFFER_POOL_SIZE="6G"
    DEF_MARIADB_MAX_CONNECTIONS=450
fi

ANALYSIS_WORKERS="$(resolve_int PANDORA_ANALYSIS_WORKERS "$DEF_ANALYSIS_WORKERS" 1 64)"
PLOTS_FAST_WORKERS="$(resolve_int PANDORA_PLOTS_FAST_WORKERS "$DEF_PLOTS_FAST_WORKERS" 1 64)"
PLOTS_HEAVY_WORKERS="$(resolve_int PANDORA_PLOTS_HEAVY_WORKERS "$DEF_PLOTS_HEAVY_WORKERS" 0 64)"
ANALYSIS_MAX_CORES="$(resolve_int PANDORA_ANALYSIS_MAX_CORES "$DEF_ANALYSIS_MAX_CORES" 1 256)"
PLOTS_FAST_MAX_CORES="$(resolve_int PANDORA_PLOTS_FAST_MAX_CORES "$DEF_PLOTS_FAST_MAX_CORES" 1 256)"
PLOTS_HEAVY_MAX_CORES="$(resolve_int PANDORA_PLOTS_HEAVY_MAX_CORES "$DEF_PLOTS_HEAVY_MAX_CORES" 1 256)"
DT_THREADS="$(resolve_int R_DATATABLE_NUM_THREADS "$DEF_DT_THREADS" 1 32)"
R_DB_POOL_MAX="$(resolve_int PANDORA_R_DB_POOL_MAX "$DEF_R_DB_POOL_MAX" 1 64)"
R_LRU_MAX_MB="$(resolve_int PANDORA_R_LRU_MAX_MB "$DEF_R_LRU_MAX_MB" 32 65536)"
SOFT_MEM_MB="$(resolve_int PANDORA_SOFT_MEM_MB "$DEF_SOFT_MEM_MB" 256 65536)"
R_MAX_MEMORY_RESTART="$(resolve_size PANDORA_R_MAX_MEMORY_RESTART "$DEF_R_MAX_MEMORY_RESTART")"
CRON_SLOTS="$(resolve_int PANDORA_CRON_SLOTS "$DEF_CRON_SLOTS" 1 32)"
if [ "$POOL_TIER_INDEX" -eq 5 ]; then
    DEF_CRON_WORKER_MEM_MB="$(min_int 24576 $(( (MEM_MIB * 55) / (100 * CRON_SLOTS) )))"
fi
CRON_MAX_CORES="$(resolve_int PANDORA_CRON_MAX_CORES "$DEF_CRON_MAX_CORES" 1 256)"
if [ -n "${PANDORA_CRON_WORKER_MEM_MB:-}" ]; then
    CRON_WORKER_MEM_MB="$(resolve_int PANDORA_CRON_WORKER_MEM_MB "$DEF_CRON_WORKER_MEM_MB" 256 1048576)"
elif [ -n "${PANDORA_CRON_MAX_MEM_MB:-}" ]; then
    CRON_WORKER_MEM_MB="$(resolve_int PANDORA_CRON_MAX_MEM_MB "$DEF_CRON_WORKER_MEM_MB" 256 1048576)"
else
    CRON_WORKER_MEM_MB="$DEF_CRON_WORKER_MEM_MB"
fi
CRON_MAX_MEM_MB="$CRON_WORKER_MEM_MB"
PM2_WATCH="$(resolve_bool PANDORA_PM2_WATCH "false")"
FPM_MAX_CHILDREN="$(resolve_int PHP_FPM_MAX_CHILDREN "$DEF_PHP_FPM_MAX_CHILDREN" 2 512)"
FPM_MEMORY_LIMIT="$(resolve_size PHP_MEMORY_LIMIT "$DEF_PHP_MEMORY_LIMIT")"
DB_BUFFER_POOL_SIZE="$(resolve_size MARIADB_INNODB_BUFFER_POOL_SIZE "$DEF_MARIADB_INNODB_BUFFER_POOL_SIZE")"
DB_MAX_CONNECTIONS="$(resolve_int MARIADB_MAX_CONNECTIONS "$DEF_MARIADB_MAX_CONNECTIONS" 32 10000)"

# Guarantee MariaDB max_connections covers PHP-FPM, all R worker pools, cron slots, and admin headroom
MIN_CONN=$((FPM_MAX_CHILDREN + (ANALYSIS_WORKERS + PLOTS_FAST_WORKERS + PLOTS_HEAVY_WORKERS) * R_DB_POOL_MAX + CRON_SLOTS * 4 + 32))
if [ "$DB_MAX_CONNECTIONS" -lt "$MIN_CONN" ]; then
    DB_MAX_CONNECTIONS="$MIN_CONN"
fi

# Proportional PHP-FPM dynamic pool counts obeying min_spare <= start <= max_spare <= max_children
FPM_START_SERVERS="$(max_int 2 $((FPM_MAX_CHILDREN / 6)))"
FPM_MIN_SPARE="$(max_int 1 $((FPM_MAX_CHILDREN / 12)))"
FPM_MAX_SPARE="$(max_int 4 $((FPM_MAX_CHILDREN / 3)))"
if [ "$FPM_MAX_SPARE" -gt "$FPM_MAX_CHILDREN" ]; then
    FPM_MAX_SPARE="$FPM_MAX_CHILDREN"
fi
if [ "$FPM_MIN_SPARE" -gt "$FPM_MAX_SPARE" ]; then
    FPM_MIN_SPARE="$FPM_MAX_SPARE"
fi
if [ "$FPM_START_SERVERS" -lt "$FPM_MIN_SPARE" ]; then
    FPM_START_SERVERS="$FPM_MIN_SPARE"
elif [ "$FPM_START_SERVERS" -gt "$FPM_MAX_SPARE" ]; then
    FPM_START_SERVERS="$FPM_MAX_SPARE"
fi

read -r -a ANALYSIS_PORTS <<< "$(build_ports "$ANALYSIS_WORKERS" 8201 8181 8182)"
read -r -a PLOTS_FAST_PORTS <<< "$(build_ports "$PLOTS_FAST_WORKERS" 8221 8184 8185 8186 8187)"
HEAVY_PORTS_STR="$(build_ports "$PLOTS_HEAVY_WORKERS" 8251)"
if [ -n "$HEAVY_PORTS_STR" ]; then
    read -r -a PLOTS_HEAVY_PORTS <<< "$HEAVY_PORTS_STR"
else
    PLOTS_HEAVY_PORTS=()
fi

FAST_KEEPALIVE=16
if [ "$PLOTS_FAST_WORKERS" -ge 8 ]; then
    FAST_KEEPALIVE=32
fi

# 1. /etc/nginx/conf.d/pandora-upstreams.conf
{
    printf '# Managed by configure_runtime_pool.sh (detected: %s MiB RAM [tier %s], %s CPUs)\n' "$MEM_MIB" "$POOL_TIER_INDEX" "$CPU_COUNT"
    printf 'upstream pandora_analysis_pool {\n'
    printf '    random two least_conn;\n'
    for port in "${ANALYSIS_PORTS[@]}"; do
        printf '    server 127.0.0.1:%s max_fails=3 fail_timeout=15s;\n' "$port"
    done
    printf '    keepalive 16;\n'
    printf '}\n\n'

    printf 'upstream pandora_plots_fast_pool {\n'
    printf '    random two least_conn;\n'
    for port in "${PLOTS_FAST_PORTS[@]}"; do
        printf '    server 127.0.0.1:%s max_fails=3 fail_timeout=15s;\n' "$port"
    done
    printf '    keepalive %s;\n' "$FAST_KEEPALIVE"
    printf '}\n\n'

    printf 'upstream pandora_plots_heavy_pool {\n'
    printf '    random two least_conn;\n'
    if [ "${#PLOTS_HEAVY_PORTS[@]}" -gt 0 ]; then
        for port in "${PLOTS_HEAVY_PORTS[@]}"; do
            printf '    server 127.0.0.1:%s max_fails=3 fail_timeout=15s;\n' "$port"
        done
    else
        printf '    # PANDORA_PLOTS_HEAVY_WORKERS=0: share fast plots pool\n'
        for port in "${PLOTS_FAST_PORTS[@]}"; do
            printf '    server 127.0.0.1:%s max_fails=3 fail_timeout=15s;\n' "$port"
        done
    fi
    printf '    keepalive 16;\n'
    printf '}\n'
} | write_atomic "${OUT_ROOT}/etc/nginx/conf.d/pandora-upstreams.conf" 0644 "root:root"

# 2. /etc/php/8.2/fpm/pool.d/zz-pandora.conf
{
    printf '; Managed by configure_runtime_pool.sh (detected: %s MiB RAM [tier %s], %s CPUs)\n' "$MEM_MIB" "$POOL_TIER_INDEX" "$CPU_COUNT"
    printf '[www]\n'
    printf 'pm = dynamic\n'
    printf 'pm.max_children = %s\n' "$FPM_MAX_CHILDREN"
    printf 'pm.start_servers = %s\n' "$FPM_START_SERVERS"
    printf 'pm.min_spare_servers = %s\n' "$FPM_MIN_SPARE"
    printf 'pm.max_spare_servers = %s\n' "$FPM_MAX_SPARE"
    printf 'pm.max_requests = 500\n'
    printf 'request_terminate_timeout = 600s\n'
    printf 'clear_env = yes\n'
    printf 'env[IS_DOCKER] = "true"\n'
    printf 'env[TMPDIR] = "%s"\n' "$(sanitize_fpm_value "$RUNTIME_TMP_DIR")"
    printf 'env[PANDORA_RUNTIME_PATH] = "%s"\n' "$(sanitize_fpm_value "$RUNTIME_DIR")"
    printf 'env[PANDORA_ANALYSIS_WORKERS] = "%s"\n' "$ANALYSIS_WORKERS"
    printf 'env[PANDORA_PLOTS_FAST_WORKERS] = "%s"\n' "$PLOTS_FAST_WORKERS"
    printf 'env[PANDORA_PLOTS_HEAVY_WORKERS] = "%s"\n' "$PLOTS_HEAVY_WORKERS"
    printf 'env[PANDORA_CRON_SLOTS] = "%s"\n' "$CRON_SLOTS"
    printf 'env[PANDORA_CRON_MAX_CORES] = "%s"\n' "$CRON_MAX_CORES"
    printf 'env[PANDORA_CRON_WORKER_MEM_MB] = "%s"\n' "$CRON_WORKER_MEM_MB"
    printf 'env[PANDORA_SOFT_MEM_MB] = "%s"\n' "$SOFT_MEM_MB"
    printf 'env[R_DATATABLE_NUM_THREADS] = "%s"\n' "$DT_THREADS"

    for opt_var in \
        PANDORA_APP_KEY \
        PANDORA_TRUSTED_PROXIES \
        PANDORA_TRUST_CLOUDFLARE_HEADERS \
        PANDORA_AGY_API_URL \
        PANDORA_AGY_API_KEY \
        PANDORA_AGY_API_MODEL \
        PANDORA_AGY_API_TIMEOUT_MS \
        PANDORA_PLOTS_INTERNAL_URL \
        TZ; do
        if [ -n "${!opt_var:-}" ]; then
            printf 'env[%s] = "%s"\n' "$opt_var" "$(sanitize_fpm_value "${!opt_var}")"
        fi
    done
} | write_atomic "${OUT_ROOT}/etc/php/8.2/fpm/pool.d/zz-pandora.conf" 0644 "root:root"

# 3. /etc/php/8.2/fpm/conf.d/99-pandora.ini (and PHP CLI timezone drop-in)
cat <<__PHP_INI__ | write_atomic "${OUT_ROOT}/etc/php/8.2/fpm/conf.d/99-pandora.ini" 0644 "root:root"
; Managed by configure_runtime_pool.sh (detected: ${MEM_MIB} MiB RAM [tier ${POOL_TIER_INDEX}], ${CPU_COUNT} CPUs, TZ=${RESOLVED_TZ})
; PANDORA hardened PHP-FPM defaults & OPcache tuning
date.timezone = "$(sanitize_fpm_value "$RESOLVED_TZ")"
display_errors = Off
display_startup_errors = Off
expose_php = Off
cgi.fix_pathinfo = 0
max_execution_time = 600
memory_limit = ${FPM_MEMORY_LIMIT}
post_max_size = 128M
upload_max_filesize = 128M
session.cookie_httponly = 1
session.cookie_samesite = Lax
session.use_strict_mode = 1
session.save_path = "/var/lib/php/sessions"
; Enable session.cookie_secure = 1 when serving strictly over HTTPS/TLS
; (left disabled by default because standalone Docker listens on http://localhost:3010)
; session.cookie_secure = 1

opcache.enable = 1
opcache.memory_consumption = 192
opcache.interned_strings_buffer = 16
opcache.max_accelerated_files = 20000
opcache.revalidate_freq = 2
opcache.validate_timestamps = 1
__PHP_INI__

if [ -n "$OUT_ROOT" ] || [ -d /etc/php/8.2/cli/conf.d ]; then
    cat <<__PHP_CLI_TZ__ | write_atomic "${OUT_ROOT}/etc/php/8.2/cli/conf.d/99-pandora-tz.ini" 0644 "root:root"
; Managed by configure_runtime_pool.sh
date.timezone = "$(sanitize_fpm_value "$RESOLVED_TZ")"
__PHP_CLI_TZ__
fi

# 4. /etc/mysql/mariadb.conf.d/99-pandora-tuning.cnf
cat <<__MYSQL_CNF__ | write_atomic "${OUT_ROOT}/etc/mysql/mariadb.conf.d/99-pandora-tuning.cnf" 0644 "root:root"
# Managed by configure_runtime_pool.sh (detected: ${MEM_MIB} MiB RAM [tier ${POOL_TIER_INDEX}], ${CPU_COUNT} CPUs, TZ=${RESOLVED_TZ})
[mysqld]
bind-address = 127.0.0.1
default-time-zone = 'SYSTEM'
general_log = 0
query_cache_type = 0
query_cache_size = 0
key_buffer_size = 16M
innodb_buffer_pool_size = ${DB_BUFFER_POOL_SIZE}
max_connections = ${DB_MAX_CONNECTIONS}
thread_cache_size = 32
tmp_table_size = 64M
max_heap_table_size = 64M
__MYSQL_CNF__

# 5. /etc/cron.d/genular
{
    printf '# Managed by configure_runtime_pool.sh (detected: %s MiB RAM [tier %s], %s CPUs, TZ=%s)\n' "$MEM_MIB" "$POOL_TIER_INDEX" "$CPU_COUNT" "$RESOLVED_TZ"
    printf '# /etc/cron.d/genular: multi-slot crontab fragment for genular\n'
    printf 'SHELL=/bin/bash\n'
    printf 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n'
    printf 'TZ=%s\n' "$RESOLVED_TZ"
    printf 'TMPDIR=%s\n' "$RUNTIME_TMP_DIR"
    printf 'OPENBLAS_NUM_THREADS=1\n'
    printf 'OMP_NUM_THREADS=1\n'
    printf 'MKL_NUM_THREADS=1\n'
    printf 'BLIS_NUM_THREADS=1\n'
    printf 'VECLIB_MAXIMUM_THREADS=1\n'
    printf 'R_DATATABLE_NUM_THREADS=1\n'
    printf 'PANDORA_RUNTIME_PATH=%s\n' "$RUNTIME_DIR"
    printf 'PANDORA_CRON_SLOTS=%s\n' "$CRON_SLOTS"
    printf 'PANDORA_CRON_MAX_CORES=%s\n' "$CRON_MAX_CORES"
    printf 'PANDORA_CRON_WORKER_MEM_MB=%s\n' "$CRON_WORKER_MEM_MB"
    printf 'PANDORA_SOFT_MEM_MB=%s\n' "$SOFT_MEM_MB"
    printf 'PANDORA_MAX_CORES=%s\n' "$CRON_MAX_CORES"
    printf 'PANDORA_MAX_MEM_MB=%s\n' "$CRON_MAX_MEM_MB"
    printf 'PANDORA_R_DB_POOL_MAX=%s\n\n' "$R_DB_POOL_MAX"

    for ((slot = 1; slot <= CRON_SLOTS; slot++)); do
        printf '* * * * * root install -d -m 2770 -o genular -g www-data "%s/locks" "%s/tmp" && /usr/bin/env PANDORA_CRON_SLOT=%d /usr/bin/bash /var/www/genular/pandora-backend/cron/run_slot.sh %d >> /var/log/pandora-cron.log 2>&1\n' \
            "$RUNTIME_DIR" "$RUNTIME_DIR" "$slot" "$slot"
    done
    printf '* * * * * root /usr/bin/bash /var/www/genular/pandora-backend/cron/maintenance.sh >> /var/log/pandora-cron.log 2>&1\n'
} | write_atomic "${OUT_ROOT}/etc/cron.d/genular" 0644 "root:root"

# 6. ${RUNTIME_DIR}/worker_pool.json
UPDATED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
{
    printf '{\n'
    printf '  "version": 2,\n'
    printf '  "updated_at": "%s",\n' "$UPDATED_AT"
    printf '  "cron_slots": %d,\n' "$CRON_SLOTS"
    printf '  "cron_max_cores": %d,\n' "$CRON_MAX_CORES"
    printf '  "cron_worker_mem_mb": %d,\n' "$CRON_WORKER_MEM_MB"
    printf '  "soft_mem_mb": %d,\n' "$SOFT_MEM_MB"
    printf '  "dt_threads": %d,\n' "$DT_THREADS"
    printf '  "workers": [\n'
    first_entry=1
    idx=0
    for port in "${ANALYSIS_PORTS[@]}"; do
        idx=$((idx + 1))
        [ "$first_entry" -eq 0 ] && printf ',\n'
        first_entry=0
        printf '    {"name": "pandora-analysis-%d", "service": "analysis", "tier": "analysis", "host": "127.0.0.1", "port": %d, "max_cores": %d}' \
            "$idx" "$port" "$ANALYSIS_MAX_CORES"
    done
    idx=0
    for port in "${PLOTS_FAST_PORTS[@]}"; do
        idx=$((idx + 1))
        [ "$first_entry" -eq 0 ] && printf ',\n'
        first_entry=0
        printf '    {"name": "pandora-plots-%d", "service": "plots", "tier": "fast", "host": "127.0.0.1", "port": %d, "max_cores": %d}' \
            "$idx" "$port" "$PLOTS_FAST_MAX_CORES"
    done
    idx=0
    for port in "${PLOTS_HEAVY_PORTS[@]}"; do
        idx=$((idx + 1))
        [ "$first_entry" -eq 0 ] && printf ',\n'
        first_entry=0
        printf '    {"name": "pandora-plots-heavy-%d", "service": "plots", "tier": "heavy", "host": "127.0.0.1", "port": %d, "max_cores": %d}' \
            "$idx" "$port" "$PLOTS_HEAVY_MAX_CORES"
    done
    printf '\n  ]\n'
    printf '}\n'
} | write_atomic "${OUT_ROOT}${RUNTIME_DIR}/worker_pool.json" 0664 "genular:www-data"

# 7. /etc/pandora-pool.env
{
    printf '# Managed by configure_runtime_pool.sh (detected: %s MiB RAM [tier %s], %s CPUs)\n' "$MEM_MIB" "$POOL_TIER_INDEX" "$CPU_COUNT"
    printf "export NODE_ENV='production'\n"
    printf "export TZ='%s'\n" "$(sq_escape "$RESOLVED_TZ")"
    printf "export TMPDIR='%s'\n" "$(sq_escape "$RUNTIME_TMP_DIR")"
    printf "export PANDORA_RUNTIME_PATH='%s'\n" "$(sq_escape "$RUNTIME_DIR")"
    printf "export PANDORA_ANALYSIS_WORKERS='%s'\n" "$ANALYSIS_WORKERS"
    printf "export PANDORA_PLOTS_FAST_WORKERS='%s'\n" "$PLOTS_FAST_WORKERS"
    printf "export PANDORA_PLOTS_HEAVY_WORKERS='%s'\n" "$PLOTS_HEAVY_WORKERS"
    printf "export PANDORA_ANALYSIS_MAX_CORES='%s'\n" "$ANALYSIS_MAX_CORES"
    printf "export PANDORA_PLOTS_FAST_MAX_CORES='%s'\n" "$PLOTS_FAST_MAX_CORES"
    printf "export PANDORA_PLOTS_HEAVY_MAX_CORES='%s'\n" "$PLOTS_HEAVY_MAX_CORES"
    printf "export PANDORA_R_DB_POOL_MAX='%s'\n" "$R_DB_POOL_MAX"
    printf "export PANDORA_R_LRU_MAX_MB='%s'\n" "$R_LRU_MAX_MB"
    printf "export PANDORA_SOFT_MEM_MB='%s'\n" "$SOFT_MEM_MB"
    printf "export PANDORA_R_MAX_MEMORY_RESTART='%s'\n" "$R_MAX_MEMORY_RESTART"
    printf "export PANDORA_CRON_SLOTS='%s'\n" "$CRON_SLOTS"
    printf "export PANDORA_CRON_MAX_CORES='%s'\n" "$CRON_MAX_CORES"
    printf "export PANDORA_CRON_WORKER_MEM_MB='%s'\n" "$CRON_WORKER_MEM_MB"
    printf "export PANDORA_CRON_MAX_MEM_MB='%s'\n" "$CRON_MAX_MEM_MB"
    printf "export PANDORA_PM2_WATCH='%s'\n" "$PM2_WATCH"
    printf "export PHP_FPM_MAX_CHILDREN='%s'\n" "$FPM_MAX_CHILDREN"
    printf "export PHP_MEMORY_LIMIT='%s'\n" "$FPM_MEMORY_LIMIT"
    printf "export MARIADB_INNODB_BUFFER_POOL_SIZE='%s'\n" "$DB_BUFFER_POOL_SIZE"
    printf "export MARIADB_MAX_CONNECTIONS='%s'\n" "$DB_MAX_CONNECTIONS"
    printf "export OPENBLAS_NUM_THREADS='1'\n"
    printf "export OMP_NUM_THREADS='1'\n"
    printf "export MKL_NUM_THREADS='1'\n"
    printf "export BLIS_NUM_THREADS='1'\n"
    printf "export VECLIB_MAXIMUM_THREADS='1'\n"
    printf "export R_DATATABLE_NUM_THREADS='%s'\n" "$DT_THREADS"
} | write_atomic "${OUT_ROOT}/etc/pandora-pool.env" 0644 "root:root"

echo "[configure_runtime_pool] tz=${RESOLVED_TZ} tier=${POOL_TIER_INDEX} mem=${MEM_MIB}MiB (~${MEM_GIB}GiB) cpus=${CPU_COUNT} runtime=${RUNTIME_DIR} analysis=${ANALYSIS_WORKERS}x${ANALYSIS_MAX_CORES}c plots_fast=${PLOTS_FAST_WORKERS}x${PLOTS_FAST_MAX_CORES}c plots_heavy=${PLOTS_HEAVY_WORKERS}x${PLOTS_HEAVY_MAX_CORES}c soft_mem=${SOFT_MEM_MB}MB cron_slots=${CRON_SLOTS}x${CRON_MAX_CORES}c (${CRON_WORKER_MEM_MB}MB) php_fpm=${FPM_MAX_CHILDREN} (${FPM_MEMORY_LIMIT}) mariadb_pool=${DB_BUFFER_POOL_SIZE} max_conn=${DB_MAX_CONNECTIONS}"
