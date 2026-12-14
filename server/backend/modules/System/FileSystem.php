<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2021-02-04 16:11:22
 */
namespace PANDORA\System;
use Aws\S3\S3Client as S3Client;
use League\Flysystem\Adapter\Local as Local;
use League\Flysystem\AwsS3v3\AwsS3Adapter as AwsS3Adapter;
use League\Flysystem\Config as FConfig;
use League\Flysystem\Filesystem as Flysystem;
use Noodlehaus\Config as Config;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\Users\UsersFiles as UsersFiles;

class FileSystem {

	protected $database;
	protected $logger;
	protected $client;
	protected $table_name = "users_files";

	protected $filesystem;

	protected $Config;
	protected $Helpers;
	protected $UsersFiles;
	// Used for saving temporary files
	private $temp_dir = "/tmp";
	private $storage_type = "remote";
	private $targz = false;
	/** @var \Noodlehaus\Config|null */
	private static $fallbackConfigCache = null;

	public function __construct(
		Medoo $database,
		Logger $logger,

		Config $Config,
		Helpers $Helpers,
		UsersFiles $UsersFiles
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Config = $Config;
		$this->Helpers = $Helpers;
		$this->UsersFiles = $UsersFiles;

		$this->temp_dir = Helpers::resolveRuntimePath($this->Config, 'downloads');

		$this->targz = $this->Helpers->which_cmd("tar");

		// Check if S3 storage is configured!
		$s3Secret = $this->Config->get('default.storage.s3.secret');
		$s3_configured = is_string($s3Secret) && trim($s3Secret) !== '' && trim($s3Secret) !== 'PLACEHOLDER';

		// If we are inside a DOCKER or there is no Internet available or remote storage is not configured use Local storage
		if ($this->Config->get('settings')["is_docker"] === true ||
			$this->Config->get('settings')["is_connected"] === false || $s3_configured === false) {

			$this->logger->addDebug("==> INFO: PANDORA\System\FileSystem using local storage");

			$this->storage_type = "local";
			$adapter = new Local(
				$this->Config->get('default.storage.local.data_path'),
				LOCK_EX,
				Local::SKIP_LINKS,
				[
					'file' => [
						'public' => 0660,
						'private' => 0640,
					],
					'dir' => [
						'public' => 02770,
						'private' => 02750,
					],
				]);

			// Otherwise use remote s3 storage
		} else if ($this->Config->get('settings')["is_connected"] === true && $s3_configured === true) {

			$this->logger->addDebug("==> INFO: PANDORA\System\FileSystem using S3 remote storage");

			$this->client = new S3Client([
				'credentials' => [
					'key' => $this->Config->get('default.storage.s3.key'),
					'secret' => $this->Config->get('default.storage.s3.secret'),
				],
				'region' => $this->Config->get('default.storage.s3.region'),
				'version' => 'latest',
				// https://github.com/aws/aws-sdk-php/issues/1915
				'retries' => 0,
				'endpoint' => "https://" . $this->Config->get('default.storage.s3.region') . "." . $this->Config->get('default.storage.s3.endpoint'),
			]);
			$adapter = new AwsS3Adapter($this->client, $this->Config->get('default.storage.s3.bucket'));

		} else {
			die("Error: PANDORA\System\FileSystem Cannot configure file-system");
		}

		// Check if tar is available
		if ($this->targz === false) {
			die("error: cannot detect path to tar library: " . $this->targz);
		}

		$this->filesystem = new Flysystem($adapter, new FConfig([
			'disable_asserts' => true,
			'visibility' => 'public',
			'directory_visibility' => 'public'
		]));
	}
	/**
	 * Create a link to a S3 object from a bucket. If expiration is not empty, then it is used to create
	 * a signed URL
	 *
	 * @param  string     $pathRemote The object name (full path)
	 * @param  string     $bucket The bucket name
	 * @param  string|int $expiration The Unix timestamp to expire at or a string that can be evaluated by strtotime
	 * @param  string     $customFilename Custom filename of the file
	 * @return string
	 */
	private function getPreSignedURL($pathRemote, $bucket = 'genular', $expiration = '+1 day', $customFilename = false) {

		$bucket = $bucket . '/' . dirname($pathRemote);
		$object = basename($pathRemote);

		if ($expiration) {
			$commandArgs = ['Bucket' => $bucket, 'Key' => $object];
			if ($customFilename) {
				$commandArgs['ResponseContentDisposition'] = 'attachment; filename=' . $customFilename;
			}
			$command = $this->client->getCommand('GetObject', $commandArgs);
			return $this->client->createPresignedRequest($command, $expiration)->getUri()->__toString();
		} else {
			return $this->client->getObjectUrl($bucket, $object);
		}
	}
	public function getTarBinary(): string {
		return (string) $this->targz;
	}

