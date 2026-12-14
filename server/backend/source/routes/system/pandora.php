<?php

use Slim\Http\Request;
use Slim\Http\Response;

/**
 * Retrieves a list of available modeling packages and indicates their preselection status.
 *
 * This endpoint fetches a list of available modeling packages from a data source, filtering out
 * any packages without an internal identifier. It also marks certain packages as preselected based
 * on a predefined list. Each package's availability for selection in the UI is initially disabled,
 * intended to be controlled client-side.
 *
 * @param Request $request The request object, potentially containing a list of selected files in a base64-encoded format.
 * @param Response $response The response object used to return the list of packages.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response with the success status and a list of packages, each annotated with its preselection and availability status.
 */
$app->post('/backend/system/pandora/available-packages', function (Request $request, Response $response, array $args) {
    $success = true;
    $message = "";
    $packages = array();

    $post = $request->getParsedBody();
    if (isset($post['selectedFiles'])) {
        $selectedFiles = json_decode(base64_decode(urldecode($post['selectedFiles'])), true);
    }

    $ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
    $avaliablePackages = $ModelsPackages->getPackages();

    foreach ($avaliablePackages as $packageKey => $packageValue) {
        if($packageValue["internal_id"] === "null"){
            unset($avaliablePackages[$packageKey]);
        }
    }

    $preselectedPackages = []; // ["naive_bayes", "hdda", "pcaNNet", "LogitBoost", "svmLinear2"];
    $avaliablePackages = array_map(function ($package) use ($preselectedPackages) {

        if (in_array($package['internal_id'], $preselectedPackages)) {
            $package['preselected'] = 1;
        } else {
            $package['preselected'] = 0;
        }
        // Disable all packages and enable/disable them as needed from Javascript
        $package['disabled'] = true;

        return $package;
    }, $avaliablePackages);

    foreach ($avaliablePackages as $packageKey => $packageValue) {
        array_push($packages, $packageValue);
    }

    return $response->withJson(["success" => $success, "message" => $packages]);
});
/**
 * Verifies and retrieves the formatted header of the selected file.
 *
 * This endpoint decodes a base64-encoded string representing selected files, extracts the file ID, and then retrieves
 * the formatted header for the specified file from the database. It is designed to verify the header's format and content,
 * returning up to the first 50 entries of the header for inspection. The response indicates whether the header could be
 * successfully retrieved and, if so, returns the formatted header; otherwise, it returns an error message.
 *
 * @param Request $request The request object, containing the encoded 'selectedFiles' parameter.
 * @param Response $response The response object used for sending back the verification result.
 * @param array $args Contains 'selectedFiles', a base64-encoded JSON string specifying the files to verify.
 * 
 * @return Response JSON response with the verification success status and the formatted file header or error message.
 */
