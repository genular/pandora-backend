<?php

namespace PANDORA\Models;

use \PANDORA\System\StudyDesignSchemaService;

/**
 * Normalizes model failure/skip diagnostics and builds live queue progress
 * telemetry by merging planned models_packages with active dataset_resamples,
 * persisted models rows, and worker-emitted progress_json heartbeats.
 */
class TelemetryService {
	/** @var array<string, array{summary: string, hint: string}> */
	private const ERROR_CATALOG = [
		'TIMEOUT' => [
			'summary' => 'Training exceeded the per-model time limit.',
			'hint' => 'Increase the per-model time limit, reduce cross-validation folds or repeats, filter predictors, or use a faster regularized model.',
		],
		'PKG_MISSING' => [
			'summary' => 'A required R modeling package or shared library is not installed.',
			'hint' => 'Use an alternative installed algorithm from the recommended preset, or ask an administrator to install the missing package.',
		],
		'ZERO_VARIANCE' => [
			'summary' => 'One or more predictors have zero or near-zero variance inside training folds.',
			'hint' => 'Enable zv or nzv filtering in preprocessing or exclude constant features before rerunning.',
		],
		'RANK_DEFICIENT' => [
			'summary' => 'Predictors are collinear or outnumber training observations for an unregularized fit.',
			'hint' => 'Switch to a regularized or projection learner (e.g., glmnet, ridge, pls, spls, sda), drop correlated predictors, or apply PCA.',
		],
		'CONVERGENCE' => [
			'summary' => 'Model optimization failed to converge within its iteration budget.',
			'hint' => 'Add center and scale (or YeoJohnson) preprocessing, remove strongly collinear features, or try a regularized variant such as glmnet or bayesglm.',
		],
		'SINGLE_CLASS' => [
			'summary' => 'A training split or resample fold contained fewer than two outcome classes (or zero survival events).',
			'hint' => 'Provide more samples per class, decrease CV fold count, adjust the train/test split ratio, or verify outcome labels.',
		],
		'CLASS_COLLAPSE' => [
			'summary' => 'The learner predicted only a single class or encountered an empty class during resampling.',
			'hint' => 'Consider imbalance sampling (down-sampling or SMOTE), fewer CV folds, or a regularized model less prone to majority-class collapse.',
		],
		'MEMORY' => [
			'summary' => 'Model training ran out of available worker memory.',
			'hint' => 'Reduce feature dimensionality (variance filter, PCA, or feature selection), reduce CV repeats, or drop memory-heavy kernel/ensemble models.',
		],
		'SAVE_FAILED' => [
			'summary' => 'The trained model artifact could not be saved or uploaded to storage.',
			'hint' => 'Check runtime disk space and storage permissions, then resume or retry the task.',
		],
		'UNSUPPORTED' => [
			'summary' => 'The algorithm is incompatible with this cohort outcome type, class count, or missing values.',
			'hint' => 'Add imputation (e.g., medianImpute) if missing values exist, or pick an algorithm supporting your outcome mode and number of classes.',
		],
		'WORKER_CRASH' => [
			'summary' => 'The isolated model worker terminated unexpectedly (native C/C++/Fortran/Java crash).',
			'hint' => 'This crash was isolated so remaining algorithms continued. Verify numeric scaling/imputation or drop this algorithm for the current dataset.',
		],
		'WORKER_INTERRUPTED' => [
			'summary' => 'Execution was interrupted before this model completed (pause, cancel, or worker restart).',
			'hint' => 'Resume the task from the queue monitor to continue running unfinished models.',
		],
		'UNKNOWN' => [
			'summary' => 'Model training failed with an unexpected error.',
			'hint' => 'Inspect the diagnostic excerpt below, verify preprocessing (center, scale, nzv, imputation), or compare against a baseline glmnet run.',
		],
	];

	/** @var array<int, string> */
	private const QUEUE_STATUS_LABELS = [
		0 => 'created',
		1 => 'queued',
		2 => 'canceled',
		3 => 'preparing',
		4 => 'running',
		5 => 'completed',
		6 => 'failed',
		7 => 'paused',
		8 => 'resumed',
	];

	/**
	 * Map an explicit worker error_code or raw R error string into a canonical code.
	 */
	public static function classifyErrorCode(?string $errorCode, ?string $rawError): string {
		if ($errorCode !== null) {
			$normalized = strtoupper(trim($errorCode));
			if ($normalized !== '' && $normalized !== 'UNKNOWN' && isset(self::ERROR_CATALOG[$normalized])) {
				return $normalized;
			}
		}

		$raw = $rawError !== null ? trim($rawError) : '';
		if ($raw === '') {
			return 'UNKNOWN';
		}

		$patterns = [
			'TIMEOUT' => '/elapsed time limit|reached elapsed time|cpu time limit|timed?\s*out|\btimeout\b|withTimeout|TimeoutException/i',
			'PKG_MISSING' => '/there is no package called|package\s+[\'"`]?[\w.]+[\'"`]?\s+(?:is\s+not\s+installed|is\s+required)|required\s+packages?\b.*\bmissing|could not find function|cannot open shared object/i',
			'MEMORY' => '/cannot allocate vector|out of memory|\boom\b|memory exhausted|memory ceiling|std::bad_alloc|cannot allocate memory|killed by signal 9|\bsigkill\b|exit 137/i',
			'WORKER_CRASH' => '/worker[\s_-]*crash|segmentation fault|\bsigsegv\b|\bsigabrt\b|\bsigill\b|\bsigbus\b|\bsigfpe\b|native\s+.*crash|exit 139|exit 134/i',
			'WORKER_INTERRUPTED' => '/worker[\s_-]*interrupted|interrupted by user|stop flag|cooperative pause|\bSIGTERM\b|\bSIGINT\b|orphaned running|stale worker|aborted before completion/i',
			'SINGLE_CLASS' => '/only one class|single class|requires at least two (?:classes|levels)|fewer than 2 (?:classes|levels)|at least 2 factor levels|less than two groups|need two or more classes|zero events|no survival events/i',
			'CLASS_COLLAPSE' => '/predicted only (?:one|a single) class|constant predictions?|all predictions? are (?:identical|equal|na)|zero variance in predicted|only one level in (?:predicted|reference)|empty class|too few (?:samples|observations) in (?:class|group)|some group is too small|group\s+\S+\s+is\s+empty/i',
			'ZERO_VARIANCE' => '/zero[- ]variance|near[- ]zero variance|variables? (?:are|is) constant|constant within groups|cannot rescale a constant\/zero column|sd\s*==\s*0|standard deviation is zero|no non-constant/i',
			'RANK_DEFICIENT' => '/rank[- ]deficient|singular(?:\s+matrix|\s+fit|\s+covariance|\s+hessian|ity)|system is (?:computationally |exactly )?singular|not positive definite|leading minor of order \d+ is not positive|\bcollinear|more (?:variables|features|predictors) than (?:observations|samples)|lapack routine dgesv|chol\.default/i',
			'CONVERGENCE' => '/did not converge|failed to converge|failure to converge|convergence (?:failure|error|not reached|code)|max(?:imum)? iterations? reached|iteration limit|glm\.fit.*converge|inner loop.*cannot correct/i',
			'SAVE_FAILED' => '/saveRDS|failed to save|upload.*failed|cannot open the connection.*(?:\.rds|\.rda|\.gz)|no space left on device|disk full|permission denied/i',
			'UNSUPPORTED' => '/two[- ]class only|not supported for (?:multiclass|multi-class|regression|survival)|only supports (?:binary|two-class|regression|survival)|multiclass not supported|incompatible outcome|missing values? (?:in object|not allowed|not permitted)|na\/nan\/inf in/i',
		];

		foreach ($patterns as $code => $regex) {
			if (preg_match($regex, $raw) === 1) {
				return $code;
			}
		}

		return 'UNKNOWN';
	}

