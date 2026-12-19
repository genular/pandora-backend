<?php

namespace PANDORA\System;

use PANDORA\Helpers\Helpers;

/**
 * Self-hosted authentication security service providing idempotent schema
 * migration, trusted-proxy-aware client IP resolution, rolling-window
 * MariaDB/MySQL rate limiting & progressive lockout, and pure-PHP vector
 * stroke-path SVG CAPTCHA challenges (zero external APIs, zero Redis,
 * zero ext-gd, strictly PHP 7.3+ compatible).
 */
class AuthSecurityService
{
    const CAPTCHA_ALPHABET = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    const CAPTCHA_LENGTH = 6;
    const CAPTCHA_TTL_SECONDS = 300;
    const WINDOW_STANDARD = 900;
    const WINDOW_REGISTER_SUCCESS = 3600;

    /** @var \PDO */
    private $pdo;

    /** @var bool */
    private static $schemaEnsured = false;

    /** @var array|null */
    private static $glyphPaths = null;

    /**
     * @param \PDO|object $database PDO instance or Medoo wrapper exposing ->pdo
     */
    public function __construct($database)
    {
        if ($database instanceof \PDO) {
            $this->pdo = $database;
        } elseif (is_object($database) && isset($database->pdo) && $database->pdo instanceof \PDO) {
            $this->pdo = $database->pdo;
        } else {
            throw new \InvalidArgumentException('AuthSecurityService requires a PDO or Medoo database instance.');
        }

        self::ensureSchema($this->pdo);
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
     * Check whether a DDL exception represents a benign concurrent race
     * (MySQL/MariaDB 1060 Duplicate column name or 1061 Duplicate key name).
     *
     * @param \Throwable $e
     * @return bool
     */
    private static function isBenignConcurrentDdlRace(\Throwable $e): bool
    {
        if ($e instanceof \PDOException && isset($e->errorInfo[1])) {
            $driverCode = (int) $e->errorInfo[1];
            if ($driverCode === 1060 || $driverCode === 1061) {
                return true;
            }
        }
        return preg_match('/\b106[01]\b|Duplicate (column|key) name/i', $e->getMessage()) === 1;
    }

    /**
     * Idempotently apply auth-related schema upgrades using portable
     * INFORMATION_SCHEMA queries compatible with MariaDB and MySQL 5.7/8.0.
     * DDL errors (e.g., restricted DB users on already-migrated databases) are
     * logged rather than thrown so auth endpoints stay available.
     *
     * @param \PDO $pdo
     * @return void
     */
    public static function ensureSchema(\PDO $pdo): void
    {
        if (self::$schemaEnsured) {
            return;
        }

        try {
            $stmt = $pdo->query("
                SELECT CHARACTER_MAXIMUM_LENGTH
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users'
                  AND COLUMN_NAME = 'password'
                LIMIT 1
            ");
            if ($stmt !== false) {
                $len = $stmt->fetchColumn();
                if ($len !== false && $len !== null && (int) $len < 255) {
                    $pdo->exec('ALTER TABLE users MODIFY COLUMN password VARCHAR(255) NULL DEFAULT NULL');
                }
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users.password): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT CHARACTER_MAXIMUM_LENGTH
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_details'
                  AND COLUMN_NAME = 'llm_api_key'
                LIMIT 1
            ");
            if ($stmt !== false) {
                $len = $stmt->fetchColumn();
                if ($len !== false && $len !== null && (int) $len < 1024) {
                    $pdo->exec('ALTER TABLE users_details MODIFY COLUMN llm_api_key TEXT NULL DEFAULT NULL');
                }
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users_details.llm_api_key): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_sessions'
                  AND COLUMN_NAME = 'last_seen'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec('ALTER TABLE users_sessions ADD COLUMN last_seen DATETIME NULL DEFAULT NULL');
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users_sessions.last_seen): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_sessions'
                  AND COLUMN_NAME = 'expires_at'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec('ALTER TABLE users_sessions ADD COLUMN expires_at DATETIME NULL DEFAULT NULL');
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users_sessions.expires_at): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.STATISTICS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_sessions'
                  AND INDEX_NAME = 'idx_users_sessions_uid_expires'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec('ALTER TABLE users_sessions ADD INDEX idx_users_sessions_uid_expires (uid, expires_at)');
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (idx_users_sessions_uid_expires): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT CHARACTER_MAXIMUM_LENGTH
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_sessions'
                  AND COLUMN_NAME = 'session'
                LIMIT 1
            ");
            if ($stmt !== false) {
                $len = $stmt->fetchColumn();
                if ($len !== false && $len !== null && (int) $len < 128) {
                    $pdo->exec('ALTER TABLE users_sessions MODIFY COLUMN session VARCHAR(128) NULL DEFAULT NULL');
                }
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users_sessions.session): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT CHARACTER_MAXIMUM_LENGTH
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users_details'
                  AND COLUMN_NAME = 'registration_key'
                LIMIT 1
            ");
            if ($stmt !== false) {
                $len = $stmt->fetchColumn();
                if ($len !== false && $len !== null && (int) $len < 128) {
                    $pdo->exec('ALTER TABLE users_details MODIFY COLUMN registration_key VARCHAR(128) NULL DEFAULT NULL');
                }
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users_details.registration_key): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT CHARACTER_MAXIMUM_LENGTH
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users'
                  AND COLUMN_NAME = 'validation_hash'
                LIMIT 1
            ");
            if ($stmt !== false) {
                $len = $stmt->fetchColumn();
                if ($len !== false && $len !== null && (int) $len < 128) {
                    $pdo->exec('ALTER TABLE users MODIFY COLUMN validation_hash VARCHAR(128) NULL DEFAULT NULL');
                }
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users.validation_hash): ' . $e->getMessage());
            }
        }

        try {
            $stmt = $pdo->query("
                SELECT COUNT(*)
                FROM INFORMATION_SCHEMA.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE()
                  AND TABLE_NAME = 'users'
                  AND COLUMN_NAME = 'validation_hash_expires_at'
            ");
            if ($stmt !== false && (int) $stmt->fetchColumn() === 0) {
                $pdo->exec('ALTER TABLE users ADD COLUMN validation_hash_expires_at DATETIME NULL DEFAULT NULL');
            }
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (users.validation_hash_expires_at): ' . $e->getMessage());
            }
        }

        try {
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS download_tokens (
                    id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
                    token_hash CHAR(64) NOT NULL,
                    uid INT NOT NULL,
                    file_path VARCHAR(1024) NOT NULL,
                    download_name VARCHAR(255) NOT NULL,
                    mime_type VARCHAR(128) NOT NULL DEFAULT 'application/octet-stream',
                    delete_after_expiry TINYINT(1) NOT NULL DEFAULT 1,
                    expires_at DATETIME NOT NULL,
                    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
                    PRIMARY KEY (id),
                    UNIQUE KEY uniq_download_token_hash (token_hash),
                    KEY idx_download_uid_exp (uid, expires_at)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ");
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (download_tokens): ' . $e->getMessage());
            }
        }

        try {
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS temp_artifacts (
                    id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
                    object_hash VARCHAR(128) NOT NULL,
                    uid INT NOT NULL,
                    file_path VARCHAR(1024) NOT NULL,
                    mime_type VARCHAR(128) NOT NULL DEFAULT 'application/octet-stream',
                    expires_at DATETIME NOT NULL,
                    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
                    PRIMARY KEY (id),
                    UNIQUE KEY uniq_temp_artifact_hash_uid (object_hash, uid),
                    KEY idx_temp_artifact_exp (expires_at)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ");
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (temp_artifacts): ' . $e->getMessage());
            }
        }

