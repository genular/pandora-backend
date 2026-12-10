<?php

/**
 * @Author: LogIN-
 * @Date:   2019-01-22 10:16:35
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-12-10 10:40:46
 */

// Bootstrap the app environment.
chdir(dirname(__DIR__));

if (PHP_SAPI == 'cli-server') {
	// To help the built-in PHP dev server, check if the request was actually for
	// something inside __DIR__ (never /downloads/) which should be served statically
	$url = parse_url($_SERVER['REQUEST_URI']);
	$reqPath = isset($url['path']) ? (string) $url['path'] : '';
	$publicRoot = realpath(__DIR__);
	$file = $publicRoot !== false ? realpath($publicRoot . '/' . ltrim($reqPath, '/')) : false;
	if (
		$file !== false &&
		$publicRoot !== false &&
		strpos($file, $publicRoot . DIRECTORY_SEPARATOR) === 0 &&
		strpos($file, $publicRoot . DIRECTORY_SEPARATOR . 'downloads' . DIRECTORY_SEPARATOR) !== 0 &&
		!is_link($file) &&
		is_file($file)
	) {
		return false;
	}
}
require 'vendor/autoload.php';

// Align PHP default timezone dynamically with the host/container OS timezone (or explicit TZ env)
date_default_timezone_set(\PANDORA\Helpers\Helpers::resolveSystemTimezone());

// Suppress raw error output in HTTP responses; send errors to the configured log instead
ini_set('display_errors', '0');
ini_set('display_startup_errors', '0');
ini_set('log_errors', '1');
error_reporting(E_ALL ^ E_DEPRECATED);

// Guard the public readiness probe if config.yml is temporarily absent or mid-write during startup.
if (PHP_SAPI !== 'cli') {
	$rawReqPath = (string) parse_url((string) ($_SERVER['REQUEST_URI'] ?? ''), PHP_URL_PATH);
	$reqMethod = strtoupper((string) ($_SERVER['REQUEST_METHOD'] ?? 'GET'));
	if ($rawReqPath === '/backend/system/ready' && ($reqMethod === 'GET' || $reqMethod === 'HEAD')) {
		if (\PANDORA\System\SystemReadinessService::loadConfigSafely() === null) {
			\PANDORA\System\SystemReadinessService::emitPreBootUnavailable();
			exit;
		}
	}
}

// Instantiate the app
$settings = require 'source/config/settings.php';

/** Check if application is called from command line
 *	and add command line support should be called like this:
 *  php pandora-backend/server/backend/public/index.php backend/system/status/health
 *  php public/index.php backend/system/cron
 */
if (PHP_SAPI == 'cli') {
	$argv = $GLOBALS['argv'];
	array_shift($argv);

	$pathInfo = implode('/', $argv);
	$env = \Slim\Http\Environment::mock(['REQUEST_METHOD' => 'GET', 'REQUEST_URI' => '/' . $pathInfo]);
	$settings['environment'] = $env;
}



// Using a different container
// http://discourse.slimframework.com/t/using-a-different-container/1029
// https://akrabat.com/replacing-pimple-in-a-slim-3-application/
$container = new \League\Container\Container;
$container->delegate(new \Slim\Container($settings));

// Required to enable auto wiring with per-request resolution caching
// (League\Container 2.x ReflectionContainer lacks cacheResolutions()).
// https://jenssegers.com/73/dependency-injection-with-league-s-new-container
$container->delegate(
	new class extends \League\Container\ReflectionContainer {
		/** @var array<string, object> */
		private $resolved = [];
		/** @var array<string, bool> */
		private $existsCache = [];

		public function has($alias) {
			$key = ltrim((string) $alias, '\\');
			if (!array_key_exists($key, $this->existsCache)) {
				$this->existsCache[$key] = parent::has($alias);
			}
			return $this->existsCache[$key];
		}

		public function get($alias, array $args = []) {
			$key = ltrim((string) $alias, '\\');
			if (empty($args) && array_key_exists($key, $this->resolved)) {
				return $this->resolved[$key];
			}
			$instance = parent::get($alias, $args);
			if (empty($args)) {
				$this->resolved[$key] = $instance;
			}
			return $instance;
		}
	}
);

$app = new \Slim\App($container);

// Set up dependencies
require 'source/dependencies/main.php';

// Only check outbound connectivity when remote S3 storage is configured outside Docker
// (FileSystem uses local storage otherwise; Helpers::isConnected() caches 'online'/'offline' for 120s).
$appSettings = $container->get('settings');
if (!empty($appSettings['is_docker'])) {
	$appSettings['is_connected'] = false;
} else {
	$s3Secret = $container->get(\Noodlehaus\Config::class)->get('default.storage.s3.secret');
	$s3Configured = is_string($s3Secret) && trim($s3Secret) !== '' && $s3Secret !== 'PLACEHOLDER';
	$appSettings['is_connected'] = $s3Configured
		? (bool) $container->get(\PANDORA\Helpers\Helpers::class)->isConnected()
		: false;
}

// Register middleware
require 'source/middlewares/main.php';

// Register routes
require 'source/routes/main.php';

// Run app
$app->run();
