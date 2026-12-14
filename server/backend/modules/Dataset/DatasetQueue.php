<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2021-02-03 12:31:33
 */
namespace PANDORA\Dataset;

use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\Models\ModelsPackages as ModelsPackages;
use \PANDORA\Models\TelemetryService;
use \PANDORA\System\StudyDesignSchemaService;

class DatasetQueue {
	protected $table_name = "dataset_queue";
	protected $database;
	protected $logger;
	protected $Helpers;

	protected $ModelsPackages;

	public function __construct(
		Medoo $database,
		Logger $logger,
		ModelsPackages $ModelsPackages,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;

		$this->ModelsPackages = $ModelsPackages;
		$this->Helpers = $Helpers;
		// Log anything.
		$this->logger->addDebug("==> INFO: PANDORA\Dataset\DatasetQueue constructed");
	}
	/**
	 * Checks if file is owned by specific user
	 * @return boolean [description]
	 */
	public function isOwner($user_id, $queueID) {
		$queue = $this->getDetailsByID($queueID, $user_id);
		return $queue;
	}

	/**
	 * [deleteByQueueIDs description]
	 * @param  [type] $queueIDs [description]
	 * @return [type]           [description]
	 */
	public function deleteByQueueIDs($queueIDs) {
		$data = $this->database->delete($this->table_name, [
			"AND" => [
				"id" => $queueIDs,
			],
		]);
		return ($data->rowCount());
	}

	/**
	 * [updateTable description]
	 * @param  [type] $column      [description]
	 * @param  [type] $value       [description]
	 * @param  [type] $whereColumn [description]
	 * @param  [type] $whereValue  [description]
	 * @return [type]              [description]
	 */
	public function updateTable($column, $value, $whereColumn, $whereValue) {

		$data = $this->database->update($this->table_name, [
			$column => $value,
		], [
			$whereColumn => $whereValue,
		]);

		// Returns the number of rows affected by the last SQL statement
		return ($data->rowCount());
	}

	/**
	 * [setProcessingStatus description]
	 * @param [type] $dqID   [description]
	 * @param [type] $status [description]
	 */
	public function setProcessingStatus($dqID, $status) {
		$details = $this->database->update($this->table_name, [
			"status" => $status,
		], [
			"id" => $dqID,
		]);
		// Returns the number of rows affected by the last SQL statement
		return ($details->rowCount());
	}

	/**
	 * Get all Queue Entries where status = 1 eg. just created
	 * @return [type] [description]
	 */
	public function getProcessingEntries() {
		$columns = [
			"id [Int]",
			"uid [Int]",
			"packages [JSON]",
		];
		$conditions = [
			"status" => 1,
			"ORDER" => ["id" => "DESC"],
		];
		$details = $this->database->select($this->table_name, $columns, $conditions);

		return ($details);
	}

