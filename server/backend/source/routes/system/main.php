<?php

use Slim\Http\Request;
use Slim\Http\Response;

/**
 * Index page
 */
$app->get('/', function (Request $request, Response $response, array $args) {
	$this->get('Monolog\Logger')->info("PANDORA '/' route");
	// Render index view
	return $this->get('Slim\Views\PhpRenderer')->render($response, 'index.phtml', $args);
});

/**
 * Public unauthenticated readiness probe for Docker HEALTHCHECK and the frontend boot gate.
 * Exposes only boolean readiness flags, aggregate worker counts, and static stage labels.
 */
$app->get('/backend/system/ready', function (Request $request, Response $response) {
	$appSettings = $this->get('settings');
	$isDocker = !empty($appSettings['is_docker']);
	try {
		$config = $this->get('Noodlehaus\Config');
	} catch (\Throwable $e) {
		$config = null;
	}
	$result = \PANDORA\System\SystemReadinessService::evaluate($config, $isDocker);
	$res = $response
		->withHeader('Cache-Control', 'no-store, no-cache, must-revalidate')
		->withHeader('Pragma', 'no-cache');
	if ($result['http_status'] !== 200) {
		$res = $res->withHeader('Retry-After', '2');
	}
	return $res->withJson($result['payload'], $result['http_status']);
});

/**
 * Retrieves server configuration details based on the application's current settings.
 *
 * This endpoint is designed to provide an overview of the server configurations as defined in the application's settings.
 * It extracts and returns details about various server components configured in the system. Access to this information
 * requires a secret for security purposes, ensuring that only authorized requests receive configuration data.
 *
 * Note: Logging is performed upon route access to monitor usage and ensure authorized access.
 *
 * @param Request  $request  Slim's request object, encapsulating all the request-specific information.
 * @param Response $response Slim's response object, used to construct and return the response.
 * @param array    $args     Route parameters, including the 'secret' provided in the URL path.
 *
 * @return Response JSON response containing a 'success' boolean indicating whether the request was authorized,
 * along with a 'servers' array detailing the server configurations. The 'servers' array includes each server's type
 * and URL based on the application's configuration settings.
 */
$app->get('/backend/system/status[/{secret:.*}]', function (Request $request, Response $response, array $args) {
    $this->get('Monolog\Logger')->info("PANDORA '/system/status/{secret:.*}' route");

    $status = 301;
    $success = false;

    $system = $this->get('PANDORA\System\System');
    $config = $this->get('Noodlehaus\Config');

    $configData = $config->all();
    $server_details = [];

    foreach ($configData["default"] as $configItemKey => $configItemValue) {
        if (is_array($configItemValue) && isset($configItemValue["server"])) {
            if (isset($configItemValue["server"]["url"])) {
                $server_details[] = [
                    "type" => $configItemKey,
                    "url" => $configItemValue["server"]["url"],
                ];
            }
        }
    }

    if (count($server_details) >= 4) {
        $success = true;
        $status = 200; // Ensure to set the correct status for a successful response
    }

    $storageHealth = \PANDORA\System\StorageHealthService::evaluate($config, true);
    if (isset($storageHealth["mounts"]) && is_array($storageHealth["mounts"])) {
        foreach ($storageHealth["mounts"] as &$m) {
            unset($m["path"]);
        }
        unset($m);
    }

    return $response->withJson([
        "success" => $success,
        "servers" => $server_details,
        "storage" => $storageHealth,
    ])->withStatus($status);
});


/**
 * Initializes the system with predefined configurations if the correct secret is provided.
 *
 * This endpoint serves as a trigger for system initialization processes, which may include setting up default configurations, 
 * database migrations, or other bootstrap operations necessary for the application to function correctly. Due to its sensitive nature,
 * this operation requires a secret passed in the URL, which is compared against a system-stored secret to ensure authorization.
 *
 * Security Note: This endpoint should be protected and only accessible by authorized personnel or systems, as it can significantly 
 * affect the application's state and operation.
 *
 * @param Request  $request  Slim's request object, providing access to request parameters, headers, and body.
 * @param Response $response Slim's response object, used to build and return the response to the client.
 * @param array    $args     Route parameters, including the 'secret' provided in the URL path.
 *
 * @return Response The response is a JSON object containing a 'success' boolean field indicating whether the initialization was successful.
 */
$pandoraAuthorizeSystemMaintenance = static function ($container, Request $request, Response $response): array {
	if (PHP_SAPI === 'cli') {
		return ['ok' => true];
	}
	if (!\PANDORA\Helpers\Helpers::getSecurityBool('allow_http_system_reset', false)) {
		return ['ok' => false, 'response' => $response->withJson(['success' => false, 'message' => 'Not found'], 404)];
	}
	$security = new \PANDORA\System\AuthSecurityService($container->get('Medoo\Medoo'));
	$ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
	$lim = $security->consumeRateLimit('sys_maint_ip', $ip, 5, 3600);
	if (empty($lim['allowed'])) {
		return ['ok' => false, 'response' => $response->withHeader('Retry-After', (string) max(1, (int) ($lim['retry_after'] ?? 3600)))->withJson(['success' => false, 'message' => 'Too many requests'], 429)];
	}
	$config = $container->get('Noodlehaus\Config');
	$systemSecret = trim((string) $config->get('default.secret', ''));
	$providedSecret = trim($request->getHeaderLine('X-System-Secret'));
	if (strlen($systemSecret) < 32 || $providedSecret === '' || !hash_equals($systemSecret, $providedSecret)) {
		return ['ok' => false, 'response' => $response->withJson(['success' => false, 'message' => 'Forbidden'], 403)];
	}
	$users = $container->get('PANDORA\Users\Users');
	if ((int) $users->countTotalUsers() > 0) {
		$tok = trim($request->getHeaderLine('X-TOKEN'));
		if ($tok === '' && preg_match('/\ABearer\s+([^\s]+)\z/i', trim($request->getHeaderLine('Authorization')), $m)) {
			$tok = trim($m[1]);
		}
		if (!\PANDORA\Users\ApiKeyService::isSessionTokenFormat($tok)) {
			return ['ok' => false, 'response' => $response->withJson(['success' => false, 'message' => 'Interactive Global Administrator session required'], 403)];
		}
		$sess = $container->get('PANDORA\Users\UsersSessions')->getUserIdBySessionId($tok);
		$uid = is_array($sess) ? (int) ($sess['uid'] ?? 0) : 0;
		if ($uid <= 0 || !$container->get('PANDORA\System\AdminService')->isGlobalAdmin($uid, false)) {
			return ['ok' => false, 'response' => $response->withJson(['success' => false, 'message' => 'Interactive Global Administrator session required'], 403)];
		}
	}
	return ['ok' => true];
};

$app->post('/system/init', function (Request $request, Response $response, array $args) use ($pandoraAuthorizeSystemMaintenance) {
	$auth = $pandoraAuthorizeSystemMaintenance($this, $request, $response);
	if (!$auth['ok']) {
		return $auth['response'];
	}
	$this->get('PANDORA\System\System')->init();
	return $response->withJson(['success' => true], 200);
});

if (PHP_SAPI === 'cli') {
	$app->get('/init', function (Request $request, Response $response) {
		$this->get('PANDORA\System\System')->init();
		return $response->withJson(['success' => true], 200);
	});
}

/**
 * Retrieves the current server load information.
 *
 * This endpoint is designed to provide administrative insight into the server's current load,
 * facilitating monitoring and management operations. It utilizes the 'PANDORA\System\System' service
 * to fetch the server load details, which typically include CPU usage, memory usage, and possibly other
 * metrics depending on the system's implementation.
 *
 * @param Request  $request  Slim's request object, encapsulating all the request-specific information.
 * @param Response $response Slim's response object, used to construct and return the response.
 * @param array    $args     Any arguments passed to the route; not used in this route but required by the signature.
 *
 * @return Response The response is a JSON object containing a 'success' key indicating the operation's success
 * (always true in this implementation) and a 'message' key with the server load information.
 */
$app->get('/backend/system/serverload', function (Request $request, Response $response, array $args) {
	$success = true;

	$system = $this->get('PANDORA\System\System');
	$server_load = $system->getServerLoadInfo();

	return $response->withJson(["success" => $success, "message" => $server_load]);
});

/**
 * Handles a request to reset system settings to default values.
 *
 * This endpoint requires a secret to be passed as part of the URL. The secret is compared
 * with a system-defined secret. If they match, the system settings are reset to their
 * default values. This operation is intended for administrative use and should be protected
 * or limited to certain users.
 *
 * @param Request  $request  Slim's request object, providing access to request parameters, headers, and body.
 * @param Response $response Slim's response object, used to build and return the response to the client.
 * @param array    $args     Route parameters, including the 'secret' provided in the URL path.
 *
 * @return Response Returns a JSON response indicating the success status of the reset operation.
 * The response contains a boolean 'success' field. It also sets the HTTP status code to 200 on success,
 * or 301 if the provided secret does not match the system's secret.
 *
 * @throws Exception If there's an issue accessing the system settings or performing the reset,
 * an exception may be thrown. [This line is optional and should be included only if your method actually
 * can throw exceptions that are not internally caught.]
 */
