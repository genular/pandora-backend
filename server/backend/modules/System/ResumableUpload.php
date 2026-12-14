<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2026-12-09 00:00:00
 */
namespace PANDORA\System;

use Noodlehaus\Config as Config;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;

/**
 * Hardened chunked & single-file upload handler (SEC-05, SEC-06, SEC-13, SEC-22).
 * Enforces strict dzuuid allowlist, per-user upload jails inside PANDORA's private runtime dir,
 * strict extension allowlist, streaming chunk reassembly, and stale chunk pruning.
 */
class ResumableUpload {
	public const MAX_CHUNKS = 2048;
	public const MAX_CHUNK_BYTES = 134217728; // 128 MB
	public const MAX_TOTAL_BYTES = 1073741824; // 1 GB
	public const ALLOWED_EXTENSIONS = ['.csv', '.tsv', '.txt', '.xlsx', '.xls', '.csv.gz', '.tsv.gz', '.fcs'];

	protected $database;
	protected $logger;
	protected $Config;
	protected $Helpers;

	protected $errors = [];
	/** @var array<string, mixed>|null */
	protected $lastStorageCheck = null;
	private $temp_dir;

	public function __construct(
		Medoo $database,
		Logger $logger,
		Config $Config,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Config = $Config;
		$this->Helpers = $Helpers;
		$this->temp_dir = Helpers::resolveRuntimePath($this->Config, 'uploads');
	}

	public function getErrors(): array {
		return is_array($this->errors) ? $this->errors : [$this->errors];
	}

	/**
	 * Return the last failed StorageHealthService::checkWritableCapacity() result, if any.
	 *
	 * @return array<string, mixed>|null
	 */
	public function getLastStorageCheck(): ?array {
		return $this->lastStorageCheck;
	}

	/**
	 * Resolve sanitized base name and allowed compound extension (blocks .tar.gz, .tgz, .tar, .php, genSysFile prefix).
	 *
	 * @return array{base: string, ext: string}|false
	 */
	public function parseAllowedFilename(string $rawFilename) {
		$rawBase = basename(str_replace('\\', '/', $rawFilename));
		if ($rawBase === '' || strpos($rawBase, "\0") !== false) {
			return false;
		}
		if (stripos($rawBase, 'genSysFile') === 0) {
			return false;
		}
		$sanitized = $this->Helpers->sanitizeFileName($rawBase);
		if ($sanitized === '' || stripos($sanitized, 'gensysfile') === 0) {
			return false;
		}
		$lower = strtolower($sanitized);
		// Reject tarball uploads outright so raw archives are never extracted downstream (SEC-06)
		if (preg_match('/\.(?:tar|tgz|tar\.gz|tar\.bz2|tar\.xz|tbz2|txz)\z/', $lower)) {
			return false;
		}
		$matchedExt = '';
		foreach (self::ALLOWED_EXTENSIONS as $ext) {
			if (substr($lower, -strlen($ext)) === $ext) {
				if (strlen($ext) > strlen($matchedExt)) {
					$matchedExt = $ext;
				}
			}
		}
		if ($matchedExt === '') {
			return false;
		}
		$base = trim(substr($sanitized, 0, strlen($sanitized) - strlen($matchedExt)), '.-_');
		$base = preg_replace('/[^a-z0-9._-]/i', '_', $base);
		if ($base === '' || strlen($base) > 150 || stripos($base, 'gensysfile') === 0) {
			return false;
		}
		return ['base' => $base, 'ext' => $matchedExt];
	}

	private function resolveUserBaseDir(int $uid): ?string {
		$sub = ($uid > 0) ? ('u_' . $uid) : 'u_0';
		$dir = $this->temp_dir . '/' . $sub;
		if (!is_dir($dir) && !$this->Helpers->createDirectory($dir)) {
			return null;
		}
		$realBase = realpath($this->temp_dir);
		$realUser = realpath($dir);
		if ($realBase === false || $realUser === false || strpos($realUser, $realBase . DIRECTORY_SEPARATOR) !== 0) {
			return null;
		}
		$this->maybePruneStaleUploads($realUser);
		return $realUser;
	}

