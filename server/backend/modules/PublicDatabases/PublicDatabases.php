<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-03-08 16:27:54
 */
namespace PANDORA\PublicDatabases;

use Noodlehaus\Config as Config;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Cache as Cache;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\System\FileSystem as FileSystem;

class PublicDatabases {
	protected $table_name = "public_databases";
	protected $database;
	protected $logger;
	protected $Helpers;

	protected $FileSystem;

	protected $Config;
	protected $Cache;
	protected $temp_download_dir = "/tmp/downloads";
	/** @var DefaultDatasetsSeeder|null */
	protected $seeder = null;

	public function __construct(
		Medoo $database,
		Logger $logger,

		Config $Config,
		Cache $Cache,
		Helpers $Helpers,
		FileSystem $FileSystem
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Config = $Config;
		$this->Cache = $Cache;
		$this->Helpers = $Helpers;
		$this->FileSystem = $FileSystem;

		$this->logger->addDebug("==> INFO: PANDORA\PublicDatabases\PublicDatabases constructed");
	}

	/**
	 * Lazy accessor for the bundled default datasets seeder.
	 */
	public function getSeeder(): DefaultDatasetsSeeder {
		if ($this->seeder === null) {
			$this->seeder = new DefaultDatasetsSeeder($this->database, $this->logger, $this->Config);
		}
		return $this->seeder;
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
		$count = $this->database->count($this->table_name, $columns, $conditions);

		return ($count);
	}

