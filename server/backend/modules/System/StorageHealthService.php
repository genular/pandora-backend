<?php

namespace PANDORA\System;

use PANDORA\Helpers\Helpers;

/**
 * Free-bytes-driven storage health evaluator, ENOSPC circuit breaker, and inline
 * emergency LRU cache trimmer.
 *
 * Thresholds are intentionally evaluated against free bytes per distinct filesystem
 * device (never raw Use% alone, so multi-terabyte lab volumes with terabytes free
 * do not false-trip).
 */
class StorageHealthService
{
    public const DEFAULT_WARN_MB = 5120;        // 5 GiB soft warning + inline LRU trim
    public const DEFAULT_CRITICAL_MB = 2048;    // 2 GiB hard circuit-breaker floor
    public const DEFAULT_PLOTS_CACHE_MAX_MB = 8192;
    public const DEFAULT_EXTRACT_CACHE_MAX_MB = 4096;
    public const DEFAULT_PHP_CACHE_MAX_MB = 512;

    /**
     * Resolve configured storage limits from config.yml and environment overrides.
     *
     * @param \Noodlehaus\Config|null $config
     * @return array<string, int>
     */
    public static function getLimits(?\Noodlehaus\Config $config = null): array
    {
        $cfgLimits = ($config !== null) ? $config->get('default.storage.limits', []) : [];
        if (!is_array($cfgLimits)) {
            $cfgLimits = [];
        }

        $resolveMb = static function (string $envName, string $cfgKey, int $default, int $min, int $max) use ($cfgLimits): int {
            $raw = getenv($envName);
            if (($raw === false || trim((string) $raw) === '') && isset($_SERVER[$envName])) {
                $raw = $_SERVER[$envName];
            }
            if (is_string($raw) && preg_match('/^\d+$/', trim($raw))) {
                $val = (int) trim($raw);
            } elseif (isset($cfgLimits[$cfgKey]) && is_numeric($cfgLimits[$cfgKey])) {
                $val = (int) $cfgLimits[$cfgKey];
            } else {
                $val = $default;
            }
            return max($min, min($max, $val));
        };

        $criticalMb = $resolveMb('PANDORA_DISK_MIN_FREE_CRITICAL_MB', 'disk_min_free_critical_mb', self::DEFAULT_CRITICAL_MB, 64, 1048576);
        $warnMb = $resolveMb('PANDORA_DISK_MIN_FREE_WARN_MB', 'disk_min_free_warn_mb', self::DEFAULT_WARN_MB, $criticalMb, 2097152);
        $plotsMaxMb = $resolveMb('PANDORA_PLOTS_CACHE_MAX_MB', 'plots_cache_max_mb', self::DEFAULT_PLOTS_CACHE_MAX_MB, 128, 1048576);
        $extractMaxMb = $resolveMb('PANDORA_EXTRACT_CACHE_MAX_MB', 'extract_cache_max_mb', self::DEFAULT_EXTRACT_CACHE_MAX_MB, 128, 1048576);
        $phpCacheMaxMb = $resolveMb('PANDORA_PHP_CACHE_MAX_MB', 'php_cache_max_mb', self::DEFAULT_PHP_CACHE_MAX_MB, 32, 65536);

        return [
            'warn_mb' => $warnMb,
            'critical_mb' => $criticalMb,
            'warn_bytes' => $warnMb * 1024 * 1024,
            'critical_bytes' => $criticalMb * 1024 * 1024,
            'plots_cache_max_mb' => $plotsMaxMb,
            'plots_cache_max_bytes' => $plotsMaxMb * 1024 * 1024,
            'extract_cache_max_mb' => $extractMaxMb,
            'extract_cache_max_bytes' => $extractMaxMb * 1024 * 1024,
            'php_cache_max_mb' => $phpCacheMaxMb,
            'php_cache_max_bytes' => $phpCacheMaxMb * 1024 * 1024,
        ];
    }

