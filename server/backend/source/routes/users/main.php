<?php
use Slim\Http\Request;
use Slim\Http\Response;


$app->post('/backend/user/password-reset', function (Request $request, Response $response, array $args) {
    /** @var \PANDORA\Users\Users $Users */
    $Users = $this->get('PANDORA\Users\Users');
    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));

    $parseCaptcha = function ($postData): ?array {
        if (!is_array($postData) || !array_key_exists('captcha', $postData) || $postData['captcha'] === null) {
            return null;
        }
        $raw = $postData['captcha'];
        if (is_array($raw)) {
            return $raw;
        }
        if (is_string($raw)) {
            $trimmed = trim($raw);
            if ($trimmed === '') {
                return null;
            }
            $decoded = json_decode($trimmed, true);
            return is_array($decoded) ? $decoded : null;
        }
        return null;
    };

    $rawPost = $request->getParsedBody();
    $post = is_array($rawPost) ? $rawPost : [];
    $email = (isset($post['email']) && is_scalar($post['email'])) ? trim((string) $post['email']) : '';
    $newPassword = (isset($post['password']) && is_string($post['password'])) ? $post['password'] : '';
    $registrationKey = (isset($post['registration_key']) && is_scalar($post['registration_key'])) ? trim((string) $post['registration_key']) : '';
    $captcha = $parseCaptcha($post);

    $ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
    $state = $security->checkState('reset', $ip, $email);

    if (!empty($state['locked'])) {
        $retryAfter = isset($state['retry_after']) ? max(1, (int) $state['retry_after']) : 60;
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'message' => 'Too many failed password reset attempts. Please wait before trying again.',
                'retry_after' => $retryAfter,
                'requires_captcha' => true,
                'attempts_until_lockout' => 0
            ], 429);
    }

    if (!empty($state['requires_captcha'])) {
        $captchaMissing = (
            $captcha === null ||
            empty($captcha['id']) ||
            !is_scalar($captcha['id']) ||
            trim((string) $captcha['id']) === '' ||
            !isset($captcha['answer']) ||
            !is_scalar($captcha['answer']) ||
            trim((string) $captcha['answer']) === ''
        );
        if ($captchaMissing) {
            return $response->withJson([
                'success' => false,
                'code' => 'captcha_required',
                'message' => 'Please complete the security verification code to continue.',
                'requires_captcha' => true,
                'captcha' => $security->issueCaptcha('reset', $ip),
                'attempts_until_lockout' => isset($state['attempts_until_lockout']) ? (int) $state['attempts_until_lockout'] : 0
            ], 403);
        }
        if (!$security->verifyCaptcha('reset', $ip, $captcha)) {
            $after = $security->recordFailure('reset', $ip, $email);
            if (!empty($after['locked'])) {
                $retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
                $this->get('Monolog\Logger')->warning("PANDORA '/backend/user/password-reset' rate-limited ip=" . $ip . " retry_after=" . $retryAfter);
                return $response
                    ->withHeader('Retry-After', (string) $retryAfter)
                    ->withJson([
                        'success' => false,
                        'code' => 'rate_limited',
                        'message' => 'Too many failed password reset attempts. Please wait before trying again.',
                        'retry_after' => $retryAfter,
                        'requires_captcha' => true,
                        'attempts_until_lockout' => 0
                    ], 429);
            }
            return $response->withJson([
                'success' => false,
                'code' => 'captcha_invalid',
                'message' => 'Security verification code is incorrect or expired. Please try the new code.',
                'requires_captcha' => true,
                'captcha' => $security->issueCaptcha('reset', $ip),
                'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0
            ], 403);
        }
    }

    $validationError = null;
    $pwCharLen = function_exists('mb_strlen') ? mb_strlen($newPassword, 'UTF-8') : strlen($newPassword);
    if ($email === '' || filter_var($email, FILTER_VALIDATE_EMAIL) === false) {
        $validationError = 'Please enter a valid email address.';
    } elseif ($pwCharLen < 8 || strlen($newPassword) > 128) {
        $validationError = 'Password must be between 8 and 128 characters.';
    } elseif ($registrationKey === '') {
        $validationError = 'Please enter your personal recovery key.';
    }

    if ($validationError !== null) {
        $payload = [
            'success' => false,
            'code' => 'validation_error',
            'message' => $validationError
        ];
        if (!empty($state['requires_captcha'])) {
            $payload['requires_captcha'] = true;
            $payload['captcha'] = $security->issueCaptcha('reset', $ip);
            $payload['attempts_until_lockout'] = isset($state['attempts_until_lockout']) ? (int) $state['attempts_until_lockout'] : 0;
        }
        return $response->withJson($payload, 400);
    }

    try {
        $result = $Users->resetPassword($email, $newPassword, $registrationKey);
    } catch (\InvalidArgumentException $e) {
        $result = false;
    }

    if (!$result) {
        $after = $security->recordFailure('reset', $ip, $email);
        if (!empty($after['locked'])) {
            $retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
            $this->get('Monolog\Logger')->warning("PANDORA '/backend/user/password-reset' rate-limited ip=" . $ip . " retry_after=" . $retryAfter);
            return $response
                ->withHeader('Retry-After', (string) $retryAfter)
                ->withJson([
                    'success' => false,
                    'code' => 'rate_limited',
                    'message' => 'Too many failed password reset attempts. Please wait before trying again.',
                    'retry_after' => $retryAfter,
                    'requires_captcha' => true,
                    'attempts_until_lockout' => 0
                ], 429);
        }
        $requiresCaptcha = !empty($after['requires_captcha']);
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_reset',
            'message' => 'Unable to reset password. Verify your email address and personal recovery key.',
            'requires_captcha' => $requiresCaptcha,
            'captcha' => $requiresCaptcha ? $security->issueCaptcha('reset', $ip) : null,
            'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0
        ], 400);
    }

    $security->clearAccountIpFailures('reset', $ip, $email);
    try {
        $resetUser = $Users->checkUserByEmail($email);
        $resetUid = (is_array($resetUser) && isset($resetUser['uid'])) ? (int) $resetUser['uid'] : 0;
        if ($resetUid > 0 && class_exists('\PANDORA\System\UserActivityLogger')) {
            $this->get('PANDORA\System\UserActivityLogger')->log(
                $resetUid,
                'api-backend',
                'SUCCESS',
                'Reset account password and signed out previous sessions',
                'Account Security',
                null,
                'user.password_reset'
            );
        }
    } catch (\Throwable $e) {
        // Activity logging must not fail a completed password reset
    }

    return $response->withJson([
        'success' => true,
        'message' => 'Password updated successfully. All previous sessions have been signed out.'
    ], 200);
});

