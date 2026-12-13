<?php

namespace PANDORA\PublicDatabases;

use \Medoo\Medoo;
use \Monolog\Logger;
use Noodlehaus\Config as Config;
use \PDO;

/**
 * Idempotent seeder & bundled-archive helper for PANDORA's default
 * Cross-Modality Immunology, Vaccinology & Biology Benchmark Atlas.
 *
 * Seed archives (<md5>.csv.tar.gz) and manifest.json ship inside
 * server/backend/resources/default_datasets/ so both upgraded and brand-new
 * offline/Docker/bare-metal installations come pre-populated automatically.
 */
class DefaultDatasetsSeeder
{
    const SETTING_SEEDED_KEY = 'default_datasets_seeded';

    /** @var Medoo */
    protected $database;

    /** @var Logger */
    protected $logger;

    /** @var Config */
    protected $Config;

    /** @var array|null */
    private static $cachedManifest = null;

    /** @var bool */
    private static $checkedAutoSeed = false;

    public function __construct(Medoo $database, Logger $logger, Config $Config)
    {
        $this->database = $database;
        $this->logger = $logger;
        $this->Config = $Config;
    }

    /**
     * Absolute directory containing manifest.json and <hash>.csv.tar.gz seed archives.
     */
    public static function getResourcesDir(): string
    {
        $candidate = __DIR__ . '/../../resources/default_datasets';
        $real = realpath($candidate);
        return ($real !== false) ? $real : $candidate;
    }

    /**
     * Loads and validates bundled default datasets manifest.json.
     *
     * @param bool $reload
     * @return array
     */
    public function getManifest(bool $reload = false): array
    {
        if (!$reload && is_array(self::$cachedManifest)) {
            return self::$cachedManifest;
        }
        $manifestPath = self::getResourcesDir() . '/manifest.json';
        if (!is_file($manifestPath) || !is_readable($manifestPath)) {
            return [];
        }
        $raw = @file_get_contents($manifestPath);
        if ($raw === false || $raw === '') {
            return [];
        }
        $decoded = json_decode($raw, true);
        if (!is_array($decoded)) {
            $this->logger->addWarning('DefaultDatasetsSeeder: invalid JSON in ' . $manifestPath);
            return [];
        }
        $items = isset($decoded['datasets']) && is_array($decoded['datasets']) ? $decoded['datasets'] : $decoded;
        $clean = [];
        foreach ($items as $entry) {
            if (!is_array($entry)) {
                continue;
            }
            $hash = isset($entry['hash']) ? strtolower(trim((string) $entry['hash'])) : '';
            if (!preg_match('/^[a-f0-9]{32}$/', $hash)) {
                continue;
            }
            $entry['hash'] = $hash;
            $clean[] = $entry;
        }
        self::$cachedManifest = $clean;
        return $clean;
    }

    /**
     * Returns bundled manifest entries indexed by lowercase 32-char MD5 hash.
     */
    public function getManifestByHash(): array
    {
        $indexed = [];
        foreach ($this->getManifest() as $entry) {
            $indexed[$entry['hash']] = $entry;
        }
        return $indexed;
    }

    /**
     * Resolves a bundled <hash>.csv.tar.gz path safely (strict MD5 regex guard).
     */
    public function resolveBundledArchivePath(string $hash): ?string
    {
        $hash = strtolower(trim($hash));
        if (!preg_match('/^[a-f0-9]{32}$/', $hash)) {
            return null;
        }
        $path = self::getResourcesDir() . '/' . $hash . '.csv.tar.gz';
        return (is_file($path) && is_readable($path)) ? $path : null;
    }