$app->post('/system/reset', function (Request $request, Response $response, array $args) use ($pandoraAuthorizeSystemMaintenance) {
	$auth = $pandoraAuthorizeSystemMaintenance($this, $request, $response);
	if (!$auth['ok']) {
		return $auth['response'];
	}
	$this->get('PANDORA\System\System')->reset();
	return $response->withJson(['success' => true], 200);
});

/**
 * Fetches and filters log content by CRON task segments and optional queueID or resampleID.
 * 
 * This route reads the log file to identify segments corresponding to individual CRON tasks,
 * then optionally filters these segments based on the presence of a specified queueID or resampleID.
 * It enables efficient log analysis by organizing log entries into discrete tasks and allowing
 * detailed filtering, making it easier for users to find relevant log information.
 *
 * @param \Psr\Http\Message\ServerRequestInterface $request  PSR-7 request object, containing query params.
 * @param \Psr\Http\Message\ResponseInterface      $response PSR-7 response object for returning JSON data.
 * @param array                                   $args     Route parameters as an associative array.
 *
 * @return \Psr\Http\Message\ResponseInterface Returns a JSON response containing the filtered log segments.
 */
$app->get('/backend/system/get-log', function ($request, $response, $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Authentication required.'], 401);
    }

    $UsersDetails = $this->get('PANDORA\Users\UsersDetails');
    $uDet = $UsersDetails->getUsersDetailsByUserId($user_id);
    $isGlobalAdmin = is_array($uDet) && (
        in_array(1, $uDet['account_roles'] ?? [], true) ||
        (int) ($uDet['account_type'] ?? 0) === 1
    );

    $queryParams = $request->getQueryParams();
    $queueID = (isset($queryParams['queueID']) && $queryParams['queueID'] !== '') ? (int) $queryParams['queueID'] : null;
    $resampleID = (isset($queryParams['resampleID']) && $queryParams['resampleID'] !== '') ? (int) $queryParams['resampleID'] : null;

    $database = $this->get('Medoo\Medoo');
    $resampleQueueId = null;
    if ($resampleID !== null && $resampleID > 0) {
        $rRow = $database->get('dataset_resamples', ['id', 'dqid'], ['id' => $resampleID]);
        if (!is_array($rRow) || empty($rRow['dqid'])) {
            return $response->withJson(['success' => false, 'message' => 'Access denied for the requested resample log.'], 403);
        }
        $resampleQueueId = (int) $rRow['dqid'];
        if ($queueID === null || $queueID <= 0) {
            $queueID = $resampleQueueId;
        } elseif ($queueID !== $resampleQueueId && !$isGlobalAdmin) {
            // Prevent owned queueID + victim resampleID cross-tenant leak (SEC-08)
            return $response->withJson(['success' => false, 'message' => 'Access denied: resample does not belong to queue.'], 403);
        }
    }

    $ownerUid = $user_id;
    if (!$isGlobalAdmin) {
        if ($queueID === null || $queueID <= 0) {
            return $response->withJson([
                'success' => false,
                'message' => 'A valid queueID or resampleID is required.'
            ], 403);
        }
        $DatasetQueue = $this->get('PANDORA\Dataset\DatasetQueue');
        $ownedQueue = $DatasetQueue->isOwner($user_id, $queueID);
        if (!is_array($ownedQueue) || empty($ownedQueue['id'])) {
            return $response->withJson([
                'success' => false,
                'message' => 'Access denied for the requested queue log.'
            ], 403);
        }
    } elseif ($queueID !== null && $queueID > 0) {
        $qRow = $database->get('dataset_queue', ['id', 'uid'], ['id' => $queueID]);
        if (is_array($qRow) && !empty($qRow['uid'])) {
            $ownerUid = (int) $qRow['uid'];
        }
    }

    /** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
    $UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');
    $structuredLog = $UserActivityLogger->readQueueLogsForUser($ownerUid, $queueID, $resampleID);
    if ($structuredLog !== '') {
        return $response->withJson([
            'success' => true,
            'log' => $structuredLog
        ]);
    }

    // Bounded tail fallback (max 1 MB) for legacy pre-JSONL queue runs stored in /var/log/pandora-cron.log (SEC-08, SEC-22)
    $logFilePath = '/var/log/pandora-cron.log';
    if (!is_file($logFilePath) || is_link($logFilePath) || !is_readable($logFilePath)) {
        return $response->withJson([
            'success' => true,
            'log' => ''
        ]);
    }

    $maxBytes = 1048576;
    $fh = @fopen($logFilePath, 'rb');
    if ($fh === false) {
        return $response->withJson(['success' => true, 'log' => '']);
    }
    $size = @filesize($logFilePath);
    if (is_int($size) && $size > $maxBytes) {
        fseek($fh, -$maxBytes, SEEK_END);
        fgets($fh); // discard partial leading line
    }
    $rawChunk = (string) stream_get_contents($fh, $maxBytes);
    fclose($fh);

    $lines = preg_split('/\r\n|\r|\n/', $rawChunk);
    $cronTasks = [];
    $currentTaskLogs = [];
    foreach ($lines as $line) {
        if (
            strpos($line, "======> INFO: Initializing CRON. Working directory") !== false ||
            strpos($line, "======> SIMON CRON: Processing queueID:") !== false
        ) {
            if (!empty($currentTaskLogs)) {
                $cronTasks[] = $currentTaskLogs;
                $currentTaskLogs = [];
            }
        }
        $trimmed = trim($line);
        if ($trimmed !== '') {
            $currentTaskLogs[] = $UserActivityLogger->sanitizeText($trimmed);
        }
    }
    if (!empty($currentTaskLogs)) {
        $cronTasks[] = $currentTaskLogs;
    }

    if ($queueID !== null || $resampleID !== null) {
        $qPattern = ($queueID !== null && $queueID > 0) ? '/(?:queueID:\s*' . (int) $queueID . '|Queue #' . (int) $queueID . ')(?!\d)/' : null;
        $rPattern = ($resampleID !== null && $resampleID > 0) ? '/(?:resampleID:\s*' . (int) $resampleID . '|Split #' . (int) $resampleID . ')(?!\d)/' : null;
        $cronTasks = array_filter($cronTasks, function ($taskLogs) use ($qPattern, $rPattern) {
            $joined = implode("\n", $taskLogs);
            if ($qPattern !== null && !preg_match($qPattern, $joined)) {
                return false;
            }
            if ($rPattern !== null && !preg_match($rPattern, $joined)) {
                return false;
            }
            return true;
        });
    }

    $filteredLogs = array_reduce($cronTasks, function ($carry, $taskLogs) {
        return $carry . implode("\n", $taskLogs) . "\n";
    }, '');

    return $response->withJson([
        'success' => true,
        'log' => trim($filteredLogs)
    ]);
});


/**
 * Processes AI descriptions based on submitted data.
 *
 * This endpoint receives data for AI processing, decodes and interprets it, then utilizes an AI helper
 * to generate a response based on the submitted data. It primarily serves to interface with an AI model,
 * sending it processed user input and returning the AI's response.
 *
 * @param Request  $request  Slim's request object, encapsulating all request information.
 * @param Response $response Slim's response object, used for building and returning the response.
 * @param array    $args     Route parameters as an associative array.
 *
 * @return Response JSON response indicating the success of the operation along with the AI's generated description
 * or an error message. The response format is: {"success": bool, "message": mixed}, where `message` contains the AI
 * response on success or an error message on failure.
 *
 * @throws Exception If there are issues in decoding the submitted data or in AI processing, an exception may be thrown
 * and should be caught by Slim's error handling mechanisms.
 */
$app->post('/backend/system/describe_ai', function (Request $request, Response $response, array $args) {
    $success = true;

    // Get user details from the request attribute
    $user_attr = $request->getAttribute('user');
    $user_id = is_array($user_attr) ? (int) ($user_attr['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));
    $lim = $security->consumeAccountRateLimit('describe_ai', 'uid:' . $user_id, 25, 600);
    if (empty($lim['allowed'])) {
        return $response
            ->withHeader('Retry-After', (string) max(1, (int) ($lim['retry_after'] ?? 60)))
            ->withJson(["success" => false, "message" => "Rate limit exceeded for AI descriptions."], 429);
    }

    // Fetch user details internally including account_type, provider/model, endpoint, and decrypted llm_api_key
    $Users = $this->get('PANDORA\Users\Users');
    $user_details = $Users->getUsersByUserId($user_id, true);
    if (!is_array($user_details)) {
        return $response->withJson(["success" => false, "message" => "User account not found."], 401);
    }

    // Parse the submitted data
    $post = $request->getParsedBody();
    if (isset($post['submitData']) && is_string($post['submitData']) && strlen($post['submitData']) <= 24 * 1024 * 1024) {
        $submitData = json_decode(base64_decode(urldecode($post['submitData'])), true);
    } else {
        return $response->withJson(["success" => false, "message" => "No valid data provided."], 400);
    }

    // Ensure the required fields are present and bounded (SEC-22)
    if (!is_array($submitData) || !isset($submitData['type'], $submitData['value']) || !is_string($submitData['value'])) {
        return $response->withJson(["success" => false, "message" => "Missing required fields."], 400);
    }
    if (strlen($submitData['value']) > 65536) {
        return $response->withJson(["success" => false, "message" => "Prompt payload exceeds allowed size."], 400);
    }

    $promptType = (string) $submitData['type'];
    $promptQuery = $submitData['value'];
    $promptImages = isset($submitData['images']) && is_array($submitData['images']) ? $submitData['images'] : [];
    if (count($promptImages) > 8) {
        return $response->withJson(["success" => false, "message" => "Too many images attached (max 8)."], 400);
    }
    foreach ($promptImages as $imgItem) {
        if (!is_string($imgItem) || strlen($imgItem) > 4 * 1024 * 1024) {
            return $response->withJson(["success" => false, "message" => "Invalid or oversized image attachment."], 400);
        }
    }

    // Fetch the response from the unified provider-aware LLM_AI service
    /** @var \PANDORA\Helpers\LLM_AI $LLM_AI */
    $LLM_AI = $this->get('PANDORA\Helpers\LLM_AI');
    $ai_response = $LLM_AI->get(
        $promptQuery,
        $promptImages,
        (string) ($user_details['llm_api_key'] ?? ''),
        [
            'system_prompt' => $LLM_AI->SYSTEM_PROMPT,
            'user_details' => $user_details,
            'user_id' => $user_id,
        ]
    );

    if ($ai_response === false) {
        $errStatus = $LLM_AI->getLastErrorStatus();
        if (!in_array($errStatus, [400, 403, 429, 502, 503], true)) {
            $errStatus = 502;
        }
        $errCode = $LLM_AI->getLastErrorCode();
        $errMsg = $LLM_AI->getLastError();
        return $response->withJson([
            "success" => false,
            "code" => $errCode !== '' ? $errCode : "ai_error",
            "message" => $errMsg !== '' ? $errMsg : "AI response generation failed."
        ], $errStatus);
    }

    return $response->withJson(["success" => true, "message" => $ai_response]);
});


/**
 * Return sanitized AI assistant readiness, selected provider/model preferences,
 * and optional host `agy-api` availability and model list for the authenticated user.
 */
$app->get('/backend/system/assistant/status', function (Request $request, Response $response, array $args) {
    $user_attr = $request->getAttribute('user');
    $user_id = is_array($user_attr) ? (int) ($user_attr['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Authentication required.'], 401);
    }

    $rawRefresh = $request->getQueryParam('refresh', '0');
    $refresh = is_scalar($rawRefresh) && in_array(strtolower(trim((string) $rawRefresh)), ['1', 'true', 'yes'], true);

    /** @var \PANDORA\Users\Users $Users */
    $Users = $this->get('PANDORA\Users\Users');
    $user_details = $Users->getUsersByUserId($user_id, false);
    if (!is_array($user_details)) {
        return $response->withJson(['success' => false, 'message' => 'User account not found.'], 401);
    }

    $agyStatus = \PANDORA\Helpers\AgyApiService::getStatus($refresh, $user_details);
    $provider = \PANDORA\Helpers\LLM_AI::normalizeProvider(isset($user_details['llm_provider']) ? $user_details['llm_provider'] : 'api');
    $hasLlmKey = !empty($user_details['has_llm_key']);

    if ($provider === 'agy_api') {
        if (empty($agyStatus['allowed_for_user'])) {
            $effectiveReady = false;
            $readyReason = 'agy_api_forbidden';
        } elseif (empty($agyStatus['available'])) {
            $effectiveReady = false;
            $readyReason = 'agy_api_unavailable';
        } elseif (empty($agyStatus['running'])) {
            $effectiveReady = false;
            $readyReason = 'agy_api_offline';
        } else {
            $effectiveReady = true;
            $readyReason = 'ok';
        }
    } else {
        $effectiveReady = $hasLlmKey;
        $readyReason = $hasLlmKey ? 'ok' : 'missing_api_key';
    }

    return $response->withJson([
        'success' => true,
        'message' => [
            'provider' => $provider,
            'model' => isset($user_details['llm_model']) ? $user_details['llm_model'] : null,
            'llm_api_endpoint' => isset($user_details['llm_api_endpoint']) ? $user_details['llm_api_endpoint'] : null,
            'has_llm_key' => $hasLlmKey,
            'llm_api_key_hint' => isset($user_details['llm_api_key_hint']) ? (string) $user_details['llm_api_key_hint'] : '',
            'effective_ready' => $effectiveReady,
            'ready_reason' => $readyReason,
            'default_api_model' => \PANDORA\Helpers\LLM_AI::DEFAULT_API_MODEL,
            'agy_api' => $agyStatus,
        ],
    ], 200);
});


/**
 * Run a bounded, context-aware multi-turn AI assistant chat completion routed
 * through the authenticated user's configured provider (`api` or host `agy_api`).
 */
$app->post('/backend/system/assistant/chat', function (Request $request, Response $response, array $args) {
    $user_attr = $request->getAttribute('user');
    $user_id = is_array($user_attr) ? (int) ($user_attr['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(['success' => false, 'code' => 'unauthorized', 'message' => 'Authentication required.'], 401);
    }

    @set_time_limit(150);

    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));
    $lim = $security->consumeAccountRateLimit('assistant_chat', 'uid:' . $user_id, 30, 600);
    if (empty($lim['allowed'])) {
        $retryAfter = max(1, (int) ($lim['retry_after'] ?? 60));
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'retry_after' => $retryAfter,
                'message' => 'Rate limit exceeded for AI assistant requests. Please wait before trying again.',
            ], 429);
    }

    $post = $request->getParsedBody();
    if (!is_array($post)) {
        $rawBody = trim((string) $request->getBody());
        $decodedBody = ($rawBody !== '' && $rawBody[0] === '{') ? json_decode($rawBody, true) : null;
        $post = is_array($decodedBody) ? $decodedBody : [];
    }

    $strLen = function (string $value): int {
        return function_exists('mb_strlen') ? mb_strlen($value, 'UTF-8') : strlen($value);
    };
    $strSub = function (string $value, int $start, int $length): string {
        return function_exists('mb_substr') ? mb_substr($value, $start, $length, 'UTF-8') : substr($value, $start, $length);
    };
    $cleanScalar = function ($value, int $maxLen) use ($strLen, $strSub): string {
        if (!is_scalar($value)) {
            return '';
        }
        $clean = trim((string) preg_replace('/[\x00-\x1F\x7F]+/', ' ', (string) $value));
        if ($clean === '') {
            return '';
        }
        return ($strLen($clean) > $maxLen) ? $strSub($clean, 0, $maxLen) : $clean;
    };

    if (!isset($post['message']) || !is_string($post['message'])) {
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_message',
            'message' => 'A non-empty text message is required.',
        ], 400);
    }
    $message = trim($post['message']);
    $msgLen = $strLen($message);
    if ($msgLen < 1 || $msgLen > 16000) {
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_message',
            'message' => 'Message length must be between 1 and 16,000 characters.',
        ], 400);
    }

    $rawThreadId = (isset($post['thread_id']) && is_string($post['thread_id'])) ? trim($post['thread_id']) : null;
    $threadId = \PANDORA\Helpers\AgyApiService::normalizeThreadId($rawThreadId);

    $modelOverride = '';
    if (array_key_exists('model', $post) && $post['model'] !== null && $post['model'] !== '') {
        if (!is_string($post['model']) || !\PANDORA\Helpers\LLM_AI::isValidModelName($post['model'])) {
            return $response->withJson([
                'success' => false,
                'code' => 'invalid_model',
                'message' => 'Invalid AI model identifier.',
            ], 400);
        }
        $modelOverride = trim($post['model']);
    }

    $sanitizedHistory = [];
    if (isset($post['history']) && is_array($post['history'])) {
        $totalHistoryChars = 0;
        $maxHistoryTurns = 20;
        $maxHistoryChars = 48000;
        $revItems = array_reverse(array_values($post['history']));
        foreach ($revItems as $item) {
            if (count($sanitizedHistory) >= $maxHistoryTurns) {
                break;
            }
            if (!is_array($item) || !isset($item['role'], $item['content'])) {
                continue;
            }
            $role = is_string($item['role']) ? trim($item['role']) : '';
            if ($role !== 'user' && $role !== 'assistant') {
                continue;
            }
            if (!is_string($item['content'])) {
                continue;
            }
            $content = trim($item['content']);
            if ($content === '') {
                continue;
            }
            $cLen = $strLen($content);
            if (($totalHistoryChars + $cLen) > $maxHistoryChars) {
                break;
            }
            $totalHistoryChars += $cLen;
            $sanitizedHistory[] = [
                'role' => $role,
                'content' => $content,
            ];
        }
        $sanitizedHistory = array_reverse($sanitizedHistory);
    }

    $enableTools = true;
    if (array_key_exists('enable_tools', $post)) {
        $rawEnable = $post['enable_tools'];
        if ($rawEnable === false || $rawEnable === 0 || (is_string($rawEnable) && strtolower(trim($rawEnable)) === 'false')) {
            $enableTools = false;
        }
    }

    $stream = false;
    if (array_key_exists('stream', $post)) {
        $rawStream = $post['stream'];
        if ($rawStream === true || $rawStream === 1 || (is_string($rawStream) && in_array(strtolower(trim($rawStream)), ['true', '1'], true))) {
            $stream = true;
        }
    }

    $cleanCtxString = function (string $raw, int $maxLen = 320) use ($strLen, $strSub): ?string {
        $clean = trim((string) preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+/', ' ', $raw));
        if ($clean === '') {
            return '';
        }
        if (stripos($clean, 'data:image/') === 0 || stripos($clean, '<svg') === 0) {
            return null;
        }
        if (strlen($clean) > 200 && preg_match('/\A[A-Za-z0-9+\/=\r\n]+\z/', $clean) === 1) {
            return null;
        }
        $clean = \PANDORA\Helpers\AssistantToolRegistry::neutralizeDelimiters($clean);
        return ($strLen($clean) > $maxLen) ? $strSub($clean, 0, $maxLen) : $clean;
    };

    $sanitizeCtxValue = null;
    $sanitizeCtxValue = function ($val, int $depth = 0) use (&$sanitizeCtxValue, $cleanCtxString) {
        if ($depth >= 6) {
            if ($val === null || is_bool($val) || is_int($val)) {
                return $val;
            }
            if (is_float($val)) {
                return (is_nan($val) || is_infinite($val)) ? null : round($val, 6);
            }
            if (is_string($val)) {
                return $cleanCtxString($val, 160);
            }
            return null;
        }
        if ($val === null || is_bool($val) || is_int($val)) {
            return $val;
        }
        if (is_float($val)) {
            return (is_nan($val) || is_infinite($val)) ? null : round($val, 6);
        }
        if (is_string($val)) {
            return $cleanCtxString($val, 320);
        }
        if (!is_array($val)) {
            return null;
        }
        $isSeq = ($val === []) || (array_keys($val) === range(0, count($val) - 1));
        $out = [];
        $count = 0;
        foreach ($val as $k => $v) {
            if ($count >= 32) {
                break;
            }
            if (is_string($k) && preg_match('/(svg|png|image|base64|binary|rdata|pdf|token|secret|password|api_?key)$/i', $k) === 1) {
                continue;
            }
            $sv = $sanitizeCtxValue($v, $depth + 1);
            if ($sv === null && is_string($v)) {
                continue;
            }
            if ($isSeq) {
                $out[] = $sv;
            } else {
                $safeKey = is_string($k) ? $cleanCtxString($k, 80) : $k;
                if ($safeKey === null || $safeKey === '') {
                    continue;
                }
                $out[$safeKey] = $sv;
            }
            $count++;
        }
        return $out;
    };

    $sanitizedContext = [];
    if (isset($post['context']) && is_array($post['context'])) {
        $ctx = $post['context'];
        foreach (['route' => 200, 'view_title' => 160, 'active_tab' => 120] as $cKey => $cMax) {
            if (array_key_exists($cKey, $ctx) && is_scalar($ctx[$cKey])) {
                $v = $cleanCtxString((string) $ctx[$cKey], $cMax);
                if ($v !== null && $v !== '') {
                    $sanitizedContext[$cKey] = $v;
                }
            }
        }
        if (isset($ctx['active_subtabs']) && is_array($ctx['active_subtabs'])) {
            $subtabs = [];
            foreach ($ctx['active_subtabs'] as $st) {
                if (count($subtabs) >= 6) {
                    break;
                }
                if (!is_scalar($st)) {
                    continue;
                }
                $sv = $cleanCtxString((string) $st, 80);
                if ($sv !== null && $sv !== '') {
                    $subtabs[] = $sv;
                }
            }
            if (!empty($subtabs)) {
                $sanitizedContext['active_subtabs'] = $subtabs;
            }
        }
        foreach (['queue_id', 'resample_id'] as $idKey) {
            if (array_key_exists($idKey, $ctx) && is_scalar($ctx[$idKey]) && $ctx[$idKey] !== '') {
                if (is_numeric($ctx[$idKey]) && (int) $ctx[$idKey] > 0) {
                    $sanitizedContext[$idKey] = (int) $ctx[$idKey];
                } else {
                    $v = $cleanCtxString((string) $ctx[$idKey], 64);
                    if ($v !== null && $v !== '') {
                        $sanitizedContext[$idKey] = $v;
                    }
                }
            }
        }
        if (isset($ctx['selected_model_ids']) && is_array($ctx['selected_model_ids'])) {
            $mIds = [];
            foreach ($ctx['selected_model_ids'] as $mid) {
                if (count($mIds) >= 20) {
                    break;
                }
                if (is_numeric($mid) && (int) $mid > 0) {
                    $iv = (int) $mid;
                    if (!in_array($iv, $mIds, true)) {
                        $mIds[] = $iv;
                    }
                }
            }
            if (!empty($mIds)) {
                $sanitizedContext['selected_model_ids'] = $mIds;
            }
        }
        if (isset($ctx['selected_files']) && is_array($ctx['selected_files'])) {
            $filesOut = [];
            foreach ($ctx['selected_files'] as $rawFile) {
                if (count($filesOut) >= 5) {
                    break;
                }
                if (is_scalar($rawFile)) {
                    $base = basename(str_replace('\\', '/', trim((string) $rawFile)));
                    $cleanBase = $cleanCtxString($base, 160);
                    if ($cleanBase !== null && $cleanBase !== '' && $cleanBase !== '.' && $cleanBase !== '..') {
                        $filesOut[] = $cleanBase;
                    }
                } elseif (is_array($rawFile)) {
                    $fEntry = [];
                    if (isset($rawFile['id']) && is_numeric($rawFile['id']) && (int) $rawFile['id'] > 0) {
                        $fEntry['id'] = (int) $rawFile['id'];
                    }
                    $rawName = isset($rawFile['name']) && is_scalar($rawFile['name'])
                        ? (string) $rawFile['name']
                        : (isset($rawFile['display_filename']) && is_scalar($rawFile['display_filename']) ? (string) $rawFile['display_filename'] : '');
                    if ($rawName !== '') {
                        $base = basename(str_replace('\\', '/', trim($rawName)));
                        $cleanBase = $cleanCtxString($base, 160);
                        if ($cleanBase !== null && $cleanBase !== '' && $cleanBase !== '.' && $cleanBase !== '..') {
                            $fEntry['name'] = $cleanBase;
                        }
                    }
                    if (!empty($fEntry)) {
                        $filesOut[] = $fEntry;
                    }
                }
            }
            if (!empty($filesOut)) {
                $sanitizedContext['selected_files'] = $filesOut;
            }
        }
        if (isset($ctx['dataset_summary']) && is_array($ctx['dataset_summary'])) {
            $ds = $sanitizeCtxValue($ctx['dataset_summary'], 1);
            if (is_array($ds) && isset($ds['name']) && is_string($ds['name'])) {
                $base = basename(str_replace('\\', '/', trim($ds['name'])));
                $cleanBase = $cleanCtxString($base, 160);
                if ($cleanBase !== null && $cleanBase !== '' && $cleanBase !== '.' && $cleanBase !== '..') {
                    $ds['name'] = $cleanBase;
                } else {
                    unset($ds['name']);
                }
            }
            if (is_array($ds) && !empty($ds)) {
                $sanitizedContext['dataset_summary'] = $ds;
            }
        }
        if (isset($ctx['closed_loop']) && is_array($ctx['closed_loop'])) {
            $cl = $sanitizeCtxValue($ctx['closed_loop'], 1);
            if (is_array($cl) && !empty($cl)) {
                $sanitizedContext['closed_loop'] = $cl;
            }
        }
        if (isset($ctx['visible_kpis']) && is_array($ctx['visible_kpis'])) {
            $kpis = [];
            foreach ($ctx['visible_kpis'] as $kpi) {
                if (count($kpis) >= 16) {
                    break;
                }
                if (!is_array($kpi) || !isset($kpi['label']) || !array_key_exists('value', $kpi)) {
                    continue;
                }
                if (!is_scalar($kpi['label']) || !is_scalar($kpi['value'])) {
                    continue;
                }
                $lbl = $cleanCtxString((string) $kpi['label'], 80);
                $val = is_string($kpi['value']) ? $cleanCtxString($kpi['value'], 80) : $kpi['value'];
                if ($lbl !== null && $lbl !== '' && $val !== null && $val !== '') {
                    $kpis[] = ['label' => $lbl, 'value' => $val];
                }
            }
            if (!empty($kpis)) {
                $sanitizedContext['visible_kpis'] = $kpis;
            }
        }
        if (isset($ctx['visible_tables']) && is_array($ctx['visible_tables'])) {
            $tables = [];
            foreach ($ctx['visible_tables'] as $tbl) {
                if (count($tables) >= 2) {
                    break;
                }
                if (!is_array($tbl)) {
                    continue;
                }
                $tOut = [];
                if (isset($tbl['title']) && is_scalar($tbl['title'])) {
                    $tt = $cleanCtxString((string) $tbl['title'], 120);
                    if ($tt !== null && $tt !== '') {
                        $tOut['title'] = $tt;
                    }
                }
                $cols = [];
                $rawCols = isset($tbl['columns']) && is_array($tbl['columns']) ? $tbl['columns'] : (isset($tbl['headers']) && is_array($tbl['headers']) ? $tbl['headers'] : []);
                foreach (array_slice(array_values($rawCols), 0, 12) as $col) {
                    if (is_scalar($col)) {
                        $cc = $cleanCtxString((string) $col, 64);
                        $cols[] = ($cc !== null) ? $cc : '';
                    }
                }
                $rows = [];
                if (isset($tbl['rows']) && is_array($tbl['rows'])) {
                    foreach (array_slice(array_values($tbl['rows']), 0, 12) as $row) {
                        if (!is_array($row)) {
                            continue;
                        }
                        $rOut = [];
                        foreach (array_slice(array_values($row), 0, 12) as $cell) {
                            if (is_scalar($cell)) {
                                $sc = is_string($cell) ? $cleanCtxString($cell, 64) : $cell;
                                $rOut[] = ($sc !== null) ? $sc : '';
                            } else {
                                $rOut[] = '';
                            }
                        }
                        $rows[] = $rOut;
                    }
                }
                if (!empty($cols) || !empty($rows)) {
                    $tOut['columns'] = $cols;
                    $tOut['rows'] = $rows;
                    $tables[] = $tOut;
                }
            }
            if (!empty($tables)) {
                $sanitizedContext['visible_tables'] = $tables;
            }
        }
        if (isset($ctx['recent_analytics']) && is_array($ctx['recent_analytics'])) {
            $analytics = [];
            foreach (array_slice(array_values($ctx['recent_analytics']), 0, 2) as $snap) {
                $cleanSnap = $sanitizeCtxValue($snap, 1);
                if (is_array($cleanSnap) && !empty($cleanSnap)) {
                    $analytics[] = $cleanSnap;
                }
            }
            if (!empty($analytics)) {
                $sanitizedContext['recent_analytics'] = $analytics;
            }
        }

        // Enforce strict 12,000-byte JSON ceiling by shedding lowest-priority slices first.
        $ctxMaxBytes = 12000;
        $ctxBytes = function (array $arr): int {
            $j = json_encode($arr, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
            return is_string($j) ? strlen($j) : PHP_INT_MAX;
        };
        if ($ctxBytes($sanitizedContext) > $ctxMaxBytes && isset($sanitizedContext['recent_analytics']) && count($sanitizedContext['recent_analytics']) > 1) {
            $sanitizedContext['recent_analytics'] = array_slice($sanitizedContext['recent_analytics'], 0, 1);
        }
        if ($ctxBytes($sanitizedContext) > $ctxMaxBytes && isset($sanitizedContext['visible_tables'])) {
            foreach ($sanitizedContext['visible_tables'] as &$vt) {
                if (isset($vt['rows']) && is_array($vt['rows']) && count($vt['rows']) > 5) {
                    $vt['rows'] = array_slice($vt['rows'], 0, 5);
                }
            }
            unset($vt);
        }
        foreach (['recent_analytics', 'visible_tables', 'visible_kpis', 'closed_loop', 'dataset_summary'] as $dropKey) {
            if ($ctxBytes($sanitizedContext) <= $ctxMaxBytes) {
                break;
            }
            unset($sanitizedContext[$dropKey]);
        }
    }

    $sanitizedImages = [];
    if (array_key_exists('images', $post) && $post['images'] !== null) {
        if (!is_array($post['images']) || count($post['images']) > 4) {
            return $response->withJson([
                'success' => false,
                'code' => 'invalid_images',
                'message' => 'Up to 4 image attachments are allowed per message.',
            ], 400);
        }
        foreach ($post['images'] as $img) {
            if (!is_string($img)) {
                return $response->withJson([
                    'success' => false,
                    'code' => 'invalid_images',
                    'message' => 'Each image attachment must be a valid PNG, JPEG, or WebP base64 data URL.',
                ], 400);
            }
            $trimmedImg = trim($img);
            if (
                strlen($trimmedImg) > 5600000 ||
                preg_match('/^data:image\/(png|jpeg|jpg|webp);base64,[A-Za-z0-9+\/=\r\n]+$/', $trimmedImg) !== 1
            ) {
                return $response->withJson([
                    'success' => false,
                    'code' => 'invalid_images',
                    'message' => 'Invalid or oversized image attachment (must be PNG, JPEG, or WebP base64 data URL under 4 MB).',
                ], 400);
            }
            $sanitizedImages[] = $trimmedImg;
        }
    }

    /** @var \PANDORA\Users\Users $Users */
    $Users = $this->get('PANDORA\Users\Users');
    $fullUserDetails = $Users->getUsersByUserId($user_id, true);
    if (!is_array($fullUserDetails)) {
        return $response->withJson(['success' => false, 'code' => 'unauthorized', 'message' => 'User account not found.'], 401);
    }

    if (function_exists('session_status') && session_status() === PHP_SESSION_ACTIVE) {
        @session_write_close();
    }

    // Resolve caller auth credential strictly in-memory for loopback R analytics tool forwarding (never logged/serialized).
    $authHeaderName = '';
    $authHeaderValue = '';
    $rawXToken = trim($request->getHeaderLine('X-TOKEN'));
    $rawApiKey = trim($request->getHeaderLine('X-API-Key'));
    if ($rawXToken !== '') {
        $authHeaderName = 'X-TOKEN';
        $authHeaderValue = $rawXToken;
    } elseif ($rawApiKey !== '') {
        $authHeaderName = 'X-API-Key';
        $authHeaderValue = $rawApiKey;
    } else {
        $rawBearer = trim($request->getHeaderLine('Authorization'));
        if ($rawBearer === '' && !empty($_SERVER['HTTP_AUTHORIZATION'])) {
            $rawBearer = trim((string) $_SERVER['HTTP_AUTHORIZATION']);
        }
        if ($rawBearer !== '' && preg_match('/\ABearer\s+([^\s]+)\z/i', $rawBearer, $bm) === 1) {
            $tok = trim($bm[1]);
            $authHeaderName = \PANDORA\Users\ApiKeyService::isApiKeyFormat($tok) ? 'X-API-Key' : 'X-TOKEN';
            $authHeaderValue = $tok;
        } elseif ((string) ($user_attr['auth_type'] ?? '') === 'session') {
            $cookies = $request->getCookieParams();
            if (isset($cookies['HTTP_X_TOKEN']) && is_string($cookies['HTTP_X_TOKEN']) && trim($cookies['HTTP_X_TOKEN']) !== '') {
                $authHeaderName = 'X-TOKEN';
                $authHeaderValue = trim($cookies['HTTP_X_TOKEN']);
            } elseif (!empty($user_attr['session_id']) && is_string($user_attr['session_id'])) {
                $authHeaderName = 'X-TOKEN';
                $authHeaderValue = trim($user_attr['session_id']);
            }
        }
    }

    $caller = [
        'user_id' => $user_id,
        'account_type' => isset($fullUserDetails['account_type']) ? (int) $fullUserDetails['account_type'] : 0,
        'auth_header_name' => $authHeaderName,
        'auth_header_value' => $authHeaderValue,
    ];

    /** @var \Noodlehaus\Config $config */
    $config = $this->get('Noodlehaus\Config');
    /** @var \PANDORA\Helpers\LLM_AI $LLM_AI */
    $LLM_AI = $this->get('PANDORA\Helpers\LLM_AI');
    $toolRegistry = new \PANDORA\Helpers\AssistantToolRegistry(
        $this->get('Medoo\Medoo'),
        $config,
        $this->get('PANDORA\Users\UsersFiles'),
        $this->get('PANDORA\System\FileSystem')
    );
    $orchestrator = new \PANDORA\Helpers\AssistantOrchestrator($toolRegistry);

    $rawLanguage = (isset($post['language']) && is_string($post['language'])) ? trim($post['language']) : '';
    if ($rawLanguage === '') {
        $rawLanguage = trim($request->getHeaderLine('Accept-Language'));
        if ($rawLanguage === '' && !empty($_SERVER['HTTP_ACCEPT_LANGUAGE'])) {
            $rawLanguage = trim((string) $_SERVER['HTTP_ACCEPT_LANGUAGE']);
        }
    }
    $uiLanguage = \PANDORA\Helpers\AssistantOrchestrator::normalizeLanguageCode($rawLanguage);

    $orchParams = [
        'message' => $message,
        'history' => $sanitizedHistory,
        'context' => !empty($sanitizedContext) ? $sanitizedContext : null,
        'images' => $sanitizedImages,
        'thread_id' => $threadId,
        'model' => $modelOverride,
        'enable_tools' => $enableTools,
        'stream' => $stream,
        'language' => $uiLanguage,
    ];

    $containerRef = $this;
    $hasContext = !empty($sanitizedContext);
    $historyCount = count($sanitizedHistory);
    $imageCount = count($sanitizedImages);
    $logAssistantAudit = function (array $result) use ($containerRef, $user_id, $historyCount, $hasContext, $imageCount, $enableTools, $stream): void {
        try {
            if (!class_exists('\PANDORA\System\UserActivityLogger')) {
                return;
            }
            $usedProvider = isset($result['provider']) ? (string) $result['provider'] : 'api';
            $usedModel = isset($result['model']) ? (string) $result['model'] : '';
            $usedLatency = isset($result['latency_ms']) ? (int) $result['latency_ms'] : 0;
            $usedCache = isset($result['session_cache']) ? (string) $result['session_cache'] : '';
            $trace = (isset($result['tool_trace']) && is_array($result['tool_trace'])) ? $result['tool_trace'] : [];
            $toolNames = [];
            foreach ($trace as $entry) {
                if (is_array($entry) && isset($entry['tool']) && is_string($entry['tool']) && !in_array($entry['tool'], $toolNames, true)) {
                    $toolNames[] = $entry['tool'];
                }
            }
            $summaryLabel = 'Completed AI assistant turn via ' . $usedProvider . ($usedModel !== '' ? (' (' . $usedModel . ')') : '');
            $containerRef->get('PANDORA\System\UserActivityLogger')->log(
                $user_id,
                'api-backend',
                'INFO',
                $summaryLabel,
                'AI Assistant',
                $usedLatency,
                'assistant.chat',
                [
                    'provider' => $usedProvider,
                    'model' => $usedModel,
                    'latency_ms' => $usedLatency,
                    'session_cache' => $usedCache,
                    'history_turns' => $historyCount,
                    'has_context' => $hasContext,
                    'image_count' => $imageCount,
                    'enable_tools' => $enableTools,
                    'stream' => $stream,
                    'hops' => isset($result['hops']) ? (int) $result['hops'] : 1,
                    'tools_used' => count($trace),
                    'tool_names' => $toolNames,
                ]
            );
        } catch (\Throwable $e) {
            // Activity logging must never break AI assistant chat responses
        }
    };

    if ($stream) {
        if (function_exists('ignore_user_abort')) {
            ignore_user_abort(false);
        }
        if (function_exists('ini_set')) {
            @ini_set('output_buffering', 'off');
            @ini_set('zlib.output_compression', '0');
        }
        if (!headers_sent()) {
            http_response_code(200);
            $allowedOrigin = trim((string) $config->get('default.frontend.server.url', ''));
            if ($allowedOrigin !== '' && strpos($allowedOrigin, "\r") === false && strpos($allowedOrigin, "\n") === false && strpos($allowedOrigin, "\0") === false) {
                header('Access-Control-Allow-Origin: ' . $allowedOrigin);
            }
            header('Access-Control-Allow-Credentials: true');
            header('Access-Control-Max-Age: 60');
            header('Access-Control-Allow-Methods: GET, POST, PUT, DELETE, PATCH, OPTIONS, HEAD');
            header('Access-Control-Allow-Headers: DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range,Authorization,Origin,Accept,X-Token,X-API-Key,U-Path');
            header('Access-Control-Expose-Headers: Retry-After, Content-Disposition');
            header('X-Content-Type-Options: nosniff');
            header('X-Frame-Options: DENY');
            header('Referrer-Policy: strict-origin-when-cross-origin');
            header('Content-Type: text/event-stream; charset=utf-8');
            header('Cache-Control: no-cache, no-transform');
            header('Pragma: no-cache');
            header('X-Accel-Buffering: no');
            header('Connection: keep-alive');
        }
        while (ob_get_level() > 0) {
            @ob_end_flush();
        }
        @flush();

        $sendSse = function (string $event, array $data = []): void {
            if (function_exists('connection_aborted') && connection_aborted()) {
                return;
            }
            if ($event === 'heartbeat') {
                echo ": ping\n\n";
            } else {
                $safeEvent = (preg_match('/^[a-z0-9_-]{1,32}$/i', $event) === 1) ? $event : 'message';
                $encoded = json_encode($data, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
                if (!is_string($encoded)) {
                    $encoded = '{}';
                }
                echo 'event: ' . $safeEvent . "\ndata: " . $encoded . "\n\n";
            }
            if (ob_get_level() > 0) {
                @ob_flush();
            }
            @flush();
        };

        $result = $orchestrator->run($orchParams, $LLM_AI, $fullUserDetails, $caller, $sendSse);
        if ($result === null) {
            $errStatus = $orchestrator->getLastErrorStatus();
            if ($errStatus !== 499 && !(function_exists('connection_aborted') && connection_aborted())) {
                if (!in_array($errStatus, [400, 403, 429, 502, 503], true)) {
                    $errStatus = 502;
                }
                $errCode = $orchestrator->getLastErrorCode();
                $errMsg = $orchestrator->getLastError();
                $sendSse('error', [
                    'success' => false,
                    'status' => $errStatus,
                    'code' => $errCode !== '' ? $errCode : 'ai_error',
                    'message' => $errMsg !== '' ? $errMsg : 'AI assistant request failed.',
                ]);
            }
        } else {
            $sendSse('result', [
                'success' => true,
                'message' => $result,
            ]);
            $logAssistantAudit($result);
        }

        if (function_exists('fastcgi_finish_request')) {
            @fastcgi_finish_request();
        }
        exit(0);
    }

    $result = $orchestrator->run($orchParams, $LLM_AI, $fullUserDetails, $caller);
    if ($result === null) {
        $errStatus = $orchestrator->getLastErrorStatus();
        if (!in_array($errStatus, [400, 403, 429, 499, 502, 503], true)) {
            $errStatus = 502;
        }
        $errCode = $orchestrator->getLastErrorCode();
        $errMsg = $orchestrator->getLastError();
        return $response->withJson([
            'success' => false,
            'code' => $errCode !== '' ? $errCode : 'ai_error',
            'message' => $errMsg !== '' ? $errMsg : 'AI assistant request failed.',
        ], $errStatus);
    }

    $logAssistantAudit($result);

    return $response->withJson([
        'success' => true,
        'message' => $result,
    ], 200);
});


/**
 * Clear a user-scoped AI assistant warm session on host `agy-api` (graceful no-op when unavailable).
 */
$app->post('/backend/system/assistant/session/reset', function (Request $request, Response $response, array $args) {
    $user_attr = $request->getAttribute('user');
    $user_id = is_array($user_attr) ? (int) ($user_attr['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(['success' => false, 'code' => 'unauthorized', 'message' => 'Authentication required.'], 401);
    }

    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));
    $lim = $security->consumeAccountRateLimit('assistant_reset', 'uid:' . $user_id, 60, 600);
    if (empty($lim['allowed'])) {
        $retryAfter = max(1, (int) ($lim['retry_after'] ?? 60));
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'retry_after' => $retryAfter,
                'message' => 'Too many session reset requests. Please try again later.',
            ], 429);
    }

    $post = $request->getParsedBody();
    if (!is_array($post)) {
        $rawBody = trim((string) $request->getBody());
        $decodedBody = ($rawBody !== '' && $rawBody[0] === '{') ? json_decode($rawBody, true) : null;
        $post = is_array($decodedBody) ? $decodedBody : [];
    }

    $threadId = (isset($post['thread_id']) && is_string($post['thread_id'])) ? trim($post['thread_id']) : '';
    if (!\PANDORA\Helpers\AgyApiService::isValidThreadId($threadId)) {
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_thread_id',
            'message' => 'A valid thread_id (4-40 alphanumeric, underscore, or hyphen characters) is required.',
        ], 400);
    }

    /** @var \PANDORA\Users\Users $Users */
    $Users = $this->get('PANDORA\Users\Users');
    $user_details = $Users->getUsersByUserId($user_id, false);
    $agyStatus = \PANDORA\Helpers\AgyApiService::getStatus(false, is_array($user_details) ? $user_details : null);

    $resetOk = false;
    if (!empty($agyStatus['available']) && !empty($agyStatus['allowed_for_user'])) {
        $resetOk = \PANDORA\Helpers\AgyApiService::deleteSession($user_id, $threadId);
    }

    return $response->withJson([
        'success' => true,
        'message' => [
            'reset' => $resetOk,
            'thread_id' => $threadId,
        ],
    ], 200);
});


