#!/usr/bin/env bash
# Create a consistent backup of a running PANDORA Docker container:
#   - database.sql.gz  (consistent InnoDB dump via mysqldump --single-transaction)
#   - users.tar.gz     (uploaded datasets, models, and per-user artifacts)
#   - config.yml       (0600 — preserves salt, secret, and security.app_key)
#   - manifest.txt     (metadata and SHA-256 checksums, no credentials)
#
# Usage:
#   ./backup_pandora.sh [container_name] [output_directory]
#
# Defaults:
#   container_name   = pandora
#   output_directory = ./pandora-backups

set -euo pipefail
umask 077

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

CONTAINER_NAME="${1:-pandora}"
OUTPUT_ROOT="${2:-./pandora-backups}"
TIMESTAMP="$(date -u +%Y%m%d_%H%M%S)"
STAGING_DIR="${OUTPUT_ROOT%/}/.pandora_backup_${TIMESTAMP}.tmp.$$"
FINAL_DIR="${OUTPUT_ROOT%/}/pandora_backup_${TIMESTAMP}"

cleanup_on_error() {
    local code=$?
    if [ "$code" -ne 0 ] && [ -d "$STAGING_DIR" ]; then
        rm -rf "$STAGING_DIR"
    fi
    exit "$code"
}
trap cleanup_on_error EXIT INT TERM

if ! command -v docker >/dev/null 2>&1; then
    echo "ERROR: docker CLI not found in PATH." >&2
    exit 1
fi

RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || true)"
if [ "$RUNNING" != "true" ]; then
    echo "ERROR: Container '${CONTAINER_NAME}' is not running." >&2
    exit 1
fi

mkdir -p "$STAGING_DIR"
chmod 0700 "$STAGING_DIR"

IMAGE_REF="$(docker inspect -f '{{.Config.Image}}' "$CONTAINER_NAME" 2>/dev/null || echo 'unknown')"
IMAGE_ID="$(docker inspect -f '{{.Image}}' "$CONTAINER_NAME" 2>/dev/null | cut -d: -f2 | head -c 12 || echo 'unknown')"

echo "[1/3] Dumping MariaDB database from '${CONTAINER_NAME}'..."
docker exec -i "$CONTAINER_NAME" /usr/bin/php8.2 -r '
    $cfgFile = "/var/www/genular/pandora-backend/config.yml";
    $autoload = "/var/www/genular/pandora-backend/server/backend/vendor/autoload.php";
    if (!is_readable($cfgFile) || !is_readable($autoload)) {
        fwrite(STDERR, "config.yml or Composer autoloader not readable inside container.\n");
        exit(1);
    }
    require_once $autoload;
    $y = \Symfony\Component\Yaml\Yaml::parseFile($cfgFile);
    $db = $y["default"]["database"] ?? [];
    $host = trim((string)($db["host"] ?? "127.0.0.1"));
    $port = (int)($db["port"] ?? 3306);
    $name = trim((string)($db["dbname"] ?? ($db["name"] ?? ($db["database"] ?? ""))));
    $user = trim((string)($db["user"] ?? ($db["username"] ?? "")));
    $pass = (string)($db["password"] ?? ($db["pass"] ?? ""));
    if ($name === "" || $user === "") {
        fwrite(STDERR, "Database name or user missing in config.yml.\n");
        exit(1);
    }
    $cmd = [
        "mysqldump",
        "--host=" . $host,
        "--port=" . (string)($port > 0 ? $port : 3306),
        "--user=" . $user,
        "--single-transaction",
        "--routines",
        "--triggers",
        "--quick",
        "--default-character-set=utf8mb4",
        $name,
    ];
    $env = $_ENV;
    $env["MYSQL_PWD"] = $pass;
    $proc = proc_open($cmd, [0 => ["pipe", "r"], 1 => STDOUT, 2 => STDERR], $pipes, null, $env);
    if (!is_resource($proc)) {
        fwrite(STDERR, "Failed to invoke mysqldump.\n");
        exit(1);
    }
    fclose($pipes[0]);
    exit(proc_close($proc));
' | gzip -c > "${STAGING_DIR}/database.sql.gz"
chmod 0600 "${STAGING_DIR}/database.sql.gz"
gzip -t "${STAGING_DIR}/database.sql.gz"
if [ "$(gzip -dc "${STAGING_DIR}/database.sql.gz" | head -c 1 | wc -c)" -eq 0 ]; then
    echo "ERROR: Database dump is empty." >&2
    exit 1
fi

echo "[2/3] Archiving user data directory..."
DATA_DIR="$(docker exec "$CONTAINER_NAME" /usr/bin/php8.2 -r '
    $cfgFile = "/var/www/genular/pandora-backend/config.yml";
    $autoload = "/var/www/genular/pandora-backend/server/backend/vendor/autoload.php";
    require_once $autoload;
    $y = \Symfony\Component\Yaml\Yaml::parseFile($cfgFile);
    $p = rtrim(trim((string)($y["default"]["storage"]["local"]["data_path"] ?? "")), "/");
    if ($p !== "" && is_dir($p)) {
        echo $p;
    } elseif (is_dir("/mnt/usrdata")) {
        echo "/mnt/usrdata";
    } else {
        echo "/mnt/data";
    }
')"
docker exec "$CONTAINER_NAME" bash -c '
    set -euo pipefail
    base="$1"
    if [ -d "${base}/users" ]; then
        tar -C "$base" -czf - users
    else
        empty_tmp="$(mktemp -d)"
        mkdir -p "${empty_tmp}/users"
        tar -C "$empty_tmp" -czf - users
        rm -rf "$empty_tmp"
    fi
' _ "$DATA_DIR" > "${STAGING_DIR}/users.tar.gz"
chmod 0600 "${STAGING_DIR}/users.tar.gz"
tar -tzf "${STAGING_DIR}/users.tar.gz" >/dev/null

echo "[3/3] Copying config.yml (mode 0600)..."
docker cp "${CONTAINER_NAME}:/var/www/genular/pandora-backend/config.yml" "${STAGING_DIR}/config.yml"
chmod 0600 "${STAGING_DIR}/config.yml"

{
    printf 'created_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'container=%s\n' "$CONTAINER_NAME"
    printf 'image=%s\n' "$IMAGE_REF"
    printf 'image_id=%s\n' "$IMAGE_ID"
    printf 'data_path=%s\n' "$DATA_DIR"
    printf '\nsha256:\n'
    (cd "$STAGING_DIR" && sha256sum database.sql.gz users.tar.gz config.yml)
} > "${STAGING_DIR}/manifest.txt"
chmod 0600 "${STAGING_DIR}/manifest.txt"

mv "$STAGING_DIR" "$FINAL_DIR"
trap - EXIT INT TERM

echo ""
echo "Backup complete: ${FINAL_DIR}"
ls -lh "$FINAL_DIR"
echo ""
echo "Store config.yml securely: it contains the salt, secret, and app_key required to read encrypted entries."
echo "Verify checksums later with: (cd \"${FINAL_DIR}\" && awk '/^sha256:/{f=1;next} f' manifest.txt | sha256sum -c -)"
