<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-04-18 13:08:04
 */
namespace PANDORA\Users;

use Noodlehaus\Config as Config;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Cache as Cache;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\System\FileSystem as FileSystem;
use \PDO as PDO;



class UsersFiles {

	protected $database;
	protected $logger;

	protected $table_name = "users_files";

	protected $Config;
	protected $Cache;
	protected $Helpers;

	public function __construct(
		Medoo $database,
		Logger $logger,

		Config $Config,
		Cache $Cache,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Config = $Config;
		$this->Cache = $Cache;
		$this->Helpers = $Helpers;

		$this->logger->addDebug("==> INFO: PANDORA\Users\UsersFiles constructed");
	}
	/**
	 * Checks if file is owned by specific user
	 * @return boolean [description]
	 */
	public function isOwner($user_id, $file_id) {
		$file = $this->getFileDetails($file_id, ["uid"]);

		return (intval($user_id) === intval($file["uid"]));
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
	 * [getDisplayFilename description]
	 * @param  [type] $filename [description]
	 * @return [type]           [description]
	 */
	public function getDisplayFilename($filename, $extension) {

		$display_filename = "";

		if ($this->Helpers->startsWith($filename, 'genSysFile_queue')) {
			$display_filename = "resample_data";
		} else if ($this->Helpers->endsWith($filename, 'training_partition')) {
			$display_filename = "training_partition";
		} else if ($this->Helpers->endsWith($filename, 'testing_partition')) {
			$display_filename = "testing_partition";
		} else if ($this->Helpers->startsWith($filename, 'modelID')) {
			// TODO: This is temporary
			if ($extension == ".csv") {
				$extension = ".RData";
			}
			$display_filename = str_replace("modelID", "model", $filename);
		} else {
			$display_filename = $filename;
		}
		if ($extension) {
			$display_filename = $display_filename . $extension;
		}
		return ($display_filename . ".tar.gz");
	}


	/**
	 * Insert remote file reference into local database
	 *
	 * @param string $user_id Database ID of the current user
	 * @param array $details file-info array
	 * @param string $remote_path
	 */
	public function insertFileToDatabase($user_id, $details, $remote_path) {
	    $this->logger->addInfo("==> INFO: START insertFileToDatabase for user_id: " . $user_id);

	    // Adjust filename for system files if necessary
	    if ($details['item_type'] === 2 && strpos($details['filename'], "genSysFile_queue_") === 0) {
	        $details['filename'] = str_replace("genSysFile_queue_", "", $details['filename']);
	        $this->logger->addInfo("==> INFO: System file detected, adjusted display filename to: " . $details['filename']);
	    }

	    // Prepare JSON for 'details' and handle any encoding errors
	    $details_json = json_encode($this->Helpers->utf8ize($details['details']));
	    if ($details_json === false) {
	        $this->logger->addError("==> ERROR: JSON encoding failed for 'details' with error: " . json_last_error_msg());
	        return false;
	    }

	    // Extract optional profiled dimensions and sidecar column catalog path
	    $rowsTotal = null;
	    if (isset($details['rows_total']) && is_numeric($details['rows_total'])) {
	        $rowsTotal = (int) $details['rows_total'];
	    } elseif (isset($details['details']['rows_total']) && is_numeric($details['details']['rows_total'])) {
	        $rowsTotal = (int) $details['details']['rows_total'];
	    }

	    $columnsTotal = null;
	    if (isset($details['columns_total']) && is_numeric($details['columns_total'])) {
	        $columnsTotal = (int) $details['columns_total'];
	    } elseif (isset($details['details']['columns_total']) && is_numeric($details['details']['columns_total'])) {
	        $columnsTotal = (int) $details['details']['columns_total'];
	    }

	    $catalogPath = null;
	    if (isset($details['catalog_path']) && is_string($details['catalog_path']) && trim($details['catalog_path']) !== '') {
	        $catalogPath = trim($details['catalog_path']);
	    } elseif (isset($details['details']['catalog_path']) && is_string($details['details']['catalog_path']) && trim($details['details']['catalog_path']) !== '') {
	        $catalogPath = trim($details['details']['catalog_path']);
	    }

	    // Prepare the data to be inserted and log the information
	    $insert_data = [
	        "uid" => $user_id,
	        "ufsid" => 1,
	        "item_type" => $details['item_type'],
	        "file_path" => $remote_path,
	        "filename" => md5($details['basename']),
	        "display_filename" => $details['filename'],
	        "size" => $details['filesize'],
	        "extension" => $details['extension'],
	        "mime_type" => $details['mime_type'],
	        "rows_total" => $rowsTotal,
	        "columns_total" => $columnsTotal,
	        "catalog_path" => $catalogPath,
	        "details" => $details_json,
	        "file_hash" => $details['file_hash'],
	        "created" => Medoo::raw("NOW()"),
	        "updated" => Medoo::raw("NOW()"),
	    ];
	    $this->logger->addDebug("==> INFO: insert_data prepared for file: " . ($insert_data['display_filename'] ?? ''));

	    // Define SQL for insertion with parameter placeholders
	    $sql = "
	        INSERT INTO `{$this->table_name}`
	        (`uid`, `ufsid`, `item_type`, `file_path`, `filename`, `display_filename`, `size`, `extension`, `mime_type`, `rows_total`, `columns_total`, `catalog_path`, `details`, `file_hash`, `created`, `updated`) 
	        VALUES (:uid, :ufsid, :item_type, :file_path, :filename, :display_filename, :size, :extension, :mime_type, :rows_total, :columns_total, :catalog_path, :details, :file_hash, NOW(), NOW())
	    ";

	    // Initialize variable to hold the insert ID before acquiring lock
	    $insert_id = false;
	    $safeUid = max(0, (int) $user_id);

	    // Per-user mutex lock for sequential execution stored in private runtime directory (SEC-13)
	    $lockPath = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->Config, 'locks') . '/db_insert_u' . $safeUid . '.lock';
	    $file = @fopen($lockPath, 'c');
	    if ($file) {
	        @chmod($lockPath, 0660);
	    }
	    if ($file && flock($file, LOCK_EX)) {
	        $this->database->pdo->beginTransaction(); // Start transaction
	        $stmt = $this->database->pdo->prepare($sql);

	        // Bind parameters
	        $stmt->bindParam(':uid', $user_id, PDO::PARAM_INT);
	        $stmt->bindParam(':ufsid', $insert_data['ufsid'], PDO::PARAM_INT);
	        $stmt->bindParam(':item_type', $insert_data['item_type'], PDO::PARAM_INT);
	        $stmt->bindParam(':file_path', $insert_data['file_path'], PDO::PARAM_STR);
	        $stmt->bindParam(':filename', $insert_data['filename'], PDO::PARAM_STR);
	        $stmt->bindParam(':display_filename', $insert_data['display_filename'], PDO::PARAM_STR);
	        if ($insert_data['size'] === null) {
	            $stmt->bindValue(':size', null, PDO::PARAM_NULL);
	        } else {
	            $stmt->bindValue(':size', (int) $insert_data['size'], PDO::PARAM_INT);
	        }
	        $stmt->bindParam(':extension', $insert_data['extension'], PDO::PARAM_STR);
	        $stmt->bindParam(':mime_type', $insert_data['mime_type'], PDO::PARAM_STR);
	        if ($insert_data['rows_total'] === null) {
	            $stmt->bindValue(':rows_total', null, PDO::PARAM_NULL);
	        } else {
	            $stmt->bindValue(':rows_total', (int) $insert_data['rows_total'], PDO::PARAM_INT);
	        }
	        if ($insert_data['columns_total'] === null) {
	            $stmt->bindValue(':columns_total', null, PDO::PARAM_NULL);
	        } else {
	            $stmt->bindValue(':columns_total', (int) $insert_data['columns_total'], PDO::PARAM_INT);
	        }
	        if ($insert_data['catalog_path'] === null) {
	            $stmt->bindValue(':catalog_path', null, PDO::PARAM_NULL);
	        } else {
	            $stmt->bindValue(':catalog_path', (string) $insert_data['catalog_path'], PDO::PARAM_STR);
	        }
	        $stmt->bindParam(':details', $insert_data['details'], PDO::PARAM_STR);
	        if ($insert_data['file_hash'] === null) {
	            $stmt->bindValue(':file_hash', null, PDO::PARAM_NULL);
	        } else {
	            $stmt->bindValue(':file_hash', (string) $insert_data['file_hash'], PDO::PARAM_STR);
	        }

	        try {
	            // Attempt to execute and commit the transaction
	            $stmt->execute();
	            $insert_id = $this->database->pdo->lastInsertId();

	            if ($insert_id) {
	                $this->database->pdo->commit(); // Commit transaction
	                $this->logger->addInfo("==> INFO: Database insertion successful. Insert ID: " . $insert_id);
	            } else {
	                $last_error = $this->database->error();
	                $this->logger->addError("==> ERROR: No insert ID returned. Last SQL error: " . json_encode($last_error));
	                if ($this->database->pdo->inTransaction()) {
	                    $this->database->pdo->rollBack(); // Rollback transaction
	                }
	            }
	        } catch (\PDOException $pdoException) {
	            // Check for duplicate key error and log it specifically
	            if ($pdoException->getCode() === '23000') { // SQLSTATE code for integrity constraint violation
	                $this->logger->addError("==> ERROR: Duplicate entry detected. " . $pdoException->getMessage());
	            } else {
	                $this->logger->addError("==> PDOException encountered during insertion: " . $pdoException->getMessage());
	            }
	            if ($this->database->pdo->inTransaction()) {
	                $this->database->pdo->rollBack(); // Rollback transaction
	            }
	        } catch (\Exception $e) {
	            $this->logger->addError("==> General Exception encountered during insertion: " . $e->getMessage());
	            if ($this->database->pdo->inTransaction()) {
	                $this->database->pdo->rollBack(); // Rollback transaction
	            }
	        } catch (\Throwable $t) {
	            $this->logger->addError("==> Throwable caught during insertion: " . $t->getMessage());
	            if ($this->database->pdo->inTransaction()) {
	                $this->database->pdo->rollBack(); // Rollback transaction
	            }
	        } finally {
	            $this->logger->addDebug("==> INFO: Finally block reached; releasing lock.");
	            
	            // Release file lock and close handle
	            if (isset($file) && is_resource($file)) {
	                flock($file, LOCK_UN);
	                fclose($file);
	            }
	        }
	    } else {
	        $this->logger->addError("==> ERROR: Failed to acquire file lock for sequential execution.");
	    }

	    // Log any additional database errors if present
	    $log = $this->database->error();
	    $this->logger->addDebug("==> INFO: Final Database Log: " . json_encode($log));

	    return $insert_id;
	}