	/**
	 * Sanitize a single download filename strictly to safe ASCII basename characters.
	 */
	public static function sanitizeDownloadFilename(string $rawName, string $fallback = 'download.tar.gz'): string {
		$base = basename(str_replace('\\', '/', trim($rawName)));
		$base = preg_replace('/[^A-Za-z0-9._-]+/', '_', $base);
		$base = ltrim((string) $base, '.-');
		if ($base === '' || strlen($base) > 190 || strpos($base, '..') !== false) {
			return $fallback;
		}
		return $base;
	}

	/**
	 * Register a staged download file outside webroot with a short-lived per-user CSPRNG token (SEC-01).
	 */
	public function issueDownloadToken(
		int $uid,
		string $stagedFilePath,
		string $downloadName,
		string $mimeType = 'application/octet-stream',
		int $ttlSeconds = 1800,
		bool $deleteAfterExpiry = true
	) {
		if ($uid <= 0 || is_link($stagedFilePath) || !is_file($stagedFilePath)) {
			return false;
		}
		$realPath = realpath($stagedFilePath);
		if ($realPath === false) {
			return false;
		}
		AuthSecurityService::ensureSchema($this->database->pdo);
		$this->pruneExpiredDownloadTokens();

		$token = bin2hex(random_bytes(32));
		$tokenHash = hash('sha256', $token);
		$safeName = self::sanitizeDownloadFilename($downloadName);
		$ttl = max(60, min(86400, $ttlSeconds));

		$stmt = $this->database->pdo->prepare(
			"INSERT INTO download_tokens (token_hash, uid, file_path, download_name, mime_type, delete_after_expiry, expires_at, created_at)
			 VALUES (:th, :uid, :fp, :dn, :mt, :del, DATE_ADD(NOW(), INTERVAL {$ttl} SECOND), NOW())"
		);
		$ok = $stmt->execute([
			':th' => $tokenHash,
			':uid' => $uid,
			':fp' => $realPath,
			':dn' => $safeName,
			':mt' => substr($mimeType, 0, 120),
			':del' => $deleteAfterExpiry ? 1 : 0,
		]);
		if (!$ok) {
			return false;
		}
		$backendUrl = rtrim((string) $this->Config->get('default.backend.server.url', ''), '/');
		return $backendUrl . '/backend/system/filesystem/fetch-download/' . $token;
	}

	/**
	 * Remove expired rows in download_tokens and delete their staged copies inside runtime/downloads.
	 */
	public function pruneExpiredDownloadTokens(): void {
		try {
			$downloadsRoot = realpath(Helpers::resolveRuntimePath($this->Config, 'downloads'));
			$stmt = $this->database->pdo->query(
				"SELECT id, file_path, delete_after_expiry FROM download_tokens WHERE expires_at <= NOW() LIMIT 100"
			);
			$rows = $stmt ? $stmt->fetchAll(\PDO::FETCH_ASSOC) : [];
			if (!is_array($rows) || count($rows) === 0) {
				return;
			}
			$del = $this->database->pdo->prepare("DELETE FROM download_tokens WHERE id = :id");
			foreach ($rows as $row) {
				$fp = (string) ($row['file_path'] ?? '');
				if (!empty($row['delete_after_expiry']) && $downloadsRoot !== false && $fp !== '') {
					$real = realpath($fp);
					if ($real !== false && !is_link($real) && is_file($real) && strpos($real, $downloadsRoot . DIRECTORY_SEPARATOR) === 0) {
						@unlink($real);
					}
				}
				$del->execute([':id' => (int) $row['id']]);
			}
		} catch (\Throwable $ignored) {
		}
	}

