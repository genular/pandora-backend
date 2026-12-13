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
