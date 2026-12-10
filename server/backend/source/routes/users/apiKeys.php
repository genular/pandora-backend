<?php

use Slim\Http\Request;
use Slim\Http\Response;
use PANDORA\Users\ApiKeyService;
use PANDORA\System\AuthSecurityService;
use PANDORA\System\OpenApiBuilder;

/**
 * Resolve and require an interactive browser session (rejecting API keys with 403)
 * so a leaked personal API key cannot inspect, reveal, mint, or delete keys.
 *
 * @return array{ok: bool, uid: int, response?: Response}
 */
$pandoraRequireSessionAuth = static function (Request $request, Response $response): array {
    $userAttr = $request->getAttribute('user');
    $uid = is_array($userAttr) ? (int) ($userAttr['user_id'] ?? 0) : 0;
    if ($uid <= 0) {
        return [
            'ok' => false,
            'uid' => 0,
            'response' => $response->withJson([
                'success' => false,
                'message' => 'Authentication required.'
            ], 401),
        ];
    }

    $authType = is_array($userAttr) ? (string) ($userAttr['auth_type'] ?? 'session') : 'session';
    if ($authType !== 'session') {
        return [
            'ok' => false,
            'uid' => $uid,
            'response' => $response->withJson([
                'success' => false,
                'code' => 'session_required',
                'message' => 'API key management requires an interactive browser session and cannot be invoked using an API key.'
            ], 403),
        ];
    }

    return [
        'ok' => true,
        'uid' => $uid,
    ];
};

/**
 * List masked metadata for the signed-in user's personal API keys.
 */
$app->get('/backend/user/api-keys', function (Request $request, Response $response, array $args) use ($pandoraRequireSessionAuth) {
    $ctx = $pandoraRequireSessionAuth($request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }

    try {
        $service = new ApiKeyService($this->get('Medoo\Medoo'), $this->get('Noodlehaus\Config'));
        $keys = $service->listKeysForUser($ctx['uid']);
        $payload = [
            'success' => true,
            'keys' => $keys,
            'max_keys' => ApiKeyService::MAX_KEYS_PER_USER,
            'key_prefix' => ApiKeyService::KEY_PREFIX,
        ];
        if ($this->get('PANDORA\System\AdminService')->isGlobalAdmin($ctx['uid'])) {
            $payload['encryption_source'] = $service->getEncryptionSource();
        }
        return $response->withJson($payload, 200);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error('GET /backend/user/api-keys failed: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Failed to load API keys.'
        ], 500);
    }
});

/**
 * Create a new named personal API key (max 10 per user) encrypted at rest with AES-256-GCM.
 */
$app->post('/backend/user/api-keys/create', function (Request $request, Response $response, array $args) use ($pandoraRequireSessionAuth) {
    $ctx = $pandoraRequireSessionAuth($request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }

    $security = new AuthSecurityService($this->get('Medoo\Medoo'));
    $limit = $security->consumeAccountRateLimit('api_key_create', 'uid:' . $ctx['uid'], 20, 600);
    if (empty($limit['allowed'])) {
        $retryAfter = isset($limit['retry_after']) ? max(1, (int) $limit['retry_after']) : 60;
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'retry_after' => $retryAfter,
                'message' => 'Too many API keys generated recently. Please wait before creating another.'
            ], 429);
    }

    $rawBody = $request->getParsedBody();
    $post = is_array($rawBody) ? $rawBody : [];
    $name = (isset($post['name']) && is_scalar($post['name'])) ? (string) $post['name'] : '';
    $expiresAt = (isset($post['expires_at']) && is_scalar($post['expires_at']) && trim((string) $post['expires_at']) !== '')
        ? trim((string) $post['expires_at'])
        : null;
    $expiresInDays = null;
    if (isset($post['expires_in_days']) && $post['expires_in_days'] !== '' && $post['expires_in_days'] !== null) {
        if (!is_numeric($post['expires_in_days'])) {
            return $response->withJson([
                'success' => false,
                'message' => 'expires_in_days must be a positive integer.'
            ], 400);
        }
        $expiresInDays = (int) $post['expires_in_days'];
    }

    try {
        $service = new ApiKeyService($this->get('Medoo\Medoo'), $this->get('Noodlehaus\Config'));
        $created = $service->createKey($ctx['uid'], $name, $expiresAt, $expiresInDays);

        try {
            $this->get('PANDORA\System\UserActivityLogger')->log(
                $ctx['uid'],
                'api-backend',
                'SUCCESS',
                sprintf('Created API key "%s" (%s)', $created['name'], $created['masked_key']),
                'API Security',
                null,
                'user.api_key.created'
            );
        } catch (\Throwable $ignored) {
        }

        return $response->withJson([
            'success' => true,
            'key' => $created,
            'message' => 'API key created successfully.'
        ], 201);
    } catch (\InvalidArgumentException $e) {
        return $response->withJson([
            'success' => false,
            'message' => $e->getMessage()
        ], 400);
    } catch (\OverflowException $e) {
        return $response->withJson([
            'success' => false,
            'code' => 'quota_exceeded',
            'message' => $e->getMessage()
        ], 409);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error('POST /backend/user/api-keys/create failed: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Failed to create API key.'
        ], 500);
    }
});