/**
 * Updates parts of the user profile.
 * 
 * This route allows users to update their first name, last name, phone number, and OpenAI API key.
 * The request is authenticated, and user details are updated based on their ID.
 *
 * @param Request  $request  Slim's HTTP request object.
 * @param Response $response Slim's HTTP response object.
 * @param array    $args     Route parameters as an associative array (unused in this function).
 *
 * @return Response Returns a JSON response indicating the success status of the update operation.
 */
$app->post('/backend/user/update-profile', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    $Users = $this->get('PANDORA\Users\Users');
    $post = $request->getParsedBody();

    // Call the new updateUserProfile method
    $result = $Users->updateUserProfile($user_id, is_array($post) ? $post : []);

    $success = ($result !== false && is_object($result) && $result->rowCount() > 0);
    $message = $success ? "Profile updated successfully." : "No changes made or update failed.";
    if ($success) {
        $this->get('PANDORA\System\UserActivityLogger')->log(
            (int) $user_id,
            'api-backend',
            'SUCCESS',
            'Updated account profile settings',
            'Account',
            null,
            'user.profile.updated'
        );
    }

    return $response->withJson(["success" => $success, "message" => $message]);
});

$app->post('/backend/user/rotate-recovery-key', function (Request $request, Response $response, array $args) {
    $user_details = $request->getAttribute('user');
    $user_id = is_array($user_details) ? (int) ($user_details['user_id'] ?? 0) : 0;
    if ($user_id <= 0) {
        return $response->withJson(["success" => false, "message" => "Authentication required."], 401);
    }

    /** @var \PANDORA\Users\Users $Users */
    $Users = $this->get('PANDORA\Users\Users');
    $newKey = $Users->rotatePersonalRecoveryKey($user_id);
    $this->get('PANDORA\System\UserActivityLogger')->log(
        $user_id,
        'api-backend',
        'SUCCESS',
        'Generated new 32-character personal recovery key',
        'Account Security',
        null,
        'user.recovery_key.rotated'
    );

    return $response->withJson([
        "success" => true,
        "recovery_key" => $newKey,
        "message" => "New personal recovery key generated."
    ]);
});


/**
 * Issues a single-use self-hosted SVG security verification code (CAPTCHA).
 *
 * @param Request  $request  Slim's HTTP request object.
 * @param Response $response Slim's HTTP response object.
 * @param array    $args     Route parameters as an associative array.
 *
 * @return Response Returns a JSON response containing the challenge payload.
 */
