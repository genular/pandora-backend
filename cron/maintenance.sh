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

# Remove hs_err files and stray Rplots.pdf from backend directory if it exists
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

    if [ -f "$APP_DIR_BACKEND/Rplots.pdf" ] && [ ! -L "$APP_DIR_BACKEND/Rplots.pdf" ]; then
        rm -f "$APP_DIR_BACKEND/Rplots.pdf" 2>/dev/null && \
            echo "===> MAINTENANCE $(date) - Removed stray Rplots.pdf from $APP_DIR_BACKEND"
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

# ---------------------------------------------------------------------------
# Isolated ML cron watchdog:
#   1. Release dataset_queue leases claimed by dead local-host supervisor PIDs.
#   2. Terminate reparented isolated worker trees belonging to this RUNTIME_DIR.
#   3. Remove stale cron_step_* scratch directories whose supervisor PID exited.
# ---------------------------------------------------------------------------
reap_orphaned_cron_state() {
    local runtime_dir="$1"
    local backend_dir="$2"
    local config_file="${backend_dir}/config.yml"
    local autoload_file="${backend_dir}/server/backend/vendor/autoload.php"
    local php_bin=""
    if command -v php8.2 >/dev/null 2>&1; then
        php_bin="php8.2"
    elif command -v php >/dev/null 2>&1; then
        php_bin="php"
    fi
    if [ -z "$php_bin" ] || [ ! -d /proc ]; then
        return 0
    fi
    "$php_bin" -r '
        $runtimeDir = rtrim((string) $argv[1], "/");
        $configFile = (string) $argv[2];
        $autoloadFile = (string) $argv[3];
        $myHost = (string) gethostname();

        $isLiveSupervisor = static function (int $pid): bool {
            if ($pid <= 1) {
                return false;
            }
            $dir = "/proc/" . $pid;
            if (!is_dir($dir)) {
                return false;
            }
            $stat = @file_get_contents($dir . "/stat");
            if (!is_string($stat) || $stat === "") {
                return false;
            }
            $after = preg_replace("/^.*\)\s*/", "", $stat);
            if ($after !== null && isset($after[0]) && $after[0] === "Z") {
                return false;
            }
            $cmd = @file_get_contents($dir . "/cmdline");
            if (is_string($cmd) && $cmd !== "") {
                $cmdText = str_replace("\0", " ", $cmd);
                if (strpos($cmdText, "cron/main.R") === false) {
                    return false;
                }
            }
            return true;
        };

        // 1. Release dataset_queue leases held by dead supervisor PIDs on this host
        $pdo = null;
        if ($myHost !== "" && is_readable($configFile) && is_readable($autoloadFile)) {
            require_once $autoloadFile;
            try {
                $y = \Symfony\Component\Yaml\Yaml::parseFile($configFile);
                $db = $y["default"]["database"] ?? [];
                $host = trim((string) ($db["host"] ?? "127.0.0.1"));
                $port = (int) ($db["port"] ?? 3306);
                $name = trim((string) ($db["dbname"] ?? ($db["name"] ?? ($db["database"] ?? ""))));
                $user = trim((string) ($db["user"] ?? ($db["username"] ?? "")));
                $pass = (string) ($db["password"] ?? ($db["pass"] ?? ""));
                if ($name !== "" && $user !== "" && $host !== "" && $host !== "PLACEHOLDER") {
                    $dsn = strtolower($host) === "localhost"
                        ? "mysql:host=localhost;dbname=" . $name . ";charset=utf8mb4"
                        : "mysql:host=" . $host . ";port=" . ($port > 0 ? $port : 3306) . ";dbname=" . $name . ";charset=utf8mb4";
                    $pdo = new \PDO($dsn, $user, $pass, [
                        \PDO::ATTR_TIMEOUT => 3,
                        \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
                        \PDO::ATTR_DEFAULT_FETCH_MODE => \PDO::FETCH_ASSOC,
                    ]);
                    $hasCol = $pdo->query("SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '\''dataset_queue'\'' AND COLUMN_NAME = '\''claimed_by'\''");
                    if ($hasCol && (int) $hasCol->fetchColumn() >= 1) {
                        $rows = $pdo->query("SELECT id, claimed_by FROM dataset_queue WHERE status IN (1, 3, 4, 8) AND claimed_by IS NOT NULL")->fetchAll();
                        $upd = $pdo->prepare("UPDATE dataset_queue SET claimed_by = NULL, claimed_at = NULL, heartbeat_at = NULL, lease_expires_at = NULL WHERE id = ? AND claimed_by = ? AND status IN (1, 3, 4, 8)");
                        foreach ($rows as $row) {
                            $claim = trim((string) ($row["claimed_by"] ?? ""));
                            if (preg_match("/^(.+):slot[0-9]+:pid([0-9]+)$/", $claim, $m) || preg_match("/^(.+):slot[0-9]+:([0-9]+)$/", $claim, $m)) {
                                if ($m[1] === $myHost && !$isLiveSupervisor((int) $m[2])) {
                                    $upd->execute([(int) $row["id"], $claim]);
                                    if ($upd->rowCount() > 0) {
                                        fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Released stale queue #" . (int) $row["id"] . " lease held by dead PID " . (int) $m[2] . "\n");
                                    }
                                }
                            }
                        }
                    }
                }
            } catch (\Throwable $e) {
                // Skip silently if database is temporarily down
            }
        }

        // 2. Reap orphaned isolated worker trees tagged with this exact RUNTIME_DIR
        $myPid = getmypid();
        $orphanPids = [];
        $orphanPgids = [];
        if ($runtimeDir !== "") {
            $entries = @scandir("/proc");
            if (is_array($entries)) {
                foreach ($entries as $entry) {
                    if (!ctype_digit($entry)) {
                        continue;
                    }
                    $pid = (int) $entry;
                    if ($pid <= 1 || $pid === $myPid) {
                        continue;
                    }
                    $envRaw = @file_get_contents("/proc/" . $pid . "/environ");
                    if (!is_string($envRaw) || strpos($envRaw, "PANDORA_ISOLATED_WORKER=1") === false) {
                        continue;
                    }
                    $vars = [];
                    foreach (explode("\0", $envRaw) as $pair) {
                        $eq = strpos($pair, "=");
                        if ($eq !== false) {
                            $vars[substr($pair, 0, $eq)] = substr($pair, $eq + 1);
                        }
                    }
                    if (($vars["PANDORA_ISOLATED_WORKER"] ?? "") !== "1") {
                        continue;
                    }
                    if (rtrim((string) ($vars["PANDORA_RUNTIME_PATH"] ?? ""), "/") !== $runtimeDir) {
                        continue;
                    }
                    $supPid = (int) ($vars["PANDORA_SUPERVISOR_PID"] ?? 0);
                    if ($supPid <= 1 || !$isLiveSupervisor($supPid)) {
                        $orphanPids[] = $pid;
                        $stat = @file_get_contents("/proc/" . $pid . "/stat");
                        if (is_string($stat) && preg_match("/\)\s+\S+\s+\d+\s+(\d+)/", $stat, $sm)) {
                            $pg = (int) $sm[1];
                            if ($pg > 1 && $pg !== $myPid) {
                                $orphanPgids[$pg] = true;
                            }
                        }
                    }
                }
            }
            if (!empty($orphanPids)) {
                foreach (array_keys($orphanPgids) as $pg) {
                    @exec("kill -15 -" . (int) $pg . " 2>/dev/null");
                }
                foreach ($orphanPids as $op) {
                    @exec("kill -15 " . (int) $op . " 2>/dev/null");
                }
                sleep(2);
                foreach (array_keys($orphanPgids) as $pg) {
                    @exec("kill -9 -" . (int) $pg . " 2>/dev/null");
                }
                foreach ($orphanPids as $op) {
                    if (is_dir("/proc/" . $op)) {
                        @exec("kill -9 " . (int) $op . " 2>/dev/null");
                    }
                }
                fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Reaped " . count($orphanPids) . " orphaned isolated ML worker process(es)\n");
            }
        }

        // 3. Remove dead-supervisor cron_step_* scratch directories older than 10 minutes
        $cronDataDir = $runtimeDir . "/cron_data";
        if ($runtimeDir !== "" && is_dir($cronDataDir) && !is_link($cronDataDir)) {
            $now = time();
            $dirs = @glob($cronDataDir . "/cron_step_*", GLOB_ONLYDIR);
            if (is_array($dirs)) {
                $removed = 0;
                foreach ($dirs as $d) {
                    if (is_link($d)) {
                        continue;
                    }
                    $mtime = @filemtime($d);
                    if ($mtime !== false && ($now - $mtime) < 600) {
                        continue;
                    }
                    if (preg_match("/_p([0-9]+)$/", basename($d), $pm) && $isLiveSupervisor((int) $pm[1])) {
                        continue;
                    }
                    $it = new \RecursiveIteratorIterator(
                        new \RecursiveDirectoryIterator($d, \FilesystemIterator::SKIP_DOTS),
                        \RecursiveIteratorIterator::CHILD_FIRST
                    );
                    foreach ($it as $f) {
                        if ($f->isLink() || $f->isFile()) {
                            @unlink($f->getPathname());
                        } elseif ($f->isDir()) {
                            @rmdir($f->getPathname());
                        }
                    }
                    if (@rmdir($d)) {
                        $removed++;
                    }
                }
                if ($removed > 0) {
                    fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Removed " . $removed . " orphaned cron_step scratch director(ies)\n");
                }
            }
        }

        // 4. Prune expired temp_artifacts + unreferenced plots_cache files (> 24h by default)
        $now = time();
        $plotsTtlMin = (int) getenv("PANDORA_PLOTS_CACHE_TTL_MIN");
        if ($plotsTtlMin < 60) {
            $plotsTtlMin = 1440;
        }
        $plotsCacheDir = $runtimeDir . "/plots_cache";
        if ($pdo instanceof \PDO && $runtimeDir !== "" && is_dir($plotsCacheDir) && !is_link($plotsCacheDir)) {
            try {
                $hasTa = $pdo->query("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '\''temp_artifacts'\''");
                $activeArtifacts = [];
                if ($hasTa && (int) $hasTa->fetchColumn() >= 1) {
                    $pdo->exec("DELETE FROM temp_artifacts WHERE expires_at <= NOW()");
                    $stAct = $pdo->query("SELECT file_path FROM temp_artifacts WHERE expires_at > NOW()");
                    if ($stAct) {
                        while (($fp = $stAct->fetchColumn()) !== false) {
                            $rp = realpath((string) $fp);
                            $activeArtifacts[$rp !== false ? $rp : (string) $fp] = true;
                        }
                    }
                }
                $cutoff = $now - ($plotsTtlMin * 60);
                $removedPlots = 0;
                $itPlots = new \RecursiveIteratorIterator(
                    new \RecursiveDirectoryIterator($plotsCacheDir, \FilesystemIterator::SKIP_DOTS),
                    \RecursiveIteratorIterator::CHILD_FIRST
                );
                foreach ($itPlots as $item) {
                    $path = $item->getPathname();
                    $base = $item->getFilename();
                    if ($base === "index.html" || $base === ".htaccess") {
                        continue;
                    }
                    if ($item->isLink()) {
                        continue;
                    }
                    $mtime = @filemtime($path);
                    if ($mtime === false || $mtime >= $cutoff) {
                        continue;
                    }
                    if ($item->isFile()) {
                        $rp = realpath($path);
                        $key = $rp !== false ? $rp : $path;
                        if (isset($activeArtifacts[$key])) {
                            continue;
                        }
                        if (@unlink($path)) {
                            $removedPlots++;
                        }
                    } elseif ($item->isDir()) {
                        @rmdir($path);
                    }
                }
                if ($removedPlots > 0) {
                    fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Removed " . $removedPlots . " expired file(s) from " . $plotsCacheDir . "\n");
                }
            } catch (\Throwable $e) {
                // Skip plots_cache pruning on transient DB/FS error
            }
        }

        // 5. Remove stale cron_data/<uid>/<queueID> working dirs for terminal/deleted queues (> 2h idle)
        if ($pdo instanceof \PDO && $runtimeDir !== "" && is_dir($cronDataDir) && !is_link($cronDataDir)) {
            try {
                $uidDirs = @glob($cronDataDir . "/*", GLOB_ONLYDIR);
                if (is_array($uidDirs)) {
                    $qStmt = $pdo->prepare("SELECT status FROM dataset_queue WHERE id = ? LIMIT 1");
                    $removedJobs = 0;
                    $jobCutoff = $now - 7200;
                    foreach ($uidDirs as $uidDir) {
                        if (is_link($uidDir) || !ctype_digit(basename($uidDir))) {
                            continue;
                        }
                        $qDirs = @glob($uidDir . "/*", GLOB_ONLYDIR);
                        if (!is_array($qDirs)) {
                            continue;
                        }
                        foreach ($qDirs as $qDir) {
                            $qidStr = basename($qDir);
                            if (is_link($qDir) || !ctype_digit($qidStr)) {
                                continue;
                            }
                            $activeSteps = @glob($cronDataDir . "/cron_step_q" . $qidStr . "_*", GLOB_ONLYDIR);
                            if (is_array($activeSteps) && count($activeSteps) > 0) {
                                continue;
                            }
                            $qStmt->execute([(int) $qidStr]);
                            $qStatus = $qStmt->fetchColumn();
                            // Terminal statuses per schema.sql: 2 = canceled, 5 = finished success, 6 = finished errors (or deleted row)
                            if ($qStatus !== false && !in_array((int) $qStatus, [2, 5, 6], true)) {
                                continue;
                            }
                            $newest = @filemtime($qDir) ?: 0;
                            $itScan = new \RecursiveIteratorIterator(
                                new \RecursiveDirectoryIterator($qDir, \FilesystemIterator::SKIP_DOTS),
                                \RecursiveIteratorIterator::CHILD_FIRST
                            );
                            $entries = [];
                            foreach ($itScan as $entry) {
                                $em = @filemtime($entry->getPathname());
                                if ($em !== false && $em > $newest) {
                                    $newest = $em;
                                }
                                $entries[] = $entry;
                            }
                            if ($newest >= $jobCutoff) {
                                continue;
                            }
                            foreach ($entries as $entry) {
                                if ($entry->isLink() || $entry->isFile()) {
                                    @unlink($entry->getPathname());
                                } elseif ($entry->isDir()) {
                                    @rmdir($entry->getPathname());
                                }
                            }
                            if (@rmdir($qDir)) {
                                $removedJobs++;
                            }
                        }
                        @rmdir($uidDir);
                    }
                    if ($removedJobs > 0) {
                        fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Removed " . $removedJobs . " stale completed cron_data queue director(ies)\n");
                    }
                }
            } catch (\Throwable $e) {
                // Skip cron_data job pruning on transient DB/FS error
            }
        }

        // 6 & 7. Prune stale worker_p* / Rtmp* inside $RUNTIME_DIR/tmp (dead PID or > 60m)
        //        and stale /tmp/Rtmp* owned by current UID (> 120m, zero open FDs / live processes)
        $isLivePid = static function (int $pid): bool {
            if ($pid <= 1) {
                return false;
            }
            $dir = "/proc/" . $pid;
            if (!is_dir($dir)) {
                return false;
            }
            $stat = @file_get_contents($dir . "/stat");
            if (!is_string($stat) || $stat === "") {
                return false;
            }
            $after = preg_replace("/^.*\)\s*/", "", $stat);
            if ($after !== null && isset($after[0]) && $after[0] === "Z") {
                return false;
            }
            return true;
        };

        $btime = 0;
        $procStatRaw = @file_get_contents("/proc/stat");
        if (is_string($procStatRaw) && preg_match("/^btime\s+(\d+)/m", $procStatRaw, $bm)) {
            $btime = (int) $bm[1];
        }

        $referencedPaths = [];
        $liveRStarts = [];
        $addRefPath = static function (string $p) use (&$referencedPaths): void {
            $p = rtrim(trim($p), "/");
            if ($p === "" || $p === "/" || $p === "/tmp") {
                return;
            }
            $referencedPaths[$p] = true;
            $rp = @realpath($p);
            if (is_string($rp) && $rp !== "" && $rp !== "/" && $rp !== "/tmp") {
                $referencedPaths[rtrim($rp, "/")] = true;
            }
        };

        $procEntries = @scandir("/proc");
        if (is_array($procEntries)) {
            foreach ($procEntries as $pe) {
                if (!ctype_digit($pe)) {
                    continue;
                }
                $p = (int) $pe;
                if ($p <= 1 || !$isLivePid($p)) {
                    continue;
                }
                $pDir = "/proc/" . $p;
                $cwdLink = @readlink($pDir . "/cwd");
                if (is_string($cwdLink) && (strpos($cwdLink, "Rtmp") !== false || strpos($cwdLink, "worker_p") !== false)) {
                    $addRefPath($cwdLink);
                }
                $fds = @scandir($pDir . "/fd");
                if (is_array($fds)) {
                    foreach ($fds as $fdName) {
                        if (!ctype_digit($fdName)) {
                            continue;
                        }
                        $target = @readlink($pDir . "/fd/" . $fdName);
                        if (is_string($target) && (strpos($target, "Rtmp") !== false || strpos($target, "worker_p") !== false)) {
                            $cleanTarget = preg_replace("/\s+\(deleted\)$/", "", $target);
                            if (is_string($cleanTarget)) {
                                $addRefPath($cleanTarget);
                            }
                        }
                    }
                }
                $envRaw = @file_get_contents($pDir . "/environ");
                if (is_string($envRaw) && (strpos($envRaw, "TMPDIR=") !== false || strpos($envRaw, "R_SESSION_TMPDIR=") !== false)) {
                    foreach (explode("\0", $envRaw) as $pair) {
                        if (strpos($pair, "TMPDIR=") === 0) {
                            $addRefPath(substr($pair, 7));
                        } elseif (strpos($pair, "R_SESSION_TMPDIR=") === 0) {
                            $addRefPath(substr($pair, 17));
                        }
                    }
                }
                $mapsRaw = @file_get_contents($pDir . "/maps");
                if (is_string($mapsRaw) && (strpos($mapsRaw, "/Rtmp") !== false || strpos($mapsRaw, "/worker_p") !== false)) {
                    if (preg_match_all("#(/[^\s]+/(?:Rtmp|worker_p)[^\s/]+)#", $mapsRaw, $mm)) {
                        foreach ($mm[1] as $mp) {
                            $addRefPath($mp);
                        }
                    }
                }
                if ($btime > 0) {
                    $cmdRaw = @file_get_contents($pDir . "/cmdline");
                    $cmdStr = is_string($cmdRaw) ? str_replace("\0", " ", $cmdRaw) : "";
                    if ($cmdStr !== "" && preg_match("#(?:^|/|\s)(?:R|Rscript)(?:\s|$)#", $cmdStr)) {
                        $stRaw = @file_get_contents($pDir . "/stat");
                        if (is_string($stRaw) && $stRaw !== "") {
                            $afterComm = preg_replace("/^.*\)\s*/", "", $stRaw);
                            $stParts = is_string($afterComm) ? preg_split("/\s+/", trim($afterComm)) : [];
                            if (is_array($stParts) && isset($stParts[19]) && ctype_digit($stParts[19])) {
                                $liveRStarts[] = $btime + intdiv((int) $stParts[19], 100);
                            }
                        }
                    }
                }
            }
        }

        $isDirReferenced = static function (string $dir) use (&$referencedPaths): bool {
            $cands = [rtrim($dir, "/")];
            $rp = @realpath($dir);
            if (is_string($rp) && $rp !== "") {
                $cands[] = rtrim($rp, "/");
            }
            foreach (array_unique($cands) as $cand) {
                if ($cand === "") {
                    continue;
                }
                if (isset($referencedPaths[$cand])) {
                    return true;
                }
                $prefix = $cand . "/";
                $plen = strlen($prefix);
                foreach ($referencedPaths as $ref => $_) {
                    if (strncmp($ref, $prefix, $plen) === 0) {
                        return true;
                    }
                }
            }
            return false;
        };

        $matchesLiveRSession = static function (string $dir) use (&$liveRStarts): bool {
            if (empty($liveRStarts)) {
                return false;
            }
            $ct = @filectime($dir);
            $mt = @filemtime($dir);
            foreach ($liveRStarts as $rStart) {
                if ($ct !== false && $ct >= ($rStart - 3) && $ct <= ($rStart + 15)) {
                    return true;
                }
                if ($mt !== false && $mt >= ($rStart - 3) && $mt <= ($rStart + 15)) {
                    return true;
                }
            }
            return false;
        };

        $dirNewestMtime = static function (string $dir): int {
            $newest = (int) (@filemtime($dir) ?: 0);
            try {
                $it = new \RecursiveIteratorIterator(
                    new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS),
                    \RecursiveIteratorIterator::SELF_FIRST
                );
                foreach ($it as $entry) {
                    if ($entry->isLink()) {
                        continue;
                    }
                    $em = @filemtime($entry->getPathname());
                    if ($em !== false && $em > $newest) {
                        $newest = (int) $em;
                    }
                }
            } catch (\Throwable $e) {
            }
            return $newest;
        };

        $removeDirTree = static function (string $dir): bool {
            if (is_link($dir) || !is_dir($dir)) {
                return false;
            }
            try {
                $it = new \RecursiveIteratorIterator(
                    new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS),
                    \RecursiveIteratorIterator::CHILD_FIRST
                );
                foreach ($it as $entry) {
                    $ep = $entry->getPathname();
                    if ($entry->isLink() || $entry->isFile()) {
                        @unlink($ep);
                    } elseif ($entry->isDir()) {
                        @rmdir($ep);
                    }
                }
                return @rmdir($dir);
            } catch (\Throwable $e) {
                return false;
            }
        };

        // 6. Prune stale worker_p* / Rtmp* inside $RUNTIME_DIR/tmp (dead PID or > 60m)
        $runtimeTmpDir = $runtimeDir . "/tmp";
        if ($runtimeDir !== "" && is_dir($runtimeTmpDir) && !is_link($runtimeTmpDir)) {
            $rtEntries = @scandir($runtimeTmpDir);
            if (is_array($rtEntries)) {
                $removedRtTmp = 0;
                foreach ($rtEntries as $rtName) {
                    if ($rtName === "." || $rtName === "..") {
                        continue;
                    }
                    $rtPath = $runtimeTmpDir . "/" . $rtName;
                    if (is_link($rtPath) || !is_dir($rtPath)) {
                        continue;
                    }
                    if (preg_match("/^worker_p([0-9]+)_/", $rtName, $wm)) {
                        $wPid = (int) $wm[1];
                        $pidDead = !$isLivePid($wPid);
                        $newest = $dirNewestMtime($rtPath);
                        if (($pidDead || ($now - $newest) > 3600) && !$isDirReferenced($rtPath)) {
                            if ($removeDirTree($rtPath)) {
                                $removedRtTmp++;
                            }
                        }
                    } elseif (strpos($rtName, "Rtmp") === 0) {
                        $newest = $dirNewestMtime($rtPath);
                        if (($now - $newest) > 3600 && !$isDirReferenced($rtPath) && !$matchesLiveRSession($rtPath)) {
                            if ($removeDirTree($rtPath)) {
                                $removedRtTmp++;
                            }
                        }
                    }
                }
                if ($removedRtTmp > 0) {
                    fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Removed " . $removedRtTmp . " stale scratch director(ies) from " . $runtimeTmpDir . "\n");
                }
            }
        }

        // 7. Prune stale /tmp/Rtmp* owned by current UID older than 120 minutes with zero open FDs/processes
        $myUid = function_exists("posix_geteuid") ? (int) posix_geteuid() : (int) (@fileowner("/proc/self") ?: -1);
        if ($myUid >= 0 && is_dir("/tmp") && !is_link("/tmp")) {
            $allowedUids = [$myUid => true];
            if ($myUid === 0 && (is_file("/.dockerenv") || getenv("IS_DOCKER") === "true") && function_exists("posix_getpwnam")) {
                $gpw = @posix_getpwnam("genular");
                if (is_array($gpw) && isset($gpw["uid"])) {
                    $allowedUids[(int) $gpw["uid"]] = true;
                }
            }
            $sysRtmps = @glob("/tmp/Rtmp*", GLOB_ONLYDIR);
            if (is_array($sysRtmps)) {
                $removedSysTmp = 0;
                foreach ($sysRtmps as $sysDir) {
                    if (is_link($sysDir) || !is_dir($sysDir)) {
                        continue;
                    }
                    $ownerUid = @fileowner($sysDir);
                    if ($ownerUid === false || !isset($allowedUids[(int) $ownerUid])) {
                        continue;
                    }
                    $newest = $dirNewestMtime($sysDir);
                    if (($now - $newest) <= 7200) {
                        continue;
                    }
                    if ($isDirReferenced($sysDir) || $matchesLiveRSession($sysDir)) {
                        continue;
                    }
                    if ($removeDirTree($sysDir)) {
                        $removedSysTmp++;
                    }
                }
                if ($removedSysTmp > 0) {
                    fwrite(STDOUT, "===> MAINTENANCE " . date("c") . " - Removed " . $removedSysTmp . " stale /tmp/Rtmp* director(ies)\n");
                }
            }
        }
    ' "$runtime_dir" "$config_file" "$autoload_file" || true
}

case "$RUNTIME_DIR" in
    ""|"/"|"/tmp"|"/var"|"/mnt"|"/home"|"/etc"|"/usr"|"/root")
        ;;
    /*)
        reap_orphaned_cron_state "$RUNTIME_DIR" "$APP_DIR_BACKEND"
        ;;
esac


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
