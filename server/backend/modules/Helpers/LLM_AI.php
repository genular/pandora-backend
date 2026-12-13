<?php

/**
 * Provides a unified provider-aware interface to interact with either an external
 * OpenAI-compatible HTTPS API or a server-configured local `agy-api` daemon.
 */
namespace PANDORA\Helpers;

use \Monolog\Logger;
use \PANDORA\Helpers\AgyApiService as AgyApiService;
use \PANDORA\Helpers\Helpers as Helpers;

class LLM_AI {
    public const DEFAULT_API_MODEL = 'gpt-4o-mini-2024-07-18';
    public const DEFAULT_API_ENDPOINT = 'https://api.openai.com/v1/chat/completions';

    /** @var bool */
    private static $schemaEnsured = false;

    /**
     * Logger instance to log events and errors.
     * @var Logger
     */
    protected $logger;

    /** @var string */
    private $lastError = '';

    /** @var int */
    private $lastErrorStatus = 502;

    /** @var string */
    private $lastErrorCode = '';

    public $SYSTEM_PROMPT = "You are an expert machine learning assistant analyzing and comparing the performance of a single model based on training and testing metrics, with a primary focus on AUCROC. Your task is to provide a concise and detailed explanation of the model’s performance and generalization ability.

        Output your findings in Markdown (.MD) format where:
        1. Training AUCROC: Describe what the model’s AUCROC during training reveals about its learning quality, such as successful learning patterns or potential overfitting.
        2. Testing AUCROC: Explain what the AUCROC score on the testing set indicates about the model’s performance on unseen data, such as its generalization capacity.
        3. Comparison and Insights: Offer a comparison of training vs. testing AUCROC values to assess robustness, potential overfitting, or underfitting. Identify any signs of imbalance, and provide insights on whether adjustments may improve performance.

        Structure your response as follows:

        Summary:
        	A detailed comparison of training and testing AUCROC performance. Explanation should cover learning quality, generalization capability, and any observed overfitting or underfitting.
        Top models:
			Identify the top-performing models. Include insights on their performance and potential areas for improvement.
        
        Make sure to maintain accuracy and clarity, ensuring the explanation is easily understandable for readers with basic machine learning knowledge.";

    /**
     * Instance of Helpers for utility functions.
     * @var Helpers
     */
    protected $Helpers;

    /**
     * Initializes the LLM_AI helper class with necessary dependencies.
     *
     * @param Logger  $logger  Monolog logger instance for logging.
     * @param Helpers $Helpers Helpers instance for utility functions.
     */
    public function __construct(
        Logger $logger,
        Helpers $Helpers
    ) {
        $this->logger = $logger;
        $this->Helpers = $Helpers;
    }

    /**
     * Normalize an AI provider string to either 'agy_api' or 'api'.
     *
     * @param mixed $provider
     * @return string
     */
    public static function normalizeProvider($provider): string
    {
        if (is_string($provider) && strtolower(trim($provider)) === 'agy_api') {
            return 'agy_api';
        }
        return 'api';
    }

    /**
     * Validate a model identifier against the safe character and length policy.
     *
     * @param mixed $model
     * @return bool
     */
    public static function isValidModelName($model): bool
    {
        if (!is_string($model)) {
            return false;
        }
        $trimmed = trim($model);
        return $trimmed !== '' && preg_match(AgyApiService::MODEL_NAME_PATTERN, $trimmed) === 1;
    }

    /**
     * Reset the per-process schema check flag (primarily for automated tests).
     *
     * @return void
     */
    public static function resetSchemaCache(): void
    {
        self::$schemaEnsured = false;
    }

