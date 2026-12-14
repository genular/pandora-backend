<?php

use Slim\Http\Request;
use Slim\Http\Response;

$app->post('/backend/dataset/', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = false;

	$fileSystem = $this->get('PANDORA\System\FileSystem');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$post = $request->getParsedBody();
	if (isset($post['selectedDirectory'])) {
		$selectedDirectory = urldecode(base64_decode($post['selectedDirectory']));
	} else {
		$selectedDirectory = urldecode(base64_decode($post['selectedDirectory']));
	}

	return $response->withJson(["success" => $success, "data" => $user_id]);

});

$app->get('/backend/dataset/import/public/list/{submitData:.*}', function (Request $request, Response $response, array $args) {
	$success = false;
	$message = [];

	$fileSystem = $this->get('PANDORA\System\FileSystem');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$submitData = false;

	if (isset($args['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
	}

	$page = isset($submitData['page']) ? (int) $submitData['page'] : 1;
	$limit = isset($submitData['limit']) ? (int) $submitData['limit'] : 5;
	$sort_by = isset($submitData['sort_by']) ? $submitData['sort_by'] : 'id';
	$sort = isset($submitData['sort']) ? $submitData['sort'] : '+';

	// Text search string & optional modality category slug
	$custom = isset($submitData['custom']) ? (string) $submitData['custom'] : "";
	$category = isset($submitData['category']) ? (string) $submitData['category'] : "";

	if ($submitData && isset($submitData['page'])) {
		$PublicDatabases = $this->get('PANDORA\PublicDatabases\PublicDatabases');
		list($paginatedData, $countData) = $PublicDatabases->getList($user_id, $page, $limit, $sort_by, $sort, $custom, false, $category);

		// Build a fast slug -> datasetID lookup for paired Discovery / External Validation cohorts
		$slugToId = [];
		$manifestByHash = $PublicDatabases->getSeeder()->getManifestByHash();
		if (!empty($manifestByHash)) {
			$allIdRows = $this->get('Medoo\Medoo')->pdo->query("SELECT id, hash FROM public_databases WHERE uid IS NULL")->fetchAll(\PDO::FETCH_ASSOC) ?: [];
			foreach ($allIdRows as $ir) {
				$ih = strtolower(trim((string) ($ir['hash'] ?? '')));
				if (isset($manifestByHash[$ih]['slug'])) {
					$slugToId[(string) $manifestByHash[$ih]['slug']] = (int) $ir['id'];
				}
			}
		}

		// Safely convert CSV from example field to associative array (capped at 12 preview columns)
		foreach ($paginatedData as $paginatedDataKey => $paginatedDataValue) {
			$csv = array();
			if (isset($paginatedDataValue["example"]) && is_string($paginatedDataValue["example"]) && trim($paginatedDataValue["example"]) !== "") {
				$lines = preg_split('/\r\n|\r|\n/', trim($paginatedDataValue["example"]));
				if (is_array($lines) && count($lines) >= 2) {
					$header = str_getcsv((string) array_shift($lines), ",", '"', "");
					$header = array_slice(array_values($header), 0, 12);
					$colCount = count($header);
					if ($colCount > 0) {
						$seen = [];
						foreach ($header as $hi => $hv) {
							$cleanH = trim((string) $hv);
							if ($cleanH === '') {
								$cleanH = 'col_' . $hi;
							}
							if (isset($seen[$cleanH])) {
								$seen[$cleanH]++;
								$cleanH .= '_' . $seen[$cleanH];
							} else {
								$seen[$cleanH] = 1;
							}
							$header[$hi] = $cleanH;
						}
						foreach ($lines as $line) {
							if (trim((string) $line) === '') {
								continue;
							}
							$rowVals = str_getcsv((string) $line, ",", '"', "");
							$rowSlice = array_slice($rowVals, 0, $colCount);
							if (count($rowSlice) < $colCount) {
								$rowSlice = array_pad($rowSlice, $colCount, '');
							}
							$csv[] = array_combine($header, $rowSlice);
						}
					}
				}
			}
			$paginatedData[$paginatedDataKey]["example"] = $csv;
			if (!empty($paginatedDataValue['atlasMeta']['paired_cohort_slug'])) {
				$ps = (string) $paginatedDataValue['atlasMeta']['paired_cohort_slug'];
				$paginatedData[$paginatedDataKey]['atlasMeta']['paired_cohort_id'] = isset($slugToId[$ps]) ? $slugToId[$ps] : null;
			}
		}
		$message["itemsList"] = $paginatedData;
		$message["itemsTotal"] = $countData;
		$message["categoryCounts"] = $PublicDatabases->getCategoryCounts($user_id);
		$success = true;
	}

	return $response->withJson(["success" => $success, "message" => $message]);
});

$app->get('/backend/dataset/import/public/download/{datasetID:[0-9]+}', function (Request $request, Response $response, array $args) {
	$user_details = $request->getAttribute('user');
	$user_id = (int) ($user_details['user_id'] ?? 0);
	$datasetID = (int) $args['datasetID'];

	$PublicDatabases = $this->get('PANDORA\PublicDatabases\PublicDatabases');
	$Helpers = $this->get('PANDORA\Helpers\Helpers');
	$dataset = $PublicDatabases->getDatasetByID($datasetID, false);
	if (!is_array($dataset) || ($dataset['uid'] !== null && (int) $dataset['uid'] !== $user_id)) {
		return $response->withJson(['success' => false, 'message' => 'Dataset not found.'])->withStatus(404);
	}

	$csvPath = $PublicDatabases->downloadInternalDataset($datasetID);
	if ($csvPath === false || !is_file($csvPath)) {
		return $response->withJson(['success' => false, 'message' => 'Dataset archive unavailable.'])->withStatus(404);
	}

	$fh = @fopen($csvPath, 'rb');
	$parentDir = dirname($csvPath);
	$cleanupRequestStage = static function () use ($Helpers, $csvPath, $parentDir): void {
		$parentBase = basename($parentDir);
		if ((strpos($parentBase, 'req_') === 0 || strpos($parentBase, 'pandora_pub_') === 0) && is_dir($parentDir) && !is_link($parentDir)) {
			$Helpers->rrmdir($parentDir);
		} elseif (is_file($csvPath) || is_link($csvPath)) {
			@unlink($csvPath);
		}
	};

	if ($fh === false) {
		$cleanupRequestStage();
		return $response->withJson(['success' => false, 'message' => 'Could not read dataset file.'])->withStatus(500);
	}

	register_shutdown_function(function () use (&$fh, $cleanupRequestStage) {
		if (is_resource($fh)) {
			@fclose($fh);
		}
		$cleanupRequestStage();
	});

	$fileSize = @filesize($csvPath);
	$downloadName = $Helpers->sanitizeFileName((string) ($dataset['title'] ?? ('dataset_' . $datasetID))) . '.csv';
	$stream = new \Slim\Http\Stream($fh);
	$resp = $response
		->withHeader('Content-Type', 'text/csv; charset=utf-8')
		->withHeader('Content-Disposition', 'attachment; filename="' . str_replace('"', '', $downloadName) . '"')
		->withHeader('X-Content-Type-Options', 'nosniff')
		->withHeader('X-Accel-Buffering', 'no')
		->withStatus(200);
	if (is_int($fileSize) && $fileSize >= 0) {
		$resp = $resp->withHeader('Content-Length', (string) $fileSize);
	}
	return $resp->withBody($stream);
});

$app->get('/backend/dataset/import/public/import/{submitData:.*}', function (Request $request, Response $response, array $args) {
	$success = false;
	$message = [];

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$submitData = false;

	if (isset($args['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
	}

	$datasetIDs = isset($submitData['datasetIDs']) ? $submitData['datasetIDs'] : [];

	if ($datasetIDs && count($datasetIDs) > 0) {

		$Config = $this->get('Noodlehaus\Config');
		$estImportBytes = max(16 * 1024 * 1024, count($datasetIDs) * 16 * 1024 * 1024);
		$cap = \PANDORA\System\StorageHealthService::checkWritableCapacity($Config, $estImportBytes, 'import');
		if (!$cap['allowed']) {
			return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($cap), 507);
		}

		$PublicDatabases = $this->get('PANDORA\PublicDatabases\PublicDatabases');
		$Helpers = $this->get('PANDORA\Helpers\Helpers');
		$FileSystem = $this->get('PANDORA\System\FileSystem');
		$UsersFiles = $this->get('PANDORA\Users\UsersFiles');

		$Medoo = $this->get('Medoo\Medoo');
		$AdminService = $this->get('PANDORA\System\AdminService');
		$isGlobalAdmin = $AdminService->isGlobalAdmin((int) $user_id);

		foreach ($datasetIDs as $datasetIDsKey => $datasetID) {
			$cleanDatasetId = (int) $datasetID;
			$message[$datasetIDsKey] = [
				"datasetID" => $cleanDatasetId,
				"status" => true,
			];

			// Enforce public (uid IS NULL) or caller-owned visibility on public_databases (SEC-08)
			$pubStmt = $Medoo->pdo->prepare("SELECT id, uid FROM public_databases WHERE id = :id LIMIT 1");
			$pubStmt->execute([':id' => $cleanDatasetId]);
			$pubRow = $pubStmt->fetch(\PDO::FETCH_ASSOC);
			if (!is_array($pubRow) || (!$isGlobalAdmin && $pubRow['uid'] !== null && (int) $pubRow['uid'] !== (int) $user_id)) {
				$message[$datasetIDsKey]["status"] = false;
				$message[$datasetIDsKey]["error"] = "Access denied or dataset not found.";
				continue;
			}

			// Download file from the storage && Extract file from GZ format into isolated per-request directory
			$initial_path = $PublicDatabases->downloadInternalDataset($cleanDatasetId);

			if ($initial_path === false || !is_file($initial_path)) {
				$message[$datasetIDsKey]["status"] = false;
				$message[$datasetIDsKey]["error"] = "Dataset archive could not be extracted.";
				continue;
			}
			$initial_parent_dir = dirname($initial_path);
			$renamed_path = null;
			$gzipped_path = null;
			$details = null;

			try {
				$srcSz = max(0, (int) @filesize($initial_path));
				$itemCap = \PANDORA\System\StorageHealthService::checkWritableCapacity($Config, $srcSz * 3, 'import');
				if (!$itemCap['allowed']) {
					return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($itemCap), 507);
				}

				// Validate File Header and rename it to standardize column names!
				$details = $Helpers->validateCSVFileHeader($initial_path);
				if (!is_array($details) || empty($details['columns_total'])) {
					$message[$datasetIDsKey]["status"] = false;
					$message[$datasetIDsKey]["error"] = "CSV header validation failed.";
					continue;
				}

				$renamed_path = $Helpers->renamePathToHash($details);
				if ($renamed_path === false) {
					$message[$datasetIDsKey]["status"] = false;
					$message[$datasetIDsKey]["error"] = "Failed to stage dataset archive.";
					continue;
				}

				// Compress original file to GZ archive format
				$gzipped_path = $Helpers->compressPath($renamed_path);
				// Upload compressed file (and sibling column catalogs if present) to the Storage
				$remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads", false, $details);
				// Save reference to Database
				$file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);
				$message[$datasetIDsKey]["fileID"] = $file_id ? (int) $file_id : null;
				$message[$datasetIDsKey]["title"] = (string) ($details['filename'] ?? ('Dataset #' . $datasetID));
				$message[$datasetIDsKey]["rows"] = (int) ($details['rows_total'] ?? 0);
				$message[$datasetIDsKey]["columns"] = (int) ($details['columns_total'] ?? 0);
				if ($file_id) {
					$dispName = ($details['filename'] ?? ('Dataset #' . $datasetID)) . ($details['extension'] ?? '.csv');
					$dimTxt = (!empty($details['rows_total']) && !empty($details['columns_total']))
						? sprintf(' (%d samples x %d columns)', (int) $details['rows_total'], (int) $details['columns_total'])
						: '';
					$this->get('PANDORA\System\UserActivityLogger')->log(
						(int) $user_id,
						'api-backend',
						'SUCCESS',
						sprintf('Imported public dataset "%s" (#%d)%s into workspace', $dispName, (int) $file_id, $dimTxt),
						$dispName,
						null,
						'workspace.public_dataset.imported'
					);
				} else {
					$message[$datasetIDsKey]["status"] = false;
				}
			} catch (\Throwable $importErr) {
				$this->get('Monolog\Logger')->error("PANDORA '/backend/dataset/import/public/import' error: " . $importErr->getMessage());
				$message[$datasetIDsKey]["status"] = false;
				$message[$datasetIDsKey]["error"] = "Failed to import dataset.";
			} finally {
				$tmpCleanup = [$initial_path, $renamed_path, $gzipped_path];
				if (is_array($details)) {
					$tmpCleanup[] = $details['catalog_rds_local'] ?? null;
					$tmpCleanup[] = $details['catalog_tsv_local'] ?? null;
				}
				foreach ($tmpCleanup as $tmpFile) {
					if (is_string($tmpFile) && $tmpFile !== '' && (is_file($tmpFile) || is_link($tmpFile))) {
						@unlink($tmpFile);
					}
				}
				$parentBase = basename($initial_parent_dir);
				if ((strpos($parentBase, 'req_') === 0 || strpos($parentBase, 'pandora_pub_') === 0) && is_dir($initial_parent_dir) && !is_link($initial_parent_dir)) {
					$Helpers->rrmdir($initial_parent_dir);
				}
			}
		}
	}

	if (count($message) > 0) {
		$success = true;
	}

	return $response->withJson(["success" => $success, "message" => $message]);
});