$app->get('/backend/user/captcha', function (Request $request, Response $response, array $args) {
    $rawPurpose = $request->getQueryParam('purpose', 'login');
    $purpose = is_scalar($rawPurpose) ? trim((string) $rawPurpose) : '';
    if (!in_array($purpose, ['login', 'register', 'reset'], true)) {
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_purpose',
            'message' => 'Invalid verification code purpose.'
        ], 400);
    }

    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));
    $ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
    $limit = $security->consumeRateLimit('captcha_ip', $ip, 30, 60);
    if (empty($limit['allowed'])) {
        $retryAfter = isset($limit['retry_after']) ? max(1, (int) $limit['retry_after']) : 60;
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'retry_after' => $retryAfter,
                'message' => 'Too many verification code requests. Please wait and try again.'
            ], 429);
    }

    return $response->withJson([
        'success' => true,
        'captcha' => $security->issueCaptcha($purpose, $ip)
    ], 200);
});

/**
 * Handles user login requests.
 * 
 * This route is responsible for processing login requests by checking the provided 
 * username and password against the database. If authentication is successful, it 
 * returns a JSON response including a success flag and an authentication token.
 *
 * @param Request  $request  Slim's HTTP request object.
 * @param Response $response Slim's HTTP response object.
 * @param array    $args     Route parameters as an associative array.
 *
 * @return Response Returns a JSON response containing the authentication status and token.
 */
