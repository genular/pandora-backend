<?php

use Slim\Http\Request;
use Slim\Http\Response;

/**
 * Creates a nested directory structure within the user's space.
 * 
 * This route processes a request to create a hierarchical directory structure based on a given path.
 * The path is specified relative to the user's root directory. Each segment of the path is validated 
 * and created if it does not exist. The operation is performed recursively based on the supplied path segments.
 *
 * @param Request $request The request object, which includes user details and the submitted data.
 * @param Response $response The response object used to return the operation's outcome.
 * @param array $args Arguments passed in the route, including 'submitData' which contains the directory path.
 * @return Response Returns a JSON response indicating the success or failure of the directory creation process.
 */
$app->get('/backend/system/filesystem/create/{submitData:.*}', function (Request $request, Response $response, array $args) {
    // Initialize response variables
    $success = true; // Assume success until a failure occurs
    $data = []; // Prepare an empty data array to potentially hold any response data

    // Access configured services
    $Config = $this->get('Noodlehaus\Config');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');

    // Extract user details from the request
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    // Decode the submitted data to get the directory path
    $submitData = false;
    if (isset($args['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
    }

    $directoryPath = null;
    if ($submitData && isset($submitData['directoryPath'])) {
        $directoryPath = $submitData['directoryPath'];
    }

    if ($directoryPath) {
        // Split the path into segments to process each directory in the hierarchy
        $directorySegments = explode("/", $directoryPath);
        $fullPath = "";

        foreach ($directorySegments as $subdirectory) {
            // Construct the full path incrementally to ensure each segment exists
            $fullPath = trim($fullPath . "/" . $subdirectory, "/");

            // Check if the current segment directory exists, create if not
            if (!$UsersFiles->isDirectory($user_id, $fullPath)) {
                if (!$UsersFiles->createDirectory($user_id, $fullPath)) {
                    // If creation failed, update success flag and break out of the loop
                    $success = false;
                    $data['error'] = "Failed to create directory at path: $fullPath";
                    break;
                }
            }
        }
    } else {
        // No directory path was provided in the request
        $success = false;
        $data['error'] = "No directory path provided.";
    }

    // Return the success status and any message or data
    return $response->withJson(["success" => $success, "message" => $data]);
});


/**
 * Processes file uploads, handling both single and chunked uploads.
 *
 * This endpoint supports uploading files directly or in chunks for large files. It processes uploaded files,
 * validates CSV headers, renames files for standardization, compresses them, and uploads to a specified storage path.
 * Successful uploads are recorded in the database with details accessible to the user. The function handles file
 * validation, chunk assembly for resumable uploads, and cleanup of temporary files.
 *
 * @param Request $request The request object, including uploaded files and additional data like chunk identifiers.
 * @param Response $response The response object for sending back the upload result.
 * @param array $args Unused in this function but required by the route definition.
 * 
 * @return Response JSON response indicating the success of the upload and details of the uploaded file.
 */
$app->post('/backend/system/filesystem/upload', function (Request $request, Response $response, array $args) {
	$uploadStart = microtime(true);
	$success = false;
	$message = array();
	$uploadDiagnostics = null;

	$Config = $this->get('Noodlehaus\Config');
	$FileSystem = $this->get('PANDORA\System\FileSystem');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');
	$ResumableUpload = $this->get('PANDORA\System\ResumableUpload');

	$Helpers = $this->get('PANDORA\Helpers\Helpers');
	/** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
	$UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$post = $request->getParsedBody();
	$uploadedFiles = $request->getUploadedFiles();

	$estBytes = 0;
	if (is_array($post) && isset($post['dztotalfilesize']) && is_numeric($post['dztotalfilesize'])) {
		$estBytes = max(0, (int) $post['dztotalfilesize']) * 3;
	} elseif (!empty($_FILES)) {
		foreach ($_FILES as $fCheck) {
			$fSz = isset($fCheck['size']) && is_numeric($fCheck['size']) ? max(0, (int) $fCheck['size']) : 0;
			$fName = strtolower((string) ($fCheck['name'] ?? ''));
			$mult = (substr($fName, -3) === '.gz') ? 5 : 3;
			$estBytes += $fSz * $mult;
		}
	}
	$cap = \PANDORA\System\StorageHealthService::checkWritableCapacity($Config, $estBytes, 'upload');
	if (!$cap['allowed']) {
		return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($cap), 507);
	}

	$uploadPath = "uploads";

	if ($request->getHeader('U-Path')) {
		$rawUploadPath = (string) ($request->getHeader('U-Path')[0] ?? 'uploads');
		$sanitizedUploadPath = \PANDORA\System\FileSystem::sanitizeRelativeSubdir($rawUploadPath);
		if ($sanitizedUploadPath === null) {
			return $response->withJson(['success' => false, 'message' => ['invalid_upload_path']], 400);
		}
		$uploadPath = $sanitizedUploadPath === '' ? 'uploads' : $sanitizedUploadPath;
	}

	$this->get('Monolog\Logger')->debug("PANDORA '/backend/system/filesystem/upload' uploadPath " . $uploadPath);

	if (!empty($_FILES)) {
		foreach ($_FILES as $file) {
			if ($file['error'] !== 0) {
				$message[] = 'file_error_' . $file['error'];
				$this->get('Monolog\Logger')->warning("PANDORA '/backend/system/filesystem/upload' file_error " . $file['error']);
				continue;
			}
			if (!$file['tmp_name']) {
				$message[] = 'file_error_tmp';
				$this->get('Monolog\Logger')->warning("PANDORA '/backend/system/filesystem/upload' file_error_tmp");
				continue;
			}
			$uploaded_path = $file['tmp_name'];
			$filename = (isset($file['filename'])) ? $file['filename'] : $file['name'];
			if ($ResumableUpload->parseAllowedFilename((string) $filename) === false) {
				return $response->withJson(['success' => false, 'message' => ['unsupported_file_type']], 400);
			}
			// Check if chunk upload
			if (isset($post['dzuuid'])) {
				$chunks_res = $ResumableUpload->resumableUpload($uploaded_path, $filename, $post, (int) $user_id);
				if (!empty($chunks_res['storageError']) && is_array($chunks_res['storageError'])) {
					return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($chunks_res['storageError']), 507);
				}
				if (!empty($chunks_res['errors'])) {
					return $response->withJson(['success' => false, 'message' => $chunks_res['errors']], 400);
				}
				if ($chunks_res['final'] === true) {
					// Last chunk uploaded and file constructed
					$success = true;
					$uploaded_path = $chunks_res['path'];
					$message[] = 'upload_success_chunks';
				}
			} else {
				// File is not chunk is complete file
				$uploaded_path = $ResumableUpload->moveUploadedFile($uploaded_path, $filename, (int) $user_id);
				if ($uploaded_path !== false) {
					$success = true;
					$message[] = 'upload_success_whole';
				} else {
					$storageErr = $ResumableUpload->getLastStorageCheck();
					if (is_array($storageErr) && empty($storageErr['allowed'])) {
						return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($storageErr), 507);
					}
					return $response->withJson(['success' => false, 'message' => $ResumableUpload->getErrors()], 400);
				}
			}
		}
	}

    if ($success === true) {
        $stageSubDir = null;
        $renamed_path = null;
        $gzipped_path = null;

        if (is_string($uploaded_path) && $uploaded_path !== '') {
            $candParent = dirname($uploaded_path);
            if (strpos(basename($candParent), 'stage_') === 0) {
                $stageSubDir = $candParent;
            } else {
                $stageSubDir = \PANDORA\Helpers\Helpers::resolveRuntimePath(
                    $this->get('Noodlehaus\Config'),
                    'uploads/u_' . (int) $user_id . '/stage_' . bin2hex(random_bytes(8))
                );
                $stagedTarget = $stageSubDir . DIRECTORY_SEPARATOR . basename($uploaded_path);
                if (@rename($uploaded_path, $stagedTarget)) {
                    $uploaded_path = $stagedTarget;
                }
            }
        }

        try {
            // Step 1: Validate File Header and Rename Columns (disallow user genSysFile spoofing, SEC-06)
            $details = $Helpers->validateCSVFileHeader($uploaded_path, false);

            if (is_array($details) && count($details["message"]) === 0) {
                $rowsCount = isset($details['rows_total']) ? (int) $details['rows_total'] : null;
                $colsCount = isset($details['columns_total']) ? (int) $details['columns_total'] : null;
                $this->get('Monolog\Logger')->info(sprintf(
                    "Validated uploaded CSV '%s' (%s rows x %s cols)",
                    $details['basename'] ?? 'file',
                    $rowsCount ?? '?',
                    $colsCount ?? '?'
                ));

                // Step 2: Rename the file to hash-based standard inside unique per-request staging subdir
                $renamed_path = $Helpers->renamePathToHash($details);
                if ($renamed_path === false) {
                    $success = false;
                    $message = "Error staging uploaded file.";
                } else {
                    // Step 3: Compress the file if it is a CSV
                    if ($details['extension'] === ".csv") {
                        $gzipped_path = $Helpers->compressPath($renamed_path);
                    } else {
                        $gzipped_path = $renamed_path;
                    }

                    // Step 4: Upload compressed file (and sibling column catalogs if present) to the storage
                    try {
                        $remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, $uploadPath, false, $details);
                    } catch (\Exception $e) {
                        $this->get('Monolog\Logger')->error("PANDORA '/backend/system/filesystem/upload' Error during file upload: " . $e->getMessage());
                        $UserActivityLogger->log(
                            (int) $user_id,
                            'api-backend',
                            'ERROR',
                            'Dataset storage upload failed: ' . $e->getMessage(),
                            isset($filename) ? (string) $filename : 'Dataset Upload',
                            (int) round((microtime(true) - $uploadStart) * 1000),
                            'workspace.upload.error'
                        );
                        return $response->withJson(["success" => false, "message" => "Error during file upload."]);
                    }

                    // Step 5: Insert file reference to the database
                    $file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);

                    $file_details = false;
                    if ($file_id) {
                        // Step 6: Fetch file details
                        $file_details = $UsersFiles->getFileDetails($file_id, ["id", "size", "display_filename", "extension", "mime_type", "item_type"], true);
                    }

                    if ($file_details !== false) {
                        $message = array(
                            "id" => $file_details["id"],
                            "size" => $file_details["size"],
                            "display_filename" => $file_details["display_filename"],
                            "extension" => $file_details["extension"],
                            "mime_type" => $file_details["mime_type"],
                            "item_type" => $file_details["item_type"],
                        );
                        $dispName = $file_details["display_filename"] . $file_details["extension"];
                        $sizeBytes = isset($details['filesize']) ? (int) $details['filesize'] : (int) $file_details["size"];
                        $sizeTxt = $sizeBytes >= 1048576
                            ? sprintf('%.2f MB', $sizeBytes / 1048576.0)
                            : sprintf('%.1f KB', max(0.1, $sizeBytes / 1024.0));
                        $dimTxt = ($rowsCount !== null && $colsCount !== null)
                            ? sprintf('%d samples x %d columns, ', $rowsCount, $colsCount)
                            : '';
                        $UserActivityLogger->log(
                            (int) $user_id,
                            'api-backend',
                            'SUCCESS',
                            sprintf('Uploaded & profiled dataset "%s" (#%d) — %s%s', $dispName, (int) $file_details["id"], $dimTxt, $sizeTxt),
                            $dispName,
                            (int) round((microtime(true) - $uploadStart) * 1000),
                            'workspace.upload.done'
                        );
                    } else {
                        $this->get('Monolog\Logger')->error("PANDORA '/backend/system/filesystem/upload' Failed to retrieve file details for file ID: " . $file_id);
                        $success = false;
                        $message = "Failed to retrieve file details.";
                    }
                }
            } else {
                $success = false;
                $message = is_array($details) ? $details["message"] : ["file_processing_error"];
                if (isset($uploaded_path) && is_string($uploaded_path) && is_file($uploaded_path)) {
                    $rejExt = strtolower((string) pathinfo(isset($filename) ? (string) $filename : $uploaded_path, PATHINFO_EXTENSION));
                    if (in_array($rejExt, ['csv', 'tsv', 'txt'], true)) {
                        try {
                            $doctor = new \PANDORA\System\CsvDoctorService();
                            $fullDiag = $doctor->inspectFile($uploaded_path);
                            $uploadDiagnostics = [
                                'summary_text' => $fullDiag['summary_text'],
                                'detected_delimiter' => $fullDiag['detected_delimiter'],
                                'detected_skip_rows' => $fullDiag['detected_skip_rows'],
                                'encoding' => $fullDiag['encoding'],
                                'cols_total' => $fullDiag['cols_total'],
                                'rows_total' => $fullDiag['rows_total'],
                                'blocking' => $fullDiag['blocking'],
                            ];
                        } catch (\Throwable $e) {
                            $this->get('Monolog\Logger')->debug("PANDORA '/backend/system/filesystem/upload' CsvDoctorService inspect failed: " . $e->getMessage());
                        }
                    }
                }
                $this->get('Monolog\Logger')->warning("PANDORA '/backend/system/filesystem/upload' File header validation failed. Details: " . json_encode($message));
                $UserActivityLogger->log(
                    (int) $user_id,
                    'api-backend',
                    'WARN',
                    'Rejected uploaded file — CSV header validation failed (' . implode(', ', (array) $message) . '; ensure comma-delimited CSV with >= 3 columns)',
                    isset($filename) ? (string) $filename : 'Dataset Upload',
                    (int) round((microtime(true) - $uploadStart) * 1000),
                    'workspace.upload.rejected'
                );
            }
        } finally {
            $tmpCleanup = [$uploaded_path, $renamed_path, $gzipped_path];
            if (isset($details) && is_array($details)) {
                $tmpCleanup[] = $details['catalog_rds_local'] ?? null;
                $tmpCleanup[] = $details['catalog_tsv_local'] ?? null;
            }
            foreach ($tmpCleanup as $tmpP) {
                if (is_string($tmpP) && $tmpP !== '' && (is_file($tmpP) || is_link($tmpP))) {
                    @unlink($tmpP);
                }
            }
            if (is_string($stageSubDir) && strpos(basename($stageSubDir), 'stage_') === 0 && is_dir($stageSubDir) && !is_link($stageSubDir)) {
                $Helpers->rrmdir($stageSubDir);
            }
        }
    }


	$uploadResponse = ["success" => $success, "message" => $message];
	if ($uploadDiagnostics !== null) {
		$uploadResponse["diagnostics"] = $uploadDiagnostics;
	}
	return $response->withJson($uploadResponse);

});

/**
 * Creates a new directory within the specified current directory for a user.
 * 
 * This route decodes the submitted data to determine the current directory and 
 * the name of the subdirectory to be created. It then constructs the directory 
 * details, including generating a unique basename via hashing, and attempts to 
 * insert a reference to this new directory into the database.
 *
 * @param Request $request The request object, containing the decoded JWT user details.
 * @param Response $response The response object used to return a JSON response.
 * @param array $args Arguments passed in the route, including encoded 'submitData'.
 *
 * @return Response Returns a JSON response indicating the success or failure of the directory creation.
 */
$app->get('/backend/system/filesystem/directory-create/{submitData:.*}', function (Request $request, Response $response, array $args) {
    // Initial success and message variables
    $success = true;
    $message = false;

    // Retrieve configuration and UsersFiles service
    $Config = $this->get('Noodlehaus\Config');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');

    // Extract user details from the request attribute
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    // Decode the submitted data
    $submitData = false;
    if (isset($args['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
    }

    // Extract and strictly validate current and subdirectory names (SEC-12)
    $rawCurrent = isset($submitData['currentDirectory']) ? (string) $submitData['currentDirectory'] : '';
    $rawSub = isset($submitData['subDirectory']) ? (string) $submitData['subDirectory'] : '';
    $currentDirectory = \PANDORA\System\FileSystem::sanitizeRelativeSubdir($rawCurrent);
    if ($currentDirectory === '') {
        $currentDirectory = 'uploads';
    }
    $subDirectory = \PANDORA\System\FileSystem::sanitizeRelativeSubdir($rawSub);
    if (
        $currentDirectory === null ||
        $subDirectory === null || $subDirectory === '' ||
        strpos($subDirectory, '/') !== false
    ) {
        return $response->withJson(["success" => false, "message" => "Invalid directory name."], 400);
    }

    // Prepare the directory details for database insertion
    $details = [
        'item_type' => 3, // Indicator of a directory type
        'basename' => md5($subDirectory), // Unique identifier
        'filename' => $subDirectory, // Directory name
        'filesize' => null, // Not applicable for directories
        'extension' => "directory", // Custom extension indicating a directory
        'mime_type' => "text/plain", // Generic MIME type
        'file_hash' => null, // Not applicable for directories
        'details' => [] // Additional details, if any
    ];

    // Construct the jailed remote path for the new directory
    $remote_path = "users/" . (int) $user_id . "/" . $currentDirectory . "/" . $subDirectory;

    // Attempt to insert the directory reference into the database
    $message = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);
    if ($message && $subDirectory) {
        $this->get('PANDORA\System\UserActivityLogger')->log(
            (int) $user_id,
            'api-backend',
            'INFO',
            'Created workspace folder "' . $subDirectory . '"',
            'Files',
            null,
            'workspace.folder.created'
        );
    }

    // Return the operation result
    return $response->withJson(["success" => $success, "message" => $message]);
});


/**
 * Route to preview the first N lines of a CSV file.
 * 
 * This route fetches file details based on a provided file ID, downloads the file,
 * and returns a preview of its contents. It supports pagination and remaps column
 * headers from their stored representation to the original column names as defined
 * in the file's metadata.
 *
 * @param Request $request The request object.
 * @param Response $response The response object.
 * @param array $args Arguments passed in the route, including encoded 'submitData'.
 *
 * @return Response Returns a JSON response containing the preview data or an error message.
 */
$app->get('/backend/system/filesystem/preview-file/{submitData:.*}', function (Request $request, Response $response, $args) use ($app) {
    // Inject required services
    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');

    // Attempt to decode the submitted data
    $submitData = false;
    if (isset($args['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
    }

    // Validate the presence of the file ID in the request
    $fileId = $submitData['selectedFile']['fileId'] ?? false;
    if (!$fileId) {
        // Respond with an error if file ID is missing
        return $response->withJson(['success' => false, 'message' => 'File ID is missing.'], 400);
    }

    $user_details = $request->getAttribute('user');
    $callerUid = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');
    if (!$AdminService->isGlobalAdmin($callerUid) && !$UsersFiles->isOwner($callerUid, (int) $fileId)) {
        return $response->withJson(['success' => false, 'message' => 'Access denied for requested file.'], 403);
    }

    // Retrieve file details using the provided file ID
    $details = $UsersFiles->getFileDetails($fileId, ["id", "file_path", "details", "catalog_path"], true);
    if (!$details || !isset($details["file_path"])) {
        // Respond with an error if file details could not be retrieved
        return $response->withJson(['success' => false, 'message' => 'File details not found.'], 404);
    }

    // Download the file for processing
    $filePath = $FileSystem->downloadFile($details["file_path"]);
    if (!$filePath) {
        // Respond with an error if the file could not be downloaded
        return $response->withJson(['success' => false, 'message' => 'Failed to download file.'], 500);
    }

    // Set up clamped pagination variables (SEC-22)
    $currentPage = max(1, min(100000, (int) ($submitData['page'] ?? 1)));
    $linesPerPage = max(1, min(200, (int) ($submitData['rows'] ?? 100)));
    $offset = ($currentPage - 1) * $linesPerPage;

    // Obtain header mapping for first 50 original column names (O(1) via preview fast path)
    $headerMapping = $UsersFiles->getFileHeaderCatalog($details, ['limit' => 50, 'asMapByRemapped' => true]);

    // Initialize data collection
    $data = [];
    $rowCount = 0;

    // Open and process the CSV file
    if (($handle = fopen($filePath, "r")) !== FALSE) {
        // Read and remap headers to their original names
        $headers = fgetcsv($handle);
        if (!$headers) {
            // Respond with an error if headers could not be read
            return $response->withJson(['success' => false, 'message' => 'Failed to read headers from file.'], 500);
        }
        
        // Apply header remapping
        $headers = array_map(function($header) use ($headerMapping) {
            return $headerMapping[$header] ?? $header;
        }, array_slice($headers, 0, 50));

        // Skip rows to reach the desired offset for pagination
        while ($offset-- > 0 && fgetcsv($handle) !== FALSE) {}

        // Collect the required number of lines of data
        while (($row = fgetcsv($handle)) !== FALSE && $rowCount < $linesPerPage) {
            $rowData = array_slice($row, 0, 50);
            if (count($headers) == count($rowData)) {
                $data[] = array_combine($headers, $rowData);
            }
            $rowCount++;
        }
        fclose($handle);

        // Prepare the successful response body
        $responseBody = ['success' => true, 'message' => $data];
    } else {
        // Respond with an error if the file could not be opened
        $responseBody = ['success' => false, 'message' => 'Unable to open file for reading.'];
    }

    // Return the processed data or an error message in JSON format
    return $response->withJson($responseBody, 200);
});

/**
 * Handles the upload of a local file to a temporary server location and then processes it.
 *
 * This endpoint receives a local file path and a new file name, copies the file to a temporary directory,
 * and processes it for upload. The process includes validation of the CSV file header, renaming the file
 * for standardization, compressing it, and finally uploading the compressed file to a storage solution.
 * Successful operations update the database with the new file's details. The response triggers a browser
 * action to close the window, signaling the end of the upload process.
 *
 * @param Request $request The request object, containing `local_file_path` and `new_file_name`, both base64 encoded.
 * @param Response $response The response object for signaling the upload's completion to the client.
 * @param array $args Contains `local_file_path` and `new_file_name`, detailing the file to upload and its new name.
 * 
 * @return Response Triggers a browser action to close the window, indicating the end of the process.
 */
/**
 * Legacy raw-path GET local-upload retired (SEC-11). Use POST /backend/system/filesystem/local-upload with objectHash.
 */
$app->get('/backend/system/filesystem/local-upload/{local_file_path:.*}/{new_file_name:.*}', function (Request $request, Response $response, array $args) {
	return $response->withJson([
		'success' => false,
		'message' => ['Direct path upload via GET is disabled. Use POST /backend/system/filesystem/local-upload with an authorized objectHash.'],
	], 405);
});

/**
 * Streams a short-lived, per-user staged file outside webroot registered in download_tokens (SEC-01).
 */
$app->get('/backend/system/filesystem/fetch-download/{token:[a-fA-F0-9]{48,128}}', function (Request $request, Response $response, array $args) {
	$Config = $this->get('Noodlehaus\Config');
	$Medoo = $this->get('Medoo\Medoo');
	$FileSystem = $this->get('PANDORA\System\FileSystem');

	$user_details = $request->getAttribute('user');
	$user_id = (int) ($user_details['user_id'] ?? 0);
	$rawToken = isset($args['token']) ? trim((string) $args['token']) : '';
	if ($user_id <= 0 || !preg_match('/\A[a-fA-F0-9]{48,128}\z/', $rawToken)) {
		return $response->withJson(['success' => false, 'message' => 'Not found'], 404);
	}

	\PANDORA\System\AuthSecurityService::ensureSchema($Medoo->pdo);
	$FileSystem->pruneExpiredDownloadTokens();

	$stmt = $Medoo->pdo->prepare(
		"SELECT file_path, download_name, mime_type
		 FROM download_tokens
		 WHERE token_hash = :th
		   AND uid = :uid
		   AND expires_at > NOW()
		 LIMIT 1"
	);
	$stmt->execute([
		':th' => hash('sha256', $rawToken),
		':uid' => $user_id,
	]);
	$row = $stmt->fetch(\PDO::FETCH_ASSOC);
	if (!is_array($row) || empty($row['file_path'])) {
		return $response->withJson(['success' => false, 'message' => 'Download link expired or not found'], 404);
	}

	$downloadsRoot = realpath(\PANDORA\Helpers\Helpers::resolveRuntimePath($Config, 'downloads'));
	$dataRoot = realpath((string) $Config->get('default.storage.local.data_path', ''));
	$candidate = (string) $row['file_path'];
	if (is_link($candidate) || !is_file($candidate)) {
		return $response->withJson(['success' => false, 'message' => 'File not found'], 404);
	}
	$realFile = realpath($candidate);
	$inDownloads = ($realFile !== false && $downloadsRoot !== false && strpos($realFile, $downloadsRoot . DIRECTORY_SEPARATOR) === 0);
	$inData = ($realFile !== false && $dataRoot !== false && strpos($realFile, $dataRoot . DIRECTORY_SEPARATOR) === 0);
	if (!$inDownloads && !$inData) {
		return $response->withJson(['success' => false, 'message' => 'Access denied'], 403);
	}

	$fh = @fopen($realFile, 'rb');
	if ($fh === false) {
		return $response->withJson(['success' => false, 'message' => 'Unable to read file'], 500);
	}
	$safeName = \PANDORA\System\FileSystem::sanitizeDownloadFilename((string) ($row['download_name'] ?? 'download.tar.gz'));
	$fileSize = @filesize($realFile);
	$stream = new \Slim\Http\Stream($fh);
	$resp = $response
		->withHeader('Content-Type', 'application/octet-stream')
		->withHeader('Content-Disposition', 'attachment; filename="' . $safeName . '"')
		->withHeader('X-Content-Type-Options', 'nosniff')
		->withHeader('X-Accel-Buffering', 'no')
		->withHeader('Cache-Control', 'private, no-store');
	if (is_int($fileSize) && $fileSize >= 0) {
		$resp = $resp->withHeader('Content-Length', (string) $fileSize);
	}
	return $resp->withBody($stream);
});

/**
 * Registers a user-owned plots/export CSV artifact (strictly by objectHash verified via temp_artifacts
 * or private uid_<uid> plots_cache subdir) into the caller's workspace (SEC-11).
 */
$app->post('/backend/system/filesystem/local-upload', function (Request $request, Response $response, array $args) {
	$success = false;
	$uploaded_path = false;
	$message = array();
	$details = null;

	$Config = $this->get('Noodlehaus\Config');
	$Medoo = $this->get('Medoo\Medoo');
	$FileSystem = $this->get('PANDORA\System\FileSystem');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');
	$ResumableUpload = $this->get('PANDORA\System\ResumableUpload');
	$Helpers = $this->get('PANDORA\Helpers\Helpers');

	$user_details = $request->getAttribute('user');
	$user_id = (int) ($user_details['user_id'] ?? 0);

	$body = $request->getParsedBody();
	if (!is_array($body)) {
		$raw_body = (string) $request->getBody();
		$decoded = json_decode($raw_body, true);
		$body = is_array($decoded) ? $decoded : array();
	}

	// Ignore raw client local_file_path completely (SEC-11)
	$object_hash = isset($body['objectHash']) ? trim((string) $body['objectHash']) : '';
	if ($object_hash === '' && isset($body['artifactToken'])) {
		$object_hash = trim((string) $body['artifactToken']);
	}
	$new_file_name = '';
	if (isset($body['fileName']) && is_string($body['fileName'])) {
		$new_file_name = trim($body['fileName']);
	} elseif (isset($body['new_file_name']) && is_string($body['new_file_name'])) {
		$new_file_name = trim($body['new_file_name']);
	}

	$notFound = static function () use ($response) {
		return $response->withJson(['success' => false, 'message' => ['artifact_not_found']], 404);
	};

	if ($user_id <= 0 || !preg_match('/\A[A-Za-z0-9._-]{16,128}\z/', $object_hash) || strpos($object_hash, '..') !== false) {
		return $notFound();
	}

	\PANDORA\System\AuthSecurityService::ensureSchema($Medoo->pdo);
	$userPlotsDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($Config, 'plots_cache/uid_' . $user_id);
	$resolvedUserDir = realpath($userPlotsDir);
	$resolved_local = false;

	$stmt = $Medoo->pdo->prepare(
		"SELECT file_path FROM temp_artifacts WHERE object_hash = :h AND uid = :uid AND expires_at > NOW() LIMIT 1"
	);
	$stmt->execute([':h' => $object_hash, ':uid' => $user_id]);
	$artRow = $stmt->fetch(\PDO::FETCH_ASSOC);
	if (is_array($artRow) && !empty($artRow['file_path'])) {
		$cand = (string) $artRow['file_path'];
		if (!is_link($cand) && is_file($cand)) {
			$rc = realpath($cand);
			$plotsRoot = realpath(\PANDORA\Helpers\Helpers::resolveRuntimePath($Config, 'plots_cache'));
			if ($rc !== false && $plotsRoot !== false && strpos($rc, $plotsRoot . DIRECTORY_SEPARATOR) === 0) {
				$resolved_local = $rc;
			}
		}
	} elseif ($resolvedUserDir !== false) {
		$fallbackCand = $resolvedUserDir . DIRECTORY_SEPARATOR . basename($object_hash) . '.csv';
		if (!is_link($fallbackCand) && is_file($fallbackCand)) {
			$mtime = @filemtime($fallbackCand);
			$rc = realpath($fallbackCand);
			if ($rc !== false && strpos($rc, $resolvedUserDir . DIRECTORY_SEPARATOR) === 0 && $mtime !== false && (time() - $mtime) <= 86400) {
				$resolved_local = $rc;
			}
		}
	}

	if ($resolved_local === false) {
		return $notFound();
	}
	$srcExt = strtolower(pathinfo($resolved_local, PATHINFO_EXTENSION));
	if (!in_array($srcExt, ['csv', 'tsv'], true)) {
		return $notFound();
	}

	if ($new_file_name === '') {
		$new_file_name = 'derived_dataset.' . $srcExt;
	}
	$parsedName = $ResumableUpload->parseAllowedFilename($new_file_name);
	if ($parsedName === false || !in_array($parsedName['ext'], ['.csv', '.tsv'], true)) {
		return $response->withJson(['success' => false, 'message' => ['invalid_file_name']], 400);
	}

	$srcSize = max(0, (int) @filesize($resolved_local));
	$cap = \PANDORA\System\StorageHealthService::checkWritableCapacity($Config, $srcSize * 3, 'upload');
	if (!$cap['allowed']) {
		return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($cap), 507);
	}

	$stageDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($Config, 'uploads/u_' . $user_id . '/stage_' . bin2hex(random_bytes(8)));
	$new_full_path = $stageDir . DIRECTORY_SEPARATOR . 'local_up_' . bin2hex(random_bytes(8)) . $parsedName['ext'];
	$uploadedStageDir = null;
	$renamed_path = null;
	$gzipped_path = null;

	try {
		$in = @fopen($resolved_local, 'rb');
		$out = @fopen($new_full_path, 'wb');
		if ($in === false || $out === false) {
			if (is_resource($in)) fclose($in);
			if (is_resource($out)) fclose($out);
			return $response->withJson(['success' => false, 'message' => ['local_file_copy_failed']], 500);
		}
		$copied = stream_copy_to_stream($in, $out, \PANDORA\System\ResumableUpload::MAX_TOTAL_BYTES + 1);
		fclose($in);
		fclose($out);
		if ($copied === false || $copied > \PANDORA\System\ResumableUpload::MAX_TOTAL_BYTES) {
			return $response->withJson(['success' => false, 'message' => ['local_file_copy_failed']], 400);
		}

		$uploaded_path = $ResumableUpload->moveUploadedFile($new_full_path, $parsedName['base'] . $parsedName['ext'], $user_id);
		if ($uploaded_path === false) {
			$storageErr = $ResumableUpload->getLastStorageCheck();
			if (is_array($storageErr) && empty($storageErr['allowed'])) {
				return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($storageErr), 507);
			}
			return $response->withJson(['success' => false, 'message' => ['local_file_copy_failed']], 400);
		}
		if (is_string($uploaded_path) && strpos(basename(dirname($uploaded_path)), 'stage_') === 0) {
			$uploadedStageDir = dirname($uploaded_path);
		}

		$details = $Helpers->validateCSVFileHeader($uploaded_path, false);
		if (is_array($details) && count($details["message"]) === 0) {
			$renamed_path = $Helpers->renamePathToHash($details);
			$gzipped_path = $Helpers->compressPath($renamed_path);
			$remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads", false, $details);
			$file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);
			$file_details = $UsersFiles->getFileDetails($file_id, ["id", "size", "display_filename", "extension", "mime_type", "item_type", "rows_total", "columns_total", "catalog_path"], true);
			if ($file_details !== false) {
				$success = true;
				$message = array(
					"id" => $file_details["id"],
					"size" => $file_details["size"],
					"display_filename" => $file_details["display_filename"],
					"extension" => $file_details["extension"],
					"mime_type" => $file_details["mime_type"],
					"item_type" => $file_details["item_type"],
					"rows_total" => isset($file_details["rows_total"]) ? $file_details["rows_total"] : ($details["rows_total"] ?? null),
					"columns_total" => isset($file_details["columns_total"]) ? $file_details["columns_total"] : ($details["columns_total"] ?? null),
					"catalog_path" => $file_details["catalog_path"] ?? ($details["catalog_path"] ?? null),
				);
				$dispName = $file_details["display_filename"] . $file_details["extension"];
				$dimTxt = (!empty($details['rows_total']) && !empty($details['columns_total']))
					? sprintf(' (%d samples x %d columns)', (int) $details['rows_total'], (int) $details['columns_total'])
					: '';
				$this->get('PANDORA\System\UserActivityLogger')->log(
					$user_id,
					'api-backend',
					'SUCCESS',
					sprintf('Saved derived cohort dataset "%s" (#%d)%s to workspace', $dispName, (int) $file_details["id"], $dimTxt),
					$dispName,
					null,
					'workspace.cohort.saved'
				);
			}
		} else {
			$message = is_array($details) ? $details["message"] : ["file_processing_error"];
		}
	} finally {
		$tmpCleanup = [$new_full_path, $uploaded_path, $renamed_path, $gzipped_path];
		if (isset($details) && is_array($details)) {
			$tmpCleanup[] = $details['catalog_rds_local'] ?? null;
			$tmpCleanup[] = $details['catalog_tsv_local'] ?? null;
		}
		foreach ($tmpCleanup as $tmpP) {
			if (is_string($tmpP) && $tmpP !== '' && (is_file($tmpP) || is_link($tmpP))) {
				@unlink($tmpP);
			}
		}
		foreach ([$uploadedStageDir, $stageDir] as $tmpStageDir) {
			if (is_string($tmpStageDir) && strpos(basename($tmpStageDir), 'stage_') === 0 && is_dir($tmpStageDir) && !is_link($tmpStageDir)) {
				$Helpers->rrmdir($tmpStageDir);
			}
		}
	}

	if (is_array($message)) {
		$message["details"] = (isset($details) && is_array($details) && isset($details["details"])) ? $details["details"] : [];
	}
	return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Lists files and directories for a user with optional sorting.
 *
 * Retrieves a list of files and directories for the authenticated user from a specified directory.
 * The directory and sorting parameters are provided in the `submitData` argument. This argument is
 * a base64 encoded JSON string that may specify the selected directory and sorting preferences.
 * Directories in the response include a calculated size based on the total size of all contained items.
 *
 * @param Request $request The request object, containing user details and optional `submitData`.
 * @param Response $response The response object for sending back the list of files/directories.
 * @param array $args Contains the `submitData` parameter with details like `selectedDirectory` and sorting settings.
 * 
 * @return Response JSON response with `success` status and list of files/directories in `message`.
 */
$app->get('/backend/system/filesystem/list/{submitData:.*}', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = false;

	$Config = $this->get('Noodlehaus\Config');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$submitData = false;
	if (isset($args['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
	}

	$selectedDirectory = "uploads";
	if ($submitData && isset($submitData['selectedDirectory'])) {
		$selectedDirectory = $submitData['selectedDirectory'];
	}

	$sort = "DESC";
	$sort_by = "display_filename";
	if (isset($submitData['settings'])) {

		$sort = $submitData['settings']['sort'] === true ? "ASC" : "DESC";
		$sort_by = $submitData['settings']['sort_by'];
	}

	$include_directories = true;
	$data = $UsersFiles->getAllFilesByUserID($user_id, $selectedDirectory, false, $sort, $sort_by, $include_directories);

	// Remove item if current path is not the root item path
	$selected_directory_prefix = "users/".$user_id."/".$selectedDirectory;

	$directories = [];

	foreach ($data as $item_id => $item){

		$item_directory_prefix = pathinfo($item['file_path'], PATHINFO_DIRNAME);
		if($selected_directory_prefix !== $item_directory_prefix){
			unset($data[$item_id]);
		}
		if($item['item_type'] === "3"){
			$directories[$item['id']] = $item;
		}
	}
	// Loop directories and calculate size of all files inside
	foreach ($directories as $directory_id => $directory){
	 	$directory_data = $UsersFiles->getAllFilesByUserID($user_id, $directory["file_path"], false, $sort, $sort_by, $include_directories);

	 	foreach($directory_data as $item){
	 		$directories[$directory_id]["size"] += $item["size"];
	 	}
	}

	foreach ($data as $item_id => $item){
		if($item['item_type'] === "3"){
			$data[$item_id]["size"] = $directories[$item['id']]["size"];
		}
	}

	$message = [];
	foreach ($data as $item) {
		$message[] = $item;
	}

	return $response->withJson(["success" => $success, "message" =>  $message]);

});

/**
 * Deletes files or directories specified by the client.
 * 
 * This endpoint allows clients to delete files or directories. The client must provide a list of items
 * to be deleted, specified by their IDs and types (file or directory), as part of the `submitData` parameter.
 * The actual deletion process is determined by the item type: individual files are deleted directly, while
 * directories entail a deletion of all contained files. The operation is allowed only if the user initiating
 * the request owns the items.
 *
 * @param Request $request The request object, containing the `submitData` parameter and user details.
 * @param Response $response The response object used to return the operation's outcome.
 * @param array $args Contains the `submitData` parameter, a base64 encoded JSON string representing an array
 *                    with details about the selected files or directories to delete. The `submitData` array
 *                    includes `selectedFiles`, each having a `fileId` and an `item_type` indicating whether
 *                    it's a file (1) or a directory (3).
 * 
 * @return Response Returns a JSON response indicating the success or failure of the deletion operation.
 */

$app->get('/backend/system/filesystem/delete/{submitData:.*}', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = false;

	$FileSystem = $this->get('PANDORA\System\FileSystem');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$submitData = false;
	if (isset($args['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
	}

	if (isset($submitData['selectedFiles']) && is_array($submitData['selectedFiles'])) {
		$expectedPrefix = 'users/' . (int) $user_id . '/';
		$deletionOperations = [];
		$candidateFileIds = [];

		foreach ($submitData['selectedFiles'] as $selectedFilesValue) {
			$fileID = (int) ($selectedFilesValue['fileId'] ?? 0);
			// Always read authoritative item_type and file_path from DB (never trust client item_type, SEC-12)
			$file_details = ($fileID > 0) ? $UsersFiles->getFileDetails($fileID, ["uid", "file_path", "item_type"], false) : false;
			$storedPath = is_array($file_details) ? (string) ($file_details['file_path'] ?? '') : '';
			$pathSafe = ($storedPath !== '' && strpos($storedPath, $expectedPrefix) === 0 && strpos($storedPath, '..') === false && strpos($storedPath, "\0") === false);

			if (is_array($file_details) && isset($file_details["uid"]) && (int) $user_id === (int) $file_details["uid"] && $pathSafe) {
				$fileType = (int) ($file_details["item_type"] ?? 0);
				if ($fileType === 1 || $fileType === 2) {
					$candidateFileIds[$fileID] = $fileID;
					$deletionOperations[] = ['type' => 'file', 'id' => $fileID, 'path' => $storedPath];
				} elseif ($fileType === 3) {
					$selectedDirectory = rtrim($storedPath, '/');
					$data = $UsersFiles->getAllFilesByUserID($user_id, $selectedDirectory, false, "DESC", "id", true);

					foreach ($data as $item_id => $item) {
						$itemPath = (string) ($item['file_path'] ?? '');
						if (strpos($itemPath, $expectedPrefix) !== 0 || strpos($itemPath, '..') !== false) {
							unset($data[$item_id]);
							continue;
						}
						if ((int) $item['item_type'] === 1 || (int) $item['item_type'] === 2) {
							$item_directory_prefix = pathinfo($itemPath, PATHINFO_DIRNAME);
						} elseif ((int) $item['item_type'] === 3) {
							$item_directory_prefix = rtrim($itemPath, '/');
						} else {
							unset($data[$item_id]);
							continue;
						}

						if ($selectedDirectory !== $item_directory_prefix) {
							unset($data[$item_id]);
						} elseif ((int) $item['item_type'] === 1 || (int) $item['item_type'] === 2) {
							$cid = (int) $item['id'];
							if ($cid > 0) {
								$candidateFileIds[$cid] = $cid;
							}
						}
					}
					$deletionOperations[] = ['type' => 'dir', 'items' => array_values($data)];
				} else {
					$deletionOperations[] = ['type' => 'invalid'];
				}
			} else {
				$deletionOperations[] = ['type' => 'denied'];
			}
		}

		if (!empty($candidateFileIds)) {
			$cleanCheckIds = array_values($candidateFileIds);
			$placeholders = implode(',', array_fill(0, count($cleanCheckIds), '?'));
			$pdo = $this->get('Medoo\Medoo')->pdo;
			$activeStmt = $pdo->prepare("
				SELECT COUNT(*)
				FROM dataset_queue dq
				WHERE dq.status IN (1, 3, 4, 8)
				  AND (
				      dq.ufid IN ($placeholders)
				      OR EXISTS (
				          SELECT 1
				          FROM dataset_resamples dr
				          WHERE dr.dqid = dq.id
				            AND (
				                dr.ufid IN ($placeholders)
				                OR dr.ufid_train IN ($placeholders)
				                OR dr.ufid_test IN ($placeholders)
				            )
				      )
				  )
			");
			$activeStmt->execute(array_merge($cleanCheckIds, $cleanCheckIds, $cleanCheckIds, $cleanCheckIds));
			if ((int) $activeStmt->fetchColumn() > 0) {
				return $response->withJson([
					"success" => false,
					"errorCode" => "FILE_IN_ACTIVE_QUEUE",
					"message" => "One or more selected files are actively being processed by a running SIMON task. Pause or cancel the task first before deleting.",
				], 409);
			}
		}

		foreach ($deletionOperations as $op) {
			if ($op['type'] === 'file') {
				$message = $FileSystem->deleteFileByID((int) $op['id'], (string) $op['path']);
				if ($message === false) {
					$success = false;
				}
			} elseif ($op['type'] === 'dir') {
				foreach ($op['items'] as $item) {
					$FileSystem->deleteFileByID((int) $item["id"], (string) $item["file_path"]);
				}
				$message = true;
			} else {
				$message = false;
				$success = false;
			}
		}

		if ($success && count($submitData['selectedFiles']) > 0) {
			$this->get('PANDORA\System\UserActivityLogger')->log(
				(int) $user_id,
				'api-backend',
				'INFO',
				sprintf('Deleted %d workspace item(s)', count($submitData['selectedFiles'])),
				'Files',
				null,
				'workspace.files.deleted'
			);
		}
	}

	return $response->withJson(["success" => $success, "message" => $message]);

});

/**
 * Downloads files related to dataset processing in the PANDORA ML software.
 * 
 * This endpoint allows authenticated users to download files based on the provided submitData.
 * The submitData must include a recordID and downloadType, which determines the source of the files
 * (e.g., queue, resample, models). It fetches file details from the database, generates download links,
 * remaps columns to their original names if necessary, and compresses the files for download.
 * 
 * @param Request $request The SLIM request object containing details of the HTTP request.
 * @param Response $response The SLIM response object for sending back the HTTP response.
 * @param array $args Associative array of route parameters; expects 'submitData' with encoded JSON data.
 * 
 * @return Response Returns a JSON response with success status and messages or download links.
 * 
 * @throws Exception If there's an error in processing, exceptions may be thrown internally but are caught
 *                   and handled by generating an appropriate HTTP response.
 */
$app->get('/backend/system/filesystem/download/{submitData:.*}', function (Request $request, Response $response, array $args) {
    $success = false;
    $message = false;

    // Retrieve services and configurations
    $config = $this->get('Noodlehaus\Config');
    $backend_server_url = $config->get('default.backend.server.url');

    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');

    $DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
    $DatasetResamplesMappings = $this->get('PANDORA\Dataset\DatasetResamplesMappings');
    $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
    $Models = $this->get('PANDORA\Models\Models');

    // Get user details
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $queueID = false;

    // Decode submitData from URL parameters
    $submitData = false;
    if (isset($args['submitData'])) {
        $submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
    }

    if ($submitData && isset($submitData['recordID'])) {
        $downloadIDs = [];
        $recordDetails = [];
        $recordDetailsCopy = [];

        // Retrieve the record ID and download type
        $recordID = $submitData['recordID'];
        $downloadType = $submitData['downloadType'];

        // Fetch record details based on download type
        switch ($downloadType) {
            case 'queue':
                $recordDetails = $DatasetQueue->getDetailsByID($recordID, $user_id);
                if (!is_array($recordDetails) || empty($recordDetails['id'])) {
                    return $response->withJson(["success" => false, "message" => "Access denied or queue not found."], 403);
                }
                $queueID = $recordDetails["id"];
                break;

            case 'resample':
                $recordDetails = $DatasetResamples->getDetailsByID($recordID, $user_id);
                if (!is_array($recordDetails) || empty($recordDetails['queueID'])) {
                    return $response->withJson(["success" => false, "message" => "Access denied or resample not found."], 403);
                }
                $queueID = $recordDetails["queueID"];
                break;

            case 'models':
                $recordDetails = $Models->getDetailsByID($recordID, $user_id);
                if (!is_array($recordDetails) || empty($recordDetails)) {
                    return $response->withJson(["success" => false, "message" => "Access denied or model not found."], 403);
                }
                break;

            case 'userFile':
                // Strictly verify ownership of every requested userFile ID (SEC-08)
                $rawIds = is_array($recordID) ? $recordID : [$recordID];
                $AdminService = $this->get('PANDORA\System\AdminService');
                $isAdmin = $AdminService->isGlobalAdmin((int) $user_id);
                $downloadIDs = [];
                foreach ($rawIds as $rid) {
                    $fid = (int) $rid;
                    if ($fid <= 0 || (!$isAdmin && !$UsersFiles->isOwner((int) $user_id, $fid))) {
                        return $response->withJson(["success" => false, "message" => "Access denied for requested file."], 403);
                    }
                    $downloadIDs[] = $fid;
                }
                if (count($downloadIDs) === 0) {
                    return $response->withJson(["success" => false, "message" => "No valid file IDs provided."], 400);
                }
                break;

            default:
                $success = false;
                $message = "Invalid download type specified.";
                return $response->withJson(["success" => $success, "message" => $message]);
        }

        // If not 'userFile', extract 'ufid's from record details
        if ($downloadType !== 'userFile') {
            // Helper function to extract ufid values
            $extractUfids = function ($details) use (&$downloadIDs, &$recordDetailsCopy, $Helpers) {
                foreach ($details as $key => $value) {
                    if (!is_array($value)) {
                        if ($Helpers->startsWith($key, 'ufid')) {
                            if (!isset($downloadIDs[$value])) {
                                $downloadIDs[$value] = $value;
                                $recordDetailsCopy[$value] = $details;
                            }
                        }
                    } else {
                        foreach ($value as $subKey => $subValue) {
                            if ($Helpers->startsWith($subKey, 'ufid')) {
                                if (!isset($downloadIDs[$subValue])) {
                                    $downloadIDs[$subValue] = $subValue;
                                    $recordDetailsCopy[$subValue] = $details;
                                }
                            }
                        }
                    }
                }
            };

            $extractUfids($recordDetails);
        } else {
            // For 'userFile', populate recordDetailsCopy with file details
            foreach ($downloadIDs as $fileID) {
                $fileDetails = $UsersFiles->getFileDetails($fileID, ["id", "file_path", "display_filename", "extension", "details", "catalog_path"], false);
                if ($fileDetails) {
                    $recordDetailsCopy[$fileID] = $fileDetails;
                }
            }
        }

        // Generate download links
        $downloadLinks = [];
        foreach ($downloadIDs as $fileID) {
            $fileDetails = $UsersFiles->getFileDetails($fileID, ["id", "file_path", "display_filename", "extension", "details", "catalog_path"], false);

            if (isset($fileDetails['file_path'])) {
                $display_filename = $UsersFiles->getDisplayFilename($fileDetails['display_filename'], $fileDetails['extension']);
                $download_filename = str_replace(".tar.gz", "", $display_filename);

                $queueDetails = null;
                $columnMappings = null;

                switch ($downloadType) {
                    case 'resample':
                        $resampleID = $recordDetails['resampleID'] ?? $recordDetailsCopy[$fileID]['resampleID'] ?? null;
                        $download_filename = $resampleID . "_" . $download_filename;
                        $queueDetails = $DatasetQueue->getDetailsByID($queueID, $user_id);
                        $columnMappings = $DatasetResamplesMappings->getMappingsForResample($resampleID);
                        break;

                    case 'queue':
                        $download_filename = $queueID . "_" . $download_filename;
                        $queueDetails = $recordDetailsCopy[$fileID];
                        $columnMappings = false;
                        break;

                    case 'userFile':
                        $queueDetails = $fileDetails;
                        break;

                    case 'models':
                        $queueIDFromModel = $recordDetails['queueID'] ?? $recordDetailsCopy[$fileID]['queueID'] ?? null;
                        $resampleIDFromModel = $recordDetails['resampleID'] ?? $recordDetailsCopy[$fileID]['resampleID'] ?? null;
                        $queueDetails = $DatasetQueue->getDetailsByID($queueIDFromModel, $user_id);
                        $columnMappings = $DatasetResamplesMappings->getMappingsForResample($resampleIDFromModel);
                        break;
                }

                // Download and decompress the file into isolated per-request directory
                $fileInput = $FileSystem->downloadFile($fileDetails['file_path'], $download_filename, false);
                $fileInputDir = is_string($fileInput) && $fileInput !== '' ? dirname($fileInput) : '';

                try {
                    // Remap columns if the file is a CSV and not an RData file
                    if (is_string($fileInput) && is_file($fileInput) && pathinfo($download_filename, PATHINFO_EXTENSION) === "csv") {
                        if (in_array($downloadType, ["queue", "resample", "models"])) {
                            $catalogSource = $fileDetails;
                            if (empty($catalogSource['catalog_path']) && empty($catalogSource['details']['catalog_path']) && !empty($queueDetails['ufid'])) {
                                $catalogSource = (int) $queueDetails['ufid'];
                            }
                            $fileInput = $UsersFiles->remapColumsToOriginal($fileInput, $queueDetails["selectedOptions"] ?? [], $columnMappings, $catalogSource);
                        } elseif ($downloadType === "userFile") {
                            $fileInput = $UsersFiles->remapColumsToOriginal($fileInput, $fileDetails, false, $fileDetails);
                        }
                    }

                    // Compress the file safely into private per-user runtime storage with a short-lived auth token (SEC-01, SEC-04)
                    $download_url = $FileSystem->compressFileOrDirectory($fileInput, $display_filename, (int) $user_id);

                    $localObjectHash = null;
                    if ($download_url !== false && is_string($fileInput) && is_file($fileInput) && !is_link($fileInput)) {
                        if (strtolower(pathinfo($download_filename, PATHINFO_EXTENSION)) === 'csv') {
                            $userPlotsDir = \PANDORA\Helpers\Helpers::resolveRuntimePath($config, 'plots_cache/uid_' . (int) $user_id);
                            $artHash = 'dl_' . bin2hex(random_bytes(20));
                            $artPath = $userPlotsDir . DIRECTORY_SEPARATOR . $artHash . '.csv';
                            if (@copy($fileInput, $artPath)) {
                                @chmod($artPath, 0640);
                                $Medoo = $this->get('Medoo\Medoo');
                                \PANDORA\System\AuthSecurityService::ensureSchema($Medoo->pdo);
                                $insArt = $Medoo->pdo->prepare(
                                    "INSERT INTO temp_artifacts (object_hash, uid, file_path, mime_type, expires_at, created_at)
                                     VALUES (:h, :uid, :fp, 'text/csv', DATE_ADD(NOW(), INTERVAL 3600 SECOND), NOW())"
                                );
                                $insArt->execute([':h' => $artHash, ':uid' => (int) $user_id, ':fp' => realpath($artPath) ?: $artPath]);
                                $localObjectHash = $artHash;
                            }
                        }

                        $linkEntry = [
                            "filename" => \PANDORA\System\FileSystem::sanitizeDownloadFilename($display_filename),
                            "download_url" => $download_url,
                            "local_download_url" => $download_url,
                        ];
                        if ($localObjectHash !== null) {
                            $linkEntry["objectHash"] = $localObjectHash;
                        }
                        $downloadLinks[] = $linkEntry;
                    }
                } finally {
                    if (is_string($fileInput) && $fileInput !== '' && (is_file($fileInput) || is_link($fileInput))) {
                        @unlink($fileInput);
                    }
                    if ($fileInputDir !== '' && strpos(basename($fileInputDir), 'req_') === 0 && is_dir($fileInputDir) && !is_link($fileInputDir)) {
                        $Helpers->rrmdir($fileInputDir);
                    }
                }
            }
        }

        if (count($downloadLinks) > 0) {
            $message = $downloadLinks;
            $success = true;
            $this->get('PANDORA\System\UserActivityLogger')->log(
                (int) $user_id,
                'api-backend',
                'INFO',
                sprintf('Prepared %d archive file(s) for %s download', count($downloadLinks), (string) $downloadType),
                ucfirst((string) $downloadType) . ' #' . (is_array($recordID) ? implode(',', $recordID) : $recordID),
                null,
                'workspace.download.prepared'
            );
        } else {
            $success = false;
            $message = "No files found for download!";
        }
    } else {
        $success = false;
        $message = "No submit data provided.";
    }

    return $response->withJson(["success" => $success, "message" => $message]);
});


/**
 * Retrieves file details for selected files in the PANDORA ML software filesystem.
 * 
 * This endpoint accepts a base64 encoded JSON string representing the IDs of selected files
 * via the URL path. It decodes and processes this string to fetch details for each file,
 * sorts the details based on a specified criteria, and returns them in the response.
 * 
 * @param Request $request The request object, providing access to the HTTP request method, headers, and body.
 * @param Response $response The response object, used to build and return the HTTP response.
 * @param array $args Arguments passed from the route, including 'selectedFiles' which is a base64 encoded JSON string.
 * 
 * @return Response Returns a JSON response containing a success status and message with file details.
 * 
 * @throws Exception Throws an exception if decoding the selectedFiles fails or if fetching file details encounters errors.
 */
$app->get('/backend/system/filesystem/file-details/{selectedFiles:.*}', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = array();

	$config = $this->get('Noodlehaus\Config');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');
	$Helpers = $this->get('PANDORA\Helpers\Helpers');

	$selectedFiles = [];
	if (isset($args['selectedFiles'])) {
		$selectedFiles = json_decode(base64_decode(urldecode($args['selectedFiles'])), true);
	}

	$user_details = $request->getAttribute('user');
	$callerUid = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');
	$isAdmin = ($callerUid > 0 && $AdminService->isGlobalAdmin($callerUid));

	$selectedIDs = (is_array($selectedFiles) && isset($selectedFiles["selectedFilesIDs"]) && is_array($selectedFiles["selectedFilesIDs"]))
		? $selectedFiles["selectedFilesIDs"]
		: [];

	foreach ($selectedIDs as $selectedFileID) {
		$fid = (int) $selectedFileID;
		if ($fid <= 0 || $callerUid <= 0 || (!$isAdmin && !$UsersFiles->isOwner($callerUid, $fid))) {
			return $response->withJson(["success" => false, "message" => "Access denied for the requested file."], 403);
		}
		$this->get('Monolog\Logger')->info("PANDORA '/backend/system/filesystem/file-details' getting details " . $fid);

		$details = $UsersFiles->getFileDetails($fid, ["id", "details", "catalog_path", "file_path", "rows_total", "columns_total"], true);
		if (is_array($details) && isset($details["details"]) && is_array($details["details"])) {
			if (!isset($details["details"]["header"]) || !is_array($details["details"]["header"])) {
				$details["details"]["header"] = [];
			}
			if (isset($details["details"]["header"]["formatted"]) && is_array($details["details"]["header"]["formatted"]) && count($details["details"]["header"]["formatted"]) > 0) {
				usort($details["details"]["header"]["formatted"], function($a, $b) {
					return $a['remapped'] <=> $b['remapped'];
				});
			}
			if (empty($details["details"]["header"]["preview"])) {
				$details["details"]["header"]["preview"] = $UsersFiles->getFileHeaderCatalog($details, ['limit' => 50]);
			}
			if (!isset($details["details"]["rows_total"]) && isset($details["rows_total"])) {
				$details["details"]["rows_total"] = (int) $details["rows_total"];
			}
			if (!isset($details["details"]["columns_total"]) && isset($details["columns_total"])) {
				$details["details"]["columns_total"] = (int) $details["columns_total"];
			}
			if (!isset($details["details"]["catalog_path"]) && !empty($details["catalog_path"])) {
				$details["details"]["catalog_path"] = $details["catalog_path"];
			}
		}

		$message = $details;
	}

	return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Inspect an already-uploaded tabular Workspace file via streaming CsvDoctorService.
 */
$app->post('/backend/system/filesystem/inspect-file', function (Request $request, Response $response, array $args) {
    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');

    $userDetails = $request->getAttribute('user');
    $callerUid = is_array($userDetails) ? (int) ($userDetails['user_id'] ?? 0) : 0;
    if ($callerUid <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Authentication required.'], 401);
    }

    $body = $request->getParsedBody();
    if (!is_array($body)) {
        $decoded = json_decode((string) $request->getBody(), true);
        $body = is_array($decoded) ? $decoded : [];
    }

    $fileId = isset($body['fileId']) ? (int) $body['fileId'] : 0;
    if ($fileId <= 0) {
        return $response->withJson(['success' => false, 'message' => 'File ID is missing.'], 400);
    }

    $ownerRow = $UsersFiles->getFileDetails($fileId, ['uid'], false);
    $isAdmin = $AdminService->isGlobalAdmin($callerUid);
    if (!$isAdmin && (!is_array($ownerRow) || !isset($ownerRow['uid']) || !$UsersFiles->isOwner($callerUid, $fileId))) {
        return $response->withJson(['success' => false, 'message' => 'Access denied for requested file.'], 403);
    }

    $fileRecord = $UsersFiles->getFileDetails($fileId, ['id', 'uid', 'file_path', 'display_filename', 'extension', 'size', 'details', 'catalog_path', 'rows_total', 'columns_total'], false);
    if (!is_array($fileRecord) || !isset($fileRecord['file_path'])) {
        return $response->withJson(['success' => false, 'message' => 'File details not found.'], 404);
    }

    $extRaw = (string) ($fileRecord['extension'] ?? '');
    $extNorm = strtolower(ltrim($extRaw, '.'));
    if (!in_array($extNorm, ['csv', 'tsv', 'txt'], true)) {
        return $response->withJson(['success' => false, 'message' => 'Only CSV, TSV, and TXT files can be inspected.'], 400);
    }

    $filePath = $FileSystem->downloadFile($fileRecord['file_path']);
    if (!$filePath || !is_string($filePath) || !is_file($filePath)) {
        return $response->withJson(['success' => false, 'message' => 'Failed to download file.'], 500);
    }

    $options = (isset($body['options']) && is_array($body['options'])) ? $body['options'] : [];
    unset($options['header_override']);

    $catalogCols = $UsersFiles->getFileHeaderCatalog($fileRecord);
    if (!empty($catalogCols)) {
        $headerOverride = [];
        foreach ($catalogCols as $colMeta) {
            $headerOverride[] = isset($colMeta['original']) ? (string) $colMeta['original'] : '';
        }
        $options['header_override'] = $headerOverride;
    }

    $ownerUid = isset($fileRecord['uid']) ? (int) $fileRecord['uid'] : $callerUid;
    $origDir = trim(str_replace('\\', '/', (string) pathinfo((string) $fileRecord['file_path'], PATHINFO_DIRNAME)), '/');
    $ownerPrefix = 'users/' . $ownerUid . '/';
    if (strpos($origDir, $ownerPrefix) === 0) {
        $directory = substr($origDir, strlen($ownerPrefix));
    } elseif (preg_match('#^(?:users/)?\d+/(.+)$#', $origDir, $dm) === 1) {
        $directory = $dm[1];
    } else {
        $directory = 'uploads';
    }
    $directory = trim($directory, '/');
    if ($directory === '' || strpos($directory, '..') !== false) {
        $directory = 'uploads';
    }

    try {
        $doctor = new \PANDORA\System\CsvDoctorService();
        $diagnostics = $doctor->inspectFile($filePath, $options);
        $sample = isset($diagnostics['sample']) ? $diagnostics['sample'] : ['headers' => [], 'rows' => []];
        unset($diagnostics['sample']);
    } catch (\RuntimeException $e) {
        return $response->withJson(['success' => false, 'message' => $e->getMessage()], 400);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error("PANDORA '/backend/system/filesystem/inspect-file' failed: " . $e->getMessage());
        return $response->withJson(['success' => false, 'message' => 'Failed to inspect file.'], 500);
    }

    $displayName = (string) ($fileRecord['display_filename'] ?? '') . $extRaw;
    $fileSize = isset($fileRecord['size']) ? (int) $fileRecord['size'] : (int) @filesize($filePath);

    return $response->withJson([
        'success' => true,
        'filename' => $displayName,
        'filesize' => $fileSize,
        'directory' => $directory,
        'diagnostics' => $diagnostics,
        'sample' => $sample,
    ], 200);
});

/**
 * Clean an already-uploaded tabular Workspace file non-destructively into a new CSV asset.
 */
$app->post('/backend/system/filesystem/clean-file', function (Request $request, Response $response, array $args) {
    $cleanStart = microtime(true);
    $FileSystem = $this->get('PANDORA\System\FileSystem');
    $UsersFiles = $this->get('PANDORA\Users\UsersFiles');
    $Helpers = $this->get('PANDORA\Helpers\Helpers');
    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');
    /** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
    $UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');

    $userDetails = $request->getAttribute('user');
    $callerUid = is_array($userDetails) ? (int) ($userDetails['user_id'] ?? 0) : 0;
    if ($callerUid <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Authentication required.'], 401);
    }

    $body = $request->getParsedBody();
    if (!is_array($body)) {
        $decoded = json_decode((string) $request->getBody(), true);
        $body = is_array($decoded) ? $decoded : [];
    }

    $fileId = isset($body['fileId']) ? (int) $body['fileId'] : 0;
    if ($fileId <= 0) {
        return $response->withJson(['success' => false, 'message' => 'File ID is missing.'], 400);
    }

    $ownerRow = $UsersFiles->getFileDetails($fileId, ['uid'], false);
    $isAdmin = $AdminService->isGlobalAdmin($callerUid);
    if (!$isAdmin && (!is_array($ownerRow) || !isset($ownerRow['uid']) || !$UsersFiles->isOwner($callerUid, $fileId))) {
        return $response->withJson(['success' => false, 'message' => 'Access denied for requested file.'], 403);
    }

    $fileRecord = $UsersFiles->getFileDetails($fileId, ['id', 'uid', 'file_path', 'display_filename', 'extension', 'size', 'details', 'catalog_path', 'rows_total', 'columns_total'], false);
    if (!is_array($fileRecord) || !isset($fileRecord['file_path'])) {
        return $response->withJson(['success' => false, 'message' => 'File details not found.'], 404);
    }

    $extRaw = (string) ($fileRecord['extension'] ?? '');
    $extNorm = strtolower(ltrim($extRaw, '.'));
    if (!in_array($extNorm, ['csv', 'tsv', 'txt'], true)) {
        return $response->withJson(['success' => false, 'message' => 'Only CSV, TSV, and TXT files can be cleaned.'], 400);
    }

    $Config = $this->get('Noodlehaus\Config');
    $srcSize = max(0, (int) ($fileRecord['size'] ?? 0));
    $cap = \PANDORA\System\StorageHealthService::checkWritableCapacity($Config, $srcSize * 3, 'clean');
    if (!$cap['allowed']) {
        return $response->withJson(\PANDORA\System\StorageHealthService::buildErrorPayload($cap), 507);
    }

    $filePath = $FileSystem->downloadFile($fileRecord['file_path']);
    if (!$filePath || !is_string($filePath) || !is_file($filePath)) {
        return $response->withJson(['success' => false, 'message' => 'Failed to download file.'], 500);
    }

    $options = (isset($body['options']) && is_array($body['options'])) ? $body['options'] : [];
    unset($options['header_override']);

    $catalogCols = $UsersFiles->getFileHeaderCatalog($fileRecord);
    if (!empty($catalogCols)) {
        $headerOverride = [];
        foreach ($catalogCols as $colMeta) {
            $headerOverride[] = isset($colMeta['original']) ? (string) $colMeta['original'] : '';
        }
        $options['header_override'] = $headerOverride;
    }

    $ownerUid = isset($fileRecord['uid']) ? (int) $fileRecord['uid'] : $callerUid;
    $targetUid = $callerUid;
    $origDir = trim(str_replace('\\', '/', (string) pathinfo((string) $fileRecord['file_path'], PATHINFO_DIRNAME)), '/');
    $ownerPrefix = 'users/' . $ownerUid . '/';
    if (strpos($origDir, $ownerPrefix) === 0) {
        $targetDir = substr($origDir, strlen($ownerPrefix));
    } elseif (preg_match('#^(?:users/)?\d+/(.+)$#', $origDir, $dm) === 1) {
        $targetDir = $dm[1];
    } else {
        $targetDir = 'uploads';
    }
    $targetDir = trim($targetDir, '/');
    if ($targetDir === '' || strpos($targetDir, '..') !== false || $targetUid !== $ownerUid) {
        $targetDir = 'uploads';
    }

    $origStem = (string) ($fileRecord['display_filename'] ?? 'dataset');
    $defaultStem = $origStem . '_cleaned';
    $rawOut = (isset($body['output_filename']) && is_string($body['output_filename'])) ? trim($body['output_filename']) : '';
    if ($rawOut !== '') {
        // Strictly reject shell metacharacters, path separators, leading dashes, and traversal (SEC-04)
        if (
            strpos($rawOut, '..') !== false ||
            strpos($rawOut, '/') !== false ||
            strpos($rawOut, '\\') !== false ||
            strpos($rawOut, "\0") !== false ||
            !preg_match('/\A[A-Za-z0-9][A-Za-z0-9._-]{0,159}\z/', $rawOut)
        ) {
            return $response->withJson(['success' => false, 'message' => 'Invalid output filename. Use only letters, numbers, dots, hyphens, and underscores.'], 400);
        }
    }
    $candidate = ($rawOut !== '') ? $rawOut : $defaultStem;
    $candidate = basename(str_replace('\\', '/', $candidate));
    $candidate = (string) preg_replace('/(?:\.tar\.gz|\.(?:csv|tsv|txt|xlsx|xls))$/i', '', $candidate);
    $candidate = (string) preg_replace('/[^A-Za-z0-9._-]+/', '_', $candidate);
    $candidate = ltrim(trim($candidate, " ."), '-');
    if ($candidate === '' || $candidate === '.' || $candidate === '..' || strpos($candidate, '..') !== false) {
        $fallback = (string) preg_replace('/[^A-Za-z0-9._-]+/', '_', $defaultStem);
        $fallback = ltrim(trim($fallback, " ."), '-');
        $candidate = ($fallback !== '' && $fallback !== '.' && $fallback !== '..') ? $fallback : 'dataset_cleaned';
    }
    if (strlen($candidate) > 155) {
        $candidate = substr($candidate, 0, 155);
    }
    if (stripos($candidate, 'genSysFile') === 0) {
        $candidate = 'cleaned_' . $candidate;
    }

    $targetPrefix = 'users/' . $targetUid . '/' . $targetDir;
    $existingFiles = $UsersFiles->getAllFilesByUserID($targetUid, $targetDir, false, 'DESC', 'id', false);
    $existingNames = [];
    if (is_array($existingFiles)) {
        foreach ($existingFiles as $ef) {
            if (isset($ef['file_path']) && pathinfo((string) $ef['file_path'], PATHINFO_DIRNAME) === $targetPrefix) {
                if (strtolower((string) ($ef['extension'] ?? '')) === '.csv') {
                    $existingNames[strtolower((string) ($ef['display_filename'] ?? ''))] = true;
                }
            }
        }
    }
    $finalStem = $candidate;
    if (isset($existingNames[strtolower($finalStem)])) {
        $suffix = 2;
        while ($suffix <= 99 && isset($existingNames[strtolower($candidate . '_' . $suffix)])) {
            $suffix++;
        }
        $finalStem = $candidate . '_' . $suffix;
    }

    $tmpBase = \PANDORA\Helpers\Helpers::resolveRuntimePath($this->get('Noodlehaus\Config'), 'extract');
    $tmpDir = $tmpBase . DIRECTORY_SEPARATOR . 'pandora_doctor_' . bin2hex(random_bytes(8));
    if (!@mkdir($tmpDir, 0700, true) && !is_dir($tmpDir)) {
        return $response->withJson(['success' => false, 'message' => 'Failed to create temporary working directory.'], 500);
    }
    $cleanTmpPath = $tmpDir . DIRECTORY_SEPARATOR . $finalStem . '.csv';

    try {
        $doctor = new \PANDORA\System\CsvDoctorService();
        $summary = $doctor->cleanFile($filePath, $cleanTmpPath, $options);

        $postDiag = $doctor->inspectFile($cleanTmpPath);
        unset($postDiag['sample']);

        $valDetails = $Helpers->validateCSVFileHeader($cleanTmpPath);
        if (!is_array($valDetails) || count($valDetails['message']) > 0) {
            $errCodes = is_array($valDetails) ? $valDetails['message'] : ['file_processing_error'];
            return $response->withJson([
                'success' => false,
                'message' => 'Cleaned file failed CSV header validation (' . implode(', ', (array) $errCodes) . ').',
                'diagnostics' => $postDiag,
            ], 400);
        }

        $renamedPath = $Helpers->renamePathToHash($valDetails);
        if ($renamedPath === false) {
            return $response->withJson(['success' => false, 'message' => 'Failed to stage cleaned CSV file.'], 500);
        }

        $gzippedPath = $Helpers->compressPath($renamedPath);
        if (!is_string($gzippedPath) || !is_file($gzippedPath)) {
            return $response->withJson(['success' => false, 'message' => 'Failed to compress cleaned CSV file.'], 500);
        }

        $remotePath = $FileSystem->uploadFile($targetUid, $gzippedPath, $targetDir, false, $valDetails);
        $newFileId = $UsersFiles->insertFileToDatabase($targetUid, $valDetails, $remotePath);
        if (!$newFileId) {
            return $response->withJson(['success' => false, 'message' => 'Failed to register cleaned file in database.'], 500);
        }

        $newFileDetails = $UsersFiles->getFileDetails($newFileId, ['id', 'size', 'display_filename', 'extension', 'mime_type', 'item_type'], false);
        if (!is_array($newFileDetails)) {
            return $response->withJson(['success' => false, 'message' => 'Failed to retrieve cleaned file details.'], 500);
        }

        $dispName = $newFileDetails['display_filename'] . $newFileDetails['extension'];
        $UserActivityLogger->log(
            (int) $targetUid,
            'api-backend',
            'SUCCESS',
            sprintf(
                'Cleaned dataset "%s" (#%d) — %d rows x %d columns',
                $dispName,
                (int) $newFileDetails['id'],
                (int) $summary['rows_out'],
                (int) $summary['cols_out']
            ),
            $dispName,
            (int) round((microtime(true) - $cleanStart) * 1000),
            'workspace.file.cleaned'
        );

        return $response->withJson([
            'success' => true,
            'file' => [
                'id' => $newFileDetails['id'],
                'size' => $newFileDetails['size'],
                'display_filename' => $newFileDetails['display_filename'],
                'extension' => $newFileDetails['extension'],
                'mime_type' => $newFileDetails['mime_type'],
                'item_type' => $newFileDetails['item_type'],
            ],
            'summary' => $summary,
            'diagnostics' => $postDiag,
        ], 200);
    } catch (\RuntimeException $e) {
        return $response->withJson(['success' => false, 'message' => $e->getMessage()], 400);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error("PANDORA '/backend/system/filesystem/clean-file' failed: " . $e->getMessage());
        return $response->withJson(['success' => false, 'message' => 'Failed to clean dataset file.'], 500);
    } finally {
        if (is_dir($tmpDir)) {
            $entries = @scandir($tmpDir);
            if (is_array($entries)) {
                foreach ($entries as $entry) {
                    if ($entry === '.' || $entry === '..') {
                        continue;
                    }
                    $p = $tmpDir . DIRECTORY_SEPARATOR . $entry;
                    if (is_file($p) || is_link($p)) {
                        @unlink($p);
                    }
                }
            }
            @rmdir($tmpDir);
        }
    }
});
