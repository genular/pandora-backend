<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-03-12 16:04:33
 */
namespace PANDORA\Users;

use \Medoo\Medoo;
use \Monolog\Logger;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\System\AuthSecurityService as AuthSecurityService;
use \PANDORA\System\FileSystem as FileSystem;
use \PANDORA\Users\UsersApps as UsersApps;
use \PANDORA\Users\UsersDetails as UsersDetails;
use \PANDORA\Users\UsersOrganization as UsersOrganization;
use \PANDORA\Users\UsersSessions as UsersSessions;

class Users {

	protected $table_name = "users";
	protected $database;
	protected $logger;

	protected $Helpers;
	protected $UsersApps;
	protected $UsersDetails;
	protected $UsersOrganization;
	protected $UsersSessions;
	protected $FileSystem;

	public function __construct(
		Medoo $database,
		Logger $logger,
		Helpers $Helpers,
		UsersApps $UsersApps,
		UsersDetails $UsersDetails,
		UsersOrganization $UsersOrganization,
		UsersSessions $UsersSessions,
		FileSystem $FileSystem
	) {
		$this->database = $database;

		$this->logger = $logger;

		$this->Helpers = $Helpers;
		$this->UsersApps = $UsersApps;
		$this->UsersDetails = $UsersDetails;
		$this->UsersOrganization = $UsersOrganization;
		$this->UsersSessions = $UsersSessions;
		$this->FileSystem = $FileSystem;

		$this->logger->addDebug("==> INFO: PANDORA\Users constructed");
	}

	const PASSWORD_MIN_LENGTH = 8;
	const PASSWORD_MAX_LENGTH = 128;
	const DUMMY_PASSWORD_HASH = '$2y$10$OUUr1DGJdRU3T4BDm15UUuCusJRNWUVvmLvtRqfPSpHw8zIa.XEd.';

	protected $lastIssuedRecoveryKey = null;
	public $lastLoginUsername = null;
	public $lastLoginError = null;

	public function getLastIssuedRecoveryKey() {
		return $this->lastIssuedRecoveryKey;
	}

	public function getLastLoginUsername() {
		return $this->lastLoginUsername;
	}

	public function getLastLoginError() {
		return $this->lastLoginError;
	}

	/**
	 * Select the preferred password hashing algorithm available on the runtime.
	 *
	 * @return string|int
	 */
	public static function passwordHashAlgo() {
		return defined('PASSWORD_ARGON2ID') ? PASSWORD_ARGON2ID : PASSWORD_BCRYPT;
	}

	/**
	 * Return algorithm options aligned with OWASP recommendations.
	 *
	 * @return array
	 */
	public static function passwordHashOptions(): array {
		if (defined('PASSWORD_ARGON2ID')) {
			return [
				'memory_cost' => 65536,
				'time_cost' => 3,
				'threads' => 1,
			];
		}
		return [
			'cost' => 12,
		];
	}

	/**
	 * Return a valid static bcrypt hash constant used to equalize login timing
	 * when an account identifier does not match any user (portable across PHP 7.3+).
	 *
	 * @return string
	 */
	public static function getDummyPasswordHash(): string {
		return self::DUMMY_PASSWORD_HASH;
	}

	/**
	 * Hash a plaintext password without enforcing the minimum length check,
	 * used exclusively to transparently upgrade already-verified legacy accounts.
	 *
	 * @param string $plain
	 * @return string
	 */
	private static function hashPasswordForUpgrade(string $plain): string {
		$hash = password_hash($plain, self::passwordHashAlgo(), self::passwordHashOptions());
		if (!is_string($hash) || $hash === '') {
			throw new \RuntimeException('Failed to compute password hash.');
		}
		return $hash;
	}

	/**
	 * Validate password length (8..128) and compute an Argon2id (or bcrypt) hash.
	 *
	 * @param string $plain
	 * @return string
	 */
	public static function hashPassword(string $plain): string {
		$charLen = function_exists('mb_strlen') ? mb_strlen($plain, 'UTF-8') : strlen($plain);
		if ($charLen < self::PASSWORD_MIN_LENGTH || strlen($plain) > self::PASSWORD_MAX_LENGTH) {
			throw new \InvalidArgumentException(
				'Password must be between ' . self::PASSWORD_MIN_LENGTH . ' and ' . self::PASSWORD_MAX_LENGTH . ' characters.'
			);
		}
		return self::hashPasswordForUpgrade($plain);
	}

