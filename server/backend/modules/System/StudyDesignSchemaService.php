<?php

namespace PANDORA\System;

/**
 * Idempotent lazy schema guard for study-design metadata columns and live
 * per-model/queue telemetry columns + index. Mirrors AuthSecurityService.
 */
class StudyDesignSchemaService {
    /** @var bool */
    private static $ensured = false;

    /**
     * Ensure required additive columns and indexes exist. Safe to invoke
     * multiple times per PHP process; failures on restricted DB users are
     * logged once without crashing read paths.
     *
     * @param \PDO|null $pdo
     * @return void
     */
    public static function ensureSchema($pdo) {
        if (self::$ensured || !($pdo instanceof \PDO)) {
            return;
        }
        self::$ensured = true;

        try {
            $columns = [
                [
                    'table' => 'dataset_queue',
                    'column' => 'progress_json',
                    'ddl' => "ALTER TABLE `dataset_queue` ADD COLUMN `progress_json` longtext DEFAULT NULL COMMENT 'Live JSON telemetry snapshot written by cron/main.R' AFTER `processing_time`",
                ],
                [
                    'table' => 'dataset_queue',
                    'column' => 'claimed_by',
                    'ddl' => "ALTER TABLE `dataset_queue` ADD COLUMN `claimed_by` varchar(128) DEFAULT NULL COMMENT 'Active cron worker identity host:slotN:pid'",
                ],
                [
                    'table' => 'dataset_queue',
                    'column' => 'claimed_at',
                    'ddl' => "ALTER TABLE `dataset_queue` ADD COLUMN `claimed_at` datetime DEFAULT NULL COMMENT 'Timestamp when active worker lease was acquired'",
                ],
                [
                    'table' => 'dataset_queue',
                    'column' => 'heartbeat_at',
                    'ddl' => "ALTER TABLE `dataset_queue` ADD COLUMN `heartbeat_at` datetime DEFAULT NULL COMMENT 'Last cron worker lease heartbeat'",
                ],
                [
                    'table' => 'dataset_queue',
                    'column' => 'lease_expires_at',
                    'ddl' => "ALTER TABLE `dataset_queue` ADD COLUMN `lease_expires_at` datetime DEFAULT NULL COMMENT 'Lease expiry after which another cron slot may reclaim'",
                ],
                [
                    'table' => 'dataset_resamples',
                    'column' => 'group_column',
                    'ddl' => "ALTER TABLE `dataset_resamples` ADD COLUMN `group_column` varchar(255) DEFAULT NULL COMMENT 'Original display name of Subject/Donor grouping column if set' AFTER `problemType`",
                ],
                [
                    'table' => 'dataset_resamples',
                    'column' => 'batch_column',
                    'ddl' => "ALTER TABLE `dataset_resamples` ADD COLUMN `batch_column` varchar(255) DEFAULT NULL COMMENT 'Original display name of train-only batch adjustment column if set' AFTER `group_column`",
                ],
                [
                    'table' => 'dataset_resamples',
                    'column' => 'batch_method',
                    'ddl' => "ALTER TABLE `dataset_resamples` ADD COLUMN `batch_method` varchar(32) DEFAULT NULL COMMENT 'none|eb_combat|location_only|ols_residualize|combat_plus_ols' AFTER `batch_column`",
                ],
                [
                    'table' => 'dataset_resamples',
                    'column' => 'time_column',
                    'ddl' => "ALTER TABLE `dataset_resamples` ADD COLUMN `time_column` varchar(255) DEFAULT NULL COMMENT 'Original display name of longitudinal timepoint column if tagged' AFTER `batch_method`",
                ],
                [
                    'table' => 'dataset_resamples',
                    'column' => 'attempt_count',
                    'ddl' => "ALTER TABLE `dataset_resamples` ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0 COMMENT 'Number of isolated preprocessing/RFE execution attempts'",
                ],
                [
                    'table' => 'models',
                    'column' => 'started_at',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `started_at` datetime DEFAULT NULL COMMENT 'Timestamp when model fit started' AFTER `error`",
                ],
                [
                    'table' => 'models',
                    'column' => 'stage',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `stage` varchar(32) DEFAULT NULL COMMENT 'queued|loading|training|evaluating|saving|done|failed|skipped' AFTER `started_at`",
                ],
                [
                    'table' => 'models',
                    'column' => 'error_code',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `error_code` varchar(64) DEFAULT NULL COMMENT 'Normalized error/skip code (TIMEOUT, PKG_MISSING, ZERO_VARIANCE, etc.)' AFTER `stage`",
                ],
                [
                    'table' => 'models',
                    'column' => 'attempt_count',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0 COMMENT 'Number of isolated worker execution attempts'",
                ],
                [
                    'table' => 'models',
                    'column' => 'last_exit_code',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `last_exit_code` int(11) DEFAULT NULL COMMENT 'Last isolated worker exit code (negative = POSIX signal)'",
                ],
                [
                    'table' => 'models',
                    'column' => 'peak_rss_mb',
                    'ddl' => "ALTER TABLE `models` ADD COLUMN `peak_rss_mb` int(10) unsigned DEFAULT NULL COMMENT 'Peak worker tree physical memory (PSS/RSS MB) on last attempt'",
                ],
            ];

            $isDuplicateSchemaError = static function (\Throwable $e): bool {
                if ($e instanceof \PDOException && isset($e->errorInfo[1]) && in_array((int)$e->errorInfo[1], [1060, 1061], true)) {
                    return true;
                }
                return (bool)preg_match('/\b(1060|1061)\b|duplicate column name|duplicate key name/i', $e->getMessage());
            };

            $colStmt = $pdo->prepare(
                'SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :t AND COLUMN_NAME = :c LIMIT 1'
            );
            foreach ($columns as $spec) {
                try {
                    $colStmt->execute([':t' => $spec['table'], ':c' => $spec['column']]);
                    if ($colStmt->fetchColumn() === false) {
                        $pdo->exec($spec['ddl']);
                    }
                } catch (\Throwable $colErr) {
                    if (!$isDuplicateSchemaError($colErr)) {
                        error_log('[PANDORA] StudyDesignSchemaService::ensureSchema warning (' . $spec['table'] . '.' . $spec['column'] . '): ' . $colErr->getMessage());
                    }
                }
            }

            $indexes = [
                [
                    'table' => 'models',
                    'index' => 'idx_models_drid_status',
                    'ddl' => 'ALTER TABLE `models` ADD KEY `idx_models_drid_status` (`drid`, `status`)',
                ],
                [
                    'table' => 'dataset_queue',
                    'index' => 'idx_dq_status_lease_uid',
                    'ddl' => 'ALTER TABLE `dataset_queue` ADD KEY `idx_dq_status_lease_uid` (`status`, `lease_expires_at`, `uid`, `id`)',
                ],
                [
                    'table' => 'dataset_queue',
                    'index' => 'idx_dq_uid_id',
                    'ddl' => 'ALTER TABLE `dataset_queue` ADD KEY `idx_dq_uid_id` (`uid`, `id`)',
                ],
                [
                    'table' => 'dataset_resamples',
                    'index' => 'idx_dr_dqid_source_status',
                    'ddl' => 'ALTER TABLE `dataset_resamples` ADD KEY `idx_dr_dqid_source_status` (`dqid`, `data_source`, `status`)',
                ],
            ];
            $idxStmt = $pdo->prepare(
                'SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :t AND INDEX_NAME = :i LIMIT 1'
            );
            foreach ($indexes as $spec) {
                try {
                    $idxStmt->execute([':t' => $spec['table'], ':i' => $spec['index']]);
                    if ($idxStmt->fetchColumn() === false) {
                        $pdo->exec($spec['ddl']);
                    }
                } catch (\Throwable $idxErr) {
                    if (!$isDuplicateSchemaError($idxErr)) {
                        error_log('[PANDORA] StudyDesignSchemaService::ensureSchema warning (' . $spec['table'] . '.' . $spec['index'] . '): ' . $idxErr->getMessage());
                    }
                }
            }
        } catch (\Throwable $e) {
            error_log('[PANDORA] StudyDesignSchemaService::ensureSchema warning: ' . $e->getMessage());
        }
    }

    /**
     * Convenience wrapper accepting a Medoo database instance (exposing ->pdo).
     *
     * @param object|null $medoo
     * @return void
     */
    public static function ensureForMedoo($medoo) {
        if (is_object($medoo) && isset($medoo->pdo) && ($medoo->pdo instanceof \PDO)) {
            self::ensureSchema($medoo->pdo);
        }
    }
}