	/**
	 * Stage a local dataset archive in private per-user runtime storage and return an authenticated download URL (SEC-01).
	 */
	public function getDownloadLink($filesystem_path, $customFilename = false, int $ownerUid = 0) {
		if ($this->storage_type === "remote") {
			$safeCustom = ($customFilename !== false) ? self::sanitizeDownloadFilename((string) $customFilename) : false;
			return $this->getPreSignedURL($filesystem_path, $this->Config->get('default.storage.s3.bucket'), '+1 hour', $safeCustom);
		}
		if ($this->storage_type === "local") {
			if ($ownerUid <= 0) {
				$this->logger->addWarning("==> WARN: FileSystem::getDownloadLink called without valid ownerUid");
				return false;
			}
			$dataRoot = realpath((string) $this->Config->get('default.storage.local.data_path', ''));
			if ($dataRoot === false) {
				return false;
			}
			$rawSource = $dataRoot . DIRECTORY_SEPARATOR . ltrim((string) $filesystem_path, '/');
			if (is_link($rawSource) || !is_file($rawSource)) {
				return false;
			}
			$realSource = realpath($rawSource);
			if ($realSource === false || strpos($realSource, $dataRoot . DIRECTORY_SEPARATOR) !== 0) {
				return false;
			}
			$safeName = self::sanitizeDownloadFilename($customFilename !== false ? (string) $customFilename : basename($realSource));
			$stageDir = Helpers::resolveRuntimePath($this->Config, 'downloads/u_' . $ownerUid);
			$stagedPath = $stageDir . DIRECTORY_SEPARATOR . bin2hex(random_bytes(16)) . '_' . $safeName;

			$in = @fopen($realSource, 'rb');
			$out = @fopen($stagedPath, 'wb');
			if ($in === false || $out === false) {
				if (is_resource($in)) fclose($in);
				if (is_resource($out)) fclose($out);
				@unlink($stagedPath);
				return false;
			}
			$copied = stream_copy_to_stream($in, $out);
			fclose($in);
			fclose($out);
			if ($copied === false) {
				@unlink($stagedPath);
				return false;
			}
			@chmod($stagedPath, 0640);
			return $this->issueDownloadToken($ownerUid, $stagedPath, $safeName);
		}
		return false;
	}
	/**
	 * Delete files older than 2 days
	 * @param  [string] $directory [description]
	 * @param  [array] $except [description]
	 * @return [type]            [description]
	 */
	public function deleteOldFiles($directory, $except = ["index.html"]) {
		if (file_exists($directory)) {
			foreach (new \DirectoryIterator($directory) as $fileInfo) {
				if ($fileInfo->isDot()) {
					continue;
				}
				if ($fileInfo->isFile() && time() - $fileInfo->getCTime() >= 2 * 24 * 60 * 60) {
					if (!in_array($fileInfo->getFilename(), $except)) {
						unlink($fileInfo->getRealPath());
					}
				}
			}
		}
	}
	/**
	 * [deleteFilesByIDs description]
	 * @param  [type] $ids [description]
	 * @return [type]      [description]
	 */
	public function deleteFilesByIDs($ids) {
		foreach ($ids as $id) {
			if (!is_numeric($id)) {
				continue;
			}
			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem deleteFilesByIDs: " . $id);
			$details = $this->UsersFiles->getFileDetails($id, ["file_path"], true);
			$this->deleteFileByID($id, $details['file_path']);
		}
	}
	/**
	 * Safely resolve a relative storage path (e.g. sibling .catalog.tsv.gz) inside local data storage,
	 * rejecting path traversal, NUL bytes, symlinks, and escapes outside data_path.
	 */
	public static function resolveLocalStoragePath(?\Noodlehaus\Config $config, string $relativePath): ?string {
		$rel = ltrim(str_replace('\\', '/', trim($relativePath)), '/');
		if ($rel === '' || strpos($rel, '..') !== false || strpos($rel, "\0") !== false) {
			return null;
		}
		if ($config === null) {
			if (self::$fallbackConfigCache === null) {
				self::$fallbackConfigCache = SystemReadinessService::loadConfigSafely();
			}
			$config = self::$fallbackConfigCache;
		}
		if ($config === null) {
			return null;
		}
		$rawDataPath = (string) $config->get('default.storage.local.data_path', '');
		if ($rawDataPath === '' || stripos($rawDataPath, 'PLACEHOLDER') === 0) {
			return null;
		}
		$dataRoot = realpath($rawDataPath);
		if ($dataRoot === false || !is_dir($dataRoot)) {
			return null;
		}
		$candidate = $dataRoot . DIRECTORY_SEPARATOR . $rel;
		if (is_link($candidate) || !is_file($candidate) || !is_readable($candidate)) {
			return null;
		}
		$real = realpath($candidate);
		if ($real === false || strpos($real, $dataRoot . DIRECTORY_SEPARATOR) !== 0) {
			return null;
		}
		return $real;
	}

