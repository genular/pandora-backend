-- Idempotent wide-omics metadata & storage guardrails migration for PANDORA.
-- Brings existing genular / pandora databases up to parity with documentation/installation/schema.sql:
--   1. Adds users_files.rows_total (int(11) DEFAULT NULL)
--   2. Adds users_files.columns_total (int(11) DEFAULT NULL)
--   3. Adds users_files.catalog_path (text DEFAULT NULL)

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_wide_omics_storage_guardrails`;
DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_wide_omics_storage_guardrails`()
BEGIN
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.TABLES
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'users_files'
    ) THEN
        IF NOT EXISTS (
            SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_NAME = 'users_files'
              AND COLUMN_NAME = 'rows_total'
        ) THEN
            ALTER TABLE `users_files`
                ADD COLUMN `rows_total` int(11) DEFAULT NULL COMMENT 'Total data rows (excluding header) profiled at ingestion' AFTER `mime_type`;
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_NAME = 'users_files'
              AND COLUMN_NAME = 'columns_total'
        ) THEN
            ALTER TABLE `users_files`
                ADD COLUMN `columns_total` int(11) DEFAULT NULL COMMENT 'Total columns profiled at ingestion' AFTER `rows_total`;
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_NAME = 'users_files'
              AND COLUMN_NAME = 'catalog_path'
        ) THEN
            ALTER TABLE `users_files`
                ADD COLUMN `catalog_path` text DEFAULT NULL COMMENT 'Optional relative storage path to sibling wide-dataset column catalog (.catalog.tsv.gz)' AFTER `columns_total`;
        END IF;
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_wide_omics_storage_guardrails`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_wide_omics_storage_guardrails`;
