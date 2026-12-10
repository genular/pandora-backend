<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2021-02-04 14:55:57
 */
namespace PANDORA\System;

// PSR 7 standard.
use GuzzleHttp\Client as HTTPClient;
use GuzzleHttp\RequestOptions;
use Noodlehaus\Config as Config;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;

class System {
	protected $database;
	protected $logger;

	protected $Config;
	protected $HTTPClient;
	protected $Helpers;

	protected $tables = [
		"auth_captcha_challenges",
		"auth_rate_limits",
		"admin_invite_codes",
		"dataset_proportions",
		"dataset_queue",
		"dataset_resamples",
		"dataset_resamples_components",
		"dataset_resamples_mappings",
		"download_tokens",
		"models",
		// "models_packages",
		"models_performance",
		"models_performance_variables",
		"models_variables",
		"organization",
		"organization_details",
		"temp_artifacts",
		"users",
		"users_api_keys",
		"users_apps",
		"users_details",
		"users_files",
		"users_organization",
		"users_sessions"];

	public function __construct(
		Medoo $database,
		Logger $logger,
		Config $Config,
		HTTPClient $HTTPClient,
		Helpers $Helpers
	) {
		$this->database = $database;
		$this->logger = $logger;
		$this->Config = $Config;
		$this->HTTPClient = $HTTPClient;
		$this->Helpers = $Helpers;
		// Log anything.
		// $this->logger->addDebug("==> INFO: PANDORA\System constructed");
	}

	/**
	 * Initialize the system
	 * @return [type] [description]
	 */
	public function init() {
		$this->logger->addInfo("==> INFO: PANDORA\System initializing");
		$this->initModelPerformanceVariables();
		$this->initModelsPacakges();
		try {
			$seeder = new \PANDORA\PublicDatabases\DefaultDatasetsSeeder($this->database, $this->logger, $this->Config);
			$seedSummary = $seeder->seedDefaults(false);
			$this->logger->addInfo("==> INFO: DefaultDatasetsSeeder completed", $seedSummary);
		} catch (\Throwable $e) {
			$this->logger->addWarning("==> WARN: DefaultDatasetsSeeder skipped during init: " . $e->getMessage());
		}
	}

	/** Get server CPU, RAM and other data
	 * Source: https://github.com/jamesbachini/Server-Check-PHP
	 * @return [type] [description]
	 */
	public function getServerLoadInfo() {
		static $cachedCpuCount = null;

		$load1m = 0.0;

		// Linux CPU (1-minute load average as float; avoids sub-1.0 truncation to 0)
		$load = sys_getloadavg();
		if (is_array($load) && isset($load[0])) {
			$load1m = (float)$load[0];
		}

		if ($cachedCpuCount === null) {
			$cpuCount = 0;
			if (is_readable('/proc/cpuinfo')) {
				$cpuinfo = @file_get_contents('/proc/cpuinfo');
				if ($cpuinfo !== false) {
					$matches = preg_match_all('/^processor\s*:/m', $cpuinfo);
					if ($matches !== false && $matches > 0) {
						$cpuCount = (int)$matches;
					}
				}
			}
			if ($cpuCount < 1) {
				$cpuCount = (int)@shell_exec('nproc');
			}
			$cachedCpuCount = max(1, $cpuCount);
		}

		$cpuCount = $cachedCpuCount;
		$loadPct = round(($load1m / $cpuCount) * 100, 2);
		$cpuload = min(100, max(0, $loadPct));

		$isSystemUpdate = false;

	    $assetsPath = __DIR__ . '/../../../public/assets';
	    $filePath = $assetsPath . '/update.txt';
	    
	    if (file_exists($filePath)) {
	        $isSystemUpdate = true;
	    }

		return [
			"cpu" => $cpuload,
			"load_pct" => $loadPct,
			"load_1m" => round($load1m, 2),
			"cpu_count" => $cpuCount,
			"system_update" => $isSystemUpdate,
		];
	}


