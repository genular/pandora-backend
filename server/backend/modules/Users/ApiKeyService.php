<?php

namespace PANDORA\Users;

use Medoo\Medoo;
use Noodlehaus\Config;
use PANDORA\Helpers\Helpers;
use PDO;

/**
 * Manages per-user personal API keys stored with a unique SHA-256 lookup hash
 * and an AES-256-GCM encrypted copy so only the owning user can reveal/copy
 * their key via an authenticated browser session.
 */
class ApiKeyService
{
    public const KEY_PREFIX = 'pdr_live_';
    public const KEY_RANDOM_BYTES = 24; // 48 lowercase hex characters (192 bits entropy)
    public const KEY_HEX_LENGTH = 48;
    public const MAX_KEYS_PER_USER = 10;
    public const LAST_USED_TOUCH_SECONDS = 60;
    private const HKDF_INFO = 'pandora-user-api-keys-v1';

    /** @var Medoo */
    private $database;

    /** @var Config */
    private $config;

    /** @var bool */
    private static $schemaChecked = false;

    public function __construct(Medoo $database, Config $config)
    {
        $this->database = $database;
        $this->config = $config;
    }

    /**
     * Validate canonical personal API key syntax.
     */
    public static function isApiKeyFormat(string $token): bool
    {
        return (bool) preg_match('/\A' . preg_quote(self::KEY_PREFIX, '/') . '[a-f0-9]{' . self::KEY_HEX_LENGTH . '}\z/', $token);
    }

    /**
     * Validate legacy/interactive 64-char hex browser session token syntax.
     */
    public static function isSessionTokenFormat(string $token): bool
    {
        return (bool) preg_match('/\A[a-f0-9]{64}\z/', $token);
    }

    /**
     * Build a safe masked preview (e.g. pdr_live_a1b2••••••••9f0e).
     */
    public static function formatMaskedKey(string $prefix, string $last4): string
    {
        return $prefix . '••••••••' . $last4;
    }