	private function maybePruneStaleUploads(string $userDir): void {
		try {
			if (random_int(1, 25) !== 1) {
				return;
			}
			$cutoff = time() - 86400;
			$entries = @scandir($userDir);
			if (!is_array($entries)) {
				return;
			}
			foreach ($entries as $entry) {
				if ($entry === '.' || $entry === '..') {
					continue;
				}
				$full = $userDir . DIRECTORY_SEPARATOR . $entry;
				$mtime = @filemtime($full);
				if ($mtime !== false && $mtime < $cutoff) {
					if (!is_link($full) && is_dir($full)) {
						$this->Helpers->rrmdir($full);
					} else {
						@unlink($full);
					}
				}
			}
		} catch (\Throwable $ignored) {
		}
	}

	/**
	 * Stream a .csv.gz or .tsv.gz single-member gzip file to a plain sibling file with decompressed byte cap.
	 */
	private function gunzipSingleMember(string $gzPath, string $plainPath, int $maxBytes = 2147483648): bool {
		$in = @gzopen($gzPath, 'rb');
		if ($in === false) {
			return false;
		}
		$out = @fopen($plainPath, 'wb');
		if ($out === false) {
			gzclose($in);
			return false;
		}
		$written = 0;
		$ok = true;
		while (!gzeof($in)) {
			$buf = gzread($in, 65536);
			if ($buf === false) {
				$ok = false;
				break;
			}
			$len = strlen($buf);
			if ($len > 0) {
				$written += $len;
				if ($written > $maxBytes) {
					$ok = false;
					break;
				}
				if (fwrite($out, $buf) !== $len) {
					$ok = false;
					break;
				}
			}
		}
		gzclose($in);
		fclose($out);
		@unlink($gzPath);
		if (!$ok || $written === 0) {
			@unlink($plainPath);
			return false;
		}
		@chmod($plainPath, 0660);
		return true;
	}

	private function createIsolatedStageDir(string $userDir): ?string {
		$stageDir = $userDir . DIRECTORY_SEPARATOR . 'stage_' . bin2hex(random_bytes(8));
		if (!is_dir($stageDir) && !$this->Helpers->createDirectory($stageDir)) {
			return null;
		}
		$realStage = realpath($stageDir);
		if ($realStage === false || is_link($stageDir) || strpos($realStage, $userDir . DIRECTORY_SEPARATOR) !== 0) {
			return null;
		}
		return $realStage;
	}

	/**
	 * Stream-safe UTF-8 probe (first 64 KB) + BOM strip + chunked conversion if non-UTF8,
	 * keeping PHP-FPM peak RAM strictly O(1) even on multi-hundred-MB wide-omics CSVs.
	 */
	private function normalizeTextFileUtf8Stream(string $savePath): void {
		$in = @fopen($savePath, 'rb');
		if ($in === false) {
			return;
		}
		$probe = fread($in, 65536);
		if (!is_string($probe) || $probe === '') {
			fclose($in);
			return;
		}
		$atEof = feof($in);
		$hasBom = (strncmp($probe, "\xEF\xBB\xBF", 3) === 0);
		$checkSlice = $hasBom ? substr($probe, 3) : $probe;

		if (!$atEof && $checkSlice !== '') {
			$cLen = strlen($checkSlice);
			$trim = 0;
			for ($k = 1; $k <= 3 && $k <= $cLen; $k++) {
				$b = ord($checkSlice[$cLen - $k]);
				if ($b < 0x80) {
					break;
				}
				if (($b & 0xC0) === 0xC0) {
					$expected = ($b >= 0xF0) ? 4 : (($b >= 0xE0) ? 3 : 2);
					if ($k < $expected) {
						$trim = $k;
					}
					break;
				}
			}
			if ($trim > 0) {
				$checkSlice = substr($checkSlice, 0, $cLen - $trim);
			}
		}

		$isValidUtf8 = ($checkSlice === '') || mb_check_encoding($checkSlice, 'UTF-8');
		if ($isValidUtf8 && !$hasBom) {
			fclose($in);
			return;
		}

		$tmpOut = $savePath . '.utf8.tmp.' . getmypid() . '.' . bin2hex(random_bytes(4));
		$out = @fopen($tmpOut, 'wb');
		if ($out === false) {
			fclose($in);
			return;
		}

		$ok = true;
		fseek($in, $hasBom ? 3 : 0);
		if ($isValidUtf8) {
			// Stream-copy without UTF-8 BOM
			while (!feof($in)) {
				$buf = fread($in, 65536);
				if ($buf === false) {
					$ok = false;
					break;
				}
				if ($buf !== '' && fwrite($out, $buf) !== strlen($buf)) {
					$ok = false;
					break;
				}
			}
		} else {
			// Single-byte legacy encoding (Windows-1252 / ISO-8859-1): 64 KB chunks never split codepoints
			$srcEnc = mb_detect_encoding($checkSlice, ['Windows-1252', 'ISO-8859-1'], true);
			if (!is_string($srcEnc) || $srcEnc === '') {
				$srcEnc = 'Windows-1252';
			}
			while (!feof($in)) {
				$buf = fread($in, 65536);
				if ($buf === false) {
					$ok = false;
					break;
				}
				if ($buf !== '') {
					$conv = mb_convert_encoding($buf, 'UTF-8', $srcEnc);
					if (!is_string($conv) || fwrite($out, $conv) !== strlen($conv)) {
						$ok = false;
						break;
					}
				}
			}
		}

		fclose($in);
		fclose($out);

		if ($ok) {
			@chmod($tmpOut, 0660);
			if (!@rename($tmpOut, $savePath)) {
				@unlink($tmpOut);
			}
		} else {
			@unlink($tmpOut);
		}
	}

