<?php

namespace PANDORA\Helpers;

/**
 * Server-side integration service for an optional host-local (or operator-configured)
 * `agy-api` daemon exposing OpenAI-compatible chat completion and model endpoints.
 *
 * Configuration is strictly server-only (environment variables take precedence over
 * `default.security.*` in config.yml via Helpers::getSecurityConfig()) and is never
 * exposed to clients. Strictly PHP 7.3+ compatible.
 */
class AgyApiService
{
    public const DEFAULT_URL = 'http://127.0.0.1:8787';
    public const STATUS_CACHE_TTL = 10;
    public const THREAD_ID_PATTERN = '/^[A-Za-z0-9_-]{4,40}$/';
    public const MODEL_NAME_PATTERN = '/^[A-Za-z0-9._:\/-]{1,128}$/';

    /**
     * Validate and normalize an operator-configured HTTP(S) base URL.
     *
     * @param string $url
     * @return string Normalized URL without trailing slash, or empty string if invalid.
     */
    private static function normalizeBaseUrl(string $url): string
    {
        $trimmed = trim($url);
        if (
            $trimmed === '' ||
            strlen($trimmed) > 512 ||
            strpos($trimmed, "\0") !== false ||
            strpos($trimmed, "\r") !== false ||
            strpos($trimmed, "\n") !== false
        ) {
            return '';
        }

        $parts = parse_url($trimmed);
        if (!is_array($parts)) {
            return '';
        }

        $scheme = isset($parts['scheme']) ? strtolower((string) $parts['scheme']) : '';
        if ($scheme !== 'http' && $scheme !== 'https') {
            return '';
        }

        $host = isset($parts['host']) ? trim((string) $parts['host']) : '';
        if ($host === '') {
            return '';
        }

        return rtrim($trimmed, '/');
    }

    /**
     * Detect whether the `agy-api` executable is installed without invoking any shell commands.
     * When `agy_api_bin` is explicitly configured, only that exact path is checked (no fallback).
     *
     * @param string $configuredBin
     * @return array{installed: bool, matched_bin: string}
     */
    private static function detectBinary(string $configuredBin): array
    {
        if ($configuredBin !== '') {
            $ok = (strpos($configuredBin, "\0") === false)
                && @is_file($configuredBin)
                && @is_executable($configuredBin);
            return [
                'installed' => $ok,
                'matched_bin' => $ok ? $configuredBin : '',
            ];
        }

        $candidates = [
            '/usr/local/bin/agy-api',
            '/usr/bin/agy-api',
            '/opt/agy-api/agy-api',
        ];

        $pathEnv = getenv('PATH');
        if (!is_string($pathEnv) || trim($pathEnv) === '') {
            $pathEnv = (isset($_SERVER['PATH']) && is_string($_SERVER['PATH'])) ? $_SERVER['PATH'] : '';
        }

        if ($pathEnv !== '') {
            $dirs = explode(PATH_SEPARATOR, $pathEnv);
            foreach ($dirs as $dir) {
                $cleanDir = rtrim(trim($dir), '/');
                if ($cleanDir !== '' && strpos($cleanDir, "\0") === false) {
                    $candidates[] = $cleanDir . '/agy-api';
                }
            }
        }

        $seen = [];
        foreach ($candidates as $candidate) {
            if (isset($seen[$candidate])) {
                continue;
            }
            $seen[$candidate] = true;
            if (@is_file($candidate) && @is_executable($candidate)) {
                return [
                    'installed' => true,
                    'matched_bin' => $candidate,
                ];
            }
        }

        return [
            'installed' => false,
            'matched_bin' => '',
        ];
    }