$app->get('/backend/system/pandora/header/{selectedFiles:.*}/verify', function (Request $request, Response $response, array $args) {
    $success = true;
    $message = array();

    $config = $this->get('Noodlehaus\Config');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');

    $selectedFiles = [];
    if (isset($args['selectedFiles'])) {
        $selectedFiles = json_decode(base64_decode(urldecode($args['selectedFiles'])), true);
    }

    $file_id = 0;
    if (count($selectedFiles) > 0) {
        if (isset($selectedFiles[0]["id"])) {
            $file_id = $selectedFiles[0]["id"];
        }
    }

    $fileDetails = false;
    if ($file_id > 0) {
        $user_details = $request->getAttribute('user');
        $callerUid = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
        /** @var \PANDORA\System\AdminService $AdminService */
        $AdminService = $this->get('PANDORA\System\AdminService');
        if ($callerUid <= 0 || (!$AdminService->isGlobalAdmin($callerUid) && !$UsersFiles->isOwner($callerUid, (int) $file_id))) {
            return $response->withJson(["success" => false, "message" => ["Access denied for the requested file."]], 403);
        }
        // Retrieve slim metadata / catalog handle from database
        $fileDetails = $UsersFiles->getFileDetails($file_id, ["id", "details", "catalog_path", "file_path", "rows_total", "columns_total"], true);
    }

    if ($fileDetails !== false && isset($fileDetails["details"])) {
        $previewCols = $UsersFiles->getFileHeaderCatalog($fileDetails, ['limit' => 50]);
        if (!empty($previewCols)) {
            $message = array_values($previewCols);
        } else {
            $success = false;
            $message[] = "Cannot read file header.";
        }
    } else {
        $success = false;
        $message[] = "File not found";
    }

    return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Suggests file header fields based on user input.
 *
 * This endpoint processes user input to suggest relevant file header fields from a selected file's header information.
 * It first decodes the 'selectedFiles' and 'userInput' parameters from the request, retrieves the file details from the
 * database, and then sorts the header fields based on their similarity to the user input. The suggestions are limited to
 * the top 50 matches to ensure the response remains manageable. This functionality aids users in quickly locating and
 * selecting relevant header fields by typing a few characters, enhancing usability for data selection tasks.
 *
 * @param Request $request The request object, containing base64-encoded 'selectedFiles' and 'userInput'.
 * @param Response $response The response object for sending back the list of suggested header fields.
 * @param array $args Contains 'selectedFiles', a list of files, and 'userInput', the user's search query.
 * 
 * @return Response JSON response with the success status and a list of suggested header fields or an error message.
 */
$app->get('/backend/system/pandora/header/{selectedFiles:.*}/suggest/{userInput:.*}', function (Request $request, Response $response, array $args) {
    $success = true;
    $message = array();

    $config = $this->get('Noodlehaus\Config');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');

    $userInput = base64_decode(urldecode($args['userInput']));

    $selectedFiles = [];
    if (isset($args['selectedFiles'])) {
        $selectedFiles = json_decode(base64_decode(urldecode($args['selectedFiles'])), true);
    }

    $file_id = 0;
    if (count($selectedFiles) > 0) {
        if (isset($selectedFiles[0]["id"])) {
            $file_id = $selectedFiles[0]["id"];
        }
    }

    $fileDetails = false;
    if ($file_id > 0) {
        $user_details = $request->getAttribute('user');
        $callerUid = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
        /** @var \PANDORA\System\AdminService $AdminService */
        $AdminService = $this->get('PANDORA\System\AdminService');
        if ($callerUid <= 0 || (!$AdminService->isGlobalAdmin($callerUid) && !$UsersFiles->isOwner($callerUid, (int) $file_id))) {
            return $response->withJson(["success" => false, "message" => ["Access denied for the requested file."]], 403);
        }
        // Retrieve slim metadata / catalog handle from database
        $fileDetails = $UsersFiles->getFileDetails($file_id, ["id", "details", "catalog_path", "file_path", "rows_total", "columns_total"], true);
    }

    if ($fileDetails !== false && isset($fileDetails["details"])) {
        $hasHeaderMeta = (isset($fileDetails["details"]["header"]) && is_array($fileDetails["details"]["header"]))
            || !empty($fileDetails["catalog_path"])
            || !empty($fileDetails["details"]["catalog_path"]);
        if ($hasHeaderMeta) {
            $message = $UsersFiles->searchFileHeaderCatalog($fileDetails, (string) $userInput, 50);
        } else {
            $success = false;
            $message[] = "Cannot read file header";
        }
    } else {
        $success = false;
        $message[] = "File not found";
    }

    return $response->withJson(["success" => $success, "message" => $message]);
});
/**
 * Initiates pre-analysis processing for selected datasets.
 *
 * This endpoint triggers a series of operations to prepare datasets for analysis based on user-submitted
 * configurations. It involves decoding and processing submission data, generating dataset intersections,
 * validating sample sizes, creating and compressing resamples, and uploading them for further analysis.
 * The process generates a queue of datasets, each associated with specific analysis parameters and outcomes.
 * The response includes details about the operation's success, generated queue information, potential messages
 * regarding the process, and execution time metrics.
 *
 * @param Request $request The request object, containing the 'submitData' with analysis configurations.
 * @param Response $response The response object for sending back the pre-analysis operation details.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response with the operation's success status, queue details, messages, execution time,
 *         and database connection metrics.
 */

$app->post('/backend/system/pandora/pre-analysis', function (Request $request, Response $response, array $args) {
    $success = true;
    $message = [];
    $queue_message = [];

    $start = microtime(true);

    $config = $this->get('Noodlehaus\Config');

    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $DatasetIntersection = $this->get('PANDORA\Dataset\DatasetIntersection');
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
    $DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
    $DatasetCalculations = $this->get('PANDORA\Dataset\DatasetCalculations');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');

    $user_details = $request->getAttribute('user');
    $initial_db_connect = $user_details['initial_db_connect'];
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = [];
    if (isset($post['submitData'])) {
        // URL Encode two times, since sometimes utf8 characters from column names are issue for JS btoa
        $decodedSubmit = json_decode(urldecode(base64_decode(urldecode($post['submitData']))), true);
        if (is_array($decodedSubmit)) {
            $submitData = $decodedSubmit;
        }
    }

    $normalizeColItems = function ($raw) {
        if (empty($raw) || !is_array($raw)) {
            return [];
        }
        if (isset($raw['remapped'])) {
            return trim((string) $raw['remapped']) !== '' ? [$raw] : [];
        }
        $out = [];
        foreach ($raw as $item) {
            if (is_array($item) && isset($item['remapped']) && trim((string) $item['remapped']) !== '') {
                $out[] = $item;
            }
        }
        return $out;
    };

    $submitData["selectedPartitionSplit"] = isset($submitData["selectedPartitionSplit"]) ? (int) $submitData["selectedPartitionSplit"] : 75;
    $submitData["autoStartAnalysis"] = !empty($submitData["autoStartAnalysis"]);
    $submitData["extraction"] = !empty($submitData["extraction"]);
    $submitData["backwardSelection"] = !empty($submitData["backwardSelection"]);

    foreach (["selectedFiles", "selectedFeatures", "excludeFeatures", "selectedOutcome", "selectedFormula", "timeSeriesDate", "residualizeCovariates", "selectedClasses", "selectedPreProcess", "selectedPackages"] as $arrKey) {
        if (!isset($submitData[$arrKey]) || !is_array($submitData[$arrKey])) {
            $submitData[$arrKey] = [];
        }
    }

    $outcomeMode = isset($submitData["outcomeMode"]) ? strtolower(trim((string) $submitData["outcomeMode"])) : "classification";
    if (!in_array($outcomeMode, ["classification", "regression", "survival"], true)) {
        $outcomeMode = "classification";
    }
    $problemTypeMap = ["classification" => 1, "regression" => 2, "survival" => 4];
    $problemType = $problemTypeMap[$outcomeMode];

    $survivalTimeItems = $normalizeColItems($submitData["survivalTimeColumn"] ?? null);
    $survivalTimeObj = count($survivalTimeItems) > 0 ? $survivalTimeItems[0] : null;
    $groupColumnItems = $normalizeColItems($submitData["groupColumn"] ?? null);
    $groupColumnObj = count($groupColumnItems) > 0 ? $groupColumnItems[0] : null;

    $rawTimeSeries = !empty($submitData["timeSeriesDate"]) ? $submitData["timeSeriesDate"] : ($submitData["time_series"] ?? null);
    $timeSeriesItems = array_slice($normalizeColItems($rawTimeSeries), 0, 1);
    $timeSeriesObj = count($timeSeriesItems) > 0 ? $timeSeriesItems[0] : null;
    $submitData["timeSeriesDate"] = $timeSeriesItems;
    $submitData["timeColumn"] = $timeSeriesObj;

    $batchColumnItems = array_slice($normalizeColItems($submitData["batchColumn"] ?? null), 0, 1);
    $batchColumnObj = count($batchColumnItems) > 0 ? $batchColumnItems[0] : null;

    $residualizeItems = [];
    $seenResidualize = [];
    foreach ($normalizeColItems($submitData["residualizeCovariates"] ?? null) as $covItem) {
        $covRem = trim((string) $covItem["remapped"]);
        if ($covRem !== "" && !isset($seenResidualize[$covRem])) {
            $seenResidualize[$covRem] = true;
            $residualizeItems[] = $covItem;
            if (count($residualizeItems) >= 8) {
                break;
            }
        }
    }

    $allowedBatchMethods = ["none", "eb_combat", "location_only", "ols_residualize", "combat_plus_ols"];
    $batchAdjustMethod = isset($submitData["batchAdjustMethod"]) && is_scalar($submitData["batchAdjustMethod"])
        ? strtolower(trim((string) $submitData["batchAdjustMethod"]))
        : "none";
    if (!in_array($batchAdjustMethod, $allowedBatchMethods, true)) {
        $batchAdjustMethod = "none";
    }
    if ($batchColumnObj === null && count($residualizeItems) === 0) {
        $batchAdjustMethod = "none";
    }

    $rawCvConfig = (isset($submitData["cvConfig"]) && is_array($submitData["cvConfig"])) ? $submitData["cvConfig"] : [];
    $cvMethod = isset($rawCvConfig["method"]) && is_scalar($rawCvConfig["method"])
        ? strtolower(trim((string) $rawCvConfig["method"]))
        : "repeatedcv";
    if (!in_array($cvMethod, ["repeatedcv", "cv"], true)) {
        $cvMethod = "repeatedcv";
    }
    $cvFolds = isset($rawCvConfig["folds"]) && is_numeric($rawCvConfig["folds"])
        ? max(3, min(10, (int) $rawCvConfig["folds"]))
        : 10;
    $cvRepeats = isset($rawCvConfig["repeats"]) && is_numeric($rawCvConfig["repeats"])
        ? max(1, min(5, (int) $rawCvConfig["repeats"]))
        : 2;
    $cvConfig = [
        "method" => $cvMethod,
        "folds" => $cvFolds,
        "repeats" => $cvRepeats,
    ];

    $imbalanceSampling = isset($submitData["imbalanceSampling"]) ? strtolower(trim((string) $submitData["imbalanceSampling"])) : "none";
    if (!in_array($imbalanceSampling, ["none", "down", "up", "smote"], true) || $outcomeMode !== "classification") {
        $imbalanceSampling = "none";
    }
    $permuteLabels = ($outcomeMode === "classification") && filter_var($submitData["permuteLabels"] ?? false, FILTER_VALIDATE_BOOLEAN);

    $cleanPreProcess = [];
    foreach ($submitData["selectedPreProcess"] as $ppToken) {
        if (is_string($ppToken)) {
            $t = trim($ppToken);
            if ($t !== "" && !in_array($t, $cleanPreProcess, true)) {
                $cleanPreProcess[] = $t;
            }
        }
    }
    $submitData["selectedPreProcess"] = $cleanPreProcess;
    $submitData["outcomeMode"] = $outcomeMode;
    $submitData["problemType"] = $problemType;
    $submitData["survivalTimeColumn"] = $survivalTimeObj;
    $submitData["groupColumn"] = $groupColumnObj;
    $submitData["batchColumn"] = $batchColumnObj;
    $submitData["batchAdjustMethod"] = $batchAdjustMethod;
    $submitData["residualizeCovariates"] = $residualizeItems;
    $submitData["cvConfig"] = $cvConfig;
    $submitData["imbalanceSampling"] = $imbalanceSampling;
    $submitData["permuteLabels"] = $permuteLabels;

    // Validate mutually exclusive preprocessing transforms
    $domainTransforms = array_values(array_intersect(["asinh5", "asinh150", "log2_lod", "clr"], $cleanPreProcess));
    if (count($domainTransforms) > 1) {
        array_push($queue_message, ["msg_info" => "conflicting_preprocess", "data" => "Conflicting assay transforms selected (" . implode(", ", $domainTransforms) . "). Select at most one domain transform."]);
    }
    if (in_array("pareto", $cleanPreProcess, true) && !empty(array_intersect(["center", "scale", "range"], $cleanPreProcess))) {
        array_push($queue_message, ["msg_info" => "conflicting_preprocess", "data" => "Pareto scaling is mutually exclusive with center, scale, and range."]);
    }
    if (in_array("BoxCox", $cleanPreProcess, true) && in_array("YeoJohnson", $cleanPreProcess, true)) {
        array_push($queue_message, ["msg_info" => "conflicting_preprocess", "data" => "BoxCox and YeoJohnson transforms are mutually exclusive."]);
    }

    $outcomeRemappedSet = [];
    foreach ($submitData["selectedOutcome"] as $outItem) {
        if (is_array($outItem) && isset($outItem["remapped"])) {
            $outRem = trim((string) $outItem["remapped"]);
            if ($outRem !== "") {
                $outcomeRemappedSet[$outRem] = true;
            }
        }
    }
    $outcomeRemapped = isset($submitData["selectedOutcome"][0]["remapped"]) ? trim((string) $submitData["selectedOutcome"][0]["remapped"]) : "";
    $groupRemapped = $groupColumnObj ? trim((string) $groupColumnObj["remapped"]) : "";
    $survTimeRemapped = $survivalTimeObj ? trim((string) $survivalTimeObj["remapped"]) : "";
    $batchRemapped = $batchColumnObj ? trim((string) $batchColumnObj["remapped"]) : "";
    $timeSeriesRemapped = $timeSeriesObj ? trim((string) $timeSeriesObj["remapped"]) : "";

    if ($outcomeMode === "survival" && $survTimeRemapped === "") {
        array_push($queue_message, ["msg_info" => "missing_survival_time", "data" => "Survival mode requires a follow-up time column."]);
    } elseif ($survTimeRemapped !== "" && isset($outcomeRemappedSet[$survTimeRemapped])) {
        array_push($queue_message, ["msg_info" => "invalid_survival_time_column", "data" => "Follow-up time column cannot be the same as the event outcome column."]);
    }
    if ($groupRemapped !== "" && (isset($outcomeRemappedSet[$groupRemapped]) || ($survTimeRemapped !== "" && $groupRemapped === $survTimeRemapped))) {
        array_push($queue_message, ["msg_info" => "invalid_group_column", "data" => "Grouping column must be distinct from outcome and survival time columns."]);
    }
    if ($batchRemapped !== "" && (isset($outcomeRemappedSet[$batchRemapped]) || ($survTimeRemapped !== "" && $batchRemapped === $survTimeRemapped))) {
        array_push($queue_message, ["msg_info" => "invalid_batch_column", "data" => "Batch column must be distinct from outcome and survival time columns."]);
    } elseif ($batchRemapped !== "" && $groupRemapped !== "" && $batchRemapped === $groupRemapped) {
        // Allowed (do not block queue creation); emit informational note only.
        array_push($message, ["msg_info" => "batch_equals_group", "data" => "Batch column matches the grouping column; batch effects may be partially confounded with group-level splits."]);
    }
    if ($timeSeriesRemapped !== "" && (isset($outcomeRemappedSet[$timeSeriesRemapped]) || ($survTimeRemapped !== "" && $timeSeriesRemapped === $survTimeRemapped))) {
        array_push($queue_message, ["msg_info" => "invalid_time_series_column", "data" => "Time column must be distinct from outcome and survival time columns."]);
    }
    foreach ($residualizeItems as $covItem) {
        $covRem = trim((string) $covItem["remapped"]);
        if ($covRem !== "" && (isset($outcomeRemappedSet[$covRem]) || ($survTimeRemapped !== "" && $covRem === $survTimeRemapped))) {
            array_push($queue_message, ["msg_info" => "invalid_residualize_covariate", "data" => "Residualization covariate columns must be distinct from outcome and survival time columns."]);
            break;
        }
    }

    if (empty($queue_message) && !empty($submitData["selectedPackages"])) {
        $ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
        $selectedPkgRows = $ModelsPackages->getPackages(1, $submitData["selectedPackages"]);
        if ($outcomeMode === "survival") {
            $survValidCount = 0;
            $hasNonSurvival = false;
            foreach ($selectedPkgRows as $pkgRow) {
                if (!empty($pkgRow["survival"])) {
                    $survValidCount++;
                } else {
                    $hasNonSurvival = true;
                }
            }
            if ($survValidCount === 0 || $hasNonSurvival) {
                array_push($queue_message, ["msg_info" => "invalid_survival_packages", "data" => "Survival mode only supports survival-capable packages (coxnet_lasso, coxnet_elastic, coxnet_ridge, coxph)."]);
            }
        } elseif ($outcomeMode === "regression") {
            $regValidCount = 0;
            $hasNonRegression = false;
            foreach ($selectedPkgRows as $pkgRow) {
                if (!empty($pkgRow["regression"])) {
                    $regValidCount++;
                } else {
                    $hasNonRegression = true;
                }
            }
            if ($regValidCount === 0 || $hasNonRegression) {
                array_push($queue_message, ["msg_info" => "invalid_regression_packages", "data" => "Regression mode only supports regression-compatible packages."]);
            }
        }
    }

    if (!empty($queue_message)) {
        $warnReasons = [];
        foreach ($queue_message as $qm) {
            if (is_array($qm)) {
                $warnReasons[] = isset($qm['data']) && is_string($qm['data'])
                    ? $qm['data']
                    : (string) ($qm['msg_info'] ?? 'validation_error');
            }
        }
        $this->get('PANDORA\System\UserActivityLogger')->log(
            (int) $user_id,
            'api-backend',
            'WARN',
            'SIMON pre-analysis configuration check: ' . implode('; ', $warnReasons),
            'SIMON Setup',
            (int) round((microtime(true) - $start) * 1000),
            'simon.preanalysis.validation_warn'
        );
        return $response->withJson([
            "success" => $success,
            "details" => [
                "queueID" => 0,
                "sparsity" => 0,
                "dataset_queues" => [],
                "message" => $queue_message,
            ],
            "message" => $message,
            "time_elapsed_secs" => microtime(true) - $start,
            "initial_db_connect" => $initial_db_connect,
        ]);
    }

    $rawSelectedFile = $submitData["selectedFiles"][0] ?? null;
    if ($rawSelectedFile === null || !is_numeric($rawSelectedFile) || (int) $rawSelectedFile <= 0) {
        return $response->withJson(["success" => false, "message" => "A valid numeric file ID is required."], 400);
    }
    $selectedFileId = (int) $rawSelectedFile;
    $AdminService = $this->get('PANDORA\System\AdminService');
    if (!$AdminService->isGlobalAdmin((int) $user_id) && !$UsersFiles->isOwner((int) $user_id, $selectedFileId)) {
        return $response->withJson(["success" => false, "message" => "Access denied for requested file."], 403);
    }
    $submitData["selectedFiles"][0] = $selectedFileId;

    $mainFileDetails = $UsersFiles->getFileDetails(
        $selectedFileId,
        ["id", "details", "display_filename", "catalog_path", "file_path", "rows_total", "columns_total", "size"],
        true
    );
    if (!is_array($mainFileDetails)) {
        return $response->withJson([
            "success" => false,
            "details" => [
                "queueID" => 0,
                "sparsity" => 0,
                "dataset_queues" => [],
                "message" => [],
            ],
            "message" => [["msg_info" => "source_not_found"]],
            "time_elapsed_secs" => microtime(true) - $start,
            "initial_db_connect" => $initial_db_connect,
        ]);
    }

    // Storage ENOSPC circuit breaker guard before extraction or resample writes
    $srcFileSize = isset($mainFileDetails['size']) && is_numeric($mainFileDetails['size']) ? max(0, (int) $mainFileDetails['size']) : 0;
    $estAnalysisBytes = max(16 * 1024 * 1024, $srcFileSize * 3);
    $storageCap = \PANDORA\System\StorageHealthService::checkWritableCapacity($config, $estAnalysisBytes, 'analysis');
    if (!$storageCap['allowed']) {
        return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($storageCap), 507);
    }

    // Early WIDE_MATRIX_CORR_CAP check before expanding ALL or reading wide catalogs
    $blockedWidePP = array_values(array_intersect(["corr", "ica"], $cleanPreProcess));
    $selectALLSwitch = array_search("ALL", array_column($submitData["selectedFeatures"], 'remapped'));
    $mainColsTotal = isset($mainFileDetails['columns_total']) && is_numeric($mainFileDetails['columns_total'])
        ? (int) $mainFileDetails['columns_total']
        : (isset($mainFileDetails['details']['columns_total']) && is_numeric($mainFileDetails['details']['columns_total'])
            ? (int) $mainFileDetails['details']['columns_total']
            : 0);
    if (!empty($blockedWidePP)) {
        $earlyFeatureCount = ($selectALLSwitch !== false)
            ? max(0, $mainColsTotal - count($submitData["excludeFeatures"]) - count($submitData["selectedOutcome"]))
            : count($submitData["selectedFeatures"]);
        if (($selectALLSwitch !== false && $mainColsTotal > 8000) || $earlyFeatureCount > 8000) {
            return $response->withJson([
                "success" => false,
                "errorCode" => "WIDE_MATRIX_CORR_CAP",
                "message" => sprintf(
                    "Pairwise correlation or ICA preprocessing (%s) exceeds the 8,000-predictor safety limit (%d predictors/columns). Remove corr/ica, enable variance filtering, or select <= 8,000 features.",
                    implode(", ", $blockedWidePP),
                    ($selectALLSwitch !== false && $mainColsTotal > 8000) ? $mainColsTotal : $earlyFeatureCount
                ),
                "diagnostics" => [
                    "columns_total" => $mainColsTotal,
                    "selected_features_count" => $earlyFeatureCount,
                    "max_corr_ica_features" => 8000,
                    "blocked_preprocess" => $blockedWidePP,
                ],
                "time_elapsed_secs" => microtime(true) - $start,
                "initial_db_connect" => $initial_db_connect,
            ], 422);
        }
    }

    $tempFilePath = $FileSystem->downloadFile($selectedFileId, false, true, false);

    $queuesGenerated = [];
    $queueID = 0;
    $sparsity = 0;
    $preFlightDiagnostics = null;

    if ($tempFilePath !== false && file_exists($tempFilePath)) {
        $totalDatasetsGenerated = 0;

        // Check if user has selected ALL Switch, in that case load full header catalog & exclude in O(P)
        if ($selectALLSwitch !== false) {
            $excludeItemsAll = array_merge(
                $submitData["excludeFeatures"],
                $submitData["selectedOutcome"],
                $submitData["selectedFormula"],
                $submitData["timeSeriesDate"],
                $submitData["selectedClasses"],
                $groupColumnItems,
                $survivalTimeItems,
                $batchColumnItems,
                $residualizeItems
            );
            $excludePosSet = [];
            $excludeRemSet = [];
            foreach ($excludeItemsAll as $excludeItem) {
                if (!is_array($excludeItem)) {
                    continue;
                }
                if (isset($excludeItem["position"]) && is_numeric($excludeItem["position"])) {
                    $excludePosSet[(int) $excludeItem["position"]] = true;
                }
                if (isset($excludeItem["remapped"]) && trim((string) $excludeItem["remapped"]) !== '') {
                    $excludeRemSet[trim((string) $excludeItem["remapped"])] = true;
                }
            }

            $catalogFeatures = $UsersFiles->getFileHeaderCatalog($mainFileDetails);
            $filteredFeatures = [];
            foreach ($catalogFeatures as $featEntry) {
                if (!is_array($featEntry)) {
                    continue;
                }
                $fPos = isset($featEntry["position"]) && is_numeric($featEntry["position"]) ? (int) $featEntry["position"] : null;
                $fRem = isset($featEntry["remapped"]) ? trim((string) $featEntry["remapped"]) : '';
                if (($fPos !== null && isset($excludePosSet[$fPos])) || ($fRem !== '' && isset($excludeRemSet[$fRem]))) {
                    continue;
                }
                $filteredFeatures[] = $featEntry;
            }
            $submitData["selectedFeatures"] = $filteredFeatures;
        }

        // Unconditionally strip outcome, group, survival time, time-series, batch, and residualization columns from predictors
        $protectedNonPredictors = $outcomeRemappedSet;
        if ($groupRemapped !== "") {
            $protectedNonPredictors[$groupRemapped] = true;
        }
        if ($survTimeRemapped !== "") {
            $protectedNonPredictors[$survTimeRemapped] = true;
        }
        if ($timeSeriesRemapped !== "") {
            $protectedNonPredictors[$timeSeriesRemapped] = true;
        }
        if ($batchRemapped !== "") {
            $protectedNonPredictors[$batchRemapped] = true;
        }
        foreach ($residualizeItems as $covItem) {
            $covRem = trim((string) $covItem["remapped"]);
            if ($covRem !== "") {
                $protectedNonPredictors[$covRem] = true;
            }
        }
        if (!empty($protectedNonPredictors)) {
            $submitData["selectedFeatures"] = array_values(array_filter($submitData["selectedFeatures"], function ($feat) use ($protectedNonPredictors) {
                $rem = isset($feat["remapped"]) ? trim((string) $feat["remapped"]) : "";
                return $rem !== "" && !isset($protectedNonPredictors[$rem]);
            }));
        }

        $submitData["display_filename"] = $mainFileDetails["display_filename"];

        $allOtherOptions = array_merge(
            $submitData["selectedOutcome"],
            $submitData["selectedFormula"],
            $submitData["timeSeriesDate"],
            $submitData["selectedClasses"],
            $groupColumnItems,
            $survivalTimeItems,
            $batchColumnItems,
            $residualizeItems
        );
        $allOtherSelections = [];
        foreach ($allOtherOptions as $option) {
            if (isset($option["remapped"]) && !isset($allOtherSelections[$option["remapped"]])) {
                $allOtherSelections[$option["remapped"]] = true;
            }
        }
        ksort($allOtherSelections, SORT_NATURAL);
        $allOtherSelections = array_keys($allOtherSelections);

        $allSelectedFeatures = [];
        foreach ($submitData["selectedFeatures"] as $feature) {
            if (isset($feature["remapped"]) && !isset($protectedNonPredictors[$feature["remapped"]]) && !isset($allSelectedFeatures[$feature["remapped"]])) {
                $allSelectedFeatures[$feature["remapped"]] = true;
            }
        }
        ksort($allSelectedFeatures, SORT_NATURAL);
        $allSelectedFeatures = array_keys($allSelectedFeatures);

        // Exact WIDE_MATRIX_CORR_CAP check after resolving final predictor set
        if (!empty($blockedWidePP) && count($allSelectedFeatures) > 8000) {
            return $response->withJson([
                "success" => false,
                "errorCode" => "WIDE_MATRIX_CORR_CAP",
                "message" => sprintf(
                    "Pairwise correlation or ICA preprocessing (%s) exceeds the 8,000-predictor safety limit (%d predictors selected). Remove corr/ica, enable variance filtering, or select <= 8,000 features.",
                    implode(", ", $blockedWidePP),
                    count($allSelectedFeatures)
                ),
                "diagnostics" => [
                    "selected_features_count" => count($allSelectedFeatures),
                    "max_corr_ica_features" => 8000,
                    "blocked_preprocess" => $blockedWidePP,
                ],
                "time_elapsed_secs" => microtime(true) - $start,
                "initial_db_connect" => $initial_db_connect,
            ], 422);
        }

        // Are we doing impute on analysis
        $isImpute = !empty(array_intersect(["medianImpute", "bagImpute", "knnImpute"], $submitData["selectedPreProcess"]));
        $backwardSelection = $submitData["backwardSelection"];

        // Prepare slim parent metadata template so resample users_files rows never duplicate multi-MB details
        $mainCatalogPath = !empty($mainFileDetails['catalog_path'])
            ? (string) $mainFileDetails['catalog_path']
            : (!empty($mainFileDetails['details']['catalog_path']) ? (string) $mainFileDetails['details']['catalog_path'] : null);
        $mainCatalogRdsPath = !empty($mainFileDetails['details']['catalog_rds_path'])
            ? (string) $mainFileDetails['details']['catalog_rds_path']
            : null;
        $mainPreview = (isset($mainFileDetails['details']['header']['preview']) && is_array($mainFileDetails['details']['header']['preview']) && count($mainFileDetails['details']['header']['preview']) > 0)
            ? array_slice(array_values($mainFileDetails['details']['header']['preview']), 0, 50)
            : $UsersFiles->getFileHeaderCatalog($mainFileDetails, ['limit' => 50]);
        $mainNonNumeric = (isset($mainFileDetails['details']['header']['non_numeric']) && is_array($mainFileDetails['details']['header']['non_numeric']))
            ? array_slice(array_values($mainFileDetails['details']['header']['non_numeric']), 0, 200)
            : [];

        $buildSlimResampleDetails = static function (array $baseDetails, int $rowsCnt, int $colsCnt) use ($selectedFileId, $mainCatalogPath, $mainCatalogRdsPath, $mainPreview, $mainNonNumeric): array {
            $baseDetails["rows_total"] = $rowsCnt;
            $baseDetails["columns_total"] = $colsCnt;
            $baseDetails["catalog_path"] = $mainCatalogPath;
            $baseDetails["details"] = [
                "schema_version" => 2,
                "parent_ufid" => $selectedFileId,
                "rows_total" => $rowsCnt,
                "columns_total" => $colsCnt,
                "catalog_path" => $mainCatalogPath,
                "catalog_rds_path" => $mainCatalogRdsPath,
                "header" => [
                    "original" => "",
                    "truncated" => true,
                    "preview" => $mainPreview,
                    "non_numeric" => $mainNonNumeric,
                    "formatted" => [],
                ],
            ];
            return $baseDetails;
        };

        $classesRemapped = array_values(array_filter(array_map(static function ($c) {
            return (is_array($c) && isset($c['remapped'])) ? trim((string) $c['remapped']) : '';
        }, $submitData["selectedClasses"])));
        $timeSeriesRemappedArr = ($timeSeriesRemapped !== '') ? [$timeSeriesRemapped] : [];
        $residualizeRemapped = array_values(array_filter(array_map(static function ($c) {
            return (is_array($c) && isset($c['remapped'])) ? trim((string) $c['remapped']) : '';
        }, $residualizeItems)));

        // Fast C/R data.table pre-flight health gate & resample CSV generation (runs before creating queue row)
        $preStageDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'uploads') . '/pre_stage_' . getmypid() . '_' . bin2hex(random_bytes(6));
        $fastPathAvailable = (count($submitData["selectedOutcome"]) > 0);
        $fastQueuesGenerated = [];
        $fastTotalGenerated = 0;
        $fastDiagnosticsList = [];

        try {
            if ($fastPathAvailable) {
                foreach ($submitData["selectedOutcome"] as $outIdx => $selectedOutcome) {
                    $outRem = (is_array($selectedOutcome) && isset($selectedOutcome['remapped'])) ? trim((string) $selectedOutcome['remapped']) : '';
                    if ($outRem === '') {
                        return $response->withJson([
                            "success" => false,
                            "errorCode" => "INVALID_OUTCOME_COLUMN",
                            "message" => "A valid outcome column is required.",
                            "diagnostics" => [],
                            "time_elapsed_secs" => microtime(true) - $start,
                            "initial_db_connect" => $initial_db_connect,
                        ], 422);
                    }
                    $fastRes = $DatasetIntersection->fastIntersectAndGenerateResamples(
                        $tempFilePath,
                        $preStageDir . '/o_' . (int) $outIdx,
                        $allSelectedFeatures,
                        $outRem,
                        [
                            "classesCols" => $classesRemapped,
                            "timeSeriesCols" => $timeSeriesRemappedArr,
                            "survivalTimeColumn" => $survTimeRemapped,
                            "groupColumn" => $groupRemapped,
                            "batchColumn" => $batchRemapped,
                            "residualizeCols" => $residualizeRemapped,
                            "outcomeMode" => $outcomeMode,
                            "partitionSplit" => $submitData["selectedPartitionSplit"],
                            "cvFolds" => $cvFolds,
                            "extraction" => $submitData["extraction"],
                            "impute" => $isImpute,
                        ]
                    );

                    if (empty($fastRes['available'])) {
                        $fastPathAvailable = false;
                        break;
                    }

                    if (empty($fastRes['success'])) {
                        $pfCode = (string) ($fastRes['errorCode'] ?? 'PREFLIGHT_FAILED');
                        $pfMsg = (string) ($fastRes['message'] ?? 'Dataset failed pre-flight health checks.');
                        $pfDiag = is_array($fastRes['diagnostics'] ?? null) ? $fastRes['diagnostics'] : [];
                        $this->get('PANDORA\System\UserActivityLogger')->log(
                            (int) $user_id,
                            'api-backend',
                            'WARN',
                            'SIMON pre-flight dataset health gate rejected run (' . $pfCode . '): ' . $pfMsg,
                            'SIMON Setup',
                            (int) round((microtime(true) - $start) * 1000),
                            'simon.preanalysis.preflight_rejected'
                        );
                        return $response->withJson([
                            "success" => false,
                            "errorCode" => $pfCode,
                            "message" => $pfMsg,
                            "diagnostics" => $pfDiag,
                            "time_elapsed_secs" => microtime(true) - $start,
                            "initial_db_connect" => $initial_db_connect,
                        ], 422);
                    }

                    $fastQueuesGenerated[] = ["outcome" => $selectedOutcome, "data" => $fastRes["resamples"]];
                    $fastTotalGenerated += count($fastRes["resamples"]);
                    if (!empty($fastRes['diagnostics']) && is_array($fastRes['diagnostics'])) {
                        $fastDiagnosticsList[] = $fastRes['diagnostics'];
                    }
                }
            }

            if ($fastPathAvailable) {
                if (count($fastDiagnosticsList) === 1) {
                    $preFlightDiagnostics = $fastDiagnosticsList[0];
                } elseif (count($fastDiagnosticsList) > 1) {
                    $mergedWarnings = [];
                    foreach ($fastDiagnosticsList as $dItem) {
                        if (!empty($dItem['warnings']) && is_array($dItem['warnings'])) {
                            $mergedWarnings = array_merge($mergedWarnings, $dItem['warnings']);
                        }
                    }
                    $preFlightDiagnostics = $fastDiagnosticsList[0];
                    $preFlightDiagnostics['warnings'] = $mergedWarnings;
                    $preFlightDiagnostics['per_outcome'] = $fastDiagnosticsList;
                }

                $queueID = $DatasetQueue->createQueue($user_id, $submitData, $allOtherSelections, $allSelectedFeatures, $isImpute);
                if ($queueID !== 0) {
                    $sparsity = isset($mainFileDetails['details']['sparsity']) && is_numeric($mainFileDetails['details']['sparsity'])
                        ? round((float) $mainFileDetails['details']['sparsity'], 4)
                        : 0;
                    $DatasetQueue->updateTable("sparsity", $sparsity, "id", $queueID);

                    $queuesGenerated = $fastQueuesGenerated;
                    $totalDatasetsGenerated = $fastTotalGenerated;

                    if ($totalDatasetsGenerated > 0) {
                        foreach ($queuesGenerated as $resampleGroupKey => $resampleGroupValue) {
                            foreach ($resampleGroupValue["data"] as $resampleGroupDataKey => $resampleGroupDataValue) {
                                $rawPath = (string) $resampleGroupDataValue["resamplePath"];
                                $namedFilename = 'genSysFile_queue_' . $queueID . '_group_' . $resampleGroupKey . '_resample_' . $resampleGroupDataKey . '.csv';
                                $uploaded_path = dirname($rawPath) . DIRECTORY_SEPARATOR . $namedFilename;
                                if ($rawPath !== $uploaded_path && @rename($rawPath, $uploaded_path)) {
                                    // Renamed cleanly inside stage dir
                                } else {
                                    $uploaded_path = $rawPath;
                                }

                                // Preserve already-remapped column<N> headers on generated genSysFile resample CSVs (item_type = 2)
                                $details = $Helpers->validateCSVFileHeader($uploaded_path, true);
                                $rRows = (int) ($resampleGroupDataValue["totalSamples"] ?? 0);
                                $rCols = count($allOtherSelections) + (int) ($resampleGroupDataValue["totalFeatures"] ?? 0);
                                $details = $buildSlimResampleDetails($details, $rRows, $rCols);

                                $renamed_path = $Helpers->renamePathToHash($details);
                                $gzipped_path = $Helpers->compressPath($renamed_path);
                                $remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads/queue/" . $queueID);
                                $file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);

                                foreach ([$uploaded_path, $renamed_path, $gzipped_path] as $cleanP) {
                                    if (is_string($cleanP) && $cleanP !== '' && (is_file($cleanP) || is_link($cleanP))) {
                                        @unlink($cleanP);
                                    }
                                }

                                $resampleID = $DatasetResamples->createResample($queueID, $file_id, $resampleGroupDataValue, $resampleGroupValue["outcome"], $submitData);

                                $queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["id"] = $resampleID;
                                $queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["fileID"] = $file_id;

                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["listFeatures"]);
                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["resamplePath"]);
                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["outcomeStats"]);
                            }
                        }
                    } else {
                        array_push($queue_message, ["msg_info" => "no_resamples"]);
                    }
                } else {
                    $success = false;
                    array_push($queue_message, ["msg_info" => "queue_exists"]);
                }
            } else {
                // Pure-PHP fallback ONLY when fast_ingest_cli.R cannot execute
                $queueID = $DatasetQueue->createQueue($user_id, $submitData, $allOtherSelections, $allSelectedFeatures, $isImpute);

                $queueSparsity = true;
                if ($queueID !== 0) {
                    $presetOptions = [
                        "outcomeMode" => $outcomeMode,
                        "survivalTimeColumn" => $survTimeRemapped,
                        "groupColumn" => $groupRemapped,
                        "partitionSplit" => $submitData["selectedPartitionSplit"],
                    ];

                    foreach ($submitData["selectedOutcome"] as $selectedOutcome) {
                        $resamples = $DatasetIntersection->generateDataPresets($tempFilePath, $selectedOutcome, $allSelectedFeatures, $submitData["extraction"], $backwardSelection, $isImpute, $presetOptions);

                        if (!empty($resamples["info"]["invalidOutcome"])) {
                            array_push($queue_message, [
                                "msg_info" => $resamples["info"]["invalidOutcome"]["code"],
                                "data" => $resamples["info"]["invalidOutcome"]["message"],
                            ]);
                            continue;
                        }

                        if ($submitData["extraction"] === false && count($resamples["info"]["invalidColumns"]) > 0) {
                            $featOrigByRem = [];
                            foreach ($submitData["selectedFeatures"] as $sf) {
                                if (is_array($sf) && isset($sf["remapped"], $sf["original"])) {
                                    $featOrigByRem[$sf["remapped"]] = $sf["original"];
                                }
                            }
                            foreach ($resamples["info"]["invalidColumns"] as $invalidColumn) {
                                $originalColumnName = $featOrigByRem[$invalidColumn] ?? $invalidColumn;
                                array_push($queue_message, ["msg_info" => "invalid_columns", "data" => $originalColumnName]);
                            }
                            continue;
                        }

                        $resamples["resamples"] = $DatasetCalculations->validateSampleSize($resamples["resamples"], $submitData["selectedPartitionSplit"], $presetOptions);

                        if ($queueSparsity === true) {
                            $sparsity = $resamples["info"]["sparsity"];
                            $queueSparsity = $DatasetQueue->updateTable("sparsity", $sparsity, "id", $queueID);
                        }

                        $queuesGenerated[] = ["outcome" => $selectedOutcome, "data" => $resamples["resamples"]];
                        $totalDatasetsGenerated += count($resamples["resamples"]);
                    }

                    if ($totalDatasetsGenerated > 0) {
                        $queuesGenerated = $DatasetIntersection->generateResamples($queueID, $tempFilePath, $queuesGenerated, $allOtherSelections);
                        foreach ($queuesGenerated as $resampleGroupKey => $resampleGroupValue) {
                            foreach ($resampleGroupValue["data"] as $resampleGroupDataKey => $resampleGroupDataValue) {
                                $uploaded_path = $resampleGroupDataValue["resamplePath"];
                                $details = $Helpers->validateCSVFileHeader($uploaded_path, true);
                                $rRows = (int) ($resampleGroupDataValue["totalSamples"] ?? 0);
                                $rCols = count($allOtherSelections) + (int) ($resampleGroupDataValue["totalFeatures"] ?? 0);
                                $details = $buildSlimResampleDetails($details, $rRows, $rCols);

                                $renamed_path = $Helpers->renamePathToHash($details);
                                $gzipped_path = $Helpers->compressPath($renamed_path);
                                $remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads/queue/" . $queueID);
                                $file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);

                                $resampleStageDir = is_string($uploaded_path) ? dirname($uploaded_path) : '';
                                foreach ([$uploaded_path, $renamed_path, $gzipped_path] as $cleanP) {
                                    if (is_string($cleanP) && $cleanP !== '' && (is_file($cleanP) || is_link($cleanP))) {
                                        @unlink($cleanP);
                                    }
                                }
                                if ($resampleStageDir !== '' && strpos(basename($resampleStageDir), 'queue_stage_') === 0 && is_dir($resampleStageDir)) {
                                    @rmdir($resampleStageDir);
                                }

                                $resampleID = $DatasetResamples->createResample($queueID, $file_id, $resampleGroupDataValue, $resampleGroupValue["outcome"], $submitData);

                                $queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["id"] = $resampleID;
                                $queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["fileID"] = $file_id;

                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["listFeatures"]);
                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["resamplePath"]);
                                unset($queuesGenerated[$resampleGroupKey]["data"][$resampleGroupDataKey]["outcomeStats"]);
                            }
                        }
                    } else {
                        array_push($queue_message, ["msg_info" => "no_resamples"]);
                    }
                } else {
                    $success = false;
                    array_push($queue_message, ["msg_info" => "queue_exists"]);
                }
            }
        } finally {
            if (is_string($preStageDir) && strpos(basename($preStageDir), 'pre_stage_') === 0 && is_dir($preStageDir) && !is_link($preStageDir)) {
                $Helpers->rrmdir($preStageDir);
            }
            // Never unlink a shared runtime/extract/<sha256>/ cache file!
            if (is_string($tempFilePath) && file_exists($tempFilePath)) {
                $tempReqDir = dirname($tempFilePath);
                $isIsolatedReqDir = (strpos(basename($tempReqDir), 'req_') === 0);
                if (strpos($tempFilePath, '/extract/') === false || $isIsolatedReqDir) {
                    @unlink($tempFilePath);
                    if ($isIsolatedReqDir && is_dir($tempReqDir)) {
                        @rmdir($tempReqDir);
                    }
                }
            }
        }
    } else {
        array_push($message, ["msg_info" => "source_not_found"]);
    }
    $time_elapsed_secs = microtime(true) - $start;

    if (isset($submitData["autoStartAnalysis"]) && $submitData["autoStartAnalysis"] === true && $queueID > 0) {
        $updateCount = 0;
        foreach ($queuesGenerated as $resamples) {
            if (!isset($resamples['data']) || !is_array($resamples['data'])) {
                continue;
            }
            foreach ($resamples['data'] as $resample) {
                if (!is_array($resample) || !isset($resample['id'])) {
                    continue;
                }
                if (!empty($resample['isSelected']) && $resample['isSelected'] === true) {
                    if ($updateCount === 0) {
                        $updatedRows = $DatasetResamples->updateStatus($resample, $queueID);
                        if ($updatedRows > 0) {
                            $updateCount += $updatedRows;
                            if ($permuteLabels && $outcomeMode === "classification" && !$backwardSelection) {
                                $DatasetResamples->ensurePermutedTwin($queueID, intval($resample['id']), 2);
                            }
                        }
                    }
                } else {
                    $DatasetResamples->updateStatus($resample, $queueID);
                }
            }
        }
        if ($updateCount > 0) {
            $DatasetQueue->setProcessingStatus($queueID, 1);
        }
    }

    /** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
    $UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');
    $elapsedMs = (int) round($time_elapsed_secs * 1000);
    if ($queueID > 0 && empty($queue_message)) {
        $qTitle = isset($submitData["display_filename"]) ? (string) $submitData["display_filename"] : ('Queue #' . $queueID);
        $targetCol = isset($submitData["selectedOutcome"][0]["original"]) ? (string) $submitData["selectedOutcome"][0]["original"] : $outcomeRemapped;
        $pkgCount = count($submitData["selectedPackages"]);
        $featCount = isset($allSelectedFeatures) ? count($allSelectedFeatures) : 0;
        $ppTxt = !empty($cleanPreProcess) ? implode(', ', $cleanPreProcess) : 'none';
        $flags = [];
        if (!empty($groupColumnObj['original'])) {
            $flags[] = 'GroupKFold(' . $groupColumnObj['original'] . ')';
        }
        if ($imbalanceSampling !== 'none') {
            $flags[] = 'sampling=' . strtoupper($imbalanceSampling);
        }
        if ($permuteLabels) {
            $flags[] = 'permuted-null';
        }
        if (!empty($submitData["backwardSelection"])) {
            $flags[] = 'RFE';
        }
        $flagTxt = !empty($flags) ? (' [' . implode(', ', $flags) . ']') : '';
        $isQueuedNow = !empty($submitData["autoStartAnalysis"]);

        $UserActivityLogger->log(
            (int) $user_id,
            'api-backend',
            $isQueuedNow ? 'SUCCESS' : 'INFO',
            sprintf(
                '%s SIMON Task #%d "%s" — %s on "%s" (%d/%d split, %d features, %d algorithm%s, preprocess: %s, sparsity: %s%%)%s',
                $isQueuedNow ? 'Submitted & queued' : 'Prepared',
                (int) $queueID,
                $qTitle,
                ucfirst($outcomeMode),
                $targetCol !== '' ? $targetCol : 'outcome',
                (int) $submitData["selectedPartitionSplit"],
                100 - (int) $submitData["selectedPartitionSplit"],
                $featCount,
                $pkgCount,
                $pkgCount === 1 ? '' : 's',
                $ppTxt,
                round((float) $sparsity, 1),
                $flagTxt
            ),
            'Queue #' . $queueID,
            $elapsedMs,
            $isQueuedNow ? 'simon.queue.submitted' : 'simon.queue.prepared',
            ['queueID' => (int) $queueID]
        );
    } elseif (!empty($queue_message)) {
        $reasons = [];
        foreach ($queue_message as $qm) {
            if (is_array($qm)) {
                $reasons[] = (string) ($qm['msg_info'] ?? 'warning') . (isset($qm['data']) && is_scalar($qm['data']) ? (': ' . $qm['data']) : '');
            }
        }
        $UserActivityLogger->log(
            (int) $user_id,
            'api-backend',
            'WARN',
            'SIMON dataset preparation reported warnings — ' . implode('; ', $reasons),
            $queueID > 0 ? ('Queue #' . $queueID) : 'SIMON Setup',
            $elapsedMs,
            'simon.queue.prepare_warn'
        );
    }

    $respPayload = [
        "success" => $success,
        "details" => [
            "queueID" => $queueID,
            "sparsity" => $sparsity,
            "dataset_queues" => $queuesGenerated,
            "message" => $queue_message,
        ],
        "message" => $message,
        "time_elapsed_secs" => $time_elapsed_secs,
        "initial_db_connect" => $initial_db_connect,
    ];
    if ($preFlightDiagnostics !== null) {
        $respPayload["diagnostics"] = $preFlightDiagnostics;
        $respPayload["details"]["diagnostics"] = $preFlightDiagnostics;
    }
    return $response->withJson($respPayload);
});

/**
 * Updates the status of dataset resamples and the associated dataset queue.
 *
 * This endpoint is responsible for updating the status of individual resamples within a dataset queue based on
 * user-submitted data. It processes a list of resamples, updating their active or inactive status accordingly.
 * Upon successful updates, it also modifies the status of the dataset queue to indicate it's ready for processing.
 * This functionality is crucial for managing which datasets are queued for analysis and ensuring that the analysis
 * pipeline operates on the correct set of data as specified by the user.
 *
 * @param Request $request The request object, containing 'submitData' with resample status updates and queue information.
 * @param Response $response The response object for sending back the number of updates performed.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response indicating the operation's success and the total number of resample status updates.
 */
