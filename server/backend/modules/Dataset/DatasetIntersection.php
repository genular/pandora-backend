<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2020-04-29 11:56:00
 */
namespace PANDORA\Dataset;

use League\Csv\Reader;
use League\Csv\Statement;
use League\Csv\Writer;
use Noodlehaus\Config as Config;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;

class DatasetIntersection {

    protected $logger;
    protected $Config;
    protected $Helpers;

    public $outcomeColumn = "";
    public $outcomeMode = "classification";
    public $survivalTimeColumn = "";
    public $groupColumn = "";
    public $selectedFeatures = [];
    // Used for saving temporary uploaded files
    private $temp_dir = "/tmp";

    public function __construct(
        Logger $logger,
        Config $Config,
        Helpers $Helpers
    ) {

        $this->logger = $logger;
        $this->Config = $Config;
        $this->Helpers = $Helpers;

        $this->temp_dir = Helpers::resolveRuntimePath($this->Config, 'uploads');
        
        $this->logger->addDebug("==> INFO => PANDORA\Dataset\DatasetIntersection constructed: " . $this->temp_dir);

        if (!file_exists($this->temp_dir)) {
            $this->Helpers->createDirectory($this->temp_dir);
        }
    }

    /**
     * [array_remove_keys description]
     * @param  [type] $array [description]
     * @param  [type] $keys  [description]
     * @return [type]        [description]
     */
    public function array_remove_keys($array, $keys) {

        // array_diff_key() expected an associative array.
        $assocKeys = array();
        foreach ($keys as $key) {
            $assocKeys[$key] = true;
        }

        return array_diff_key($array, $assocKeys);
    }

    /**
     * Check whether a raw CSV cell represents a missing-value token (matching R/pandas NA tokens).
     */
    public function isMissingToken($value): bool {
        if ($value === null) {
            return true;
        }
        $trimmed = strtolower(trim((string) $value));
        return in_array($trimmed, ["", "na", "nan", "n/a", "null", "#n/a", "nil"], true);
    }

    /** Pre-flight dataset health error codes emitted by fast_ingest_cli.R intersect */
    private const PREFLIGHT_ERROR_CODES = [
        'OUTCOME_SINGLE_CLASS' => true,
        'OUTCOME_TOO_MANY_CLASSES' => true,
        'OUTCOME_RARE_CLASS_UNSPLITABLE' => true,
        'GROUP_OUTCOME_CONFOUNDED' => true,
        'NO_VALID_PREDICTORS' => true,
        'INSUFFICIENT_SAMPLES' => true,
        'INVALID_REGRESSION_OUTCOME' => true,
        'INVALID_SURVIVAL_OUTCOME' => true,
        'INVALID_OUTCOME_COLUMN' => true,
    ];

