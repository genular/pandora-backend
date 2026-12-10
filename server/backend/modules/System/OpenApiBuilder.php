<?php

namespace PANDORA\System;

use Noodlehaus\Config;
use PANDORA\Users\ApiKeyService;

/**
 * Generates a role-filtered OpenAPI 3.0.3 JSON specification by combining live
 * Slim 3 route introspection with mounted Plumber handles parsed from
 * server/analysis/index.R and server/plots/index.R, enriched with curated
 * summaries, schemas, auth requirements, and Base64 payload examples.
 */
class OpenApiBuilder
{
    /** @var Config */
    private $config;

    /** @var object Slim router exposing getRoutes() */
    private $router;

    /** @var string Repository root (parent of server/) */
    private $repoRoot;

    public function __construct(Config $config, $router, ?string $repoRoot = null)
    {
        $this->config = $config;
        $this->router = $router;
        $this->repoRoot = $repoRoot !== null ? rtrim($repoRoot, '/') : (realpath(__DIR__ . '/../../../..') ?: dirname(__DIR__, 4));
    }

    /**
     * Build the full (admin) or filtered (standard user) OpenAPI 3.0.3 document.
     */
    public function build(bool $isGlobalAdmin): array
    {
        $backendUrl = rtrim((string) $this->config->get('default.backend.server.url', ''), '/');
        $plotsUrl = rtrim((string) $this->config->get('default.plots.server.url', ''), '/');
        $analysisUrl = rtrim((string) $this->config->get('default.analysis.server.url', ''), '/');
        $frontendUrl = rtrim((string) $this->config->get('default.frontend.server.url', ''), '/');

        $catalog = $this->getCatalog();
        $discovered = array_merge(
            $this->discoverSlimRoutes(),
            $this->discoverPlumberRoutes('plots', $this->repoRoot . '/server/plots/index.R'),
            $this->discoverPlumberRoutes('analysis', $this->repoRoot . '/server/analysis/index.R')
        );

        $paths = [];
        $usedTags = [];
        $counts = ['backend' => 0, 'plots' => 0, 'analysis' => 0, 'total' => 0];
        $usedOpIds = [];

        foreach ($discovered as $entry) {
            $service = $entry['service'];
            $method = strtolower($entry['method']);
            $path = $entry['path'];
            $pathParams = $entry['pathParams'];

            if ($method === 'options') {
                continue;
            }
            // OpenAPI paths map requires unique keys; R services also answer GET / with basic health pings.
            if ($path === '/' && $service !== 'backend') {
                continue;
            }

            $lookupKey = strtoupper($method) . ' ' . $path;
            $meta = $catalog[$lookupKey] ?? [];

            $isAdminOnly = array_key_exists('adminOnly', $meta)
                ? (bool) $meta['adminOnly']
                : $this->inferAdminOnly($path);
            $isInternalSecret = !empty($meta['internalSecret']);

            if (!$isGlobalAdmin && ($isAdminOnly || $isInternalSecret)) {
                continue;
            }

            $isPublic = !empty($meta['public']);
            $isSessionOnly = !empty($meta['sessionOnly']);
            $tag = $meta['tag'] ?? $this->inferTag($service, $path, $isAdminOnly);

            $description = $meta['description'] ?? ($entry['rLabel'] !== '' ? $entry['rLabel'] . '.' : ('Execute ' . strtoupper($method) . ' ' . $path . '.'));
            if (!$isGlobalAdmin && isset($meta['userDescription'])) {
                $description = $meta['userDescription'];
            }

            $parameters = [];
            $curatedParamsByKey = [];
            foreach (($meta['parameters'] ?? []) as $cp) {
                $pKey = ($cp['in'] ?? 'query') . ':' . ($cp['name'] ?? '');
                $curatedParamsByKey[$pKey] = $cp;
            }

            foreach ($pathParams as $pp) {
                $pKey = 'path:' . $pp['name'];
                if (isset($curatedParamsByKey[$pKey])) {
                    $paramObj = $curatedParamsByKey[$pKey];
                    $paramObj['in'] = 'path';
                    $paramObj['required'] = true;
                    $parameters[] = $paramObj;
                    unset($curatedParamsByKey[$pKey]);
                } else {
                    $schema = ['type' => $pp['type']];
                    if ($pp['pattern'] !== null) {
                        $schema['pattern'] = $pp['pattern'];
                    }
                    $parameters[] = [
                        'name' => $pp['name'],
                        'in' => 'path',
                        'required' => true,
                        'description' => $this->describeDefaultPathParam($pp['name']),
                        'schema' => $schema,
                    ];
                }
            }

            foreach ($curatedParamsByKey as $cp) {
                if (!$isGlobalAdmin && !empty($cp['adminOnly'])) {
                    continue;
                }
                if (!$isGlobalAdmin && isset($cp['userSchema'])) {
                    $cp['schema'] = $cp['userSchema'];
                }
                if (!$isGlobalAdmin && isset($cp['userDescription'])) {
                    $cp['description'] = $cp['userDescription'];
                }
                unset($cp['adminOnly'], $cp['userSchema'], $cp['userDescription']);
                $parameters[] = $cp;
            }

            $opIdBase = $meta['operationId'] ?? $this->buildOperationId($service, $method, $path);
            $opId = $opIdBase;
            $suffix = 2;
            while (isset($usedOpIds[$opId])) {
                $opId = $opIdBase . $suffix;
                $suffix++;
            }
            $usedOpIds[$opId] = true;

            $operation = [
                'tags' => [$tag],
                'summary' => $meta['summary'] ?? ($entry['rLabel'] !== '' ? $entry['rLabel'] : $this->humanizePath($method, $path)),
                'description' => $description,
                'operationId' => $opId,
                'x-service' => $service,
                'x-admin-only' => $isAdminOnly,
            ];

            if ($isInternalSecret) {
                $operation['x-internal-secret'] = true;
            }
            if ($isSessionOnly) {
                $operation['x-session-only'] = true;
                $operation['security'] = [
                    ['LegacyTokenHeader' => []],
                    ['BearerAuth' => []],
                ];
            } elseif ($isPublic) {
                $operation['x-public'] = true;
                $operation['security'] = [];
            }

            if ($service === 'plots' && $plotsUrl !== '') {
                $operation['servers'] = [['url' => $plotsUrl, 'description' => 'PANDORA R Plots Plumber Service']];
            } elseif ($service === 'analysis' && $analysisUrl !== '') {
                $operation['servers'] = [['url' => $analysisUrl, 'description' => 'PANDORA R Analysis Plumber Service']];
            }

            if (!empty($meta['base64Fields'])) {
                $operation['x-base64-fields'] = $meta['base64Fields'];
            }

            if (count($parameters) > 0) {
                $operation['parameters'] = $parameters;
            }

            if (isset($meta['requestBody'])) {
                $operation['requestBody'] = $meta['requestBody'];
            } elseif (in_array($method, ['post', 'put', 'patch'], true)) {
                $operation['requestBody'] = $this->defaultRequestBody($service);
            }

            $operation['responses'] = $meta['responses'] ?? $this->defaultResponses($isPublic, $isAdminOnly, $isSessionOnly, !empty($meta['binary']));

            if (!isset($paths[$path])) {
                $paths[$path] = [];
            }
            $paths[$path][$method] = $operation;
            $usedTags[$tag] = true;
            $counts[$service]++;
            $counts['total']++;
        }

        // Keep paths sorted predictably within OpenAPI JSON
        ksort($paths);

        $tagDefinitions = [];
        foreach ($this->getTagOrder() as $tDef) {
            if (isset($usedTags[$tDef['name']])) {
                $tagDefinitions[] = $tDef;
                unset($usedTags[$tDef['name']]);
            }
        }
        foreach (array_keys($usedTags) as $extraTag) {
            $tagDefinitions[] = ['name' => $extraTag, 'description' => $extraTag . ' endpoints.'];
        }

        $servers = [];
        if ($backendUrl !== '') {
            $servers[] = ['url' => $backendUrl, 'description' => 'PANDORA PHP Backend API (primary)'];
        }
        if ($plotsUrl !== '') {
            $servers[] = ['url' => $plotsUrl, 'description' => 'PANDORA R Plots Plumber API (GET / also serves health metadata)'];
        }
        if ($analysisUrl !== '') {
            $servers[] = ['url' => $analysisUrl, 'description' => 'PANDORA R Analysis Plumber API (GET / also serves health metadata)'];
        }

        $roleNote = $isGlobalAdmin
            ? 'You are viewing the **Global Administrator** specification, which includes all platform administration endpoints marked `x-admin-only: true`.'
            : 'You are viewing the **Standard User** specification scoped to your own account. Administrator-only endpoints are omitted and return `HTTP 403` for non-admin accounts.';

        return [
            'openapi' => '3.0.3',
            'info' => [
                'title' => 'PANDORA Platform API',
                'version' => '2.1.0',
                'description' => implode("\n\n", [
                    'REST API specification for the PANDORA biomedical machine learning, unsupervised data discovery, and survival analytics platform covering the **PHP Backend**, **R Plots** Plumber pool, and **R Analysis** Plumber pool.',
                    $roleNote,
                    '### Authentication',
                    'Send your personal API key (`' . ApiKeyService::KEY_PREFIX . '<48-hex>`) in any of these HTTP headers across all three services: `Authorization: Bearer <key>`, `X-API-Key: <key>`, or `X-TOKEN: <key>`. Do **not** pass API keys in URL query parameters or cookies (rejected with `401`). Key management routes (`/backend/user/api-keys*`) require an interactive browser session and reject API keys with `403`.',
                    '### Base64-Encoded JSON Parameters',
                    'Several legacy endpoints accept `submitData` or `selectedFiles` formatted as URL-encoded Base64 JSON (e.g., `encodeURIComponent(btoa(JSON.stringify(payload)))` in JavaScript or `urllib.parse.quote(base64.b64encode(json.dumps(payload).encode()).decode())` in Python). Fields marked with `x-base64-fields` include raw JSON examples.',
                ]),
                'contact' => [
                    'name' => 'aTomic Lab — PANDORA',
                    'url' => $frontendUrl !== '' ? $frontendUrl : 'https://github.com/genular/pandora',
                ],
            ],
            'servers' => $servers,
            'security' => [
                ['BearerAuth' => []],
                ['ApiKeyHeader' => []],
                ['LegacyTokenHeader' => []],
            ],
            'tags' => $tagDefinitions,
            'paths' => $paths,
            'components' => [
                'securitySchemes' => [
                    'BearerAuth' => [
                        'type' => 'http',
                        'scheme' => 'bearer',
                        'bearerFormat' => 'pdr_live_<48-hex>',
                        'description' => 'Personal API key (or 64-char browser session token) passed as `Authorization: Bearer <token>`.',
                    ],
                    'ApiKeyHeader' => [
                        'type' => 'apiKey',
                        'in' => 'header',
                        'name' => 'X-API-Key',
                        'description' => 'Personal API key passed directly via the `X-API-Key` header.',
                    ],
                    'LegacyTokenHeader' => [
                        'type' => 'apiKey',
                        'in' => 'header',
                        'name' => 'X-TOKEN',
                        'description' => 'Compatible header accepting either a personal API key (`pdr_live_...`) or a 64-character hex browser session token.',
                    ],
                ],
                'schemas' => [
                    'ApiResponse' => [
                        'type' => 'object',
                        'properties' => [
                            'success' => ['type' => 'boolean'],
                            'message' => ['description' => 'Payload data or status message.'],
                        ],
                    ],
                    'AuthError' => [
                        'type' => 'object',
                        'properties' => [
                            'error' => [
                                'type' => 'object',
                                'properties' => [
                                    'message' => ['type' => 'string', 'example' => 'Invalid Authentication'],
                                    'status' => ['type' => 'integer', 'example' => 401],
                                    'error' => ['type' => 'boolean', 'example' => true],
                                ],
                            ],
                        ],
                    ],
                    'ApiKeyMetadata' => [
                        'type' => 'object',
                        'properties' => [
                            'id' => ['type' => 'integer', 'example' => 12],
                            'name' => ['type' => 'string', 'example' => 'Lab Python pipeline'],
                            'key_prefix' => ['type' => 'string', 'example' => 'pdr_live_a1b2'],
                            'key_last4' => ['type' => 'string', 'example' => '9f0e'],
                            'masked_key' => ['type' => 'string', 'example' => 'pdr_live_a1b2••••••••9f0e'],
                            'created_at' => ['type' => 'string', 'example' => '2026-12-09 09:15:00'],
                            'last_used_at' => ['type' => 'string', 'nullable' => true],
                            'last_used_ip' => ['type' => 'string', 'nullable' => true],
                            'expires_at' => ['type' => 'string', 'nullable' => true],
                            'is_expired' => ['type' => 'boolean', 'example' => false],
                            'status' => ['type' => 'string', 'enum' => ['active', 'expired']],
                        ],
                    ],
                    'ApiKeySecret' => [
                        'allOf' => [
                            ['$ref' => '#/components/schemas/ApiKeyMetadata'],
                            [
                                'type' => 'object',
                                'properties' => [
                                    'api_key' => ['type' => 'string', 'example' => 'pdr_live_0123456789abcdef0123456789abcdef0123456789abcdef'],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
            'x-pandora' => [
                'role' => $isGlobalAdmin ? 'admin' : 'user',
                'isAdmin' => $isGlobalAdmin,
                'keyPrefix' => ApiKeyService::KEY_PREFIX,
                'maxKeysPerUser' => ApiKeyService::MAX_KEYS_PER_USER,
                'endpointCounts' => $counts,
                'generatedAt' => gmdate('Y-m-d\TH:i:s\Z'),
            ],
        ];
    }

    /**
     * Collect live Slim 3 routes from the router instance.
     */
    private function discoverSlimRoutes(): array
    {
        $out = [];
        if (!is_object($this->router) || !method_exists($this->router, 'getRoutes')) {
            return $out;
        }

        foreach ($this->router->getRoutes() as $route) {
            $rawPattern = (string) $route->getPattern();
            list($normalizedPath, $pathParams) = $this->normalizeSlimPattern($rawPattern);
            foreach ($route->getMethods() as $method) {
                $upper = strtoupper((string) $method);
                if ($upper === 'OPTIONS') {
                    continue;
                }
                $out[] = [
                    'service' => 'backend',
                    'method' => $upper,
                    'path' => $normalizedPath,
                    'pathParams' => $pathParams,
                    'rLabel' => '',
                ];
            }
        }
        return $out;
    }

    /**
     * Parse mounted router$handle("METHOD", "/path", ...) registrations from a Plumber entrypoint.
     */
    private function discoverPlumberRoutes(string $service, string $indexPath): array
    {
        $out = [];
        if (!is_file($indexPath) || !is_readable($indexPath)) {
            return $out;
        }
        $src = (string) file_get_contents($indexPath);
        if ($src === '') {
            return $out;
        }

        $pattern = '/router\$handle\s*\(\s*["\'](GET|POST|PUT|DELETE|PATCH)["\']\s*,\s*["\']([^"\']+)["\']/i';
        if (!preg_match_all($pattern, $src, $matches, PREG_SET_ORDER | PREG_OFFSET_CAPTURE)) {
            return $out;
        }

        $total = count($matches);
        for ($idx = 0; $idx < $total; $idx++) {
            $m = $matches[$idx];
            $method = strtoupper($m[1][0]);
            $rawPath = trim($m[2][0]);
            $startPos = (int) $m[0][1] + strlen($m[0][0]);
            $endPos = ($idx + 1 < $total) ? (int) $matches[$idx + 1][0][1] : strlen($src);
            $tail = substr($src, $startPos, max(0, min(600, $endPos - $startPos)));
            $rLabel = '';
            if (preg_match('/pandora_with_logged_endpoint\s*\(\s*["\'][^"\']+["\']\s*,\s*["\']([^"\']+)["\']/', $tail, $lm)) {
                $rLabel = trim($lm[1]);
            }

            $pathParams = [];
            $normalizedPath = preg_replace_callback('/<([a-zA-Z0-9_]+)(?::([^>]+))?>/', function ($pm) use (&$pathParams) {
                $type = 'string';
                if (isset($pm[2]) && in_array(strtolower($pm[2]), ['int', 'integer'], true)) {
                    $type = 'integer';
                }
                $pathParams[] = ['name' => $pm[1], 'type' => $type, 'pattern' => null];
                return '{' . $pm[1] . '}';
            }, $rawPath);

            $out[] = [
                'service' => $service,
                'method' => $method,
                'path' => (string) $normalizedPath,
                'pathParams' => $pathParams,
                'rLabel' => $rLabel,
            ];
        }

        return $out;
    }

    /**
     * Convert Slim placeholders ({id:[0-9]+}, {submitData:.*}) into OpenAPI 3.0.3 templates.
     *
     * @return array{0: string, 1: array<int, array{name: string, type: string, pattern: ?string}>}
     */
    private function normalizeSlimPattern(string $pattern): array
    {
        $params = [];
        $normalized = preg_replace_callback('/\{([a-zA-Z0-9_]+)(?::([^}]+))?\}/', function ($m) use (&$params) {
            $name = $m[1];
            $regex = isset($m[2]) ? trim($m[2]) : null;
            $type = 'string';
            $oaPattern = null;
            if ($regex === '[0-9]+' || $regex === '\d+') {
                $type = 'integer';
            } elseif ($regex !== null && $regex !== '' && $regex !== '.*' && $regex !== '.+') {
                $oaPattern = $regex;
            }
            $params[] = ['name' => $name, 'type' => $type, 'pattern' => $oaPattern];
            return '{' . $name . '}';
        }, $pattern);

        return ['/' . ltrim((string) $normalized, '/'), $params];
    }

    private function inferAdminOnly(string $path): bool
    {
        return (
            strpos($path, '/backend/admin/') === 0 ||
            $path === '/backend/admin' ||
            $path === '/backend/system/update' ||
            $path === '/backend/system/check-updates' ||
            strpos($path, '/backend/system/pandora/generate-log-file') === 0
        );
    }

    private function inferTag(string $service, string $path, bool $isAdminOnly): string
    {
        if ($isAdminOnly || strpos($path, '/backend/admin/') === 0) {
            return 'Administration';
        }
        if ($service === 'analysis') {
            return 'Statistical Analysis (R)';
        }
        if ($service === 'plots') {
            if (strpos($path, '/plots/editing/') === 0) {
                return 'Discovery Plots (R)';
            }
            return 'Exploration Plots (R)';
        }
        if (strpos($path, '/backend/user/api-keys') === 0) {
            return 'API Keys';
        }
        if (strpos($path, '/backend/api/') === 0) {
            return 'OpenAPI';
        }
        if (strpos($path, '/backend/user/') === 0) {
            return 'Authentication & Account';
        }
        if (strpos($path, '/backend/dashboard/') === 0) {
            return 'Dashboard';
        }
        if (strpos($path, '/backend/system/filesystem/inspect-file') === 0 || strpos($path, '/backend/system/filesystem/clean-file') === 0) {
            return 'CSV Intake Doctor';
        }
        if (strpos($path, '/backend/system/filesystem/') === 0) {
            return 'Workspace & Filesystem';
        }
        if (strpos($path, '/backend/dataset/') === 0) {
            return 'Public Benchmark Datasets';
        }
        if (strpos($path, '/backend/system/pandora/') === 0) {
            return 'SIMON Predictive ML';
        }
        if (strpos($path, '/backend/queue/') === 0 || strpos($path, '/backend/models/') === 0) {
            return 'Queues & Models';
        }
        return 'System & Activity Logs';
    }

    private function buildOperationId(string $service, string $method, string $path): string
    {
        $clean = preg_replace('/\{([^}]+)\}/', 'by_$1', $path);
        $parts = preg_split('/[^a-zA-Z0-9]+/', (string) $clean, -1, PREG_SPLIT_NO_EMPTY);
        $camel = $service . ucfirst(strtolower($method));
        foreach ($parts as $part) {
            $camel .= ucfirst($part);
        }
        return $camel;
    }

    private function humanizePath(string $method, string $path): string
    {
        $clean = trim(preg_replace('/\{[^}]+\}/', '', $path), '/');
        $clean = preg_replace('#^(backend|plots|analysis)/#', '', (string) $clean);
        $clean = str_replace(['/', '-', '_'], ' ', (string) $clean);
        $clean = trim((string) preg_replace('/\s+/', ' ', $clean));
        if ($clean === '') {
            return strtoupper($method) . ' service root';
        }
        return strtoupper($method) . ' ' . $clean;
    }

    private function describeDefaultPathParam(string $name): string
    {
        $map = [
            'submitData' => 'URL-encoded Base64 JSON payload describing operation arguments.',
            'selectedFiles' => 'URL-encoded Base64 JSON payload listing target Workspace file ID(s).',
            'id' => 'Numeric resource identifier.',
            'uid' => 'Numeric user account ID.',
            'queueID' => 'Numeric SIMON dataset_queue ID.',
            'fileID' => 'Numeric Workspace file ID.',
            'datasetID' => 'Numeric public benchmark dataset ID.',
            'hash' => 'Async plot cache/job hash returned by a plots endpoint.',
            'userInput' => 'URL-encoded Base64 column-name search text.',
            'validation_hash' => '32-character email verification token.',
            'secret' => 'Deployment secret from config.yml (default.secret).',
        ];
        return $map[$name] ?? ('Path parameter `' . $name . '`.');
    }

    private function defaultRequestBody(string $service): array
    {
        if ($service === 'plots') {
            return [
                'required' => false,
                'content' => [
                    'application/json' => [
                        'schema' => ['type' => 'object', 'additionalProperties' => true],
                    ],
                ],
            ];
        }
        return [
            'required' => false,
            'content' => [
                'application/json' => [
                    'schema' => ['type' => 'object', 'additionalProperties' => true],
                ],
                'application/x-www-form-urlencoded' => [
                    'schema' => [
                        'type' => 'object',
                        'properties' => [
                            'submitData' => ['type' => 'string', 'description' => 'URL-encoded Base64 JSON payload (when required by the endpoint).'],
                        ],
                    ],
                ],
            ],
        ];
    }

    private function defaultResponses(bool $isPublic, bool $isAdminOnly, bool $isSessionOnly, bool $binary): array
    {
        $responses = [
            '200' => $binary
                ? [
                    'description' => 'Binary file or image response.',
                    'content' => ['application/octet-stream' => ['schema' => ['type' => 'string', 'format' => 'binary']]],
                ]
                : [
                    'description' => 'Request succeeded.',
                    'content' => ['application/json' => ['schema' => ['$ref' => '#/components/schemas/ApiResponse']]],
                ],
        ];

        if (!$isPublic) {
            $responses['401'] = [
                'description' => 'Missing, invalid, expired, or revoked authentication credential, or suspended account.',
                'content' => ['application/json' => ['schema' => ['$ref' => '#/components/schemas/AuthError']]],
            ];
        }
        if ($isAdminOnly) {
            $responses['403'] = [
                'description' => 'Forbidden — Global Administrator privileges (`account_type = 1`) are required.',
            ];
        } elseif ($isSessionOnly) {
            $responses['403'] = [
                'description' => 'Forbidden — requires an interactive browser session (API keys are rejected).',
            ];
        }

        return $responses;
    }

    private function getTagOrder(): array
    {
        return [
            ['name' => 'API Keys', 'description' => 'Generate, inspect (masked), reveal, and revoke personal API keys. Browser session only.'],
            ['name' => 'OpenAPI', 'description' => 'Machine-readable OpenAPI 3.0.3 definition tailored to the caller role.'],
            ['name' => 'Authentication & Account', 'description' => 'Profile retrieval/updates, recovery key rotation, login, registration, and CAPTCHA verification.'],
            ['name' => 'Dashboard', 'description' => 'Summary metrics and workspace counts for the signed-in user.'],
            ['name' => 'Workspace & Filesystem', 'description' => 'List, create folders, upload, preview, inspect headers, download, and delete personal Workspace files.'],
            ['name' => 'CSV Intake Doctor', 'description' => 'Streaming tabular quality inspection and automated cleanup for uploaded CSV files.'],
            ['name' => 'Public Benchmark Datasets', 'description' => 'Browse, preview metadata, download, and import curated open-access immunology & biology datasets.'],
            ['name' => 'SIMON Predictive ML', 'description' => 'List modeling algorithms, verify/suggest headers, run pre-analysis resampling, and manage training queues.'],
            ['name' => 'Queues & Models', 'description' => 'Query training queues, resamples, variable importance tables, and run single-model predictions.'],
            ['name' => 'Exploration Plots (R)', 'description' => 'Supervised ML evaluation plots, ROC/PR curves, DeLong CI, permutation chance tests, consensus biomarkers, cohort inference, and TRIPOD+AI reports (`pandora-plots`).'],
            ['name' => 'Discovery Plots (R)', 'description' => 'Unsupervised data exploration: overview distributions, correlations, clustering heatmaps, PCA, t-SNE, UMAP, and lasso cohort utilities (`pandora-plots`).'],
            ['name' => 'Statistical Analysis (R)', 'description' => 'Additional R analysis workflows including SAM differential expression and CatBoost helpers (`pandora-analysis`).'],
            ['name' => 'System & Activity Logs', 'description' => 'Server load telemetry, per-user live activity logs, registration status, validation, and AI description helper.'],
            ['name' => 'Administration', 'description' => 'Global Administrator endpoints (`account_type = 1`). Hidden from and blocked (`403`) for standard users.'],
        ];
    }

    private function jsonBody(array $properties, array $required = [], ?array $example = null, string $description = ''): array
    {
        $schema = ['type' => 'object', 'properties' => $properties];
        if (!empty($required)) {
            $schema['required'] = $required;
        }
        $media = ['schema' => $schema];
        if ($example !== null) {
            $media['example'] = $example;
        }
        $body = [
            'required' => !empty($required),
            'content' => ['application/json' => $media],
        ];
        if ($description !== '') {
            $body['description'] = $description;
        }
        return $body;
    }

    private function submitDataFormBody(string $description, array $rawExample): array
    {
        return [
            'required' => true,
            'description' => $description,
            'content' => [
                'application/x-www-form-urlencoded' => [
                    'schema' => [
                        'type' => 'object',
                        'required' => ['submitData'],
                        'properties' => [
                            'submitData' => [
                                'type' => 'string',
                                'description' => 'URL-encoded Base64 JSON string encoding the object shown in the helper example.',
                            ],
                        ],
                    ],
                    'example' => [
                        'submitData' => rawurlencode(base64_encode((string) json_encode($rawExample, JSON_UNESCAPED_SLASHES))),
                    ],
                ],
            ],
        ];
    }

    private function qParam(string $name, string $description, string $type = 'string', bool $required = false, array $extra = []): array
    {
        $schema = array_merge(['type' => $type], $extra['schema'] ?? []);
        unset($extra['schema']);
        return array_merge([
            'name' => $name,
            'in' => 'query',
            'required' => $required,
            'description' => $description,
            'schema' => $schema,
        ], $extra);
    }

    /**
     * Curated operation descriptions, tags, RBAC flags, and schemas.
     */
    private function getCatalog(): array
    {
        return [
            // --- API Keys (Session-only) ---
            'GET /backend/user/api-keys' => [
                'tag' => 'API Keys',
                'sessionOnly' => true,
                'summary' => 'List your API keys (masked)',
                'description' => 'Returns metadata and masked previews (`pdr_live_xxxx••••••••yyyy`) for up to 10 personal API keys owned by the signed-in browser session. Ciphertext and plaintext secrets are never included in list responses.',
                'responses' => [
                    '200' => [
                        'description' => 'Masked API keys list.',
                        'content' => [
                            'application/json' => [
                                'schema' => [
                                    'type' => 'object',
                                    'properties' => [
                                        'success' => ['type' => 'boolean', 'example' => true],
                                        'keys' => ['type' => 'array', 'items' => ['$ref' => '#/components/schemas/ApiKeyMetadata']],
                                        'max_keys' => ['type' => 'integer', 'example' => 10],
                                        'key_prefix' => ['type' => 'string', 'example' => 'pdr_live_'],
                                        'encryption_source' => ['type' => 'string', 'enum' => ['app_key', 'secret_fallback']],
                                    ],
                                ],
                            ],
                        ],
                    ],
                    '401' => ['description' => 'Authentication required.'],
                    '403' => ['description' => 'Requires an interactive browser session (API keys are rejected).'],
                ],
            ],
            'POST /backend/user/api-keys/create' => [
                'tag' => 'API Keys',
                'sessionOnly' => true,
                'summary' => 'Generate a new personal API key',
                'description' => 'Creates a labeled `pdr_live_<48-hex>` personal API key encrypted at rest using AES-256-GCM (maximum 10 keys per account). Provide either `expires_in_days` or `expires_at`, or omit both for a non-expiring key.',
                'requestBody' => $this->jsonBody(
                    [
                        'name' => ['type' => 'string', 'minLength' => 1, 'maxLength' => 80, 'description' => 'Human-readable key label (e.g., "Python batch script").'],
                        'expires_in_days' => ['type' => 'integer', 'minimum' => 1, 'maximum' => 3650, 'nullable' => true, 'description' => 'Optional lifetime in days from now.'],
                        'expires_at' => ['type' => 'string', 'nullable' => true, 'description' => 'Optional future expiry date (`YYYY-MM-DD`) or ISO-8601 timestamp.'],
                    ],
                    ['name'],
                    ['name' => 'Lab Python pipeline', 'expires_in_days' => 90]
                ),
                'responses' => [
                    '201' => [
                        'description' => 'API key created.',
                        'content' => [
                            'application/json' => [
                                'schema' => [
                                    'type' => 'object',
                                    'properties' => [
                                        'success' => ['type' => 'boolean', 'example' => true],
                                        'key' => ['$ref' => '#/components/schemas/ApiKeySecret'],
                                        'message' => ['type' => 'string'],
                                    ],
                                ],
                            ],
                        ],
                    ],
                    '400' => ['description' => 'Validation error (empty/long label or past expiry date).'],
                    '403' => ['description' => 'Requires an interactive browser session.'],
                    '409' => ['description' => 'Account already holds the maximum of 10 API keys.'],
                    '429' => ['description' => 'Rate limit exceeded (max 20 keys generated per 10 minutes).'],
                ],
            ],
            'GET /backend/user/api-keys/{id}/reveal' => [
                'tag' => 'API Keys',
                'sessionOnly' => true,
                'summary' => 'Reveal an owned API key',
                'description' => 'Decrypts and returns the full API key strictly for the owning browser session user. Returns `404` for unknown IDs or keys belonging to another user (even for Global Administrators).',
            ],
            'POST /backend/user/api-keys/delete' => [
                'tag' => 'API Keys',
                'sessionOnly' => true,
                'summary' => 'Delete and revoke an API key',
                'description' => 'Permanently removes an owned personal API key row and immediately revokes API access across PHP Backend and R Plumber servers.',
                'requestBody' => $this->jsonBody(
                    ['id' => ['type' => 'integer', 'description' => 'Numeric API key ID to delete.']],
                    ['id'],
                    ['id' => 1]
                ),
            ],
            'DELETE /backend/user/api-keys/{id}' => [
                'tag' => 'API Keys',
                'sessionOnly' => true,
                'summary' => 'Delete and revoke an API key (REST)',
                'description' => 'RESTful `DELETE` alias for permanently revoking an owned personal API key.',
            ],

            // --- OpenAPI ---
            'GET /backend/api/openapi.json' => [
                'tag' => 'OpenAPI',
                'summary' => 'Fetch OpenAPI 3.0.3 specification',
                'description' => 'Returns the live OpenAPI 3.0.3 JSON document describing all endpoints accessible to the authenticated user across PHP Backend, R Plots, and R Analysis.',
                'parameters' => [
                    $this->qParam('download', 'Set to `1` to send a `Content-Disposition: attachment` header.', 'string', false, ['schema' => ['enum' => ['0', '1'], 'default' => '0']]),
                ],
            ],

            // --- Authentication & Account ---
            'GET /backend/user/details' => [
                'tag' => 'Authentication & Account',
                'summary' => 'Get signed-in user profile',
                'description' => 'Returns profile details, role metadata, username, email, and boolean credential status flags (`has_recovery_key`, `has_llm_key`, `llm_api_key_hint`). Plaintext recovery and LLM API keys are never returned.',
            ],
            'POST /backend/user/update-profile' => [
                'tag' => 'Authentication & Account',
                'summary' => 'Update user profile settings (session-only)',
                'description' => 'Requires an interactive browser session (personal API keys return `HTTP 403`). Updates mutable profile fields; changing `email`, setting `llm_api_key`, or passing `clear_llm_key: true` additionally requires `current_password`.',
                'requestBody' => $this->jsonBody([
                    'first_name' => ['type' => 'string'],
                    'last_name' => ['type' => 'string'],
                    'phone' => ['type' => 'string'],
                    'email' => ['type' => 'string', 'format' => 'email'],
                    'llm_api_key' => ['type' => 'string'],
                    'clear_llm_key' => ['type' => 'boolean'],
                    'llm_api_endpoint' => ['type' => 'string', 'format' => 'uri'],
                    'llm_provider' => ['type' => 'string', 'enum' => ['api', 'agy_api'], 'description' => 'Preferred AI assistant provider (`api` or server-hosted `agy_api` when available and permitted).'],
                    'llm_model' => ['type' => 'string', 'nullable' => true, 'maxLength' => 128, 'description' => 'Preferred AI model identifier (empty string or null restores the provider default).'],
                    'current_password' => ['type' => 'string', 'format' => 'password'],
                ], [], ['first_name' => 'Ada', 'last_name' => 'Lovelace']),
            ],
            'POST /backend/user/rotate-recovery-key' => [
                'tag' => 'Authentication & Account',
                'summary' => 'Rotate personal 32-char recovery key (session-only)',
                'description' => 'Requires an interactive browser session and `current_password`. Generates and hashes a new unique 32-character personal recovery key, returning the plaintext value once.',
                'requestBody' => $this->jsonBody([
                    'current_password' => ['type' => 'string', 'format' => 'password'],
                ], ['current_password']),
            ],
            'POST /backend/user/login' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'summary' => 'Authenticate with username/email & password',
                'description' => 'Starts a browser/API session returning a 64-character hex session token (stored SHA-256 hashed at rest; rate-limited with adaptive distorted PNG CAPTCHA after repeated failures).',
                'requestBody' => $this->jsonBody([
                    'username' => ['type' => 'string'],
                    'password' => ['type' => 'string', 'format' => 'password'],
                    'captcha' => ['type' => 'object', 'properties' => ['id' => ['type' => 'string'], 'answer' => ['type' => 'string']]],
                ], ['username', 'password'], ['username' => 'researcher', 'password' => '••••••••']),
            ],
            'POST /backend/user/logout' => [
                'tag' => 'Authentication & Account',
                'summary' => 'End current interactive session',
                'description' => 'Invalidates the caller\'s active browser session token. Calling this endpoint with a personal API key returns `HTTP 400` because API keys must be revoked via the API Keys page.',
            ],
            'POST /backend/user/register' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'summary' => 'Register a new user account',
                'description' => 'Registers a new account using a valid invitation/registration code. On an empty instance, the first account is promoted to Global Administrator.',
                'requestBody' => $this->jsonBody([
                    'user' => [
                        'type' => 'object',
                        'properties' => [
                            'username' => ['type' => 'string'],
                            'email' => ['type' => 'string', 'format' => 'email'],
                            'password' => ['type' => 'string', 'minLength' => 8],
                            'firstName' => ['type' => 'string'],
                            'lastName' => ['type' => 'string'],
                            'registration_key' => ['type' => 'string'],
                        ],
                    ],
                ]),
            ],
            'POST /backend/user/password-reset' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'summary' => 'Reset password using personal recovery key',
                'description' => 'Resets the account password when supplied with a valid email address and 32-character personal recovery key, invalidating active login sessions.',
                'requestBody' => $this->jsonBody([
                    'email' => ['type' => 'string', 'format' => 'email'],
                    'password' => ['type' => 'string', 'minLength' => 8],
                    'registration_key' => ['type' => 'string'],
                ], ['email', 'password', 'registration_key']),
            ],
            'GET /backend/user/captcha' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'summary' => 'Issue self-hosted distorted PNG CAPTCHA challenge',
                'description' => 'Returns a single-use distorted PNG verification challenge (`data:image/png;base64,...`) for `login`, `register`, or `reset` flows.',
                'parameters' => [
                    $this->qParam('purpose', 'Auth flow purpose.', 'string', false, ['schema' => ['enum' => ['login', 'register', 'reset'], 'default' => 'login']]),
                ],
            ],
            'GET /backend/user/avatar' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'binary' => true,
                'summary' => 'Fetch resized PNG avatar icon',
                'description' => 'Returns a resized PNG avatar (16–512 px).',
                'parameters' => [
                    $this->qParam('size', 'Square pixel dimensions (16–512).', 'integer', false, ['schema' => ['default' => 256, 'minimum' => 16, 'maximum' => 512]]),
                ],
            ],
            'GET /backend/user/verify/{validation_hash}' => [
                'tag' => 'Authentication & Account',
                'public' => true,
                'summary' => 'Verify account email hash',
                'description' => 'Marks a user email address verified from a 32-character verification link.',
            ],

            // --- Dashboard ---
            'GET /backend/dashboard/stats' => [
                'tag' => 'Dashboard',
                'summary' => 'Get dashboard workspace & ML summary stats',
                'description' => 'Aggregates file counts, SIMON queue states, trained model totals, and recent activity metrics for the authenticated user.',
            ],

            // --- Workspace & Filesystem ---
            'GET /backend/system/filesystem/list/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'List Workspace files and folders',
                'description' => 'Lists files and subdirectories inside the caller\'s Workspace directory.',
                'base64Fields' => ['submitData' => ['selectedDirectory' => 'uploads', 'sort' => 'DESC', 'sort_by' => 'id', 'include_directories' => true]],
            ],
            'GET /backend/system/filesystem/create/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Ensure a Workspace path exists',
                'description' => 'Creates a Workspace directory record scoped to the authenticated user if absent.',
                'base64Fields' => ['submitData' => ['directory' => 'uploads/cohort_a']],
            ],
            'GET /backend/system/filesystem/directory-create/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Create a subdirectory in Workspace',
                'description' => 'Creates a named subfolder under `currentDirectory` for the authenticated user.',
                'base64Fields' => ['submitData' => ['currentDirectory' => 'uploads', 'subDirectory' => 'experiment_1']],
            ],
            'POST /backend/system/filesystem/upload' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Upload CSV/tabular file (chunked Resumable.js / multipart)',
                'description' => 'Uploads a file into the caller\'s Workspace, validates headers, standardizes remapped column identifiers, compresses to `.gz`, and registers the record in `users_files`.',
                'requestBody' => [
                    'required' => true,
                    'content' => [
                        'multipart/form-data' => [
                            'schema' => [
                                'type' => 'object',
                                'properties' => [
                                    'file' => ['type' => 'string', 'format' => 'binary'],
                                    'uploadPath' => ['type' => 'string', 'example' => 'uploads'],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
            'GET /backend/system/filesystem/fetch-download/{token}' => [
                'tag' => 'Workspace & Filesystem',
                'binary' => true,
                'summary' => 'Stream an authorized staged download archive',
                'description' => 'Streams a short-lived per-user export file registered in `download_tokens` for the authenticated caller.',
            ],
            'GET /backend/system/filesystem/local-upload/{local_file_path}/{new_file_name}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Retired GET raw-path upload (returns HTTP 405)',
                'description' => 'Disabled for security. Use `POST /backend/system/filesystem/local-upload` with an authorized `objectHash`.',
            ],
            'POST /backend/system/filesystem/local-upload' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Import a user-owned generated CSV artifact into Workspace',
                'description' => 'Imports a validated CSV/TSV export referenced by an authorized `objectHash` belonging to the authenticated caller.',
                'requestBody' => $this->jsonBody([
                    'objectHash' => ['type' => 'string'],
                    'fileName' => ['type' => 'string'],
                ], ['objectHash']),
            ],
            'GET /backend/system/filesystem/preview-file/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Preview sample rows of a Workspace CSV',
                'description' => 'Returns parsed header and preview rows for an owned Workspace file (Global Administrators may also inspect other users\' files).',
                'base64Fields' => ['submitData' => ['fileId' => 1]],
            ],
            'GET /backend/system/filesystem/file-details/{selectedFiles}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Fetch parsed header schema for a Workspace file',
                'description' => 'Returns stored column metadata (`original`, `remapped`, inferred types, uniqueness, missing counts) sorted by remapped identifier. Restricted to the file owner (or Global Admin).',
                'base64Fields' => ['selectedFiles' => ['selectedFilesIDs' => [1]]],
            ],
            'GET /backend/system/filesystem/download/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Package a file, queue split, or model archive for download',
                'description' => 'Decompresses, remaps headers back to original names where applicable, packages into a downloadable archive, and returns link metadata for owned artifacts.',
                'base64Fields' => ['submitData' => ['downloadType' => 'userFile', 'selectedIDs' => [1]]],
            ],
            'GET /backend/system/filesystem/delete/{submitData}' => [
                'tag' => 'Workspace & Filesystem',
                'summary' => 'Delete owned Workspace file(s)',
                'description' => 'Deletes one or more owned Workspace files/directories and returns the updated directory listing.',
                'base64Fields' => ['submitData' => ['selectedFilesIDs' => [1], 'selectedDirectory' => 'uploads']],
            ],