        try {
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS auth_rate_limits (
                    bucket_key CHAR(64) NOT NULL,
                    bucket_type VARCHAR(32) NOT NULL,
                    hits INT UNSIGNED NOT NULL DEFAULT 0,
                    first_hit_at DATETIME NOT NULL,
                    last_hit_at DATETIME NOT NULL,
                    locked_until DATETIME NULL DEFAULT NULL,
                    PRIMARY KEY (bucket_key),
                    KEY idx_auth_rate_limits_type_last (bucket_type, last_hit_at),
                    KEY idx_auth_rate_limits_locked (locked_until)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
            ");
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (auth_rate_limits): ' . $e->getMessage());
            }
        }

        try {
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS auth_captcha_challenges (
                    id CHAR(32) NOT NULL,
                    purpose VARCHAR(16) NOT NULL,
                    salt CHAR(32) NOT NULL,
                    code_hash CHAR(64) NOT NULL,
                    ip_hash CHAR(64) NOT NULL,
                    expires_at DATETIME NOT NULL,
                    created_at DATETIME NOT NULL,
                    PRIMARY KEY (id),
                    KEY idx_auth_captcha_expires (expires_at)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
            ");
        } catch (\Throwable $e) {
            if (!self::isBenignConcurrentDdlRace($e)) {
                error_log('AuthSecurityService::ensureSchema (auth_captcha_challenges): ' . $e->getMessage());
            }
        }

        self::$schemaEnsured = true;
    }

    /**
     * Validate and canonicalize an IPv4 or IPv6 address.
     * Unwraps brackets, converts IPv4-mapped IPv6 (::ffff:a.b.c.d) to IPv4,
     * and normalizes ::1 and 127.0.0.1 to '127.0.0.1'.
     *
     * @param string $rawIp
     * @return string|null
     */
    public static function normalizeIp(string $rawIp): ?string
    {
        $ip = trim($rawIp);
        if ($ip === '') {
            return null;
        }

        if (substr($ip, 0, 1) === '[' && substr($ip, -1) === ']') {
            $ip = trim(substr($ip, 1, -1));
        }

        if (filter_var($ip, FILTER_VALIDATE_IP) === false) {
            return null;
        }

        $packed = @inet_pton($ip);
        if ($packed === false) {
            return null;
        }

        if (strlen($packed) === 16 && substr($packed, 0, 12) === "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xff") {
            $mapped = @inet_ntop(substr($packed, 12, 4));
            if ($mapped !== false) {
                $ip = $mapped;
            }
        } else {
            $canonical = @inet_ntop($packed);
            if ($canonical !== false) {
                $ip = $canonical;
            }
        }

        $ip = strtolower($ip);
        if ($ip === '::1' || $ip === '127.0.0.1') {
            return '127.0.0.1';
        }

        return $ip;
    }

    /**
     * Check whether an IP address matches an exact IP or CIDR range (IPv4/IPv6).
     *
     * @param string $ip
     * @param string $cidr
     * @return bool
     */
    public static function ipMatchesCidr(string $ip, string $cidr): bool
    {
        $normIp = self::normalizeIp($ip);
        if ($normIp === null) {
            return false;
        }

        $cidr = trim($cidr);
        if ($cidr === '') {
            return false;
        }

        if (strpos($cidr, '/') === false) {
            $normTarget = self::normalizeIp($cidr);
            return $normTarget !== null && $normIp === $normTarget;
        }

        $parts = explode('/', $cidr, 2);
        $subnetRaw = trim($parts[0]);
        $prefixRaw = trim($parts[1]);
        if ($subnetRaw === '' || $prefixRaw === '' || !ctype_digit($prefixRaw)) {
            return false;
        }

        $prefix = (int) $prefixRaw;
        $subnetNorm = self::normalizeIp($subnetRaw);
        if ($subnetNorm === null) {
            return false;
        }

        // Adjust prefix length when an IPv6 notation (::1/128 or ::ffff:a.b.c.d/96..128) normalized to IPv4
        if (strpos($subnetRaw, ':') !== false && strpos($subnetNorm, ':') === false) {
            if ($prefix < 96 || $prefix > 128) {
                return false;
            }
            $prefix -= 96;
        }

        $ipBin = @inet_pton($normIp);
        $subBin = @inet_pton($subnetNorm);
        if ($ipBin === false || $subBin === false || strlen($ipBin) !== strlen($subBin)) {
            return false;
        }

        $maxBits = strlen($subBin) * 8;
        if ($prefix < 0 || $prefix > $maxBits) {
            return false;
        }

        $fullBytes = (int) floor($prefix / 8);
        $remBits = $prefix % 8;

        if ($fullBytes > 0 && substr($ipBin, 0, $fullBytes) !== substr($subBin, 0, $fullBytes)) {
            return false;
        }

        if ($remBits > 0) {
            $mask = (0xFF << (8 - $remBits)) & 0xFF;
            if ((ord($ipBin[$fullBytes]) & $mask) !== (ord($subBin[$fullBytes]) & $mask)) {
                return false;
            }
        }

        return true;
    }

    /**
     * Return the configured list of trusted reverse-proxy IPs/CIDRs.
     * Defaults strictly to loopback so LAN clients cannot spoof headers.
     *
     * @param array|null $override
     * @return array
     */
    public static function getTrustedProxies(?array $override = null): array
    {
        $default = ['127.0.0.1', '::1'];
        $raw = ($override !== null)
            ? $override
            : Helpers::getSecurityConfig('trusted_proxies', $default);

        if (is_string($raw)) {
            $raw = explode(',', $raw);
        }
        if (!is_array($raw)) {
            return $default;
        }

        $result = [];
        foreach ($raw as $entry) {
            if (is_scalar($entry)) {
                $trimmed = trim((string) $entry);
                if ($trimmed !== '') {
                    $result[] = $trimmed;
                }
            }
        }

        return count($result) > 0 ? $result : $default;
    }

    /**
     * Resolve the caller's canonical IP address, consulting forwarded proxy
     * headers strictly when REMOTE_ADDR belongs to the trusted proxy list.
     *
     * @param array|null $server
     * @param array|null $trustedProxies
     * @return string
     */
    public static function resolveClientIp(?array $server = null, ?array $trustedProxies = null): string
    {
        $srv = ($server !== null) ? $server : $_SERVER;
        $rawRemote = (isset($srv['REMOTE_ADDR']) && is_string($srv['REMOTE_ADDR']))
            ? trim($srv['REMOTE_ADDR'])
            : '';
        $remoteIp = self::normalizeIp($rawRemote);
        if ($remoteIp === null) {
            return PHP_SAPI === 'cli' ? '127.0.0.1' : '0.0.0.0';
        }

        $proxies = self::getTrustedProxies($trustedProxies);
        $isTrusted = self::ipMatchesAny($remoteIp, $proxies)
            || ($rawRemote !== '' && self::ipMatchesAny($rawRemote, $proxies));

        if ($isTrusted) {
            $trustCf = Helpers::getSecurityBool('trust_cloudflare_headers', false);
            if ($trustCf && !empty($srv['HTTP_CF_CONNECTING_IP']) && is_string($srv['HTTP_CF_CONNECTING_IP'])) {
                $cfIp = self::normalizeIp($srv['HTTP_CF_CONNECTING_IP']);
                if ($cfIp !== null) {
                    return $cfIp;
                }
            } elseif (!empty($srv['HTTP_X_FORWARDED_FOR']) && is_string($srv['HTTP_X_FORWARDED_FOR'])) {
                $chain = [];
                foreach (explode(',', $srv['HTTP_X_FORWARDED_FOR']) as $hop) {
                    $normHop = self::normalizeIp($hop);
                    if ($normHop !== null) {
                        $chain[] = $normHop;
                    }
                }
                if (count($chain) > 0) {
                    for ($i = count($chain) - 1; $i >= 0; $i--) {
                        if (!self::ipMatchesAny($chain[$i], $proxies)) {
                            return $chain[$i];
                        }
                    }
                    return $chain[0];
                }
            } elseif (!empty($srv['HTTP_X_REAL_IP']) && is_string($srv['HTTP_X_REAL_IP'])) {
                $realIp = self::normalizeIp($srv['HTTP_X_REAL_IP']);
                if ($realIp !== null) {
                    return $realIp;
                }
            }
        }

        return $remoteIp;
    }