    /**
     * Idempotently create the users_api_keys table once per PHP worker lifecycle.
     */
    public function ensureSchema(): void
    {
        if (self::$schemaChecked) {
            return;
        }

        $pdo = $this->database->pdo;
        $pdo->exec(
            "CREATE TABLE IF NOT EXISTS `users_api_keys` (
                `id` int(11) NOT NULL AUTO_INCREMENT,
                `uid` int(11) NOT NULL,
                `name` varchar(80) NOT NULL,
                `key_prefix` varchar(16) NOT NULL,
                `key_last4` char(4) NOT NULL,
                `key_hash` char(64) NOT NULL,
                `key_ciphertext` text NOT NULL,
                `created_at` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
                `last_used_at` datetime DEFAULT NULL,
                `last_used_ip` varchar(45) DEFAULT NULL,
                `expires_at` datetime DEFAULT NULL,
                PRIMARY KEY (`id`),
                UNIQUE KEY `uniq_users_api_keys_hash` (`key_hash`),
                KEY `idx_users_api_keys_uid_created` (`uid`, `created_at`),
                KEY `idx_users_api_keys_expires` (`expires_at`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci"
        );

        self::$schemaChecked = true;
    }

    /**
     * Report whether encryption derives from PANDORA_APP_KEY / default.security.app_key
     * or falls back to default.secret + default.salt.
     */
    public function getEncryptionSource(): string
    {
        $resolved = $this->deriveEncodedKey();
        return $resolved['source'];
    }

    /**
     * Derive a domain-separated 32-byte key encoded as "base64:..." for Helpers::encryptAtRest().
     *
     * @return array{key: string, source: string}
     */
    private function deriveEncodedKey(): array
    {
        $candidates = [];
        $envVal = getenv('PANDORA_APP_KEY');
        if (is_string($envVal) && trim($envVal) !== '') {
            $candidates[] = trim($envVal);
        }
        if (isset($_ENV['PANDORA_APP_KEY']) && is_string($_ENV['PANDORA_APP_KEY']) && trim($_ENV['PANDORA_APP_KEY']) !== '') {
            $candidates[] = trim($_ENV['PANDORA_APP_KEY']);
        }
        if (isset($_SERVER['PANDORA_APP_KEY']) && is_string($_SERVER['PANDORA_APP_KEY']) && trim($_SERVER['PANDORA_APP_KEY']) !== '') {
            $candidates[] = trim($_SERVER['PANDORA_APP_KEY']);
        }
        $cfgAppKey = $this->config->get('default.security.app_key', null);
        if (is_string($cfgAppKey) && trim($cfgAppKey) !== '') {
            $candidates[] = trim($cfgAppKey);
        }

        foreach ($candidates as $candidate) {
            $bin = false;
            if (strpos($candidate, 'base64:') === 0) {
                $bin = base64_decode(substr($candidate, 7), true);
            } elseif (preg_match('/\A[a-fA-F0-9]{64}\z/', $candidate)) {
                $bin = hex2bin($candidate);
            }
            if (is_string($bin) && strlen($bin) === 32) {
                $derived = hash_hkdf('sha256', $bin, 32, self::HKDF_INFO);
                return [
                    'key' => 'base64:' . base64_encode($derived),
                    'source' => 'app_key',
                ];
            }
        }

        $secret = trim((string) $this->config->get('default.secret', ''));
        $salt = trim((string) $this->config->get('default.salt', ''));
        if ($secret === '' && $salt === '') {
            throw new \RuntimeException('Unable to derive API key encryption key: configure PANDORA_APP_KEY or default.secret.');
        }

        $derived = hash_hkdf('sha256', $secret . '|' . $salt, 32, self::HKDF_INFO);
        return [
            'key' => 'base64:' . base64_encode($derived),
            'source' => 'secret_fallback',
        ];
    }

    /**
     * Fetch database clock as Unix timestamp & MySQL datetime to avoid PHP/DB timezone drift.
     *
     * @return array{now_str: string, now_ts: int}
     */
    private function getDbNow(): array
    {
        $row = $this->database->pdo->query('SELECT NOW() AS now_str, UNIX_TIMESTAMP(NOW()) AS now_ts')->fetch(PDO::FETCH_ASSOC);
        if (is_array($row) && !empty($row['now_str'])) {
            return [
                'now_str' => (string) $row['now_str'],
                'now_ts' => (int) ($row['now_ts'] ?? time()),
            ];
        }
        $ts = time();
        return [
            'now_str' => date('Y-m-d H:i:s', $ts),
            'now_ts' => $ts,
        ];
    }

    /**
     * Normalize a row returned from SELECT (without key_ciphertext or key_hash).
     */
    private function formatKeyRow(array $row): array
    {
        $prefix = (string) ($row['key_prefix'] ?? self::KEY_PREFIX);
        $last4 = (string) ($row['key_last4'] ?? '****');
        $expiresAt = isset($row['expires_at']) && $row['expires_at'] !== null && $row['expires_at'] !== ''
            ? (string) $row['expires_at']
            : null;
        $isExpired = !empty($row['is_expired']);

        return [
            'id' => (int) $row['id'],
            'name' => (string) $row['name'],
            'key_prefix' => $prefix,
            'key_last4' => $last4,
            'masked_key' => self::formatMaskedKey($prefix, $last4),
            'created_at' => (string) $row['created_at'],
            'last_used_at' => isset($row['last_used_at']) && $row['last_used_at'] !== null ? (string) $row['last_used_at'] : null,
            'last_used_ip' => isset($row['last_used_ip']) && $row['last_used_ip'] !== null ? (string) $row['last_used_ip'] : null,
            'expires_at' => $expiresAt,
            'is_expired' => $isExpired,
            'status' => $isExpired ? 'expired' : 'active',
        ];
    }

    /**
     * List masked metadata for all API keys owned by $uid.
     */
    public function listKeysForUser(int $uid): array
    {
        $this->ensureSchema();
        $stmt = $this->database->pdo->prepare(
            "SELECT
                id,
                name,
                key_prefix,
                key_last4,
                created_at,
                last_used_at,
                last_used_ip,
                expires_at,
                CASE WHEN expires_at IS NOT NULL AND expires_at <= NOW() THEN 1 ELSE 0 END AS is_expired
            FROM users_api_keys
            WHERE uid = :uid
            ORDER BY created_at DESC, id DESC"
        );
        $stmt->execute([':uid' => $uid]);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC) ?: [];

        $result = [];
        foreach ($rows as $row) {
            $result[] = $this->formatKeyRow($row);
        }
        return $result;
    }