	/**
	 * [getFileDetails description]
	 * @param  [type]  $file_id [description]
	 * @param  array   $columns [description]
	 * @param  boolean $cache   [description]
	 * @return [type]           [description]
	 */
	public function getFileDetails($file_id, $columns = ["*"], $cache = true) {
		// Make unique cache key for query
		$cache_key = $this->table_name . "_getFileDetails_" . md5($file_id) . "_" . md5(json_encode($columns));

		$details = $this->Cache->getArray($cache_key);
		if ($cache === false || $details === false) {
			$conditions = [
				'id' => $file_id,
			];
			$details = $this->database->get($this->table_name, $columns, $conditions);
			$this->Cache->setArray($cache_key, $details);
		}
		if (isset($details["details"])) {
			$details["details"] = json_decode($details["details"], true);
		}

		return ($details);
	}

	/**
	 * [getAllFilesByUserID description]
	 * @param  [type]  $user_id          [description]
	 * @param  [type]  $upload_directory [description]
	 * @param  boolean $cache            [description]
	 * @return [type]                    [description]
	 */
	public function getAllFilesByUserID($user_id, $upload_directory, $cache = true, $sort = "DESC", $sort_by = "id", $include_directories = false){

		$cache_key = $this->table_name . "_getAllFilesByUserID_" . md5($user_id . $upload_directory . $sort . $sort_by);

		$details = $this->Cache->getArray($cache_key);



		if ($cache === false || $details === false) {
			$columns = [
				"id",
				"item_type",
				"file_path",
				"size",
				"display_filename",
				"extension",
				"mime_type",
			];

			$item_type = 1;
			if($include_directories) {
				$item_type =  [1, 3];
			}

			$conditions = [
				'uid' => $user_id,
				'item_type' => $item_type,
				'file_path[~]' => "%".$upload_directory."%",
				'ORDER' => [$sort_by => $sort],
			];
			$details = $this->database->select($this->table_name, $columns, $conditions);


			$this->Cache->setArray($cache_key, $details, 5000);
		}

		return ($details);
	}