	/**
	 * [getDatasetByID description]
	 * @param  [type]  $datasetID [description]
	 * @param  boolean $cache   [description]
	 * @return [type]           [description]
	 */
	public function getDatasetByID($datasetID, $cache = true) {

		$cache_key = $this->table_name . "_getFileByID_" . md5($datasetID);
		$details = $this->Cache->getArray($cache_key);

		if ($cache === false || $details === false) {
			$columns = "*";
			$conditions = [
				'id' => $datasetID,
			];
			$details = $this->database->get($this->table_name, $columns, $conditions);
			$this->Cache->setArray($cache_key, $details);
		}

		return ($details);
	}
	/**
	 * Downloads and extracts a public dataset archive to a temporary CSV file.
	 * Auto-heals missing local storage archives from bundled resources/default_datasets/
	 * and falls back to direct extraction when running against remote storage (e.g. S3)
	 * where the bundled seed archive has not been mirrored yet.
	 *
	 * @param  int|string   $datasetID
	 * @return string|false Absolute path to extracted CSV file, or false on failure.
	 */
	public function downloadInternalDataset($datasetID) {
		$datasetDetails = $this->getDatasetByID($datasetID, false);
		if (!is_array($datasetDetails) || empty($datasetDetails['hash'])) {
			return false;
		}
		$hash = strtolower(trim((string) $datasetDetails['hash']));
		if (!preg_match('/^[a-f0-9]{32}$/', $hash)) {
			return false;
		}

		$seeder = $this->getSeeder();
		$seeder->ensureStorageArchive($hash);

		$sanitizedBase = $this->Helpers->sanitizeFileName((string) ($datasetDetails['title'] ?? ('dataset_' . $datasetID)));
		if ($sanitizedBase === '' || $sanitizedBase === null) {
			$sanitizedBase = 'dataset_' . (int) $datasetID;
		}
		$targetFileName = $sanitizedBase . ".csv";

		$datasetPathRemote = "/datasets/" . $hash . ".csv.tar.gz";
		$datasetPathLocal = $this->FileSystem->downloadFile($datasetPathRemote, $targetFileName, false);
		if ($datasetPathLocal !== false && is_file($datasetPathLocal)) {
			return $datasetPathLocal;
		}

		// Fallback for remote storage (e.g. S3) without uploaded default seed archives
		$bundledArchive = $seeder->resolveBundledArchivePath($hash);
		if ($bundledArchive === null) {
			return false;
		}
		$extractDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->Config, 'extract/req_' . getmypid() . '_' . bin2hex(random_bytes(8)));
		$tarBin = $this->FileSystem->getTarBinary() ?: '/usr/bin/tar';
		$ext = \PANDORA\Helpers\Helpers::safeExtractTar($tarBin, $bundledArchive, $extractDir);
		if (!$ext['ok'] || count($ext['files']) === 0) {
			if (is_dir($extractDir)) {
				$this->Helpers->rrmdir($extractDir);
			}
			return false;
		}
		$extractedCsv = '';
		foreach ($ext['files'] as $f) {
			if (basename($f) === $hash . '.csv') {
				$extractedCsv = $f;
				break;
			}
		}
		if ($extractedCsv === '') {
			foreach ($ext['files'] as $f) {
				if (strtolower(pathinfo($f, PATHINFO_EXTENSION)) === 'csv') {
					$extractedCsv = $f;
					break;
				}
			}
		}
		if ($extractedCsv === '' || is_link($extractedCsv) || !is_file($extractedCsv)) {
			$this->Helpers->rrmdir($extractDir);
			return false;
		}
		$destCsv = $extractDir . '/' . \PANDORA\System\FileSystem::sanitizeDownloadFilename(basename($targetFileName), 'dataset.csv');
		if ($extractedCsv !== $destCsv && !@rename($extractedCsv, $destCsv)) {
			@copy($extractedCsv, $destCsv);
			@unlink($extractedCsv);
		}
		@chmod($destCsv, 0640);
		return (!is_link($destCsv) && is_file($destCsv)) ? $destCsv : false;
	}

	/**
	 * Builds a safe SQL predicate matching curated atlas modality / workflow categories.
	 */
	protected function getCategorySqlClause(string $category): string {
		$colExpr = "LOWER(CONCAT_WS(' ', COALESCE(public_databases.title, ''), COALESCE(public_databases.format, ''), COALESCE(public_databases.description, '')))";
		switch (strtolower(trim($category))) {
			case 'vaccinology':
				return "($colExpr LIKE '%cmi-pb%' OR $colExpr LIKE '%vaccin%' OR $colExpr LIKE '%tdap%' OR $colExpr LIKE '%typhoid%' OR $colExpr LIKE '%influenza%' OR $colExpr LIKE '%laiv%')";
			case 'cytof_flow':
				return "($colExpr LIKE '%cytof%' OR $colExpr LIKE '%mass cytometry%' OR $colExpr LIKE '%flow cytometry%' OR $colExpr LIKE '%facs%' OR $colExpr LIKE '%cyclists%')";
			case 'proteomics':
				return "($colExpr LIKE '%proteom%' OR $colExpr LIKE '%olink%' OR $colExpr LIKE '%lc-ms/ms%' OR $colExpr LIKE '%rppa%' OR $colExpr LIKE '%cytokine%' OR $colExpr LIKE '%luminex%' OR $colExpr LIKE '%serology%')";
			case 'transcriptomics':
				return "($colExpr LIKE '%transcriptom%' OR $colExpr LIKE '%rna-seq%' OR $colExpr LIKE '%scrna%' OR $colExpr LIKE '%single-cell rna%' OR $colExpr LIKE '%btm%')";
			case 'metabolomics_microbiome':
				return "($colExpr LIKE '%metabolom%' OR $colExpr LIKE '%metagenom%' OR $colExpr LIKE '%microbiome%' OR $colExpr LIKE '%lc-hrms%' OR $colExpr LIKE '%pareto%')";
			case 'epigenetics_survival':
				return "($colExpr LIKE '%methylation%' OR $colExpr LIKE '%epigenet%' OR $colExpr LIKE '%survival%' OR $colExpr LIKE '%coxnet%' OR $colExpr LIKE '%imvigor210%')";
			case 'multi_omics':
				return "($colExpr LIKE '%multi-omics%' OR $colExpr LIKE '%integrated%' OR $colExpr LIKE '%flu fighters%')";
			case 'external_validation':
				return "($colExpr LIKE '%external validation%' OR $colExpr LIKE '%external test%' OR $colExpr LIKE '%discovery cohort%' OR $colExpr LIKE '%uk discovery%' OR $colExpr LIKE '%2020-21 discovery%' OR $colExpr LIKE '%2020–21 discovery%')";
			case 'tutorials':
				return "($colExpr LIKE '%official gitbook tutorial%' OR $colExpr LIKE '%official simon demo%')";
			default:
				return '';
		}
	}

	/**
	 * Computes live visible row counts across modality filter categories for a user.
	 */
	public function getCategoryCounts($user_id): array {
		$keys = [
			'all',
			'vaccinology',
			'cytof_flow',
			'proteomics',
			'transcriptomics',
			'metabolomics_microbiome',
			'epigenetics_survival',
			'multi_omics',
			'external_validation',
			'tutorials',
		];
		$baseWhere = "(public_databases.uid = :user_id OR public_databases.uid IS NULL)
			AND public_databases.rows > 5
			AND public_databases.columns > 5
			AND public_databases.format IS NOT NULL";

		$parts = [];
		foreach ($keys as $k) {
			if ($k === 'all') {
				$parts[] = "COUNT(*) AS `cat_all`";
			} else {
				$clause = $this->getCategorySqlClause($k);
				$parts[] = "SUM(CASE WHEN $clause THEN 1 ELSE 0 END) AS `cat_$k`";
			}
		}
		$sql = "SELECT " . implode(", ", $parts) . " FROM " . $this->table_name . " WHERE $baseWhere";
		$stmt = $this->database->pdo->prepare($sql);
		$stmt->bindValue(':user_id', (int) $user_id, \PDO::PARAM_INT);
		$stmt->execute();
		$row = $stmt->fetch(\PDO::FETCH_ASSOC) ?: [];

		$out = [];
		foreach ($keys as $k) {
			$out[$k] = (int) ($row['cat_' . $k] ?? 0);
		}
		return $out;
	}

	/**
	 * Retrieve all public datasets visible to a user matching optional search tokens & category.
	 *
	 * @param  int     $user_id
	 * @param  int     $page
	 * @param  int     $limit
	 * @param  string  $sort_by
	 * @param  string  $sort
	 * @param  string  $custom
	 * @param  boolean $sql_calc_found_rows
	 * @param  string  $category
	 * @return array|int
	 */
	public function getList($user_id, $page, $limit, $sort_by, $sort, $custom, $sql_calc_found_rows = false, $category = "") {
		if ($sql_calc_found_rows === false) {
			$this->getSeeder()->ensureSeededOnceIfEmpty();
		}

		$sort_by_options = ['id', 'title', 'rows', 'columns', 'sparsity', 'updated'];
		if (!in_array($sort_by, $sort_by_options, true)) {
			$sort_by = "id";
		}
		$page = max(1, (int) $page);
		$limit = (int) $limit;
		if ($limit < 1 || $limit > 100) {
			$limit = 50;
		}
		$start_limit = ($page - 1) * $limit;
		$sortDir = ($sort === "-") ? "DESC" : "ASC";

		$whereParts = [
			"(" . $this->table_name . ".uid = :user_id OR " . $this->table_name . ".uid IS NULL)",
			$this->table_name . ".rows > 5",
			$this->table_name . ".columns > 5",
			$this->table_name . ".format IS NOT NULL",
		];

		$categoryClause = $this->getCategorySqlClause((string) $category);
		if ($categoryClause !== '') {
			$whereParts[] = $categoryClause;
		}

		$stringBinds = [];
		$trimmedCustom = trim((string) $custom);
		if ($trimmedCustom !== "") {
			$rawTokens = preg_split('/\s+/', $trimmedCustom);
			$tokens = array_slice(array_values(array_filter($rawTokens, function ($t) {
				return $t !== '';
			})), 0, 10);
			foreach ($tokens as $idx => $tok) {
				$param = ':tok_' . $idx;
				$escaped = str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $tok);
				$stringBinds[$param] = '%' . $escaped . '%';
				$whereParts[] = "(public_databases.title LIKE $param ESCAPE '\\\\'
					OR public_databases.description LIKE $param ESCAPE '\\\\'
					OR public_databases.format LIKE $param ESCAPE '\\\\'
					OR public_databases.source LIKE $param ESCAPE '\\\\'
					OR public_databases.`references` LIKE $param ESCAPE '\\\\')";
			}
		}

		$whereSql = implode(" AND ", $whereParts);
		$pdo = $this->database->pdo;

		if ($sql_calc_found_rows === true) {
			$sql = "SELECT COUNT(id) AS total FROM " . $this->table_name . " WHERE $whereSql";
			$stmt = $pdo->prepare($sql);
			$stmt->bindValue(':user_id', (int) $user_id, \PDO::PARAM_INT);
			foreach ($stringBinds as $k => $v) {
				$stmt->bindValue($k, $v, \PDO::PARAM_STR);
			}
			$stmt->execute();
			return (int) $stmt->fetchColumn();
		}

		$sql = "SELECT
			" . $this->table_name . ".id AS datasetID,
			" . $this->table_name . ".title,
			" . $this->table_name . ".description,
			" . $this->table_name . ".format,
			" . $this->table_name . ".source,
			" . $this->table_name . ".`references`,
			" . $this->table_name . ".example,
			" . $this->table_name . ".`rows`,
			" . $this->table_name . ".`columns`,
			" . $this->table_name . ".hash,
			CONCAT('/backend/dataset/import/public/download/', " . $this->table_name . ".id) AS downloadLink,
			" . $this->table_name . ".sparsity,
			" . $this->table_name . ".updated
			FROM " . $this->table_name . "
			WHERE $whereSql
			ORDER BY " . $this->table_name . ".`" . $sort_by . "` " . $sortDir . "
			LIMIT " . (int) $start_limit . ", " . (int) $limit;

		$stmt = $pdo->prepare($sql);
		$stmt->bindValue(':user_id', (int) $user_id, \PDO::PARAM_INT);
		foreach ($stringBinds as $k => $v) {
			$stmt->bindValue($k, $v, \PDO::PARAM_STR);
		}
		$stmt->execute();
		$details = $stmt->fetchAll(\PDO::FETCH_ASSOC) ?: [];

		$manifestByHash = $this->getSeeder()->getManifestByHash();
		foreach ($details as &$row) {
			$row['datasetID'] = (int) $row['datasetID'];
			$row['rows'] = (int) $row['rows'];
			$row['columns'] = (int) $row['columns'];
			$row['sparsity'] = $row['sparsity'] !== null ? round((float) $row['sparsity'], 2) : 0.0;
			$h = strtolower(trim((string) ($row['hash'] ?? '')));
			if (isset($manifestByHash[$h])) {
				$m = $manifestByHash[$h];
				$row['atlasMeta'] = [
					'slug' => $m['slug'] ?? '',
					'category' => $m['category'] ?? '',
					'technique' => $m['technique'] ?? '',
					'ml_tasks' => $m['ml_tasks'] ?? [],
					'recommended_targets' => $m['recommended_targets'] ?? [],
					'recommended_transforms' => $m['recommended_transforms'] ?? [],
					'group_column' => $m['group_column'] ?? null,
					'paired_cohort_slug' => $m['paired_cohort_slug'] ?? null,
					'paired_cohort_label' => $m['paired_cohort_label'] ?? null,
					'doi' => $m['doi'] ?? null,
					'license' => $m['license'] ?? null,
				];
			} else {
				$row['atlasMeta'] = null;
			}
		}
		unset($row);

		$totalResults = $this->getList($user_id, $page, $limit, $sort_by, $sort, $custom, true, $category);
		return array($details, $totalResults);
	}
}
