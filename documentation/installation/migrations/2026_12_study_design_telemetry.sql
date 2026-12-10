-- Idempotent schema migration for PANDORA study-design metadata and live queue/model telemetry
-- Compatible with MariaDB 10.4+/11.x and MySQL 8.0+
-- Safe to run repeatedly on both freshly initialized and upgraded databases.

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_migration`;

DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_migration`()
BEGIN
    DECLARE v_db VARCHAR(128);
    SET v_db = DATABASE();

    -- 1. dataset_queue.progress_json
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND COLUMN_NAME = 'progress_json'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD COLUMN `progress_json` longtext DEFAULT NULL
            COMMENT 'Live JSON telemetry snapshot written by cron/main.R'
            AFTER `processing_time`;
    END IF;

    -- 2. dataset_resamples study-design metadata columns
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND COLUMN_NAME = 'group_column'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `group_column` varchar(255) DEFAULT NULL
            COMMENT 'Original display name of Subject/Donor grouping column if set'
            AFTER `problemType`;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND COLUMN_NAME = 'batch_column'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `batch_column` varchar(255) DEFAULT NULL
            COMMENT 'Original display name of train-only batch adjustment column if set'
            AFTER `group_column`;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND COLUMN_NAME = 'batch_method'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `batch_method` varchar(32) DEFAULT NULL
            COMMENT 'none|eb_combat|location_only|ols_residualize|combat_plus_ols'
            AFTER `batch_column`;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND COLUMN_NAME = 'time_column'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `time_column` varchar(255) DEFAULT NULL
            COMMENT 'Original display name of longitudinal timepoint column if tagged'
            AFTER `batch_method`;
    END IF;

    -- 3. models lifecycle telemetry columns & status index
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'started_at'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `started_at` datetime DEFAULT NULL
            COMMENT 'Timestamp when model fit started'
            AFTER `error`;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'stage'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `stage` varchar(32) DEFAULT NULL
            COMMENT 'queued|loading|training|evaluating|saving|done|failed|skipped'
            AFTER `started_at`;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'error_code'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `error_code` varchar(64) DEFAULT NULL
            COMMENT 'Normalized error/skip code (TIMEOUT, PKG_MISSING, ZERO_VARIANCE, etc.)'
            AFTER `stage`;
    END IF;

    -- Update status comment cleanly to reflect 2=Running, 3=Skipped
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'status'
    ) THEN
        ALTER TABLE `models`
            MODIFY COLUMN `status` tinyint(6) DEFAULT NULL
            COMMENT 'Analysis status\n0 - Model Failure\n1 - Success\n2 - Running\n3 - Skipped';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND INDEX_NAME = 'idx_models_drid_status'
    ) THEN
        ALTER TABLE `models`
            ADD KEY `idx_models_drid_status` (`drid`, `status`);
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_migration`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_migration`;
