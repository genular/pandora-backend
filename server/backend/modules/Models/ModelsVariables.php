<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-04-15 15:02:51
 */
namespace PANDORA\Models;

use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;

class ModelsVariables {
	protected $table_name = "models_variables";
	protected $database;
	protected $logger;
	protected $Helpers;

	public function __construct(
		Medoo $database,
		Logger $logger,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Helpers = $Helpers;
		// Log anything.
		$this->logger->addDebug("==> INFO: PANDORA\Models\ModelsVariables constructed");
	}

	/**
	 * [deleteByModelIDs description]
	 * @param  [int] $modelIDs [description]
	 * @return [int]           [description]
	 */
	public function deleteByModelIDs($modelIDs) {
		$data = $this->database->delete($this->table_name, [
			"AND" => [
				"mid" => $modelIDs,
			],
		]);
		return ($data->rowCount());
	}

	/**
	 * Build SQL WHERE clause for outcome-class variable importance filtering.
	 * - Overall ([0] or []): prefers unified drm_id = 0 rows; falls back to drm_id > 0 only for legacy models without drm_id = 0.
	 * - Specific class IDs ([>0]): returns matching class rows, and falls back to drm_id = 0 for models that only emit model-wide importance.
	 */
	protected function buildOutcomeWhereClause(string $mids, $selectedOutcomeOptionsIDs = []): string {
		if (!is_array($selectedOutcomeOptionsIDs)) {
			$selectedOutcomeOptionsIDs = ($selectedOutcomeOptionsIDs !== null && $selectedOutcomeOptionsIDs !== '')
				? [$selectedOutcomeOptionsIDs]
				: [];
		}
		$cleanIDs = array_values(array_unique(array_map('intval', $selectedOutcomeOptionsIDs)));
		$nonZeroIDs = array_values(array_filter($cleanIDs, function ($v) {
			return $v > 0;
		}));

		if (count($nonZeroIDs) > 0) {
			$outcomeClassIds = join(',', $nonZeroIDs);
			return " AND (models_variables.drm_id IN (" . $outcomeClassIds . ") OR (models_variables.drm_id = 0 AND NOT EXISTS (SELECT 1 FROM models_variables mv2 WHERE mv2.mid = models_variables.mid AND mv2.drm_id > 0)))";
		}

		// Overall requested ([0] or []): return drm_id = 0 for any model that has it; only fall back to drm_id > 0 for legacy models missing drm_id = 0
		return " AND (models_variables.drm_id = 0 OR NOT EXISTS (SELECT 1 FROM models_variables mv0 WHERE mv0.mid = models_variables.mid AND mv0.drm_id = 0))";
	}

	/**
	 * [countTotalVariables description]
	 * @param  [array] $modelsID [description]
	 * @param  [array] $selectedOutcomeOptionsIDs [description]
	 * @return [int]           [description]
	 */
	public function countTotalVariables($modelsID, $selectedOutcomeOptionsIDs = []) {
		if (!is_array($modelsID) || count($modelsID) === 0) {
			return 0;
		}
		$mids = join(',', array_map('intval', $modelsID));

		$sql = "SELECT COUNT(id) AS total
				FROM   models_variables
				WHERE  models_variables.mid IN (" . $mids . ")"
				. $this->buildOutcomeWhereClause($mids, $selectedOutcomeOptionsIDs);

		$details = $this->database->query($sql)->fetch(\PDO::FETCH_ASSOC);
		return ((int) $details["total"]);
	}

	/**
	 * [getVariableImportance description]
	 * @param  [type] $modelsID   [description]
	 * @param  [type] $page       [description]
	 * @param  [type] $page_size  [description]
	 * @param  [type] $sort       [description]
	 * @param  [type] $sort_by    [description]
	 * @return [type]             [description]
	 */
	public function getVariableImportance($modelsID, $page, $page_size, $sort, $sort_by, $selectedOutcomeOptionsIDs = []) {
		if (!is_array($modelsID) || count($modelsID) === 0) {
			return [];
		}

		$page = max(1, (int) $page);
		$page_size = max(1, (int) $page_size);
		$start_limit = (($page - 1) * $page_size);
		$end_limit = $page_size;

		$mids = join(',', array_map('intval', $modelsID));

		$allowedSortColumns = [
			"id",
			"model_id",
			"model_internal_id",
			"feature_name",
			"drm_id",
			"class_original",
			"class_remapped",
			"score_perc",
			"score_no",
			"rank",
		];
		if (!in_array($sort_by, $allowedSortColumns, true)) {
			$sort_by = "feature_name";
		}

	    // Start building the SQL query
		$sql = "SELECT models_variables.id                     AS id,
		               models.id                                AS model_id,
		               models_packages.internal_id             AS model_internal_id,
		               models_variables.feature_name           AS feature_name,
		               models_variables.drm_id           		AS drm_id,
		               COALESCE(dataset_resamples_mappings.class_original, 'Overall') AS class_original,
		               COALESCE(dataset_resamples_mappings.class_remapped, 'overall') AS class_remapped,
		               ROUND(AVG(models_variables.score_perc), 2) AS score_perc,
		               ROUND(AVG(models_variables.score_no), 6)   AS score_no,
		               ROUND(AVG(models_variables.rank), 2)       AS rank
		        FROM   models_variables
		        LEFT JOIN models ON models_variables.mid = models.id
		        LEFT JOIN models_packages ON models.mpid = models_packages.id
		        LEFT JOIN dataset_resamples_mappings ON models_variables.drm_id = dataset_resamples_mappings.id
		        WHERE  models_variables.mid IN (" . $mids . ")"
		        . $this->buildOutcomeWhereClause($mids, $selectedOutcomeOptionsIDs);

		if ($sort === true) {
			$sort = "ASC";
		} else {
			$sort = "DESC";
		}

		$sql = $sql . " GROUP BY models_variables.id, models.id ORDER BY " . $sort_by . " " . $sort . " LIMIT :start_limit, :end_limit;";

		$details = $this->database->query($sql, [
			":start_limit" => $start_limit,
			":end_limit" => $end_limit,
		])->fetchAll(\PDO::FETCH_ASSOC);

		$details = $this->Helpers->castArrayValues($details);

		return ($details);
	}

}