    /**
     * Resolve internal server-only agy-api configuration.
     *
     * @return array
     */
    private static function resolveConfig(): array
    {
        $rawBin = Helpers::getSecurityConfig('agy_api_bin', '');
        $configuredBin = is_string($rawBin) ? trim($rawBin) : '';
        $binInfo = self::detectBinary($configuredBin);

        $rawSocket = Helpers::getSecurityConfig('agy_api_socket', '');
        $socket = (is_string($rawSocket) && strpos($rawSocket, "\0") === false) ? trim($rawSocket) : '';

        $rawUrl = Helpers::getSecurityConfig('agy_api_url', '');
        $configuredUrl = is_string($rawUrl) ? trim($rawUrl) : '';
        $normalizedConfiguredUrl = ($configuredUrl !== '') ? self::normalizeBaseUrl($configuredUrl) : '';

        if ($socket !== '') {
            $configuredRemote = true;
            $effectiveUrl = ($normalizedConfiguredUrl !== '') ? $normalizedConfiguredUrl : 'http://localhost';
        } elseif ($configuredUrl !== '') {
            $configuredRemote = ($normalizedConfiguredUrl !== '');
            $effectiveUrl = $normalizedConfiguredUrl;
        } else {
            $configuredRemote = false;
            $effectiveUrl = self::DEFAULT_URL;
        }

        $rawKey = Helpers::getSecurityConfig('agy_api_key', '');
        $apiKey = '';
        if (
            is_string($rawKey) &&
            strpos($rawKey, "\0") === false &&
            strpos($rawKey, "\r") === false &&
            strpos($rawKey, "\n") === false
        ) {
            $apiKey = trim($rawKey);
        }

        $rawAccess = Helpers::getSecurityConfig('agy_api_access', null);
        if ($rawAccess === null || (is_string($rawAccess) && trim($rawAccess) === '')) {
            $accessPolicy = 'all';
        } elseif (is_string($rawAccess)) {
            $lower = strtolower(trim($rawAccess));
            $accessPolicy = in_array($lower, ['all', 'admin', 'disabled'], true) ? $lower : 'disabled';
        } else {
            $accessPolicy = 'disabled';
        }

        return [
            'configured_bin' => $configuredBin,
            'matched_bin' => $binInfo['matched_bin'],
            'installed' => $binInfo['installed'],
            'configured_remote' => $configuredRemote,
            'socket' => $socket,
            'configured_url' => $configuredUrl,
            'effective_url' => $effectiveUrl,
            'api_key' => $apiKey,
            'has_key' => ($apiKey !== ''),
            'access_policy' => $accessPolicy,
        ];
    }

    /**
     * Return whether agy-api is either installed locally or explicitly configured remotely/via socket.
     *
     * @return bool
     */
    public static function isAvailable(): bool
    {
        $cfg = self::resolveConfig();
        return !empty($cfg['installed']) || !empty($cfg['configured_remote']);
    }

    /**
     * Check whether the configured server-side access policy allows the given user to use agy-api.
     *
     * @param array|null $user
     * @return bool
     */
    public static function isAllowedForUser(?array $user = null): bool
    {
        $cfg = self::resolveConfig();
        $policy = $cfg['access_policy'];

        if ($policy === 'disabled') {
            return false;
        }
        if ($policy === 'admin') {
            return is_array($user) && (int) ($user['account_type'] ?? 0) === 1;
        }
        return true;
    }

    /**
     * Check if a client-supplied thread identifier matches the allowed safe pattern.
     *
     * @param mixed $threadId
     * @return bool
     */
    public static function isValidThreadId($threadId): bool
    {
        return is_string($threadId) && preg_match(self::THREAD_ID_PATTERN, $threadId) === 1;
    }

    /**
     * Return a validated thread ID, generating a fresh random 16-hex identifier when invalid/absent.
     *
     * @param string|null $threadId
     * @return string
     */
    public static function normalizeThreadId(?string $threadId): string
    {
        if ($threadId !== null && self::isValidThreadId($threadId)) {
            return $threadId;
        }
        return bin2hex(random_bytes(8));
    }

    /**
     * Build a strictly user-namespaced session ID to prevent cross-user session collisions.
     *
     * @param int    $userId
     * @param string $threadId
     * @return string
     */
    public static function buildScopedSessionId(int $userId, string $threadId): string
    {
        return 'pandora-u' . $userId . '-' . self::normalizeThreadId($threadId);
    }