    /**
     * Create a new encrypted personal API key owned by $uid.
     *
     * @throws \InvalidArgumentException on invalid label or expiry
     * @throws \OverflowException when the user already has MAX_KEYS_PER_USER keys
     */
    public function createKey(int $uid, string $name, ?string $expiresAtRaw = null, ?int $expiresInDays = null): array
    {
        $this->ensureSchema();

        $cleanName = preg_replace('/[\x00-\x1F\x7F]+/u', ' ', $name);
        $cleanName = trim((string) $cleanName);
        $nameLen = function_exists('mb_strlen') ? mb_strlen($cleanName, 'UTF-8') : strlen($cleanName);
        if ($nameLen < 1 || $nameLen > 80) {
            throw new \InvalidArgumentException('API key name must be between 1 and 80 characters.');
        }

        $expiresAtSql = null;
        if ($expiresInDays !== null) {
            if ($expiresInDays < 1 || $expiresInDays > 3650) {
                throw new \InvalidArgumentException('Expiration duration must be between 1 and 3650 days.');
            }
            $stmtExp = $this->database->pdo->prepare('SELECT DATE_ADD(NOW(), INTERVAL :days DAY)');
            $stmtExp->bindValue(':days', $expiresInDays, PDO::PARAM_INT);
            $stmtExp->execute();
            $expiresAtSql = (string) $stmtExp->fetchColumn();
        } elseif ($expiresAtRaw !== null && trim($expiresAtRaw) !== '') {
            $trimmedExp = trim($expiresAtRaw);
            $dateOnly = (bool) preg_match('/\A\d{4}-\d{2}-\d{2}\z/', $trimmedExp);
            try {
                $dt = $dateOnly
                    ? new \DateTimeImmutable($trimmedExp . ' 23:59:59')
                    : new \DateTimeImmutable($trimmedExp);
            } catch (\Throwable $e) {
                throw new \InvalidArgumentException('Invalid expiration date format. Use YYYY-MM-DD or ISO-8601.');
            }
            $expiresAtSql = $dt->format('Y-m-d H:i:s');
            $dbNow = $this->getDbNow();
            if ($expiresAtSql <= $dbNow['now_str']) {
                throw new \InvalidArgumentException('Expiration date must be in the future.');
            }
        }

        $rawKey = self::KEY_PREFIX . bin2hex(random_bytes(self::KEY_RANDOM_BYTES));
        $keyPrefix = substr($rawKey, 0, strlen(self::KEY_PREFIX) + 4);
        $keyLast4 = substr($rawKey, -4);
        $keyHash = hash('sha256', $rawKey);
        $derived = $this->deriveEncodedKey();
        $ciphertext = Helpers::encryptAtRest($rawKey, $derived['key']);

        $pdo = $this->database->pdo;
        $startedTx = false;
        if (!$pdo->inTransaction()) {
            $pdo->beginTransaction();
            $startedTx = true;
        }

        try {
            $countStmt = $pdo->prepare('SELECT COUNT(*) FROM users_api_keys WHERE uid = :uid FOR UPDATE');
            $countStmt->execute([':uid' => $uid]);
            $existingCount = (int) $countStmt->fetchColumn();
            if ($existingCount >= self::MAX_KEYS_PER_USER) {
                if ($startedTx) {
                    $pdo->rollBack();
                }
                throw new \OverflowException(
                    'Maximum of ' . self::MAX_KEYS_PER_USER . ' API keys per account reached. Delete an unused key first.'
                );
            }

            $insStmt = $pdo->prepare(
                "INSERT INTO users_api_keys
                    (uid, name, key_prefix, key_last4, key_hash, key_ciphertext, created_at, expires_at)
                 VALUES
                    (:uid, :name, :key_prefix, :key_last4, :key_hash, :key_ciphertext, NOW(), :expires_at)"
            );
            $insStmt->bindValue(':uid', $uid, PDO::PARAM_INT);
            $insStmt->bindValue(':name', $cleanName, PDO::PARAM_STR);
            $insStmt->bindValue(':key_prefix', $keyPrefix, PDO::PARAM_STR);
            $insStmt->bindValue(':key_last4', $keyLast4, PDO::PARAM_STR);
            $insStmt->bindValue(':key_hash', $keyHash, PDO::PARAM_STR);
            $insStmt->bindValue(':key_ciphertext', $ciphertext, PDO::PARAM_STR);
            if ($expiresAtSql === null) {
                $insStmt->bindValue(':expires_at', null, PDO::PARAM_NULL);
            } else {
                $insStmt->bindValue(':expires_at', $expiresAtSql, PDO::PARAM_STR);
            }
            $insStmt->execute();
            $newId = (int) $pdo->lastInsertId();

            if ($startedTx) {
                $pdo->commit();
            }
        } catch (\Throwable $e) {
            if ($startedTx && $pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $e;
        }

        $fetchStmt = $pdo->prepare(
            "SELECT
                id,
                name,
                key_prefix,
                key_last4,
                created_at,
                last_used_at,
                last_used_ip,
                expires_at,
                CASE WHEN expires_at IS NOT NULL AND expires_at <= NOW() THEN 1 ELSE 0 END AS is_expired
            FROM users_api_keys
            WHERE id = :id AND uid = :uid
            LIMIT 1"
        );
        $fetchStmt->execute([':id' => $newId, ':uid' => $uid]);
        $row = $fetchStmt->fetch(PDO::FETCH_ASSOC);
        $formatted = is_array($row) ? $this->formatKeyRow($row) : [
            'id' => $newId,
            'name' => $cleanName,
            'key_prefix' => $keyPrefix,
            'key_last4' => $keyLast4,
            'masked_key' => self::formatMaskedKey($keyPrefix, $keyLast4),
            'created_at' => $this->getDbNow()['now_str'],
            'last_used_at' => null,
            'last_used_ip' => null,
            'expires_at' => $expiresAtSql,
            'is_expired' => false,
            'status' => 'active',
        ];
        $formatted['api_key'] = $rawKey;

        return $formatted;
    }

    /**
     * Decrypt and return a single API key strictly owned by $uid.
     * Returns null when the key does not exist or belongs to another user.
     *
     * @throws \RuntimeException when stored ciphertext cannot be decrypted
     */
    public function revealKeyForUser(int $uid, int $keyId): ?array
    {
        $this->ensureSchema();
        $stmt = $this->database->pdo->prepare(
            "SELECT
                id,
                name,
                key_prefix,
                key_last4,
                key_ciphertext,
                created_at,
                last_used_at,
                last_used_ip,
                expires_at,
                CASE WHEN expires_at IS NOT NULL AND expires_at <= NOW() THEN 1 ELSE 0 END AS is_expired
            FROM users_api_keys
            WHERE id = :id AND uid = :uid
            LIMIT 1"
        );
        $stmt->execute([':id' => $keyId, ':uid' => $uid]);
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            return null;
        }

        $derived = $this->deriveEncodedKey();
        $plaintext = Helpers::decryptAtRest((string) $row['key_ciphertext'], $derived['key']);
        if ($plaintext === null || !self::isApiKeyFormat($plaintext)) {
            throw new \RuntimeException('Unable to decrypt API key. If the server encryption key changed, delete and regenerate this key.');
        }

        $formatted = $this->formatKeyRow($row);
        $formatted['api_key'] = $plaintext;
        return $formatted;
    }