    /**
     * Copies a bundled seed archive into local Flysystem storage (<data_path>/datasets/)
     * with shared 0777/0666 permissions when local storage is active.
     */
    public function ensureStorageArchive(string $hash): bool
    {
        $bundled = $this->resolveBundledArchivePath($hash);
        if ($bundled === null) {
            return false;
        }

        $settings = $this->Config->get('settings');
        $s3Secret = $this->Config->get('default.storage.s3.secret');
        $isLocal = (is_array($settings) && (!empty($settings['is_docker']) || (array_key_exists('is_connected', $settings) && $settings['is_connected'] === false)))
            || !is_string($s3Secret) || trim($s3Secret) === '' || trim($s3Secret) === 'PLACEHOLDER';
        if (!$isLocal) {
            return false;
        }

        $localBase = trim((string) ($this->Config->get('default.storage.local.data_path') ?: ''));
        if ($localBase === '') {
            return false;
        }

        $cleanHash = strtolower(trim($hash));
        $dstDir = rtrim($localBase, '/') . '/datasets';
        if (!is_dir($dstDir)) {
            if (!is_dir($dstDir) && !@mkdir($dstDir, 02770, true) && !is_dir($dstDir)) {
                return false;
            }
            @chmod($dstDir, 02770);
        }

        $dstPath = $dstDir . '/' . $cleanHash . '.csv.tar.gz';
        $srcSize = @filesize($bundled);
        clearstatcache(true, $dstPath);
        if (!is_link($dstPath) && is_file($dstPath) && $srcSize !== false && @filesize($dstPath) === $srcSize) {
            return false;
        }

        $locksDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->Config, 'locks');
        $lockPath = $locksDir . '/seed_' . $cleanHash . '.lock';
        $lockFh = @fopen($lockPath, 'c');
        if ($lockFh === false) {
            return false;
        }
        @chmod($lockPath, 0660);