    /**
     * Build a concise safe label for a model entry.
     *
     * @param array  $item
     * @param string $fallbackId
     * @return string
     */
    private static function extractModelLabel(array $item, string $fallbackId): string
    {
        $raw = '';
        if (isset($item['label']) && is_string($item['label'])) {
            $raw = $item['label'];
        } elseif (isset($item['name']) && is_string($item['name'])) {
            $raw = $item['name'];
        }
        $clean = trim((string) preg_replace('/[\x00-\x1F\x7F]+/', ' ', $raw));
        if ($clean === '') {
            return $fallbackId;
        }
        if (strlen($clean) > 128) {
            return substr($clean, 0, 128);
        }
        return $clean;
    }

    /**
     * Sanitize an optional short upstream error message so host paths, URLs, PIDs,
     * secrets, and stack traces are never propagated to HTTP responses.
     *
     * @param mixed  $raw
     * @param string $fallback
     * @return string
     */
    private static function sanitizeErrorText($raw, string $fallback): string
    {
        if (!is_string($raw)) {
            return $fallback;
        }
        $clean = trim((string) preg_replace('/\s+/', ' ', $raw));
        if ($clean === '' || strlen($clean) > 160) {
            return $fallback;
        }
        if (preg_match('/[\/\\\\]|https?:|stack|trace|exception|bearer|token|secret|password|api[_-]?key|socket|\bpid\b/i', $clean)) {
            return $fallback;
        }
        return $clean;
    }

    /**
     * Check whether an upstream HTTP 400 error message indicates lack of image/vision support.
     *
     * @param mixed $raw
     * @return bool
     */
    public static function isVisionUnsupportedMessage($raw): bool
    {
        if (!is_string($raw) || $raw === '') {
            return false;
        }
        return preg_match('/(image|vision|multimodal|image_url).*(not support|unsupported|cannot|invalid|does not support|only text)/i', $raw) === 1
            || preg_match('/(does not support|unsupported).*(image|vision|multimodal)/i', $raw) === 1;
    }