$app->post('/backend/system/pandora/dataset-queue', function (Request $request, Response $response, array $args) {
    $success = true;
    $updateCount = 0;

    $DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    // 1 - Global Administrator / 2 - User / 3 - Organization Administrator / 4 - Organization User
    // $user_details["user"]["id"]
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();

    $submitData = array();
    if (isset($post['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($post['submitData'])), true);
    }

    $queueID = isset($submitData['queueID']) ? intval($submitData['queueID']) : 0;
    if ($queueID <= 0) {
        return $response->withJson(["success" => false, "message" => "Invalid queue ID."], 400);
    }

    $queueDetails = $DatasetQueue->isOwner($user_id, $queueID);
    if (!$queueDetails) {
        return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
    }

    // Storage ENOSPC circuit breaker guard before queuing training job
    $queueConfig = $this->get('Noodlehaus\Config');
    $estQueueBytes = 16 * 1024 * 1024;
    if (!empty($queueDetails['ufid']) && is_numeric($queueDetails['ufid'])) {
        $ufRow = $this->get('PANDORA\Users\UsersFiles')->getFileDetails((int) $queueDetails['ufid'], ["size"], true);
        if (is_array($ufRow) && isset($ufRow['size']) && is_numeric($ufRow['size'])) {
            $estQueueBytes = max($estQueueBytes, (int) $ufRow['size'] * 2);
        }
    }
    $queueCap = \PANDORA\System\StorageHealthService::checkWritableCapacity($queueConfig, $estQueueBytes, 'analysis');
    if (!$queueCap['allowed']) {
        return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($queueCap), 507);
    }

    $queueOptions = json_decode((string) ($queueDetails['selectedOptions'] ?? ''), true);
    if (!is_array($queueOptions)) {
        $queueOptions = [];
    }
    $isPermuteEnabled = !empty($queueOptions['permuteLabels'])
        && (($queueOptions['outcomeMode'] ?? 'classification') === 'classification')
        && intval($queueDetails['backwardSelection'] ?? 0) === 0;

    if (isset($submitData['resamples']) && is_array($submitData['resamples'])) {
        // 1. Activate or deactivate each resample
        foreach ($submitData['resamples'] as $resamples) {
            if (!isset($resamples['data']) || !is_array($resamples['data'])) {
                continue;
            }
            foreach ($resamples['data'] as $resample) {
                if (!is_array($resample) || !isset($resample['id'])) {
                    continue;
                }
                $updateCount += $DatasetResamples->updateStatus($resample, $queueID);
                if ($isPermuteEnabled) {
                    if (!empty($resample['isSelected']) && $resample['isSelected'] === true) {
                        $DatasetResamples->ensurePermutedTwin($queueID, intval($resample['id']), 2);
                    } else {
                        $DatasetResamples->updateTwinStatus($queueID, intval($resample['id']), 1);
                    }
                }
            }
        }
        // 2. Change status in Dataset Queue
        if ($updateCount > 0) {
            $stopFlagPath = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->get('Noodlehaus\Config'), 'locks') . '/stop_cron_analysis_' . (int) $queueID;
            if (file_exists($stopFlagPath)) {
                @unlink($stopFlagPath);
            }
            $pdo = $this->get('Medoo\Medoo')->pdo;
            \PANDORA\System\StudyDesignSchemaService::ensureSchema($pdo);
            // Set Queue as active for cron to pick it up with clean lease columns
            $activateStmt = $pdo->prepare(
                "UPDATE dataset_queue SET status = 1, claimed_by = NULL, lease_expires_at = NULL, updated = NOW() WHERE id = :id AND uid = :uid"
            );
            $activateStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
            $qName = isset($queueDetails['queueName']) ? (string) $queueDetails['queueName'] : ('Queue #' . $queueID);
            $this->get('PANDORA\System\UserActivityLogger')->log(
                (int) $user_id,
                'api-backend',
                'SUCCESS',
                sprintf('Queued SIMON Task #%d "%s" (%d dataset split%s activated for execution)', $queueID, $qName, $updateCount, $updateCount === 1 ? '' : 's'),
                'Queue #' . $queueID,
                null,
                'simon.queue.started',
                ['queueID' => $queueID]
            );
        }
    }

    return $response->withJson(["success" => $success, "message" => $updateCount]);
});