    /**
     * Evaluate current lockout and CAPTCHA requirements for an auth action.
     *
     * @param string $action 'login', 'reset', or 'register'
     * @param string $ip
     * @param string $identifier Optional username or email
     * @return array
     */
    /**
     * Canonicalize an account identifier across username/email alternation and Unicode collation
     * variants (defeating accent-splitting against utf8mb3_general_ci / utf8mb4_general_ci, SEC-19).
     */
    private function canonicalizeIdentifier(string $identifier): string
    {
        $trimmed = trim($identifier);
        if ($trimmed === '') {
            return '';
        }
        try {
            if (strpos($trimmed, '@') !== false) {
                $stmt = $this->pdo->prepare('SELECT uid FROM users_details WHERE LOWER(email) = LOWER(:id) LIMIT 1');
            } else {
                $stmt = $this->pdo->prepare('SELECT id AS uid FROM users WHERE username = :id LIMIT 1');
            }
            if ($stmt && $stmt->execute([':id' => $trimmed])) {
                $uid = $stmt->fetchColumn();
                if ($uid !== false && (int) $uid > 0) {
                    return 'uid:' . (int) $uid;
                }
            }
        } catch (\Throwable $ignored) {
        }

        $folded = $trimmed;
        if (class_exists('\Normalizer')) {
            $norm = \Normalizer::normalize($folded, \Normalizer::FORM_KD);
            if (is_string($norm)) {
                $folded = preg_replace('/\p{Mn}+/u', '', $norm) ?? $folded;
            }
        } elseif (function_exists('iconv')) {
            $ascii = @iconv('UTF-8', 'ASCII//TRANSLIT//IGNORE', $folded);
            if (is_string($ascii) && $ascii !== '') {
                $folded = $ascii;
            }
        }
        return 'id:' . strtolower(preg_replace('/\s+/', ' ', trim($folded)));
    }

    /**
     * Return configured hourly per-IP open registration cap (default 60, 0 = unlimited).
     */
    public static function getMaxRegistrationsPerIpHour(): int
    {
        $raw = Helpers::getSecurityConfig('max_registrations_per_ip_hour', 60);
        if ($raw === null || $raw === '' || !is_numeric($raw)) {
            return 60;
        }
        $val = (int) $raw;
        return $val <= 0 ? 0 : max(1, min(100000, $val));
    }

    public function checkState(string $action, string $ip, string $identifier = '', bool $bypassRegistrationSuccessCap = false): array
    {
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $normId = $this->canonicalizeIdentifier($identifier);
        $specs = self::getActionBuckets($action, $normIp, $normId);

        $locked = false;
        $retryAfter = 0;
        $requiresCaptcha = false;
        $primaryHits = 0;
        $primaryLocks = [];

        foreach ($specs as $spec) {
            if ($bypassRegistrationSuccessCap && $spec['type'] === 'register_success_ip') {
                continue;
            }
            $state = $this->fetchBucketState($spec['key'], $spec['window']);
            $hits = $state['hits'];
            $lockRemaining = $state['lock_remaining'];
            $elapsed = $state['elapsed'];

            if ($spec['primary']) {
                $primaryHits = $hits;
                $primaryLocks = $spec['locks'];
            }

            if ($lockRemaining > 0) {
                $locked = true;
                if ($lockRemaining > $retryAfter) {
                    $retryAfter = $lockRemaining;
                }
            }

            if (!empty($spec['hard_cap']) && $hits >= $spec['hard_cap'] && $elapsed < $spec['window']) {
                $locked = true;
                $rem = max(1, $spec['window'] - $elapsed);
                if ($rem > $retryAfter) {
                    $retryAfter = $rem;
                }
            }

            if ($spec['captcha_at'] !== null && $hits >= $spec['captcha_at']) {
                $requiresCaptcha = true;
            }
        }

        $attemptsUntilLockout = 0;
        if (!$locked && count($primaryLocks) > 0) {
            $thresholds = array_keys($primaryLocks);
            sort($thresholds, SORT_NUMERIC);
            $minThreshold = $thresholds[0];
            if ($primaryHits >= $minThreshold) {
                $attemptsUntilLockout = 1;
            } else {
                $attemptsUntilLockout = max(0, $minThreshold - $primaryHits);
            }
        }

        return [
            'locked' => $locked,
            'retry_after' => $retryAfter,
            'requires_captcha' => $requiresCaptcha,
            'fail_count' => $primaryHits,
            'attempts_until_lockout' => $attemptsUntilLockout,
        ];
    }

    /**
     * Record a failed authentication attempt across all failure buckets for
     * the given action, applying progressive lockout durations using SQL time.
     *
     * @param string $action 'login', 'reset', or 'register'
     * @param string $ip
     * @param string $identifier
     * @return array Updated state from checkState()
     */
    public function recordFailure(string $action, string $ip, string $identifier = ''): array
    {
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $normId = $this->canonicalizeIdentifier($identifier);
        $specs = self::getActionBuckets($action, $normIp, $normId);

        foreach ($specs as $spec) {
            if (!$spec['on_failure']) {
                continue;
            }
            $row = $this->incrementBucket($spec['key'], $spec['type'], $spec['window']);
            $hits = (int) $row['hits'];
            $lockSec = self::resolveLockSeconds($hits, $spec['locks']);
            if ($lockSec > 0) {
                $stmt = $this->pdo->prepare(
                    'UPDATE auth_rate_limits SET locked_until = DATE_ADD(NOW(), INTERVAL ' . (int) $lockSec . ' SECOND) WHERE bucket_key = :k'
                );
                $stmt->execute([':k' => $spec['key']]);
            }
        }

        $this->maybePruneRateLimits();

        return $this->checkState($action, $normIp, $normId);
    }

    /**
     * Record a successful account registration against the hourly per-IP cap.
     * Skipped when registration used a valid admin-issued invite code or when cap is 0 (unlimited).
     *
     * @param string $ip
     * @param bool   $usedInviteCode
     * @return void
     */
    public function recordRegistrationSuccess(string $ip, bool $usedInviteCode = false): void
    {
        if ($usedInviteCode) {
            return;
        }
        $maxPerHour = self::getMaxRegistrationsPerIpHour();
        if ($maxPerHour <= 0) {
            return;
        }
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $key = hash('sha256', 'register_success_ip|' . $normIp);
        $row = $this->incrementBucket($key, 'register_success_ip', self::WINDOW_REGISTER_SUCCESS);
        if ((int) $row['hits'] >= $maxPerHour) {
            $stmt = $this->pdo->prepare(
                'UPDATE auth_rate_limits SET locked_until = DATE_ADD(first_hit_at, INTERVAL ' . (int) self::WINDOW_REGISTER_SUCCESS . ' SECOND) WHERE bucket_key = :k'
            );
            $stmt->execute([':k' => $key]);
        }
        $this->maybePruneRateLimits();
    }

