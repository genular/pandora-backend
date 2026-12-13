<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-01-25 16:10:02
 */
namespace PANDORA\Users;
use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\System\AuthSecurityService;

class UsersSessions {
	protected $table_name = "users_sessions";
	protected $database;
	protected $logger;
	public function __construct(
		Medoo $database,
		Logger $logger
	) {
		$this->database = $database;
		$this->logger = $logger;
		// $this->logger->addDebug("==> INFO: PANDORA\Users\UsersSessions constructed");
	}

	/**
	 * [getUsersSessionsByUserId description]
	 * @param  [int] $userId ID of the user
	 * @return [array]
	 */
	public function getUsersSessionsByUserId($userId) {
		$columns = "*";
		$conditions = [
			'uid' => $userId,
		];
		$details = $this->database->get($this->table_name, $columns, $conditions);

		return ($details);
	}

	/**
	 * [getSessionId description]
	 * @param  [int] $userId ID of the user
	 * @return [array]
	 */
	public function getSessionId($userId) {
		$columns = [
			'session',
		];
		$conditions = [
			'uid' => $userId,
		];
		$users_sessions = $this->database->get('users_sessions', $columns, $conditions);
		return ($users_sessions);
	}

	/**
	 * Retrieve active (non-suspended) user ID from Database by Session ID
	 * @param  [string] $sessionId
	 * @return [array|false]
	 */
	public function getUserIdBySessionId($sessionId) {
		AuthSecurityService::ensureSchema($this->database->pdo);

		$raw = trim((string) $sessionId);
		if ($raw === '') {
			return false;
		}
		$hashedSession = \PANDORA\Helpers\Helpers::hashOpaqueToken($raw);

		$stmt = $this->database->pdo->prepare("
			SELECT us.id, us.uid, COALESCE(u.email_status, 0) AS email_status,
			       COALESCE(ud.account_type, 2) AS account_type,
			       (us.last_seen IS NULL OR us.last_seen < DATE_SUB(NOW(), INTERVAL 5 MINUTE)) AS should_refresh
			FROM users_sessions us
			INNER JOIN users u ON us.uid = u.id
			LEFT JOIN users_details ud ON ud.uid = u.id
			WHERE us.session = :sess
			  AND COALESCE(u.email_status, 0) >= 0
			  AND us.expires_at IS NOT NULL
			  AND us.expires_at > NOW()
			LIMIT 1
		");
		$stmt->execute([':sess' => $hashedSession]);
		$row = $stmt->fetch(\PDO::FETCH_ASSOC);
		if (!is_array($row) || (int) $row['email_status'] < 0) {
			return false;
		}

		if ((int) $row['should_refresh'] === 1) {
			$isAdmin = ((int) ($row['account_type'] ?? 2) === 1);
			$slidingDays = $isAdmin ? 7 : 14;
			$maxDays = $isAdmin ? 14 : 30;
			try {
				$upd = $this->database->pdo->prepare("
					UPDATE users_sessions
					SET last_seen = NOW(),
					    expires_at = LEAST(DATE_ADD(COALESCE(created, NOW()), INTERVAL {$maxDays} DAY), DATE_ADD(NOW(), INTERVAL {$slidingDays} DAY))
					WHERE id = :id
				");
				$upd->execute([':id' => (int) $row['id']]);
			} catch (\Throwable $e) {
				error_log('UsersSessions::getUserIdBySessionId refresh warning: ' . $e->getMessage());
			}
		}

		return ['uid' => (int) $row['uid']];
	}

	/**
	 * Sets new session ID for the user (stored as sha256:<hex> at rest; plaintext returned once to caller)
	 * @param [int] $userId ID of the user
	 */
	public function setSessionId($userId) {
		AuthSecurityService::ensureSchema($this->database->pdo);

		$sessionHash = bin2hex(random_bytes(32));
		$storedSession = \PANDORA\Helpers\Helpers::hashOpaqueToken($sessionHash);
		$remoteIp = substr(AuthSecurityService::resolveClientIp(), 0, 45);
		$uid = (int) $userId;

		$roleRow = $this->database->get('users_details', ['account_type [Int]'], ['uid' => $uid]);
		$slidingDays = (is_array($roleRow) && (int) ($roleRow['account_type'] ?? 2) === 1) ? 7 : 14;

		$this->database->insert("users_sessions", [
			"uid" => $uid,
			"session" => $storedSession,
			"remote_ip" => $remoteIp !== '' ? $remoteIp : "127.0.0.1",
			"created" => Medoo::raw("NOW()"),
			"last_seen" => Medoo::raw("NOW()"),
			"expires_at" => Medoo::raw("DATE_ADD(NOW(), INTERVAL {$slidingDays} DAY)"),
		]);

		try {
			$rawMaxSessions = \PANDORA\Helpers\Helpers::getSecurityConfig('max_sessions_per_user', 50);
			$maxSessions = is_numeric($rawMaxSessions) ? max(5, min(500, (int) $rawMaxSessions)) : 50;

			$delExpired = $this->database->pdo->prepare("
				DELETE FROM users_sessions
				WHERE uid = :uid
				  AND expires_at IS NOT NULL
				  AND expires_at <= NOW()
			");
			$delExpired->execute([':uid' => $uid]);

			$delOld = $this->database->pdo->prepare("
				DELETE FROM users_sessions
				WHERE uid = :uid1
				  AND id NOT IN (
				      SELECT id FROM (
				          SELECT id
				          FROM users_sessions
				          WHERE uid = :uid2
				          ORDER BY created DESC, id DESC
				          LIMIT {$maxSessions}
				      ) AS keep_sessions
				  )
			");
			$delOld->execute([':uid1' => $uid, ':uid2' => $uid]);
		} catch (\Throwable $e) {
			error_log('UsersSessions::setSessionId cleanup warning: ' . $e->getMessage());
		}

		return ($sessionHash);
	}
}