/**
 * Cancels a dataset queue by updating its processing status.
 *
 * This endpoint allows users to cancel the processing of a dataset queue by setting its status to cancelled
 * in the database. It reads the queue ID from the submitted data, verifies user permissions, and updates the
 * queue's status accordingly. This function is essential for managing the lifecycle of dataset processing, 
 * allowing users to halt processing if needed.
 *
 * @param Request $request The request object, containing 'submitData' with the queue ID to be cancelled.
 * @param Response $response The response object for confirming the cancellation action.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response indicating whether the cancellation was successful.
 */
$app->post('/backend/system/pandora/dataset-queue/cancel', function (Request $request, Response $response, array $args) {
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = array();

    if (isset($post['submitData'])) {
        $rawB64 = (string) base64_decode(urldecode((string) $post['submitData']));
        $decoded = json_decode($rawB64, true);
        if (!is_array($decoded)) {
            $decoded = json_decode(urldecode($rawB64), true);
        }
        if (is_array($decoded)) {
            $submitData = $decoded;
        }
    }

    $queueID = isset($submitData['queueID']) ? intval($submitData['queueID']) : 0;
    if ($queueID <= 0) {
        return $response->withJson(["success" => false, "message" => "Invalid queue ID."], 400);
    }

    $queueDetails = $DatasetQueue->isOwner($user_id, $queueID);
    if (!$queueDetails) {
        return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
    }

    $currentStatus = isset($queueDetails['status']) ? intval($queueDetails['status']) : -1;
    if (in_array($currentStatus, [5, 6], true)) {
        return $response->withJson(["success" => false, "message" => "Completed or failed tasks cannot be canceled."], 409);
    }

    $stopFlagPath = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->get('Noodlehaus\Config'), 'locks') . '/stop_cron_analysis_' . (int) $queueID;
    @touch($stopFlagPath);
    @chmod($stopFlagPath, 0660);

    $pdo = $this->get('Medoo\Medoo')->pdo;
    \PANDORA\System\StudyDesignSchemaService::ensureSchema($pdo);
    $cancelStmt = $pdo->prepare(
        "UPDATE dataset_queue
         SET status = 2, claimed_by = NULL, lease_expires_at = NULL, updated = NOW()
         WHERE id = :id AND uid = :uid AND status NOT IN (5, 6)"
    );
    $cancelStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
    if ($cancelStmt->rowCount() === 0) {
        $chkStmt = $pdo->prepare("SELECT status FROM dataset_queue WHERE id = :id AND uid = :uid LIMIT 1");
        $chkStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
        $latestStatus = $chkStmt->fetchColumn();
        if ($latestStatus === false || (int) $latestStatus !== 2) {
            if ($latestStatus !== false && in_array((int) $latestStatus, [5, 6], true) && file_exists($stopFlagPath)) {
                @unlink($stopFlagPath);
            }
            return $response->withJson(["success" => false, "message" => "Completed or failed tasks cannot be canceled."], 409);
        }
    }

    $qName = isset($queueDetails['queueName']) ? (string) $queueDetails['queueName'] : ('Queue #' . $queueID);
    $this->get('PANDORA\System\UserActivityLogger')->log(
        (int) $user_id,
        'api-backend',
        'WARN',
        sprintf('Canceled SIMON Task #%d "%s"', $queueID, $qName),
        'Queue #' . $queueID,
        null,
        'simon.queue.canceled',
        ['queueID' => $queueID]
    );

    return $response->withJson(["success" => true, "message" => "Task canceled."]);
});