            // --- CSV Intake Doctor ---
            'POST /backend/system/filesystem/inspect-file' => [
                'tag' => 'CSV Intake Doctor',
                'summary' => 'Run streaming CSV quality diagnostics',
                'description' => 'Analyzes delimiter consistency, encoding, missingness, duplicate headers/rows, constant columns, sentinel values, and numeric-as-string issues on an owned Workspace file.',
                'requestBody' => $this->jsonBody(['fileId' => ['type' => 'integer']], ['fileId'], ['fileId' => 1]),
            ],
            'POST /backend/system/filesystem/clean-file' => [
                'tag' => 'CSV Intake Doctor',
                'summary' => 'Apply automated CSV cleaning and save cleaned copy',
                'description' => 'Produces a cleaned tabular copy of an owned Workspace file according to requested remediation options and imports it into the Workspace.',
                'requestBody' => $this->jsonBody([
                    'fileId' => ['type' => 'integer'],
                    'options' => ['type' => 'object', 'additionalProperties' => true],
                ], ['fileId'], ['fileId' => 1, 'options' => ['dropConstantColumns' => true, 'trimWhitespace' => true]]),
            ],

            // --- Public Benchmark Datasets ---
            'POST /backend/dataset/' => [
                'tag' => 'Public Benchmark Datasets',
                'summary' => 'Dataset namespace echo check',
                'description' => 'Lightweight authenticated endpoint returning the resolved caller `user_id`.',
            ],
            'GET /backend/dataset/import/public/list/{submitData}' => [
                'tag' => 'Public Benchmark Datasets',
                'summary' => 'Search and paginate the Public Benchmark Datasets Atlas',
                'description' => 'Lists bundled open-access immunology, vaccinology, and biology datasets (CyTOF, Flow, Olink, LC-MS/MS, metabolomics, microbiome, RNA-seq, scRNA-seq, DNA methylation, survival) with preview metadata and category counts.',
                'base64Fields' => ['submitData' => ['page' => 1, 'limit' => 24, 'sort_by' => 'id', 'sort' => 'ASC', 'custom' => '', 'category' => 'all']],
            ],
            'GET /backend/dataset/import/public/download/{datasetID}' => [
                'tag' => 'Public Benchmark Datasets',
                'binary' => true,
                'summary' => 'Download a bundled public benchmark archive',
                'description' => 'Streams the compressed `.csv.tar.gz` archive for a public catalog dataset (or private catalog entry owned by the caller).',
            ],
            'GET /backend/dataset/import/public/import/{submitData}' => [
                'tag' => 'Public Benchmark Datasets',
                'summary' => 'Import a public benchmark dataset into Workspace',
                'description' => 'Copies and indexes a catalog dataset directly into the authenticated user\'s Workspace so it is immediately ready for Discovery and Prediction.',
                'base64Fields' => ['submitData' => ['datasetID' => 1]],
            ],

