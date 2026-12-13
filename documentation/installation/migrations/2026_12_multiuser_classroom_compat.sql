-- Idempotent multi-user classroom & IPv6 compatibility migration for PANDORA.
-- Brings existing genular / pandora databases up to parity with documentation/installation/schema.sql:
--   1. Widens dataset_queue.created_ip_address from varchar(15) to varchar(45) (full IPv6 / IPv4-mapped IPv6 length)
--   2. Widens dataset_queue.updated_ip_address from varchar(15) to varchar(45) (full IPv6 / IPv4-mapped IPv6 length)

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_multiuser_classroom_compat`;
DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_multiuser_classroom_compat`()
BEGIN
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'dataset_queue'
          AND COLUMN_NAME = 'created_ip_address'
          AND (DATA_TYPE != 'varchar' OR COALESCE(CHARACTER_MAXIMUM_LENGTH, 0) < 45)
    ) THEN
        ALTER TABLE `dataset_queue`
            MODIFY COLUMN `created_ip_address` varchar(45) DEFAULT NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'dataset_queue'
          AND COLUMN_NAME = 'updated_ip_address'
          AND (DATA_TYPE != 'varchar' OR COALESCE(CHARACTER_MAXIMUM_LENGTH, 0) < 45)
    ) THEN
        ALTER TABLE `dataset_queue`
            MODIFY COLUMN `updated_ip_address` varchar(45) DEFAULT NULL;
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_multiuser_classroom_compat`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_multiuser_classroom_compat`;
