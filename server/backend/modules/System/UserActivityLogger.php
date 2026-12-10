<?php

namespace PANDORA\System;

use \Noodlehaus\Config;

/**
 * Multi-tenant isolated per-user scientific activity logger.
 *
 * Writes structured single-line JSONL records into physically isolated per-user directories:
 *   server/backend/source/logs/users/uid_<uid>/{all,simon,plots,analysis,api-backend}.jsonl
 *
 * Ensures zero cross-user leakage, automatic internal path/salt redaction, fast tail-on-open
 * cursor streaming, and bounded file sizes via flock-protected compaction.
 */
class UserActivityLogger {
    const MAX_FILE_BYTES = 2097152; // 2 MB compaction threshold (~5,000 entries)
    const RETAIN_LINES_ON_COMPACT = 2500;

    /** @var string */
    protected $logsRootDir;

    /** @var string */
    protected $usersLogsDir;

    /** @var array<int, string> */
    protected $sensitivePrefixes = [];

    /** @var string */
    protected $salt = '';

    /** @var \DateTimeZone */
    protected $localTz;

    /**
     * Ordered user-facing tabs -> file slugs.
     * @var array<string, string>
     */
    protected static $userTabs = [
        'All Activity' => 'all',
        'SIMON' => 'simon',
        'Plots & Discovery' => 'plots',
        'Analysis' => 'analysis',
        'Workspace & API' => 'api-backend',
    ];

    /**
     * Canonical display channel label for each slug.
     * @var array<string, string>
     */
    protected static $slugToChannelLabel = [
        'all' => 'All Activity',
        'simon' => 'SIMON',
        'plots' => 'Plots & Discovery',
        'analysis' => 'Analysis',
        'api-backend' => 'Workspace & API',
    ];

    public function __construct(Config $config) {
        $baseLogs = realpath(dirname(__DIR__, 2) . '/source/logs');
        if ($baseLogs === false || $baseLogs === '') {
            $baseLogs = dirname(__DIR__, 2) . '/source/logs';
        }
        $this->logsRootDir = rtrim($baseLogs, '/');
        $this->usersLogsDir = $this->logsRootDir . '/users';

        $saltVal = (string) ($config->get('default.salt') ?? '');
        $this->salt = trim($saltVal);

        $dataPath = (string) ($config->get('default.storage.local.data_path') ?? '');
        if ($dataPath !== '') {
            $this->sensitivePrefixes[] = rtrim($dataPath, '/');
        }
        $backendRoot = realpath(dirname(__DIR__, 4));
        if ($backendRoot !== false && $backendRoot !== '') {
            $this->sensitivePrefixes[] = rtrim($backendRoot, '/');
        }
        if ($this->salt !== '') {
            $this->sensitivePrefixes[] = '/tmp/' . $this->salt;
        }

        $tzName = '';
        if (is_readable('/etc/timezone')) {
            $tzName = trim((string) @file_get_contents('/etc/timezone'));
        }
        if ($tzName === '') {
            $tzName = date_default_timezone_get() ?: 'UTC';
        }
        try {
            $this->localTz = new \DateTimeZone($tzName);
        } catch (\Exception $e) {
            $this->localTz = new \DateTimeZone('UTC');
        }
    }

    public static function normalizeKey(string $name): string {
        $norm = strtolower(trim($name));
        $norm = preg_replace('/[^a-z0-9]+/', '-', $norm);
        return trim((string) $norm, '-');
    }

    public static function resolveChannelSlug(string $channel): string {
        $norm = self::normalizeKey($channel);
        switch ($norm) {
            case 'all':
            case 'all-activity':
                return 'all';
            case 'simon':
            case 'cron':
                return 'simon';
            case 'plots':
            case 'plots-discovery':
            case 'discovery':
                return 'plots';
            case 'analysis':
                return 'analysis';
            case 'api-backend':
            case 'workspace-api':
            case 'workspace':
            case 'api':
            case 'backend':
            default:
                return 'api-backend';
        }
    }