	/**
	 * Instance wrapper around resolveLocalStoragePath() for reading local storage artifacts such as .catalog.tsv.gz.
	 */
	public function resolveDataLocalPath(string $relativePath): ?string {
		return self::resolveLocalStoragePath($this->Config, $relativePath);
	}

	/**
	 * [deleteFileByID description]
	 * @param  [type] $file_id          [description]
	 * @param  [type] $remote_file_path [description]
	 * @return [type]                   [description]
	 */
	public function deleteFileByID($file_id, $remote_file_path) {
		$response = false;
		$data = $this->database->delete($this->table_name, [
			"id" => $file_id,
		]);
		if ($data->rowCount() > 0) {
			if (is_string($remote_file_path) && $remote_file_path !== '' && $this->filesystem->has($remote_file_path)) {
				$response = $this->filesystem->delete($remote_file_path);
			}
			// Remove sibling wide-omics column catalogs if present alongside <hash>.tar.gz
			if (is_string($remote_file_path) && $remote_file_path !== '' && preg_match('/\.tar\.gz$/i', $remote_file_path) === 1) {
				$stem = (string) preg_replace('/\.tar\.gz$/i', '', $remote_file_path);
				foreach ([$stem . '.catalog.rds', $stem . '.catalog.tsv.gz'] as $siblingPath) {
					try {
						if ($this->filesystem->has($siblingPath)) {
							$this->filesystem->delete($siblingPath);
						}
					} catch (\Throwable $ignored) {
					}
				}
			}
		}

		return ($response);
	}
	/**
	 * [readFirstLine description]
	 * @param  [type] $file_id [description]
	 * @return [type]          [description]
	 */
	public function readFirstLine($file_id) {

		$details = $this->UsersFiles->getFileDetails($file_id, ["file_path"], true);

		// Retrieve a read-stream
		$stream = $this->filesystem->readStream($details["file_path"]);
		if (!is_resource($stream)) {
			return false;
		}
		$contents = stream_get_contents($stream, 1000000);
		fclose($stream);

		if ($contents === false) {
			return false;
		}
		$contents = strtok($contents, "\n");

		return $contents;
	}
	
	public static function sanitizeRelativeSubdir(string $rawDir): ?string {
		$normalized = trim(str_replace('\\', '/', $rawDir), '/');
		if ($normalized === '') {
			return '';
		}
		if (strpos($normalized, "\0") !== false) {
			return null;
		}
		$segments = explode('/', $normalized);
		$clean = [];
		foreach ($segments as $seg) {
			if ($seg === '' || $seg === '.' || $seg === '..') {
				return null;
			}
			if (!preg_match('/\A[A-Za-z0-9._ -]{1,120}\z/', $seg)) {
				return null;
			}
			$clean[] = $seg;
		}
		return implode('/', $clean);
	}

