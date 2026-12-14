<?php

namespace PANDORA\System;

use Medoo\Medoo;
use Monolog\Logger;
use Noodlehaus\Config;
use PANDORA\Dataset\DatasetProportions;
use PANDORA\Dataset\DatasetQueue;
use PANDORA\Dataset\DatasetResamples;
use PANDORA\Dataset\DatasetResamplesMappings;
use PANDORA\Helpers\Helpers;
use PANDORA\Models\Models;
use PANDORA\Models\ModelsPackages;
use PANDORA\Models\ModelsPerformance;
use PANDORA\Models\ModelsVariables;
use PANDORA\Users\UsersFiles;
use PDO;

/**
 * Comprehensive Platform Administration, RBAC, Cross-User Governance,
 * Read-Only Scientific Inspection, and Audit Trail Service for PANDORA.
 */
class AdminService
{
    private const MAX_AUDIT_BYTES = 4194304; // 4 MB
    private const KEEP_AUDIT_BYTES = 2097152; // 2 MB

    /** @var Medoo */
    protected $database;
    /** @var Logger */
    protected $logger;
    /** @var Config */
    protected $Config;
    /** @var Helpers */
    protected $Helpers;
    /** @var FileSystem */
    protected $FileSystem;
    /** @var UserActivityLogger */
    protected $UserActivityLogger;
    /** @var UsersFiles */
    protected $UsersFiles;
    /** @var DatasetQueue */
    protected $DatasetQueue;
    /** @var DatasetResamples */
    protected $DatasetResamples;
    /** @var DatasetResamplesMappings */
    protected $DatasetResamplesMappings;
    /** @var DatasetProportions */
    protected $DatasetProportions;
    /** @var Models */
    protected $Models;
    /** @var ModelsPackages */
    protected $ModelsPackages;
    /** @var ModelsPerformance */
    protected $ModelsPerformance;
    /** @var ModelsVariables */
    protected $ModelsVariables;

    /** @var bool */
    private $tablesEnsured = false;
    /** @var string */
    private $backendRoot;
    /** @var string */
    private $auditFilePath;
    /** @var array<int, bool> */
    private $adminCache = [];

    public function __construct(
        Medoo $database,
        Logger $logger,
        Config $Config,
        Helpers $Helpers,
        FileSystem $FileSystem,
        UserActivityLogger $UserActivityLogger,
        UsersFiles $UsersFiles,
        DatasetQueue $DatasetQueue,
        DatasetResamples $DatasetResamples,
        DatasetResamplesMappings $DatasetResamplesMappings,
        DatasetProportions $DatasetProportions,
        Models $Models,
        ModelsPackages $ModelsPackages,
        ModelsPerformance $ModelsPerformance,
        ModelsVariables $ModelsVariables
    ) {
        $this->database = $database;
        $this->logger = $logger;
        $this->Config = $Config;
        $this->Helpers = $Helpers;
        $this->FileSystem = $FileSystem;
        $this->UserActivityLogger = $UserActivityLogger;
        $this->UsersFiles = $UsersFiles;
        $this->DatasetQueue = $DatasetQueue;
        $this->DatasetResamples = $DatasetResamples;
        $this->DatasetResamplesMappings = $DatasetResamplesMappings;
        $this->DatasetProportions = $DatasetProportions;
        $this->Models = $Models;
        $this->ModelsPackages = $ModelsPackages;
        $this->ModelsPerformance = $ModelsPerformance;
        $this->ModelsVariables = $ModelsVariables;

        $resolvedRoot = realpath(__DIR__ . '/../../../../');
        $this->backendRoot = $resolvedRoot !== false ? $resolvedRoot : dirname(__DIR__, 4);
        $logsDir = realpath(dirname(__DIR__, 2) . '/source/logs');
        if ($logsDir === false || $logsDir === '') {
            $logsDir = dirname(__DIR__, 2) . '/source/logs';
        }
        if (!is_dir($logsDir)) {
            if (!is_dir($logsDir) && !@mkdir($logsDir, 02770, true) && !is_dir($logsDir)) {
                $this->logger->addWarning('AdminService: failed to create logs directory ' . $logsDir);
            } else {
                @chmod($logsDir, 02770);
            }
        }
        $this->auditFilePath = rtrim($logsDir, '/') . '/admin_audit.jsonl';
    }