    /**
     * Permanently delete a single API key strictly owned by $uid.
     * Returns metadata of the removed key, or null if not found / not owned.
     */
    public function deleteKeyForUser(int $uid, int $keyId): ?array
    {
        $this->ensureSchema();
        $pdo = $this->database->pdo;
        $stmt = $pdo->prepare(
            'SELECT id, name, key_prefix, key_last4 FROM users_api_keys WHERE id = :id AND uid = :uid LIMIT 1'
        );
        $stmt->execute([':id' => $keyId, ':uid' => $uid]);
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        if (!is_array($row)) {
            return null;
        }

        $del = $pdo->prepare('DELETE FROM users_api_keys WHERE id = :id AND uid = :uid LIMIT 1');
        $del->execute([':id' => $keyId, ':uid' => $uid]);
        if ($del->rowCount() < 1) {
            return null;
        }

        return [
            'id' => (int) $row['id'],
            'name' => (string) $row['name'],
            'key_prefix' => (string) $row['key_prefix'],
            'masked_key' => self::formatMaskedKey((string) $row['key_prefix'], (string) $row['key_last4']),
        ];
    }

    /**
     * Authenticate an incoming personal API key across non-suspended accounts and non-expired rows.
     *
     * @return array{uid: int, api_key_id: int}|null
     */
    public function authenticateKey(string $rawKey, string $clientIp = ''): ?array
    {
        if (!self::isApiKeyFormat($rawKey)) {
            return null;
        }

        try {
            $this->ensureSchema();
            $hash = hash('sha256', $rawKey);
            $pdo = $this->database->pdo;
            $stmt = $pdo->prepare(
                "SELECT k.id, k.uid, k.key_hash
                 FROM users_api_keys k
                 INNER JOIN users u ON u.id = k.uid
                 WHERE k.key_hash = :key_hash
                   AND COALESCE(u.email_status, 0) >= 0
                   AND (k.expires_at IS NULL OR k.expires_at > NOW())
                 LIMIT 1"
            );
            $stmt->execute([':key_hash' => $hash]);
            $row = $stmt->fetch(PDO::FETCH_ASSOC);
            if (!is_array($row) || !isset($row['key_hash']) || !hash_equals((string) $row['key_hash'], $hash)) {
                return null;
            }

            $keyId = (int) $row['id'];
            $uid = (int) $row['uid'];
            if ($uid <= 0 || $keyId <= 0) {
                return null;
            }

            // Throttle last-used bookkeeping writes to at most once per minute per key.
            try {
                $safeIp = substr(trim($clientIp), 0, 45);
                $touch = $pdo->prepare(
                    "UPDATE users_api_keys
                     SET last_used_at = NOW(),
                         last_used_ip = CASE WHEN :ip <> '' THEN :ip_val ELSE last_used_ip END
                     WHERE id = :id
                       AND (last_used_at IS NULL OR last_used_at < DATE_SUB(NOW(), INTERVAL " . self::LAST_USED_TOUCH_SECONDS . " SECOND))"
                );
                $touch->execute([
                    ':ip' => $safeIp,
                    ':ip_val' => $safeIp,
                    ':id' => $keyId,
                ]);
            } catch (\Throwable $ignored) {
                // Bookkeeping failures must never reject a valid authenticated request.
            }

            return [
                'uid' => $uid,
                'api_key_id' => $keyId,
            ];
        } catch (\Throwable $e) {
            error_log('ApiKeyService::authenticateKey error: ' . $e->getMessage());
            return null;
        }
    }

    /**
     * Permanently delete all API keys belonging to a user (used during admin account deletion).
     */
    public function deleteAllForUser(int $uid): int
    {
        try {
            $stmt = $this->database->pdo->prepare('DELETE FROM users_api_keys WHERE uid = :uid');
            $stmt->execute([':uid' => $uid]);
            return $stmt->rowCount();
        } catch (\Throwable $e) {
            return 0;
        }
    }
}