	/**
	 * Upload file on storage filesystem jailed strictly under users/<uid>/.
	 * When $details contains local sidecar catalog paths (`catalog_tsv_local` / `catalog_rds_local`),
	 * uploads them right alongside the archive and populates `catalog_path` & `catalog_rds_path`.
	 */
	public function uploadFile($user_id, $file_from, $upload_directory, bool $allowSystemPrefix = false, ?array &$details = null) {
	    $uid = (int) $user_id;
	    if ($uid <= 0 || is_link($file_from) || !is_file($file_from)) {
	        throw new \RuntimeException("Invalid upload source or user.");
	    }
	    $safeDir = self::sanitizeRelativeSubdir((string) $upload_directory);
	    if ($safeDir === null || $safeDir === '') {
	        throw new \InvalidArgumentException("Invalid upload directory path.");
	    }
	    $file_basename = basename(str_replace('\\', '/', (string) $file_from));
	    if ($file_basename === '' || $file_basename === '.' || $file_basename === '..' || strpos($file_basename, "\0") !== false) {
	        throw new \InvalidArgumentException("Invalid upload filename.");
	    }
	    if (!$allowSystemPrefix && stripos($file_basename, 'genSysFile') === 0) {
	        $file_basename = 'user_' . $file_basename;
	    }
	    $file_to = "users/" . $uid . "/" . $safeDir . "/" . $file_basename;
	    $this->logger->addInfo("==> INFO: PANDORA\System\FileSystem uploadFile START: " . $file_to);

	    if ($this->filesystem->has($file_to)) {
	        $unique_suffix = bin2hex(random_bytes(4));
	        $file_to = "users/" . $uid . "/" . $safeDir . "/" . $unique_suffix . "_" . $file_basename;
	    }

	    $stream = fopen($file_from, 'rb');
	    if (!$stream) {
	        throw new \RuntimeException("Failed to open file for reading.");
	    }

	    try {
	        $write_result = $this->filesystem->writeStream($file_to, $stream);
	        if ($write_result === false) {
	            throw new \RuntimeException("Failed to write file to target.");
	        }
	    } finally {
	        if (is_resource($stream)) {
	            fclose($stream);
	        }
	    }

	    // Upload optional sibling wide-omics sidecar catalogs (.catalog.tsv.gz & .catalog.rds) beside the archive
	    if (is_array($details)) {
	        $remoteDir = dirname($file_to);
	        $remoteBase = basename($file_to);
	        $remoteStem = (string) preg_replace('/\.tar\.gz$/i', '', $remoteBase);

	        $sidecars = [
	            'catalog_tsv_local' => ['suffix' => '.catalog.tsv.gz', 'topKey' => 'catalog_path', 'detKey' => 'catalog_path'],
	            'catalog_rds_local' => ['suffix' => '.catalog.rds', 'topKey' => 'catalog_rds_path', 'detKey' => 'catalog_rds_path'],
	        ];
	        foreach ($sidecars as $localKey => $meta) {
	            $localPath = isset($details[$localKey]) && is_string($details[$localKey]) ? $details[$localKey] : '';
	            if ($localPath === '' || is_link($localPath) || !is_file($localPath)) {
	                continue;
	            }
	            $remoteSibling = $remoteDir . '/' . $remoteStem . $meta['suffix'];
	            $sStream = @fopen($localPath, 'rb');
	            if ($sStream !== false) {
	                try {
	                    if ($this->filesystem->putStream($remoteSibling, $sStream)) {
	                        if ($this->storage_type === 'local') {
	                            $absLocal = self::resolveLocalStoragePath($this->Config, $remoteSibling);
	                            if ($absLocal !== null) {
	                                @chmod($absLocal, 0660);
	                            }
	                        }
	                        $details[$meta['topKey']] = $remoteSibling;
	                        if (!isset($details['details']) || !is_array($details['details'])) {
	                            $details['details'] = [];
	                        }
	                        $details['details'][$meta['detKey']] = $remoteSibling;
	                    }
	                } catch (\Throwable $e) {
	                    $this->logger->addWarning("==> WARN: Failed to upload sibling catalog {$remoteSibling}: " . $e->getMessage());
	                } finally {
	                    if (is_resource($sStream)) {
	                        fclose($sStream);
	                    }
	                }
	            }
	            @unlink($localPath);
	            $details[$localKey] = null;
	        }
	    }

	    $this->logger->addInfo("==> INFO: PANDORA\System\FileSystem uploadFile END: " . $file_to);
	    return $file_to;
	}

