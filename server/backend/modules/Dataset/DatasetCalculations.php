<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-03-15 12:09:37
 */
namespace PANDORA\Dataset;

use League\Csv\Reader;
use League\Csv\Statement;
use \Medoo\Medoo;
use \Monolog\Logger;

class DatasetCalculations {
	protected $database;
	protected $logger;

	public function __construct(
		Medoo $database,
		Logger $logger
	) {
		$this->database = $database;
		$this->logger = $logger;
		// Log anything.
		$this->logger->addInfo("==> INFO: PANDORA\Dataset\DatasetCalculations constructed");
	}
	/**
	 * Checks if we have good sample size
	 * @param  [type] $resamples      [description]
	 * @param  [type] $partitionSplit [description]
	 * @return [type]                 [description]
	 */
	public function validateSampleSize($resamples, $partitionSplit) {
		// Loop all created intersections
		foreach ($resamples as $resampleGroupDataKey => $resampleGroupDataValue) {
			$isResampleValid = true;
			$message = [];
			$totalSamples = $resampleGroupDataValue["totalSamples"];

			// Number of samples in Test set
			$minimumSamples = ($totalSamples * (100 - $partitionSplit)) / 100;
			$minimumSamples = round($minimumSamples);
			
			if ($minimumSamples < 5) {
				array_push($message, ["msg_info" => "invalid_sample_count_test", "data" => $minimumSamples]);
				$isResampleValid = false;
			}
			if ($isResampleValid === false) {
				$resamples[$resampleGroupDataKey]["isValid"] = false;
				$resamples[$resampleGroupDataKey]["isSelected"] = false;
				$resamples[$resampleGroupDataKey]["message"] = $message;
			}
		}
		return $resamples;
	}

	/**
	 * [preCSVCalculations description]
	 * @param  [type] $submitData [description]
	 * @param  [type] $filePath   [description]
	 * @return [type]             [description]
	 */
	public function preCSVCalculations($submitData, $filePath) {

		$results = [
			"name" => $submitData["feature"],
			"unique" => 0,
			"total" => 0,
			"naValues" => [],
			"totalNaValues" => 0,
			"dataType" => "numeric",
		];
		$unique_placeholder = [];

		$reader = Reader::createFromPath($filePath, 'r');
		$reader->setHeaderOffset(0);
		$results["total"] = count($reader);

		$records = (new Statement())->process($reader);

		$csv_header = $records->getHeader();
		$column_index = array_search($results["name"], $csv_header);

		$seenNumeric = false;
		$seenString = false;
		$missingTokens = ["", "na", "nan", "n/a", "null", "#n/a", "nil"];

		foreach ($records->fetchColumn($column_index) as $offset => $value) {
			$trimmedLower = strtolower(trim((string) $value));
			$isMissing = ($value === null) || in_array($trimmedLower, $missingTokens, true);
			$isNumeric = !$isMissing && is_numeric($value);

			if (!$isMissing && !isset($unique_placeholder[$value])) {
				$unique_placeholder[$value] = true;
				$results["unique"]++;
			}

			if ($isNumeric) {
				$seenNumeric = true;
			} elseif (!$isMissing) {
				$seenString = true;
			}

			if ($isNumeric === false) {
				$results["naValues"][] = $offset;
			}
		}

		if ($seenNumeric && $seenString) {
			$results["dataType"] = "mixed";
		} elseif ($seenString) {
			$results["dataType"] = "string";
		} else {
			$results["dataType"] = "numeric";
		}
		$results["totalNaValues"] = count($results["naValues"]);

		return ($results);
	}

}
