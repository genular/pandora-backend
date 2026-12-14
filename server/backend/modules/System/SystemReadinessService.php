<?php

namespace PANDORA\System;

use PANDORA\Helpers\Helpers;

/**
 * Evaluates unauthenticated service readiness for container startup orchestration
 * and the frontend authentication boot gate. Responses intentionally expose only
 * boolean component flags, aggregate loopback worker counts, and whitelisted static
 * stage labels (never filesystem paths, hostnames, credentials, versions, or tracebacks).
 */
class SystemReadinessService
{
    private const STAGE_LABELS = [
        'starting' => 'Initializing PANDORA services...',
        'frontend_build' => 'Building web interface for configured URL...',
        'storage' => 'Preparing persistent storage and database files...',
        'config' => 'Updating service configuration...',
        'database' => 'Starting database service...',
        'migrations' => 'Applying database schema migrations...',
        'workers' => 'Starting R compute and plotting workers...',
        'ready' => 'All core services are ready.',
    ];

    /**
     * Detect whether PHP is running inside a Docker container even when PHP-FPM
     * runs with clear_env = yes and strips IS_DOCKER from getenv().
     */
    public static function isDockerEnvironment(bool $settingsFlag = false): bool
    {
        if ($settingsFlag) {
            return true;
        }
        $candidates = [getenv('IS_DOCKER')];
        if (isset($_SERVER['IS_DOCKER'])) {
            $candidates[] = $_SERVER['IS_DOCKER'];
        }
        foreach ($candidates as $raw) {
            if (!is_string($raw)) {
                continue;
            }
            $val = strtolower(trim($raw));
            if ($val !== '' && $val !== '0' && $val !== 'false' && $val !== 'no') {
                return true;
            }
        }
        return @file_exists('/.dockerenv');
    }

    /**
     * Load config.yml without throwing if it is temporarily absent or mid-write during boot.
     */
    public static function loadConfigSafely(): ?\Noodlehaus\Config
    {
        $configPath = realpath(__DIR__ . '/../../../../config.yml');
        if ($configPath === false || is_link($configPath) || !is_file($configPath) || !is_readable($configPath)) {
            return null;
        }
        try {
            $raw = @file_get_contents($configPath);
            if (!is_string($raw) || trim($raw) === '') {
                return null;
            }
            return new \Noodlehaus\Config($configPath);
        } catch (\Throwable $e) {
            return null;
        }
    }

    /**
     * Emit a standalone 503 readiness payload when config.yml cannot yet be parsed by Slim.
     */
    public static function emitPreBootUnavailable(): void
    {
        $result = self::evaluate(null, true);
        if (!headers_sent()) {
            http_response_code(503);
            header('Content-Type: application/json; charset=utf-8');
            header('Cache-Control: no-store, no-cache, must-revalidate');
            header('Pragma: no-cache');
            header('Retry-After: 2');
            header('X-Content-Type-Options: nosniff');
            header('X-Frame-Options: DENY');
            header('Referrer-Policy: strict-origin-when-cross-origin');

            $frontendUrl = getenv('SERVER_FRONTEND_URL');
            if (!is_string($frontendUrl) || trim($frontendUrl) === '') {
                $frontendUrl = (isset($_SERVER['SERVER_FRONTEND_URL']) && is_string($_SERVER['SERVER_FRONTEND_URL']))
                    ? $_SERVER['SERVER_FRONTEND_URL']
                    : '';
            }
            $frontendUrl = rtrim(trim($frontendUrl), '/');
            if ($frontendUrl !== '' && preg_match('#\Ahttps?://[^\s/]+\z#i', $frontendUrl)) {
                header('Access-Control-Allow-Origin: ' . $frontendUrl);
                header('Access-Control-Allow-Credentials: true');
                header('Access-Control-Expose-Headers: Retry-After, Content-Disposition');
            }
        }
        if (strtoupper((string) ($_SERVER['REQUEST_METHOD'] ?? 'GET')) !== 'HEAD') {
            echo json_encode($result['payload']);
        }
    }