$app->post('/backend/user/login', function (Request $request, Response $response, array $args) {
    // Access the Users class from the dependency container
    $Users = $this->get('PANDORA\Users\Users');
    $security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));

    $parseCaptcha = function ($postData): ?array {
        if (!is_array($postData) || !array_key_exists('captcha', $postData) || $postData['captcha'] === null) {
            return null;
        }
        $raw = $postData['captcha'];
        if (is_array($raw)) {
            return $raw;
        }
        if (is_string($raw)) {
            $trimmed = trim($raw);
            if ($trimmed === '') {
                return null;
            }
            $decoded = json_decode($trimmed, true);
            return is_array($decoded) ? $decoded : null;
        }
        return null;
    };

    $logFailedLogin = function (string $loginIdentifier, string $clientIp, bool $locked, int $retryAfter) use ($Users) {
        if ($locked) {
            $this->get('Monolog\Logger')->warning("PANDORA '/backend/user/login' rate-limited ip=" . $clientIp . " retry_after=" . $retryAfter);
        }
        if ($loginIdentifier === '' || !class_exists('\PANDORA\System\UserActivityLogger')) {
            return;
        }
        try {
            $targetRow = (strpos($loginIdentifier, '@') !== false)
                ? $Users->checkUserByEmail($loginIdentifier)
                : $Users->checkUserByUsername($loginIdentifier);
            $targetUid = 0;
            if (is_array($targetRow)) {
                if (isset($targetRow['uid'])) {
                    $targetUid = (int) $targetRow['uid'];
                } elseif (isset($targetRow['id'])) {
                    $targetUid = (int) $targetRow['id'];
                }
            }
            if ($targetUid > 0) {
                $activityLogger = $this->get('PANDORA\System\UserActivityLogger');
                $activityLogger->log(
                    $targetUid,
                    'api-backend',
                    'WARN',
                    'Failed sign-in attempt',
                    'Session',
                    null,
                    'user.login.failed',
                    ['ip' => $clientIp]
                );
                if ($locked) {
                    $activityLogger->log(
                        $targetUid,
                        'api-backend',
                        'WARN',
                        'Sign-in temporarily rate-limited after repeated failed attempts',
                        'Session',
                        null,
                        'user.login.locked',
                        ['ip' => $clientIp, 'retry_after' => $retryAfter]
                    );
                }
            }
        } catch (\Throwable $e) {
            // Activity logging must not disrupt authentication responses
        }
    };

    // Retrieve the parsed body of the request as an associative array
    $rawPost = $request->getParsedBody();
    $post = is_array($rawPost) ? $rawPost : [];
    $identifier = (isset($post['username']) && is_scalar($post['username'])) ? trim((string) $post['username']) : '';
    $password = (isset($post['password']) && is_string($post['password'])) ? $post['password'] : '';
    $captcha = $parseCaptcha($post);

    $ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
    $state = $security->checkState('login', $ip, $identifier);

    if (!empty($state['locked'])) {
        $retryAfter = isset($state['retry_after']) ? max(1, (int) $state['retry_after']) : 60;
        return $response
            ->withHeader('Retry-After', (string) $retryAfter)
            ->withJson([
                'success' => false,
                'code' => 'rate_limited',
                'message' => 'Too many failed sign-in attempts. Please wait before trying again.',
                'retry_after' => $retryAfter,
                'requires_captcha' => true,
                'attempts_until_lockout' => 0
            ], 429);
    }

    if (!empty($state['requires_captcha'])) {
        $captchaMissing = (
            $captcha === null ||
            empty($captcha['id']) ||
            !is_scalar($captcha['id']) ||
            trim((string) $captcha['id']) === '' ||
            !isset($captcha['answer']) ||
            !is_scalar($captcha['answer']) ||
            trim((string) $captcha['answer']) === ''
        );
        if ($captchaMissing) {
            return $response->withJson([
                'success' => false,
                'code' => 'captcha_required',
                'message' => 'Please complete the security verification code to continue.',
                'requires_captcha' => true,
                'captcha' => $security->issueCaptcha('login', $ip),
                'attempts_until_lockout' => isset($state['attempts_until_lockout']) ? (int) $state['attempts_until_lockout'] : 0
            ], 403);
        }
        if (!$security->verifyCaptcha('login', $ip, $captcha)) {
            $after = $security->recordFailure('login', $ip, $identifier);
            if (!empty($after['locked'])) {
                $retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
                $logFailedLogin($identifier, $ip, true, $retryAfter);
                return $response
                    ->withHeader('Retry-After', (string) $retryAfter)
                    ->withJson([
                        'success' => false,
                        'code' => 'rate_limited',
                        'message' => 'Too many failed sign-in attempts. Please wait before trying again.',
                        'retry_after' => $retryAfter,
                        'requires_captcha' => true,
                        'attempts_until_lockout' => 0
                    ], 429);
            }
            return $response->withJson([
                'success' => false,
                'code' => 'captcha_invalid',
                'message' => 'Security verification code is incorrect or expired. Please try the new code.',
                'requires_captcha' => true,
                'captcha' => $security->issueCaptcha('login', $ip),
                'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0
            ], 403);
        }
    }

    // Attempt to login with the provided credentials
    $authToken = false;
    if ($identifier !== '' && $password !== '') {
        $authToken = $Users->login($identifier, $password);
    }

    if ($authToken === false) {
        if ($Users->getLastLoginError() === 'suspended') {
            return $response->withJson([
                'success' => false,
                'code' => 'account_suspended',
                'message' => 'Your account has been suspended. Please contact an administrator.',
                'requires_captcha' => false
            ], 403);
        }

        $after = $security->recordFailure('login', $ip, $identifier);
        $isLocked = !empty($after['locked']);
        $retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
        $logFailedLogin($identifier, $ip, $isLocked, $retryAfter);

        if ($isLocked) {
            return $response
                ->withHeader('Retry-After', (string) $retryAfter)
                ->withJson([
                    'success' => false,
                    'code' => 'rate_limited',
                    'message' => 'Too many failed sign-in attempts. Please wait before trying again.',
                    'retry_after' => $retryAfter,
                    'requires_captcha' => true,
                    'attempts_until_lockout' => 0
                ], 429);
        }

        $requiresCaptcha = !empty($after['requires_captcha']);
        $nextCaptcha = $requiresCaptcha ? $security->issueCaptcha('login', $ip) : null;
        return $response->withJson([
            'success' => false,
            'code' => 'invalid_credentials',
            'message' => 'Invalid username or password.',
            'requires_captcha' => (bool) $requiresCaptcha,
            'captcha' => $nextCaptcha,
            'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0
        ], 401);
    }

    $lastUsername = $Users->getLastLoginUsername();
    $canonicalUsername = ($lastUsername !== null && $lastUsername !== '') ? $lastUsername : $identifier;
    $security->clearAccountIpFailures('login', $ip, $identifier);
    if ($canonicalUsername !== '' && strtolower($canonicalUsername) !== strtolower($identifier)) {
        $security->clearAccountIpFailures('login', $ip, $canonicalUsername);
    }

    $UsersSessions = $this->get('PANDORA\Users\UsersSessions');
    $sessUser = $UsersSessions->getUserIdBySessionId($authToken);
    $loggedUid = is_array($sessUser) ? (int) ($sessUser['uid'] ?? 0) : 0;
    if ($loggedUid > 0) {
        $safeUser = $canonicalUsername !== '' ? $canonicalUsername : ('User #' . $loggedUid);
        $this->get('PANDORA\System\UserActivityLogger')->log(
            $loggedUid,
            'api-backend',
            'SUCCESS',
            'Signed in to PANDORA workspace as "' . $safeUser . '"',
            'Session',
            null,
            'user.login'
        );
    }

    return $response->withJson([
        'success' => true,
        'auth_token' => $authToken,
        'username' => $canonicalUsername,
        'message' => 'Signed in successfully.'
    ], 200);
});

