<?php

/**
 * Dual authentication middleware for /backend routes.
 *
 * Accepts either:
 *   1. Personal API keys ("pdr_live_<48-hex>") via HTTP headers only:
 *      Authorization: Bearer <key>, X-API-Key: <key>, or X-TOKEN: <key>.
 *   2. Interactive browser session tokens (64 lowercase hex chars) via the
 *      same headers, or legacy HTTP_X_TOKEN query parameter / cookie.
 *
 * Personal API keys passed via query string or cookie are rejected with 401
 * to prevent leaking long-lived credentials into proxy/access logs.
 */
use Slim\Http\Request;
use Slim\Http\Response;
use PANDORA\Users\ApiKeyService;
use PANDORA\System\AuthSecurityService;

$app->add(function (Request $request, Response $response, callable $next) use ($container) {
	$path = '/' . ltrim($request->getUri()->getPath(), '/');

	// Only protect /backend routes; leave preflight OPTIONS requests to the CORS layer.
	if (strpos($path, '/backend') !== 0 || strtoupper($request->getMethod()) === 'OPTIONS') {
		return $next($request, $response);
	}

	$passthrough = [
		'/backend/user/login',
		'/backend/user/register',
		'/backend/user/reset',
		'/backend/user/password-reset',
		'/backend/user/captcha',
		'/backend/system/status/*',
		'/backend/system/cron/*',
		'/backend/system/servers/*',
		'/backend/user/verify/*',
		'/backend/user/avatar/*',
		'/backend/models/predict/*',
		'/backend/system/validation/database/*',
		'/backend/system/plans/list/*',
	];

	foreach ($passthrough as $rule) {
		$rtrimRule = rtrim($rule, '/*');
		if ($rule === $path || (substr($rule, -2) === '/*' && ($path === $rtrimRule || strpos($path, $rtrimRule . '/') === 0))) {
			return $next($request, $response);
		}
	}

	$unauthorized = static function (string $message) use ($response): Response {
		return $response->withJson([
			'error' => [
				'message' => $message,
				'status' => 401,
				'error' => true,
			],
		], 401);
	};

	$token = null;
	$fromHeader = false;

	// 1. Authorization: Bearer <token> (including PHP-FPM / CGI server var fallbacks)
	$authHeader = trim($request->getHeaderLine('Authorization'));
	if ($authHeader === '' && !empty($_SERVER['HTTP_AUTHORIZATION'])) {
		$authHeader = trim((string) $_SERVER['HTTP_AUTHORIZATION']);
	}
	if ($authHeader === '' && !empty($_SERVER['REDIRECT_HTTP_AUTHORIZATION'])) {
		$authHeader = trim((string) $_SERVER['REDIRECT_HTTP_AUTHORIZATION']);
	}
	if ($authHeader !== '' && preg_match('/\ABearer\s+([^\s]+)\z/i', $authHeader, $m)) {
		$token = trim($m[1]);
		$fromHeader = true;
	}

	// 2. X-API-Key header
	if ($token === null || $token === '') {
		$apiKeyHeader = trim($request->getHeaderLine('X-API-Key'));
		if ($apiKeyHeader !== '') {
			$token = $apiKeyHeader;
			$fromHeader = true;
		}
	}

	// 3. X-TOKEN header
	if ($token === null || $token === '') {
		$xTokenHeader = trim($request->getHeaderLine('X-TOKEN'));
		if ($xTokenHeader !== '') {
			$token = $xTokenHeader;
			$fromHeader = true;
		}
	}

	// 4. Legacy query parameter / cookie fallback — strictly session tokens only (never API keys)
	if ($token === null || $token === '') {
		$queryToken = $request->getQueryParam('HTTP_X_TOKEN', null);
		if (is_string($queryToken) && trim($queryToken) !== '') {
			$token = trim($queryToken);
		} else {
			$cookies = $request->getCookieParams();
			if (isset($cookies['HTTP_X_TOKEN']) && is_string($cookies['HTTP_X_TOKEN']) && trim($cookies['HTTP_X_TOKEN']) !== '') {
				$token = trim($cookies['HTTP_X_TOKEN']);
			}
		}
	}

	if ($token === null || $token === '') {
		return $unauthorized('Not found Token');
	}

	$start = microtime(true);

	if (ApiKeyService::isApiKeyFormat($token)) {
		if (!$fromHeader) {
			return $unauthorized('API keys must be supplied via an HTTP header (Authorization: Bearer, X-API-Key, or X-TOKEN).');
		}
		$apiKeys = new ApiKeyService($container->get('Medoo\Medoo'), $container->get('Noodlehaus\Config'));
		$clientIp = AuthSecurityService::resolveClientIp();
		$auth = $apiKeys->authenticateKey($token, $clientIp);
		$initial_db_connect = microtime(true) - $start;
		if (is_array($auth) && !empty($auth['uid'])) {
			$request = $request->withAttribute('user', [
				'user_id' => (int) $auth['uid'],
				'session_id' => '',
				'auth_type' => 'api_key',
				'api_key_id' => (int) $auth['api_key_id'],
				'initial_db_connect' => $initial_db_connect,
			]);
			return $next($request, $response);
		}
		return $unauthorized('Invalid Authentication');
	}

	if (ApiKeyService::isSessionTokenFormat($token)) {
		$UsersSessions = $container->get('PANDORA\Users\UsersSessions');
		$user_id = $UsersSessions->getUserIdBySessionId($token);
		$initial_db_connect = microtime(true) - $start;
		if ($user_id) {
			$request = $request->withAttribute('user', [
				'user_id' => intval($user_id['uid']),
				'session_id' => $token,
				'auth_type' => 'session',
				'api_key_id' => null,
				'initial_db_connect' => $initial_db_connect,
			]);
			return $next($request, $response);
		}
		return $unauthorized('Invalid Authentication');
	}

	return $unauthorized('Invalid Token');
});