/**
 * Cooperatively pauses a queued or running dataset queue task.
 *
 * Writes the stop flag file monitored by cron/main.R (runtime/locks/stop_cron_analysis_<id>),
 * revokes active worker lease ownership, and transitions active tasks (status 1, 3, 4, 8)
 * atomically to status 7 (user paused).
 */
$app->post('/backend/system/pandora/dataset-queue/pause', function (Request $request, Response $response, array $args) {
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = array();

    if (isset($post['submitData'])) {
        $rawB64 = (string) base64_decode(urldecode((string) $post['submitData']));
        $decoded = json_decode($rawB64, true);
        if (!is_array($decoded)) {
            $decoded = json_decode(urldecode($rawB64), true);
        }
        if (is_array($decoded)) {
            $submitData = $decoded;
        }
    }

    $queueID = isset($submitData['queueID']) ? intval($submitData['queueID']) : 0;
    if ($queueID <= 0) {
        return $response->withJson(["success" => false, "message" => "Invalid queue ID."], 400);
    }

    $queueDetails = $DatasetQueue->isOwner($user_id, $queueID);
    if (!$queueDetails) {
        return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
    }

    $stopFlagPath = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->get('Noodlehaus\Config'), 'locks') . '/stop_cron_analysis_' . (int) $queueID;
    $currentStatus = isset($queueDetails['status']) ? intval($queueDetails['status']) : -1;
    if ($currentStatus === 7) {
        @touch($stopFlagPath);
        @chmod($stopFlagPath, 0660);
        return $response->withJson(["success" => true, "message" => "Task is already paused."]);
    }

    if (!in_array($currentStatus, [1, 3, 4, 8], true)) {
        return $response->withJson(["success" => false, "message" => "Task cannot be paused in its current state."], 409);
    }

    @touch($stopFlagPath);
    @chmod($stopFlagPath, 0660);

    $pdo = $this->get('Medoo\Medoo')->pdo;
    \PANDORA\System\StudyDesignSchemaService::ensureSchema($pdo);
    $pauseStmt = $pdo->prepare(
        "UPDATE dataset_queue
         SET status = 7, claimed_by = NULL, lease_expires_at = NULL, updated = NOW()
         WHERE id = :id AND uid = :uid AND status IN (1, 3, 4, 8)"
    );
    $pauseStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
    if ($pauseStmt->rowCount() === 0) {
        $chkStmt = $pdo->prepare("SELECT status FROM dataset_queue WHERE id = :id AND uid = :uid LIMIT 1");
        $chkStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
        $latestStatus = $chkStmt->fetchColumn();
        if ($latestStatus === false || (int) $latestStatus !== 7) {
            if ($latestStatus !== false && in_array((int) $latestStatus, [5, 6], true) && file_exists($stopFlagPath)) {
                @unlink($stopFlagPath);
            }
            return $response->withJson(["success" => false, "message" => "Task cannot be paused in its current state."], 409);
        }
    }

    $qName = isset($queueDetails['queueName']) ? (string) $queueDetails['queueName'] : ('Queue #' . $queueID);
    $this->get('PANDORA\System\UserActivityLogger')->log(
        (int) $user_id,
        'api-backend',
        'WARN',
        sprintf('Paused SIMON Task #%d "%s" (cooperative stop signal dispatched)', $queueID, $qName),
        'Queue #' . $queueID,
        null,
        'simon.queue.paused',
        ['queueID' => $queueID]
    );

    return $response->withJson(["success" => true, "message" => "Task pause requested."]);
});