        try {
            if (!@flock($lockFh, LOCK_EX)) {
                return false;
            }
            clearstatcache(true, $dstPath);
            if (!is_link($dstPath) && is_file($dstPath) && $srcSize !== false && @filesize($dstPath) === $srcSize) {
                return false;
            }

            $tmpPath = $dstPath . '.tmp.' . getmypid() . '.' . bin2hex(random_bytes(4));
            if (!@copy($bundled, $tmpPath)) {
                @unlink($tmpPath);
                return false;
            }
            @chmod($tmpPath, 0660);
            if (!@rename($tmpPath, $dstPath)) {
                @unlink($tmpPath);
                return false;
            }
            @chmod($dstPath, 0660);
            return true;
        } finally {
            @flock($lockFh, LOCK_UN);
            @fclose($lockFh);
        }
    }

    /**
     * Ensures lightweight admin_settings table exists so we can record initial seeding state.
     */
    protected function ensureSettingsTable(): void
    {
        try {
            $this->database->pdo->exec("
                CREATE TABLE IF NOT EXISTS `admin_settings` (
                    `setting_key` VARCHAR(100) NOT NULL PRIMARY KEY,
                    `setting_value` TEXT NULL,
                    `updated_by` INT(11) NULL,
                    `updated` DATETIME NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
            ");
        } catch (\Throwable $e) {
            // Non-fatal: seeding still proceeds even if DB lacks CREATE privilege
            $this->logger->addWarning('DefaultDatasetsSeeder::ensureSettingsTable warning: ' . $e->getMessage());
        }
    }

    protected function markSeededFlag(): void
    {
        $this->ensureSettingsTable();
        try {
            $stmt = $this->database->pdo->prepare("
                INSERT INTO `admin_settings` (`setting_key`, `setting_value`, `updated_by`, `updated`)
                VALUES (:k, '1', NULL, NOW())
                ON DUPLICATE KEY UPDATE `setting_value` = '1', `updated` = NOW()
            ");
            $stmt->execute([':k' => self::SETTING_SEEDED_KEY]);
        } catch (\Throwable $e) {
            $this->logger->addWarning('DefaultDatasetsSeeder::markSeededFlag warning: ' . $e->getMessage());
        }
    }

    protected function hasSeededFlag(): bool
    {
        try {
            $stmt = $this->database->pdo->prepare("
                SELECT `setting_value` FROM `admin_settings` WHERE `setting_key` = :k LIMIT 1
            ");
            $stmt->execute([':k' => self::SETTING_SEEDED_KEY]);
            $val = $stmt->fetchColumn();
            return $val === '1';
        } catch (\Throwable $e) {
            return false;
        }
    }

    /**
     * Automatically seeds the default atlas once when an instance boots with an
     * empty public_databases table (e.g., fresh Docker or schema.sql import where
     * /init/{secret} has not been called yet). Respects admins who intentionally
     * clear the catalog afterwards because the seeded flag stays set until they
     * click "Sync Default Benchmark Atlas" in /admin.
     */
    public function ensureSeededOnceIfEmpty(): void
    {
        if (self::$checkedAutoSeed) {
            return;
        }
        self::$checkedAutoSeed = true;

        try {
            $count = (int) $this->database->pdo->query("SELECT COUNT(*) FROM `public_databases`")->fetchColumn();
            if ($count > 0) {
                return;
            }
            if ($this->hasSeededFlag()) {
                return;
            }
            $manifest = $this->getManifest();
            if (empty($manifest)) {
                return;
            }
            $res = $this->seedDefaults(false);
            $this->logger->addInfo(sprintf(
                'DefaultDatasetsSeeder: auto-seeded fresh catalog (%d inserted, %d archives synced)',
                (int) $res['inserted'],
                (int) $res['archives_synced']
            ));
        } catch (\Throwable $e) {
            $this->logger->addWarning('DefaultDatasetsSeeder::ensureSeededOnceIfEmpty warning: ' . $e->getMessage());
        }
    }

    /**
     * Strips any 4-byte UTF-8 characters so inserts into utf8mb3 public_databases
     * columns never trigger MySQL error 1366.
     */
    protected static function toUtf8Bmp(string $text): string
    {
        $cleaned = preg_replace('/[\x{10000}-\x{10FFFF}]/u', '', $text);
        return ($cleaned !== null) ? $cleaned : $text;
    }

    /**
     * Idempotently inserts/refreshes all bundled default benchmark datasets in
     * public_databases and syncs their .csv.tar.gz archives into local storage.
     *
     * @param bool $forceRefreshMetadata When true, updates metadata on existing rows matching bundled hashes.
     * @return array Summary counters.
     */
    public function seedDefaults(bool $forceRefreshMetadata = false): array
    {
        $manifest = $this->getManifest(true);
        $summary = [
            'total_in_manifest' => count($manifest),
            'inserted' => 0,
            'updated' => 0,
            'skipped' => 0,
            'archives_synced' => 0,
            'missing_archives' => 0,
        ];

        if (empty($manifest)) {
            return $summary;
        }

        $pdo = $this->database->pdo;
        $findByHash = $pdo->prepare("SELECT `id`, `example` FROM `public_databases` WHERE `hash` = :hash LIMIT 1");
        $insertStmt = $pdo->prepare("
            INSERT INTO `public_databases`
                (`uid`, `title`, `description`, `format`, `source`, `references`, `example`, `rows`, `columns`, `hash`, `sparsity`, `created`, `updated`)
            VALUES
                (NULL, :title, :description, :format, :source, :references, :example, :rows, :columns, :hash, :sparsity, NOW(), NOW())
        ");
        $updateStmt = $pdo->prepare("
            UPDATE `public_databases`
            SET `uid` = NULL,
                `title` = :title,
                `description` = :description,
                `format` = :format,
                `source` = :source,
                `references` = :references,
                `example` = :example,
                `rows` = :rows,
                `columns` = :columns,
                `sparsity` = :sparsity,
                `updated` = NOW()
            WHERE `id` = :id
        ");

        foreach ($manifest as $entry) {
            $hash = $entry['hash'];
            $bundledPath = $this->resolveBundledArchivePath($hash);
            if ($bundledPath === null) {
                $summary['missing_archives']++;
                continue;
            }

            if ($this->ensureStorageArchive($hash)) {
                $summary['archives_synced']++;
            }

            $params = [
                ':title' => mb_substr(self::toUtf8Bmp((string) ($entry['title'] ?? 'Untitled Dataset')), 0, 255, 'UTF-8'),
                ':description' => self::toUtf8Bmp((string) ($entry['description'] ?? '')),
                ':format' => self::toUtf8Bmp((string) ($entry['format'] ?? 'CSV (tabular)')),
                ':source' => self::toUtf8Bmp((string) ($entry['source'] ?? 'PANDORA Benchmark Atlas')),
                ':references' => self::toUtf8Bmp((string) ($entry['references'] ?? '')),
                ':example' => self::toUtf8Bmp((string) ($entry['example'] ?? '')),
                ':rows' => max(6, (int) ($entry['rows'] ?? 0)),
                ':columns' => max(6, (int) ($entry['columns'] ?? 0)),
                ':sparsity' => round((float) ($entry['sparsity'] ?? 0.0), 2),
            ];

            $findByHash->execute([':hash' => $hash]);
            $existing = $findByHash->fetch(PDO::FETCH_ASSOC);

            if (is_array($existing)) {
                $needsExample = trim((string) ($existing['example'] ?? '')) === '' && $params[':example'] !== '';
                if ($forceRefreshMetadata || $needsExample) {
                    $params[':id'] = (int) $existing['id'];
                    $updateStmt->execute($params);
                    $summary['updated']++;
                } else {
                    $summary['skipped']++;
                }
            } else {
                $params[':hash'] = $hash;
                $insertStmt->execute($params);
                $summary['inserted']++;
            }
        }

        if ($summary['inserted'] > 0 || $summary['updated'] > 0 || $summary['skipped'] > 0) {
            $this->markSeededFlag();
        }

        return $summary;
    }
}
