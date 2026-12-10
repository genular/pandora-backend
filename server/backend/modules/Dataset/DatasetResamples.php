<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-05-08 11:40:23
 */
namespace PANDORA\Dataset;

use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\System\FileSystem as FileSystem;
use \PANDORA\System\StudyDesignSchemaService;

class DatasetResamples {
	protected $table_name = "dataset_resamples";
	protected $database;
	protected $logger;
	protected $FileSystem;
	protected $Helpers;

	public function __construct(
		Medoo $database,
		Logger $logger,
		FileSystem $FileSystem,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->FileSystem = $FileSystem;
		$this->Helpers = $Helpers;
		// Log anything.
		$this->logger->addDebug("==> INFO: PANDORA\Dataset\DatasetResamples constructed");
	}

	/**
	 * [deleteByQueueIDs description]
	 * @param  [type] $queueIDs [description]
	 * @return [type]           [description]
	 */
	public function deleteByQueueIDs($queueIDs) {
		$data = $this->database->delete($this->table_name, [
			"AND" => [
				"dqid" => $queueIDs,
			],
		]);
		return ($data->rowCount());
	}

	/**
	 * [updateStatus description]
	 * @param  [type] $resample [description]
	 * @param  [type] $queueID  [description]
	 * @return [type]           [description]
	 */
	public function updateStatus($resample, $queueID = null) {

		if (!empty($resample['isSelected']) && $resample['isSelected'] === true) {
			// User selected
			$status = 2;
		} else {
			// User deselected
			$status = 1;
		}

		// 0 Created
		// 1 Deselected
		// 2 Selected
		// 3 R train/test partitions created
		// 4 R cron started processing
		// 5 Finished Success
		// 6 Finished Errors

		$where = [
			"id" => intval($resample['id']),
			"data_source[!]" => 3,
		];
		if ($queueID !== null && intval($queueID) > 0) {
			$where["dqid"] = intval($queueID);
		}

		$data = $this->database->update($this->table_name, [
			"status" => $status,
			"updated" => Medoo::raw("NOW()"),
		], [
			"AND" => $where,
		]);

		// Returns the number of rows affected by the last SQL statement
		return ($data->rowCount());
	}

	/**
	 * Extract and truncate a column descriptor's original display name (falling back to remapped).
	 *
	 * @param mixed $raw
	 */
	private function extractColumnDisplayName($raw, int $maxLength = 255): ?string {
		$value = null;
		if (is_string($raw)) {
			$value = trim($raw);
		} elseif (is_array($raw)) {
			if (isset($raw[0])) {
				return $this->extractColumnDisplayName($raw[0], $maxLength);
			}
			if (isset($raw['original']) && is_scalar($raw['original']) && trim((string) $raw['original']) !== '') {
				$value = trim((string) $raw['original']);
			} elseif (isset($raw['remapped']) && is_scalar($raw['remapped']) && trim((string) $raw['remapped']) !== '') {
				$value = trim((string) $raw['remapped']);
			}
		}
		if ($value === null || $value === '') {
			return null;
		}
		if (function_exists('mb_substr')) {
			return mb_substr($value, 0, $maxLength, 'UTF-8');
		}
		return substr($value, 0, $maxLength);
	}

	/**
	 * Truncate an optional scalar metadata string or return null if empty.
	 *
	 * @param mixed $raw
	 */
	private function truncateNullableString($raw, int $maxLength): ?string {
		if (!is_scalar($raw)) {
			return null;
		}
		$value = trim((string) $raw);
		if ($value === '') {
			return null;
		}
		if (function_exists('mb_substr')) {
			return mb_substr($value, 0, $maxLength, 'UTF-8');
		}
		return substr($value, 0, $maxLength);
	}