    /**
     * Clear the primary account+IP (or registration IP) failure bucket after success.
     *
     * @param string $action 'login', 'reset', or 'register'
     * @param string $ip
     * @param string $identifier
     * @return void
     */
    public function clearAccountIpFailures(string $action, string $ip, string $identifier = ''): void
    {
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $normId = $this->canonicalizeIdentifier($identifier);

        if ($action === 'reset') {
            $rawKey = 'reset_acct_ip|' . $normIp . '|' . $normId;
        } elseif ($action === 'register') {
            $rawKey = 'register_ip|' . $normIp;
        } else {
            $rawKey = 'login_acct_ip|' . $normIp . '|' . $normId;
        }

        $stmt = $this->pdo->prepare('DELETE FROM auth_rate_limits WHERE bucket_key = :k');
        $stmt->execute([':k' => hash('sha256', $rawKey)]);
    }

    /**
     * Read-only rate limit check without incrementing the counter.
     */
    public function peekRateLimit(string $bucketType, string $ip, int $maxHits, int $windowSeconds): array
    {
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $key = hash('sha256', $bucketType . '|' . $normIp);
        $state = $this->fetchBucketState($key, max(1, $windowSeconds));
        if ($state['hits'] >= max(1, $maxHits) && $state['elapsed'] < $windowSeconds) {
            return [
                'allowed' => false,
                'remaining' => 0,
                'retry_after' => max(1, $windowSeconds - $state['elapsed']),
            ];
        }
        return [
            'allowed' => true,
            'remaining' => max(0, $maxHits - $state['hits']),
            'retry_after' => 0,
        ];
    }

    /**
     * Increment a per-account or arbitrary non-IP scoped rolling-window rate limit counter (SEC-19, SEC-22).
     */
    public function consumeAccountRateLimit(string $bucketType, string $subject, int $maxHits, int $windowSeconds): array
    {
        $cleanSubject = strtolower(trim($subject));
        if ($cleanSubject === '') {
            $cleanSubject = 'anonymous';
        }
        $maxHits = max(1, $maxHits);
        $windowSeconds = max(1, $windowSeconds);
        $type = substr($bucketType, 0, 32);
        $key = hash('sha256', 'acct|' . $bucketType . '|' . $cleanSubject);

        $row = $this->incrementBucket($key, $type, $windowSeconds);
        $this->maybePruneRateLimits();

        $hits = (int) $row['hits'];
        $elapsed = max(0, (int) $row['elapsed_sec']);
        if ($hits > $maxHits) {
            return [
                'allowed' => false,
                'remaining' => 0,
                'retry_after' => max(1, $windowSeconds - $elapsed),
            ];
        }
        return [
            'allowed' => true,
            'remaining' => max(0, $maxHits - $hits),
            'retry_after' => 0,
        ];
    }

    /**
     * Increment a generic per-IP rolling-window rate limit counter.
     *
     * @param string $bucketType
     * @param string $ip
     * @param int $maxHits
     * @param int $windowSeconds
     * @return array ['allowed' => bool, 'remaining' => int, 'retry_after' => int]
     */
    public function consumeRateLimit(string $bucketType, string $ip, int $maxHits, int $windowSeconds): array
    {
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        $maxHits = max(1, $maxHits);
        $windowSeconds = max(1, $windowSeconds);
        $type = substr($bucketType, 0, 32);
        $key = hash('sha256', $bucketType . '|' . $normIp);

        $row = $this->incrementBucket($key, $type, $windowSeconds);
        $this->maybePruneRateLimits();

        $hits = (int) $row['hits'];
        $elapsed = max(0, (int) $row['elapsed_sec']);

        if ($hits > $maxHits) {
            return [
                'allowed' => false,
                'remaining' => 0,
                'retry_after' => max(1, $windowSeconds - $elapsed),
            ];
        }

        return [
            'allowed' => true,
            'remaining' => max(0, $maxHits - $hits),
            'retry_after' => 0,
        ];
    }

    /**
     * Issue a single-use, IP-bound, purpose-bound pure-SVG vector stroke CAPTCHA.
     *
     * @param string $purpose 'login', 'register', or 'reset'
     * @param string $ip
     * @return array
     */
    public function issueCaptcha(string $purpose, string $ip): array
    {
        $normPurpose = in_array($purpose, ['login', 'register', 'reset'], true) ? $purpose : 'login';
        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';

        $alphabet = self::CAPTCHA_ALPHABET;
        $maxIndex = strlen($alphabet) - 1;
        $code = '';
        for ($i = 0; $i < self::CAPTCHA_LENGTH; $i++) {
            $code .= $alphabet[random_int(0, $maxIndex)];
        }

        $id = bin2hex(random_bytes(16));
        $salt = bin2hex(random_bytes(16));
        $codeHash = hash('sha256', $salt . '|' . $code);
        $ipHash = hash('sha256', $normIp);

        $stmt = $this->pdo->prepare(
            'INSERT INTO auth_captcha_challenges (id, purpose, salt, code_hash, ip_hash, expires_at, created_at) '
            . 'VALUES (:id, :purpose, :salt, :code_hash, :ip_hash, DATE_ADD(NOW(), INTERVAL ' . (int) self::CAPTCHA_TTL_SECONDS . ' SECOND), NOW())'
        );
        $stmt->execute([
            ':id' => $id,
            ':purpose' => $normPurpose,
            ':salt' => $salt,
            ':code_hash' => $codeHash,
            ':ip_hash' => $ipHash,
        ]);

        try {
            if (random_int(1, 50) === 1) {
                $this->pdo->exec('DELETE FROM auth_captcha_challenges WHERE expires_at < NOW()');
            }
        } catch (\Throwable $e) {
            error_log('AuthSecurityService::issueCaptcha prune warning: ' . $e->getMessage());
        }

        $pngDataUrl = self::renderCaptchaPngDataUrl($code);

        return [
            'id' => $id,
            'image' => $pngDataUrl,
            'expires_in' => self::CAPTCHA_TTL_SECONDS,
            'length' => self::CAPTCHA_LENGTH,
        ];
    }