	/**
	 * [createQueue description]
	 * @param  [type] $user_id             [description]
	 * @param  [type] $submitData          [description]
	 * @param  [type] $allOtherSelections  [description]
	 * @param  [type] $allSelectedFeatures [description]
	 * @param  [type] $isImpute [description]
	 * @return [type]                      [description]
	 */
	public function createQueue($user_id, $submitData, $allOtherSelections, $allSelectedFeatures, $isImpute) {
		$queue_id = 0;
		$serverGroups = 2;

		$selectedPackages = $this->ModelsPackages->getPackages(1, $submitData["selectedPackages"]);

		$totalTime = 0;
		// Add some demo data
		foreach ($selectedPackages as $selectedPackagesKey => $selectedPackagesValue) {
			if (is_null($selectedPackages[$selectedPackagesKey]['time_per_million'])) {
				$time_per_m = rand(2, 2500);
				$totalTime += $time_per_m;
				$selectedPackages[$selectedPackagesKey]['time_per_million'] = $time_per_m;
			}
		}
		// Sort array from smallest to biggest exec time
		usort($selectedPackages, function ($item1, $item2) {
			return $item1['time_per_million'] <=> $item2['time_per_million'];
		});
		// Group selected algorithms in groups
		$packages = [];
		$processedPackages = [];
		$totalPackages = (count($selectedPackages) - 1);
		$counter = 0;
		do {
			$groupCounter = 0;
			for ($group = 0; $group < $serverGroups; $group++) {
				$tmpCounter = ($counter + $groupCounter);
				if ($tmpCounter > $totalPackages) {
					continue;
				}
				$index = $tmpCounter;
				if (isset($selectedPackages[$index])) {
					$rawPkg = $selectedPackages[$index];
					$packageID = is_array($rawPkg) ? (int) ($rawPkg["id"] ?? $rawPkg["packageID"] ?? 0) : (int) $rawPkg;
					if ($packageID > 0 && !isset($processedPackages[$packageID])) {
						$packages[] = array("packageID" => $packageID, "serverGroup" => $group);
						$processedPackages[$packageID] = true;
					}
				}
				$index = $totalPackages - $tmpCounter;
				if (isset($selectedPackages[$index])) {
					$rawPkg = $selectedPackages[$index];
					$packageID = is_array($rawPkg) ? (int) ($rawPkg["id"] ?? $rawPkg["packageID"] ?? 0) : (int) $rawPkg;
					if ($packageID > 0 && !isset($processedPackages[$packageID])) {
						$packages[] = array("packageID" => $packageID, "serverGroup" => $group);
						$processedPackages[$packageID] = true;
					}
				}
				$groupCounter++;
			}
			$counter = $counter + $serverGroups;
		} while ($counter < $totalPackages);

		StudyDesignSchemaService::ensureForMedoo($this->database);

		/** hash of selected files details */
		$outcomeMode = $submitData["outcomeMode"] ?? "classification";
		$survivalTimeColumn = $submitData["survivalTimeColumn"] ?? null;
		$groupColumn = $submitData["groupColumn"] ?? null;
		$timeSeriesDate = $submitData["timeSeriesDate"] ?? ($submitData["time_series"] ?? []);
		$batchColumn = $submitData["batchColumn"] ?? null;
		$batchAdjustMethod = isset($submitData["batchAdjustMethod"]) && is_scalar($submitData["batchAdjustMethod"]) && trim((string) $submitData["batchAdjustMethod"]) !== ''
			? trim((string) $submitData["batchAdjustMethod"])
			: "none";
		$residualizeCovariates = (isset($submitData["residualizeCovariates"]) && is_array($submitData["residualizeCovariates"]))
			? array_values($submitData["residualizeCovariates"])
			: [];
		$cvConfig = (isset($submitData["cvConfig"]) && is_array($submitData["cvConfig"]))
			? $submitData["cvConfig"]
			: null;
		$imbalanceSampling = $submitData["imbalanceSampling"] ?? "none";
		$permuteLabels = !empty($submitData["permuteLabels"]);

		// Persist modelProcessingTimeLimit in clamped minutes (1..120, default 5)
		$modelProcessingTimeLimit = 5;
		if (isset($submitData["modelProcessingTimeLimit"]) && is_numeric($submitData["modelProcessingTimeLimit"])) {
			$rawTimeLimit = (int) round((float) $submitData["modelProcessingTimeLimit"]);
			if ($rawTimeLimit >= 1) {
				$modelProcessingTimeLimit = max(1, min(120, $rawTimeLimit));
			}
		}

		// Preserve explicit filterFeatures boolean when provided by caller
		$hasExplicitFilterFeatures = false;
		$filterFeatures = null;
		if (array_key_exists("filterFeatures", $submitData) && $submitData["filterFeatures"] !== null) {
			if (is_bool($submitData["filterFeatures"])) {
				$hasExplicitFilterFeatures = true;
				$filterFeatures = $submitData["filterFeatures"];
			} else {
				$parsedFilterFeatures = filter_var($submitData["filterFeatures"], FILTER_VALIDATE_BOOLEAN, FILTER_NULL_ON_FAILURE);
				if ($parsedFilterFeatures !== null) {
					$hasExplicitFilterFeatures = true;
					$filterFeatures = $parsedFilterFeatures;
				}
			}
		}

		$selectedFilesHash = isset($submitData["selectedFilesHash"]) && is_scalar($submitData["selectedFilesHash"])
			? (string) $submitData["selectedFilesHash"]
			: implode(',', array_map('strval', (array) ($submitData["selectedFiles"] ?? [])));
		$displayFilename = isset($submitData["display_filename"]) && is_scalar($submitData["display_filename"]) && trim((string) $submitData["display_filename"]) !== ''
			? trim((string) $submitData["display_filename"])
			: ('dataset_' . (string) ($submitData["selectedFiles"][0] ?? '0'));

		$selectedOptionsPayload = [
			"features" => $submitData["selectedFeatures"] ?? [],
			"excludeFeatures" => $submitData["excludeFeatures"] ?? [],
			"outcome" => $submitData["selectedOutcome"] ?? [],
			"classes" => $submitData["selectedClasses"] ?? [],
			"formula" => $submitData["selectedFormula"] ?? [],
			"time_series" => $timeSeriesDate,
			"preProcess" => $submitData["selectedPreProcess"] ?? [],
			"partitionSplit" => $submitData["selectedPartitionSplit"] ?? 75,
			"outcomeMode" => $outcomeMode,
			"survivalTimeColumn" => $survivalTimeColumn,
			"groupColumn" => $groupColumn,
			"batchColumn" => $batchColumn,
			"batchAdjustMethod" => $batchAdjustMethod,
			"residualizeCovariates" => $residualizeCovariates,
			"cvConfig" => $cvConfig,
			"imbalanceSampling" => $imbalanceSampling,
			"permuteLabels" => $permuteLabels,
			"modelProcessingTimeLimit" => $modelProcessingTimeLimit,
		];
		if ($hasExplicitFilterFeatures) {
			$selectedOptionsPayload["filterFeatures"] = $filterFeatures;
		}

		$queueHashString = $user_id . $selectedFilesHash . json_encode($allSelectedFeatures) . json_encode($allOtherSelections) . json_encode($submitData["selectedPreProcess"] ?? []) . json_encode($submitData["selectedPartitionSplit"] ?? 75) . json_encode($submitData["selectedPackages"] ?? []) . json_encode($submitData["backwardSelection"] ?? false) . json_encode($submitData["extraction"] ?? false) . $outcomeMode . $imbalanceSampling . ($permuteLabels ? "1" : "0") . json_encode($groupColumn) . json_encode($survivalTimeColumn) . json_encode($timeSeriesDate) . json_encode($batchColumn) . $batchAdjustMethod . json_encode($residualizeCovariates) . json_encode($cvConfig) . (string) $modelProcessingTimeLimit . ($hasExplicitFilterFeatures ? ($filterFeatures ? "1" : "0") : "");
		// TODO: development override
		$queueHash = hash('sha256', $queueHashString . time());

		$existsCheck = $this->database->has($this->table_name, [
			"uniqueHash" => $queueHash,
		]);

		if ($existsCheck === false) {
			$this->database->insert($this->table_name, [
				"uid" => $user_id,
				"ufid" => $submitData["selectedFiles"][0],
				"name" => $displayFilename,
				"uniqueHash" => $queueHash,
				"selectedOptions" => json_encode($selectedOptionsPayload),
				"impute" => intval($isImpute),
				"extraction" => intval($submitData["extraction"]),
				"backwardSelection" => intval($submitData["backwardSelection"]),
				"sparsity" => 0,
				"packages" => json_encode($packages),
				"status" => 0,
				"processing_time" => 0,
				"servers_total" => $serverGroups,
				"created" => Medoo::raw("NOW()"),
				"created_ip_address" => Medoo::raw("NULL"),
				"updated" => Medoo::raw("NOW()"),
				"updated_ip_address" => Medoo::raw("NULL"),
			]);

			$queue_id = $this->database->id();
		}

		return ($queue_id);
	}