/**
 * Resumes a previously paused dataset queue task.
 *
 * Removes any pending stop flag file (runtime/locks/stop_cron_analysis_<id>) and atomically
 * transitions status from 7 (user paused) to 8 (user resumed) with cleared lease fields.
 */
$app->post('/backend/system/pandora/dataset-queue/resume', function (Request $request, Response $response, array $args) {
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = array();

    if (isset($post['submitData'])) {
        $rawB64 = (string) base64_decode(urldecode((string) $post['submitData']));
        $decoded = json_decode($rawB64, true);
        if (!is_array($decoded)) {
            $decoded = json_decode(urldecode($rawB64), true);
        }
        if (is_array($decoded)) {
            $submitData = $decoded;
        }
    }

    $queueID = isset($submitData['queueID']) ? intval($submitData['queueID']) : 0;
    if ($queueID <= 0) {
        return $response->withJson(["success" => false, "message" => "Invalid queue ID."], 400);
    }

    $queueDetails = $DatasetQueue->isOwner($user_id, $queueID);
    if (!$queueDetails) {
        return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
    }

    $config = $this->get('Noodlehaus\Config');
    $stopFlagPath = \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'locks') . '/stop_cron_analysis_' . (int) $queueID;

    $currentStatus = isset($queueDetails['status']) ? intval($queueDetails['status']) : -1;
    if ($currentStatus === 8) {
        if (file_exists($stopFlagPath)) {
            @unlink($stopFlagPath);
        }
        return $response->withJson(["success" => true, "message" => "Task resumed."]);
    }

    if ($currentStatus !== 7) {
        return $response->withJson(["success" => false, "message" => "Only paused tasks can be resumed."], 409);
    }

    if (file_exists($stopFlagPath)) {
        @unlink($stopFlagPath);
    }

    $pdo = $this->get('Medoo\Medoo')->pdo;
    \PANDORA\System\StudyDesignSchemaService::ensureSchema($pdo);
    $resumeStmt = $pdo->prepare(
        "UPDATE dataset_queue
         SET status = 8, claimed_by = NULL, lease_expires_at = NULL, updated = NOW()
         WHERE id = :id AND uid = :uid AND status = 7"
    );
    $resumeStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
    if ($resumeStmt->rowCount() === 0) {
        $chkStmt = $pdo->prepare("SELECT status FROM dataset_queue WHERE id = :id AND uid = :uid LIMIT 1");
        $chkStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);
        $latestStatus = $chkStmt->fetchColumn();
        if ($latestStatus === false || (int) $latestStatus !== 8) {
            return $response->withJson(["success" => false, "message" => "Only paused tasks can be resumed."], 409);
        }
    }

    $qName = isset($queueDetails['queueName']) ? (string) $queueDetails['queueName'] : ('Queue #' . $queueID);
    $this->get('PANDORA\System\UserActivityLogger')->log(
        (int) $user_id,
        'api-backend',
        'INFO',
        sprintf('Resumed SIMON Task #%d "%s"', $queueID, $qName),
        'Queue #' . $queueID,
        null,
        'simon.queue.resumed',
        ['queueID' => $queueID]
    );

    return $response->withJson(["success" => true, "message" => "Task resumed."]);
});

