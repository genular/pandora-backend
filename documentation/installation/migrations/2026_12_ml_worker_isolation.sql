-- Idempotent schema migration for PANDORA OS-isolated ML cron worker tracking.
-- Adds attempt counters, last worker exit code, and peak physical memory (PSS/RSS MB)
-- to `models` and `dataset_resamples`.
-- Compatible with MariaDB 10.4+/11.x and MySQL 8.0+. Safe to execute repeatedly.

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_ml_worker_isolation_migration`;

DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_ml_worker_isolation_migration`()
BEGIN
    DECLARE v_db VARCHAR(128);
    SET v_db = DATABASE();

    -- 1. models isolated execution tracking columns
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'attempt_count'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0
            COMMENT 'Number of isolated worker execution attempts';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'last_exit_code'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `last_exit_code` int(11) DEFAULT NULL
            COMMENT 'Last isolated worker exit code (negative = POSIX signal)';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'models'
           AND COLUMN_NAME = 'peak_rss_mb'
    ) THEN
        ALTER TABLE `models`
            ADD COLUMN `peak_rss_mb` int(10) unsigned DEFAULT NULL
            COMMENT 'Peak worker tree physical memory (PSS/RSS MB) on last attempt';
    END IF;

    -- 2. dataset_resamples preprocessing/RFE attempt counter
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND COLUMN_NAME = 'attempt_count'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0
            COMMENT 'Number of isolated preprocessing/RFE execution attempts';
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_ml_worker_isolation_migration`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_ml_worker_isolation_migration`;