            // --- SIMON Predictive ML ---
            'POST /backend/system/pandora/available-packages' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'List configured ML algorithm packages',
                'description' => 'Returns the catalog of caret/SIMON machine learning algorithms supported for classification, regression, and survival queues.',
            ],
            'GET /backend/system/pandora/header/{selectedFiles}/verify' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Verify formatted header columns (first 50)',
                'description' => 'Returns up to 50 formatted header descriptors for an owned Workspace file (or any file for Global Admins).',
                'base64Fields' => ['selectedFiles' => [['id' => 1]]],
            ],
            'GET /backend/system/pandora/header/{selectedFiles}/suggest/{userInput}' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Autocomplete dataset column names',
                'description' => 'Ranks up to 50 header entries matching a Base64-encoded substring query for an owned Workspace file.',
                'base64Fields' => ['selectedFiles' => [['id' => 1]], 'userInput' => 'age'],
            ],
            'POST /backend/system/pandora/pre-analysis' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Create SIMON pre-analysis queue and train/test resamples',
                'description' => 'Validates preprocessing choices (`asinh5`, `asinh150`, `log2_lod`, `clr`, `pareto`, `center`, `scale`, imputation), outcome mode (`classification`, `regression`, `survival`), optional `groupColumn`, `timeSeriesDate`, `cvConfig` (`method`, `folds`, `repeats`), train-only batch adjustment (`batchColumn`, `batchAdjustMethod`, `residualizeCovariates`), `imbalanceSampling`, and `permuteLabels`, builds resamples, and registers a new queue.',
                'requestBody' => $this->submitDataFormBody('Double-URL/Base64 encoded pre-analysis configuration payload.', [
                    'display_filename' => 'my_analysis',
                    'selectedFiles' => [1],
                    'selectedFeatures' => [['original' => 'ALL', 'remapped' => 'ALL']],
                    'excludeFeatures' => [],
                    'selectedOutcome' => [['original' => 'outcome', 'remapped' => 'column0']],
                    'outcomeMode' => 'classification',
                    'groupColumn' => null,
                    'timeSeriesDate' => [],
                    'batchColumn' => null,
                    'batchAdjustMethod' => 'none',
                    'residualizeCovariates' => [],
                    'cvConfig' => ['method' => 'repeatedcv', 'folds' => 10, 'repeats' => 2],
                    'selectedPartitionSplit' => 75,
                    'selectedPreProcess' => ['medianImpute', 'center', 'scale'],
                    'selectedPackages' => [91, 73, 174],
                    'autoStartAnalysis' => false,
                ]),
            ],
            'POST /backend/system/pandora/regime-advice' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Get regime-aware algorithm presets and risk warnings',
                'description' => 'Inspects cohort dimensions (`nRows`, `nFeatures`, class balance, missingness, donor grouping, event count, outcome mode, time limit) and returns curated presets intersected strictly with installed & enabled `models_packages` rows alongside per-algorithm suitability risk flags (`SMALL_N_COLLAPSE`, `P_GE_N_UNREGULARIZED`, `DATA_HUNGRY`, `EST_SLOW`).',
                'requestBody' => $this->jsonBody([
                    'fileId' => ['type' => 'integer', 'description' => 'Optional owned Workspace file ID for audit scoping.'],
                    'nRows' => ['type' => 'integer', 'minimum' => 1],
                    'nFeatures' => ['type' => 'integer', 'minimum' => 1],
                    'outcomeMode' => ['type' => 'string', 'enum' => ['classification', 'regression', 'survival'], 'default' => 'classification'],
                    'nClasses' => ['type' => 'integer', 'minimum' => 2, 'default' => 2],
                    'minClassCount' => ['type' => 'integer', 'nullable' => true],
                    'imbalanceRatio' => ['type' => 'number', 'nullable' => true],
                    'missingPct' => ['type' => 'number', 'minimum' => 0, 'maximum' => 100, 'default' => 0],
                    'nUniqueGroups' => ['type' => 'integer', 'nullable' => true],
                    'nEvents' => ['type' => 'integer', 'nullable' => true],
                    'partitionSplit' => ['type' => 'number', 'minimum' => 50, 'maximum' => 95, 'default' => 75],
                    'timeLimitMinutes' => ['type' => 'number', 'minimum' => 1, 'maximum' => 1000, 'default' => 5],
                    'selectedPreProcess' => ['type' => 'array', 'items' => ['type' => 'string']],
                ], ['nRows', 'nFeatures'], [
                    'nRows' => 64,
                    'nFeatures' => 320,
                    'outcomeMode' => 'classification',
                    'nClasses' => 2,
                    'minClassCount' => 28,
                    'imbalanceRatio' => 1.29,
                    'missingPct' => 2.5,
                    'partitionSplit' => 75,
                    'timeLimitMinutes' => 5,
                ], 'Dataset regime summary parameters.'),
            ],
            'POST /backend/system/pandora/dataset-queue' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Confirm and start a pending SIMON queue',
                'description' => 'Activates selected resamples and dispatches an owned `dataset_queue` entry for worker processing.',
                'requestBody' => $this->submitDataFormBody('URL-encoded Base64 JSON queue launch parameters (`queueID` and `resamples` from `/pre-analysis`).', ['queueID' => 1, 'resamples' => []]),
            ],
            'POST /backend/system/pandora/dataset-queue/cancel' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Cancel an active SIMON queue',
                'description' => 'Marks one or more owned running/pending queues as canceled.',
                'requestBody' => $this->submitDataFormBody('URL-encoded Base64 JSON payload.', ['queueID' => [1]]),
            ],
            'POST /backend/system/pandora/dataset-queue/pause' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Pause an active SIMON queue',
                'description' => 'Pauses further training tasks for one or more owned queues.',
                'requestBody' => $this->submitDataFormBody('URL-encoded Base64 JSON payload.', ['queueID' => [1]]),
            ],
            'POST /backend/system/pandora/dataset-queue/resume' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Resume a paused SIMON queue',
                'description' => 'Re-enqueues one or more paused owned queues for processing.',
                'requestBody' => $this->submitDataFormBody('URL-encoded Base64 JSON payload.', ['queueID' => [1]]),
            ],
            'POST /backend/system/pandora/dataset-queue/delete' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Delete a SIMON queue and its artifacts',
                'description' => 'Permanently removes one or more owned training queues, their resamples, trained models, and performance records.',
                'requestBody' => $this->submitDataFormBody('URL-encoded Base64 JSON payload.', ['queueID' => [1]]),
            ],
            'GET /backend/system/pandora/dataset-resample/delete/{submitData}' => [
                'tag' => 'SIMON Predictive ML',
                'summary' => 'Delete resample stub (no-op)',
                'description' => 'Legacy placeholder endpoint that currently returns `{ "success": false }`.',
                'base64Fields' => ['submitData' => ['resampleID' => 1]],
            ],
            'GET /backend/system/pandora/generate-log-file/{submitData}' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'summary' => 'Export compressed server log archives',
                'description' => 'Archives backend, cron, PM2, Nginx, and supervisor log files into downloadable `.tar.gz` bundles. Global Administrator only.',
                'base64Fields' => ['submitData' => new \stdClass()],
            ],

            // --- Queues & Models ---
            'GET /backend/queue/list' => [
                'tag' => 'Queues & Models',
                'summary' => 'List user SIMON training queues',
                'description' => 'Returns paginated `dataset_queue` entries owned by the authenticated user with status counts and timing metadata.',
                'parameters' => [
                    $this->qParam('page', '1-based page index.', 'integer', false, ['schema' => ['default' => 1]]),
                    $this->qParam('limit', 'Rows per page.', 'integer', false, ['schema' => ['default' => 20]]),
                    $this->qParam('sort', 'Sort direction (`+id` or `-id`).', 'string', false, ['schema' => ['default' => '-id']]),
                ],
            ],
            'POST /backend/queue/update' => [
                'tag' => 'Queues & Models',
                'summary' => 'Update queue metadata (e.g., name/description)',
                'description' => 'Renames or updates editable attributes on an owned SIMON queue.',
                'requestBody' => $this->jsonBody(['id' => ['type' => 'integer'], 'name' => ['type' => 'string']], ['id']),
            ],
            'GET /backend/queue/exploration/list' => [
                'tag' => 'Queues & Models',
                'summary' => 'List completed trained models for a queue',
                'description' => 'Returns model evaluation metrics (AUROC, accuracy, F1, RMSE, R², Spearman, C-index, etc.) for an owned queue (or any queue for Global Admins).',
                'parameters' => [
                    $this->qParam('queueID', 'Target `dataset_queue.id`.', 'integer', true),
                    $this->qParam('page', '1-based page index.', 'integer', false, ['schema' => ['default' => 1]]),
                    $this->qParam('limit', 'Rows per page.', 'integer', false, ['schema' => ['default' => 25]]),
                ],
            ],
            'GET /backend/queue/{id}/telemetry' => [
                'tag' => 'Queues & Models',
                'summary' => 'Get live per-model queue progress telemetry and failure diagnostics',
                'description' => 'Returns caller-owned queue progress counts (`succeeded`, `failed`, `skipped`, `running`, `queued`, `percent`), active running model stage/elapsed time, trimmed-median ETA, heartbeat liveness flag (`staleHeartbeat`), study-design metadata (`groupColumn`, `batchColumn`, `batchMethod`, `timeColumn`, `cvConfig`), and per-resample model roster with normalized `errorCode`, friendly `errorSummary`, and `remediationHint`.',
                'parameters' => [[
                    'name' => 'id',
                    'in' => 'path',
                    'required' => true,
                    'description' => 'Target owned `dataset_queue.id`.',
                    'schema' => ['type' => 'integer', 'minimum' => 1],
                ]],
            ],
            'GET /backend/queue/details' => [
                'tag' => 'Queues & Models',
                'summary' => 'Get detailed configuration & summary for a queue',
                'description' => 'Returns `dataset_queue` metadata, selected features, preprocessing tokens, outcome mapping, and resample list.',
                'parameters' => [$this->qParam('queueID', 'Target `dataset_queue.id`.', 'integer', true)],
            ],
            'GET /backend/queue/resamples/details' => [
                'tag' => 'Queues & Models',
                'summary' => 'Get train/test resample details and proportions',
                'description' => 'Fetches sample sizes, feature lists, and class balance proportions for one or more resample IDs.',
                'parameters' => [$this->qParam('resampleIDs', 'Comma-separated or array of resample IDs.', 'string', true)],
            ],
            'GET /backend/queue/resamples/features/suggest/{submitData}' => [
                'tag' => 'Queues & Models',
                'summary' => 'Search features within a queue resample',
                'description' => 'Autocompletes predictor column names present in a specific resample.',
                'base64Fields' => ['submitData' => ['resampleID' => 1, 'userInput' => '']],
            ],
            'GET /backend/queue/exploration/variableImportance' => [
                'tag' => 'Queues & Models',
                'summary' => 'Get ranked feature importance scores across models',
                'description' => 'Returns aggregated variable importance statistics for a completed exploration queue (`pqid`).',
                'parameters' => [
                    $this->qParam('pqid', 'Parent `dataset_queue.id`.', 'integer', true),
                    $this->qParam('page', 'Page number.', 'integer', false, ['schema' => ['default' => 1]]),
                    $this->qParam('limit', 'Rows per page.', 'integer', false, ['schema' => ['default' => 50]]),
                ],
            ],
            'GET /backend/models/predict' => [
                'tag' => 'Queues & Models',
                'summary' => 'Predict outcomes using a trained model',
                'description' => 'Evaluates submitted predictor values against a trained SIMON model.',
            ],

            // --- System & Activity Logs ---
            'GET /' => [
                'tag' => 'System & Activity Logs',
                'public' => true,
                'summary' => 'Backend root landing view',
                'description' => 'Renders the default HTML status page confirming the PHP Backend is reachable.',
            ],
            'GET /backend/system/serverload' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Read host CPU load telemetry',
                'description' => 'Returns current server load averages and CPU core count metadata.',
            ],
            'GET /backend/system/check-registration' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Verify caller account registration validity',
                'description' => 'Checks whether the authenticated user\'s registration/recovery key status is active.',
            ],
            'POST /backend/system/describe_ai' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Generate AI interpretation using configured LLM provider',
                'description' => 'Proxies a prompt (and optional base64 chart images) to the LLM provider configured on the caller\'s own account profile (`api` or server-hosted `agy_api`).',
                'requestBody' => $this->submitDataFormBody('Encoded AI prompt object.', ['type' => 'summary', 'value' => 'Interpret this ROC curve.', 'images' => []]),
            ],
            'GET /backend/system/assistant/status' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Get AI assistant readiness and provider status',
                'description' => 'Returns the authenticated caller\'s saved AI provider/model preferences, readiness indicator (`effective_ready`, `ready_reason`), and sanitized availability metadata for an optional host `agy-api` service.',
                'parameters' => [
                    $this->qParam('refresh', 'Set to `1` to bypass the 10-second `agy-api` health probe cache.', 'string', false),
                ],
            ],
            'POST /backend/system/assistant/chat' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Send a multi-turn AI assistant chat message',
                'description' => 'Rate-limited (`30` requests / `600 s` per user) multi-turn bioinformatics/ML assistant endpoint routed through the caller\'s configured provider (`api` or server-hosted `agy_api`). Supports bounded read-only caller-scoped workspace tools (`enable_tools`, default `true`), optional Server-Sent Events milestone streaming (`stream`, default `false`, emitting `status`, `tool_start`, `tool_done`, `: ping`, `result`, and `error`), bounded conversation `history`, extended whitelisted UI `context` metadata (capped at `12 KB` JSON), optional `model` override, user-scoped `thread_id`, and up to 4 inline base64 image data URLs. Returns `vision_unsupported` (`HTTP 400`) when an upstream model rejects image attachments.',
                'requestBody' => $this->jsonBody([
                    'message' => ['type' => 'string', 'minLength' => 1, 'maxLength' => 16000],
                    'thread_id' => ['type' => 'string', 'pattern' => '^[A-Za-z0-9_-]{4,40}$'],
                    'model' => ['type' => 'string', 'nullable' => true, 'maxLength' => 128],
                    'enable_tools' => ['type' => 'boolean', 'default' => true, 'description' => 'Enable bounded read-only caller-scoped SQL, QC, and R analytics tool lookups.'],
                    'stream' => ['type' => 'boolean', 'default' => false, 'description' => 'When true, stream milestone SSE progress events (`text/event-stream`) ending in `result` or `error`.'],
                    'history' => ['type' => 'array', 'maxItems' => 20, 'items' => ['type' => 'object']],
                    'context' => [
                        'type' => 'object',
                        'nullable' => true,
                        'description' => 'Whitelisted active UI state metadata capped at 12 KB JSON (no raw images, SVG, or credentials).',
                        'properties' => [
                            'route' => ['type' => 'string'],
                            'view_title' => ['type' => 'string'],
                            'active_tab' => ['type' => 'string'],
                            'active_subtabs' => ['type' => 'array', 'maxItems' => 6, 'items' => ['type' => 'string']],
                            'selected_files' => ['type' => 'array', 'maxItems' => 5],
                            'dataset_summary' => ['type' => 'object'],
                            'queue_id' => ['type' => 'integer'],
                            'resample_id' => ['type' => 'integer'],
                            'selected_model_ids' => ['type' => 'array', 'maxItems' => 20, 'items' => ['type' => 'integer']],
                            'closed_loop' => ['type' => 'object'],
                            'visible_kpis' => ['type' => 'array', 'maxItems' => 16, 'items' => ['type' => 'object']],
                            'visible_tables' => ['type' => 'array', 'maxItems' => 2, 'items' => ['type' => 'object']],
                            'recent_analytics' => ['type' => 'array', 'maxItems' => 2, 'items' => ['type' => 'object']],
                        ],
                    ],
                    'images' => ['type' => 'array', 'maxItems' => 4, 'items' => ['type' => 'string'], 'description' => 'Up to 4 PNG, JPEG, or WebP base64 data URLs (each under 4 MB).'],
                ], ['message'], ['message' => 'What is my best trained model across all my queues by PredictAUC?', 'enable_tools' => true, 'stream' => false]),
                'responses' => [
                    '200' => [
                        'description' => 'Assistant reply JSON envelope (or `text/event-stream` milestone frames when `stream=true`).',
                        'content' => [
                            'application/json' => [
                                'schema' => [
                                    'type' => 'object',
                                    'properties' => [
                                        'success' => ['type' => 'boolean', 'example' => true],
                                        'message' => [
                                            'type' => 'object',
                                            'properties' => [
                                                'reply' => ['type' => 'string'],
                                                'provider' => ['type' => 'string', 'enum' => ['api', 'agy_api']],
                                                'model' => ['type' => 'string'],
                                                'thread_id' => ['type' => 'string'],
                                                'session_cache' => ['type' => 'string'],
                                                'usage' => ['type' => 'object', 'nullable' => true],
                                                'latency_ms' => ['type' => 'integer'],
                                                'tool_trace' => [
                                                    'type' => 'array',
                                                    'items' => [
                                                        'type' => 'object',
                                                        'properties' => [
                                                            'tool' => ['type' => 'string'],
                                                            'args' => ['type' => 'object'],
                                                            'status' => ['type' => 'string', 'enum' => ['ok', 'error']],
                                                            'duration_ms' => ['type' => 'integer'],
                                                            'summary' => ['type' => 'string'],
                                                        ],
                                                    ],
                                                ],
                                                'hops' => ['type' => 'integer'],
                                            ],
                                        ],
                                    ],
                                ],
                            ],
                            'text/event-stream' => [
                                'schema' => ['type' => 'string'],
                            ],
                        ],
                    ],
                    '400' => ['description' => 'Invalid request payload, image attachment, or `vision_unsupported` model rejection.'],
                    '401' => ['description' => 'Authentication required.'],
                    '429' => ['description' => 'Rate limit exceeded.'],
                ],
            ],
            'POST /backend/system/assistant/session/reset' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Reset a scoped AI assistant chat session',
                'description' => 'Rate-limited (`60` requests / `600 s` per user) endpoint that deletes the caller-scoped warm session for `thread_id` on host `agy-api` when available and permitted (no-op otherwise).',
                'requestBody' => $this->jsonBody([
                    'thread_id' => ['type' => 'string', 'pattern' => '^[A-Za-z0-9_-]{4,40}$'],
                ], ['thread_id'], ['thread_id' => 'thread_01abcdef']),
            ],
            'GET /backend/system/get-log' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Retrieve execution logs for a queue or resample',
                'description' => 'Returns sanitized structured execution logs for a specific `queueID` or `resampleID` (Global Administrators may also query any queue or omit IDs for aggregate logs).',
                'userDescription' => 'Returns sanitized structured execution logs for a `queueID` or `resampleID` owned by your account. Supplying an unowned ID or omitting both returns `HTTP 403`.',
                'parameters' => [
                    $this->qParam('queueID', 'Queue ID (`dataset_queue.id`).', 'integer', false, ['userDescription' => 'Owned queue ID (`dataset_queue.id`). Required unless `resampleID` is given.']),
                    $this->qParam('resampleID', 'Resample ID (`dataset_resamples.id`).', 'integer', false),
                ],
            ],
            'GET /backend/system/live-logs' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Poll structured live activity logs',
                'description' => 'Incrementally streams JSONL user activity logs (and, for Global Administrators with `scope=system`, host diagnostic logs).',
                'userDescription' => 'Incrementally streams sanitized activity logs isolated strictly to your own account (`scope=user`). Requesting `scope=system` returns `HTTP 403`.',
                'parameters' => [
                    $this->qParam('scope', 'Log stream visibility scope.', 'string', false, [
                        'schema' => ['type' => 'string', 'enum' => ['user', 'system'], 'default' => 'user'],
                        'userSchema' => ['type' => 'string', 'enum' => ['user'], 'default' => 'user'],
                    ]),
                    $this->qParam('logType', 'Optional comma-separated channel filter.', 'string', false),
                ],
            ],
            'POST /backend/system/live-logs/clear' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Clear your personal live activity logs',
                'description' => 'Truncates either one named log `channel` or all activity log channels owned by the authenticated user.',
                'requestBody' => $this->jsonBody(['channel' => ['type' => 'string', 'nullable' => true, 'description' => 'Specific log channel, or omit to clear all.']], [], ['channel' => '']),
            ],
            'GET /backend/system/validation/database/{validationTable}/{validationField}/{validationValue}' => [
                'tag' => 'System & Activity Logs',
                'public' => true,
                'summary' => 'Check registration field availability',
                'description' => 'Rate-limited availability validator when open registration is enabled (`users.username`, `users_details.email`, `organization_details.name|email`). Returns `HTTP 403` when invite-only or for invite/recovery keys.',
            ],
            'POST /backend/organization/' => [
                'tag' => 'System & Activity Logs',
                'summary' => 'Organization helper endpoint',
                'description' => 'Returns the authenticated caller ID after reading optional `selectedDirectory`.',
            ],

            // --- Admin-only system lifecycle routes ---
            'GET /backend/system/check-updates' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'summary' => 'Check upstream Git repositories for updates',
                'description' => 'Runs `git fetch origin` against the Frontend and Backend repositories and reports how many commits local `master` is behind. Global Administrator only.',
            ],
            'POST /backend/system/update' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'summary' => 'Pull repository updates and rebuild (session-only)',
                'description' => 'Updates Backend and Frontend Git checkouts, guards uncommitted local changes unless `force=1`, rebuilds assets, and restarts PM2 in Docker deployments. Requires an interactive Global Administrator browser session.',
                'parameters' => [
                    $this->qParam('force', 'Set to `1` to discard uncommitted local changes before pulling.', 'string', false, ['schema' => ['enum' => ['0', '1'], 'default' => '0']]),
                ],
            ],
            'GET /backend/system/status/{secret}' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'internalSecret' => true,
                'public' => true,
                'summary' => 'Configured service URL inventory',
                'description' => 'Internal deployment endpoint returning configured frontend, backend, analysis, and plots server URLs.',
            ],
            'POST /system/init' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'internalSecret' => true,
                'summary' => 'Initialize system defaults & seed benchmark atlas',
                'description' => 'Disabled over HTTP unless `default.security.allow_http_system_reset` is enabled. Requires `X-System-Secret` header and an interactive Global Administrator session once bootstrapped.',
            ],
            'POST /system/reset' => [
                'tag' => 'Administration',
                'adminOnly' => true,
                'internalSecret' => true,
                'summary' => 'Destructive full database reset',
                'description' => 'Disabled over HTTP unless `default.security.allow_http_system_reset` is enabled. Requires `X-System-Secret` header and an interactive Global Administrator session once bootstrapped.',
            ],

            // --- Global Administration Center (/backend/admin/*) ---
            'GET /backend/admin/overview' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Platform overview KPIs & summary telemetry'],
            'GET /backend/admin/system/health' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Service health, PM2 workers, PHP/R & storage status'],
            'GET /backend/admin/audit-logs' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Read Global Administration audit trail'],
            'GET /backend/admin/users' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List all registered user accounts'],
            'GET /backend/admin/users/{uid}' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Inspect a user account, sessions, files & queues'],
            'POST /backend/admin/users/create' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Create a new user or administrator account'],
            'POST /backend/admin/users/update' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Update user role, profile, or suspend/reactivate status'],
            'POST /backend/admin/users/reset-password' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Administratively reset a user password'],
            'POST /backend/admin/users/delete' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Delete a user account and cascade-purge all data, sessions & API keys'],
            'POST /backend/admin/sessions/revoke' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Revoke one or all active browser sessions for a user'],
            'GET /backend/admin/invites' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List registration invite codes and policy'],
            'POST /backend/admin/invites/create' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Create a new registration invite code'],
            'POST /backend/admin/invites/update' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Update or deactivate an invite code / registration policy'],
            'GET /backend/admin/queues' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List all SIMON training queues across users'],
            'GET /backend/admin/queues/{queueID}/inspect' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Inspect a specific user queue, resamples & models'],
            'POST /backend/admin/queues/action' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Pause, resume, cancel, retry, or delete any queue'],
            'GET /backend/admin/files' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List uploaded Workspace files across all users'],
            'GET /backend/admin/files/{fileID}/preview' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Preview CSV contents of any Workspace file'],
            'POST /backend/admin/files/delete' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Delete Workspace file(s) across accounts'],
            'GET /backend/admin/packages' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List ML algorithm catalog and installed package flags'],
            'POST /backend/admin/packages/update' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Enable, disable, or edit ML algorithm package metadata'],
            'GET /backend/admin/public-datasets' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'List all Public Benchmark Datasets catalog entries'],
            'POST /backend/admin/public-datasets/save' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Create or update a public benchmark dataset entry'],
            'POST /backend/admin/public-datasets/sync-defaults' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Seed or refresh the bundled 24-dataset benchmark atlas'],
            'POST /backend/admin/public-datasets/delete' => ['tag' => 'Administration', 'adminOnly' => true, 'summary' => 'Remove a public benchmark dataset entry'],

            // --- R Plots (Exploration & Discovery) ---
            'GET /plots/status/{hash}' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Poll asynchronous plot computation status',
                'description' => 'Checks completion status and retrieves the cached JSON payload for a previously dispatched R plot job.',
            ],
            'GET /plots/stats' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Get R Plots worker process info',
                'description' => 'Returns worker status and runtime statistics for the serving `pandora-plots` instance.',
            ],
            'GET /plots/general/download-saved-object' => [
                'tag' => 'Discovery Plots (R)',
                'binary' => true,
                'summary' => 'Download an authenticated user-owned R plot artifact file',
                'description' => 'Streams an exported artifact (SVG, PNG, PDF, CSV, or RData) generated by a plots endpoint.',
                'parameters' => [
                    $this->qParam('objectHash', 'Artifact hash returned by a plots endpoint or `/plots/general/get-temp-file-path`.', 'string', true),
                    $this->qParam('downloadFilename', 'Optional suggested download base filename.', 'string', false),
                ],
            ],
            'GET /plots/general/get-temp-file-path' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Prepare temporary artifact download path',
                'description' => 'Resolves a downloadable temporary file reference for a rendered plot object.',
            ],
            'GET /plots/editing/overview/getAvaliableColumns' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Scan dataset column metadata for Discovery',
                'description' => 'Loads an owned Workspace CSV in R and reports column types, distributions, missingness, uniqueness, class balance, and summary diagnostics to power Discovery and Stage 2 selectors.',
                'parameters' => [
                    $this->qParam('selectedFileID', 'Owned Workspace `users_files.id`.', 'integer', true),
                    $this->qParam('settings', 'Optional JSON-encoded column scan settings.', 'string', false),
                    $this->qParam('forceRefresh', 'Bypass the user-scoped server metadata cache when `true`.', 'boolean', false),
                ],
            ],
            'POST /plots/editing/longitudinal/preview' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Preview paired longitudinal delta statistics and donor trajectories',
                'description' => 'Aligns repeated observations by donor and timepoint relative to a chosen baseline level (`diff`, `log2_fc`, `pct_change`, `both_baseline_and_delta`, or `slope`), computes paired Wilcoxon signed-rank and paired t-test statistics with BH FDR correction, and returns interactive spaghetti curve payloads plus a publication ggplot2 SVG/PNG preview.',
                'requestBody' => $this->jsonBody([
                    'selectedFileID' => ['type' => 'integer', 'minimum' => 1],
                    'subjectColumn' => ['type' => 'string'],
                    'timeColumn' => ['type' => 'string'],
                    'baselineLevel' => ['type' => 'string'],
                    'targetLevels' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'featureColumns' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'transformMode' => ['type' => 'string', 'enum' => ['diff', 'log2_fc', 'pct_change', 'both_baseline_and_delta', 'slope'], 'default' => 'diff'],
                    'outputLayout' => ['type' => 'string', 'enum' => ['wide_per_donor', 'long_delta'], 'default' => 'wide_per_donor'],
                    'aggregateDuplicates' => ['type' => 'string', 'enum' => ['mean', 'median', 'first'], 'default' => 'mean'],
                    'outcomeColumn' => ['type' => 'string', 'nullable' => true],
                    'pseudocountMode' => ['type' => 'string', 'enum' => ['auto_half_min', 'fixed'], 'default' => 'auto_half_min'],
                    'pseudocountValue' => ['type' => 'number', 'default' => 1.0],
                    'previewFeatures' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'maxPreviewDonors' => ['type' => 'integer', 'minimum' => 10, 'maximum' => 500, 'default' => 250],
                    'forceRefresh' => ['type' => 'boolean', 'default' => false],
                ], ['selectedFileID', 'subjectColumn', 'timeColumn'], [
                    'selectedFileID' => 1,
                    'subjectColumn' => 'donor_id',
                    'timeColumn' => 'visit_day',
                    'baselineLevel' => 'Day0',
                    'transformMode' => 'log2_fc',
                ], 'Longitudinal trajectory and paired delta preview specification.'),
            ],
            'POST /plots/editing/longitudinal/generate-csv' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Generate a formula-neutralized longitudinal delta CSV artifact',
                'description' => 'Writes a 1-row-per-donor wide delta CSV (or post-baseline long-format delta CSV) strictly into the caller temp artifact cache for import into the Workspace via `POST /backend/system/filesystem/local-upload`.',
                'requestBody' => $this->jsonBody([
                    'selectedFileID' => ['type' => 'integer', 'minimum' => 1],
                    'subjectColumn' => ['type' => 'string'],
                    'timeColumn' => ['type' => 'string'],
                    'baselineLevel' => ['type' => 'string'],
                    'targetLevels' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'featureColumns' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'transformMode' => ['type' => 'string', 'enum' => ['diff', 'log2_fc', 'pct_change', 'both_baseline_and_delta', 'slope'], 'default' => 'diff'],
                    'outputLayout' => ['type' => 'string', 'enum' => ['wide_per_donor', 'long_delta'], 'default' => 'wide_per_donor'],
                    'aggregateDuplicates' => ['type' => 'string', 'enum' => ['mean', 'median', 'first'], 'default' => 'mean'],
                    'outcomeColumn' => ['type' => 'string', 'nullable' => true],
                    'carryMetadataColumns' => ['type' => 'array', 'items' => ['type' => 'string']],
                ], ['selectedFileID', 'subjectColumn', 'timeColumn'], [
                    'selectedFileID' => 1,
                    'subjectColumn' => 'donor_id',
                    'timeColumn' => 'visit_day',
                    'baselineLevel' => 'Day0',
                    'transformMode' => 'log2_fc',
                    'outputLayout' => 'wide_per_donor',
                ], 'Longitudinal derived dataset export parameters.'),
            ],
            'POST /plots/editing/batch/variance-audit' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Quantify batch and covariate variance (PVCA, PERMANOVA, confounding)',
                'description' => 'Computes PCA-weighted partial R^2 variance partitioning (PVCA-lite), marginal `vegan::adonis2` PERMANOVA pseudo-F/R^2/p, pairwise Cramer\'s V / Spearman / Kruskal-Wallis confounding checks, and an exploratory before-vs-after pure base-R ComBat/OLS preview.',
                'requestBody' => $this->jsonBody([
                    'selectedFileID' => ['type' => 'integer', 'minimum' => 1],
                    'factorColumns' => ['type' => 'array', 'items' => ['type' => 'string'], 'minItems' => 1, 'maxItems' => 8],
                    'batchColumn' => ['type' => 'string', 'nullable' => true],
                    'outcomeColumn' => ['type' => 'string', 'nullable' => true],
                    'featureColumns' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'preProcessDataset' => ['type' => 'array', 'items' => ['type' => 'string']],
                    'previewMethod' => ['type' => 'string', 'enum' => ['eb_combat', 'location_only', 'ols_residualize', 'combat_plus_ols'], 'default' => 'eb_combat'],
                    'permutations' => ['type' => 'integer', 'minimum' => 99, 'maximum' => 499, 'default' => 199],
                    'forceRefresh' => ['type' => 'boolean', 'default' => false],
                ], ['selectedFileID', 'factorColumns'], [
                    'selectedFileID' => 1,
                    'factorColumns' => ['plate', 'responder', 'sex'],
                    'batchColumn' => 'plate',
                    'outcomeColumn' => 'responder',
                    'previewMethod' => 'eb_combat',
                ], 'Batch variance partitioning configuration.'),
            ],
            'POST /plots/editing/cohort/export-csv' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Export lasso-selected cohort rows to CSV',
                'description' => 'Creates a formula-neutralized subsetted, annotated (`Cluster_Selection` / `lasso_cohort`), or dual A/B CSV artifact containing samples selected via interactive scatter or heatmap brushing.',
            ],
            'POST /plots/editing/cohort/inspect' => [
                'tag' => 'Discovery Plots (R)',
                'summary' => 'Compare lasso-selected cohort vs. background (or Cohort B)',
                'description' => 'Computes Wilcoxon rank-sum, Welch two-sample t-test (with BH FDR q, Cohen\'s d, meanDiff, log2FoldChange), mini volcano coordinates (`volcanoPoints`), and categorical chi-square / Fisher exact tests with Cramer\'s V between brushed samples and the rest of the cohort (`maxFeatures` up to 50). Returns `underpowered: true` cleanly when fewer than 3 samples occupy either group.',
            ],
            'GET /plots/model-interpretation/samples' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Scan holdout sample directory & model health for Model Interpretation',
                'description' => 'Loads selected trained models in R, ranks them by holdout performance, detects constant/degenerate stumps, and returns the holdout sample prediction directory and consensus feature catalog.',
                'parameters' => [
                    $this->qParam('resampleID', 'Dataset split (`resampleID`).', 'integer', true),
                    $this->qParam('modelsIDs', 'JSON-encoded array of trained model IDs (e.g. `[12,13,14]`).', 'string', true),
                    $this->qParam('settings', 'Optional JSON-encoded settings object (`targetClass`, `forceRefresh`).', 'string', false),
                ],
            ],
            'GET /plots/model-interpretation/render-plot' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Compute interactive & publication Model Interpretation profiles',
                'description' => 'Computes structured numerical profiles (1D PDP/ICE/c-ICE/ALE, Friedman H-statistic & 2D ALE/PDP surfaces, global permutation importance & decision-tree surrogate rules, and sample-level Shapley & LIME attributions) alongside publication SVG/PNG plots and neutralized CSV/RData export hashes across Classification, Regression, and Survival models.',
                'parameters' => [
                    $this->qParam('resampleID', 'Dataset split (`resampleID`).', 'integer', true),
                    $this->qParam('modelsIDs', 'JSON-encoded array of trained model IDs (e.g. `[12,13,14]`).', 'string', true),
                    $this->qParam('settings', 'JSON-encoded settings object (`analysisMode`: `effects`|`interactions`|`global`|`local`, `effectType`, `surfaceType`, `localMethod`, `sampleIds`, `displayVariableImportance`, styling options).', 'string', false),
                ],
            ],
            'POST /plots/exploration/predict-cohort' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Score an external validation cohort CSV',
                'description' => 'Applies one or more trained SIMON models (including any frozen train-only ComBat / OLS batch adjuster with zero-leakage passthrough on unseen batches, summarized in `batchAdjustmentReport`) to an external Workspace CSV cohort, aligning predictors and computing validation metrics when truth labels are provided.',
            ],
            'POST /plots/exploration/confounder-audit' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Audit model score independence from clinical covariates and confounders',
                'description' => 'Joins internal holdout predictions (via exact saved row index or verified split replay) or an external cohort prediction CSV with clinical covariates. Fits univariable and multivariable adjusted models (binomial GLM with `arm::bayesglm` separation fallback for classification, OLS with optional HC3 robust SEs for regression, or Cox PH with Schoenfeld global check for survival), plus nested incremental-value gain (Delta AUC DeLong / Delta R^2 F-test / Delta C-index), generalized VIF, score-vs-confounder proxy checks, stratified subgroup metrics, and a publication forest plot SVG/PNG.',
                'requestBody' => $this->jsonBody([
                    'action' => ['type' => 'string', 'enum' => ['covariates', 'audit'], 'default' => 'audit'],
                    'source' => ['type' => 'string', 'enum' => ['holdout', 'external'], 'default' => 'holdout'],
                    'resampleID' => ['type' => 'integer', 'minimum' => 1],
                    'modelID' => ['type' => 'integer', 'minimum' => 1],
                    'predictedObjectHash' => ['type' => 'string', 'description' => 'Temp artifact hash from `/plots/exploration/predict-cohort` when `source = external`.'],
                    'covariates' => ['type' => 'array', 'items' => ['type' => 'string'], 'maxItems' => 8],
                    'includePredictors' => ['type' => 'boolean', 'default' => false],
                    'scoreScale' => ['type' => 'string', 'enum' => ['sd', 'raw'], 'default' => 'sd'],
                    'positiveClass' => ['type' => 'string', 'nullable' => true],
                    'robustSE' => ['type' => 'boolean', 'default' => true],
                    'stratifyNumeric' => ['type' => 'string', 'enum' => ['median', 'tertile'], 'default' => 'median'],
                    'forceRefresh' => ['type' => 'boolean', 'default' => false],
                ], ['action'], [
                    'action' => 'audit',
                    'source' => 'holdout',
                    'resampleID' => 1,
                    'modelID' => 14,
                    'covariates' => ['age', 'sex', 'site'],
                    'scoreScale' => 'sd',
                ], 'Confounder independence audit payload.'),
            ],
            'POST /plots/exploration/permutation-chance' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Run permutation & small-sample chance test',
                'description' => 'Evaluates empirical permutation p-values and exact Combrisson-Jerbi chance-level performance intervals for classification, regression, or survival models (respecting donor grouping when configured).',
            ],
            'POST /plots/exploration/learning-curve' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Forecast model performance and required sample size (learning curve)',
                'description' => 'Runs repeated stratified (and donor-grouped when present) nested subsampling across increasing fractions of the dataset, fits a constrained inverse power-law E[M(N)] = a - b * N^(-c) with nonparametric bootstrap 95% confidence bands, compares against Combrisson-Jerbi exact chance curves (or regression/survival nulls), estimates minimum sample size N* for 80%/90% power, and outputs a ready-to-copy grant power statement plus SVG/PNG and CSV artifacts.',
                'requestBody' => $this->jsonBody([
                    'resampleID' => ['type' => 'integer', 'minimum' => 1],
                    'modelsIDs' => ['type' => 'array', 'items' => ['type' => 'integer'], 'minItems' => 1, 'maxItems' => 3],
                    'fractions' => ['type' => 'array', 'items' => ['type' => 'number']],
                    'repeats' => ['type' => 'integer', 'minimum' => 3, 'maximum' => 20, 'default' => 8],
                    'evalSplit' => ['type' => 'number', 'minimum' => 0.2, 'maximum' => 0.4, 'default' => 0.25],
                    'targetSizes' => ['type' => 'array', 'items' => ['type' => 'integer']],
                    'powerLevels' => ['type' => 'array', 'items' => ['type' => 'number']],
                    'alpha' => ['type' => 'number', 'enum' => [0.05, 0.01, 0.001], 'default' => 0.05],
                    'metric' => ['type' => 'string', 'enum' => ['auto', 'AUROC', 'Accuracy', 'BalancedAccuracy', 'R2', 'RMSE', 'CIndex'], 'default' => 'auto'],
                    'scaleMode' => ['type' => 'string', 'default' => 'center_scale'],
                    'seed' => ['type' => 'integer', 'default' => 1337],
                    'forceRefresh' => ['type' => 'boolean', 'default' => false],
                ], ['resampleID', 'modelsIDs'], [
                    'resampleID' => 1,
                    'modelsIDs' => [14],
                    'repeats' => 8,
                    'targetSizes' => [60, 100, 150, 200, 350, 500],
                    'alpha' => 0.05,
                ], 'Learning-curve power forecast configuration.'),
            ],
            'POST /plots/assistant/analyze' => [
                'tag' => 'AI Assistant',
                'summary' => 'Compute compact dataset statistics for the AI Assistant',
                'description' => 'Caller-scoped, read-only statistical summary endpoint invoked by the AI Assistant tool registry (supports `pca`, `summary`, `correlations`, `group_diff`, and `batch_variance` within a 12-second server time limit).',
                'requestBody' => $this->jsonBody([
                    'file_id' => ['type' => 'integer', 'minimum' => 1],
                    'action' => ['type' => 'string', 'enum' => ['pca', 'summary', 'correlations', 'group_diff', 'batch_variance']],
                    'params' => ['type' => 'object'],
                ], ['file_id', 'action'], [
                    'file_id' => 1,
                    'action' => 'batch_variance',
                    'params' => ['factor_columns' => ['plate', 'responder'], 'batch_column' => 'plate'],
                ], 'Compact assistant dataset analysis request.'),
            ],
            'POST /plots/exploration/variable-importance/consensus' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Compute signed consensus biomarkers, Pareto panel & BTM enrichment',
                'description' => 'Aggregates cross-model feature ranks with effect directionality, computes a compact Pareto biomarker signature, and tests Blood Transcriptional Module (BTM) enrichment on HGNC gene symbols.',
            ],
            'POST /plots/exploration/manuscript-report' => [
                'tag' => 'Exploration Plots (R)',
                'summary' => 'Generate TRIPOD+AI manuscript methods & results report',
                'description' => 'Builds a structured Markdown methods/results summary and TRIPOD+AI checklist populated directly from a completed SIMON queue.',
            ],

            // --- R Analysis ---
            'GET /analysis/other/available-packages' => [
                'tag' => 'Statistical Analysis (R)',
                'public' => true,
                'summary' => 'List installed R modeling packages on analysis worker',
                'description' => 'Reports R packages currently installed and loadable in the `pandora-analysis` Plumber environment.',
            ],
            'GET /analysis/other/sam/render-options' => [
                'tag' => 'Statistical Analysis (R)',
                'summary' => 'Fetch SAM differential expression configuration options',
            ],
            'GET /analysis/other/sam/render-plot' => [
                'tag' => 'Statistical Analysis (R)',
                'summary' => 'Run SAM differential expression analysis & render plot',
            ],
            'GET /analysis/other/predict/catboost/renderOptions' => [
                'tag' => 'Statistical Analysis (R)',
                'summary' => 'Fetch CatBoost modeling configuration options',
            ],
            'GET /analysis/other/predict/catboost/submit' => [
                'tag' => 'Statistical Analysis (R)',
                'summary' => 'Run CatBoost training & evaluation job',
            ],
        ];
    }
}