	/**
	 * Produce user-friendly diagnostic copy and a path-sanitized raw excerpt.
	 *
	 * @return array{errorCode: string, errorSummary: string, remediationHint: string, rawError: string}
	 */
	public static function describeError(string $code, ?string $rawError): array {
		$resolvedCode = self::classifyErrorCode($code, $rawError);
		$entry = self::ERROR_CATALOG[$resolvedCode] ?? self::ERROR_CATALOG['UNKNOWN'];

		return [
			'errorCode' => $resolvedCode,
			'errorSummary' => $entry['summary'],
			'remediationHint' => $entry['hint'],
			'rawError' => self::sanitizePaths($rawError, 500),
		];
	}

	/**
	 * Strip absolute UNIX filesystem paths and truncate raw worker error text.
	 */
	public static function sanitizePaths(?string $rawError, int $maxLength = 500): string {
		if ($rawError === null) {
			return '';
		}
		$text = trim((string) preg_replace('/\s+/', ' ', $rawError));
		if ($text === '') {
			return '';
		}

		// Mask known UNIX root prefixes (e.g., /mnt/..., /var/www/..., /tmp/...)
		$text = (string) preg_replace(
			'#(?<![A-Za-z0-9_:/])/(?:mnt|var|tmp|home|usr|opt|etc|root|srv|app|data|proc|run|lib|lib64|private)(?:/[^\s\'"`),;:\]]*)*#',
			'[path]',
			$text
		);
		// Mask remaining deep absolute UNIX paths while sparing URLs (://) and inline ratios (NA/NaN/Inf)
		$text = (string) preg_replace(
			'#(?<![A-Za-z0-9_:/])(?:/[A-Za-z0-9._-]+){3,}#',
			'[path]',
			$text
		);

		if ($maxLength > 0) {
			if (function_exists('mb_strlen') && function_exists('mb_substr')) {
				if (mb_strlen($text, 'UTF-8') > $maxLength) {
					return mb_substr($text, 0, $maxLength, 'UTF-8') . '...';
				}
			} elseif (strlen($text) > $maxLength) {
				return substr($text, 0, $maxLength) . '...';
			}
		}

		return $text;
	}

	/**
	 * Build a compact progress summary from dataset_queue.progress_json (string or decoded array).
	 *
	 * @param mixed $rawProgress
	 * @return array<string, mixed>|null
	 */
	public static function summarizeProgressJson($rawProgress): ?array {
		$progress = null;
		if (is_array($rawProgress)) {
			$progress = $rawProgress;
		} elseif (is_string($rawProgress) && trim($rawProgress) !== '') {
			$decoded = json_decode($rawProgress, true);
			if (is_array($decoded)) {
				$progress = $decoded;
			}
		}

		if ($progress === null) {
			return null;
		}

		$active = isset($progress['active']) && is_array($progress['active']) ? $progress['active'] : null;
		$activeModelLabel = null;
		$activeStage = null;
		if ($active !== null) {
			$lbl = $active['label'] ?? ($active['modelLabel'] ?? ($active['internalId'] ?? ($active['internal_id'] ?? ($active['modelName'] ?? null))));
			if (is_scalar($lbl) && trim((string) $lbl) !== '') {
				$activeModelLabel = trim((string) $lbl);
			}
			$stg = $active['stage'] ?? null;
			if (is_scalar($stg) && trim((string) $stg) !== '') {
				$activeStage = trim((string) $stg);
			}
		}

		$etaRaw = $progress['etaMs'] ?? ($progress['eta_ms'] ?? null);
		$etaMs = (is_numeric($etaRaw) && (float) $etaRaw >= 0.0) ? (int) round((float) $etaRaw) : null;

		$hbRaw = $progress['heartbeatAt'] ?? ($progress['heartbeat_at'] ?? ($progress['updatedAt'] ?? ($progress['updated_at'] ?? null)));
		$heartbeatAt = (is_scalar($hbRaw) && trim((string) $hbRaw) !== '') ? trim((string) $hbRaw) : null;

		if ($activeModelLabel === null && $activeStage === null && $etaMs === null && $heartbeatAt === null) {
			return null;
		}

		return [
			'activeModelLabel' => $activeModelLabel,
			'activeStage' => $activeStage,
			'etaMs' => $etaMs,
			'heartbeatAt' => $heartbeatAt,
		];
	}

