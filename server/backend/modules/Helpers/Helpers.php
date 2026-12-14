<?php
namespace PANDORA\Helpers;

use Monolog\Logger;
use PANDORA\Helpers\Cache;

class Helpers {

    protected $logger;
    protected $cache;

    /** @var array|null */
    private static $securityConfigCache = null;

    /** @var array<string,string> */
    private static $localtimeHashTzCache = [];

    /**
     * Validate and canonicalize a candidate timezone string relative to zoneinfo.
     */
    private static function normalizeValidTimezone(string $raw, string $zoneinfoDir): ?string {
        $cand = trim($raw);
        if ($cand === '' || $cand === ':/etc/localtime' || $cand === '/etc/localtime') {
            return null;
        }
        if ($cand[0] === ':') {
            $cand = ltrim(substr($cand, 1));
        }
        $ziPrefix = rtrim($zoneinfoDir, '/') . '/';
        if (strpos($cand, $ziPrefix) === 0) {
            $cand = substr($cand, strlen($ziPrefix));
        }
        foreach (['posix/', 'right/'] as $subPrefix) {
            if (strpos($cand, $subPrefix) === 0) {
                $cand = substr($cand, strlen($subPrefix));
            }
        }
        $cand = trim($cand, "/ \t\r\n");
        if ($cand === '' || strpos($cand, '..') !== false || !preg_match('/^[A-Za-z0-9._+\/-]{1,64}$/', $cand)) {
            return null;
        }
        try {
            new \DateTimeZone($cand);
            return $cand;
        } catch (\Throwable $e) {
            return null;
        }
    }

