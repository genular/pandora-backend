<?php

use PANDORA\System\AdminService;
use Slim\Http\Request;
use Slim\Http\Response;

/**
 * Resolves and enforces Global Administrator (account_type === 1) authorization on every /backend/admin/* request.
 *
 * @return array{ok: bool, uid: int, session_id: string, ip: string, admin: AdminService, response?: Response}
 */
$pandoraResolveAdminContext = function ($container, Request $request, Response $response): array {
    $attr = $request->getAttribute('user');
    $uid = is_array($attr) ? (int) ($attr['user_id'] ?? 0) : 0;
    $sessionId = is_array($attr) ? (string) ($attr['session_id'] ?? '') : '';

    /** @var AdminService $admin */
    $admin = $container->get('PANDORA\System\AdminService');
    if ($uid <= 0) {
        return [
            'ok' => false,
            'uid' => 0,
            'session_id' => '',
            'ip' => '',
            'admin' => $admin,
            'response' => $response->withJson([
                'success' => false,
                'message' => 'Authentication required.',
            ], 401),
        ];
    }

    if (!$admin->isGlobalAdmin($uid, false)) {
        return [
            'ok' => false,
            'uid' => $uid,
            'session_id' => $sessionId,
            'ip' => '',
            'admin' => $admin,
            'response' => $response->withJson([
                'success' => false,
                'message' => 'Global Administrator privileges are required to access Administration Center.',
            ], 403),
        ];
    }

    $ip = '127.0.0.1';
    if (!empty($_SERVER['HTTP_CF_CONNECTING_IP'])) {
        $ip = trim(explode(',', (string) $_SERVER['HTTP_CF_CONNECTING_IP'])[0]);
    } elseif (!empty($_SERVER['HTTP_X_FORWARDED_FOR'])) {
        $ip = trim(explode(',', (string) $_SERVER['HTTP_X_FORWARDED_FOR'])[0]);
    } elseif (!empty($_SERVER['REMOTE_ADDR'])) {
        $ip = trim((string) $_SERVER['REMOTE_ADDR']);
    }

    return [
        'ok' => true,
        'uid' => $uid,
        'session_id' => $sessionId,
        'ip' => $ip,
        'admin' => $admin,
    ];
};

/**
 * Decodes either JSON POST body, form body, or base64 submitData payload seamlessly.
 */
$pandoraParseAdminPayload = function (Request $request): array {
    $parsed = $request->getParsedBody();
    if (is_array($parsed)) {
        if (isset($parsed['submitData']) && is_string($parsed['submitData'])) {
            $decoded = json_decode((string) base64_decode(urldecode($parsed['submitData'])), true);
            if (is_array($decoded)) {
                return $decoded;
            }
        }
        return $parsed;
    }
    $rawBody = (string) $request->getBody();
    if ($rawBody !== '') {
        $decoded = json_decode($rawBody, true);
        if (is_array($decoded)) {
            return $decoded;
        }
    }
    return [];
};

$pandoraHandleAdminCall = function (
    $container,
    Request $request,
    Response $response,
    callable $callback
) use ($pandoraResolveAdminContext) {
    $ctx = $pandoraResolveAdminContext($container, $request, $response);
    if (!$ctx['ok']) {
        return $ctx['response'];
    }
    try {
        $data = $callback($ctx['admin'], $ctx['uid'], $ctx['session_id'], $ctx['ip']);
        return $response->withJson([
            'success' => true,
            'data' => $data,
        ]);
    } catch (\InvalidArgumentException $e) {
        return $response->withJson([
            'success' => false,
            'message' => $e->getMessage(),
        ], 400);
    } catch (\DomainException $e) {
        return $response->withJson([
            'success' => false,
            'message' => $e->getMessage(),
        ], 409);
    } catch (\RuntimeException $e) {
        return $response->withJson([
            'success' => false,
            'message' => $e->getMessage(),
        ], 404);
    } catch (\Throwable $e) {
        $container->get('Monolog\Logger')->error('Admin API error: ' . $e->getMessage());
        return $response->withJson([
            'success' => false,
            'message' => 'Administration request failed: ' . $e->getMessage(),
        ], 500);
    }
};

// 1. Platform Overview & Health
$app->get('/backend/admin/overview', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) {
        return $admin->getOverview();
    });
});

$app->get('/backend/admin/system/health', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) {
        return $admin->getSystemHealth();
    });
});

$app->get('/backend/admin/audit-logs', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($request) {
        $page = (int) $request->getQueryParam('page', 1);
        $limit = (int) $request->getQueryParam('limit', 50);
        $search = (string) $request->getQueryParam('search', '');
        $action = (string) $request->getQueryParam('action', '');
        return $admin->readAuditLogs($page, $limit, $search, $action);
    });
});

// 2. Users, Roles, Sessions & Invites
$app->get('/backend/admin/users', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId) use ($request) {
        return $admin->listUsers($request->getQueryParams() ?: [], $sessId);
    });
});