$app->get('/backend/system/check-registration', function (Request $request, Response $response, array $args) {
    $user_attr = $request->getAttribute('user');
    $user_id = is_array($user_attr) ? (int) ($user_attr['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    // Decoupled from personal recovery key and shared bypass codes (SEC-15, SEC-18)
    $Users = $this->get('PANDORA\Users\Users');
    $user_details = $Users->getUsersByUserId($user_id, false);
    $isActive = is_array($user_details) && (int) ($user_details['email_status'] ?? -1) >= 0;
    return $response->withJson(["success" => $isActive, "message" => ""]);
});


$app->get('/backend/system/check-updates', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');
    if ($user_id <= 0 || !$AdminService->isGlobalAdmin($user_id)) {
        return $response->withJson([
            "success" => false,
            "message" => "Global Administrator privileges are required to check repository updates."
        ], 403);
    }

    // Define base paths relative to __DIR__
    $baseBackendPath = realpath(__DIR__ . '/../../../../../');
    $baseFrontendPath = realpath(__DIR__ . '/../../../../../../pandora-frontend');
    if (!$baseFrontendPath) {
        $baseFrontendPath = realpath(__DIR__ . '/../../../../../../pandora');
    }

    // Ensure paths are valid
    if (!$baseBackendPath || !$baseFrontendPath) {
        return $response->withJson(["success" => false, "message" => "Invalid directory structure"]);
    }

    // Set repository paths
    $repos = [
        'Frontend' => $baseFrontendPath,
        'Backend' => $baseBackendPath
    ];

    // Check if running in a Docker container
    $isDocker = $this->get('settings')["is_docker"];
    $userToExecuteAs = $isDocker ? 'genular' : 'login';
    $sudoPrefix = "sudo -u $userToExecuteAs ";

    $updates = [];
    foreach ($repos as $name => $repoPath) {
        if (!is_dir($repoPath . '/.git')) {
            $updates[$name] = ["status" => "error", "message" => "Not a valid Git repository"];
            continue;
        }

        // Change directory to the repository path
        chdir($repoPath);

        $remoteUrl = trim(shell_exec($sudoPrefix . 'git remote get-url origin'));
        
        // Convert SSH URL to HTTPS if necessary
        if (strpos($remoteUrl, 'git@github.com:') === 0) {
            $httpsUrl = preg_replace('/^git@github\.com:/', 'https://github.com/', $remoteUrl);
        } else {
            $httpsUrl = $remoteUrl;
        }

        // Fetch the latest changes from origin
        $fetchCmd = $sudoPrefix . 'git fetch origin 2>&1';
        exec($fetchCmd, $fetchOutput, $fetchResult);

        if ($fetchResult !== 0) {
            $updates[$name] = [
                "status" => "error",
                "message" => "Failed to fetch updates: " . implode("\n", $fetchOutput)
            ];
            continue;
        }

        // Check if local master is behind remote master
        $cmd = $sudoPrefix . 'git rev-list HEAD..origin/master --count';
        $behindCount = intval(trim(shell_exec($cmd)));

        $this->get('Monolog\Logger')->info("PANDORA '/system/check-updates' $name behind count: $behindCount");

        if ($behindCount > 0) {
            $updates[$name] = [
                "status" => "behind",
                "behindBy" => $behindCount,
                "message" => "$name repository is behind by $behindCount commits"
            ];
        } else {
            $updates[$name] = [
                "status" => "up-to-date",
                "message" => "$name repository is up to date"
            ];
        }
    }

    return $response->withJson(["success" => true, "updates" => $updates]);
});


$app->post('/backend/system/update', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if (!is_array($user_details) || (string) ($user_details['auth_type'] ?? '') !== 'session') {
        return $response->withJson([
            "success" => false,
            "code" => "session_required",
            "message" => "System updates require an interactive Global Administrator browser session."
        ], 403);
    }
    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');
    if (!$AdminService->isGlobalAdmin($user_id, false)) {
        return $response->withJson([
            "success" => false,
            "message" => "Global Administrator privileges are required to run system updates."
        ], 403);
    }

    // Load configuration
    $config = $this->get('Noodlehaus\Config');

    // Extract and validate URLs from config before shell escaping (SEC-26)
    $frontendUrl = trim((string) $config->get('default.frontend.server.url', ''));
    $backendUrl = trim((string) $config->get('default.backend.server.url', ''));
    if (!preg_match('#\Ahttps?://[A-Za-z0-9._:/-]+\z#', $frontendUrl) || !preg_match('#\Ahttps?://[A-Za-z0-9._:/-]+\z#', $backendUrl)) {
        return $response->withJson(["success" => false, "message" => "Invalid server URL configuration."], 400);
    }

    // Check if running in a Docker container
    $isDocker = $this->get('settings')["is_docker"];
    $userToExecuteAs = $isDocker ? 'genular' : 'login';

    // Define the sudo prefix
    $sudoPrefix = "sudo -u $userToExecuteAs";

    $baseBackendPath = realpath(__DIR__ . '/../../../../../');
    $baseFrontendPath = realpath(__DIR__ . '/../../../../../../pandora-frontend');
    if (!$baseFrontendPath) {
        $baseFrontendPath = realpath(__DIR__ . '/../../../../../../pandora');
    }

    $this->get('Monolog\Logger')->info("PANDORA '/system/update' Started by admin uid=" . $user_id);

    // Ensure paths are valid
    if (!$baseBackendPath || !$baseFrontendPath) {
        return $response->withJson([
            "success" => false,
            "message" => "Invalid directory structure"
        ]);
    }

    // Guard uncommitted local changes unless force=1 is explicitly supplied by the Administrator
    $forceDiscard = ((string) $request->getQueryParam('force', '0')) === '1';
    if (!$forceDiscard) {
        foreach (['Frontend' => $baseFrontendPath, 'Backend' => $baseBackendPath] as $rName => $rPath) {
            $escPath = escapeshellarg($rPath);
            $dirty = trim((string) @shell_exec("git -c safe.directory='*' -C $escPath status --porcelain 2>/dev/null"));
            if ($dirty !== '') {
                return $response->withJson([
                    "success" => false,
                    "hasLocalChanges" => true,
                    "message" => "$rName repository has uncommitted local modifications. Commit or stash changes first, or confirm forced update in Administration Center."
                ], 409);
            }
        }
    }

    $AdminService->recordAudit(
        $user_id,
        'system.update_triggered',
        'System Repositories',
        'Triggered PANDORA repository update & rebuild' . ($forceDiscard ? ' (forced)' : ''),
        ['force' => $forceDiscard],
        \PANDORA\System\AuthSecurityService::resolveClientIp()
    );

    $updates = [
        'Frontend' => [
            'path' => $baseFrontendPath,
            'success' => "Frontend repository updated successfully.",
            'error' => "Failed to update the frontend repository.",
        ],
        'Backend' => [
            'path' => $baseBackendPath,
            'success' => "Backend repository updated successfully.",
            'error' => "Failed to update the backend repository.",
        ]
    ];

    $successMessages = [];
    $updateStartTime = microtime(true);
    foreach ($updates as $name => &$repo) {

        // Check if the path exists
        if (!is_dir($repo['path'])) {
            return $response->withJson([
                "success" => false,
                "message" => "Path does not exist for $name: {$repo['path']}"
            ]);
        }

        // Change to the repository directory
        if (!chdir($repo['path'])) {
            return $response->withJson([
                "success" => false,
                "message" => "Failed to change directory to {$repo['path']} for $name"
            ]);
        }

        // Reset output and result before getting current branch
        $output = [];
        $result = null;

        // Get the current branch
        $command = "$sudoPrefix git rev-parse --abbrev-ref HEAD 2>&1";
        $this->get('Monolog\Logger')->info("PANDORA '/system/update' Getting current branch for $name: $command");

        // Start timing
        $startTime = microtime(true);
        exec($command, $output, $result);
        $endTime = microtime(true);
        $duration = round($endTime - $startTime, 2); // Duration in seconds

        if ($result !== 0 || empty($output)) {
            $this->get('Monolog\Logger')->error("PANDORA '/system/update' Failed to get current branch for $name. Duration: {$duration}s. Output: " . implode("\n", $output));
            return $response->withJson([
                "success" => false,
                "message" => "Failed to get current branch for $name: " . implode("\n", $output)
            ]);
        }
        $currentBranch = trim($output[0]);
        if (!preg_match('/\A[A-Za-z0-9][A-Za-z0-9._\/-]{0,99}\z/', $currentBranch) || strpos($currentBranch, '..') !== false) {
            return $response->withJson([
                "success" => false,
                "message" => "Unsafe git branch name detected for $name."
            ], 400);
        }
        $escBranch = escapeshellarg($currentBranch);
        $escFrontendUrl = escapeshellarg($frontendUrl);
        $escBackendUrl = escapeshellarg($backendUrl);
        $this->get('Monolog\Logger')->info("PANDORA '/system/update' Current branch for $name: $currentBranch. Duration: {$duration}s");

        // Build the safely escaped commands for this repo (SEC-26)
        $commands = [
            "$sudoPrefix git checkout -- .",
            "$sudoPrefix git fetch origin -- $escBranch",
            "$sudoPrefix git checkout $escBranch",
            "$sudoPrefix git pull origin -- $escBranch"
        ];

        // Additional commands specific to Frontend or Backend
        if ($name === 'Frontend') {
            $commands = array_merge($commands, [
                "$sudoPrefix yarn install --check-files",
                "$sudoPrefix yarn run webpack:web:prod --isDemoServer=false --server_frontend=$escFrontendUrl --server_backend=$escBackendUrl --server_homepage=$escFrontendUrl"
            ]);
        } elseif ($name === 'Backend' && $isDocker) {
            $phpPath = $isDocker ? '/usr/bin/php8.2' : '/usr/bin/php';

            // Change to the 'server/backend' directory
            $backendSubDir = "{$repo['path']}/server/backend";
            if (!is_dir($backendSubDir)) {
                $this->get('Monolog\Logger')->info("PANDORA '/system/update' Backend subdirectory does not exist: $backendSubDir");
                return $response->withJson([
                    "success" => false,
                    "message" => "Backend subdirectory does not exist: $backendSubDir"
                ]);
            }

            // $commands = array_merge($commands, [
            //     "cd $backendSubDir && $sudoPrefix $phpPath /usr/local/bin/composer install --ignore-platform-reqs",
            //     "cd $backendSubDir && $sudoPrefix $phpPath /usr/local/bin/composer post-install /tmp/configuration.json"
            // ]);
        }

        $this->get('Monolog\Logger')->info("PANDORA '/system/update' Executing commands for: $name");

        // Execute commands
        foreach ($commands as $command) {
            // Reset output and result
            $output = [];
            $result = null;

            $this->get('Monolog\Logger')->info("PANDORA '/system/update' Starting command: $command");

            // Start timing
            $cmdStartTime = microtime(true);
            exec($command, $output, $result);
            $cmdEndTime = microtime(true);
            $cmdDuration = round($cmdEndTime - $cmdStartTime, 2); // Duration in seconds

            if ($result !== 0) {
                $this->get('Monolog\Logger')->error("PANDORA '/system/update' Command failed: $command. Duration (sec): {$cmdDuration}s. Output: " . implode("\n", $output));
                return $response->withJson([
                    "success" => false,
                    "message" => "Error updating $name: Command '$command' failed with output: " . implode("\n", $output)
                ]);
            }

            $this->get('Monolog\Logger')->info("PANDORA '/system/update' Command succeeded: $command. Duration (sec): {$cmdDuration}s");
        }

        // Collect success message
        $successMessages[] = $repo['success'];
    }

    if ($isDocker) {
        $this->get('Monolog\Logger')->info("PANDORA '/system/update' Restarting PM2 processes");

        // Restart PM2 processes with environment updates
        $pm2Command = "sudo -u root pm2 restart all --update-env";
        exec($pm2Command, $pm2Output, $pm2Result);

        // Check for both success indicators: zero exit code OR expected output message
        $pm2OutputString = implode("\n", $pm2Output);
        $pm2Success = ($pm2Result === 0 || strpos($pm2OutputString, "Applying action restartProcessId on app") !== false);

        if (!$pm2Success) {
            $this->get('Monolog\Logger')->error("PANDORA '/system/update' Failed to restart PM2 processes: " . $pm2OutputString);
            return $response->withJson([
                "success" => false,
                "message" => "Failed to restart PM2 processes: " . $pm2OutputString
            ]);
        }

        $this->get('Monolog\Logger')->info("PANDORA '/system/update' PM2 processes restarted successfully.");
    }

    $updateEndTime = microtime(true);
    $updateDuration = round($updateEndTime - $updateStartTime, 2); // Duration in seconds

    // Return success message
    return $response->withJson([
        "success" => true,
        "message" => 'Update process completed successfully in ' . $updateDuration . ' seconds.',
        "details" => $successMessages
    ]);
});