    /**
     * Atomically consume and verify a single-use CAPTCHA payload.
     *
     * @param string $purpose
     * @param string $ip
     * @param array|null $captchaPayload
     * @return bool
     */
    public function verifyCaptcha(string $purpose, string $ip, ?array $captchaPayload): bool
    {
        if (!is_array($captchaPayload)) {
            return false;
        }
        if (!isset($captchaPayload['id']) || !is_string($captchaPayload['id'])) {
            return false;
        }
        if (!isset($captchaPayload['answer']) || !is_string($captchaPayload['answer'])) {
            return false;
        }

        $id = trim($captchaPayload['id']);
        $answer = trim($captchaPayload['answer']);
        if (!preg_match('/^[a-f0-9]{32}$/i', $id)) {
            return false;
        }
        $answerLen = strlen($answer);
        if ($answerLen < 1 || $answerLen > 16) {
            return false;
        }

        $stmt = $this->pdo->prepare(
            'SELECT purpose, salt, code_hash, ip_hash, (expires_at >= NOW()) AS not_expired '
            . 'FROM auth_captcha_challenges WHERE id = :id LIMIT 1'
        );
        $stmt->execute([':id' => $id]);
        $row = $stmt->fetch(\PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            return false;
        }

        // Enforce strict atomic single-use deletion before inspecting the answer
        $del = $this->pdo->prepare('DELETE FROM auth_captcha_challenges WHERE id = :id');
        $del->execute([':id' => $id]);
        if ($del->rowCount() !== 1) {
            return false;
        }

        if ((int) $row['not_expired'] !== 1) {
            return false;
        }

        if ($row['purpose'] !== $purpose) {
            return false;
        }

        $normIp = self::normalizeIp($ip) ?: '0.0.0.0';
        if (!hash_equals((string) $row['ip_hash'], hash('sha256', $normIp))) {
            return false;
        }

        $candidateHash = hash('sha256', $row['salt'] . '|' . strtoupper($answer));
        return hash_equals((string) $row['code_hash'], $candidateHash);
    }

    /**
     * @param string $ip
     * @param array $cidrs
     * @return bool
     */
    private static function ipMatchesAny(string $ip, array $cidrs): bool
    {
        foreach ($cidrs as $cidr) {
            if (is_string($cidr) && self::ipMatchesCidr($ip, $cidr)) {
                return true;
            }
        }
        return false;
    }

    /**
     * Build the bucket definitions associated with an authentication action.
     *
     * @param string $action
     * @param string $normIp
     * @param string $normId
     * @return array
     */
    private static function getActionBuckets(string $action, string $normIp, string $normId): array
    {
        if ($action === 'reset') {
            $resetBuckets = [
                [
                    'type' => 'reset_acct_ip',
                    'key' => hash('sha256', 'reset_acct_ip|' . $normIp . '|' . $normId),
                    'window' => self::WINDOW_STANDARD,
                    'captcha_at' => 3,
                    'locks' => [5 => 900],
                    'primary' => true,
                    'on_failure' => true,
                    'hard_cap' => 0,
                ],
                [
                    'type' => 'reset_ip',
                    'key' => hash('sha256', 'reset_ip|' . $normIp),
                    'window' => self::WINDOW_STANDARD,
                    'captcha_at' => 20,
                    'locks' => [50 => 900],
                    'primary' => false,
                    'on_failure' => true,
                    'hard_cap' => 0,
                ],
            ];
            if ($normId !== '') {
                $resetBuckets[] = [
                    'type' => 'reset_acct',
                    'key' => hash('sha256', 'reset_acct|' . $normId),
                    'window' => self::WINDOW_STANDARD,
                    'captcha_at' => 5,
                    'locks' => [12 => 900],
                    'primary' => false,
                    'on_failure' => true,
                    'hard_cap' => 0,
                ];
            }
            return $resetBuckets;
        }

        if ($action === 'register') {
            $regBuckets = [
                [
                    'type' => 'register_ip',
                    'key' => hash('sha256', 'register_ip|' . $normIp),
                    'window' => self::WINDOW_STANDARD,
                    'captcha_at' => 10,
                    'locks' => [40 => 900],
                    'primary' => true,
                    'on_failure' => true,
                    'hard_cap' => 0,
                ],
            ];
            $maxRegPerHour = self::getMaxRegistrationsPerIpHour();
            if ($maxRegPerHour > 0) {
                $regBuckets[] = [
                    'type' => 'register_success_ip',
                    'key' => hash('sha256', 'register_success_ip|' . $normIp),
                    'window' => self::WINDOW_REGISTER_SUCCESS,
                    'captcha_at' => null,
                    'locks' => [],
                    'primary' => false,
                    'on_failure' => false,
                    'hard_cap' => $maxRegPerHour,
                ];
            }
            return $regBuckets;
        }

        $buckets = [
            [
                'type' => 'login_acct_ip',
                'key' => hash('sha256', 'login_acct_ip|' . $normIp . '|' . $normId),
                'window' => self::WINDOW_STANDARD,
                'captcha_at' => 3,
                'locks' => [10 => 900, 8 => 300, 5 => 60],
                'primary' => true,
                'on_failure' => true,
                'hard_cap' => 0,
            ],
            [
                'type' => 'login_ip',
                'key' => hash('sha256', 'login_ip|' . $normIp),
                'window' => self::WINDOW_STANDARD,
                'captcha_at' => 25,
                'locks' => [80 => 900],
                'primary' => false,
                'on_failure' => true,
                'hard_cap' => 0,
            ],
        ];

        if ($normId !== '') {
            $buckets[] = [
                'type' => 'login_acct',
                'key' => hash('sha256', 'login_acct|' . $normId),
                'window' => self::WINDOW_STANDARD,
                'captcha_at' => 15,
                'locks' => [],
                'primary' => false,
                'on_failure' => true,
                'hard_cap' => 0,
            ];
        }

        return $buckets;
    }

    /**
     * @param int $hits
     * @param array $locks Map of minHits => lockSeconds
     * @return int
     */
    private static function resolveLockSeconds(int $hits, array $locks): int
    {
        if (count($locks) === 0) {
            return 0;
        }
        krsort($locks, SORT_NUMERIC);
        foreach ($locks as $threshold => $seconds) {
            if ($hits >= (int) $threshold) {
                return (int) $seconds;
            }
        }
        return 0;
    }