	/**
	 * Verify a plaintext password against a modular crypt hash (Argon2id/bcrypt)
	 * or a legacy 64-character salted SHA-256 hex digest.
	 *
	 * @param string      $plain
	 * @param string      $storedHash
	 * @param string|null $legacySalt
	 * @return array ['valid' => bool, 'needs_rehash' => bool]
	 */
	public static function verifyPassword(string $plain, string $storedHash, ?string $legacySalt = null): array {
		if ($storedHash === '' || $plain === '' || strlen($plain) > self::PASSWORD_MAX_LENGTH) {
			return ['valid' => false, 'needs_rehash' => false];
		}

		if (
			strpos($storedHash, '$argon2') === 0 ||
			strpos($storedHash, '$2y$') === 0 ||
			strpos($storedHash, '$2a$') === 0 ||
			strpos($storedHash, '$2b$') === 0
		) {
			$valid = password_verify($plain, $storedHash);
			$needsRehash = $valid
				? password_needs_rehash($storedHash, self::passwordHashAlgo(), self::passwordHashOptions())
				: false;
			return ['valid' => $valid, 'needs_rehash' => $needsRehash];
		}

		if ($legacySalt !== null && $legacySalt !== '' && preg_match('/^[a-f0-9]{64}$/i', $storedHash)) {
			$computed = hash('sha256', $legacySalt . $plain);
			$valid = hash_equals(strtolower($storedHash), $computed);
			return ['valid' => $valid, 'needs_rehash' => $valid];
		}

		return ['valid' => false, 'needs_rehash' => false];
	}

	public function rotatePersonalRecoveryKey($user_id) {
		$newKey = \PANDORA\System\AdminService::generatePersonalRecoveryKey();
		$this->database->update("users_details", [
			"registration_key" => $newKey,
			"updated" => Medoo::raw("NOW()"),
		], ["uid" => (int) $user_id]);
		return $newKey;
	}

	public function updateUserProfile($user_id, $data) {
	    // Define which fields we want to allow updates for
	    $allowedFields = ['first_name', 'last_name', 'phone', 'llm_api_key', 'llm_api_endpoint', 'registration_key'];

	    // Filter out any fields that are not allowed
	    $updateData = array_intersect_key($data, array_flip($allowedFields));

	    // Never allow setting a shared/weak bypass key as personal recovery key
	    if (isset($updateData['registration_key'])) {
	        $candKey = trim((string) $updateData['registration_key']);
	        if ($candKey === '' || strtolower($candKey) === base64_decode('YXRvbWljbGFi') || strlen($candKey) < 16) {
	            unset($updateData['registration_key']);
	        }
	    }

	    if (isset($updateData['llm_api_key'])) {
	        $apiKey = (string) $updateData['llm_api_key'];
	        if ($apiKey !== '' && strpos($apiKey, 'enc:v1:') !== 0 && Helpers::hasAppKey()) {
	            $updateData['llm_api_key'] = Helpers::encryptAtRest($apiKey);
	        }
	    }

	    if (empty($updateData)) {
	        return false;
	    }

	    // Perform the update on the users_details table
	    return $this->database->update("users_details", $updateData, ["uid" => $user_id]);
	}

	/**
	 * Get number of total users in database
	 * @return [int]
	 */
	public function countTotalUsers() {
		$count = $this->database->count("users");
		return $count;
	}