	/**
	 * Reset system data
	 * @return [type] [description]
	 */
	public function reset() {
		foreach ($this->tables as $table) {
			$this->logger->addInfo("==> INFO: PANDORA\System deleting records from: " . $table);
			try {
				$this->database->delete($table, []);
			} catch (\Throwable $e) {
				$this->logger->addWarning("==> WARN: PANDORA\System reset skipped table {$table}: " . $e->getMessage());
			}
		}
	}

	/**
	 * Checks if field is in database
	 * @param  [type] $validationTable [description]
	 * @param  [type] $validationField [description]
	 * @param  [type] $validationValue [description]
	 * @return [type]                  [description]
	 */
	public function databaseAvailability($validationTable, $validationField, $validationValue) {
		$columns = [
			'id',
		];
		$conditions = [
			$validationField => $validationValue,
		];
		$field_id = $this->database->get($validationTable, $columns, $conditions);

		return ($field_id);
	}

	/**
	 * List of all model performance measures
	 * @return [type] [description]
	 */
	private function initModelPerformanceVariables() {
		$defaults = [
			["value" => "Accuracy"],
			["value" => "AccuracyLower"],
			["value" => "AccuracyNull"],
			["value" => "AccuracyPValue"],
			["value" => "AccuracyUpper"],
			["value" => "Balanced Accuracy"],
			["value" => "BalancedAccuracy"],
			["value" => "Detection Prevalence"],
			["value" => "Detection Rate"],
			["value" => "DetectionPrevalence"],
			["value" => "DetectionRate"],
			["value" => "F1"],
			["value" => "Kappa"],
			["value" => "McnemarPValue"],
			["value" => "Neg Pred Value"],
			["value" => "NegPredValue"],
			["value" => "Pos Pred Value"],
			["value" => "PosPredValue"],
			["value" => "PositiveControl"],
			["value" => "Precision"],
			["value" => "PredictAUC"],
			["value" => "Prevalence"],
			["value" => "Recall"],
			["value" => "Sensitivity"],
			["value" => "Specificity"],
			["value" => "TrainAUC"],
			["value" => "TrainAccuracy"],
			["value" => "TrainBalanced_Accuracy"],
			["value" => "TrainDetection_Rate"],
			["value" => "TrainF1"],
			["value" => "TrainKappa"],
			["value" => "TrainMean_Balanced_Accuracy"],
			["value" => "TrainMean_Detection_Rate"],
			["value" => "TrainMean_F1"],
			["value" => "TrainMean_Neg_Pred_Value"],
			["value" => "TrainMean_Pos_Pred_Value"],
			["value" => "TrainMean_Precision"],
			["value" => "TrainMean_Recall"],
			["value" => "TrainMean_Sensitivity"],
			["value" => "TrainMean_Specificity"],
			["value" => "TrainNeg_Pred_Value"],
			["value" => "TrainPos_Pred_Value"],
			["value" => "TrainPrecision"],
			["value" => "TrainRecall"],
			["value" => "TrainSensitivity"],
			["value" => "TrainSpecificity"],
			["value" => "TrainlogLoss"],
			["value" => "TrainprAUC"],
			["value" => "prAUC"]
		];
		$existing = $this->database->select("models_performance_variables", "value") ?: [];
		$existingSet = array_flip($existing);
		$toInsert = array_values(array_filter($defaults, function ($row) use ($existingSet) {
			return !isset($existingSet[$row["value"]]);
		}));
		if (count($toInsert) > 0) {
			$this->database->insert("models_performance_variables", $toInsert);
		}
	}

