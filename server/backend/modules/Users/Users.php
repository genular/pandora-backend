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
use \PANDORA\Helpers\AgyApiService as AgyApiService;
use \PANDORA\Helpers\Helpers as Helpers;
use \PANDORA\Helpers\LLM_AI as LLM_AI;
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
	const DUMMY_PASSWORD_HASH = '$argon2id$v=19$m=65536,t=3,p=1$MkxEYnpOYkdjOXM2Q1Z2NA$Zw2dDPNnj4S9TvHKGOfoy7lFgpUijocchbgUOSap3Ic';

	public static function llmKeyAadForUser(int $uid): string {
		return 'users_details:llm_api_key:uid=' . $uid;
	}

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
		if (trim($plain) === '' || $charLen < self::PASSWORD_MIN_LENGTH || strlen($plain) > self::PASSWORD_MAX_LENGTH) {
			throw new \InvalidArgumentException(
				'Password must be between ' . self::PASSWORD_MIN_LENGTH . ' and ' . self::PASSWORD_MAX_LENGTH . ' non-whitespace characters.'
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
			if (!$valid) {
				password_verify($plain, self::getDummyPasswordHash());
			}
			return ['valid' => $valid, 'needs_rehash' => $valid];
		}

		return ['valid' => false, 'needs_rehash' => false];
	}

	/**
	 * Verify the supplied plaintext password against the user's current stored password hash.
	 */
	public function verifyUserPassword(int $userId, string $plainPassword): bool {
		if ($userId <= 0 || $plainPassword === '' || strlen($plainPassword) > self::PASSWORD_MAX_LENGTH) {
			return false;
		}
		$row = $this->database->get('users', ['password', 'salt'], ['id' => $userId]);
		if (!is_array($row)) {
			password_verify($plainPassword, self::getDummyPasswordHash());
			return false;
		}
		$res = self::verifyPassword(
			$plainPassword,
			isset($row['password']) ? (string) $row['password'] : '',
			isset($row['salt']) ? (string) $row['salt'] : null
		);
		return !empty($res['valid']);
	}

	public function rotatePersonalRecoveryKey($user_id) {
		AuthSecurityService::ensureSchema($this->database->pdo);
		$newKey = \PANDORA\System\AdminService::generatePersonalRecoveryKey();
		$this->database->update("users_details", [
			"registration_key" => Helpers::hashOpaqueToken($newKey),
			"updated" => Medoo::raw("NOW()"),
		], ["uid" => (int) $user_id]);
		return $newKey;
	}

	public function updateUserProfile($user_id, $data) {
	    $uid = (int) $user_id;
	    LLM_AI::ensureSchema($this->database);
	    // registration_key cannot be set directly — callers must use rotatePersonalRecoveryKey() (SEC-10, SEC-18)
	    $allowedFields = ['first_name', 'last_name', 'phone', 'email', 'llm_api_key', 'llm_api_endpoint', 'llm_provider', 'llm_model'];
	    $updateData = array_intersect_key($data, array_flip($allowedFields));

	    if (array_key_exists('llm_provider', $updateData)) {
	        if (!is_scalar($updateData['llm_provider'])) {
	            throw new \InvalidArgumentException('Invalid AI provider.');
	        }
	        $cleanProvider = strtolower(trim((string) $updateData['llm_provider']));
	        if (!in_array($cleanProvider, ['api', 'agy_api'], true)) {
	            throw new \InvalidArgumentException('Invalid AI provider. Must be "api" or "agy_api".');
	        }
	        if ($cleanProvider === 'agy_api') {
	            $acctRow = $this->database->get('users_details', ['account_type [Int]'], ['uid' => $uid]);
	            $accountType = is_array($acctRow) ? (int) ($acctRow['account_type'] ?? 0) : 0;
	            $agyStatus = AgyApiService::getStatus(false, ['account_type' => $accountType]);
	            if (empty($agyStatus['available'])) {
	                throw new \InvalidArgumentException('Local agy-api provider is not available on this server.');
	            }
	            if (empty($agyStatus['allowed_for_user'])) {
	                throw new \InvalidArgumentException('Local agy-api provider is not allowed for your account by server policy.');
	            }
	        }
	        $updateData['llm_provider'] = $cleanProvider;
	    }

	    if (array_key_exists('llm_model', $updateData)) {
	        if ($updateData['llm_model'] === null) {
	            $updateData['llm_model'] = null;
	        } elseif (!is_scalar($updateData['llm_model'])) {
	            throw new \InvalidArgumentException('Invalid AI model name.');
	        } else {
	            $cleanModel = trim((string) $updateData['llm_model']);
	            if ($cleanModel === '') {
	                $updateData['llm_model'] = null;
	            } elseif (!LLM_AI::isValidModelName($cleanModel)) {
	                throw new \InvalidArgumentException('Invalid AI model name. Use up to 128 letters, numbers, or . _ : / - characters.');
	            } else {
	                $updateData['llm_model'] = $cleanModel;
	            }
	        }
	    }

	    if (array_key_exists('email', $updateData)) {
	        $cleanEmail = trim((string) $updateData['email']);
	        if ($cleanEmail === '' || !filter_var($cleanEmail, FILTER_VALIDATE_EMAIL)) {
	            throw new \InvalidArgumentException('Invalid email address.');
	        }
	        $updateData['email'] = $cleanEmail;
	    }

	    if (array_key_exists('llm_api_endpoint', $updateData)) {
	        $endpoint = trim((string) $updateData['llm_api_endpoint']);
	        if ($endpoint === '') {
	            $updateData['llm_api_endpoint'] = null;
	        } elseif (!Helpers::validateExternalHttpsUrl($endpoint)) {
	            throw new \InvalidArgumentException('LLM API endpoint must be a valid public HTTPS URL.');
	        } else {
	            $updateData['llm_api_endpoint'] = $endpoint;
	        }
	    }

	    if (!empty($data['clear_llm_key'])) {
	        $updateData['llm_api_key'] = null;
	    } elseif (array_key_exists('llm_api_key', $updateData)) {
	        $apiKey = trim((string) $updateData['llm_api_key']);
	        if ($apiKey === '') {
	            // Blank input preserves existing stored key unless clear_llm_key is explicitly set
	            unset($updateData['llm_api_key']);
	        } elseif (Helpers::isEncryptedEnvelope($apiKey)) {
	            throw new \InvalidArgumentException('Invalid LLM API key format.');
	        } else {
	            // Fail closed when PANDORA_APP_KEY is missing — never fall back to plaintext (SEC-18)
	            $updateData['llm_api_key'] = Helpers::encryptAtRest($apiKey, null, self::llmKeyAadForUser($uid));
	        }
	    }

	    if (empty($updateData)) {
	        return false;
	    }
	    $updateData['updated'] = Medoo::raw('NOW()');

	    return $this->database->update("users_details", $updateData, ["uid" => $uid]);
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
	    if (trim($newPassword) === '' || $passCharLen < self::PASSWORD_MIN_LENGTH || strlen($newPassword) > self::PASSWORD_MAX_LENGTH) {
	        return false;
	    }

	    // Strictly block shared bypass codes, short keys, org invite codes, and admin invite codes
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
	    } catch (\Throwable $e) {
	        error_log('Users::resetPassword org check warning: ' . $e->getMessage());
	    }

	    try {
	        $stmtInv = $this->database->pdo->prepare("SELECT COUNT(*) FROM admin_invite_codes WHERE LOWER(code) = LOWER(:c)");
	        if ($stmtInv && $stmtInv->execute([':c' => $cleanKey]) && (int) $stmtInv->fetchColumn() > 0) {
	            return false;
	        }
	    } catch (\Throwable $e) {
	        error_log('Users::resetPassword invite check warning: ' . $e->getMessage());
	    }

	    // 1) Find the user_details row by normalized email and verify hashed registration_key in constant time
	    $candidateHash = Helpers::hashOpaqueToken($cleanKey);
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
	            if ($storedKey !== '' && strpos($storedKey, 'sha256:') === 0 && hash_equals($storedKey, $candidateHash)) {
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

	    // 3) Update password, revoke all active sessions AND personal API keys, and rotate recovery key (SEC-14)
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
	    try {
	        $delKeys = $this->database->pdo->prepare('DELETE FROM users_api_keys WHERE uid = :uid');
	        $delKeys->execute([':uid' => $uid]);
	    } catch (\Throwable $e) {
	        error_log('Users::resetPassword api key revocation warning for uid=' . $uid . ': ' . $e->getMessage());
	    }
	    $this->lastIssuedRecoveryKey = $this->rotatePersonalRecoveryKey($uid);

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
			$conditions["session"] = Helpers::hashOpaqueToken((string) $session_id);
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
	public function register($username, $password, $email_adress, $firstName, $lastName, $phoneNumber, $registration_key, $validation_hash, $account_type, $forcePersonalRecoveryKey = false, ?string $preHashedPassword = null) {
		$this->lastIssuedRecoveryKey = null;
		AuthSecurityService::ensureSchema($this->database->pdo);
		$salt = bin2hex(random_bytes(8));
		$hash_password = ($preHashedPassword !== null && $preHashedPassword !== '')
			? $preHashedPassword
			: self::hashPassword((string) $password);

		$user_id = null;
		$resolvedRole = intval($account_type);
		if (!in_array($resolvedRole, [1, 2, 3, 4], true)) {
			$resolvedRole = 2;
		}

		$rawValidationHash = trim((string) $validation_hash);
		$storedValidationHash = ($resolvedRole === 1 || $rawValidationHash === '')
			? null
			: Helpers::hashOpaqueToken($rawValidationHash);

		$this->database->insert("users", [
			"username" => $username,
			"password" => $hash_password,
			"salt" => $salt,
			"validation_hash" => $storedValidationHash,
			"validation_hash_expires_at" => ($storedValidationHash !== null ? Medoo::raw("DATE_ADD(NOW(), INTERVAL 24 HOUR)") : null),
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

			// Always generate a unique 32-char cryptographic personal recovery key and hash it at rest (SEC-18)
			$plainRecoveryKey = \PANDORA\System\AdminService::generatePersonalRecoveryKey();
			$this->lastIssuedRecoveryKey = $plainRecoveryKey;

			$this->database->insert("users_details", [
				"uid" => $user_id,
				"first_name" => $firstName,
				"last_name" => $lastName,
				"email" => $email_adress,
				"phone" => $phoneNumber,
				"account_type" => $resolvedRole,
				"registration_key" => Helpers::hashOpaqueToken($plainRecoveryKey),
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

	public function getUsersByUserId($user_id, bool $includeSecrets = false) {
		$uid = (int) $user_id;
		LLM_AI::ensureSchema($this->database);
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
			"users_details.llm_provider",
			"users_details.llm_model",
			"users_details.account_type [Int]",
			"users_organization.oid [Int]",
		];
		$join = [
			"[>]users_details" => ["users.id" => "uid"],
			"[>]users_organization" => ["users.id" => "uid"],
		];
		$conditions = [
			'users.id' => $uid,
		];
		$details = $this->database->get($this->table_name, $join, $columns, $conditions);

		if (is_array($details)) {
			$details['llm_provider'] = LLM_AI::normalizeProvider(isset($details['llm_provider']) ? $details['llm_provider'] : 'api');
			$rawModel = (isset($details['llm_model']) && is_string($details['llm_model'])) ? trim($details['llm_model']) : '';
			$details['llm_model'] = ($rawModel !== '' && LLM_AI::isValidModelName($rawModel)) ? $rawModel : null;
			$rawReg = isset($details['registration_key']) ? trim((string) $details['registration_key']) : '';
			$details['has_recovery_key'] = ($rawReg !== '');
			unset($details['registration_key']);

			$storedLlm = isset($details['llm_api_key']) && is_string($details['llm_api_key']) ? trim($details['llm_api_key']) : '';
			$decryptedLlm = '';
			if ($storedLlm !== '') {
				if (Helpers::isEncryptedEnvelope($storedLlm)) {
					$plain = Helpers::decryptAtRest($storedLlm, null, self::llmKeyAadForUser($uid));
					if ($plain === null) {
						error_log('Users::getUsersByUserId: Unable to decrypt llm_api_key for uid=' . $uid);
					} else {
						$decryptedLlm = $plain;
					}
				} else {
					$decryptedLlm = $storedLlm;
				}
			}

			$details['has_llm_key'] = ($storedLlm !== '' && $decryptedLlm !== '');
			$details['llm_api_key_hint'] = ($decryptedLlm !== '' && strlen($decryptedLlm) >= 8)
				? ('••••' . substr($decryptedLlm, -4))
				: ($details['has_llm_key'] ? '••••' : '');

			if ($includeSecrets) {
				$details['llm_api_key'] = $decryptedLlm;
			} else {
				unset($details['llm_api_key']);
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
		$clean = trim((string) $validation_hash);
		if ($clean === '' || strlen($clean) > 128) {
			return false;
		}
		AuthSecurityService::ensureSchema($this->database->pdo);
		$stmt = $this->database->pdo->prepare(
			"SELECT id, validation_hash FROM users
			 WHERE validation_hash = :h
			   AND email_status = 0
			   AND (validation_hash_expires_at IS NULL OR validation_hash_expires_at > NOW())
			 LIMIT 1"
		);
		$expected = Helpers::hashOpaqueToken($clean);
		$stmt->execute([':h' => $expected]);
		$row = $stmt->fetch(\PDO::FETCH_ASSOC);
		if (!is_array($row) || !hash_equals((string) $row['validation_hash'], $expected)) {
			return false;
		}
		return ['id' => (int) $row['id']];
	}

	/**
	 * Atomically consume a single-use, unexpired email verification token for a pending (email_status = 0) user.
	 * Suspended users (email_status = -1) cannot reactivate themselves (SEC-16).
	 */
	public function verifyEmailByHash(string $validation_hash): bool {
		$clean = trim($validation_hash);
		if ($clean === '' || strlen($clean) > 128) {
			return false;
		}
		AuthSecurityService::ensureSchema($this->database->pdo);
		$stmt = $this->database->pdo->prepare(
			"UPDATE users
			 SET email_status = 1,
			     validation_hash = NULL,
			     validation_hash_expires_at = NULL,
			     updated = NOW()
			 WHERE validation_hash = :h
			   AND email_status = 0
			   AND (validation_hash_expires_at IS NULL OR validation_hash_expires_at > NOW())"
		);
		$stmt->execute([':h' => Helpers::hashOpaqueToken($clean)]);
		return $stmt->rowCount() === 1;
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