    /**
     * Execute a bounded cURL JSON request against the server-configured agy-api endpoint.
     *
     * @param array         $cfg
     * @param string        $method
     * @param string        $path
     * @param string|null   $body
     * @param array         $extraHeaders
     * @param int           $connectTimeoutMs
     * @param int           $timeoutMs
     * @param callable|null $onProgress       Optional periodic callback (~7.5 s); return false to abort.
     * @param bool          $honorAbort       When true, abort promptly if client HTTP connection drops.
     * @return array{ok: bool, status: int, data: ?array, headers: array, error: string, error_code: string, latency_ms: int}
     */
    private static function request(
        array $cfg,
        string $method,
        string $path,
        ?string $body = null,
        array $extraHeaders = [],
        int $connectTimeoutMs = 800,
        int $timeoutMs = 1800,
        ?callable $onProgress = null,
        bool $honorAbort = false
    ): array {
        $startedAt = microtime(true);

        if (!function_exists('curl_init')) {
            return [
                'ok' => false,
                'status' => 0,
                'data' => null,
                'headers' => [],
                'error' => 'Server cURL extension is not available.',
                'error_code' => 'agy_api_error',
                'latency_ms' => 0,
            ];
        }

        if (empty($cfg['effective_url'])) {
            return [
                'ok' => false,
                'status' => 0,
                'data' => null,
                'headers' => [],
                'error' => 'Host agy-api endpoint configuration is invalid.',
                'error_code' => 'agy_api_unavailable',
                'latency_ms' => 0,
            ];
        }

        $targetUrl = $cfg['effective_url'] . '/' . ltrim($path, '/');
        $headers = ['Accept: application/json'];
        if (!empty($cfg['api_key'])) {
            $headers[] = 'Authorization: Bearer ' . $cfg['api_key'];
        }
        foreach ($extraHeaders as $h) {
            if (is_string($h) && $h !== '' && strpos($h, "\r") === false && strpos($h, "\n") === false && strpos($h, "\0") === false) {
                $headers[] = $h;
            }
        }

        $responseHeaders = [];
        $ch = curl_init();
        if ($ch === false) {
            return [
                'ok' => false,
                'status' => 0,
                'data' => null,
                'headers' => [],
                'error' => 'Unable to initialize request to host agy-api.',
                'error_code' => 'agy_api_error',
                'latency_ms' => 0,
            ];
        }

        $opts = [
            CURLOPT_URL => $targetUrl,
            CURLOPT_CUSTOMREQUEST => strtoupper($method),
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_HTTP_VERSION => CURL_HTTP_VERSION_1_1,
            CURLOPT_PROTOCOLS => CURLPROTO_HTTP | CURLPROTO_HTTPS,
            CURLOPT_REDIR_PROTOCOLS => 0,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_MAXREDIRS => 0,
            CURLOPT_CONNECTTIMEOUT_MS => max(100, $connectTimeoutMs),
            CURLOPT_TIMEOUT_MS => max(200, $timeoutMs),
            CURLOPT_SSL_VERIFYPEER => true,
            CURLOPT_SSL_VERIFYHOST => 2,
            CURLOPT_NOSIGNAL => true,
            CURLOPT_HEADERFUNCTION => function ($curlHandle, $headerLine) use (&$responseHeaders) {
                $len = strlen($headerLine);
                if (count($responseHeaders) < 64) {
                    $colonPos = strpos($headerLine, ':');
                    if ($colonPos !== false && $colonPos > 0) {
                        $name = strtolower(trim(substr($headerLine, 0, $colonPos)));
                        $value = trim(substr($headerLine, $colonPos + 1));
                        if ($name !== '' && strlen($name) <= 64 && strlen($value) <= 256) {
                            $responseHeaders[$name] = $value;
                        }
                    }
                }
                return $len;
            },
        ];

        if ($body !== null) {
            $opts[CURLOPT_POSTFIELDS] = $body;
        }
        if (!empty($cfg['socket'])) {
            $opts[CURLOPT_UNIX_SOCKET_PATH] = $cfg['socket'];
        }

        $aborted = false;
        if ($onProgress !== null || $honorAbort) {
            $lastTick = microtime(true);
            $opts[CURLOPT_NOPROGRESS] = false;
            $opts[CURLOPT_PROGRESSFUNCTION] = function ($curlHandle, $dlTotal, $dlNow, $ulTotal, $ulNow) use ($onProgress, &$lastTick, &$aborted) {
                if (function_exists('connection_aborted') && connection_aborted()) {
                    $aborted = true;
                    return 1;
                }
                if ($onProgress !== null) {
                    $now = microtime(true);
                    if (($now - $lastTick) >= 7.5) {
                        $lastTick = $now;
                        try {
                            $keepGoing = call_user_func($onProgress);
                            if ($keepGoing === false) {
                                $aborted = true;
                                return 1;
                            }
                        } catch (\Throwable $e) {
                            // Ignore transient progress listener failures so transfer completes cleanly.
                        }
                    }
                }
                return 0;
            };
        }

        curl_setopt_array($ch, $opts);
        $rawBody = curl_exec($ch);
        $errno = curl_errno($ch);
        $httpStatus = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);

        $latencyMs = (int) max(0, round((microtime(true) - $startedAt) * 1000));

        if ($aborted || $errno === 42 || (defined('CURLE_ABORTED_BY_CALLBACK') && $errno === CURLE_ABORTED_BY_CALLBACK)) {
            return [
                'ok' => false,
                'status' => 499,
                'data' => null,
                'headers' => [],
                'error' => 'Request cancelled.',
                'error_code' => 'request_cancelled',
                'latency_ms' => $latencyMs,
            ];
        }

        if ($rawBody === false || $errno !== 0) {
            $isTimeout = ($errno === CURLE_OPERATION_TIMEDOUT || $errno === 28);
            return [
                'ok' => false,
                'status' => 0,
                'data' => null,
                'headers' => $responseHeaders,
                'error' => $isTimeout
                    ? 'Host agy-api timed out before responding. Please try again.'
                    : 'Unable to connect to the host agy-api service.',
                'error_code' => $isTimeout ? 'agy_api_timeout' : 'agy_api_offline',
                'latency_ms' => $latencyMs,
            ];
        }

        $decoded = null;
        if (is_string($rawBody) && trim($rawBody) !== '') {
            $parsed = json_decode($rawBody, true);
            if (is_array($parsed)) {
                $decoded = $parsed;
            }
        }

