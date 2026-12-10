-- Idempotent PANDORA v2.1.0 compatibility migration for pre-v2.1 base images and persistent upgrades.
-- Brings older genular databases up to parity with documentation/installation/schema.sql:
--   1. models_packages.survival + the 4 built-in Cox survival learners (239 -> 243 rows)
--   2. dataset_resamples.parent_resample_id + dataset_resamples_parentx index (null-control twins)
--   3. users_api_keys table (personal pdr_live_ API keys)
--   4. models_variables.rank (INT) and models_variables.score_perc (FLOAT) widening from TINYINT

DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_v21_schema_compat`;
DELIMITER $$
CREATE PROCEDURE `pandora_apply_2026_12_v21_schema_compat`()
BEGIN
    -- 1. models_packages.survival
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'models_packages'
          AND COLUMN_NAME = 'survival'
    ) THEN
        ALTER TABLE `models_packages`
            ADD COLUMN `survival` tinyint(4) NOT NULL DEFAULT 0 COMMENT '1 - yes\n0 - no' AFTER `regression`;
    END IF;

    -- 2. dataset_resamples.parent_resample_id + index
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'dataset_resamples'
          AND COLUMN_NAME = 'parent_resample_id'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD COLUMN `parent_resample_id` int(11) DEFAULT NULL COMMENT 'Parent dataset_resamples.id for paired permuted-label null twin (data_source = 3)';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'dataset_resamples'
          AND INDEX_NAME = 'dataset_resamples_parentx'
    ) THEN
        ALTER TABLE `dataset_resamples`
            ADD KEY `dataset_resamples_parentx` (`parent_resample_id`);
    END IF;

    -- 3. Widen legacy models_variables.rank / score_perc from tinyint
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'models_variables'
          AND COLUMN_NAME = 'rank'
          AND DATA_TYPE = 'tinyint'
    ) THEN
        ALTER TABLE `models_variables`
            MODIFY COLUMN `rank` int(11) DEFAULT NULL;
    END IF;

    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'models_variables'
          AND COLUMN_NAME = 'score_perc'
          AND DATA_TYPE IN ('tinyint', 'smallint', 'int')
    ) THEN
        ALTER TABLE `models_variables`
            MODIFY COLUMN `score_perc` float DEFAULT NULL;
    END IF;
END$$
DELIMITER ;

CALL `pandora_apply_2026_12_v21_schema_compat`();
DROP PROCEDURE IF EXISTS `pandora_apply_2026_12_v21_schema_compat`;

-- 4. Seed the 4 built-in Cox survival learners idempotently (unique key on internal_id)
INSERT INTO `models_packages` (
    `internal_id`, `label`, `dependencies`, `classification`, `regression`, `survival`,
    `tags`, `tuning_parameters`, `citations`, `licenses`,
    `time_per_million`, `documentation`, `r_version`, `installed`, `created`
) VALUES
(
    'coxnet_lasso',
    'Coxnet Penalized Cox Regression (Lasso)',
    '["glmnet","survival","Matrix"]',
    0, 0, 1,
    '["Survival","Cox Proportional Hazards","Regularization","L1 Regularization","Implicit Feature Selection"]',
    '[{"id":null,"class":null,"label":null}]',
    '{"glmnet":"Simon N, Friedman J, Hastie T, Tibshirani R (2011). Regularization Paths for Cox''s Proportional Hazards Model via Coordinate Descent. Journal of Statistical Software, 39(5), 1-13. doi:10.18637/jss.v039.i05.","survival":"Therneau T (2026). A Package for Survival Analysis in R. R package version 3.8-6, https://CRAN.R-project.org/package=survival."}',
    '{"glmnet":"GPL-2","survival":"LGPL (>= 2)","Matrix":"GPL (>= 2) | file LICENCE"}',
    NULL, NULL, 4.5, 1, NOW()
),
(
    'coxnet_elastic',
    'Coxnet Penalized Cox Regression (Elastic Net)',
    '["glmnet","survival","Matrix"]',
    0, 0, 1,
    '["Survival","Cox Proportional Hazards","Regularization","L1 Regularization","L2 Regularization","Implicit Feature Selection"]',
    '[{"id":null,"class":null,"label":null}]',
    '{"glmnet":"Simon N, Friedman J, Hastie T, Tibshirani R (2011). Regularization Paths for Cox''s Proportional Hazards Model via Coordinate Descent. Journal of Statistical Software, 39(5), 1-13. doi:10.18637/jss.v039.i05.","survival":"Therneau T (2026). A Package for Survival Analysis in R. R package version 3.8-6, https://CRAN.R-project.org/package=survival."}',
    '{"glmnet":"GPL-2","survival":"LGPL (>= 2)","Matrix":"GPL (>= 2) | file LICENCE"}',
    NULL, NULL, 4.5, 1, NOW()
),
(
    'coxnet_ridge',
    'Coxnet Penalized Cox Regression (Ridge)',
    '["glmnet","survival","Matrix"]',
    0, 0, 1,
    '["Survival","Cox Proportional Hazards","Regularization","L2 Regularization"]',
    '[{"id":null,"class":null,"label":null}]',
    '{"glmnet":"Simon N, Friedman J, Hastie T, Tibshirani R (2011). Regularization Paths for Cox''s Proportional Hazards Model via Coordinate Descent. Journal of Statistical Software, 39(5), 1-13. doi:10.18637/jss.v039.i05.","survival":"Therneau T (2026). A Package for Survival Analysis in R. R package version 3.8-6, https://CRAN.R-project.org/package=survival."}',
    '{"glmnet":"GPL-2","survival":"LGPL (>= 2)","Matrix":"GPL (>= 2) | file LICENCE"}',
    NULL, NULL, 4.5, 1, NOW()
),
(
    'coxph',
    'Multivariable Cox Proportional Hazards',
    '["survival"]',
    0, 0, 1,
    '["Survival","Cox Proportional Hazards","Linear Model","Univariate Screened"]',
    '[{"id":null,"class":null,"label":null}]',
    '{"survival":"Therneau T (2026). A Package for Survival Analysis in R. R package version 3.8-6, https://CRAN.R-project.org/package=survival. Therneau TM, Grambsch PM (2000). Modeling Survival Data: Extending the Cox Model. Springer, New York. ISBN 0-387-98784-3."}',
    '{"survival":"LGPL (>= 2)"}',
    NULL, NULL, 4.5, 1, NOW()
)
ON DUPLICATE KEY UPDATE
    `label` = VALUES(`label`),
    `dependencies` = VALUES(`dependencies`),
    `classification` = VALUES(`classification`),
    `regression` = VALUES(`regression`),
    `survival` = VALUES(`survival`),
    `tags` = VALUES(`tags`),
    `tuning_parameters` = VALUES(`tuning_parameters`),
    `citations` = VALUES(`citations`),
    `licenses` = VALUES(`licenses`),
    `r_version` = VALUES(`r_version`);

-- 5. Personal API keys table
CREATE TABLE IF NOT EXISTS `users_api_keys` (
    `id` int(11) NOT NULL AUTO_INCREMENT,
    `uid` int(11) NOT NULL,
    `name` varchar(80) NOT NULL,
    `key_prefix` varchar(16) NOT NULL,
    `key_last4` char(4) NOT NULL,
    `key_hash` char(64) NOT NULL,
    `key_ciphertext` text NOT NULL,
    `created_at` datetime NOT NULL DEFAULT current_timestamp(),
    `last_used_at` datetime DEFAULT NULL,
    `last_used_ip` varchar(45) DEFAULT NULL,
    `expires_at` datetime DEFAULT NULL,
    PRIMARY KEY (`id`),
    UNIQUE KEY `uniq_users_api_keys_hash` (`key_hash`),
    KEY `idx_users_api_keys_uid_created` (`uid`, `created_at`),
    KEY `idx_users_api_keys_expires` (`expires_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