/**
 * Reveal (decrypt) one personal API key strictly owned by the authenticated session user.
 */
$app->get('/backend/user/api-keys/{id:[0-9]+}/reveal', function (Request $request, Response $response, array $args) use ($pandoraRequireSessionAuth) {
    $ctx = $pandoraRequireSessionAuth($request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }

    $keyId = (int) ($args['id'] ?? 0);
    if ($keyId <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Invalid API key ID.'], 400);
    }

    $security = new AuthSecurityService($this->get('Medoo\Medoo'));
    $limit = $security->consumeAccountRateLimit('api_key_reveal', 'uid:' . $ctx['uid'], 30, 600);
    if (empty($limit['allowed'])) {
        return $response
            ->withHeader('Retry-After', (string) max(1, (int) ($limit['retry_after'] ?? 60)))
            ->withJson(['success' => false, 'code' => 'rate_limited', 'message' => 'Too many API key reveal requests. Please wait and try again.'], 429);
    }

    try {
        $service = new ApiKeyService($this->get('Medoo\Medoo'), $this->get('Noodlehaus\Config'));
        $revealed = $service->revealKeyForUser($ctx['uid'], $keyId);
        if ($revealed === null) {
            return $response->withJson(['success' => false, 'message' => 'API key not found.'], 404);
        }

        try {
            $this->get('PANDORA\System\UserActivityLogger')->log(
                $ctx['uid'],
                'api-backend',
                'INFO',
                sprintf('Revealed/copied API key "%s" (%s)', $revealed['name'], $revealed['masked_key']),
                'API Security',
                null,
                'user.api_key.revealed'
            );
        } catch (\Throwable $ignored) {
        }

        return $response->withJson([
            'success' => true,
            'key' => $revealed,
        ], 200);
    } catch (\RuntimeException $e) {
        return $response->withJson([
            'success' => false,
            'message' => $e->getMessage()
        ], 500);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error('GET /backend/user/api-keys/{id}/reveal failed: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Failed to reveal API key.'
        ], 500);
    }
});

/**
 * Permanently delete (revoke) an owned personal API key via POST body { id }.
 */
$app->post('/backend/user/api-keys/delete', function (Request $request, Response $response, array $args) use ($pandoraRequireSessionAuth) {
    $ctx = $pandoraRequireSessionAuth($request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }

    $rawBody = $request->getParsedBody();
    $post = is_array($rawBody) ? $rawBody : [];
    $keyId = isset($post['id']) && is_numeric($post['id']) ? (int) $post['id'] : 0;
    if ($keyId <= 0) {
        return $response->withJson(['success' => false, 'message' => 'A valid API key id is required.'], 400);
    }

    try {
        $service = new ApiKeyService($this->get('Medoo\Medoo'), $this->get('Noodlehaus\Config'));
        $deleted = $service->deleteKeyForUser($ctx['uid'], $keyId);
        if ($deleted === null) {
            return $response->withJson(['success' => false, 'message' => 'API key not found.'], 404);
        }

        try {
            $this->get('PANDORA\System\UserActivityLogger')->log(
                $ctx['uid'],
                'api-backend',
                'WARNING',
                sprintf('Deleted API key "%s" (%s)', $deleted['name'], $deleted['masked_key']),
                'API Security',
                null,
                'user.api_key.deleted'
            );
        } catch (\Throwable $ignored) {
        }

        return $response->withJson([
            'success' => true,
            'deleted_id' => $deleted['id'],
            'message' => 'API key deleted and revoked immediately.'
        ], 200);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error('POST /backend/user/api-keys/delete failed: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Failed to delete API key.'
        ], 500);
    }
});