	public function resetPassword($email, $newPassword, $registrationKey)
	{
	    $cleanEmail = trim((string) $email);
	    $cleanKey = trim((string) $registrationKey);
	    if ($cleanEmail === '' || !is_string($newPassword)) {
	        return false;
	    }
	    $passCharLen = function_exists('mb_strlen') ? mb_strlen($newPassword, 'UTF-8') : strlen($newPassword);
	    if ($passCharLen < self::PASSWORD_MIN_LENGTH || strlen($newPassword) > self::PASSWORD_MAX_LENGTH) {
	        return false;
	    }

	    // Strictly block shared bypass codes ("atomiclab"), short keys, org invite codes, and admin invite codes
	    if (
	        $cleanKey === '' ||
	        strlen($cleanKey) < 16 ||
	        strtolower($cleanKey) === base64_decode('YXRvbWljbGFi')
	    ) {
	        return false;
	    }

	    try {
	        $orgMatch = $this->database->count('organization', ['invite_code' => $cleanKey]);
	        if ((int) $orgMatch > 0) {
	            return false;
	        }
	        $stmtInv = $this->database->pdo->prepare("SELECT COUNT(*) FROM admin_invite_codes WHERE LOWER(code) = LOWER(:c)");
	        if ($stmtInv && $stmtInv->execute([':c' => $cleanKey]) && (int) $stmtInv->fetchColumn() > 0) {
	            return false;
	        }
	    } catch (\Throwable $e) {
	        // Ignore if admin_invite_codes does not exist yet
	    }

	    // 1) Find the user_details row by normalized email and verify registration_key in constant time
	    $stmtDet = $this->database->pdo->prepare(
	        "SELECT uid, registration_key FROM users_details WHERE LOWER(email) = LOWER(:email)"
	    );
	    if (!$stmtDet || !$stmtDet->execute([':email' => $cleanEmail])) {
	        return false;
	    }
	    $detRows = $stmtDet->fetchAll(\PDO::FETCH_ASSOC);
	    $uid = 0;
	    if (is_array($detRows)) {
	        foreach ($detRows as $detRow) {
	            $storedKey = isset($detRow['registration_key']) ? trim((string) $detRow['registration_key']) : '';
	            if ($storedKey !== '' && hash_equals($storedKey, $cleanKey)) {
	                $uid = (int) $detRow['uid'];
	                break;
	            }
	        }
	    }

	    if ($uid <= 0) {
	        return false;
	    }

	    $uAcct = $this->database->get('users', ['id [Int]', 'email_status [Int]', 'salt'], ['id' => $uid]);
	    if (!is_array($uAcct) || (int) ($uAcct['email_status'] ?? 0) < 0) {
	        return false;
	    }

	    // 2) Ensure schema supports modular crypt hashes, hash password, and preserve non-empty salt
	    AuthSecurityService::ensureSchema($this->database->pdo);
	    $existingSalt = isset($uAcct['salt']) ? trim((string) $uAcct['salt']) : '';
	    $salt = $existingSalt !== '' ? $existingSalt : bin2hex(random_bytes(8));
	    $hashedPassword = self::hashPassword($newPassword);

	    // 3) Update the users table and revoke all active sessions immediately
	    $stmt = $this->database->update('users', [
	        'password' => $hashedPassword,
	        'salt' => $salt,
	        'updated' => \Medoo\Medoo::raw('NOW()')
	    ], [
	        'id' => $uid
	    ]);

	    if (!$stmt) {
	        return false;
	    }

	    $this->logout($uid, '', false);

	    return true;
	}