	/**
	 * Downloads a stored archive to private runtime scratch space via streaming I/O
	 * and extracts safely via Helpers::safeExtractTar() without shell invocation or symlink traversal (SEC-06, SEC-22).
	 */
	public function downloadFile($input, $new_file_name = false, $cache = true, bool $allowRawPath = true) {
		$remotePath = '';
		if (is_numeric($input)) {
			$details = $this->UsersFiles->getFileDetails((int) $input, ["file_path"], false);
			if (isset($details["file_path"]) && is_string($details["file_path"])) {
				$remotePath = $details["file_path"];
			} else {
				return false;
			}
		} elseif ($allowRawPath && is_string($input) && trim($input) !== '') {
			$remotePath = ltrim(str_replace('\\', '/', trim($input)), '/');
			if (strpos($remotePath, '..') !== false || strpos($remotePath, "\0") !== false) {
				return false;
			}
		} else {
			return false;
		}

		if (!$this->filesystem->has($remotePath)) {
			return false;
		}

		$baseName = self::sanitizeDownloadFilename((new \SplFileInfo($remotePath))->getBasename('.tar.gz'), 'dataset.csv');
		$targetName = ($new_file_name !== false) ? self::sanitizeDownloadFilename((string) $new_file_name, $baseName) : $baseName;
		$maxArchiveBytes = 1073741824; // 1 GB

		$extractToPath = function (string $workDir, string $destPath) use ($remotePath, $baseName, $maxArchiveBytes): bool {
			$stream = $this->filesystem->readStream($remotePath);
			if (!is_resource($stream)) {
				return false;
			}
			$tmpArchive = $workDir . DIRECTORY_SEPARATOR . 'arc_' . getmypid() . '_' . bin2hex(random_bytes(8)) . '.tar.gz';
			$out = @fopen($tmpArchive, 'wb');
			if ($out === false) {
				@fclose($stream);
				return false;
			}
			$copied = stream_copy_to_stream($stream, $out, $maxArchiveBytes + 1);
			@fclose($stream);
			@fclose($out);
			if ($copied === false || $copied > $maxArchiveBytes) {
				@unlink($tmpArchive);
				return false;
			}

			$stageExtract = $workDir . DIRECTORY_SEPARATOR . 'ext_' . getmypid() . '_' . bin2hex(random_bytes(8));
			$tmpFinal = $destPath . '.tmp.' . getmypid() . '.' . bin2hex(random_bytes(4));
			try {
				$ext = Helpers::safeExtractTar((string) $this->targz, $tmpArchive, $stageExtract);
				if (!$ext['ok'] || count($ext['files']) === 0) {
					$this->logger->addWarning('==> WARN: FileSystem::downloadFile rejected archive: ' . $ext['error']);
					return false;
				}
				$chosen = $ext['files'][0];
				foreach ($ext['files'] as $cand) {
					if (basename($cand) === $baseName) {
						$chosen = $cand;
						break;
					}
				}
				if (!@rename($chosen, $tmpFinal)) {
					@unlink($tmpFinal);
					return false;
				}
				@chmod($tmpFinal, 0640);
				if (!@rename($tmpFinal, $destPath)) {
					@unlink($tmpFinal);
					return false;
				}
				@chmod($destPath, 0640);
				return !is_link($destPath) && is_file($destPath);
			} finally {
				@unlink($tmpArchive);
				if (file_exists($tmpFinal)) {
					@unlink($tmpFinal);
				}
				if (is_dir($stageExtract)) {
					$this->Helpers->rrmdir($stageExtract);
				}
			}
		};

		if ($cache === false) {
			$isolatedDir = Helpers::resolveRuntimePath($this->Config, 'extract/req_' . getmypid() . '_' . bin2hex(random_bytes(8)));
			$finalPath = $isolatedDir . DIRECTORY_SEPARATOR . $targetName;
			if ($extractToPath($isolatedDir, $finalPath)) {
				return $finalPath;
			}
			if (is_dir($isolatedDir)) {
				$this->Helpers->rrmdir($isolatedDir);
			}
			return false;
		}

		$cacheKey = hash('sha256', $remotePath);
		$itemDir = Helpers::resolveRuntimePath($this->Config, 'extract/' . $cacheKey);
		$finalPath = $itemDir . DIRECTORY_SEPARATOR . $targetName;

		if (!is_link($finalPath) && is_file($finalPath)) {
			return $finalPath;
		}

		$locksDir = Helpers::resolveRuntimePath($this->Config, 'locks');
		$lockPath = $locksDir . DIRECTORY_SEPARATOR . 'php_dl_' . $cacheKey . '.lock';
		$lockFh = @fopen($lockPath, 'c');
		if ($lockFh === false) {
			return false;
		}
		@chmod($lockPath, 0660);

		try {
			if (!@flock($lockFh, LOCK_EX)) {
				return false;
			}
			clearstatcache(true, $finalPath);
			if (!is_link($finalPath) && is_file($finalPath)) {
				return $finalPath;
			}
			return $extractToPath($itemDir, $finalPath) ? $finalPath : false;
		} finally {
			@flock($lockFh, LOCK_UN);
			@fclose($lockFh);
		}
	}

