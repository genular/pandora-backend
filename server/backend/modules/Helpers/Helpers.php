<?php
namespace PANDORA\Helpers;

use Monolog\Logger;
use PANDORA\Helpers\Cache;

class Helpers {

    protected $logger;
    protected $cache;

    /** @var array|null */
    private static $securityConfigCache = null;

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
        foreach ($headerDetails as $key => $value) {
            $remapToOriginal[$value["remapped"]] = $value["original"];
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

    public function isConnected() {
        // 1) Check cache first
        $cachedResult = $this->cache->get('pandora.is_connected');
        if ($cachedResult !== false) {
            // We have a cached value that hasn't expired yet
            return $cachedResult;
        }

        // 2) Not cached or expired -> call the real check
        $connected = $this->checkInternet();

        // 3) Store result in cache with a 60s TTL
        $this->cache->set('pandora.is_connected', $connected, 60);

        return $connected;
    }

	public function checkInternet() {
		$status = false;
	    // First try 8.8.8.8 with a 1-second timeout
	    $output = shell_exec("ping -c 1 -W 1 8.8.4.4 2>&1");
	    if (!empty($output) && stripos($output, '1 received') !== false) {
	        $status = true;
	    }

	    // Then fallback to 1.1.1.1
	    $output = shell_exec("ping -c 1 -W 1 1.1.1.1 2>&1");
	    if (!empty($output) && stripos($output, '1 received') !== false) {
	        $status = true;
	    }

	    return $status;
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
	 * [validateCSVFileHeader description]
	 * @param  [type] $filePath
	 * @return [type]           [description]
	 */
	public function validateCSVFileHeader($filePath) {

	    $this->logger->addDebug("==> INFO: PANDORA\Helpers\Helpers\validateCSVFileHeader: filePath: " . $filePath);

	    // Extract path information and file details
	    $this->logger->addDebug("==> Starting path and file details extraction.");
	    $path_parts = pathinfo($filePath);

	    $data = array(
	        'info' => $path_parts,
	        'dirname' => $path_parts['dirname'],
	        'basename' => $path_parts['basename'],
	        'filename' => $path_parts['filename'],
	        'item_type' => (substr($path_parts['filename'], 0, 10) !== "genSysFile") ? 1 : 2,
	        'extension' => isset($path_parts['extension']) ? '.' . strtolower($path_parts['extension']) : '',
	        'mime_type' => mime_content_type($filePath),
	        'filesize' => filesize($filePath),
	        'file_hash' => hash_file('sha256', $filePath),
	        'rows_total' => null,
	        'columns_total' => null,
	        'details' => array("header" => array("original" => "", "formatted" => [])),
	        'message' => []
	    );
	    $this->logger->addDebug("==> File details extracted.");

	    if (file_exists($filePath) && $data['item_type'] === 1 && $data['extension'] === '.csv') {
	        $this->logger->addDebug("==> Valid CSV file confirmed for header check.");

	        // Open the original file for reading and a temporary file for writing
	        $fileHandle = fopen($filePath, 'r');
	        $tempFilePath = $filePath . '.tmp';
	        $tempFileHandle = fopen($tempFilePath, 'w');

	        if ($fileHandle === false || $tempFileHandle === false) {
	            $this->logger->addError("==> Unable to open files for processing.");
	            if ($fileHandle) fclose($fileHandle);
	            if ($tempFileHandle) {
	                fclose($tempFileHandle);
	                @unlink($tempFilePath);
	            }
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
		];

		if (isset($envMap[$key])) {
			$envName = $envMap[$key];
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
	 * Encrypt a plaintext string using authenticated AES-256-GCM.
	 * Fails closed with RuntimeException when no valid 32-byte key is configured.
	 *
	 * @param string      $plaintext
	 * @param string|null $rawKey
	 * @return string Envelope formatted as "enc:v1:<base64(iv|tag|ciphertext)>".
	 */
	public static function encryptAtRest(string $plaintext, ?string $rawKey = null): string {
		$key = self::resolveAppKey($rawKey);
		if ($key === null) {
			throw new \RuntimeException('PANDORA_APP_KEY / default.security.app_key is not configured or invalid (expected 32-byte base64:... or 64-char hex).');
		}

		$iv = random_bytes(12);
		$tag = '';
		$ciphertext = openssl_encrypt($plaintext, 'aes-256-gcm', $key, OPENSSL_RAW_DATA, $iv, $tag, '', 16);
		if (!is_string($ciphertext) || strlen($tag) !== 16) {
			throw new \RuntimeException('Failed to encrypt value with AES-256-GCM.');
		}

		return 'enc:v1:' . base64_encode($iv . $tag . $ciphertext);
	}

	/**
	 * Decrypt an "enc:v1:..." AES-256-GCM envelope.
	 *
	 * @param string      $ciphertext
	 * @param string|null $rawKey
	 * @return string|null Plaintext on success, or null if invalid/tampered/unconfigured.
	 */
	public static function decryptAtRest(string $ciphertext, ?string $rawKey = null): ?string {
		if (strpos($ciphertext, 'enc:v1:') !== 0) {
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
		$plain = openssl_decrypt($ct, 'aes-256-gcm', $key, OPENSSL_RAW_DATA, $iv, $tag);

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

		$chunks = explode('/', $uri);
		// remove first element since its empty
		array_splice($chunks, 0, 1);

		$recursive_paths = [];

		foreach ($chunks as $i => $chunk) {
			$recursive_paths[] = '/' . implode('/', array_slice($chunks, 0, $i + 1));

		}
		$recursive_paths = array_unique($recursive_paths);
		foreach ($recursive_paths as $path) {
			if (!file_exists($path) || !is_dir($path)) {
				if (!mkdir($path, 0777, true)) {
					return FALSE;
				}
				if (!chmod($path, 0777)) {
					return FALSE;
				}
			}
		}

		return true;
	}

	/**
	 * Recursively deletes directory. Remove all files, folders and their sub-folders
	 * @param  string $dir
	 * @return [type]      [description]
	 */
	public function rrmdir($dir) {
		if (is_dir($dir)) {
			$objects = scandir($dir);
			foreach ($objects as $object) {
				if ($object != "." && $object != "..") {
					if (filetype($dir . "/" . $object) == "dir") {
						$this->rrmdir($dir . "/" . $object);
					} else {
						unlink($dir . "/" . $object);
					}

				}
			}
			reset($objects);
			if (is_dir($dir)) {
				rmdir($dir);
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
	 * Copy remote file over HTTP one small chunk at a time.
	 * https://stackoverflow.com/questions/4000483/how-download-big-file-using-php-low-memory-usage
	 *
	 * @param $infile The full URL to the remote file
	 * @param $outfile The path where to save the file
	 */
	public function copyfile_chunked($infile, $outfile) {
		$chunksize = 10 * (1024 * 1024); // 10 Megs
		/**
		 * parse_url breaks a part a URL into it's parts, i.e. host, path,
		 * query string, etc.
		 */
		$parts = parse_url($infile);
		$i_handle = fsockopen($parts['host'], 80, $errstr, $errcode, 5);
		$o_handle = fopen($outfile, 'wb');

		if ($i_handle == false || $o_handle == false) {
			return false;
		}

		if (!empty($parts['query'])) {
			$parts['path'] .= '?' . $parts['query'];
		}

		/**
		 * Send the request to the server for the file
		 */
		$request = "GET {$parts['path']} HTTP/1.1\r\n";
		$request .= "Host: {$parts['host']}\r\n";
		$request .= "User-Agent: Mozilla/5.0\r\n";
		$request .= "Keep-Alive: 115\r\n";
		$request .= "Connection: keep-alive\r\n\r\n";
		fwrite($i_handle, $request);

		/**
		 * Now read the headers from the remote server. We'll need
		 * to get the content length.
		 */
		$headers = array();
		while (!feof($i_handle)) {
			$line = fgets($i_handle);
			if ($line == "\r\n") {
				break;
			}

			$headers[] = $line;
		}

		/**
		 * Look for the Content-Length header, and get the size
		 * of the remote file.
		 */
		$length = 0;
		foreach ($headers as $header) {
			if (stripos($header, 'Content-Length:') === 0) {
				$length = (int) str_replace('Content-Length: ', '', $header);
				break;
			}
		}

		/**
		 * Start reading in the remote file, and writing it to the
		 * local file one chunk at a time.
		 */
		$cnt = 0;
		while (!feof($i_handle)) {
			$buf = '';
			$buf = fread($i_handle, $chunksize);
			$bytes = fwrite($o_handle, $buf);
			if ($bytes == false) {
				return false;
			}
			$cnt += $bytes;

			/**
			 * We're done reading when we've reached the conent length
			 */
			if ($cnt >= $length) {
				break;
			}

		}

		fclose($i_handle);
		fclose($o_handle);
		return $cnt;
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
