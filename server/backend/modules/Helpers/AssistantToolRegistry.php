<?php

namespace PANDORA\Helpers;

use \PDO;

/**
 * Strictly caller-scoped, read-only tool registry exposed to AssistantOrchestrator.
 *
 * All SQL queries bind `uid = $callerUid` explicitly (including for Global Admins) so
 * assistant lookups stay isolated to the authenticated account's own workspace items.
 * All loopback R Plumber calls forward only the caller's in-memory `X-TOKEN` or `X-API-Key`
 * header and never persist, log, or reflect credentials or host filesystem paths.
 *
 * Strictly PHP 7.3+ compatible syntax.
 */
class AssistantToolRegistry
{
    public const MAX_RESULT_BYTES = 10000;
    public const MAX_STRING_LEN = 500;
    public const MAX_DEPTH = 7;

    /** @var object|null Medoo wrapper or PDO instance */
    private $database;

    /** @var PDO|null */
    private $pdo;

    /** @var object|null Noodlehaus\Config instance */
    private $config;

    /** @var object|null PANDORA\Users\UsersFiles instance */
    private $usersFiles;

    /** @var object|null PANDORA\System\FileSystem instance */
    private $fileSystem;

    /** @var array<string, bool> Cached INFORMATION_SCHEMA column existence checks */
    private $schemaColCache = [];

    /** @var array<int, string> */
    private static $queueStatusLabels = [
        0 => 'created',
        1 => 'confirmed',
        2 => 'canceled',
        3 => 'queued',
        4 => 'running',
        5 => 'completed',
        6 => 'failed',
        7 => 'paused',
        8 => 'resumed',
    ];

    /** @var array<string, array<int, string>> */
    private static $metricAliases = [
        'auc' => ['PredictAUC'],
        'auroc' => ['PredictAUC'],
        'roc' => ['PredictAUC'],
        'roc_auc' => ['PredictAUC'],
        'rocauc' => ['PredictAUC'],
        'predictauc' => ['PredictAUC'],
        'predict_auc' => ['PredictAUC'],
        'test_auc' => ['PredictAUC'],
        'testauc' => ['PredictAUC'],
        'val_auc' => ['PredictAUC'],
        'holdout_auc' => ['PredictAUC'],
        'train_auc' => ['TrainAUC'],
        'trainauc' => ['TrainAUC'],
        'train_auroc' => ['TrainAUC'],
        'training_auc' => ['TrainAUC'],
        'accuracy' => ['Accuracy'],
        'acc' => ['Accuracy'],
        'train_accuracy' => ['TrainAccuracy'],
        'trainaccuracy' => ['TrainAccuracy'],
        'train_acc' => ['TrainAccuracy'],
        'balanced_accuracy' => ['BalancedAccuracy', 'Balanced Accuracy'],
        'balancedaccuracy' => ['BalancedAccuracy', 'Balanced Accuracy'],
        'bacc' => ['BalancedAccuracy', 'Balanced Accuracy'],
        'bal_acc' => ['BalancedAccuracy', 'Balanced Accuracy'],
        'train_balanced_accuracy' => ['TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy'],
        'trainbalanced_accuracy' => ['TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy'],
        'train_bacc' => ['TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy'],
        'pr_auc' => ['prAUC'],
        'prauc' => ['prAUC'],
        'auprc' => ['prAUC'],
        'avg_precision' => ['prAUC'],
        'train_pr_auc' => ['TrainprAUC'],
        'trainprauc' => ['TrainprAUC'],
        'train_auprc' => ['TrainprAUC'],
        'f1' => ['F1'],
        'f1_score' => ['F1'],
        'f1score' => ['F1'],
        'train_f1' => ['TrainF1', 'TrainMean_F1'],
        'trainf1' => ['TrainF1', 'TrainMean_F1'],
        'kappa' => ['Kappa'],
        'cohen_kappa' => ['Kappa'],
        'train_kappa' => ['TrainKappa'],
        'trainkappa' => ['TrainKappa'],
        'sensitivity' => ['Sensitivity'],
        'sens' => ['Sensitivity'],
        'tpr' => ['Sensitivity'],
        'recall' => ['Recall', 'Sensitivity'],
        'train_sensitivity' => ['TrainSensitivity', 'TrainMean_Sensitivity'],
        'train_recall' => ['TrainRecall', 'TrainSensitivity', 'TrainMean_Recall'],
        'specificity' => ['Specificity'],
        'spec' => ['Specificity'],
        'tnr' => ['Specificity'],
        'train_specificity' => ['TrainSpecificity', 'TrainMean_Specificity'],
        'precision' => ['Precision', 'PosPredValue', 'Pos Pred Value'],
        'ppv' => ['PosPredValue', 'Pos Pred Value', 'Precision'],
        'pos_pred_value' => ['PosPredValue', 'Pos Pred Value'],
        'train_precision' => ['TrainPrecision', 'TrainPos_Pred_Value', 'TrainMean_Precision'],
        'npv' => ['NegPredValue', 'Neg Pred Value'],
        'neg_pred_value' => ['NegPredValue', 'Neg Pred Value'],
        'negpredvalue' => ['NegPredValue', 'Neg Pred Value'],
        'logloss' => ['TrainlogLoss'],
        'log_loss' => ['TrainlogLoss'],
        'trainlogloss' => ['TrainlogLoss'],
        'train_log_loss' => ['TrainlogLoss'],
        'rmse' => ['RMSE'],
        'train_rmse' => ['TrainRMSE'],
        'trainrmse' => ['TrainRMSE'],
        'mae' => ['MAE'],
        'train_mae' => ['TrainMAE'],
        'trainmae' => ['TrainMAE'],
        'r2' => ['Rsquared'],
        'rsq' => ['Rsquared'],
        'rsquared' => ['Rsquared'],
        'r_squared' => ['Rsquared'],
        'train_r2' => ['TrainRsquared'],
        'train_rsquared' => ['TrainRsquared'],
        'trainrsquared' => ['TrainRsquared'],
        'pearson' => ['PearsonR'],
        'pearsonr' => ['PearsonR'],
        'pearson_r' => ['PearsonR'],
        'spearman' => ['SpearmanRho'],
        'spearmanrho' => ['SpearmanRho'],
        'spearman_rho' => ['SpearmanRho'],
        'cindex' => ['CIndex'],
        'c_index' => ['CIndex'],
        'concordance' => ['CIndex'],
        'train_cindex' => ['TrainCIndex'],
        'traincindex' => ['TrainCIndex'],
        'train_c_index' => ['TrainCIndex'],
        'logrank' => ['LogRankPValue'],
        'logrank_p' => ['LogRankPValue'],
        'logrankpvalue' => ['LogRankPValue'],
        'hr' => ['HazardRatio'],
        'hazard_ratio' => ['HazardRatio'],
        'hazardratio' => ['HazardRatio'],
    ];

    /** @var array<string, bool> */
    private static $lowerIsBetter = [
        'rmse' => true,
        'mae' => true,
        'trainrmse' => true,
        'trainmae' => true,
        'trainlogloss' => true,
        'logrankpvalue' => true,
        'accuracypvalue' => true,
        'mcnemarpvalue' => true,
    ];

    /** @var array<string, array<int, string>> */
    private static $trainMetricPairs = [
        'PredictAUC' => ['TrainAUC'],
        'Accuracy' => ['TrainAccuracy'],
        'BalancedAccuracy' => ['TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy'],
        'Balanced Accuracy' => ['TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy'],
        'prAUC' => ['TrainprAUC'],
        'F1' => ['TrainF1', 'TrainMean_F1'],
        'Kappa' => ['TrainKappa'],
        'Sensitivity' => ['TrainSensitivity', 'TrainMean_Sensitivity'],
        'Recall' => ['TrainRecall', 'TrainSensitivity', 'TrainMean_Recall'],
        'Specificity' => ['TrainSpecificity', 'TrainMean_Specificity'],
        'Precision' => ['TrainPrecision', 'TrainPos_Pred_Value', 'TrainMean_Precision'],
        'RMSE' => ['TrainRMSE'],
        'MAE' => ['TrainMAE'],
        'Rsquared' => ['TrainRsquared'],
        'CIndex' => ['TrainCIndex'],
    ];

    /** @var array<int, string> */
    private static $classificationHoldoutKeys = [
        'PredictAUC', 'Accuracy', 'BalancedAccuracy', 'Balanced Accuracy',
        'Sensitivity', 'Specificity', 'Precision', 'Recall', 'F1', 'Kappa', 'prAUC',
    ];

    /** @var array<int, string> */
    private static $classificationTrainKeys = [
        'TrainAUC', 'TrainAccuracy', 'TrainBalanced_Accuracy', 'TrainMean_Balanced_Accuracy',
        'TrainSensitivity', 'TrainSpecificity', 'TrainPrecision', 'TrainF1', 'TrainKappa',
        'TrainprAUC', 'TrainlogLoss',
    ];

    /** @var array<int, string> */
    private static $regressionHoldoutKeys = ['RMSE', 'Rsquared', 'MAE', 'PearsonR', 'SpearmanRho'];

    /** @var array<int, string> */
    private static $regressionTrainKeys = ['TrainRMSE', 'TrainRsquared', 'TrainMAE'];

    /** @var array<int, string> */
    private static $survivalHoldoutKeys = ['CIndex', 'LogRankPValue', 'HazardRatio'];

    /** @var array<int, string> */
    private static $survivalTrainKeys = ['TrainCIndex'];

    /**
     * @param object $database   Medoo database wrapper (or PDO instance).
     * @param object $config     Noodlehaus\Config instance.
     * @param object $usersFiles PANDORA\Users\UsersFiles instance.
     * @param object $fileSystem PANDORA\System\FileSystem instance.
     */
    public function __construct($database, $config, $usersFiles, $fileSystem)
    {
        $this->database = $database;
        if ($database instanceof PDO) {
            $this->pdo = $database;
        } elseif (is_object($database) && isset($database->pdo) && $database->pdo instanceof PDO) {
            $this->pdo = $database->pdo;
        } else {
            $this->pdo = null;
        }
        $this->config = $config;
        $this->usersFiles = $usersFiles;
        $this->fileSystem = $fileSystem;
    }

    /**
     * Return a compact, completely static catalog of the 14 read-only tools for the system prompt.
     *
     * @return string
     */
    public function getPromptCatalog(): string
    {
        return implode("\n", [
            'Available read-only caller-scoped tools (JSON args; omit optional fields to use defaults):',
            '1. list_datasets {"search"?: string, "limit"?: int=15 (1..30)} — List user workspace files with id, display_filename, extension, size_bytes, column_count, and first 25 columns.',
            '2. inspect_dataset_qc {"file_id": int} — Run streaming CSV/TSV format & missing-token QC (encoding, delimiter, dimensions, malformed NA/sentinel tokens, constant/mixed-type column counts, recommendations; no raw rows).',
            '3. list_queues {"search"?: string, "status"?: string|int, "limit"?: int=15 (1..25)} — List analysis queues with dataset, status (created/confirmed/canceled/queued/running/completed/failed/paused/resumed), outcome, preprocess, resample & model counts, and deep-link.',
            '4. get_queue_overview {"queue_id": int} — Return full queue configuration (decoded outcome, selected features up to 80, exclusions, preprocess, partition split, impute, extraction, backward selection, sparsity), resamples (with study-design group_column, batch_column, batch_method, time_column and succeeded/failed/running/skipped model counts), and class mappings.',
            '5. rank_models {"queue_id"?: int, "resample_id"?: int, "metric"?: string, "order"?: "asc"|"desc", "limit"?: int=10 (1..20), "include_train"?: bool=true} — Rank completed models in one queue/resample or across ALL user queues if queue_id is omitted. Auto-selects PredictAUC/RMSE/CIndex; returns paired train metrics and train_test_gap.',
            '6. get_model_details {"model_id": int} — Full overall and per-class decoded metrics, parent queue/resample metadata, status/error, train_test_gaps, training_time_sec, and top 15 decoded feature importances.',
            '7. get_feature_importance {"model_id"?: int, "queue_id"?: int, "resample_id"?: int, "class_label"?: string, "top_n"?: int=15 (1..50)} — Single-model ranked decoded features (with model_id) or cross-model consensus rank summary across completed models in a queue (with queue_id).',
            '8. compare_models {"model_ids": int[] (2..8), "top_features"?: int=15 (1..30)} — Side-by-side metric table with best model and deltas, train_test_gaps, shared/unique top features, and pairwise Jaccard overlap.',
            '9. search_feature_across_models {"feature_name": string, "queue_id"?: int, "limit"?: int=20 (1..40)} — Case-insensitive substring search matching decoded original column names or internal columnN tokens across models, sorted by rank.',
            '10. compute_dataset_pca {"file_id": int, "center"?: bool=true, "scale"?: bool=true, "max_components"?: int=10 (2..15), "top_loadings"?: int=10 (3..20), "exclude_columns"?: string[], "group_column"?: string} — Run PCA via R on a dataset and return eigenvalues, variance %, cumulative %, Kaiser count, 80%/90% PCs, Bartlett/KMO (when valid), top PC loadings, and optional group separation.',
            '11. compute_dataset_stats {"file_id": int, "action": "summary"|"correlations"|"group_diff"|"batch_variance", "columns"?: string[], "group_column"?: string, "method"?: "pearson"|"spearman", "top_n"?: int=20 (5..40), "factor_columns"?: string[] (1..8), "batch_column"?: string, "outcome_column"?: string, "feature_columns"?: string[], "permutations"?: int=99 (0..199)} — Compute column distribution summaries, top pairwise correlations with BH-FDR & collinearity count, Wilcoxon/Kruskal-Wallis differential tests across group_column, or batch_variance diagnostics (PVCA variance weights, PERMANOVA, and Cramér\'s V confounding pairs).',
            '12. get_queue_advanced_stats {"queue_id": int, "kind": "consensus_importance"|"permutation_chance"|"confounder_audit"|"learning_curve", "resample_id"?: int, "model_id"?: int, "model_ids"?: int[], "covariates"?: string[] (0..8), "score_scale"?: "sd"|"raw", "repeats"?: int=6 (3..12), "target_sizes"?: int[] (10..5000), "metric"?: string="auto", "alpha"?: float=0.05} — Fetch R-computed signed consensus biomarker/Pareto statistics, empirical permutation chance test, holdout confounder independence audit (omit covariates to list candidate covariates first), or inverse power-law learning-curve sample-size forecast.',
            '13. get_queue_telemetry {"queue_id": int, "include_models"?: bool=true} — Return live progress counts (succeeded, failed, skipped, running, queued, percent), active model stage/elapsed time, trimmed-median ETA, heartbeat staleness (staleHeartbeat), study-design metadata, and up to 40 prioritized model rows with normalized errorCode and remediationHint.',
            '14. get_regime_advice {"file_id": int, "outcome_mode"?: "classification"|"regression"|"survival"="classification", "outcome_column"?: string, "group_column"?: string, "partition_split"?: float=75 (50..95), "time_limit_minutes"?: float=5 (1..1000)} — Inspect dataset dimensions, missingness, and optional outcome/group balance to recommend installed algorithm presets, cohort warnings, and package risk warnings grouped by code.',
        ]);
    }

    /**
     * Build a short, user-facing progress label describing a tool invocation.
     *
     * @param string $tool
     * @param array  $args
     * @return string
     */
    public function describeToolCall(string $tool, array $args): string
    {
        $queueId = isset($args['queue_id']) && is_numeric($args['queue_id']) ? (int) $args['queue_id'] : 0;
        $modelId = isset($args['model_id']) && is_numeric($args['model_id']) ? (int) $args['model_id'] : 0;
        $fileId = isset($args['file_id']) && is_numeric($args['file_id']) ? (int) $args['file_id'] : 0;

        switch ($tool) {
            case 'list_datasets':
                return 'Listing workspace datasets…';
            case 'inspect_dataset_qc':
                return $fileId > 0 ? ('Scanning dataset QC for file #' . $fileId . '…') : 'Scanning dataset QC…';
            case 'list_queues':
                return 'Listing analysis queues…';
            case 'get_queue_overview':
                return $queueId > 0 ? ('Loading overview for queue #' . $queueId . '…') : 'Loading queue overview…';
            case 'rank_models':
                return $queueId > 0 ? ('Ranking models in queue #' . $queueId . '…') : 'Ranking models across all queues…';
            case 'get_model_details':
                return $modelId > 0 ? ('Loading metrics for model #' . $modelId . '…') : 'Loading model details…';
            case 'get_feature_importance':
                if ($modelId > 0) {
                    return 'Loading feature importances for model #' . $modelId . '…';
                }
                return $queueId > 0 ? ('Loading consensus feature importances for queue #' . $queueId . '…') : 'Loading feature importances…';
            case 'compare_models':
                $cnt = (isset($args['model_ids']) && is_array($args['model_ids'])) ? count($args['model_ids']) : 0;
                return $cnt > 0 ? ('Comparing ' . $cnt . ' models side by side…') : 'Comparing models…';
            case 'search_feature_across_models':
                $q = isset($args['feature_name']) && is_string($args['feature_name']) ? self::clampString(trim($args['feature_name']), 36) : '';
                return $q !== '' ? ('Searching feature "' . $q . '" across models…') : 'Searching feature across models…';
            case 'compute_dataset_pca':
                return $fileId > 0 ? ('Computing PCA eigenvalues & loadings for file #' . $fileId . '…') : 'Computing dataset PCA…';
            case 'compute_dataset_stats':
                $act = isset($args['action']) && is_string($args['action']) ? strtolower(trim($args['action'])) : 'stats';
                $labelMap = [
                    'summary' => 'summary statistics',
                    'correlations' => 'pairwise correlations',
                    'group_diff' => 'group differential tests',
                    'batch_variance' => 'batch variance & confounding analysis',
                ];
                $actLabel = isset($labelMap[$act]) ? $labelMap[$act] : 'dataset statistics';
                return $fileId > 0 ? ('Computing ' . $actLabel . ' for file #' . $fileId . '…') : ('Computing ' . $actLabel . '…');
            case 'get_queue_advanced_stats':
                $kind = isset($args['kind']) && is_string($args['kind']) ? strtolower(trim($args['kind'])) : '';
                $kindLabels = [
                    'permutation_chance' => 'permutation chance test',
                    'confounder_audit' => 'confounder independence audit',
                    'learning_curve' => 'learning-curve power forecast',
                    'consensus_importance' => 'consensus biomarker stats',
                ];
                $kindLabel = isset($kindLabels[$kind]) ? $kindLabels[$kind] : 'consensus biomarker stats';
                return $queueId > 0 ? ('Running ' . $kindLabel . ' for queue #' . $queueId . '…') : ('Running ' . $kindLabel . '…');
            case 'get_queue_telemetry':
                return $queueId > 0 ? ('Checking live telemetry for queue #' . $queueId . '…') : 'Checking queue telemetry…';
            case 'get_regime_advice':
                return $fileId > 0 ? ('Evaluating modeling regime advice for file #' . $fileId . '…') : 'Evaluating modeling regime advice…';
            default:
                return 'Running workspace lookup…';
        }
    }

    /**
     * Execute an allowlisted read-only tool scoped strictly to `$caller['user_id']`.
     *
     * @param string $tool
     * @param array  $args
     * @param array  $caller Keys: user_id (int), account_type? (int), auth_header_name? (string), auth_header_value? (string).
     * @return array{ok: bool, data: array, summary: string, duration_ms: int, sanitized_args: array}
     */
    public function execute(string $tool, array $args, array $caller): array
    {
        $startedAt = microtime(true);
        $uid = isset($caller['user_id']) ? (int) $caller['user_id'] : 0;
        if ($uid <= 0) {
            return $this->makeError('unauthorized', 'Authentication required.', [], $startedAt);
        }
        if ($this->pdo === null) {
            return $this->makeError('db_unavailable', 'Database connection is unavailable.', [], $startedAt);
        }

        $toolName = trim($tool);
        $sanitizedArgs = $this->sanitizeTraceArgs($args);

        try {
            switch ($toolName) {
                case 'list_datasets':
                    $out = $this->toolListDatasets($args, $uid);
                    break;
                case 'inspect_dataset_qc':
                    $out = $this->toolInspectDatasetQc($args, $uid);
                    break;
                case 'list_queues':
                    $out = $this->toolListQueues($args, $uid);
                    break;
                case 'get_queue_overview':
                    $out = $this->toolGetQueueOverview($args, $uid);
                    break;
                case 'rank_models':
                    $out = $this->toolRankModels($args, $uid);
                    break;
                case 'get_model_details':
                    $out = $this->toolGetModelDetails($args, $uid);
                    break;
                case 'get_feature_importance':
                    $out = $this->toolGetFeatureImportance($args, $uid);
                    break;
                case 'compare_models':
                    $out = $this->toolCompareModels($args, $uid);
                    break;
                case 'search_feature_across_models':
                    $out = $this->toolSearchFeatureAcrossModels($args, $uid);
                    break;
                case 'compute_dataset_pca':
                    $out = $this->toolComputeDatasetPca($args, $uid, $caller);
                    break;
                case 'compute_dataset_stats':
                    $out = $this->toolComputeDatasetStats($args, $uid, $caller);
                    break;
                case 'get_queue_advanced_stats':
                    $out = $this->toolGetQueueAdvancedStats($args, $uid, $caller);
                    break;
                case 'get_queue_telemetry':
                    $out = $this->toolGetQueueTelemetry($args, $uid);
                    break;
                case 'get_regime_advice':
                    $out = $this->toolGetRegimeAdvice($args, $uid);
                    break;
                default:
                    return $this->makeError('unknown_tool', 'Unknown or unsupported tool requested.', $sanitizedArgs, $startedAt);
            }
        } catch (\Throwable $e) {
            return $this->makeError('tool_error', 'Tool execution failed unexpectedly.', $sanitizedArgs, $startedAt);
        }

        $durationMs = (int) max(0, round((microtime(true) - $startedAt) * 1000));
        $usedArgs = isset($out['sanitized_args']) && is_array($out['sanitized_args']) ? $out['sanitized_args'] : $sanitizedArgs;
        $data = isset($out['data']) && is_array($out['data']) ? $this->truncateToolResult($out['data'], self::MAX_RESULT_BYTES) : [];
        $summary = isset($out['summary']) && is_string($out['summary']) ? self::sanitizeString($out['summary'], 220) : '';

        return [
            'ok' => !empty($out['ok']),
            'data' => $data,
            'summary' => $summary,
            'duration_ms' => $durationMs,
            'sanitized_args' => $usedArgs,
        ];
    }