	/**
	 * Resolve configured cron worker slot capacity in priority order:
	 * 1. PANDORA_CRON_SLOTS env
	 * 2. <runtime>/worker_pool.json (cron_slots)
	 * 3. Count of /etc/cron.d/pandora* (or /etc/cron.d/genular) run_slot.sh entries
	 * 4. Fallback max(1, $activeLeases)
	 */
	public static function resolveConfiguredCronSlots(int $activeLeases = 0): int {
		$rawEnv = getenv('PANDORA_CRON_SLOTS');
		if (!is_string($rawEnv) || trim($rawEnv) === '') {
			$rawEnv = (isset($_SERVER['PANDORA_CRON_SLOTS']) && is_string($_SERVER['PANDORA_CRON_SLOTS']))
				? $_SERVER['PANDORA_CRON_SLOTS']
				: '';
		}
		$trimmedEnv = trim($rawEnv);
		if ($trimmedEnv !== '' && ctype_digit($trimmedEnv) && (int) $trimmedEnv >= 1) {
			return min(64, (int) $trimmedEnv);
		}

		try {
			$manifestPath = \PANDORA\Helpers\Helpers::resolveRuntimePath(null) . '/worker_pool.json';
			if (!is_link($manifestPath) && is_file($manifestPath) && is_readable($manifestPath)) {
				$rawJson = @file_get_contents($manifestPath);
				if (is_string($rawJson) && trim($rawJson) !== '') {
					$decoded = json_decode($rawJson, true);
					if (is_array($decoded) && isset($decoded['cron_slots']) && is_numeric($decoded['cron_slots']) && (int) $decoded['cron_slots'] >= 1) {
						return min(64, (int) $decoded['cron_slots']);
					}
				}
			}
		} catch (\Throwable $ignored) {
		}

		$countRunSlotEntries = static function (array $cronFiles): int {
			$count = 0;
			foreach ($cronFiles as $cf) {
				if (!is_string($cf) || $cf === '' || is_link($cf) || !is_file($cf) || !is_readable($cf)) {
					continue;
				}
				$bn = basename($cf);
				if (strpos($bn, '.dpkg-') !== false || substr($bn, -4) === '.bak' || substr($bn, -1) === '~') {
					continue;
				}
				$lines = @file($cf, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
				if (!is_array($lines)) {
					continue;
				}
				foreach ($lines as $line) {
					$t = ltrim((string) $line);
					if ($t === '' || $t[0] === '#') {
						continue;
					}
					if (preg_match('/\brun_slot\.sh\b/', $t) === 1) {
						$count++;
					}
				}
			}
			return $count;
		};

		$pandoraCronFiles = glob('/etc/cron.d/pandora*') ?: [];
		$slotEntries = $countRunSlotEntries($pandoraCronFiles);
		if ($slotEntries === 0 && is_file('/etc/cron.d/genular')) {
			$slotEntries = $countRunSlotEntries(['/etc/cron.d/genular']);
		}
		if ($slotEntries >= 1) {
			return min(64, $slotEntries);
		}

		return max(1, $activeLeases);
	}

	/**
	 * Build a privacy-safe server queue position map indexed by queue ID for all active queues (status IN 1, 3, 4, 8).
	 * Zero cross-user usernames, dataset names, or UIDs are exposed in the returned entries.
	 *
	 * @return array<int, array{
	 *   isClaimed: bool,
	 *   queuePosition: ?int,
	 *   aheadCount: int,
	 *   activeLeases: int,
	 *   configuredSlots: int,
	 *   waitingQueuesTotal: int
	 * }>
	 */
	public static function buildServerQueueMap(\PDO $pdo): array {
		$snapshot = self::buildServerQueueSnapshot($pdo);
		return $snapshot['queues'];
	}

	/**
	 * Internal server queue snapshot including server-wide staleness signals.
	 *
	 * @return array{
	 *   queues: array<int, array{isClaimed: bool, queuePosition: ?int, aheadCount: int, activeLeases: int, configuredSlots: int, waitingQueuesTotal: int}>,
	 *   activeLeases: int,
	 *   configuredSlots: int,
	 *   waitingQueuesTotal: int,
	 *   oldestWaitingAgeSec: int,
	 *   hasRecentServerHeartbeat: bool
	 * }
	 */
	private static function buildServerQueueSnapshot(\PDO $pdo): array {
		StudyDesignSchemaService::ensureSchema($pdo);

		$activeRows = [];
		try {
			$stmt = $pdo->query(
				"SELECT id, uid, status, claimed_by, claimed_at, heartbeat_at, lease_expires_at,
				        (claimed_by IS NOT NULL AND TRIM(claimed_by) <> '' AND (lease_expires_at IS NULL OR lease_expires_at >= NOW())) AS is_claimed,
				        GREATEST(0, TIMESTAMPDIFF(SECOND, COALESCE(updated, created), NOW())) AS wait_age_sec
				 FROM dataset_queue
				 WHERE status IN (1, 3, 4, 8)
				 ORDER BY id ASC"
			);
			if ($stmt !== false) {
				$activeRows = $stmt->fetchAll(\PDO::FETCH_ASSOC) ?: [];
			}
		} catch (\Throwable $e) {
			try {
				$fallbackStmt = $pdo->query(
					"SELECT id, uid, status,
					        0 AS is_claimed,
					        GREATEST(0, TIMESTAMPDIFF(SECOND, COALESCE(updated, created), NOW())) AS wait_age_sec
					 FROM dataset_queue
					 WHERE status IN (1, 3, 4, 8)
					 ORDER BY id ASC"
				);
				if ($fallbackStmt !== false) {
					$activeRows = $fallbackStmt->fetchAll(\PDO::FETCH_ASSOC) ?: [];
				}
			} catch (\Throwable $ignored) {
				$activeRows = [];
			}
		}

		if (count($activeRows) === 0) {
			return [
				'queues' => [],
				'activeLeases' => 0,
				'configuredSlots' => self::resolveConfiguredCronSlots(0),
				'waitingQueuesTotal' => 0,
				'oldestWaitingAgeSec' => 0,
				'hasRecentServerHeartbeat' => true,
			];
		}

		$activeLeases = 0;
		$userActiveLeases = [];
		$claimedIds = [];
		$waitingRows = [];
		$waitingUids = [];
		$oldestWaitingAgeSec = 0;

		foreach ($activeRows as $r) {
			$qid = (int) ($r['id'] ?? 0);
			$uid = (int) ($r['uid'] ?? 0);
			if ($qid <= 0) {
				continue;
			}
			$isClaimed = !empty($r['is_claimed']);
			if ($isClaimed) {
				$activeLeases++;
				$userActiveLeases[$uid] = ($userActiveLeases[$uid] ?? 0) + 1;
				$claimedIds[] = $qid;
			} else {
				$waitAge = isset($r['wait_age_sec']) && is_numeric($r['wait_age_sec']) ? max(0, (int) $r['wait_age_sec']) : 0;
				if ($waitAge > $oldestWaitingAgeSec) {
					$oldestWaitingAgeSec = $waitAge;
				}
				$waitingUids[$uid] = $uid;
				$waitingRows[] = [
					'id' => $qid,
					'uid' => $uid,
				];
			}
		}

		$lastServedByUid = [];
		if (count($waitingUids) > 0) {
			$uidList = array_values($waitingUids);
			$inPh = implode(',', array_fill(0, count($uidList), '?'));
			try {
				$lsStmt = $pdo->prepare(
					"SELECT uid,
					        MAX(COALESCE(heartbeat_at, claimed_at, CASE WHEN status IN (4, 5, 6, 7) THEN updated ELSE NULL END)) AS last_served
					 FROM dataset_queue
					 WHERE uid IN ($inPh)
					 GROUP BY uid"
				);
				$lsStmt->execute($uidList);
				foreach ($lsStmt->fetchAll(\PDO::FETCH_ASSOC) ?: [] as $lsRow) {
					$lu = (int) ($lsRow['uid'] ?? 0);
					$lv = isset($lsRow['last_served']) && is_string($lsRow['last_served']) && trim($lsRow['last_served']) !== ''
						? trim($lsRow['last_served'])
						: null;
					if ($lu > 0 && $lv !== null) {
						$lastServedByUid[$lu] = $lv;
					}
				}
			} catch (\Throwable $ignored) {
			}
		}

		// Fair round-robin comparator matching cron/functions/database.R:
		// (user_active_leases ASC, COALESCE(user_last_served, '1970-01-01 00:00:00') ASC, id ASC)
		usort($waitingRows, static function (array $a, array $b) use ($userActiveLeases, $lastServedByUid): int {
			$aLeases = $userActiveLeases[$a['uid']] ?? 0;
			$bLeases = $userActiveLeases[$b['uid']] ?? 0;
			if ($aLeases !== $bLeases) {
				return $aLeases <=> $bLeases;
			}
			$aLast = $lastServedByUid[$a['uid']] ?? '1970-01-01 00:00:00';
			$bLast = $lastServedByUid[$b['uid']] ?? '1970-01-01 00:00:00';
			if ($aLast !== $bLast) {
				return strcmp($aLast, $bLast);
			}
			return $a['id'] <=> $b['id'];
		});

		$waitingQueuesTotal = count($waitingRows);
		$configuredSlots = self::resolveConfiguredCronSlots($activeLeases);
		$queuesMap = [];

		foreach ($claimedIds as $cid) {
			$queuesMap[$cid] = [
				'isClaimed' => true,
				'queuePosition' => null,
				'aheadCount' => 0,
				'activeLeases' => $activeLeases,
				'configuredSlots' => $configuredSlots,
				'waitingQueuesTotal' => $waitingQueuesTotal,
			];
		}

		foreach ($waitingRows as $idx => $wRow) {
			$pos = $idx + 1;
			$queuesMap[$wRow['id']] = [
				'isClaimed' => false,
				'queuePosition' => $pos,
				'aheadCount' => $pos - 1,
				'activeLeases' => $activeLeases,
				'configuredSlots' => $configuredSlots,
				'waitingQueuesTotal' => $waitingQueuesTotal,
			];
		}

		$hasRecentServerHeartbeat = ($activeLeases > 0);
		if (!$hasRecentServerHeartbeat && $oldestWaitingAgeSec > 180) {
			try {
				$hbStmt = $pdo->query(
					"SELECT MIN(TIMESTAMPDIFF(SECOND, ts, NOW())) AS min_age_sec
					 FROM (
					     SELECT MAX(COALESCE(heartbeat_at, claimed_at, CASE WHEN status IN (4, 5, 6) THEN updated ELSE NULL END)) AS ts
					     FROM dataset_queue
					     UNION ALL
					     SELECT MAX(COALESCE(updated, started_at, created)) AS ts
					     FROM models
					 ) AS recent_activity
					 WHERE ts IS NOT NULL"
				);
				$minAge = $hbStmt !== false ? $hbStmt->fetchColumn() : false;
				if ($minAge !== false && $minAge !== null && is_numeric($minAge) && (int) $minAge <= 180) {
					$hasRecentServerHeartbeat = true;
				}
			} catch (\Throwable $ignored) {
			}
		}

		return [
			'queues' => $queuesMap,
			'activeLeases' => $activeLeases,
			'configuredSlots' => $configuredSlots,
			'waitingQueuesTotal' => $waitingQueuesTotal,
			'oldestWaitingAgeSec' => $oldestWaitingAgeSec,
			'hasRecentServerHeartbeat' => $hasRecentServerHeartbeat,
		];
	}

	/**
	 * Build full queue telemetry including planned-vs-actual model execution matrix,
	 * normalized failure diagnostics, live elapsed timing, ETA, and heartbeat staleness.
	 *
	 * @return array<string, mixed>|null
	 */
	public static function getQueueTelemetry(\PDO $pdo, int $queueId, bool $includeModels = true): ?array {
		if ($queueId <= 0) {
			return null;
		}

		StudyDesignSchemaService::ensureSchema($pdo);

		$queue = false;
		try {
			$qStmt = $pdo->prepare(
				"SELECT id, uid, ufid, name, status, processing_time, progress_json, packages, selectedOptions,
				        claimed_by, claimed_at, heartbeat_at AS lease_heartbeat_at, lease_expires_at,
				        UNIX_TIMESTAMP(heartbeat_at) AS lease_heartbeat_ts,
				        UNIX_TIMESTAMP(lease_expires_at) AS lease_expires_ts,
				        (claimed_by IS NOT NULL AND TRIM(claimed_by) <> '' AND (lease_expires_at IS NULL OR lease_expires_at >= NOW())) AS is_actively_claimed,
				        created, updated,
				        NOW() AS db_now,
				        UNIX_TIMESTAMP(NOW()) AS db_now_ts,
				        UNIX_TIMESTAMP(updated) AS updated_ts
				 FROM dataset_queue
				 WHERE id = :qid
				 LIMIT 1"
			);
			$qStmt->execute([':qid' => $queueId]);
			$queue = $qStmt->fetch(\PDO::FETCH_ASSOC);
		} catch (\Throwable $e) {
			$qStmt = $pdo->prepare(
				"SELECT id, uid, ufid, name, status, processing_time, progress_json, packages, selectedOptions,
				        created, updated,
				        NOW() AS db_now,
				        UNIX_TIMESTAMP(NOW()) AS db_now_ts,
				        UNIX_TIMESTAMP(updated) AS updated_ts
				 FROM dataset_queue
				 WHERE id = :qid
				 LIMIT 1"
			);
			$qStmt->execute([':qid' => $queueId]);
			$queue = $qStmt->fetch(\PDO::FETCH_ASSOC);
		}
		if (!is_array($queue)) {
			return null;
		}

		$queueStatus = isset($queue['status']) ? (int) $queue['status'] : 0;
		$dbNowTs = isset($queue['db_now_ts']) && is_numeric($queue['db_now_ts']) ? (int) $queue['db_now_ts'] : time();
		$queueUpdatedTs = isset($queue['updated_ts']) && is_numeric($queue['updated_ts']) ? (int) $queue['updated_ts'] : null;

		// Parse planned packages [{ packageID, serverGroup }]
		$rawPackages = json_decode((string) ($queue['packages'] ?? ''), true);
		$plannedEntries = [];
		$pkgIdSet = [];
		if (is_array($rawPackages)) {
			foreach ($rawPackages as $entry) {
				if (is_array($entry)) {
					$pid = isset($entry['packageID']) ? (int) $entry['packageID'] : (int) ($entry['packageId'] ?? 0);
					$sg = isset($entry['serverGroup']) && is_numeric($entry['serverGroup']) ? (int) $entry['serverGroup'] : null;
				} else {
					$pid = (int) $entry;
					$sg = null;
				}
				if ($pid > 0 && !isset($pkgIdSet[$pid])) {
					$pkgIdSet[$pid] = true;
					$plannedEntries[] = ['packageId' => $pid, 'serverGroup' => $sg];
				}
			}
		}

		// Parse queue selectedOptions
		$queueOpts = json_decode((string) ($queue['selectedOptions'] ?? ''), true);
		if (!is_array($queueOpts)) {
			$queueOpts = [];
		}

		$outcomeMode = isset($queueOpts['outcomeMode']) && is_scalar($queueOpts['outcomeMode'])
			? strtolower(trim((string) $queueOpts['outcomeMode']))
			: 'classification';
		if (!in_array($outcomeMode, ['classification', 'regression', 'survival'], true)) {
			$outcomeMode = 'classification';
		}

		$queueOutcomeLabel = self::extractColumnLabel($queueOpts['outcome'] ?? null);
		$groupColumn = self::extractColumnLabel($queueOpts['groupColumn'] ?? null);
		$batchColumn = self::extractColumnLabel($queueOpts['batchColumn'] ?? null);
		$batchAdjustMethod = isset($queueOpts['batchAdjustMethod']) && is_scalar($queueOpts['batchAdjustMethod']) && trim((string) $queueOpts['batchAdjustMethod']) !== ''
			? trim((string) $queueOpts['batchAdjustMethod'])
			: 'none';
		$timeSeriesDate = self::extractColumnLabel($queueOpts['timeSeriesDate'] ?? ($queueOpts['time_series'] ?? null));
		$cvConfig = (isset($queueOpts['cvConfig']) && is_array($queueOpts['cvConfig'])) ? $queueOpts['cvConfig'] : null;
		$permuteLabels = !empty($queueOpts['permuteLabels']);

		$residualizeCovariates = [];
		if (isset($queueOpts['residualizeCovariates']) && is_array($queueOpts['residualizeCovariates'])) {
			foreach ($queueOpts['residualizeCovariates'] as $cov) {
				$covLbl = self::extractColumnLabel($cov);
				if ($covLbl !== null) {
					$residualizeCovariates[] = $covLbl;
				}
			}
		}

		$partitionSplit = isset($queueOpts['partitionSplit']) && is_numeric($queueOpts['partitionSplit'])
			? (int) $queueOpts['partitionSplit']
			: null;
		$imbalanceSampling = isset($queueOpts['imbalanceSampling']) && is_scalar($queueOpts['imbalanceSampling']) && trim((string) $queueOpts['imbalanceSampling']) !== ''
			? trim((string) $queueOpts['imbalanceSampling'])
			: 'none';
		$preProcess = [];
		if (isset($queueOpts['preProcess']) && is_array($queueOpts['preProcess'])) {
			foreach ($queueOpts['preProcess'] as $pp) {
				if (is_string($pp) && trim($pp) !== '') {
					$preProcess[] = trim($pp);
				}
			}
		}

		// Load header remapped => original map from source file (for fallback outcomeLabel resolution)
		$headerMap = [];
		$sourceUfid = isset($queue['ufid']) && is_numeric($queue['ufid']) ? (int) $queue['ufid'] : 0;
		if ($sourceUfid > 0) {
			$headerMap = self::loadFileHeaderMap($pdo, $sourceUfid);
		}

		// Fetch active dataset_resamples
		$rStmt = $pdo->prepare(
			"SELECT id, ufid, data_source, parent_resample_id, status,
			        samples_total, samples_training, samples_testing, features_total,
			        problemType, group_column, batch_column, batch_method, time_column,
			        selectedOptions, processing_time, error, created, updated
			 FROM dataset_resamples
			 WHERE dqid = :qid AND status != 1 AND data_source != 2
			 ORDER BY data_source ASC, id ASC"
		);
		$rStmt->execute([':qid' => $queueId]);
		$resampleRows = $rStmt->fetchAll(\PDO::FETCH_ASSOC);
		if (!is_array($resampleRows)) {
			$resampleRows = [];
		}

		$resampleIds = [];
		$maxModelTimeLimitSec = 300;
		$decodedResampleOpts = [];
		foreach ($resampleRows as $rRow) {
			$rid = (int) $rRow['id'];
			$resampleIds[] = $rid;
			$rOpts = json_decode((string) ($rRow['selectedOptions'] ?? ''), true);
			if (!is_array($rOpts)) {
				$rOpts = [];
			}
			$decodedResampleOpts[$rid] = $rOpts;
			if (isset($rOpts['modelProcessingTimeLimit']) && is_numeric($rOpts['modelProcessingTimeLimit'])) {
				$limitSec = (int) round((float) $rOpts['modelProcessingTimeLimit']);
				if ($limitSec > $maxModelTimeLimitSec) {
					$maxModelTimeLimitSec = $limitSec;
				}
			}
		}

		// Fetch persisted model rows for active resamples
		$modelsByResampleAndMpid = [];
		$extraMpidsByResample = [];
		if (count($resampleIds) > 0) {
			$inPlaceholders = implode(',', array_fill(0, count($resampleIds), '?'));
			$mStmt = $pdo->prepare(
				"SELECT id, drid, mpid, ufid, status, stage, error_code, error,
				        attempt_count, last_exit_code, peak_rss_mb,
				        started_at, UNIX_TIMESTAMP(started_at) AS started_at_ts,
				        training_time, processing_time,
				        created, updated, UNIX_TIMESTAMP(updated) AS updated_ts
				 FROM models
				 WHERE drid IN (" . $inPlaceholders . ")
				 ORDER BY id ASC"
			);
			$mStmt->execute($resampleIds);
			$modelRows = $mStmt->fetchAll(\PDO::FETCH_ASSOC) ?: [];
			foreach ($modelRows as $mRow) {
				$drid = (int) $mRow['drid'];
				$mpid = (int) $mRow['mpid'];
				$modelsByResampleAndMpid[$drid][$mpid] = $mRow;
				if ($mpid > 0 && !isset($pkgIdSet[$mpid])) {
					$pkgIdSet[$mpid] = true;
					$extraMpidsByResample[$drid][$mpid] = $mpid;
				}
			}
		}

		// Load labels/internal_ids for all referenced package IDs
		$pkgMetaById = [];
		$allPkgIds = array_keys($pkgIdSet);
		if (count($allPkgIds) > 0) {
			$pkgPlaceholders = implode(',', array_fill(0, count($allPkgIds), '?'));
			$pStmt = $pdo->prepare(
				"SELECT id, internal_id, label
				 FROM models_packages
				 WHERE id IN (" . $pkgPlaceholders . ")"
			);
			$pStmt->execute($allPkgIds);
			$pkgRows = $pStmt->fetchAll(\PDO::FETCH_ASSOC) ?: [];
			foreach ($pkgRows as $pRow) {
				$pid = (int) $pRow['id'];
				$internalId = isset($pRow['internal_id']) ? (string) $pRow['internal_id'] : ('pkg_' . $pid);
				$label = (isset($pRow['label']) && trim((string) $pRow['label']) !== '') ? trim((string) $pRow['label']) : $internalId;
				$pkgMetaById[$pid] = [
					'packageId' => $pid,
					'mpid' => $pid,
					'internalId' => $internalId,
					'label' => $label,
				];
			}
		}

		$plannedPackages = [];
		foreach ($plannedEntries as $entry) {
			$pid = $entry['packageId'];
			$meta = $pkgMetaById[$pid] ?? [
				'packageId' => $pid,
				'internalId' => 'pkg_' . $pid,
				'label' => 'Package #' . $pid,
			];
			$plannedPackages[] = [
				'packageId' => $pid,
				'internalId' => $meta['internalId'],
				'label' => $meta['label'],
				'serverGroup' => $entry['serverGroup'],
			];
		}

		$queueIsActive = in_array($queueStatus, [0, 1, 3, 4, 7, 8], true);

		$totalPlanned = 0;
		$succeeded = 0;
		$failed = 0;
		$skipped = 0;
		$running = 0;
		$queued = 0;
		$notRun = 0;

		$finishedDurationsPrimary = [];
		$finishedDurationsAll = [];
		$synthesizedActive = null;
		$synthesizedActiveStartedTs = -1;
		$resamplesOut = [];

		foreach ($resampleRows as $rRow) {
			$rid = (int) $rRow['id'];
			$ds = isset($rRow['data_source']) ? (int) $rRow['data_source'] : 1;
			$rStatus = isset($rRow['status']) ? (int) $rRow['status'] : 0;
			$rOpts = $decodedResampleOpts[$rid] ?? [];

			$outcomeLabel = self::resolveOutcomeLabel($rOpts['outcome'] ?? null, $headerMap, $queueOutcomeLabel);
			if ($outcomeLabel === '' && !empty($rRow['ufid']) && (int) $rRow['ufid'] !== $sourceUfid) {
				$rHeaderMap = self::loadFileHeaderMap($pdo, (int) $rRow['ufid']);
				$outcomeLabel = self::resolveOutcomeLabel($rOpts['outcome'] ?? null, $rHeaderMap, $queueOutcomeLabel);
			}

			$rEntries = $plannedPackages;
			if (!empty($extraMpidsByResample[$rid])) {
				foreach ($extraMpidsByResample[$rid] as $extraPid) {
					$meta = $pkgMetaById[$extraPid] ?? [
						'packageId' => $extraPid,
						'internalId' => 'pkg_' . $extraPid,
						'label' => 'Package #' . $extraPid,
					];
					$rEntries[] = [
						'packageId' => $extraPid,
						'internalId' => $meta['internalId'],
						'label' => $meta['label'],
						'serverGroup' => null,
					];
				}
			}

			$rCounts = [
				'totalPlanned' => 0,
				'completed' => 0,
				'succeeded' => 0,
				'failed' => 0,
				'skipped' => 0,
				'running' => 0,
				'queued' => 0,
				'notRun' => 0,
				'percent' => 0,
			];
			$resampleModels = [];

			foreach ($rEntries as $planPkg) {
				$pid = $planPkg['packageId'];
				$mRow = $modelsByResampleAndMpid[$rid][$pid] ?? null;
				$totalPlanned++;
				$rCounts['totalPlanned']++;

				$item = [
					'modelId' => null,
					'resampleId' => $rid,
					'packageId' => $pid,
					'mpid' => $pid,
					'internalId' => $planPkg['internalId'],
					'label' => $planPkg['label'],
					'serverGroup' => $planPkg['serverGroup'],
					'ufid' => null,
					'status' => null,
					'statusLabel' => 'not_run',
					'stage' => null,
					'startedAt' => null,
					'elapsedMs' => null,
					'trainingTimeMs' => null,
					'processingTimeMs' => null,
					'created' => null,
					'updated' => null,
					'errorCode' => null,
					'errorSummary' => null,
					'remediationHint' => null,
					'rawError' => null,
					'attemptCount' => 0,
					'peakRssMb' => null,
				];

				if ($mRow !== null) {
					$mStatus = isset($mRow['status']) ? (int) $mRow['status'] : 0;
					$procMs = isset($mRow['processing_time']) && is_numeric($mRow['processing_time']) ? max(0, (int) $mRow['processing_time']) : 0;
					$trainMs = isset($mRow['training_time']) && is_numeric($mRow['training_time']) ? max(0, (int) $mRow['training_time']) : 0;
					$stage = isset($mRow['stage']) && trim((string) $mRow['stage']) !== '' ? trim((string) $mRow['stage']) : null;
					$startedTs = isset($mRow['started_at_ts']) && is_numeric($mRow['started_at_ts']) ? (int) $mRow['started_at_ts'] : null;
					$updatedTs = isset($mRow['updated_ts']) && is_numeric($mRow['updated_ts']) ? (int) $mRow['updated_ts'] : null;

					$item['modelId'] = (int) $mRow['id'];
					$item['ufid'] = isset($mRow['ufid']) && is_numeric($mRow['ufid']) ? (int) $mRow['ufid'] : null;
					$item['status'] = $mStatus;
					$item['startedAt'] = $mRow['started_at'] ?? null;
					$item['trainingTimeMs'] = $trainMs;
					$item['processingTimeMs'] = $procMs;
					$item['attemptCount'] = isset($mRow['attempt_count']) && is_numeric($mRow['attempt_count']) ? max(0, (int) $mRow['attempt_count']) : 0;
					$item['peakRssMb'] = isset($mRow['peak_rss_mb']) && is_numeric($mRow['peak_rss_mb']) ? max(0, (int) $mRow['peak_rss_mb']) : null;
					$item['created'] = $mRow['created'] ?? null;
					$item['updated'] = $mRow['updated'] ?? null;

					if ($mStatus === 1) {
						$item['statusLabel'] = 'succeeded';
						$item['stage'] = $stage ?? 'done';
						$item['elapsedMs'] = $procMs;
						$succeeded++;
						$rCounts['succeeded']++;
						if ($procMs > 0) {
							$finishedDurationsPrimary[] = $procMs;
							$finishedDurationsAll[] = $procMs;
						}
					} elseif ($mStatus === 0) {
						$rawErr = $mRow['error'] !== null ? (string) $mRow['error'] : null;
						$errCode = self::classifyErrorCode($mRow['error_code'] !== null ? (string) $mRow['error_code'] : null, $rawErr);
						$desc = self::describeError($errCode, $rawErr);
						$item['statusLabel'] = 'failed';
						$item['stage'] = $stage ?? 'failed';
						$item['elapsedMs'] = $procMs;
						$item['errorCode'] = $desc['errorCode'];
						$item['errorSummary'] = $desc['errorSummary'];
						$item['remediationHint'] = $desc['remediationHint'];
						$item['rawError'] = $desc['rawError'];
						$failed++;
						$rCounts['failed']++;
						if ($procMs > 0) {
							$finishedDurationsPrimary[] = $procMs;
							$finishedDurationsAll[] = $procMs;
						}
					} elseif ($mStatus === 2) {
						$anchorTs = ($startedTs !== null && $startedTs > 0) ? $startedTs : $updatedTs;
						$elapsedMs = ($anchorTs !== null && $anchorTs > 0) ? max(0, ($dbNowTs - $anchorTs) * 1000) : 0;
						$item['statusLabel'] = 'running';
						$item['stage'] = $stage ?? 'training';
						$item['elapsedMs'] = $elapsedMs;
						$running++;
						$rCounts['running']++;

						$rankTs = $anchorTs ?? 0;
						if ($rankTs >= $synthesizedActiveStartedTs) {
							$synthesizedActiveStartedTs = $rankTs;
							$synthesizedActive = [
								'resampleId' => $rid,
								'outcomeLabel' => $outcomeLabel,
								'modelId' => $item['modelId'],
								'packageId' => $pid,
					'mpid' => $pid,
								'internalId' => $planPkg['internalId'],
								'label' => $planPkg['label'],
								'stage' => $item['stage'],
								'startedAt' => $item['startedAt'] ?? $item['updated'],
								'elapsedMs' => $elapsedMs,
							];
						}
					} elseif ($mStatus === 3) {
						$rawErr = $mRow['error'] !== null ? (string) $mRow['error'] : null;
						$rawCode = $mRow['error_code'] !== null ? (string) $mRow['error_code'] : null;
						$skipDesc = self::describeSkip($rawCode, $rawErr);
						$item['statusLabel'] = 'skipped';
						$item['stage'] = $stage ?? 'skipped';
						$item['elapsedMs'] = $procMs;
						$item['errorCode'] = $skipDesc['errorCode'];
						$item['errorSummary'] = $skipDesc['errorSummary'];
						$item['remediationHint'] = $skipDesc['remediationHint'];
						$item['rawError'] = $skipDesc['rawError'];
						$skipped++;
						$rCounts['skipped']++;
						if ($procMs > 0) {
							$finishedDurationsAll[] = $procMs;
						}
					} else {
						$notRun++;
						$rCounts['notRun']++;
					}
				} else {
					if ($queueIsActive && !in_array($rStatus, [5, 6], true)) {
						$item['statusLabel'] = 'queued';
						$item['stage'] = 'queued';
						$queued++;
						$rCounts['queued']++;
					} else {
						$item['statusLabel'] = 'not_run';
						$item['stage'] = null;
						$notRun++;
						$rCounts['notRun']++;
					}
				}

				if ($includeModels) {
					$resampleModels[] = $item;
				}
			}

			$rCounts['completed'] = $rCounts['succeeded'] + $rCounts['failed'] + $rCounts['skipped'];
			$rCounts['percent'] = max(0, min(100, (int) round(100.0 * $rCounts['completed'] / max(1, $rCounts['totalPlanned']))));

			$rGroupCol = self::nonEmptyStringOrNull($rRow['group_column'] ?? null) ?? self::extractColumnLabel($rOpts['groupColumn'] ?? null);
			$rBatchCol = self::nonEmptyStringOrNull($rRow['batch_column'] ?? null) ?? self::extractColumnLabel($rOpts['batchColumn'] ?? null);
			$rBatchMethod = self::nonEmptyStringOrNull($rRow['batch_method'] ?? null) ?? self::nonEmptyStringOrNull($rOpts['batchAdjustMethod'] ?? null);
			$rTimeCol = self::nonEmptyStringOrNull($rRow['time_column'] ?? null) ?? self::extractColumnLabel($rOpts['timeColumn'] ?? null);
			$rError = self::nonEmptyStringOrNull($rRow['error'] ?? null);

			$rEntry = [
				'resampleId' => $rid,
				'dataSource' => $ds,
				'dataSourceLabel' => self::dataSourceLabel($ds),
				'parentResampleId' => !empty($rRow['parent_resample_id']) ? (int) $rRow['parent_resample_id'] : null,
				'isPermutedNull' => ($ds === 3),
				'status' => $rStatus,
				'outcomeLabel' => $outcomeLabel,
				'problemType' => isset($rRow['problemType']) && is_numeric($rRow['problemType']) ? (int) $rRow['problemType'] : null,
				'samplesTotal' => (int) ($rRow['samples_total'] ?? 0),
				'samplesTraining' => (int) ($rRow['samples_training'] ?? 0),
				'samplesTesting' => (int) ($rRow['samples_testing'] ?? 0),
				'featuresTotal' => (int) ($rRow['features_total'] ?? 0),
				'groupColumn' => $rGroupCol,
				'batchColumn' => $rBatchCol,
				'batchMethod' => $rBatchMethod,
				'timeColumn' => $rTimeCol,
				'processingTimeMs' => (int) ($rRow['processing_time'] ?? 0),
				'error' => $rError !== null ? self::sanitizePaths($rError, 500) : null,
				'created' => $rRow['created'] ?? null,
				'updated' => $rRow['updated'] ?? null,
				'counts' => $rCounts,
			];
			if ($includeModels) {
				$rEntry['models'] = $resampleModels;
			}
			$resamplesOut[] = $rEntry;
		}

		$completed = $succeeded + $failed + $skipped;
		$percent = max(0, min(100, (int) round(100.0 * $completed / max(1, $totalPlanned))));

		// Parse optional live progress_json snapshot written by cron/main.R
		$progress = json_decode((string) ($queue['progress_json'] ?? ''), true);
		if (!is_array($progress)) {
			$progress = [];
		}

		$active = null;
		if (in_array($queueStatus, [1, 3, 4, 8], true) && isset($progress['active']) && is_array($progress['active'])) {
			$active = self::normalizeActivePayload($progress['active'], $pkgMetaById, $dbNowTs, (string) ($queue['db_now'] ?? ''));
		}
		if ($active === null && $synthesizedActive !== null) {
			$active = $synthesizedActive;
		}

		$heartbeatAt = self::nonEmptyStringOrNull(
			$progress['heartbeatAt'] ?? ($progress['heartbeat_at'] ?? ($progress['updatedAt'] ?? ($progress['updated_at'] ?? null)))
		);
		$workerPidRaw = $progress['workerPid'] ?? ($progress['worker_pid'] ?? ($progress['pid'] ?? null));
		$workerPid = (is_numeric($workerPidRaw) && (int) $workerPidRaw > 0) ? (int) $workerPidRaw : null;

		$etaRaw = $progress['etaMs'] ?? ($progress['eta_ms'] ?? null);
		$etaMs = (is_numeric($etaRaw) && (float) $etaRaw >= 0.0) ? (int) round((float) $etaRaw) : null;

		$remaining = max(0, $totalPlanned - $completed);
		if ($etaMs === null && in_array($queueStatus, [3, 4, 8], true) && $completed >= 1 && $remaining > 0) {
			$sampleDurations = count($finishedDurationsPrimary) > 0 ? $finishedDurationsPrimary : $finishedDurationsAll;
			$medianMs = self::trimmedMedian($sampleDurations);
			if ($medianMs !== null && $medianMs > 0.0) {
				$rawEta = $medianMs * $remaining;
				if ($running === 1 && is_array($active) && isset($active['elapsedMs']) && is_numeric($active['elapsedMs'])) {
					$rawEta -= min($medianMs * 0.9, max(0.0, (float) $active['elapsedMs']));
				}
				$etaMs = max(0, (int) round($rawEta));
			}
		}

		$claimedBy = isset($queue['claimed_by']) && is_string($queue['claimed_by']) ? trim($queue['claimed_by']) : '';
		$leaseExpiresTs = isset($queue['lease_expires_ts']) && is_numeric($queue['lease_expires_ts']) ? (int) $queue['lease_expires_ts'] : null;
		$leaseHeartbeatTs = isset($queue['lease_heartbeat_ts']) && is_numeric($queue['lease_heartbeat_ts']) ? (int) $queue['lease_heartbeat_ts'] : null;
		$leaseHeartbeatAt = self::nonEmptyStringOrNull($queue['lease_heartbeat_at'] ?? null);
		$isActivelyClaimed = !empty($queue['is_actively_claimed'])
			|| ($claimedBy !== '' && ($leaseExpiresTs === null || $leaseExpiresTs >= $dbNowTs));

		$effectiveFallbackTs = $queueUpdatedTs;
		if ($leaseHeartbeatTs !== null && ($effectiveFallbackTs === null || $leaseHeartbeatTs > $effectiveFallbackTs)) {
			$effectiveFallbackTs = $leaseHeartbeatTs;
		}

		$heartbeatAgeSec = self::computeTimestampAgeSec($heartbeatAt, $effectiveFallbackTs, $dbNowTs, (string) ($queue['db_now'] ?? ''));
		if ($leaseHeartbeatTs !== null && $leaseHeartbeatTs > 0) {
			$leaseAgeSec = max(0, $dbNowTs - $leaseHeartbeatTs);
			if ($heartbeatAgeSec === null || $leaseAgeSec < $heartbeatAgeSec) {
				$heartbeatAgeSec = $leaseAgeSec;
				if ($leaseHeartbeatAt !== null) {
					$heartbeatAt = $leaseHeartbeatAt;
				}
			}
		}

		$serverQueue = null;
		$staleHeartbeat = false;
		if (in_array($queueStatus, [1, 3, 4, 8], true)) {
			$queueSnapshot = self::buildServerQueueSnapshot($pdo);
			$serverQueue = $queueSnapshot['queues'][$queueId] ?? [
				'isClaimed' => $isActivelyClaimed,
				'queuePosition' => $isActivelyClaimed ? null : max(1, $queueSnapshot['waitingQueuesTotal'] + 1),
				'aheadCount' => $isActivelyClaimed ? 0 : $queueSnapshot['waitingQueuesTotal'],
				'activeLeases' => $queueSnapshot['activeLeases'],
				'configuredSlots' => $queueSnapshot['configuredSlots'],
				'waitingQueuesTotal' => $isActivelyClaimed ? $queueSnapshot['waitingQueuesTotal'] : ($queueSnapshot['waitingQueuesTotal'] + 1),
			];

			if (!$isActivelyClaimed) {
				// Unclaimed job waiting in queue (or after a cooperative fair yield): never flag stale
				// while worker slots are busy or cron heartbeated recently.
				$staleHeartbeat = (
					$queueSnapshot['activeLeases'] === 0
					&& $queueSnapshot['oldestWaitingAgeSec'] > 180
					&& !$queueSnapshot['hasRecentServerHeartbeat']
				);
			} else {
				$isIsolated = is_array($active) && !empty($active['isolated']);
				$staleThreshold = $isIsolated ? 120 : max(90, $maxModelTimeLimitSec + 60);
				$staleHeartbeat = ($heartbeatAgeSec !== null && $heartbeatAgeSec > $staleThreshold);
			}
		}

		return [
			'queueId' => $queueId,
			'uid' => (int) ($queue['uid'] ?? 0),
			'name' => (string) ($queue['name'] ?? ''),
			'queueName' => (string) ($queue['name'] ?? ''),
			'status' => $queueStatus,
			'statusLabel' => self::QUEUE_STATUS_LABELS[$queueStatus] ?? 'unknown',
			'processingTimeMs' => (int) ($queue['processing_time'] ?? 0),
			'elapsedMs' => (int) ($queue['processing_time'] ?? 0),
			'created' => $queue['created'] ?? null,
			'updated' => $queue['updated'] ?? null,
			'serverTime' => $queue['db_now'] ?? gmdate('Y-m-d H:i:s'),
			'studyDesign' => [
				'outcomeMode' => $outcomeMode,
				'groupColumn' => $groupColumn,
				'batchColumn' => $batchColumn,
				'batchMethod' => $batchAdjustMethod,
				'batchAdjustMethod' => $batchAdjustMethod,
				'residualizeCovariates' => $residualizeCovariates,
				'timeColumn' => $timeSeriesDate,
				'timeSeriesDate' => $timeSeriesDate,
				'cvConfig' => $cvConfig,
				'permuteLabels' => $permuteLabels,
				'partitionSplit' => $partitionSplit,
				'imbalanceSampling' => $imbalanceSampling,
				'preProcess' => $preProcess,
			],
			'plannedPackages' => $plannedPackages,
			'counts' => [
				'totalPlanned' => $totalPlanned,
				'completed' => $completed,
				'succeeded' => $succeeded,
				'failed' => $failed,
				'skipped' => $skipped,
				'running' => $running,
				'queued' => $queued,
				'notRun' => $notRun,
				'percent' => $percent,
			],
			'active' => $active,
			'serverQueue' => $serverQueue,
			'heartbeatAt' => $heartbeatAt ?? ($queue['updated'] ?? null),
			'heartbeatAgeSec' => $heartbeatAgeSec,
			'staleHeartbeat' => $staleHeartbeat,
			'etaMs' => $etaMs,
			'workerPid' => $workerPid,
			'resamples' => $resamplesOut,
		];
	}

	/**
	 * Build friendly skip metadata for models rows with status = 3.
	 *
	 * @return array{errorCode: string, errorSummary: string, remediationHint: string, rawError: string}
	 */
	public static function describeSkip(?string $errorCode, ?string $rawError): array {
		$hasExplicitCode = ($errorCode !== null && trim($errorCode) !== '');
		$hasRawError = ($rawError !== null && trim($rawError) !== '');
		if (!$hasExplicitCode && !$hasRawError) {
			return [
				'errorCode' => 'UNSUPPORTED',
				'errorSummary' => 'Model was skipped because it is not applicable to this resample.',
				'remediationHint' => 'No action is required; skipped models are excluded from Stage 3 exploration results.',
				'rawError' => '',
			];
		}

		$resolved = self::classifyErrorCode($hasExplicitCode ? $errorCode : 'UNSUPPORTED', $rawError);
		$desc = self::describeError($resolved, $rawError);
		if ($desc['errorCode'] === 'UNKNOWN') {
			$desc['errorCode'] = 'UNSUPPORTED';
			$desc['errorSummary'] = 'Model was skipped prior to or during training.';
			$desc['remediationHint'] = 'Review the note below if you expected this algorithm to run on this resample.';
		}
		return $desc;
	}

	/**
	 * @return array<string, string>
	 */
	private static function loadFileHeaderMap(\PDO $pdo, int $ufid, int $depth = 0): array {
		$map = [];
		try {
			$row = false;
			try {
				$stmt = $pdo->prepare("SELECT id, details, catalog_path, file_path FROM users_files WHERE id = :id LIMIT 1");
				$stmt->execute([':id' => $ufid]);
				$row = $stmt->fetch(\PDO::FETCH_ASSOC);
			} catch (\Throwable $schemaErr) {
				$stmt = $pdo->prepare("SELECT id, details, file_path FROM users_files WHERE id = :id LIMIT 1");
				$stmt->execute([':id' => $ufid]);
				$row = $stmt->fetch(\PDO::FETCH_ASSOC);
			}
			if (!is_array($row)) {
				return $map;
			}
			$map = \PANDORA\Users\UsersFiles::readHeaderCatalogFromRow($row, null, ['asMapByRemapped' => true]);
			if (empty($map) && $depth === 0 && isset($row['details']) && is_string($row['details']) && $row['details'] !== '') {
				$details = json_decode($row['details'], true);
				if (is_array($details) && !empty($details['parent_ufid']) && is_numeric($details['parent_ufid'])) {
					$parentId = (int) $details['parent_ufid'];
					if ($parentId > 0 && $parentId !== $ufid) {
						return self::loadFileHeaderMap($pdo, $parentId, 1);
					}
				}
			}
		} catch (\Throwable $e) {
			// Best-effort lookup; fall back to remapped/queue label cleanly.
		}
		return $map;
	}

	/**
	 * @param mixed $rawOutcome
	 * @param array<string, string> $headerMap
	 */
	private static function resolveOutcomeLabel($rawOutcome, array $headerMap, ?string $fallback): string {
		if (is_array($rawOutcome)) {
			if (isset($rawOutcome[0]) && is_array($rawOutcome[0])) {
				$rawOutcome = $rawOutcome[0];
			}
			$orig = self::nonEmptyStringOrNull($rawOutcome['original'] ?? null);
			if ($orig !== null) {
				return $orig;
			}
			$rem = self::nonEmptyStringOrNull($rawOutcome['remapped'] ?? null);
			if ($rem !== null) {
				return $headerMap[$rem] ?? $rem;
			}
		} elseif (is_string($rawOutcome) && trim($rawOutcome) !== '') {
			$key = trim($rawOutcome);
			return $headerMap[$key] ?? $key;
		}

		return $fallback ?? '';
	}

	/**
	 * @param mixed $raw
	 */
	private static function extractColumnLabel($raw): ?string {
		if (is_string($raw)) {
			$trimmed = trim($raw);
			return $trimmed !== '' ? $trimmed : null;
		}
		if (!is_array($raw)) {
			return null;
		}
		if (isset($raw[0])) {
			return self::extractColumnLabel($raw[0]);
		}
		$orig = self::nonEmptyStringOrNull($raw['original'] ?? null);
		if ($orig !== null) {
			return $orig;
		}
		return self::nonEmptyStringOrNull($raw['remapped'] ?? null);
	}

	/**
	 * @param mixed $val
	 */
	private static function nonEmptyStringOrNull($val): ?string {
		if (!is_scalar($val)) {
			return null;
		}
		$trimmed = trim((string) $val);
		return $trimmed !== '' ? $trimmed : null;
	}

	private static function dataSourceLabel(int $ds): string {
		if ($ds === 3) {
			return 'Permuted Null';
		}
		if ($ds === 2) {
			return 'Original RFE';
		}
		if ($ds === 0) {
			return 'RFE';
		}
		return 'Initial';
	}

	/**
	 * @param array<string, mixed> $rawActive
	 * @param array<int, array{packageId: int, internalId: string, label: string}> $pkgMetaById
	 * @return array<string, mixed>
	 */
	private static function normalizeActivePayload(array $rawActive, array $pkgMetaById, int $dbNowTs, string $dbNowStr): array {
		$pkgId = isset($rawActive['packageId']) ? (int) $rawActive['packageId']
			: (isset($rawActive['package_id']) ? (int) $rawActive['package_id']
				: (isset($rawActive['mpid']) ? (int) $rawActive['mpid'] : null));
		if ($pkgId !== null && $pkgId <= 0) {
			$pkgId = null;
		}
		$meta = ($pkgId !== null && isset($pkgMetaById[$pkgId])) ? $pkgMetaById[$pkgId] : null;

		$internalId = self::nonEmptyStringOrNull($rawActive['internalId'] ?? ($rawActive['internal_id'] ?? ($rawActive['modelName'] ?? ($rawActive['model'] ?? null))))
			?? ($meta['internalId'] ?? null);
		$label = self::nonEmptyStringOrNull($rawActive['label'] ?? ($rawActive['modelLabel'] ?? null))
			?? ($meta['label'] ?? $internalId);
		$resampleIdRaw = $rawActive['resampleId'] ?? ($rawActive['resampleID'] ?? ($rawActive['resample_id'] ?? ($rawActive['drid'] ?? null)));
		$modelIdRaw = $rawActive['modelId'] ?? ($rawActive['model_id'] ?? ($rawActive['mid'] ?? null));
		$startedAt = self::nonEmptyStringOrNull($rawActive['startedAt'] ?? ($rawActive['started_at'] ?? null));

		$elapsedMs = null;
		$ageSec = $startedAt !== null ? self::computeTimestampAgeSec($startedAt, null, $dbNowTs, $dbNowStr) : null;
		if ($ageSec !== null) {
			$elapsedMs = $ageSec * 1000;
		} elseif (isset($rawActive['elapsedMs']) && is_numeric($rawActive['elapsedMs'])) {
			$elapsedMs = max(0, (int) round((float) $rawActive['elapsedMs']));
		} elseif (isset($rawActive['elapsed_ms']) && is_numeric($rawActive['elapsed_ms'])) {
			$elapsedMs = max(0, (int) round((float) $rawActive['elapsed_ms']));
		}

		$rssRaw = $rawActive['rssMb'] ?? ($rawActive['rss_mb'] ?? null);
		$peakRssRaw = $rawActive['peakRssMb'] ?? ($rawActive['peak_rss_mb'] ?? null);
		$memLimRaw = $rawActive['memoryLimitMb'] ?? ($rawActive['memory_limit_mb'] ?? null);
		$timeoutRaw = $rawActive['timeoutSec'] ?? ($rawActive['timeout_sec'] ?? null);
		$attemptRaw = $rawActive['attempt'] ?? null;

		return [
			'resampleId' => is_numeric($resampleIdRaw) && (int) $resampleIdRaw > 0 ? (int) $resampleIdRaw : null,
			'modelId' => is_numeric($modelIdRaw) && (int) $modelIdRaw > 0 ? (int) $modelIdRaw : null,
			'packageId' => $pkgId,
			'internalId' => $internalId,
			'label' => $label,
			'stage' => self::nonEmptyStringOrNull($rawActive['stage'] ?? null) ?? 'training',
			'startedAt' => $startedAt,
			'elapsedMs' => $elapsedMs,
			'rssMb' => is_numeric($rssRaw) && (int) $rssRaw >= 0 ? (int) $rssRaw : null,
			'peakRssMb' => is_numeric($peakRssRaw) && (int) $peakRssRaw >= 0 ? (int) $peakRssRaw : null,
			'memoryLimitMb' => is_numeric($memLimRaw) && (int) $memLimRaw > 0 ? (int) $memLimRaw : null,
			'timeoutSec' => is_numeric($timeoutRaw) && (int) $timeoutRaw > 0 ? (int) $timeoutRaw : null,
			'attempt' => is_numeric($attemptRaw) && (int) $attemptRaw > 0 ? (int) $attemptRaw : null,
			'isolated' => !empty($rawActive['isolated']),
		];
	}

	private static function computeTimestampAgeSec(?string $isoOrSqlTs, ?int $fallbackUnixTs, int $dbNowTs, string $dbNowStr): ?int {
		if ($isoOrSqlTs !== null) {
			$trimmed = trim($isoOrSqlTs);
			if ($trimmed !== '') {
				$hasExplicitTz = preg_match('/(?:Z|[+\-]\d{2}:?\d{2})$/i', $trimmed) === 1;
				try {
					if ($hasExplicitTz) {
						$dt = new \DateTimeImmutable($trimmed);
						return max(0, time() - $dt->getTimestamp());
					}
					$utc = new \DateTimeZone('UTC');
					$dt = new \DateTimeImmutable($trimmed, $utc);
					if ($dbNowStr !== '') {
						$nowDt = new \DateTimeImmutable($dbNowStr, $utc);
						return max(0, $nowDt->getTimestamp() - $dt->getTimestamp());
					}
					return max(0, $dbNowTs - $dt->getTimestamp());
				} catch (\Throwable $e) {
					// Fall through to DB column timestamp.
				}
			}
		}

		if ($fallbackUnixTs !== null && $fallbackUnixTs > 0) {
			return max(0, $dbNowTs - $fallbackUnixTs);
		}
		return null;
	}

	/**
	 * Compute a 10% symmetric trimmed median for positive durations in milliseconds.
	 *
	 * @param int[] $values
	 */
	private static function trimmedMedian(array $values): ?float {
		$n = count($values);
		if ($n === 0) {
			return null;
		}
		sort($values, SORT_NUMERIC);
		if ($n >= 5) {
			$trim = (int) floor($n * 0.1);
			if ($trim > 0 && ($n - 2 * $trim) >= 1) {
				$values = array_slice($values, $trim, $n - 2 * $trim);
				$n = count($values);
			}
		}
		$mid = (int) floor($n / 2);
		if ($n % 2 === 1) {
			return (float) $values[$mid];
		}
		return ((float) $values[$mid - 1] + (float) $values[$mid]) / 2.0;
	}
}