    /**
     * Fast C/R data.table dataset intersection, resample CSV generation, and pre-flight
     * dataset health verification via shell-less `fast_ingest_cli.R intersect`.
     *
     * @param string               $inputCsv
     * @param string               $outputDir
     * @param array<int, string>   $selectedFeatures
     * @param string               $outcomeCol
     * @param array<string, mixed> $options
     * @return array<string, mixed>
     */
    public function fastIntersectAndGenerateResamples(
        string $inputCsv,
        string $outputDir,
        array $selectedFeatures,
        string $outcomeCol,
        array $options = []
    ): array {
        $backendRoot = realpath(__DIR__ . '/../../../..');
        if ($backendRoot === false || $backendRoot === '') {
            $backendRoot = dirname(__DIR__, 4);
        }
        $scriptPath = $backendRoot . '/server/includes/scripts/fast_ingest_cli.R';
        if (!is_file($scriptPath) || is_link($scriptPath)) {
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'Fast ingest CLI script not found.'];
        }
        $rscriptBin = is_executable('/usr/bin/Rscript') ? '/usr/bin/Rscript' : $this->Helpers->which_cmd('Rscript');
        if (!is_string($rscriptBin) || $rscriptBin === '' || !is_executable($rscriptBin)) {
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'Rscript binary not available.'];
        }

        try {
            $runtimeTmp = Helpers::resolveRuntimePath($this->Config, 'tmp');
        } catch (\Throwable $e) {
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'Runtime tmp directory unavailable.'];
        }

        if (!is_dir($outputDir) && !@mkdir($outputDir, 0770, true) && !is_dir($outputDir)) {
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'Failed to create resample output directory.'];
        }

        $token = getmypid() . '_' . bin2hex(random_bytes(6));
        $specPath = $runtimeTmp . '/fast_intersect_spec_' . $token . '.json';
        $outPath = $runtimeTmp . '/fast_intersect_out_' . $token . '.json';

        $outcomeMode = isset($options['outcomeMode']) ? strtolower(trim((string) $options['outcomeMode'])) : 'classification';
        if (!in_array($outcomeMode, ['classification', 'regression', 'survival'], true)) {
            $outcomeMode = 'classification';
        }
        $partitionSplit = isset($options['partitionSplit']) && is_numeric($options['partitionSplit']) ? (float) $options['partitionSplit'] : 75.0;
        if ($partitionSplit <= 0 || $partitionSplit >= 100) {
            $partitionSplit = 75.0;
        }
        $cvFolds = isset($options['cvFolds']) && is_numeric($options['cvFolds']) ? max(2, min(20, (int) $options['cvFolds'])) : 10;

        $spec = [
            'input_csv' => $inputCsv,
            'output_dir' => $outputDir,
            'selected_features' => array_values(array_map('strval', $selectedFeatures)),
            'outcome_col' => (string) $outcomeCol,
            'classes_cols' => array_values(array_map('strval', (array) ($options['classesCols'] ?? []))),
            'time_series_cols' => array_values(array_map('strval', (array) ($options['timeSeriesCols'] ?? []))),
            'survival_time_col' => (!empty($options['survivalTimeColumn']) && is_string($options['survivalTimeColumn'])) ? trim($options['survivalTimeColumn']) : null,
            'group_col' => (!empty($options['groupColumn']) && is_string($options['groupColumn'])) ? trim($options['groupColumn']) : null,
            'batch_col' => (!empty($options['batchColumn']) && is_string($options['batchColumn'])) ? trim($options['batchColumn']) : null,
            'residualize_cols' => array_values(array_map('strval', (array) ($options['residualizeCols'] ?? []))),
            'outcome_mode' => $outcomeMode,
            'partition_split' => $partitionSplit,
            'cv_folds' => $cvFolds,
            'extraction' => !empty($options['extraction']),
            'impute' => !empty($options['impute']),
            'n_threads' => isset($options['nThreads']) && is_numeric($options['nThreads']) ? max(1, min(8, (int) $options['nThreads'])) : 4,
        ];

        $specJson = json_encode($spec, JSON_UNESCAPED_SLASHES);
        if (!is_string($specJson) || @file_put_contents($specPath, $specJson, LOCK_EX) === false) {
            @unlink($specPath);
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'Failed to write intersect spec file.'];
        }
        @chmod($specPath, 0660);

        $exitCode = -1;
        $stderr = '';
        $decoded = null;
        try {
            $cmd = [$rscriptBin, '--vanilla', $scriptPath, 'intersect', $specPath, $outPath];
            $descriptors = [
                0 => ['pipe', 'r'],
                1 => ['pipe', 'w'],
                2 => ['pipe', 'w'],
            ];
            $proc = @proc_open($cmd, $descriptors, $pipes, null, null, ['bypass_shell' => true]);
            if (!is_resource($proc)) {
                return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_UNAVAILABLE', 'message' => 'proc_open failed.'];
            }
            fclose($pipes[0]);
            stream_get_contents($pipes[1]);
            $stderr = (string) stream_get_contents($pipes[2]);
            fclose($pipes[1]);
            fclose($pipes[2]);
            $exitCode = (int) proc_close($proc);

            if ($exitCode === 0 && is_file($outPath) && !is_link($outPath)) {
                $rawOut = @file_get_contents($outPath);
                if (is_string($rawOut) && $rawOut !== '') {
                    $parsed = json_decode($rawOut, true);
                    if (is_array($parsed)) {
                        $decoded = $parsed;
                    }
                }
            }
        } finally {
            if (is_file($specPath) || is_link($specPath)) {
                @unlink($specPath);
            }
            if (is_file($outPath) || is_link($outPath)) {
                @unlink($outPath);
            }
        }

        if (!is_array($decoded) || !array_key_exists('success', $decoded)) {
            $this->logger->addWarning('==> WARN: fast_ingest_cli.R intersect fallback (exit=' . $exitCode . '): ' . substr(trim($stderr), 0, 240));
            return ['available' => false, 'success' => false, 'errorCode' => 'FAST_INGEST_CLI_FAILED', 'message' => 'Fast intersect CLI failed unexpectedly.'];
        }

        $diagnostics = (isset($decoded['diagnostics']) && is_array($decoded['diagnostics'])) ? $decoded['diagnostics'] : [];
        if (isset($diagnostics['warnings']) && !is_array($diagnostics['warnings'])) {
            $diagnostics['warnings'] = [];
        }

        if (empty($decoded['success'])) {
            $errCode = isset($decoded['errorCode']) && is_string($decoded['errorCode']) ? trim($decoded['errorCode']) : 'PREFLIGHT_FAILED';
            $errMsg = isset($decoded['message']) && is_string($decoded['message']) ? trim($decoded['message']) : 'Dataset failed pre-flight health checks.';
            if (isset(self::PREFLIGHT_ERROR_CODES[$errCode])) {
                return [
                    'available' => true,
                    'success' => false,
                    'errorCode' => $errCode,
                    'message' => $errMsg,
                    'diagnostics' => $diagnostics,
                ];
            }
            $this->logger->addWarning('==> WARN: fast_ingest_cli.R intersect error (' . $errCode . '): ' . substr($errMsg, 0, 240));
            return ['available' => false, 'success' => false, 'errorCode' => $errCode, 'message' => $errMsg];
        }

        $rawResamples = isset($decoded['resamples']) && is_array($decoded['resamples']) ? $decoded['resamples'] : [];
        if (isset($rawResamples['file_path'])) {
            $rawResamples = [$rawResamples];
        }

        $normalized = [];
        foreach ($rawResamples as $rItem) {
            if (!is_array($rItem) || empty($rItem['file_path']) || !is_string($rItem['file_path'])) {
                continue;
            }
            $rPath = $rItem['file_path'];
            if (is_link($rPath) || !is_file($rPath)) {
                continue;
            }
            $feats = $rItem['features'] ?? [];
            if (is_string($feats)) {
                $feats = [$feats];
            } elseif (!is_array($feats)) {
                $feats = [];
            }
            $nSamples = isset($rItem['samples_total']) ? (int) $rItem['samples_total'] : 0;
            $nFeats = isset($rItem['features_total']) ? (int) $rItem['features_total'] : count($feats);
            $dp = isset($rItem['datapoints']) ? (int) $rItem['datapoints'] : ($nSamples * $nFeats);
            $normalized[] = [
                'totalFeatures' => $nFeats,
                'listFeatures' => array_values(array_map('strval', $feats)),
                'listSamples' => $nSamples > 0 ? ['1-' . $nSamples] : [],
                'totalSamples' => $nSamples,
                'samplesTraining' => isset($rItem['samples_training']) ? (int) $rItem['samples_training'] : 0,
                'samplesTesting' => isset($rItem['samples_testing']) ? (int) $rItem['samples_testing'] : 0,
                'totalDatapoints' => $dp,
                'isSelected' => true,
                'isValid' => true,
                'message' => [],
                'resamplePath' => $rPath,
            ];
        }

        return [
            'available' => true,
            'success' => true,
            'diagnostics' => $diagnostics,
            'resamples' => $normalized,
        ];
    }

    /**
     * Create new Resample Dataset from Intersect Calculation
     * Creates new CSV files from original file and keeps only columns and samples for specific intersection
     * @param  [type] $queueID            [description]
     * @param  [type] $tempFilePath       [description]
     * @param  [type] $resamples          [description]
     * @param  [type] $allOtherSelections [description]
     * @return [type]                     [description]
     */
    public function generateResamples($queueID, $tempFilePath, $queuesGenerated, $allOtherSelections) {
        $datasets = array();
        $queueStageDir = rtrim((string) $this->temp_dir, '/') . '/queue_stage_' . (int) $queueID . '_' . bin2hex(random_bytes(6));
        if (!is_dir($queueStageDir) && !@mkdir($queueStageDir, 0770, true) && !is_dir($queueStageDir)) {
            $queueStageDir = rtrim((string) $this->temp_dir, '/');
        }

        $reader = Reader::createFromPath($tempFilePath, 'r');
        $reader->setHeaderOffset(0);
        $dataHeader = $reader->getHeader();

        $stmt = (new Statement())
            ->offset(0);

        $records = $stmt->process($reader);

        // Loop all records in original FILE
        foreach ($records as $recordID => $record) {
            $recordColumns = array_keys($record);

            // Loop all different queues
            foreach ($queuesGenerated as $queueKey => $queueValue) {

                // Loop all created intersections
                foreach ($queueValue["data"] as $resampleGroupDataKey => $resampleGroupDataValue) {
                    $datasetWriterKey = $queueKey . '_' . $resampleGroupDataKey;
                    if (!isset($datasets[$datasetWriterKey])) {
                        $filename = 'genSysFile_queue_' . $queueID . '_group_' . $queueKey . '_resample_' . $resampleGroupDataKey . '.csv';
                        $queuesGenerated[$queueKey]["data"][$resampleGroupDataKey]["resamplePath"] = $queueStageDir . '/' . $filename;

                        $datasets[$datasetWriterKey] = array(
                            "header" => false,
                            "writer" => Writer::createFromPath($queuesGenerated[$queueKey]["data"][$resampleGroupDataKey]["resamplePath"], 'w+'),
                        );
                    }

                    $listFeatures = $resampleGroupDataValue["listFeatures"];

                    $ourColumns = array_merge($listFeatures, $allOtherSelections);
                    $keepColumns = array_intersect($ourColumns, $recordColumns);
                    $keepColumns = array_flip($keepColumns);

                    // Every resample has different record header! Make a copy
                    $recordCopy = $record;
                    foreach ($recordCopy as $recordKey => $recordValue) {

                        if (!isset($keepColumns[$recordKey])) {
                            unset($recordCopy[$recordKey]);
                        }
                    }
                    ksort($recordCopy, SORT_NATURAL);

                    $listSamples = $resampleGroupDataValue["listSamples"];
                    foreach ($listSamples as $sampleRange) {
                        $range = explode("-", $sampleRange);

                        if (isset($range[0]) && !isset($range[1])) {
                            $range[1] = $range[0];
                        }

                        $range = array_map('intval', $range);

                        if (($range[0] <= $recordID) && ($recordID <= $range[1])) {

                            if ($datasets[$datasetWriterKey]["header"] === false) {
                                $datasets[$datasetWriterKey]["header"] = true;
                                $datasets[$datasetWriterKey]["writer"]->setFlushThreshold(1);
                                $datasets[$datasetWriterKey]["writer"]->insertOne(array_keys($recordCopy));
                            }

                            try {
                                $datasets[$datasetWriterKey]["writer"]->insertOne(array_values($recordCopy));
                            } catch (\Exception $e) {
                                $this->logger->addInfo("==> ERROR => PANDORA\Dataset\DatasetIntersection CannotInsertRecord " . $queueID . ": " . $e->getMessage());
                            }
                        }
                    }

                } // resample loop
            }
        }
        return ($queuesGenerated);
    }

    /**
     * [removeEmptyOutcomeValues description]
     * @param  array  $record [description]
     * @return [type]         [description]
     */
    public function removeEmptyOutcomeValues(array $record): bool {
        if (!isset($record[$this->outcomeColumn]) || $this->isMissingToken($record[$this->outcomeColumn])) {
            return (bool) false;
        }
        if ($this->outcomeMode === "survival" && $this->survivalTimeColumn !== "") {
            if (!isset($record[$this->survivalTimeColumn]) || $this->isMissingToken($record[$this->survivalTimeColumn])) {
                return (bool) false;
            }
        }
        if ($this->groupColumn !== "") {
            if (!isset($record[$this->groupColumn]) || $this->isMissingToken($record[$this->groupColumn])) {
                return (bool) false;
            }
        }
        return (bool) true;
    }

    /**
     * Removes all non numbers
     * @param  array  $record [description]
     * @return [type]         [description]
     */
    public function removeEmptyValues(array $record): bool {
        foreach (array_keys($this->selectedFeatures) as $featureIndex) {
            if (isset($record[$featureIndex]) && !is_numeric($record[$featureIndex])) {
                return (bool) false;
            }
        }
        return (bool) true;
    }

    /**
     * generateDataPresets
     *
     * Generates JSON (JavaScript Object Notation ) file with
     * MySQL commands that are necessarily to generate
     * input vectors of shared data
     * All other JSON keys except "sql" are just informational
     *
     * @param  [string] $filePath
     * @param  [string] $outcome [table column containing outcome variable]
     * @param  [array] $features
     * @param  [boolean] $extraction Are we doing mulset on dataset
     * @param  [boolean] $backwardSelection Are we doing Recursive feature Elimination
     * @param  [boolean] $mainDatasetImputation Are we doing imputation on main dataset
     * @param  [array] $options Optional mode settings (outcomeMode, survivalTimeColumn, groupColumn, partitionSplit)
     * @return [array]
     */
    public function generateDataPresets($filePath, $outcome, $features, $extraction, $backwardSelection, $mainDatasetImputation = false, $options = []) {

        $data = [];
        $headerMapping = [];
        $allowNAValues = false;
        $this->selectedFeatures = [];

        $this->outcomeMode = isset($options["outcomeMode"]) ? strtolower(trim((string) $options["outcomeMode"])) : "classification";
        if (!in_array($this->outcomeMode, ["classification", "regression", "survival"], true)) {
            $this->outcomeMode = "classification";
        }
        $this->survivalTimeColumn = isset($options["survivalTimeColumn"]) ? trim((string) $options["survivalTimeColumn"]) : "";
        $this->groupColumn = isset($options["groupColumn"]) ? trim((string) $options["groupColumn"]) : "";
        $partitionSplit = isset($options["partitionSplit"]) ? (int) $options["partitionSplit"] : 75;
        if ($partitionSplit <= 0 || $partitionSplit >= 100) {
            $partitionSplit = 75;
        }

        $reader = Reader::createFromPath($filePath, 'r');
        // $delimiter = $this->Helpers->detectDelimiter($filePath);
        // $reader->setDelimiter($delimiter);

        $reader->setHeaderOffset(0);
        $dataHeader = $reader->getHeader();
        $dataHeaderIndex = array_flip($dataHeader);
        // file_put_contents("/mnt/genular/pandora-backend/SHARED_DATA/uploads/data", implode(',', $dataHeader));
        // exit;
        $this->outcomeColumn = $outcome["remapped"];

        foreach ($features as $feature) {
            if (!isset($this->selectedFeatures[$feature])) {
                $this->selectedFeatures[$feature] = true;
            }
        }

        if ($extraction === false && $mainDatasetImputation === true) {
            $allowNAValues = true;
        }

        $stmt = (new Statement())
            ->offset(0)
            ->where([$this, 'removeEmptyOutcomeValues']);

        // If we are not doing dataset extraction remove all samples/rows that have empty values (non-numerc)
        $records = $stmt->process($reader);
        $samples = array();

        $totalDatapoints = 0;
        $missingDatapoints = 0;
        $sparsity = 0;
        $invalidColumns = [];

        $nonNumericOutcomeCount = 0;
        $uniqueNumericOutcomes = [];
        $invalidSurvivalTimeCount = 0;
        $invalidSurvivalEventValues = 0;
        $eventCounts = [];
        $uniqueGroups = [];
        $sampleOutcomeVal = [];
        $sampleGroupVal = [];

        if (count($records) > 0) {
            foreach ($records as $sampleID => $record) {

                if (!isset($samples[$sampleID])) {
                    $samples[$sampleID] = array();
                }

                $rawOut = isset($record[$this->outcomeColumn]) ? trim((string) $record[$this->outcomeColumn]) : "";
                if ($this->outcomeMode === "regression") {
                    if (!is_numeric($rawOut) || !is_finite((float) $rawOut)) {
                        $nonNumericOutcomeCount++;
                    } else {
                        $normNum = sprintf('%.12g', (float) $rawOut);
                        $uniqueNumericOutcomes[$normNum] = true;
                        $sampleOutcomeVal[$sampleID] = $normNum;
                    }
                } elseif ($this->outcomeMode === "survival") {
                    $rawTime = ($this->survivalTimeColumn !== "" && isset($record[$this->survivalTimeColumn]))
                        ? trim((string) $record[$this->survivalTimeColumn])
                        : "";
                    if ($rawTime === "" || !is_numeric($rawTime) || !is_finite((float) $rawTime) || (float) $rawTime <= 0.0) {
                        $invalidSurvivalTimeCount++;
                    }
                    if (is_numeric($rawOut)) {
                        $evFloat = (float) $rawOut;
                        if ($evFloat == 0.0) {
                            $normEvent = "0";
                        } elseif ($evFloat == 1.0) {
                            $normEvent = "1";
                        } else {
                            $normEvent = null;
                            $invalidSurvivalEventValues++;
                        }
                    } else {
                        $normEvent = null;
                        $invalidSurvivalEventValues++;
                    }
                    if ($normEvent !== null) {
                        $eventCounts[$normEvent] = ($eventCounts[$normEvent] ?? 0) + 1;
                        $sampleOutcomeVal[$sampleID] = $normEvent;
                    }
                } else {
                    $sampleOutcomeVal[$sampleID] = $rawOut;
                }

                if ($this->groupColumn !== "") {
                    $gVal = isset($record[$this->groupColumn]) ? trim((string) $record[$this->groupColumn]) : "";
                    $uniqueGroups[$gVal] = true;
                    $sampleGroupVal[$sampleID] = $gVal;
                }

                foreach ($record as $recordID => $recordValue) {

                    // If column is not in user desired features list or is outcome/group/survival time skip it
                    if (!isset($this->selectedFeatures[$recordID])
                        || $recordID === $this->outcomeColumn
                        || ($this->groupColumn !== "" && $recordID === $this->groupColumn)
                        || ($this->survivalTimeColumn !== "" && $recordID === $this->survivalTimeColumn)
                    ) {
                        continue;
                    }
                    // Map column name to column number in O(1)
                    if (!isset($headerMapping[$recordID])) {
                        $headerMapping[$recordID] = $dataHeaderIndex[$recordID] ?? false;
                    }
                    $isNumeric = is_numeric($recordValue);
                    $isMissing = !$isNumeric && $this->isMissingToken($recordValue);

                    // Under imputation ($allowNAValues === true), allow missing tokens in numeric features,
                    // but still reject genuine non-numeric text values as invalidColumns!
                    if (!isset($samples[$sampleID][$recordID]) && ($isNumeric === true || ($allowNAValues === true && $isMissing === true))) {
                        $samples[$sampleID][$recordID] = true;
                    }

                    if (!$isNumeric) {
                        $missingDatapoints++;
                        if (($allowNAValues === false || $isMissing === false) && !isset($invalidColumns[$recordID])) {
                            $invalidColumns[$recordID] = true;
                        }
                    }
                    $totalDatapoints++;
                }
            }
            if ($totalDatapoints > 0) {
                $sparsity = ($missingDatapoints / $totalDatapoints);
                $sparsity = round($sparsity, 2);
            }
        } else {
            $sparsity = 1;
        }

        $invalidColumns = array_keys($invalidColumns);

        $invalidOutcome = null;
        if (count($samples) === 0) {
            if ($this->outcomeMode === "survival") {
                $invalidOutcome = [
                    "code" => "invalid_survival_time",
                    "message" => "No valid complete rows remain for survival outcome, follow-up time, or grouping column.",
                ];
            } elseif ($this->outcomeMode === "regression") {
                $invalidOutcome = [
                    "code" => "non_numeric_regression_outcome",
                    "message" => "No valid rows remain for regression outcome.",
                ];
            }
        } elseif ($this->outcomeMode === "regression") {
            if ($nonNumericOutcomeCount > 0) {
                $invalidOutcome = [
                    "code" => "non_numeric_regression_outcome",
                    "message" => "Regression outcome must contain finite numeric values only.",
                ];
            } elseif (count($uniqueNumericOutcomes) < 5) {
                $invalidOutcome = [
                    "code" => "insufficient_regression_unique_values",
                    "message" => "Regression outcome requires at least 5 unique finite numeric values.",
                ];
            }
        } elseif ($this->outcomeMode === "survival") {
            if ($invalidSurvivalTimeCount > 0) {
                $invalidOutcome = [
                    "code" => "invalid_survival_time",
                    "message" => "Survival follow-up time must contain strictly positive finite numeric values (> 0).",
                ];
            } elseif ($invalidSurvivalEventValues > 0 || count($eventCounts) !== 2) {
                $invalidOutcome = [
                    "code" => "invalid_survival_event_levels",
                    "message" => "Survival event column must contain binary 0/1 values with both censored (0) and event (1) observations.",
                ];
            } else {
                $eventCount = $eventCounts["1"] ?? 0;
                $censorCount = $eventCounts["0"] ?? 0;
                $expectedTestEvents = (int) round(($eventCount * (100 - $partitionSplit)) / 100);
                if ($eventCount < 3 || $censorCount < 1 || $expectedTestEvents < 1) {
                    $invalidOutcome = [
                        "code" => "insufficient_survival_events",
                        "message" => "Survival outcome requires at least 3 events, at least 1 censored observation, and >= 1 expected event in the test split.",
                    ];
                }
            }
        }

        if ($invalidOutcome === null && $this->groupColumn !== "" && count($uniqueGroups) < 2) {
            $invalidOutcome = [
                "code" => "insufficient_group_levels",
                "message" => "Grouping column requires at least 2 distinct donor/batch groups.",
            ];
        }

        if ($invalidOutcome !== null) {
            return array(
                "resamples" => [],
                "info" => array(
                    "sparsity" => $sparsity,
                    "missingDatapoints" => $missingDatapoints,
                    "totalDatapoints" => $totalDatapoints,
                    "invalidColumns" => $invalidColumns,
                    "invalidOutcome" => $invalidOutcome,
                ),
            );
        }

        /** Sort an array by key - Sort subjects by their ID */
        ksort($samples, SORT_NATURAL);

        /** Remove variable thats holding all available data */
        unset($records);

        /** Placeholder for combination across different
         * subject feature sets
         */
        $featureSets = array();

        /** Placeholder for combination across different
         * shared subject feature sets
         */
        $featureSetsShared = array();
        $totalMultiSetsIntersections = 0;

        $i = 0;
        foreach ($samples as $sampleID => $sampleFeatures) {
            // Limit to maximum number of datasets
            if ($totalMultiSetsIntersections >= 200) {
                continue;
            }

            $sampleFeatures = array_keys($sampleFeatures);

            if ($extraction === false && count($invalidColumns) > 0) {
                $sampleFeatures = array_diff($sampleFeatures, $invalidColumns);
                if (count($sampleFeatures) < 1 || empty($sampleFeatures)) {
                    continue;
                }
            }

            /** Sort an array by key - Maintain sorting order
             * of Features so we can use them in hashing algorithm
             */
            ksort($sampleFeatures, SORT_NATURAL);

            /** Calculate unique donor features identifier by
             * using MD5 hashing algorithm
             */
            $featuresID = hash('sha512', implode(',', $sampleFeatures));

            if (!isset($featureSets[$featuresID])) {
                $featureSets[$featuresID] = $sampleFeatures;
            } else {
                continue;
            }
            ksort($featureSets, SORT_NATURAL);

            foreach ($featureSets as $featuresTempID => $featuresTempValue) {
                $featuresShared = array_intersect(
                    $featuresTempValue, $sampleFeatures);

                if (!empty($featuresShared)) {
                    ksort($featuresShared, SORT_NATURAL);
                    $featuresSharedID = hash('sha512', implode(',', $featuresShared));

                    if (!isset($featureSetsShared[$featuresSharedID])) {
                        $featureSetsShared[$featuresSharedID] = array(
                            'totalFeatures' => count($featuresShared),
                            'listFeatures' => array_values($featuresShared),
                            'listSamples' => [],
                            'totalSamples' => 0,
                            'totalDatapoints' => 0,
                            'isSelected' => true, // Is preselected on front-end?
                            'isValid' => true, // False if there are some errors
                            'message' => [], // Array of errors in question
                            'resamplePath' => false
                        );
                        $totalMultiSetsIntersections++;
                    }
                }
            }
            $i++;
        }

        // Get number of samples and per-resample outcome stats for each feature set
        foreach ($featureSetsShared as $key => $value) {
            $resampleOutcomeCounts = [];
            $resampleGroupSet = [];
            foreach ($samples as $sampleKey => $sampleValue) {
                $featuresShared = array_intersect(
                    $value["listFeatures"], array_keys($sampleValue));

                if (count($featuresShared) === $value["totalFeatures"]) {
                    $featureSetsShared[$key]['totalSamples'] += 1;
                    array_push($featureSetsShared[$key]['listSamples'], $sampleKey);
                    if (isset($sampleOutcomeVal[$sampleKey])) {
                        $ov = $sampleOutcomeVal[$sampleKey];
                        $resampleOutcomeCounts[$ov] = ($resampleOutcomeCounts[$ov] ?? 0) + 1;
                    }
                    if ($this->groupColumn !== "" && isset($sampleGroupVal[$sampleKey])) {
                        $resampleGroupSet[$sampleGroupVal[$sampleKey]] = true;
                    }
                }
            }
            $featureSetsShared[$key]['totalDatapoints'] = ($featureSetsShared[$key]['totalSamples'] * $featureSetsShared[$key]['totalFeatures']);
            $featureSetsShared[$key]['listSamples'] = $this->generateRanges($featureSetsShared[$key]['listSamples']);
            $featureSetsShared[$key]['outcomeStats'] = [
                'uniqueOutcomeCount' => count($resampleOutcomeCounts),
                'minClassCount' => !empty($resampleOutcomeCounts) ? min($resampleOutcomeCounts) : 0,
                'eventCount' => $resampleOutcomeCounts["1"] ?? 0,
                'censorCount' => $resampleOutcomeCounts["0"] ?? 0,
                'uniqueGroupCount' => count($resampleGroupSet),
            ];
        }

        if (!empty($featureSetsShared)) {
            $data = array_values($featureSetsShared);
            // Sort data by number of totalSamples (more samples first!)
            usort($data, function ($item1, $item2) {
                return $item2['totalSamples'] <=> $item1['totalSamples'];
            });
        }

        return array("resamples" => $data, "info" => array("sparsity" => $sparsity, "missingDatapoints" => $missingDatapoints, "totalDatapoints" => $totalDatapoints, "invalidColumns" => $invalidColumns));
    }

    /**
     * [generateRanges description]
     * @param  [type] $aNumbers [description]
     * @return [type]           [description]
     */
    public function generateRanges($aNumbers) {
        $aNumbers = array_unique($aNumbers);
        sort($aNumbers);
        $aGroups = array();
        for ($i = 0; $i < count($aNumbers); $i++) {
            if ($i > 0 && ($aNumbers[$i - 1] == $aNumbers[$i] - 1)) {
                array_push($aGroups[count($aGroups) - 1], $aNumbers[$i]);
            } else {
                array_push($aGroups, array($aNumbers[$i]));
            }
        }
        $aRanges = array();
        foreach ($aGroups as $aGroup) {
            if (count($aGroup) == 1) {
                $aRanges[] = $aGroup[0];
            } else {
                $aRanges[] = $aGroup[0] . '-' . $aGroup[count($aGroup) - 1];
            }

        }
        return $aRanges;
    }
}