$app->get('/backend/admin/users/{uid:[0-9]+}', function (Request $request, Response $response, array $args) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId) use ($args) {
        return $admin->getUserDossier((int) $args['uid'], $sessId);
    });
});

$app->post('/backend/admin/users/create', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        return $admin->createUser($uid, $pandoraParseAdminPayload($request), $ip);
    });
});

$app->post('/backend/admin/users/update', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $targetUid = isset($payload['uid']) ? (int) $payload['uid'] : 0;
        return $admin->updateUser($uid, $targetUid, $payload, $sessId, $ip);
    });
});

$app->post('/backend/admin/users/reset-password', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $targetUid = isset($payload['uid']) ? (int) $payload['uid'] : 0;
        $newPassword = isset($payload['password']) ? (string) $payload['password'] : null;
        $revoke = !empty($payload['revoke_sessions']);
        return $admin->adminResetPassword($uid, $targetUid, $newPassword, $revoke, $sessId, $ip);
    });
});

$app->post('/backend/admin/users/delete', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $targetUid = isset($payload['uid']) ? (int) $payload['uid'] : 0;
        return $admin->deleteUser($uid, $targetUid, $ip);
    });
});

$app->post('/backend/admin/sessions/revoke', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $sessionRowId = isset($payload['session_id']) ? (int) $payload['session_id'] : null;
        $targetUid = isset($payload['uid']) ? (int) $payload['uid'] : null;
        return $admin->revokeSessions($uid, $sessionRowId, $targetUid, $sessId, $ip);
    });
});

$app->get('/backend/admin/invites', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) {
        return $admin->listInvitesAndSettings();
    });
});

$app->post('/backend/admin/invites/create', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        return $admin->createInviteCode($uid, $pandoraParseAdminPayload($request), $ip);
    });
});

$app->post('/backend/admin/invites/update', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        return $admin->updateInviteOrSettings($uid, $pandoraParseAdminPayload($request), $ip);
    });
});

// 3. Global SIMON Queues & Scientific Task Inspection
$app->get('/backend/admin/queues', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($request) {
        return $admin->listQueues($request->getQueryParams() ?: []);
    });
});

$app->get('/backend/admin/queues/{queueID:[0-9]+}/inspect', function (Request $request, Response $response, array $args) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($args) {
        return $admin->inspectQueue((int) $args['queueID']);
    });
});

$app->post('/backend/admin/queues/action', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $queueId = isset($payload['queue_id']) ? (int) $payload['queue_id'] : 0;
        $action = isset($payload['action']) ? trim((string) $payload['action']) : '';
        return $admin->queueAction($uid, $queueId, $action, $ip);
    });
});

// 4. Global Storage, Files, Read-Only CSV Preview & Orphan Cleanup
$app->get('/backend/admin/files', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($request) {
        return $admin->listFiles($request->getQueryParams() ?: []);
    });
});

$app->get('/backend/admin/files/{fileID:[0-9]+}/preview', function (Request $request, Response $response, array $args) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($request, $args) {
        $rows = (int) $request->getQueryParam('rows', 25);
        return $admin->previewFile((int) $args['fileID'], $rows);
    });
});

$app->post('/backend/admin/files/delete', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        if (!empty($payload['cleanup_orphans'])) {
            return $admin->cleanupOrphans($uid, $ip);
        }
        $fileIds = isset($payload['file_ids']) && is_array($payload['file_ids'])
            ? $payload['file_ids']
            : (!empty($payload['file_id']) ? [$payload['file_id']] : []);
        $force = !empty($payload['force']);
        return $admin->deleteFiles($uid, $fileIds, $force, $ip);
    });
});

// 5. ML Packages & Public Datasets Catalog Governance
$app->get('/backend/admin/packages', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) use ($request) {
        return $admin->listPackages($request->getQueryParams() ?: []);
    });
});

$app->post('/backend/admin/packages/update', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        return $admin->updatePackages($uid, $pandoraParseAdminPayload($request), $ip);
    });
});

$app->get('/backend/admin/public-datasets', function (Request $request, Response $response) use ($pandoraHandleAdminCall) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin) {
        return $admin->listPublicDatasets();
    });
});

$app->post('/backend/admin/public-datasets/save', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        return $admin->savePublicDataset($uid, $pandoraParseAdminPayload($request), $ip);
    });
});

$app->post('/backend/admin/public-datasets/sync-defaults', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $refresh = !isset($payload['refresh_metadata']) || !empty($payload['refresh_metadata']);
        return $admin->syncDefaultPublicDatasets($uid, $refresh, $ip);
    });
});

$app->post('/backend/admin/public-datasets/delete', function (Request $request, Response $response) use ($pandoraHandleAdminCall, $pandoraParseAdminPayload) {
    return $pandoraHandleAdminCall($this, $request, $response, function (AdminService $admin, int $uid, string $sessId, string $ip) use ($request, $pandoraParseAdminPayload) {
        $payload = $pandoraParseAdminPayload($request);
        $datasetId = isset($payload['id']) ? (int) $payload['id'] : 0;
        return $admin->deletePublicDataset($uid, $datasetId, $ip);
    });
});