	/**
	 * Static reader for column header catalogs supporting:
	 *  - O(1) preview reads (`limit <= 50`) straight from `details.header.preview` without touching disk
	 *  - Legacy / small datasets (`<= 500` columns) straight from `details.header.formatted`
	 *  - Wide omics datasets (`> 500` columns) streamed via `gzopen()` over sibling `.catalog.tsv.gz` in <10 ms
	 *
	 * @param array<string, mixed> $rowOrDetails `users_files` row or decoded `details` array
	 * @param Config|null          $config
	 * @param array<string, mixed> $opts         Optional: 'limit' => int, 'asMapByRemapped' => bool, 'asFormattedDict' => bool
	 * @return array<mixed>
	 */
	public static function readHeaderCatalogFromRow(array $rowOrDetails, ?Config $config = null, array $opts = []): array {
		$limit = (isset($opts['limit']) && is_numeric($opts['limit']) && (int) $opts['limit'] > 0)
			? (int) $opts['limit']
			: null;
		$asMapByRemapped = !empty($opts['asMapByRemapped']);
		$asFormattedDict = !empty($opts['asFormattedDict']);

		$details = [];
		if (array_key_exists('details', $rowOrDetails)) {
			$rawDet = $rowOrDetails['details'];
			if (is_string($rawDet) && $rawDet !== '') {
				$decoded = json_decode($rawDet, true);
				$details = is_array($decoded) ? $decoded : [];
			} elseif (is_array($rawDet)) {
				$details = $rawDet;
			}
		} else {
			$details = $rowOrDetails;
		}

		$header = (isset($details['header']) && is_array($details['header'])) ? $details['header'] : [];

		$formatEntries = static function (array $entries) use ($limit, $asMapByRemapped, $asFormattedDict): array {
			if ($limit !== null && count($entries) > $limit) {
				$entries = array_slice($entries, 0, $limit);
			}
			if ($asMapByRemapped) {
				$map = [];
				foreach ($entries as $e) {
					if (is_array($e) && isset($e['remapped']) && (string) $e['remapped'] !== '') {
						$rem = (string) $e['remapped'];
						$orig = isset($e['original']) && (string) $e['original'] !== '' ? (string) $e['original'] : $rem;
						$map[$rem] = $orig;
					}
				}
				return $map;
			}
			if ($asFormattedDict) {
				$dict = [];
				foreach ($entries as $e) {
					if (!is_array($e) || !isset($e['remapped'])) {
						continue;
					}
					$pos = isset($e['position']) ? (int) $e['position'] : 0;
					$orig = isset($e['original']) ? (string) $e['original'] : (string) $e['remapped'];
					$dict[md5($pos . "\x01" . $orig)] = $e;
				}
				return $dict;
			}
			return array_values($entries);
		};

		// 1. O(1) preview fast path for <= 50 columns without touching disk
		if ($limit !== null && $limit <= 50 && !empty($header['preview']) && is_array($header['preview'])) {
			return $formatEntries(array_values($header['preview']));
		}

		// 2. Inline formatted dict (legacy files or small <= 500 col files)
		if (!empty($header['formatted']) && is_array($header['formatted'])) {
			$items = array_values($header['formatted']);
			usort($items, static function ($a, $b): int {
				$pa = (is_array($a) && isset($a['position']) && is_numeric($a['position'])) ? (int) $a['position'] : 0;
				$pb = (is_array($b) && isset($b['position']) && is_numeric($b['position'])) ? (int) $b['position'] : 0;
				return $pa <=> $pb;
			});
			return $formatEntries($items);
		}

		// 3. Stream sidecar .catalog.tsv.gz for wide datasets (> 500 columns)
		$catalogRel = '';
		if (isset($rowOrDetails['catalog_path']) && is_string($rowOrDetails['catalog_path']) && trim($rowOrDetails['catalog_path']) !== '') {
			$catalogRel = trim($rowOrDetails['catalog_path']);
		} elseif (isset($details['catalog_path']) && is_string($details['catalog_path']) && trim($details['catalog_path']) !== '') {
			$catalogRel = trim($details['catalog_path']);
		}

		$localCatalog = ($catalogRel !== '') ? FileSystem::resolveLocalStoragePath($config, $catalogRel) : null;
		if ($localCatalog === null && !empty($rowOrDetails['file_path']) && is_string($rowOrDetails['file_path']) && preg_match('/\.tar\.gz$/i', $rowOrDetails['file_path']) === 1) {
			$derivedRel = (string) preg_replace('/\.tar\.gz$/i', '.catalog.tsv.gz', $rowOrDetails['file_path']);
			$localCatalog = FileSystem::resolveLocalStoragePath($config, $derivedRel);
		}

		if ($localCatalog !== null) {
			$gz = @gzopen($localCatalog, 'rb');
			if ($gz !== false) {
				// Skip TSV header: position\tremapped\toriginal\tunique_count\tna_count\tis_numeric\tis_constant
				gzgets($gz);
				$out = [];
				$count = 0;
				while (($line = gzgets($gz)) !== false) {
					$trimmed = rtrim($line, "\r\n");
					if ($trimmed === '') {
						continue;
					}
					$cols = explode("\t", $trimmed);
					if (count($cols) < 3) {
						continue;
					}
					$pos = (int) $cols[0];
					$remapped = (string) $cols[1];
					$original = (string) $cols[2];
					if ($asMapByRemapped) {
						$out[$remapped] = ($original !== '') ? $original : $remapped;
					} else {
						$entry = [
							'original' => $original,
							'position' => $pos,
							'remapped' => $remapped,
							'unique_count' => isset($cols[3]) && is_numeric($cols[3]) ? (int) $cols[3] : 0,
						];
						if (isset($cols[4]) && is_numeric($cols[4])) {
							$entry['na_count'] = (int) $cols[4];
						}
						if (isset($cols[5]) && is_numeric($cols[5])) {
							$entry['is_numeric'] = ((int) $cols[5] === 1);
						}
						if (isset($cols[6]) && is_numeric($cols[6])) {
							$entry['is_constant'] = ((int) $cols[6] === 1);
						}
						if ($asFormattedDict) {
							$out[md5($pos . "\x01" . $original)] = $entry;
						} else {
							$out[] = $entry;
						}
					}
					$count++;
					if ($limit !== null && $count >= $limit) {
						break;
					}
				}
				gzclose($gz);
				if ($count > 0) {
					return $out;
				}
			}
		}

		// 4. Fallback to slim preview + non_numeric entries if sidecar is unavailable
		$merged = [];
		$seenRem = [];
		foreach (['preview', 'non_numeric'] as $sec) {
			if (!empty($header[$sec]) && is_array($header[$sec])) {
				foreach ($header[$sec] as $e) {
					if (!is_array($e) || empty($e['remapped'])) {
						continue;
					}
					$rem = (string) $e['remapped'];
					if (!isset($seenRem[$rem])) {
						$seenRem[$rem] = true;
						$merged[] = $e;
					}
				}
			}
		}
		if (!empty($merged)) {
			usort($merged, static function ($a, $b): int {
				$pa = (is_array($a) && isset($a['position']) && is_numeric($a['position'])) ? (int) $a['position'] : 0;
				$pb = (is_array($b) && isset($b['position']) && is_numeric($b['position'])) ? (int) $b['position'] : 0;
				return $pa <=> $pb;
			});
			return $formatEntries($merged);
		}

		// 5. Legacy original CSV header string fallback
		if (isset($header['original']) && is_string($header['original']) && trim($header['original']) !== '') {
			$rawOrig = $header['original'];
			$delim = (strpos($rawOrig, "\t") !== false && strpos($rawOrig, ',') === false) ? "\t" : ',';
			$parsed = str_getcsv($rawOrig, $delim, '"', '');
			$entries = [];
			foreach ($parsed as $idx => $name) {
				$entries[] = [
					'original' => (string) $name,
					'position' => (int) $idx,
					'remapped' => 'column' . (int) $idx,
					'unique_count' => 0,
				];
			}
			return $formatEntries($entries);
		}

		return [];
	}