	/**
	 * [getDatasetQueueCount description]
	 * @param  [type] $column  [description]
	 * @param  [type] $value   [description]
	 * @param  array  $filters [description]
	 * @return [type]          [description]
	 */
	public function getDatasetQueueCount($column, $value, $filters = []) {
		$columns = "*";
		$conditions = [
			$column => $value,
		];
		$count = $this->database->count($this->table_name, $columns, array_merge($conditions, $filters));

		return ($count);
	}

	/**
	 * [getDetailsByID description]
	 * @param  [type] $pqid    [description]
	 * @param  [type] $user_id [description]
	 * @return [type]          [description]
	 */
	public function getDetailsByID($pqid, $user_id) {
		StudyDesignSchemaService::ensureForMedoo($this->database);

		$sql = "SELECT
	                dataset_queue.id    AS id,
	                dataset_queue.ufid   AS ufid,
	                dataset_queue.name   AS queueName,
	                dataset_queue.created   AS created,
	                dataset_queue.updated   AS updated,
	                dataset_queue.selectedOptions   AS selectedOptions,
	                dataset_queue.packages   AS packages,
	                dataset_queue.impute   AS impute,
	                dataset_queue.processing_time    AS queueProcessingTime,
	                dataset_queue.progress_json      AS progress_json,
	                dataset_queue.status AS status,
	                dataset_queue.extraction AS queueExtraction,
	                dataset_queue.backwardSelection AS backwardSelection,
	                dataset_queue.sparsity AS sparsity,
	                users.username  AS username,
	                COUNT(DISTINCT dataset_resamples.id) AS resamplesTotal,
	                SUM(CASE WHEN models.status IN (0, 1, 3) THEN 1 ELSE 0 END) AS modelsTotal,
	                SUM(CASE WHEN models.status = 1 THEN 1 ELSE 0 END) AS modelsSuccess,
	                SUM(CASE WHEN models.status = 0 THEN 1 ELSE 0 END) AS modelsFailed,
	                SUM(CASE WHEN models.status = 2 THEN 1 ELSE 0 END) AS modelsRunning,
	                SUM(CASE WHEN models.status = 3 THEN 1 ELSE 0 END) AS modelsSkipped

	            FROM dataset_queue

	            LEFT JOIN users
	                ON dataset_queue.uid = users.id
	            LEFT JOIN dataset_resamples
	                ON dataset_queue.id = dataset_resamples.dqid
	            LEFT JOIN models
	                ON dataset_resamples.id = models.drid

	            WHERE dataset_queue.uid = :user_id AND  dataset_queue.id = :pqid";

		$sql = $sql . " GROUP BY dataset_queue.id LIMIT 1;";

		$details = $this->database->query($sql, [
			":user_id" => $user_id,
			":pqid" => $pqid,
		])->fetch(\PDO::FETCH_ASSOC);

		return ($details);

	}