	/**
	 * Moves a single uploaded file into an isolated per-request staging directory under the caller's upload directory.
	 */
	public function moveUploadedFile($tmp_file_path, $filename, int $uid = 0) {
		$this->lastStorageCheck = null;
		$parsed = $this->parseAllowedFilename((string) $filename);
		if ($parsed === false) {
			$this->errors[] = 'Unsupported or invalid file extension.';
			return false;
		}
		$userDir = $this->resolveUserBaseDir($uid);
		if ($userDir === null) {
			$this->errors[] = 'Upload staging directory unavailable.';
			return false;
		}
		$size = @filesize($tmp_file_path);
		if ($size === false || $size > self::MAX_TOTAL_BYTES) {
			$this->errors[] = 'Uploaded file exceeds maximum allowed size.';
			return false;
		}

		$estMultiplier = in_array($parsed['ext'], ['.csv.gz', '.tsv.gz'], true) ? 5 : 3;
		$cap = StorageHealthService::checkWritableCapacity($this->Config, (int) $size * $estMultiplier, 'upload');
		if (!$cap['allowed']) {
			$this->lastStorageCheck = $cap;
			$this->errors[] = $cap['message'];
			return false;
		}

		$stageDir = $this->createIsolatedStageDir($userDir);
		if ($stageDir === null) {
			$this->errors[] = 'Upload staging directory unavailable.';
			return false;
		}

		$base = $parsed['base'];
		$extension = $parsed['ext'];
		$savePath = $stageDir . DIRECTORY_SEPARATOR . $base . $extension;

		if (is_uploaded_file($tmp_file_path)) {
			$resp = move_uploaded_file($tmp_file_path, $savePath);
		} else {
			$resp = !is_link($tmp_file_path) && rename($tmp_file_path, $savePath);
		}
		if (!$resp) {
			$this->Helpers->rrmdir($stageDir);
			return false;
		}
		@chmod($savePath, 0660);

		if ($extension === '.csv.gz' || $extension === '.tsv.gz') {
			$plainExt = substr($extension, 0, -3);
			$plainPath = $stageDir . DIRECTORY_SEPARATOR . $base . $plainExt;
			if (!$this->gunzipSingleMember($savePath, $plainPath)) {
				$this->Helpers->rrmdir($stageDir);
				$this->errors[] = 'Invalid or oversized gzip file.';
				return false;
			}
			$savePath = $plainPath;
			$extension = $plainExt;
		}

		if (in_array($extension, ['.csv', '.tsv', '.txt'], true)) {
			$this->normalizeTextFileUtf8Stream($savePath);
		}

		return $savePath;
	}