	/**
	 * Resolve a file's column header catalog from an ID, users_files row, or decoded details array.
	 * Follows `details.parent_ufid` once if a slim resample row has no local catalog.
	 *
	 * @param int|string|array<string, mixed> $fileRowOrId
	 * @param array<string, mixed>            $opts
	 * @return array<mixed>
	 */
	public function getFileHeaderCatalog($fileRowOrId, array $opts = []): array {
		$row = null;
		if (is_int($fileRowOrId) || (is_string($fileRowOrId) && ctype_digit($fileRowOrId))) {
			$row = $this->getFileDetails((int) $fileRowOrId, ["id", "details", "catalog_path", "file_path", "rows_total", "columns_total"], true);
			if (!is_array($row)) {
				return [];
			}
		} elseif (is_array($fileRowOrId)) {
			$row = $fileRowOrId;
		} else {
			return [];
		}

		$result = self::readHeaderCatalogFromRow($row, $this->Config, $opts);
		if (!empty($result)) {
			return $result;
		}

		// Follow parent_ufid once for slim resample rows referencing a legacy parent file without sidecar catalog
		if (empty($opts['_followedParent'])) {
			$det = array_key_exists('details', $row)
				? (is_string($row['details']) ? json_decode($row['details'], true) : $row['details'])
				: $row;
			if (is_array($det) && !empty($det['parent_ufid']) && is_numeric($det['parent_ufid'])) {
				$parentId = (int) $det['parent_ufid'];
				if ($parentId > 0 && (!isset($row['id']) || (int) $row['id'] !== $parentId)) {
					$nextOpts = $opts;
					$nextOpts['_followedParent'] = true;
					return $this->getFileHeaderCatalog($parentId, $nextOpts);
				}
			}
		}

		return [];
	}