        if ($httpStatus >= 200 && $httpStatus < 300) {
            return [
                'ok' => true,
                'status' => $httpStatus,
                'data' => $decoded,
                'headers' => $responseHeaders,
                'error' => '',
                'error_code' => '',
                'latency_ms' => $latencyMs,
            ];
        }

        $upstreamMsg = null;
        if (is_array($decoded)) {
            if (isset($decoded['error']) && is_array($decoded['error']) && isset($decoded['error']['message'])) {
                $upstreamMsg = $decoded['error']['message'];
            } elseif (isset($decoded['error']) && is_string($decoded['error'])) {
                $upstreamMsg = $decoded['error'];
            } elseif (isset($decoded['message']) && is_string($decoded['message'])) {
                $upstreamMsg = $decoded['message'];
            }
        }

        if ($httpStatus === 401 || $httpStatus === 403) {
            $errCode = 'agy_api_auth_error';
            $errMsg = 'Host agy-api rejected server authentication credentials.';
        } elseif ($httpStatus === 404) {
            $errCode = 'agy_api_not_found';
            $errMsg = 'Requested agy-api endpoint or model was not found.';
        } elseif ($httpStatus === 429) {
            $errCode = 'agy_api_rate_limited';
            $errMsg = 'Host agy-api is temporarily busy due to concurrency or rate limits. Please wait and try again.';
        } elseif ($httpStatus === 400 && self::isVisionUnsupportedMessage($upstreamMsg)) {
            $errCode = 'vision_unsupported';
            $errMsg = 'The selected model does not accept image attachments. Try removing the plot image or switching to a vision-capable model.';
        } elseif ($httpStatus === 400 || $httpStatus === 422) {
            $errCode = 'agy_api_bad_request';
            $errMsg = self::sanitizeErrorText($upstreamMsg, 'Host agy-api rejected the request.');
        } else {
            $errCode = 'agy_api_error';
            $errMsg = 'Host agy-api returned a server error. Please try again.';
        }

