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
	$rawRequestUri = isset($_SERVER['REQUEST_URI']) ? (string) $_SERVER['REQUEST_URI'] : $request->getUri()->getPath();
	$rawPathOnly = (string) strtok($rawRequestUri, '?');
	$path = '/' . ltrim($request->getUri()->getPath(), '/');

	// Reject traversal segments, double slashes, backslashes, NUL bytes, and encoded separators (SEC-31).
	if (
		strpos($rawPathOnly, '..') !== false ||
		strpos($rawPathOnly, '//') !== false ||
		strpos($rawPathOnly, '\\') !== false ||
		strpos($rawPathOnly, "\0") !== false ||
		preg_match('/%(?:00|2e|2f|5c)/i', $rawPathOnly) ||
		strpos($path, '..') !== false ||
		strpos($path, '//') !== false ||
		strpos($path, '\\') !== false ||
		strpos($path, "\0") !== false
	) {
		return $response->withJson([
			'error' => [
				'message' => 'Bad request path',
				'status' => 400,
				'error' => true,
			],
		], 400);
	}

	// Only protect /backend routes; leave preflight OPTIONS requests to the CORS layer.
	if (($path !== '/backend' && strpos($path, '/backend/') !== 0) || strtoupper($request->getMethod()) === 'OPTIONS') {
		return $next($request, $response);
	}

	$passthrough = [
		'/backend/user/login',
		'/backend/user/register',
		'/backend/user/password-reset',
		'/backend/user/captcha',
		'/backend/user/avatar',
		'/backend/system/status/*',
		'/backend/system/ready',
		'/backend/user/verify/*',
		'/backend/system/validation/database/*',
	];

	foreach ($passthrough as $rule) {
		if ($rule === $path) {
			return $next($request, $response);
		}
		if (substr($rule, -2) === '/*') {
			$prefix = substr($rule, 0, -2);
			if ($path === $prefix || strpos($path, $prefix . '/') === 0) {
				return $next($request, $response);
			}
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

	// 4. Reject query-string tokens (SEC-28); allow cookie session token only with CSRF Origin check on mutating methods
	$fromCookie = false;
	if ($token === null || $token === '') {
		$cookies = $request->getCookieParams();
		if (isset($cookies['HTTP_X_TOKEN']) && is_string($cookies['HTTP_X_TOKEN']) && trim($cookies['HTTP_X_TOKEN']) !== '') {
			$method = strtoupper($request->getMethod());
			if (!in_array($method, ['GET', 'HEAD'], true)) {
				$origin = rtrim(trim($request->getHeaderLine('Origin')), '/');
				$allowedOrigin = rtrim(trim((string) $container->get('Noodlehaus\Config')->get('default.frontend.server.url', '')), '/');
				if ($origin === '' || $allowedOrigin === '' || !hash_equals($allowedOrigin, $origin)) {
					return $unauthorized('Cross-origin cookie request rejected');
				}
			}
			$token = trim($cookies['HTTP_X_TOKEN']);
			$fromCookie = true;
		}
	}

	if ($token === null || $token === '') {
		return $unauthorized('Not found Token');
	}

	$clientIp = AuthSecurityService::resolveClientIp();
	$rejectInvalidToken = static function (string $message) use ($container, $response, $unauthorized, $clientIp, $token): Response {
		try {
			$sec = new AuthSecurityService($container->get('Medoo\Medoo'));
			$normIp = AuthSecurityService::normalizeIp($clientIp) ?: '0.0.0.0';
			$tokenDigestPrefix = substr(hash('sha256', (string) $token), 0, 12);
			$perTokenState = $sec->consumeAccountRateLimit('auth_bad_token', $normIp . '|' . $tokenDigestPrefix, 30, 300);
			if (empty($perTokenState['allowed'])) {
				$retryAfter = max(1, (int) ($perTokenState['retry_after'] ?? 60));
				return $response->withHeader('Retry-After', (string) $retryAfter)->withJson([
					'error' => [
						'message' => 'Too many invalid authentication attempts. Please wait and try again.',
						'status' => 429,
						'error' => true,
					],
				], 429);
			}
			$ipState = $sec->consumeRateLimit('auth_bad_token_ip', $normIp, 600, 300);
			if (empty($ipState['allowed'])) {
				$retryAfter = max(1, (int) ($ipState['retry_after'] ?? 60));
				return $response->withHeader('Retry-After', (string) $retryAfter)->withJson([
					'error' => [
						'message' => 'Too many invalid authentication attempts. Please wait and try again.',
						'status' => 429,
						'error' => true,
					],
				], 429);
			}
		} catch (\Throwable $ignored) {
		}
		return $unauthorized($message);
	};

	$start = microtime(true);

	if (ApiKeyService::isApiKeyFormat($token)) {
		if (!$fromHeader || $fromCookie) {
			return $unauthorized('API keys must be supplied via an HTTP header (Authorization: Bearer, X-API-Key, or X-TOKEN).');
		}
		$apiKeys = new ApiKeyService($container->get('Medoo\Medoo'), $container->get('Noodlehaus\Config'));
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
		return $rejectInvalidToken('Invalid Authentication');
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
		return $rejectInvalidToken('Invalid Authentication');
	}

	return $rejectInvalidToken('Invalid Token');
});
