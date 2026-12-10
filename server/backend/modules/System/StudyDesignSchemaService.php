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
            ];

            $colStmt = $pdo->prepare(
                'SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :t AND COLUMN_NAME = :c LIMIT 1'
            );
            foreach ($columns as $spec) {
                $colStmt->execute([':t' => $spec['table'], ':c' => $spec['column']]);
                if ($colStmt->fetchColumn() === false) {
                    $pdo->exec($spec['ddl']);
                }
            }

            $idxStmt = $pdo->prepare(
                'SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :t AND INDEX_NAME = :i LIMIT 1'
            );
            $idxStmt->execute([':t' => 'models', ':i' => 'idx_models_drid_status']);
            if ($idxStmt->fetchColumn() === false) {
                $pdo->exec('ALTER TABLE `models` ADD KEY `idx_models_drid_status` (`drid`, `status`)');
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