    /**
     * Idempotently ensure users_details contains llm_provider and llm_model columns.
     *
     * @param \PDO|object $database PDO instance or Medoo wrapper exposing ->pdo.
     * @return void
     */
    public static function ensureSchema($database): void
    {
        if (self::$schemaEnsured) {
            return;
        }

        $pdo = null;
        if ($database instanceof \PDO) {
            $pdo = $database;
        } elseif (is_object($database) && isset($database->pdo) && $database->pdo instanceof \PDO) {
            $pdo = $database->pdo;
        }
        if ($pdo === null) {
            return;
        }

        $allOk = true;

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_details'
                  AND COLUMN_NAME = 'llm_provider'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec("ALTER TABLE users_details ADD COLUMN llm_provider VARCHAR(32) NULL DEFAULT 'api' COMMENT 'AI provider (api or agy_api)' AFTER llm_api_endpoint");
            }
        } catch (\Throwable $e) {
            $allOk = false;
            error_log('LLM_AI::ensureSchema (users_details.llm_provider): ' . $e->getMessage());
        }

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_details'
                  AND COLUMN_NAME = 'llm_model'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec("ALTER TABLE users_details ADD COLUMN llm_model VARCHAR(128) NULL DEFAULT NULL COMMENT 'Preferred AI model identifier' AFTER llm_provider");
            }
        } catch (\Throwable $e) {
            $allOk = false;
            error_log('LLM_AI::ensureSchema (users_details.llm_model): ' . $e->getMessage());
        }

        if ($allOk) {
            self::$schemaEnsured = true;
        }
    }

    /**
     * Return the sanitized error message from the last failed chat() / get() call.
     *
     * @return string
     */
    public function getLastError(): string
    {
        return $this->lastError;
    }

    /**
     * Return the suggested HTTP status code for the last failed chat() / get() call.
     *
     * @return int
     */
    public function getLastErrorStatus(): int
    {
        return $this->lastErrorStatus;
    }

    /**
     * Return the machine-readable error code for the last failed chat() / get() call.
     *
     * @return string
     */
    public function getLastErrorCode(): string
    {
        return $this->lastErrorCode;
    }

    /**
     * Record sanitized failure details for callers.
     *
     * @param int    $status
     * @param string $code
     * @param string $message
     * @return null
     */
    private function fail(int $status, string $code, string $message)
    {
        $this->lastErrorStatus = $status;
        $this->lastErrorCode = $code;
        $this->lastError = $message;
        return null;
    }

    /**
     * Extract text reply content from an OpenAI-compatible chat completion JSON body.
     *
     * @param array|null $data
     * @return string
     */
    private static function extractReplyText(?array $data): string
    {
        if (!is_array($data) || !isset($data['choices']) || !is_array($data['choices']) || empty($data['choices'][0])) {
            return '';
        }
        $choice = $data['choices'][0];
        if (!is_array($choice) || !isset($choice['message']) || !is_array($choice['message'])) {
            return '';
        }
        $content = isset($choice['message']['content']) ? $choice['message']['content'] : null;
        if (is_string($content)) {
            return trim($content);
        }
        if (is_array($content)) {
            $parts = [];
            foreach ($content as $part) {
                if (is_string($part) && trim($part) !== '') {
                    $parts[] = $part;
                } elseif (is_array($part) && isset($part['text']) && is_string($part['text']) && trim($part['text']) !== '') {
                    $parts[] = $part['text'];
                }
            }
            return trim(implode("\n", $parts));
        }
        return '';
    }

    /**
     * Extract sanitized integer token usage counts when provided by upstream.
     *
     * @param array|null $data
     * @return array|null
     */
    private static function extractUsage(?array $data): ?array
    {
        if (!is_array($data) || !isset($data['usage']) || !is_array($data['usage'])) {
            return null;
        }
        $usage = [];
        foreach (['prompt_tokens', 'completion_tokens', 'total_tokens'] as $field) {
            if (isset($data['usage'][$field]) && is_numeric($data['usage'][$field])) {
                $usage[$field] = max(0, (int) $data['usage'][$field]);
            }
        }
        return !empty($usage) ? $usage : null;
    }

    /**
     * Append /chat/completions to a validated base endpoint URL unless already present.
     *
     * @param string $endpoint
     * @return string
     */
    private static function normalizeChatCompletionsUrl(string $endpoint): string
    {
        $trimmed = trim($endpoint);
        $query = '';
        $qPos = strpos($trimmed, '?');
        if ($qPos !== false) {
            $query = substr($trimmed, $qPos);
            $trimmed = substr($trimmed, 0, $qPos);
        }
        $base = rtrim($trimmed, '/');
        if (preg_match('#/chat/completions$#i', $base) !== 1) {
            $base .= '/chat/completions';
        }
        return $base . $query;
    }

    /**
     * Execute an OpenAI-compatible multi-turn chat completion using either `agy_api`
     * or an external user-configured HTTPS API provider.
     *
     * @param array $messages    List of role/content message objects.
     * @param array $userDetails Resolved account row (account_type, llm_provider, llm_model, llm_api_endpoint, decrypted llm_api_key).
     * @param array $options     Optional overrides: provider, model, api_key, endpoint, thread_id, user_id, timeout, max_tokens, on_progress.
     * @return array|null        Normalized reply payload or null on error (inspect getLastError*()).
     */
    public function chat(array $messages, array $userDetails = [], array $options = []): ?array
    {
        $this->lastError = '';
        $this->lastErrorStatus = 200;
        $this->lastErrorCode = '';

        $onProgress = (isset($options['on_progress']) && is_callable($options['on_progress']))
            ? $options['on_progress']
            : null;

        $rawProvider = array_key_exists('provider', $options)
            ? $options['provider']
            : (isset($userDetails['llm_provider']) ? $userDetails['llm_provider'] : 'api');
        $provider = self::normalizeProvider($rawProvider);

        $timeout = isset($options['timeout']) ? (int) $options['timeout'] : 90;
        if ($timeout < 5) {
            $timeout = 5;
        } elseif ($timeout > 180) {
            $timeout = 180;
        }

        $maxTokens = null;
        if (isset($options['max_tokens']) && is_numeric($options['max_tokens']) && (int) $options['max_tokens'] > 0) {
            $maxTokens = min(16384, (int) $options['max_tokens']);
        }

        $modelOverride = '';
        if (array_key_exists('model', $options) && $options['model'] !== null && $options['model'] !== '') {
            if (!self::isValidModelName($options['model'])) {
                return $this->fail(400, 'invalid_model', 'Invalid AI model name.');
            }
            $modelOverride = trim((string) $options['model']);
        }

        $savedModel = '';
        if (isset($userDetails['llm_model']) && self::isValidModelName($userDetails['llm_model'])) {
            $savedModel = trim((string) $userDetails['llm_model']);
        }

        $userId = isset($options['user_id'])
            ? (int) $options['user_id']
            : (isset($userDetails['id']) ? (int) $userDetails['id'] : (isset($userDetails['user_id']) ? (int) $userDetails['user_id'] : 0));

        $threadId = '';
        if (isset($options['thread_id']) && is_string($options['thread_id']) && trim($options['thread_id']) !== '') {
            $threadId = AgyApiService::normalizeThreadId(trim($options['thread_id']));
        }

        if ($provider === 'agy_api') {
            $status = AgyApiService::getStatus(false, $userDetails);
            if (empty($status['allowed_for_user'])) {
                return $this->fail(403, 'agy_api_forbidden', 'Access to the host agy-api provider is restricted by server policy.');
            }
            if (empty($status['available'])) {
                return $this->fail(503, 'agy_api_unavailable', 'Host agy-api is not available on this server. Add an external API key in Account Settings.');
            }
            if (empty($status['running'])) {
                $status = AgyApiService::getStatus(true, $userDetails);
                if (empty($status['running'])) {
                    return $this->fail(503, 'agy_api_offline', 'Host agy-api is installed but currently offline. Start agy-api.service or switch to an external API provider in Account Settings.');
                }
            }

            $requestedModel = ($modelOverride !== '') ? $modelOverride : $savedModel;
            if ($requestedModel === '' && isset($status['default_model']) && is_string($status['default_model']) && self::isValidModelName($status['default_model'])) {
                $requestedModel = trim($status['default_model']);
            }
            $payload = [
                'messages' => $messages,
            ];
            if ($requestedModel !== '') {
                $payload['model'] = $requestedModel;
            }
            if ($maxTokens !== null) {
                $payload['max_tokens'] = $maxTokens;
            }
            if ($userId > 0 && $threadId !== '') {
                $payload['session_id'] = AgyApiService::buildScopedSessionId($userId, $threadId);
            }

            $res = AgyApiService::chatCompletion($payload, $timeout, $onProgress);
            if (empty($res['ok'])) {
                $upStatus = (int) ($res['status'] ?? 0);
                $upCode = isset($res['error_code']) ? (string) $res['error_code'] : '';
                if ($upStatus === 499 || $upCode === 'request_cancelled') {
                    return $this->fail(499, 'request_cancelled', 'Request cancelled.');
                }
                if ($upStatus === 0) {
                    $isTimeout = stripos((string) ($res['error'] ?? ''), 'timed out') !== false;
                    return $this->fail(
                        503,
                        $isTimeout ? 'agy_api_timeout' : 'agy_api_offline',
                        !empty($res['error']) ? (string) $res['error'] : 'Unable to reach host agy-api service.'
                    );
                }
                if ($upStatus === 429) {
                    return $this->fail(429, 'agy_api_rate_limited', (string) $res['error']);
                }
                if ($upStatus === 400 && ($upCode === 'vision_unsupported' || AgyApiService::isVisionUnsupportedMessage($res['error'] ?? ''))) {
                    return $this->fail(
                        400,
                        'vision_unsupported',
                        'The selected model does not accept image attachments. Try removing the plot image or switching to a vision-capable model.'
                    );
                }
                if ($upStatus === 400 || $upStatus === 422) {
                    return $this->fail(400, 'agy_api_bad_request', (string) $res['error']);
                }
                if ($upStatus === 401 || $upStatus === 403) {
                    return $this->fail(502, 'agy_api_auth_error', (string) $res['error']);
                }
                $this->logger->warning('LLM_AI agy_api completion failed with HTTP status ' . $upStatus);
                return $this->fail(502, 'agy_api_error', !empty($res['error']) ? (string) $res['error'] : 'Host agy-api returned an unexpected error.');
            }

            $data = is_array($res['data']) ? $res['data'] : null;
            $reply = self::extractReplyText($data);
            if ($reply === '') {
                return $this->fail(502, 'empty_response', 'Host agy-api returned an empty response. Please try again.');
            }

            $resolvedModel = (is_array($data) && isset($data['model']) && is_string($data['model']) && trim($data['model']) !== '')
                ? trim($data['model'])
                : ($requestedModel !== '' ? $requestedModel : (string) ($status['default_model'] ?? ''));

            $cacheHeader = '';
            if (isset($res['headers']) && is_array($res['headers']) && isset($res['headers']['x-agy-session-cache'])) {
                $candidateCache = strtoupper(trim((string) $res['headers']['x-agy-session-cache']));
                if (preg_match('/^[A-Z0-9_-]{1,32}$/', $candidateCache) === 1) {
                    $cacheHeader = $candidateCache;
                }
            }

            return [
                'reply' => $reply,
                'provider' => 'agy_api',
                'model' => $resolvedModel,
                'thread_id' => $threadId,
                'session_cache' => $cacheHeader,
                'usage' => self::extractUsage($data),
                'latency_ms' => isset($res['latency_ms']) ? max(0, (int) $res['latency_ms']) : 0,
            ];
        }

        // External OpenAI-compatible HTTPS API provider
        $apiKey = '';
        if (isset($options['api_key']) && is_string($options['api_key']) && trim($options['api_key']) !== '') {
            $apiKey = trim($options['api_key']);
        } elseif (isset($userDetails['llm_api_key']) && is_string($userDetails['llm_api_key']) && trim($userDetails['llm_api_key']) !== '') {
            $apiKey = trim($userDetails['llm_api_key']);
        }

        if ($apiKey === '' || strpos($apiKey, "\r") !== false || strpos($apiKey, "\n") !== false || strpos($apiKey, "\0") !== false) {
            return $this->fail(400, 'llm_not_configured', 'No AI provider is configured. Add an API key in Account Settings.');
        }

        $rawEndpoint = array_key_exists('endpoint', $options)
            ? trim((string) $options['endpoint'])
            : (isset($userDetails['llm_api_endpoint']) && is_string($userDetails['llm_api_endpoint']) ? trim($userDetails['llm_api_endpoint']) : '');

        if ($rawEndpoint === '') {
            $targetUrl = self::DEFAULT_API_ENDPOINT;
        } else {
            if (!Helpers::validateExternalHttpsUrl($rawEndpoint)) {
                return $this->fail(400, 'invalid_endpoint', 'LLM API endpoint must be a valid public HTTPS URL.');
            }
            $targetUrl = self::normalizeChatCompletionsUrl($rawEndpoint);
        }

        $requestedModel = ($modelOverride !== '')
            ? $modelOverride
            : ($savedModel !== '' ? $savedModel : self::DEFAULT_API_MODEL);

        $payload = [
            'model' => $requestedModel,
            'messages' => $messages,
        ];
        if ($maxTokens !== null) {
            $payload['max_tokens'] = $maxTokens;
        }

        $encoded = json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if (!is_string($encoded)) {
            return $this->fail(400, 'invalid_payload', 'Unable to serialize AI request payload.');
        }

        if (!function_exists('curl_init')) {
            return $this->fail(502, 'curl_unavailable', 'Server cURL extension is required for external AI requests.');
        }

        $startedAt = microtime(true);
        $ch = curl_init();
        if ($ch === false) {
            return $this->fail(502, 'connection_error', 'Unable to initialize external AI API request.');
        }

        $aborted = false;
        $lastTick = microtime(true);

        curl_setopt_array($ch, [
            CURLOPT_URL => $targetUrl,
            CURLOPT_POST => true,
            CURLOPT_POSTFIELDS => $encoded,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_HTTPHEADER => [
                'Content-Type: application/json',
                'Accept: application/json',
                'Authorization: Bearer ' . $apiKey,
            ],
            CURLOPT_PROTOCOLS => CURLPROTO_HTTPS,
            CURLOPT_REDIR_PROTOCOLS => 0,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_MAXREDIRS => 0,
            CURLOPT_SSL_VERIFYPEER => true,
            CURLOPT_SSL_VERIFYHOST => 2,
            CURLOPT_CONNECTTIMEOUT => 10,
            CURLOPT_TIMEOUT => $timeout,
            CURLOPT_NOSIGNAL => true,
            CURLOPT_NOPROGRESS => false,
            CURLOPT_PROGRESSFUNCTION => function ($curlHandle, $dlTotal, $dlNow, $ulTotal, $ulNow) use ($onProgress, &$lastTick, &$aborted) {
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
            },
        ]);

        $rawBody = curl_exec($ch);
        $errno = curl_errno($ch);
        $httpStatus = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);

        $latencyMs = (int) max(0, round((microtime(true) - $startedAt) * 1000));

        if ($aborted || $errno === 42 || (defined('CURLE_ABORTED_BY_CALLBACK') && $errno === CURLE_ABORTED_BY_CALLBACK)) {
            return $this->fail(499, 'request_cancelled', 'Request cancelled.');
        }

        if ($rawBody === false || $errno !== 0) {
            $isTimeout = ($errno === CURLE_OPERATION_TIMEDOUT || $errno === 28);
            $this->logger->warning('LLM_AI external API transport failed with curl errno ' . $errno);
            return $this->fail(
                $isTimeout ? 503 : 502,
                $isTimeout ? 'timeout' : 'connection_error',
                $isTimeout
                    ? 'The external AI API timed out before responding. Please try again.'
                    : 'Unable to reach the configured external AI API endpoint.'
            );
        }

        if ($httpStatus < 200 || $httpStatus >= 300) {
            $this->logger->warning('LLM_AI external API returned HTTP status ' . $httpStatus);
            if ($httpStatus === 401) {
                return $this->fail(502, 'upstream_auth_error', 'External AI API rejected the configured API key (HTTP 401). Please verify it in Account Settings.');
            }
            if ($httpStatus === 403) {
                return $this->fail(502, 'upstream_forbidden', 'External AI API denied access for the configured credentials or model (HTTP 403).');
            }
            if ($httpStatus === 404) {
                return $this->fail(502, 'upstream_not_found', 'External AI API endpoint or model was not found (HTTP 404). Verify your settings in Account Settings.');
            }
            if ($httpStatus === 429) {
                return $this->fail(429, 'upstream_rate_limited', 'External AI API rate limit or quota exceeded (HTTP 429). Please wait and try again.');
            }
            if ($httpStatus === 400 || $httpStatus === 422) {
                if ($httpStatus === 400 && is_string($rawBody) && trim($rawBody) !== '') {
                    $errDecoded = json_decode($rawBody, true);
                    $upstreamMsg = '';
                    if (is_array($errDecoded)) {
                        if (isset($errDecoded['error']) && is_array($errDecoded['error']) && isset($errDecoded['error']['message']) && is_string($errDecoded['error']['message'])) {
                            $upstreamMsg = $errDecoded['error']['message'];
                        } elseif (isset($errDecoded['error']) && is_string($errDecoded['error'])) {
                            $upstreamMsg = $errDecoded['error'];
                        } elseif (isset($errDecoded['message']) && is_string($errDecoded['message'])) {
                            $upstreamMsg = $errDecoded['message'];
                        }
                    }
                    if (AgyApiService::isVisionUnsupportedMessage($upstreamMsg)) {
                        return $this->fail(
                            400,
                            'vision_unsupported',
                            'The selected model does not accept image attachments. Try removing the plot image or switching to a vision-capable model.'
                        );
                    }
                }
                return $this->fail(400, 'upstream_bad_request', 'External AI API rejected the request. Check the selected model and input format.');
            }
            return $this->fail(502, 'upstream_server_error', 'External AI API returned a temporary server error. Please try again.');
        }

        $data = is_string($rawBody) ? json_decode($rawBody, true) : null;
        if (!is_array($data)) {
            return $this->fail(502, 'invalid_upstream_response', 'External AI API returned an unexpected response format.');
        }

        $reply = self::extractReplyText($data);
        if ($reply === '') {
            return $this->fail(502, 'empty_response', 'External AI API returned an empty response. Please try again.');
        }

        $resolvedModel = (isset($data['model']) && is_string($data['model']) && trim($data['model']) !== '')
            ? trim($data['model'])
            : $requestedModel;

        return [
            'reply' => $reply,
            'provider' => 'api',
            'model' => $resolvedModel,
            'thread_id' => $threadId,
            'session_cache' => '',
            'usage' => self::extractUsage($data),
            'latency_ms' => $latencyMs,
        ];
    }

    /**
     * Generates a single-turn response from the user's configured AI provider based on a prompt
     * and optional base64-encoded PNG (or image data URL) attachments.
     *
     * @param string $prompt      The user's input prompt to which the AI should respond.
     * @param array  $images      Optional array of raw base64 PNG strings or valid image data URLs.
     * @param string $open_ai_key Optional API key override for external OpenAI-compatible mode.
     * @param array  $options     Optional chat context/overrides (system_prompt, user_details, provider, model, endpoint, timeout, max_tokens, thread_id, user_id).
     * @return string|false       The generated response text, or false on error (inspect getLastError()).
     */
    public function get($prompt = '', $images = [], $open_ai_key = '', array $options = [])
    {
        $systemPrompt = (isset($options['system_prompt']) && is_string($options['system_prompt']))
            ? $options['system_prompt']
            : $this->SYSTEM_PROMPT;

        $imageParts = [];
        if (is_array($images)) {
            foreach ($images as $image) {
                if (!is_string($image)) {
                    continue;
                }
                $trimmedImg = trim($image);
                if ($trimmedImg === '') {
                    continue;
                }
                if (preg_match('/^data:image\/(png|jpeg|jpg|webp);base64,[A-Za-z0-9+\/=\r\n]+$/i', $trimmedImg) === 1) {
                    $dataUrl = $trimmedImg;
                } else {
                    $dataUrl = 'data:image/png;base64,' . $trimmedImg;
                }
                $imageParts[] = [
                    'type' => 'image_url',
                    'image_url' => [
                        'url' => $dataUrl,
                    ],
                ];
            }
        }

        if (empty($imageParts)) {
            $userContent = (string) $prompt;
        } else {
            $userContent = array_merge(
                [
                    [
                        'type' => 'text',
                        'text' => (string) $prompt,
                    ],
                ],
                $imageParts
            );
        }

        $messages = [
            [
                'role' => 'system',
                'content' => $systemPrompt,
            ],
            [
                'role' => 'user',
                'content' => $userContent,
            ],
        ];

        $userDetails = (isset($options['user_details']) && is_array($options['user_details']))
            ? $options['user_details']
            : [];

        $chatOptions = [
            'max_tokens' => isset($options['max_tokens']) ? (int) $options['max_tokens'] : 5000,
        ];
        if (is_string($open_ai_key) && trim($open_ai_key) !== '') {
            $chatOptions['api_key'] = trim($open_ai_key);
        }
        foreach (['provider', 'model', 'endpoint', 'timeout', 'thread_id', 'user_id'] as $optKey) {
            if (array_key_exists($optKey, $options)) {
                $chatOptions[$optKey] = $options[$optKey];
            }
        }

        $result = $this->chat($messages, $userDetails, $chatOptions);
        if (!is_array($result) || !isset($result['reply'])) {
            return false;
        }

        return (string) $result['reply'];
    }
}
