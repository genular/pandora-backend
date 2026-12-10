<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2026-12-09 00:00:00
 */
namespace PANDORA\Helpers;

use Noodlehaus\Config as Config;
use \Monolog\Logger;

/**
 * Atomic JSON-only file-backed key-value cache stored inside PANDORA's private
 * runtime directory (02770/0660). Replaces PHP object unserialize() caching to
 * eliminate local gadget-chain deserialization risk (SEC-13).
 */
class Cache {
	protected $cacheDir;
	protected $Config;
	protected $logger;

	public function __construct(
		Logger $logger,
		Config $Config
	) {
		$this->logger = $logger;
		$this->Config = $Config;
		$this->cacheDir = Helpers::resolveRuntimePath($this->Config, 'php_cache');
	}

	private function keyPath($key): string {
		$hash = hash('sha256', (string) $key);
		return $this->cacheDir . DIRECTORY_SEPARATOR . $hash . '.json';
	}

	/**
	 * Ensure directory hierarchy exists with group-shared non-world-writable mode (02770).
	 */
	public function createDirectory($uri) {
		$uri = rtrim((string) $uri, '/');
		if ($uri === '') {
			return false;
		}
		if (is_dir($uri)) {
			return true;
		}
		if (!@mkdir($uri, 02770, true) && !is_dir($uri)) {
			return false;
		}
		@chmod($uri, 02770);
		return true;
	}

	/**
	 * Recursively deletes directory without following symlinks.
	 */
	public function rrmdir($dir) {
		if (!is_dir($dir) || is_link($dir)) {
			return;
		}
		$objects = @scandir($dir);
		if (!is_array($objects)) {
			return;
		}
		foreach ($objects as $object) {
			if ($object === '.' || $object === '..') {
				continue;
			}
			$full = $dir . DIRECTORY_SEPARATOR . $object;
			if (!is_link($full) && is_dir($full)) {
				$this->rrmdir($full);
			} else {
				@unlink($full);
			}
		}
		@rmdir($dir);
	}

	/**
	 * Retrieves an item from the cache (returns false on miss/expiry/corruption).
	 */
	public function get($key) {
		$path = $this->keyPath($key);
		if (is_link($path) || !is_file($path)) {
			return false;
		}
		$raw = @file_get_contents($path);
		if (!is_string($raw) || $raw === '') {
			return false;
		}
		$decoded = json_decode($raw, true);
		if (!is_array($decoded) || !array_key_exists('v', $decoded)) {
			@unlink($path);
			return false;
		}
		$exp = isset($decoded['exp']) ? (int) $decoded['exp'] : 0;
		if ($exp > 0 && time() >= $exp) {
			@unlink($path);
			return false;
		}
		return $decoded['v'];
	}

	/**
	 * Stores a JSON-serializable value atomically with optional TTL in seconds.
	 * Matches Scrapbook semantics where values > 30 days are treated as Unix timestamps.
	 */
	public function set($key, $value, $expire = 0) {
		if (!is_dir($this->cacheDir) && !$this->createDirectory($this->cacheDir)) {
			return false;
		}
		$exp = 0;
		$expireInt = (int) $expire;
		if ($expireInt > 0) {
			$exp = ($expireInt > 2592000) ? $expireInt : (time() + $expireInt);
		}
		$encoded = json_encode(['exp' => $exp, 'v' => $value], JSON_UNESCAPED_SLASHES);
		if ($encoded === false) {
			return false;
		}
		$path = $this->keyPath($key);
		try {
			$tmp = $path . '.tmp.' . bin2hex(random_bytes(6));
		} catch (\Throwable $e) {
			$tmp = $path . '.tmp.' . getmypid();
		}
		if (@file_put_contents($tmp, $encoded, LOCK_EX) === false) {
			@unlink($tmp);
			return false;
		}
		@chmod($tmp, 0660);
		if (!@rename($tmp, $path)) {
			@unlink($tmp);
			return false;
		}
		return true;
	}

	/**
	 * Retrieves a JSON-encoded array item from the cache.
	 */
	public function getArray($key) {
		$cache = $this->get($key);
		if ($cache === false) {
			return false;
		}
		if (is_array($cache)) {
			return $cache;
		}
		if (is_string($cache)) {
			$decoded = json_decode($cache, true);
			return is_array($decoded) ? $decoded : false;
		}
		return false;
	}

	/**
	 * Stores an array item in the cache.
	 */
	public function setArray($key, $value, $expire = 0) {
		$encoded = json_encode($value);
		if ($encoded === false) {
			return false;
		}
		return $this->set($key, $encoded, $expire);
	}

	/**
	 * Deletes an item from the cache.
	 */
	public function delete($key) {
		$path = $this->keyPath($key);
		if (is_link($path) || is_file($path)) {
			return @unlink($path);
		}
		return false;
	}

	/**
	 * Retrieves multiple items at once.
	 */
	public function getMulti($keys) {
		$out = [];
		if (!is_array($keys)) {
			return $out;
		}
		foreach ($keys as $key) {
			$val = $this->get($key);
			if ($val !== false) {
				$out[$key] = $val;
			}
		}
		return $out;
	}

	/**
	 * Stores multiple values at once.
	 */
	public function setMulti($items, $expire = 0) {
		$out = [];
		if (!is_array($items)) {
			return $out;
		}
		foreach ($items as $key => $value) {
			$out[$key] = $this->set($key, $value, $expire);
		}
		return $out;
	}

	/**
	 * Deletes multiple items at once.
	 */
	public function deleteMulti($keys) {
		$out = [];
		if (!is_array($keys)) {
			return $out;
		}
		foreach ($keys as $key) {
			$out[$key] = $this->delete($key);
		}
		return $out;
	}

	/**
	 * Flushes all cached JSON files inside this cache directory.
	 */
	public function flush() {
		if (!is_dir($this->cacheDir)) {
			return true;
		}
		$entries = @scandir($this->cacheDir);
		if (!is_array($entries)) {
			return false;
		}
		foreach ($entries as $entry) {
			if ($entry === '.' || $entry === '..') {
				continue;
			}
			$full = $this->cacheDir . DIRECTORY_SEPARATOR . $entry;
			if (!is_link($full) && is_file($full) && substr($entry, -5) === '.json') {
				@unlink($full);
			}
		}
		return true;
	}
}
