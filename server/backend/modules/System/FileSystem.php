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

		// 
		$this->temp_dir = sys_get_temp_dir() . "/" . $this->Config->get('default.salt') . "/downloads";

		$this->logger->addDebug("==> INFO: PANDORA\System\FileSystem constructed: " . $this->temp_dir);
		// Create temporary directory if it doesn't exists
		if (!file_exists($this->temp_dir)) {
			$check = $this->Helpers->createDirectory($this->temp_dir);
			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem directory created: " . $check);
		}

		$this->targz = $this->Helpers->which_cmd("tar");

		// Check if S3 storage is configured!
		$s3_configured = true;
		if ($this->Config->get('default.storage.s3.secret') === null ||
			$this->Config->get('default.storage.s3.secret') === "PLACEHOLDER") {
			$s3_configured = false;
		}

		// If we are inside a DOCKER or there is no Internet available or remote storage is not configured use Local storage
		if ($this->Config->get('settings')["is_docker"] === true ||
			$this->Config->get('settings')["is_connected"] === false || $s3_configured === false) {

			$this->logger->addDebug("==> INFO: PANDORA\System\FileSystem using local storage");

			$this->storage_type = "local";
			$adapter = new Local(
				$this->Config->get('default.storage.local.data_path'),
				LOCK_SH,
				Local::SKIP_LINKS,
				[
					'file' => [
						'public' => 0777,
						'private' => 0777,
					],
					'dir' => [
						'public' => 0777,
						'private' => 0777,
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
	/**
	 * [getDownloadLink description]
	 * @param  [type] $filesystem_path [description]
	 * @return [type]                  [description]
	 */
	public function getDownloadLink($filesystem_path, $customFilename = false) {
		$downloadLink = false;

		if ($this->storage_type === "remote") {
			return $this->getPreSignedURL($filesystem_path, $this->Config->get('default.storage.s3.bucket'), '+1 day', $customFilename);

		} else if ($this->storage_type === "local") {
			$public_directory = realpath(realpath(dirname(__DIR__)) . "/../public/downloads");
			// Clean old files
			$this->deleteOldFiles($public_directory);

			$copy_from = $this->Config->get('default.storage.local.data_path') . "/" . $filesystem_path;

			if ($customFilename !== false) {
				$copy_to_filename = $customFilename;
			} else {
				$copy_to_filename = basename($filesystem_path);
			}
			$copy_to = $public_directory . "/" . $copy_to_filename;
			$downloadLink = $this->Config->get('default.backend.server.url') . "/downloads/" . $copy_to_filename;

			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem getDownloadLink: " . $copy_from . " " . $copy_to);

			if (!file_exists($copy_to)) {
				if (file_exists($copy_from)) {
					if (!copy($copy_from, $copy_to)) {
						$downloadLink = false;
					}
				} else {
					$downloadLink = false;
				}
			}
		}
		return $downloadLink;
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
			if ($this->filesystem->has($remote_file_path)) {
				$response = $this->filesystem->delete($remote_file_path);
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
		$contents = stream_get_contents($stream, 1000000);
		if (is_resource($contents)) {
			fclose($contents);
		}

		$contents = strtok($contents, "\n");

		return $contents;
	}
	
	/**
	 * Upload file on remote filesystem
	 * @param string $user_id Database ID of the current user
	 * @param string $file_from eg /tmp/filename.txt
	 * @param string $upload_directory Relative directory name: eg uploads
	 */
	public function uploadFile($user_id, $file_from, $upload_directory) {
	    $file_basename = basename($file_from);
	    $file_to = "users/" . $user_id . "/" . $upload_directory . "/" . $file_basename;
	    $this->logger->addInfo("==> INFO: PANDORA\System\FileSystem uploadFile START: " . $file_to);

	    // Check if file already exists, and create a unique filename if needed
	    if ($this->filesystem->has($file_to)) {
	        $unique_suffix = crc32(uniqid((string) microtime(true), true));
	        $file_to = "users/" . $user_id . "/" . $upload_directory . "/" . $unique_suffix . "_" . $file_basename;
	        $this->logger->addInfo("==> INFO: File already exists, generating unique filename: " . $file_to);
	    }

	    // Open file stream for reading
	    $stream = fopen($file_from, 'r+');
	    if (!$stream) {
	        $this->logger->addError("==> ERROR: Failed to open file stream for: " . $file_from);
	        throw new RuntimeException("Failed to open file for reading: " . $file_from);
	    }

	    // Write file stream to the target location
	    try {
	        $write_result = $this->filesystem->writeStream($file_to, $stream);
	        if ($write_result === false) {
	            $this->logger->addError("==> ERROR: Failed to write file to target location: " . $file_to);
	            throw new RuntimeException("Failed to write file to target: " . $file_to);
	        }
	        $this->logger->addInfo("==> INFO: File written successfully to: " . $file_to);
	    } catch (Exception $e) {
	        $this->logger->addError("==> ERROR: Exception during file upload: " . $e->getMessage());
	        throw $e;
	    } finally {
	        // Ensure the file stream is closed
	        if (is_resource($stream)) {
	            fclose($stream);
	            $this->logger->addInfo("==> INFO: File stream closed for: " . $file_from);
	        }
	    }

	    $this->logger->addInfo("==> INFO: PANDORA\System\FileSystem uploadFile END: " . $file_to);
	    return $file_to;
	}


	/**
	 * Downloads file from remote server to temporary place in our local file-system
	 * @param  [type] $input can be file_id from users_files table or full path to the requested file
	 * @return [type]          [description]
	 */
	public function downloadFile($input, $new_file_name = false, $cache = true) {
		$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem downloadFile: " . $input);

		$remotePath = $input;
		if (is_numeric($input)) {
			$details = $this->UsersFiles->getFileDetails($input, ["file_path"], false);
			if (isset($details["file_path"])) {
				$remotePath = $details["file_path"];
			} else {
				return false;
			}
		}
		$file = new \SplFileInfo($remotePath);
		$expectedBase = $file->getBasename('.tar.gz');
		$file_path = $this->temp_dir . "/" . $expectedBase;
		$file_path_gz = $file_path . ".tar.gz";

		$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem downloadFile local file-path: " . $file_path);

		$ungz_cmd = escapeshellcmd($this->targz) . " -xf " . escapeshellarg($file_path_gz) . " -C " . escapeshellarg($this->temp_dir) . " --verbose 2>/dev/null";
		$resolveExtracted = function ($rawOutput) use ($expectedBase, $file_path) {
			if (is_file($file_path)) {
				return $file_path;
			}
			$lines = array_values(array_filter(array_map('trim', preg_split('/\r\n|\r|\n/', (string) $rawOutput))));
			foreach ($lines as $line) {
				$cleanLine = ltrim($line, './');
				$candidate = $this->temp_dir . "/" . $cleanLine;
				if ($cleanLine !== '' && is_file($candidate)) {
					return $candidate;
				}
			}
			return $file_path;
		};

		if ($cache === true && $new_file_name === false) {
			// Skip downloading if file is already downloaded and extracted
			if (file_exists($file_path)) {
				@unlink($file_path_gz);
				return $file_path;
			}

			// Skip downloading if compressed file is already downloaded
			if (file_exists($file_path_gz)) {
				$extracted_file = shell_exec($ungz_cmd);
				return $resolveExtracted($extracted_file);
			}
		} else {
			if (file_exists($file_path_gz)) {
				@unlink($file_path_gz);
			}
			if (file_exists($file_path)) {
				@unlink($file_path);
			}
		}

		$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem downloadFile save to file-path: " . $file_path);


		if ($this->filesystem->has($remotePath)) {
			// Retrieve a read-stream
			$stream = $this->filesystem->readStream($remotePath);
			if ($stream === false) {
				return false;
			}
		} else {
			return false;
		}

		$contents = stream_get_contents($stream);
		if (is_resource($stream)) {
			@fclose($stream);
		}
		if ($contents === false) {
			return false;
		}
		$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem downloadFile file_path_gz: " . $file_path_gz);
		file_put_contents($file_path_gz, $contents);

		$extracted_file = shell_exec($ungz_cmd);
		$file_path = $resolveExtracted($extracted_file);

		if ($new_file_name !== false) {
			$target_path = $this->temp_dir . "/" . basename((string) $new_file_name);
			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem downloadFile new_file_name: " . $target_path);
			if (is_file($target_path) && $target_path !== $file_path) {
				@unlink($target_path);
			}
			if (!is_file($file_path) || !@rename($file_path, $target_path)) {
				@unlink($file_path_gz);
				return false;
			}
			$file_path = $target_path;
		}
		@unlink($file_path_gz);

		return is_file($file_path) ? $file_path : false;
	}

	/**
	 * [compressFileOrDirectory description]
	 * @param  [type] $inputPath  [directory-name]
	 * @param  [type] $outputPath [archive-name.tar.gz]
	 * @return [type]             [description]
	 */

	public function compressFileOrDirectory($inputPath, $outputFileName) {
		$status = false;

		$public_directory = realpath(realpath(dirname(__DIR__)) . "/../public/downloads");
		$ouputPath = $public_directory . "/" . $outputFileName;

		if (file_exists($inputPath)) {
			$status = true;

			if(is_file($inputPath)){
				$inputCMDPath = basename($inputPath);
			}else{
				$inputCMDPath = $inputPath;
			}

			// tar -zcvf /tmp/out.tar.gz /var/log/nginx & openssl aes-256-cbc -k pandora2021 -a -salt -in /tmp/out.tar.gz -out /tmp/out.tar.gz.enc
			$gz_cmd = "cd ".dirname($inputPath)." && ".$this->targz . " -zcvf " . $ouputPath . " " . $inputCMDPath;
			$command_output = trim(shell_exec($gz_cmd));
		

			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem compressFileOrDirectory: " . $gz_cmd);
		} else {
			$this->logger->addInfo("==> INFO: PANDORA\System\FileSystem compressFileOrDirectory file doesn't exsist: " . $inputPath);
		}

		if (file_exists($ouputPath) && $status === true) {
			$status = $this->Config->get('default.backend.server.url') . "/downloads/" . $outputFileName;
		}else{
			$status = false;
		}

		return ($status);
	}

}