    /**
     * Tool 1: list_datasets
     */
    private function toolListDatasets(array $args, int $uid): array
    {
        $search = isset($args['search']) && is_string($args['search']) ? trim($args['search']) : '';
        if (strlen($search) > 120) {
            $search = substr($search, 0, 120);
        }
        $limit = $this->clampInt($args['limit'] ?? 15, 1, 30, 15);
        $sArgs = ['limit' => $limit];
        if ($search !== '') {
            $sArgs['search'] = $search;
        }

        $hasWideMeta = $this->tableHasColumns('users_files', ['rows_total', 'columns_total', 'catalog_path']);
        $wideSelectSql = $hasWideMeta ? ', rows_total, columns_total, catalog_path, file_path' : ', file_path';
        $sql = 'SELECT id, display_filename, extension, size, details, created' . $wideSelectSql . '
                FROM users_files
                WHERE uid = :uid AND item_type = 1';
        $params = [':uid' => [$uid, PDO::PARAM_INT]];
        if ($search !== '') {
            $sql .= " AND (display_filename LIKE :search ESCAPE '\\\\' OR CONCAT(display_filename, COALESCE(extension, '')) LIKE :search2 ESCAPE '\\\\')";
            $like = '%' . $this->escapeLike($search) . '%';
            $params[':search'] = [$like, PDO::PARAM_STR];
            $params[':search2'] = [$like, PDO::PARAM_STR];
        }
        $sql .= ' ORDER BY id DESC LIMIT :lim';
        $params[':lim'] = [$limit, PDO::PARAM_INT];

        $rows = $this->fetchAll($sql, $params);
        $items = [];
        foreach ($rows as $row) {
            $decodedDet = $this->decodeJson($row['details'] ?? null);
            $colsPreview = $this->extractColumnsFromFileDetails($row['details'] ?? null, $row, 25);
            $colCount = (isset($row['columns_total']) && $row['columns_total'] !== null)
                ? (int) $row['columns_total']
                : ((is_array($decodedDet) && isset($decodedDet['columns_total']) && is_numeric($decodedDet['columns_total']))
                    ? (int) $decodedDet['columns_total']
                    : count($this->extractColumnsFromFileDetails($row['details'] ?? null, $row)));
            $ext = isset($row['extension']) ? (string) $row['extension'] : '';
            $items[] = [
                'id' => (int) $row['id'],
                'display_filename' => $this->formatDisplayFilename((string) ($row['display_filename'] ?? ''), $ext),
                'extension' => strtolower(ltrim($ext, '.')),
                'size_bytes' => isset($row['size']) ? (int) $row['size'] : 0,
                'column_count' => $colCount,
                'columns_preview' => array_slice($colsPreview, 0, 25),
                'created' => isset($row['created']) ? (string) $row['created'] : null,
            ];
        }

        $count = count($items);
        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => $count . ' dataset' . ($count === 1 ? '' : 's') . ' returned',
            'data' => [
                'count' => $count,
                'datasets' => $items,
            ],
        ];
    }

    /**
     * Resolve an owned tabular dataset file and execute CsvDoctorService::inspectFile().
     *
     * @param int $fileId
     * @param int $uid
     * @return array{ok: bool, code: string, error: string, summary?: string, record?: array, path?: string, details?: ?array, header_override?: ?array, diag?: array}
     */
    private function runDatasetQcInspection(int $fileId, int $uid): array
    {
        $resolved = $this->resolveOwnedFilePath($fileId, $uid, true);
        if (empty($resolved['ok'])) {
            return ['ok' => false, 'code' => $resolved['code'], 'error' => $resolved['error'], 'summary' => $resolved['error']];
        }

        $record = $resolved['record'];
        $filePath = $resolved['path'];
        $options = [];
        $headerOverride = null;
        $details = $this->decodeJson($record['details'] ?? null);
        $catalogCols = (is_object($this->usersFiles) && method_exists($this->usersFiles, 'getFileHeaderCatalog'))
            ? $this->usersFiles->getFileHeaderCatalog($record)
            : \PANDORA\Users\UsersFiles::readHeaderCatalogFromRow($record, $this->config);
        if (is_array($catalogCols) && count($catalogCols) > 0) {
            $headerOverride = [];
            foreach ($catalogCols as $colMeta) {
                $headerOverride[] = (is_array($colMeta) && isset($colMeta['original'])) ? (string) $colMeta['original'] : '';
            }
            $options['header_override'] = $headerOverride;
        }

        try {
            $doctor = new \PANDORA\System\CsvDoctorService();
            $diag = $doctor->inspectFile($filePath, $options);
        } catch (\RuntimeException $e) {
            return [
                'ok' => false,
                'code' => 'inspect_failed',
                'error' => self::sanitizeString($e->getMessage(), 240),
                'summary' => 'Inspection failed for file #' . $fileId,
            ];
        }

        return [
            'ok' => true,
            'code' => '',
            'error' => '',
            'record' => $record,
            'path' => $filePath,
            'details' => $details,
            'header_override' => $headerOverride,
            'diag' => $diag,
        ];
    }

    /**
     * Tool 2: inspect_dataset_qc
     */
    private function toolInspectDatasetQc(array $args, int $uid): array
    {
        $fileId = isset($args['file_id']) && is_numeric($args['file_id']) ? (int) $args['file_id'] : 0;
        $sArgs = ['file_id' => $fileId];
        if ($fileId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid file_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer file_id is required.']];
        }

        $insp = $this->runDatasetQcInspection($fileId, $uid);
        if (empty($insp['ok'])) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => $insp['summary'], 'data' => ['error_code' => $insp['code'], 'error' => $insp['error']]];
        }

        $record = $insp['record'];
        $diag = $insp['diag'];

        unset($diag['sample']);

        $compactIssueList = function ($list, int $maxItems = 15): array {
            if (!is_array($list)) {
                return [];
            }
            $out = [];
            foreach ($list as $item) {
                if (count($out) >= $maxItems) {
                    break;
                }
                if (is_string($item)) {
                    $out[] = self::sanitizeString($item, 220);
                    continue;
                }
                if (!is_array($item)) {
                    continue;
                }
                $entry = [];
                foreach (['id', 'code', 'key', 'severity', 'title', 'label', 'message', 'description', 'count', 'affected_count', 'affected_rows', 'affected_cols'] as $k) {
                    if (array_key_exists($k, $item) && is_scalar($item[$k])) {
                        $entry[$k] = $item[$k];
                    }
                }
                foreach (['columns', 'affected_columns'] as $ck) {
                    if (isset($item[$ck]) && is_array($item[$ck])) {
                        $entry[$ck] = array_slice(array_values($item[$ck]), 0, 15);
                    }
                }
                if (!empty($entry)) {
                    $out[] = $entry;
                }
            }
            return $out;
        };

        $colDiagRaw = isset($diag['column_diagnostics']) && is_array($diag['column_diagnostics']) ? $diag['column_diagnostics'] : [];
        $flaggedCols = [];
        $constantColCount = 0;
        $missingColCount = 0;
        $mixedTypeColCount = 0;
        foreach ($colDiagRaw as $cd) {
            if (!is_array($cd)) {
                continue;
            }
            $missingCnt = isset($cd['missing_count']) ? (int) $cd['missing_count'] : (isset($cd['na_count']) ? (int) $cd['na_count'] : 0);
            $isConstant = !empty($cd['is_constant']) || !empty($cd['constant']);
            $hasIssues = (!empty($cd['issues']) && is_array($cd['issues'])) || (!empty($cd['flags']) && is_array($cd['flags'])) || !empty($cd['mixed_type']) || !empty($cd['is_mixed']);
            if ($isConstant) {
                $constantColCount++;
            }
            if ($missingCnt > 0) {
                $missingColCount++;
            }
            if (!empty($cd['mixed_type']) || !empty($cd['is_mixed'])) {
                $mixedTypeColCount++;
            }
            if (($missingCnt > 0 || $isConstant || $hasIssues) && count($flaggedCols) < 20) {
                $cEntry = [];
                foreach (['name', 'column', 'header', 'type', 'inferred_type', 'detected_type', 'missing_count', 'na_count', 'missing_pct', 'unique_count', 'is_constant', 'mixed_type', 'malformed_count', 'outlier_count'] as $ck) {
                    if (array_key_exists($ck, $cd) && (is_scalar($cd[$ck]) || $cd[$ck] === null)) {
                        $cEntry[$ck] = $cd[$ck];
                    }
                }
                if (!empty($cd['issues']) && is_array($cd['issues'])) {
                    $cEntry['issues'] = array_slice(array_values($cd['issues']), 0, 6);
                }
                if (!empty($cd['flags']) && is_array($cd['flags'])) {
                    $cEntry['flags'] = array_slice(array_values($cd['flags']), 0, 6);
                }
                if (!empty($cEntry)) {
                    $flaggedCols[] = $cEntry;
                }
            }
        }

        $displayName = $this->formatDisplayFilename((string) ($record['display_filename'] ?? ''), (string) ($record['extension'] ?? ''));
        $rowsTotal = isset($diag['rows_total']) ? (int) $diag['rows_total'] : 0;
        $colsTotal = isset($diag['cols_total']) ? (int) $diag['cols_total'] : 0;

        $payload = [
            'file_id' => $fileId,
            'display_filename' => $displayName,
            'size_bytes' => isset($record['size']) ? (int) $record['size'] : 0,
            'encoding' => $diag['encoding'] ?? null,
            'has_bom' => !empty($diag['has_bom']),
            'line_endings' => $diag['line_endings'] ?? null,
            'has_nul_bytes' => !empty($diag['has_nul_bytes']),
            'sep_directive' => $diag['sep_directive'] ?? null,
            'detected_delimiter' => $diag['detected_delimiter'] ?? null,
            'detected_skip_rows' => isset($diag['detected_skip_rows']) ? (int) $diag['detected_skip_rows'] : 0,
            'rows_total' => $rowsTotal,
            'cols_total' => $colsTotal,
            'scanned_rows' => isset($diag['scanned_rows']) ? (int) $diag['scanned_rows'] : 0,
            'is_sampled' => !empty($diag['is_sampled']),
            'unclosed_quote_line' => $diag['unclosed_quote_line'] ?? null,
            'rescued_numeric_cols' => isset($diag['rescued_numeric_cols']) ? (int) $diag['rescued_numeric_cols'] : 0,
            'score_before' => $diag['score_before'] ?? null,
            'score_after' => $diag['score_after'] ?? null,
            'has_blocking' => !empty($diag['has_blocking']),
            'has_fixable' => !empty($diag['has_fixable']),
            'summary_text' => isset($diag['summary_text']) ? (string) $diag['summary_text'] : '',
            'blocking' => $compactIssueList($diag['blocking'] ?? [], 15),
            'safe_fixes' => $compactIssueList($diag['safe_fixes'] ?? [], 15),
            'optional_fixes' => $compactIssueList($diag['optional_fixes'] ?? [], 12),
            'advisories' => $compactIssueList($diag['advisories'] ?? [], 12),
            'missing_tokens' => is_array($diag['missing_tokens'] ?? null) ? array_slice($diag['missing_tokens'], 0, 20, true) : [],
            'detected_sentinels' => is_array($diag['detected_sentinels'] ?? null) ? array_slice($diag['detected_sentinels'], 0, 15, true) : [],
            'column_counts' => [
                'evaluated' => count($colDiagRaw),
                'with_missing' => $missingColCount,
                'constant' => $constantColCount,
                'mixed_type' => $mixedTypeColCount,
            ],
            'flagged_columns' => $flaggedCols,
            'ml_recommendations' => $compactIssueList($diag['ml_recommendations'] ?? [], 10),
        ];

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('%s: %d rows x %d cols, score %s', $displayName, $rowsTotal, $colsTotal, $payload['score_before'] !== null ? (string) $payload['score_before'] : 'n/a'),
            'data' => $payload,
        ];
    }

    /**
     * Tool 3: list_queues
     */
    private function toolListQueues(array $args, int $uid): array
    {
        $search = isset($args['search']) && is_string($args['search']) ? trim($args['search']) : '';
        if (strlen($search) > 120) {
            $search = substr($search, 0, 120);
        }
        $limit = $this->clampInt($args['limit'] ?? 15, 1, 25, 15);
        $statusCodes = $this->parseStatusFilter($args['status'] ?? null);

        $sArgs = ['limit' => $limit];
        if ($search !== '') {
            $sArgs['search'] = $search;
        }
        if (array_key_exists('status', $args) && $args['status'] !== null && $args['status'] !== '') {
            $sArgs['status'] = is_scalar($args['status']) ? (string) $args['status'] : '';
        }

        $sql = 'SELECT q.id, q.ufid, q.name, q.selectedOptions, q.status, q.processing_time, q.created, q.updated,
                       f.display_filename, f.extension, f.details AS file_details,
                       COALESCE(rc.resamples_count, 0) AS resamples_count,
                       COALESCE(mc.models_total, 0) AS models_total,
                       COALESCE(mc.models_completed, 0) AS models_completed,
                       COALESCE(mc.models_failed, 0) AS models_failed
                FROM dataset_queue q
                LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
                LEFT JOIN (
                    SELECT dqid, COUNT(*) AS resamples_count
                    FROM dataset_resamples
                    GROUP BY dqid
                ) rc ON rc.dqid = q.id
                LEFT JOIN (
                    SELECT dr.dqid,
                           COUNT(m.id) AS models_total,
                           SUM(CASE WHEN m.status = 1 THEN 1 ELSE 0 END) AS models_completed,
                           SUM(CASE WHEN m.status <= 0 THEN 1 ELSE 0 END) AS models_failed
                    FROM dataset_resamples dr
                    INNER JOIN models m ON m.drid = dr.id
                    GROUP BY dr.dqid
                ) mc ON mc.dqid = q.id
                WHERE q.uid = :uid';
        $params = [':uid' => [$uid, PDO::PARAM_INT]];

        if ($search !== '') {
            $sql .= " AND (q.name LIKE :search ESCAPE '\\\\' OR f.display_filename LIKE :search2 ESCAPE '\\\\')";
            $like = '%' . $this->escapeLike($search) . '%';
            $params[':search'] = [$like, PDO::PARAM_STR];
            $params[':search2'] = [$like, PDO::PARAM_STR];
        }
        if ($statusCodes !== null) {
            if (empty($statusCodes)) {
                return [
                    'ok' => true,
                    'sanitized_args' => $sArgs,
                    'summary' => '0 queues matched status filter',
                    'data' => [
                        'count' => 0,
                        'valid_statuses' => array_values(self::$queueStatusLabels),
                        'queues' => [],
                    ],
                ];
            }
            $placeholders = [];
            foreach ($statusCodes as $idx => $code) {
                $ph = ':st' . $idx;
                $placeholders[] = $ph;
                $params[$ph] = [(int) $code, PDO::PARAM_INT];
            }
            $sql .= ' AND q.status IN (' . implode(', ', $placeholders) . ')';
        }

        $sql .= ' ORDER BY q.id DESC LIMIT :lim';
        $params[':lim'] = [$limit, PDO::PARAM_INT];

        $rows = $this->fetchAll($sql, $params);
        $queues = [];
        foreach ($rows as $row) {
            $qid = (int) $row['id'];
            $sel = $this->decodeJson($row['selectedOptions'] ?? null);
            $colMap = $this->buildColumnLabelMap($row, ['details' => $row['file_details'] ?? null]);
            $outcomes = $this->extractOptionColumnNames($sel['outcome'] ?? [], $colMap);
            $preprocess = (isset($sel['preProcess']) && is_array($sel['preProcess'])) ? array_values($sel['preProcess']) : [];
            $statusCode = isset($row['status']) ? (int) $row['status'] : 0;

            $queues[] = [
                'queue_id' => $qid,
                'name' => (string) ($row['name'] ?? ''),
                'file_id' => isset($row['ufid']) ? (int) $row['ufid'] : null,
                'dataset_name' => $this->formatDisplayFilename((string) ($row['display_filename'] ?? ''), (string) ($row['extension'] ?? '')),
                'status_code' => $statusCode,
                'status_label' => self::queueStatusLabel($statusCode),
                'outcome' => count($outcomes) === 1 ? $outcomes[0] : $outcomes,
                'preprocess' => $preprocess,
                'resamples_count' => (int) $row['resamples_count'],
                'models_total' => (int) $row['models_total'],
                'models_completed' => (int) $row['models_completed'],
                'models_failed' => (int) $row['models_failed'],
                'processing_time_sec' => $this->msToSec($row['processing_time'] ?? null),
                'created' => isset($row['created']) ? (string) $row['created'] : null,
                'link' => '#/apps/supervised-learning/start-exploration?queue=' . $qid,
            ];
        }

        $cnt = count($queues);
        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => $cnt . ' queue' . ($cnt === 1 ? '' : 's') . ' returned',
            'data' => [
                'count' => $cnt,
                'queues' => $queues,
            ],
        ];
    }

    /**
     * Tool 4: get_queue_overview
     */
    private function toolGetQueueOverview(array $args, int $uid): array
    {
        $queueId = isset($args['queue_id']) && is_numeric($args['queue_id']) ? (int) $args['queue_id'] : 0;
        $sArgs = ['queue_id' => $queueId];
        if ($queueId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid queue_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer queue_id is required.']];
        }

        $qRow = $this->fetchOwnedQueue($queueId, $uid);
        if ($qRow === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }

        $sel = $this->decodeJson($qRow['selectedOptions'] ?? null);
        $colMap = $this->buildColumnLabelMap($qRow, ['details' => $qRow['file_details'] ?? null]);

        $features = $this->extractOptionColumnNames($sel['features'] ?? [], $colMap);
        $outcomes = $this->extractOptionColumnNames($sel['outcome'] ?? [], $colMap);
        $excluded = $this->extractOptionColumnNames($sel['excludeFeatures'] ?? [], $colMap);
        $packagesDecoded = $this->decodeJson($qRow['packages'] ?? null);

        if (class_exists('\PANDORA\System\StudyDesignSchemaService')) {
            try {
                \PANDORA\System\StudyDesignSchemaService::ensureSchema($this->pdo);
            } catch (\Throwable $e) {
                // Keep overview read-only safe on restricted database permissions.
            }
        }
        $hasDesignCols = $this->tableHasColumns('dataset_resamples', ['group_column', 'batch_column', 'batch_method', 'time_column']);
        $designSelectSql = $hasDesignCols
            ? 'dr.group_column, dr.batch_column, dr.batch_method, dr.time_column,'
            : 'NULL AS group_column, NULL AS batch_column, NULL AS batch_method, NULL AS time_column,';

        $resampleRows = $this->fetchAll(
            'SELECT dr.id, dr.data_source, dr.parent_resample_id, dr.samples_total, dr.samples_training,
                    dr.samples_testing, dr.features_total, dr.selectedOptions, dr.problemType,
                    ' . $designSelectSql . '
                    dr.status, dr.processing_time, dr.error, dr.created,
                    SUM(CASE WHEN m.id IS NOT NULL AND m.status = 1 THEN 1 ELSE 0 END) AS models_succeeded,
                    SUM(CASE WHEN m.id IS NOT NULL AND m.status = 0 THEN 1 ELSE 0 END) AS models_failed,
                    SUM(CASE WHEN m.id IS NOT NULL AND m.status = 2 THEN 1 ELSE 0 END) AS models_running,
                    SUM(CASE WHEN m.id IS NOT NULL AND m.status = 3 THEN 1 ELSE 0 END) AS models_skipped
             FROM dataset_resamples dr
             LEFT JOIN models m ON m.drid = dr.id
             WHERE dr.dqid = :dqid
             GROUP BY dr.id
             ORDER BY dr.id ASC',
            [':dqid' => [$queueId, PDO::PARAM_INT]]
        );

        $resamples = [];
        foreach ($resampleRows as $r) {
            $rStatus = isset($r['status']) ? (int) $r['status'] : 0;
            $rOpts = $this->decodeJson($r['selectedOptions'] ?? null);
            $rOptsArr = is_array($rOpts) ? $rOpts : [];
            $groupCol = $this->extractSingleOptionLabel($r['group_column'] ?? ($rOptsArr['groupColumn'] ?? null), $colMap);
            $batchCol = $this->extractSingleOptionLabel($r['batch_column'] ?? ($rOptsArr['batchColumn'] ?? null), $colMap);
            $rawBatchMethod = $r['batch_method'] ?? ($rOptsArr['batchAdjustMethod'] ?? null);
            $batchMethod = (is_scalar($rawBatchMethod) && trim((string) $rawBatchMethod) !== '') ? trim((string) $rawBatchMethod) : null;
            $timeCol = $this->extractSingleOptionLabel($r['time_column'] ?? ($rOptsArr['timeColumn'] ?? ($rOptsArr['timeSeriesDate'] ?? null)), $colMap);
            $succeededCnt = (int) $r['models_succeeded'];
            $resamples[] = [
                'resample_id' => (int) $r['id'],
                'data_source' => isset($r['data_source']) ? (int) $r['data_source'] : null,
                'parent_resample_id' => $r['parent_resample_id'] !== null ? (int) $r['parent_resample_id'] : null,
                'samples_total' => $r['samples_total'] !== null ? (int) $r['samples_total'] : null,
                'samples_training' => $r['samples_training'] !== null ? (int) $r['samples_training'] : null,
                'samples_testing' => $r['samples_testing'] !== null ? (int) $r['samples_testing'] : null,
                'features_total' => $r['features_total'] !== null ? (int) $r['features_total'] : null,
                'problem_type' => $this->resolveProblemType($r['problemType'] ?? null, $r['selectedOptions'] ?? null),
                'group_column' => $groupCol,
                'batch_column' => $batchCol,
                'batch_method' => $batchMethod,
                'time_column' => $timeCol,
                'status_code' => $rStatus,
                'status_label' => self::queueStatusLabel($rStatus),
                'models_completed' => $succeededCnt,
                'models_succeeded' => $succeededCnt,
                'models_failed' => (int) $r['models_failed'],
                'models_running' => (int) $r['models_running'],
                'models_skipped' => (int) $r['models_skipped'],
                'processing_time_sec' => $this->msToSec($r['processing_time'] ?? null),
                'error' => (!empty($r['error'])) ? self::sanitizeString((string) $r['error'], 240) : null,
                'created' => isset($r['created']) ? (string) $r['created'] : null,
            ];
        }

        $mappingRows = $this->fetchAll(
            'SELECT id, drid, class_column, class_type, class_original, class_remapped, class_possition
             FROM dataset_resamples_mappings
             WHERE dqid = :dqid
             ORDER BY drid ASC, id ASC
             LIMIT 100',
            [':dqid' => [$queueId, PDO::PARAM_INT]]
        );
        $mappings = [];
        foreach ($mappingRows as $mr) {
            $rawCol = (string) ($mr['class_column'] ?? '');
            $mappings[] = [
                'drm_id' => (int) $mr['id'],
                'resample_id' => (int) $mr['drid'],
                'class_column' => $this->decodeFeatureName($rawCol, $colMap),
                'class_original' => (string) ($mr['class_original'] ?? ''),
                'class_remapped' => (string) ($mr['class_remapped'] ?? ''),
            ];
        }

        $qStatus = isset($qRow['status']) ? (int) $qRow['status'] : 0;
        $data = [
            'queue_id' => $queueId,
            'name' => (string) ($qRow['name'] ?? ''),
            'file_id' => isset($qRow['ufid']) ? (int) $qRow['ufid'] : null,
            'dataset_name' => $this->formatDisplayFilename((string) ($qRow['display_filename'] ?? ''), (string) ($qRow['extension'] ?? '')),
            'status_code' => $qStatus,
            'status_label' => self::queueStatusLabel($qStatus),
            'processing_time_sec' => $this->msToSec($qRow['processing_time'] ?? null),
            'created' => isset($qRow['created']) ? (string) $qRow['created'] : null,
            'updated' => isset($qRow['updated']) ? (string) $qRow['updated'] : null,
            'link' => '#/apps/supervised-learning/start-exploration?queue=' . $queueId,
            'outcome' => count($outcomes) === 1 ? $outcomes[0] : $outcomes,
            'features_total_selected' => count($features),
            'features' => array_slice($features, 0, 80),
            'exclude_features' => array_slice($excluded, 0, 40),
            'preprocess' => (isset($sel['preProcess']) && is_array($sel['preProcess'])) ? array_values($sel['preProcess']) : [],
            'partition_split' => $sel['partitionSplit'] ?? null,
            'impute' => $qRow['impute'] ?? null,
            'extraction' => $qRow['extraction'] ?? null,
            'backward_selection' => $qRow['backwardSelection'] ?? null,
            'sparsity' => is_numeric($qRow['sparsity'] ?? null) ? round((float) $qRow['sparsity'], 4) : ($qRow['sparsity'] ?? null),
            'packages' => is_array($packagesDecoded) ? array_slice(array_values($packagesDecoded), 0, 60) : $qRow['packages'],
            'resamples' => $resamples,
            'class_mappings' => $mappings,
        ];

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Queue #%d (%s): %s, %d feature(s), %d resample(s)', $queueId, $data['name'], $data['status_label'], count($features), count($resamples)),
            'data' => $data,
        ];
    }

    /**
     * Tool 5: rank_models
     */
    private function toolRankModels(array $args, int $uid): array
    {
        $queueId = (isset($args['queue_id']) && $args['queue_id'] !== null && $args['queue_id'] !== '' && is_numeric($args['queue_id']))
            ? (int) $args['queue_id']
            : null;
        $resampleId = (isset($args['resample_id']) && $args['resample_id'] !== null && $args['resample_id'] !== '' && is_numeric($args['resample_id']))
            ? (int) $args['resample_id']
            : null;
        $requestedMetric = (isset($args['metric']) && is_string($args['metric'])) ? trim($args['metric']) : '';
        $requestedOrder = (isset($args['order']) && is_string($args['order'])) ? strtolower(trim($args['order'])) : '';
        if ($requestedOrder !== 'asc' && $requestedOrder !== 'desc') {
            $requestedOrder = '';
        }
        $limit = $this->clampInt($args['limit'] ?? 10, 1, 20, 10);
        $includeTrain = $this->parseBool($args['include_train'] ?? true, true);

        $sArgs = ['limit' => $limit, 'include_train' => $includeTrain];
        if ($queueId !== null) {
            $sArgs['queue_id'] = $queueId;
        }
        if ($resampleId !== null) {
            $sArgs['resample_id'] = $resampleId;
        }
        if ($requestedMetric !== '') {
            $sArgs['metric'] = self::clampString($requestedMetric, 64);
        }
        if ($requestedOrder !== '') {
            $sArgs['order'] = $requestedOrder;
        }

        if ($queueId !== null) {
            if ($queueId <= 0 || $this->fetchOwnedQueue($queueId, $uid) === null) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
            }
        }
        if ($resampleId !== null) {
            if ($resampleId <= 0 || !$this->ownsResample($resampleId, $uid, $queueId)) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Resample not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested resample was not found for your account.']];
            }
        }

        $sql = 'SELECT m.id, m.drid, m.mpid, m.status, m.training_time, m.created,
                       dr.dqid, dr.problemType, dr.selectedOptions AS resample_options,
                       q.name AS queue_name,
                       f.display_filename, f.extension,
                       mp.internal_id AS algorithm_id, mp.label AS algorithm_label
                FROM models m
                INNER JOIN dataset_resamples dr ON dr.id = m.drid
                INNER JOIN dataset_queue q ON q.id = dr.dqid
                LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
                LEFT JOIN models_packages mp ON mp.id = m.mpid
                WHERE q.uid = :uid AND m.status = 1';
        $params = [':uid' => [$uid, PDO::PARAM_INT]];
        if ($queueId !== null) {
            $sql .= ' AND q.id = :qid';
            $params[':qid'] = [$queueId, PDO::PARAM_INT];
        }
        if ($resampleId !== null) {
            $sql .= ' AND dr.id = :rid';
            $params[':rid'] = [$resampleId, PDO::PARAM_INT];
        }
        $sql .= ' ORDER BY m.id DESC LIMIT 500';

        $modelRows = $this->fetchAll($sql, $params);
        if (empty($modelRows)) {
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => '0 completed models found',
                'data' => [
                    'scope' => $queueId !== null ? ('queue #' . $queueId) : 'all_queues',
                    'total_completed_models' => 0,
                    'models' => [],
                ],
            ];
        }

        $modelIds = [];
        $problemCounts = [];
        foreach ($modelRows as $mr) {
            $modelIds[] = (int) $mr['id'];
            $pt = $this->resolveProblemType($mr['problemType'] ?? null, $mr['resample_options'] ?? null);
            if (!isset($problemCounts[$pt])) {
                $problemCounts[$pt] = 0;
            }
            $problemCounts[$pt]++;
        }
        arsort($problemCounts);
        $dominantProblem = (string) key($problemCounts);

        $perfByModel = $this->loadAggregatedPerformance($modelIds);

        // Collect all metric names present across models
        $availableKeys = [];
        foreach ($perfByModel as $mMetrics) {
            foreach ($mMetrics as $mKey => $info) {
                $availableKeys[strtolower($mKey)] = $mKey;
            }
        }

        if ($requestedMetric !== '') {
            $candidates = self::resolveMetricAliases($requestedMetric);
        } elseif ($dominantProblem === 'regression') {
            $candidates = ['RMSE', 'Rsquared', 'MAE', 'PearsonR', 'SpearmanRho'];
        } elseif ($dominantProblem === 'survival') {
            $candidates = ['CIndex', 'LogRankPValue'];
        } else {
            $candidates = ['PredictAUC', 'Accuracy', 'BalancedAccuracy', 'Balanced Accuracy', 'F1', 'prAUC', 'Kappa'];
        }

        $chosenMetric = '';
        foreach ($candidates as $cand) {
            $lc = strtolower($cand);
            if (isset($availableKeys[$lc])) {
                $chosenMetric = $availableKeys[$lc];
                break;
            }
        }

        if ($chosenMetric === '') {
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => 'No models had metric ' . ($requestedMetric !== '' ? $requestedMetric : $candidates[0]),
                'data' => [
                    'scope' => $queueId !== null ? ('queue #' . $queueId) : 'all_queues',
                    'requested_metric' => $requestedMetric !== '' ? $requestedMetric : $candidates[0],
                    'available_metrics' => array_slice(array_values($availableKeys), 0, 40),
                    'total_completed_models' => count($modelRows),
                    'models' => [],
                ],
            ];
        }

        $lowerBetter = self::isLowerBetterMetric($chosenMetric);
        $order = ($requestedOrder !== '') ? $requestedOrder : ($lowerBetter ? 'asc' : 'desc');

        $scored = [];
        $missingMetricCount = 0;
        foreach ($modelRows as $mr) {
            $mid = (int) $mr['id'];
            $mMetrics = isset($perfByModel[$mid]) ? $perfByModel[$mid] : [];
            $matched = $this->pickMetricEntry($mMetrics, $requestedMetric !== '' ? $candidates : [$chosenMetric]);
            if ($matched === null) {
                $missingMetricCount++;
                continue;
            }
            $pt = $this->resolveProblemType($mr['problemType'] ?? null, $mr['resample_options'] ?? null);
            $holdoutKeys = ($pt === 'regression')
                ? self::$regressionHoldoutKeys
                : (($pt === 'survival') ? self::$survivalHoldoutKeys : self::$classificationHoldoutKeys);
            $trainKeys = ($pt === 'regression')
                ? self::$regressionTrainKeys
                : (($pt === 'survival') ? self::$survivalTrainKeys : self::$classificationTrainKeys);

            $holdoutDict = $this->extractMetricDict($mMetrics, $holdoutKeys);
            $trainDict = $includeTrain ? $this->extractMetricDict($mMetrics, $trainKeys) : null;
            $gapInfo = $this->computeTrainTestGap($mMetrics, $matched['name']);

            $entry = [
                'model_id' => $mid,
                'queue_id' => (int) $mr['dqid'],
                'queue_name' => (string) ($mr['queue_name'] ?? ''),
                'resample_id' => (int) $mr['drid'],
                'dataset_name' => $this->formatDisplayFilename((string) ($mr['display_filename'] ?? ''), (string) ($mr['extension'] ?? '')),
                'algorithm_id' => (string) ($mr['algorithm_id'] ?? ('mp_' . $mr['mpid'])),
                'algorithm_label' => (string) ($mr['algorithm_label'] ?? ($mr['algorithm_id'] ?? '')),
                'problem_type' => $pt,
                'metric_name' => $matched['name'],
                'metric_scope' => $matched['scope'],
                'metric_value' => $matched['value'],
                'metrics' => $holdoutDict,
                'train_test_gap' => $gapInfo !== null ? $gapInfo['gap'] : null,
                'training_time_sec' => $this->msToSec($mr['training_time'] ?? null),
            ];
            if ($includeTrain) {
                $entry['train_metrics'] = $trainDict;
            }
            if ($gapInfo !== null) {
                $entry['train_metric_paired'] = $gapInfo['train_metric'];
            }
            $scored[] = $entry;
        }

        usort($scored, function ($a, $b) use ($order) {
            if ($a['metric_value'] == $b['metric_value']) {
                return $a['model_id'] <=> $b['model_id'];
            }
            if ($order === 'asc') {
                return ($a['metric_value'] < $b['metric_value']) ? -1 : 1;
            }
            return ($a['metric_value'] > $b['metric_value']) ? -1 : 1;
        });

        $totalRanked = count($scored);
        $top = array_slice($scored, 0, $limit);
        foreach ($top as $idx => &$row) {
            $row = array_merge(['rank' => $idx + 1], $row);
        }
        unset($row);

        $summary = sprintf(
            '%d model%s ranked by %s (%s)%s',
            count($top),
            count($top) === 1 ? '' : 's',
            $chosenMetric,
            $order,
            $queueId !== null ? (' in queue #' . $queueId) : ' across all queues'
        );

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => $summary,
            'data' => [
                'scope' => $queueId !== null ? ('queue #' . $queueId) : 'all_queues',
                'metric' => $chosenMetric,
                'order' => $order,
                'lower_is_better' => $lowerBetter,
                'gap_note' => 'Positive train_test_gap means stronger performance on training than holdout (potential overfitting).',
                'total_completed_models' => count($modelRows),
                'total_ranked' => $totalRanked,
                'models_without_metric' => $missingMetricCount,
                'models' => $top,
            ],
        ];
    }

    /**
     * Tool 6: get_model_details
     */
    private function toolGetModelDetails(array $args, int $uid): array
    {
        $modelId = isset($args['model_id']) && is_numeric($args['model_id']) ? (int) $args['model_id'] : 0;
        $sArgs = ['model_id' => $modelId];
        if ($modelId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid model_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer model_id is required.']];
        }

        $row = $this->fetchOne(
            'SELECT m.id, m.drid, m.mpid, m.status, m.error, m.training_time, m.processing_time, m.created,
                    dr.dqid, dr.samples_total, dr.samples_training, dr.samples_testing, dr.features_total,
                    dr.problemType, dr.selectedOptions AS resample_options,
                    q.name AS queue_name, q.selectedOptions,
                    f.display_filename, f.extension, f.details AS file_details,
                    mp.internal_id AS algorithm_id, mp.label AS algorithm_label
             FROM models m
             INNER JOIN dataset_resamples dr ON dr.id = m.drid
             INNER JOIN dataset_queue q ON q.id = dr.dqid
             LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
             LEFT JOIN models_packages mp ON mp.id = m.mpid
             WHERE m.id = :mid AND q.uid = :uid
             LIMIT 1',
            [
                ':mid' => [$modelId, PDO::PARAM_INT],
                ':uid' => [$uid, PDO::PARAM_INT],
            ]
        );

        if ($row === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Model #' . $modelId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested model was not found for your account.']];
        }

        $queueId = (int) $row['dqid'];
        $resampleId = (int) $row['drid'];
        $colMap = $this->buildColumnLabelMap($row, ['details' => $row['file_details'] ?? null]);
        $classMap = $this->buildClassLabelMap($queueId, $resampleId);

        $perfRows = $this->fetchAll(
            'SELECT mp.drm_id, mpv.value AS metric_name, mp.prefValue
             FROM models_performance mp
             INNER JOIN models_performance_variables mpv ON mpv.id = mp.mpvid
             WHERE mp.mid = :mid
               AND mp.prefValue IS NOT NULL
               AND mp.prefValue != \'\'
               AND mp.prefValue NOT IN (\'NA\', \'NaN\', \'Inf\', \'-Inf\')
             ORDER BY mp.drm_id ASC, mpv.value ASC',
            [':mid' => [$modelId, PDO::PARAM_INT]]
        );

        $metricsOverall = [];
        $metricsByClass = [];
        foreach ($perfRows as $pr) {
            $rawVal = trim((string) $pr['prefValue']);
            if (!is_numeric($rawVal)) {
                continue;
            }
            $numVal = (float) $rawVal;
            if (is_nan($numVal) || is_infinite($numVal)) {
                continue;
            }
            $numVal = round($numVal, 6);
            $drmId = (int) $pr['drm_id'];
            $mName = (string) $pr['metric_name'];
            if ($drmId === 0) {
                $metricsOverall[$mName] = $numVal;
            } else {
                $cLabel = isset($classMap[$drmId]) ? $classMap[$drmId] : ('class_' . $drmId);
                if (!isset($metricsByClass[$cLabel])) {
                    $metricsByClass[$cLabel] = [];
                }
                $metricsByClass[$cLabel][$mName] = $numVal;
            }
        }

        $agg = $this->loadAggregatedPerformance([$modelId]);
        $mAgg = isset($agg[$modelId]) ? $agg[$modelId] : [];
        $gaps = [];
        foreach (array_keys(self::$trainMetricPairs) as $hm) {
            $g = $this->computeTrainTestGap($mAgg, $hm);
            if ($g !== null) {
                $gaps[$hm] = $g;
            }
        }

        $viResult = $this->loadSingleModelFeatures($modelId, $colMap, $classMap, null, 15);
        $statusCode = (int) $row['status'];
        $algoId = (string) ($row['algorithm_id'] ?? ('mp_' . $row['mpid']));

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Model #%d (%s) in queue #%d — %d overall metric(s)', $modelId, $algoId, $queueId, count($metricsOverall)),
            'data' => [
                'model_id' => $modelId,
                'queue_id' => $queueId,
                'queue_name' => (string) ($row['queue_name'] ?? ''),
                'resample_id' => $resampleId,
                'dataset_name' => $this->formatDisplayFilename((string) ($row['display_filename'] ?? ''), (string) ($row['extension'] ?? '')),
                'algorithm_id' => $algoId,
                'algorithm_label' => (string) ($row['algorithm_label'] ?? $algoId),
                'problem_type' => $this->resolveProblemType($row['problemType'] ?? null, $row['resample_options'] ?? null),
                'status_code' => $statusCode,
                'status_label' => $statusCode > 0 ? 'completed' : 'failed',
                'error' => ($statusCode <= 0 && !empty($row['error'])) ? self::sanitizeString((string) $row['error'], 300) : null,
                'samples_total' => $row['samples_total'] !== null ? (int) $row['samples_total'] : null,
                'samples_training' => $row['samples_training'] !== null ? (int) $row['samples_training'] : null,
                'samples_testing' => $row['samples_testing'] !== null ? (int) $row['samples_testing'] : null,
                'features_total' => $row['features_total'] !== null ? (int) $row['features_total'] : null,
                'training_time_sec' => $this->msToSec($row['training_time'] ?? null),
                'created' => isset($row['created']) ? (string) $row['created'] : null,
                'link' => '#/apps/supervised-learning/start-exploration?queue=' . $queueId,
                'metrics_overall' => $metricsOverall,
                'metrics_by_class' => $metricsByClass,
                'train_test_gaps' => $gaps,
                'top_features' => $viResult['features'],
                'feature_importance_note' => $viResult['note'],
            ],
        ];
    }

    /**
     * Tool 7: get_feature_importance
     */
    private function toolGetFeatureImportance(array $args, int $uid): array
    {
        $modelId = (isset($args['model_id']) && $args['model_id'] !== null && $args['model_id'] !== '' && is_numeric($args['model_id']))
            ? (int) $args['model_id']
            : null;
        $queueId = (isset($args['queue_id']) && $args['queue_id'] !== null && $args['queue_id'] !== '' && is_numeric($args['queue_id']))
            ? (int) $args['queue_id']
            : null;
        $resampleId = (isset($args['resample_id']) && $args['resample_id'] !== null && $args['resample_id'] !== '' && is_numeric($args['resample_id']))
            ? (int) $args['resample_id']
            : null;
        $classLabel = (isset($args['class_label']) && is_string($args['class_label']) && trim($args['class_label']) !== '')
            ? trim($args['class_label'])
            : null;
        $topN = $this->clampInt($args['top_n'] ?? 15, 1, 50, 15);

        $sArgs = ['top_n' => $topN];
        if ($modelId !== null) {
            $sArgs['model_id'] = $modelId;
        }
        if ($queueId !== null) {
            $sArgs['queue_id'] = $queueId;
        }
        if ($resampleId !== null) {
            $sArgs['resample_id'] = $resampleId;
        }
        if ($classLabel !== null) {
            $sArgs['class_label'] = self::clampString($classLabel, 64);
        }

        if ($modelId !== null && $modelId > 0) {
            $mRow = $this->fetchOne(
                'SELECT m.id, m.drid, dr.dqid, q.name AS queue_name, q.selectedOptions,
                        f.details AS file_details, mp.internal_id AS algorithm_id, mp.label AS algorithm_label
                 FROM models m
                 INNER JOIN dataset_resamples dr ON dr.id = m.drid
                 INNER JOIN dataset_queue q ON q.id = dr.dqid
                 LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
                 LEFT JOIN models_packages mp ON mp.id = m.mpid
                 WHERE m.id = :mid AND q.uid = :uid
                 LIMIT 1',
                [
                    ':mid' => [$modelId, PDO::PARAM_INT],
                    ':uid' => [$uid, PDO::PARAM_INT],
                ]
            );
            if ($mRow === null) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Model #' . $modelId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested model was not found for your account.']];
            }

            $qid = (int) $mRow['dqid'];
            $colMap = $this->buildColumnLabelMap($mRow, ['details' => $mRow['file_details'] ?? null]);
            $classMap = $this->buildClassLabelMap($qid, (int) $mRow['drid']);
            $vi = $this->loadSingleModelFeatures($modelId, $colMap, $classMap, $classLabel, $topN);

            $algoId = (string) ($mRow['algorithm_id'] ?? '');
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => sprintf('Top %d feature(s) for model #%d (%s)', count($vi['features']), $modelId, $algoId),
                'data' => [
                    'mode' => 'single_model',
                    'model_id' => $modelId,
                    'queue_id' => $qid,
                    'queue_name' => (string) ($mRow['queue_name'] ?? ''),
                    'algorithm_id' => $algoId,
                    'algorithm_label' => (string) ($mRow['algorithm_label'] ?? $algoId),
                    'class_filter' => $classLabel,
                    'available_classes' => $vi['available_classes'],
                    'total_features' => $vi['total_features'],
                    'features' => $vi['features'],
                    'note' => $vi['note'],
                ],
            ];
        }

        if ($queueId === null || $queueId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'model_id or queue_id required', 'data' => ['error_code' => 'invalid_args', 'error' => 'Provide either model_id or queue_id.']];
        }

        $qRow = $this->fetchOwnedQueue($queueId, $uid);
        if ($qRow === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }
        if ($resampleId !== null && ($resampleId <= 0 || !$this->ownsResample($resampleId, $uid, $queueId))) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Resample not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested resample was not found in this queue.']];
        }

        $colMap = $this->buildColumnLabelMap($qRow, ['details' => $qRow['file_details'] ?? null]);
        $classMap = $this->buildClassLabelMap($queueId, $resampleId);

        $mSql = 'SELECT m.id, m.drid, mp.internal_id AS algorithm_id
                 FROM models m
                 INNER JOIN dataset_resamples dr ON dr.id = m.drid
                 LEFT JOIN models_packages mp ON mp.id = m.mpid
                 WHERE dr.dqid = :qid AND m.status = 1';
        $mParams = [':qid' => [$queueId, PDO::PARAM_INT]];
        if ($resampleId !== null) {
            $mSql .= ' AND dr.id = :rid';
            $mParams[':rid'] = [$resampleId, PDO::PARAM_INT];
        }
        $mSql .= ' ORDER BY m.id ASC LIMIT 200';
        $models = $this->fetchAll($mSql, $mParams);

        if (empty($models)) {
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => '0 completed models in queue #' . $queueId,
                'data' => ['mode' => 'queue_consensus', 'queue_id' => $queueId, 'total_models_with_vi' => 0, 'features' => []],
            ];
        }

        // Build readable unique label per model for per_model_ranks
        $algoCounts = [];
        foreach ($models as $m) {
            $aid = (string) ($m['algorithm_id'] ?? ('model_' . $m['id']));
            $algoCounts[$aid] = isset($algoCounts[$aid]) ? ($algoCounts[$aid] + 1) : 1;
        }
        $modelLabels = [];
        $modelIds = [];
        foreach ($models as $m) {
            $mid = (int) $m['id'];
            $aid = (string) ($m['algorithm_id'] ?? ('model_' . $mid));
            $modelLabels[$mid] = ($algoCounts[$aid] > 1) ? ($aid . '#' . $mid) : $aid;
            $modelIds[] = $mid;
        }

        $dedupByModel = $this->loadDeduplicatedVariablesForModels($modelIds, $classMap, $classLabel);
        $modelsWithVi = [];
        $byFeature = [];
        $zeroScoreModels = [];

        foreach ($dedupByModel as $mid => $featMap) {
            if (empty($featMap)) {
                continue;
            }
            $modelsWithVi[$mid] = true;
            $allZero = true;
            foreach ($featMap as $internal => $entry) {
                if (($entry['score_no'] !== null && abs($entry['score_no']) > 0.0) || ($entry['score_perc'] !== null && abs($entry['score_perc']) > 0.0)) {
                    $allZero = false;
                }
                if (!isset($byFeature[$internal])) {
                    $byFeature[$internal] = [
                        'feature' => $this->decodeFeatureName($internal, $colMap),
                        'internal_name' => $internal,
                        'ranks' => [],
                        'scores_no' => [],
                        'scores_perc' => [],
                        'per_model_ranks' => [],
                    ];
                }
                $byFeature[$internal]['ranks'][] = $entry['rank'];
                if ($entry['score_no'] !== null) {
                    $byFeature[$internal]['scores_no'][] = $entry['score_no'];
                }
                if ($entry['score_perc'] !== null) {
                    $byFeature[$internal]['scores_perc'][] = $entry['score_perc'];
                }
                $byFeature[$internal]['per_model_ranks'][$modelLabels[$mid]] = $entry['rank'];
            }
            if ($allZero) {
                $zeroScoreModels[] = $modelLabels[$mid];
            }
        }

        $totalModelsWithVi = count($modelsWithVi);
        $consensus = [];
        foreach ($byFeature as $agg) {
            $ranks = $agg['ranks'];
            sort($ranks, SORT_NUMERIC);
            $n = count($ranks);
            $meanRank = round(array_sum($ranks) / $n, 3);
            $midIdx = (int) floor($n / 2);
            $medianRank = ($n % 2 === 1) ? (float) $ranks[$midIdx] : round(($ranks[$midIdx - 1] + $ranks[$midIdx]) / 2.0, 3);
            $top5 = 0;
            $top10 = 0;
            foreach ($ranks as $rk) {
                if ($rk <= 5) {
                    $top5++;
                }
                if ($rk <= 10) {
                    $top10++;
                }
            }
            $meanScoreNo = !empty($agg['scores_no']) ? round(array_sum($agg['scores_no']) / count($agg['scores_no']), 6) : null;
            $meanScorePerc = !empty($agg['scores_perc']) ? round(array_sum($agg['scores_perc']) / count($agg['scores_perc']), 4) : null;

            $perModelRanks = $agg['per_model_ranks'];
            if (count($perModelRanks) > 16) {
                asort($perModelRanks, SORT_NUMERIC);
                $perModelRanks = array_slice($perModelRanks, 0, 16, true);
            }

            $consensus[] = [
                'feature' => $agg['feature'],
                'internal_name' => $agg['internal_name'],
                'mean_rank' => $meanRank,
                'median_rank' => $medianRank,
                'best_rank' => $ranks[0],
                'models_present' => $n,
                'total_models_with_vi' => $totalModelsWithVi,
                'top5_count' => $top5,
                'top10_count' => $top10,
                'mean_score_no' => $meanScoreNo,
                'mean_score_perc' => $meanScorePerc,
                'per_model_ranks' => $perModelRanks,
            ];
        }

        usort($consensus, function ($a, $b) {
            if ($a['mean_rank'] != $b['mean_rank']) {
                return ($a['mean_rank'] < $b['mean_rank']) ? -1 : 1;
            }
            if ($a['models_present'] !== $b['models_present']) {
                return $b['models_present'] <=> $a['models_present'];
            }
            $spA = $a['mean_score_perc'] !== null ? $a['mean_score_perc'] : -1.0e12;
            $spB = $b['mean_score_perc'] !== null ? $b['mean_score_perc'] : -1.0e12;
            if ($spA != $spB) {
                return ($spA > $spB) ? -1 : 1;
            }
            $snA = $a['mean_score_no'] !== null ? $a['mean_score_no'] : -1.0e12;
            $snB = $b['mean_score_no'] !== null ? $b['mean_score_no'] : -1.0e12;
            if ($snA != $snB) {
                return ($snA > $snB) ? -1 : 1;
            }
            return strcasecmp($a['feature'], $b['feature']);
        });

        $totalUnique = count($consensus);
        $top = array_slice($consensus, 0, $topN);
        foreach ($top as $idx => &$item) {
            $item = array_merge(['consensus_rank' => $idx + 1], $item);
        }
        unset($item);

        $note = null;
        if (!empty($zeroScoreModels)) {
            $note = 'All raw variable importance scores were 0/null for: ' . implode(', ', array_slice($zeroScoreModels, 0, 10)) . ' (default ordering ranks may reflect tie order).';
        }

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Top %d consensus feature(s) across %d model(s) in queue #%d', count($top), $totalModelsWithVi, $queueId),
            'data' => [
                'mode' => 'queue_consensus',
                'queue_id' => $queueId,
                'queue_name' => (string) ($qRow['name'] ?? ''),
                'resample_id' => $resampleId,
                'class_filter' => $classLabel,
                'total_completed_models' => count($models),
                'total_models_with_vi' => $totalModelsWithVi,
                'total_unique_features' => $totalUnique,
                'features' => $top,
                'note' => $note,
            ],
        ];
    }

    /**
     * Tool 8: compare_models
     */
    private function toolCompareModels(array $args, int $uid): array
    {
        $rawIds = isset($args['model_ids']) && is_array($args['model_ids']) ? $args['model_ids'] : [];
        $modelIds = [];
        $seen = [];
        foreach ($rawIds as $rid) {
            if (is_numeric($rid)) {
                $id = (int) $rid;
                if ($id > 0 && !isset($seen[$id])) {
                    $seen[$id] = true;
                    $modelIds[] = $id;
                }
            }
        }
        $topFeatures = $this->clampInt($args['top_features'] ?? 15, 1, 30, 15);
        $sArgs = ['model_ids' => array_slice($modelIds, 0, 10), 'top_features' => $topFeatures];

        if (count($modelIds) < 2 || count($modelIds) > 8) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => '2 to 8 unique model_ids required', 'data' => ['error_code' => 'invalid_args', 'error' => 'Provide between 2 and 8 unique positive integer model_ids.']];
        }

        $placeholders = [];
        $params = [':uid' => [$uid, PDO::PARAM_INT]];
        foreach ($modelIds as $i => $mid) {
            $ph = ':m' . $i;
            $placeholders[] = $ph;
            $params[$ph] = [$mid, PDO::PARAM_INT];
        }

        $rows = $this->fetchAll(
            'SELECT m.id, m.drid, m.mpid, m.status, m.training_time,
                    dr.dqid, dr.problemType, dr.selectedOptions AS resample_options,
                    q.name AS queue_name, q.selectedOptions,
                    f.display_filename, f.extension, f.details AS file_details,
                    mp.internal_id AS algorithm_id, mp.label AS algorithm_label
             FROM models m
             INNER JOIN dataset_resamples dr ON dr.id = m.drid
             INNER JOIN dataset_queue q ON q.id = dr.dqid
             LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
             LEFT JOIN models_packages mp ON mp.id = m.mpid
             WHERE q.uid = :uid AND m.id IN (' . implode(', ', $placeholders) . ')',
            $params
        );

        if (count($rows) !== count($modelIds)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'One or more models not found', 'data' => ['error_code' => 'not_found', 'error' => 'One or more requested models were not found for your account.']];
        }

        $rowById = [];
        foreach ($rows as $r) {
            $rowById[(int) $r['id']] = $r;
        }

        $perfByModel = $this->loadAggregatedPerformance($modelIds);
        $metricOrder = array_unique(array_merge(
            self::$classificationHoldoutKeys,
            self::$regressionHoldoutKeys,
            self::$survivalHoldoutKeys,
            ['TrainAUC', 'TrainAccuracy', 'TrainBalanced_Accuracy', 'TrainRMSE', 'TrainRsquared', 'TrainMAE', 'TrainCIndex', 'TrainlogLoss']
        ));

        $modelsMeta = [];
        $trainTestGaps = [];
        $topFeatByModel = [];
        $featSets = [];
        $featFreq = [];

        foreach ($modelIds as $mid) {
            $r = $rowById[$mid];
            $qid = (int) $r['dqid'];
            $algoId = (string) ($r['algorithm_id'] ?? ('mp_' . $r['mpid']));
            $modelsMeta[] = [
                'model_id' => $mid,
                'queue_id' => $qid,
                'queue_name' => (string) ($r['queue_name'] ?? ''),
                'resample_id' => (int) $r['drid'],
                'dataset_name' => $this->formatDisplayFilename((string) ($r['display_filename'] ?? ''), (string) ($r['extension'] ?? '')),
                'algorithm_id' => $algoId,
                'algorithm_label' => (string) ($r['algorithm_label'] ?? $algoId),
                'problem_type' => $this->resolveProblemType($r['problemType'] ?? null, $r['resample_options'] ?? null),
                'status_label' => ((int) $r['status'] > 0) ? 'completed' : 'failed',
                'training_time_sec' => $this->msToSec($r['training_time'] ?? null),
            ];

            $mAgg = isset($perfByModel[$mid]) ? $perfByModel[$mid] : [];
            $mGaps = [];
            foreach (['PredictAUC', 'Accuracy', 'BalancedAccuracy', 'Balanced Accuracy', 'F1', 'prAUC', 'RMSE', 'Rsquared', 'MAE', 'CIndex'] as $gk) {
                $g = $this->computeTrainTestGap($mAgg, $gk);
                if ($g !== null) {
                    $mGaps[$gk] = $g['gap'];
                }
            }
            $trainTestGaps[(string) $mid] = $mGaps;

            $colMap = $this->buildColumnLabelMap($r, ['details' => $r['file_details'] ?? null]);
            $classMap = $this->buildClassLabelMap($qid, (int) $r['drid']);
            $vi = $this->loadSingleModelFeatures($mid, $colMap, $classMap, null, $topFeatures);
            $names = [];
            foreach ($vi['features'] as $fv) {
                $names[] = $fv['feature'];
                if (!isset($featFreq[$fv['feature']])) {
                    $featFreq[$fv['feature']] = [];
                }
                $featFreq[$fv['feature']][] = $mid;
            }
            $topFeatByModel[(string) $mid] = $names;
            $featSets[$mid] = $names;
        }

        $metricsTable = [];
        foreach ($metricOrder as $mKey) {
            $vals = [];
            foreach ($modelIds as $mid) {
                if (isset($perfByModel[$mid][$mKey])) {
                    $vals[$mid] = $perfByModel[$mid][$mKey]['value'];
                }
            }
            if (empty($vals)) {
                continue;
            }
            $lower = self::isLowerBetterMetric($mKey);
            $bestMid = null;
            $bestVal = null;
            foreach ($vals as $mid => $val) {
                if ($bestVal === null || ($lower ? ($val < $bestVal) : ($val > $bestVal))) {
                    $bestVal = $val;
                    $bestMid = $mid;
                }
            }
            $strVals = [];
            $deltas = [];
            foreach ($modelIds as $mid) {
                if (array_key_exists($mid, $vals)) {
                    $strVals[(string) $mid] = $vals[$mid];
                    $deltas[(string) $mid] = round($vals[$mid] - $bestVal, 6);
                } else {
                    $strVals[(string) $mid] = null;
                    $deltas[(string) $mid] = null;
                }
            }
            $metricsTable[] = [
                'metric' => $mKey,
                'lower_is_better' => $lower,
                'best_model_id' => $bestMid,
                'best_value' => $bestVal,
                'values' => $strVals,
                'deltas_vs_best' => $deltas,
            ];
        }

        $nonEmptySets = [];
        foreach ($modelIds as $mid) {
            if (!empty($featSets[$mid])) {
                $nonEmptySets[$mid] = $featSets[$mid];
            }
        }
        $sharedAll = [];
        if (count($nonEmptySets) >= 2) {
            $lists = array_values($nonEmptySets);
            $sharedAll = $lists[0];
            for ($k = 1; $k < count($lists); $k++) {
                $sharedAll = array_values(array_intersect($sharedAll, $lists[$k]));
            }
        }

        $uniqueByModel = [];
        foreach ($modelIds as $mid) {
            $others = [];
            foreach ($modelIds as $oid) {
                if ($oid !== $mid) {
                    foreach ($featSets[$oid] as $fn) {
                        $others[$fn] = true;
                    }
                }
            }
            $uniq = [];
            foreach ($featSets[$mid] as $fn) {
                if (!isset($others[$fn])) {
                    $uniq[] = $fn;
                }
            }
            $uniqueByModel[(string) $mid] = $uniq;
        }

        $freqRows = [];
        foreach ($featFreq as $fname => $mids) {
            $freqRows[] = ['feature' => $fname, 'count' => count($mids), 'model_ids' => $mids];
        }
        usort($freqRows, function ($a, $b) {
            if ($a['count'] !== $b['count']) {
                return $b['count'] <=> $a['count'];
            }
            return strcasecmp($a['feature'], $b['feature']);
        });

        $pairwise = [];
        $nModels = count($modelIds);
        for ($i = 0; $i < $nModels; $i++) {
            for ($j = $i + 1; $j < $nModels; $j++) {
                $aId = $modelIds[$i];
                $bId = $modelIds[$j];
                $inter = count(array_intersect($featSets[$aId], $featSets[$bId]));
                $union = count(array_unique(array_merge($featSets[$aId], $featSets[$bId])));
                $pairwise[] = [
                    'model_a' => $aId,
                    'model_b' => $bId,
                    'pair' => $rowById[$aId]['algorithm_id'] . '(#' . $aId . ') vs ' . $rowById[$bId]['algorithm_id'] . '(#' . $bId . ')',
                    'intersection_count' => $inter,
                    'union_count' => $union,
                    'jaccard' => $union > 0 ? round($inter / $union, 4) : null,
                ];
            }
        }

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Compared %d models across %d metric(s)', $nModels, count($metricsTable)),
            'data' => [
                'models' => $modelsMeta,
                'metrics_table' => $metricsTable,
                'train_test_gaps' => $trainTestGaps,
                'top_k_features' => $topFeatures,
                'top_features_by_model' => $topFeatByModel,
                'shared_features_all' => $sharedAll,
                'unique_features_by_model' => $uniqueByModel,
                'feature_frequency' => array_slice($freqRows, 0, 25),
                'pairwise_jaccard' => $pairwise,
            ],
        ];
    }

    /**
     * Tool 9: search_feature_across_models
     */
    private function toolSearchFeatureAcrossModels(array $args, int $uid): array
    {
        $needle = isset($args['feature_name']) && is_string($args['feature_name']) ? trim($args['feature_name']) : '';
        $queueId = (isset($args['queue_id']) && $args['queue_id'] !== null && $args['queue_id'] !== '' && is_numeric($args['queue_id']))
            ? (int) $args['queue_id']
            : null;
        $limit = $this->clampInt($args['limit'] ?? 20, 1, 40, 20);

        $sArgs = ['feature_name' => self::clampString($needle, 64), 'limit' => $limit];
        if ($queueId !== null) {
            $sArgs['queue_id'] = $queueId;
        }
        if ($needle === '' || strlen($needle) > 120) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid feature_name', 'data' => ['error_code' => 'invalid_args', 'error' => 'feature_name must be a non-empty string (1..120 chars).']];
        }

        $qSql = 'SELECT q.id, q.name, q.selectedOptions, f.display_filename, f.extension, f.details AS file_details
                 FROM dataset_queue q
                 LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
                 WHERE q.uid = :uid';
        $qParams = [':uid' => [$uid, PDO::PARAM_INT]];
        if ($queueId !== null) {
            if ($queueId <= 0) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid queue_id', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
            }
            $qSql .= ' AND q.id = :qid';
            $qParams[':qid'] = [$queueId, PDO::PARAM_INT];
        }
        $qSql .= ' ORDER BY q.id DESC LIMIT 100';
        $qRows = $this->fetchAll($qSql, $qParams);

        if ($queueId !== null && empty($qRows)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }
        if (empty($qRows)) {
            return ['ok' => true, 'sanitized_args' => $sArgs, 'summary' => '0 matches found', 'data' => ['query' => $needle, 'count' => 0, 'matches' => []]];
        }

        $queueInfo = [];
        $matchedInternalsGlobal = [];
        foreach ($qRows as $qr) {
            $qid = (int) $qr['id'];
            $colMap = $this->buildColumnLabelMap($qr, ['details' => $qr['file_details'] ?? null]);
            $queueInfo[$qid] = [
                'name' => (string) ($qr['name'] ?? ''),
                'dataset_name' => $this->formatDisplayFilename((string) ($qr['display_filename'] ?? ''), (string) ($qr['extension'] ?? '')),
                'col_map' => $colMap,
            ];
            foreach ($colMap as $internal => $orig) {
                if (stripos($orig, $needle) !== false || stripos($internal, $needle) !== false) {
                    $matchedInternalsGlobal[$internal] = true;
                }
            }
        }

        $qIds = array_keys($queueInfo);
        $qPh = [];
        $params = [':uid' => [$uid, PDO::PARAM_INT]];
        foreach ($qIds as $i => $qid) {
            $ph = ':q' . $i;
            $qPh[] = $ph;
            $params[$ph] = [$qid, PDO::PARAM_INT];
        }

        $featConditions = ["mv.feature_name LIKE :likeNeedle ESCAPE '\\\\'"];
        $params[':likeNeedle'] = ['%' . $this->escapeLike($needle) . '%', PDO::PARAM_STR];
        $internalList = array_slice(array_keys($matchedInternalsGlobal), 0, 200);
        if (!empty($internalList)) {
            $fPh = [];
            foreach ($internalList as $j => $iname) {
                $ph = ':fn' . $j;
                $fPh[] = $ph;
                $params[$ph] = [$iname, PDO::PARAM_STR];
            }
            $featConditions[] = 'mv.feature_name IN (' . implode(', ', $fPh) . ')';
        }

        $sql = 'SELECT mv.mid, mv.feature_name, mv.drm_id, mv.score_perc, mv.score_no, mv.rank,
                       m.drid, dr.dqid, mp.internal_id AS algorithm_id, mp.label AS algorithm_label
                FROM models_variables mv
                INNER JOIN models m ON m.id = mv.mid AND m.status = 1
                INNER JOIN dataset_resamples dr ON dr.id = m.drid
                INNER JOIN dataset_queue q ON q.id = dr.dqid
                LEFT JOIN models_packages mp ON mp.id = m.mpid
                WHERE q.uid = :uid
                  AND q.id IN (' . implode(', ', $qPh) . ')
                  AND (' . implode(' OR ', $featConditions) . ')
                ORDER BY mv.rank ASC
                LIMIT 1000';

        $rows = $this->fetchAll($sql, $params);
        $grouped = [];
        foreach ($rows as $r) {
            $qid = (int) $r['dqid'];
            $mid = (int) $r['mid'];
            $internal = (string) $r['feature_name'];
            $decoded = $this->decodeFeatureName($internal, $queueInfo[$qid]['col_map']);
            // Re-verify match within this specific queue's column mapping
            if (stripos($decoded, $needle) === false && stripos($internal, $needle) === false) {
                continue;
            }
            $gKey = $mid . "\0" . $internal;
            $drmId = (int) $r['drm_id'];
            if (!isset($grouped[$gKey])) {
                $grouped[$gKey] = [
                    'model_id' => $mid,
                    'queue_id' => $qid,
                    'queue_name' => $queueInfo[$qid]['name'],
                    'resample_id' => (int) $r['drid'],
                    'dataset_name' => $queueInfo[$qid]['dataset_name'],
                    'algorithm_id' => (string) ($r['algorithm_id'] ?? ''),
                    'algorithm_label' => (string) ($r['algorithm_label'] ?? ''),
                    'feature' => $decoded,
                    'internal_name' => $internal,
                    'has_overall' => false,
                    'overall_rank' => null,
                    'overall_score_no' => null,
                    'overall_score_perc' => null,
                    'ranks' => [],
                    'scores_no' => [],
                    'scores_perc' => [],
                ];
            }
            $rankVal = is_numeric($r['rank']) ? (int) $r['rank'] : 999999;
            $sNo = is_numeric($r['score_no']) ? (float) $r['score_no'] : null;
            $sPerc = is_numeric($r['score_perc']) ? (float) $r['score_perc'] : null;
            if ($drmId === 0) {
                $grouped[$gKey]['has_overall'] = true;
                $grouped[$gKey]['overall_rank'] = $rankVal;
                $grouped[$gKey]['overall_score_no'] = $sNo;
                $grouped[$gKey]['overall_score_perc'] = $sPerc;
            } else {
                $grouped[$gKey]['ranks'][] = $rankVal;
                if ($sNo !== null) {
                    $grouped[$gKey]['scores_no'][] = $sNo;
                }
                if ($sPerc !== null) {
                    $grouped[$gKey]['scores_perc'][] = $sPerc;
                }
            }
        }

        $matches = [];
        foreach ($grouped as $g) {
            if ($g['has_overall']) {
                $rank = $g['overall_rank'];
                $sNo = $g['overall_score_no'] !== null ? round($g['overall_score_no'], 6) : null;
                $sPerc = $g['overall_score_perc'] !== null ? round($g['overall_score_perc'], 4) : null;
            } else {
                $rank = !empty($g['ranks']) ? min($g['ranks']) : 999999;
                $sNo = !empty($g['scores_no']) ? round(array_sum($g['scores_no']) / count($g['scores_no']), 6) : null;
                $sPerc = !empty($g['scores_perc']) ? round(array_sum($g['scores_perc']) / count($g['scores_perc']), 4) : null;
            }
            $matches[] = [
                'rank' => $rank,
                'feature' => $g['feature'],
                'internal_name' => $g['internal_name'],
                'score_perc' => $sPerc,
                'score_no' => $sNo,
                'model_id' => $g['model_id'],
                'algorithm_id' => $g['algorithm_id'],
                'algorithm_label' => $g['algorithm_label'],
                'queue_id' => $g['queue_id'],
                'queue_name' => $g['queue_name'],
                'resample_id' => $g['resample_id'],
                'dataset_name' => $g['dataset_name'],
            ];
        }

        usort($matches, function ($a, $b) {
            if ($a['rank'] !== $b['rank']) {
                return $a['rank'] <=> $b['rank'];
            }
            $spA = $a['score_perc'] !== null ? $a['score_perc'] : -1.0e12;
            $spB = $b['score_perc'] !== null ? $b['score_perc'] : -1.0e12;
            if ($spA != $spB) {
                return ($spA > $spB) ? -1 : 1;
            }
            return $a['model_id'] <=> $b['model_id'];
        });

        $total = count($matches);
        $sliced = array_slice($matches, 0, $limit);
        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('%d match%s for "%s"', $total, $total === 1 ? '' : 'es', self::clampString($needle, 32)),
            'data' => [
                'query' => $needle,
                'total_matches' => $total,
                'returned' => count($sliced),
                'matches' => $sliced,
            ],
        ];
    }

    /**
     * Tool 10: compute_dataset_pca (loopback R Plumber POST /plots/assistant/analyze)
     */
    private function toolComputeDatasetPca(array $args, int $uid, array $caller): array
    {
        $fileId = isset($args['file_id']) && is_numeric($args['file_id']) ? (int) $args['file_id'] : 0;
        $center = $this->parseBool($args['center'] ?? true, true);
        $scale = $this->parseBool($args['scale'] ?? true, true);
        $maxComponents = $this->clampInt($args['max_components'] ?? 10, 2, 15, 10);
        $topLoadings = $this->clampInt($args['top_loadings'] ?? 10, 3, 20, 10);
        $excludeCols = $this->sanitizeStringList($args['exclude_columns'] ?? [], 100, 128);
        $groupCol = (isset($args['group_column']) && is_string($args['group_column']) && trim($args['group_column']) !== '')
            ? self::clampString(trim($args['group_column']), 128)
            : null;

        $sArgs = [
            'file_id' => $fileId,
            'center' => $center,
            'scale' => $scale,
            'max_components' => $maxComponents,
            'top_loadings' => $topLoadings,
        ];
        if (!empty($excludeCols)) {
            $sArgs['exclude_columns_count'] = count($excludeCols);
        }
        if ($groupCol !== null) {
            $sArgs['group_column'] = $groupCol;
        }

        if ($fileId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid file_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer file_id is required.']];
        }
        $fileRow = $this->fetchOwnedFileRecord($fileId, $uid);
        if ($fileRow === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'File #' . $fileId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested file was not found for your account.']];
        }

        $payload = [
            'action' => 'pca',
            'file_id' => $fileId,
            'center' => $center,
            'scale' => $scale,
            'max_components' => $maxComponents,
            'top_loadings' => $topLoadings,
        ];
        if (!empty($excludeCols)) {
            $payload['exclude_columns'] = $excludeCols;
        }
        if ($groupCol !== null) {
            $payload['group_column'] = $groupCol;
        }

        $res = $this->callLoopbackPlotsApi('POST', '/plots/assistant/analyze', $payload, $caller, 20);
        if (empty($res['ok'])) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'PCA failed for file #' . $fileId, 'data' => ['error_code' => $res['code'], 'error' => $res['error']]];
        }

        $body = $res['data'];
        $pcaData = (isset($body['data']) && is_array($body['data'])) ? $body['data'] : $body;
        $eigCount = (isset($pcaData['eigenvalues']) && is_array($pcaData['eigenvalues']))
            ? count($pcaData['eigenvalues'])
            : (isset($pcaData['components_returned']) ? (int) $pcaData['components_returned'] : 0);
        $displayName = $this->formatDisplayFilename((string) ($fileRow['display_filename'] ?? ''), (string) ($fileRow['extension'] ?? ''));
        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('PCA computed for %s (%d PC%s)', $displayName, $eigCount, $eigCount === 1 ? '' : 's'),
            'data' => $body,
        ];
    }

    /**
     * Tool 11: compute_dataset_stats (loopback R Plumber POST /plots/assistant/analyze)
     */
    private function toolComputeDatasetStats(array $args, int $uid, array $caller): array
    {
        $fileId = isset($args['file_id']) && is_numeric($args['file_id']) ? (int) $args['file_id'] : 0;
        $action = isset($args['action']) && is_string($args['action']) ? strtolower(trim($args['action'])) : '';
        $columns = $this->sanitizeStringList($args['columns'] ?? [], 150, 128);
        $groupCol = (isset($args['group_column']) && is_string($args['group_column']) && trim($args['group_column']) !== '')
            ? self::clampString(trim($args['group_column']), 128)
            : null;
        $factorCols = array_values(array_unique($this->sanitizeStringList($args['factor_columns'] ?? [], 20, 128)));
        $batchCol = (isset($args['batch_column']) && is_string($args['batch_column']) && trim($args['batch_column']) !== '')
            ? self::clampString(trim($args['batch_column']), 128)
            : null;
        $outcomeCol = (isset($args['outcome_column']) && is_string($args['outcome_column']) && trim($args['outcome_column']) !== '')
            ? self::clampString(trim($args['outcome_column']), 128)
            : null;
        $featureCols = $this->sanitizeStringList($args['feature_columns'] ?? [], 150, 128);
        $permutations = $this->clampInt($args['permutations'] ?? 99, 0, 199, 99);
        $method = isset($args['method']) && is_string($args['method']) ? strtolower(trim($args['method'])) : 'pearson';
        if ($method !== 'pearson' && $method !== 'spearman') {
            $method = 'pearson';
        }
        $topN = $this->clampInt($args['top_n'] ?? 20, 5, 40, 20);

        $sArgs = ['file_id' => $fileId, 'action' => $action];
        if (!empty($columns)) {
            $sArgs['columns_count'] = count($columns);
        }
        if ($groupCol !== null) {
            $sArgs['group_column'] = $groupCol;
        }
        if ($action === 'correlations') {
            $sArgs['method'] = $method;
            $sArgs['top_n'] = $topN;
        } elseif ($action === 'group_diff') {
            $sArgs['top_n'] = $topN;
        } elseif ($action === 'batch_variance') {
            if (!empty($factorCols)) {
                $sArgs['factor_columns'] = array_slice($factorCols, 0, 8);
            }
            if ($batchCol !== null) {
                $sArgs['batch_column'] = $batchCol;
            }
            if ($outcomeCol !== null) {
                $sArgs['outcome_column'] = $outcomeCol;
            }
            if (!empty($featureCols)) {
                $sArgs['feature_columns_count'] = count($featureCols);
            }
            $sArgs['permutations'] = $permutations;
        }

        if ($fileId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid file_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer file_id is required.']];
        }
        if (!in_array($action, ['summary', 'correlations', 'group_diff', 'batch_variance'], true)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid stats action', 'data' => ['error_code' => 'invalid_args', 'error' => 'action must be one of: summary, correlations, group_diff, batch_variance.']];
        }
        if ($action === 'group_diff' && $groupCol === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'group_column required', 'data' => ['error_code' => 'invalid_args', 'error' => 'group_column is required for action="group_diff".']];
        }
        if ($action === 'batch_variance' && (count($factorCols) < 1 || count($factorCols) > 8)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => '1 to 8 factor_columns required', 'data' => ['error_code' => 'invalid_args', 'error' => 'factor_columns must contain between 1 and 8 unique column names for action="batch_variance".']];
        }
        $fileRow = $this->fetchOwnedFileRecord($fileId, $uid);
        if ($fileRow === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'File #' . $fileId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested file was not found for your account.']];
        }

        if ($action === 'batch_variance') {
            $payload = [
                'action' => 'batch_variance',
                'file_id' => $fileId,
                'factor_columns' => $factorCols,
                'permutations' => $permutations,
            ];
            if ($batchCol !== null) {
                $payload['batch_column'] = $batchCol;
            }
            if ($outcomeCol !== null) {
                $payload['outcome_column'] = $outcomeCol;
            }
            $effectiveFeatures = !empty($featureCols) ? $featureCols : $columns;
            if (!empty($effectiveFeatures)) {
                $payload['feature_columns'] = $effectiveFeatures;
            }
        } else {
            $payload = [
                'action' => $action,
                'file_id' => $fileId,
                'method' => $method,
                'top_n' => $topN,
            ];
            if (!empty($columns)) {
                $payload['columns'] = $columns;
            }
            if ($groupCol !== null) {
                $payload['group_column'] = $groupCol;
            }
        }

        $res = $this->callLoopbackPlotsApi('POST', '/plots/assistant/analyze', $payload, $caller, 20);
        if (empty($res['ok'])) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Dataset ' . $action . ' failed', 'data' => ['error_code' => $res['code'], 'error' => $res['error']]];
        }

        $displayName = $this->formatDisplayFilename((string) ($fileRow['display_filename'] ?? ''), (string) ($fileRow['extension'] ?? ''));
        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Computed %s for %s', $action, $displayName),
            'data' => $res['data'],
        ];
    }

    /**
     * Tool 12: get_queue_advanced_stats (wraps existing loopback R exploration endpoints)
     */
    private function toolGetQueueAdvancedStats(array $args, int $uid, array $caller): array
    {
        $queueId = isset($args['queue_id']) && is_numeric($args['queue_id']) ? (int) $args['queue_id'] : 0;
        $kind = isset($args['kind']) && is_string($args['kind']) ? strtolower(trim($args['kind'])) : '';
        $resampleId = (isset($args['resample_id']) && $args['resample_id'] !== null && $args['resample_id'] !== '' && is_numeric($args['resample_id']))
            ? (int) $args['resample_id']
            : null;
        $singleModelId = (isset($args['model_id']) && $args['model_id'] !== null && $args['model_id'] !== '' && is_numeric($args['model_id']) && (int) $args['model_id'] > 0)
            ? (int) $args['model_id']
            : null;
        $rawModelIds = isset($args['model_ids']) && is_array($args['model_ids']) ? $args['model_ids'] : [];
        $modelIds = [];
        foreach ($rawModelIds as $rm) {
            if (is_numeric($rm) && (int) $rm > 0) {
                $mid = (int) $rm;
                if (!in_array($mid, $modelIds, true)) {
                    $modelIds[] = $mid;
                }
            }
        }
        if (empty($modelIds) && $singleModelId !== null) {
            $modelIds = [$singleModelId];
        } elseif ($kind === 'confounder_audit' && $singleModelId !== null) {
            $modelIds = [$singleModelId];
        }

        $covariates = array_values(array_unique($this->sanitizeStringList($args['covariates'] ?? [], 8, 128)));
        $rawScoreScale = $args['score_scale'] ?? ($args['scoreScale'] ?? 'sd');
        $scoreScale = (is_string($rawScoreScale) && strtolower(trim($rawScoreScale)) === 'raw') ? 'raw' : 'sd';

        $repeats = $this->clampInt($args['repeats'] ?? 6, 3, 12, 6);
        $rawTargetSizes = $args['target_sizes'] ?? ($args['targetSizes'] ?? null);
        $targetSizes = [];
        if (is_array($rawTargetSizes)) {
            $seenSizes = [];
            foreach ($rawTargetSizes as $ts) {
                if (is_numeric($ts)) {
                    $sz = $this->clampInt($ts, 10, 5000, 100);
                    if (!isset($seenSizes[$sz])) {
                        $seenSizes[$sz] = true;
                        $targetSizes[] = $sz;
                    }
                }
            }
            sort($targetSizes, SORT_NUMERIC);
            $targetSizes = array_slice($targetSizes, 0, 12);
        }
        if (empty($targetSizes)) {
            $targetSizes = [60, 100, 150, 200, 350, 500];
        }

        $allowedMetrics = [
            'auto' => 'auto',
            'auroc' => 'AUROC',
            'accuracy' => 'Accuracy',
            'balancedaccuracy' => 'BalancedAccuracy',
            'balanced_accuracy' => 'BalancedAccuracy',
            'r2' => 'R2',
            'rsquared' => 'R2',
            'rmse' => 'RMSE',
            'cindex' => 'CIndex',
            'c_index' => 'CIndex',
        ];
        $rawMetric = isset($args['metric']) && is_string($args['metric']) ? strtolower(trim($args['metric'])) : 'auto';
        $metric = isset($allowedMetrics[$rawMetric]) ? $allowedMetrics[$rawMetric] : 'auto';

        $alpha = 0.05;
        if (isset($args['alpha']) && is_numeric($args['alpha'])) {
            $aVal = (float) $args['alpha'];
            if (!is_nan($aVal) && !is_infinite($aVal)) {
                $alpha = round(max(0.001, min(0.20, $aVal)), 4);
            }
        }

        $sArgs = ['queue_id' => $queueId, 'kind' => $kind];
        if ($resampleId !== null) {
            $sArgs['resample_id'] = $resampleId;
        }
        if ($kind === 'confounder_audit') {
            if (!empty($modelIds)) {
                $sArgs['model_id'] = $modelIds[0];
            }
            if (!empty($covariates)) {
                $sArgs['covariates'] = $covariates;
                $sArgs['score_scale'] = $scoreScale;
            }
        } elseif (!empty($modelIds)) {
            $sArgs['model_ids'] = array_slice($modelIds, 0, 15);
        }
        if ($kind === 'learning_curve') {
            $sArgs['repeats'] = $repeats;
            $sArgs['metric'] = $metric;
            $sArgs['alpha'] = $alpha;
        }

        if ($queueId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid queue_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer queue_id is required.']];
        }
        if (!in_array($kind, ['consensus_importance', 'permutation_chance', 'confounder_audit', 'learning_curve'], true)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid kind', 'data' => ['error_code' => 'invalid_args', 'error' => 'kind must be one of: consensus_importance, permutation_chance, confounder_audit, learning_curve.']];
        }
        if ($this->fetchOwnedQueue($queueId, $uid) === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }

        $strictSucceeded = in_array($kind, ['confounder_audit', 'learning_curve'], true);
        $statusFilterSql = $strictSucceeded ? 'm.status = 1' : 'm.status = 1';

        if ($resampleId !== null) {
            if ($resampleId <= 0 || !$this->ownsResample($resampleId, $uid, $queueId)) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Resample not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested resample was not found in this queue.']];
            }
        } elseif ($strictSucceeded) {
            $rRow = $this->fetchOne(
                'SELECT dr.id, COUNT(m.id) AS completed_cnt
                 FROM dataset_resamples dr
                 LEFT JOIN models m ON m.drid = dr.id AND m.status = 1
                 WHERE dr.dqid = :qid
                 GROUP BY dr.id
                 ORDER BY (CASE WHEN dr.status IS NOT NULL AND dr.status != 1 AND dr.data_source != 2 AND dr.data_source != 3 THEN 0 ELSE 1 END) ASC,
                          (CASE WHEN COUNT(m.id) > 0 THEN 0 ELSE 1 END) ASC,
                          dr.id ASC
                 LIMIT 1',
                [':qid' => [$queueId, PDO::PARAM_INT]]
            );
            if ($rRow === null) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'No resamples in queue #' . $queueId, 'data' => ['error_code' => 'not_found', 'error' => 'No resamples found for this queue.']];
            }
            $resampleId = (int) $rRow['id'];
            $sArgs['resample_id'] = $resampleId;
        } else {
            $rRow = $this->fetchOne(
                'SELECT dr.id, COUNT(m.id) AS completed_cnt
                 FROM dataset_resamples dr
                 LEFT JOIN models m ON m.drid = dr.id AND m.status = 1
                 WHERE dr.dqid = :qid
                 GROUP BY dr.id
                 ORDER BY completed_cnt DESC, dr.id ASC
                 LIMIT 1',
                [':qid' => [$queueId, PDO::PARAM_INT]]
            );
            if ($rRow === null) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'No resamples in queue #' . $queueId, 'data' => ['error_code' => 'not_found', 'error' => 'No resamples found for this queue.']];
            }
            $resampleId = (int) $rRow['id'];
            $sArgs['resample_id'] = $resampleId;
        }

        if ($kind === 'confounder_audit') {
            $maxModels = 1;
            $defaultLimit = 1;
        } elseif ($kind === 'learning_curve') {
            $maxModels = 3;
            $defaultLimit = 2;
        } elseif ($kind === 'permutation_chance') {
            $maxModels = 3;
            $defaultLimit = 3;
        } else {
            $maxModels = 15;
            $defaultLimit = 15;
        }

        if (!empty($modelIds)) {
            $modelIds = array_slice($modelIds, 0, $maxModels);
            $ph = [];
            $params = [':uid' => [$uid, PDO::PARAM_INT], ':rid' => [$resampleId, PDO::PARAM_INT]];
            foreach ($modelIds as $i => $mid) {
                $k = ':m' . $i;
                $ph[] = $k;
                $params[$k] = [$mid, PDO::PARAM_INT];
            }
            $ownedRows = $this->fetchAll(
                'SELECT m.id
                 FROM models m
                 INNER JOIN dataset_resamples dr ON dr.id = m.drid
                 INNER JOIN dataset_queue q ON q.id = dr.dqid
                 WHERE q.uid = :uid AND dr.id = :rid AND ' . $statusFilterSql . ' AND m.id IN (' . implode(', ', $ph) . ')',
                $params
            );
            if (count($ownedRows) !== count($modelIds)) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid or unowned model_ids', 'data' => ['error_code' => 'not_found', 'error' => 'One or more requested models were not found as succeeded models in the target resample.']];
            }
        } else {
            $mRows = $this->fetchAll(
                'SELECT m.id FROM models m WHERE m.drid = :rid AND ' . $statusFilterSql . ' ORDER BY m.id ASC LIMIT 50',
                [':rid' => [$resampleId, PDO::PARAM_INT]]
            );
            foreach ($mRows as $mr) {
                $modelIds[] = (int) $mr['id'];
            }
            if (in_array($kind, ['permutation_chance', 'confounder_audit', 'learning_curve'], true) && count($modelIds) > $defaultLimit) {
                $modelIds = $this->rankResampleModelIds($resampleId, $modelIds);
            }
            $modelIds = array_slice($modelIds, 0, $defaultLimit);
        }

        if (empty($modelIds)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'No succeeded models available', 'data' => ['error_code' => 'not_found', 'error' => 'No succeeded models found in queue #' . $queueId . ' resample #' . $resampleId . '.']];
        }

        if ($kind === 'confounder_audit') {
            $targetModelId = $modelIds[0];
            $sArgs['model_id'] = $targetModelId;
            $auditAction = empty($covariates) ? 'covariates' : 'audit';
            $payload = [
                'action' => $auditAction,
                'source' => 'holdout',
                'resampleID' => $resampleId,
                'modelID' => $targetModelId,
            ];
            if ($auditAction === 'audit') {
                $payload['covariates'] = $covariates;
                $payload['scoreScale'] = $scoreScale;
            }
            $res = $this->callLoopbackPlotsApi('POST', '/plots/exploration/confounder-audit', $payload, $caller, 25);
            if (empty($res['ok'])) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'confounder_audit failed for queue #' . $queueId, 'data' => ['error_code' => $res['code'], 'error' => $res['error']]];
            }
            $compacted = $this->compactPlotsPayload($res['data'], false);
            $outData = [
                'queue_id' => $queueId,
                'resample_id' => $resampleId,
                'model_id' => $targetModelId,
                'kind' => 'confounder_audit',
                'action' => $auditAction,
                'result' => $compacted,
            ];
            if ($auditAction === 'covariates') {
                $outData['hint'] = 'Call get_queue_advanced_stats again with kind="confounder_audit", model_id=' . $targetModelId . ', and up to 8 covariates to run the adjusted independence audit.';
                $summary = sprintf('Listed candidate covariates for queue #%d model #%d', $queueId, $targetModelId);
            } else {
                $outData['covariates'] = $covariates;
                $outData['score_scale'] = $scoreScale;
                $summary = sprintf('Completed confounder audit for queue #%d model #%d (%d covariate%s)', $queueId, $targetModelId, count($covariates), count($covariates) === 1 ? '' : 's');
            }
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => $summary,
                'data' => $outData,
            ];
        }

        if ($kind === 'learning_curve') {
            $payload = [
                'resampleID' => $resampleId,
                'modelsIDs' => $modelIds,
                'repeats' => $repeats,
                'targetSizes' => $targetSizes,
                'metric' => $metric,
                'alpha' => $alpha,
            ];
            $res = $this->callLoopbackPlotsApi('POST', '/plots/exploration/learning-curve', $payload, $caller, 35);
            if (empty($res['ok'])) {
                return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'learning_curve failed for queue #' . $queueId, 'data' => ['error_code' => $res['code'], 'error' => $res['error']]];
            }
            $compacted = $this->compactPlotsPayload($res['data'], true);
            return [
                'ok' => true,
                'sanitized_args' => $sArgs,
                'summary' => sprintf('Computed learning curve for queue #%d (%d model%s, %d repeats)', $queueId, count($modelIds), count($modelIds) === 1 ? '' : 's', $repeats),
                'data' => [
                    'queue_id' => $queueId,
                    'resample_id' => $resampleId,
                    'model_ids' => $modelIds,
                    'kind' => 'learning_curve',
                    'repeats' => $repeats,
                    'target_sizes' => $targetSizes,
                    'metric' => $metric,
                    'alpha' => $alpha,
                    'result' => $compacted,
                ],
            ];
        }

        if ($kind === 'consensus_importance') {
            $path = '/plots/exploration/variable-importance/consensus';
            $payload = [
                'resampleID' => $resampleId,
                'modelsIDs' => $modelIds,
                'topKMax' => 20,
            ];
            $timeout = 25;
        } else {
            $path = '/plots/exploration/permutation-chance';
            $payload = [
                'resampleID' => $resampleId,
                'modelsIDs' => $modelIds,
            ];
            $timeout = 30;
        }

        $res = $this->callLoopbackPlotsApi('POST', $path, $payload, $caller, $timeout);
        if (empty($res['ok'])) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => $kind . ' failed for queue #' . $queueId, 'data' => ['error_code' => $res['code'], 'error' => $res['error']]];
        }

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf('Loaded %s for queue #%d (%d model%s)', $kind, $queueId, count($modelIds), count($modelIds) === 1 ? '' : 's'),
            'data' => [
                'queue_id' => $queueId,
                'resample_id' => $resampleId,
                'model_ids' => $modelIds,
                'kind' => $kind,
                'result' => $res['data'],
            ],
        ];
    }

    /**
     * Tool 13: get_queue_telemetry (strictly caller-scoped live progress & normalized error hints)
     */
    private function toolGetQueueTelemetry(array $args, int $uid): array
    {
        $queueId = isset($args['queue_id']) && is_numeric($args['queue_id']) ? (int) $args['queue_id'] : 0;
        $includeModels = $this->parseBool($args['include_models'] ?? true, true);
        $sArgs = ['queue_id' => $queueId, 'include_models' => $includeModels];

        if ($queueId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid queue_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer queue_id is required.']];
        }

        $owned = $this->fetchOne(
            'SELECT id FROM dataset_queue WHERE id = :qid AND uid = :uid LIMIT 1',
            [
                ':qid' => [$queueId, PDO::PARAM_INT],
                ':uid' => [$uid, PDO::PARAM_INT],
            ]
        );
        if ($owned === null) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }

        if (!class_exists('\PANDORA\Models\TelemetryService')) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Telemetry service unavailable', 'data' => ['error_code' => 'service_unavailable', 'error' => 'Queue telemetry service is not available on this server.']];
        }

        $telemetry = \PANDORA\Models\TelemetryService::getQueueTelemetry($this->pdo, $queueId, $includeModels);
        if (!is_array($telemetry)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Queue #' . $queueId . ' not found', 'data' => ['error_code' => 'not_found', 'error' => 'Requested queue was not found for your account.']];
        }

        unset($telemetry['uid'], $telemetry['workerPid']);

        if (isset($telemetry['plannedPackages']) && is_array($telemetry['plannedPackages'])) {
            $plannedIds = [];
            foreach ($telemetry['plannedPackages'] as $pp) {
                if (count($plannedIds) >= 40) {
                    break;
                }
                if (is_array($pp) && isset($pp['internalId']) && is_scalar($pp['internalId'])) {
                    $plannedIds[] = (string) $pp['internalId'];
                } elseif (is_scalar($pp)) {
                    $plannedIds[] = (string) $pp;
                }
            }
            $telemetry['plannedPackagesCount'] = count($telemetry['plannedPackages']);
            $telemetry['plannedPackages'] = $plannedIds;
        }

        $maxModels = 40;
        if ($includeModels) {
            if (isset($telemetry['resamples']) && is_array($telemetry['resamples'])) {
                $indexed = [];
                $seq = 0;
                foreach ($telemetry['resamples'] as $rIdx => $resample) {
                    if (!is_array($resample) || !isset($resample['models']) || !is_array($resample['models'])) {
                        continue;
                    }
                    foreach ($resample['models'] as $mRow) {
                        $indexed[] = [
                            'rIdx' => $rIdx,
                            'seq' => $seq++,
                            'prio' => $this->telemetryStatusPriority(is_array($mRow) ? $mRow : []),
                            'row' => $this->compactTelemetryModelRow(is_array($mRow) ? $mRow : []),
                        ];
                    }
                }
                $totalModels = count($indexed);
                if ($totalModels > $maxModels) {
                    usort($indexed, function ($a, $b) {
                        if ($a['prio'] !== $b['prio']) {
                            return $a['prio'] <=> $b['prio'];
                        }
                        return $a['seq'] <=> $b['seq'];
                    });
                    $indexed = array_slice($indexed, 0, $maxModels);
                    $telemetry['modelsTrimmed'] = true;
                    $telemetry['modelsTotalBeforeTrim'] = $totalModels;
                    $telemetry['modelsReturned'] = count($indexed);
                }
                $groupedByResample = [];
                foreach ($indexed as $item) {
                    $groupedByResample[$item['rIdx']][] = $item;
                }
                foreach ($telemetry['resamples'] as $rIdx => &$resample) {
                    if (!is_array($resample) || !isset($resample['models'])) {
                        continue;
                    }
                    $bucket = isset($groupedByResample[$rIdx]) ? $groupedByResample[$rIdx] : [];
                    usort($bucket, function ($a, $b) {
                        if ($a['prio'] !== $b['prio']) {
                            return $a['prio'] <=> $b['prio'];
                        }
                        return $a['seq'] <=> $b['seq'];
                    });
                    $rowsOut = [];
                    foreach ($bucket as $bItem) {
                        $rowsOut[] = $bItem['row'];
                    }
                    $resample['models'] = $rowsOut;
                }
                unset($resample);
            } elseif (isset($telemetry['models']) && is_array($telemetry['models'])) {
                $totalModels = count($telemetry['models']);
                $telemetry['models'] = $this->prioritizeAndTrimTelemetryModels($telemetry['models'], $maxModels);
                if ($totalModels > $maxModels) {
                    $telemetry['modelsTrimmed'] = true;
                    $telemetry['modelsTotalBeforeTrim'] = $totalModels;
                    $telemetry['modelsReturned'] = count($telemetry['models']);
                }
            }
        }

        $counts = isset($telemetry['counts']) && is_array($telemetry['counts']) ? $telemetry['counts'] : [];
        $summary = sprintf(
            'Queue #%d (%s): %d/%d done (%d succeeded, %d running, %d failed, %d skipped)',
            $queueId,
            isset($telemetry['statusLabel']) ? (string) $telemetry['statusLabel'] : 'unknown',
            isset($counts['completed']) ? (int) $counts['completed'] : 0,
            isset($counts['totalPlanned']) ? (int) $counts['totalPlanned'] : 0,
            isset($counts['succeeded']) ? (int) $counts['succeeded'] : 0,
            isset($counts['running']) ? (int) $counts['running'] : 0,
            isset($counts['failed']) ? (int) $counts['failed'] : 0,
            isset($counts['skipped']) ? (int) $counts['skipped'] : 0
        );

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => $summary,
            'data' => $telemetry,
        ];
    }

    /**
     * Tool 14: get_regime_advice (dataset QC metrics + RegimeAdvisorService digest)
     */
    private function toolGetRegimeAdvice(array $args, int $uid): array
    {
        $fileId = isset($args['file_id']) && is_numeric($args['file_id']) ? (int) $args['file_id'] : 0;
        $outcomeMode = isset($args['outcome_mode']) && is_string($args['outcome_mode'])
            ? strtolower(trim($args['outcome_mode']))
            : 'classification';
        $outcomeCol = (isset($args['outcome_column']) && is_string($args['outcome_column']) && trim($args['outcome_column']) !== '')
            ? self::clampString(trim($args['outcome_column']), 128)
            : null;
        $groupCol = (isset($args['group_column']) && is_string($args['group_column']) && trim($args['group_column']) !== '')
            ? self::clampString(trim($args['group_column']), 128)
            : null;
        $partitionSplit = (isset($args['partition_split']) && is_numeric($args['partition_split']))
            ? round(max(50.0, min(95.0, (float) $args['partition_split'])), 2)
            : 75.0;
        $timeLimitMin = (isset($args['time_limit_minutes']) && is_numeric($args['time_limit_minutes']))
            ? round(max(1.0, min(1000.0, (float) $args['time_limit_minutes'])), 2)
            : 5.0;

        $sArgs = [
            'file_id' => $fileId,
            'outcome_mode' => $outcomeMode,
            'partition_split' => $partitionSplit,
            'time_limit_minutes' => $timeLimitMin,
        ];
        if ($outcomeCol !== null) {
            $sArgs['outcome_column'] = $outcomeCol;
        }
        if ($groupCol !== null) {
            $sArgs['group_column'] = $groupCol;
        }

        if ($fileId <= 0) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid file_id', 'data' => ['error_code' => 'invalid_args', 'error' => 'A positive integer file_id is required.']];
        }
        if (!in_array($outcomeMode, ['classification', 'regression', 'survival'], true)) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Invalid outcome_mode', 'data' => ['error_code' => 'invalid_args', 'error' => 'outcome_mode must be one of: classification, regression, survival.']];
        }
        if (!class_exists('\PANDORA\Models\RegimeAdvisorService')) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Regime advisor unavailable', 'data' => ['error_code' => 'service_unavailable', 'error' => 'Regime advisor service is not available on this server.']];
        }

        $insp = $this->runDatasetQcInspection($fileId, $uid);
        if (empty($insp['ok'])) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => $insp['summary'], 'data' => ['error_code' => $insp['code'], 'error' => $insp['error']]];
        }

        $record = $insp['record'];
        $diag = $insp['diag'];
        $nRows = isset($diag['rows_total']) ? (int) $diag['rows_total'] : 0;
        $colsTotal = isset($diag['cols_total']) ? (int) $diag['cols_total'] : 0;
        if ($nRows < 1 || $colsTotal < 1) {
            return ['ok' => false, 'sanitized_args' => $sArgs, 'summary' => 'Dataset has no readable rows or columns', 'data' => ['error_code' => 'empty_dataset', 'error' => 'Dataset contains no readable tabular rows or columns.']];
        }

        $colDiag = isset($diag['column_diagnostics']) && is_array($diag['column_diagnostics']) ? $diag['column_diagnostics'] : [];
        $scannedRows = isset($diag['scanned_rows']) && (int) $diag['scanned_rows'] > 0 ? (int) $diag['scanned_rows'] : $nRows;
        $missingPct = 0.0;
        if (count($colDiag) > 0 && $scannedRows > 0) {
            $naSum = 0;
            $evalCols = 0;
            foreach ($colDiag as $cd) {
                if (!is_array($cd)) {
                    continue;
                }
                $evalCols++;
                if (isset($cd['na_after']) && is_numeric($cd['na_after'])) {
                    $naSum += (int) $cd['na_after'];
                } elseif (isset($cd['na_before']) && is_numeric($cd['na_before'])) {
                    $naSum += (int) $cd['na_before'];
                } elseif (isset($cd['missing_count']) && is_numeric($cd['missing_count'])) {
                    $naSum += (int) $cd['missing_count'];
                } elseif (isset($cd['na_count']) && is_numeric($cd['na_count'])) {
                    $naSum += (int) $cd['na_count'];
                }
            }
            if ($evalCols > 0) {
                $missingPct = round(max(0.0, min(100.0, (100.0 * $naSum) / ($scannedRows * $evalCols))), 2);
            }
        }

        $notes = [];
        $outcomeResolved = null;
        $groupResolved = null;
        $nClasses = null;
        $minClassCount = null;
        $imbalanceRatio = null;
        $nUniqueGroups = null;

        if ($outcomeCol !== null || $groupCol !== null) {
            $colScan = $this->scanCsvColumnBalance(
                $insp['path'],
                $diag,
                $insp['details'],
                $insp['header_override'],
                $outcomeCol,
                $groupCol
            );
            $outcomeResolved = $colScan['outcome_resolved'];
            $groupResolved = $colScan['group_resolved'];
            if ($outcomeCol !== null && $outcomeResolved === null) {
                $notes[] = 'Requested outcome_column "' . self::clampString($outcomeCol, 60) . '" was not found in dataset headers.';
            } elseif ($outcomeMode === 'classification' && $outcomeResolved !== null) {
                if (!empty($colScan['outcome_overflow'])) {
                    $notes[] = 'outcome_column "' . self::clampString($outcomeResolved, 60) . '" has more than 200 unique levels; class-balance metrics were omitted.';
                } elseif ($colScan['n_classes'] !== null && $colScan['n_classes'] >= 1) {
                    $nClasses = $colScan['n_classes'];
                    $minClassCount = $colScan['min_class_count'];
                    $imbalanceRatio = $colScan['imbalance_ratio'];
                }
            }
            if ($groupCol !== null && $groupResolved === null) {
                $notes[] = 'Requested group_column "' . self::clampString($groupCol, 60) . '" was not found in dataset headers.';
            } elseif ($groupResolved !== null && $colScan['n_unique_groups'] !== null) {
                $nUniqueGroups = $colScan['n_unique_groups'];
            }
            if (!empty($colScan['row_capped'])) {
                $notes[] = 'Column cardinality stats were scanned from the first 100,000 rows.';
            }
        }

        $specialCols = 0;
        if ($outcomeResolved !== null) {
            $specialCols++;
        }
        if ($groupResolved !== null && $groupResolved !== $outcomeResolved) {
            $specialCols++;
        }
        $nFeatures = max(1, $colsTotal - ($specialCols > 0 ? $specialCols : ($colsTotal > 1 ? 1 : 0)));

        $input = [
            'fileId' => $fileId,
            'nRows' => $nRows,
            'nFeatures' => $nFeatures,
            'outcomeMode' => $outcomeMode,
            'missingPct' => $missingPct,
            'partitionSplit' => $partitionSplit,
            'timeLimitMinutes' => $timeLimitMin,
        ];
        if ($nClasses !== null) {
            $input['nClasses'] = $nClasses;
        }
        if ($minClassCount !== null) {
            $input['minClassCount'] = $minClassCount;
        }
        if ($imbalanceRatio !== null) {
            $input['imbalanceRatio'] = $imbalanceRatio;
        }
        if ($nUniqueGroups !== null) {
            $input['nUniqueGroups'] = $nUniqueGroups;
        }

        $packages = $this->fetchAll(
            'SELECT id, internal_id, label, classification, regression, survival, tags, time_per_million, installed
             FROM models_packages
             WHERE installed = 1',
            []
        );
        $pkgLabelById = [];
        foreach ($packages as $pkg) {
            if (isset($pkg['id'])) {
                $pkgLabelById[(int) $pkg['id']] = (isset($pkg['internal_id']) && is_string($pkg['internal_id']) && $pkg['internal_id'] !== '')
                    ? $pkg['internal_id']
                    : ('pkg_' . (int) $pkg['id']);
            }
        }

        $advice = \PANDORA\Models\RegimeAdvisorService::advise($input, $packages);
        $availablePresets = [];
        if (isset($advice['presets']) && is_array($advice['presets'])) {
            foreach ($advice['presets'] as $preset) {
                if (!is_array($preset)) {
                    continue;
                }
                if (array_key_exists('available', $preset) && empty($preset['available'])) {
                    continue;
                }
                $pkgIds = isset($preset['packageIds']) && is_array($preset['packageIds'])
                    ? array_slice(array_values($preset['packageIds']), 0, 25)
                    : [];
                $pItem = [
                    'id' => $preset['id'] ?? null,
                    'label' => $preset['label'] ?? null,
                    'description' => $preset['description'] ?? null,
                    'recommended' => !empty($preset['recommended']),
                    'count' => isset($preset['count']) ? (int) $preset['count'] : count($pkgIds),
                    'packageIds' => $pkgIds,
                ];
                if (!empty($preset['suggestedPreProcess']) && is_array($preset['suggestedPreProcess'])) {
                    $pItem['suggestedPreProcess'] = array_values($preset['suggestedPreProcess']);
                }
                if (!empty($preset['suggestedImbalanceSampling'])) {
                    $pItem['suggestedImbalanceSampling'] = $preset['suggestedImbalanceSampling'];
                }
                $availablePresets[] = $pItem;
            }
        }

        $detectedRegime = $advice['detectedRegime'] ?? ($advice['regime'] ?? null);
        $rationale = $advice['rationale'] ?? ($advice['regimeSummary'] ?? null);
        $cohortStats = $advice['cohortStats'] ?? ($advice['metrics'] ?? $input);
        $cohortWarnings = isset($advice['cohortWarnings']) && is_array($advice['cohortWarnings'])
            ? array_slice(array_values($advice['cohortWarnings']), 0, 20)
            : [];
        $pkgWarningsGrouped = $this->summarizeRegimePackageWarnings($advice['packageWarnings'] ?? [], $pkgLabelById);

        $displayName = $this->formatDisplayFilename((string) ($record['display_filename'] ?? ''), (string) ($record['extension'] ?? ''));
        $data = [
            'file_id' => $fileId,
            'display_filename' => $displayName,
            'cols_total' => $colsTotal,
            'outcome_column' => $outcomeResolved,
            'group_column' => $groupResolved,
            'detectedRegime' => $detectedRegime,
            'regimeLabel' => $advice['regimeLabel'] ?? null,
            'rationale' => $rationale,
            'recommendedPresetId' => $advice['recommendedPresetId'] ?? $detectedRegime,
            'suggestedPreProcess' => isset($advice['suggestedPreProcess']) && is_array($advice['suggestedPreProcess']) ? array_values($advice['suggestedPreProcess']) : [],
            'suggestedImbalanceSampling' => $advice['suggestedImbalanceSampling'] ?? null,
            'cohortStats' => $cohortStats,
            'installed_packages_count' => count($packages),
            'presets' => $availablePresets,
            'cohortWarnings' => $cohortWarnings,
            'packageWarnings' => $pkgWarningsGrouped,
        ];
        if (!empty($notes)) {
            $data['notes'] = $notes;
        }

        return [
            'ok' => true,
            'sanitized_args' => $sArgs,
            'summary' => sprintf(
                '%s: regime "%s" (%d rows, %d features, %d preset%s)',
                $displayName,
                $detectedRegime !== null ? (string) $detectedRegime : 'unknown',
                $nRows,
                $nFeatures,
                count($availablePresets),
                count($availablePresets) === 1 ? '' : 's'
            ),
            'data' => $data,
        ];
    }

    /**
     * Check via INFORMATION_SCHEMA (cached per instance) whether `$table` contains all requested columns.
     *
     * @param string             $table
     * @param array<int, string> $columns
     * @return bool
     */
    private function tableHasColumns(string $table, array $columns): bool
    {
        if (empty($columns)) {
            return true;
        }
        sort($columns);
        $cacheKey = $table . ':' . implode(',', $columns);
        if (array_key_exists($cacheKey, $this->schemaColCache)) {
            return $this->schemaColCache[$cacheKey];
        }
        try {
            $ph = [];
            $params = [':t' => [$table, PDO::PARAM_STR]];
            foreach ($columns as $i => $col) {
                $k = ':c' . $i;
                $ph[] = $k;
                $params[$k] = [$col, PDO::PARAM_STR];
            }
            $row = $this->fetchOne(
                'SELECT COUNT(DISTINCT COLUMN_NAME) AS cnt
                 FROM INFORMATION_SCHEMA.COLUMNS
                 WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :t AND COLUMN_NAME IN (' . implode(', ', $ph) . ')',
                $params
            );
            $ok = ($row !== null && (int) $row['cnt'] === count($columns));
        } catch (\Throwable $e) {
            $ok = false;
        }
        $this->schemaColCache[$cacheKey] = $ok;
        return $ok;
    }

    /**
     * Resolve a single study-design column metadata field (string, object descriptor, or 1-item list) to a decoded header name.
     *
     * @param mixed                 $raw
     * @param array<string, string> $colMap
     * @return string|null
     */
    private function extractSingleOptionLabel($raw, array $colMap): ?string
    {
        if (is_string($raw)) {
            $s = trim($raw);
            return $s !== '' ? $this->decodeFeatureName($s, $colMap) : null;
        }
        if (!is_array($raw) || empty($raw)) {
            return null;
        }
        if (isset($raw['original']) || isset($raw['remapped'])) {
            $names = $this->extractOptionColumnNames([$raw], $colMap);
            return !empty($names) ? $names[0] : null;
        }
        $names = $this->extractOptionColumnNames($raw, $colMap);
        return !empty($names) ? $names[0] : null;
    }

    /**
     * Order model IDs within a resample by the primary metric matching its resolved problemType.
     *
     * @param int             $resampleId
     * @param array<int, int> $modelIds
     * @return array<int, int>
     */
    private function rankResampleModelIds(int $resampleId, array $modelIds): array
    {
        if (count($modelIds) <= 1) {
            return $modelIds;
        }
        $rMeta = $this->fetchOne(
            'SELECT problemType, selectedOptions FROM dataset_resamples WHERE id = :rid LIMIT 1',
            [':rid' => [$resampleId, PDO::PARAM_INT]]
        );
        $pt = $this->resolveProblemType($rMeta['problemType'] ?? null, $rMeta['selectedOptions'] ?? null);
        if ($pt === 'regression') {
            $candidates = ['RMSE', 'Rsquared', 'MAE'];
        } elseif ($pt === 'survival') {
            $candidates = ['CIndex'];
        } else {
            $candidates = ['PredictAUC', 'Accuracy', 'BalancedAccuracy', 'Balanced Accuracy', 'F1'];
        }
        $perf = $this->loadAggregatedPerformance($modelIds);
        $chosen = $candidates[0];
        foreach ($candidates as $cand) {
            foreach ($modelIds as $mid) {
                if (isset($perf[$mid][$cand])) {
                    $chosen = $cand;
                    break 2;
                }
            }
        }
        $lowerBetter = self::isLowerBetterMetric($chosen);
        $missingSentinel = $lowerBetter ? 1.0e12 : -1.0e12;
        usort($modelIds, function ($a, $b) use ($perf, $chosen, $lowerBetter, $missingSentinel) {
            $va = isset($perf[$a][$chosen]) ? $perf[$a][$chosen]['value'] : $missingSentinel;
            $vb = isset($perf[$b][$chosen]) ? $perf[$b][$chosen]['value'] : $missingSentinel;
            if ($va == $vb) {
                return $a <=> $b;
            }
            if ($lowerBetter) {
                return ($va < $vb) ? -1 : 1;
            }
            return ($va > $vb) ? -1 : 1;
        });
        return $modelIds;
    }

    /**
     * Strip inline SVG/PNG/media blobs (and dense curveGrid/replicate arrays for learning curves)
     * from exploration endpoint payloads before returning them to the LLM.
     *
     * @param mixed $value
     * @param bool  $isLearningCurve
     * @param int   $depth
     * @return mixed
     */
    private function compactPlotsPayload($value, bool $isLearningCurve = false, int $depth = 0)
    {
        if ($depth >= self::MAX_DEPTH) {
            return is_scalar($value) ? $value : null;
        }
        if (is_string($value)) {
            $trimmed = ltrim($value);
            if (
                stripos($trimmed, '<svg') === 0 ||
                stripos($trimmed, '<?xml') === 0 ||
                stripos($trimmed, 'data:image/') === 0 ||
                stripos($trimmed, 'data:application/pdf') === 0 ||
                $trimmed === '[omitted media]' ||
                $trimmed === '[omitted binary]'
            ) {
                return null;
            }
            return $value;
        }
        if (!is_array($value)) {
            return $value;
        }

        $isList = self::isSequentialArray($value);
        $out = [];
        foreach ($value as $k => $v) {
            if (is_string($k)) {
                if (preg_match('/(?:svg|png|jpeg|jpg|webp|base64|data_?uri|image_?data|plot_?html|artifact_?path|file_?path|rds_?path|rdata|csv_?content|csv_?hash)|^plots?$/i', $k) === 1) {
                    continue;
                }
                if ($isLearningCurve && preg_match('/^(?:curve_?grid|fitted_?grid|grid|chance_?grid|cj_?curve|bootstrap_?(?:curves|draws|samples|fits|replicates)|raw_?(?:replicates|runs|scores|points)|replicate_?scores|per_?repeat_?scores|artifacts?|files?|exports?)$/i', $k) === 1) {
                    continue;
                }
                if ($isLearningCurve && ($k === 'empiricalPoints' || $k === 'empirical_points') && is_array($v)) {
                    $ptsOut = [];
                    foreach (array_slice($v, 0, 25) as $pt) {
                        if (!is_array($pt)) {
                            continue;
                        }
                        $ptClean = [];
                        foreach ($pt as $pk => $pv) {
                            if (is_scalar($pv) || $pv === null) {
                                $ptClean[$pk] = $pv;
                            }
                        }
                        if (!empty($ptClean)) {
                            $ptsOut[] = $ptClean;
                        }
                    }
                    $out[$k] = $ptsOut;
                    continue;
                }
            }
            $compacted = $this->compactPlotsPayload($v, $isLearningCurve, $depth + 1);
            if ($compacted === null && is_string($v)) {
                continue;
            }
            if ($isList) {
                $out[] = $compacted;
            } else {
                $out[$k] = $compacted;
            }
        }
        return $out;
    }

    /**
     * Rank telemetry model states so active/errored rows are preserved first during trimming.
     * Order: running (0) -> failed (1) -> skipped (2) -> succeeded (3) -> queued (4) -> other (5).
     *
     * @param array $row
     * @return int
     */
    private function telemetryStatusPriority(array $row): int
    {
        $label = '';
        if (isset($row['statusLabel']) && is_string($row['statusLabel'])) {
            $label = strtolower(trim($row['statusLabel']));
        } elseif (isset($row['status']) && is_string($row['status']) && !is_numeric($row['status'])) {
            $label = strtolower(trim($row['status']));
        } elseif (isset($row['stage']) && is_string($row['stage'])) {
            $label = strtolower(trim($row['stage']));
        }
        if (in_array($label, ['running', 'loading', 'training', 'evaluating', 'saving'], true)) {
            return 0;
        }
        if (in_array($label, ['failed', 'error'], true)) {
            return 1;
        }
        if ($label === 'skipped') {
            return 2;
        }
        if (in_array($label, ['succeeded', 'completed', 'done'], true)) {
            return 3;
        }
        if (in_array($label, ['queued', 'pending'], true)) {
            return 4;
        }
        if (isset($row['status']) && is_numeric($row['status'])) {
            $code = (int) $row['status'];
            if ($code === 2) {
                return 0;
            }
            if ($code === 0) {
                return 1;
            }
            if ($code === 3) {
                return 2;
            }
            if ($code === 1) {
                return 3;
            }
        }
        return 5;
    }

    /**
     * Drop null diagnostic placeholders on a model telemetry row so up to 40 entries stay compact.
     *
     * @param array $row
     * @return array
     */
    private function compactTelemetryModelRow(array $row): array
    {
        unset($row['ufid'], $row['serverGroup']);
        $out = [];
        foreach ($row as $k => $v) {
            if ($v === null || $v === '') {
                continue;
            }
            $out[$k] = $v;
        }
        return $out;
    }

    /**
     * Stably sort a flat model telemetry array by operational priority and cap at `$limit`.
     *
     * @param array<int, mixed> $models
     * @param int               $limit
     * @return array<int, array>
     */
    private function prioritizeAndTrimTelemetryModels(array $models, int $limit = 40): array
    {
        $indexed = [];
        foreach (array_values($models) as $idx => $mRow) {
            $arr = is_array($mRow) ? $mRow : [];
            $indexed[] = [
                'idx' => $idx,
                'prio' => $this->telemetryStatusPriority($arr),
                'row' => $this->compactTelemetryModelRow($arr),
            ];
        }
        usort($indexed, function ($a, $b) {
            if ($a['prio'] !== $b['prio']) {
                return $a['prio'] <=> $b['prio'];
            }
            return $a['idx'] <=> $b['idx'];
        });
        $out = [];
        foreach (array_slice($indexed, 0, $limit) as $item) {
            $out[] = $item['row'];
        }
        return $out;
    }

    /**
     * Stream-scan optional outcome_column and group_column cardinality/balance from an inspected CSV file.
     *
     * @param string      $filePath
     * @param array       $diag
     * @param array|null  $details
     * @param array|null  $headerOverride
     * @param string|null $outcomeCol
     * @param string|null $groupCol
     * @return array{outcome_resolved: ?string, group_resolved: ?string, n_classes: ?int, min_class_count: ?int, imbalance_ratio: ?float, outcome_overflow: bool, n_unique_groups: ?int, row_capped: bool}
     */
    private function scanCsvColumnBalance(string $filePath, array $diag, ?array $details, ?array $headerOverride, ?string $outcomeCol, ?string $groupCol): array
    {
        $result = [
            'outcome_resolved' => null,
            'group_resolved' => null,
            'n_classes' => null,
            'min_class_count' => null,
            'imbalance_ratio' => null,
            'outcome_overflow' => false,
            'n_unique_groups' => null,
            'row_capped' => false,
        ];

        $remapToOriginal = [];
        if (is_array($details)) {
            $remapToOriginal = \PANDORA\Users\UsersFiles::readHeaderCatalogFromRow(['details' => $details], $this->config, ['asMapByRemapped' => true]);
        }

        $delim = isset($diag['detected_delimiter']) && is_string($diag['detected_delimiter']) && strlen($diag['detected_delimiter']) === 1
            ? $diag['detected_delimiter']
            : ',';
        $skipRows = isset($diag['detected_skip_rows']) && is_numeric($diag['detected_skip_rows'])
            ? max(0, (int) $diag['detected_skip_rows'])
            : 0;

        $fh = @fopen($filePath, 'rb');
        if ($fh === false) {
            return $result;
        }
        try {
            for ($s = 0; $s < $skipRows && !feof($fh); $s++) {
                fgets($fh);
            }
            $rawHeader = fgetcsv($fh, 0, $delim, '"', '\\');
            if (!is_array($rawHeader) || empty($rawHeader)) {
                return $result;
            }
            if (isset($rawHeader[0]) && is_string($rawHeader[0])) {
                $rawHeader[0] = (string) preg_replace('/^\xEF\xBB\xBF/', '', $rawHeader[0]);
                if (count($rawHeader) === 1 && preg_match('/^sep\s*=/i', trim($rawHeader[0])) === 1) {
                    $rawHeader = fgetcsv($fh, 0, $delim, '"', '\\');
                    if (!is_array($rawHeader) || empty($rawHeader)) {
                        return $result;
                    }
                }
            }

            $headers = (is_array($headerOverride) && count($headerOverride) === count($rawHeader))
                ? array_values($headerOverride)
                : array_values($rawHeader);
            $headers = array_map(function ($h) {
                return trim((string) $h);
            }, $headers);

            $outMatch = $outcomeCol !== null ? $this->resolveColumnTargetIndex($outcomeCol, $headers, $rawHeader, $remapToOriginal) : null;
            $grpMatch = $groupCol !== null ? $this->resolveColumnTargetIndex($groupCol, $headers, $rawHeader, $remapToOriginal) : null;
            $outIdx = $outMatch !== null ? $outMatch['index'] : null;
            $grpIdx = $grpMatch !== null ? $grpMatch['index'] : null;
            $result['outcome_resolved'] = $outMatch !== null ? $outMatch['name'] : null;
            $result['group_resolved'] = $grpMatch !== null ? $grpMatch['name'] : null;

            if ($outIdx === null && $grpIdx === null) {
                return $result;
            }

            $naTokens = \PANDORA\System\CsvDoctorService::UNAMBIGUOUS_NA_TOKENS;
            $classCounts = [];
            $groupSet = [];
            $maxRows = 100000;
            $rowsRead = 0;
            while (($row = fgetcsv($fh, 0, $delim, '"', '\\')) !== false) {
                if ($row === [null]) {
                    continue;
                }
                $rowsRead++;
                if ($rowsRead > $maxRows) {
                    $result['row_capped'] = true;
                    break;
                }
                if ($outIdx !== null && !$result['outcome_overflow'] && array_key_exists($outIdx, $row)) {
                    $val = trim((string) $row[$outIdx]);
                    if ($val !== '' && !isset($naTokens[strtolower($val)])) {
                        if (!isset($classCounts[$val])) {
                            if (count($classCounts) >= 200) {
                                $result['outcome_overflow'] = true;
                            } else {
                                $classCounts[$val] = 1;
                            }
                        } else {
                            $classCounts[$val]++;
                        }
                    }
                }
                if ($grpIdx !== null && array_key_exists($grpIdx, $row) && count($groupSet) < 50000) {
                    $gVal = trim((string) $row[$grpIdx]);
                    if ($gVal !== '' && !isset($naTokens[strtolower($gVal)])) {
                        $groupSet[$gVal] = true;
                    }
                }
            }

            if ($outIdx !== null && !$result['outcome_overflow'] && !empty($classCounts)) {
                $minCnt = min($classCounts);
                $maxCnt = max($classCounts);
                $result['n_classes'] = count($classCounts);
                $result['min_class_count'] = (int) $minCnt;
                $result['imbalance_ratio'] = $minCnt > 0 ? round($maxCnt / $minCnt, 4) : null;
            }
            if ($grpIdx !== null) {
                $result['n_unique_groups'] = count($groupSet);
            }
        } finally {
            fclose($fh);
        }

        return $result;
    }

    /**
     * Match a requested original or remapped column token against CSV headers.
     *
     * @param string                $requested
     * @param array<int, string>    $headers
     * @param array<int, mixed>     $rawHeader
     * @param array<string, string> $remapToOriginal
     * @return array{index: int, name: string}|null
     */
    private function resolveColumnTargetIndex(string $requested, array $headers, array $rawHeader, array $remapToOriginal): ?array
    {
        $needle = trim($requested);
        if ($needle === '') {
            return null;
        }
        $mapped = isset($remapToOriginal[$needle]) ? $remapToOriginal[$needle] : null;
        foreach ($headers as $idx => $h) {
            if ($h === $needle || ($mapped !== null && $h === $mapped)) {
                return ['index' => $idx, 'name' => $h !== '' ? $h : $needle];
            }
        }
        foreach ($rawHeader as $idx => $rh) {
            if (trim((string) $rh) === $needle) {
                $label = isset($headers[$idx]) && $headers[$idx] !== '' ? $headers[$idx] : $needle;
                return ['index' => $idx, 'name' => $label];
            }
        }
        foreach ($headers as $idx => $h) {
            if (strcasecmp($h, $needle) === 0 || ($mapped !== null && strcasecmp($h, $mapped) === 0)) {
                return ['index' => $idx, 'name' => $h !== '' ? $h : $needle];
            }
        }
        return null;
    }

    /**
     * Group per-package regime warnings by canonical warning code so output stays well under MAX_RESULT_BYTES.
     *
     * @param mixed                 $rawWarnings
     * @param array<int, string>    $pkgLabelById
     * @return array<string, array<string, mixed>>
     */
    private function summarizeRegimePackageWarnings($rawWarnings, array $pkgLabelById): array
    {
        if (is_object($rawWarnings)) {
            $rawWarnings = (array) $rawWarnings;
        }
        if (!is_array($rawWarnings) || empty($rawWarnings)) {
            return [];
        }
        $grouped = [];
        foreach ($rawWarnings as $pkgKey => $wList) {
            if (!is_array($wList)) {
                continue;
            }
            $defaultPkg = (is_string($pkgKey) && !is_numeric($pkgKey))
                ? $pkgKey
                : (isset($pkgLabelById[(int) $pkgKey]) ? $pkgLabelById[(int) $pkgKey] : (string) $pkgKey);
            $items = isset($wList['code']) ? [$wList] : $wList;
            foreach ($items as $w) {
                if (!is_array($w)) {
                    continue;
                }
                $code = (isset($w['code']) && is_string($w['code']) && trim($w['code']) !== '') ? trim($w['code']) : 'WARNING';
                $pkgName = $defaultPkg;
                if (isset($w['internal_id']) && is_string($w['internal_id']) && $w['internal_id'] !== '') {
                    $pkgName = $w['internal_id'];
                } elseif (isset($w['packageId']) && is_scalar($w['packageId'])) {
                    $pid = (string) $w['packageId'];
                    $pkgName = isset($pkgLabelById[(int) $pid]) ? $pkgLabelById[(int) $pid] : $pid;
                }
                if (!isset($grouped[$code])) {
                    $grouped[$code] = [
                        'code' => $code,
                        'severity' => (isset($w['severity']) && is_string($w['severity'])) ? $w['severity'] : 'warning',
                        'label' => (isset($w['label']) && is_string($w['label'])) ? $w['label'] : $code,
                        'detail' => (isset($w['detail']) && is_string($w['detail']))
                            ? $w['detail']
                            : ((isset($w['message']) && is_string($w['message'])) ? $w['message'] : ''),
                        'count' => 0,
                        'algorithms_sample' => [],
                        '_seen' => [],
                    ];
                }
                if (!isset($grouped[$code]['_seen'][$pkgName])) {
                    $grouped[$code]['_seen'][$pkgName] = true;
                    $grouped[$code]['count']++;
                    if (count($grouped[$code]['algorithms_sample']) < 15) {
                        $grouped[$code]['algorithms_sample'][] = $pkgName;
                    }
                }
            }
        }
        foreach ($grouped as &$entry) {
            if ($entry['count'] > count($entry['algorithms_sample'])) {
                $entry['additional_count'] = $entry['count'] - count($entry['algorithms_sample']);
            }
            unset($entry['_seen']);
        }
        unset($entry);
        return $grouped;
    }

    /**
     * Execute a strictly loopback HTTP JSON call against the internal R Plumber server.
     *
     * @param string $method
     * @param string $path
     * @param array  $payload
     * @param array  $caller
     * @param int    $timeoutSec
     * @return array{ok: bool, code: string, error: string, data: array}
     */
    private function callLoopbackPlotsApi(string $method, string $path, array $payload, array $caller, int $timeoutSec = 20): array
    {
        if (!function_exists('curl_init')) {
            return ['ok' => false, 'code' => 'curl_unavailable', 'error' => 'Server cURL extension is unavailable.', 'data' => []];
        }

        $headerName = isset($caller['auth_header_name']) && is_string($caller['auth_header_name']) ? trim($caller['auth_header_name']) : '';
        $headerVal = isset($caller['auth_header_value']) && is_string($caller['auth_header_value']) ? trim($caller['auth_header_value']) : '';
        if (
            !in_array($headerName, ['X-TOKEN', 'X-API-Key'], true) ||
            $headerVal === '' ||
            strpos($headerVal, "\r") !== false ||
            strpos($headerVal, "\n") !== false ||
            strpos($headerVal, "\0") !== false
        ) {
            return ['ok' => false, 'code' => 'auth_unavailable', 'error' => 'Caller authentication credential is required to invoke analytics engine.', 'data' => []];
        }

        $cleanPath = '/' . ltrim($path, '/');
        if (strpos($cleanPath, '..') !== false || strpos($cleanPath, "\0") !== false) {
            return ['ok' => false, 'code' => 'invalid_path', 'error' => 'Invalid internal analytics path.', 'data' => []];
        }

        $encoded = json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (!is_string($encoded)) {
            return ['ok' => false, 'code' => 'encode_error', 'error' => 'Failed to encode analytics request payload.', 'data' => []];
        }

        $targets = $this->resolveLoopbackPlotsTargets();
        $targetCount = count($targets);
        $maxWallSec = max(3, min(45, $timeoutSec));
        $deadline = microtime(true) + $maxWallSec;

        $raw = false;
        $errno = 0;
        $status = 0;
        $decoded = null;
        $lastWasTimeout = false;

        foreach ($targets as $tIdx => $target) {
            $hasNext = ($tIdx < $targetCount - 1);
            $remainingSec = (int) ceil($deadline - microtime(true));
            $attemptTimeoutSec = $hasNext
                ? max(3, min($maxWallSec, $remainingSec))
                : max(3, $remainingSec);

            $ch = curl_init();
            if ($ch === false) {
                return ['ok' => false, 'code' => 'curl_error', 'error' => 'Unable to initialize analytics request.', 'data' => []];
            }

            $headers = [
                'Content-Type: application/json',
                'Accept: application/json',
                $headerName . ': ' . $headerVal,
            ];
            if (!empty($target['host_header']) && is_string($target['host_header'])) {
                $headers[] = 'Host: ' . $target['host_header'];
            }

            $aborted = false;
            $opts = [
                CURLOPT_URL => $target['base_url'] . $cleanPath,
                CURLOPT_CUSTOMREQUEST => strtoupper($method),
                CURLOPT_POSTFIELDS => $encoded,
                CURLOPT_RETURNTRANSFER => true,
                CURLOPT_HTTPHEADER => $headers,
                CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_1_1,
                CURLOPT_FOLLOWLOCATION => false,
                CURLOPT_MAXREDIRS => 0,
                CURLOPT_CONNECTTIMEOUT_MS => 1500,
                CURLOPT_TIMEOUT => $attemptTimeoutSec,
                CURLOPT_NOSIGNAL => true,
                CURLOPT_NOPROGRESS => false,
                CURLOPT_PROGRESSFUNCTION => function ($h, $dlt, $dln, $ult, $uln) use (&$aborted) {
                    if (function_exists('connection_aborted') && connection_aborted()) {
                        $aborted = true;
                        return 1;
                    }
                    return 0;
                },
            ];
            if (defined('CURLOPT_PROTOCOLS_STR')) {
                $opts[CURLOPT_PROTOCOLS_STR] = 'http';
            } else {
                $opts[CURLOPT_PROTOCOLS] = CURLPROTO_HTTP;
                $opts[CURLOPT_REDIR_PROTOCOLS] = 0;
            }

            curl_setopt_array($ch, $opts);
            $raw = curl_exec($ch);
            $errno = curl_errno($ch);
            $status = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
            curl_close($ch);

            if ($aborted || $errno === 42 || (defined('CURLE_ABORTED_BY_CALLBACK') && $errno === CURLE_ABORTED_BY_CALLBACK)) {
                return ['ok' => false, 'code' => 'request_cancelled', 'error' => 'Analytics request was cancelled.', 'data' => []];
            }

            if ($raw === false || $errno !== 0) {
                $lastWasTimeout = ($errno === 28 || (defined('CURLE_OPERATION_TIMEDOUT') && $errno === CURLE_OPERATION_TIMEDOUT));
                if ($hasNext) {
                    continue;
                }
                return [
                    'ok' => false,
                    'code' => $lastWasTimeout ? 'analytics_timeout' : 'analytics_unavailable',
                    'error' => $lastWasTimeout ? 'Analytics engine timed out computing this request.' : 'Analytics engine is temporarily unavailable.',
                    'data' => [],
                ];
            }

            $decoded = is_string($raw) ? json_decode($raw, true) : null;
            if (!empty($target['is_proxy']) && (in_array($status, [502, 503, 504], true) || !is_array($decoded))) {
                // Local Nginx proxy either does not serve /plots/ on this vhost or returned a transient upstream gateway error;
                // fall back cleanly to probed worker_pool.json Plumber ports.
                if ($hasNext) {
                    continue;
                }
            }
            if (!is_array($decoded) && $hasNext && in_array($status, [502, 503, 504], true)) {
                continue;
            }
            break;
        }

        if (!is_array($decoded)) {
            return ['ok' => false, 'code' => 'invalid_response', 'error' => 'Analytics engine returned an unexpected response.', 'data' => []];
        }

        $unwrapMessage = function ($val) {
            if (is_array($val) && count($val) === 1 && isset($val[0]) && is_string($val[0])) {
                return $val[0];
            }
            return is_string($val) ? $val : '';
        };

        $successFlag = $decoded['success'] ?? null;
        if (is_array($successFlag) && isset($successFlag[0])) {
            $successFlag = $successFlag[0];
        }

        if ($status < 200 || $status >= 300 || $successFlag === false) {
            $rawMsg = $unwrapMessage($decoded['message'] ?? ($decoded['error'] ?? ''));
            $safeMsg = $this->sanitizeAnalyticsError($rawMsg, 'Analytics engine rejected or could not complete the request.');
            $code = ($status === 401 || $status === 403) ? 'forbidden' : (($status === 404) ? 'not_found' : (($status === 400) ? 'invalid_args' : 'analytics_error'));
            return ['ok' => false, 'code' => $code, 'error' => $safeMsg, 'data' => []];
        }

        $inner = (array_key_exists('message', $decoded) && is_array($decoded['message'])) ? $decoded['message'] : $decoded;
        $sanitized = self::sanitizeOutputValue($inner, 0);
        return ['ok' => true, 'code' => '', 'error' => '', 'data' => is_array($sanitized) ? $sanitized : ['value' => $sanitized]];
    }

    /**
     * Quick non-blocking/bounded loopback TCP reachability check (<= 50ms).
     */
    private static function isLoopbackPortListening(string $host, int $port, float $timeoutSec = 0.05): bool
    {
        if ($port < 1 || $port > 65535) {
            return false;
        }
        $targetHost = ($host === '::1') ? '[::1]' : $host;
        $errno = 0;
        $errstr = '';
        $sock = @stream_socket_client(
            'tcp://' . $targetHost . ':' . $port,
            $errno,
            $errstr,
            $timeoutSec,
            STREAM_CLIENT_CONNECT
        );
        if (!is_resource($sock)) {
            return false;
        }
        $peer = @stream_socket_get_name($sock, true);
        @fclose($sock);
        return ($peer !== false && $peer !== '');
    }

    /**
     * Build prioritized loopback HTTP targets for /plots/assistant/analyze:
     * 1. Explicit PANDORA_PLOTS_INTERNAL_URL loopback override (when set)
     * 2. Local loopback Nginx `least_conn` proxy (proxy_host/proxy_port or 127.0.0.1 with configured plots/frontend Host header)
     * 3. Up to 2 probed & shuffled fast Plumber worker ports from worker_pool.json (retrying a 2nd port on connect/timeout error)
     *
     * @return array<int, array{base_url: string, host_header: ?string, is_proxy: bool}>
     */
    private function resolveLoopbackPlotsTargets(): array
    {
        $envUrl = getenv('PANDORA_PLOTS_INTERNAL_URL');
        if (is_string($envUrl) && trim($envUrl) !== '') {
            $parts = parse_url(trim($envUrl));
            if (is_array($parts)) {
                $scheme = isset($parts['scheme']) ? strtolower((string) $parts['scheme']) : '';
                $host = isset($parts['host']) ? strtolower(trim((string) $parts['host'], '[]')) : '';
                $port = isset($parts['port']) ? (int) $parts['port'] : 80;
                if ($scheme === 'http' && in_array($host, ['127.0.0.1', 'localhost', '::1'], true) && $port >= 1 && $port <= 65535) {
                    $fmtHost = ($host === '::1') ? '[::1]' : $host;
                    return [
                        ['base_url' => 'http://' . $fmtHost . ':' . $port, 'host_header' => null, 'is_proxy' => false],
                    ];
                }
            }
        }

        $cfgForRuntime = ($this->config instanceof \Noodlehaus\Config) ? $this->config : null;
        $manifestWorkers = Helpers::readWorkerPoolManifest($cfgForRuntime);
        $fastWorkers = [];
        $fastPorts = [];
        foreach ($manifestWorkers as $worker) {
            if (
                isset($worker['host'], $worker['service'], $worker['tier'], $worker['port'])
                && $worker['host'] === '127.0.0.1'
                && $worker['service'] === 'plots'
                && $worker['tier'] === 'fast'
                && $worker['port'] >= 1024
                && $worker['port'] <= 65535
            ) {
                $fastWorkers[] = $worker;
                $fastPorts[] = (int) $worker['port'];
            }
        }

        $cfgHost = '127.0.0.1';
        $cfgPort = 8184;
        $plotsUrlRaw = '';
        $frontendUrlRaw = '';
        if (is_object($this->config) && method_exists($this->config, 'get')) {
            $rawProxyHost = $this->config->get('default.plots.server.proxy_host', '127.0.0.1');
            if (is_string($rawProxyHost)) {
                $normHost = strtolower(trim($rawProxyHost, " \t\n\r\0\x0B[]"));
                if (in_array($normHost, ['127.0.0.1', 'localhost', '::1'], true)) {
                    $cfgHost = $normHost;
                }
            }
            $rawProxyPort = $this->config->get('default.plots.server.proxy_port', 8184);
            if (is_numeric($rawProxyPort)) {
                $p = (int) $rawProxyPort;
                if ($p >= 1 && $p <= 65535) {
                    $cfgPort = $p;
                }
            }
            $rawPlotsUrl = $this->config->get('default.plots.server.url', '');
            if (is_string($rawPlotsUrl)) {
                $plotsUrlRaw = trim($rawPlotsUrl);
            }
            $rawFrontUrl = $this->config->get('default.frontend.server.url', '');
            if (is_string($rawFrontUrl)) {
                $frontendUrlRaw = trim($rawFrontUrl);
            }
        }

        $targets = [];
        $seenKeys = [];
        $pushTarget = static function (string $baseUrl, ?string $hostHeader, bool $isProxy) use (&$targets, &$seenKeys): void {
            $key = $baseUrl . '|' . ($hostHeader ?? '');
            if (!isset($seenKeys[$key])) {
                $seenKeys[$key] = true;
                $targets[] = [
                    'base_url' => $baseUrl,
                    'host_header' => $hostHeader,
                    'is_proxy' => $isProxy,
                ];
            }
        };

        $parseSafeUrlHost = static function (string $rawUrl): ?array {
            if ($rawUrl === '' || stripos($rawUrl, 'PLACEHOLDER') !== false) {
                return null;
            }
            $parts = parse_url($rawUrl);
            if (!is_array($parts) || empty($parts['host'])) {
                return null;
            }
            $host = trim((string) $parts['host'], '[]');
            if ($host === '' || stripos($host, 'PLACEHOLDER') !== false || !preg_match('/\A[A-Za-z0-9.:-]{1,253}\z/', $host)) {
                return null;
            }
            $port = isset($parts['port']) ? (int) $parts['port'] : null;
            if ($port !== null && ($port < 1 || $port > 65535)) {
                $port = null;
            }
            return [
                'host' => (strpos($host, ':') !== false) ? ('[' . $host . ']') : $host,
                'port' => $port,
            ];
        };

        $parsedPlots = $parseSafeUrlHost($plotsUrlRaw);
        $parsedFront = $parseSafeUrlHost($frontendUrlRaw);

        // 1a. Dedicated loopback proxy_port (when not pointing at a single raw Plumber worker port)
        $legacyRawFastPorts = [8184, 8185, 8186, 8187];
        if (!in_array($cfgPort, $fastPorts, true) && !in_array($cfgPort, $legacyRawFastPorts, true)) {
            if (self::isLoopbackPortListening($cfgHost, $cfgPort)) {
                $fmtCfgHost = ($cfgHost === '::1') ? '[::1]' : $cfgHost;
                $proxyHostHdr = $parsedPlots !== null ? $parsedPlots['host'] : ($parsedFront !== null ? $parsedFront['host'] : null);
                $pushTarget('http://' . $fmtCfgHost . ':' . $cfgPort, $proxyHostHdr, true);
            }
        }

        // 1b. Local loopback Nginx proxy serving /plots/ via pandora_plots_fast_pool (least_conn)
        foreach ([$parsedPlots, $parsedFront] as $parsedCandidate) {
            if ($parsedCandidate === null) {
                continue;
            }
            $candHost = $parsedCandidate['host'];
            $candPort = $parsedCandidate['port'];
            if ($candPort !== null) {
                // Docker / explicit-port plots vhost (e.g. http://localhost:3013 -> 127.0.0.1:3013)
                // Skip pure SPA frontend port when plots has its own distinct port
                if ($parsedCandidate === $parsedFront && $parsedPlots !== null && $parsedPlots['port'] !== null && $parsedPlots['port'] !== $candPort) {
                    continue;
                }
                if (!in_array($candPort, $fastPorts, true) && self::isLoopbackPortListening('127.0.0.1', $candPort)) {
                    $pushTarget('http://127.0.0.1:' . $candPort, $candHost . ':' . $candPort, true);
                    break;
                }
            } else {
                // Edge-terminated HTTPS/HTTP domain forwarding to local Nginx on 127.0.0.1:80 or 127.0.0.1:8080
                foreach ([80, 8080] as $localHttpPort) {
                    if (self::isLoopbackPortListening('127.0.0.1', $localHttpPort)) {
                        $pushTarget('http://127.0.0.1:' . $localHttpPort, $candHost, true);
                        break 2;
                    }
                }
            }
        }

        // 2. Probed & shuffled worker_pool.json fast Plumber ports (up to 2 ports for connect/timeout failover)
        if (count($fastWorkers) > 0) {
            $candidatePorts = [];
            try {
                $probe = Helpers::probeWorkerTargets($fastWorkers, 0.08);
                foreach ($probe['nodes'] as $node) {
                    if (!empty($node['online']) && isset($node['port'])) {
                        $candidatePorts[] = (int) $node['port'];
                    }
                }
            } catch (\Throwable $ignored) {
            }
            if (count($candidatePorts) === 0) {
                $candidatePorts = $fastPorts;
            }

            // CSPRNG Fisher-Yates shuffle across online fast worker ports
            $n = count($candidatePorts);
            for ($i = $n - 1; $i > 0; $i--) {
                try {
                    $j = random_int(0, $i);
                } catch (\Throwable $e) {
                    $j = mt_rand(0, $i);
                }
                $tmp = $candidatePorts[$i];
                $candidatePorts[$i] = $candidatePorts[$j];
                $candidatePorts[$j] = $tmp;
            }

            $addedDirect = 0;
            foreach ($candidatePorts as $p) {
                $pushTarget('http://127.0.0.1:' . $p, null, false);
                $addedDirect++;
                if ($addedDirect >= 2) {
                    break;
                }
            }
        } else {
            $fmtHost = ($cfgHost === '::1') ? '[::1]' : $cfgHost;
            $pushTarget('http://' . $fmtHost . ':' . $cfgPort, null, false);
        }

        return $targets;
    }

    /**
     * Resolve the primary internal R Plumber loopback URL, refusing any non-loopback hostname.
     *
     * @return string
     */
    private function resolveLoopbackPlotsBaseUrl(): string
    {
        $targets = $this->resolveLoopbackPlotsTargets();
        if (count($targets) > 0 && isset($targets[0]['base_url'])) {
            return $targets[0]['base_url'];
        }
        return 'http://127.0.0.1:8184';
    }

    /**
     * Verify strict file ownership (`uid = $userId`) and materialize the local readable file path via FileSystem.
     *
     * @param int  $fileId
     * @param int  $userId
     * @param bool $requireTabular
     * @return array{ok: bool, code: string, error: string, record: ?array, path: string}
     */
    private function resolveOwnedFilePath(int $fileId, int $userId, bool $requireTabular = true): array
    {
        $record = $this->fetchOwnedFileRecord($fileId, $userId);
        if ($record === null) {
            return ['ok' => false, 'code' => 'not_found', 'error' => 'Requested file was not found for your account.', 'record' => null, 'path' => ''];
        }
        if (is_object($this->usersFiles) && method_exists($this->usersFiles, 'isOwner')) {
            if (!$this->usersFiles->isOwner($userId, $fileId)) {
                return ['ok' => false, 'code' => 'not_found', 'error' => 'Requested file was not found for your account.', 'record' => null, 'path' => ''];
            }
        }
        if ($requireTabular) {
            $extNorm = strtolower(ltrim((string) ($record['extension'] ?? ''), '.'));
            if (!in_array($extNorm, ['csv', 'tsv', 'txt'], true)) {
                return ['ok' => false, 'code' => 'unsupported_file_type', 'error' => 'Only CSV, TSV, and TXT files can be inspected.', 'record' => null, 'path' => ''];
            }
        }
        if (!is_object($this->fileSystem) || !method_exists($this->fileSystem, 'downloadFile') || empty($record['file_path'])) {
            return ['ok' => false, 'code' => 'storage_unavailable', 'error' => 'File storage service is unavailable.', 'record' => null, 'path' => ''];
        }

        $localPath = $this->fileSystem->downloadFile($record['file_path']);
        if (!is_string($localPath) || $localPath === '' || !@is_file($localPath) || !@is_readable($localPath)) {
            return ['ok' => false, 'code' => 'file_unreadable', 'error' => 'Unable to read the requested dataset file.', 'record' => null, 'path' => ''];
        }

        return ['ok' => true, 'code' => '', 'error' => '', 'record' => $record, 'path' => $localPath];
    }

    /**
     * Fetch a regular user file owned strictly by `$userId`.
     *
     * @param int $fileId
     * @param int $userId
     * @return array|null
     */
    private function fetchOwnedFileRecord(int $fileId, int $userId): ?array
    {
        $hasCatalogCol = $this->tableHasColumns('users_files', ['catalog_path', 'rows_total', 'columns_total']);
        $extraCols = $hasCatalogCol ? ', rows_total, columns_total, catalog_path' : '';
        return $this->fetchOne(
            'SELECT id, uid, item_type, file_path, display_filename, extension, size, details' . $extraCols . '
             FROM users_files
             WHERE id = :id AND uid = :uid AND item_type = 1
             LIMIT 1',
            [
                ':id' => [$fileId, PDO::PARAM_INT],
                ':uid' => [$userId, PDO::PARAM_INT],
            ]
        );
    }

    /**
     * Fetch a dataset_queue row (plus parent file metadata) owned strictly by `$userId`.
     *
     * @param int $queueId
     * @param int $userId
     * @return array|null
     */
    private function fetchOwnedQueue(int $queueId, int $userId): ?array
    {
        $hasCatalogCol = $this->tableHasColumns('users_files', ['catalog_path']);
        $catSelect = $hasCatalogCol ? ', f.catalog_path AS file_catalog_path, f.file_path AS file_storage_path' : ', f.file_path AS file_storage_path';
        return $this->fetchOne(
            'SELECT q.id, q.uid, q.ufid, q.name, q.selectedOptions, q.impute, q.extraction,
                    q.backwardSelection, q.sparsity, q.packages, q.status, q.processing_time,
                    q.servers_total, q.created, q.updated,
                    f.display_filename, f.extension, f.details AS file_details' . $catSelect . '
             FROM dataset_queue q
             LEFT JOIN users_files f ON f.id = q.ufid AND f.uid = q.uid
             WHERE q.id = :qid AND q.uid = :uid
             LIMIT 1',
            [
                ':qid' => [$queueId, PDO::PARAM_INT],
                ':uid' => [$userId, PDO::PARAM_INT],
            ]
        );
    }

    /**
     * Return whether `$resampleId` belongs to `$userId` (and optionally `$queueId`).
     *
     * @param int      $resampleId
     * @param int      $userId
     * @param int|null $queueId
     * @return bool
     */
    private function ownsResample(int $resampleId, int $userId, ?int $queueId = null): bool
    {
        $sql = 'SELECT dr.id
                FROM dataset_resamples dr
                INNER JOIN dataset_queue q ON q.id = dr.dqid
                WHERE dr.id = :rid AND q.uid = :uid';
        $params = [
            ':rid' => [$resampleId, PDO::PARAM_INT],
            ':uid' => [$userId, PDO::PARAM_INT],
        ];
        if ($queueId !== null) {
            $sql .= ' AND dr.dqid = :qid';
            $params[':qid'] = [$queueId, PDO::PARAM_INT];
        }
        $sql .= ' LIMIT 1';
        return $this->fetchOne($sql, $params) !== null;
    }

    /**
     * Map internal `columnN` identifiers back to human-readable original dataset column names.
     * Entries from `dataset_queue.selectedOptions` take precedence over `users_files.details`.
     *
     * @param array|null $queueRow
     * @param array|null $fileRow
     * @return array<string, string>
     */
    private function buildColumnLabelMap(?array $queueRow, ?array $fileRow): array
    {
        $map = [];

        if (is_array($fileRow)) {
            $catalogRow = $fileRow;
            if (!isset($catalogRow['catalog_path']) && is_array($queueRow) && !empty($queueRow['file_catalog_path'])) {
                $catalogRow['catalog_path'] = $queueRow['file_catalog_path'];
            }
            if (!isset($catalogRow['file_path']) && is_array($queueRow) && !empty($queueRow['file_storage_path'])) {
                $catalogRow['file_path'] = $queueRow['file_storage_path'];
            }

            // Read cleanly from slim details, inline formatted, or sidecar .catalog.tsv.gz
            $catalogMap = (is_object($this->usersFiles) && method_exists($this->usersFiles, 'getFileHeaderCatalog'))
                ? $this->usersFiles->getFileHeaderCatalog($catalogRow, ['asMapByRemapped' => true])
                : \PANDORA\Users\UsersFiles::readHeaderCatalogFromRow($catalogRow, $this->config, ['asMapByRemapped' => true]);
            if (is_array($catalogMap)) {
                foreach ($catalogMap as $rem => $orig) {
                    $cleanOrig = trim((string) $orig);
                    if ($rem !== '' && $cleanOrig !== '') {
                        $map[(string) $rem] = $cleanOrig;
                    }
                }
            }

            if (array_key_exists('details', $fileRow)) {
                $details = $this->decodeJson($fileRow['details']);
                if (is_array($details) && isset($details['header']) && is_array($details['header'])) {
                    foreach (['preview', 'non_numeric', 'formatted'] as $sec) {
                        if (!isset($details['header'][$sec]) || !is_array($details['header'][$sec])) {
                            continue;
                        }
                        foreach ($details['header'][$sec] as $entry) {
                            if (!is_array($entry)) {
                                continue;
                            }
                            $origName = isset($entry['original']) && is_string($entry['original']) ? trim($entry['original']) : '';
                            if ($origName === '') {
                                continue;
                            }
                            if (isset($entry['remapped']) && is_string($entry['remapped']) && trim($entry['remapped']) !== '') {
                                $map[trim($entry['remapped'])] = $origName;
                            }
                            if (isset($entry['position']) && is_numeric($entry['position'])) {
                                $map['column' . (int) $entry['position']] = $origName;
                            }
                        }
                    }
                }
            }
        }

        if (is_array($queueRow) && array_key_exists('selectedOptions', $queueRow)) {
            $sel = $this->decodeJson($queueRow['selectedOptions']);
            if (is_array($sel)) {
                foreach (['features', 'outcome', 'excludeFeatures', 'classes', 'formula', 'time_series', 'residualizeCovariates'] as $section) {
                    if (!isset($sel[$section]) || !is_array($sel[$section])) {
                        continue;
                    }
                    foreach ($sel[$section] as $entry) {
                        if (!is_array($entry)) {
                            continue;
                        }
                        $remapped = isset($entry['remapped']) && is_string($entry['remapped']) ? trim($entry['remapped']) : '';
                        $origName = isset($entry['original']) && is_string($entry['original']) ? trim($entry['original']) : '';
                        if ($remapped !== '' && $origName !== '') {
                            $map[$remapped] = $origName;
                        }
                    }
                }
                foreach (['groupColumn', 'batchColumn', 'survivalTimeColumn', 'timeColumn'] as $singleKey) {
                    if (isset($sel[$singleKey]) && is_array($sel[$singleKey])) {
                        $remapped = isset($sel[$singleKey]['remapped']) && is_string($sel[$singleKey]['remapped']) ? trim($sel[$singleKey]['remapped']) : '';
                        $origName = isset($sel[$singleKey]['original']) && is_string($sel[$singleKey]['original']) ? trim($sel[$singleKey]['original']) : '';
                        if ($remapped !== '' && $origName !== '') {
                            $map[$remapped] = $origName;
                        }
                    }
                }
            }
        }

        return $map;
    }

    /**
     * Decode an internal feature token (including caret dummy suffixes on `columnN`) using `$colMap`.
     *
     * @param string                $internal
     * @param array<string, string> $colMap
     * @return string
     */
    private function decodeFeatureName(string $internal, array $colMap): string
    {
        if (isset($colMap[$internal])) {
            return $colMap[$internal];
        }
        if (preg_match('/^(column\d+)(.+)$/', $internal, $m) === 1 && isset($colMap[$m[1]])) {
            return $colMap[$m[1]] . $m[2];
        }
        return $internal;
    }

    /**
     * Extract ordered original column names from `users_files.details` and/or sidecar column catalog.
     *
     * @param mixed      $rawDetails
     * @param array|null $fileRow
     * @param int        $limit
     * @return array<int, string>
     */
    private function extractColumnsFromFileDetails($rawDetails, ?array $fileRow = null, int $limit = 0): array
    {
        $rowInput = is_array($fileRow) ? $fileRow : [];
        $rowInput['details'] = $rawDetails;

        $opts = [];
        if ($limit > 0) {
            $opts['limit'] = $limit;
        }
        $entries = (is_object($this->usersFiles) && method_exists($this->usersFiles, 'getFileHeaderCatalog'))
            ? $this->usersFiles->getFileHeaderCatalog($rowInput, $opts)
            : \PANDORA\Users\UsersFiles::readHeaderCatalogFromRow($rowInput, $this->config, $opts);

        $cols = [];
        if (is_array($entries)) {
            foreach ($entries as $it) {
                if (is_array($it) && isset($it['original']) && is_string($it['original']) && trim($it['original']) !== '') {
                    $cols[] = trim($it['original']);
                }
            }
        }
        return $cols;
    }

    /**
     * Extract decoded column names from a `selectedOptions` section array.
     *
     * @param mixed                 $entries
     * @param array<string, string> $colMap
     * @return array<int, string>
     */
    private function extractOptionColumnNames($entries, array $colMap): array
    {
        if (!is_array($entries)) {
            return [];
        }
        $names = [];
        foreach ($entries as $entry) {
            if (is_array($entry)) {
                if (isset($entry['original']) && is_string($entry['original']) && trim($entry['original']) !== '') {
                    $names[] = trim($entry['original']);
                } elseif (isset($entry['remapped']) && is_string($entry['remapped']) && trim($entry['remapped']) !== '') {
                    $names[] = $this->decodeFeatureName(trim($entry['remapped']), $colMap);
                }
            } elseif (is_string($entry) && trim($entry) !== '') {
                $names[] = $this->decodeFeatureName(trim($entry), $colMap);
            }
        }
        return $names;
    }

    /**
     * Map `dataset_resamples_mappings.id` to `class_original` (with `0 => 'Overall'`).
     *
     * @param int      $queueId
     * @param int|null $resampleId
     * @return array<int, string>
     */
    private function buildClassLabelMap(int $queueId, ?int $resampleId = null): array
    {
        $map = [0 => 'Overall'];
        $sql = 'SELECT id, class_original, class_remapped
                FROM dataset_resamples_mappings
                WHERE dqid = :dqid';
        $params = [':dqid' => [$queueId, PDO::PARAM_INT]];
        if ($resampleId !== null && $resampleId > 0) {
            $sql .= ' AND drid = :drid';
            $params[':drid'] = [$resampleId, PDO::PARAM_INT];
        }
        $rows = $this->fetchAll($sql, $params);
        foreach ($rows as $r) {
            $id = (int) $r['id'];
            $orig = isset($r['class_original']) && trim((string) $r['class_original']) !== ''
                ? trim((string) $r['class_original'])
                : trim((string) ($r['class_remapped'] ?? ('class_' . $id)));
            $map[$id] = $orig;
        }
        return $map;
    }

    /**
     * Load aggregated numeric metrics for a list of model IDs.
     * Prefers `drm_id = 0` (`scope = 'overall'`); otherwise computes macro mean across `drm_id > 0`.
     *
     * @param array<int, int> $modelIds
     * @return array<int, array<string, array{value: float, scope: string}>>
     */
    private function loadAggregatedPerformance(array $modelIds): array
    {
        if (empty($modelIds)) {
            return [];
        }
        $chunks = array_chunk(array_values(array_unique($modelIds)), 100);
        $raw = [];
        foreach ($chunks as $chunk) {
            $ph = [];
            $params = [];
            foreach ($chunk as $i => $mid) {
                $k = ':m' . $i;
                $ph[] = $k;
                $params[$k] = [(int) $mid, PDO::PARAM_INT];
            }
            $rows = $this->fetchAll(
                'SELECT mp.mid, mp.drm_id, mpv.value AS metric_name, mp.prefValue
                 FROM models_performance mp
                 INNER JOIN models_performance_variables mpv ON mpv.id = mp.mpvid
                 WHERE mp.mid IN (' . implode(', ', $ph) . ')
                   AND mp.prefValue IS NOT NULL
                   AND mp.prefValue != \'\'
                   AND mp.prefValue NOT IN (\'NA\', \'NaN\', \'Inf\', \'-Inf\')',
                $params
            );
            foreach ($rows as $r) {
                $valStr = trim((string) $r['prefValue']);
                if (!is_numeric($valStr)) {
                    continue;
                }
                $num = (float) $valStr;
                if (is_nan($num) || is_infinite($num)) {
                    continue;
                }
                $mid = (int) $r['mid'];
                $drmId = (int) $r['drm_id'];
                $mName = (string) $r['metric_name'];
                if ($drmId === 0) {
                    $raw[$mid][$mName]['overall'] = $num;
                } else {
                    $raw[$mid][$mName]['classes'][] = $num;
                }
            }
        }

        $result = [];
        foreach ($raw as $mid => $metrics) {
            foreach ($metrics as $mName => $bucket) {
                if (array_key_exists('overall', $bucket)) {
                    $result[$mid][$mName] = [
                        'value' => round($bucket['overall'], 6),
                        'scope' => 'overall',
                    ];
                } elseif (!empty($bucket['classes'])) {
                    $mean = array_sum($bucket['classes']) / count($bucket['classes']);
                    $result[$mid][$mName] = [
                        'value' => round($mean, 6),
                        'scope' => 'macro_mean',
                    ];
                }
            }
        }
        return $result;
    }

    /**
     * Load deduplicated per-model variable importances keyed by `mid => internal_name => stats`.
     *
     * @param array<int, int>    $modelIds
     * @param array<int, string> $classMap
     * @param string|null        $classLabel
     * @return array<int, array<string, array{rank: int, score_no: ?float, score_perc: ?float, class_label: string}>>
     */
    private function loadDeduplicatedVariablesForModels(array $modelIds, array $classMap, ?string $classLabel = null): array
    {
        if (empty($modelIds)) {
            return [];
        }
        $filterLower = ($classLabel !== null && trim($classLabel) !== '') ? strtolower(trim($classLabel)) : null;
        $chunks = array_chunk(array_values(array_unique($modelIds)), 100);
        $raw = [];

        foreach ($chunks as $chunk) {
            $ph = [];
            $params = [];
            foreach ($chunk as $i => $mid) {
                $k = ':m' . $i;
                $ph[] = $k;
                $params[$k] = [(int) $mid, PDO::PARAM_INT];
            }
            $rows = $this->fetchAll(
                'SELECT mid, feature_name, drm_id, score_perc, score_no, rank
                 FROM models_variables
                 WHERE mid IN (' . implode(', ', $ph) . ')
                 ORDER BY mid ASC, rank ASC',
                $params
            );
            foreach ($rows as $r) {
                $mid = (int) $r['mid'];
                $drmId = (int) $r['drm_id'];
                $cName = isset($classMap[$drmId]) ? $classMap[$drmId] : ('class_' . $drmId);
                if ($filterLower !== null && strtolower($cName) !== $filterLower) {
                    continue;
                }
                $internal = (string) $r['feature_name'];
                $rank = is_numeric($r['rank']) ? (int) $r['rank'] : 999999;
                $sNo = is_numeric($r['score_no']) ? (float) $r['score_no'] : null;
                $sPerc = is_numeric($r['score_perc']) ? (float) $r['score_perc'] : null;

                if (!isset($raw[$mid][$internal])) {
                    $raw[$mid][$internal] = [
                        'overall' => null,
                        'ranks' => [],
                        'scores_no' => [],
                        'scores_perc' => [],
                        'classes' => [],
                    ];
                }
                if ($drmId === 0) {
                    $raw[$mid][$internal]['overall'] = [
                        'rank' => $rank,
                        'score_no' => $sNo,
                        'score_perc' => $sPerc,
                        'class_label' => 'Overall',
                    ];
                } else {
                    $raw[$mid][$internal]['ranks'][] = $rank;
                    if ($sNo !== null) {
                        $raw[$mid][$internal]['scores_no'][] = $sNo;
                    }
                    if ($sPerc !== null) {
                        $raw[$mid][$internal]['scores_perc'][] = $sPerc;
                    }
                    $raw[$mid][$internal]['classes'][] = $cName;
                }
            }
        }

        $out = [];
        foreach ($raw as $mid => $featBuckets) {
            foreach ($featBuckets as $internal => $b) {
                if ($b['overall'] !== null && $filterLower === null) {
                    $ov = $b['overall'];
                    $out[$mid][$internal] = [
                        'rank' => $ov['rank'],
                        'score_no' => $ov['score_no'] !== null ? round($ov['score_no'], 6) : null,
                        'score_perc' => $ov['score_perc'] !== null ? round($ov['score_perc'], 4) : null,
                        'class_label' => 'Overall',
                    ];
                } elseif (!empty($b['ranks'])) {
                    $uniqClasses = array_values(array_unique($b['classes']));
                    if (count($uniqClasses) === 1) {
                        $lbl = $uniqClasses[0];
                    } else {
                        $sameScore = (count($b['scores_no']) > 1 && count(array_unique(array_map('strval', $b['scores_no']))) === 1);
                        $lbl = $sameScore
                            ? ('Shared (' . implode(' / ', array_slice($uniqClasses, 0, 4)) . ')')
                            : ('Mean (' . implode(' / ', array_slice($uniqClasses, 0, 4)) . ')');
                    }
                    $out[$mid][$internal] = [
                        'rank' => min($b['ranks']),
                        'score_no' => !empty($b['scores_no']) ? round(array_sum($b['scores_no']) / count($b['scores_no']), 6) : null,
                        'score_perc' => !empty($b['scores_perc']) ? round(array_sum($b['scores_perc']) / count($b['scores_perc']), 4) : null,
                        'class_label' => $lbl,
                    ];
                } elseif ($b['overall'] !== null) {
                    $ov = $b['overall'];
                    $out[$mid][$internal] = [
                        'rank' => $ov['rank'],
                        'score_no' => $ov['score_no'] !== null ? round($ov['score_no'], 6) : null,
                        'score_perc' => $ov['score_perc'] !== null ? round($ov['score_perc'], 4) : null,
                        'class_label' => 'Overall',
                    ];
                }
            }
        }
        return $out;
    }

    /**
     * Load sorted, decoded feature importance rows for a single model.
     *
     * @param int                   $modelId
     * @param array<string, string> $colMap
     * @param array<int, string>    $classMap
     * @param string|null           $classLabel
     * @param int                   $topN
     * @return array{features: array, total_features: int, available_classes: array, note: ?string}
     */
    private function loadSingleModelFeatures(int $modelId, array $colMap, array $classMap, ?string $classLabel, int $topN): array
    {
        $clsRows = $this->fetchAll(
            'SELECT DISTINCT drm_id FROM models_variables WHERE mid = :mid ORDER BY drm_id ASC',
            [':mid' => [$modelId, PDO::PARAM_INT]]
        );
        $availableClasses = [];
        foreach ($clsRows as $cr) {
            $id = (int) $cr['drm_id'];
            $availableClasses[] = isset($classMap[$id]) ? $classMap[$id] : ('class_' . $id);
        }

        $dedup = $this->loadDeduplicatedVariablesForModels([$modelId], $classMap, $classLabel);
        $featMap = isset($dedup[$modelId]) ? $dedup[$modelId] : [];
        $list = [];
        $allZero = !empty($featMap);
        foreach ($featMap as $internal => $entry) {
            if (($entry['score_no'] !== null && abs($entry['score_no']) > 0.0) || ($entry['score_perc'] !== null && abs($entry['score_perc']) > 0.0)) {
                $allZero = false;
            }
            $list[] = [
                'rank' => $entry['rank'],
                'feature' => $this->decodeFeatureName($internal, $colMap),
                'internal_name' => $internal,
                'score_perc' => $entry['score_perc'],
                'score_no' => $entry['score_no'],
                'class_label' => $entry['class_label'],
            ];
        }

        usort($list, function ($a, $b) {
            if ($a['rank'] !== $b['rank']) {
                return $a['rank'] <=> $b['rank'];
            }
            $spA = $a['score_perc'] !== null ? $a['score_perc'] : -1.0e12;
            $spB = $b['score_perc'] !== null ? $b['score_perc'] : -1.0e12;
            if ($spA != $spB) {
                return ($spA > $spB) ? -1 : 1;
            }
            $snA = $a['score_no'] !== null ? $a['score_no'] : -1.0e12;
            $snB = $b['score_no'] !== null ? $b['score_no'] : -1.0e12;
            if ($snA != $snB) {
                return ($snA > $snB) ? -1 : 1;
            }
            return strcasecmp($a['feature'], $b['feature']);
        });

        $note = $allZero
            ? 'All variable importance scores for this model are 0/null (e.g., no informative splits); ranks may reflect default column order.'
            : null;

        return [
            'features' => array_slice($list, 0, $topN),
            'total_features' => count($list),
            'available_classes' => array_values(array_unique($availableClasses)),
            'note' => $note,
        ];
    }

    /**
     * Resolve a friendly metric string to prioritized `models_performance_variables.value` candidates.
     *
     * @param string $metric
     * @return array<int, string>
     */
    public static function resolveMetricAliases(string $metric): array
    {
        $trimmed = trim($metric);
        if ($trimmed === '') {
            return ['PredictAUC'];
        }
        $norm = strtolower((string) preg_replace('/[\s\-]+/', '_', $trimmed));
        if (isset(self::$metricAliases[$norm])) {
            return self::$metricAliases[$norm];
        }
        $compact = str_replace('_', '', $norm);
        if (isset(self::$metricAliases[$compact])) {
            return self::$metricAliases[$compact];
        }
        return [$trimmed];
    }

    /**
     * Return true when lower numeric values denote better performance for the given metric.
     *
     * @param string $metric
     * @return bool
     */
    public static function isLowerBetterMetric(string $metric): bool
    {
        $compact = strtolower((string) preg_replace('/[\s_\-]+/', '', trim($metric)));
        return isset(self::$lowerIsBetter[$compact]);
    }

    /**
     * Pick the first matching metric entry (case-insensitive) from a model's metric map.
     *
     * @param array              $mMetrics
     * @param array<int, string> $candidates
     * @return array{name: string, value: float, scope: string}|null
     */
    private function pickMetricEntry(array $mMetrics, array $candidates): ?array
    {
        $lowerIndex = [];
        foreach ($mMetrics as $k => $v) {
            $lowerIndex[strtolower($k)] = $k;
        }
        foreach ($candidates as $cand) {
            $lc = strtolower($cand);
            if (isset($lowerIndex[$lc])) {
                $real = $lowerIndex[$lc];
                return [
                    'name' => $real,
                    'value' => $mMetrics[$real]['value'],
                    'scope' => $mMetrics[$real]['scope'],
                ];
            }
        }
        return null;
    }

    /**
     * Extract a plain key => float dictionary for the requested metric keys.
     *
     * @param array              $mMetrics
     * @param array<int, string> $keys
     * @return array<string, float>
     */
    private function extractMetricDict(array $mMetrics, array $keys): array
    {
        $out = [];
        foreach ($keys as $k) {
            if (isset($mMetrics[$k])) {
                $out[$k] = $mMetrics[$k]['value'];
            }
        }
        return $out;
    }

    /**
     * Compute paired train-vs-holdout gap (positive = stronger on training than holdout).
     *
     * @param array  $mMetrics
     * @param string $holdoutMetric
     * @return array{train_metric: string, train_value: float, holdout_value: float, gap: float}|null
     */
    private function computeTrainTestGap(array $mMetrics, string $holdoutMetric): ?array
    {
        if (!isset(self::$trainMetricPairs[$holdoutMetric]) || !isset($mMetrics[$holdoutMetric])) {
            return null;
        }
        $holdoutVal = $mMetrics[$holdoutMetric]['value'];
        $trainEntry = $this->pickMetricEntry($mMetrics, self::$trainMetricPairs[$holdoutMetric]);
        if ($trainEntry === null) {
            return null;
        }
        $trainVal = $trainEntry['value'];
        $gap = self::isLowerBetterMetric($holdoutMetric)
            ? round($holdoutVal - $trainVal, 6)
            : round($trainVal - $holdoutVal, 6);

        return [
            'train_metric' => $trainEntry['name'],
            'train_value' => $trainVal,
            'holdout_value' => $holdoutVal,
            'gap' => $gap,
        ];
    }

    /**
     * Map queue numeric status to human-readable status string matching QueueTable.
     *
     * @param int $code
     * @return string
     */
    public static function queueStatusLabel(int $code): string
    {
        return isset(self::$queueStatusLabels[$code]) ? self::$queueStatusLabels[$code] : ('status_' . $code);
    }

    /**
     * Parse optional `status` filter argument for `list_queues`.
     *
     * @param mixed $raw
     * @return array<int, int>|null Null when no filter requested; empty array when unrecognized.
     */
    private function parseStatusFilter($raw): ?array
    {
        if ($raw === null || $raw === '') {
            return null;
        }
        if (is_int($raw) || (is_string($raw) && preg_match('/^\d+$/', trim($raw)) === 1)) {
            $code = (int) $raw;
            return isset(self::$queueStatusLabels[$code]) ? [$code] : [];
        }
        if (!is_string($raw)) {
            return [];
        }
        $s = strtolower(trim($raw));
        $aliases = [
            'created' => [0],
            'confirmed' => [1],
            'canceled' => [2],
            'cancelled' => [2],
            'inactive' => [2],
            'queued' => [3],
            'pending' => [0, 1, 3],
            'running' => [4],
            'processing' => [4],
            'active' => [0, 1, 3, 4, 8],
            'completed' => [5],
            'complete' => [5],
            'finished' => [5],
            'success' => [5],
            'done' => [5],
            'failed' => [6],
            'error' => [6],
            'paused' => [7],
            'resumed' => [8],
        ];
        return isset($aliases[$s]) ? $aliases[$s] : [];
    }

    /**
     * Resolve `dataset_resamples.problemType` / `selectedOptions.outcomeMode` into a canonical label.
     *
     * @param mixed $rawProblemType
     * @param mixed $rawResampleOptions
     * @return string
     */
    private function resolveProblemType($rawProblemType, $rawResampleOptions): string
    {
        $opts = $this->decodeJson($rawResampleOptions);
        if (is_array($opts) && isset($opts['outcomeMode']) && is_string($opts['outcomeMode'])) {
            $m = strtolower(trim($opts['outcomeMode']));
            if (in_array($m, ['classification', 'regression', 'survival'], true)) {
                return $m;
            }
        }
        if (is_numeric($rawProblemType)) {
            $pt = (int) $rawProblemType;
            if ($pt === 2) {
                return 'regression';
            }
            if ($pt === 4) {
                return 'survival';
            }
        }
        return 'classification';
    }

    /**
     * Format a file's display name + extension cleanly using basename semantics.
     *
     * @param string $display
     * @param string $ext
     * @return string
     */
    private function formatDisplayFilename(string $display, string $ext): string
    {
        $base = basename(str_replace('\\', '/', trim($display)));
        if ($base === '' || $base === '.' || $base === '..') {
            return '';
        }
        $cleanExt = trim($ext);
        if ($cleanExt !== '' && $cleanExt[0] !== '.') {
            $cleanExt = '.' . $cleanExt;
        }
        if ($cleanExt !== '' && strtolower(substr($base, -strlen($cleanExt))) !== strtolower($cleanExt)) {
            return $base . $cleanExt;
        }
        return $base;
    }

    /**
     * Convert milliseconds column value into rounded seconds (or null).
     *
     * @param mixed $ms
     * @return float|null
     */
    private function msToSec($ms): ?float
    {
        if (!is_numeric($ms)) {
            return null;
        }
        $v = (float) $ms;
        if (is_nan($v) || is_infinite($v) || $v < 0) {
            return null;
        }
        return round($v / 1000.0, 3);
    }

    /**
     * Decode a JSON string safely or pass through an existing array.
     *
     * @param mixed $raw
     * @return array|null
     */
    private function decodeJson($raw): ?array
    {
        if (is_array($raw)) {
            return $raw;
        }
        if (!is_string($raw) || trim($raw) === '') {
            return null;
        }
        $decoded = json_decode($raw, true);
        return is_array($decoded) ? $decoded : null;
    }

    /**
     * Execute a parameterized SELECT query returning all associative rows.
     *
     * @param string $sql
     * @param array  $typedParams Map of placeholder => [value, PDO::PARAM_*]
     * @return array<int, array>
     */
    private function fetchAll(string $sql, array $typedParams): array
    {
        $stmt = $this->pdo->prepare($sql);
        foreach ($typedParams as $name => $spec) {
            $stmt->bindValue($name, $spec[0], $spec[1]);
        }
        $stmt->execute();
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC);
        return is_array($rows) ? $rows : [];
    }

    /**
     * Execute a parameterized SELECT query returning a single associative row or null.
     *
     * @param string $sql
     * @param array  $typedParams
     * @return array|null
     */
    private function fetchOne(string $sql, array $typedParams): ?array
    {
        $stmt = $this->pdo->prepare($sql);
        foreach ($typedParams as $name => $spec) {
            $stmt->bindValue($name, $spec[0], $spec[1]);
        }
        $stmt->execute();
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        return is_array($row) ? $row : null;
    }

    /**
     * Escape LIKE wildcard metacharacters for `ESCAPE '\\'`.
     *
     * @param string $value
     * @return string
     */
    private function escapeLike(string $value): string
    {
        return str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $value);
    }

    /**
     * Clamp an integer input into [$min, $max].
     *
     * @param mixed $val
     * @param int   $min
     * @param int   $max
     * @param int   $default
     * @return int
     */
    private function clampInt($val, int $min, int $max, int $default): int
    {
        if (!is_numeric($val)) {
            return $default;
        }
        $i = (int) $val;
        if ($i < $min) {
            return $min;
        }
        if ($i > $max) {
            return $max;
        }
        return $i;
    }

    /**
     * Parse flexible boolean value.
     *
     * @param mixed $val
     * @param bool  $default
     * @return bool
     */
    private function parseBool($val, bool $default): bool
    {
        if (is_bool($val)) {
            return $val;
        }
        if (is_int($val)) {
            return $val !== 0;
        }
        if (is_string($val)) {
            $s = strtolower(trim($val));
            if (in_array($s, ['true', '1', 'yes'], true)) {
                return true;
            }
            if (in_array($s, ['false', '0', 'no'], true)) {
                return false;
            }
        }
        return $default;
    }

    /**
     * Sanitize an optional list of column names.
     *
     * @param mixed $raw
     * @param int   $maxItems
     * @param int   $maxLen
     * @return array<int, string>
     */
    private function sanitizeStringList($raw, int $maxItems, int $maxLen): array
    {
        if (!is_array($raw)) {
            return [];
        }
        $out = [];
        foreach ($raw as $item) {
            if (count($out) >= $maxItems) {
                break;
            }
            if (!is_scalar($item)) {
                continue;
            }
            $s = trim((string) preg_replace('/[\x00-\x1F\x7F]+/', ' ', (string) $item));
            if ($s === '') {
                continue;
            }
            $out[] = self::clampString($s, $maxLen);
        }
        return $out;
    }

    /**
     * Sanitize tool arguments strictly for UI provenance display (never storing long blobs or credentials).
     *
     * @param array $args
     * @return array
     */
    private function sanitizeTraceArgs(array $args): array
    {
        $out = [];
        foreach ($args as $k => $v) {
            if (count($out) >= 10) {
                break;
            }
            $key = is_string($k) ? trim($k) : (string) $k;
            if ($key === '' || preg_match('/(token|secret|password|api_?key)/i', $key) === 1) {
                continue;
            }
            if ($v === null || is_bool($v) || is_int($v) || is_float($v)) {
                $out[$key] = $v;
            } elseif (is_string($v)) {
                $out[$key] = self::sanitizeString($v, 80);
            } elseif (is_array($v)) {
                $compact = [];
                foreach (array_slice(array_values($v), 0, 8) as $el) {
                    if (is_scalar($el)) {
                        $compact[] = is_string($el) ? self::sanitizeString($el, 40) : $el;
                    }
                }
                $out[$key] = $compact;
            }
        }
        return $out;
    }

    /**
     * Sanitize a short error message returned by the internal R analytics API.
     *
     * @param string $raw
     * @param string $fallback
     * @return string
     */
    private function sanitizeAnalyticsError(string $raw, string $fallback): string
    {
        $clean = trim((string) preg_replace('/\s+/', ' ', $raw));
        if ($clean === '' || strlen($clean) > 220) {
            return $fallback;
        }
        if (preg_match('/(?:\/(?:etc|home|var|mnt|tmp|opt|srv|usr|root|proc)\/|https?:|traceback|stack trace|bearer|x-token|x-api-key|secret|password|sqlstate)/i', $clean) === 1) {
            return $fallback;
        }
        return self::neutralizeDelimiters($clean);
    }

    /**
     * Neutralize closing XML framing tags so untrusted tool results cannot escape delimiter tags.
     *
     * @param string $value
     * @return string
     */
    public static function neutralizeDelimiters(string $value): string
    {
        $value = (string) preg_replace('#<\s*/\s*tool_result#i', '<\\/tool_result', $value);
        $value = (string) preg_replace('#<\s*/\s*workspace_context#i', '<\\/workspace_context', $value);
        return $value;
    }

    /**
     * Clamp string length in UTF-8 characters when mbstring is present.
     *
     * @param string $value
     * @param int    $maxLen
     * @return string
     */
    public static function clampString(string $value, int $maxLen): string
    {
        if ($maxLen <= 0) {
            return '';
        }
        if (function_exists('mb_strlen') && function_exists('mb_substr')) {
            if (mb_strlen($value, 'UTF-8') <= $maxLen) {
                return $value;
            }
            return mb_substr($value, 0, $maxLen, 'UTF-8') . '…';
        }
        if (strlen($value) <= $maxLen) {
            return $value;
        }
        return substr($value, 0, $maxLen) . '…';
    }

    /**
     * Strip control characters, media blobs, host paths, and closing delimiter tags from a string.
     *
     * @param string $value
     * @param int    $maxLen
     * @return string
     */
    public static function sanitizeString(string $value, int $maxLen = self::MAX_STRING_LEN): string
    {
        $clean = (string) preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+/', ' ', $value);
        $trimmed = ltrim($clean);
        if (stripos($trimmed, 'data:image/') === 0 || stripos($trimmed, '<svg') === 0) {
            return '[omitted media]';
        }
        if (strlen($trimmed) >= 240 && preg_match('/\A[A-Za-z0-9+\/=\r\n]+\z/', $trimmed) === 1) {
            return '[omitted binary]';
        }
        $clean = (string) preg_replace('#/(?:etc|home|var|mnt|tmp|opt|srv|usr|root|proc)(?:/[^\s"\'<>)}\]]*)+#', '[path]', $clean);
        $clean = self::neutralizeDelimiters($clean);
        return self::clampString($clean, $maxLen);
    }

    /**
     * Recursively strip media/secret keys, normalize non-finite floats, and sanitize strings.
     *
     * @param mixed $value
     * @param int   $depth
     * @return mixed
     */
    public static function sanitizeOutputValue($value, int $depth = 0)
    {
        if ($depth >= self::MAX_DEPTH) {
            if (is_scalar($value) || $value === null) {
                return is_string($value) ? self::sanitizeString($value, 160) : $value;
            }
            return '[nested truncated]';
        }
        if ($value === null || is_bool($value) || is_int($value)) {
            return $value;
        }
        if (is_float($value)) {
            if (is_nan($value) || is_infinite($value)) {
                return null;
            }
            return round($value, 6);
        }
        if (is_string($value)) {
            return self::sanitizeString($value, self::MAX_STRING_LEN);
        }
        if (!is_array($value)) {
            return null;
        }

        $isList = self::isSequentialArray($value);
        $out = [];
        $count = 0;
        $maxItems = $isList ? 80 : 64;
        foreach ($value as $k => $v) {
            if (is_string($k)) {
                if (preg_match('/(svg|png|jpeg|jpg|webp|image|base64|binary|rdata|pdf|token|secret|password|api_?key|csv_?path|file_?path)$/i', $k) === 1) {
                    continue;
                }
            }
            if ($count >= $maxItems) {
                if (!$isList) {
                    $out['_omitted_keys'] = count($value) - $count;
                }
                break;
            }
            $sanVal = self::sanitizeOutputValue($v, $depth + 1);
            if ($isList) {
                $out[] = $sanVal;
            } else {
                $safeKey = is_string($k) ? self::sanitizeString($k, 128) : $k;
                $out[$safeKey] = $sanVal;
            }
            $count++;
        }
        return $out;
    }

    /**
     * Sanitize and cap a serialized tool result payload at `$maxBytes` JSON bytes.
     *
     * @param array $data
     * @param int   $maxBytes
     * @return array
     */
    public function truncateToolResult(array $data, int $maxBytes = self::MAX_RESULT_BYTES): array
    {
        $clean = self::sanitizeOutputValue($data, 0);
        if (!is_array($clean)) {
            return ['value' => $clean];
        }
        $json = json_encode($clean, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (is_string($json) && strlen($json) <= $maxBytes) {
            return $clean;
        }

        for ($iter = 0; $iter < 12; $iter++) {
            $shrunk = $this->shrinkLargestArray($clean);
            if (!$shrunk) {
                break;
            }
            $clean['truncated'] = true;
            $json = json_encode($clean, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
            if (is_string($json) && strlen($json) <= $maxBytes) {
                return $clean;
            }
        }

        // Secondary pass: clamp all strings tighter
        $clean = $this->clampStringsRecursive($clean, 140);
        $clean['truncated'] = true;
        $json = json_encode($clean, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (is_string($json) && strlen($json) <= $maxBytes) {
            return $clean;
        }

        return [
            'truncated' => true,
            'note' => 'Tool result exceeded maximum payload size. Re-run with a smaller limit or narrower filter.',
        ];
    }

    /**
     * Find the largest array (length > 3) in `$node` and halve its length in place.
     *
     * @param array $node
     * @return bool
     */
    private function shrinkLargestArray(array &$node): bool
    {
        $bestPath = null;
        $bestLen = 3;
        $this->findLargestArrayPath($node, [], $bestPath, $bestLen);
        if ($bestPath === null) {
            return false;
        }
        $ref = &$node;
        foreach ($bestPath as $segment) {
            $ref = &$ref[$segment];
        }
        $newLen = max(3, (int) floor(count($ref) / 2));
        if (self::isSequentialArray($ref)) {
            $ref = array_slice($ref, 0, $newLen);
        } else {
            $ref = array_slice($ref, 0, $newLen, true);
        }
        return true;
    }

    /**
     * @param array      $node
     * @param array      $path
     * @param array|null $bestPath
     * @param int        $bestLen
     * @return void
     */
    private function findLargestArrayPath(array $node, array $path, ?array &$bestPath, int &$bestLen): void
    {
        $len = count($node);
        if (!empty($path) && $len > $bestLen) {
            $bestLen = $len;
            $bestPath = $path;
        }
        foreach ($node as $k => $v) {
            if (is_array($v) && count($path) < self::MAX_DEPTH) {
                $next = $path;
                $next[] = $k;
                $this->findLargestArrayPath($v, $next, $bestPath, $bestLen);
            }
        }
    }

    /**
     * @param mixed $value
     * @param int   $maxLen
     * @return mixed
     */
    private function clampStringsRecursive($value, int $maxLen)
    {
        if (is_string($value)) {
            return self::clampString($value, $maxLen);
        }
        if (!is_array($value)) {
            return $value;
        }
        $out = [];
        foreach ($value as $k => $v) {
            $out[$k] = $this->clampStringsRecursive($v, $maxLen);
        }
        return $out;
    }

    /**
     * PHP 7.3 compatible equivalent of `array_is_list()`.
     *
     * @param array $arr
     * @return bool
     */
    private static function isSequentialArray(array $arr): bool
    {
        if ($arr === []) {
            return true;
        }
        return array_keys($arr) === range(0, count($arr) - 1);
    }

    /**
     * Construct a standardized error envelope returned by `execute()`.
     *
     * @param string $code
     * @param string $message
     * @param array  $sanitizedArgs
     * @param float  $startedAt
     * @return array{ok: bool, data: array, summary: string, duration_ms: int, sanitized_args: array}
     */
    private function makeError(string $code, string $message, array $sanitizedArgs, float $startedAt): array
    {
        $safeMsg = self::sanitizeString($message, 240);
        return [
            'ok' => false,
            'data' => [
                'error_code' => $code,
                'error' => $safeMsg,
            ],
            'summary' => $safeMsg,
            'duration_ms' => (int) max(0, round((microtime(true) - $startedAt) * 1000)),
            'sanitized_args' => $sanitizedArgs,
        ];
    }
}