    /**
     * Ensures lightweight governance tables exist without altering core schema destructively.
     */
    public function ensureTables(): void
    {
        if ($this->tablesEnsured) {
            return;
        }
        try {
            $pdo = $this->database->pdo;
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS `admin_settings` (
                    `setting_key` VARCHAR(100) NOT NULL PRIMARY KEY,
                    `setting_value` TEXT NULL,
                    `updated_by` INT(11) NULL,
                    `updated` DATETIME NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
            ");
            $pdo->exec("
                CREATE TABLE IF NOT EXISTS `admin_invite_codes` (
                    `id` INT(11) NOT NULL AUTO_INCREMENT PRIMARY KEY,
                    `code` VARCHAR(64) NOT NULL UNIQUE,
                    `label` VARCHAR(255) NULL,
                    `assign_account_type` TINYINT(1) NOT NULL DEFAULT 2,
                    `max_uses` INT(11) NOT NULL DEFAULT 1,
                    `uses_count` INT(11) NOT NULL DEFAULT 0,
                    `expires_at` DATETIME NULL,
                    `is_active` TINYINT(1) NOT NULL DEFAULT 1,
                    `created_by` INT(11) NULL,
                    `created` DATETIME NULL,
                    `updated` DATETIME NULL
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
            ");
            $pdo->exec("
                INSERT IGNORE INTO `admin_settings` (`setting_key`, `setting_value`, `updated_by`, `updated`) VALUES
                ('open_registration_enabled', '0', NULL, NOW()),
                ('allow_atomiclab_bypass', '0', NULL, NOW());
            ");
            $this->tablesEnsured = true;
        } catch (\Throwable $e) {
            $this->logger->warning('AdminService::ensureTables warning: ' . $e->getMessage());
        }
    }

    /**
     * Generates a unique 32-character cryptographic personal recovery key fitting users_details.registration_key CHAR(32).
     */
    public static function generatePersonalRecoveryKey(): string
    {
        return 'pdr_' . bin2hex(random_bytes(14));
    }

    /**
     * Checks whether a key is a locally issued 32-character personal recovery key.
     */
    public static function isPersonalRecoveryKey(string $key): bool
    {
        return (bool) preg_match('/^pdr_[a-f0-9]{28}$/', trim($key));
    }

    /**
     * Verifies directly against MySQL that the given user is an active Global Administrator (account_type === 1).
     */
    public function isGlobalAdmin(int $userId, bool $useCache = true): bool
    {
        if ($userId <= 0) {
            return false;
        }
        if ($useCache && array_key_exists($userId, $this->adminCache)) {
            return $this->adminCache[$userId];
        }
        $stmt = $this->database->pdo->prepare("
            SELECT u.id, COALESCE(u.email_status, 0) AS email_status, COALESCE(ud.account_type, 0) AS account_type
            FROM users u
            INNER JOIN users_details ud ON u.id = ud.uid
            WHERE u.id = :uid
            LIMIT 1
        ");
        $stmt->execute([':uid' => $userId]);
        $row = $stmt->fetch(PDO::FETCH_ASSOC);
        $isAdmin = is_array($row)
            && (int) $row['email_status'] >= 0
            && (int) $row['account_type'] === 1;
        $this->adminCache[$userId] = $isAdmin;
        return $isAdmin;
    }

    /**
     * Counts active Global Administrators (optionally excluding a target UID) to prevent platform lockout.
     */
    public function countActiveGlobalAdmins(?int $excludeUid = null): int
    {
        $sql = "
            SELECT COUNT(*) FROM users u
            INNER JOIN users_details ud ON u.id = ud.uid
            WHERE COALESCE(u.email_status, 0) >= 0
              AND COALESCE(ud.account_type, 0) = 1
        ";
        $params = [];
        if ($excludeUid !== null && $excludeUid > 0) {
            $sql .= " AND u.id != :exclude_uid";
            $params[':exclude_uid'] = $excludeUid;
        }
        $stmt = $this->database->pdo->prepare($sql);
        $stmt->execute($params);
        return (int) $stmt->fetchColumn();
    }

    /**
     * Resolves the effective owner UID for read-only scientific Exploration endpoints.
     * Standard users always resolve to themselves; Global Admins resolve to the queue's actual owner.
     */
    public function resolveEffectiveQueueOwner(int $callerUid, int $queueId): int
    {
        if ($queueId <= 0 || !$this->isGlobalAdmin($callerUid)) {
            return $callerUid;
        }
        $row = $this->database->get('dataset_queue', ['uid [Int]'], ['id' => $queueId]);
        if (is_array($row) && !empty($row['uid'])) {
            return (int) $row['uid'];
        }
        return $callerUid;
    }

    /**
     * Resolves the effective owner UID for resample-level Exploration endpoints.
     */
    public function resolveEffectiveResampleOwner(int $callerUid, $resampleIds): int
    {
        if (!$this->isGlobalAdmin($callerUid)) {
            return $callerUid;
        }
        $firstId = 0;
        if (is_array($resampleIds)) {
            foreach ($resampleIds as $candidate) {
                if ((int) $candidate > 0) {
                    $firstId = (int) $candidate;
                    break;
                }
            }
        } elseif ((int) $resampleIds > 0) {
            $firstId = (int) $resampleIds;
        }
        if ($firstId <= 0) {
            return $callerUid;
        }
        $stmt = $this->database->pdo->prepare("
            SELECT dq.uid
            FROM dataset_resamples dr
            INNER JOIN dataset_queue dq ON dr.dqid = dq.id
            WHERE dr.id = :rid
            LIMIT 1
        ");
        $stmt->execute([':rid' => $firstId]);
        $uid = $stmt->fetchColumn();
        return ($uid !== false && (int) $uid > 0) ? (int) $uid : $callerUid;
    }

    /**
     * Appends an immutable entry to var/logs/admin_audit.jsonl and mirrors to actor's activity stream.
     */
    public function recordAudit(
        int $actorUid,
        string $action,
        string $target,
        string $summary,
        array $meta = [],
        string $ip = ''
    ): void {
        $actorName = 'User #' . $actorUid;
        if ($actorUid > 0) {
            $uRow = $this->database->get('users', ['username'], ['id' => $actorUid]);
            if (is_array($uRow) && !empty($uRow['username'])) {
                $actorName = (string) $uRow['username'];
            }
        }

        // Scrub sensitive keys defensively
        $cleanMeta = [];
        foreach ($meta as $k => $v) {
            $lk = strtolower((string) $k);
            if (
                strpos($lk, 'password') !== false ||
                strpos($lk, 'secret') !== false ||
                strpos($lk, 'salt') !== false ||
                strpos($lk, 'token') !== false ||
                strpos($lk, 'recovery_key') !== false ||
                strpos($lk, 'llm_api_key') !== false
            ) {
                continue;
            }
            $cleanMeta[$k] = is_string($v) ? $this->UserActivityLogger->sanitizeText($v) : $v;
        }

        $tzName = @date_default_timezone_get() ?: 'UTC';
        $now = new \DateTimeImmutable('now', new \DateTimeZone($tzName));
        $entry = [
            'id' => substr( bin2hex(random_bytes(8)), 0, 16 ),
            'ts' => $now->format('Y-m-d H:i:s'),
            'ts_iso' => $now->format('c'),
            'actor_uid' => $actorUid,
            'actor_username' => $actorName,
            'action' => $action,
            'target' => $this->UserActivityLogger->sanitizeText($target),
            'summary' => $this->UserActivityLogger->sanitizeText($summary),
            'ip' => trim($ip) !== '' ? trim($ip) : '127.0.0.1',
            'meta' => $cleanMeta,
        ];

        $line = json_encode($entry, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        if (is_string($line)) {
            $isNew = !file_exists($this->auditFilePath);
            $fp = @fopen($this->auditFilePath, 'ab');
            if (is_resource($fp)) {
                if (@flock($fp, LOCK_EX)) {
                    @fwrite($fp, $line . "\n");
                    @fflush($fp);
                    @flock($fp, LOCK_UN);
                }
                @fclose($fp);
                if ($isNew) {
                    @chmod($this->auditFilePath, 0640);
                }
                $this->maybeCompactAuditFile();
            }
        }

        if ($actorUid > 0) {
            $this->UserActivityLogger->log(
                $actorUid,
                'api-backend',
                'INFO',
                '[Admin] ' . $summary,
                $target,
                null,
                'admin.' . $action,
                $cleanMeta
            );
        }
    }

    private function maybeCompactAuditFile(): void
    {
        clearstatcache(true, $this->auditFilePath);
        $size = @filesize($this->auditFilePath);
        if ($size === false || $size <= self::MAX_AUDIT_BYTES) {
            return;
        }
        $fp = @fopen($this->auditFilePath, 'c+b');
        if (!is_resource($fp)) {
            return;
        }
        if (@flock($fp, LOCK_EX)) {
            $stat = fstat($fp);
            $curSize = is_array($stat) ? (int) $stat['size'] : 0;
            if ($curSize > self::MAX_AUDIT_BYTES) {
                $offset = max(0, $curSize - self::KEEP_AUDIT_BYTES);
                fseek($fp, $offset);
                $tail = stream_get_contents($fp);
                if (is_string($tail)) {
                    $nl = strpos($tail, "\n");
                    if ($nl !== false) {
                        $tail = substr($tail, $nl + 1);
                    }
                    ftruncate($fp, 0);
                    rewind($fp);
                    fwrite($fp, $tail);
                    fflush($fp);
                }
            }
            @flock($fp, LOCK_UN);
        }
        @fclose($fp);
    }

    /**
     * Reads paginated Admin Audit Trail entries newest-first.
     */
    public function readAuditLogs(int $page = 1, int $limit = 50, string $search = '', string $actionFilter = ''): array
    {
        $page = max(1, $page);
        $limit = max(1, min(200, $limit));
        if (!is_file($this->auditFilePath) || !is_readable($this->auditFilePath)) {
            return ['items' => [], 'total' => 0, 'page' => $page, 'limit' => $limit];
        }

        $raw = @file($this->auditFilePath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
        if (!is_array($raw)) {
            return ['items' => [], 'total' => 0, 'page' => $page, 'limit' => $limit];
        }

        $needle = strtolower(trim($search));
        $actNeedle = strtolower(trim($actionFilter));
        $entries = [];
        for ($i = count($raw) - 1; $i >= 0; $i--) {
            $decoded = json_decode($raw[$i], true);
            if (!is_array($decoded)) {
                continue;
            }
            if ($actNeedle !== '' && strtolower((string) ($decoded['action'] ?? '')) !== $actNeedle) {
                continue;
            }
            if ($needle !== '') {
                $hay = strtolower(
                    ($decoded['actor_username'] ?? '') . ' ' .
                    ($decoded['action'] ?? '') . ' ' .
                    ($decoded['target'] ?? '') . ' ' .
                    ($decoded['summary'] ?? '') . ' ' .
                    ($decoded['ip'] ?? '')
                );
                if (strpos($hay, $needle) === false) {
                    continue;
                }
            }
            $entries[] = $decoded;
        }

        $total = count($entries);
        $offset = ($page - 1) * $limit;
        return [
            'items' => array_slice($entries, $offset, $limit),
            'total' => $total,
            'page' => $page,
            'limit' => $limit,
        ];
    }

    // =========================================================================
    // REGISTRATION POLICY, INVITE CODES & PASSWORD RESET HARDENING
    // =========================================================================

    private static function escapeLike(string $value): string
    {
        return str_replace(['\\', '%', '_'], ['\\\\', '\\%', '\\_'], $value);
    }

    private static function maskInviteCode(string $code): string
    {
        $clean = trim($code);
        if (strlen($clean) <= 6) {
            return '••••';
        }
        return substr($clean, 0, 4) . '••••' . substr($clean, -2);
    }

    private function stopFlagPath(int $queueId): string
    {
        return Helpers::resolveRuntimePath($this->Config, 'locks') . '/stop_cron_analysis_' . $queueId;
    }

    public function getRegistrationSettings(): array
    {
        $this->ensureTables();
        $rows = $this->database->select('admin_settings', ['setting_key', 'setting_value']);
        $map = [
            'open_registration_enabled' => false,
            'allow_atomiclab_bypass' => false,
        ];
        if (is_array($rows)) {
            foreach ($rows as $r) {
                $k = (string) ($r['setting_key'] ?? '');
                $v = (string) ($r['setting_value'] ?? '');
                if ($k === 'open_registration_enabled') {
                    $map[$k] = ($v === '1' || strtolower($v) === 'true');
                }
            }
        }
        return $map;
    }

    /**
     * Evaluates a registration code against fresh-install bootstrap, admin invite codes, and platform policy.
     */
    public function evaluateRegistrationCode(string $rawCode, int $totalUsersRegistered): array
    {
        $this->ensureTables();
        $code = trim($rawCode);
        if ($code === '') {
            return [
                'valid' => false,
                'mode' => 'invalid',
                'assign_account_type' => 2,
                'invite_id' => null,
                'reason' => 'Registration code is required.',
            ];
        }

        // Fresh installation: User #1 is ALWAYS Global Administrator (account_type = 1)
        if ($totalUsersRegistered < 1) {
            return [
                'valid' => true,
                'mode' => 'bootstrap',
                'assign_account_type' => 1,
                'invite_id' => null,
                'reason' => 'Initial administrator bootstrap.',
            ];
        }

        // Check admin-issued invite codes first (work even when open registration is disabled)
        $stmt = $this->database->pdo->prepare("
            SELECT id, code, assign_account_type, max_uses, uses_count, expires_at, is_active,
                   (expires_at IS NOT NULL AND expires_at <= NOW()) AS is_expired
            FROM admin_invite_codes
            WHERE LOWER(code) = LOWER(:code)
            LIMIT 1
        ");
        $stmt->execute([':code' => $code]);
        $invite = $stmt->fetch(PDO::FETCH_ASSOC);
        if (is_array($invite)) {
            if ((int) $invite['is_active'] !== 1) {
                return [
                    'valid' => false,
                    'mode' => 'invalid',
                    'assign_account_type' => 2,
                    'invite_id' => null,
                    'reason' => 'This invite code has been deactivated.',
                ];
            }
            $maxUses = (int) $invite['max_uses'];
            $usesCount = (int) $invite['uses_count'];
            if ($maxUses > 0 && $usesCount >= $maxUses) {
                return [
                    'valid' => false,
                    'mode' => 'invalid',
                    'assign_account_type' => 2,
                    'invite_id' => null,
                    'reason' => 'This invite code has reached its maximum usage limit.',
                ];
            }
            if (!empty($invite['is_expired'])) {
                return [
                    'valid' => false,
                    'mode' => 'invalid',
                    'assign_account_type' => 2,
                    'invite_id' => null,
                    'reason' => 'This invite code has expired.',
                ];
            }
            $assignedRole = (int) $invite['assign_account_type'];
            if (!in_array($assignedRole, [1, 2, 3, 4], true)) {
                $assignedRole = 2;
            }
            return [
                'valid' => true,
                'mode' => 'invite',
                'assign_account_type' => $assignedRole,
                'invite_id' => (int) $invite['id'],
                'reason' => 'Valid administrator invite code.',
            ];
        }

        $settings = $this->getRegistrationSettings();
        if (!$settings['open_registration_enabled']) {
            return [
                'valid' => false,
                'mode' => 'invalid',
                'assign_account_type' => 2,
                'invite_id' => null,
                'reason' => 'Open registration is disabled on this PANDORA instance. Please use an administrator invite code.',
            ];
        }

        if (strtolower($code) === base64_decode('YXRvbWljbGFi')) {
            // Hardcoded shared bypass code permanently disabled (SEC-15)
            return [
                'valid' => false,
                'mode' => 'invalid',
                'assign_account_type' => 2,
                'invite_id' => null,
                'reason' => 'Shared bypass registration code is disabled. Please use an administrator invite code.',
            ];
        }

        return [
            'valid' => null, // Defer to System::checkRegistrationKey remote check
            'mode' => 'remote',
            'assign_account_type' => 2,
            'invite_id' => null,
            'reason' => '',
        ];
    }

    public function consumeInviteCode(int $inviteId): bool
    {
        if ($inviteId <= 0) {
            return false;
        }
        $this->ensureTables();
        // Atomic conditional increment defeats concurrent max_uses redemption races (SEC-17)
        $stmt = $this->database->pdo->prepare("
            UPDATE admin_invite_codes
            SET uses_count = uses_count + 1,
                is_active = CASE WHEN max_uses > 0 AND (uses_count + 1) >= max_uses THEN 0 ELSE is_active END,
                updated = NOW()
            WHERE id = :id
              AND is_active = 1
              AND (max_uses = 0 OR uses_count < max_uses)
              AND (expires_at IS NULL OR expires_at > NOW())
        ");
        $stmt->execute([':id' => $inviteId]);
        return $stmt->rowCount() === 1;
    }

    /**
     * Blocks shared, short, organization, or invite codes from ever resetting a user's password.
     */
    public function isForbiddenPasswordResetKey(string $rawKey): bool
    {
        $this->ensureTables();
        $key = trim($rawKey);
        if ($key === '' || strlen($key) < 16) {
            return true;
        }
        if (strtolower($key) === base64_decode('YXRvbWljbGFi')) {
            return true;
        }
        $stmt = $this->database->pdo->prepare("SELECT COUNT(*) FROM admin_invite_codes WHERE LOWER(code) = LOWER(:c)");
        $stmt->execute([':c' => $key]);
        if ((int) $stmt->fetchColumn() > 0) {
            return true;
        }
        $stmtOrg = $this->database->pdo->prepare("SELECT COUNT(*) FROM organization WHERE LOWER(invite_code) = LOWER(:c)");
        $stmtOrg->execute([':c' => $key]);
        if ((int) $stmtOrg->fetchColumn() > 0) {
            return true;
        }
        return false;
    }

    public function listInvitesAndSettings(): array
    {
        $this->ensureTables();
        $stmt = $this->database->pdo->query("
            SELECT ic.*, u.username AS created_by_username
            FROM admin_invite_codes ic
            LEFT JOIN users u ON ic.created_by = u.id
            ORDER BY ic.id DESC
        ");
        $invites = $stmt ? $stmt->fetchAll(PDO::FETCH_ASSOC) : [];
        foreach ($invites as &$inv) {
            $inv['id'] = (int) $inv['id'];
            $inv['assign_account_type'] = (int) $inv['assign_account_type'];
            $inv['max_uses'] = (int) $inv['max_uses'];
            $inv['uses_count'] = (int) $inv['uses_count'];
            $inv['is_active'] = (int) $inv['is_active'] === 1;
            $inv['is_expired'] = !empty($inv['expires_at']) && strtotime((string) $inv['expires_at']) <= time();
        }
        unset($inv);

        return [
            'settings' => $this->getRegistrationSettings(),
            'invites' => $invites,
        ];
    }

    public function createInviteCode(int $actorUid, array $payload, string $ip = ''): array
    {
        $this->ensureTables();
        $customCode = isset($payload['code']) ? trim((string) $payload['code']) : '';
        if ($customCode !== '') {
            if (!preg_match('/^[A-Za-z0-9_-]{6,64}$/', $customCode)) {
                throw new \InvalidArgumentException('Custom invite code must be 6-64 alphanumeric, dash, or underscore characters.');
            }
            if (strtolower($customCode) === base64_decode('YXRvbWljbGFi')) {
                throw new \InvalidArgumentException('Cannot use reserved bypass keyword as an invite code.');
            }
            $code = $customCode;
        } else {
            $code = 'INV-' . strtoupper(bin2hex(random_bytes(6)));
        }

        $existsStmt = $this->database->pdo->prepare("SELECT COUNT(*) FROM admin_invite_codes WHERE LOWER(code) = LOWER(:c)");
        $existsStmt->execute([':c' => $code]);
        if ((int) $existsStmt->fetchColumn() > 0) {
            throw new \InvalidArgumentException('Invite code already exists.');
        }

        $role = isset($payload['assign_account_type']) ? (int) $payload['assign_account_type'] : 2;
        if (!in_array($role, [1, 2, 3, 4], true)) {
            $role = 2;
        }
        $maxUses = isset($payload['max_uses']) ? max(0, (int) $payload['max_uses']) : 1;
        $label = isset($payload['label']) ? substr(trim((string) $payload['label']), 0, 255) : '';
        $expiresAt = null;
        if (!empty($payload['expires_at'])) {
            $ts = strtotime((string) $payload['expires_at']);
            if ($ts !== false && $ts > time()) {
                $expiresAt = date('Y-m-d H:i:s', $ts);
            }
        } elseif (!empty($payload['expires_in_days']) && (int) $payload['expires_in_days'] > 0) {
            $expiresAt = date('Y-m-d H:i:s', time() + ((int) $payload['expires_in_days'] * 86400));
        }

        $this->database->insert('admin_invite_codes', [
            'code' => $code,
            'label' => $label !== '' ? $label : null,
            'assign_account_type' => $role,
            'max_uses' => $maxUses,
            'uses_count' => 0,
            'expires_at' => $expiresAt,
            'is_active' => 1,
            'created_by' => $actorUid,
            'created' => Medoo::raw('NOW()'),
            'updated' => Medoo::raw('NOW()'),
        ]);
        $newId = (int) $this->database->id();

        $this->recordAudit(
            $actorUid,
            'invite.created',
            'Invite #' . $newId,
            sprintf('Created invite code "%s" (role=%s, max_uses=%s)', self::maskInviteCode((string) $code), self::roleLabel($role), $maxUses === 0 ? 'unlimited' : (string) $maxUses),
            ['invite_id' => $newId, 'role' => $role, 'max_uses' => $maxUses, 'expires_at' => $expiresAt],
            $ip
        );

        return [
            'id' => $newId,
            'code' => $code,
            'label' => $label,
            'assign_account_type' => $role,
            'max_uses' => $maxUses,
            'expires_at' => $expiresAt,
        ];
    }

    public function updateInviteOrSettings(int $actorUid, array $payload, string $ip = ''): array
    {
        $this->ensureTables();
        $action = isset($payload['action']) ? trim((string) $payload['action']) : '';

        if ($action === 'update_settings') {
            $updates = [];
            foreach (['open_registration_enabled'] as $key) {
                if (array_key_exists($key, $payload)) {
                    $val = !empty($payload[$key]) ? '1' : '0';
                    $stmt = $this->database->pdo->prepare("
                        INSERT INTO admin_settings (setting_key, setting_value, updated_by, updated)
                        VALUES (:k, :v, :u, NOW())
                        ON DUPLICATE KEY UPDATE setting_value = :v2, updated_by = :u2, updated = NOW()
                    ");
                    $stmt->execute([
                        ':k' => $key,
                        ':v' => $val,
                        ':u' => $actorUid,
                        ':v2' => $val,
                        ':u2' => $actorUid,
                    ]);
                    $updates[$key] = ($val === '1');
                }
            }
            $this->recordAudit(
                $actorUid,
                'settings.registration_updated',
                'Registration Policy',
                'Updated platform registration governance settings',
                $updates,
                $ip
            );
            return $this->listInvitesAndSettings();
        }

        $inviteId = isset($payload['invite_id']) ? (int) $payload['invite_id'] : 0;
        if ($inviteId <= 0) {
            throw new \InvalidArgumentException('Valid invite_id is required.');
        }
        $inv = $this->database->get('admin_invite_codes', '*', ['id' => $inviteId]);
        if (!is_array($inv)) {
            throw new \RuntimeException('Invite code not found.');
        }

        if ($action === 'toggle_invite') {
            $next = !empty($payload['is_active']) ? 1 : 0;
            $this->database->update('admin_invite_codes', [
                'is_active' => $next,
                'updated' => Medoo::raw('NOW()'),
            ], ['id' => $inviteId]);
            $this->recordAudit(
                $actorUid,
                'invite.toggled',
                'Invite #' . $inviteId,
                sprintf('%s invite code "%s"', $next === 1 ? 'Activated' : 'Deactivated', self::maskInviteCode((string) $inv['code'])),
                ['invite_id' => $inviteId, 'is_active' => (bool) $next],
                $ip
            );
        } elseif ($action === 'delete_invite') {
            $this->database->delete('admin_invite_codes', ['id' => $inviteId]);
            $this->recordAudit(
                $actorUid,
                'invite.deleted',
                'Invite #' . $inviteId,
                sprintf('Deleted invite code "%s"', self::maskInviteCode((string) $inv['code'])),
                ['invite_id' => $inviteId],
                $ip
            );
        } else {
            throw new \InvalidArgumentException('Unsupported invite/settings action.');
        }

        return $this->listInvitesAndSettings();
    }

    public static function roleLabel(int $role): string
    {
        switch ($role) {
            case 1:
                return 'Global Administrator';
            case 3:
                return 'Organization Admin';
            case 4:
                return 'Organization User';
            case 2:
            default:
                return 'Standard User';
        }
    }

    // =========================================================================
    // PLATFORM OVERVIEW & SYSTEM HEALTH
    // =========================================================================

    public function getOverview(): array
    {
        $this->ensureTables();
        $pdo = $this->database->pdo;

        $userAgg = $pdo->query("
            SELECT
                COUNT(u.id) AS total_users,
                SUM(CASE WHEN COALESCE(ud.account_type, 2) = 1 AND COALESCE(u.email_status, 0) >= 0 THEN 1 ELSE 0 END) AS global_admins,
                SUM(CASE WHEN COALESCE(ud.account_type, 2) = 3 AND COALESCE(u.email_status, 0) >= 0 THEN 1 ELSE 0 END) AS org_admins,
                SUM(CASE WHEN COALESCE(ud.account_type, 2) IN (2, 4) AND COALESCE(u.email_status, 0) >= 0 THEN 1 ELSE 0 END) AS standard_users,
                SUM(CASE WHEN COALESCE(u.email_status, 0) < 0 THEN 1 ELSE 0 END) AS suspended_users,
                SUM(CASE WHEN COALESCE(u.email_status, 0) = 0 THEN 1 ELSE 0 END) AS unverified_users,
                SUM(CASE WHEN u.created >= DATE_SUB(NOW(), INTERVAL 7 DAY) THEN 1 ELSE 0 END) AS new_7d
            FROM users u
            LEFT JOIN users_details ud ON u.id = ud.uid
        ")->fetch(PDO::FETCH_ASSOC) ?: [];

        $activeSessions = (int) $pdo->query("SELECT COUNT(*) FROM users_sessions WHERE expires_at IS NOT NULL AND expires_at > NOW()")->fetchColumn();

        $queueAgg = $pdo->query("
            SELECT
                COUNT(*) AS total_queues,
                SUM(CASE WHEN status IN (1, 3, 4, 8) THEN 1 ELSE 0 END) AS active_queues,
                SUM(CASE WHEN status = 0 THEN 1 ELSE 0 END) AS draft_queues,
                SUM(CASE WHEN status = 7 THEN 1 ELSE 0 END) AS paused_queues,
                SUM(CASE WHEN status = 5 THEN 1 ELSE 0 END) AS completed_queues,
                SUM(CASE WHEN status = 6 THEN 1 ELSE 0 END) AS failed_queues,
                SUM(CASE WHEN status = 2 THEN 1 ELSE 0 END) AS canceled_queues,
                COALESCE(SUM(processing_time), 0) AS total_processing_seconds
            FROM dataset_queue
        ")->fetch(PDO::FETCH_ASSOC) ?: [];

        $resamplesCount = (int) $pdo->query("SELECT COUNT(*) FROM dataset_resamples")->fetchColumn();
        $modelAgg = $pdo->query("
            SELECT
                COUNT(*) AS total_models,
                SUM(CASE WHEN status = 1 THEN 1 ELSE 0 END) AS succeeded_models,
                SUM(CASE WHEN status = 0 OR (error IS NOT NULL AND error != '') THEN 1 ELSE 0 END) AS failed_models
            FROM models
        ")->fetch(PDO::FETCH_ASSOC) ?: [];

        $fileAgg = $pdo->query("
            SELECT
                COUNT(*) AS total_files,
                SUM(CASE WHEN item_type = 1 THEN 1 ELSE 0 END) AS uploaded_files,
                SUM(CASE WHEN item_type = 2 THEN 1 ELSE 0 END) AS artifact_files,
                COALESCE(SUM(size), 0) AS total_bytes,
                COALESCE(SUM(CASE WHEN item_type = 1 THEN size ELSE 0 END), 0) AS uploaded_bytes,
                COALESCE(SUM(CASE WHEN item_type = 2 THEN size ELSE 0 END), 0) AS artifact_bytes
            FROM users_files
            WHERE COALESCE(item_type, 1) IN (1, 2)
        ")->fetch(PDO::FETCH_ASSOC) ?: [];

        $perUserStorage = $pdo->query("
            SELECT
                u.id AS uid,
                u.username,
                COALESCE(ud.account_type, 2) AS account_type,
                COUNT(DISTINCT uf.id) AS files_count,
                COALESCE(SUM(uf.size), 0) AS storage_bytes,
                (SELECT COUNT(*) FROM dataset_queue dq WHERE dq.uid = u.id) AS queues_count
            FROM users u
            LEFT JOIN users_details ud ON u.id = ud.uid
            LEFT JOIN users_files uf ON u.id = uf.uid AND COALESCE(uf.item_type, 1) IN (1, 2)
            GROUP BY u.id
            ORDER BY storage_bytes DESC, queues_count DESC
            LIMIT 10
        ")->fetchAll(PDO::FETCH_ASSOC) ?: [];
        foreach ($perUserStorage as &$pu) {
            $pu['uid'] = (int) $pu['uid'];
            $pu['account_type'] = (int) $pu['account_type'];
            $pu['files_count'] = (int) $pu['files_count'];
            $pu['storage_bytes'] = (int) $pu['storage_bytes'];
            $pu['queues_count'] = (int) $pu['queues_count'];
        }
        unset($pu);

        $pkgAgg = $pdo->query("
            SELECT
                COUNT(*) AS total_packages,
                SUM(CASE WHEN installed = 1 THEN 1 ELSE 0 END) AS installed_packages,
                SUM(CASE WHEN classification = 1 AND installed = 1 THEN 1 ELSE 0 END) AS cls_packages,
                SUM(CASE WHEN regression = 1 AND installed = 1 THEN 1 ELSE 0 END) AS reg_packages,
                SUM(CASE WHEN survival = 1 AND installed = 1 THEN 1 ELSE 0 END) AS surv_packages
            FROM models_packages
        ")->fetch(PDO::FETCH_ASSOC) ?: [];
        $publicDatasetsTotal = (int) $pdo->query("SELECT COUNT(*) FROM public_databases")->fetchColumn();

        $dataPath = (string) ($this->Config->get('default.storage.local.data_path') ?: $this->backendRoot);
        if (!is_dir($dataPath)) {
            $dataPath = $this->backendRoot;
        }
        $diskFree = @disk_free_space($dataPath);
        $diskTotal = @disk_total_space($dataPath);
        $storageHealth = StorageHealthService::evaluate($this->Config, true);

        $recentQueues = $this->listQueues(['page' => 1, 'limit' => 6])['items'];
        $recentAudit = $this->readAuditLogs(1, 8)['items'];
        $workers = $this->probeWorkerPool();

        return [
            'users' => [
                'total' => (int) ($userAgg['total_users'] ?? 0),
                'global_admins' => (int) ($userAgg['global_admins'] ?? 0),
                'org_admins' => (int) ($userAgg['org_admins'] ?? 0),
                'standard_users' => (int) ($userAgg['standard_users'] ?? 0),
                'suspended' => (int) ($userAgg['suspended_users'] ?? 0),
                'unverified' => (int) ($userAgg['unverified_users'] ?? 0),
                'new_7d' => (int) ($userAgg['new_7d'] ?? 0),
                'active_sessions' => $activeSessions,
            ],
            'compute' => [
                'total_queues' => (int) ($queueAgg['total_queues'] ?? 0),
                'active_queues' => (int) ($queueAgg['active_queues'] ?? 0),
                'draft_queues' => (int) ($queueAgg['draft_queues'] ?? 0),
                'paused_queues' => (int) ($queueAgg['paused_queues'] ?? 0),
                'completed_queues' => (int) ($queueAgg['completed_queues'] ?? 0),
                'failed_queues' => (int) ($queueAgg['failed_queues'] ?? 0),
                'canceled_queues' => (int) ($queueAgg['canceled_queues'] ?? 0),
                'total_processing_seconds' => (int) ($queueAgg['total_processing_seconds'] ?? 0),
                'total_resamples' => $resamplesCount,
                'total_models' => (int) ($modelAgg['total_models'] ?? 0),
                'succeeded_models' => (int) ($modelAgg['succeeded_models'] ?? 0),
                'failed_models' => (int) ($modelAgg['failed_models'] ?? 0),
            ],
            'storage' => [
                'total_files' => (int) ($fileAgg['total_files'] ?? 0),
                'uploaded_files' => (int) ($fileAgg['uploaded_files'] ?? 0),
                'artifact_files' => (int) ($fileAgg['artifact_files'] ?? 0),
                'total_bytes' => (int) ($fileAgg['total_bytes'] ?? 0),
                'uploaded_bytes' => (int) ($fileAgg['uploaded_bytes'] ?? 0),
                'artifact_bytes' => (int) ($fileAgg['artifact_bytes'] ?? 0),
                'disk_free_bytes' => $diskFree !== false ? (int) $diskFree : null,
                'disk_total_bytes' => $diskTotal !== false ? (int) $diskTotal : null,
                'status' => $storageHealth['status'],
                'circuit_breaker_open' => $storageHealth['circuit_breaker_open'],
                'min_free_bytes' => $storageHealth['min_free_bytes'],
                'min_free_mb' => $storageHealth['min_free_mb'],
                'warn_mb' => $storageHealth['warn_mb'],
                'critical_mb' => $storageHealth['critical_mb'],
                'mounts' => $storageHealth['mounts'],
                'caches' => $storageHealth['caches'] ?? [],
                'health' => $storageHealth,
                'per_user' => $perUserStorage,
            ],
            'catalog' => [
                'total_packages' => (int) ($pkgAgg['total_packages'] ?? 0),
                'installed_packages' => (int) ($pkgAgg['installed_packages'] ?? 0),
                'classification_packages' => (int) ($pkgAgg['cls_packages'] ?? 0),
                'regression_packages' => (int) ($pkgAgg['reg_packages'] ?? 0),
                'survival_packages' => (int) ($pkgAgg['surv_packages'] ?? 0),
                'public_datasets' => $publicDatasetsTotal,
            ],
            'registration' => $this->getRegistrationSettings(),
            'workers' => $workers,
            'recent_queues' => $recentQueues,
            'recent_audit' => $recentAudit,
        ];
    }

    /**
     * Concurrent non-blocking TCP health check across all configured R Plumber PM2 workers,
     * bounded at 350 ms total wall time.
     */
    public function probeWorkerPool(): array
    {
        return Helpers::probeWorkerTargets(Helpers::resolveWorkerPoolTargets($this->Config), 0.35);
    }

    public function resolveFrontendPath(): ?string
    {
        $candidates = [
            realpath($this->backendRoot . '/../pandora-frontend'),
            realpath($this->backendRoot . '/../pandora'),
        ];
        foreach ($candidates as $cand) {
            if ($cand !== false && is_dir($cand)) {
                return $cand;
            }
        }
        return null;
    }

    public function getSystemHealth(): array
    {
        $dbStart = microtime(true);
        $mysqlVer = (string) $this->database->pdo->query("SELECT VERSION()")->fetchColumn();
        $dbLatencyMs = round((microtime(true) - $dbStart) * 1000, 2);

        /** @var System $System */
        $loadInfo = [
            'cpu_load_1m' => null,
            'cpu_load_5m' => null,
            'cpu_load_15m' => null,
        ];
        if (function_exists('sys_getloadavg')) {
            $avg = sys_getloadavg();
            if (is_array($avg)) {
                $loadInfo['cpu_load_1m'] = round((float) ($avg[0] ?? 0), 2);
                $loadInfo['cpu_load_5m'] = round((float) ($avg[1] ?? 0), 2);
                $loadInfo['cpu_load_15m'] = round((float) ($avg[2] ?? 0), 2);
            }
        }

        $memTotalBytes = null;
        $memAvailBytes = null;
        if (is_readable('/proc/meminfo')) {
            $memInfo = @file_get_contents('/proc/meminfo');
            if (is_string($memInfo)) {
                if (preg_match('/MemTotal:\s+(\d+)\s+kB/i', $memInfo, $m1)) {
                    $memTotalBytes = (int) $m1[1] * 1024;
                }
                if (preg_match('/MemAvailable:\s+(\d+)\s+kB/i', $memInfo, $m2)) {
                    $memAvailBytes = (int) $m2[1] * 1024;
                }
            }
        }

        $dataPath = (string) ($this->Config->get('default.storage.local.data_path') ?: $this->backendRoot);
        if (!is_dir($dataPath)) {
            $dataPath = $this->backendRoot;
        }
        $diskFree = @disk_free_space($dataPath);
        $diskTotal = @disk_total_space($dataPath);

        $cronLogPath = '/var/log/pandora-cron.log';
        $locksDir = Helpers::resolveRuntimePath($this->Config, 'locks');
        $stopFlags = glob($locksDir . '/stop_cron_analysis_*') ?: [];
        $stopQueueIds = [];
        foreach ($stopFlags as $sf) {
            if (preg_match('/stop_cron_analysis_(\d+)$/', $sf, $m)) {
                $stopQueueIds[] = (int) $m[1];
            }
        }

        $gitRepos = [];
        $fePath = $this->resolveFrontendPath();
        foreach (['Backend' => $this->backendRoot, 'Frontend' => $fePath] as $name => $repoPath) {
            if (!$repoPath || !is_dir($repoPath . '/.git')) {
                $gitRepos[$name] = ['available' => false, 'path' => $repoPath];
                continue;
            }
            $esc = escapeshellarg($repoPath);
            $branch = trim((string) @shell_exec("git -c safe.directory='*' -C $esc rev-parse --abbrev-ref HEAD 2>/dev/null"));
            $commit = trim((string) @shell_exec("git -c safe.directory='*' -C $esc rev-parse --short HEAD 2>/dev/null"));
            $dirtyRaw = trim((string) @shell_exec("git -c safe.directory='*' -C $esc status --porcelain 2>/dev/null"));
            $dirtyLines = $dirtyRaw === '' ? 0 : count(explode("\n", $dirtyRaw));
            $gitRepos[$name] = [
                'available' => $branch !== '' || $commit !== '',
                'branch' => $branch ?: 'HEAD',
                'commit' => $commit ?: 'unknown',
                'is_dirty' => $dirtyLines > 0,
                'modified_files' => $dirtyLines,
            ];
        }

        return [
            'host' => [
                'php_version' => PHP_VERSION,
                'mysql_version' => $mysqlVer,
                'mysql_latency_ms' => $dbLatencyMs,
                'timezone' => @date_default_timezone_get() ?: 'UTC',
                'server_time' => date('Y-m-d H:i:s'),
                'load' => $loadInfo,
                'mem_total_bytes' => $memTotalBytes,
                'mem_available_bytes' => $memAvailBytes,
                'disk_free_bytes' => $diskFree !== false ? (int) $diskFree : null,
                'disk_total_bytes' => $diskTotal !== false ? (int) $diskTotal : null,
                'storage_local_enabled' => $this->isLocalStorageMode(),
            ],
            'storage' => StorageHealthService::evaluate($this->Config, true),
            'workers' => $this->probeWorkerPool(),
            'cron' => [
                'log_exists' => is_file($cronLogPath),
                'log_size_bytes' => is_file($cronLogPath) ? (int) @filesize($cronLogPath) : 0,
                'log_updated_at' => is_file($cronLogPath) ? date('Y-m-d H:i:s', (int) @filemtime($cronLogPath)) : null,
                'active_stop_flags' => $stopQueueIds,
            ],
            'git' => $gitRepos,
        ];
    }

    // =========================================================================
    // USER, ROLE & SESSION GOVERNANCE
    // =========================================================================

    public function listUsers(array $params = [], string $callerSessionId = ''): array
    {
        $page = max(1, (int) ($params['page'] ?? 1));
        $limit = max(1, min(100, (int) ($params['limit'] ?? 25)));
        $search = trim((string) ($params['search'] ?? ''));
        $roleFilter = isset($params['role']) && $params['role'] !== '' ? (int) $params['role'] : null;
        $statusFilter = isset($params['status']) && $params['status'] !== '' ? trim((string) $params['status']) : '';

        $where = ['1 = 1'];
        $binds = [];
        if ($search !== '') {
            $where[] = "(u.username LIKE :q ESCAPE '\\\\' OR ud.email LIKE :q ESCAPE '\\\\' OR ud.first_name LIKE :q ESCAPE '\\\\' OR ud.last_name LIKE :q ESCAPE '\\\\')";
            $binds[':q'] = '%' . self::escapeLike($search) . '%';
        }
        if ($roleFilter !== null && in_array($roleFilter, [1, 2, 3, 4], true)) {
            $where[] = 'COALESCE(ud.account_type, 2) = :role';
            $binds[':role'] = $roleFilter;
        }
        if ($statusFilter === 'suspended') {
            $where[] = 'COALESCE(u.email_status, 0) < 0';
        } elseif ($statusFilter === 'active') {
            $where[] = 'COALESCE(u.email_status, 0) >= 0';
        } elseif ($statusFilter === 'unverified') {
            $where[] = 'COALESCE(u.email_status, 0) = 0';
        }

        $whereSql = implode(' AND ', $where);
        $cntStmt = $this->database->pdo->prepare("
            SELECT COUNT(*)
            FROM users u
            LEFT JOIN users_details ud ON u.id = ud.uid
            WHERE $whereSql
        ");
        $cntStmt->execute($binds);
        $total = (int) $cntStmt->fetchColumn();

        $offset = ($page - 1) * $limit;
        $sql = "
            SELECT
                u.id AS uid,
                u.username,
                COALESCE(u.email_status, 0) AS email_status,
                u.created,
                u.updated,
                ud.first_name,
                ud.last_name,
                ud.email,
                ud.phone,
                COALESCE(ud.account_type, 2) AS account_type,
                ud.registration_key,
                (ud.llm_api_key IS NOT NULL AND ud.llm_api_key != '') AS has_llm_key,
                (SELECT COUNT(*) FROM users_sessions us WHERE us.uid = u.id AND us.expires_at IS NOT NULL AND us.expires_at > NOW()) AS sessions_count,
                (SELECT COUNT(*) FROM users_files uf WHERE uf.uid = u.id AND COALESCE(uf.item_type, 1) IN (1, 2)) AS files_count,
                (SELECT COALESCE(SUM(uf2.size), 0) FROM users_files uf2 WHERE uf2.uid = u.id AND COALESCE(uf2.item_type, 1) IN (1, 2)) AS storage_bytes,
                (SELECT COUNT(*) FROM dataset_queue dq WHERE dq.uid = u.id) AS queues_count,
                (SELECT COUNT(*) FROM dataset_queue dq2 WHERE dq2.uid = u.id AND dq2.status IN (1, 3, 4, 8)) AS active_queues_count,
                (SELECT COUNT(m.id) FROM models m INNER JOIN dataset_resamples dr ON m.drid = dr.id INNER JOIN dataset_queue dq3 ON dr.dqid = dq3.id WHERE dq3.uid = u.id) AS models_count
            FROM users u
            LEFT JOIN users_details ud ON u.id = ud.uid
            WHERE $whereSql
            ORDER BY u.id ASC
            LIMIT $offset, $limit
        ";
        $stmt = $this->database->pdo->prepare($sql);
        $stmt->execute($binds);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC) ?: [];

        $usersLogBase = dirname($this->auditFilePath) . '/users';
        foreach ($rows as &$r) {
            $uid = (int) $r['uid'];
            $rk = (string) ($r['registration_key'] ?? '');
            unset($r['registration_key']);

            $r['uid'] = $uid;
            $r['email_status'] = (int) $r['email_status'];
            $r['account_type'] = (int) $r['account_type'];
            $r['role_label'] = self::roleLabel($r['account_type']);
            $r['is_suspended'] = $r['email_status'] < 0;
            $r['has_llm_key'] = !empty($r['has_llm_key']);
            $isHashedKey = (strpos($rk, 'sha256:') === 0 && strlen($rk) === 71);
            $r['has_unique_recovery_key'] = $isHashedKey || !$this->isForbiddenPasswordResetKey($rk);
            $r['recovery_key_hint'] = $isHashedKey ? 'configured (hashed)' : ($rk !== '' ? 'legacy' : 'none');
            $r['sessions_count'] = (int) $r['sessions_count'];
            $r['files_count'] = (int) $r['files_count'];
            $r['storage_bytes'] = (int) $r['storage_bytes'];
            $r['queues_count'] = (int) $r['queues_count'];
            $r['active_queues_count'] = (int) $r['active_queues_count'];
            $r['models_count'] = (int) $r['models_count'];

            $lastMtime = 0;
            $uLogDir = $usersLogBase . '/uid_' . $uid;
            if (is_dir($uLogDir)) {
                foreach (glob($uLogDir . '/*.jsonl') ?: [] as $lf) {
                    $mt = (int) @filemtime($lf);
                    if ($mt > $lastMtime) {
                        $lastMtime = $mt;
                    }
                }
            }
            $r['last_activity_at'] = $lastMtime > 0 ? date('Y-m-d H:i:s', $lastMtime) : null;
        }
        unset($r);

        return [
            'items' => $rows,
            'total' => $total,
            'page' => $page,
            'limit' => $limit,
        ];
    }

    public function getUserDossier(int $targetUid, string $callerSessionId = ''): array
    {
        if ($targetUid <= 0) {
            throw new \InvalidArgumentException('Invalid user ID.');
        }
        $list = $this->listUsers(['page' => 1, 'limit' => 1000], $callerSessionId);
        $userItem = null;
        foreach ($list['items'] as $item) {
            if ((int) $item['uid'] === $targetUid) {
                $userItem = $item;
                break;
            }
        }
        if ($userItem === null) {
            throw new \RuntimeException('User not found.');
        }

        $sessStmt = $this->database->pdo->prepare("
            SELECT id, uid, remote_ip, created, session
            FROM users_sessions
            WHERE uid = :uid
            ORDER BY id DESC
        ");
        $sessStmt->execute([':uid' => $targetUid]);
        $rawSessions = $sessStmt->fetchAll(PDO::FETCH_ASSOC) ?: [];
        $sessions = [];
        $hashedCallerSess = ($callerSessionId !== '') ? Helpers::hashOpaqueToken($callerSessionId) : '';
        foreach ($rawSessions as $s) {
            $rawTok = (string) ($s['session'] ?? '');
            $dispTok = strpos($rawTok, 'sha256:') === 0 ? substr($rawTok, 7) : $rawTok;
            $sessions[] = [
                'id' => (int) $s['id'],
                'uid' => (int) $s['uid'],
                'remote_ip' => (string) ($s['remote_ip'] ?? ''),
                'created' => $s['created'],
                'token_preview' => 'sha256:' . substr($dispTok, 0, 8) . '...' . substr($dispTok, -4),
                'is_current_session' => ($hashedCallerSess !== '' && hash_equals($rawTok, $hashedCallerSess)),
            ];
        }

        $queues = $this->listQueues(['uid' => $targetUid, 'page' => 1, 'limit' => 12])['items'];
        $files = $this->listFiles(['uid' => $targetUid, 'page' => 1, 'limit' => 12])['items'];
        $logsTabs = $this->UserActivityLogger->readUserTabs($targetUid, [], null, 25, 60);
        $recentLogs = $logsTabs['logs']['all'] ?? [];

        return [
            'user' => $userItem,
            'sessions' => $sessions,
            'recent_queues' => $queues,
            'recent_files' => $files,
            'recent_activity' => array_reverse($recentLogs),
        ];
    }

    public function createUser(int $actorUid, array $payload, string $ip = ''): array
    {
        $username = isset($payload['username']) ? trim((string) $payload['username']) : '';
        $email = isset($payload['email']) ? trim((string) $payload['email']) : '';
        $password = isset($payload['password']) ? (string) $payload['password'] : '';
        $firstName = isset($payload['first_name']) ? trim((string) $payload['first_name']) : '';
        $lastName = isset($payload['last_name']) ? trim((string) $payload['last_name']) : '';
        $phone = isset($payload['phone']) ? trim((string) $payload['phone']) : '';
        $role = isset($payload['account_type']) ? (int) $payload['account_type'] : 2;
        if (!in_array($role, [1, 2, 3, 4], true)) {
            $role = 2;
        }
        $emailStatus = isset($payload['email_status']) ? (int) $payload['email_status'] : 1;
        if (!in_array($emailStatus, [-1, 0, 1], true)) {
            $emailStatus = 1;
        }

        if (!preg_match('/^[A-Za-z0-9_.-]{3,64}$/', $username)) {
            throw new \InvalidArgumentException('Username must be 3-64 characters (letters, numbers, _, ., -).');
        }
        if (!filter_var($email, FILTER_VALIDATE_EMAIL)) {
            throw new \InvalidArgumentException('A valid email address is required.');
        }
        $passwordCharLen = function_exists('mb_strlen') ? mb_strlen($password, 'UTF-8') : strlen($password);
        if ($passwordCharLen < \PANDORA\Users\Users::PASSWORD_MIN_LENGTH || strlen($password) > \PANDORA\Users\Users::PASSWORD_MAX_LENGTH) {
            throw new \InvalidArgumentException('Password must be between 8 and 128 characters.');
        }
        if ($firstName === '' || $lastName === '') {
            throw new \InvalidArgumentException('First name and last name are required.');
        }

        if ($this->database->has('users', ['username' => $username])) {
            throw new \InvalidArgumentException('Username is already taken.');
        }
        if ($this->database->has('users_details', ['email' => $email])) {
            throw new \InvalidArgumentException('Email address is already registered.');
        }

        AuthSecurityService::ensureSchema($this->database->pdo);
        $salt = bin2hex(random_bytes(8));
        $hashPassword = \PANDORA\Users\Users::hashPassword($password);
        $validationHash = bin2hex(random_bytes(16));
        $recoveryKey = self::generatePersonalRecoveryKey();

        $this->database->insert('users', [
            'username' => $username,
            'password' => $hashPassword,
            'salt' => $salt,
            'validation_hash' => $validationHash,
            'email_status' => $emailStatus,
            'created' => Medoo::raw('NOW()'),
            'updated' => Medoo::raw('NOW()'),
        ]);
        $newUid = (int) $this->database->id();
        if ($newUid <= 0) {
            throw new \RuntimeException('Failed to create user record.');
        }

        $this->database->insert('users_details', [
            'uid' => $newUid,
            'first_name' => $firstName,
            'last_name' => $lastName,
            'email' => $email,
            'phone' => $phone,
            'account_type' => $role,
            'registration_key' => Helpers::hashOpaqueToken($recoveryKey),
            'created' => Medoo::raw('NOW()'),
            'updated' => Medoo::raw('NOW()'),
        ]);

        $this->recordAudit(
            $actorUid,
            'user.created',
            'User #' . $newUid . ' (' . $username . ')',
            sprintf('Created user "%s" (%s) with role %s', $username, $email, self::roleLabel($role)),
            ['target_uid' => $newUid, 'username' => $username, 'role' => $role, 'email_status' => $emailStatus],
            $ip
        );

        return [
            'uid' => $newUid,
            'username' => $username,
            'email' => $email,
            'account_type' => $role,
            'recovery_key' => $recoveryKey,
        ];
    }

    public function updateUser(
        int $actorUid,
        int $targetUid,
        array $payload,
        string $callerSessionId = '',
        string $ip = ''
    ): array {
        if ($targetUid <= 0) {
            throw new \InvalidArgumentException('Invalid target user ID.');
        }
        $targetUser = $this->database->get('users', ['id [Int]', 'username', 'email_status [Int]'], ['id' => $targetUid]);
        $targetDet = $this->database->get('users_details', '*', ['uid' => $targetUid]);
        if (!is_array($targetUser) || !is_array($targetDet)) {
            throw new \RuntimeException('Target user not found.');
        }

        $currentRole = (int) ($targetDet['account_type'] ?? 2);
        $currentStatus = (int) ($targetUser['email_status'] ?? 0);

        $nextRole = array_key_exists('account_type', $payload) ? (int) $payload['account_type'] : $currentRole;
        if (!in_array($nextRole, [1, 2, 3, 4], true)) {
            throw new \InvalidArgumentException('Invalid account role.');
        }
        $nextStatus = array_key_exists('email_status', $payload) ? (int) $payload['email_status'] : $currentStatus;
        if (!in_array($nextStatus, [-1, 0, 1], true)) {
            throw new \InvalidArgumentException('Invalid account status.');
        }

        // Prevent self-demotion or self-suspension
        if ($targetUid === $actorUid) {
            if ($nextRole !== 1) {
                throw new \DomainException('You cannot demote your own Global Administrator account.');
            }
            if ($nextStatus < 0) {
                throw new \DomainException('You cannot suspend your own currently signed-in account.');
            }
        }

        // Prevent removing or suspending the last remaining Global Administrator
        if ($currentRole === 1 && ($nextRole !== 1 || $nextStatus < 0)) {
            if ($this->countActiveGlobalAdmins($targetUid) < 1) {
                throw new \DomainException('Cannot demote or suspend the last active Global Administrator.');
            }
        }

        $detUpdates = ['updated' => Medoo::raw('NOW()')];
        $changes = [];

        if (isset($payload['first_name']) && trim((string) $payload['first_name']) !== '') {
            $detUpdates['first_name'] = trim((string) $payload['first_name']);
        }
        if (isset($payload['last_name']) && trim((string) $payload['last_name']) !== '') {
            $detUpdates['last_name'] = trim((string) $payload['last_name']);
        }
        if (array_key_exists('phone', $payload)) {
            $detUpdates['phone'] = trim((string) $payload['phone']);
        }
        if (isset($payload['email']) && trim((string) $payload['email']) !== '') {
            $nextEmail = trim((string) $payload['email']);
            if (!filter_var($nextEmail, FILTER_VALIDATE_EMAIL)) {
                throw new \InvalidArgumentException('Invalid email address format.');
            }
            $dup = $this->database->get('users_details', ['uid [Int]'], [
                'AND' => ['email' => $nextEmail, 'uid[!]' => $targetUid],
            ]);
            if (is_array($dup)) {
                throw new \InvalidArgumentException('Email address is already used by another account.');
            }
            $detUpdates['email'] = $nextEmail;
        }

        if ($nextRole !== $currentRole) {
            $detUpdates['account_type'] = $nextRole;
            $changes[] = sprintf('role %s -> %s', self::roleLabel($currentRole), self::roleLabel($nextRole));
            unset($this->adminCache[$targetUid]);
        }

        $rotatedKey = null;
        if (!empty($payload['rotate_recovery_key'])) {
            $rotatedKey = self::generatePersonalRecoveryKey();
            $detUpdates['registration_key'] = Helpers::hashOpaqueToken($rotatedKey);
            $changes[] = 'rotated personal recovery key';
        }

        $this->database->update('users_details', $detUpdates, ['uid' => $targetUid]);

        if ($nextStatus !== $currentStatus) {
            $userStatusUpdate = [
                'email_status' => $nextStatus,
                'updated' => Medoo::raw('NOW()'),
            ];
            if ($nextStatus < 0) {
                // Clear pending email verification token so suspended user cannot self-reactivate (SEC-16)
                $userStatusUpdate['validation_hash'] = null;
                $userStatusUpdate['validation_hash_expires_at'] = null;
            }
            $this->database->update('users', $userStatusUpdate, ['id' => $targetUid]);
            $statusNames = [-1 => 'Suspended', 0 => 'Unverified', 1 => 'Active'];
            $changes[] = sprintf('status %s -> %s', $statusNames[$currentStatus] ?? (string) $currentStatus, $statusNames[$nextStatus] ?? (string) $nextStatus);
            unset($this->adminCache[$targetUid]);

            // Immediately revoke active sessions AND personal API keys when suspending an account (SEC-14)
            if ($nextStatus < 0) {
                $this->database->delete('users_sessions', ['uid' => $targetUid]);
                try {
                    $this->database->delete('users_api_keys', ['uid' => $targetUid]);
                } catch (\Throwable $ignored) {
                }
                $changes[] = 'revoked active sessions and API keys';
            }
        }

        $changeText = !empty($changes) ? (' (' . implode(', ', $changes) . ')') : '';
        $this->recordAudit(
            $actorUid,
            'user.updated',
            'User #' . $targetUid . ' (' . $targetUser['username'] . ')',
            'Updated user "' . $targetUser['username'] . '"' . $changeText,
            ['target_uid' => $targetUid, 'account_type' => $nextRole, 'email_status' => $nextStatus],
            $ip
        );

        return [
            'uid' => $targetUid,
            'account_type' => $nextRole,
            'email_status' => $nextStatus,
            'rotated_recovery_key' => $rotatedKey,
        ];
    }

    public function adminResetPassword(
        int $actorUid,
        int $targetUid,
        ?string $newPassword,
        bool $revokeSessions,
        string $callerSessionId = '',
        string $ip = ''
    ): array {
        if ($targetUid <= 0) {
            throw new \InvalidArgumentException('Invalid target user ID.');
        }
        $targetUser = $this->database->get('users', ['id [Int]', 'username'], ['id' => $targetUid]);
        $targetDet = $this->database->get('users_details', ['registration_key'], ['uid' => $targetUid]);
        if (!is_array($targetUser)) {
            throw new \RuntimeException('Target user not found.');
        }

        $generatedTemporary = false;
        $plainToApply = $newPassword !== null ? trim($newPassword) : '';
        if ($plainToApply === '') {
            $generatedTemporary = true;
            $plainToApply = 'Pdr!' . bin2hex(random_bytes(16));
        } elseif (
            (function_exists('mb_strlen') ? mb_strlen($plainToApply, 'UTF-8') : strlen($plainToApply)) < \PANDORA\Users\Users::PASSWORD_MIN_LENGTH ||
            strlen($plainToApply) > \PANDORA\Users\Users::PASSWORD_MAX_LENGTH
        ) {
            throw new \InvalidArgumentException('Password must be between 8 and 128 characters.');
        }

        AuthSecurityService::ensureSchema($this->database->pdo);
        $salt = bin2hex(random_bytes(8));
        $hashPassword = \PANDORA\Users\Users::hashPassword($plainToApply);
        $this->database->update('users', [
            'password' => $hashPassword,
            'salt' => $salt,
            'updated' => Medoo::raw('NOW()'),
        ], ['id' => $targetUid]);

        // Always rotate recovery key on admin password reset (stored hashed at rest, SEC-14, SEC-18)
        $upgradedRecoveryKey = self::generatePersonalRecoveryKey();
        $this->database->update('users_details', [
            'registration_key' => Helpers::hashOpaqueToken($upgradedRecoveryKey),
            'updated' => Medoo::raw('NOW()'),
        ], ['uid' => $targetUid]);

        $hashedCallerSess = ($callerSessionId !== '') ? Helpers::hashOpaqueToken($callerSessionId) : '';
        $revokedCount = 0;
        if ($revokeSessions) {
            if ($hashedCallerSess !== '') {
                $stmt = $this->database->pdo->prepare("DELETE FROM users_sessions WHERE uid = :uid AND session != :sess");
                $stmt->execute([':uid' => $targetUid, ':sess' => $hashedCallerSess]);
                $revokedCount = $stmt->rowCount();
            } else {
                $del = $this->database->delete('users_sessions', ['uid' => $targetUid]);
                $revokedCount = $del ? $del->rowCount() : 0;
            }
            try {
                $this->database->delete('users_api_keys', ['uid' => $targetUid]);
            } catch (\Throwable $ignored) {
            }
        }

        $this->recordAudit(
            $actorUid,
            'user.password_reset',
            'User #' . $targetUid . ' (' . $targetUser['username'] . ')',
            sprintf('Reset password for user "%s" (revoked %d session%s)', $targetUser['username'], $revokedCount, $revokedCount === 1 ? '' : 's'),
            ['target_uid' => $targetUid, 'generated_temporary' => $generatedTemporary, 'revoked_sessions' => $revokedCount],
            $ip
        );

        return [
            'uid' => $targetUid,
            'username' => $targetUser['username'],
            'temporary_password' => $generatedTemporary ? $plainToApply : null,
            'upgraded_recovery_key' => $upgradedRecoveryKey,
            'revoked_sessions' => $revokedCount,
        ];
    }

    public function revokeSessions(
        int $actorUid,
        ?int $sessionRowId,
        ?int $targetUid,
        string $callerSessionId = '',
        string $ip = ''
    ): array {
        $revoked = 0;
        $hashedCallerSess = ($callerSessionId !== '') ? Helpers::hashOpaqueToken($callerSessionId) : '';
        if ($sessionRowId !== null && $sessionRowId > 0) {
            $row = $this->database->get('users_sessions', ['id [Int]', 'uid [Int]', 'session'], ['id' => $sessionRowId]);
            if (!is_array($row)) {
                throw new \RuntimeException('Session not found.');
            }
            if ($hashedCallerSess !== '' && hash_equals((string) $row['session'], $hashedCallerSess)) {
                throw new \DomainException('Cannot revoke your own active administrator session from Admin Center. Use Sign Out instead.');
            }
            $del = $this->database->delete('users_sessions', ['id' => $sessionRowId]);
            $revoked = $del ? $del->rowCount() : 0;
            $this->recordAudit(
                $actorUid,
                'session.revoked',
                'Session #' . $sessionRowId,
                sprintf('Revoked session #%d for User #%d', $sessionRowId, (int) $row['uid']),
                ['session_id' => $sessionRowId, 'target_uid' => (int) $row['uid']],
                $ip
            );
        } elseif ($targetUid !== null && $targetUid > 0) {
            if ($hashedCallerSess !== '') {
                $stmt = $this->database->pdo->prepare("DELETE FROM users_sessions WHERE uid = :uid AND session != :sess");
                $stmt->execute([':uid' => $targetUid, ':sess' => $hashedCallerSess]);
                $revoked = $stmt->rowCount();
            } else {
                $del = $this->database->delete('users_sessions', ['uid' => $targetUid]);
                $revoked = $del ? $del->rowCount() : 0;
            }
            $this->recordAudit(
                $actorUid,
                'session.revoked_all',
                'User #' . $targetUid,
                sprintf('Revoked %d active session%s for User #%d', $revoked, $revoked === 1 ? '' : 's', $targetUid),
                ['target_uid' => $targetUid, 'revoked_count' => $revoked],
                $ip
            );
        } else {
            throw new \InvalidArgumentException('Provide session_id or uid to revoke sessions.');
        }

        return ['revoked_count' => $revoked];
    }

    /**
     * Cascading deletion of a user and all owned queues, models, files, sessions, and logs.
     */
    public function deleteUser(int $actorUid, int $targetUid, string $ip = ''): array
    {
        if ($targetUid <= 0) {
            throw new \InvalidArgumentException('Invalid user ID.');
        }
        if ($targetUid === $actorUid) {
            throw new \DomainException('You cannot delete your own currently signed-in administrator account.');
        }

        $targetUser = $this->database->get('users', ['id [Int]', 'username'], ['id' => $targetUid]);
        $targetDet = $this->database->get('users_details', ['account_type [Int]'], ['uid' => $targetUid]);
        if (!is_array($targetUser)) {
            throw new \RuntimeException('User not found.');
        }
        if (is_array($targetDet) && (int) ($targetDet['account_type'] ?? 2) === 1) {
            if ($this->countActiveGlobalAdmins($targetUid) < 1) {
                throw new \DomainException('Cannot delete the last active Global Administrator.');
            }
        }

        // 1. Delete all queues (and cascading resamples/models/artifacts) owned by targetUid
        $qIds = $this->database->select('dataset_queue', 'id', ['uid' => $targetUid]) ?: [];
        $deletedQueues = 0;
        foreach ($qIds as $qid) {
            $this->cascadeDeleteQueue((int) $qid);
            $deletedQueues++;
        }

        // 2. Delete all remaining users_files owned by targetUid
        $fIds = $this->database->select('users_files', 'id', ['uid' => $targetUid]) ?: [];
        $deletedFiles = count($fIds);
        if ($deletedFiles > 0) {
            $this->FileSystem->deleteFilesByIDs($fIds);
            // Ensure directory records (item_type = 3) are also removed
            $this->database->delete('users_files', ['uid' => $targetUid]);
        }

        // 3. Delete sessions, personal API keys, org memberships, apps, details, user row
        $this->database->delete('users_sessions', ['uid' => $targetUid]);
        try {
            $stmtKeys = $this->database->pdo->prepare('DELETE FROM users_api_keys WHERE uid = :uid');
            $stmtKeys->execute([':uid' => $targetUid]);
        } catch (\Throwable $e) {
            // Table may not exist yet on an instance where no API keys have ever been accessed.
        }
        $this->database->delete('users_organization', ['uid' => $targetUid]);
        $this->database->delete('users_apps', ['uid' => $targetUid]);
        $this->database->delete('users_details', ['uid' => $targetUid]);
        $this->database->delete('users', ['id' => $targetUid]);
        unset($this->adminCache[$targetUid]);

        // 4. Clean per-user JSONL activity logs directory
        $uLogDir = dirname($this->auditFilePath) . '/users/uid_' . $targetUid;
        if (is_dir($uLogDir)) {
            foreach (glob($uLogDir . '/*') ?: [] as $f) {
                if (is_file($f)) {
                    @unlink($f);
                }
            }
            @rmdir($uLogDir);
        }

        $this->recordAudit(
            $actorUid,
            'user.deleted',
            'User #' . $targetUid . ' (' . $targetUser['username'] . ')',
            sprintf('Deleted user "%s" (#%d), %d queue(s), and %d file(s)', $targetUser['username'], $targetUid, $deletedQueues, $deletedFiles),
            ['deleted_uid' => $targetUid, 'deleted_queues' => $deletedQueues, 'deleted_files' => $deletedFiles],
            $ip
        );

        return [
            'deleted_uid' => $targetUid,
            'deleted_queues' => $deletedQueues,
            'deleted_files' => $deletedFiles,
        ];
    }

    // =========================================================================
    // GLOBAL SIMON QUEUES & SCIENTIFIC TASK INSPECTION
    // =========================================================================

    public function listQueues(array $params = []): array
    {
        $page = max(1, (int) ($params['page'] ?? 1));
        $limit = max(1, min(100, (int) ($params['limit'] ?? 25)));
        $search = trim((string) ($params['search'] ?? ''));
        $uidFilter = isset($params['uid']) && $params['uid'] !== '' ? (int) $params['uid'] : null;
        $statusFilter = isset($params['status']) && $params['status'] !== '' ? (int) $params['status'] : null;
        $modeFilter = isset($params['outcome_mode']) ? strtolower(trim((string) $params['outcome_mode'])) : '';

        $where = ['1 = 1'];
        $binds = [];
        if ($search !== '') {
            $likeVal = '%' . self::escapeLike($search) . '%';
            if (ctype_digit($search)) {
                $where[] = "(dq.id = :qid_exact OR dq.name LIKE :q ESCAPE '\\\\' OR u.username LIKE :q ESCAPE '\\\\')";
                $binds[':qid_exact'] = (int) $search;
                $binds[':q'] = $likeVal;
            } else {
                $where[] = "(dq.name LIKE :q ESCAPE '\\\\' OR u.username LIKE :q ESCAPE '\\\\' OR uf.display_filename LIKE :q ESCAPE '\\\\')";
                $binds[':q'] = $likeVal;
            }
        }
        if ($uidFilter !== null && $uidFilter > 0) {
            $where[] = 'dq.uid = :uid';
            $binds[':uid'] = $uidFilter;
        }
        if ($statusFilter !== null && $statusFilter >= 0) {
            $where[] = 'dq.status = :st';
            $binds[':st'] = $statusFilter;
        }
        if (in_array($modeFilter, ['classification', 'regression', 'survival'], true)) {
            if ($modeFilter === 'classification') {
                $where[] = "(dq.selectedOptions LIKE '%\"outcomeMode\":\"classification\"%' OR dq.selectedOptions NOT LIKE '%\"outcomeMode\":%')";
            } else {
                $where[] = 'dq.selectedOptions LIKE :om';
                $binds[':om'] = '%"outcomeMode":"' . $modeFilter . '"%';
            }
        }

        $whereSql = implode(' AND ', $where);
        $cntStmt = $this->database->pdo->prepare("
            SELECT COUNT(*)
            FROM dataset_queue dq
            LEFT JOIN users u ON dq.uid = u.id
            LEFT JOIN users_files uf ON dq.ufid = uf.id
            WHERE $whereSql
        ");
        $cntStmt->execute($binds);
        $total = (int) $cntStmt->fetchColumn();

        $offset = ($page - 1) * $limit;
        $sql = "
            SELECT
                dq.id AS queueID,
                dq.uid,
                dq.ufid,
                dq.name AS queueName,
                dq.status,
                dq.processing_time AS processingTime,
                dq.extraction,
                dq.backwardSelection,
                dq.impute,
                dq.sparsity,
                dq.packages,
                dq.selectedOptions,
                dq.created,
                dq.updated,
                COALESCE(u.username, CONCAT('user_', dq.uid)) AS username,
                ud.email AS userEmail,
                uf.display_filename AS datasetFilename,
                COUNT(DISTINCT CASE WHEN dr.status != 1 AND COALESCE(dr.data_source, 1) != 2 THEN dr.id END) AS resamplesTotal,
                COUNT(m.id) AS modelsTotal,
                SUM(CASE WHEN m.status = 1 THEN 1 ELSE 0 END) AS modelsSuccess,
                SUM(CASE WHEN m.status = 0 AND m.id IS NOT NULL THEN 1 ELSE 0 END) AS modelsFailed
            FROM dataset_queue dq
            LEFT JOIN users u ON dq.uid = u.id
            LEFT JOIN users_details ud ON dq.uid = ud.uid
            LEFT JOIN users_files uf ON dq.ufid = uf.id
            LEFT JOIN dataset_resamples dr ON dq.id = dr.dqid
            LEFT JOIN models m ON dr.id = m.drid
            WHERE $whereSql
            GROUP BY dq.id
            ORDER BY dq.id DESC
            LIMIT $offset, $limit
        ";
        $stmt = $this->database->pdo->prepare($sql);
        $stmt->execute($binds);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC) ?: [];

        foreach ($rows as &$r) {
            $qid = (int) $r['queueID'];
            $opts = json_decode((string) ($r['selectedOptions'] ?? ''), true);
            if (!is_array($opts)) {
                $opts = [];
            }
            $pkgs = json_decode((string) ($r['packages'] ?? ''), true);
            if (!is_array($pkgs)) {
                $pkgs = [];
            }
            unset($r['selectedOptions'], $r['packages']);

            $outcomeMode = isset($opts['outcomeMode']) ? strtolower((string) $opts['outcomeMode']) : 'classification';
            if (!in_array($outcomeMode, ['classification', 'regression', 'survival'], true)) {
                $outcomeMode = 'classification';
            }
            $outcomeLabel = '';
            if (!empty($opts['outcome'][0]) && is_array($opts['outcome'][0])) {
                $outcomeLabel = (string) ($opts['outcome'][0]['original'] ?? ($opts['outcome'][0]['remapped'] ?? ''));
            }

            $r['queueID'] = $qid;
            $r['uid'] = (int) $r['uid'];
            $r['ufid'] = (int) $r['ufid'];
            $r['status'] = (int) $r['status'];
            $r['processingTime'] = (int) $r['processingTime'];
            $r['extraction'] = (int) $r['extraction'];
            $r['backwardSelection'] = (int) $r['backwardSelection'];
            $r['impute'] = (int) $r['impute'];
            $r['sparsity'] = $r['sparsity'] !== null ? round((float) $r['sparsity'], 4) : null;
            $r['resamplesTotal'] = (int) $r['resamplesTotal'];
            $r['modelsTotal'] = (int) $r['modelsTotal'];
            $r['modelsSuccess'] = (int) $r['modelsSuccess'];
            $r['modelsFailed'] = (int) $r['modelsFailed'];
            $r['outcomeMode'] = $outcomeMode;
            $r['outcomeLabel'] = $outcomeLabel;
            $r['featuresCount'] = (!empty($opts['features']) && is_array($opts['features'])) ? count($opts['features']) : 0;
            $r['packagesCount'] = count($pkgs);
            $r['permuteLabels'] = !empty($opts['permuteLabels']);
            $r['preProcess'] = (!empty($opts['preProcess']) && is_array($opts['preProcess'])) ? array_values($opts['preProcess']) : [];
            $r['hasStopFlag'] = file_exists($this->stopFlagPath((int) $qid));
        }
        unset($r);

        return [
            'items' => $rows,
            'total' => $total,
            'page' => $page,
            'limit' => $limit,
        ];
    }

    /**
     * Deep scientific & operational inspection of any user's SIMON task.
     */
    public function inspectQueue(int $queueId): array
    {
        if ($queueId <= 0) {
            throw new \InvalidArgumentException('Invalid queue ID.');
        }
        $qStmt = $this->database->pdo->prepare("
            SELECT dq.*, u.username, ud.email AS user_email, uf.display_filename, uf.size AS dataset_bytes
            FROM dataset_queue dq
            LEFT JOIN users u ON dq.uid = u.id
            LEFT JOIN users_details ud ON dq.uid = ud.uid
            LEFT JOIN users_files uf ON dq.ufid = uf.id
            WHERE dq.id = :qid
            LIMIT 1
        ");
        $qStmt->execute([':qid' => $queueId]);
        $qRow = $qStmt->fetch(PDO::FETCH_ASSOC);
        if (!is_array($qRow)) {
            throw new \RuntimeException('Queue #' . $queueId . ' not found.');
        }

        $ownerUid = (int) $qRow['uid'];
        $opts = json_decode((string) ($qRow['selectedOptions'] ?? ''), true);
        if (!is_array($opts)) {
            $opts = [];
        }
        $rawPkgs = json_decode((string) ($qRow['packages'] ?? ''), true);
        $pkgIds = [];
        if (is_array($rawPkgs)) {
            foreach ($rawPkgs as $pe) {
                $pid = is_array($pe) ? (int) ($pe['packageID'] ?? 0) : (int) $pe;
                if ($pid > 0) {
                    $pkgIds[$pid] = $pid;
                }
            }
        }
        $configuredPackages = !empty($pkgIds) ? ($this->ModelsPackages->getPackages([0, 1], array_values($pkgIds)) ?: []) : [];

        // Resamples
        $rStmt = $this->database->pdo->prepare("
            SELECT
                dr.id AS resampleID,
                dr.data_source AS dataSource,
                dr.parent_resample_id AS parentResampleID,
                dr.problemType,
                dr.samples_total AS samplesTotal,
                dr.samples_training AS samplesTraining,
                dr.samples_testing AS samplesTesting,
                dr.features_total AS featuresTotal,
                dr.datapoints,
                dr.status,
                dr.processing_time AS processingTime,
                dr.error,
                COUNT(m.id) AS modelsTotal,
                SUM(CASE WHEN m.status = 1 THEN 1 ELSE 0 END) AS modelsSuccess
            FROM dataset_resamples dr
            LEFT JOIN models m ON dr.id = m.drid
            WHERE dr.dqid = :qid
            GROUP BY dr.id
            ORDER BY dr.data_source ASC, dr.id ASC
        ");
        $rStmt->execute([':qid' => $queueId]);
        $resamples = $rStmt->fetchAll(PDO::FETCH_ASSOC) ?: [];
        $resampleIds = [];
        foreach ($resamples as &$rs) {
            $rs['resampleID'] = (int) $rs['resampleID'];
            $rs['dataSource'] = (int) ($rs['dataSource'] ?? 1);
            $rs['isPermutedNull'] = ($rs['dataSource'] === 3);
            $rs['parentResampleID'] = $rs['parentResampleID'] !== null ? (int) $rs['parentResampleID'] : null;
            $rs['samplesTotal'] = (int) $rs['samplesTotal'];
            $rs['samplesTraining'] = (int) $rs['samplesTraining'];
            $rs['samplesTesting'] = (int) $rs['samplesTesting'];
            $rs['featuresTotal'] = (int) $rs['featuresTotal'];
            $rs['status'] = (int) $rs['status'];
            $rs['processingTime'] = (int) ($rs['processingTime'] ?? 0);
            $rs['modelsTotal'] = (int) $rs['modelsTotal'];
            $rs['modelsSuccess'] = (int) $rs['modelsSuccess'];
            $resampleIds[] = $rs['resampleID'];
        }
        unset($rs);

        // Models leaderboard & performance metrics
        $models = [];
        $topFeatures = [];
        if (!empty($resampleIds)) {
            $models = $this->Models->getDatasetResamplesModels($resampleIds, $ownerUid) ?: [];
            $modelIds = array_column($models, 'modelID');
            if (!empty($modelIds)) {
                list($perfMap, $perfVars) = $this->ModelsPerformance->getPerformaceVariables($modelIds, 'modelID', 'MAX', []);
                $models = $this->Models->assignMesurmentsToModels($models, $perfMap, $perfVars);

                // Sort real succeeded models first by primary metric
                usort($models, function ($a, $b) {
                    $aOk = !empty($a['status']) && (int) $a['status'] > 0;
                    $bOk = !empty($b['status']) && (int) $b['status'] > 0;
                    if ($aOk !== $bOk) {
                        return $aOk ? -1 : 1;
                    }
                    $aNull = ((int) ($a['dataSource'] ?? 1) === 3);
                    $bNull = ((int) ($b['dataSource'] ?? 1) === 3);
                    if ($aNull !== $bNull) {
                        return $aNull ? 1 : -1;
                    }
                    foreach (['PredictAUC', 'Accuracy', 'CIndex', 'Rsquared'] as $mKey) {
                        $av = isset($a['performance'][$mKey]) ? (float) $a['performance'][$mKey] : -INF;
                        $bv = isset($b['performance'][$mKey]) ? (float) $b['performance'][$mKey] : -INF;
                        if ($av != $bv) {
                            return $av < $bv ? 1 : -1;
                        }
                    }
                    return ((int) ($a['modelID'] ?? 0)) - ((int) ($b['modelID'] ?? 0));
                });

                // Top variable importance across real succeeded models
                $realModelIds = [];
                foreach ($models as $mRow) {
                    if ((int) ($mRow['status'] ?? 0) > 0 && (int) ($mRow['dataSource'] ?? 1) !== 3) {
                        $realModelIds[] = (int) $mRow['modelID'];
                    }
                }
                if (!empty($realModelIds)) {
                    $viData = $this->ModelsVariables->getVariableImportance(array_slice($realModelIds, 0, 10), 1, 15, true, 'score', [0]);
                    if (is_array($viData) && !empty($viData)) {
                        $topFeatures = $this->DatasetProportions->mapRenamedToOriginal('feature_name', $viData, $opts);
                    }
                }
            }
        }

        $logText = $this->UserActivityLogger->readQueueLogsForUser($ownerUid, $queueId, null);

        $outcomeMode = isset($opts['outcomeMode']) ? strtolower((string) $opts['outcomeMode']) : 'classification';
        $outcomeOrig = isset($opts['outcome'][0]['original']) ? (string) $opts['outcome'][0]['original'] : '';

        return [
            'queue' => [
                'queueID' => $queueId,
                'uid' => $ownerUid,
                'username' => (string) ($qRow['username'] ?? ('user_' . $ownerUid)),
                'userEmail' => (string) ($qRow['user_email'] ?? ''),
                'ufid' => (int) $qRow['ufid'],
                'datasetFilename' => (string) ($qRow['display_filename'] ?? ''),
                'datasetBytes' => (int) ($qRow['dataset_bytes'] ?? 0),
                'queueName' => (string) $qRow['name'],
                'status' => (int) $qRow['status'],
                'processingTime' => (int) $qRow['processing_time'],
                'sparsity' => $qRow['sparsity'] !== null ? round((float) $qRow['sparsity'], 4) : null,
                'impute' => (int) $qRow['impute'],
                'extraction' => (int) $qRow['extraction'],
                'backwardSelection' => (int) $qRow['backwardSelection'],
                'created' => $qRow['created'],
                'updated' => $qRow['updated'],
                'outcomeMode' => $outcomeMode,
                'outcomeLabel' => $outcomeOrig,
                'partitionSplit' => isset($opts['partitionSplit']) ? (int) $opts['partitionSplit'] : 75,
                'imbalanceSampling' => (string) ($opts['imbalanceSampling'] ?? 'none'),
                'permuteLabels' => !empty($opts['permuteLabels']),
                'preProcess' => (!empty($opts['preProcess']) && is_array($opts['preProcess'])) ? array_values($opts['preProcess']) : [],
                'featuresCount' => (!empty($opts['features']) && is_array($opts['features'])) ? count($opts['features']) : 0,
                'hasStopFlag' => file_exists($this->stopFlagPath((int) $queueId)),
            ],
            'configured_packages' => array_map(function ($p) {
                return [
                    'id' => (int) ($p['id'] ?? 0),
                    'internal_id' => (string) ($p['internal_id'] ?? ''),
                    'label' => (string) ($p['label'] ?? ''),
                ];
            }, $configuredPackages),
            'resamples' => $resamples,
            'models' => array_slice($models, 0, 60),
            'models_total_count' => count($models),
            'top_features' => $topFeatures,
            'logs' => $logText,
        ];
    }

    /**
     * Executes administrative lifecycle control on any SIMON queue.
     */
    public function queueAction(int $actorUid, int $queueId, string $action, string $ip = ''): array
    {
        if ($queueId <= 0) {
            throw new \InvalidArgumentException('Invalid queue ID.');
        }
        $qRow = $this->database->get('dataset_queue', ['id [Int]', 'uid [Int]', 'name', 'status [Int]'], ['id' => $queueId]);
        if (!is_array($qRow)) {
            throw new \RuntimeException('Queue #' . $queueId . ' not found.');
        }

        $ownerUid = (int) $qRow['uid'];
        $qName = (string) ($qRow['name'] ?? ('Queue #' . $queueId));
        $curStatus = (int) $qRow['status'];
        $stopFlagPath = $this->stopFlagPath((int) $queueId);
        $pdo = $this->database->pdo;
        StudyDesignSchemaService::ensureSchema($pdo);

        switch ($action) {
            case 'pause':
                if (!in_array($curStatus, [1, 3, 4, 8], true)) {
                    throw new \DomainException('Queue cannot be paused from status ' . $curStatus . '.');
                }
                @touch($stopFlagPath);
                @chmod($stopFlagPath, 0660);
                $pauseStmt = $pdo->prepare(
                    'UPDATE dataset_queue SET status = 7, claimed_by = NULL, lease_expires_at = NULL, updated = NOW() WHERE id = :id AND status IN (1, 3, 4, 8)'
                );
                $pauseStmt->execute([':id' => $queueId]);
                if ($pauseStmt->rowCount() === 0) {
                    $chk = $pdo->prepare('SELECT status FROM dataset_queue WHERE id = :id LIMIT 1');
                    $chk->execute([':id' => $queueId]);
                    $latest = $chk->fetchColumn();
                    if ($latest === false || (int) $latest !== 7) {
                        if ($latest !== false && in_array((int) $latest, [5, 6], true) && file_exists($stopFlagPath)) {
                            @unlink($stopFlagPath);
                        }
                        throw new \DomainException('Queue cannot be paused from status ' . ($latest !== false ? (int) $latest : $curStatus) . '.');
                    }
                }
                $msg = sprintf('Paused SIMON Task #%d "%s" (User #%d)', $queueId, $qName, $ownerUid);
                break;

            case 'resume':
                if ($curStatus !== 7) {
                    throw new \DomainException('Only paused queues (status 7) can be resumed (current status ' . $curStatus . ').');
                }
                if (file_exists($stopFlagPath)) {
                    @unlink($stopFlagPath);
                }
                $resumeStmt = $pdo->prepare(
                    'UPDATE dataset_queue SET status = 8, claimed_by = NULL, lease_expires_at = NULL, updated = NOW() WHERE id = :id AND status = 7'
                );
                $resumeStmt->execute([':id' => $queueId]);
                if ($resumeStmt->rowCount() === 0) {
                    $chk = $pdo->prepare('SELECT status FROM dataset_queue WHERE id = :id LIMIT 1');
                    $chk->execute([':id' => $queueId]);
                    $latest = $chk->fetchColumn();
                    if ($latest === false || (int) $latest !== 8) {
                        throw new \DomainException('Only paused queues (status 7) can be resumed (current status ' . ($latest !== false ? (int) $latest : $curStatus) . ').');
                    }
                }
                $msg = sprintf('Resumed SIMON Task #%d "%s" (User #%d)', $queueId, $qName, $ownerUid);
                break;

            case 'cancel':
                if (in_array($curStatus, [5, 6], true)) {
                    throw new \DomainException('Completed or failed queues cannot be canceled (current status ' . $curStatus . ').');
                }
                @touch($stopFlagPath);
                @chmod($stopFlagPath, 0660);
                $cancelStmt = $pdo->prepare(
                    'UPDATE dataset_queue SET status = 2, claimed_by = NULL, lease_expires_at = NULL, updated = NOW() WHERE id = :id AND status NOT IN (5, 6)'
                );
                $cancelStmt->execute([':id' => $queueId]);
                if ($cancelStmt->rowCount() === 0) {
                    $chk = $pdo->prepare('SELECT status FROM dataset_queue WHERE id = :id LIMIT 1');
                    $chk->execute([':id' => $queueId]);
                    $latest = $chk->fetchColumn();
                    if ($latest === false || (int) $latest !== 2) {
                        if ($latest !== false && in_array((int) $latest, [5, 6], true) && file_exists($stopFlagPath)) {
                            @unlink($stopFlagPath);
                        }
                        throw new \DomainException('Completed or failed queues cannot be canceled.');
                    }
                }
                $msg = sprintf('Canceled SIMON Task #%d "%s" (User #%d)', $queueId, $qName, $ownerUid);
                break;

            case 'clear_locks':
                $removed = false;
                if (file_exists($stopFlagPath)) {
                    $removed = @unlink($stopFlagPath);
                }
                $leaseCleared = false;
                try {
                    $stmt = $this->database->pdo->prepare(
                        'UPDATE dataset_queue SET claimed_by = NULL, claimed_at = NULL, heartbeat_at = NULL, lease_expires_at = NULL WHERE id = ?'
                    );
                    $leaseCleared = $stmt->execute([$queueId]);
                } catch (\Throwable $e) {
                    $leaseCleared = false;
                }
                $msg = sprintf(
                    'Cleared stop/lock flag for SIMON Task #%d "%s" (flag_removed=%s, lease_cleared=%s)',
                    $queueId,
                    $qName,
                    $removed ? 'yes' : 'none',
                    $leaseCleared ? 'yes' : 'no'
                );
                break;

            case 'retry_failed':
                if (file_exists($stopFlagPath)) {
                    @unlink($stopFlagPath);
                }
                StudyDesignSchemaService::ensureSchema($this->database->pdo);
                $this->database->update('dataset_resamples', [
                    'status' => 2,
                    'attempt_count' => 0,
                    'error' => null,
                    'updated' => Medoo::raw('NOW()'),
                ], [
                    'AND' => [
                        'dqid' => $queueId,
                        'status' => [6, 4],
                    ],
                ]);
                try {
                    $clrStmt = $this->database->pdo->prepare(
                        'UPDATE dataset_queue SET claimed_by = NULL, claimed_at = NULL, heartbeat_at = NULL, lease_expires_at = NULL WHERE id = ?'
                    );
                    $clrStmt->execute([$queueId]);
                } catch (\Throwable $e) {
                    // Continue updating queue status even if lease columns are absent
                }
                $this->DatasetQueue->setProcessingStatus($queueId, 1);
                $msg = sprintf('Re-queued failed/stalled splits on SIMON Task #%d "%s"', $queueId, $qName);
                break;

            case 'delete':
                $this->cascadeDeleteQueue($queueId);
                $msg = sprintf('Deleted SIMON Task #%d "%s" (User #%d) and all associated resamples/models', $queueId, $qName, $ownerUid);
                break;

            default:
                throw new \InvalidArgumentException('Unsupported queue action: ' . $action);
        }

        $this->recordAudit(
            $actorUid,
            'queue.' . $action,
            'Queue #' . $queueId,
            $msg,
            ['queue_id' => $queueId, 'owner_uid' => $ownerUid, 'previous_status' => $curStatus],
            $ip
        );

        return ['queue_id' => $queueId, 'action' => $action, 'message' => $msg];
    }

    private function cascadeDeleteQueue(int $queueId): void
    {
        $qRow = $this->database->get('dataset_queue', ['id [Int]', 'uid [Int]'], ['id' => $queueId]);
        if (!is_array($qRow)) {
            return;
        }
        $ownerUid = (int) $qRow['uid'];
        $stopFlag = $this->stopFlagPath((int) $queueId);
        @touch($stopFlag);
        @chmod($stopFlag, 0660);

        $pdo = $this->database->pdo;
        StudyDesignSchemaService::ensureSchema($pdo);

        try {
            // Immediately revoke active worker lease before reading/deleting child rows & files
            $fenceStmt = $pdo->prepare(
                'UPDATE dataset_queue SET status = 2, claimed_by = NULL, lease_expires_at = NULL, updated = NOW() WHERE id = :id'
            );
            $fenceStmt->execute([':id' => $queueId]);

            $files = [];
            $resamplesList = $this->DatasetResamples->getDatasetResamples($queueId, $ownerUid) ?: [];
            $resampleIds = array_column($resamplesList, 'resampleID');
            foreach ($resamplesList as $rs) {
                if (!empty($rs['ufid'])) {
                    $files[] = (int) $rs['ufid'];
                }
                if (!empty($rs['ufid_train'])) {
                    $files[] = (int) $rs['ufid_train'];
                }
                if (!empty($rs['ufid_test'])) {
                    $files[] = (int) $rs['ufid_test'];
                }
            }

            $modelIds = [];
            if (!empty($resampleIds)) {
                $modelsList = $this->Models->getDatasetResamplesModels($resampleIds, $ownerUid) ?: [];
                $modelIds = array_column($modelsList, 'modelID');
                foreach ($modelsList as $m) {
                    if (!empty($m['ufid'])) {
                        $files[] = (int) $m['ufid'];
                    }
                }
            }

            if (!empty($modelIds)) {
                $this->ModelsPerformance->deleteByModelIDs($modelIds);
                $this->ModelsVariables->deleteByModelIDs($modelIds);
            }
            if (!empty($resampleIds)) {
                $this->Models->deleteByResampleIDs($resampleIds);
                $this->DatasetProportions->deleteByResampleIDs($resampleIds);
            }
            $this->DatasetResamplesMappings->deleteByQueueIDs($queueId);
            $this->DatasetResamples->deleteByQueueIDs($queueId);
            $this->DatasetQueue->deleteByQueueIDs($queueId);

            $sweepStmt = $pdo->prepare(
                'SELECT id FROM users_files
                 WHERE uid = :uid
                   AND (file_path LIKE :analysis_prefix OR file_path LIKE :queue_upload_prefix)'
            );
            $sweepStmt->execute([
                ':uid' => $ownerUid,
                ':analysis_prefix' => 'users/' . $ownerUid . '/analysis/' . (int) $queueId . '/%',
                ':queue_upload_prefix' => 'users/' . $ownerUid . '/uploads/queue/' . (int) $queueId . '/%',
            ]);
            foreach ($sweepStmt->fetchAll(\PDO::FETCH_COLUMN) as $extraFid) {
                $files[] = (int) $extraFid;
            }

            $files = array_values(array_unique(array_filter($files)));
            if (!empty($files)) {
                $this->FileSystem->deleteFilesByIDs($files);
            }
        } finally {
            if (file_exists($stopFlag)) {
                @unlink($stopFlag);
            }
        }
    }

    // =========================================================================
    // GLOBAL STORAGE, FILES, CSV PREVIEW & ORPHAN GOVERNANCE
    // =========================================================================

    public function listFiles(array $params = []): array
    {
        $page = max(1, (int) ($params['page'] ?? 1));
        $limit = max(1, min(100, (int) ($params['limit'] ?? 25)));
        $search = trim((string) ($params['search'] ?? ''));
        $uidFilter = isset($params['uid']) && $params['uid'] !== '' ? (int) $params['uid'] : null;
        $itemType = isset($params['item_type']) && $params['item_type'] !== '' ? (int) $params['item_type'] : null;

        $where = ['COALESCE(uf.item_type, 1) IN (1, 2)'];
        $binds = [];
        if ($search !== '') {
            $where[] = "(uf.display_filename LIKE :q ESCAPE '\\\\' OR u.username LIKE :q ESCAPE '\\\\' OR uf.file_path LIKE :q ESCAPE '\\\\')";
            $binds[':q'] = '%' . self::escapeLike($search) . '%';
        }
        if ($uidFilter !== null && $uidFilter > 0) {
            $where[] = 'uf.uid = :uid';
            $binds[':uid'] = $uidFilter;
        }
        if ($itemType !== null && in_array($itemType, [1, 2], true)) {
            $where[] = 'uf.item_type = :it';
            $binds[':it'] = $itemType;
        }

        $whereSql = implode(' AND ', $where);
        $cntStmt = $this->database->pdo->prepare("
            SELECT COUNT(*)
            FROM users_files uf
            LEFT JOIN users u ON uf.uid = u.id
            WHERE $whereSql
        ");
        $cntStmt->execute($binds);
        $total = (int) $cntStmt->fetchColumn();

        $offset = ($page - 1) * $limit;
        $sql = "
            SELECT
                uf.id AS fileID,
                uf.uid,
                uf.item_type AS itemType,
                uf.file_path AS filePath,
                uf.display_filename AS displayFilename,
                uf.size,
                uf.extension,
                uf.mime_type AS mimeType,
                uf.file_hash AS fileHash,
                uf.created,
                COALESCE(u.username, CONCAT('user_', uf.uid)) AS username,
                (SELECT COUNT(*) FROM dataset_queue dq WHERE dq.ufid = uf.id) AS referencedQueues
            FROM users_files uf
            LEFT JOIN users u ON uf.uid = u.id
            WHERE $whereSql
            ORDER BY uf.id DESC
            LIMIT $offset, $limit
        ";
        $stmt = $this->database->pdo->prepare($sql);
        $stmt->execute($binds);
        $rows = $stmt->fetchAll(PDO::FETCH_ASSOC) ?: [];

        $localBase = (string) ($this->Config->get('default.storage.local.data_path') ?: '');
        $isLocal = $this->isLocalStorageMode();

        foreach ($rows as &$r) {
            $r['fileID'] = (int) $r['fileID'];
            $r['uid'] = (int) $r['uid'];
            $r['itemType'] = (int) $r['itemType'];
            $r['size'] = (int) $r['size'];
            $r['referencedQueues'] = (int) $r['referencedQueues'];
            $fp = (string) ($r['filePath'] ?? '');
            $r['existsOnDisk'] = ($isLocal && $localBase !== '' && $fp !== '')
                ? is_file(rtrim($localBase, '/') . '/' . ltrim($fp, '/'))
                : true;
            unset($r['filePath']);
        }
        unset($r);

        return [
            'items' => $rows,
            'total' => $total,
            'page' => $page,
            'limit' => $limit,
            'orphans' => $this->scanOrphanFilesSummary(),
        ];
    }

    public function scanOrphanFilesSummary(): array
    {
        $pdo = $this->database->pdo;
        // System artifacts (item_type = 2) no longer referenced by any queue, resample, or model
        $unreferencedArtifacts = $pdo->query("
            SELECT uf.id, uf.size
            FROM users_files uf
            WHERE uf.item_type = 2
              AND NOT EXISTS (SELECT 1 FROM dataset_queue dq WHERE dq.ufid = uf.id)
              AND NOT EXISTS (SELECT 1 FROM dataset_resamples dr WHERE dr.ufid = uf.id OR dr.ufid_train = uf.id OR dr.ufid_test = uf.id)
              AND NOT EXISTS (SELECT 1 FROM models m WHERE m.ufid = uf.id)
        ")->fetchAll(PDO::FETCH_ASSOC) ?: [];

        // Files belonging to non-existent users
        $danglingUserFiles = $pdo->query("
            SELECT uf.id, uf.size
            FROM users_files uf
            LEFT JOIN users u ON uf.uid = u.id
            WHERE u.id IS NULL AND COALESCE(uf.item_type, 1) IN (1, 2)
        ")->fetchAll(PDO::FETCH_ASSOC) ?: [];

        $missingOnDiskCount = 0;
        $localBase = (string) ($this->Config->get('default.storage.local.data_path') ?: '');
        $isLocal = $this->isLocalStorageMode();
        if ($isLocal && $localBase !== '' && is_dir($localBase)) {
            $allPaths = $pdo->query("SELECT id, file_path FROM users_files WHERE COALESCE(item_type, 1) IN (1, 2)")->fetchAll(PDO::FETCH_ASSOC) ?: [];
            foreach ($allPaths as $ap) {
                $full = rtrim($localBase, '/') . '/' . ltrim((string) ($ap['file_path'] ?? ''), '/');
                if (!is_file($full)) {
                    $missingOnDiskCount++;
                }
            }
        }

        $orphanBytes = 0;
        foreach ($unreferencedArtifacts as $ua) {
            $orphanBytes += (int) ($ua['size'] ?? 0);
        }
        foreach ($danglingUserFiles as $du) {
            $orphanBytes += (int) ($du['size'] ?? 0);
        }

        return [
            'unreferenced_artifacts_count' => count($unreferencedArtifacts),
            'dangling_user_files_count' => count($danglingUserFiles),
            'missing_on_disk_count' => $missingOnDiskCount,
            'reclaimable_bytes' => $orphanBytes,
        ];
    }

    /**
     * Read-only preview of any CSV dataset (schema + first N decompressed rows) plus download link.
     */
    public function previewFile(int $fileId, int $maxRows = 25, int $actorUid = 0): array
    {
        if ($fileId <= 0) {
            throw new \InvalidArgumentException('Invalid file ID.');
        }
        $maxRows = max(5, min(100, $maxRows));
        $stmt = $this->database->pdo->prepare("
            SELECT uf.*, COALESCE(u.username, CONCAT('user_', uf.uid)) AS username
            FROM users_files uf
            LEFT JOIN users u ON uf.uid = u.id
            WHERE uf.id = :fid
              AND COALESCE(uf.item_type, 1) IN (1, 2)
            LIMIT 1
        ");
        $stmt->execute([':fid' => $fileId]);
        $fileRow = $stmt->fetch(PDO::FETCH_ASSOC);
        if (!is_array($fileRow)) {
            throw new \RuntimeException('File #' . $fileId . ' not found.');
        }

        $relFilePath = ltrim(str_replace('\\', '/', (string) ($fileRow['file_path'] ?? '')), '/');
        if ($relFilePath === '' || strpos($relFilePath, '..') !== false || strpos($relFilePath, "\0") !== false) {
            throw new \RuntimeException('File path is invalid.');
        }
        $localBase = realpath((string) ($this->Config->get('default.storage.local.data_path') ?: ''));
        if ($localBase !== false) {
            $candFull = $localBase . DIRECTORY_SEPARATOR . $relFilePath;
            $realFull = realpath($candFull);
            if ($realFull !== false && (is_link($candFull) || strpos($realFull, $localBase . DIRECTORY_SEPARATOR) !== 0)) {
                throw new \RuntimeException('File path escaped storage directory.');
            }
        }

        $details = json_decode((string) ($fileRow['details'] ?? ''), true);
        if (!is_array($details)) {
            $details = [];
        }

        $customName = $this->UsersFiles->getDisplayFilename((string) $fileRow['display_filename'], (string) $fileRow['extension']);
        $downloadUrl = ($actorUid > 0)
            ? $this->FileSystem->getDownloadLink($relFilePath, $customName, $actorUid)
            : false;

        $ext = strtolower((string) ($fileRow['extension'] ?? ''));
        $headers = [];
        $rows = [];
        $isCsv = ($ext === '.csv' || $ext === 'csv');

        if ($isCsv && !empty($fileRow['file_path'])) {
            $localCsv = $this->FileSystem->downloadFile((string) $fileRow['file_path']);
            if ($localCsv && is_file($localCsv)) {
                $headerMapping = $this->UsersFiles->getFileHeaderCatalog($fileRow, [
                    'limit' => 50,
                    'asMapByRemapped' => true,
                ]);
                $fh = @fopen($localCsv, 'r');
                if (is_resource($fh)) {
                    $rawHeaders = fgetcsv($fh);
                    if (is_array($rawHeaders)) {
                        $slicedHeaders = array_slice($rawHeaders, 0, 40);
                        $headers = array_map(function ($h) use ($headerMapping) {
                            return (string) ($headerMapping[$h] ?? $h);
                        }, $slicedHeaders);
                        $colLimit = count($headers);
                        $count = 0;
                        while (($r = fgetcsv($fh)) !== false && $count < $maxRows) {
                            $slice = array_slice($r, 0, $colLimit);
                            if (count($slice) < $colLimit) {
                                $slice = array_pad($slice, $colLimit, '');
                            }
                            $rows[] = array_combine($headers, $slice);
                            $count++;
                        }
                    }
                    @fclose($fh);
                }
            }
        }

        $rowsTotalVal = (isset($fileRow['rows_total']) && $fileRow['rows_total'] !== null)
            ? (int) $fileRow['rows_total']
            : (isset($details['rows_total']) ? (int) $details['rows_total'] : (isset($details['rows']) ? (int) $details['rows'] : null));
        $colsTotalVal = (isset($fileRow['columns_total']) && $fileRow['columns_total'] !== null)
            ? (int) $fileRow['columns_total']
            : (isset($details['columns_total']) ? (int) $details['columns_total'] : (isset($details['columns']) ? (int) $details['columns'] : count($headers)));

        return [
            'file' => [
                'fileID' => (int) $fileRow['id'],
                'uid' => (int) $fileRow['uid'],
                'username' => (string) $fileRow['username'],
                'itemType' => (int) $fileRow['item_type'],
                'displayFilename' => (string) $fileRow['display_filename'],
                'extension' => (string) $fileRow['extension'],
                'size' => (int) $fileRow['size'],
                'created' => $fileRow['created'],
                'rowsTotal' => $rowsTotalVal,
                'columnsTotal' => $colsTotalVal,
                'sparsity' => isset($details['sparsity']) ? round((float) $details['sparsity'], 4) : null,
                'downloadUrl' => $downloadUrl ?: null,
            ],
            'is_csv' => $isCsv,
            'headers' => $headers,
            'total_columns_truncated' => $colsTotalVal > count($headers),
            'rows' => $rows,
        ];
    }

    public function deleteFiles(int $actorUid, array $fileIds, bool $force = false, string $ip = ''): array
    {
        $cleanIds = array_values(array_unique(array_filter(array_map('intval', $fileIds), function ($v) {
            return $v > 0;
        })));
        if (empty($cleanIds)) {
            throw new \InvalidArgumentException('No valid file IDs specified.');
        }

        if (!$force) {
            $placeholders = implode(',', array_fill(0, count($cleanIds), '?'));
            $activeStmt = $this->database->pdo->prepare("
                SELECT COUNT(*)
                FROM dataset_queue dq
                WHERE dq.status IN (1, 3, 4, 8)
                  AND (
                      dq.ufid IN ($placeholders)
                      OR EXISTS (
                          SELECT 1
                          FROM dataset_resamples dr
                          WHERE dr.dqid = dq.id
                            AND (
                                dr.ufid IN ($placeholders)
                                OR dr.ufid_train IN ($placeholders)
                                OR dr.ufid_test IN ($placeholders)
                            )
                      )
                  )
            ");
            $activeStmt->execute(array_merge($cleanIds, $cleanIds, $cleanIds, $cleanIds));
            $activeRef = (int) $activeStmt->fetchColumn();
            if ($activeRef > 0) {
                throw new \DomainException('One or more selected files are actively being processed by a running SIMON task. Pause or cancel the task first, or force-confirm deletion.');
            }
        }

        $this->FileSystem->deleteFilesByIDs($cleanIds);
        $this->recordAudit(
            $actorUid,
            'files.deleted',
            count($cleanIds) === 1 ? ('File #' . $cleanIds[0]) : (count($cleanIds) . ' Files'),
            sprintf('Deleted %d workspace/artifact file(s): #%s', count($cleanIds), implode(', #', array_slice($cleanIds, 0, 10))),
            ['file_ids' => $cleanIds, 'force' => $force],
            $ip
        );

        return ['deleted_count' => count($cleanIds)];
    }

    public function cleanupOrphans(int $actorUid, string $ip = ''): array
    {
        $pdo = $this->database->pdo;
        $orphanIds = $pdo->query("
            SELECT uf.id
            FROM users_files uf
            LEFT JOIN users u ON uf.uid = u.id
            WHERE (
                uf.item_type = 2
                AND NOT EXISTS (SELECT 1 FROM dataset_queue dq WHERE dq.ufid = uf.id)
                AND NOT EXISTS (SELECT 1 FROM dataset_resamples dr WHERE dr.ufid = uf.id OR dr.ufid_train = uf.id OR dr.ufid_test = uf.id)
                AND NOT EXISTS (SELECT 1 FROM models m WHERE m.ufid = uf.id)
            ) OR (
                u.id IS NULL AND COALESCE(uf.item_type, 1) IN (1, 2)
            )
        ")->fetchAll(PDO::FETCH_COLUMN) ?: [];

        $deletedRecords = 0;
        if (!empty($orphanIds)) {
            $cleanIds = array_map('intval', $orphanIds);
            $this->FileSystem->deleteFilesByIDs($cleanIds);
            $deletedRecords += count($cleanIds);
        }

        // Also prune DB records pointing to missing local files if running local storage
        $localBase = (string) ($this->Config->get('default.storage.local.data_path') ?: '');
        $isLocal = $this->isLocalStorageMode();
        if ($isLocal && $localBase !== '' && is_dir($localBase)) {
            $allPaths = $pdo->query("SELECT id, file_path FROM users_files WHERE COALESCE(item_type, 1) IN (1, 2)")->fetchAll(PDO::FETCH_ASSOC) ?: [];
            $missingIds = [];
            foreach ($allPaths as $ap) {
                $full = rtrim($localBase, '/') . '/' . ltrim((string) ($ap['file_path'] ?? ''), '/');
                if (!is_file($full)) {
                    $missingIds[] = (int) $ap['id'];
                }
            }
            if (!empty($missingIds)) {
                $this->database->delete('users_files', ['id' => $missingIds]);
                $deletedRecords += count($missingIds);
            }
        }

        $this->recordAudit(
            $actorUid,
            'files.orphans_cleaned',
            'Storage Orphans',
            sprintf('Cleaned %d orphaned file record(s)/artifact(s)', $deletedRecords),
            ['cleaned_count' => $deletedRecords],
            $ip
        );

        return [
            'cleaned_count' => $deletedRecords,
            'orphans' => $this->scanOrphanFilesSummary(),
        ];
    }

    // =========================================================================
    // ML PACKAGES & PUBLIC DATASETS CATALOG GOVERNANCE
    // =========================================================================

    public function listPackages(array $params = []): array
    {
        $search = strtolower(trim((string) ($params['search'] ?? '')));
        $mode = strtolower(trim((string) ($params['mode'] ?? '')));
        $installedFilter = isset($params['installed']) && $params['installed'] !== '' ? (int) $params['installed'] : null;

        $rows = $this->database->pdo->query("
            SELECT
                mp.id,
                mp.internal_id,
                mp.label,
                mp.classification,
                mp.regression,
                mp.survival,
                mp.tags,
                mp.time_per_million,
                mp.installed,
                COUNT(m.id) AS trained_models_count
            FROM models_packages mp
            LEFT JOIN models m ON m.mpid = mp.id
            GROUP BY mp.id
            ORDER BY mp.installed DESC, mp.label ASC, mp.internal_id ASC
        ")->fetchAll(PDO::FETCH_ASSOC) ?: [];

        $filtered = [];
        foreach ($rows as $r) {
            $inst = (int) $r['installed'];
            $cls = (int) $r['classification'] === 1;
            $reg = (int) $r['regression'] === 1;
            $surv = (int) $r['survival'] === 1;

            if ($installedFilter !== null && $inst !== $installedFilter) {
                continue;
            }
            if ($mode === 'classification' && !$cls) {
                continue;
            }
            if ($mode === 'regression' && !$reg) {
                continue;
            }
            if ($mode === 'survival' && !$surv) {
                continue;
            }

            $tags = json_decode((string) ($r['tags'] ?? ''), true);
            if (!is_array($tags)) {
                $tags = [];
            }
            if ($search !== '') {
                $hay = strtolower(($r['internal_id'] ?? '') . ' ' . ($r['label'] ?? '') . ' ' . implode(' ', $tags));
                if (strpos($hay, $search) === false) {
                    continue;
                }
            }

            $filtered[] = [
                'id' => (int) $r['id'],
                'internal_id' => (string) $r['internal_id'],
                'label' => (string) ($r['label'] ?: $r['internal_id']),
                'classification' => $cls,
                'regression' => $reg,
                'survival' => $surv,
                'tags' => array_values($tags),
                'time_per_million' => $r['time_per_million'] !== null ? (int) $r['time_per_million'] : null,
                'installed' => $inst === 1,
                'trained_models_count' => (int) $r['trained_models_count'],
            ];
        }

        return [
            'items' => $filtered,
            'total' => count($filtered),
        ];
    }

    public function updatePackages(int $actorUid, array $payload, string $ip = ''): array
    {
        $action = isset($payload['action']) ? trim((string) $payload['action']) : 'toggle';
        if ($action === 'toggle') {
            $ids = isset($payload['package_ids']) && is_array($payload['package_ids'])
                ? array_values(array_filter(array_map('intval', $payload['package_ids'])))
                : [];
            if (empty($ids) && !empty($payload['package_id'])) {
                $ids = [(int) $payload['package_id']];
            }
            if (empty($ids)) {
                throw new \InvalidArgumentException('No package IDs provided.');
            }
            $installed = !empty($payload['installed']) ? 1 : 0;
            $stmt = $this->database->update('models_packages', ['installed' => $installed], ['id' => $ids]);
            $affected = $stmt ? $stmt->rowCount() : 0;

            $this->recordAudit(
                $actorUid,
                'packages.toggled',
                count($ids) === 1 ? ('Package #' . $ids[0]) : (count($ids) . ' Packages'),
                sprintf('%s %d SIMON ML package(s)', $installed === 1 ? 'Enabled' : 'Disabled', count($ids)),
                ['package_ids' => $ids, 'installed' => (bool) $installed, 'affected' => $affected],
                $ip
            );
            return ['updated_count' => $affected];
        }

        if ($action === 'sync_from_r') {
            $proxyHost = $this->Config->get('default.analysis.server.proxy_host');
            $proxyPort = $this->Config->get('default.analysis.server.proxy_port');
            $analysisUrl = ($proxyHost && $proxyPort)
                ? "http://{$proxyHost}:{$proxyPort}"
                : rtrim((string) $this->Config->get('default.analysis.server.url'), '/');
            $ctx = stream_context_create(['http' => ['method' => 'GET', 'timeout' => 30]]);
            $raw = @file_get_contents($analysisUrl . '/analysis/other/available-packages', false, $ctx);
            if ($raw === false) {
                throw new \RuntimeException('Could not reach R analysis worker pool to synchronize packages.');
            }
            $decoded = json_decode($raw, true);
            $packages = isset($decoded['data']) && is_array($decoded['data']) ? $decoded['data'] : null;
            if (!is_array($packages)) {
                throw new \RuntimeException('Unexpected package manifest returned by R analysis worker.');
            }

            $inserted = 0;
            $updated = 0;
            foreach ($packages as $internalId => $pkgData) {
                if (!is_string($internalId) || !is_array($pkgData)) {
                    continue;
                }
                $cls = isset($pkgData['classification']) ? (int) (is_array($pkgData['classification']) ? ($pkgData['classification'][0] ?? 0) : $pkgData['classification']) : 0;
                $reg = isset($pkgData['regression']) ? (int) (is_array($pkgData['regression']) ? ($pkgData['regression'][0] ?? 0) : $pkgData['regression']) : 0;
                $hasSurv = array_key_exists('survival', $pkgData);
                $surv = $hasSurv ? (int) (is_array($pkgData['survival']) ? ($pkgData['survival'][0] ?? 0) : $pkgData['survival']) : 0;
                $rawLabel = $pkgData['label'] ?? $internalId;
                $label = is_array($rawLabel) ? (string) ($rawLabel[0] ?? $internalId) : (string) $rawLabel;
                $rawInst = $pkgData['installed'] ?? 0;
                $inst = !empty(is_array($rawInst) ? ($rawInst[0] ?? 0) : $rawInst) ? 1 : 0;
                $rawDeps = $pkgData['dependencies'] ?? [];
                $deps = is_array($rawDeps) ? array_values($rawDeps) : ($rawDeps !== '' && $rawDeps !== null ? [$rawDeps] : []);
                $rawTags = $pkgData['tags'] ?? [];
                $tags = is_array($rawTags) ? array_values($rawTags) : ($rawTags !== '' && $rawTags !== null ? [$rawTags] : []);
                $tuningParams = \PANDORA\System\System::normalizeTuningParameters($pkgData['tuning_parameters'] ?? []);
                $rawRVer = $pkgData['r_version'] ?? null;
                $rVer = is_array($rawRVer) ? (string) ($rawRVer[0] ?? '') : (string) ($rawRVer ?? '');

                $existing = $this->database->get('models_packages', ['id [Int]', 'survival [Int]'], ['internal_id' => $internalId]);
                if (is_array($existing)) {
                    $updateRow = [
                        'label' => $label,
                        'classification' => $cls,
                        'regression' => $reg,
                        'survival' => $hasSurv ? $surv : (int) ($existing['survival'] ?? 0),
                        'tags' => json_encode($tags),
                        'dependencies' => json_encode($deps),
                        'tuning_parameters' => json_encode($tuningParams),
                        'citations' => json_encode($pkgData['citations'] ?? []),
                        'licenses' => json_encode($pkgData['licenses'] ?? []),
                    ];
                    if ($rVer !== '') {
                        $updateRow['r_version'] = $rVer;
                    }
                    $this->database->update('models_packages', $updateRow, ['id' => (int) $existing['id']]);
                    $updated++;
                } else {
                    $insertRow = [
                        'internal_id' => $internalId,
                        'label' => $label,
                        'classification' => $cls,
                        'regression' => $reg,
                        'survival' => $surv,
                        'tags' => json_encode($tags),
                        'dependencies' => json_encode($deps),
                        'tuning_parameters' => json_encode($tuningParams),
                        'citations' => json_encode($pkgData['citations'] ?? []),
                        'licenses' => json_encode($pkgData['licenses'] ?? []),
                        'installed' => $inst,
                        'created' => Medoo::raw('NOW()'),
                    ];
                    if ($rVer !== '') {
                        $insertRow['r_version'] = $rVer;
                    }
                    $this->database->insert('models_packages', $insertRow);
                    $inserted++;
                }
            }

            $this->recordAudit(
                $actorUid,
                'packages.synced',
                'ML Package Catalog',
                sprintf('Synchronized ML packages from R analysis worker (%d added, %d refreshed)', $inserted, $updated),
                ['inserted' => $inserted, 'updated' => $updated],
                $ip
            );

            return ['inserted' => $inserted, 'updated' => $updated];
        }

        throw new \InvalidArgumentException('Unsupported packages action.');
    }

    private function isLocalStorageMode(): bool
    {
        $settings = $this->Config->get('settings');
        if (is_array($settings) && (!empty($settings['is_docker']) || (array_key_exists('is_connected', $settings) && $settings['is_connected'] === false))) {
            return true;
        }
        $s3Secret = $this->Config->get('default.storage.s3.secret');
        return !is_string($s3Secret) || trim($s3Secret) === '' || trim($s3Secret) === 'PLACEHOLDER';
    }

    public function listPublicDatasets(): array
    {
        $seeder = new \PANDORA\PublicDatabases\DefaultDatasetsSeeder($this->database, $this->logger, $this->Config);
        $seeder->ensureSeededOnceIfEmpty();

        $rows = $this->database->pdo->query("
            SELECT
                pd.id,
                pd.uid,
                pd.title,
                pd.description,
                pd.format,
                pd.source,
                pd.`references`,
                pd.`rows`,
                pd.`columns`,
                pd.hash,
                pd.sparsity,
                pd.created,
                pd.updated,
                u.username AS publisher_username
            FROM public_databases pd
            LEFT JOIN users u ON pd.uid = u.id
            ORDER BY pd.uid IS NULL ASC, pd.id ASC
        ")->fetchAll(PDO::FETCH_ASSOC) ?: [];

        foreach ($rows as &$r) {
            $r['id'] = (int) $r['id'];
            $r['uid'] = $r['uid'] !== null ? (int) $r['uid'] : null;
            $r['rows'] = (int) ($r['rows'] ?? 0);
            $r['columns'] = (int) ($r['columns'] ?? 0);
            $r['sparsity'] = $r['sparsity'] !== null ? round((float) $r['sparsity'], 2) : null;
        }
        unset($r);

        return ['items' => $rows, 'total' => count($rows)];
    }

    /**
     * Restores / refreshes bundled default benchmark atlas datasets into public_databases and storage.
     */
    public function syncDefaultPublicDatasets(int $actorUid, bool $refreshMetadata = true, string $ip = ''): array
    {
        $seeder = new \PANDORA\PublicDatabases\DefaultDatasetsSeeder($this->database, $this->logger, $this->Config);
        $summary = $seeder->seedDefaults($refreshMetadata);

        $this->recordAudit(
            $actorUid,
            'public_dataset.defaults_synced',
            'Default Benchmark Atlas',
            sprintf(
                'Synced default public benchmark atlas (%d inserted, %d updated, %d archives synced)',
                (int) $summary['inserted'],
                (int) $summary['updated'],
                (int) $summary['archives_synced']
            ),
            $summary,
            $ip
        );

        return $summary;
    }

    /**
     * Creates/updates a public_databases entry, optionally publishing an existing users_files CSV dataset.
     */
    public function savePublicDataset(int $actorUid, array $payload, string $ip = ''): array
    {
        $datasetId = isset($payload['id']) ? (int) $payload['id'] : 0;
        $sourceFileId = isset($payload['source_file_id']) ? (int) $payload['source_file_id'] : 0;
        $title = isset($payload['title']) ? trim((string) $payload['title']) : '';
        $description = isset($payload['description']) ? trim((string) $payload['description']) : '';
        $format = isset($payload['format']) && trim((string) $payload['format']) !== '' ? trim((string) $payload['format']) : 'CSV (tabular)';
        $source = isset($payload['source']) ? trim((string) $payload['source']) : '';
        $references = isset($payload['references']) ? trim((string) $payload['references']) : '';

        if ($title === '') {
            throw new \InvalidArgumentException('Dataset title is required.');
        }

        $rowsCnt = isset($payload['rows']) ? max(6, (int) $payload['rows']) : 10;
        $colsCnt = isset($payload['columns']) ? max(6, (int) $payload['columns']) : 10;
        $sparsity = isset($payload['sparsity']) ? (float) $payload['sparsity'] : 0.0;
        $hash = isset($payload['hash']) && preg_match('/^[a-f0-9]{32}$/', (string) $payload['hash'])
            ? (string) $payload['hash']
            : md5($title . microtime(true));
        $exampleCsv = isset($payload['example']) ? (string) $payload['example'] : '';

        if ($sourceFileId > 0) {
            $fileRow = $this->database->get('users_files', '*', ['id' => $sourceFileId]);
            if (!is_array($fileRow) || !in_array((int) ($fileRow['item_type'] ?? 0), [1, 2], true)) {
                throw new \RuntimeException('Source workspace file not found.');
            }
            $det = json_decode((string) ($fileRow['details'] ?? ''), true) ?: [];
            $rowsCnt = max(6, (int) ($fileRow['rows_total'] ?? ($det['rows_total'] ?? ($det['rows'] ?? $rowsCnt))));
            $colsCnt = max(6, (int) ($fileRow['columns_total'] ?? ($det['columns_total'] ?? ($det['columns'] ?? $colsCnt))));
            $sparsity = isset($det['sparsity']) ? (float) $det['sparsity'] : $sparsity;
            $hash = md5((string) ($fileRow['file_hash'] ?: ($fileRow['id'] . '_' . $title)));

            // Build 5-row CSV example snippet with formula neutralization & copy archive safely under /datasets/ (SEC-12, SEC-27)
            $preview = $this->previewFile($sourceFileId, 5, 0);
            if (!empty($preview['headers'])) {
                $safeHdrs = array_map(static function ($h) {
                    return str_replace([',', "\n", "\r"], ' ', (string) Helpers::neutralizeCsvCell((string) $h));
                }, array_slice($preview['headers'], 0, 12));
                $lines = [implode(',', $safeHdrs)];
                foreach ($preview['rows'] as $pr) {
                    $vals = [];
                    foreach (array_slice($preview['headers'], 0, 12) as $hk) {
                        $rawCell = str_replace([',', "\n", "\r"], ' ', (string) ($pr[$hk] ?? ''));
                        $vals[] = (string) Helpers::neutralizeCsvCell($rawCell);
                    }
                    $lines[] = implode(',', $vals);
                }
                $exampleCsv = implode("\n", $lines);
            }

            $localBase = realpath((string) ($this->Config->get('default.storage.local.data_path') ?: ''));
            $relSrc = ltrim(str_replace('\\', '/', (string) ($fileRow['file_path'] ?? '')), '/');
            if ($localBase !== false && $relSrc !== '' && strpos($relSrc, '..') === false && strpos($relSrc, "\0") === false) {
                $srcFull = $localBase . DIRECTORY_SEPARATOR . $relSrc;
                $realSrc = realpath($srcFull);
                if ($realSrc === false || is_link($srcFull) || !is_file($realSrc) || strpos($realSrc, $localBase . DIRECTORY_SEPARATOR) !== 0) {
                    throw new \RuntimeException('Source file path escaped storage directory.');
                }
                $dstDir = $localBase . DIRECTORY_SEPARATOR . 'datasets';
                if (!is_dir($dstDir)) {
                    if (!is_dir($dstDir) && !@mkdir($dstDir, 02770, true) && !is_dir($dstDir)) {
                        throw new \RuntimeException('Failed to create public datasets storage directory.');
                    }
                    @chmod($dstDir, 02770);
                }
                $dstFull = $dstDir . DIRECTORY_SEPARATOR . $hash . '.csv.tar.gz';
                @copy($realSrc, $dstFull);
                @chmod($dstFull, 0660);
            }
        }

        $record = [
            'uid' => null, // Global visibility to all users in PublicDatabases::getList (WHERE uid IS NULL)
            'title' => $title,
            'description' => $description,
            'format' => $format,
            'source' => $source,
            'references' => $references,
            'rows' => $rowsCnt,
            'columns' => $colsCnt,
            'hash' => $hash,
            'sparsity' => $sparsity,
            'updated' => Medoo::raw('NOW()'),
        ];
        if ($exampleCsv !== '') {
            $record['example'] = $exampleCsv;
        }

        if ($datasetId > 0) {
            $this->database->update('public_databases', $record, ['id' => $datasetId]);
            $actionKey = 'public_dataset.updated';
            $summary = sprintf('Updated Public Dataset #%d "%s"', $datasetId, $title);
        } else {
            $record['created'] = Medoo::raw('NOW()');
            $this->database->insert('public_databases', $record);
            $datasetId = (int) $this->database->id();
            $actionKey = 'public_dataset.created';
            $summary = sprintf('Published Public Dataset #%d "%s" (%d rows x %d cols)', $datasetId, $title, $rowsCnt, $colsCnt);
        }

        $this->recordAudit(
            $actorUid,
            $actionKey,
            'Public Dataset #' . $datasetId,
            $summary,
            ['dataset_id' => $datasetId, 'source_file_id' => $sourceFileId > 0 ? $sourceFileId : null],
            $ip
        );

        return ['id' => $datasetId, 'title' => $title];
    }

    public function deletePublicDataset(int $actorUid, int $datasetId, string $ip = ''): array
    {
        if ($datasetId <= 0) {
            throw new \InvalidArgumentException('Invalid dataset ID.');
        }
        $row = $this->database->get('public_databases', ['id [Int]', 'title', 'hash'], ['id' => $datasetId]);
        if (!is_array($row)) {
            throw new \RuntimeException('Public dataset not found.');
        }
        $this->database->delete('public_databases', ['id' => $datasetId]);

        $this->recordAudit(
            $actorUid,
            'public_dataset.deleted',
            'Public Dataset #' . $datasetId,
            sprintf('Removed Public Dataset #%d "%s" from catalog', $datasetId, (string) $row['title']),
            ['dataset_id' => $datasetId],
            $ip
        );

        return ['deleted_id' => $datasetId];
    }
}