	/**
	 * [initModelsPacakges description]
	 * @return [type] [description]
	 */
	private function initModelsPacakges() {
		$status = false;
	    $data = [];
	    $packages = [];

	    $proxyHost = $this->Config->get('default.analysis.server.proxy_host');
	    $proxyPort = $this->Config->get('default.analysis.server.proxy_port');
	    $baseUrl = ($proxyHost && $proxyPort)
	        ? "http://{$proxyHost}:{$proxyPort}"
	        : $this->Config->get('default.analysis.server.url');
	    $endpoint = $baseUrl . "/analysis/other/available-packages";
	    $this->logger->addInfo("==> INFO: PANDORA\System\initModelsPackages fetching packages from: " . $endpoint);

	    $startTime = time(); // Record the start time
	    $timeout = 120; // Set the retry duration

	    do {
	        try {
	            $res = $this->HTTPClient->request('GET', $endpoint, ['verify' => true, 'allow_redirects' => false, 'connect_timeout' => 15, 'timeout' => 120, 'debug' => false]);
	            if ($res->getStatusCode() === 200) {
	                if ($res->getBody()) {
	                    $data = $res->getBody()->getContents();
	                    $data = json_decode($data, true);
	                    if (is_array($data) && isset($data["data"])) {
	                        $status = true; // Successfully fetched the data
	                        $data = $data["data"];
	                        break; // Exit the loop on success
	                    }
	                }
	            }
	        } catch (\GuzzleHttp\Exception\ServerException $e) {
	            $httpError = $e->getResponse()->getBody()->getContents();
	            $this->logger->error("PANDORA\System initModelsPackages ServerException " . $httpError);
	        } catch (\GuzzleHttp\Exception\ClientException $e) {
	            $httpError = $e->getResponse()->getBody()->getContents();
	            $this->logger->error("PANDORA\System initModelsPackages ClientException " . $httpError);
	        }

	        sleep(5); // Wait for 5 seconds before retrying
	    } while (time() - $startTime < $timeout);

	    if (!$status) {
	        $this->logger->error("Failed to fetch packages after retrying for 1 minute.");
	    }
	    
		if (count($data) > 0) {
		    $status = true;
		    foreach ($data as $package_key => $package_value) {
		        $tuning_parameters = [];
				if (isset($package_value["tuning_parameters"]) && is_array($package_value["tuning_parameters"])) {
				    // Check if 'parameter' exists and is an array
				    if (isset($package_value["tuning_parameters"]["parameter"]) && is_array($package_value["tuning_parameters"]["parameter"])) {
				        foreach ($package_value["tuning_parameters"]["parameter"] as $t_key => $t_value) {
				            // Ensure 'class' and 'label' keys exist and are arrays before accessing them by $t_key
				            $tuning_parameters[$t_key] = [
				                "id" => $t_value,
				                "class" => isset($package_value["tuning_parameters"]["class"]) && is_array($package_value["tuning_parameters"]["class"]) 
				                           ? $package_value["tuning_parameters"]["class"][$t_key] ?? null 
				                           : null,
				                "label" => isset($package_value["tuning_parameters"]["label"]) && is_array($package_value["tuning_parameters"]["label"]) 
				                           ? $package_value["tuning_parameters"]["label"][$t_key] ?? null 
				                           : null,
				            ];
				        }
				    } else {
				        // Handle case where 'parameter' is not an array, assuming it's a single value
				        $tuning_parameters[] = [
				            "id" => $package_value["tuning_parameters"]["parameter"] ?? null,
				            "class" => $package_value["tuning_parameters"]["class"] ?? null,
				            "label" => $package_value["tuning_parameters"]["label"] ?? null,
				        ];
				    }
				}

		        $dependencies = is_array($package_value["dependencies"]) ? $package_value["dependencies"] : [$package_value["dependencies"]];
		        $tags = is_array($package_value["tags"]) ? $package_value["tags"] : [$package_value["tags"]];


				$package = array(
					"internal_id" => $package_key,
					"label" => (isset($package_value["label"]) ? $package_value["label"] : ""),
					"dependencies" => (count($dependencies) > 0 ? json_encode($dependencies) : Medoo::raw("NULL")),
					"classification" => intval($package_value["classification"]),
					"regression" => intval($package_value["regression"]),
					"tags" => (count($tags) > 0 ? json_encode($tags) : Medoo::raw("NULL")),
					"tuning_parameters" => (count($tuning_parameters) > 0 ? json_encode($tuning_parameters) : Medoo::raw("NULL")),
					"citations" => json_encode($package_value["citations"]),
					"licenses" => json_encode($package_value["licenses"]),
					"time_per_million" => Medoo::raw("NULL"),
					"documentation" => Medoo::raw("NULL"),
					"r_version" => $package_value["r_version"],
					"installed" => intval($package_value["installed"]),
					"created" => Medoo::raw("NOW()"),
				);

				if (!isset($packages[$package_key])) {
					$packages[$package_key] = $package;
				}
			}
			$existing = $this->database->select("models_packages", "internal_id") ?: [];
			$existingSet = array_flip($existing);
			$toInsert = [];
			foreach ($packages as $pkgKey => $pkgRow) {
				if (isset($existingSet[$pkgKey])) {
					$updateRow = $pkgRow;
					unset($updateRow["internal_id"], $updateRow["time_per_million"], $updateRow["documentation"], $updateRow["created"]);
					$this->database->update("models_packages", $updateRow, ["internal_id" => $pkgKey]);
				} else {
					$toInsert[] = $pkgRow;
				}
			}
			if (count($toInsert) > 0) {
				$this->database->insert("models_packages", $toInsert);
			}
		}
		return $status;
	}

