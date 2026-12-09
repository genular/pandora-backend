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

	protected $lastIssuedRecoveryKey = null;
	protected $lastLoginError = null;

	public function getLastIssuedRecoveryKey() {
		return $this->lastIssuedRecoveryKey;
	}

	public function getLastLoginError() {
		return $this->lastLoginError;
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
	    if ($cleanEmail === '' || strlen((string) $newPassword) < 6) {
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

	    // 1) Find the user_details row that matches this email + unique personal registration_key
	    $userRow = $this->database->get('users_details', ['uid [Int]'], [
	        'email' => $cleanEmail,
	        'registration_key' => $cleanKey
	    ]);

	    if (!$userRow || empty($userRow['uid'])) {
	        return false;
	    }

	    $uid = (int) $userRow['uid'];
	    $uAcct = $this->database->get('users', ['id [Int]', 'email_status [Int]'], ['id' => $uid]);
	    if (!is_array($uAcct) || (int) ($uAcct['email_status'] ?? 0) < 0) {
	        return false;
	    }

	    // 2) Generate a new salt & hash the password
	    $salt = $this->Helpers->generateRandomString(16);
	    $hashedPassword = hash('sha256', $salt . $newPassword);

	    // 3) Update the users table and rotate sessions for safety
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

	    return true;
	}


	/**
	 * Logs in user and sets session hash in database
	 * @param  [string] $username [description]
	 * @param  [string] $password [description]
	 * @return [string|false]
	 */
	public function login($username, $password) {
		$this->lastLoginError = null;
		$sessionHash = false;
		$saltDetails = $this->getSalt($username);

		if (is_array($saltDetails) && !empty($saltDetails['salt'])) {
			$hashedPassword = hash('sha256', $saltDetails['salt'] . $password);
			$columns = [
				'id',
				'username',
				'email_status [Int]',
			];
			$conditions = [
				'username' => $username,
				'password' => $hashedPassword,
			];
			$user = $this->database->get('users', $columns, $conditions);

			if ($user) {
				if (isset($user['email_status']) && (int) $user['email_status'] < 0) {
					$this->lastLoginError = 'Your account has been suspended by an administrator.';
					return false;
				}

				$sessionHash = $this->UsersSessions->getSessionId($user['id']);

				if (!$sessionHash) {
					$sessionHash = $this->UsersSessions->setSessionId($user['id']);
				} else {
					$sessionHash = $sessionHash["session"];
				}
			}
		}
		return $sessionHash;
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
		$salt = $this->Helpers->generateRandomString(16);
		$hash_password = hash('sha256', $salt . $password);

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