/**
 * Handles user logout requests.
 * 
 * This route is responsible for processing logout requests by using details
 * from the user's session. It invokes the logout method of the Users class,
 * which is expected to handle session termination and any necessary cleanup.
 *
 * @param Request  $request  Slim's HTTP request object, used to access user details.
 * @param Response $response Slim's HTTP response object, used to send back a JSON response.
 * @param array    $args     Additional route parameters (unused in this function).
 *
 * @return Response Returns a JSON response indicating the success status of the logout operation.
 */
$app->post('/backend/user/logout', function (Request $request, Response $response, array $args) {
    // Initialize success flag to false.
    $success = false;

    // Access the Users class from the dependency container.
    $Users = $this->get('PANDORA\Users\Users');

    // Retrieve user details added to the request, usually by a middleware.
    $user_details = $request->getAttribute('user');

    // Ensure user details are provided and in the expected array format.
    if (is_array($user_details)) {
        if (($user_details['auth_type'] ?? 'session') === 'api_key') {
            return $response->withJson([
                "success" => false,
                "message" => "Personal API keys are stateless and cannot be logged out. Delete the key from the API & Docs page instead."
            ], 400);
        }

        // Attempt to log the user out using their ID and session ID.
        // The third parameter 'true' might indicate a specific logout behavior, such as clearing session data.
        // It's assumed $Users->logout() updates $success internally or returns a boolean to indicate success.
        $user_logout = $Users->logout($user_details['user_id'], $user_details['session_id'], true);

        // If logout is successful, update the success flag.
        // Assuming $Users->logout() returns a boolean indicating the success of the operation.
        if ($user_logout) {
            $success = true;
            $this->get('PANDORA\System\UserActivityLogger')->log(
                (int) $user_details['user_id'],
                'api-backend',
                'INFO',
                'Signed out of PANDORA session',
                'Session',
                null,
                'user.logout'
            );
        }
    }

    // Return a JSON response with the success status.
    // Initially, success is always false regardless of the logout operation's outcome.
    // To reflect the actual outcome, $success should be set based on the logout method's return value.
    return $response->withJson(["success" => $success]);
});


/**
 * Generates and returns a user avatar based on their initials.
 * 
 * This route generates a simple avatar image with a colored background and the user's initials.
 * The size of the avatar can be specified via the 'size' query parameter. The background and
 * text colors are selected randomly from a predefined set.
 *
 * @param Request  $request  Slim's HTTP request object, used to access query parameters.
 * @param Response $response Slim's HTTP response object, used to send back the generated image.
 * @param array    $args     Additional route parameters (unused in this function).
 *
 * @return Response Returns the generated image as a PNG with the appropriate Content-Type header.
 */
$app->get('/backend/user/avatar', function (Request $request, Response $response, array $args) {
    // Path to the default avatar icon
    $avatarPath = __DIR__ . '/../../../public/assets/avatar_icon.png';

    // Check if the avatar file exists
    if (!file_exists($avatarPath)) {
        return $response->withStatus(404)->write('Avatar icon not found.');
    }

    // Retrieve and validate the avatar size from the query parameters.
    $size = (int) $request->getQueryParam('size', 256);
    if ($size > 512 || $size < 16) {
        $size = 256; // Reset to default size if the specified size is out of bounds.
    }

    // Load the avatar image
    $image = imagecreatefrompng($avatarPath);

    // Get the original image dimensions
    $originalWidth = imagesx($image);
    $originalHeight = imagesy($image);

    // Create a new blank image with the specified size
    $resizedImage = imagecreatetruecolor($size, $size);
    imagesavealpha($resizedImage, true);
    $transparent = imagecolorallocatealpha($resizedImage, 0, 0, 0, 127);
    imagefill($resizedImage, 0, 0, $transparent);

    // Resize the avatar icon to the specified dimensions
    imagecopyresampled($resizedImage, $image, 0, 0, 0, 0, $size, $size, $originalWidth, $originalHeight);

    // Capture the resized image data
    ob_start();
    imagepng($resizedImage);
    $data = ob_get_contents();
    ob_end_clean();

    // Cleanup: destroy the image resources to free memory
    imagedestroy($image);
    imagedestroy($resizedImage);

    // Write the image data to the response body and set the content type
    $response->getBody()->write($data);
    return $response->withHeader('Content-Type', 'image/png');
});


/**
 * Fetches and returns details for a specific user.
 * 
 * This route retrieves detailed information about a user based on the user ID extracted
 * from the request's attributes. This user ID is typically set by a prior authentication
 * middleware. It supports different user roles, including Global Administrator, User,
 * Organization Administrator, and Organization User.
 *
 * @param Request  $request  Slim's HTTP request object, containing user attributes.
 * @param Response $response Slim's HTTP response object for sending back the user details.
 * @param array    $args     Route parameters (unused in this function).
 *
 * @return Response A JSON response containing a success flag and the user's details or a message.
 */