/**
 * RESTful DELETE alias for permanently removing (revoking) an owned personal API key.
 */
$app->delete('/backend/user/api-keys/{id:[0-9]+}', function (Request $request, Response $response, array $args) use ($pandoraRequireSessionAuth) {
    $ctx = $pandoraRequireSessionAuth($request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }

    $keyId = (int) ($args['id'] ?? 0);
    if ($keyId <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Invalid API key ID.'], 400);
    }

    $security = new AuthSecurityService($this->get('Medoo\Medoo'));
    $limit = $security->consumeAccountRateLimit('api_key_delete', 'uid:' . $ctx['uid'], 30, 600);
    if (empty($limit['allowed'])) {
        return $response
            ->withHeader('Retry-After', (string) max(1, (int) ($limit['retry_after'] ?? 60)))
            ->withJson(['success' => false, 'code' => 'rate_limited', 'message' => 'Too many API key delete requests. Please wait and try again.'], 429);
    }

    try {
        $service = new ApiKeyService($this->get('Medoo\Medoo'), $this->get('Noodlehaus\Config'));
        $deleted = $service->deleteKeyForUser($ctx['uid'], $keyId);
        if ($deleted === null) {
            return $response->withJson(['success' => false, 'message' => 'API key not found.'], 404);
        }

        try {
            $this->get('PANDORA\System\UserActivityLogger')->log(
                $ctx['uid'],
                'api-backend',
                'WARNING',
                sprintf('Deleted API key "%s" (%s)', $deleted['name'], $deleted['masked_key']),
                'API Security',
                null,
                'user.api_key.deleted'
            );
        } catch (\Throwable $ignored) {
        }

        return $response->withJson([
            'success' => true,
            'deleted_id' => $deleted['id'],
            'message' => 'API key deleted and revoked immediately.'
        ], 200);
    } catch (\Throwable $e) {
        $this->get('Monolog\Logger')->error('DELETE /backend/user/api-keys/{id} failed: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Failed to delete API key.'
        ], 500);
    }
});

/**
 * Return the live, role-filtered OpenAPI 3.0.3 JSON specification for PANDORA's
 * PHP Backend, R Plots, and R Analysis services. Admin-only operations are stripped
 * unless the authenticated caller is a Global Administrator.
 */
$app->get('/backend/api/openapi.json', function (Request $request, Response $response, array $args) {
    $userAttr = $request->getAttribute('user');
    $uid = is_array($userAttr) ? (int) ($userAttr['user_id'] ?? 0) : 0;
    if ($uid <= 0) {
        return $response->withJson(['success' => false, 'message' => 'Authentication required.'], 401);
    }

    /** @var \PANDORA\System\AdminService $AdminService */
    $AdminService = $this->get('PANDORA\System\AdminService');
    $isGlobalAdmin = $AdminService->isGlobalAdmin($uid);

    $builder = new OpenApiBuilder($this->get('Noodlehaus\Config'), $this->get('router'));
    $spec = $builder->build($isGlobalAdmin);

    $json = json_encode($spec, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    $res = $response
        ->withHeader('Content-Type', 'application/json; charset=utf-8')
        ->withHeader('Vary', 'Authorization, X-API-Key, X-TOKEN')
        ->withHeader('Cache-Control', 'private, no-store, no-cache, must-revalidate')
        ->withHeader('Pragma', 'no-cache');

    if ((string) $request->getQueryParam('download', '0') === '1') {
        $res = $res->withHeader('Content-Disposition', 'attachment; filename="pandora-openapi.json"');
    }

    $res->getBody()->write((string) $json);
    return $res->withStatus(200);
});