    /**
     * @param string $bucketKey
     * @param int $windowSeconds
     * @return array
     */
    private function fetchBucketState(string $bucketKey, int $windowSeconds): array
    {
        $stmt = $this->pdo->prepare("
            SELECT hits,
                   TIMESTAMPDIFF(SECOND, first_hit_at, NOW()) AS elapsed_sec,
                   CASE
                       WHEN locked_until IS NOT NULL AND locked_until > NOW()
                       THEN TIMESTAMPDIFF(SECOND, NOW(), locked_until)
                       ELSE 0
                   END AS lock_remaining
            FROM auth_rate_limits
            WHERE bucket_key = :k
            LIMIT 1
        ");
        $stmt->execute([':k' => $bucketKey]);
        $row = $stmt->fetch(\PDO::FETCH_ASSOC);

        if (!is_array($row)) {
            return ['hits' => 0, 'elapsed' => 0, 'lock_remaining' => 0];
        }

        $lockRemaining = max(0, (int) $row['lock_remaining']);
        $elapsed = max(0, (int) $row['elapsed_sec']);
        $hits = ($elapsed >= $windowSeconds && $lockRemaining === 0) ? 0 : (int) $row['hits'];

        return [
            'hits' => $hits,
            'elapsed' => $elapsed,
            'lock_remaining' => $lockRemaining,
        ];
    }

    /**
     * Atomically upsert a bucket counter inside its rolling window using SQL NOW().
     * Column update order intentionally updates hits and locked_until before first_hit_at
     * because MySQL/MariaDB evaluate ON DUPLICATE KEY UPDATE assignments left-to-right.
     *
     * @param string $bucketKey
     * @param string $bucketType
     * @param int $windowSeconds
     * @return array
     */
    private function incrementBucket(string $bucketKey, string $bucketType, int $windowSeconds): array
    {
        $stmt = $this->pdo->prepare("
            INSERT INTO auth_rate_limits (bucket_key, bucket_type, hits, first_hit_at, last_hit_at, locked_until)
            VALUES (:k, :t, 1, NOW(), NOW(), NULL)
            ON DUPLICATE KEY UPDATE
                hits = IF(
                    TIMESTAMPDIFF(SECOND, first_hit_at, NOW()) >= :win1
                    AND (locked_until IS NULL OR locked_until <= NOW()),
                    1,
                    hits + 1
                ),
                locked_until = IF(
                    TIMESTAMPDIFF(SECOND, first_hit_at, NOW()) >= :win2
                    AND (locked_until IS NULL OR locked_until <= NOW()),
                    NULL,
                    locked_until
                ),
                first_hit_at = IF(
                    TIMESTAMPDIFF(SECOND, first_hit_at, NOW()) >= :win3
                    AND (locked_until IS NULL OR locked_until <= NOW()),
                    NOW(),
                    first_hit_at
                ),
                last_hit_at = NOW()
        ");
        $stmt->execute([
            ':k' => $bucketKey,
            ':t' => $bucketType,
            ':win1' => $windowSeconds,
            ':win2' => $windowSeconds,
            ':win3' => $windowSeconds,
        ]);

        $read = $this->pdo->prepare(
            'SELECT hits, TIMESTAMPDIFF(SECOND, first_hit_at, NOW()) AS elapsed_sec FROM auth_rate_limits WHERE bucket_key = :k LIMIT 1'
        );
        $read->execute([':k' => $bucketKey]);
        $row = $read->fetch(\PDO::FETCH_ASSOC);

        return is_array($row) ? $row : ['hits' => 1, 'elapsed_sec' => 0];
    }

    /**
     * Probabilistically prune stale rate-limit records (~2% chance per write).
     *
     * @return void
     */
    private function maybePruneRateLimits(): void
    {
        try {
            if (random_int(1, 50) === 1) {
                $this->pdo->exec(
                    'DELETE FROM auth_rate_limits WHERE last_hit_at < DATE_SUB(NOW(), INTERVAL 2 DAY) AND (locked_until IS NULL OR locked_until < NOW())'
                );
            }
        } catch (\Throwable $e) {
            error_log('AuthSecurityService::maybePruneRateLimits warning: ' . $e->getMessage());
        }
    }

    /**
     * Render a distorted, wave-warped 220x70 raster PNG CAPTCHA using ext-gd
     * (zero external TTF font dependencies — works identically on bare-metal, Docker, and debootstrap).
     * Eliminates direct SVG path parsing exploits (SEC-19).
     */
    private static function renderCaptchaPngDataUrl(string $code): string
    {
        if (!function_exists('imagecreatetruecolor') || !function_exists('imagepng')) {
            throw new \RuntimeException('PHP ext-gd with PNG support is required for CAPTCHA generation.');
        }

        $w = 220;
        $h = 70;
        $src = imagecreatetruecolor($w, $h);
        $dst = imagecreatetruecolor($w, $h);

        // Subtle randomized vertical background gradient
        $r1 = random_int(238, 248); $g1 = random_int(242, 250); $b1 = random_int(246, 255);
        $r2 = random_int(224, 238); $g2 = random_int(230, 244); $b2 = random_int(238, 252);
        for ($y = 0; $y < $h; $y++) {
            $t = $y / max(1, $h - 1);
            $col = imagecolorallocate(
                $src,
                (int) round($r1 + ($r2 - $r1) * $t),
                (int) round($g1 + ($g2 - $g1) * $t),
                (int) round($b1 + ($b2 - $b1) * $t)
            );
            imageline($src, 0, $y, $w - 1, $y, $col);
        }

        $paletteRgb = [
            [24, 39, 75],
            [15, 76, 129],
            [30, 64, 175],
            [55, 48, 163],
            [15, 118, 110],
            [67, 56, 82],
        ];
        $paletteMax = count($paletteRgb) - 1;

        // Background clutter arcs and rotated segments
        imagesetthickness($src, 1);
        for ($i = 0; $i < 14; $i++) {
            $cRgb = $paletteRgb[random_int(0, $paletteMax)];
            $col = imagecolorallocatealpha($src, $cRgb[0], $cRgb[1], $cRgb[2], random_int(75, 105));
            imageline($src, random_int(0, $w), random_int(0, $h), random_int(0, $w), random_int(0, $h), $col);
        }
        for ($e = 0; $e < 6; $e++) {
            $cRgb = $paletteRgb[random_int(0, $paletteMax)];
            $col = imagecolorallocatealpha($src, $cRgb[0], $cRgb[1], $cRgb[2], random_int(82, 110));
            imageellipse($src, random_int(10, $w - 10), random_int(8, $h - 8), random_int(24, 90), random_int(18, 52), $col);
        }

        // Helper drawing thick round-capped segment onto GD canvas
        $drawThickSeg = static function ($img, float $x1, float $y1, float $x2, float $y2, float $radius, int $color): void {
            $dist = hypot($x2 - $x1, $y2 - $y1);
            $steps = max(1, (int) ceil($dist * 1.4));
            $diam = max(2, (int) round($radius * 2.0));
            for ($s = 0; $s <= $steps; $s++) {
                $px = (int) round($x1 + ($x2 - $x1) * ($s / $steps));
                $py = (int) round($y1 + ($y2 - $y1) * ($s / $steps));
                imagefilledellipse($img, $px, $py, $diam, $diam, $color);
            }
        };

        // Rasterize slightly tightened, overlapping rotated/sheared/jittered vector glyphs
        $glyphs = self::getGlyphPaths();
        $len = strlen($code);
        $cursorX = 28.0 + (random_int(-40, 40) / 10.0);
        for ($i = 0; $i < $len; $i++) {
            $ch = $code[$i];
            if (!isset($glyphs[$ch])) {
                continue;
            }
            $cx = $cursorX;
            $cursorX += 29.0 + (random_int(-25, 32) / 10.0);
            $cy = ($h / 2.0) + (random_int(-70, 70) / 10.0);
            $rad = deg2rad(random_int(-240, 240) / 10.0);
            $cos = cos($rad);
            $sin = sin($rad);
            $shearX = random_int(-18, 18) / 100.0;
            $sx = random_int(185, 232) / 100.0;
            $sy = random_int(185, 232) / 100.0;
            $radius = random_int(17, 23) / 10.0;
            $cRgb = $paletteRgb[random_int(0, $paletteMax)];
            $col = imagecolorallocate($src, $cRgb[0], $cRgb[1], $cRgb[2]);

            foreach ($glyphs[$ch] as $stroke) {
                $pts = [];
                foreach ($stroke as $pt) {
                    $lx = ($pt[0] - 5.0) + (random_int(-65, 65) / 100.0);
                    $ly = ($pt[1] - 8.0) + (random_int(-65, 65) / 100.0);
                    $slx = ($lx + $shearX * $ly) * $sx;
                    $sly = $ly * $sy;
                    $rx = $slx * $cos - $sly * $sin + $cx;
                    $ry = $slx * $sin + $sly * $cos + $cy;
                    $pts[] = [$rx, $ry];
                }
                for ($p = 0; $p < count($pts) - 1; $p++) {
                    $drawThickSeg($src, $pts[$p][0], $pts[$p][1], $pts[$p + 1][0], $pts[$p + 1][1], $radius, $col);
                }
            }
        }

        // Foreground intersecting sinusoidal stroke curves
        $curveCount = random_int(3, 4);
        for ($c = 0; $c < $curveCount; $c++) {
            $cRgb = $paletteRgb[random_int(0, $paletteMax)];
            $col = imagecolorallocatealpha($src, $cRgb[0], $cRgb[1], $cRgb[2], random_int(42, 68));
            $amp = random_int(5, 13);
            $freq = random_int(22, 46) / 1000.0;
            $phase = random_int(0, 628) / 100.0;
            $baseY = random_int(14, $h - 14);
            $prevX = 0.0;
            $prevY = $baseY + sin($phase) * $amp;
            for ($x = 4; $x < $w; $x += 4) {
                $ny = $baseY + sin($x * $freq + $phase) * $amp;
                $drawThickSeg($src, $prevX, $prevY, (float) $x, $ny, 0.9, $col);
                $prevX = (float) $x;
                $prevY = $ny;
            }
        }

        // Non-linear 2D sinusoidal wave displacement into destination raster
        $ampX = random_int(22, 42) / 10.0;
        $ampY = random_int(24, 46) / 10.0;
        $periodX = random_int(36, 58);
        $periodY = random_int(26, 44);
        $phaseX = random_int(0, 628) / 100.0;
        $phaseY = random_int(0, 628) / 100.0;
        $bgEdge = imagecolorallocate($dst, $r1, $g1, $b1);
        for ($y = 0; $y < $h; $y++) {
            $dx = sin((2.0 * M_PI * $y) / $periodY + $phaseX) * $ampX;
            for ($x = 0; $x < $w; $x++) {
                $dy = sin((2.0 * M_PI * $x) / $periodX + $phaseY) * $ampY;
                $sxPos = (int) round($x + $dx);
                $syPos = (int) round($y + $dy);
                if ($sxPos >= 0 && $sxPos < $w && $syPos >= 0 && $syPos < $h) {
                    imagesetpixel($dst, $x, $y, imagecolorat($src, $sxPos, $syPos));
                } else {
                    imagesetpixel($dst, $x, $y, $bgEdge);
                }
            }
        }

        // Speckled pixel noise post-warp
        $speckles = random_int(260, 380);
        for ($n = 0; $n < $speckles; $n++) {
            $cRgb = $paletteRgb[random_int(0, $paletteMax)];
            $col = imagecolorallocatealpha($dst, $cRgb[0], $cRgb[1], $cRgb[2], random_int(55, 100));
            imagesetpixel($dst, random_int(0, $w - 1), random_int(0, $h - 1), $col);
        }

        ob_start();
        imagepng($dst, null, 6);
        $png = ob_get_clean();
        imagedestroy($src);
        imagedestroy($dst);

        if (!is_string($png) || $png === '') {
            throw new \RuntimeException('Failed to encode PNG CAPTCHA.');
        }

        return 'data:image/png;base64,' . base64_encode($png);
    }

    /**
     * Render a 200x64 pure vector stroke-path SVG (deprecated; retained privately only for reference).
     *
     * @param string $code
     * @return string
     */
    private static function renderCaptchaSvg(string $code): string
    {
        $glyphs = self::getGlyphPaths();
        $palette = ['#1e293b', '#0f4c81', '#1d4ed8', '#312e81', '#0f766e', '#334155'];
        $paletteMax = count($palette) - 1;

        $parts = [];
        $parts[] = '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="64" viewBox="0 0 200 64" role="img" aria-label="Security verification code">';
        $parts[] = '<rect width="200" height="64" fill="#f8fafc"/>';

        // Subtle diagonal dashed grid background
        $gridOffset = random_int(0, 12);
        for ($x = -48 + $gridOffset; $x < 220; $x += 20) {
            $x2 = $x + 36;
            $parts[] = '<path d="M ' . $x . ' 0 L ' . $x2 . ' 64" stroke="#e2e8f0" stroke-width="1" stroke-dasharray="3,4" fill="none"/>';
        }
        for ($y = 14 + random_int(-4, 4); $y < 60; $y += 22) {
            $y2 = $y + random_int(-6, 6);
            $parts[] = '<path d="M 0 ' . $y . ' L 200 ' . $y2 . '" stroke="#e2e8f0" stroke-width="1" stroke-dasharray="3,4" fill="none"/>';
        }

        // Subtle translucent crossing cubic Bezier arcs behind glyphs
        $curveCount = random_int(2, 3);
        for ($c = 0; $c < $curveCount; $c++) {
            $yStart = random_int(8, 56);
            $yEnd = random_int(8, 56);
            $cx1 = random_int(40, 90);
            $cy1 = random_int(2, 62);
            $cx2 = random_int(110, 160);
            $cy2 = random_int(2, 62);
            $color = $palette[random_int(0, $paletteMax)];
            $parts[] = sprintf(
                '<path d="M 0 %d C %d %d %d %d 200 %d" stroke="%s" stroke-opacity="0.28" stroke-width="1.4" stroke-linecap="round" fill="none"/>',
                $yStart,
                $cx1,
                $cy1,
                $cx2,
                $cy2,
                $yEnd,
                $color
            );
        }

        // Vector polyline stroke glyphs centered across 6 slots
        $len = strlen($code);
        $baseScale = 1.85;
        for ($i = 0; $i < $len; $i++) {
            $ch = $code[$i];
            if (!isset($glyphs[$ch])) {
                continue;
            }
            $cx = 23.0 + ($i * 30.8) + (random_int(-18, 18) / 10.0);
            $cy = 32.0 + (random_int(-40, 40) / 10.0);
            $angle = random_int(-160, 160) / 10.0;
            $sx = $baseScale * (random_int(92, 108) / 100.0);
            $sy = $baseScale * (random_int(92, 108) / 100.0);
            $strokeWidth = (random_int(26, 32) / 10.0) / $baseScale;
            $color = $palette[random_int(0, $paletteMax)];

            $dSegments = [];
            foreach ($glyphs[$ch] as $stroke) {
                $cmds = [];
                foreach ($stroke as $idx => $pt) {
                    $jx = ($pt[0] - 5.0) + (random_int(-45, 45) / 100.0);
                    $jy = ($pt[1] - 8.0) + (random_int(-45, 45) / 100.0);
                    $cmds[] = ($idx === 0 ? 'M ' : 'L ') . sprintf('%.2f %.2f', $jx, $jy);
                }
                $dSegments[] = implode(' ', $cmds);
            }

            $parts[] = sprintf(
                '<g transform="translate(%.2f %.2f) rotate(%.1f) scale(%.3f %.3f)"><path d="%s" stroke="%s" stroke-width="%.2f" stroke-linecap="round" stroke-linejoin="round" fill="none"/></g>',
                $cx,
                $cy,
                $angle,
                $sx,
                $sy,
                implode(' ', $dSegments),
                $color,
                $strokeWidth
            );
        }

        // Subtle interference noise dots
        $dotCount = random_int(16, 22);
        for ($d = 0; $d < $dotCount; $d++) {
            $dx = random_int(4, 196);
            $dy = random_int(4, 60);
            $r = random_int(9, 18) / 10.0;
            $color = $palette[random_int(0, $paletteMax)];
            $parts[] = sprintf(
                '<circle cx="%d" cy="%d" r="%.1f" fill="%s" fill-opacity="0.32"/>',
                $dx,
                $dy,
                $r,
                $color
            );
        }

        $parts[] = '</svg>';

        return implode('', $parts);
    }

    /**
     * Normalized 0..10 x 0..16 stroke polyline definitions for all 32
     * unambiguous characters in CAPTCHA_ALPHABET.
     *
     * @return array
     */
    private static function getGlyphPaths(): array
    {
        if (self::$glyphPaths !== null) {
            return self::$glyphPaths;
        }

        self::$glyphPaths = [
            '2' => [[[1.0, 3.5], [2.5, 1.0], [5.5, 0.8], [8.5, 2.0], [9.0, 4.5], [7.5, 7.2], [1.0, 15.0], [9.2, 15.0]]],
            '3' => [
                [[1.2, 2.5], [3.5, 0.8], [6.8, 1.0], [8.8, 2.8], [8.5, 5.5], [6.0, 7.4], [4.0, 7.6]],
                [[6.0, 7.4], [8.8, 9.2], [9.2, 12.2], [7.2, 14.8], [3.8, 15.2], [1.0, 13.5]],
            ],
            '4' => [[[7.4, 15.2], [7.4, 0.8], [0.8, 10.8], [9.5, 10.8]]],
            '5' => [[[8.8, 1.0], [1.8, 1.0], [1.4, 7.2], [4.2, 6.2], [7.2, 6.8], [9.2, 9.2], [8.8, 12.6], [6.6, 14.9], [3.4, 15.2], [1.0, 13.6]]],
            '6' => [[[8.4, 2.4], [6.2, 0.8], [3.4, 1.4], [1.4, 4.4], [0.9, 8.8], [1.5, 12.8], [3.8, 15.1], [6.8, 15.0], [9.0, 12.8], [9.1, 9.6], [7.2, 7.4], [4.0, 7.2], [1.2, 9.2]]],
            '7' => [
                [[0.8, 1.0], [9.2, 1.0], [6.0, 7.6], [3.5, 15.2]],
                [[3.6, 8.2], [7.6, 8.2]],
            ],
            '8' => [[[5.0, 7.4], [2.4, 6.4], [1.4, 4.2], [2.5, 1.8], [5.0, 0.9], [7.5, 1.8], [8.6, 4.2], [7.6, 6.4], [5.0, 7.4], [2.0, 8.8], [1.0, 11.6], [2.4, 14.3], [5.0, 15.2], [7.6, 14.3], [9.0, 11.6], [8.0, 8.8], [5.0, 7.4]]],
            '9' => [[[8.8, 6.6], [6.4, 8.6], [3.4, 8.5], [1.2, 6.6], [1.1, 3.5], [3.2, 1.2], [6.2, 0.9], [8.5, 2.8], [9.1, 7.0], [8.4, 11.6], [6.2, 14.6], [3.4, 15.2], [1.6, 14.0]]],
            'A' => [
                [[0.8, 15.2], [5.0, 0.8], [9.2, 15.2]],
                [[2.4, 10.4], [7.6, 10.4]],
            ],
            'B' => [
                [[1.4, 15.2], [1.4, 0.8], [6.2, 0.8], [8.4, 2.0], [8.6, 4.4], [7.4, 6.6], [5.6, 7.5], [1.4, 7.5]],
                [[5.6, 7.5], [8.0, 8.4], [9.2, 10.8], [8.6, 13.6], [6.4, 15.2], [1.4, 15.2]],
            ],
            'C' => [[[9.0, 3.2], [7.0, 1.1], [4.2, 0.9], [1.8, 2.8], [0.9, 6.2], [0.9, 9.8], [1.8, 13.2], [4.2, 15.1], [7.0, 14.9], [9.0, 12.8]]],
            'D' => [[[1.4, 15.2], [1.4, 0.8], [5.4, 0.8], [8.0, 2.6], [9.2, 6.0], [9.2, 10.0], [8.0, 13.4], [5.4, 15.2], [1.4, 15.2]]],
            'E' => [
                [[8.8, 1.0], [1.4, 1.0], [1.4, 15.0], [8.8, 15.0]],
                [[1.4, 7.8], [7.4, 7.8]],
            ],
            'F' => [
                [[8.8, 1.0], [1.4, 1.0], [1.4, 15.2]],
                [[1.4, 7.8], [7.4, 7.8]],
            ],
            'G' => [[[8.8, 3.2], [6.8, 1.1], [4.0, 0.9], [1.7, 2.9], [0.9, 6.4], [0.9, 10.0], [1.9, 13.4], [4.4, 15.1], [7.4, 14.8], [9.0, 12.8], [9.0, 8.6], [5.4, 8.6]]],
            'H' => [
                [[1.2, 0.8], [1.2, 15.2]],
                [[8.8, 0.8], [8.8, 15.2]],
                [[1.2, 7.8], [8.8, 7.8]],
            ],
            'J' => [
                [[2.8, 1.0], [8.8, 1.0]],
                [[7.2, 1.0], [7.2, 11.6], [5.8, 14.4], [3.6, 15.2], [1.6, 14.2], [0.9, 12.2]],
            ],
            'K' => [
                [[1.4, 0.8], [1.4, 15.2]],
                [[8.8, 0.8], [1.6, 8.4]],
                [[3.8, 6.2], [9.0, 15.2]],
            ],
            'L' => [[[1.6, 0.8], [1.6, 15.0], [9.0, 15.0]]],
            'M' => [[[0.8, 15.2], [0.8, 0.8], [5.0, 9.6], [9.2, 0.8], [9.2, 15.2]]],
            'N' => [[[1.2, 15.2], [1.2, 0.8], [8.8, 15.2], [8.8, 0.8]]],
            'P' => [[[1.4, 15.2], [1.4, 0.8], [6.2, 0.8], [8.6, 2.2], [9.0, 4.6], [8.2, 7.2], [6.0, 8.4], [1.4, 8.4]]],
            'Q' => [
                [[5.0, 0.9], [2.4, 2.1], [1.0, 5.4], [1.0, 10.0], [2.4, 13.4], [5.0, 14.8], [7.6, 13.4], [9.0, 10.0], [9.0, 5.4], [7.6, 2.1], [5.0, 0.9]],
                [[6.0, 11.2], [9.4, 15.4]],
            ],
            'R' => [
                [[1.4, 15.2], [1.4, 0.8], [6.2, 0.8], [8.5, 2.2], [8.9, 4.6], [8.0, 7.0], [5.8, 8.2], [1.4, 8.2]],
                [[5.2, 8.2], [9.0, 15.2]],
            ],
            'S' => [[[8.6, 2.8], [6.6, 1.0], [3.6, 0.9], [1.5, 2.4], [1.4, 4.8], [3.2, 6.6], [6.8, 8.2], [8.8, 10.0], [8.9, 12.8], [6.8, 14.9], [3.6, 15.2], [1.2, 13.4]]],
            'T' => [
                [[0.6, 1.0], [9.4, 1.0]],
                [[5.0, 1.0], [5.0, 15.2]],
            ],
            'U' => [[[1.2, 0.8], [1.2, 11.2], [2.4, 14.0], [5.0, 15.2], [7.6, 14.0], [8.8, 11.2], [8.8, 0.8]]],
            'V' => [[[0.8, 0.8], [5.0, 15.2], [9.2, 0.8]]],
            'W' => [[[0.4, 0.8], [2.4, 15.2], [5.0, 6.8], [7.6, 15.2], [9.6, 0.8]]],
            'X' => [
                [[1.0, 0.8], [9.0, 15.2]],
                [[9.0, 0.8], [1.0, 15.2]],
            ],
            'Y' => [
                [[0.8, 0.8], [5.0, 8.2], [9.2, 0.8]],
                [[5.0, 8.2], [5.0, 15.2]],
            ],
            'Z' => [[[1.0, 1.0], [9.0, 1.0], [1.0, 15.0], [9.0, 15.0]]],
        ];

        return self::$glyphPaths;
    }
}