	/**
	 * Safely accepts a Dropzone chunked upload bound to the authenticated user and validated UUID.
	 */
	public function resumableUpload($tmp_file_path, $filename, $post, int $uid = 0) {
		$this->errors = [];
		$this->lastStorageCheck = null;
		$successes = [];
		$warnings = [];

		$identifier = isset($post['dzuuid']) ? trim((string) $post['dzuuid']) : '';
		if (!preg_match('/\A[a-fA-F0-9-]{8,64}\z/', $identifier)) {
			$this->errors[] = ['text' => 'Invalid upload identifier'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$parsed = $this->parseAllowedFilename((string) $filename);
		if ($parsed === false) {
			$this->errors[] = ['text' => 'Unsupported or invalid file extension'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$totalSize = isset($post['dztotalfilesize']) ? (int) $post['dztotalfilesize'] : 0;
		$totalChunks = isset($post['dztotalchunkcount']) ? (int) $post['dztotalchunkcount'] : 0;
		$chunkInd = isset($post['dzchunkindex']) ? (int) $post['dzchunkindex'] : -1;

		if ($totalChunks < 1 || $totalChunks > self::MAX_CHUNKS) {
			$this->errors[] = ['text' => 'Invalid total chunk count'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}
		if ($chunkInd < 0 || $chunkInd >= $totalChunks) {
			$this->errors[] = ['text' => 'Invalid chunk index'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}
		if ($totalSize < 0 || $totalSize > self::MAX_TOTAL_BYTES) {
			$this->errors[] = ['text' => 'Total file size exceeds allowed limit'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}
		$tmpSize = @filesize($tmp_file_path);
		if ($tmpSize === false || $tmpSize > self::MAX_CHUNK_BYTES) {
			$this->errors[] = ['text' => 'Chunk size exceeds allowed limit'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$estChunkNeed = max((int) $tmpSize * 2, ($totalSize > 0 ? $totalSize : (int) $tmpSize) * 2);
		$cap = StorageHealthService::checkWritableCapacity($this->Config, $estChunkNeed, 'upload');
		if (!$cap['allowed']) {
			$this->lastStorageCheck = $cap;
			$this->errors[] = ['text' => $cap['message'], 'errorCode' => 'DISK_FULL'];
			return ['final' => false, 'storageError' => $cap, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$userDir = $this->resolveUserBaseDir($uid);
		if ($userDir === null) {
			$this->errors[] = ['text' => 'Upload staging directory unavailable'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$file_chunks_folder = $userDir . DIRECTORY_SEPARATOR . $identifier;
		if (!is_dir($file_chunks_folder) && !$this->Helpers->createDirectory($file_chunks_folder)) {
			$this->errors[] = ['text' => 'Failed to create chunk directory'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}
		$realFolder = realpath($file_chunks_folder);
		if ($realFolder === false || is_link($file_chunks_folder) || strpos($realFolder, $userDir . DIRECTORY_SEPARATOR) !== 0) {
			$this->errors[] = ['text' => 'Invalid chunk directory'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		$base = $parsed['base'];
		$extension = $parsed['ext'];
		$partPrefix = hash('sha256', $base . $extension);
		$chunk_file = $realFolder . DIRECTORY_SEPARATOR . $partPrefix . '.part' . $chunkInd;

		if (!is_uploaded_file($tmp_file_path) || !move_uploaded_file($tmp_file_path, $chunk_file)) {
			$this->errors[] = ['text' => 'Move error', 'name' => $base, 'index' => $chunkInd];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}
		@chmod($chunk_file, 0660);

		$loaded_size = 0;
		$present = 0;
		for ($i = 0; $i < $totalChunks; $i++) {
			$p = $realFolder . DIRECTORY_SEPARATOR . $partPrefix . '.part' . $i;
			if (!is_link($p) && is_file($p)) {
				$sz = @filesize($p);
				if ($sz === false) {
					break;
				}
				$loaded_size += $sz;
				$present++;
			}
		}
		$successes[] = $present . ' of ' . $totalChunks . ' parts received';

		if ($loaded_size > self::MAX_TOTAL_BYTES) {
			$this->cleanUp($realFolder, $userDir);
			$this->errors[] = ['text' => 'Assembled file size exceeds allowed limit'];
			return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
		}

		if ($present === $totalChunks && ($totalSize === 0 || $loaded_size >= $totalSize)) {
			$asmMultiplier = in_array($extension, ['.csv.gz', '.tsv.gz'], true) ? 5 : 3;
			$asmCap = StorageHealthService::checkWritableCapacity($this->Config, (int) $loaded_size * $asmMultiplier, 'upload');
			if (!$asmCap['allowed']) {
				$this->lastStorageCheck = $asmCap;
				$this->cleanUp($realFolder, $userDir);
				$this->errors[] = ['text' => $asmCap['message'], 'errorCode' => 'DISK_FULL'];
				return ['final' => false, 'storageError' => $asmCap, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
			}

			$new_path = $this->createFileFromChunks($realFolder, $userDir, $partPrefix, $base, $extension, $totalChunks);
			if ($new_path !== false && count($this->errors) === 0) {
				$this->cleanUp($realFolder, $userDir);
				return ['final' => true, 'path' => $new_path, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
			}
		}

		return ['final' => false, 'successes' => $successes, 'errors' => $this->errors, 'warnings' => $warnings];
	}

	public function cleanUp(string $file_chunks_folder, ?string $expectedParent = null): void {
		$parent = $expectedParent !== null ? realpath($expectedParent) : realpath($this->temp_dir);
		$real = realpath($file_chunks_folder);
		if ($parent === false || $real === false || is_link($file_chunks_folder)) {
			return;
		}
		if (strpos($real, $parent . DIRECTORY_SEPARATOR) !== 0 || $real === $parent) {
			return;
		}
		$trash = $real . '_UNUSED_' . bin2hex(random_bytes(4));
		if (@rename($real, $trash)) {
			$this->Helpers->rrmdir($trash);
		} else {
			$this->Helpers->rrmdir($real);
		}
	}

	private function createFileFromChunks(string $realFolder, string $userDir, string $partPrefix, string $base, string $extension, int $totalChunks) {
		$stageDir = $this->createIsolatedStageDir($userDir);
		if ($stageDir === null) {
			$this->errors[] = 'Cannot create upload staging directory';
			return false;
		}
		$destPath = $stageDir . DIRECTORY_SEPARATOR . $base . $extension;
		$fp = @fopen($destPath, 'wb');
		if ($fp === false) {
			$this->Helpers->rrmdir($stageDir);
			$this->errors[] = 'Cannot create the destination file';
			return false;
		}
		$written = 0;
		for ($i = 0; $i < $totalChunks; $i++) {
			$partPath = $realFolder . DIRECTORY_SEPARATOR . $partPrefix . '.part' . $i;
			if (is_link($partPath) || !is_file($partPath)) {
				fclose($fp);
				$this->Helpers->rrmdir($stageDir);
				$this->errors[] = 'Missing chunk during reassembly';
				return false;
			}
			$in = @fopen($partPath, 'rb');
			if ($in === false) {
				fclose($fp);
				$this->Helpers->rrmdir($stageDir);
				$this->errors[] = 'Failed to read chunk';
				return false;
			}
			$copied = stream_copy_to_stream($in, $fp, self::MAX_TOTAL_BYTES - $written + 1);
			fclose($in);
			if ($copied === false || ($written + $copied) > self::MAX_TOTAL_BYTES) {
				fclose($fp);
				$this->Helpers->rrmdir($stageDir);
				$this->errors[] = 'Uploaded file exceeds maximum allowed size';
				return false;
			}
			$written += $copied;
		}
		fclose($fp);
		@chmod($destPath, 0660);

		if ($extension === '.csv.gz' || $extension === '.tsv.gz') {
			$plainExt = substr($extension, 0, -3);
			$plainPath = $stageDir . DIRECTORY_SEPARATOR . $base . $plainExt;
			if (!$this->gunzipSingleMember($destPath, $plainPath)) {
				$this->Helpers->rrmdir($stageDir);
				$this->errors[] = 'Invalid or oversized gzip file';
				return false;
			}
			$this->normalizeTextFileUtf8Stream($plainPath);
			return $plainPath;
		}

		if (in_array($extension, ['.csv', '.tsv', '.txt'], true)) {
			$this->normalizeTextFileUtf8Stream($destPath);
		}

		return $destPath;
	}

	public function getNextAvailableFilename($rel_path, $orig_file_name, $extension) {
		if (file_exists($rel_path . '/' . $orig_file_name . $extension)) {
			$i = 0;
			while (file_exists($rel_path . '/' . $orig_file_name . '_' . (++$i) . $extension) && $i < 10000) {}
			if ($i >= 10000) {
				$this->errors[] = 'Cannot create unique name for uploaded file';
				return false;
			}
			return $orig_file_name . '_' . $i;
		}
		return $orig_file_name;
	}
}