/**
 * Deletes dataset queue data and associated files from the database and filesystem.
 *
 * This endpoint facilitates the deletion of a dataset queue, including all related resamples, models, 
 * and files from both the database and the filesystem. It processes an array of queue IDs submitted by 
 * the user, iteratively removing associated resamples, models, performance metrics, and finally the queue itself.
 * The deletion extends to the filesystem, where files associated with the resamples and models are also removed.
 * This comprehensive cleanup helps maintain data integrity and frees up resources by removing no longer needed data.
 *
 * @param Request $request The request object, containing 'submitData' with one or more queue IDs to delete.
 * @param Response $response The response object for confirming the deletion action.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response indicating whether the deletion was successful.
 */
$app->post('/backend/system/pandora/dataset-queue/delete', function (Request $request, Response $response, array $args) {
    $success = false;

    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = array();

    $queueIDs = false;
    if (isset($post['submitData'])) {
        $rawB64 = (string) base64_decode(urldecode((string) $post['submitData']));
        $decoded = json_decode($rawB64, true);
        if (!is_array($decoded)) {
            $decoded = json_decode(urldecode($rawB64), true);
        }
        if (is_array($decoded) && isset($decoded['queueID'])) {
            $queueIDs = $decoded['queueID'];
        }
    }

    if ($queueIDs !== false) {
        if (!is_array($queueIDs)) {
            $queueIDs = [$queueIDs];
        }

        $validatedQueueIDs = [];
        foreach ($queueIDs as $rawQueueID) {
            $qid = intval($rawQueueID);
            if ($qid <= 0) {
                return $response->withJson(["success" => false, "message" => "Invalid queue ID."], 400);
            }
            if (!$DatasetQueue->isOwner($user_id, $qid)) {
                return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
            }
            $validatedQueueIDs[] = $qid;
        }

        $this->get('Monolog\Logger')->info("PANDORA '/backend/system/pandora/dataset-queue/delete' processing queueIDs:" . count($validatedQueueIDs));

        $pdo = $this->get('Medoo\Medoo')->pdo;
        \PANDORA\System\StudyDesignSchemaService::ensureSchema($pdo);
        $locksDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->get('Noodlehaus\Config'), 'locks');
        $fenceDeleteStmt = $pdo->prepare(
            "UPDATE dataset_queue
             SET status = 2, claimed_by = NULL, lease_expires_at = NULL, updated = NOW()
             WHERE id = :id AND uid = :uid"
        );

        foreach ($validatedQueueIDs as $queueID) {
            $this->get('Monolog\Logger')->info("PANDORA '/backend/system/pandora/dataset-queue/delete' processing queueID:" . $queueID);

            $stopFlagPath = $locksDir . '/stop_cron_analysis_' . (int) $queueID;
            @touch($stopFlagPath);
            @chmod($stopFlagPath, 0660);

            try {
                // Immediately revoke active worker lease before reading/deleting child artifacts
                $fenceDeleteStmt->execute([':id' => (int) $queueID, ':uid' => (int) $user_id]);

                $files = [];

                $DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
                $resamplesList = $DatasetResamples->getDatasetResamples($queueID, $user_id);
                $resamplesListIDs = is_array($resamplesList) ? array_column($resamplesList, 'resampleID') : [];

                if (is_array($resamplesList)) {
                    foreach ($resamplesList as $resample) {
                        if (!empty($resample['ufid'])) {
                            $files[] = (int) $resample['ufid'];
                        }
                        if (!empty($resample['ufid_train'])) {
                            $files[] = (int) $resample['ufid_train'];
                        }
                        if (!empty($resample['ufid_test'])) {
                            $files[] = (int) $resample['ufid_test'];
                        }
                    }
                }

                $Models = $this->get('PANDORA\Models\Models');

                if (count($resamplesListIDs) > 0) {
                    $modelsList = $Models->getDatasetResamplesModels($resamplesListIDs, $user_id);
                    $modelsListIDs = is_array($modelsList) ? array_column($modelsList, 'modelID') : [];
                } else {
                    $modelsList = [];
                    $modelsListIDs = [];
                }

                if (is_array($modelsList)) {
                    foreach ($modelsList as $model) {
                        if (!empty($model['ufid'])) {
                            $files[] = (int) $model['ufid'];
                        }
                    }
                }

                if (count($modelsListIDs) > 0) {
                    $ModelsPerformance = $this->get('PANDORA\Models\ModelsPerformance');
                    $ModelsPerformance->deleteByModelIDs($modelsListIDs);
                    $ModelsVariables = $this->get('PANDORA\Models\ModelsVariables');
                    $ModelsVariables->deleteByModelIDs($modelsListIDs);
                }

                if (count($resamplesListIDs) > 0) {
                    $Models->deleteByResampleIDs($resamplesListIDs);
                    $DatasetProportions = $this->get('PANDORA\Dataset\DatasetProportions');
                    $DatasetProportions->deleteByResampleIDs($resamplesListIDs);
                }

                $DatasetResamplesMappings = $this->get('PANDORA\Dataset\DatasetResamplesMappings');
                $DatasetResamplesMappings->deleteByQueueIDs($queueID);

                $DatasetResamples->deleteByQueueIDs($queueID);

                $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
                $DatasetQueue->deleteByQueueIDs($queueID);

                $sweepStmt = $pdo->prepare(
                    "SELECT id FROM users_files
                     WHERE uid = :uid
                       AND (file_path LIKE :analysis_prefix OR file_path LIKE :queue_upload_prefix)"
                );
                $sweepStmt->execute([
                    ':uid' => (int) $user_id,
                    ':analysis_prefix' => 'users/' . (int) $user_id . '/analysis/' . (int) $queueID . '/%',
                    ':queue_upload_prefix' => 'users/' . (int) $user_id . '/uploads/queue/' . (int) $queueID . '/%',
                ]);
                foreach ($sweepStmt->fetchAll(\PDO::FETCH_COLUMN) as $extraFid) {
                    $files[] = (int) $extraFid;
                }

                $cleanFiles = array_values(array_unique(array_filter($files)));
                if (count($cleanFiles) > 0) {
                    $FileSystem = $this->get('PANDORA\System\FileSystem');
                    $FileSystem->deleteFilesByIDs($cleanFiles);
                }
            } finally {
                if (file_exists($stopFlagPath)) {
                    @unlink($stopFlagPath);
                }
            }
        }

        $success = true;
        $this->get('PANDORA\System\UserActivityLogger')->log(
            (int) $user_id,
            'api-backend',
            'INFO',
            sprintf('Deleted SIMON Task%s #%s and associated trained model artifacts', count($validatedQueueIDs) === 1 ? '' : 's', implode(', #', $validatedQueueIDs)),
            count($validatedQueueIDs) === 1 ? ('Queue #' . $validatedQueueIDs[0]) : 'Queue Cleanup',
            null,
            'simon.queue.deleted'
        );
    }

    return $response->withJson(["success" => $success]);
});

/**
 * Attempts to delete a specific dataset resample from the system.
 *
 * This endpoint is designed to facilitate the deletion of a single dataset resample based on the resample ID 
 * provided by the user. The functionality aims to remove the specified resample's data from both the database 
 * and filesystem, ensuring that all traces of the resample are eradicated from the system. However, as the 
 * implementation details for the actual deletion process are not provided in the snippet, the success flag 
 * remains false by default.
 *
 * @param Request $request The request object, containing 'submitData' with the resample ID to delete.
 * @param Response $response The response object for confirming whether the deletion attempt was successful.
 * @param array $args Contains 'submitData', a base64-encoded JSON string specifying the resample ID to be deleted.
 * 
 * @return Response JSON response indicating the success status of the deletion attempt.
 */
