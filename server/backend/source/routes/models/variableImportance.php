<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-05 14:36:15
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-04-15 15:04:45
 */
use Slim\Http\Request;
use Slim\Http\Response;

$app->get('/backend/queue/exploration/variableImportance', function (Request $request, Response $response, array $args) {
	$success = true;
	$message = [];

	$config = $this->get('Noodlehaus\Config');
	$redirectURL = $config->get('default.frontend.server.url'); 

	$user_details = $request->getAttribute('user');
	$user_id = $user_details['user_id'];

	$pqid = $request->getQueryParam('pqid');

	$resampleID = $request->getQueryParam('resampleID', 0);
	$modelsID = $request->getQueryParam('modelsID', []);
	if (!is_array($modelsID)) {
		$modelsID = $modelsID !== null && $modelsID !== '' ? [$modelsID] : [];
	}

	$selectedOutcomeOptionsIDs = $request->getQueryParam('selectedOutcomeOptionsIDs', [0]);
	if (!is_array($selectedOutcomeOptionsIDs)) {
		$selectedOutcomeOptionsIDs = $selectedOutcomeOptionsIDs !== null && $selectedOutcomeOptionsIDs !== '' ? [$selectedOutcomeOptionsIDs] : [0];
	}

	$page = max(1, (int) $request->getQueryParam('page', 1));
	$page_size = max(1, min(200, (int) $request->getQueryParam('page_size', 20)));
	$sort = $request->getQueryParam('sort', false);
	// Cast string to boolean
	$sort = $sort === 'true' ? true : false;

	$sort_by = $request->getQueryParam('sort_by', 'feature_name');

	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');
	$isGlobalAdmin = $AdminService->isGlobalAdmin((int) $user_id);

	// Sanitize and verify ownership of every requested model ID (SEC-08)
	$cleanModelIds = [];
	foreach ($modelsID as $rawMid) {
		$mid = (int) $rawMid;
		if ($mid > 0) {
			$cleanModelIds[$mid] = $mid;
		}
	}
	$modelsID = array_values($cleanModelIds);
	if (count($modelsID) === 0) {
		return $response->withJson(["success" => true, "data" => [], "total" => 0]);
	}
	if (!$isGlobalAdmin) {
		$pdo = $this->get('Medoo\Medoo')->pdo;
		$placeholders = implode(',', array_fill(0, count($modelsID), '?'));
		$ownStmt = $pdo->prepare(
			"SELECT COUNT(DISTINCT m.id)
			 FROM models m
			 INNER JOIN dataset_resamples dr ON dr.id = m.drid
			 INNER JOIN dataset_queue dq ON dq.id = dr.dqid
			 WHERE m.id IN ($placeholders) AND dq.uid = ?"
		);
		$ownStmt->execute(array_merge($modelsID, [(int) $user_id]));
		if ((int) $ownStmt->fetchColumn() !== count($modelsID)) {
			return $response->withJson(["success" => false, "message" => "Access denied for requested model(s)."], 403);
		}
	}

	$ModelsVariables = $this->get('PANDORA\Models\ModelsVariables');
	$variableImportanceData = $ModelsVariables->getVariableImportance($modelsID, $page, $page_size, $sort, $sort_by, $selectedOutcomeOptionsIDs);

	$DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
	$effectiveUid = $AdminService->resolveEffectiveQueueOwner((int) $user_id, (int) $pqid);
	$queueDetails = $DatasetQueue->getDetailsByID($pqid, $effectiveUid);

	if ($queueDetails !== false && isset($queueDetails["selectedOptions"])) {
		$selectedOptions = json_decode($queueDetails["selectedOptions"], true);
		$queueDetails["selectedOptions"] = $selectedOptions;

		$DatasetProportions = $this->get('PANDORA\Dataset\DatasetProportions');
		$variableImportanceData = $DatasetProportions->mapRenamedToOriginal("feature_name", $variableImportanceData, $queueDetails["selectedOptions"]);
	}

	$totalItems = $ModelsVariables->countTotalVariables($modelsID, $selectedOutcomeOptionsIDs);

	return $response->withJson(["success" => $success, "data" => $variableImportanceData, "total" => $totalItems]);
});