    public static function normalizeLevel(string $level): string {
        $u = strtoupper(trim($level));
        if ($u === 'OK' || $u === 'DONE' || $u === 'COMPLETED' || $u === 'SUCCESS') {
            return 'SUCCESS';
        }
        if ($u === 'WARNING' || $u === 'WARN') {
            return 'WARN';
        }
        if ($u === 'ERR' || $u === 'FATAL' || $u === 'CRITICAL' || $u === 'ERROR') {
            return 'ERROR';
        }
        return 'INFO';
    }

    /**
     * Strip internal filesystem roots, temp salt directories, user upload subpaths, and auth tokens.
     */
    public function sanitizeText(string $text): string {
        if ($text === '') {
            return '';
        }
        $clean = str_replace(["\r\n", "\r"], ' ', $text);

        if ($this->salt !== '') {
            $clean = str_replace('/tmp/' . $this->salt, '[tmp]', $clean);
            $clean = str_replace($this->salt, '[redacted]', $clean);
        }
        foreach ($this->sensitivePrefixes as $prefix) {
            if ($prefix !== '') {
                $clean = str_replace($prefix . '/', '', $clean);
                $clean = str_replace($prefix, '[storage]', $clean);
            }
        }

        $clean = str_ireplace(['<e2><80><94>', '<e2><80><93>'], '-', (string) $clean);
        $clean = str_ireplace('<c2><b7>', '/', (string) $clean);
        // Redact internal user upload directory layout and temp download paths
        $clean = preg_replace('#/?mnt/projects/[^\s"\']+/#', '', (string) $clean);
        $clean = preg_replace('#\busers/\d+/uploads/(?:queue/\d+/)?#i', '', (string) $clean);
        $clean = preg_replace('#/tmp/[A-Za-z0-9._-]+/(?:downloads|cache)/[^\s"\']*#', '[temp-file]', (string) $clean);
        $clean = preg_replace('/\b(Bearer|X-Token)\s*[:=]?\s*[A-Za-z0-9._~+\/-]{8,}/i', '$1 [redacted]', (string) $clean);

        return trim((string) preg_replace('/\s{2,}/', ' ', (string) $clean));
    }