$app->get('/backend/system/live-logs', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $UsersDetails = $this->get('PANDORA\Users\UsersDetails');
    $uDet = $UsersDetails->getUsersDetailsByUserId($user_id);
    $isGlobalAdmin = is_array($uDet) && (
        in_array(1, $uDet['account_roles'] ?? [], true) ||
        (int) ($uDet['account_type'] ?? 0) === 1
    );

    $scopeParam = strtolower(trim((string) $request->getQueryParam('scope', 'user')));
    if ($scopeParam === 'system' && !$isGlobalAdmin) {
        return $response->withJson([
            "success" => false,
            "message" => "Administrator privileges required for system diagnostics logs."
        ], 403);
    }
    $resolvedScope = ($scopeParam === 'system' && $isGlobalAdmin) ? 'system' : 'user';

    $offsets = $request->getQueryParam('offset', []);
    if (!is_array($offsets)) {
        $offsets = [];
    }
    $cursorsParam = $request->getQueryParam('cursor', []);
    if (!is_array($cursorsParam)) {
        $cursorsParam = [];
    }
    $rawCursors = array_merge($offsets, $cursorsParam);

    $logTypeParam = $request->getQueryParam('logType', null);
    $requestedLogTypes = null;
    if ($logTypeParam !== null && $logTypeParam !== '') {
        $rawTypes = is_array($logTypeParam) ? $logTypeParam : explode(',', (string) $logTypeParam);
        $filteredTypes = [];
        foreach ($rawTypes as $rawType) {
            $normType = \PANDORA\System\UserActivityLogger::normalizeKey((string) $rawType);
            if ($normType !== '') {
                $filteredTypes[$normType] = true;
            }
        }
        if (!empty($filteredTypes)) {
            $requestedLogTypes = $filteredTypes;
        }
    }

    /** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
    $UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');
    if ($resolvedScope === 'system') {
        $result = $UserActivityLogger->readSystemTabs($rawCursors, $requestedLogTypes, 200, 400);
    } else {
        $result = $UserActivityLogger->readUserTabs($user_id, $rawCursors, $requestedLogTypes, 200, 400);
    }

    $responseData = [
        "success" => true,
        "scope" => $resolvedScope,
        "isAdmin" => $isGlobalAdmin,
        "logs" => $result['logs'],
        "cursors" => $result['cursors'],
        "resets" => $result['resets'],
        "newOffset" => array_map('count', $result['logs']),
    ];

    $jsonResponse = json_encode($responseData, JSON_PARTIAL_OUTPUT_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    if (json_last_error() !== JSON_ERROR_NONE) {
        $errorMessage = json_last_error_msg();
        return $response->withJson(["success" => false, "message" => "JSON encoding error: $errorMessage"], 500);
    }

    return $response->write(trim((string) $jsonResponse))->withHeader('Content-Type', 'application/json');
});

$app->post('/backend/system/live-logs/clear', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    $parsed = $request->getParsedBody();
    $channel = null;
    if (is_array($parsed)) {
        if (isset($parsed['channel']) && is_string($parsed['channel'])) {
            $channel = trim($parsed['channel']);
        } elseif (isset($parsed['submitData']) && is_string($parsed['submitData'])) {
            $decoded = json_decode((string) base64_decode($parsed['submitData']), true);
            if (is_array($decoded) && isset($decoded['channel']) && is_string($decoded['channel'])) {
                $channel = trim($decoded['channel']);
            }
        }
    }

    /** @var \PANDORA\System\UserActivityLogger $UserActivityLogger */
    $UserActivityLogger = $this->get('PANDORA\System\UserActivityLogger');
    $UserActivityLogger->clearUserLogs($user_id, ($channel !== null && $channel !== '') ? $channel : null);

    return $response->withJson([
        "success" => true,
        "clearedChannel" => ($channel !== null && $channel !== '') ? $channel : 'all',
    ]);
});