    /**
     * Check whether an absolute path is an active mountpoint (detects Docker bind-mounting /etc/localtime onto a symlink target).
     */
    private static function isPathMountpoint(string $target, string $mountsFile = '/proc/mounts'): bool {
        if ($target === '' || !is_readable($mountsFile)) {
            return false;
        }
        $lines = @file($mountsFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
        if (!is_array($lines)) {
            return false;
        }
        foreach ($lines as $line) {
            $parts = explode(' ', $line, 3);
            if (isset($parts[1]) && $parts[1] === $target) {
                return true;
            }
        }
        return false;
    }

    /**
     * Match a regular-file /etc/localtime (e.g. non-symlink Docker bind mount) against non-mounted zoneinfo files by size and SHA-256.
     */
    private static function matchZoneinfoFileByContent(string $localtimePath, string $zoneinfoDir, string $mountsFile = '/proc/mounts'): ?string {
        if (!is_file($localtimePath) || !is_readable($localtimePath) || !is_dir($zoneinfoDir)) {
            return null;
        }
        $size = @filesize($localtimePath);
        $hash = @hash_file('sha256', $localtimePath);
        if ($size === false || $size <= 0 || $hash === false) {
            return null;
        }
        $cacheKey = $zoneinfoDir . '|' . $mountsFile . '|' . $hash;
        if (array_key_exists($cacheKey, self::$localtimeHashTzCache)) {
            return self::$localtimeHashTzCache[$cacheKey] !== '' ? self::$localtimeHashTzCache[$cacheKey] : null;
        }

        $ziRoot = rtrim(realpath($zoneinfoDir) ?: $zoneinfoDir, '/');
        $prefixLen = strlen($ziRoot) + 1;
        $fallbackEtc = null;
        $canonicalMatches = [];
        try {
            $it = new \RecursiveIteratorIterator(
                new \RecursiveDirectoryIterator($ziRoot, \FilesystemIterator::SKIP_DOTS)
            );
            foreach ($it as $entry) {
                $entryPath = $entry->getPathname();
                if (!$entry->isFile() || $entry->isLink() || $entry->getSize() !== $size || self::isPathMountpoint($entryPath, $mountsFile)) {
                    continue;
                }
                $rel = substr($entryPath, $prefixLen);
                if (
                    strpos($rel, 'posix/') === 0 ||
                    strpos($rel, 'right/') === 0 ||
                    $rel === 'localtime' ||
                    $rel === 'posixrules' ||
                    strpos($rel, '.') !== false && strpos($rel, '/') === false
                ) {
                    continue;
                }
                if (@hash_file('sha256', $entry->getPathname()) !== $hash) {
                    continue;
                }
                $valid = self::normalizeValidTimezone($rel, $ziRoot);
                if ($valid === null) {
                    continue;
                }
                if (strpos($valid, 'Etc/') === 0 || strpos($valid, '/') === false) {
                    if ($fallbackEtc === null || strcmp($valid, $fallbackEtc) < 0) {
                        $fallbackEtc = $valid;
                    }
                } else {
                    $canonicalMatches[] = $valid;
                }
            }
        } catch (\Throwable $e) {
            return null;
        }
        sort($canonicalMatches, SORT_STRING);
        $resolved = $canonicalMatches[0] ?? $fallbackEtc;
        self::$localtimeHashTzCache[$cacheKey] = $resolved ?? '';
        return $resolved;
    }

    /**
     * Resolve the active host/container IANA timezone dynamically so PHP follows the host OS clock zone
     * instead of defaulting to UTC on raw installs or stale image defaults inside Docker.
     *
     * Priority: explicit TZ env -> /etc/localtime symlink target -> /etc/timezone (verified against /etc/localtime bytes)
     * -> /etc/localtime content match against /usr/share/zoneinfo -> php.ini date.timezone -> UTC.
     */
    public static function resolveSystemTimezone(
        string $localtimePath = '/etc/localtime',
        string $timezoneFile = '/etc/timezone',
        string $zoneinfoDir = '/usr/share/zoneinfo',
        ?string $tzOverride = null
    ): string {
        $envTz = $tzOverride;
        if ($envTz === null) {
            $rawEnv = getenv('TZ');
            if ($rawEnv !== false && $rawEnv !== '') {
                $envTz = (string) $rawEnv;
            } elseif (!empty($_ENV['TZ'])) {
                $envTz = (string) $_ENV['TZ'];
            } elseif (!empty($_SERVER['TZ'])) {
                $envTz = (string) $_SERVER['TZ'];
            }
        }
        if ($envTz !== null && $envTz !== '') {
            $valid = self::normalizeValidTimezone($envTz, $zoneinfoDir);
            if ($valid !== null) {
                return $valid;
            }
        }

        $ziReal = rtrim(realpath($zoneinfoDir) ?: $zoneinfoDir, '/') . '/';
        $fallbackMounted = null;
        if (is_link($localtimePath)) {
            $target = @realpath($localtimePath);
            if ($target !== false && strpos($target, $ziReal) === 0) {
                $valid = self::normalizeValidTimezone(substr($target, strlen($ziReal)), $zoneinfoDir);
                if ($valid !== null) {
                    if (self::isPathMountpoint($target)) {
                        $fallbackMounted = $valid;
                    } else {
                        return $valid;
                    }
                }
            }
        }

        $hasLocaltime = is_file($localtimePath) && is_readable($localtimePath);
        if (is_readable($timezoneFile)) {
            $fileTz = trim((string) @file_get_contents($timezoneFile));
            $valid = self::normalizeValidTimezone($fileTz, $zoneinfoDir);
            if ($valid !== null) {
                $ziCandidate = $ziReal . $valid;
                if (!self::isPathMountpoint($ziCandidate)) {
                    if (!$hasLocaltime || (is_file($ziCandidate) && @filesize($ziCandidate) === @filesize($localtimePath) && @file_get_contents($ziCandidate) === @file_get_contents($localtimePath))) {
                        return $valid;
                    }
                } elseif ($fallbackMounted === null) {
                    $fallbackMounted = $valid;
                }
            }
        }

        if ($hasLocaltime) {
            $matched = self::matchZoneinfoFileByContent($localtimePath, $zoneinfoDir);
            if ($matched !== null) {
                return $matched;
            }
        }

        if ($fallbackMounted !== null) {
            return $fallbackMounted;
        }

        if ($tzOverride === null) {
            $iniTz = (string) ini_get('date.timezone');
            $valid = self::normalizeValidTimezone($iniTz, $zoneinfoDir);
            if ($valid !== null) {
                return $valid;
            }
        }

        return 'UTC';
    }

    /**
     * Constructor for the Helpers class.
     * 
     * Initializes the class with a logger instance for logging purposes.
     * 
     * @param Logger $logger A Monolog logger instance.
     */
    public function __construct(Logger $logger, Cache $cache) {
        $this->logger = $logger;
        $this->cache  = $cache;
        // Uncomment the following line to enable logging upon construction.
        // $this->logger->addDebug("==> INFO PANDORA\Helpers\Helpers constructed");
    }


    /**
     * Checks if a given string is a valid JSON.
     * 
     * @param string $string The string to be checked.
     * @return bool Returns true if the string is a valid JSON, false otherwise.
     */
    public function isJson($string) {
        if (!is_string($string) || $string === '') {
            return false;
        }
        json_decode($string);
        return json_last_error() === JSON_ERROR_NONE;
    }

    /**
     * Remaps the headers from their remapped names to their original names.
     * 
     * @param array $headerDetails An associative array where each key-value pair represents
     *                             the remapped header name and its original name.
     * @return array An associative array mapping remapped header names back to their original names.
     */
    public function remapHeadersToOriginal($headerDetails) {
        $remapToOriginal = [];
        if (!is_array($headerDetails)) {
            return $remapToOriginal;
        }
        foreach ($headerDetails as $key => $value) {
            if (is_array($value) && isset($value["remapped"], $value["original"])) {
                $remapToOriginal[$value["remapped"]] = $value["original"];
            }
        }
        return $remapToOriginal;
    }

    /**
     * Casts numeric values within an array to their appropriate data types.
     * 
     * Numeric strings are converted to integers or floats as appropriate, and strings
     * that are valid JSON objects or arrays are decoded into their respective PHP arrays.
     * 
     * @param array $input The array containing the values to be cast.
     * @return array The array with its numeric values cast to int or float, and JSON strings decoded.
     */
    public function castArrayValues($input) {
		// Cast all numeric values to INT
		foreach ($input as $rowKey => $rowItem) {
			foreach ($rowItem as $rowItemKey => $rowItemValue) {
				if (is_numeric($rowItemValue)) {
					// Try to convert the string to a float
					$floatVal = floatval($rowItemValue);
					// If the parsing succeeded and the value is not equivalent to an int
					if ($floatVal && intval($floatVal) != $floatVal) {
						$input[$rowKey][$rowItemKey] = floatval($rowItemValue);
					} else {
						$input[$rowKey][$rowItemKey] = intval($rowItemValue);
					}
				}else if ($this->isJson($rowItemValue)) {
					$input[$rowKey][$rowItemKey] = json_decode($rowItemValue, true);
				}
			}
		}
		return $input;
	}

    /**
     * Check whether outbound connectivity is reachable, caching sentinel strings
     * ('online' / 'offline') for 120 seconds so offline status does not collide
     * with Cache::get() returning false on a miss.
     *
     * @return bool
     */
    public function isConnected() {
        // 1) Check cache first
        $cachedResult = $this->cache->get('pandora.is_connected');
        if ($cachedResult === 'online' || $cachedResult === true) {
            return true;
        }
        if ($cachedResult === 'offline') {
            return false;
        }

        // 2) Not cached or expired -> call the real check
        $connected = (bool) $this->checkInternet();

        // 3) Store string sentinel in cache with a 120s TTL
        $this->cache->set('pandora.is_connected', $connected ? 'online' : 'offline', 120);

        return $connected;
    }

	/**
	 * Probe outbound ICMP reachability with a 1-second timeout, returning immediately
	 * when the first endpoint responds.
	 *
	 * @return bool
	 */
	public function checkInternet() {
	    // First try 8.8.4.4 with a 1-second timeout
	    $output = shell_exec("ping -c 1 -W 1 8.8.4.4 2>&1");
	    if (!empty($output) && stripos($output, '1 received') !== false) {
	        return true;
	    }

	    // Fallback to 1.1.1.1 only if the primary check failed
	    $output = shell_exec("ping -c 1 -W 1 1.1.1.1 2>&1");
	    if (!empty($output) && stripos($output, '1 received') !== false) {
	        return true;
	    }

	    return false;
	}


	/**
	 * Detects the delimiter used in a CSV file.
	 *
	 * This function reads the first line of a CSV file and attempts to determine the
	 * delimiter by testing against a predefined set of possible delimiters. It counts
	 * the occurrences of each delimiter in the first line and returns the one with the
	 * highest count, assuming that is the delimiter used in the file.
	 *
	 * Supported delimiters are semicolon (;), comma (,), tab (\t), and pipe (|).
	 *
	 * Note: If multiple delimiters have the same highest count, the function will return
	 * the one that appears first in the `$delimiters` array. This function only reads
	 * the first line of the file to determine the delimiter, which may not be accurate
	 * for files with inconsistent delimiting.
	 *
	 * @param string $csvFile Path to the CSV file to be analyzed for its delimiter.
	 * @return string The detected delimiter character. If no delimiter could be detected,
	 *                the function will return `false`.
	 */
	public function detectDelimiter($csvFile) {
	    $delimiters = [
	        ';' => 0,
	        ',' => 0,
	        "\t" => 0,
	        "|" => 0,
	    ];

	    $handle = fopen($csvFile, "r");
	    if (!$handle) {
	        return false; // Could not open file
	    }
	    $firstLine = fgets($handle);
	    fclose($handle);
	    
	    foreach ($delimiters as $delimiter => &$count) {
	        $count = count(str_getcsv($firstLine, $delimiter));
	    }

	    return array_search(max($delimiters), $delimiters);
	}

	/**
	 * Locates the full path of a binary file.
	 *
	 * This method attempts to find the full path of the specified binary file using the `which` command.
	 * If the `exec` function is disabled or the binary is not found in the system's `$PATH`, it falls back
	 * to checking predefined common binary directories. This approach provides an alternative way to locate
	 * binary files when execution functions are restricted in the PHP environment.
	 *
	 * @param string $bin_file The name of the binary file to locate.
	 * @return string|false The full path to the binary file if found, or `false` if not found.
	 */
	public function which_cmd($bin_file) {
	    // Attempt to use the `which` command to find the binary
	    $path = exec("which " . escapeshellarg($bin_file)); // Escaping for security
	    $path = trim($path);

	    // If the path is empty, try predefined directories
	    if ($path === "") {
	        $additional_paths = ["/bin/", "/usr/bin/"];
	        foreach ($additional_paths as $root_path) {
	            $tmp_path = $root_path . $bin_file;
	            // Check if the file exists in the additional path
	            if (file_exists($tmp_path)) {
	                $path = $tmp_path;
	                break; // Stop searching once found
	            }
	        }

	        // If still not found, set $path to false
	        if ($path === "") {
	            $path = false;
	        }
	    }

	    return $path;
	}


	/**
	 * Renames a file or directory to a new name based on the MD5 hash of its basename.
	 *
	 * This function takes an array of path components as its parameter, constructs the original
	 * path from these components, and then renames the file or directory to a new name generated
	 * by hashing its basename with MD5. The new name retains the original directory path but
	 * replaces the basename with its MD5 hash.
	 *
	 * @param array $path_parts An associative array containing 'dirname' and 'basename'
	 *                          keys, representing the directory path and the original basename
	 *                          of the file or directory to be renamed.
	 * @return string|false Returns the new path if the renaming was successful, or `false` if it failed.
	 */
	public function renamePathToHash($path_parts) {
	    // Construct the full path to the file
	    $file_path = $path_parts['dirname'] . "/" . $path_parts['basename'];

	    if(isset($path_parts['file_hash'])){
	    	$content_hash = $path_parts['file_hash'];
	    }else{
		    // Open the file for reading
		    $file_handle = fopen($file_path, 'rb');
		    if (!$file_handle) {
		        return false; // Return false if file cannot be opened
		    }

		    // Initialize MD5 hash context
		    $ctx = hash_init('md5');
		    while (!feof($file_handle)) {
		        // Update hash with chunks of file
		        $buffer = fread($file_handle, 8192); // Read in 8KB chunks
		        hash_update($ctx, $buffer);
		    }
		    fclose($file_handle);

		    // Finalize the hash
		    $content_hash = hash_final($ctx);
	    }

	    // Construct the new path with the content-based hash
	    $file_to = $path_parts['dirname'] . "/" . $content_hash;

	    // Attempt to rename the file. If unsuccessful, return false.
	    if (!rename($file_path, $file_to)) {
	        return false;
	    }

	    return $file_to;
	}


	/**
	 * [compressPath description]
	 * @param  [type] $file_from
	 * @return [type]
	 */
	public function compressPath($file_from) {
	    // Detect paths to tar and pigz (if available)
	    $targz = $this->which_cmd("tar");
	    $pigz = $this->which_cmd("pigz") ?: "gzip"; // Fallback to gzip if pigz isn't available

	    // Ensure tar is available
	    if ($targz === false) {
	        die("error: cannot detect path to tar library compressPath: " . $this->targz);
	    }

	    // Log the original file size in MB
	    $originalSizeMB = filesize($file_from) / (1024 * 1024);
	    $this->logger->addInfo("==> Original file size: " . round($originalSizeMB, 2) . " MB");

	    // Form the command, using pigz or gzip for faster compression (escape all shell arguments)
	    $tar_cmd = escapeshellcmd($targz)
	        . " -cf - -C " . escapeshellarg(dirname($file_from))
	        . " " . escapeshellarg(basename($file_from))
	        . " | " . escapeshellcmd($pigz)
	        . " > " . escapeshellarg($file_from . ".tar.gz");
	    exec($tar_cmd);

	    // Log the compressed file size in MB
	    $compressedSizeMB = filesize($file_from . ".tar.gz") / (1024 * 1024);
	    $this->logger->addInfo("==> Compressed file size: " . round($compressedSizeMB, 2) . " MB");

	    return $file_from . ".tar.gz";
	}



	/**
	 * Normalizes a string to be used as data names or identifiers.
	 *
	 * This function takes a string and applies several normalization steps to make it suitable
	 * for use as a data name or an identifier. It replaces certain symbols with textual
	 * representations (e.g., "+" to " pos " and "-" to " neg "), converts spaces to underscores,
	 * removes specific characters, and ensures the final string only contains alphanumeric
	 * characters and underscores. Repeated underscores are reduced to a single underscore.
	 *
	 * @param string $string The input string to be normalized.
	 * @return string The normalized string, modified to follow a consistent naming convention
	 *                suitable for identifiers, variable names, or keys.
	 */
	public function normalizeDataNames($string) {
	    $string = trim($string);
	    // Replace "+" and "-" symbols with text representations
	    $string = str_replace(["+", "-"], [" pos ", " neg "], $string);
	    // Convert spaces and consecutive spaces to a single underscore
	    $string = preg_replace('/\s+/', '_', $string);
	    // Replace other special characters with underscores or remove them
	    $string = str_replace(["/", "(", ")", ":"], ["_", "", "", ""], $string);
	    // Remove any characters that are not alphanumeric or underscore
	    $string = preg_replace("/[^A-Za-z0-9_]/", '', $string);
	    // Ensure no consecutive underscores remain
	    $string = preg_replace("/__+/", "_", $string);

	    return $string;
	}

	/**
	 * Converts a multi-dimensional, associative array to CSV data.
	 *
	 * This function takes a multi-dimensional associative array as input and generates
	 * a CSV string representation of it. Each sub-array of the input is expected to represent
	 * a row in the CSV output. The first sub-array is used to determine the header row,
	 * and subsequent sub-arrays provide the data rows.
	 *
	 * Note: All sub-arrays should have the same keys in the same order for consistent CSV columns.
	 *
	 * @param array $data The multi-dimensional associative array of data to be converted into CSV format.
	 * @return string The CSV text generated from the array.
	 */
	public function str_putcsv($data) {
	    // Open a memory stream for writing.
	    $fh = fopen('php://temp', 'rw');

	    // Check if data is not empty and is an array
	    if (!empty($data) && is_array($data)) {
	        // Write the header row to the CSV, if data is associative
	        if (array_keys($data) !== range(0, count($data) - 1)) {
	            fputcsv($fh, array_keys(reset($data)));
	        }

	        // Write out the data rows.
	        foreach ($data as $row) {
	            if (is_array($row)) {
	                fputcsv($fh, $row);
	            }
	        }
	    }

	    // Rewind the memory stream to read from the beginning.
	    rewind($fh);
	    // Read the generated CSV data from the memory stream.
	    $csv = stream_get_contents($fh);
	    // Close the memory stream.
	    fclose($fh);

	    return $csv;
	}
	/**
	 * Execute the minimal C/R data.table fast CSV profiler and header rewriter via shell-less proc_open.
	 *
	 * @param string $filePath
	 * @param array  $pathParts
	 * @return array{status: string, result?: array, errorCode?: string, catalog_rds_local?: ?string, catalog_tsv_local?: ?string}|null
	 */
	private function runFastCsvProfile(string $filePath, array $pathParts): ?array {
	    $backendRoot = realpath(__DIR__ . '/../../../..');
	    if ($backendRoot === false || $backendRoot === '') {
	        $backendRoot = dirname(__DIR__, 4);
	    }
	    $scriptPath = $backendRoot . '/server/includes/scripts/fast_ingest_cli.R';
	    if (!is_file($scriptPath) || is_link($scriptPath)) {
	        return null;
	    }
	    $rscriptBin = is_executable('/usr/bin/Rscript') ? '/usr/bin/Rscript' : $this->which_cmd('Rscript');
	    if (!is_string($rscriptBin) || $rscriptBin === '' || !is_executable($rscriptBin)) {
	        return null;
	    }

	    try {
	        $runtimeTmp = self::resolveRuntimePath(null, 'tmp');
	    } catch (\Throwable $e) {
	        return null;
	    }

	    $token = getmypid() . '_' . bin2hex(random_bytes(6));
	    $specPath = $runtimeTmp . '/fast_profile_spec_' . $token . '.json';
	    $outPath = $runtimeTmp . '/fast_profile_out_' . $token . '.json';
	    $rewrittenCsv = $pathParts['dirname'] . '/' . $pathParts['basename'] . '.rewritten.' . $token . '.tmp';
	    $catalogRdsTmp = $pathParts['dirname'] . '/' . $pathParts['basename'] . '.catalog.rds.tmp';
	    $catalogTsvTmp = $pathParts['dirname'] . '/' . $pathParts['basename'] . '.catalog.tsv.gz.tmp';

	    $spec = [
	        'input_csv' => $filePath,
	        'output_csv' => $rewrittenCsv,
	        'catalog_rds' => $catalogRdsTmp,
	        'catalog_tsv_gz' => $catalogTsvTmp,
	        'inline_threshold' => 500,
	        'n_threads' => 4,
	    ];
	    $specJson = json_encode($spec, JSON_UNESCAPED_SLASHES);
	    if (!is_string($specJson) || @file_put_contents($specPath, $specJson, LOCK_EX) === false) {
	        @unlink($specPath);
	        return null;
	    }
	    @chmod($specPath, 0660);

	    $cleanupOutputs = static function () use ($rewrittenCsv, $catalogRdsTmp, $catalogTsvTmp): void {
	        foreach ([$rewrittenCsv, $catalogRdsTmp, $catalogTsvTmp] as $p) {
	            if (is_file($p) || is_link($p)) {
	                @unlink($p);
	            }
	        }
	    };

	    $exitCode = -1;
	    $stderr = '';
	    $decoded = null;
	    try {
	        $cmd = [$rscriptBin, '--vanilla', $scriptPath, 'profile', $specPath, $outPath];
	        $descriptors = [
	            0 => ['pipe', 'r'],
	            1 => ['pipe', 'w'],
	            2 => ['pipe', 'w'],
	        ];
	        $proc = @proc_open($cmd, $descriptors, $pipes, null, null, ['bypass_shell' => true]);
	        if (!is_resource($proc)) {
	            $cleanupOutputs();
	            return null;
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
	        $this->logger->addWarning('==> WARN: fast_ingest_cli.R profile fallback (exit=' . $exitCode . '): ' . substr(trim($stderr), 0, 240));
	        $cleanupOutputs();
	        return null;
	    }

	    if (empty($decoded['success'])) {
	        $errCode = isset($decoded['errorCode']) && is_string($decoded['errorCode']) ? trim($decoded['errorCode']) : '';
	        $cleanupOutputs();
	        if ($errCode === 'delimiters_check') {
	            return ['status' => 'rejected', 'errorCode' => 'delimiters_check'];
	        }
	        $this->logger->addWarning('==> WARN: fast_ingest_cli.R profile returned error (' . $errCode . '): ' . substr((string) ($decoded['message'] ?? ''), 0, 240));
	        return null;
	    }

	    if (!is_file($rewrittenCsv) || is_link($rewrittenCsv)) {
	        $cleanupOutputs();
	        return null;
	    }

	    if (!@rename($rewrittenCsv, $filePath)) {
	        if (!@copy($rewrittenCsv, $filePath)) {
	            $cleanupOutputs();
	            return null;
	        }
	        @unlink($rewrittenCsv);
	    }
	    @chmod($filePath, 0660);

	    return [
	        'status' => 'ok',
	        'result' => $decoded,
	        'catalog_rds_local' => (!is_link($catalogRdsTmp) && is_file($catalogRdsTmp)) ? $catalogRdsTmp : null,
	        'catalog_tsv_local' => (!is_link($catalogTsvTmp) && is_file($catalogTsvTmp)) ? $catalogTsvTmp : null,
	    ];
	}

	/**
	 * [validateCSVFileHeader description]
	 * @param  [type] $filePath
	 * @return [type]           [description]
	 */
	public function validateCSVFileHeader($filePath, bool $allowSystemPrefix = false) {

	    $this->logger->addDebug("==> INFO: PANDORA\Helpers\Helpers\validateCSVFileHeader: filePath: " . $filePath);

	    // Extract path information and file details
	    $this->logger->addDebug("==> Starting path and file details extraction.");
	    $path_parts = pathinfo($filePath);

	    $isSystemFile = $allowSystemPrefix && (substr($path_parts['filename'], 0, 10) === "genSysFile");
	    $data = array(
	        'info' => $path_parts,
	        'dirname' => $path_parts['dirname'],
	        'basename' => $path_parts['basename'],
	        'filename' => $path_parts['filename'],
	        'item_type' => $isSystemFile ? 2 : 1,
	        'extension' => isset($path_parts['extension']) ? '.' . strtolower($path_parts['extension']) : '',
	        'mime_type' => mime_content_type($filePath),
	        'filesize' => filesize($filePath),
	        'file_hash' => hash_file('sha256', $filePath),
	        'rows_total' => null,
	        'columns_total' => null,
	        'catalog_path' => null,
	        'catalog_rds_local' => null,
	        'catalog_tsv_local' => null,
	        'details' => array("header" => array("original" => "", "formatted" => [])),
	        'message' => []
	    );
	    $this->logger->addDebug("==> File details extracted.");

	    if (file_exists($filePath) && $data['item_type'] === 1 && $data['extension'] === '.csv') {
	        $this->logger->addDebug("==> Valid CSV file confirmed for header check.");

	        // Fast C/R data.table CSV profiler & sidecar column catalog writer
	        $fastProfile = $this->runFastCsvProfile($filePath, $path_parts);
	        if (is_array($fastProfile)) {
	            if ($fastProfile['status'] === 'rejected') {
	                array_push($data['message'], $fastProfile['errorCode'] ?? 'delimiters_check');
	                $this->logger->addDebug("==> Completed validateCSVFileHeader (rejected by fast profiler).");
	                return $data;
	            }
	            if ($fastProfile['status'] === 'ok' && isset($fastProfile['result']) && is_array($fastProfile['result'])) {
	                $res = $fastProfile['result'];
	                $rowsTotal = isset($res['rows_total']) ? (int) $res['rows_total'] : 0;
	                $colsTotal = isset($res['columns_total']) ? (int) $res['columns_total'] : 0;
	                $sparsity = isset($res['sparsity']) && is_numeric($res['sparsity']) ? (float) $res['sparsity'] : 0.0;

	                $data['rows_total'] = $rowsTotal;
	                $data['columns_total'] = $colsTotal;
	                $data['sparsity'] = $sparsity;
	                $data['is_wide'] = !empty($res['is_wide']);
	                if (!empty($res['rewritten_sha256']) && is_string($res['rewritten_sha256'])) {
	                    $data['file_hash'] = $res['rewritten_sha256'];
	                } else {
	                    $data['file_hash'] = hash_file('sha256', $filePath);
	                }
	                if (isset($res['rewritten_size']) && is_numeric($res['rewritten_size'])) {
	                    $data['filesize'] = (int) $res['rewritten_size'];
	                } else {
	                    $data['filesize'] = filesize($filePath);
	                }

	                $detailsObj = (isset($res['details']) && is_array($res['details'])) ? $res['details'] : [];
	                $detailsObj['schema_version'] = isset($detailsObj['schema_version']) ? (int) $detailsObj['schema_version'] : 2;
	                $detailsObj['rows_total'] = $rowsTotal;
	                $detailsObj['columns_total'] = $colsTotal;
	                $detailsObj['sparsity'] = $sparsity;
	                if (!isset($detailsObj['header']) || !is_array($detailsObj['header'])) {
	                    $detailsObj['header'] = [];
	                }
	                if (!array_key_exists('original', $detailsObj['header'])) {
	                    $detailsObj['header']['original'] = '';
	                }
	                if (!array_key_exists('truncated', $detailsObj['header'])) {
	                    $detailsObj['header']['truncated'] = !empty($res['is_wide']);
	                }
	                if (!isset($detailsObj['header']['preview']) || !is_array($detailsObj['header']['preview'])) {
	                    $detailsObj['header']['preview'] = [];
	                }
	                if (!isset($detailsObj['header']['non_numeric']) || !is_array($detailsObj['header']['non_numeric'])) {
	                    $detailsObj['header']['non_numeric'] = [];
	                }
	                if (!isset($detailsObj['header']['formatted']) || !is_array($detailsObj['header']['formatted'])) {
	                    $detailsObj['header']['formatted'] = [];
	                }

	                $data['details'] = $detailsObj;
	                $data['catalog_rds_local'] = $fastProfile['catalog_rds_local'] ?? null;
	                $data['catalog_tsv_local'] = $fastProfile['catalog_tsv_local'] ?? null;

	                $this->logger->addDebug("==> Completed validateCSVFileHeader via fast C/R profiler ({$rowsTotal} rows x {$colsTotal} cols).");
	                return $data;
	            }
	        }

	        // Fallback: Pure-PHP streaming CSV header validation & unique counting
	        // Open the original file for reading and a per-request temporary file for writing
	        $fileHandle = fopen($filePath, 'r');
	        $tempFilePath = $filePath . '.tmp.' . getmypid() . '.' . bin2hex(random_bytes(4));
	        $tempFileHandle = fopen($tempFilePath, 'w');

	        if ($fileHandle === false || $tempFileHandle === false) {
	            $this->logger->addError("==> Unable to open files for processing.");
	            if ($fileHandle) {
	                fclose($fileHandle);
	            }
	            if ($tempFileHandle) {
	                fclose($tempFileHandle);
	            }
	            @unlink($tempFilePath);
	            return false;
	        }

	        // Read the first line and check for BOM
	        $this->logger->addDebug("==> Reading and processing header.");
	        $header = fgets($fileHandle);
	        if ($header === false) {
	            $this->logger->addWarning("==> Empty CSV file: unable to read header.");
	            fclose($fileHandle);
	            fclose($tempFileHandle);
	            @unlink($tempFilePath);
	            array_push($data['message'], "delimiters_check");
	            return $data;
	        }

	        // Split first header record cleanly on legacy Mac CR-only CSVs (where fgets reads past "\r")
	        if (strpos($header, "\n") === false) {
	            $crPos = strpos($header, "\r");
	            if ($crPos !== false && (substr_count(substr($header, 0, $crPos), '"') & 1) === 0) {
	                fseek($fileHandle, $crPos + 1);
	                $header = substr($header, 0, $crPos + 1);
	            }
	        }

	        $bom = pack("CCC", 0xef, 0xbb, 0xbf);
	        if (strncmp($header, $bom, 3) === 0) {
	            $this->logger->addDebug("==> BOM detected in header. Removing BOM.");
	            $header = substr($header, 3); // Remove BOM from header
	        }

	        // Support multiline quoted CSV headers (RFC 4180), bounded to prevent runaway on malformed files
	        $headerLines = 1;
	        while ((substr_count($header, '"') & 1) !== 0 && $headerLines < 64 && strlen($header) < 2097152) {
	            $nextHeaderLine = fgets($fileHandle);
	            if ($nextHeaderLine === false) {
	                break;
	            }
	            $header .= $nextHeaderLine;
	            $headerLines++;
	        }

	        if ((substr_count($header, '"') & 1) !== 0) {
	            $this->logger->addWarning("==> Malformed CSV header: unclosed quote or header exceeds multiline bounds.");
	            fclose($fileHandle);
	            fclose($tempFileHandle);
	            @unlink($tempFilePath);
	            array_push($data['message'], "delimiters_check");
	            return $data;
	        }

	        // Store and log original header (strip both CR and LF)
	        $header = rtrim($header, "\r\n");
	        $data['details']["header"]["original"] = $header;

	        // Remap header items if valid (RFC 4180 empty escape matching pandas escapechar=None)
	        $header_items = str_getcsv($header, ",", '"', "");
	        if (is_array($header_items) && count($header_items) > 2) {
	            $data['columns_total'] = count($header_items);
	            $this->logger->addDebug("==> Header is valid with " . count($header_items) . " columns.");

	            $remapped = array_map(function ($index) {
	                return "column" . $index;
	            }, array_keys($header_items));

				foreach ($header_items as $itemKey => $itemValue) {
					$itemValueHash = md5($itemKey . "\0" . $itemValue);
					if (!isset($data['details']["header"]["formatted"][$itemValueHash])) {
						$data['details']["header"]["formatted"][$itemValueHash] = array("original" => $itemValue, "position" => $itemKey, "remapped" => $remapped[$itemKey]);
					}
				}

	            $headerReplacedCSV = "\"" . implode('","', $remapped) . "\"\n";
	            fwrite($tempFileHandle, $headerReplacedCSV); // Write new header to temporary file

	            // Copy remaining lines in 1MB chunks while counting exact data lines
	            $dataLineCount = 0;
	            $crCount = 0;
	            $lastByte = '';
	            while (!feof($fileHandle)) {
	                $chunk = fread($fileHandle, 1048576);
	                if ($chunk === false) {
	                    break;
	                }
	                if ($chunk !== '') {
	                    $dataLineCount += substr_count($chunk, "\n");
	                    $crCount += substr_count($chunk, "\r");
	                    $lastByte = $chunk[strlen($chunk) - 1];
	                    if (fwrite($tempFileHandle, $chunk) === false) {
	                        $this->logger->addError("==> Error writing chunk to temporary file.");
	                        fclose($fileHandle);
	                        fclose($tempFileHandle);
	                        @unlink($tempFilePath);
	                        return false;
	                    }
	                }
	            }
	            if ($lastByte === '') {
	                $exactDataRows = 0;
	            } elseif ($dataLineCount === 0 && $crCount > 0) {
	                $exactDataRows = ($lastByte === "\r") ? $crCount : ($crCount + 1);
	            } elseif ($dataLineCount === 0) {
	                $exactDataRows = 1;
	            } else {
	                $exactDataRows = ($lastByte === "\n") ? $dataLineCount : ($dataLineCount + 1);
	            }
	            $data['rows_total'] = $exactDataRows;

	            fclose($fileHandle);
	            fclose($tempFileHandle);

	            // Replace the original file with the temporary file
	            if (!rename($tempFilePath, $filePath)) {
	                $this->logger->addError("==> Error replacing the original file with the updated file.");
	                @unlink($tempFilePath);
	                return false;
	            }

	            // Compute per-column unique counts natively in streaming column bands (matching pandas nunique(dropna=True))
	            $uniqueCounts = $this->computeCsvColumnUniqueCounts(
	                $filePath,
	                count($header_items),
	                $exactDataRows
	            );

	            // Process unique counts and update header information
	            foreach ($data['details']["header"]["formatted"] as $itemKey => $itemValue) {
	                $pos = $itemValue["position"];
	                $itemValue["unique_count"] = (is_array($uniqueCounts) && array_key_exists($pos, $uniqueCounts))
	                    ? $uniqueCounts[$pos]
	                    : false;
	                $data['details']["header"]["formatted"][$itemKey] = $itemValue;
	            }

	            $data['file_hash'] = hash_file('sha256', $filePath);
	            $data['filesize'] = filesize($filePath);
	            $data['details']['rows_total'] = $data['rows_total'];
	            $data['details']['columns_total'] = $data['columns_total'];
	            $data['details']['header']['truncated'] = false;
	            $data['details']['header']['preview'] = array_slice(array_values($data['details']['header']['formatted']), 0, 50);

	        } else {
	            $this->logger->addWarning("==> Invalid header: less than 3 columns found.");
	            fclose($fileHandle);
	            fclose($tempFileHandle);
	            @unlink($tempFilePath);
	            array_push($data['message'], "delimiters_check");
	        }
	    } else {
	        $this->logger->addDebug("==> Skipped header check for system files or non-CSV files.");
	    }

	    $this->logger->addDebug("==> Completed validateCSVFileHeader process.");
	    return $data;
	}

	/**
	 * Streaming column-banded unique value counter matching pandas.read_csv(..., low_memory=False).nunique(dropna=True).
	 * Keeps memory usage bounded well within PHP-FPM 128M memory_limit on high-dimensional omics datasets.
	 *
	 * @param string $filePath
	 * @param int    $numCols
	 * @param int    $exactRows
	 * @return array
	 */
	private function computeCsvColumnUniqueCounts(string $filePath, int $numCols, int $exactRows = 0): array {
	    static $naTokens = [
	        '' => true, '#CALC!' => true, '#DIV/0!' => true, '#GETTING_DATA' => true,
	        '#N/A' => true, '#N/A N/A' => true, '#NA' => true, '#NAME?' => true,
	        '#NULL!' => true, '#NUM!' => true, '#REF!' => true, '#SPILL!' => true,
	        '#VALUE!' => true, '+Inf' => true, '+NaN' => true, '+inf' => true,
	        '-1.#IND' => true, '-1.#INF' => true, '-1.#QNAN' => true, '-Inf' => true,
	        '-Infinity' => true, '-NaN' => true, '-inf' => true, '-nan' => true,
	        '1.#IND' => true, '1.#INF' => true, '1.#QNAN' => true, '<NA>' => true,
	        'Inf' => true, 'Infinity' => true, 'MISSING' => true, 'N.A.' => true,
	        'N/A' => true, 'NA' => true, 'NAAN' => true, 'NULL' => true,
	        'NaN' => true, 'NaaN' => true, 'None' => true, 'inf' => true,
	        'missing' => true, 'n.a.' => true, 'n/a' => true, 'na' => true,
	        'naan' => true, 'nan' => true, 'none' => true, 'null' => true,
	    ];
	    static $boolTokens = [
	        'true' => true, 'True' => true, 'TRUE' => true,
	        'false' => true, 'False' => true, 'FALSE' => true,
	    ];

	    if ($exactRows <= 0) {
	        $lineCount = 0;
	        $fhCount = fopen($filePath, 'rb');
	        if ($fhCount !== false) {
	            while (!feof($fhCount)) {
	                $chunk = fread($fhCount, 1048576);
	                if ($chunk !== false && $chunk !== '') {
	                    $lineCount += substr_count($chunk, "\n");
	                }
	            }
	            fclose($fhCount);
	        }
	        $estRows = max(1, $lineCount);
	    } else {
	        $estRows = $exactRows;
	    }

	    // Band budget <= 280,000 active entries per band (< 40 MB peak in PHP-FPM 128M, < 2.0s on 5000x500)
	    $bandBudget = 280000;
	    $bandSize = max(1, min($numCols, (int)floor($bandBudget / max(1, min($estRows, $bandBudget)))));
	    $counts = array_fill(0, $numCols, 0);
	    $zeroPack = pack('d', 0.0);
	    $posInfPack = pack('d', INF);
	    $negInfPack = pack('d', -INF);

	    for ($startCol = 0; $startCol < $numCols; $startCol += $bandSize) {
	        $endCol = min($numCols, $startCol + $bandSize);
	        $bandLen = $endCol - $startCol;
	        $explodeLimit = $endCol + 1;
	        $rawSets = array_fill(0, $bandLen, []);

	        $fh = fopen($filePath, 'r');
	        if ($fh === false) {
	            return array_fill(0, $numCols, false);
	        }
	        // Skip header row (already validated/rewritten)
	        $hdrLine = fgets($fh);
	        while ($hdrLine !== false && (substr_count($hdrLine, '"') & 1) !== 0) {
	            $next = fgets($fh);
	            if ($next === false) {
	                break;
	            }
	            $hdrLine .= $next;
	        }

	        while (($line = fgets($fh)) !== false) {
	            if (strpos($line, '"') === false) {
	                $trimmedLine = rtrim($line, "\r\n");
	                if ($trimmedLine === '' || ($trimmedLine[0] <= ' ' && trim($trimmedLine) === '')) {
	                    continue; // skip blank and whitespace-only lines (pandas skip_blank_lines=True)
	                }
	                $row = explode(',', $trimmedLine, $explodeLimit);
	                $rowCount = count($row);
	                $limit = ($endCol < $rowCount) ? $endCol : $rowCount;
	                for ($c = $startCol, $b = 0; $c < $limit; $c++, $b++) {
	                    $val = $row[$c];
	                    if (!isset($naTokens[$val])) {
	                        $rawSets[$b][$val] = true;
	                    }
	                }
	            } else {
	                while ((substr_count($line, '"') & 1) !== 0) {
	                    $next = fgets($fh);
	                    if ($next === false) {
	                        break;
	                    }
	                    $line .= $next;
	                }
	                $trimmedLine = rtrim($line, "\r\n");
	                if (trim($trimmedLine) === '') {
	                    continue; // skip blank and whitespace-only lines (pandas skip_blank_lines=True)
	                }
	                $row = str_getcsv($trimmedLine, ',', '"', '');
	                if (count($row) === 1 && $row[0] === null) {
	                    continue;
	                }
	                $rowCount = count($row);
	                $limit = ($endCol < $rowCount) ? $endCol : $rowCount;
	                for ($c = $startCol, $b = 0; $c < $limit; $c++, $b++) {
	                    $val = $row[$c];
	                    if ($val !== null && !isset($naTokens[$val])) {
	                        $rawSets[$b][$val] = true;
	                    }
	                }
	            }
	        }
	        fclose($fh);

	        for ($b = 0; $b < $bandLen; $b++) {
	            $c = $startCol + $b;
	            $set = $rawSets[$b];
	            $rawSets[$b] = null;
	            if (empty($set)) {
	                $counts[$c] = 0;
	                continue;
	            }
	            $isAllNum = true;
	            $isAllInt = true;
	            $intNorm = [];
	            $floatNorm = [];
	            foreach ($set as $k => $_) {
	                if (is_numeric($k)) {
	                    if ($isAllInt) {
	                        if (is_int($k)) {
	                            $intNorm[$k] = true;
	                            continue;
	                        }
	                        $tk = trim((string)$k);
	                        if (strpos($tk, '.') === false && stripos($tk, 'e') === false && ($iv = filter_var($tk, FILTER_VALIDATE_INT)) !== false) {
	                            $intNorm[$iv] = true;
	                            continue;
	                        }
	                        $isAllInt = false;
	                        foreach ($intNorm as $ik => $_i) {
	                            $floatNorm[($ik === 0) ? $zeroPack : pack('d', (float)$ik)] = true;
	                        }
	                        $intNorm = null;
	                    }
	                    $f = (float)$k;
	                    $floatNorm[($f == 0.0) ? $zeroPack : pack('d', $f)] = true;
	                } elseif (preg_match('/^\s*([+-]?)(?:inf|infinity)\s*$/i', (string)$k, $infMatch)) {
	                    if ($isAllInt) {
	                        $isAllInt = false;
	                        foreach ($intNorm as $ik => $_i) {
	                            $floatNorm[($ik === 0) ? $zeroPack : pack('d', (float)$ik)] = true;
	                        }
	                        $intNorm = null;
	                    }
	                    $floatNorm[($infMatch[1] === '-') ? $negInfPack : $posInfPack] = true;
	                } else {
	                    $isAllNum = false;
	                    $intNorm = null;
	                    $floatNorm = null;
	                    break;
	                }
	            }
	            if ($isAllNum) {
	                $counts[$c] = $isAllInt ? count($intNorm) : count($floatNorm);
	            } else {
	                $isAllBool = true;
	                foreach ($set as $k => $_) {
	                    if (!isset($boolTokens[$k])) {
	                        $isAllBool = false;
	                        break;
	                    }
	                }
	                if ($isAllBool) {
	                    $boolNorm = [];
	                    foreach ($set as $k => $_) {
	                        $boolNorm[strtolower((string)$k)] = true;
	                    }
	                    $counts[$c] = count($boolNorm);
	                    unset($boolNorm);
	                } else {
	                    $counts[$c] = count($set);
	                }
	            }
	            unset($set, $intNorm, $floatNorm);
	        }
	        unset($rawSets);
	    }

	    return $counts;
	}


	/**
	 * Validates a header item against a predefined pattern.
	 *
	 * This function checks if the input string is not empty and matches a specific regex pattern.
	 * The pattern allows lowercase and uppercase alphabetic characters, numbers, accented characters,
	 * and specific symbols (underscore and hyphen). It's designed to ensure header items contain only
	 * characters that are typically safe and expected in such contexts.
	 *
	 * @param string $input The header item string to validate.
	 * @return bool Returns true if the input matches the pattern and is not empty, false otherwise.
	 */
	public function validateHeaderItem($input) {
	    // Return false if input is empty
	    if (empty($input)) {
	        return false;
	    }

	    // Define a pattern that includes alphanumeric characters, specific accented characters, underscore, and hyphen
	    $pattern = '/^([a-z0-9ÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÒÓÔÕÖßÙÚÛÜÝàáâãäåçèéêëìíîïðòóôõöùúûüýÿ_-])+$/i';
	    
	    // Check if input matches the pattern
	    if (preg_match($pattern, $input) === 0) { // preg_match returns 0 if no match is found
	        return false;
	    }

	    // Input is valid
	    return true;
	}

	/**
	 * Reset the lazily loaded default.security configuration cache.
	 *
	 * @return void
	 */
	public static function resetSecurityConfigCache(): void {
		self::$securityConfigCache = null;
	}

	/**
	 * Retrieve a security setting, prioritizing non-empty environment variables
	 * before falling back to default.security.<key> in config.yml.
	 *
	 * @param string $key
	 * @param mixed  $default
	 * @return mixed
	 */
	public static function getSecurityConfig(string $key, $default = null) {
		$envMap = [
			'app_key' => 'PANDORA_APP_KEY',
			'trusted_proxies' => 'PANDORA_TRUSTED_PROXIES',
			'trust_cloudflare_headers' => 'PANDORA_TRUST_CLOUDFLARE_HEADERS',
			'allow_http_system_reset' => 'PANDORA_ALLOW_HTTP_SYSTEM_RESET',
			'max_sessions_per_user' => 'PANDORA_MAX_SESSIONS_PER_USER',
			'max_registrations_per_ip_hour' => 'PANDORA_MAX_REGISTRATIONS_PER_IP_HOUR',
			'agy_api_bin' => ['PANDORA_AGY_API_BIN', 'AGY_API_BIN'],
			'agy_api_url' => ['PANDORA_AGY_API_URL', 'AGY_API_URL'],
			'agy_api_socket' => ['PANDORA_AGY_API_SOCKET', 'AGY_API_SOCKET'],
			'agy_api_key' => ['PANDORA_AGY_API_KEY', 'AGY_API_KEY'],
			'agy_api_access' => ['PANDORA_AGY_API_ACCESS', 'AGY_API_ACCESS'],
			'agy_api_model' => ['PANDORA_AGY_API_MODEL', 'AGY_API_MODEL'],
		];

		if (isset($envMap[$key])) {
			$envNames = is_array($envMap[$key]) ? $envMap[$key] : [$envMap[$key]];
			foreach ($envNames as $envName) {
				if (isset($_SERVER[$envName]) && is_string($_SERVER[$envName])) {
					$trimmed = trim($_SERVER[$envName]);
					if ($trimmed !== '') {
						return $trimmed;
					}
				}
				$envVal = getenv($envName);
				if (is_string($envVal)) {
					$trimmed = trim($envVal);
					if ($trimmed !== '') {
						return $trimmed;
					}
				}
			}
		}

		if (self::$securityConfigCache === null) {
			self::$securityConfigCache = [];
			$configPath = realpath(__DIR__ . '/../../../../config.yml');
			if ($configPath !== false && is_readable($configPath)) {
				try {
					$config = new \Noodlehaus\Config($configPath);
					$sec = $config->get('default.security', []);
					if (is_array($sec)) {
						self::$securityConfigCache = $sec;
					}
				} catch (\Throwable $e) {
					self::$securityConfigCache = [];
				}
			}
		}

		if (array_key_exists($key, self::$securityConfigCache)) {
			$val = self::$securityConfigCache[$key];
			if (is_bool($val) || is_int($val) || is_float($val)) {
				return $val;
			}
			if (is_array($val) && count($val) > 0) {
				return $val;
			}
			if (is_string($val)) {
				$trimmed = trim($val);
				if ($trimmed !== '') {
					return $trimmed;
				}
			}
		}

		return $default;
	}

	/**
	 * Parse a boolean security config flag safely (defaults strictly to $default).
	 */
	public static function getSecurityBool(string $key, bool $default = false): bool {
		$val = self::getSecurityConfig($key, null);
		if (is_bool($val)) {
			return $val;
		}
		if (is_string($val)) {
			$lower = strtolower(trim($val));
			if (in_array($lower, ['1', 'true', 'yes', 'on'], true)) {
				return true;
			}
			if (in_array($lower, ['0', 'false', 'no', 'off'], true)) {
				return false;
			}
		}
		return $default;
	}

	/**
	 * Resolve private non-world-writable runtime scratch directory outside /tmp.
	 * Works consistently across bare-metal, Docker (/mnt/runtime or /mnt/usrdata/runtime),
	 * and debootstrap deployments.
	 */
	public static function resolveRuntimePath(?\Noodlehaus\Config $config = null, string $subDir = ''): string {
		$base = '';
		$envPath = getenv('PANDORA_RUNTIME_PATH');
		if (!is_string($envPath) || trim($envPath) === '') {
			$envPath = (isset($_SERVER['PANDORA_RUNTIME_PATH']) && is_string($_SERVER['PANDORA_RUNTIME_PATH']))
				? $_SERVER['PANDORA_RUNTIME_PATH']
				: '';
		}
		if (trim($envPath) !== '') {
			$base = rtrim(trim($envPath), '/');
		}

		if ($base === '') {
			$cfg = $config;
			if ($cfg === null) {
				$configPath = realpath(__DIR__ . '/../../../../config.yml');
				if ($configPath !== false && is_readable($configPath)) {
					try {
						$cfg = new \Noodlehaus\Config($configPath);
					} catch (\Throwable $e) {
						$cfg = null;
					}
				}
			}
			if ($cfg !== null) {
				$cfgRuntime = $cfg->get('default.storage.runtime_path', '');
				if (is_string($cfgRuntime) && trim($cfgRuntime) !== '') {
					$base = rtrim(trim($cfgRuntime), '/');
				}
				if ($base === '') {
					$dataPath = $cfg->get('default.storage.local.data_path', '');
					if (is_string($dataPath) && trim($dataPath) !== '' && trim($dataPath) !== 'PLACEHOLDER') {
						$parent = dirname(rtrim(trim($dataPath), '/'));
						$candidate = $parent . '/runtime';
						if (is_dir($candidate) || (is_dir($parent) && is_writable($parent))) {
							$base = $candidate;
						}
					}
				}
			}
		}

		if ($base === '') {
			$repoRoot = realpath(__DIR__ . '/../../../..');
			$base = ($repoRoot !== false ? $repoRoot : dirname(__DIR__, 4)) . '/runtime';
		}

		if (!is_dir($base)) {
			if (!is_dir($base) && !@mkdir($base, 02770, true) && !is_dir($base)) {
				throw new \RuntimeException('Failed to create runtime directory.');
			}
			@chmod($base, 02770);
		}

		$cleanSub = trim(str_replace('\\', '/', $subDir), '/');
		if ($cleanSub === '') {
			return $base;
		}
		if (strpos($cleanSub, '..') !== false || strpos($cleanSub, "\0") !== false) {
			throw new \InvalidArgumentException('Invalid runtime subdirectory.');
		}
		$full = $base . '/' . $cleanSub;
		if (!is_dir($full)) {
			if (!is_dir($full) && !@mkdir($full, 02770, true) && !is_dir($full)) {
				throw new \RuntimeException('Failed to create runtime subdirectory.');
			}
			@chmod($full, 02770);
		}
		return $full;
	}

	/**
	 * Build deterministic loopback worker port assignments using legacy primary ports first,
	 * then sequential overflow ports starting at $overflowBase. Matches ecosystem.config(.example).js
	 * and configure_runtime_pool.sh.
	 *
	 * @param int[] $legacyPorts
	 * @param int   $overflowBase
	 * @param int   $count
	 * @return int[]
	 */
	public static function buildWorkerPoolPorts(array $legacyPorts, int $overflowBase, int $count): array {
		$ports = [];
		$legacyCount = count($legacyPorts);
		for ($i = 0; $i < $count; $i++) {
			$ports[] = ($i < $legacyCount)
				? (int) $legacyPorts[$i]
				: ($overflowBase + ($i - $legacyCount));
		}
		return $ports;
	}

	/**
	 * Read and validate loopback R Plumber worker declarations from <runtime_path>/worker_pool.json.
	 * Returns an empty list if the manifest does not exist, is unreadable, or has no valid entries.
	 *
	 * @return array<int, array{name: string, service: string, tier: string, host: string, port: int, max_cores: ?int}>
	 */
	public static function readWorkerPoolManifest(?\Noodlehaus\Config $config = null): array {
		$manifestPath = self::resolveRuntimePath($config) . '/worker_pool.json';
		if (is_link($manifestPath) || !is_file($manifestPath) || !is_readable($manifestPath)) {
			return [];
		}
		$raw = @file_get_contents($manifestPath);
		if (!is_string($raw) || trim($raw) === '') {
			return [];
		}
		$decoded = json_decode($raw, true);
		if (!is_array($decoded) || !isset($decoded['workers']) || !is_array($decoded['workers'])) {
			return [];
		}
		$workers = [];
		$seenPorts = [];
		foreach ($decoded['workers'] as $entry) {
			if (!is_array($entry)) {
				continue;
			}
			$host = isset($entry['host']) && is_string($entry['host']) ? trim($entry['host']) : '';
			if ($host !== '127.0.0.1') {
				continue;
			}
			$rawPort = $entry['port'] ?? null;
			if (is_int($rawPort)) {
				$port = $rawPort;
			} elseif (is_string($rawPort) && ctype_digit($rawPort)) {
				$port = (int) $rawPort;
			} else {
				continue;
			}
			if ($port < 1024 || $port > 65535 || isset($seenPorts[$port])) {
				continue;
			}
			$service = isset($entry['service']) && is_string($entry['service']) ? trim($entry['service']) : '';
			if ($service !== 'analysis' && $service !== 'plots') {
				continue;
			}
			$rawTier = isset($entry['tier']) && is_string($entry['tier']) ? trim($entry['tier']) : '';
			if ($service === 'analysis') {
				$tier = 'analysis';
			} elseif ($rawTier === 'heavy' || $rawTier === 'fast') {
				$tier = $rawTier;
			} else {
				$tier = 'fast';
			}
			$name = isset($entry['name']) && is_string($entry['name']) ? trim($entry['name']) : '';
			if ($name === '') {
				$name = 'pandora-' . $service . '-' . $port;
			}
			$maxCores = null;
			if (isset($entry['max_cores']) && is_numeric($entry['max_cores']) && (int) $entry['max_cores'] > 0) {
				$maxCores = (int) $entry['max_cores'];
			}
			$seenPorts[$port] = true;
			$workers[] = [
				'name' => $name,
				'service' => $service,
				'tier' => $tier,
				'host' => '127.0.0.1',
				'port' => $port,
				'max_cores' => $maxCores,
			];
		}
		return $workers;
	}

	/**
	 * Parse a bounded integer worker-pool environment override.
	 */
	private static function readWorkerPoolEnvInt(string $name, int $min, int $max): ?int {
		$raw = getenv($name);
		if (!is_string($raw) || trim($raw) === '') {
			$raw = (isset($_SERVER[$name]) && is_string($_SERVER[$name])) ? $_SERVER[$name] : '';
		}
		$trimmed = trim($raw);
		if ($trimmed === '' || !ctype_digit($trimmed)) {
			return null;
		}
		$val = (int) $trimmed;
		if ($val < $min) {
			return null;
		}
		return min($val, $max);
	}

	/**
	 * Resolve configured R Plumber loopback workers in priority order:
	 * 1. <runtime_path>/worker_pool.json manifest written by PM2 / container entrypoint
	 * 2. PANDORA_{ANALYSIS,PLOTS_FAST,PLOTS_HEAVY}_WORKERS environment overrides
	 * 3. Legacy 6-worker topology (8181-8182 analysis, 8184-8187 plots fast)
	 *
	 * @return array<int, array{name: string, service: string, tier: string, host: string, port: int, max_cores: ?int}>
	 */
	public static function resolveWorkerPoolTargets(?\Noodlehaus\Config $config = null): array {
		$manifest = self::readWorkerPoolManifest($config);
		if (count($manifest) > 0) {
			return $manifest;
		}

		$envAnalysis = self::readWorkerPoolEnvInt('PANDORA_ANALYSIS_WORKERS', 1, 24);
		$envPlotsFast = self::readWorkerPoolEnvInt('PANDORA_PLOTS_FAST_WORKERS', 1, 24);
		$envPlotsHeavy = self::readWorkerPoolEnvInt('PANDORA_PLOTS_HEAVY_WORKERS', 0, 24);

		if ($envAnalysis !== null || $envPlotsFast !== null || $envPlotsHeavy !== null) {
			$analysisCount = $envAnalysis ?? 2;
			$plotsFastCount = $envPlotsFast ?? 4;
			$plotsHeavyCount = $envPlotsHeavy ?? 0;
			$analysisCores = self::readWorkerPoolEnvInt('PANDORA_ANALYSIS_MAX_CORES', 1, 64);
			$plotsFastCores = self::readWorkerPoolEnvInt('PANDORA_PLOTS_FAST_MAX_CORES', 1, 64);
			$plotsHeavyCores = self::readWorkerPoolEnvInt('PANDORA_PLOTS_HEAVY_MAX_CORES', 1, 64);

			$targets = [];
			foreach (self::buildWorkerPoolPorts([8181, 8182], 8201, $analysisCount) as $idx => $port) {
				$targets[] = [
					'name' => 'pandora-analysis-' . ($idx + 1),
					'service' => 'analysis',
					'tier' => 'analysis',
					'host' => '127.0.0.1',
					'port' => $port,
					'max_cores' => $analysisCores,
				];
			}
			foreach (self::buildWorkerPoolPorts([8184, 8185, 8186, 8187], 8221, $plotsFastCount) as $idx => $port) {
				$targets[] = [
					'name' => 'pandora-plots-' . ($idx + 1),
					'service' => 'plots',
					'tier' => 'fast',
					'host' => '127.0.0.1',
					'port' => $port,
					'max_cores' => $plotsFastCores,
				];
			}
			foreach (self::buildWorkerPoolPorts([], 8251, $plotsHeavyCount) as $idx => $port) {
				$targets[] = [
					'name' => 'pandora-plots-heavy-' . ($idx + 1),
					'service' => 'plots',
					'tier' => 'heavy',
					'host' => '127.0.0.1',
					'port' => $port,
					'max_cores' => $plotsHeavyCores,
				];
			}
			return $targets;
		}

		return [
			['name' => 'pandora-analysis-1', 'service' => 'analysis', 'tier' => 'analysis', 'host' => '127.0.0.1', 'port' => 8181, 'max_cores' => null],
			['name' => 'pandora-analysis-2', 'service' => 'analysis', 'tier' => 'analysis', 'host' => '127.0.0.1', 'port' => 8182, 'max_cores' => null],
			['name' => 'pandora-plots-1', 'service' => 'plots', 'tier' => 'fast', 'host' => '127.0.0.1', 'port' => 8184, 'max_cores' => null],
			['name' => 'pandora-plots-2', 'service' => 'plots', 'tier' => 'fast', 'host' => '127.0.0.1', 'port' => 8185, 'max_cores' => null],
			['name' => 'pandora-plots-3', 'service' => 'plots', 'tier' => 'fast', 'host' => '127.0.0.1', 'port' => 8186, 'max_cores' => null],
			['name' => 'pandora-plots-4', 'service' => 'plots', 'tier' => 'fast', 'host' => '127.0.0.1', 'port' => 8187, 'max_cores' => null],
		];
	}

	/**
	 * Concurrent non-blocking TCP health check across loopback R Plumber workers,
	 * bounded at $timeoutSec total wall time.
	 *
	 * @param array<int, array{name: string, service: string, tier: string, host?: string, port: int, max_cores?: ?int}> $targets
	 * @return array{online_count: int, total_count: int, nodes: array<int, array<string, mixed>>}
	 */
	public static function probeWorkerTargets(array $targets, float $timeoutSec = 0.35): array {
		$count = count($targets);
		$onlineFlags = array_fill(0, $count, false);
		$latencies = array_fill(0, $count, null);
		$sockets = [];
		$startedAt = [];

		foreach ($targets as $idx => $t) {
			$startedAt[$idx] = microtime(true);
			$errno = 0;
			$errstr = '';
			$sock = @stream_socket_client(
				'tcp://127.0.0.1:' . (int) $t['port'],
				$errno,
				$errstr,
				$timeoutSec,
				STREAM_CLIENT_CONNECT | STREAM_CLIENT_ASYNC_CONNECT
			);
			if (is_resource($sock)) {
				stream_set_blocking($sock, false);
				$sockets[$idx] = $sock;
			}
		}

		$deadline = microtime(true) + $timeoutSec;
		while (!empty($sockets)) {
			$remaining = $deadline - microtime(true);
			if ($remaining <= 0) {
				break;
			}
			$read = null;
			$write = array_values($sockets);
			$except = array_values($sockets);
			$sec = (int) floor($remaining);
			$usec = (int) (($remaining - $sec) * 1000000);
			$ready = @stream_select($read, $write, $except, $sec, $usec);
			if ($ready === false || $ready === 0) {
				break;
			}
			$now = microtime(true);
			$readySet = array_merge($write ?: [], $except ?: []);
			foreach ($sockets as $idx => $sock) {
				if (!in_array($sock, $readySet, true)) {
					continue;
				}
				// On Linux, refused non-blocking loopback connects also report writable;
				// confirm an active peer socket before counting the worker as online.
				$peer = @stream_socket_get_name($sock, true);
				if ($peer !== false && $peer !== '') {
					$onlineFlags[$idx] = true;
					$latencies[$idx] = max(1, (int) round(($now - $startedAt[$idx]) * 1000));
				}
				@fclose($sock);
				unset($sockets[$idx]);
			}
		}

		foreach ($sockets as $sock) {
			@fclose($sock);
		}

		$results = [];
		$onlineCount = 0;
		foreach ($targets as $idx => $t) {
			$online = $onlineFlags[$idx];
			if ($online) {
				$onlineCount++;
			}
			$results[] = [
				'name' => $t['name'],
				'service' => $t['service'],
				'tier' => $t['tier'],
				'port' => (int) $t['port'],
				'max_cores' => $t['max_cores'] ?? null,
				'online' => $online,
				'latency_ms' => $online ? $latencies[$idx] : null,
			];
		}

		return [
			'online_count' => $onlineCount,
			'total_count' => $count,
			'nodes' => $results,
		];
	}

	/**
	 * Deterministic prefixed SHA-256 digest for opaque bearer/recovery/verification tokens at rest.
	 */
	public static function hashOpaqueToken(string $token): string {
		return 'sha256:' . hash('sha256', $token);
	}

	/**
	 * Return true when a stored string matches our versioned encrypted envelope marker.
	 */
	public static function isEncryptedEnvelope(string $value): bool {
		return (bool) preg_match('/\Aenc:v\d+:/i', ltrim($value));
	}

	/**
	 * Neutralize spreadsheet formula (DDE) injection for text cells while preserving
	 * signed numeric values unchanged for downstream statistical/ML tools (SEC-27).
	 */
	public static function neutralizeCsvCell($value) {
		if (!is_string($value) || $value === '') {
			return $value;
		}
		$first = $value[0];
		if ($first === '=' || $first === '+' || $first === '-' || $first === '@' || $first === "\t" || $first === "\r") {
			if (preg_match('/\A[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?\z/', trim($value))) {
				return $value;
			}
			return "'" . $value;
		}
		return $value;
	}

	/**
	 * Validate an outbound HTTPS endpoint URL and deny loopback/private/link-local/reserved IPs (SEC-29).
	 */
	public static function validateExternalHttpsUrl(string $url): bool {
		$trimmed = trim($url);
		if ($trimmed === '' || strlen($trimmed) > 512) {
			return false;
		}
		$parts = parse_url($trimmed);
		if (!is_array($parts)) {
			return false;
		}
		$scheme = isset($parts['scheme']) ? strtolower((string) $parts['scheme']) : '';
		if ($scheme !== 'https') {
			return false;
		}
		if (isset($parts['user']) || isset($parts['pass'])) {
			return false;
		}
		$host = isset($parts['host']) ? trim((string) $parts['host'], '[]') : '';
		if ($host === '' || strtolower($host) === 'localhost' || substr(strtolower($host), -6) === '.local') {
			return false;
		}
		if (filter_var($host, FILTER_VALIDATE_IP)) {
			return filter_var($host, FILTER_VALIDATE_IP, FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE) !== false;
		}
		$ips = @gethostbynamel($host);
		$aaaa = function_exists('dns_get_record') ? @dns_get_record($host, DNS_AAAA) : false;
		$allIps = is_array($ips) ? $ips : [];
		if (is_array($aaaa)) {
			foreach ($aaaa as $rec) {
				if (!empty($rec['ipv6'])) {
					$allIps[] = $rec['ipv6'];
				}
			}
		}
		if (count($allIps) === 0) {
			return false;
		}
		foreach ($allIps as $ip) {
			if (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE) === false) {
				return false;
			}
		}
		return true;
	}

	/**
	 * Validate a tar / tar.gz archive and safely extract regular files without invoking a shell.
	 * Rejects symlinks, hardlinks, FIFOs, devices, absolute paths, traversal segments, and zip bombs (SEC-06).
	 *
	 * @return array{ok: bool, files: string[], error: string}
	 */
	public static function safeExtractTar(string $tarBin, string $archivePath, string $destDir, int $maxBytes = 2147483648, int $maxFiles = 500): array {
		if (!is_file($archivePath) || is_link($archivePath)) {
			return ['ok' => false, 'files' => [], 'error' => 'Archive missing or invalid'];
		}
		$runProc = static function (array $cmd): array {
			$descriptors = [
				0 => ['pipe', 'r'],
				1 => ['pipe', 'w'],
				2 => ['pipe', 'w'],
			];
			$proc = @proc_open($cmd, $descriptors, $pipes, null, null, ['bypass_shell' => true]);
			if (!is_resource($proc)) {
				return ['code' => -1, 'stdout' => '', 'stderr' => 'proc_open failed'];
			}
			fclose($pipes[0]);
			$stdout = stream_get_contents($pipes[1]);
			$stderr = stream_get_contents($pipes[2]);
			fclose($pipes[1]);
			fclose($pipes[2]);
			$code = proc_close($proc);
			return ['code' => (int) $code, 'stdout' => (string) $stdout, 'stderr' => (string) $stderr];
		};

		$listRes = $runProc([$tarBin, '-tvf', $archivePath]);
		if ($listRes['code'] !== 0) {
			return ['ok' => false, 'files' => [], 'error' => 'Failed to inspect archive'];
		}

		$lines = preg_split('/\r\n|\r|\n/', trim($listRes['stdout']));
		$fileCount = 0;
		$totalBytes = 0;
		$expectedRelFiles = [];
		foreach ($lines as $line) {
			if ($line === '') {
				continue;
			}
			$fileCount++;
			if ($fileCount > $maxFiles) {
				return ['ok' => false, 'files' => [], 'error' => 'Archive exceeds maximum entry count'];
			}
			$typeChar = $line[0];
			if ($typeChar !== '-' && $typeChar !== 'd') {
				return ['ok' => false, 'files' => [], 'error' => 'Archive contains disallowed entry type'];
			}
			// GNU tar -tvf format: <mode> <owner/group> <size> <YYYY-MM-DD> <HH:MM> <name>
			if (!preg_match('/\A[-d][rwxstST-]{9}[.+@]?\s+\S+\s+(\d+)\s+\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?\s+(.+)\z/', $line, $m)) {
				return ['ok' => false, 'files' => [], 'error' => 'Unrecognized archive entry listing'];
			}
			$size = (int) $m[1];
			$name = $m[2];
			if ($size < 0 || $totalBytes + $size > $maxBytes) {
				return ['ok' => false, 'files' => [], 'error' => 'Archive exceeds maximum extracted size'];
			}
			$totalBytes += $size;
			if (
				$name === '' ||
				$name[0] === '/' ||
				strpos($name, '\\') !== false ||
				strpos($name, "\0") !== false ||
				strpos($name, ' -> ') !== false ||
				preg_match('/(?:^|\/)\.\.(?:\/|$)/', $name)
			) {
				return ['ok' => false, 'files' => [], 'error' => 'Archive contains unsafe path'];
			}
			if ($typeChar === '-') {
				$cleanRel = ltrim(preg_replace('/\A\.\//', '', $name), '/');
				if ($cleanRel !== '') {
					$expectedRelFiles[] = $cleanRel;
				}
			}
		}

		if (!is_dir($destDir) && !@mkdir($destDir, 0700, true) && !is_dir($destDir)) {
			return ['ok' => false, 'files' => [], 'error' => 'Failed to create extraction directory'];
		}
		@chmod($destDir, 0700);
		$realDest = realpath($destDir);
		if ($realDest === false) {
			return ['ok' => false, 'files' => [], 'error' => 'Invalid extraction directory'];
		}

		$extRes = $runProc([$tarBin, '-xf', $archivePath, '-C', $realDest, '--no-same-owner', '--no-same-permissions', '--no-overwrite-dir']);
		if ($extRes['code'] !== 0) {
			return ['ok' => false, 'files' => [], 'error' => 'Failed to extract archive'];
		}

		$verifiedFiles = [];
		$iter = new \RecursiveIteratorIterator(
			new \RecursiveDirectoryIterator($realDest, \FilesystemIterator::SKIP_DOTS),
			\RecursiveIteratorIterator::SELF_FIRST
		);
		foreach ($iter as $entry) {
			$entryPath = $entry->getPathname();
			if (is_link($entryPath)) {
				@unlink($entryPath);
				return ['ok' => false, 'files' => [], 'error' => 'Symlink detected in extracted archive'];
			}
			$realEntry = realpath($entryPath);
			if ($realEntry === false || strpos($realEntry, $realDest . DIRECTORY_SEPARATOR) !== 0) {
				return ['ok' => false, 'files' => [], 'error' => 'Extracted entry escaped destination directory'];
			}
			if (is_file($realEntry)) {
				@chmod($realEntry, 0600);
				$verifiedFiles[] = $realEntry;
			}
		}

		// Preserve tar entry ordering where matched
		$ordered = [];
		$verifiedSet = array_flip($verifiedFiles);
		foreach ($expectedRelFiles as $rel) {
			$cand = realpath($realDest . DIRECTORY_SEPARATOR . $rel);
			if ($cand !== false && isset($verifiedSet[$cand])) {
				$ordered[] = $cand;
				unset($verifiedSet[$cand]);
			}
		}
		foreach (array_keys($verifiedSet) as $rem) {
			$ordered[] = $rem;
		}

		return ['ok' => true, 'files' => $ordered, 'error' => ''];
	}

	/**
	 * Resolve a raw 32-byte encryption key from "base64:..." or 64-char hex format.
	 *
	 * @param string|null $rawKey
	 * @return string|null Binary 32-byte key, or null when missing/invalid.
	 */
	private static function resolveAppKey(?string $rawKey = null): ?string {
		$candidate = $rawKey;
		if ($candidate === null) {
			$cfgVal = self::getSecurityConfig('app_key', null);
			$candidate = is_string($cfgVal) ? $cfgVal : null;
		}
		if ($candidate === null) {
			return null;
		}
		$candidate = trim($candidate);
		if ($candidate === '') {
			return null;
		}

		$bin = false;
		if (strpos($candidate, 'base64:') === 0) {
			$bin = base64_decode(substr($candidate, 7), true);
		} elseif (preg_match('/^[a-fA-F0-9]{64}$/', $candidate)) {
			$bin = hex2bin($candidate);
		}

		if (!is_string($bin) || strlen($bin) !== 32) {
			return null;
		}

		return $bin;
	}

	/**
	 * Check whether a valid 32-byte at-rest encryption key is available.
	 *
	 * @param string|null $rawKey
	 * @return bool
	 */
	public static function hasAppKey(?string $rawKey = null): bool {
		return self::resolveAppKey($rawKey) !== null;
	}

	/**
	 * Encrypt a plaintext string using authenticated AES-256-GCM bound to optional AAD.
	 * Fails closed with RuntimeException when no valid 32-byte key is configured.
	 *
	 * @param string      $plaintext
	 * @param string|null $rawKey
	 * @param string      $aad       Context binding (e.g. "table:col:uid=<id>")
	 * @return string Envelope formatted as "enc:v2:<base64(iv|tag|ciphertext)>".
	 */
	public static function encryptAtRest(string $plaintext, ?string $rawKey = null, string $aad = ''): string {
		$key = self::resolveAppKey($rawKey);
		if ($key === null) {
			throw new \RuntimeException('PANDORA_APP_KEY / default.security.app_key is not configured or invalid (expected 32-byte base64:... or 64-char hex).');
		}

		$iv = random_bytes(12);
		$tag = '';
		$ciphertext = openssl_encrypt($plaintext, 'aes-256-gcm', $key, OPENSSL_RAW_DATA, $iv, $tag, $aad, 16);
		if (!is_string($ciphertext) || strlen($tag) !== 16) {
			throw new \RuntimeException('Failed to encrypt value with AES-256-GCM.');
		}

		return 'enc:v2:' . base64_encode($iv . $tag . $ciphertext);
	}

	/**
	 * Decrypt an "enc:v2:..." AES-256-GCM envelope verifying the supplied AAD context.
	 * Legacy "enc:v1:..." envelopes (without AAD) are rejected unless $allowLegacyV1 is explicitly true.
	 *
	 * @param string      $ciphertext
	 * @param string|null $rawKey
	 * @param string      $aad
	 * @param bool        $allowLegacyV1
	 * @return string|null Plaintext on success, or null if invalid/tampered/unconfigured.
	 */
	public static function decryptAtRest(string $ciphertext, ?string $rawKey = null, string $aad = '', bool $allowLegacyV1 = false): ?string {
		$isV2 = (strpos($ciphertext, 'enc:v2:') === 0);
		$isV1 = ($allowLegacyV1 && strpos($ciphertext, 'enc:v1:') === 0);
		if (!$isV2 && !$isV1) {
			return null;
		}

		$key = self::resolveAppKey($rawKey);
		if ($key === null) {
			return null;
		}

		$raw = base64_decode(substr($ciphertext, 7), true);
		if (!is_string($raw) || strlen($raw) < 28) {
			return null;
		}

		$iv = substr($raw, 0, 12);
		$tag = substr($raw, 12, 16);
		$ct = (strlen($raw) > 28) ? substr($raw, 28) : '';
		$plain = openssl_decrypt($ct, 'aes-256-gcm', $key, OPENSSL_RAW_DATA, $iv, $tag, $isV2 ? $aad : '');

		return ($plain === false) ? null : $plain;
	}

	/**
	 * [crc64Table description]
	 * @return array
	 */
	private function crc64Table() {
		$crc64tab = [];

		// ECMA polynomial
		$poly64rev = (0xC96C5795 << 32) | 0xD7870F42;

		// ISO polynomial
		// $poly64rev = (0xD8 << 56);

		for ($i = 0; $i < 256; $i++) {
			for ($part = $i, $bit = 0; $bit < 8; $bit++) {
				if ($part & 1) {
					$part = (($part >> 1) & ~(0x8 << 60)) ^ $poly64rev;
				} else {
					$part = ($part >> 1) & ~(0x8 << 60);
				}
			}

			$crc64tab[$i] = $part;
		}

		return $crc64tab;
	}

	/**
	 * CRC32 string
	 * Formats:
	 *  crc64('php'); // afe4e823e7cef190
	 *  crc64('php', '0x%x'); // 0xafe4e823e7cef190
	 *  crc64('php', '0x%X'); // 0xAFE4E823E7CEF190
	 *  crc64('php', '%d'); // -5772233581471534704 signed int
	 *  crc64('php', '%u'); // 12674510492238016912 unsigned int
	 * @param  [type] $string [description]
	 * @param  string $format [description]
	 * @return mixed
	 */
	public function crc64($string, $format = '%x') {
		static $crc64tab;

		if ($crc64tab === null) {
			$crc64tab = $this->crc64Table();
		}

		$crc = 0;

		for ($i = 0; $i < strlen($string); $i++) {
			$crc = $crc64tab[($crc ^ ord($string[$i])) & 0xff] ^ (($crc >> 8) & ~(0xff << 56));
		}

		return sprintf($format, $crc);
	}

	/**
	 * [generateRandomString description]
	 * @param  integer $length [description]
	 * @return [type]          [description]
	 */
	public function generateRandomString($length = 10) {
		$characters = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
		$charactersLength = strlen($characters);
		$randomString = '';
		for ($i = 0; $i < $length; $i++) {
			$randomString .= $characters[random_int(0, $charactersLength - 1)];
		}
		return $randomString;
	}

	/**
	 * Check if string starts with some another string
	 * @param  string $haystack
	 * @param  string $needle
	 * @return [type]           [description]
	 */
	public function startsWith($haystack, $needle) {
		$length = strlen($needle);
		return (substr($haystack, 0, $length) === $needle);
	}

	public function utf8ize($data) {
	    if (is_array($data)) {
	        foreach ($data as $key => $value) {
	            $data[$key] = $this->utf8ize($value);
	        }
	    } else if (is_string($data)) {
	        return mb_convert_encoding($data, 'UTF-8', 'UTF-8');
	    }
	    return $data;
	}


	/**
	 * Check if string ends with some another string
	 * @param  string $haystack
	 * @param  string $needle
	 * @return [type]           [description]
	 */
	public function endsWith($haystack, $needle) {
		$length = strlen($needle);

		return $length === 0 ||
			(substr($haystack, -$length) === $needle);
	}
	/**
	 * The directory permissions are affected by the current umask. Set the umask for your webserver,
	 * use PHP's umask function or use the chmod function after the directory has been created.
	 * @param  [type] $path [description]
	 * @return [type]       [description]
	 */
	public function createDirectory($uri) {
		$uri = rtrim((string) $uri, '/');
		if ($uri === '' || strpos($uri, "\0") !== false) {
			return FALSE;
		}
		if (is_dir($uri)) {
			return true;
		}
		if (!@mkdir($uri, 02770, true) && !is_dir($uri)) {
			return FALSE;
		}
		@chmod($uri, 02770);
		return true;
	}

	/**
	 * Recursively deletes directory without following symlinks.
	 * @param  string $dir
	 * @return [type]      [description]
	 */
	public function rrmdir($dir) {
		if (is_dir($dir) && !is_link($dir)) {
			$objects = @scandir($dir);
			if (is_array($objects)) {
				foreach ($objects as $object) {
					if ($object != "." && $object != "..") {
						$full = $dir . "/" . $object;
						if (!is_link($full) && is_dir($full)) {
							$this->rrmdir($full);
						} else {
							@unlink($full);
						}
					}
				}
			}
			if (is_dir($dir) && !is_link($dir)) {
				@rmdir($dir);
			}
		}
	}

	/**
	 * Sanitizes a filename replacing whitespace with dashes
	 *
	 * Removes special characters that are illegal in filenames on certain
	 * operating systems and special characters requiring special escaping
	 * to manipulate at the command line. Replaces spaces and consecutive
	 * dashes with a single dash. Trim period, dash and underscore from beginning
	 * and end of filename.
	 *
	 * @since 2.1.0
	 *
	 * @param string $filename The filename to be sanitized
	 * @return string The sanitized filename
	 */
	public function sanitizeFileName($filename) {
		$special_chars = array("?", "[", "]", "/", "\\", "=", "<", ">", ":", ";", ",", "'", "\"", "&", "$", "#", "*", "(", ")", "|", "~", "`", "!", "{", "}");
		$filename = str_replace($special_chars, '', $filename);

		$filename = preg_replace('/[\s-]+/', '-', $filename);
		$filename = trim($filename, '.-_');

		return strtolower($filename);
	}

	/**
	 * Mode-anchored normalized binomial PMF table for n <= 20000 (exact without underflow).
	 */
	private function binomPmfTable(int $n, float $p): array {
		if ($n <= 0) {
			return [0 => 1.0];
		}
		if ($p <= 0.0) {
			return [0 => 1.0];
		}
		if ($p >= 1.0) {
			return [$n => 1.0];
		}

		$mode = max(0, min($n, (int) floor(($n + 1) * $p)));
		$pmf = [$mode => 1.0];
		$ratioUp = $p / (1.0 - $p);
		$ratioDown = (1.0 - $p) / $p;

		$val = 1.0;
		for ($k = $mode; $k < $n; $k++) {
			$val *= (($n - $k) / ($k + 1)) * $ratioUp;
			if ($val < 1e-300) {
				break;
			}
			$pmf[$k + 1] = $val;
		}

		$val = 1.0;
		for ($k = $mode; $k > 0; $k--) {
			$val *= ($k / ($n - $k + 1)) * $ratioDown;
			if ($val < 1e-300) {
				break;
			}
			$pmf[$k - 1] = $val;
		}

		ksort($pmf, SORT_NUMERIC);
		$sum = array_sum($pmf);
		if ($sum > 0.0) {
			foreach ($pmf as $k => $v) {
				$pmf[$k] = $v / $sum;
			}
		}
		return $pmf;
	}

	/**
	 * Lanczos approximation for ln(Gamma(z)) (lgamma is absent in PHP 8.2).
	 */
	private function logGamma(float $z): float {
		static $cof = [
			676.5203681218851,
			-1259.1392167224028,
			771.32342877765313,
			-176.61502916214059,
			12.507343278686905,
			-0.13857109526572012,
			9.9843695780195716e-6,
			1.5056327351493116e-7,
		];
		if ($z < 0.5) {
			return log(M_PI / sin(M_PI * $z)) - $this->logGamma(1.0 - $z);
		}
		$z -= 1.0;
		$x = 0.99999999999980993;
		foreach ($cof as $i => $c) {
			$x += $c / ($z + $i + 1.0);
		}
		$t = $z + 7.5;
		return 0.5 * log(2.0 * M_PI) + ($z + 0.5) * log($t) - $t + log($x);
	}

	/**
	 * Continued fraction for regularized incomplete beta I_x(a, b) via modified Lentz method.
	 */
	private function betaCf(float $x, float $a, float $b): float {
		$maxIter = 200;
		$eps = 3.0e-14;
		$fpmin = 1.0e-300;

		$qab = $a + $b;
		$qap = $a + 1.0;
		$qam = $a - 1.0;
		$c = 1.0;
		$d = 1.0 - $qab * $x / $qap;
		if (abs($d) < $fpmin) {
			$d = $fpmin;
		}
		$d = 1.0 / $d;
		$h = $d;

		for ($m = 1; $m <= $maxIter; $m++) {
			$m2 = 2 * $m;
			$aa = ($m * ($b - $m) * $x) / (($qam + $m2) * ($a + $m2));
			$d = 1.0 + $aa * $d;
			if (abs($d) < $fpmin) {
				$d = $fpmin;
			}
			$c = 1.0 + $aa / $c;
			if (abs($c) < $fpmin) {
				$c = $fpmin;
			}
			$d = 1.0 / $d;
			$h *= $d * $c;

			$aa = -(($a + $m) * ($qab + $m) * $x) / (($a + $m2) * ($qap + $m2));
			$d = 1.0 + $aa * $d;
			if (abs($d) < $fpmin) {
				$d = $fpmin;
			}
			$c = 1.0 + $aa / $c;
			if (abs($c) < $fpmin) {
				$c = $fpmin;
			}
			$d = 1.0 / $d;
			$del = $d * $c;
			$h *= $del;
			if (abs($del - 1.0) <= $eps) {
				break;
			}
		}
		return $h;
	}

	/**
	 * Regularized incomplete beta function I_x(a, b).
	 */
	private function betaInc(float $x, float $a, float $b): float {
		if ($x <= 0.0) {
			return 0.0;
		}
		if ($x >= 1.0) {
			return 1.0;
		}
		$bt = exp(
			$this->logGamma($a + $b) - $this->logGamma($a) - $this->logGamma($b)
			+ $a * log($x) + $b * log(1.0 - $x)
		);
		if ($x < ($a + 1.0) / ($a + $b + 2.0)) {
			return $bt * $this->betaCf($x, $a, $b) / $a;
		}
		return 1.0 - ($bt * $this->betaCf(1.0 - $x, $b, $a) / $b);
	}

	/**
	 * Exact binomial quantile matching R stats::qbinom(prob, size = n, prob = p).
	 */
	public function binomQbinom(float $prob, int $n, float $p): int {
		if ($n <= 0 || $prob <= 0.0 || $p <= 0.0) {
			return 0;
		}
		if ($prob >= 1.0 || $p >= 1.0) {
			return $n;
		}

		$target = $prob - 1.0e-12;
		if ($n <= 20000) {
			$pmf = $this->binomPmfTable($n, $p);
			$cdf = 0.0;
			foreach ($pmf as $k => $mass) {
				$cdf += $mass;
				if ($cdf >= $target) {
					return (int) $k;
				}
			}
			return $n;
		}

		$lo = 0;
		$hi = $n;
		while ($lo < $hi) {
			$mid = intdiv($lo + $hi, 2);
			$cdf = ($mid >= $n) ? 1.0 : (1.0 - $this->betaInc($p, (float) ($mid + 1), (float) ($n - $mid)));
			if ($cdf >= $target) {
				$hi = $mid;
			} else {
				$lo = $mid + 1;
			}
		}
		return $lo;
	}

	/**
	 * Exact one-sided binomial test P(X >= k) matching R stats::binom.test(k, n, p, "greater")$p.value.
	 */
	public function binomTestGreater(int $k, int $n, float $p): float {
		if ($n <= 0 || $k <= 0) {
			return 1.0;
		}
		if ($k > $n) {
			return 0.0;
		}
		if ($p <= 0.0) {
			return 0.0;
		}
		if ($p >= 1.0) {
			return 1.0;
		}

		if ($n <= 20000) {
			$pmf = $this->binomPmfTable($n, $p);
			$pval = 0.0;
			foreach ($pmf as $i => $mass) {
				if ($i >= $k) {
					$pval += $mass;
				}
			}
			return min(1.0, max(0.0, $pval));
		}

		$pval = $this->betaInc($p, (float) $k, (float) ($n - $k + 1));
		return min(1.0, max(0.0, $pval));
	}

	/**
	 * Compute Combrisson & Jerbi (2015) small-sample statistical chance thresholds for a classification resample.
	 */
	public function computeResampleChanceStats(int $nTest, int $nTrain, int $numClasses, float $majorityClassNIR): ?array {
		if ($nTest < 1 || $numClasses < 2) {
			return null;
		}
		$theoretical = 1.0 / $numClasses;
		$nir = max(0.0, min(1.0, $majorityClassNIR));
		if ($nir <= 0.0) {
			$nir = $theoretical;
		}

		return [
			'nTest' => $nTest,
			'nTrain' => $nTrain,
			'numClasses' => $numClasses,
			'theoreticalChance' => round($theoretical, 6),
			'majorityClassNIR' => round($nir, 6),
			'thresholds' => [
				'theoretical' => [
					'alpha05' => round($this->binomQbinom(0.95, $nTest, $theoretical) / $nTest, 6),
					'alpha01' => round($this->binomQbinom(0.99, $nTest, $theoretical) / $nTest, 6),
					'alpha001' => round($this->binomQbinom(0.999, $nTest, $theoretical) / $nTest, 6),
				],
				'nir' => [
					'alpha05' => round($this->binomQbinom(0.95, $nTest, $nir) / $nTest, 6),
					'alpha01' => round($this->binomQbinom(0.99, $nTest, $nir) / $nTest, 6),
					'alpha001' => round($this->binomQbinom(0.999, $nTest, $nir) / $nTest, 6),
				],
			],
		];
	}
}
