<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-05 14:36:10
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-01-24 09:53:27
 */

use Slim\Http\Request;
use Slim\Http\Response;

/**
 * Validates the availability of a specific value in a database table's field.
 *
 * This endpoint performs a validation check to determine if a specified value is available (i.e., does not
 * exist) in a given field of a specified database table. It's designed to validate user input against existing
 * database records, such as checking for unique usernames or email addresses before allowing a new user registration.
 * The validation process involves decoding provided parameters and verifying them against a whitelist of allowed tables
 * and fields to prevent unauthorized database queries. The result indicates whether the queried value is available for
 * use (not found in the database).
 *
 * @param Request $request The request object, containing encoded parameters for table, field, and value to validate.
 * @param Response $response The response object used to return the validation outcome.
 * @param array $args Contains 'validationTable', 'validationField', and 'validationValue', all base64-encoded and URL-decoded strings specifying the database query parameters.
 * 
 * @return Response JSON response indicating the success of the validation check and whether the value is available.
 */
$app->get('/backend/system/validation/database/{validationTable:.*}/{validationField:.*}/{validationValue:.*}', function (Request $request, Response $response, array $args) {
	$success = true;
	$recordAvaliable = false;

	$system = $this->get('PANDORA\System\System');

	$validationTable = urldecode((string) base64_decode((string) $args['validationTable']));
	$validationField = urldecode((string) base64_decode((string) $args['validationField']));
	$validationValue = urldecode((string) base64_decode((string) $args['validationValue']));

	$security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));
	$ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
	$isKeyField = ($validationField === 'registration_key' || $validationField === 'invite_code');
	$limit = $isKeyField
		? $security->consumeRateLimit('validation_key_ip', $ip, 10, 300)
		: $security->consumeRateLimit('validation_ip', $ip, 30, 60);
	if (empty($limit['allowed'])) {
		$retryAfter = isset($limit['retry_after']) ? max(1, (int) $limit['retry_after']) : ($isKeyField ? 300 : 60);
		return $response
			->withHeader('Retry-After', (string) $retryAfter)
			->withJson([
				'success' => false,
				'code' => 'rate_limited',
				'retry_after' => $retryAfter,
				'message' => 'Too many validation requests. Please slow down and try again.'
			], 429);
	}

	// Explicit table -> allowed columns map prevents cross-table probing.
	$allowedPairs = [
		'users' => ['username'],
		'users_details' => ['email', 'registration_key'],
		'users_organization' => ['invite_code'],
		'organization_details' => ['name', 'email']
	];

	if (!isset($allowedPairs[$validationTable]) || !in_array($validationField, $allowedPairs[$validationTable], true)) {
		return $response->withJson(["success" => false, "message" => false], 400);
	}

	if ($success !== false) {
		if($validationField === 'registration_key'){
			/** @var \PANDORA\System\AdminService $AdminService */
			$AdminService = $this->get('PANDORA\System\AdminService');
			/** @var \PANDORA\Users\Users $Users */
			$Users = $this->get('PANDORA\Users\Users');
			$eval = $AdminService->evaluateRegistrationCode((string) $validationValue, (int) $Users->countTotalUsers());
			if ($eval['valid'] === true) {
				$recordAvaliable = true;
			} elseif ($eval['valid'] === false) {
				$recordAvaliable = false;
			} else {
				$recordAvaliable = $system->checkRegistrationKey($validationValue);
			}
		}else{
			$dbResults = $system->databaseAvailability($validationTable, $validationField, $validationValue);
			if (!$dbResults) {
				$recordAvaliable = true;
			}
		}
	}

	return $response->withJson(["success" => $success, "message" => $recordAvaliable]);

});