    /**
     * Collect monitored mount roots deduplicated by filesystem device ID (`stat()['dev']`).
     *
     * @param \Noodlehaus\Config|null $config
     * @return array<int, array<string, mixed>>
     */
    public static function evaluateMounts(?\Noodlehaus\Config $config = null): array
    {
        $limits = self::getLimits($config);
        $candidates = [];

        if ($config !== null) {
            $dataPath = (string) $config->get('default.storage.local.data_path', '');
            if ($dataPath !== '' && stripos($dataPath, 'PLACEHOLDER') !== 0) {
                $candidates['data'] = $dataPath;
            }
            $runtimePath = Helpers::resolveRuntimePath($config);
            if ($runtimePath !== '') {
                $candidates['runtime'] = $runtimePath;
            }
        } else {
            if (is_dir('/mnt/usrdata')) {
                $candidates['data'] = '/mnt/usrdata';
            } elseif (is_dir('/mnt/data')) {
                $candidates['data'] = '/mnt/data';
            }
            if (is_dir('/mnt/usrdata/runtime')) {
                $candidates['runtime'] = '/mnt/usrdata/runtime';
            } elseif (is_dir('/mnt/runtime')) {
                $candidates['runtime'] = '/mnt/runtime';
            }
        }

        $tmpDir = sys_get_temp_dir();
        if (is_string($tmpDir) && $tmpDir !== '') {
            $candidates['tmp'] = $tmpDir;
        }
        foreach (['/mnt/usrdata/mysql', '/var/lib/mysql'] as $mysqlDir) {
            if (@is_dir($mysqlDir) && @is_readable($mysqlDir)) {
                $candidates['mysql'] = $mysqlDir;
                break;
            }
        }

        $byDev = [];
        foreach ($candidates as $role => $rawPath) {
            $probe = self::resolveExistingDir($rawPath);
            if ($probe === null) {
                continue;
            }
            $st = @stat($probe);
            $devKey = (is_array($st) && isset($st['dev'])) ? (string) $st['dev'] : ('path:' . $probe);
            if (isset($byDev[$devKey])) {
                $byDev[$devKey]['roles'][] = $role;
                continue;
            }

            $free = @disk_free_space($probe);
            $total = @disk_total_space($probe);
            if ($free === false || $total === false || $total <= 0) {
                continue;
            }

            $freeBytes = (int) floor($free);
            $totalBytes = (int) floor($total);
            $usedBytes = max(0, $totalBytes - $freeBytes);
            $usedPct = $totalBytes > 0 ? round(($usedBytes / $totalBytes) * 100, 1) : 0.0;

            $status = 'ok';
            if ($freeBytes < $limits['critical_bytes']) {
                $status = 'critical';
            } elseif ($freeBytes < $limits['warn_bytes']) {
                $status = 'warning';
            }

            $byDev[$devKey] = [
                'roles' => [$role],
                'path' => $probe,
                'free_bytes' => $freeBytes,
                'total_bytes' => $totalBytes,
                'used_bytes' => $usedBytes,
                'used_percent' => $usedPct,
                'free_mb' => (int) floor($freeBytes / 1048576),
                'status' => $status,
            ];
        }

        return array_values($byDev);
    }

    /**
     * Summarize overall storage health (public-safe summary + detailed breakdown).
     *
     * @param \Noodlehaus\Config|null $config
     * @param bool $includeCacheSizes
     * @return array<string, mixed>
     */
    public static function evaluate(?\Noodlehaus\Config $config = null, bool $includeCacheSizes = false): array
    {
        $limits = self::getLimits($config);
        $mounts = self::evaluateMounts($config);
        $overall = 'ok';
        $minFreeBytes = null;

        foreach ($mounts as $m) {
            if ($minFreeBytes === null || $m['free_bytes'] < $minFreeBytes) {
                $minFreeBytes = $m['free_bytes'];
            }
            if ($m['status'] === 'critical') {
                $overall = 'critical';
            } elseif ($m['status'] === 'warning' && $overall !== 'critical') {
                $overall = 'warning';
            }
        }

        $result = [
            'status' => $overall,
            'circuit_breaker_open' => ($overall === 'critical'),
            'min_free_bytes' => $minFreeBytes ?? 0,
            'min_free_mb' => $minFreeBytes !== null ? (int) floor($minFreeBytes / 1048576) : 0,
            'warn_mb' => $limits['warn_mb'],
            'critical_mb' => $limits['critical_mb'],
            'mounts' => $mounts,
        ];

        if ($includeCacheSizes && $config !== null) {
            $runtimePath = Helpers::resolveRuntimePath($config);
            $result['caches'] = [
                'plots_cache_bytes' => self::computeDirectoryBytes($runtimePath . '/plots_cache'),
                'plots_cache_max_bytes' => $limits['plots_cache_max_bytes'],
                'extract_bytes' => self::computeDirectoryBytes($runtimePath . '/extract'),
                'downloads_bytes' => self::computeDirectoryBytes($runtimePath . '/downloads'),
                'extract_cache_max_bytes' => $limits['extract_cache_max_bytes'],
                'cron_data_bytes' => self::computeDirectoryBytes($runtimePath . '/cron_data'),
                'php_cache_bytes' => self::computeDirectoryBytes($runtimePath . '/php_cache'),
                'php_cache_max_bytes' => $limits['php_cache_max_bytes'],
            ];
        }

        return $result;
    }