	/**
	 * [scrapeHelpDocumentation description]
	 * @return [type] [description]
	 */
	public function scrapeHelpDocumentation() {
		$columns = [
			"id",
			"internal_id",
			"dependencies",
		];
		$conditions = [
			"documentation" => null,
		];

		$details = $this->database->select("models_packages", $columns, $conditions);

		$htmlParser = new \DOMDocument;
		$htmlParser->preserveWhiteSpace = false;
		$htmlParser->formatOutput = true;
		libxml_use_internal_errors(true);

		// Loop all packages and download documentation
		foreach ($details as $package) {
			$package_name = $package["internal_id"];
			$dependencies = json_decode($package["dependencies"], true);

			if ($dependencies !== null && !in_array($package_name, $dependencies)) {
				// Select closest dependence by calculating levenshtein
				$input = $package_name;
				// no shortest distance found, yet
				$shortest = -1;
				// loop through words to find the closest
				foreach ($dependencies as $word) {
					// calculate the distance between the input word,
					// and the current word
					$lev = levenshtein($input, $word);
					// check for an exact match
					if ($lev == 0) {
						// closest word is this one (exact match)
						$closest = $word;
						$shortest = 0;
						// break out of the loop; we've found an exact match
						break;
					}
					// if this distance is less than the next found shortest
					// distance, OR if a next shortest word has not yet been found
					if ($lev <= $shortest || $shortest < 0) {
						// set the closest match, and shortest distance
						$closest = $word;
						$shortest = $lev;
					}
				}
				$package_name = $closest;
			}

			$packageDocumentationURL = "";
			$packageDocumentationHTML = "";
			$latestPackageVersion = "";
			$responseError = "";

			try {
				// 1st get documentation URL
				$requestResults = $this->HTTPClient->request('POST', "https://www.rdocumentation.org/rstudio/view?viewer_pane=1",
					['verify' => true,
						'allow_redirects' => false,
						'connect_timeout' => 10,
						'timeout' => 30,
						'debug' => false,
						'headers' =>
						[
							'Accept' => "text/html",
							'User-Agent' => "rstudio",
							'Content-Type' => "application/json",
						],
						RequestOptions::JSON => ['called_function' => 'find_package', 'package_name' => $package_name],
					]);

				if ($requestResults->getStatusCode() === 200) {
					$htmlPage = $requestResults->getBody()->getContents();
					$prevLibxml = libxml_use_internal_errors(true);
					$htmlParser->loadHTML($htmlPage, LIBXML_NONET | LIBXML_COMPACT);
					libxml_clear_errors();
					libxml_use_internal_errors($prevLibxml);

					$sections = $htmlParser->getElementsByTagName('section');
					foreach ($sections as $section) {
						// get the class attr (strictly validate relative path on rdocumentation.org)
						$attribute = $section->getAttribute('data-uri');
						if ($attribute !== "" && preg_match('/\A\/[A-Za-z0-9._\/-]{1,200}\z/', $attribute) && strpos($attribute, '..') === false) {
							$packageDocumentationURL = "https://www.rdocumentation.org" . $attribute;
							if (($pos = strpos($attribute, "versions/")) !== FALSE) {
								$latestPackageVersion = substr($attribute, $pos);
								$latestPackageVersion = str_replace("versions/", "", $latestPackageVersion);
							}
						}
					}
				}
			} catch (\GuzzleHttp\Exception\ClientException $e) {}

			// 2nd Download documentation from URL
			if ($packageDocumentationURL !== "") {
				$requestResults = $this->HTTPClient->request('GET', $packageDocumentationURL . "/topics/" . rawurlencode((string) $package_name),
					['verify' => true,
						'allow_redirects' => false,
						'connect_timeout' => 10,
						'timeout' => 30,
						'debug' => false,
						'headers' =>
						[
							'Accept' => "text/html",
							'User-Agent' => "rstudio",
						],
					]);

				if ($requestResults->getStatusCode() === 200) {
					$packageDocumentation = $requestResults->getBody()->getContents();
					$prevLibxml = libxml_use_internal_errors(true);
					$htmlParser->loadHTML($packageDocumentation, LIBXML_NONET | LIBXML_COMPACT);
					libxml_clear_errors();
					libxml_use_internal_errors($prevLibxml);

					$finder = new \DomXPath($htmlParser);
					$classname = "container";
					$nodes = $finder->query("//*[contains(concat(' ', normalize-space(@class), ' '), ' $classname ')]");

					$tmp_dom = new \DOMDocument();
					foreach ($nodes as $node) {
						$tmp_dom->appendChild($tmp_dom->importNode($node, true));
					}
					$packageDocumentationHTML .= trim($tmp_dom->saveHTML());

					$this->database->update("models_packages", [
						"documentation" => json_encode(
							["packageName" => $package_name,
								"packageVersion" => $latestPackageVersion,
								"html_content" => $packageDocumentationHTML]
						),
					], [
						"id" => $package["id"],
					]);
				}
			}
		}
	}