$app->get('/backend/user/details', function (Request $request, Response $response, array $args) {
    // Initialize success flag to false.
    $success = false;

    // Extract user details from request attributes, typically set by authentication middleware.
    $user_details = $request->getAttribute('user');
    $user_id = $user_details['user_id'];

    // Access the Users class from the dependency container.
    $Users = $this->get('PANDORA\Users\Users');

    // Fetch user details from the database or user management service.
    $user_details = $Users->getUsersByUserId($user_id);

    // Check if user details were successfully retrieved.
    if ($user_details) {
        $success = true;
    }

    // Return the user details along with the success flag in a JSON response.
    return $response->withJson(["success" => $success, "message" => $user_details]);
});


/*
Register initial user into the system
 */

$app->post('/backend/user/register', function (Request $request, Response $response, array $args) {
	// Check if system is properly initialized
	$sysInit = false;

	$message = [];

	$users = $this->get('PANDORA\Users\Users');
	$config = $this->get('Noodlehaus\Config');
	$system = $this->get('PANDORA\System\System');
	$security = new \PANDORA\System\AuthSecurityService($this->get('Medoo\Medoo'));

	$parseCaptcha = function ($postData): ?array {
		if (!is_array($postData) || !array_key_exists('captcha', $postData) || $postData['captcha'] === null) {
			return null;
		}
		$raw = $postData['captcha'];
		if (is_array($raw)) {
			return $raw;
		}
		if (is_string($raw)) {
			$trimmed = trim($raw);
			if ($trimmed === '') {
				return null;
			}
			$decoded = json_decode($trimmed, true);
			return is_array($decoded) ? $decoded : null;
		}
		return null;
	};

	$rawPost = $request->getParsedBody();
	$post = is_array($rawPost) ? $rawPost : [];
	$captcha = $parseCaptcha($post);
	if ($captcha === null && isset($post['user']) && is_array($post['user'])) {
		$captcha = $parseCaptcha($post['user']);
	}

	$ip = \PANDORA\System\AuthSecurityService::resolveClientIp();
	$state = $security->checkState('register', $ip);

	if (!empty($state['locked'])) {
		$retryAfter = isset($state['retry_after']) ? max(1, (int) $state['retry_after']) : 60;
		return $response
			->withHeader('Retry-After', (string) $retryAfter)
			->withJson([
				'success' => false,
				'code' => 'rate_limited',
				'message' => ['Too many registration attempts. Please try again later.'],
				'retry_after' => $retryAfter,
				'requires_captcha' => true,
				'attempts_until_lockout' => 0,
				'recovery_key' => null,
				'account_type' => null
			], 429);
	}

	if (!empty($state['requires_captcha'])) {
		$captchaMissing = (
			$captcha === null ||
			empty($captcha['id']) ||
			!is_scalar($captcha['id']) ||
			trim((string) $captcha['id']) === '' ||
			!isset($captcha['answer']) ||
			!is_scalar($captcha['answer']) ||
			trim((string) $captcha['answer']) === ''
		);
		if ($captchaMissing) {
			return $response->withJson([
				'success' => false,
				'code' => 'captcha_required',
				'message' => ['Please complete the security verification code to continue.'],
				'requires_captcha' => true,
				'captcha' => $security->issueCaptcha('register', $ip),
				'attempts_until_lockout' => isset($state['attempts_until_lockout']) ? (int) $state['attempts_until_lockout'] : 0,
				'recovery_key' => null,
				'account_type' => null
			], 403);
		}
		if (!$security->verifyCaptcha('register', $ip, $captcha)) {
			$after = $security->recordFailure('register', $ip);
			if (!empty($after['locked'])) {
				$retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
				return $response
					->withHeader('Retry-After', (string) $retryAfter)
					->withJson([
						'success' => false,
						'code' => 'rate_limited',
						'message' => ['Too many registration attempts. Please try again later.'],
						'retry_after' => $retryAfter,
						'requires_captcha' => true,
						'attempts_until_lockout' => 0,
						'recovery_key' => null,
						'account_type' => null
					], 429);
			}
			return $response->withJson([
				'success' => false,
				'code' => 'captcha_invalid',
				'message' => ['Security verification code is incorrect or expired. Please try the new code.'],
				'requires_captcha' => true,
				'captcha' => $security->issueCaptcha('register', $ip),
				'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0,
				'recovery_key' => null,
				'account_type' => null
			], 403);
		}
	}

	// 1 - Create User account in database
	// 2 - Send validation email
	$user_id = null;
	$validation_hash = null;
	$issuedRecoveryKey = null;
	$assignedAccountType = null;
	/** @var \PANDORA\System\AdminService $AdminService */
	$AdminService = $this->get('PANDORA\System\AdminService');

	$totalUsersRegistered = $users->countTotalUsers();
	$this->get('Monolog\Logger')->info("PANDORA '/backend/user/register' Total registered users: " . $totalUsersRegistered);

	if (isset($post['user']) && is_array($post['user'])) {
		$userInput = $post['user'];
		$username = (isset($userInput['username']) && is_scalar($userInput['username'])) ? trim((string) $userInput['username']) : '';
		$email = (isset($userInput['email']) && is_scalar($userInput['email'])) ? trim((string) $userInput['email']) : '';
		$password = (isset($userInput['password']) && is_string($userInput['password'])) ? $userInput['password'] : '';

		$firstName = (isset($userInput['firstName']) && is_scalar($userInput['firstName'])) ? trim((string) $userInput['firstName']) : '';
		$lastName = (isset($userInput['lastName']) && is_scalar($userInput['lastName'])) ? trim((string) $userInput['lastName']) : '';
		$phoneNumber = (isset($userInput['phoneNumber']) && is_scalar($userInput['phoneNumber'])) ? trim((string) $userInput['phoneNumber']) : '';
		$registration_key = (isset($userInput['registration_key']) && is_scalar($userInput['registration_key'])) ? trim((string) $userInput['registration_key']) : '';

		$pwCharLen = function_exists('mb_strlen') ? mb_strlen($password, 'UTF-8') : strlen($password);
		if (!preg_match('/\A[a-zA-Z0-9._-]{3,32}\z/', $username)) {
			array_push($message, 'Username must be 3 to 32 characters and contain only letters, numbers, ".", "_", or "-".');
		}
		if ($email === '' || filter_var($email, FILTER_VALIDATE_EMAIL) === false) {
			array_push($message, 'Please enter a valid email address.');
		}
		if ($pwCharLen < 8 || strlen($password) > 128) {
			array_push($message, 'Password must be between 8 and 128 characters.');
		}
		if ($firstName === '') {
			array_push($message, 'First name is required.');
		}
		if ($lastName === '') {
			array_push($message, 'Last name is required.');
		}

		/** Evaluate registration policy, invite codes, and first-user Global Admin bootstrap **/
		$codeEval = $AdminService->evaluateRegistrationCode($registration_key, (int) $totalUsersRegistered);
		$codeAccepted = false;
		$codeChecked = true;
		if ($codeEval['valid'] === true) {
			$codeAccepted = true;
		} elseif ($codeEval['valid'] === null) {
			if (empty($message)) {
				$codeAccepted = (bool) $system->checkRegistrationKey($registration_key);
				if (!$codeAccepted) {
					$codeEval['reason'] = 'Invalid registration code.';
				}
			} else {
				// Defer outbound key verification until basic field errors are fixed
				$codeChecked = false;
			}
		}

		$account_type = (int) ($codeEval['assign_account_type'] ?? 2);
		if ($totalUsersRegistered < 1) {
			$account_type = 1;
		}

		/** Check is user-name or email is already registered **/
		$userExsistCheck = !empty($message);
		if ($codeChecked && !$codeAccepted) {
			$userExsistCheck = true;
			array_push($message, $codeEval['reason'] !== '' ? $codeEval['reason'] : "Registration code is not valid");
		}
		if ($username !== '') {
			$dbResults = $users->checkUserByUsername($username);
			if ($dbResults) {
				$userExsistCheck = true;
				array_push($message, "Username is not available");
			}
		}
		if ($email !== '') {
			$dbResults = $users->checkUserByEmail($email);
			if ($dbResults) {
				$userExsistCheck = true;
				array_push($message, "User already registered");
			}
		}

		/** Is user already registered in database? **/
		if ($userExsistCheck === false && $codeAccepted) {
			// Lets try to reset all data if there are no users registered in database!
			if ($totalUsersRegistered < 1) {
				/** Empty all database tables */
				$this->get('Monolog\Logger')->info("PANDORA '/backend/user/register' Reseting mysql tables");
				$system->reset();
				/** Initialize measurement variables */
				$this->get('Monolog\Logger')->info("PANDORA '/backend/user/register' Initialize measurement variables");
				$sysInit = $system->init();
			} else {
				$sysInit = true;
			}

			$validation_hash = bin2hex(random_bytes(16));
			$this->get('Monolog\Logger')->info("PANDORA '/backend/user/register' registering user role=" . $account_type);
			$forceRecovery = in_array($codeEval['mode'] ?? '', ['bootstrap', 'invite', 'atomiclab'], true);
			try {
				$user_id = $users->register($username, $password, $email, $firstName, $lastName, $phoneNumber, $registration_key, $validation_hash, $account_type, $forceRecovery);
			} catch (\InvalidArgumentException $e) {
				$user_id = null;
				array_push($message, $e->getMessage());
			}
			if ($user_id !== null && !empty($codeEval['invite_id'])) {
				$AdminService->consumeInviteCode((int) $codeEval['invite_id']);
			}
			if ($user_id !== null) {
				$issuedRecoveryKey = $users->getLastIssuedRecoveryKey();
				$assignedAccountType = $account_type;
				$post["user"]["user_id"] = $user_id;
			}
		}
	} else {
		array_push($message, 'Invalid registration payload.');
	}

	if ($user_id === null) {
		if (empty($message)) {
			array_push($message, 'Unable to create account. Please review your details and try again.');
		}
		$after = $security->recordFailure('register', $ip);
		if (!empty($after['locked'])) {
			$retryAfter = isset($after['retry_after']) ? max(1, (int) $after['retry_after']) : 60;
			return $response
				->withHeader('Retry-After', (string) $retryAfter)
				->withJson([
					'success' => false,
					'code' => 'rate_limited',
					'message' => ['Too many registration attempts. Please try again later.'],
					'retry_after' => $retryAfter,
					'requires_captcha' => true,
					'attempts_until_lockout' => 0,
					'recovery_key' => null,
					'account_type' => null
				], 429);
		}
		$requiresCaptcha = !empty($after['requires_captcha']);
		return $response->withJson([
			'success' => false,
			'code' => 'validation_error',
			'message' => $message,
			'requires_captcha' => (bool) $requiresCaptcha,
			'captcha' => $requiresCaptcha ? $security->issueCaptcha('register', $ip) : null,
			'attempts_until_lockout' => isset($after['attempts_until_lockout']) ? (int) $after['attempts_until_lockout'] : 0,
			'recovery_key' => null,
			'account_type' => null
		], 400);
	}

	$security->clearAccountIpFailures('register', $ip);
	$security->recordRegistrationSuccess($ip);

	return $response->withJson([
		"success" => true,
		"message" => $message,
		"recovery_key" => $issuedRecoveryKey,
		"account_type" => $assignedAccountType
	], 200);
});