	/**
	 * [getDatasetQueueList description]
	 * @param  [type] $user_id [description]
	 * @param  [type] $page    [description]
	 * @param  [type] $limit   [description]
	 * @param  [type] $sort    [description]
	 * @param  array  $filters [description]
	 * @return [type]          [description]
	 */
	public function getDatasetQueueList($user_id, $page, $limit, $sort, $filters = []) {
		StudyDesignSchemaService::ensureForMedoo($this->database);

		$page = max(1, (int) $page);
		$limit = max(1, min(200, (int) $limit));
		$start_limit = (($page - 1) * $limit);
		$end_limit = $limit;

		$sql = "SELECT
				    dataset_queue.id    AS queueID,
				    dataset_queue.created   AS created,
				    dataset_queue.updated   AS updated,
				    dataset_queue.processing_time    AS queueProcessingTime,
				    dataset_queue.progress_json      AS progress_json,
				    dataset_queue.status AS status,
				    dataset_queue.extraction AS queueExtraction,
				    dataset_queue.sparsity AS sparsity,
				    dataset_queue.packages AS packages,
				    dataset_queue.ufid AS ufid,
				    dataset_queue.name AS queueName,
				    users.username  AS username,
				    COUNT(DISTINCT(dataset_resamples.id)) AS resamplesTotal,
				    SUM(CASE WHEN models.status IN (0, 1, 3) THEN 1 ELSE 0 END) AS modelsTotal,
				    SUM(CASE WHEN models.status = 1 THEN 1 ELSE 0 END) AS modelsSuccess,
				    SUM(CASE WHEN models.status = 0 THEN 1 ELSE 0 END) AS modelsFailed,
				    SUM(CASE WHEN models.status = 2 THEN 1 ELSE 0 END) AS modelsRunning,
				    SUM(CASE WHEN models.status = 3 THEN 1 ELSE 0 END) AS modelsSkipped

				FROM dataset_queue

				INNER JOIN users
				    ON dataset_queue.uid = users.id

				LEFT JOIN dataset_resamples
				    ON dataset_queue.id = dataset_resamples.dqid
				    ## User deselected - 1
				    AND dataset_resamples.status != 1 AND dataset_resamples.data_source != 2

				LEFT JOIN models
				    ON dataset_resamples.id = models.drid

	            WHERE dataset_queue.uid = :user_id";

		if ($sort === "+") {
			$sort = "ASC";
		} else {
			$sort = "DESC";
		}

		if (count($filters) > 0) {
			foreach ($filters as $filtersKey => $filtersValue) {
				if (!is_array($filtersValue)) {
					$filtersValue = [$filtersValue];
				}
				$filtersValue = join(',', array_map('intval', $filtersValue));
				$sql = $sql . " AND " . $filtersKey . " IN (" . $filtersValue . ")";

			}
		}

		$sql = $sql . " GROUP BY queueID ORDER BY queueID " . $sort . " LIMIT :start_limit, :end_limit;";

		$details = $this->database->query($sql, [
			":user_id" => $user_id,
			":start_limit" => $start_limit,
			":end_limit" => $end_limit,
		])->fetchAll(\PDO::FETCH_ASSOC);

		$details = $this->Helpers->castArrayValues($details);

		if (is_array($details)) {
			$hasActiveQueue = false;
			foreach ($details as $row) {
				if (in_array((int) ($row['status'] ?? 0), [1, 3, 4, 8], true)) {
					$hasActiveQueue = true;
					break;
				}
			}
			$serverQueueMap = $hasActiveQueue ? TelemetryService::buildServerQueueMap($this->database->pdo) : [];
			foreach ($details as $idx => $row) {
				$details[$idx]['progressSummary'] = TelemetryService::summarizeProgressJson($row['progress_json'] ?? null);
				$qid = isset($row['queueID']) ? (int) $row['queueID'] : 0;
				$qStatus = isset($row['status']) ? (int) $row['status'] : 0;
				$details[$idx]['serverQueue'] = (in_array($qStatus, [1, 3, 4, 8], true) && $qid > 0)
					? ($serverQueueMap[$qid] ?? null)
					: null;
			}
		}

		return ($details);
	}

}