	/**
	 * Safely archive a file or directory using shell-less proc_open into private per-user runtime storage
	 * and return a tokenized authenticated backend download URL (SEC-01, SEC-04).
	 */
	public function compressFileOrDirectory($inputPath, $outputFileName, int $ownerUid = 0) {
		if ($ownerUid <= 0 || !is_string($inputPath) || $inputPath === '' || is_link($inputPath) || !file_exists($inputPath)) {
			return false;
		}
		$realInput = realpath($inputPath);
		if ($realInput === false) {
			return false;
		}
		$safeName = self::sanitizeDownloadFilename((string) $outputFileName, 'archive.tar.gz');
		$stageDir = Helpers::resolveRuntimePath($this->Config, 'downloads/u_' . $ownerUid);
		$outputPath = $stageDir . DIRECTORY_SEPARATOR . bin2hex(random_bytes(16)) . '.tar.gz';

		$cmd = [
			(string) $this->targz,
			'-zcf',
			$outputPath,
			'-C',
			dirname($realInput),
			'--',
			basename($realInput),
		];
		$descriptors = [
			0 => ['pipe', 'r'],
			1 => ['pipe', 'w'],
			2 => ['pipe', 'w'],
		];
		$proc = @proc_open($cmd, $descriptors, $pipes, null, null, ['bypass_shell' => true]);
		if (!is_resource($proc)) {
			return false;
		}
		fclose($pipes[0]);
		stream_get_contents($pipes[1]);
		$stderr = stream_get_contents($pipes[2]);
		fclose($pipes[1]);
		fclose($pipes[2]);
		$exitCode = proc_close($proc);

		if ($exitCode !== 0 || !is_file($outputPath) || is_link($outputPath)) {
			@unlink($outputPath);
			$this->logger->addWarning('==> WARN: FileSystem::compressFileOrDirectory failed: ' . substr((string) $stderr, 0, 200));
			return false;
		}
		@chmod($outputPath, 0640);
		return $this->issueDownloadToken($ownerUid, $outputPath, $safeName);
	}

}