	/**
	 * Logs in user (by username or email) and mints a fresh session hash in database
	 * @param  [string] $username [description]
	 * @param  [string] $password [description]
	 * @return [string|false]
	 */
	public function login($username, $password) {
		$this->lastLoginUsername = null;
		$this->lastLoginError = null;
		AuthSecurityService::ensureSchema($this->database->pdo);

		$identifier = trim((string) $username);
		if ($identifier === '' || !is_string($password) || $password === '') {
			return false;
		}
		if (strlen($password) > self::PASSWORD_MAX_LENGTH) {
			$this->lastLoginError = 'invalid_credentials';
			return false;
		}

		$stmt = $this->database->pdo->prepare("
			SELECT id, username, password, salt, email_status
			FROM users
			WHERE username = :id
			LIMIT 1
		");
		$stmt->execute([':id' => $identifier]);
		$user = $stmt->fetch(\PDO::FETCH_ASSOC);

		if (!is_array($user) && strpos($identifier, '@') !== false) {
			$stmtEmail = $this->database->pdo->prepare("
				SELECT u.id, u.username, u.password, u.salt, u.email_status
				FROM users u
				INNER JOIN users_details ud ON ud.uid = u.id
				WHERE LOWER(ud.email) = LOWER(:id)
				LIMIT 1
			");
			$stmtEmail->execute([':id' => $identifier]);
			$user = $stmtEmail->fetch(\PDO::FETCH_ASSOC);
		}

		if (!is_array($user)) {
			password_verify($password, self::getDummyPasswordHash());
			$this->lastLoginError = 'invalid_credentials';
			return false;
		}

		$check = self::verifyPassword(
			$password,
			isset($user['password']) ? (string) $user['password'] : '',
			isset($user['salt']) ? (string) $user['salt'] : null
		);
		if (!$check['valid']) {
			$this->lastLoginError = 'invalid_credentials';
			return false;
		}

		if (isset($user['email_status']) && (int) $user['email_status'] < 0) {
			$this->lastLoginError = 'suspended';
			return false;
		}

		if ($check['needs_rehash']) {
			try {
				$upgradedHash = self::hashPasswordForUpgrade($password);
				$updateFields = [
					'password' => $upgradedHash,
					'updated' => Medoo::raw('NOW()'),
				];
				if (!isset($user['salt']) || trim((string) $user['salt']) === '') {
					$updateFields['salt'] = bin2hex(random_bytes(8));
				}
				$this->database->update('users', $updateFields, ['id' => (int) $user['id']]);
			} catch (\Throwable $e) {
				error_log('Users::login password rehash warning for uid=' . (int) $user['id'] . ': ' . $e->getMessage());
			}
		}

		$this->lastLoginUsername = (string) $user['username'];

		return $this->UsersSessions->setSessionId((int) $user['id']);
	}

	/**
	 * Destroy user one or all sessions from database
	 * @param  [int]  $user_id    [description]
	 * @param  [string]  $session_id [description]
	 * @param  boolean $specific   Should we delete only one specific session or all ones
	 * @return [int] Number of affected rows
	 */
	public function logout($user_id, $session_id, $specific = true) {

		$conditions = [
			"uid" => $user_id,
		];

		if ($specific === true) {
			$conditions["session"] = $session_id;
		}

		$data = $this->database->delete("users_sessions", [
			"AND" => $conditions,
		]);

		return $data->rowCount();
	}

	/**
	 * Register user in database
	 * @param  [type] $username        [description]
	 * @param  [type] $password        [description]
	 * @param  [type] $email_adress    [description]
	 * @param  [type] $firstName       [description]
	 * @param  [type] $lastName        [description]
	 * @param  [type] $phoneNumber     [description]
	 * @param  [type] $registration_key [description]
	 * @param  [type] $validation_hash [description]
	 * @param  [type] $account_type [description]
	 * @return [int]                   User ID
	 */
	public function register($username, $password, $email_adress, $firstName, $lastName, $phoneNumber, $registration_key, $validation_hash, $account_type, $forcePersonalRecoveryKey = false) {
		$this->lastIssuedRecoveryKey = null;
		AuthSecurityService::ensureSchema($this->database->pdo);
		$salt = bin2hex(random_bytes(8));
		$hash_password = self::hashPassword((string) $password);

		$user_id = null;
		$resolvedRole = intval($account_type);
		if (!in_array($resolvedRole, [1, 2, 3, 4], true)) {
			$resolvedRole = 2;
		}

		$this->database->insert("users", [
			"username" => $username,
			"password" => $hash_password,
			"salt" => $salt,
			"validation_hash" => $validation_hash,
			"email_status" => ($resolvedRole === 1 ? 1 : 0),
			"created" => Medoo::raw("NOW()"),
			"updated" => Medoo::raw("NOW()"),
		]);
		$user_id = $this->database->id();

		if ($user_id === false || intval($user_id) === 0) {
			$user_id = null;
		}
		if ($user_id !== null) {
			$cleanRegKey = trim((string) $registration_key);
			$isSharedBypass = (strtolower($cleanRegKey) === base64_decode("YXRvbWljbGFi"));

			// Only join an existing active non-bypass organization if explicitly matching organization.invite_code
			$organization_id = false;
			if ($cleanRegKey !== "" && !$isSharedBypass && !$forcePersonalRecoveryKey && !preg_match('/^[a-f0-9]{32}$/i', $cleanRegKey)) {
				$orgRow = $this->database->get("organization", ['id [Int]'], [
					"AND" => [
						"invite_code" => $cleanRegKey,
						"status" => 1,
					]
				]);
				if (is_array($orgRow) && !empty($orgRow['id'])) {
					$organization_id = (int) $orgRow['id'];
				}
			}

			if ($organization_id) {
				// Preserve Global Admin (1) and Org Admin (3); otherwise assign Organization User (4)
				if ($resolvedRole !== 1 && $resolvedRole !== 3) {
					$resolvedRole = 4;
				}
				$this->database->insert("users_organization", [
					"uid" => $user_id,
					"oid" => $organization_id,
					"invite_code" => $cleanRegKey,
					"account_type" => $resolvedRole,
					"created" => Medoo::raw("NOW()"),
					"updated" => Medoo::raw("NOW()"),
				]);
				$this->logger->addInfo("User users_organization linked: " . $user_id);
			}

			// Issue a unique 32-char cryptographic recovery key whenever a shared bypass, invite code, or short key was used
			$storedRecoveryKey = $cleanRegKey;
			if ($forcePersonalRecoveryKey || $isSharedBypass || $organization_id || strlen($cleanRegKey) !== 32) {
				$storedRecoveryKey = \PANDORA\System\AdminService::generatePersonalRecoveryKey();
				$this->lastIssuedRecoveryKey = $storedRecoveryKey;
			}

			$this->database->insert("users_details", [
				"uid" => $user_id,
				"first_name" => $firstName,
				"last_name" => $lastName,
				"email" => $email_adress,
				"phone" => $phoneNumber,
				"account_type" => $resolvedRole,
				"registration_key" => $storedRecoveryKey,
				"created" => Medoo::raw("NOW()"),
				"updated" => Medoo::raw("NOW()"),
			]);

			$this->logger->addInfo("User users_details created: " . $user_id . " role=" . $resolvedRole);
		} else {
			$this->logger->addInfo("Cannot create user user ID is false");
		}

		return $user_id;
	}

	/**
	 * Get salt for specific user
	 * @param  [type] $username [description]
	 * @return [type]           [description]
	 */
	private function getSalt($username) {
		$columns = [
			'id',
			'salt',
		];
		$conditions = [
			'username' => $username,
		];
		$user = $this->database->get('users', $columns, $conditions);

		return ($user);
	}

	public function getUsersByUserId($user_id) {
		$columns = [
			"users.id [Int]",
			"users.username",
			"users.email_status [Int]",
			"users.created",
			"users_details.first_name",
			"users_details.last_name",
			"users_details.email",
			"users_details.phone",
			"users_details.account_type",
			"users_details.registration_key",
			"users_details.llm_api_key",
			"users_details.llm_api_endpoint",
			"users_details.account_type [Int]",
			"users_organization.oid [Int]",
		];
		$join = [
			"[>]users_details" => ["users.id" => "uid"],
			"[>]users_organization" => ["users.id" => "uid"],
		];
		$conditions = [
			'users.id' => $user_id,
		];
		$details = $this->database->get($this->table_name, $join, $columns, $conditions);

		if (
			is_array($details) &&
			isset($details['llm_api_key']) &&
			is_string($details['llm_api_key']) &&
			strpos($details['llm_api_key'], 'enc:v1:') === 0
		) {
			$decrypted = Helpers::decryptAtRest($details['llm_api_key']);
			if ($decrypted === null) {
				error_log('Users::getUsersByUserId: Unable to decrypt llm_api_key for uid=' . (int) $user_id . ' (missing or mismatched app_key).');
				$details['llm_api_key'] = '';
			} else {
				$details['llm_api_key'] = $decrypted;
			}
		}

		return ($details);
	}

	/**
	 * Check if User Email is in database or not
	 * @param  [type] $email_adress [description]
	 * @return [type]               [description]
	 */
	public function checkUserByEmail($email_adress) {
		$columns = [
			'uid',
		];
		$conditions = [
			'email' => $email_adress,
		];

		$uid = $this->database->get('users_details', $columns, $conditions);

		return $uid;
	}

	/**
	 * Check if User Username is in database or not
	 * @param  [type] $username [description]
	 * @return [type]           [description]
	 */
	public function checkUserByUsername($username) {
		$columns = [
			'id',
		];
		$conditions = [
			'username' => $username,
		];
		$id = $this->database->get('users', $columns, $conditions);
		return $id;
	}

	/**
	 * Check if User validation_hash is in database or not
	 * @param  [type] $validation_hash [description]
	 * @return [type]                  [description]
	 */
	public function checkUserByValidationHash($validation_hash) {
		$columns = [
			'id',
		];
		$conditions = [
			'validation_hash' => $validation_hash,
		];

		$id = $this->database->get('users', $columns, $conditions);

		return $id;
	}

	/**
	 * Update User status
	 * @param  string $table [description]
	 * @param  array  $data  [description]
	 * @param  array  $where [description]
	 * @return [type]        [description]
	 */
	public function updateField($table = "users", $data = ["email_status" => null], $where = ["id" => null]) {
		$check = $this->database->update($table, $data, $where);
		return $check;
	}
}