$app->get('/backend/system/pandora/dataset-resample/delete/{submitData:.*}', function (Request $request, Response $response, array $args) {
    $success = false;

    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');

    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $post = $request->getParsedBody();
    $submitData = array();

    $submitData = false;
    if (isset($args['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
    }

    $resampleID = false;
    if ($submitData && isset($submitData['resampleID'])) {
        $resampleID = (int) $submitData['resampleID'];
    }
    if ($resampleID !== false) {
    }

    return $response->withJson(["success" => $success]);
});

/**
 * Compresses and generates download links for various system and application log files.
 *
 * This endpoint targets a set of predefined log file locations, including system logs, application logs, and server logs,
 * compressing each into a tar.gz archive. It then generates download URLs for these compressed files, allowing users 
 * to conveniently download the logs for troubleshooting or audit purposes. The operation iterates over a list of log file
 * paths, compresses each, and collects the resulting download URLs to be returned to the client if successful.
 *
 * @param Request $request The request object, potentially containing 'submitData' with specifications for log file generation.
 * @param Response $response The response object used to return the generated download links or an error message.
 * @param array $args Contains 'submitData', a base64-encoded JSON string that may specify additional parameters for log file generation.
 * 
 * @return Response JSON response indicating the success of the log file generation and compression, along with download links or an error message.
 */
$app->get('/backend/system/pandora/generate-log-file/{submitData:.*}', function (Request $request, Response $response, array $args) {
    $success = false;
    $message = false;

    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $UsersDetails = $this->get('PANDORA\Users\UsersDetails');
    $uDet = $UsersDetails->getUsersDetailsByUserId($user_id);
    $isGlobalAdmin = is_array($uDet) && (
        in_array(1, $uDet['account_roles'] ?? [], true) ||
        (int) ($uDet['account_type'] ?? 0) === 1
    );
    if (!$isGlobalAdmin) {
        return $response->withJson([
            "success" => false,
            "message" => "Administrator privileges required to export system log archives."
        ], 403);
    }

    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');
    $Config = $this->get('Noodlehaus\Config');
    $isDocker = !empty($this->get('settings')['is_docker']);

    $secretVal = (string) $Config->get('default.secret', '');
    $saltVal = (string) $Config->get('default.salt', '');
    $appKeyVal = (string) $Config->get('default.security.app_key', '');
    $redactText = static function (string $txt) use ($secretVal, $saltVal, $appKeyVal): string {
        foreach ([$secretVal, $saltVal, $appKeyVal] as $lit) {
            if (strlen($lit) >= 6) {
                $txt = str_replace($lit, '[REDACTED]', $txt);
            }
        }
        $txt = (string) preg_replace('#/(init|reset)/[^\s/?&"\']+#i', '/$1/[REDACTED]', $txt);
        $txt = (string) preg_replace('/(HTTP_X_TOKEN=)[^\s&"\']+/i', '$1[REDACTED]', $txt);
        $txt = (string) preg_replace('/\bpdr_live_[a-f0-9]{16,}\b/i', 'pdr_live_[REDACTED]', $txt);
        $txt = (string) preg_replace('/((?:Authorization|X-API-Key|X-Token)\s*:\s*(?:Bearer\s+)?)[^\s"\'\r\n]+/i', '$1[REDACTED]', $txt);
        return $txt;
    };

    $maxBytesPerFile = 10 * 1024 * 1024; // tail at most 10 MB per log file
    $bundleLogs = static function (array $paths, string $archiveName) use ($FileSystem, $Helpers, $Config, $user_id, $redactText, $maxBytesPerFile) {
        $stageDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($Config, 'extract/logexp_' . bin2hex(random_bytes(8)));
        $added = 0;
        try {
            foreach ($paths as $src) {
                if (!is_string($src) || $src === '' || is_link($src) || !is_file($src) || !is_readable($src)) {
                    continue;
                }
                $fh = @fopen($src, 'rb');
                if ($fh === false) {
                    continue;
                }
                $sz = @filesize($src);
                if (is_int($sz) && $sz > $maxBytesPerFile) {
                    fseek($fh, -$maxBytesPerFile, SEEK_END);
                    fgets($fh);
                }
                $content = (string) stream_get_contents($fh, $maxBytesPerFile);
                fclose($fh);
                $safeBase = \PANDORA\System\FileSystem::sanitizeDownloadFilename(basename($src), 'log_' . $added . '.log');
                @file_put_contents($stageDir . DIRECTORY_SEPARATOR . $safeBase, $redactText($content));
                @chmod($stageDir . DIRECTORY_SEPARATOR . $safeBase, 0600);
                $added++;
            }
            if ($added === 0) {
                return false;
            }
            return $FileSystem->compressFileOrDirectory($stageDir, $archiveName, $user_id);
        } finally {
            if (is_dir($stageDir)) {
                $Helpers->rrmdir($stageDir);
            }
        }
    };

    // Scope strictly to PANDORA's own log files (never sibling vhosts under /var/log/nginx/, SEC-01)
    $nginxFiles = [];
    $allowedHosts = [];
    foreach (['frontend', 'backend', 'analysis', 'plots'] as $svc) {
        $h = parse_url((string) $Config->get("default.$svc.server.url", ''), PHP_URL_HOST);
        if (is_string($h) && $h !== '') {
            $allowedHosts[] = strtolower($h);
        }
    }
    foreach (glob('/var/log/nginx/*.log') ?: [] as $nf) {
        $bn = strtolower(basename($nf));
        $matched = (strpos($bn, 'pandora') === 0);
        foreach ($allowedHosts as $ah) {
            if (strpos($bn, $ah) === 0) {
                $matched = true;
                break;
            }
        }
        if ($matched) {
            $nginxFiles[] = $nf;
        }
    }

    $pm2UserDir = $isDocker ? '/root/.pm2/logs' : '/home/login/.pm2/logs';
    $pm2Files = array_values(array_filter(glob($pm2UserDir . '/pandora-*.log') ?: [], 'is_file'));
    $backendLog = realpath(dirname(__DIR__) . '/../logs/pandora.log') ?: '';

    $bundles = [
        'pandora_cron_log.tar.gz' => ['/var/log/pandora-cron.log'],
        'pandora_backend_log.tar.gz' => $backendLog !== '' ? [$backendLog] : [],
        'pm2_server_logs.tar.gz' => $pm2Files,
        'nginx_pandora_logs.tar.gz' => $nginxFiles,
    ];
    if ($isDocker) {
        $bundles['supervisor_pandora_logs.tar.gz'] = [
            '/var/log/supervisor/supervisord.log',
            '/var/log/prepare_storage_log',
            '/var/log/mariadb_log',
            '/var/log/php_log',
            '/var/log/nginx_log',
            '/var/log/pm2_log',
            '/var/log/cron_log',
        ];
    }

    $downloadLinks = [];
    foreach ($bundles as $fileOutput => $fileList) {
        $download_url = $bundleLogs($fileList, $fileOutput);
        if ($download_url !== false) {
            $downloadLinks[] = ["filename" => $fileOutput, "download_url" => $download_url];
        }
    }

    if (count($downloadLinks) > 0) {
        $message = $downloadLinks;
        $success = true;
    }

    return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Computes dataset cohort-regime modeling advice, curated installed presets,
 * and per-package / cohort-level suitability warnings.
 */
$app->post('/backend/system/pandora/regime-advice', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $body = $request->getParsedBody();
    if (!is_array($body)) {
        $decoded = json_decode((string) $request->getBody(), true);
        $body = is_array($decoded) ? $decoded : [];
    }

    $fileId = isset($body['fileId']) && is_numeric($body['fileId']) ? (int) $body['fileId'] : 0;
    if ($fileId > 0) {
        /** @var \PANDORA\System\AdminService $AdminService */
        $AdminService = $this->get('PANDORA\System\AdminService');
        /** @var \PANDORA\Users\UsersFiles $UsersFiles */
        $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
        $isGlobalAdmin = $AdminService->isGlobalAdmin($user_id);
        if (!$isGlobalAdmin) {
            $fileMeta = $UsersFiles->getFileDetails($fileId, ["uid"]);
            if (!is_array($fileMeta) || !$UsersFiles->isOwner($user_id, $fileId)) {
                return $response->withJson(["success" => false, "message" => "Access denied for the requested file."], 403);
            }
        }
    }

    /** @var \PANDORA\Models\ModelsPackages $ModelsPackages */
    $ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
    $packages = $ModelsPackages->getPackages(1);
    if (!is_array($packages)) {
        $packages = [];
    }

    $advice = (new \PANDORA\Models\RegimeAdvisorService())->advise($body, $packages);

    return $response->withJson(["success" => true, "message" => $advice]);
});

/**
 * Cooperative cancellation tombstone endpoint for in-flight R plot/analysis requests.
 *
 * Executes entirely in php-fpm (<2 ms) even when all R Plumber workers are pegged,
 * writing caller-UID-scoped tombstone files under <RUNTIME_DIR>/locks/cancel/ that
 * R workers check cooperatively at safe points.
 */
$app->post('/backend/system/plots/cancel', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $body = $request->getParsedBody();
    if (!is_array($body) || empty($body)) {
        $decoded = json_decode((string) $request->getBody(), true);
        $body = is_array($decoded) ? $decoded : [];
    }

    $candidates = [];
    if (isset($body['requestId']) && is_string($body['requestId'])) {
        $candidates[] = $body['requestId'];
    }
    if (isset($body['requestIds']) && is_array($body['requestIds'])) {
        foreach ($body['requestIds'] as $item) {
            if (is_string($item)) {
                $candidates[] = $item;
            }
        }
    }

    $validIds = [];
    $seen = [];
    foreach ($candidates as $rawId) {
        if (preg_match('/\A[A-Za-z0-9_-]{16,64}\z/', $rawId) !== 1) {
            continue;
        }
        if (isset($seen[$rawId])) {
            continue;
        }
        $seen[$rawId] = true;
        $validIds[] = $rawId;
        if (count($validIds) >= 20) {
            break;
        }
    }

    if (empty($validIds)) {
        return $response->withHeader('Cache-Control', 'no-store')->withJson([
            "success" => true,
            "cancelled" => 0,
        ]);
    }

    try {
        $config = $this->get('Noodlehaus\Config');
        \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'locks');
        $cancelDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'locks/cancel');
    } catch (\Throwable $e) {
        return $response->withHeader('Cache-Control', 'no-store')->withJson([
            "success" => false,
            "cancelled" => 0,
        ], 500);
    }

    $stamp = sprintf("%.6f\n", microtime(true));
    $cancelled = 0;
    foreach ($validIds as $reqId) {
        $tombstonePath = $cancelDir . DIRECTORY_SEPARATOR . 'uid_' . $user_id . '_' . $reqId . '.cancel';
        if (@file_put_contents($tombstonePath, $stamp, LOCK_EX) !== false) {
            @chmod($tombstonePath, 0660);
            $cancelled++;
        }
    }

    return $response->withHeader('Cache-Control', 'no-store')->withJson([
        "success" => true,
        "cancelled" => $cancelled,
    ]);
});

/**
 * Immutable per-user binary plot asset streaming endpoint (Wave 3).
 *
 * Serves deterministic <RUNTIME_DIR>/plots_cache/uid_<uid>/<hash>.{png|svg} files
 * using zero-copy Nginx X-Accel-Redirect when PANDORA_ACCEL_PLOTS=1 is set, falling
 * back cleanly to streaming PHP body reads so standalone / non-Nginx setups also work.
 */
$app->get('/backend/system/plots/asset/{hash:[a-f0-9]{24,64}}.{ext:png|svg}', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $hash = strtolower((string) ($args['hash'] ?? ''));
    $ext = strtolower((string) ($args['ext'] ?? ''));
    if (preg_match('/\A[a-f0-9]{24,64}\z/', $hash) !== 1 || ($ext !== 'png' && $ext !== 'svg')) {
        return $response->withJson(["success" => false, "message" => "Invalid plot asset identifier."], 400);
    }

    $config = $this->get('Noodlehaus\Config');
    $plotsCacheRoot = \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'plots_cache');
    $uidSubdir = 'uid_' . $user_id;
    $relPath = $uidSubdir . '/' . $hash . '.' . $ext;
    $fullPath = $plotsCacheRoot . DIRECTORY_SEPARATOR . $uidSubdir . DIRECTORY_SEPARATOR . $hash . '.' . $ext;

    if (is_link($fullPath) || !is_file($fullPath) || !is_readable($fullPath)) {
        return $response->withHeader('Cache-Control', 'no-store')->withJson([
            "success" => false,
            "errorCode" => "ASSET_NOT_FOUND",
            "message" => "Cached plot asset not found or expired.",
        ], 404);
    }

    $realRoot = realpath($plotsCacheRoot);
    $realFile = realpath($fullPath);
    if ($realRoot === false || $realFile === false || strpos($realFile, rtrim($realRoot, DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR) !== 0) {
        return $response->withJson(["success" => false, "message" => "Forbidden."], 403);
    }

    $etag = '"' . $hash . '-' . $ext . '"';
    $ifNoneMatch = trim((string) $request->getHeaderLine('If-None-Match'));
    if ($ifNoneMatch !== '' && ($ifNoneMatch === $etag || $ifNoneMatch === ('W/' . $etag))) {
        return $response
            ->withStatus(304)
            ->withHeader('ETag', $etag)
            ->withHeader('Cache-Control', 'private, max-age=86400, immutable');
    }

    $contentType = ($ext === 'svg') ? 'image/svg+xml; charset=utf-8' : 'image/png';
    $resp = $response
        ->withHeader('Content-Type', $contentType)
        ->withHeader('Cache-Control', 'private, max-age=86400, immutable')
        ->withHeader('ETag', $etag)
        ->withHeader('X-Content-Type-Options', 'nosniff')
        ->withHeader('Vary', 'Origin, X-Token');

    if ($ext === 'svg') {
        $resp = $resp->withHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; img-src data:; sandbox");
    }

    $useAccel = !empty($_SERVER['PANDORA_ACCEL_PLOTS']) && (string) $_SERVER['PANDORA_ACCEL_PLOTS'] === '1';
    if ($useAccel) {
        return $resp->withHeader('X-Accel-Redirect', '/_internal_plots_cache/' . $relPath);
    }

    $fh = @fopen($realFile, 'rb');
    if ($fh === false) {
        return $response->withJson(["success" => false, "message" => "Unable to read cached plot asset."], 500);
    }
    $size = @filesize($realFile);
    if (is_int($size) && $size >= 0) {
        $resp = $resp->withHeader('Content-Length', (string) $size);
    }
    return $resp->withBody(new \Slim\Http\Stream($fh));
});