    /**
     * Guard write operations (uploads, imports, pre-analysis, queue start) against ENOSPC.
     * Triggers an inline fast LRU cache eviction if below soft warning or incoming need.
     *
     * @param \Noodlehaus\Config $config
     * @param int $estimatedRequiredBytes Extra headroom bytes needed for the incoming operation
     * @param string $operation Label for telemetry
     * @return array<string, mixed> ['allowed' => bool, 'status' => string, 'freeBytes' => int, 'requiredBytes' => int, 'trimmedBytes' => int, ...]
     */
    public static function checkWritableCapacity(\Noodlehaus\Config $config, int $estimatedRequiredBytes = 0, string $operation = 'write'): array
    {
        $limits = self::getLimits($config);
        $requiredBytes = max($limits['critical_bytes'], $limits['critical_bytes'] + max(0, $estimatedRequiredBytes));
        $eval = self::evaluate($config, false);
        $trimmedBytes = 0;

        if ($eval['status'] !== 'ok' || $eval['min_free_bytes'] < $requiredBytes) {
            $emergency = ($eval['min_free_bytes'] < $requiredBytes);
            $trimmedBytes = self::trimRuntimeCaches($config, $emergency, max(0, $requiredBytes - $eval['min_free_bytes']));
            if ($trimmedBytes > 0) {
                $eval = self::evaluate($config, false);
            }
        }

        $allowed = ($eval['min_free_bytes'] >= $requiredBytes) && ($eval['status'] !== 'critical');

        return [
            'allowed' => $allowed,
            'status' => $allowed ? $eval['status'] : 'critical',
            'errorCode' => $allowed ? null : 'DISK_FULL',
            'operation' => $operation,
            'freeBytes' => (int) $eval['min_free_bytes'],
            'freeMb' => (int) $eval['min_free_mb'],
            'requiredBytes' => (int) $requiredBytes,
            'requiredMb' => (int) ceil($requiredBytes / 1048576),
            'trimmedBytes' => (int) $trimmedBytes,
            'message' => $allowed
                ? ''
                : sprintf(
                    'Insufficient free disk space to safely complete this %s (%d MiB free, %d MiB required). Please delete unused files or contact your administrator.',
                    $operation,
                    (int) $eval['min_free_mb'],
                    (int) ceil($requiredBytes / 1048576)
                ),
        ];
    }

    /**
     * Build a standardized HTTP 507 Insufficient Storage response payload.
     *
     * @param array<string, mixed> $check
     * @return array<string, mixed>
     */
    public static function buildErrorPayload(array $check): array
    {
        return [
            'success' => false,
            'status' => false,
            'errorCode' => 'DISK_FULL',
            'message' => $check['message'] ?? 'Insufficient free disk space on server.',
            'freeBytes' => (int) ($check['freeBytes'] ?? 0),
            'requiredBytes' => (int) ($check['requiredBytes'] ?? 0),
            'freeMb' => (int) ($check['freeMb'] ?? 0),
            'requiredMb' => (int) ($check['requiredMb'] ?? 0),
        ];
    }