    /**
     * Record a structured scientific/workspace event for a specific user ID.
     */
    public function log(
        int $uid,
        string $channel,
        string $level,
        string $message,
        ?string $scope = null,
        ?int $durationMs = null,
        ?string $event = null,
        array $meta = []
    ): void {
        if ($uid <= 0) {
            return;
        }
        $cleanMsg = $this->sanitizeText($message);
        if ($cleanMsg === '') {
            return;
        }

        $slug = self::resolveChannelSlug($channel);
        if ($slug === 'all') {
            $slug = 'api-backend';
        }
        $channelLabel = self::$slugToChannelLabel[$slug] ?? 'Workspace & API';
        $normLevel = self::normalizeLevel($level);
        $cleanScope = ($scope !== null && trim($scope) !== '') ? $this->sanitizeText($scope) : null;

        $nowFloat = microtime(true);
        $dt = \DateTimeImmutable::createFromFormat('U', (string) ((int) $nowFloat));
        $tsFormatted = ($dt !== false)
            ? $dt->setTimezone($this->localTz)->format('Y-m-d H:i:s')
            : date('Y-m-d H:i:s', (int) $nowFloat);
        $record = [
            'ts' => $tsFormatted,
            'epoch_ms' => (int) round($nowFloat * 1000),
            'level' => $normLevel,
            'channel' => $channelLabel,
            'scope' => $cleanScope,
            'event' => $event,
            'message' => $cleanMsg,
            'duration_ms' => ($durationMs !== null && $durationMs >= 0) ? (int) $durationMs : null,
        ];
        if (!empty($meta)) {
            $record['meta'] = $meta;
        }

        $jsonLine = json_encode($record, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if ($jsonLine === false) {
            return;
        }

        $userDir = $this->ensureUserLogDir($uid);
        if ($userDir === null) {
            return;
        }

        $this->appendJsonLine($userDir . '/' . $slug . '.jsonl', $jsonLine);
        $this->appendJsonLine($userDir . '/all.jsonl', $jsonLine);
    }

    /**
     * Format a human-readable single-line terminal string for backwards-compatible `content` & clipboard/export.
     */
    public static function formatEntryContent(array $entry, bool $includeChannel = false): string {
        $ts = isset($entry['ts']) ? (string) $entry['ts'] : '';
        $shortTime = strlen($ts) >= 19 ? substr($ts, 11, 8) : $ts;
        $lvl = isset($entry['level']) ? strtoupper((string) $entry['level']) : 'INFO';
        $lvlTag = ($lvl === 'SUCCESS') ? 'OK' : (($lvl === 'ERROR') ? 'ERR' : $lvl);

        $parts = [];
        if ($shortTime !== '') {
            $parts[] = '[' . $shortTime . ']';
        }
        $parts[] = '[' . $lvlTag . ']';
        if ($includeChannel && !empty($entry['channel'])) {
            $parts[] = '[' . $entry['channel'] . ']';
        }
        if (!empty($entry['scope'])) {
            $parts[] = '[' . $entry['scope'] . ']';
        }
        $parts[] = isset($entry['message']) ? (string) $entry['message'] : '';

        if (isset($entry['duration_ms']) && is_numeric($entry['duration_ms']) && (int) $entry['duration_ms'] >= 0) {
            $ms = (int) $entry['duration_ms'];
            $durTxt = $ms >= 1000 ? sprintf('%.2fs', $ms / 1000.0) : ($ms . 'ms');
            $parts[] = '(' . $durTxt . ')';
        }

        return trim(implode(' ', $parts));
    }

    /**
     * Read live per-user isolated tabs with tail-on-first-open + monotonic line cursors.
     */
    public function readUserTabs(
        int $uid,
        array $rawCursors = [],
        ?array $requestedTypes = null,
        int $initialTail = 200,
        int $maxBatch = 400
    ): array {
        $normalizedCursors = [];
        foreach ($rawCursors as $k => $v) {
            $nk = self::normalizeKey((string) $k);
            if ($nk !== '') {
                $normalizedCursors[$nk] = is_numeric($v) ? (int) $v : -1;
            }
        }
        // Alias legacy tab keys if sent by older clients
        if (isset($normalizedCursors['plots']) && !isset($normalizedCursors['plots-discovery'])) {
            $normalizedCursors['plots-discovery'] = $normalizedCursors['plots'];
        }
        if (isset($normalizedCursors['api-backend']) && !isset($normalizedCursors['workspace-api'])) {
            $normalizedCursors['workspace-api'] = $normalizedCursors['api-backend'];
        }

        $logs = [];
        $cursors = [];
        $resets = [];
        $userDir = $this->usersLogsDir . '/uid_' . $uid;

        foreach (self::$userTabs as $tabLabel => $slug) {
            $normTab = self::normalizeKey($tabLabel);
            if ($requestedTypes !== null && !isset($requestedTypes[$normTab]) && !isset($requestedTypes[$slug])) {
                continue;
            }

            $reqCursor = array_key_exists($normTab, $normalizedCursors)
                ? $normalizedCursors[$normTab]
                : (array_key_exists($slug, $normalizedCursors) ? $normalizedCursors[$slug] : null);

            $filePath = $userDir . '/' . $slug . '.jsonl';
            $includeChannelInText = ($slug === 'all');
            list($items, $nextCursor, $wasReset) = $this->readJsonlStream(
                $filePath,
                $reqCursor,
                $initialTail,
                $maxBatch,
                $includeChannelInText
            );

            $logs[$tabLabel] = $items;
            $cursors[$tabLabel] = $nextCursor;
            $resets[$tabLabel] = $wasReset;
        }

        return [
            'logs' => $logs,
            'cursors' => $cursors,
            'resets' => $resets,
        ];
    }

    /**
     * Admin-only System Diagnostics reader (tails sanitized system log files from the end on initial open).
     */
    public function readSystemTabs(
        array $rawCursors = [],
        ?array $requestedTypes = null,
        int $initialTail = 200,
        int $maxBatch = 400
    ): array {
        $normalizedCursors = [];
        foreach ($rawCursors as $k => $v) {
            $nk = self::normalizeKey((string) $k);
            if ($nk !== '') {
                $normalizedCursors[$nk] = is_numeric($v) ? (int) $v : -1;
            }
        }

        $systemFiles = [
            'SIMON System' => '/var/log/pandora-cron.log',
            'Plots Workers' => $this->logsRootDir . '/pandora-plots.log',
            'Analysis Workers' => $this->logsRootDir . '/pandora-analysis.log',
            'API Backend System' => $this->logsRootDir . '/pandora.log',
        ];

        $logs = [];
        $cursors = [];
        $resets = [];

        foreach ($systemFiles as $tabLabel => $path) {
            $normTab = self::normalizeKey($tabLabel);
            if ($requestedTypes !== null && !isset($requestedTypes[$normTab])) {
                continue;
            }
            $reqCursor = array_key_exists($normTab, $normalizedCursors) ? $normalizedCursors[$normTab] : null;
            list($items, $nextCursor, $wasReset) = $this->readPlainSystemStream(
                $path,
                $tabLabel,
                $reqCursor,
                $initialTail,
                $maxBatch
            );
            $logs[$tabLabel] = $items;
            $cursors[$tabLabel] = $nextCursor;
            $resets[$tabLabel] = $wasReset;
        }

        return [
            'logs' => $logs,
            'cursors' => $cursors,
            'resets' => $resets,
        ];
    }

    /**
     * Read structured SIMON log entries for a specific owned queueID (and optional resampleID).
     */
    public function readQueueLogsForUser(int $ownerUid, ?int $queueID = null, ?int $resampleID = null): string {
        if ($ownerUid <= 0) {
            return '';
        }
        $filePath = $this->usersLogsDir . '/uid_' . $ownerUid . '/simon.jsonl';
        if (!is_file($filePath) || !is_readable($filePath)) {
            return '';
        }
        $fh = @fopen($filePath, 'rb');
        if ($fh === false) {
            return '';
        }
        $matched = [];
        while (($raw = fgets($fh)) !== false) {
            $trimmed = trim($raw);
            if ($trimmed === '') {
                continue;
            }
            $decoded = json_decode($trimmed, true);
            if (!is_array($decoded)) {
                continue;
            }
            $meta = isset($decoded['meta']) && is_array($decoded['meta']) ? $decoded['meta'] : [];
            $scope = isset($decoded['scope']) ? (string) $decoded['scope'] : '';
            $qMatch = ($queueID === null)
                || (isset($meta['queueID']) && (int) $meta['queueID'] === $queueID)
                || (strpos($scope, 'Queue #' . $queueID) !== false);
            $rMatch = ($resampleID === null)
                || (isset($meta['resampleID']) && (int) $meta['resampleID'] === $resampleID)
                || (strpos($scope, 'Split #' . $resampleID) !== false);

            if ($qMatch && $rMatch) {
                $matched[] = self::formatEntryContent($decoded, false);
            }
        }
        fclose($fh);
        return implode("\n", $matched);
    }

    /**
     * Clear the authenticated user's own persisted activity logs (all tabs or one tab).
     */
    public function clearUserLogs(int $uid, ?string $channel = null): void {
        if ($uid <= 0) {
            return;
        }
        $userDir = $this->usersLogsDir . '/uid_' . $uid;
        if (!is_dir($userDir)) {
            return;
        }
        $slugs = array_values(self::$userTabs);
        if ($channel !== null && trim($channel) !== '') {
            $resolved = self::resolveChannelSlug($channel);
            $slugs = [$resolved];
        }
        foreach ($slugs as $slug) {
            $path = $userDir . '/' . $slug . '.jsonl';
            if (is_file($path)) {
                $fh = @fopen($path, 'c+b');
                if ($fh !== false) {
                    if (@flock($fh, LOCK_EX)) {
                        @ftruncate($fh, 0);
                        @fflush($fh);
                        @flock($fh, LOCK_UN);
                    }
                    @fclose($fh);
                }
                @chmod($path, 0660);
            }
        }
        @chmod($userDir, 02770);
        @chmod($this->usersLogsDir, 02770);
    }

    protected function ensureUserLogDir(int $uid): ?string {
        if (!is_dir($this->usersLogsDir)) {
            @mkdir($this->usersLogsDir, 02770, true);
            @chmod($this->usersLogsDir, 02770);
        }

        $userDir = $this->usersLogsDir . '/uid_' . $uid;
        if (!is_dir($userDir)) {
            if (!@mkdir($userDir, 02770, true) && !is_dir($userDir)) {
                return null;
            }
            @chmod($userDir, 02770);
        }
        return $userDir;
    }

    protected function appendJsonLine(string $filePath, string $jsonLine): void {
        $isNew = !file_exists($filePath);
        $fh = @fopen($filePath, 'ab');
        if ($fh === false) {
            return;
        }
        if (@flock($fh, LOCK_EX)) {
            @fwrite($fh, $jsonLine . "\n");
            @fflush($fh);
            @flock($fh, LOCK_UN);
        }
        @fclose($fh);

        if ($isNew) {
            @chmod($filePath, 0660);
        }

        clearstatcache(true, $filePath);
        $size = @filesize($filePath);
        if ($size !== false && $size > self::MAX_FILE_BYTES) {
            $this->compactJsonlFile($filePath);
        }
    }

    protected function compactJsonlFile(string $filePath): void {
        $fh = @fopen($filePath, 'c+b');
        if ($fh === false) {
            return;
        }
        if (!@flock($fh, LOCK_EX)) {
            @fclose($fh);
            return;
        }
        $lines = [];
        @rewind($fh);
        while (($raw = fgets($fh)) !== false) {
            $s = rtrim($raw, "\r\n");
            if ($s !== '') {
                $lines[] = $s;
            }
        }
        if (count($lines) > self::RETAIN_LINES_ON_COMPACT) {
            $kept = array_slice($lines, -self::RETAIN_LINES_ON_COMPACT);
            @ftruncate($fh, 0);
            @rewind($fh);
            @fwrite($fh, implode("\n", $kept) . "\n");
            @fflush($fh);
        }
        @flock($fh, LOCK_UN);
        @fclose($fh);
    }

    protected function readJsonlStream(
        string $filePath,
        ?int $reqCursor,
        int $initialTail,
        int $maxBatch,
        bool $includeChannelInText
    ): array {
        if (!is_file($filePath) || !is_readable($filePath)) {
            $wasReset = ($reqCursor !== null && $reqCursor > 0);
            return [[], 0, $wasReset];
        }
        $fh = @fopen($filePath, 'rb');
        if ($fh === false) {
            return [[], 0, false];
        }
        @flock($fh, LOCK_SH);

        $allLines = [];
        while (($raw = fgets($fh)) !== false) {
            $s = rtrim($raw, "\r\n");
            if ($s !== '') {
                $allLines[] = $s;
            }
        }
        @flock($fh, LOCK_UN);
        @fclose($fh);

        $total = count($allLines);
        $wasReset = false;

        if ($reqCursor === null || $reqCursor < 0) {
            // Initial Terminal open: tail the latest $initialTail entries immediately
            $start = max(0, $total - $initialTail);
            $slice = array_slice($allLines, $start);
            $nextCursor = $total;
        } elseif ($reqCursor > $total) {
            // File was compacted or cleared since last poll
            $wasReset = true;
            $start = max(0, $total - $initialTail);
            $slice = array_slice($allLines, $start);
            $nextCursor = $total;
        } elseif ($reqCursor === $total) {
            $slice = [];
            $nextCursor = $total;
        } else {
            $slice = array_slice($allLines, $reqCursor, $maxBatch);
            $nextCursor = $reqCursor + count($slice);
        }

        $items = [];
        foreach ($slice as $rawJson) {
            $decoded = json_decode($rawJson, true);
            if (is_array($decoded) && isset($decoded['message'])) {
                $content = self::formatEntryContent($decoded, $includeChannelInText);
                $items[] = [
                    'content' => $content,
                    'hash' => md5($rawJson),
                    'ts' => $decoded['ts'] ?? '',
                    'level' => $decoded['level'] ?? 'INFO',
                    'channel' => $decoded['channel'] ?? '',
                    'scope' => $decoded['scope'] ?? null,
                    'event' => $decoded['event'] ?? null,
                    'message' => $decoded['message'],
                    'duration_ms' => $decoded['duration_ms'] ?? null,
                ];
            } else {
                $clean = $this->sanitizeText($rawJson);
                $items[] = [
                    'content' => $clean,
                    'hash' => md5($clean),
                    'level' => 'INFO',
                    'message' => $clean,
                ];
            }
        }

        return [$items, $nextCursor, $wasReset];
    }

    /**
     * Byte-offset cursor reader for large plain-text system logs (never scans an 18 MB file from byte 0).
     */
    protected function readPlainSystemStream(
        string $filePath,
        string $channelLabel,
        ?int $reqByteCursor,
        int $initialTail,
        int $maxBatch
    ): array {
        if (!is_file($filePath) || !is_readable($filePath)) {
            return [[], 0, false];
        }
        clearstatcache(true, $filePath);
        $fileSize = @filesize($filePath);
        if ($fileSize === false || $fileSize <= 0) {
            return [[], 0, ($reqByteCursor !== null && $reqByteCursor > 0)];
        }

        $fh = @fopen($filePath, 'rb');
        if ($fh === false) {
            return [[], 0, false];
        }

        $wasReset = false;
        $rawLines = [];
        $nextCursor = (int) $fileSize;

        if ($reqByteCursor === null || $reqByteCursor < 0 || $reqByteCursor > $fileSize) {
            if ($reqByteCursor !== null && $reqByteCursor > $fileSize) {
                $wasReset = true;
            }
            // Read last ~128 KB chunk from end of file for instant O(1) tail
            $tailWindow = min((int) $fileSize, 131072);
            @fseek($fh, $fileSize - $tailWindow);
            $buf = @fread($fh, $tailWindow);
            if (is_string($buf) && $buf !== '') {
                $split = explode("\n", $buf);
                if ($fileSize > $tailWindow && count($split) > 1) {
                    array_shift($split); // Drop partial first line at chunk boundary
                }
                foreach ($split as $ln) {
                    $s = trim($ln);
                    if ($s !== '') {
                        $rawLines[] = $s;
                    }
                }
                if (count($rawLines) > $initialTail) {
                    $rawLines = array_slice($rawLines, -$initialTail);
                }
            }
            $nextCursor = (int) $fileSize;
        } elseif ($reqByteCursor < $fileSize) {
            @fseek($fh, $reqByteCursor);
            while (($ln = fgets($fh)) !== false) {
                $s = trim($ln);
                if ($s !== '') {
                    $rawLines[] = $s;
                    if (count($rawLines) >= $maxBatch) {
                        break;
                    }
                }
            }
            $pos = @ftell($fh);
            $nextCursor = ($pos !== false) ? (int) $pos : (int) $fileSize;
        } else {
            $nextCursor = (int) $fileSize;
        }

        @fclose($fh);

        $items = [];
        foreach ($rawLines as $ln) {
            // Skip legacy DI constructor/cache/idle-cron noise when displaying system tail
            if (
                strpos($ln, 'constructed []') !== false ||
                strpos($ln, 'Cache directory exists:') !== false ||
                strpos($ln, 'Loading required package: pacman') !== false ||
                strpos($ln, '<pool> Checked-out object') !== false ||
                strpos($ln, '<pool> Make sure to') !== false ||
                strpos($ln, 'Nothing to analyze! Could not detect any queue') !== false ||
                strpos($ln, 'Cannot locate source server file, falling back') !== false ||
                strpos($ln, 'CRON mode: stand-alone') !== false
            ) {
                continue;
            }
            $clean = mb_convert_encoding($this->sanitizeText($ln), 'UTF-8', 'UTF-8');
            if ($clean === '') {
                continue;
            }
            $lvl = 'INFO';
            if (preg_match('/\b(ERROR|FATAL|CRITICAL|Exception|Execution halted)\b/i', $clean)) {
                $lvl = 'ERROR';
            } elseif (preg_match('/\b(WARN|WARNING|Deprecated)\b/i', $clean)) {
                $lvl = 'WARN';
            } elseif (preg_match('/\b(DONE|SUCCESS|completed successfully)\b/i', $clean)) {
                $lvl = 'SUCCESS';
            }
            $items[] = [
                'content' => $clean,
                'hash' => md5($clean),
                'level' => $lvl,
                'channel' => $channelLabel,
                'message' => $clean,
            ];
        }

        return [$items, $nextCursor, $wasReset];
    }
}
