<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-05 14:36:15
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2021-02-04 10:31:53
 */
use Slim\Http\Request;
use Slim\Http\Response;

$app->get('/backend/queue/list', function (Request $request, Response $response, array $args) {
	$success = false;
	$message = array();

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$page = max(1, (int) $request->getQueryParam('page', 1));
	$limit = max(1, min(200, (int) $request->getQueryParam('limit', 20)));
	$sort = $request->getQueryParam('sort', '+');

	$filters = [];
	$queueID = $request->getQueryParam('queueID', null);
	// Only numeric filters are supported
	if ($queueID !== null && $queueID !== '') {
		preg_match_all('!\d+!', (string) $queueID, $matches);
		if (count($matches[0]) > 0) {
			$filters = array(
				"dataset_queue.id" => $matches[0],
			);
		}
	}

	$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
	$paginatedData = $DatasetQueue->getDatasetQueueList($user_id, $page, $limit, $sort, $filters);

	if ($paginatedData) {
		foreach ($paginatedData as $paginatedDataKey => $paginatedDataValue) {
			$paginatedData[$paginatedDataKey]['edit']['queueName'] = false;
		}

		$countData = 0;
		if (count($paginatedData) > 0) {
			$countData = $DatasetQueue->getDatasetQueueCount("uid", $user_id, $filters);

			$message["queueList"] = $paginatedData;
			$message["queueTotalItems"] = $countData;
			$success = true;
		}
	}

	return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Used to update Queue name in Dashboard => field click
 */
$app->post('/backend/queue/update', function (Request $request, Response $response, array $args) {
	$success = false;
	$message = "";

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$post = $request->getParsedBody();
	$submitData = false;
	if (isset($post['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($post['submitData'])), true);
	}

	if ($submitData) {
		$updateID = intval($submitData['updateID']);
		$updateAction = trim($submitData['updateAction']);
		$updateValue = trim($submitData['updateValue']);
		// Different actions
		if ($updateAction === "queueName") {
			$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
			$privilage = $DatasetQueue->isOwner($user_id, $updateID);

			if ($privilage) {
				$updateCheck = $DatasetQueue->updateTable("name", $updateValue, "id", $updateID);
				if ($updateCheck) {
					$success = true;
					$this->get('PANDORA\System\UserActivityLogger')->log(
						(int) $user_id,
						'api-backend',
						'INFO',
						sprintf('Renamed SIMON Task #%d to "%s"', $updateID, $updateValue),
						'Queue #' . $updateID,
						null,
						'simon.queue.renamed'
					);
				}
			}
		}
	}

	return $response->withJson(["success" => $success]);

});

$app->get('/backend/queue/exploration/list', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = [];
	$message = Array(
		'resamplesList' => null,
		'modelsList' => null,
		'queueDetails' => null,
		'performaceVariables' => null,
	);

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$queueID = $request->getQueryParam('queueID', 0);
	$measurements = $request->getQueryParam('measurements', []);
	
	// Outcome class to get measurements for?!
	$selectedOutcomeOptionsIDs = $request->getQueryParam('selectedOutcomeOptionsIDs', [0]);

	if (is_numeric($queueID)) {
		$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
		/** @var \PANDORA\System\AdminService $AdminService */
		$AdminService = $this->get('PANDORA\System\AdminService');
		$effectiveOwnerUid = $AdminService->resolveEffectiveQueueOwner((int) $user_id, (int) $queueID);
		$queueDetails = $DatasetQueue->getDetailsByID($queueID, $effectiveOwnerUid);

		if ($queueDetails !== false) {
			$qExploreStatus = isset($queueDetails["status"]) ? (int) $queueDetails["status"] : 0;
			if (in_array($qExploreStatus, [1, 3, 4, 8], true)) {
				$sqMap = \PANDORA\Models\TelemetryService::buildServerQueueMap($this->get('Medoo\Medoo')->pdo);
				$queueDetails["serverQueue"] = $sqMap[(int) $queueID] ?? null;
			} else {
				$queueDetails["serverQueue"] = null;
			}
			$DatasetResamplesMappings = $this->get('PANDORA\Dataset\DatasetResamplesMappings');
			$queueDetails["outcomeMappings"] =  $DatasetResamplesMappings->getMappingsForQueue($queueID);


			$ModelsPerformance = $this->get('PANDORA\Models\ModelsPerformance');

			// Get Average performance for the queue
			list($queuePerformace, $queuePerformaceVariables) = $ModelsPerformance->getPerformaceVariables([$queueID], "queueID", "MAX", $measurements, $selectedOutcomeOptionsIDs);

			if (isset($queuePerformace[$queueID])) {
				$queueDetails["performance"] = $queuePerformace[$queueID]["performance"];
			}

			$Helpers = $this->get('PANDORA\Helpers\Helpers');
			$selectedOptions = json_decode((string) ($queueDetails["selectedOptions"] ?? ''), true);
			if (!is_array($selectedOptions)) {
				$selectedOptions = [];
			}
			$queueDetails["selectedOptions"] = $selectedOptions;
			$outcomeMode = isset($selectedOptions["outcomeMode"]) ? strtolower(trim((string) $selectedOptions["outcomeMode"])) : "classification";
			if (!in_array($outcomeMode, ["classification", "regression", "survival"], true)) {
				$outcomeMode = "classification";
			}

			$DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
			$resamplesList = $DatasetResamples->getDatasetResamples($queueID, $effectiveOwnerUid);
			$resamplesListIDs = array_column($resamplesList, 'resampleID');

			list($resamplesPerformace, $resamplesPerformaceVariables) = $ModelsPerformance->getPerformaceVariables($resamplesListIDs, "resampleID", "MAX", $measurements, $selectedOutcomeOptionsIDs);

			$DatasetProportions = $this->get('PANDORA\Dataset\DatasetProportions');
			$resamplesProportions = $DatasetProportions->getDatasetResamplesProportions($resamplesListIDs);
			// Count number of unique values inside the class (null-safe for regression/survival/missing classes)
			$queueClassesOpt = (isset($queueDetails["selectedOptions"]["classes"]) && is_array($queueDetails["selectedOptions"]["classes"]))
				? $queueDetails["selectedOptions"]["classes"]
				: [];
			$queueDetails["selectedOptions"]["classes"] = $DatasetProportions->getUniqueValuesCountForClasses($resamplesListIDs, $queueClassesOpt);
			// For each proportion column add additional array key "original" and put original column name in it column7 => Outcome
			$resamplesProportions = $DatasetProportions->mapRenamedToOriginal("column_remapped", $resamplesProportions, $queueDetails["selectedOptions"]);

			// Format proportions and merge them with resamples
			$resamplesList = $DatasetProportions->mergeProportions($resamplesProportions, $resamplesList);

			// Index paired permuted null twins (data_source = 3 -> parentResampleID)
			$pairedNullByParent = [];
			foreach ($resamplesList as $rItem) {
				if (isset($rItem["dataSource"]) && intval($rItem["dataSource"]) === 3 && !empty($rItem["parentResampleID"])) {
					$pairedNullByParent[intval($rItem["parentResampleID"])] = intval($rItem["resampleID"]);
				}
			}

			$outcomeOrigName = isset($selectedOptions["outcome"][0]["original"]) ? (string) $selectedOptions["outcome"][0]["original"] : "";
			$outcomeRemappedName = isset($selectedOptions["outcome"][0]["remapped"]) ? (string) $selectedOptions["outcome"][0]["remapped"] : "";
			$mappingsCountByDrid = [];
			if (!empty($queueDetails["outcomeMappings"]) && is_array($queueDetails["outcomeMappings"])) {
				foreach ($queueDetails["outcomeMappings"] as $omRow) {
					$omDrid = isset($omRow["drid"]) ? intval($omRow["drid"]) : 0;
					$omCol = isset($omRow["class_column"]) ? (string) $omRow["class_column"] : "";
					if ($omDrid > 0 && ($outcomeRemappedName === "" || $omCol === $outcomeRemappedName)) {
						$mappingsCountByDrid[$omDrid] = ($mappingsCountByDrid[$omDrid] ?? 0) + 1;
					}
				}
			}

			$resampleById = [];
			foreach ($resamplesList as $resampleKey => $resamplesListValue) {
				$resampleID = intval($resamplesListValue["resampleID"]);
				if (isset($resamplesPerformace[$resampleID])) {
					$resamplesList[$resampleKey]["performance"] = $resamplesPerformace[$resampleID]["performance"];
				}

				$parentRid = !empty($resamplesListValue["parentResampleID"]) ? intval($resamplesListValue["parentResampleID"]) : null;
				$isPermutedNull = (isset($resamplesListValue["dataSource"]) && intval($resamplesListValue["dataSource"]) === 3);
				$pairedNullRid = (!$isPermutedNull && isset($pairedNullByParent[$resampleID])) ? intval($pairedNullByParent[$resampleID]) : null;

				$resamplesList[$resampleKey]["parentResampleID"] = $parentRid;
				$resamplesList[$resampleKey]["isPermutedNull"] = $isPermutedNull;
				$resamplesList[$resampleKey]["pairedNullResampleID"] = $pairedNullRid;

				$pt = isset($resamplesListValue["problemType"]) ? intval($resamplesListValue["problemType"]) : null;
				$isCls = ($pt === 1) || ($pt === null && $outcomeMode === "classification");
				$nTest = isset($resamplesListValue["samplesTesting"]) ? intval($resamplesListValue["samplesTesting"]) : 0;
				$nTrain = isset($resamplesListValue["samplesTraining"]) ? intval($resamplesListValue["samplesTraining"]) : 0;

				$chanceStats = null;
				if ($isCls && $nTest >= 1) {
					$classCounts = [];
					$trainClassCounts = [];
					if (!empty($resamplesListValue["proportions"]) && is_array($resamplesListValue["proportions"])) {
						foreach ($resamplesListValue["proportions"] as $propEntry) {
							$lbl = isset($propEntry["label"]) ? (string) $propEntry["label"] : "";
							if ($lbl === $outcomeOrigName || $lbl === $outcomeRemappedName) {
								if (!empty($propEntry["testing"]["numeric"]) && is_array($propEntry["testing"]["numeric"])) {
									foreach ($propEntry["testing"]["numeric"] as $clsKey => $clsCnt) {
										if ($clsKey !== "global" && is_numeric($clsCnt) && floatval($clsCnt) > 0) {
											$classCounts[$clsKey] = floatval($clsCnt);
										}
									}
								}
								if (!empty($propEntry["training"]["numeric"]) && is_array($propEntry["training"]["numeric"])) {
									foreach ($propEntry["training"]["numeric"] as $clsKey => $clsCnt) {
										if ($clsKey !== "global" && is_numeric($clsCnt) && floatval($clsCnt) > 0) {
											$trainClassCounts[$clsKey] = floatval($clsCnt);
										}
									}
								}
								break;
							}
						}
					}

					$useCounts = !empty($classCounts) ? $classCounts : $trainClassCounts;
					$numClasses = max(count($classCounts), count($trainClassCounts), intval($mappingsCountByDrid[$resampleID] ?? 0));
					if ($numClasses >= 2 && !empty($useCounts)) {
						$sumCounts = array_sum($useCounts);
						$nir = ($sumCounts > 0) ? (max($useCounts) / $sumCounts) : (1.0 / $numClasses);
						$chanceStats = $Helpers->computeResampleChanceStats($nTest, $nTrain, $numClasses, $nir);
					}
				}
				$resamplesList[$resampleKey]["chanceStats"] = $chanceStats;
				$resampleById[$resampleID] = $resamplesList[$resampleKey];
			}

			// Remove list of feature to speed up the things
			if (isset($queueDetails["selectedOptions"]["features"])) {
				unset($queueDetails["selectedOptions"]["features"]);
			}
			if (isset($queueDetails["selectedOptions"]["excludeFeatures"])) {
				unset($queueDetails["selectedOptions"]["excludeFeatures"]);
			}

			$Models = $this->get('PANDORA\Models\Models');
			$modelsList = $Models->getDatasetResamplesModels($resamplesListIDs, $effectiveOwnerUid, ["models.status IN (0, 1)"]);

			$modelsListIDs = array_column($modelsList, 'modelID');
			list($modelsPerformace, $modelsPerformaceVariables) = $ModelsPerformance->getPerformaceVariables($modelsListIDs, "modelID", "AVG", $measurements, $selectedOutcomeOptionsIDs);

			$modelsList = $Models->assignMesurmentsToModels($modelsList, $modelsPerformace, $modelsPerformaceVariables);

			$modelsListNameIDs = array_column($modelsList, 'modelName');

			$ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
			$modelPackagesDetails = !empty($modelsListNameIDs) ? $ModelsPackages->getPackages(1, null, $modelsListNameIDs) : [];

			$modelsList = $Models->assignPackageDetailsToModels($modelsList, $modelPackagesDetails);

			// Index models by (resampleID, mpid) and (resampleID, modelName) for paired real-vs-permuted comparison
			$modelsByResampleMpid = [];
			$modelsByResampleName = [];
			foreach ($modelsList as $mItem) {
				$mRid = intval($mItem["resampleID"]);
				if (!empty($mItem["mpid"])) {
					$modelsByResampleMpid[$mRid][intval($mItem["mpid"])] = $mItem;
				}
				if (!empty($mItem["modelName"])) {
					$modelsByResampleName[$mRid][(string) $mItem["modelName"]] = $mItem;
				}
			}

			foreach ($modelsList as $mKey => $mVal) {
				$mRid = intval($mVal["resampleID"]);
				$mId = intval($mVal["modelID"]);
				$rInfo = $resampleById[$mRid] ?? null;
				$isNullModel = $rInfo ? !empty($rInfo["isPermutedNull"]) : false;
				$modelsList[$mKey]["isPermutedNull"] = $isNullModel;
				$modelsList[$mKey]["parentResampleID"] = $rInfo ? ($rInfo["parentResampleID"] ?? null) : null;

				$mOk = isset($mVal["status"]) && intval($mVal["status"]) === 1;
				$mHasAcc = isset($modelsPerformace[$mId]["performance"]["Accuracy"]);

				if ($mOk && $rInfo && !empty($rInfo["chanceStats"]) && $mHasAcc) {
					$cs = $rInfo["chanceStats"];
					$nTest = intval($cs["nTest"]);
					$numClasses = intval($cs["numClasses"]);
					$acc = floatval($modelsPerformace[$mId]["performance"]["Accuracy"]);
					$kCorrect = max(0, min($nTest, intval(round($acc * $nTest))));
					$pTheo = $Helpers->binomTestGreater($kCorrect, $nTest, 1.0 / $numClasses);
					$pNir = $Helpers->binomTestGreater($kCorrect, $nTest, floatval($cs["majorityClassNIR"]));
					$theo = floatval($cs["theoreticalChance"]);
					$thr05 = floatval($cs["thresholds"]["theoretical"]["alpha05"]);
					$kThr05 = $Helpers->binomQbinom(0.95, $nTest, 1.0 / $numClasses);
					$exceeds = (($kCorrect * $numClasses) > $nTest);
					$passes05 = ($kCorrect >= $kThr05);

					$modelsList[$mKey]["chanceStats"] = [
						"nTest" => $nTest,
						"kCorrect" => $kCorrect,
						"accuracy" => round($acc, 6),
						"theoreticalChance" => $theo,
						"majorityClassNIR" => floatval($cs["majorityClassNIR"]),
						"thresholdTheoreticalAlpha05" => $thr05,
						"thresholdNIRAlpha05" => floatval($cs["thresholds"]["nir"]["alpha05"]),
						"binomPValueTheoretical" => $pTheo,
						"binomPValueNIR" => $pNir,
						"exceedsTheoreticalChance" => $exceeds,
						"passesSmallSampleAlpha05" => $passes05,
						"smallSampleWarning" => ($exceeds && !$passes05),
					];
				} else {
					$modelsList[$mKey]["chanceStats"] = null;
				}

				$nullComparison = null;
				if (!$isNullModel && $rInfo && !empty($rInfo["pairedNullResampleID"])) {
					$nullRid = intval($rInfo["pairedNullResampleID"]);
					$nullM = null;
					if (!empty($mVal["mpid"]) && isset($modelsByResampleMpid[$nullRid][intval($mVal["mpid"])])) {
						$nullM = $modelsByResampleMpid[$nullRid][intval($mVal["mpid"])];
					} elseif (!empty($mVal["modelName"]) && isset($modelsByResampleName[$nullRid][(string) $mVal["modelName"]])) {
						$nullM = $modelsByResampleName[$nullRid][(string) $mVal["modelName"]];
					}
					if ($nullM !== null) {
						$nullMid = intval($nullM["modelID"]);
						$nullOk = isset($nullM["status"]) && intval($nullM["status"]) === 1;
						$deltaFn = function (string $metricName) use ($mOk, $nullOk, $mId, $nullMid, $modelsPerformace) {
							if (!$mOk || !$nullOk) {
								return null;
							}
							if (!isset($modelsPerformace[$mId]["performance"][$metricName]) || !isset($modelsPerformace[$nullMid]["performance"][$metricName])) {
								return null;
							}
							return round(
								floatval($modelsPerformace[$mId]["performance"][$metricName]) - floatval($modelsPerformace[$nullMid]["performance"][$metricName]),
								6
							);
						};
						$nullComparison = [
							"nullModelID" => $nullMid,
							"nullResampleID" => $nullRid,
							"nullModelStatus" => intval($nullM["status"]),
							"deltaAccuracy" => $deltaFn("Accuracy"),
							"deltaBalancedAccuracy" => $deltaFn("BalancedAccuracy"),
							"deltaPredictAUC" => $deltaFn("PredictAUC"),
							"deltaTrainAUC" => $deltaFn("TrainAUC"),
						];
					}
				}
				$modelsList[$mKey]["nullComparison"] = $nullComparison;
			}

			// Custom sorting function using usort (uses recorded DB metrics to prevent 0-padded failed/missing models from outranking valid ones)
			usort($modelsList, function ($a, $b) use ($modelsPerformace, $outcomeMode) {
			    $aOk = isset($a['status']) && intval($a['status']) === 1;
			    $bOk = isset($b['status']) && intval($b['status']) === 1;
			    if ($aOk !== $bOk) {
			        return $aOk ? -1 : 1;
			    }

			    if ($outcomeMode === 'regression') {
			        $metrics = [
			            'RMSE', 'Rsquared', 'MAE', 'PearsonR', 'SpearmanRho',
			            'TrainRMSE', 'TrainRsquared', 'TrainMAE'
			        ];
			    } elseif ($outcomeMode === 'survival') {
			        $metrics = [
			            'CIndex', 'TrainCIndex', 'LogRankPValue', 'HazardRatio'
			        ];
			    } else {
			        $metrics = [
			            'Accuracy',
			            'BalancedAccuracy',
			            'PredictAUC',
			            'TrainAUC',
			            'F1',
			            'Precision',
			            'Recall',
			            'Specificity',
			            'prAUC',
			            'Kappa',
			            'NegPredValue',
			            'PosPredValue',
			            'DetectionRate',
			            'TrainAccuracy',
			            'TrainBalanced_Accuracy',
			            'TrainF1',
			            'TrainPrecision',
			            'TrainRecall',
			            'TrainSpecificity',
			            'TrainMean_Balanced_Accuracy',
			            'TrainMean_F1',
			            'TrainMean_Precision',
			            'TrainMean_Recall',
			            'TrainMean_Sensitivity',
			            'TrainMean_Specificity',
			            'TrainNeg_Pred_Value',
			            'TrainPos_Pred_Value',
			            'TrainlogLoss',
			            'TrainprAUC',
			            'RMSE', 'Rsquared', 'MAE', 'PearsonR', 'SpearmanRho',
			            'CIndex', 'TrainCIndex', 'LogRankPValue', 'HazardRatio'
			        ];
			    }
			    $lowerIsBetter = ['TrainlogLoss', 'PredictLogLoss', 'RMSE', 'TrainRMSE', 'MAE', 'TrainMAE', 'LogRankPValue'];

			    $aId = intval($a['modelID']);
			    $bId = intval($b['modelID']);

			    foreach ($metrics as $metric) {
			        $ascending = in_array($metric, $lowerIsBetter, true);
			        $defaultMissing = $ascending ? INF : -INF;
			        $aMetric = isset($modelsPerformace[$aId]['performance'][$metric]) ? floatval($modelsPerformace[$aId]['performance'][$metric]) : $defaultMissing;
			        $bMetric = isset($modelsPerformace[$bId]['performance'][$metric]) ? floatval($modelsPerformace[$bId]['performance'][$metric]) : $defaultMissing;

			        if ($aMetric != $bMetric) {
			            if ($ascending) {
			                return $aMetric > $bMetric ? 1 : -1;
			            }
			            return $aMetric < $bMetric ? 1 : -1;
			        }
			    }

			    return $aId - $bId;
			});

			$message = Array(
				'resamplesList' => $resamplesList,
				'modelsList' => $modelsList,
				'queueDetails' => $queueDetails,
				'performaceVariables' => $resamplesPerformaceVariables,
			);
		} else {
			$success = false;
		}

	} else {
		$success = false;
	}

	return $response->withJson(["success" => $success, "message" => $message]);
});

/**
 * Dashboard => modal details
 */
$app->get('/backend/queue/details', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = [];
	$queueSummaries = [];

	$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
	$DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
	$DatasetProportions = $this->get('PANDORA\Dataset\DatasetProportions');
	$DatasetResamplesMappings = $this->get('PANDORA\Dataset\DatasetResamplesMappings');
	$ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
	$Helpers = $this->get('PANDORA\Helpers\Helpers');

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$queueIDs = $request->getQueryParam('queueIDs', []);
	if (!is_array($queueIDs)) {
		$queueIDs = [$queueIDs];
	}

	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');
	$serverQueueMapCache = null;

	foreach ($queueIDs as $rawQueueID) {
		$queueID = intval($rawQueueID);
		if ($queueID <= 0) {
			continue;
		}
		$effectiveQueueUid = $AdminService->resolveEffectiveQueueOwner((int) $user_id, $queueID);
		$queueDetails = $DatasetQueue->getDetailsByID($queueID, $effectiveQueueUid);
		$queueOpts = [];
		$outcomeMode = "classification";
		$outcomeOrigName = "";
		$outcomeRemappedName = "";
		$outcomesList = [];

		if ($queueDetails !== false && is_array($queueDetails)) {
			$decodedOpts = json_decode((string) ($queueDetails["selectedOptions"] ?? ''), true);
			if (is_array($decodedOpts)) {
				$queueOpts = $decodedOpts;
			}
			$rawMode = isset($queueOpts["outcomeMode"]) ? strtolower(trim((string) $queueOpts["outcomeMode"])) : "classification";
			if (in_array($rawMode, ["classification", "regression", "survival"], true)) {
				$outcomeMode = $rawMode;
			}
			if (!empty($queueOpts["outcome"]) && is_array($queueOpts["outcome"])) {
				foreach ($queueOpts["outcome"] as $oItem) {
					if (is_array($oItem)) {
						$outcomesList[] = [
							"original" => isset($oItem["original"]) ? (string) $oItem["original"] : "",
							"remapped" => isset($oItem["remapped"]) ? (string) $oItem["remapped"] : "",
							"uniqueCount" => isset($oItem["unique_count"]) ? intval($oItem["unique_count"]) : null,
						];
					}
				}
			}
			if (!empty($outcomesList[0])) {
				$outcomeOrigName = $outcomesList[0]["original"];
				$outcomeRemappedName = $outcomesList[0]["remapped"];
			}

			$rawPkgs = json_decode((string) ($queueDetails["packages"] ?? ''), true);
			$pkgIds = [];
			if (is_array($rawPkgs)) {
				foreach ($rawPkgs as $pEntry) {
					$pid = is_array($pEntry) ? intval($pEntry["packageID"] ?? 0) : intval($pEntry);
					if ($pid > 0) {
						$pkgIds[$pid] = $pid;
					}
				}
			}
			$configuredPackages = [];
			if (!empty($pkgIds)) {
				$pkgRows = $ModelsPackages->getPackages([0, 1], array_values($pkgIds));
				if (is_array($pkgRows)) {
					foreach ($pkgRows as $pRow) {
						$configuredPackages[] = [
							"id" => intval($pRow["id"] ?? 0),
							"internal_id" => (string) ($pRow["internal_id"] ?? ""),
							"label" => (string) ($pRow["label"] ?? ($pRow["internal_id"] ?? "")),
						];
					}
				}
			}

			$preProcessArr = [];
			if (!empty($queueOpts["preProcess"]) && is_array($queueOpts["preProcess"])) {
				foreach ($queueOpts["preProcess"] as $pp) {
					if (is_string($pp) && trim($pp) !== "") {
						$preProcessArr[] = trim($pp);
					}
				}
			}

			$groupColLabel = null;
			if (!empty($queueOpts["groupColumn"])) {
				if (is_array($queueOpts["groupColumn"])) {
					$groupColLabel = (string) ($queueOpts["groupColumn"]["original"] ?? ($queueOpts["groupColumn"]["remapped"] ?? ""));
				} elseif (is_string($queueOpts["groupColumn"])) {
					$groupColLabel = trim($queueOpts["groupColumn"]);
				}
				if ($groupColLabel === "") {
					$groupColLabel = null;
				}
			}

			$survTimeLabel = null;
			if (!empty($queueOpts["survivalTimeColumn"])) {
				if (is_array($queueOpts["survivalTimeColumn"])) {
					$survTimeLabel = (string) ($queueOpts["survivalTimeColumn"]["original"] ?? ($queueOpts["survivalTimeColumn"]["remapped"] ?? ""));
				} elseif (is_string($queueOpts["survivalTimeColumn"])) {
					$survTimeLabel = trim($queueOpts["survivalTimeColumn"]);
				}
				if ($survTimeLabel === "") {
					$survTimeLabel = null;
				}
			}

			$featuresCount = (!empty($queueOpts["features"]) && is_array($queueOpts["features"])) ? count($queueOpts["features"]) : 0;
			$partitionSplit = isset($queueOpts["partitionSplit"]) && is_numeric($queueOpts["partitionSplit"])
				? intval($queueOpts["partitionSplit"])
				: null;
			$imbalanceSampling = isset($queueOpts["imbalanceSampling"]) ? trim((string) $queueOpts["imbalanceSampling"]) : "none";
			if ($imbalanceSampling === "") {
				$imbalanceSampling = "none";
			}

			$qDetailStatus = intval($queueDetails["status"] ?? 0);
			$detailServerQueue = null;
			if (in_array($qDetailStatus, [1, 3, 4, 8], true)) {
				if ($serverQueueMapCache === null) {
					$serverQueueMapCache = \PANDORA\Models\TelemetryService::buildServerQueueMap($this->get('Medoo\Medoo')->pdo);
				}
				$detailServerQueue = $serverQueueMapCache[$queueID] ?? null;
			}

			$queueSummaries[$queueID] = [
				"queueID" => $queueID,
				"queueName" => (string) ($queueDetails["queueName"] ?? ""),
				"status" => $qDetailStatus,
				"serverQueue" => $detailServerQueue,
				"created" => $queueDetails["created"] ?? null,
				"updated" => $queueDetails["updated"] ?? null,
				"queueProcessingTime" => intval($queueDetails["queueProcessingTime"] ?? 0),
				"queueExtraction" => intval($queueDetails["queueExtraction"] ?? 0),
				"backwardSelection" => intval($queueDetails["backwardSelection"] ?? 0),
				"impute" => intval($queueDetails["impute"] ?? 0),
				"sparsity" => floatval($queueDetails["sparsity"] ?? 0),
				"outcomeMode" => $outcomeMode,
				"outcomes" => $outcomesList,
				"survivalTimeColumn" => $survTimeLabel,
				"groupColumn" => $groupColLabel,
				"imbalanceSampling" => $imbalanceSampling,
				"permuteLabels" => !empty($queueOpts["permuteLabels"]),
				"partitionSplit" => $partitionSplit,
				"preProcess" => $preProcessArr,
				"featuresCount" => $featuresCount,
				"packagesCount" => count($pkgIds),
				"configuredPackages" => $configuredPackages,
				"resamplesTotal" => intval($queueDetails["resamplesTotal"] ?? 0),
				"modelsTotal" => intval($queueDetails["modelsTotal"] ?? 0),
				"modelsSuccess" => intval($queueDetails["modelsSuccess"] ?? 0),
				"modelsFailed" => intval($queueDetails["modelsFailed"] ?? 0),
				"modelsRunning" => intval($queueDetails["modelsRunning"] ?? 0),
				"modelsSkipped" => intval($queueDetails["modelsSkipped"] ?? 0),
			];
		}

		$data = $DatasetResamples->getDatasetResamples($queueID, $effectiveQueueUid);
		if (!empty($data) && is_array($data)) {
			$resampleIDsForQueue = array_column($data, 'resampleID');
			$pairedNullByParent = [];
			foreach ($data as $rRow) {
				if (isset($rRow["dataSource"]) && intval($rRow["dataSource"]) === 3 && !empty($rRow["parentResampleID"])) {
					$pairedNullByParent[intval($rRow["parentResampleID"])] = intval($rRow["resampleID"]);
				}
			}

			$mappingsCountByDrid = [];
			$outcomeMappings = $DatasetResamplesMappings->getMappingsForQueue($queueID);
			if (!empty($outcomeMappings) && is_array($outcomeMappings)) {
				foreach ($outcomeMappings as $omRow) {
					$omDrid = isset($omRow["drid"]) ? intval($omRow["drid"]) : 0;
					$omCol = isset($omRow["class_column"]) ? (string) $omRow["class_column"] : "";
					if ($omDrid > 0 && ($outcomeRemappedName === "" || $omCol === $outcomeRemappedName)) {
						$mappingsCountByDrid[$omDrid] = ($mappingsCountByDrid[$omDrid] ?? 0) + 1;
					}
				}
			}

			if (!empty($resampleIDsForQueue) && !empty($queueOpts)) {
				$resamplesProportions = $DatasetProportions->getDatasetResamplesProportions($resampleIDsForQueue);
				$resamplesProportions = $DatasetProportions->mapRenamedToOriginal("column_remapped", $resamplesProportions, $queueOpts);
				$data = $DatasetProportions->mergeProportions($resamplesProportions, $data);
			}

			foreach ($data as $rIdx => $rItem) {
				$rid = intval($rItem["resampleID"] ?? 0);
				$ds = intval($rItem["dataSource"] ?? 1);
				$isPermutedNull = ($ds === 3);
				$parentRid = !empty($rItem["parentResampleID"]) ? intval($rItem["parentResampleID"]) : null;
				$pairedNullRid = (!$isPermutedNull && isset($pairedNullByParent[$rid])) ? intval($pairedNullByParent[$rid]) : null;

				if ($ds === 3) {
					$dsLabel = "Permuted Null";
				} elseif ($ds === 2) {
					$dsLabel = "Original RFE";
				} elseif ($ds === 0) {
					$dsLabel = "RFE";
				} else {
					$dsLabel = "Initial";
				}

				$rOutcomeLabel = $outcomeOrigName;
				if (!empty($rItem["selectedOptions"]) && is_string($rItem["selectedOptions"])) {
					$rOpts = json_decode($rItem["selectedOptions"], true);
					if (is_array($rOpts) && !empty($rOpts["outcome"]["original"])) {
						$rOutcomeLabel = (string) $rOpts["outcome"]["original"];
					}
				}

				$pt = isset($rItem["problemType"]) ? intval($rItem["problemType"]) : null;
				$isCls = ($pt === 1) || ($pt === null && $outcomeMode === "classification");
				$nTest = isset($rItem["samplesTesting"]) ? intval($rItem["samplesTesting"]) : 0;
				$nTrain = isset($rItem["samplesTraining"]) ? intval($rItem["samplesTraining"]) : 0;
				$chanceStats = null;

				if ($isCls && $nTest >= 1) {
					$classCounts = [];
					$trainClassCounts = [];
					if (!empty($rItem["proportions"]) && is_array($rItem["proportions"])) {
						foreach ($rItem["proportions"] as $propEntry) {
							$lbl = isset($propEntry["label"]) ? (string) $propEntry["label"] : "";
							if ($lbl === $rOutcomeLabel || $lbl === $outcomeOrigName || $lbl === $outcomeRemappedName) {
								if (!empty($propEntry["testing"]["numeric"]) && is_array($propEntry["testing"]["numeric"])) {
									foreach ($propEntry["testing"]["numeric"] as $clsKey => $clsCnt) {
										if ($clsKey !== "global" && is_numeric($clsCnt) && floatval($clsCnt) > 0) {
											$classCounts[$clsKey] = floatval($clsCnt);
										}
									}
								}
								if (!empty($propEntry["training"]["numeric"]) && is_array($propEntry["training"]["numeric"])) {
									foreach ($propEntry["training"]["numeric"] as $clsKey => $clsCnt) {
										if ($clsKey !== "global" && is_numeric($clsCnt) && floatval($clsCnt) > 0) {
											$trainClassCounts[$clsKey] = floatval($clsCnt);
										}
									}
								}
								break;
							}
						}
					}
					$useCounts = !empty($classCounts) ? $classCounts : $trainClassCounts;
					$numClasses = max(count($classCounts), count($trainClassCounts), intval($mappingsCountByDrid[$rid] ?? 0));
					if ($numClasses >= 2 && !empty($useCounts)) {
						$sumCounts = array_sum($useCounts);
						$nir = ($sumCounts > 0) ? (max($useCounts) / $sumCounts) : (1.0 / $numClasses);
						$chanceStats = $Helpers->computeResampleChanceStats($nTest, $nTrain, $numClasses, $nir);
					}
				}

				$data[$rIdx]["outcomeLabel"] = $rOutcomeLabel;
				$data[$rIdx]["dataSourceLabel"] = $dsLabel;
				$data[$rIdx]["isPermutedNull"] = $isPermutedNull;
				$data[$rIdx]["parentResampleID"] = $parentRid;
				$data[$rIdx]["pairedNullResampleID"] = $pairedNullRid;
				$data[$rIdx]["chanceStats"] = $chanceStats;
			}
		}

		$message = array_merge($message, $data);
	}

	if (count($message) < 1 && count($queueSummaries) < 1) {
		$success = false;
	}

	$primarySummary = count($queueSummaries) > 0 ? reset($queueSummaries) : null;

	return $response->withJson([
		"success" => $success,
		"message" => $message,
		"queueSummary" => $primarySummary,
		"queueSummaries" => (object) $queueSummaries,
	]);
});

$app->get('/backend/queue/resamples/details', function (Request $request, Response $response, array $args) {
	$success = true;

	$data = Array(
		'modelsList' => null,
		'performaceVariables' => null,
	);

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$resampleIDs = $request->getQueryParam('resampleIDs', 0);
	$measurements = $request->getQueryParam('measurements', []);

	if (is_array($resampleIDs)) {

		$Models = $this->get('PANDORA\Models\Models');
		/** @var \PANDORA\System\AdminService $AdminService */
		$AdminService = $this->get('PANDORA\System\AdminService');
		$effectiveResampleUid = $AdminService->resolveEffectiveResampleOwner((int) $user_id, $resampleIDs);

		// $modelsWhereClause = [($hideFailedModels === false ? "models.error LIKE '%'" : "models.error = ''")];
		$modelsWhereClause = [];
		$modelsList = $Models->getDatasetResamplesModels($resampleIDs, $effectiveResampleUid, $modelsWhereClause);

		$modelsListIDs = array_column($modelsList, 'modelID');
		$ModelsPerformance = $this->get('PANDORA\Models\ModelsPerformance');

		list($modelsPerformace, $modelsPerformaceVariables) = $ModelsPerformance->getPerformaceVariables($modelsListIDs, "modelID", "MAX", $measurements);
		$modelsList = $Models->assignMesurmentsToModels($modelsList, $modelsPerformace, $modelsPerformaceVariables);

		$modelsListNameIDs = array_values(array_unique(array_filter(array_column($modelsList, 'modelName'))));
		$ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
		$modelPackagesDetails = !empty($modelsListNameIDs) ? $ModelsPackages->getPackages([0, 1], null, $modelsListNameIDs) : [];
		$modelsList = $Models->assignPackageDetailsToModels($modelsList, $modelPackagesDetails);

		$detectedProblemType = 1;
		foreach ($modelsList as $mIdx => $mRow) {
			$mid = intval($mRow["modelID"] ?? 0);
			$ds = intval($mRow["dataSource"] ?? 1);
			$pt = isset($mRow["problemType"]) && $mRow["problemType"] !== null ? intval($mRow["problemType"]) : 0;
			if ($pt === 2 || $pt === 4) {
				$detectedProblemType = $pt;
			}
			$modelsList[$mIdx]["isPermutedNull"] = ($ds === 3);
			$modelsList[$mIdx]["hasRecordedMetrics"] = isset($modelsPerformace[$mid]) && !empty($modelsPerformace[$mid]["performance"]);
			$mStatus = isset($mRow["status"]) ? intval($mRow["status"]) : 0;
			if ($mStatus === 0) {
				$rawErr = isset($mRow["error"]) && $mRow["error"] !== null ? (string) $mRow["error"] : null;
				$rawCode = isset($mRow["error_code"]) && $mRow["error_code"] !== null ? (string) $mRow["error_code"] : null;
				$errInfo = \PANDORA\Models\TelemetryService::describeError(
					\PANDORA\Models\TelemetryService::classifyErrorCode($rawCode, $rawErr),
					$rawErr
				);
				$modelsList[$mIdx]["errorCode"] = $errInfo["errorCode"];
				$modelsList[$mIdx]["errorSummary"] = $errInfo["errorSummary"];
				$modelsList[$mIdx]["remediationHint"] = $errInfo["remediationHint"];
			} elseif ($mStatus === 3) {
				$rawErr = isset($mRow["error"]) && $mRow["error"] !== null ? (string) $mRow["error"] : null;
				$rawCode = isset($mRow["error_code"]) && $mRow["error_code"] !== null ? (string) $mRow["error_code"] : null;
				$skipInfo = \PANDORA\Models\TelemetryService::describeSkip($rawCode, $rawErr);
				$modelsList[$mIdx]["errorCode"] = $skipInfo["errorCode"];
				$modelsList[$mIdx]["errorSummary"] = $skipInfo["errorSummary"];
				$modelsList[$mIdx]["remediationHint"] = $skipInfo["remediationHint"];
			} else {
				$modelsList[$mIdx]["errorCode"] = null;
				$modelsList[$mIdx]["errorSummary"] = null;
				$modelsList[$mIdx]["remediationHint"] = null;
			}
		}
		if ($detectedProblemType === 1) {
			if (in_array("CIndex", $modelsPerformaceVariables, true)) {
				$detectedProblemType = 4;
			} elseif (in_array("RMSE", $modelsPerformaceVariables, true) && !in_array("Accuracy", $modelsPerformaceVariables, true)) {
				$detectedProblemType = 2;
			}
		}

		usort($modelsList, function ($a, $b) use ($modelsPerformace, $detectedProblemType) {
			$aOk = isset($a['status']) && intval($a['status']) === 1;
			$bOk = isset($b['status']) && intval($b['status']) === 1;
			if ($aOk !== $bOk) {
				return $aOk ? -1 : 1;
			}

			$aNull = !empty($a['isPermutedNull']);
			$bNull = !empty($b['isPermutedNull']);
			if ($aNull !== $bNull) {
				return $aNull ? 1 : -1;
			}

			if ($detectedProblemType === 2) {
				$metrics = ['RMSE', 'Rsquared', 'MAE', 'PearsonR', 'SpearmanRho', 'TrainRMSE', 'TrainRsquared', 'TrainMAE'];
			} elseif ($detectedProblemType === 4) {
				$metrics = ['CIndex', 'TrainCIndex', 'LogRankPValue', 'HazardRatio'];
			} else {
				$metrics = [
					'Accuracy', 'BalancedAccuracy', 'PredictAUC', 'TrainAUC', 'F1',
					'Precision', 'Recall', 'Specificity', 'prAUC', 'Kappa',
					'TrainAccuracy', 'RMSE', 'Rsquared', 'CIndex'
				];
			}
			$lowerIsBetter = ['TrainlogLoss', 'PredictLogLoss', 'RMSE', 'TrainRMSE', 'MAE', 'TrainMAE', 'LogRankPValue'];

			$aId = intval($a['modelID'] ?? 0);
			$bId = intval($b['modelID'] ?? 0);
			foreach ($metrics as $metric) {
				$ascending = in_array($metric, $lowerIsBetter, true);
				$defaultMissing = $ascending ? INF : -INF;
				$aMetric = isset($modelsPerformace[$aId]['performance'][$metric]) ? floatval($modelsPerformace[$aId]['performance'][$metric]) : $defaultMissing;
				$bMetric = isset($modelsPerformace[$bId]['performance'][$metric]) ? floatval($modelsPerformace[$bId]['performance'][$metric]) : $defaultMissing;
				if ($aMetric != $bMetric) {
					if ($ascending) {
						return $aMetric > $bMetric ? 1 : -1;
					}
					return $aMetric < $bMetric ? 1 : -1;
				}
			}
			return $aId - $bId;
		});

		$realRank = 0;
		foreach ($modelsList as $mIdx => $mRow) {
			$isOk = isset($mRow['status']) && intval($mRow['status']) === 1;
			if ($isOk && empty($mRow['isPermutedNull'])) {
				$realRank += 1;
				$modelsList[$mIdx]['rank'] = $realRank;
			} else {
				$modelsList[$mIdx]['rank'] = null;
			}
		}

		$data = Array(
			'modelsList' => $modelsList,
			'performaceVariables' => $modelsPerformaceVariables,
		);

	} else {
		$success = false;
	}

	return $response->withJson(["success" => $success, "data" => $data]);
});

/**
 * Suggest features of requested re-sample ID
 *
 * @param  {object} Containing 3 variables
 * resampleID: database ID of the resample, userInput: user inputed string, inputType: features, outcome, classes
 *
 * @return {json} JSON encoded API response object
 */
$app->get('/backend/queue/resamples/features/suggest/{submitData:.*}', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = [];
	$data = "";

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url');

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$resampleID = false;
	$userInput = "";
	$inputType = "outcome_classes";

	$submitData = false;
	if (isset($args['submitData'])) {
		$submitData = json_decode(base64_decode(urldecode($args['submitData'])), true);
		if ($submitData) {
			$resampleID = (int) $submitData['resampleID'];
			$userInput = (string) $submitData['userInput'];
			$inputType = (string) $submitData['inputType'];
		}
	}

	if ($resampleID) {
		$DatasetResamples = $this->get('PANDORA\Dataset\DatasetResamples');
		/** @var \PANDORA\System\AdminService $AdminService */
		$AdminService = $this->get('PANDORA\System\AdminService');
		$effectiveSuggestUid = $AdminService->resolveEffectiveResampleOwner((int) $user_id, [$resampleID]);
		$options = $DatasetResamples->getResampleOptions($resampleID, $effectiveSuggestUid);

		$DatasetProportions = $this->get('PANDORA\Dataset\DatasetProportions');

		if ($inputType === "features") {
			$data = $DatasetProportions->mapRenamedToOriginal("remapped", $options["resampleOptions"]["features"], $options["queueOptions"]);
		} else if ($inputType === "outcome") {
			$data = $options["queueOptions"]["outcome"];
		} else if ($inputType === "classes") {
			$data = $options["queueOptions"]["classes"];
		} else {
			$data = array_merge($options["queueOptions"]["outcome"], $options["queueOptions"]["classes"]);
		}

		if (trim($userInput) !== "") {
			usort($data, function ($a, $b) use ($userInput) {
				similar_text($userInput, $a["original"], $percentA);
				similar_text($userInput, $b["original"], $percentB);

				return $percentA === $percentB ? 0 : ($percentA > $percentB ? -1 : 1);
			});
		}

		$data = array_slice($data, 0, 50);
		$data = array_values($data);

	} else {
		$success = false;
	}

	return $response->withJson(["success" => $success, "data" => $data]);
});

/**
 * Live queue execution telemetry with planned-vs-actual model grid,
 * normalized failure diagnostics, elapsed time, ETA, and heartbeat staleness.
 */
$app->get('/backend/queue/{id}/telemetry', function (Request $request, Response $response, array $args) {
	$user_details = $request->getAttribute('user');
	$user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
	if ($user_id <= 0) {
		return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
	}

	$rawId = isset($args['id']) ? trim((string) $args['id']) : '';
	if ($rawId === '' || !ctype_digit($rawId) || (int) $rawId <= 0) {
		return $response->withJson(["success" => false, "message" => "A valid positive integer queue ID is required."], 400);
	}
	$queueId = (int) $rawId;

	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');
	/** @var \PANDORA\Dataset\DatasetQueue $DatasetQueue */
	$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
	$isGlobalAdmin = $AdminService->isGlobalAdmin($user_id);
	if (!$isGlobalAdmin && !$DatasetQueue->isOwner($user_id, $queueId)) {
		return $response->withJson(["success" => false, "message" => "Queue not found or access denied."], 403);
	}

	$database = $this->get('Medoo\Medoo');
	$telemetry = \PANDORA\Models\TelemetryService::getQueueTelemetry($database->pdo, $queueId, true);
	if ($telemetry === null) {
		return $response->withJson(["success" => false, "message" => "Queue not found."], 404);
	}

	return $response->withJson(["success" => true, "message" => $telemetry]);
});

/**
 * Retrieve normalized queue configuration for 1-click Clone & Tweak workflows.
 * Verifies source file presence in DB & on disk and provides safe fallbacks for legacy queues.
 */
$app->get('/backend/queue/{queueID:[0-9]+}/config', function (Request $request, Response $response, array $args) {
	$user_details = $request->getAttribute('user');
	$user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
	if ($user_id <= 0) {
		return $response->withJson([
			"success" => false,
			"errorCode" => "UNAUTHORIZED",
			"message" => "Authentication required.",
		], 401);
	}

	$queueID = isset($args['queueID']) ? (int) $args['queueID'] : 0;
	if ($queueID <= 0) {
		return $response->withJson([
			"success" => false,
			"errorCode" => "QUEUE_NOT_FOUND",
			"message" => "Analysis task not found or access denied.",
		], 404);
	}

	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');
	/** @var \PANDORA\Dataset\DatasetQueue $DatasetQueue */
	$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
	$effectiveOwnerUid = $AdminService->resolveEffectiveQueueOwner($user_id, $queueID);
	$queueRow = $DatasetQueue->getDetailsByID($queueID, $effectiveOwnerUid);

	if ($queueRow === false || !is_array($queueRow)) {
		return $response->withJson([
			"success" => false,
			"errorCode" => "QUEUE_NOT_FOUND",
			"message" => "Analysis task not found or access denied.",
		], 404);
	}

	$warnings = [];
	$config = $this->get('Noodlehaus\Config');
	/** @var \PANDORA\Users\UsersFiles $UsersFiles */
	$UsersFiles = $this->get('PANDORA\Users\UsersFiles');

	// Verify source dataset record in users_files and archive presence on disk
	$ufid = isset($queueRow['ufid']) && is_numeric($queueRow['ufid']) ? (int) $queueRow['ufid'] : 0;
	$fileRow = ($ufid > 0)
		? $UsersFiles->getFileDetails(
			$ufid,
			['id', 'uid', 'item_type', 'file_path', 'display_filename', 'extension', 'rows_total', 'columns_total', 'catalog_path', 'details'],
			false
		)
		: false;

	$dbExists = is_array($fileRow) && !empty($fileRow['id']);
	$diskExists = false;
	$uploadDirectory = null;
	$rowsTotal = null;
	$columnsTotal = null;
	$displayFilename = '';
	$cleanExtension = '';
	$basename = '';
	$itemType = null;

	if ($dbExists) {
		$rawFilePath = isset($fileRow['file_path']) ? trim(str_replace('\\', '/', (string) $fileRow['file_path']), '/') : '';
		if ($rawFilePath !== '') {
			$fullFilePath = \PANDORA\System\FileSystem::resolveLocalStoragePath($config, $rawFilePath);
			$diskExists = ($fullFilePath !== null && is_file($fullFilePath));

			$dirPath = dirname($rawFilePath);
			if ($dirPath !== '.' && $dirPath !== '') {
				$strippedDir = preg_replace('#^users/\d+/#', '', $dirPath);
				$uploadDirectory = ($strippedDir !== null && $strippedDir !== '') ? $strippedDir : $dirPath;
			}
		}

		$displayFilename = (string) ($fileRow['display_filename'] ?? '');
		$rawExtension = trim((string) ($fileRow['extension'] ?? ''));
		$cleanExtension = ltrim($rawExtension, '.');
		$basename = $displayFilename;
		if ($displayFilename !== '' && $cleanExtension !== '') {
			$dotExt = '.' . $cleanExtension;
			if (strlen($displayFilename) < strlen($dotExt) || strcasecmp(substr($displayFilename, -strlen($dotExt)), $dotExt) !== 0) {
				$basename = $displayFilename . $dotExt;
			}
		}
		if (isset($fileRow['item_type']) && is_numeric($fileRow['item_type'])) {
			$itemType = (int) $fileRow['item_type'];
		}

		$fileDetails = [];
		if (isset($fileRow['details'])) {
			if (is_array($fileRow['details'])) {
				$fileDetails = $fileRow['details'];
			} elseif (is_string($fileRow['details']) && trim($fileRow['details']) !== '') {
				$decodedFileDetails = json_decode($fileRow['details'], true);
				if (is_array($decodedFileDetails)) {
					$fileDetails = $decodedFileDetails;
				}
			}
		}

		if (isset($fileRow['rows_total']) && is_numeric($fileRow['rows_total']) && (int) $fileRow['rows_total'] > 0) {
			$rowsTotal = (int) $fileRow['rows_total'];
		} elseif (isset($fileDetails['rows_total']) && is_numeric($fileDetails['rows_total']) && (int) $fileDetails['rows_total'] > 0) {
			$rowsTotal = (int) $fileDetails['rows_total'];
		}

		if (isset($fileRow['columns_total']) && is_numeric($fileRow['columns_total']) && (int) $fileRow['columns_total'] > 0) {
			$columnsTotal = (int) $fileRow['columns_total'];
		} elseif (isset($fileDetails['columns_total']) && is_numeric($fileDetails['columns_total']) && (int) $fileDetails['columns_total'] > 0) {
			$columnsTotal = (int) $fileDetails['columns_total'];
		} elseif (isset($fileDetails['header']['formatted']) && is_array($fileDetails['header']['formatted']) && count($fileDetails['header']['formatted']) > 0) {
			$columnsTotal = count($fileDetails['header']['formatted']);
		} elseif (isset($fileDetails['header']['original']) && is_string($fileDetails['header']['original']) && trim($fileDetails['header']['original']) !== '') {
			$rawHeaderLine = $fileDetails['header']['original'];
			$headerDelim = (strpos($rawHeaderLine, "\t") !== false && strpos($rawHeaderLine, ',') === false) ? "\t" : ',';
			$parsedHeaderCols = str_getcsv($rawHeaderLine, $headerDelim, '"', '');
			if (is_array($parsedHeaderCols) && count($parsedHeaderCols) > 0) {
				$columnsTotal = count($parsedHeaderCols);
			}
		}
	}

	$sourceExists = ($dbExists && $diskExists);
	if (!$sourceExists) {
		$warnings[] = 'SOURCE_FILE_MISSING';
	}

	$sourceFile = [
		'id' => $ufid > 0 ? $ufid : null,
		'exists' => $sourceExists,
		'dbExists' => $dbExists,
		'diskExists' => $diskExists,
		'display_filename' => $displayFilename,
		'basename' => $basename,
		'extension' => $cleanExtension,
		'item_type' => $itemType,
		'upload_directory' => $uploadDirectory,
		'rows_total' => $rowsTotal,
		'columns_total' => $columnsTotal,
	];

	// Safely decode dataset_queue.selectedOptions JSON
	$rawQueueOpts = [];
	$rawSelectedOptionsStr = isset($queueRow['selectedOptions']) && is_string($queueRow['selectedOptions'])
		? trim($queueRow['selectedOptions'])
		: '';
	if ($rawSelectedOptionsStr !== '') {
		$decodedQueueOpts = json_decode($rawSelectedOptionsStr, true);
		if (is_array($decodedQueueOpts)) {
			$rawQueueOpts = $decodedQueueOpts;
		} else {
			$warnings[] = 'SELECTED_OPTIONS_CORRUPT';
		}
	}

	// Load associated dataset_resamples ordered by id ASC for legacy fallbacks
	/** @var \Medoo\Medoo $database */
	$database = $this->get('Medoo\Medoo');
	$resampleRows = $database->select('dataset_resamples', [
		'id [Int]',
		'data_source [Int]',
		'problemType',
		'selectedOptions',
	], [
		'dqid' => $queueID,
		'ORDER' => ['id' => 'ASC'],
	]);
	if (!is_array($resampleRows)) {
		$resampleRows = [];
	}

	$decodedResampleOpts = [];
	foreach ($resampleRows as $rIdx => $rRow) {
		$rOpts = [];
		if (isset($rRow['selectedOptions']) && is_string($rRow['selectedOptions']) && trim($rRow['selectedOptions']) !== '') {
			$tmpROpts = json_decode($rRow['selectedOptions'], true);
			if (is_array($tmpROpts)) {
				$rOpts = $tmpROpts;
			}
		}
		$decodedResampleOpts[$rIdx] = $rOpts;
	}

	// Normalize column entries (single object, array of objects, or strings) into consistent arrays
	$normalizeColumnArray = static function ($raw): array {
		if ($raw === null || $raw === '' || $raw === false) {
			return [];
		}
		if (is_string($raw)) {
			$trimmed = trim($raw);
			return $trimmed !== '' ? [['original' => $trimmed, 'remapped' => $trimmed]] : [];
		}
		if (!is_array($raw)) {
			return [];
		}
		if (array_key_exists('remapped', $raw) || array_key_exists('original', $raw)) {
			$rem = isset($raw['remapped']) && is_scalar($raw['remapped']) ? trim((string) $raw['remapped']) : '';
			$orig = isset($raw['original']) && is_scalar($raw['original']) ? trim((string) $raw['original']) : '';
			return ($rem !== '' || $orig !== '') ? [$raw] : [];
		}
		$out = [];
		foreach ($raw as $item) {
			if (is_array($item)) {
				$rem = isset($item['remapped']) && is_scalar($item['remapped']) ? trim((string) $item['remapped']) : '';
				$orig = isset($item['original']) && is_scalar($item['original']) ? trim((string) $item['original']) : '';
				if ($rem !== '' || $orig !== '') {
					$out[] = $item;
				}
			} elseif (is_string($item)) {
				$trimmed = trim($item);
				if ($trimmed !== '') {
					$out[] = ['original' => $trimmed, 'remapped' => $trimmed];
				}
			}
		}
		return array_values($out);
	};

	$features = $normalizeColumnArray($rawQueueOpts['features'] ?? []);
	$excludeFeatures = $normalizeColumnArray($rawQueueOpts['excludeFeatures'] ?? []);
	$outcome = $normalizeColumnArray($rawQueueOpts['outcome'] ?? []);
	$classes = $normalizeColumnArray($rawQueueOpts['classes'] ?? []);
	$formula = $normalizeColumnArray($rawQueueOpts['formula'] ?? []);
	$timeSeriesRaw = $rawQueueOpts['time_series'] ?? ($rawQueueOpts['timeSeriesDate'] ?? ($rawQueueOpts['timeColumn'] ?? []));
	$timeSeries = $normalizeColumnArray($timeSeriesRaw);
	$survivalTimeColumn = $normalizeColumnArray($rawQueueOpts['survivalTimeColumn'] ?? []);
	$groupColumn = $normalizeColumnArray($rawQueueOpts['groupColumn'] ?? []);
	$batchColumn = $normalizeColumnArray($rawQueueOpts['batchColumn'] ?? []);
	$residualizeCovariates = $normalizeColumnArray($rawQueueOpts['residualizeCovariates'] ?? []);

	$preProcess = [];
	$rawPreProcess = $rawQueueOpts['preProcess'] ?? [];
	if (is_string($rawPreProcess) && trim($rawPreProcess) !== '') {
		$rawPreProcess = [$rawPreProcess];
	}
	if (is_array($rawPreProcess)) {
		foreach ($rawPreProcess as $pp) {
			if (is_scalar($pp)) {
				$token = trim((string) $pp);
				if ($token !== '' && !in_array($token, $preProcess, true)) {
					$preProcess[] = $token;
				}
			}
		}
	}

	$partitionSplit = (isset($rawQueueOpts['partitionSplit']) && is_numeric($rawQueueOpts['partitionSplit']) && (int) $rawQueueOpts['partitionSplit'] > 0)
		? (int) round((float) $rawQueueOpts['partitionSplit'])
		: 75;

	// Resolve modelProcessingTimeLimit in clamped minutes [1, 120], fallback 5
	$modelProcessingTimeLimit = null;
	if (isset($rawQueueOpts['modelProcessingTimeLimit']) && is_numeric($rawQueueOpts['modelProcessingTimeLimit'])) {
		$rawLimitVal = (float) $rawQueueOpts['modelProcessingTimeLimit'];
		if ($rawLimitVal > 0) {
			$minutesVal = ($rawLimitVal > 120) ? (int) round($rawLimitVal / 60.0) : (int) round($rawLimitVal);
			$modelProcessingTimeLimit = max(1, min(120, $minutesVal));
		}
	}
	if ($modelProcessingTimeLimit === null) {
		foreach ($decodedResampleOpts as $rOpts) {
			if (isset($rOpts['modelProcessingTimeLimit']) && is_numeric($rOpts['modelProcessingTimeLimit'])) {
				$secVal = (float) $rOpts['modelProcessingTimeLimit'];
				if ($secVal > 0) {
					$modelProcessingTimeLimit = max(1, min(120, (int) round($secVal / 60.0)));
					break;
				}
			}
		}
	}
	if ($modelProcessingTimeLimit === null) {
		$modelProcessingTimeLimit = 5;
	}

	// Resolve outcomeMode with fallbacks to dataset_resamples.selectedOptions / problemType
	$validOutcomeModes = ['classification', 'regression', 'survival'];
	$outcomeMode = null;
	if (isset($rawQueueOpts['outcomeMode']) && is_scalar($rawQueueOpts['outcomeMode'])) {
		$candidateMode = strtolower(trim((string) $rawQueueOpts['outcomeMode']));
		if (in_array($candidateMode, $validOutcomeModes, true)) {
			$outcomeMode = $candidateMode;
		}
	}
	if ($outcomeMode === null) {
		foreach ($resampleRows as $rIdx => $rRow) {
			$rOpts = $decodedResampleOpts[$rIdx] ?? [];
			if (isset($rOpts['outcomeMode']) && is_scalar($rOpts['outcomeMode'])) {
				$cand = strtolower(trim((string) $rOpts['outcomeMode']));
				if (in_array($cand, $validOutcomeModes, true)) {
					$outcomeMode = $cand;
					break;
				}
			}
			if (isset($rRow['problemType']) && $rRow['problemType'] !== '' && is_numeric($rRow['problemType'])) {
				$pt = (int) $rRow['problemType'];
				if ($pt === 1) {
					$outcomeMode = 'classification';
					break;
				} elseif ($pt === 2) {
					$outcomeMode = 'regression';
					break;
				} elseif ($pt === 3 || $pt === 4) {
					$outcomeMode = 'survival';
					break;
				}
			}
		}
	}
	if ($outcomeMode === null) {
		$outcomeMode = 'classification';
	}

	$allowedBatchMethods = ['none', 'eb_combat', 'location_only', 'ols_residualize', 'combat_plus_ols'];
	$batchAdjustMethod = isset($rawQueueOpts['batchAdjustMethod']) && is_scalar($rawQueueOpts['batchAdjustMethod'])
		? strtolower(trim((string) $rawQueueOpts['batchAdjustMethod']))
		: 'none';
	if (!in_array($batchAdjustMethod, $allowedBatchMethods, true)) {
		$batchAdjustMethod = 'none';
	}

	$rawCvConfig = (isset($rawQueueOpts['cvConfig']) && is_array($rawQueueOpts['cvConfig'])) ? $rawQueueOpts['cvConfig'] : null;
	if ($rawCvConfig === null) {
		foreach ($decodedResampleOpts as $rOpts) {
			if (isset($rOpts['cvConfig']) && is_array($rOpts['cvConfig'])) {
				$rawCvConfig = $rOpts['cvConfig'];
				break;
			}
		}
	}
	$cvMethod = (is_array($rawCvConfig) && isset($rawCvConfig['method']) && is_scalar($rawCvConfig['method']))
		? strtolower(trim((string) $rawCvConfig['method']))
		: 'repeatedcv';
	if (!in_array($cvMethod, ['repeatedcv', 'cv'], true)) {
		$cvMethod = 'repeatedcv';
	}
	$cvFolds = (is_array($rawCvConfig) && isset($rawCvConfig['folds']) && is_numeric($rawCvConfig['folds']))
		? max(3, min(10, (int) $rawCvConfig['folds']))
		: 10;
	$defaultCvRepeats = ($cvMethod === 'cv') ? 1 : 2;
	$cvRepeats = (is_array($rawCvConfig) && isset($rawCvConfig['repeats']) && is_numeric($rawCvConfig['repeats']))
		? max(1, min(5, (int) $rawCvConfig['repeats']))
		: $defaultCvRepeats;
	if ($cvMethod === 'cv') {
		$cvRepeats = 1;
	}
	$cvConfig = [
		'method' => $cvMethod,
		'folds' => $cvFolds,
		'repeats' => $cvRepeats,
	];

	$imbalanceSampling = isset($rawQueueOpts['imbalanceSampling']) && is_scalar($rawQueueOpts['imbalanceSampling'])
		? strtolower(trim((string) $rawQueueOpts['imbalanceSampling']))
		: 'none';
	if (!in_array($imbalanceSampling, ['none', 'down', 'up', 'smote'], true)) {
		$imbalanceSampling = 'none';
	}
	$permuteLabels = filter_var($rawQueueOpts['permuteLabels'] ?? false, FILTER_VALIDATE_BOOLEAN);

	// Decode configured package IDs and resolve internal_ids via ModelsPackages
	$rawPkgs = json_decode((string) ($queueRow['packages'] ?? ''), true);
	$packageIDs = [];
	$seenPkgIds = [];
	if (is_array($rawPkgs)) {
		foreach ($rawPkgs as $pEntry) {
			$pid = is_array($pEntry)
				? (int) ($pEntry['packageID'] ?? ($pEntry['id'] ?? 0))
				: (is_numeric($pEntry) ? (int) $pEntry : 0);
			if ($pid > 0 && !isset($seenPkgIds[$pid])) {
				$seenPkgIds[$pid] = true;
				$packageIDs[] = $pid;
			}
		}
	}

	$packageInternalIDs = [];
	if (!empty($packageIDs)) {
		/** @var \PANDORA\Models\ModelsPackages $ModelsPackages */
		$ModelsPackages = $this->get('PANDORA\Models\ModelsPackages');
		$pkgRows = $ModelsPackages->getPackages([0, 1], $packageIDs);
		$internalById = [];
		if (is_array($pkgRows)) {
			foreach ($pkgRows as $pRow) {
				$pId = isset($pRow['id']) ? (int) $pRow['id'] : 0;
				$internalId = isset($pRow['internal_id']) ? trim((string) $pRow['internal_id']) : '';
				if ($pId > 0 && $internalId !== '') {
					$internalById[$pId] = $internalId;
				}
			}
		}
		$seenInternals = [];
		foreach ($packageIDs as $pid) {
			if (isset($internalById[$pid]) && !isset($seenInternals[$internalById[$pid]])) {
				$seenInternals[$internalById[$pid]] = true;
				$packageInternalIDs[] = $internalById[$pid];
			}
		}
	}

	// Determine filterFeatures (explicit boolean if persisted, else clean inference)
	if (array_key_exists('filterFeatures', $rawQueueOpts) && is_bool($rawQueueOpts['filterFeatures'])) {
		$filterFeatures = $rawQueueOpts['filterFeatures'];
	} else {
		$hasAllToken = false;
		foreach ($features as $fEntry) {
			if (is_array($fEntry) && isset($fEntry['remapped']) && strtoupper(trim((string) $fEntry['remapped'])) === 'ALL') {
				$hasAllToken = true;
				break;
			}
		}
		if ($hasAllToken || count($features) === 0) {
			$filterFeatures = true;
		} elseif (count($excludeFeatures) > 0) {
			$filterFeatures = true;
		} elseif ($columnsTotal !== null && $columnsTotal > 0) {
			$nonPredictorKeys = [];
			$nonPredictorFallbackCount = 0;
			foreach ([$outcome, $classes, $survivalTimeColumn, $groupColumn, $batchColumn, $timeSeries, $formula, $residualizeCovariates] as $roleList) {
				foreach ($roleList as $roleCol) {
					$rKey = (is_array($roleCol) && isset($roleCol['remapped']) && trim((string) $roleCol['remapped']) !== '')
						? trim((string) $roleCol['remapped'])
						: '';
					if ($rKey !== '') {
						$nonPredictorKeys[$rKey] = true;
					} else {
						$nonPredictorFallbackCount++;
					}
				}
			}
			$nonPredictorCount = count($nonPredictorKeys) + $nonPredictorFallbackCount;
			$filterFeatures = (count($features) >= max(1, $columnsTotal - $nonPredictorCount - 1));
		} else {
			$filterFeatures = false;
		}
	}
	$featureSelectionMode = $filterFeatures ? 'ALL' : 'SUBSET';

	$extraction = !empty($queueRow['queueExtraction']) && (int) $queueRow['queueExtraction'] === 1;
	$backwardSelection = !empty($queueRow['backwardSelection']) && (int) $queueRow['backwardSelection'] === 1;

	return $response->withJson([
		'success' => true,
		'config' => [
			'queueID' => (int) $queueRow['id'],
			'queueName' => (string) ($queueRow['queueName'] ?? ''),
			'status' => (int) ($queueRow['status'] ?? 0),
			'created' => $queueRow['created'] ?? null,
			'sourceFile' => $sourceFile,
			'packageIDs' => $packageIDs,
			'packageInternalIDs' => $packageInternalIDs,
			'extraction' => $extraction,
			'backwardSelection' => $backwardSelection,
			'filterFeatures' => $filterFeatures,
			'featureSelectionMode' => $featureSelectionMode,
			'modelProcessingTimeLimit' => $modelProcessingTimeLimit,
			'selectedOptions' => [
				'features' => $features,
				'excludeFeatures' => $excludeFeatures,
				'outcome' => $outcome,
				'classes' => $classes,
				'formula' => $formula,
				'time_series' => $timeSeries,
				'preProcess' => $preProcess,
				'partitionSplit' => $partitionSplit,
				'outcomeMode' => $outcomeMode,
				'survivalTimeColumn' => $survivalTimeColumn,
				'groupColumn' => $groupColumn,
				'batchColumn' => $batchColumn,
				'batchAdjustMethod' => $batchAdjustMethod,
				'residualizeCovariates' => $residualizeCovariates,
				'cvConfig' => $cvConfig,
				'imbalanceSampling' => $imbalanceSampling,
				'permuteLabels' => $permuteLabels,
			],
			'warnings' => $warnings,
		],
	]);
});
