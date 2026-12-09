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

	$uploadPath = "uploads";

	if ($request->getHeader('U-Path')) {
		$uploadPath = $request->getHeader('U-Path');
		// get first element from array
		$uploadPath = $uploadPath[0];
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
			// Check if chunk upload
			if (isset($post['dzuuid'])) {
				$chunks_res = $ResumableUpload->resumableUpload($uploaded_path, $filename, $post);
				if ($chunks_res['final'] === true) {
					// Last chunk uploaded and file constructed
					$success = true;
					$uploaded_path = $chunks_res['path'];
					$message[] = 'upload_success_chunks';
				}
			} else {
				// File is not chunk is complete file
				$uploaded_path = $ResumableUpload->moveUploadedFile($uploaded_path, $filename);
				if ($uploaded_path !== false) {
					$success = true;
					$message[] = 'upload_success_whole';
				}
			}
		}
	}

    if ($success === true) {
        // Step 1: Validate File Header and Rename Columns
        $details = $Helpers->validateCSVFileHeader($uploaded_path);
        
        if (is_array($details) && count($details["message"]) === 0) {
            $rowsCount = isset($details['rows_total']) ? (int) $details['rows_total'] : null;
            $colsCount = isset($details['columns_total']) ? (int) $details['columns_total'] : null;
            $this->get('Monolog\Logger')->info(sprintf(
                "Validated uploaded CSV '%s' (%s rows x %s cols)",
                $details['basename'] ?? 'file',
                $rowsCount ?? '?',
                $colsCount ?? '?'
            ));

            // Step 2: Rename the file to hash-based standard
            $renamed_path = $Helpers->renamePathToHash($details);

            // Step 3: Compress the file if it is a CSV
            if ($details['extension'] === ".csv") {
                $gzipped_path = $Helpers->compressPath($renamed_path);
            } else {
                $gzipped_path = $renamed_path;
            }

            // Step 4: Upload compressed file to the storage
            try {
                $remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, $uploadPath);
            } catch (Exception $e) {
                $this->get('Monolog\Logger')->error("PANDORA '/backend/system/filesystem/upload' Error during file upload: " . $e->getMessage());
                if (isset($uploaded_path) && file_exists($uploaded_path)) {
                    @unlink($uploaded_path);
                }
                if (isset($renamed_path) && file_exists($renamed_path)) {
                    @unlink($renamed_path);
                }
                if (isset($gzipped_path) && file_exists($gzipped_path)) {
                    @unlink($gzipped_path);
                }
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

            // Step 6: Cleanup - Delete local files
            if (file_exists($uploaded_path)) {
                @unlink($uploaded_path);
            }
            if (file_exists($renamed_path)) {
                @unlink($renamed_path);
            }
            if (file_exists($gzipped_path)) {
                @unlink($gzipped_path);
            }

            $file_details = false;
            if($file_id){
                // Step 7: Fetch file details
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
                @unlink($uploaded_path);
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

    // Extract current and subdirectory names from the submitted data
    $currentDirectory = $submitData['currentDirectory'] ?? false;
    $subDirectory = $submitData['subDirectory'] ?? false;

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

    // Construct the remote path for the new directory
    $remote_path = "users/" . $user_id . "/" . $currentDirectory . "/" . $subDirectory;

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
    $details = $UsersFiles->getFileDetails($fileId, ["file_path", "details"], true);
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

    // Set up pagination variables
    $currentPage = $submitData['page'] ?? 1;
    $linesPerPage = $submitData['rows'] ?? 100;
    $offset = ($currentPage - 1) * $linesPerPage;

    // Obtain header mapping for original column names
    $headerMapping = $Helpers->remapHeadersToOriginal($details["details"]["header"]["formatted"]);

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
$app->get('/backend/system/filesystem/local-upload/{local_file_path:.*}/{new_file_name:.*}', function (Request $request, Response $response, array $args) {
	$success = false;
	$uploaded_path = false;
	$message = array();
	

	$FileSystem = $this->get('PANDORA\System\FileSystem');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');
	$ResumableUpload = $this->get('PANDORA\System\ResumableUpload');

	$Helpers = $this->get('PANDORA\Helpers\Helpers');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$local_file_path = $request->getAttribute('local_file_path');
	$local_file_path = base64_decode($local_file_path);


	$new_file_name = $request->getAttribute('new_file_name');
	$new_file_name = base64_decode($new_file_name);

	// Use PHP's temporary directory as the destination and validate source resides under /tmp
	$destination_directory = sys_get_temp_dir();
	$resolved_tmp = realpath($destination_directory);
	$resolved_local = is_string($local_file_path) && $local_file_path !== '' ? realpath($local_file_path) : false;

	if ($resolved_local !== false && $resolved_tmp !== false && strpos($resolved_local, $resolved_tmp . DIRECTORY_SEPARATOR) === 0 && is_file($resolved_local)) {
		$new_full_path = $destination_directory . DIRECTORY_SEPARATOR . uniqid('local_up_', true) . '_' . basename($resolved_local);
		if (copy($resolved_local, $new_full_path)) {
			$success = true;
			// make a new copy of the file
			$uploaded_path = $ResumableUpload->moveUploadedFile($new_full_path, $new_file_name);
			if ($uploaded_path === false && file_exists($new_full_path)) {
				@unlink($new_full_path);
				$success = false;
			}
		}
	}

	// File upload is finished!
	if ($success === true) {
		// Validate File Header and rename it to standardize column names!
		$details = $Helpers->validateCSVFileHeader($uploaded_path);


		if (is_array($details) && count($details["message"]) === 0) {
			$renamed_path = $Helpers->renamePathToHash($details);
			// Compress original file to GZ archive format
			$gzipped_path = $Helpers->compressPath($renamed_path);
			// Upload compressed file to the Storage
			$remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads");
			// Save reference to Database
			$file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);


			if (isset($uploaded_path) && is_string($uploaded_path) && file_exists($uploaded_path)) {
				@unlink($uploaded_path);
			}
			if (file_exists($renamed_path)) {
				@unlink($renamed_path);
			}
			if (file_exists($gzipped_path)) {
				@unlink($gzipped_path);
			}

			$file_details = $UsersFiles->getFileDetails($file_id, ["id", "size", "display_filename", "extension", "mime_type", "item_type"], true);

			if ($file_details !== false) {
				$message = array(
					"id" => $file_details["id"],
					"size" => $file_details["size"],
					"display_filename" => $file_details["display_filename"],
					"extension" => $file_details["extension"],
					"mime_type" => $file_details["mime_type"],
					"item_type" => $file_details["item_type"],
				);
			}
		} else {
			$success = false;
			$message = is_array($details) ? $details["message"] : ["file_processing_error"];
			if (isset($uploaded_path) && is_string($uploaded_path) && file_exists($uploaded_path)) {
				@unlink($uploaded_path);
			}
		}
	}
	
    // check if HTTP_X_TOKEN is present specifically in request URL
    $token = $request->getQueryParam('HTTP_X_TOKEN');
    if ($token) {
        return $response->withHeader('Content-Type', 'text/html')->write('<script>window.close();</script>');
    }else{
        $message["details"] = (isset($details) && is_array($details) && isset($details["details"])) ? $details["details"] : [];
        return $response->withJson(["success" => $success, "message" => $message]);
    }
});

/**
 * Registers a local temp CSV file (by validated /tmp path or plots_cache objectHash) into user workspace.
 */
$app->post('/backend/system/filesystem/local-upload', function (Request $request, Response $response, array $args) {
	$success = false;
	$uploaded_path = false;
	$message = array();
	$details = null;

	$Config = $this->get('Noodlehaus\Config');
	$FileSystem = $this->get('PANDORA\System\FileSystem');
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');
	$ResumableUpload = $this->get('PANDORA\System\ResumableUpload');
	$Helpers = $this->get('PANDORA\Helpers\Helpers');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$body = $request->getParsedBody();
	if (!is_array($body)) {
		$raw_body = (string)$request->getBody();
		$decoded = json_decode($raw_body, true);
		$body = is_array($decoded) ? $decoded : array();
	}

	$local_file_path = isset($body['local_file_path']) ? trim((string)$body['local_file_path']) : '';
	$object_hash = isset($body['objectHash']) ? trim((string)$body['objectHash']) : '';
	$new_file_name = isset($body['new_file_name']) ? trim((string)$body['new_file_name']) : '';

	if ($local_file_path === '' && $object_hash !== '') {
		if (strpos($object_hash, '..') === false && preg_match('/^[A-Za-z0-9_.-]+$/', $object_hash)) {
			$salt = (string)$Config->get('default.salt');
			$local_file_path = sys_get_temp_dir() . DIRECTORY_SEPARATOR . $salt . DIRECTORY_SEPARATOR . 'plots_cache' . DIRECTORY_SEPARATOR . basename($object_hash) . '.csv';
		}
	}

	$destination_directory = sys_get_temp_dir();
	$resolved_tmp = realpath($destination_directory);
	$resolved_local = $local_file_path !== '' ? realpath($local_file_path) : false;

	if ($resolved_local !== false && $resolved_tmp !== false && strpos($resolved_local, $resolved_tmp . DIRECTORY_SEPARATOR) === 0 && is_file($resolved_local)) {
		if ($new_file_name === '') {
			$new_file_name = basename($resolved_local);
		}
		$new_full_path = $destination_directory . DIRECTORY_SEPARATOR . uniqid('local_up_', true) . '_' . basename($resolved_local);
		if (copy($resolved_local, $new_full_path)) {
			$uploaded_path = $ResumableUpload->moveUploadedFile($new_full_path, $new_file_name);
			if ($uploaded_path !== false) {
				$success = true;
			} else {
				$message = ["local_file_copy_failed"];
				if (file_exists($new_full_path)) {
					@unlink($new_full_path);
				}
			}
		} else {
			$message = ["local_file_copy_failed"];
		}
	} else {
		$message = ["invalid_local_file_path"];
	}

	if ($success === true) {
		$details = $Helpers->validateCSVFileHeader($uploaded_path);

		if (is_array($details) && count($details["message"]) === 0) {
			$renamed_path = $Helpers->renamePathToHash($details);
			$gzipped_path = $Helpers->compressPath($renamed_path);
			$remote_path = $FileSystem->uploadFile($user_id, $gzipped_path, "uploads");
			$file_id = $UsersFiles->insertFileToDatabase($user_id, $details, $remote_path);

			if (isset($uploaded_path) && is_string($uploaded_path) && file_exists($uploaded_path)) {
				@unlink($uploaded_path);
			}
			if (file_exists($renamed_path)) {
				@unlink($renamed_path);
			}
			if (file_exists($gzipped_path)) {
				@unlink($gzipped_path);
			}

			$file_details = $UsersFiles->getFileDetails($file_id, ["id", "size", "display_filename", "extension", "mime_type", "item_type"], true);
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
				$dimTxt = (!empty($details['rows_total']) && !empty($details['columns_total']))
					? sprintf(' (%d samples x %d columns)', (int) $details['rows_total'], (int) $details['columns_total'])
					: '';
				$this->get('PANDORA\System\UserActivityLogger')->log(
					(int) $user_id,
					'api-backend',
					'SUCCESS',
					sprintf('Saved derived cohort dataset "%s" (#%d)%s to workspace', $dispName, (int) $file_details["id"], $dimTxt),
					$dispName,
					null,
					'workspace.cohort.saved'
				);
			}
		} else {
			$success = false;
			$message = is_array($details) ? $details["message"] : ["file_processing_error"];
			if (isset($uploaded_path) && is_string($uploaded_path) && file_exists($uploaded_path)) {
				@unlink($uploaded_path);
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

	if (isset($submitData['selectedFiles'])) {
		foreach ($submitData['selectedFiles'] as $selectedFilesKey => $selectedFilesValue) {

			$fileID = (int) $selectedFilesValue['fileId'];
			$fileType = (int) $selectedFilesValue['item_type']; // 1 - file, 3 - directory

			$file_details = $UsersFiles->getFileDetails($fileID, ["uid", "file_path"], false);

			if (is_array($file_details) && isset($file_details["uid"]) && $user_id == $file_details["uid"]) {

				if($fileType === 1){
					$message = $FileSystem->deleteFileByID($fileID, $file_details["file_path"]);	
				}else if($fileType === 3){
					
					$selectedDirectory = $file_details["file_path"];
					$data = $UsersFiles->getAllFilesByUserID($user_id, $selectedDirectory, false, "DESC", "id", true);

					// Remove item if current path is not the root item path
					foreach ($data as $item_id => $item){
						if((int)$item['item_type'] === 1){
							$item_directory_prefix = pathinfo($item['file_path'], PATHINFO_DIRNAME);	
						}else if((int)$item['item_type'] === 3){
							$item_directory_prefix = $item['file_path'];
						}

						if($selectedDirectory !== $item_directory_prefix){
							unset($data[$item_id]);
						}
					}

					foreach ($data as $item) {
						$message = $FileSystem->deleteFileByID($item["id"], $item["file_path"]);	
					}
					$message = true;
				}
				

				if ($message === false) {
					$success = false;
				}
			} else {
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
                $queueID = $recordDetails["id"];
                break;

            case 'resample':
                $recordDetails = $DatasetResamples->getDetailsByID($recordID, $user_id);
                $queueID = $recordDetails["queueID"];
                break;

            case 'models':
                $recordDetails = $Models->getDetailsByID($recordID, $user_id);
                break;

            case 'userFile':
                // For user files, recordID might be an array or a single ID
                if (is_array($recordID)) {
                    $downloadIDs = $recordID;
                } else {
                    $downloadIDs = [$recordID];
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
                $fileDetails = $UsersFiles->getFileDetails($fileID, ["file_path", "display_filename", "extension", "details"], false);
                if ($fileDetails) {
                    $recordDetailsCopy[$fileID] = $fileDetails;
                }
            }
        }

        // Generate download links
        $downloadLinks = [];
        foreach ($downloadIDs as $fileID) {
            $fileDetails = $UsersFiles->getFileDetails($fileID, ["file_path", "display_filename", "extension", "details"], false);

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
                        $queueDetails = $fileDetails["details"] ?? [];
                        break;

                    case 'models':
                        $queueIDFromModel = $recordDetails['queueID'] ?? $recordDetailsCopy[$fileID]['queueID'] ?? null;
                        $resampleIDFromModel = $recordDetails['resampleID'] ?? $recordDetailsCopy[$fileID]['resampleID'] ?? null;
                        $queueDetails = $DatasetQueue->getDetailsByID($queueIDFromModel, $user_id);
                        $columnMappings = $DatasetResamplesMappings->getMappingsForResample($resampleIDFromModel);
                        break;
                }

                // Download and decompress the file
                $fileInput = $FileSystem->downloadFile($fileDetails['file_path'], $download_filename, false);

                // Remap columns if the file is a CSV and not an RData file
                if (pathinfo($download_filename, PATHINFO_EXTENSION) === "csv") {
                    if (in_array($downloadType, ["queue", "models"])) {
                        $fileInput = $UsersFiles->remapColumsToOriginal($fileInput, $queueDetails["selectedOptions"] ?? [], $columnMappings);
                    } elseif ($downloadType === "userFile") {
                        $fileInput = $UsersFiles->remapColumsToOriginal($fileInput, $queueDetails ?? [], false);
                    }
                }

                // Compress the file for download
                $this->get('Monolog\Logger')->info("Compressing file for download: " . $fileInput);
                $download_url = $FileSystem->compressFileOrDirectory($fileInput, $display_filename);

                if ($download_url !== false) {
                    $local_download_url = $backend_server_url . "/backend/system/filesystem/local-upload/" . urlencode(base64_encode($fileInput)) . "/" . urlencode(base64_encode($download_filename));
                    if (!empty($user_details['session_id']) && ($user_details['auth_type'] ?? 'session') === 'session') {
                        $local_download_url .= "?HTTP_X_TOKEN=" . urlencode($user_details['session_id']);
                    }

                    $downloadLinks[] = [
                        "filename" => $display_filename,
                        "download_url" => $download_url,
                        "local_download_url" => $local_download_url
                    ];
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

		$details = $UsersFiles->getFileDetails($fid, ["details"], true);
		if (is_array($details) && isset($details["details"]["header"]["formatted"]) && is_array($details["details"]["header"]["formatted"])) {
			usort($details["details"]["header"]["formatted"], function($a, $b) {
				return $a['remapped'] <=> $b['remapped'];
			});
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

    $fileRecord = $UsersFiles->getFileDetails($fileId, ['uid', 'file_path', 'display_filename', 'extension', 'size', 'details'], false);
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

    if (
        isset($fileRecord['details']['header']['formatted'])
        && is_array($fileRecord['details']['header']['formatted'])
        && count($fileRecord['details']['header']['formatted']) > 0
    ) {
        $formattedCols = array_values($fileRecord['details']['header']['formatted']);
        usort($formattedCols, function ($a, $b) {
            $posA = isset($a['position']) ? (int) $a['position'] : 0;
            $posB = isset($b['position']) ? (int) $b['position'] : 0;
            return $posA <=> $posB;
        });
        $headerOverride = [];
        foreach ($formattedCols as $colMeta) {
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

    $fileRecord = $UsersFiles->getFileDetails($fileId, ['uid', 'file_path', 'display_filename', 'extension', 'size', 'details'], false);
    if (!is_array($fileRecord) || !isset($fileRecord['file_path'])) {
        return $response->withJson(['success' => false, 'message' => 'File details not found.'], 404);
    }

    $extRaw = (string) ($fileRecord['extension'] ?? '');
    $extNorm = strtolower(ltrim($extRaw, '.'));
    if (!in_array($extNorm, ['csv', 'tsv', 'txt'], true)) {
        return $response->withJson(['success' => false, 'message' => 'Only CSV, TSV, and TXT files can be cleaned.'], 400);
    }

    $filePath = $FileSystem->downloadFile($fileRecord['file_path']);
    if (!$filePath || !is_string($filePath) || !is_file($filePath)) {
        return $response->withJson(['success' => false, 'message' => 'Failed to download file.'], 500);
    }

    $options = (isset($body['options']) && is_array($body['options'])) ? $body['options'] : [];
    unset($options['header_override']);

    if (
        isset($fileRecord['details']['header']['formatted'])
        && is_array($fileRecord['details']['header']['formatted'])
        && count($fileRecord['details']['header']['formatted']) > 0
    ) {
        $formattedCols = array_values($fileRecord['details']['header']['formatted']);
        usort($formattedCols, function ($a, $b) {
            $posA = isset($a['position']) ? (int) $a['position'] : 0;
            $posB = isset($b['position']) ? (int) $b['position'] : 0;
            return $posA <=> $posB;
        });
        $headerOverride = [];
        foreach ($formattedCols as $colMeta) {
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
    $candidate = ($rawOut !== '') ? $rawOut : $defaultStem;
    $candidate = basename(str_replace('\\', '/', $candidate));
    $candidate = (string) preg_replace('/[\x00-\x1F\x7F\/\\\\:*?"<>|]+/', '_', $candidate);
    $candidate = (string) preg_replace('/(?:\.tar\.gz|\.(?:csv|tsv|txt|xlsx|xls))$/i', '', $candidate);
    $candidate = trim($candidate, " .");
    if ($candidate === '' || $candidate === '.' || $candidate === '..') {
        $fallback = (string) preg_replace('/[\x00-\x1F\x7F\/\\\\:*?"<>|]+/', '_', $defaultStem);
        $fallback = trim($fallback, " .");
        $candidate = ($fallback !== '' && $fallback !== '.' && $fallback !== '..') ? $fallback : 'dataset_cleaned';
    }
    if (strlen($candidate) > 180) {
        $candidate = substr($candidate, 0, 180);
    }
    if (substr($candidate, 0, 10) === 'genSysFile') {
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

    $tmpDir = rtrim(sys_get_temp_dir(), DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR . 'pandora_doctor_' . bin2hex(random_bytes(8));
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

        $remotePath = $FileSystem->uploadFile($targetUid, $gzippedPath, $targetDir);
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