	/**
	 * [createResample description]
	 * @param  [type] $queueID  [description]
	 * @param  [type] $fileID   [description]
	 * @param  [type] $resample [description]
	 * @param  [type] $outcome  [description]
	 * @return [type]           [description]
	 */
	public function createResample($queueID, $fileID, $resample, $outcome, $submitData = []) {
		StudyDesignSchemaService::ensureForMedoo($this->database);

		$data_source = 1;
		if (isset($submitData["backwardSelection"])) {
			if ($submitData["backwardSelection"] === true) {
				$data_source = 0;
			}
		}
		// Timelimit in seconds
		$model_processing_time_limit = 300;
		if (isset($submitData["modelProcessingTimeLimit"])) {
			$submitData["modelProcessingTimeLimit"] = (int) $submitData["modelProcessingTimeLimit"];
			if ($submitData["modelProcessingTimeLimit"] >= 1) {
				// Convert minutes to seconds
				$model_processing_time_limit = round($submitData["modelProcessingTimeLimit"] * 60);
			}
		}

		$outcomeMode = $submitData["outcomeMode"] ?? "classification";
		if (isset($submitData["problemType"])) {
			$problemType = intval($submitData["problemType"]);
		} elseif ($outcomeMode === "regression") {
			$problemType = 2;
		} elseif ($outcomeMode === "survival") {
			$problemType = 4;
		} else {
			$problemType = 1;
		}

		$resampleOpts = [
			"outcome" => $outcome,
			"features" => $resample["listFeatures"],
			"subjects" => $resample["listSamples"],
			"modelProcessingTimeLimit" => $model_processing_time_limit,
			"outcomeMode" => $outcomeMode,
		];
		if (!empty($submitData["survivalTimeColumn"])) {
			$resampleOpts["survivalTimeColumn"] = $submitData["survivalTimeColumn"];
		}
		if (!empty($submitData["groupColumn"])) {
			$resampleOpts["groupColumn"] = $submitData["groupColumn"];
		}
		if (!empty($submitData["cvConfig"]) && is_array($submitData["cvConfig"])) {
			$resampleOpts["cvConfig"] = $submitData["cvConfig"];
		}
		if (!empty($submitData["batchColumn"])) {
			$resampleOpts["batchColumn"] = $submitData["batchColumn"];
		}
		$batchMethod = $this->truncateNullableString($submitData["batchAdjustMethod"] ?? null, 32);
		if ($batchMethod !== null) {
			$resampleOpts["batchAdjustMethod"] = $batchMethod;
		}
		if (!empty($submitData["residualizeCovariates"]) && is_array($submitData["residualizeCovariates"])) {
			$resampleOpts["residualizeCovariates"] = array_values($submitData["residualizeCovariates"]);
		}
		$rawTimeCol = $submitData["timeColumn"] ?? null;
		if (empty($rawTimeCol)) {
			$rawTimeSeries = $submitData["timeSeriesDate"] ?? ($submitData["time_series"] ?? null);
			if (is_array($rawTimeSeries) && isset($rawTimeSeries['remapped'])) {
				$rawTimeCol = $rawTimeSeries;
			} elseif (is_array($rawTimeSeries) && !empty($rawTimeSeries[0])) {
				$rawTimeCol = $rawTimeSeries[0];
			} elseif (is_string($rawTimeSeries) && trim($rawTimeSeries) !== '') {
				$rawTimeCol = trim($rawTimeSeries);
			}
		}
		if (!empty($rawTimeCol)) {
			$resampleOpts["timeColumn"] = $rawTimeCol;
		}

		$groupColumnName = $this->extractColumnDisplayName($submitData["groupColumn"] ?? null, 255);
		$batchColumnName = $this->extractColumnDisplayName($submitData["batchColumn"] ?? null, 255);
		$timeColumnName = $this->extractColumnDisplayName($rawTimeCol, 255);

		$this->database->insert($this->table_name, [
			"dqid" => $queueID,
			"ufid" => $fileID,
			"data_source" => $data_source, // 0 - shadow - RFE pending, 1 - normal, 2 - RFE original hidden, 3 - paired permuted-label null twin
			"parent_resample_id" => Medoo::raw("NULL"),
			"samples_total" => $resample["totalSamples"],
			"samples_training" => 0,
			"samples_testing" => 0,
			"features_total" => intval($resample["totalFeatures"]),
			"selectedOptions" => json_encode($resampleOpts),
			"datapoints" => intval($resample["totalDatapoints"]),
			"problemType" => $problemType,
			"group_column" => $groupColumnName !== null ? $groupColumnName : Medoo::raw("NULL"),
			"batch_column" => $batchColumnName !== null ? $batchColumnName : Medoo::raw("NULL"),
			"batch_method" => $batchMethod !== null ? $batchMethod : Medoo::raw("NULL"),
			"time_column" => $timeColumnName !== null ? $timeColumnName : Medoo::raw("NULL"),
			"status" => 0, // 0 - Created
			"servers_finished" => 0,
			"processing_time" => 0,
			"error" => Medoo::raw("NULL"),
			"created" => Medoo::raw("NOW()"),
			"updated" => Medoo::raw("NOW()"),
		]);

		$resampleID = $this->database->id();

		return ($resampleID);
	}