/**
 * Verifies a user's email or account based on a validation hash.
 * 
 * This route is responsible for verifying a user's email or account by matching a provided
 * validation hash against records in the database. If the hash is valid and corresponds to a
 * user, the user's email status is updated to indicate verification. Success or failure is
 * communicated via a redirect for success or a JSON response for failure.
 *
 * @param Request  $request  Slim's HTTP request object, contains the validation hash as part of the route.
 * @param Response $response Slim's HTTP response object, used for redirecting or returning JSON data.
 * @param array    $args     Route parameters, including the 'validation_hash' obtained from the URL.
 *
 * @return Response Depending on the outcome, either redirects the user to a predefined URL or returns a JSON response with success status and message.
 */
$app->get('/backend/user/verify/{validation_hash:.*}', function (Request $request, Response $response, array $args) {
    // Default to a successful operation
    $success = true;
    // Initialize an empty message array to store potential error messages
    $message = [];

    // Retrieve configuration settings (e.g., for redirect URL)
    $config = $this->get('Noodlehaus\Config');
    // Get the redirect URL from the configuration
    $redirectURL = $config->get('default.frontend.server.url');

    // Extract the validation hash from the route parameters
    $validation_hash = $args['validation_hash'];

    // Validate the format of the validation hash (e.g., length check for MD5)
    if (strlen($validation_hash) === 32) {
        // Access the Users controller from the dependency container
        $controller = $this->get('PANDORA\Users\Users');
        // Check if the validation hash corresponds to a user
        $dbResults = $controller->checkUserByValidationHash($validation_hash);
        
        if ($dbResults) {
            // If a matching user is found, update their email status to verified
            $controller->updateField("users", ["email_status" => 1], ["id" => $dbResults["id"]]);
        } else {
            // Set success to false and add an error message if the hash is invalid
            $success = false;
            array_push($message, "Cannot validate user");
        }
    } else {
        // Set success to false if the hash does not meet the expected criteria
        $success = false;
    }

    // Redirect to a predefined URL on successful verification
    if ($success === true) {
        return $response->withRedirect($redirectURL);
    } else {
        // Return a JSON response with success status and error message(s) on failure
        return $response->withJson(["success" => $success, "message" => $message]);
    }
});