        return [
            'ok' => false,
            'status' => $httpStatus,
            'data' => null,
            'headers' => $responseHeaders,
            'error' => $errMsg,
            'error_code' => $errCode,
            'latency_ms' => $latencyMs,
        ];
    }

    /**
     * Compute the private per-configuration status cache file path inside the system temp directory.
     *
     * @param array $cfg
     * @return string
     */
    private static function getCacheFilePath(array $cfg): string
    {
        $ownerKey = function_exists('posix_geteuid') ? (string) @posix_geteuid() : (string) @get_current_user();
        $binKey = $cfg['configured_bin'] !== '' ? $cfg['configured_bin'] : $cfg['matched_bin'];
        $urlKey = $cfg['configured_url'] !== '' ? $cfg['configured_url'] : $cfg['effective_url'];
        $socketKey = $cfg['socket'];
        $hasKey = $cfg['has_key'] ? '1' : '0';

        $hash = hash('sha256', implode("\0", [$ownerKey, $binKey, $urlKey, $socketKey, $hasKey]));
        return rtrim(sys_get_temp_dir(), '/\\') . '/pandora_agy_api_status_' . $hash . '.json';
    }

    /**
     * Read cached sanitized probe metrics if fresh.
     *
     * @param string $cacheFile
     * @return array|null
     */
    private static function readProbeCache(string $cacheFile): ?array
    {
        if (@is_link($cacheFile) || !@is_file($cacheFile) || !@is_readable($cacheFile)) {
            return null;
        }
        $mtime = @filemtime($cacheFile);
        $now = time();
        if ($mtime === false || ($now - $mtime) < 0 || ($now - $mtime) >= self::STATUS_CACHE_TTL) {
            return null;
        }
        $raw = @file_get_contents($cacheFile);
        if (!is_string($raw) || $raw === '') {
            return null;
        }
        $decoded = json_decode($raw, true);
        if (!is_array($decoded) || !isset($decoded['running']) || !isset($decoded['models']) || !is_array($decoded['models'])) {
            return null;
        }
        return $decoded;
    }

    /**
     * Best-effort atomic write of the sanitized probe payload with 0600 permissions.
     *
     * @param string $cacheFile
     * @param array  $probe
     * @return void
     */
    private static function writeProbeCache(string $cacheFile, array $probe): void
    {
        if (@is_link($cacheFile)) {
            return;
        }
        $encoded = json_encode($probe, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (!is_string($encoded)) {
            return;
        }
        try {
            $suffix = bin2hex(random_bytes(6));
        } catch (\Throwable $e) {
            $suffix = (string) mt_rand(100000, 999999);
        }
        $tmpFile = $cacheFile . '.' . $suffix . '.tmp';
        $written = @file_put_contents($tmpFile, $encoded, LOCK_EX);
        if ($written !== false) {
            @chmod($tmpFile, 0600);
            if (!@rename($tmpFile, $cacheFile)) {
                @unlink($tmpFile);
            }
        } else {
            @unlink($tmpFile);
        }
    }

    /**
     * Probe /health and /v1/models and distill strictly sanitized fields.
     *
     * @param array $cfg
     * @return array
     */
    private static function probeDaemon(array $cfg): array
    {
        $probe = [
            'running' => false,
            'healthy_workers' => 0,
            'total_workers' => 0,
            'warm_sessions' => 0,
            'default_model' => '',
            'models' => [],
            'sandbox_mode' => '',
            'read_only' => false,
        ];

        $healthRes = self::request($cfg, 'GET', '/health', null, [], 800, 1800);
        if (!$healthRes['ok'] || !is_array($healthRes['data'])) {
            return $probe;
        }

        $health = $healthRes['data'];
        if (!isset($health['status']) && !isset($health['service']) && !isset($health['pool'])) {
            return $probe;
        }
        if (isset($health['status'])) {
            $statusStr = strtolower(trim((string) $health['status']));
            if (!in_array($statusStr, ['ok', 'healthy', 'ready'], true)) {
                return $probe;
            }
        }

        $probe['running'] = true;

        $pool = (isset($health['pool']) && is_array($health['pool'])) ? $health['pool'] : [];
        $probe['healthy_workers'] = isset($pool['healthy_workers'])
            ? max(0, (int) $pool['healthy_workers'])
            : (isset($health['healthy_workers']) ? max(0, (int) $health['healthy_workers']) : 0);
        $probe['total_workers'] = isset($pool['total_workers'])
            ? max(0, (int) $pool['total_workers'])
            : (isset($health['total_workers']) ? max(0, (int) $health['total_workers']) : 0);
        $probe['warm_sessions'] = isset($pool['warm_sessions'])
            ? max(0, (int) $pool['warm_sessions'])
            : (isset($health['warm_sessions']) ? max(0, (int) $health['warm_sessions']) : 0);

        $rawSandbox = '';
        $readOnly = false;
        if (isset($health['access_policy']) && is_array($health['access_policy'])) {
            $ap = $health['access_policy'];
            if (isset($ap['access_level']) && is_string($ap['access_level'])) {
                $rawSandbox = $ap['access_level'];
            } elseif (isset($ap['mode']) && is_string($ap['mode'])) {
                $rawSandbox = $ap['mode'];
            }
            if (
                array_key_exists('allow_write', $ap) &&
                !$ap['allow_write'] &&
                empty($ap['allow_shell']) &&
                empty($ap['allow_mcp_tools'])
            ) {
                $readOnly = true;
            }
        } elseif (isset($health['sandbox_mode']) && is_string($health['sandbox_mode'])) {
            $rawSandbox = $health['sandbox_mode'];
        } elseif (isset($health['access_policy']) && is_string($health['access_policy'])) {
            $rawSandbox = $health['access_policy'];
        }

        $cleanSandbox = trim($rawSandbox);
        if ($cleanSandbox !== '' && preg_match('/^[A-Za-z0-9._-]{1,48}$/', $cleanSandbox) === 1) {
            $probe['sandbox_mode'] = $cleanSandbox;
        }
        if (!empty($health['read_only']) || !empty($health['chat_only'])) {
            $readOnly = true;
        }
        $probe['read_only'] = $readOnly;

        $defaultModelCandidates = [];
        if (isset($health['default_model']) && is_string($health['default_model'])) {
            $defaultModelCandidates[] = $health['default_model'];
        }
        if (isset($pool['default_model']) && is_string($pool['default_model'])) {
            $defaultModelCandidates[] = $pool['default_model'];
        }

        $modelsRes = self::request($cfg, 'GET', '/v1/models', null, [], 800, 1800);
        if ($modelsRes['ok'] && is_array($modelsRes['data'])) {
            $modelsBody = $modelsRes['data'];
            if (isset($modelsBody['default_model']) && is_string($modelsBody['default_model'])) {
                $defaultModelCandidates[] = $modelsBody['default_model'];
            }
            $rawList = [];
            if (isset($modelsBody['data']) && is_array($modelsBody['data'])) {
                $rawList = $modelsBody['data'];
            } elseif (isset($modelsBody['models']) && is_array($modelsBody['models'])) {
                $rawList = $modelsBody['models'];
            }

            $models = [];
            $seenIds = [];
            foreach ($rawList as $item) {
                if (is_string($item)) {
                    $id = trim($item);
                    $label = $id;
                    $isDefault = false;
                } elseif (is_array($item) && isset($item['id']) && is_string($item['id'])) {
                    $id = trim($item['id']);
                    $label = self::extractModelLabel($item, $id);
                    $isDefault = !empty($item['default']) || !empty($item['is_default']);
                } else {
                    continue;
                }
                if ($id === '' || isset($seenIds[$id]) || preg_match(self::MODEL_NAME_PATTERN, $id) !== 1) {
                    continue;
                }
                $seenIds[$id] = true;
                $models[] = [
                    'id' => $id,
                    'label' => $label,
                ];
                if ($isDefault) {
                    $defaultModelCandidates[] = $id;
                }
            }
            $probe['models'] = $models;
        }

        foreach ($defaultModelCandidates as $candidateModel) {
            $trimmedModel = trim($candidateModel);
            if ($trimmedModel !== '' && preg_match(self::MODEL_NAME_PATTERN, $trimmedModel) === 1) {
                $probe['default_model'] = $trimmedModel;
                break;
            }
        }

        return $probe;
    }

    /**
     * Return sanitized availability, authorization, and live health metadata for host agy-api.
     *
     * @param bool       $forceRefresh Bypass the 10-second temp-file probe cache.
     * @param array|null $user         User row containing optional `account_type`.
     * @return array
     */
    public static function getStatus(bool $forceRefresh = false, ?array $user = null): array
    {
        $cfg = self::resolveConfig();
        $installed = (bool) $cfg['installed'];
        $configuredRemote = (bool) $cfg['configured_remote'];
        $available = $installed || $configuredRemote;
        $accessPolicy = (string) $cfg['access_policy'];

        if ($accessPolicy === 'disabled') {
            $allowedForUser = false;
        } elseif ($accessPolicy === 'admin') {
            $allowedForUser = is_array($user) && (int) ($user['account_type'] ?? 0) === 1;
        } else {
            $allowedForUser = true;
        }

        $result = [
            'installed' => $installed,
            'configured_remote' => $configuredRemote,
            'available' => $available,
            'allowed_for_user' => $allowedForUser,
            'access_policy' => $accessPolicy,
            'running' => false,
            'healthy_workers' => 0,
            'total_workers' => 0,
            'warm_sessions' => 0,
            'default_model' => '',
            'models' => [],
            'sandbox_mode' => '',
            'read_only' => false,
        ];

        // Do not probe loopback/remote sockets when unavailable or forbidden for this caller.
        if (!$available || !$allowedForUser) {
            return $result;
        }

        $cacheFile = self::getCacheFilePath($cfg);
        $probe = null;
        if (!$forceRefresh) {
            $probe = self::readProbeCache($cacheFile);
        }
        if ($probe === null) {
            $probe = self::probeDaemon($cfg);
            self::writeProbeCache($cacheFile, $probe);
        }

        $result['running'] = !empty($probe['running']);
        $result['healthy_workers'] = isset($probe['healthy_workers']) ? max(0, (int) $probe['healthy_workers']) : 0;
        $result['total_workers'] = isset($probe['total_workers']) ? max(0, (int) $probe['total_workers']) : 0;
        $result['warm_sessions'] = isset($probe['warm_sessions']) ? max(0, (int) $probe['warm_sessions']) : 0;
        $result['default_model'] = isset($probe['default_model']) && is_string($probe['default_model']) ? $probe['default_model'] : '';
        $result['models'] = isset($probe['models']) && is_array($probe['models']) ? $probe['models'] : [];
        $result['sandbox_mode'] = isset($probe['sandbox_mode']) && is_string($probe['sandbox_mode']) ? $probe['sandbox_mode'] : '';
        $result['read_only'] = !empty($probe['read_only']);

        // Operator-preferred default model (default.security.agy_api_model / PANDORA_AGY_API_MODEL),
        // applied only when the running daemon actually advertises it (or exposes no model list).
        $preferred = self::getConfiguredDefaultModel();
        if ($preferred !== '') {
            $advertised = empty($result['models']);
            foreach ($result['models'] as $entry) {
                $entryId = is_array($entry) ? (string) ($entry['id'] ?? '') : (is_string($entry) ? $entry : '');
                if ($entryId === $preferred) {
                    $advertised = true;
                    break;
                }
            }
            if ($advertised) {
                $result['default_model'] = $preferred;
            }
        }

        return $result;
    }

    /**
     * Operator-configured preferred agy-api model (empty when unset or invalid).
     *
     * @return string
     */
    public static function getConfiguredDefaultModel(): string
    {
        $raw = Helpers::getSecurityConfig('agy_api_model', '');
        if (!is_string($raw)) {
            return '';
        }
        $trimmed = trim($raw);
        if ($trimmed === '' || preg_match(self::MODEL_NAME_PATTERN, $trimmed) !== 1) {
            return '';
        }
        return $trimmed;
    }

    /**
     * Send an OpenAI-compatible chat completion JSON payload to agy-api.
     *
     * @param array         $payload
     * @param int           $timeoutSeconds
     * @param callable|null $onProgress     Optional periodic callback (~7.5 s); return false to abort.
     * @return array{ok: bool, status: int, data: ?array, headers: array, error: string, error_code: string, latency_ms: int}
     */
    public static function chatCompletion(array $payload, int $timeoutSeconds = 90, ?callable $onProgress = null): array
    {
        $cfg = self::resolveConfig();
        $boundedTimeout = max(5, min(180, $timeoutSeconds));

        $encoded = json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (!is_string($encoded)) {
            return [
                'ok' => false,
                'status' => 400,
                'data' => null,
                'headers' => [],
                'error' => 'Unable to serialize AI chat payload.',
                'error_code' => 'agy_api_bad_request',
                'latency_ms' => 0,
            ];
        }

        $extraHeaders = ['Content-Type: application/json'];
        if (isset($payload['session_id']) && is_string($payload['session_id'])) {
            $sid = trim((string) preg_replace('/[\r\n\0]+/', '', $payload['session_id']));
            if ($sid !== '') {
                $extraHeaders[] = 'X-Agy-Session-Id: ' . $sid;
            }
        }

        $res = self::request(
            $cfg,
            'POST',
            '/v1/chat/completions',
            $encoded,
            $extraHeaders,
            3000,
            $boundedTimeout * 1000,
            $onProgress,
            true
        );

        return [
            'ok' => $res['ok'],
            'status' => $res['status'],
            'data' => $res['data'],
            'headers' => $res['headers'],
            'error' => $res['error'],
            'error_code' => isset($res['error_code']) ? (string) $res['error_code'] : '',
            'latency_ms' => $res['latency_ms'],
        ];
    }

    /**
     * Delete a user-scoped warm session on agy-api.
     *
     * @param int    $userId
     * @param string $threadId
     * @return bool
     */
    public static function deleteSession(int $userId, string $threadId): bool
    {
        if ($userId <= 0 || !self::isValidThreadId($threadId)) {
            return false;
        }

        $cfg = self::resolveConfig();
        if (empty($cfg['installed']) && empty($cfg['configured_remote'])) {
            return false;
        }

        $scopedId = self::buildScopedSessionId($userId, $threadId);
        $res = self::request(
            $cfg,
            'DELETE',
            '/agy/sessions/' . rawurlencode($scopedId),
            null,
            [],
            1000,
            3000
        );

        return $res['ok'] || $res['status'] === 404;
    }
}
