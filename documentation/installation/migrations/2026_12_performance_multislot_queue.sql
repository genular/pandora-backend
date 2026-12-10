-- Idempotent schema migration for PANDORA multi-slot fair atomic cron queue
-- leasing columns and composite queue/resample indexes.
-- Compatible with MariaDB 10.4+/11.x and MySQL 8.0+
-- Safe to run repeatedly and independent of migration ordering relative to
-- 2026_12_study_design_telemetry.sql (no AFTER dependency on progress_json).

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_multislot_queue_migration`;

DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_multislot_queue_migration`()
BEGIN
    DECLARE v_db VARCHAR(128);
    SET v_db = DATABASE();

    -- 1. dataset_queue worker lease columns
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND COLUMN_NAME = 'claimed_by'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD COLUMN `claimed_by` varchar(128) DEFAULT NULL
            COMMENT 'Active cron worker identity host:slotN:pid';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND COLUMN_NAME = 'claimed_at'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD COLUMN `claimed_at` datetime DEFAULT NULL
            COMMENT 'Timestamp when active worker lease was acquired';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND COLUMN_NAME = 'heartbeat_at'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD COLUMN `heartbeat_at` datetime DEFAULT NULL
            COMMENT 'Last cron worker lease heartbeat';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND COLUMN_NAME = 'lease_expires_at'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD COLUMN `lease_expires_at` datetime DEFAULT NULL
            COMMENT 'Lease expiry after which another cron slot may reclaim';
    END IF;

    -- 2. Composite indexes for atomic fair queue claiming and resample lookups
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND INDEX_NAME = 'idx_dq_status_lease_uid'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD KEY `idx_dq_status_lease_uid` (`status`, `lease_expires_at`, `uid`, `id`);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_queue'
           AND INDEX_NAME = 'idx_dq_uid_id'
    ) THEN
        ALTER TABLE `dataset_queue`
            ADD KEY `idx_dq_uid_id` (`uid`, `id`);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
         WHERE TABLE_SCHEMA = v_db
           AND TABLE_NAME = 'dataset_resamples'
           AND INDEX_NAME = 'idx_dr_dqid_source_status'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD KEY `idx_dr_dqid_source_status` (`dqid`, `data_source`, `status`);
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_multislot_queue_migration`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_multislot_queue_migration`;