    /**
     * Evaluate live database connectivity, Docker bootstrap/migration state, and
     * concurrent loopback R Plumber worker availability.
     *
     * @return array{http_status: int, payload: array<string, mixed>}
     */
    public static function evaluate(?\Noodlehaus\Config $config = null, bool $isDocker = false): array
    {
        $docker = self::isDockerEnvironment($isDocker);
        $startupState = $docker ? self::readStartupState($config) : null;
        $storageDone = !$docker || ($startupState === null ? true : !empty($startupState['storage_done']));
        $configDone = !$docker || ($startupState === null ? ($config !== null) : !empty($startupState['config_done']));

        $storageEval = [
            'status' => 'ok',
            'circuit_breaker_open' => false,
            'min_free_mb' => 0,
        ];
        try {
            $rawStorage = StorageHealthService::evaluate($config, false);
            $storageEval = [
                'status' => (string) ($rawStorage['status'] ?? 'ok'),
                'circuit_breaker_open' => !empty($rawStorage['circuit_breaker_open']),
                'min_free_mb' => (int) ($rawStorage['min_free_mb'] ?? 0),
            ];
        } catch (\Throwable $ignored) {
        }

        if ($config === null) {
            $stage = $docker
                ? self::pickStage($startupState, ['starting', 'frontend_build', 'storage', 'config'], 'config')
                : 'config';
            return self::buildResponse(false, $stage, false, false, false, false, false, 0, 0, 0, 0, 0, 0, $storageEval);
        }

        $runtimeWritable = true;
        try {
            $rtPath = Helpers::resolveRuntimePath($config);
            $runtimeWritable = ($rtPath !== '' && is_dir($rtPath) && is_writable($rtPath));
        } catch (\Throwable $e) {
            $runtimeWritable = false;
        }

        $dbCheck = self::probeDatabase($config);
        $databaseOk = $dbCheck['ok'];
        $pdo = $dbCheck['pdo'];

        if (!$databaseOk) {
            $migrationsOk = false;
        } elseif ($docker) {
            if ($startupState !== null) {
                $migrationsOk = $storageDone && $configDone && !empty($startupState['migrations_done']);
            } else {
                $migrationsOk = self::probeSchemaReady($pdo);
            }
        } else {
            $migrationsOk = true;
        }
        $needsSetup = ($databaseOk && $migrationsOk) ? self::probeNeedsSetup($pdo) : false;
        $pdo = null;

        $targets = Helpers::resolveWorkerPoolTargets($config);
        $probe = Helpers::probeWorkerTargets($targets, 0.35);

        $analysisOnline = 0;
        $analysisTotal = 0;
        $plotsOnline = 0;
        $plotsTotal = 0;
        foreach ($probe['nodes'] as $node) {
            $service = $node['service'] ?? '';
            $isOnline = !empty($node['online']);
            if ($service === 'analysis') {
                $analysisTotal++;
                if ($isOnline) {
                    $analysisOnline++;
                }
            } elseif ($service === 'plots') {
                $plotsTotal++;
                if ($isOnline) {
                    $plotsOnline++;
                }
            }
        }

        $analysisOk = $analysisTotal > 0 ? ($analysisOnline >= 1) : true;
        $plotsOk = $plotsTotal > 0 ? ($plotsOnline >= 1) : true;
        // Keep /ready HTTP 200 on storage warning or critical (circuit breaker open) so the SPA loads
        // and can surface DISK_FULL alerts; only mark unready if runtime storage is completely unwritable.
        $ready = $storageDone && $runtimeWritable && $configDone && $databaseOk && $migrationsOk && $analysisOk && $plotsOk;

        if ($ready) {
            $stage = 'ready';
        } elseif (($docker && !$storageDone) || !$runtimeWritable) {
            $stage = self::pickStage($startupState, ['starting', 'frontend_build', 'storage'], 'storage');
        } elseif ($docker && !$configDone) {
            $stage = 'config';
        } elseif (!$databaseOk) {
            $stage = 'database';
        } elseif (!$migrationsOk) {
            $stage = 'migrations';
        } else {
            $stage = 'workers';
        }

        return self::buildResponse(
            $ready,
            $stage,
            $needsSetup,
            $databaseOk,
            $migrationsOk,
            $analysisOk,
            $plotsOk,
            (int) $probe['online_count'],
            (int) $probe['total_count'],
            $analysisOnline,
            $analysisTotal,
            $plotsOnline,
            $plotsTotal,
            $storageEval
        );
    }

    /**
     * @param array{status: string, circuit_breaker_open: bool, min_free_mb: int} $storageCheck
     * @return array{http_status: int, payload: array<string, mixed>}
     */
    private static function buildResponse(
        bool $ready,
        string $stage,
        bool $needsSetup,
        bool $databaseOk,
        bool $migrationsOk,
        bool $analysisOk,
        bool $plotsOk,
        int $online,
        int $total,
        int $analysisOnline,
        int $analysisTotal,
        int $plotsOnline,
        int $plotsTotal,
        array $storageCheck = ['status' => 'ok', 'circuit_breaker_open' => false, 'min_free_mb' => 0]
    ): array {
        $safeStage = isset(self::STAGE_LABELS[$stage]) ? $stage : 'starting';
        return [
            'http_status' => $ready ? 200 : 503,
            'payload' => [
                'ready' => $ready,
                'stage' => $safeStage,
                'label' => self::STAGE_LABELS[$safeStage],
                'needs_setup' => $needsSetup,
                'services' => [
                    'database' => $databaseOk,
                    'migrations' => $migrationsOk,
                    'analysis' => $analysisOk,
                    'plots' => $plotsOk,
                ],
                'checks' => [
                    'storage' => [
                        'status' => (string) ($storageCheck['status'] ?? 'ok'),
                        'circuit_breaker_open' => !empty($storageCheck['circuit_breaker_open']),
                        'min_free_mb' => (int) ($storageCheck['min_free_mb'] ?? 0),
                    ],
                ],
                'workers' => [
                    'online' => $online,
                    'total' => $total,
                    'analysis_online' => $analysisOnline,
                    'analysis_total' => $analysisTotal,
                    'plots_online' => $plotsOnline,
                    'plots_total' => $plotsTotal,
                ],
            ],
        ];
    }