	/**
	 * Fast case-insensitive column search across inline metadata or streamed `.catalog.tsv.gz`
	 * (exact -> prefix -> substring -> similar_text capped to 500 candidates) staying < 15 ms at 50k columns.
	 *
	 * @param int|string|array<string, mixed> $fileRowOrId
	 * @param string                          $query
	 * @param int                             $limit
	 * @return array<int, array<string, mixed>>
	 */
	public function searchFileHeaderCatalog($fileRowOrId, string $query, int $limit = 50): array {
		$limit = max(1, min(200, $limit));
		$trimmedQuery = trim($query);
		if ($trimmedQuery === '') {
			return $this->getFileHeaderCatalog($fileRowOrId, ['limit' => $limit]);
		}

		$row = null;
		if (is_int($fileRowOrId) || (is_string($fileRowOrId) && ctype_digit($fileRowOrId))) {
			$row = $this->getFileDetails((int) $fileRowOrId, ["id", "details", "catalog_path", "file_path", "rows_total", "columns_total"], true);
			if (!is_array($row)) {
				return [];
			}
		} elseif (is_array($fileRowOrId)) {
			$row = $fileRowOrId;
		} else {
			return [];
		}

		$details = [];
		if (array_key_exists('details', $row)) {
			$rawDet = $row['details'];
			$details = is_string($rawDet) ? (json_decode($rawDet, true) ?: []) : (is_array($rawDet) ? $rawDet : []);
		} else {
			$details = $row;
		}
		$header = (isset($details['header']) && is_array($details['header'])) ? $details['header'] : [];

		$queryLower = strtolower($trimmedQuery);
		$queryLen = strlen($trimmedQuery);
		$exactMatches = [];
		$prefixMatches = [];
		$substringMatches = [];
		$fuzzyCandidates = [];

		$rankAndFinalize = static function (array $exact, array $prefix, array $substr, array $fuzzy) use ($queryLower, $limit): array {
			usort($prefix, static function (array $a, array $b): int {
				return ($a['len'] <=> $b['len']) ?: ($a['idx'] <=> $b['idx']);
			});
			usort($substr, static function (array $a, array $b): int {
				return ($a['pos'] <=> $b['pos']) ?: ($a['len'] <=> $b['len']) ?: ($a['idx'] <=> $b['idx']);
			});

			$ranked = array_merge(
				$exact,
				array_column($prefix, 'item'),
				array_column($substr, 'item')
			);

			if (count($ranked) < $limit && !empty($fuzzy)) {
				foreach ($fuzzy as &$entry) {
					$percent = 0.0;
					similar_text($queryLower, $entry['col'], $percent);
					$entry['score'] = $percent;
				}
				unset($entry);
				usort($fuzzy, static function (array $a, array $b): int {
					if ($a['score'] === $b['score']) {
						return $a['idx'] <=> $b['idx'];
					}
					return $a['score'] > $b['score'] ? -1 : 1;
				});
				$needed = $limit - count($ranked);
				$ranked = array_merge($ranked, array_column(array_slice($fuzzy, 0, $needed), 'item'));
			}

			return array_values(array_slice($ranked, 0, $limit));
		};

		// Case 1: Inline formatted array (small / legacy files)
		if (!empty($header['formatted']) && is_array($header['formatted'])) {
			$idx = 0;
			foreach ($header['formatted'] as $item) {
				if (!is_array($item)) {
					continue;
				}
				$col = isset($item['original']) ? (string) $item['original'] : '';
				if ($col === '' && isset($item['remapped'])) {
					$col = (string) $item['remapped'];
				}
				$pos = stripos($col, $trimmedQuery);
				if ($pos === 0 && strlen($col) === $queryLen) {
					$exactMatches[] = $item;
				} elseif ($pos === 0) {
					if (count($prefixMatches) < 1000) {
						$prefixMatches[] = ['item' => $item, 'len' => strlen($col), 'idx' => $idx];
					}
				} elseif ($pos !== false) {
					if (count($substringMatches) < 1000) {
						$substringMatches[] = ['item' => $item, 'pos' => $pos, 'len' => strlen($col), 'idx' => $idx];
					}
				} elseif (count($fuzzyCandidates) < 500) {
					$fuzzyCandidates[] = ['item' => $item, 'col' => strtolower($col), 'idx' => $idx];
				}
				$idx++;
			}
			return $rankAndFinalize($exactMatches, $prefixMatches, $substringMatches, $fuzzyCandidates);
		}

		// Case 2: Stream sidecar .catalog.tsv.gz directly without materializing unmatched rows
		$catalogRel = '';
		if (isset($row['catalog_path']) && is_string($row['catalog_path']) && trim($row['catalog_path']) !== '') {
			$catalogRel = trim($row['catalog_path']);
		} elseif (isset($details['catalog_path']) && is_string($details['catalog_path']) && trim($details['catalog_path']) !== '') {
			$catalogRel = trim($details['catalog_path']);
		}
		$localCatalog = ($catalogRel !== '') ? FileSystem::resolveLocalStoragePath($this->Config, $catalogRel) : null;
		if ($localCatalog === null && !empty($row['file_path']) && is_string($row['file_path']) && preg_match('/\.tar\.gz$/i', $row['file_path']) === 1) {
			$localCatalog = FileSystem::resolveLocalStoragePath($this->Config, (string) preg_replace('/\.tar\.gz$/i', '.catalog.tsv.gz', $row['file_path']));
		}

		if ($localCatalog !== null) {
			$gz = @gzopen($localCatalog, 'rb');
			if ($gz !== false) {
				gzgets($gz); // skip header
				$idx = 0;
				$buildEntry = static function (array $cols): array {
					$entry = [
						'original' => (string) $cols[2],
						'position' => (int) $cols[0],
						'remapped' => (string) $cols[1],
						'unique_count' => isset($cols[3]) && is_numeric($cols[3]) ? (int) $cols[3] : 0,
					];
					if (isset($cols[4]) && is_numeric($cols[4])) {
						$entry['na_count'] = (int) $cols[4];
					}
					if (isset($cols[5]) && is_numeric($cols[5])) {
						$entry['is_numeric'] = ((int) $cols[5] === 1);
					}
					return $entry;
				};

				while (($line = gzgets($gz)) !== false) {
					if ($line === '' || $line === "\n" || $line === "\r\n") {
						continue;
					}
					// Fast C-level pre-filter: skip explode() on ~99.9% of non-matching rows at 50k columns
					if (stripos($line, $trimmedQuery) === false) {
						if (count($exactMatches) + count($prefixMatches) + count($substringMatches) < $limit && count($fuzzyCandidates) < 500) {
							$cols = explode("\t", rtrim($line, "\r\n"));
							if (count($cols) >= 3) {
								$col = (string) ($cols[2] !== '' ? $cols[2] : $cols[1]);
								$fuzzyCandidates[] = ['item' => $buildEntry($cols), 'col' => strtolower($col), 'idx' => $idx];
							}
						}
						$idx++;
						continue;
					}
					$cols = explode("\t", rtrim($line, "\r\n"));
					if (count($cols) < 3) {
						continue;
					}
					$col = (string) $cols[2];
					if ($col === '') {
						$col = (string) $cols[1];
					}
					$pos = stripos($col, $trimmedQuery);
					if ($pos === 0 && strlen($col) === $queryLen) {
						$exactMatches[] = $buildEntry($cols);
					} elseif ($pos === 0) {
						if (count($prefixMatches) < 1000) {
							$prefixMatches[] = ['item' => $buildEntry($cols), 'len' => strlen($col), 'idx' => $idx];
						}
					} elseif ($pos !== false) {
						if (count($substringMatches) < 1000) {
							$substringMatches[] = ['item' => $buildEntry($cols), 'pos' => $pos, 'len' => strlen($col), 'idx' => $idx];
						}
					} elseif (count($exactMatches) + count($prefixMatches) + count($substringMatches) < $limit && count($fuzzyCandidates) < 500) {
						$fuzzyCandidates[] = ['item' => $buildEntry($cols), 'col' => strtolower($col), 'idx' => $idx];
					}
					$idx++;
				}
				gzclose($gz);
				return $rankAndFinalize($exactMatches, $prefixMatches, $substringMatches, $fuzzyCandidates);
			}
		}

		// Case 3: Fallback over whatever catalog entries are available
		$fallbackEntries = $this->getFileHeaderCatalog($row);
		foreach ($fallbackEntries as $idx => $item) {
			if (!is_array($item)) {
				continue;
			}
			$col = isset($item['original']) ? (string) $item['original'] : (string) ($item['remapped'] ?? '');
			$pos = stripos($col, $trimmedQuery);
			if ($pos === 0 && strlen($col) === $queryLen) {
				$exactMatches[] = $item;
			} elseif ($pos === 0 && count($prefixMatches) < 1000) {
				$prefixMatches[] = ['item' => $item, 'len' => strlen($col), 'idx' => $idx];
			} elseif ($pos !== false && count($substringMatches) < 1000) {
				$substringMatches[] = ['item' => $item, 'pos' => $pos, 'len' => strlen($col), 'idx' => $idx];
			} elseif (count($fuzzyCandidates) < 500) {
				$fuzzyCandidates[] = ['item' => $item, 'col' => strtolower($col), 'idx' => $idx];
			}
		}
		return $rankAndFinalize($exactMatches, $prefixMatches, $substringMatches, $fuzzyCandidates);
	}