	public function checkRegistrationKey($validationValue){
		$api_key = trim((string) $validationValue);
		if ($api_key === '' || strlen($api_key) > 128 || strtolower($api_key) === base64_decode("YXRvbWljbGFi")) {
			return false;
		}
		$url = 'https://pandora.atomic-lab.org/wp-json/custom/v1/registration-check';
		$url_with_api_key = $url . '?api_key=' . urlencode($api_key);

		$options = array(
		    'ssl' => array(
		        'verify_peer'       => true,
		        'verify_peer_name'  => true,
		        'allow_self_signed' => false,
		    ),
		    'http' => array(
		        'method'          => 'GET',
		        'timeout'         => 5,
		        'ignore_errors'   => true,
		        'follow_location' => 0,
		    ),
		);

		$context = stream_context_create($options);
		$http_response_header = [];
		$check_response = @file_get_contents($url_with_api_key, false, $context);
		if ($check_response === FALSE) {
		    // Fail closed on network failure or timeout (SEC-15)
		    return false;
		}
		$statusOk = false;
		if (isset($http_response_header[0]) && preg_match('/\AHTTP\/\S+\s+2\d\d\b/', $http_response_header[0])) {
		    $statusOk = true;
		}
		if (!$statusOk) {
		    return false;
		}
		$check_response_data = json_decode($check_response, true);
		return (is_array($check_response_data) && isset($check_response_data['status']) && $check_response_data['status'] === 'success');
	}
}