	/**
	 * Ensure a paired permuted-label null twin (data_source = 3) exists for a normal real resample.
	 */
	public function ensurePermutedTwin(int $queueID, int $parentResampleID, int $status = 2): int {
		if ($queueID <= 0 || $parentResampleID <= 0) {
			return 0;
		}
		StudyDesignSchemaService::ensureForMedoo($this->database);

		$parent = $this->database->query(
			"SELECT id, dqid, ufid, data_source, samples_total, features_total, selectedOptions, datapoints, problemType,
			        group_column, batch_column, batch_method, time_column
			 FROM dataset_resamples
			 WHERE id = :pid AND dqid = :dqid
			 LIMIT 1;",
			[":pid" => $parentResampleID, ":dqid" => $queueID]
		)->fetch(\PDO::FETCH_ASSOC);

		if (!$parent || intval($parent["data_source"]) !== 1) {
			return 0;
		}

		$existing = $this->database->query(
			"SELECT id FROM dataset_resamples
			 WHERE dqid = :dqid AND parent_resample_id = :pid AND data_source = 3
			 LIMIT 1;",
			[":dqid" => $queueID, ":pid" => $parentResampleID]
		)->fetch(\PDO::FETCH_ASSOC);

		if ($existing && !empty($existing["id"])) {
			$twinId = intval($existing["id"]);
			$this->database->update($this->table_name, [
				"status" => $status,
				"updated" => Medoo::raw("NOW()"),
			], [
				"AND" => [
					"id" => $twinId,
					"dqid" => $queueID,
				],
			]);
			return $twinId;
		}

		$parentOpts = json_decode((string) $parent["selectedOptions"], true);
		if (!is_array($parentOpts)) {
			$parentOpts = [];
		}
		$parentOpts["parentResampleID"] = $parentResampleID;
		$parentOpts["isPermutedNull"] = true;

		$problemType = !empty($parent["problemType"]) ? intval($parent["problemType"]) : 1;
		$groupColumnName = $this->truncateNullableString($parent["group_column"] ?? null, 255)
			?? $this->extractColumnDisplayName($parentOpts["groupColumn"] ?? null, 255);
		$batchColumnName = $this->truncateNullableString($parent["batch_column"] ?? null, 255)
			?? $this->extractColumnDisplayName($parentOpts["batchColumn"] ?? null, 255);
		$batchMethod = $this->truncateNullableString($parent["batch_method"] ?? null, 32)
			?? $this->truncateNullableString($parentOpts["batchAdjustMethod"] ?? null, 32);
		$timeColumnName = $this->truncateNullableString($parent["time_column"] ?? null, 255)
			?? $this->extractColumnDisplayName($parentOpts["timeColumn"] ?? null, 255);

		$this->database->insert($this->table_name, [
			"dqid" => $queueID,
			"ufid" => intval($parent["ufid"]),
			"ufid_train" => Medoo::raw("NULL"),
			"ufid_test" => Medoo::raw("NULL"),
			"data_source" => 3,
			"parent_resample_id" => $parentResampleID,
			"samples_total" => intval($parent["samples_total"]),
			"samples_training" => 0,
			"samples_testing" => 0,
			"features_total" => intval($parent["features_total"]),
			"selectedOptions" => json_encode($parentOpts),
			"datapoints" => intval($parent["datapoints"]),
			"problemType" => $problemType,
			"group_column" => $groupColumnName !== null ? $groupColumnName : Medoo::raw("NULL"),
			"batch_column" => $batchColumnName !== null ? $batchColumnName : Medoo::raw("NULL"),
			"batch_method" => $batchMethod !== null ? $batchMethod : Medoo::raw("NULL"),
			"time_column" => $timeColumnName !== null ? $timeColumnName : Medoo::raw("NULL"),
			"status" => $status,
			"servers_finished" => 0,
			"processing_time" => 0,
			"error" => Medoo::raw("NULL"),
			"created" => Medoo::raw("NOW()"),
			"updated" => Medoo::raw("NOW()"),
		]);

		return intval($this->database->id());
	}

	/**
	 * Update status of any paired data_source = 3 twin when parent resample is selected/deselected.
	 */
	public function updateTwinStatus(int $queueID, int $parentResampleID, int $status): int {
		if ($queueID <= 0 || $parentResampleID <= 0) {
			return 0;
		}
		$data = $this->database->update($this->table_name, [
			"status" => $status,
			"updated" => Medoo::raw("NOW()"),
		], [
			"AND" => [
				"dqid" => $queueID,
				"parent_resample_id" => $parentResampleID,
				"data_source" => 3,
			],
		]);
		return intval($data->rowCount());
	}

	/**
	 * [getDetailsByID description]
	 * @param  [type] $resampleID    [description]
	 * @param  [type] $user_id [description]
	 * @return [array]
	 */
	public function getDetailsByID($resampleID, $user_id) {
		// [><] == INNER JOIN
		$join = [
			"[><]dataset_queue" => ["dqid" => "id"],
		];
		$columns =
			[
			"dataset_resamples.id(resampleID) [Int]",
			"dataset_resamples.dqid(queueID) [Int]",
			"dataset_resamples.ufid(ufid) [Int]",
			"dataset_resamples.ufid_train(ufid_train) [Int]",
			"dataset_resamples.ufid_test(ufid_test) [Int]",
		];
		$conditions = [
			"dataset_resamples.id" => $resampleID,
			"dataset_queue.uid" => $user_id,
			"LIMIT" => 1,
		];

		$details = $this->database->get($this->table_name, $join, $columns, $conditions);

		return ($details);
	}