    /**
     * Synchronous inline LRU cache trim across runtime caches (skips active .tmp.* and fresh <5m files unless emergency).
     *
     * @param \Noodlehaus\Config $config
     * @param bool $emergency Aggressive trim down to 25% budget to reclaim headroom immediately
     * @param int $targetReclaimBytes Minimum bytes to try to reclaim if > 0
     * @return int Reclaimed bytes
     */
    public static function trimRuntimeCaches(\Noodlehaus\Config $config, bool $emergency = false, int $targetReclaimBytes = 0): int
    {
        $runtimePath = Helpers::resolveRuntimePath($config);
        if ($runtimePath === '' || !is_dir($runtimePath) || is_link($runtimePath)) {
            return 0;
        }
        $limits = self::getLimits($config);
        $reclaimed = 0;
        $minAgeSec = $emergency ? 60 : 300;

        $targets = [
            ['dir' => $runtimePath . '/php_cache', 'cap' => $emergency ? (int) ($limits['php_cache_max_bytes'] / 4) : $limits['php_cache_max_bytes']],
            ['dir' => $runtimePath . '/extract', 'cap' => $emergency ? (int) ($limits['extract_cache_max_bytes'] / 4) : $limits['extract_cache_max_bytes']],
            ['dir' => $runtimePath . '/downloads', 'cap' => $emergency ? (int) ($limits['extract_cache_max_bytes'] / 4) : $limits['extract_cache_max_bytes']],
            ['dir' => $runtimePath . '/plots_cache', 'cap' => $emergency ? (int) ($limits['plots_cache_max_bytes'] / 4) : $limits['plots_cache_max_bytes']],
        ];

        foreach ($targets as $t) {
            if (!is_dir($t['dir']) || is_link($t['dir'])) {
                continue;
            }
            $needMore = ($targetReclaimBytes > 0 && $reclaimed < $targetReclaimBytes)
                ? ($targetReclaimBytes - $reclaimed)
                : 0;
            $reclaimed += self::evictDirectoryLru($t['dir'], $t['cap'], $minAgeSec, $needMore);
        }

        return $reclaimed;
    }

    /**
     * Evict oldest-mtime files from a runtime cache directory until size <= capBytes
     * (and optional extra reclaim goal is met).
     */
    public static function evictDirectoryLru(string $dir, int $capBytes, int $minAgeSec = 300, int $extraReclaimBytes = 0): int
    {
        if (!is_dir($dir) || is_link($dir)) {
            return 0;
        }
        $now = time();
        $files = [];
        $totalBytes = 0;

        try {
            $it = new \RecursiveIteratorIterator(
                new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS),
                \RecursiveIteratorIterator::LEAVES_ONLY
            );
            foreach ($it as $entry) {
                if (!$entry->isFile() || $entry->isLink()) {
                    continue;
                }
                $name = $entry->getFilename();
                if ($name === 'index.html' || $name === '.htaccess' || strpos($name, '.tmp.') !== false) {
                    continue;
                }
                $size = (int) $entry->getSize();
                $mtime = (int) $entry->getMTime();
                $totalBytes += $size;
                if (($now - $mtime) >= $minAgeSec) {
                    $files[] = [
                        'path' => $entry->getPathname(),
                        'mtime' => $mtime,
                        'size' => $size,
                    ];
                }
            }
        } catch (\Throwable $e) {
            return 0;
        }

        $excess = max(0, $totalBytes - max(0, $capBytes));
        $toFree = max($excess, $extraReclaimBytes);
        if ($toFree <= 0 || empty($files)) {
            return 0;
        }

        usort($files, static function (array $a, array $b): int {
            return $a['mtime'] <=> $b['mtime'];
        });

        $freed = 0;
        foreach ($files as $f) {
            if ($freed >= $toFree) {
                break;
            }
            if (@unlink($f['path'])) {
                $freed += $f['size'];
            }
        }

        return $freed;
    }

    private static function computeDirectoryBytes(string $dir): int
    {
        if (!is_dir($dir) || is_link($dir)) {
            return 0;
        }
        $bytes = 0;
        try {
            $it = new \RecursiveIteratorIterator(
                new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS),
                \RecursiveIteratorIterator::LEAVES_ONLY
            );
            foreach ($it as $entry) {
                if ($entry->isFile() && !$entry->isLink()) {
                    $bytes += (int) $entry->getSize();
                }
            }
        } catch (\Throwable $e) {
            return $bytes;
        }
        return $bytes;
    }

    private static function resolveExistingDir(string $path): ?string
    {
        $cur = rtrim($path, '/');
        if ($cur === '') {
            $cur = '/';
        }
        for ($i = 0; $i < 8; $i++) {
            if (@is_dir($cur)) {
                return $cur;
            }
            $parent = dirname($cur);
            if ($parent === $cur || $parent === '') {
                break;
            }
            $cur = $parent;
        }
        return null;
    }
}