    /**
     * @param array<string, mixed>|null $state
     * @param string[] $allowed
     */
    private static function pickStage(?array $state, array $allowed, string $fallback): string
    {
        $raw = (is_array($state) && isset($state['stage']) && is_string($state['stage']))
            ? trim($state['stage'])
            : '';
        if ($raw !== '' && in_array($raw, $allowed, true) && isset(self::STAGE_LABELS[$raw])) {
            return $raw;
        }
        return $fallback;
    }

    /**
     * Read Docker bootstrap milestone JSON written atomically by entrypoint.sh and prepare_docker_storage.sh.
     *
     * @return array<string, mixed>|null
     */
    private static function readStartupState(?\Noodlehaus\Config $config): ?array
    {
        $candidates = [];
        if ($config !== null) {
            $runtimePath = rtrim(Helpers::resolveRuntimePath($config), '/');
            if ($runtimePath !== '') {
                $candidates[] = $runtimePath . '/startup_state.json';
            }
        }
        $candidates[] = '/mnt/usrdata/runtime/startup_state.json';
        $candidates[] = '/mnt/runtime/startup_state.json';

        $seen = [];
        foreach ($candidates as $path) {
            if (isset($seen[$path])) {
                continue;
            }
            $seen[$path] = true;
            if (is_link($path) || !is_file($path) || !is_readable($path)) {
                continue;
            }
            $raw = @file_get_contents($path);
            if (!is_string($raw) || trim($raw) === '') {
                continue;
            }
            $decoded = json_decode($raw, true);
            if (is_array($decoded)) {
                return $decoded;
            }
        }
        return null;
    }

    /**
     * Short-timeout direct PDO ping so unready MariaDB instances never block PHP-FPM workers
     * or leak connection details.
     *
     * @return array{ok: bool, pdo: ?\PDO}
     */
    private static function probeDatabase(\Noodlehaus\Config $config): array
    {
        $host = trim((string) $config->get('default.database.host', ''));
        $port = $config->get('default.database.port', 3306);
        $dbname = trim((string) $config->get('default.database.dbname', ''));
        $user = trim((string) $config->get('default.database.user', ''));
        $password = (string) $config->get('default.database.password', '');

        if (
            $host === '' || $host === 'PLACEHOLDER' ||
            $dbname === '' || $dbname === 'PLACEHOLDER' ||
            $user === '' || $user === 'PLACEHOLDER'
        ) {
            return ['ok' => false, 'pdo' => null];
        }

        if (strtolower($host) === 'localhost') {
            $dsn = 'mysql:host=localhost;dbname=' . $dbname . ';charset=utf8mb4';
        } else {
            $portInt = (is_numeric($port) && (int) $port > 0 && (int) $port <= 65535) ? (int) $port : 3306;
            $dsn = 'mysql:host=' . $host . ';port=' . $portInt . ';dbname=' . $dbname . ';charset=utf8mb4';
        }

        try {
            $pdo = new \PDO($dsn, $user, $password, [
                \PDO::ATTR_TIMEOUT => 2,
                \PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
                \PDO::ATTR_DEFAULT_FETCH_MODE => \PDO::FETCH_NUM,
                \PDO::ATTR_PERSISTENT => false,
            ]);
            $stmt = $pdo->query('SELECT 1');
            $ok = ($stmt !== false && (int) $stmt->fetchColumn() === 1);
            return ['ok' => $ok, 'pdo' => $ok ? $pdo : null];
        } catch (\Throwable $e) {
            return ['ok' => false, 'pdo' => null];
        }
    }

    /**
     * Fallback schema readiness check when running in Docker without startup_state.json.
     */
    private static function probeSchemaReady(?\PDO $pdo): bool
    {
        if ($pdo === null) {
            return false;
        }
        try {
            $sql = "SELECT COUNT(*) FROM information_schema.COLUMNS "
                . "WHERE TABLE_SCHEMA = DATABASE() "
                . "AND ((TABLE_NAME = 'dataset_queue' AND COLUMN_NAME = 'claimed_by') "
                . "OR (TABLE_NAME = 'models_packages' AND COLUMN_NAME = 'survival'))";
            $stmt = $pdo->query($sql);
            return $stmt !== false && (int) $stmt->fetchColumn() >= 2;
        } catch (\Throwable $e) {
            return false;
        }
    }

    /**
     * Return true only on a fresh installation with zero rows in `users`.
     * Never exposes user counts or account metadata.
     */
    private static function probeNeedsSetup(?\PDO $pdo): bool
    {
        if ($pdo === null) {
            return false;
        }
        try {
            $stmt = $pdo->query('SELECT 1 FROM `users` LIMIT 1');
            return $stmt !== false && $stmt->fetchColumn() === false;
        } catch (\Throwable $e) {
            return false;
        }
    }
}