	/**
	 * Retrieve a list of re-samples that belong to certain Queue
	 * @param  [type] $queueID [description]
	 * @param  [type] $user_id [description]
	 * @return [type]          [description]
	 */
	public function getDatasetResamples($queueID, $user_id) {
		StudyDesignSchemaService::ensureForMedoo($this->database);

		$sql = " SELECT dataset_resamples.dqid             AS queueID,
				       dataset_resamples.id               AS resampleID,
				       dataset_resamples.ufid             AS ufid,
				       dataset_resamples.ufid_train       AS ufid_train,
				       dataset_resamples.ufid_test        AS ufid_test,
				       dataset_resamples.data_source      AS dataSource,
				       dataset_resamples.parent_resample_id AS parentResampleID,
				       dataset_resamples.problemType      AS problemType,
				       dataset_resamples.group_column     AS groupColumn,
				       dataset_resamples.batch_column     AS batchColumn,
				       dataset_resamples.batch_method     AS batchMethod,
				       dataset_resamples.time_column      AS timeColumn,
				       dataset_resamples.samples_total    AS samplesTotal,
				       dataset_resamples.samples_training AS samplesTraining,
				       dataset_resamples.samples_testing  AS samplesTesting,
				       dataset_resamples.features_total   AS featuresTotal,
				       dataset_resamples.selectedOptions  AS selectedOptions,
				       dataset_resamples.datapoints       AS datapoints,
				       dataset_resamples.status           AS status,
				       dataset_resamples.processing_time  AS processing_time,
				       dataset_resamples.error            AS error,
				       models.modelsTotal,
				       models.model_processing_time,
				       models.models_success,
				       models.models_failed,
				       models.models_running,
				       models.models_skipped
				FROM   dataset_resamples
				       INNER JOIN dataset_queue
				               ON dataset_resamples.dqid = dataset_queue.id
				       LEFT JOIN (SELECT models.drid          AS drid,
				                         SUM(CASE
				                               WHEN models.status IN (0, 1, 3) THEN 1
				                               ELSE 0
				                             END)             AS modelsTotal,
				                         Sum(CASE
				                               WHEN models.status IN (0, 1, 3) THEN processing_time
				                               ELSE 0
				                             END)             AS model_processing_time,
				                         SUM(CASE
				                               WHEN models.status = 1 THEN 1
				                               ELSE 0
				                             END)             AS models_success,
				                         SUM(CASE
				                               WHEN models.status = 0 THEN 1
				                               ELSE 0
				                             END)             AS models_failed,
				                         SUM(CASE
				                               WHEN models.status = 2 THEN 1
				                               ELSE 0
				                             END)             AS models_running,
				                         SUM(CASE
				                               WHEN models.status = 3 THEN 1
				                               ELSE 0
				                             END)             AS models_skipped
				                  FROM   models
				                  GROUP  BY models.drid) models
				              ON dataset_resamples.id = models.drid
				WHERE  dataset_queue.uid = :user_id
				       AND dataset_resamples.dqid = :queueID
				ORDER  BY models.modelsTotal DESC, dataset_resamples.data_source ASC, dataset_resamples.id ASC;";

		$details = $this->database->query($sql, [
			":user_id" => $user_id,
			":queueID" => $queueID,
		])->fetchAll(\PDO::FETCH_ASSOC);

		$details = $this->Helpers->castArrayValues($details);

		return ($details);

	}

	/**
	 * Retrieve a list of re-samples that belong to certain Queue
	 * @param  [type] $resampleID [description]
	 * @param  [type] $user_id    [description]
	 * @return [type]             [description]
	 */
	public function getResampleOptions($resampleID, $user_id) {

		$sql = "SELECT
                dataset_resamples.selectedOptions AS resampleOptions,
                dataset_queue.selectedOptions AS queueOptions
                FROM dataset_resamples
                INNER JOIN dataset_queue
                    ON dataset_resamples.dqid = dataset_queue.id
                    AND dataset_queue.uid = :user_id
                WHERE dataset_resamples.id = :resampleID;";

		$details = $this->database->query($sql, [
			":user_id" => $user_id,
			":resampleID" => $resampleID,
		])->fetch(\PDO::FETCH_ASSOC);

		$details["resampleOptions"] = json_decode($details["resampleOptions"], true);
		foreach ($details["resampleOptions"]["features"] as $key => $value) {
			$details["resampleOptions"]["features"][$key] = array("remapped" => $value);
		}
		$details["queueOptions"] = json_decode($details["queueOptions"], true);

		return ($details);
	}
}