	/**
	 * [remapColumsToOriginal description]
	 * @param  [type] $fileInput       [directory-name]
	 * @param  [type] $selectedOptions [options or file details]
	 * @param  [type] $columnMappings  [class mappings]
	 * @param  mixed  $fileRowOrId     [optional users_files row or ID for sidecar catalog lookup]
	 * @return [type]                  [description]
	 */
	public function remapColumsToOriginal($fileInput, $selectedOptions, $columnMappings, $fileRowOrId = null){

		if (!is_array($selectedOptions)) {
			$decodedOpts = is_string($selectedOptions) ? json_decode($selectedOptions, true) : null;
			$selectedOptions = is_array($decodedOpts) ? $decodedOpts : [];
		}

		// Streaming single-pass column/class remap with CSV formula neutralization (SEC-22, SEC-27)
		$headerMap = [];
		if ($fileRowOrId !== null) {
			$headerMap = $this->getFileHeaderCatalog($fileRowOrId, ['asMapByRemapped' => true]);
		} elseif (isset($selectedOptions["header"]) || isset($selectedOptions["catalog_path"]) || isset($selectedOptions["details"])) {
			$headerMap = $this->getFileHeaderCatalog($selectedOptions, ['asMapByRemapped' => true]);
		}

		// Overlay explicit column mappings from queue selectedOptions if present
		$overlaySections = ["features", "outcome", "classes", "excludeFeatures", "formula", "time_series", "residualizeCovariates"];
		foreach ($overlaySections as $sec) {
			if (!isset($selectedOptions[$sec]) || !is_array($selectedOptions[$sec])) {
				continue;
			}
			foreach ($selectedOptions[$sec] as $mapping) {
				if (is_array($mapping) && isset($mapping['remapped'], $mapping['original'])) {
					$headerMap[(string) $mapping['remapped']] = (string) $mapping['original'];
				}
			}
		}
		foreach (["groupColumn", "batchColumn", "survivalTimeColumn", "timeColumn"] as $singleKey) {
			if (isset($selectedOptions[$singleKey]) && is_array($selectedOptions[$singleKey])) {
				$single = $selectedOptions[$singleKey];
				if (isset($single['remapped'], $single['original'])) {
					$headerMap[(string) $single['remapped']] = (string) $single['original'];
				}
			}
		}
		$valueMap = [];
		if ($columnMappings !== false && is_array($columnMappings)) {
			foreach ($columnMappings as $cm) {
				if (isset($cm['class_column'], $cm['class_remapped'], $cm['class_original'])) {
					$valueMap[(string) $cm['class_column']][(string) $cm['class_remapped']] = (string) $cm['class_original'];
				}
			}
		}

		$in = @fopen($fileInput, 'rb');
		if ($in === false) {
			return $fileInput;
		}
		$tmpOut = $fileInput . '.remap.' . bin2hex(random_bytes(6));
		$out = @fopen($tmpOut, 'wb');
		if ($out === false) {
			fclose($in);
			return $fileInput;
		}

		$rawHeaders = fgetcsv($in);
		if (is_array($rawHeaders) && count($rawHeaders) > 0) {
			$outHeaders = [];
			foreach ($rawHeaders as $h) {
				$hk = (string) $h;
				$mappedH = $headerMap[$hk] ?? $hk;
				$outHeaders[] = \PANDORA\Helpers\Helpers::neutralizeCsvCell($mappedH);
			}
			fputcsv($out, $outHeaders);

			while (($row = fgetcsv($in)) !== false) {
				if (count($row) === 1 && ($row[0] === null || trim((string) $row[0]) === '')) {
					continue;
				}
				$outRow = [];
				foreach ($rawHeaders as $idx => $h) {
					$hk = (string) $h;
					$val = isset($row[$idx]) ? (string) $row[$idx] : '';
					if (isset($valueMap[$hk][$val])) {
						$val = $valueMap[$hk][$val];
					}
					$outRow[] = \PANDORA\Helpers\Helpers::neutralizeCsvCell($val);
				}
				fputcsv($out, $outRow);
			}
		}
		fclose($in);
		fclose($out);
		@chmod($tmpOut, 0640);
		if (!@rename($tmpOut, $fileInput)) {
			@unlink($tmpOut);
		}
		return $fileInput;
	}
}
