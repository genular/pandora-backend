<?php

/**
 * @Author: LogIN-
 * @Date:   2018-04-03 12:22:33
 * @Last Modified by:   LogIN-
 * @Last Modified time: 2019-03-06 10:51:18
 */
namespace PANDORA\System;

use Composer\Script\Event;
use Symfony\Component\Yaml\Yaml;

class ComposerScripts {
	/**
	 * check if a string is JSON
	 * @param  [type] $string [description]
	 * @return [type]         [description]
	 */
	public static function json_validate($string) {
		// decode the JSON data
		json_decode($string);
		return (json_last_error() == JSON_ERROR_NONE);
	}
	/**
	 * Check if a string is a valid path or just regular content
	 * @param  string $path_or_content [description]
	 * @return [type]                  [description]
	 */
	public static function get_content(string $path_or_content) {
		$content = @file_exists($path_or_content)
		? file_get_contents($path_or_content)
		: $path_or_content;

		return $content;
	}

	/**
	 * Check whether a configuration secret/string is missing, empty, or a template placeholder.
	 * @param  mixed $value
	 * @return bool
	 */
	private static function isPlaceholderOrEmpty($value): bool {
		if (!is_string($value)) {
			return true;
		}
		$trimmed = trim($value);
		if ($trimmed === '') {
			return true;
		}
		$upper = strtoupper($trimmed);
		return in_array($upper, ['PLACEHOLDER', 'SECRET_PLACEHOLDER'], true)
			|| strpos($upper, 'PLACEHOLDER') === 0;
	}

	/**
	 * Parse an optional boolean environment variable.
	 * @param  string $envName
	 * @return bool|null
	 */
	private static function parseEnvBool(string $envName): ?bool {
		$raw = getenv($envName);
		if (!is_string($raw) || trim($raw) === '') {
			return null;
		}
		return filter_var(trim($raw), FILTER_VALIDATE_BOOLEAN, FILTER_NULL_ON_FAILURE);
	}

	/**
	 * Validate and normalize an HTTP(S) origin (scheme://host[:port]) for Nginx directives.
	 * @param  mixed $url
	 * @return string|null
	 */
	private static function extractOrigin($url): ?string {
		if (!is_string($url) || trim($url) === '') {
			return null;
		}
		$parts = parse_url(trim($url));
		if (!is_array($parts)) {
			return null;
		}
		$scheme = strtolower($parts['scheme'] ?? '');
		$host = $parts['host'] ?? '';
		if (!in_array($scheme, ['http', 'https'], true) || $host === '') {
			return null;
		}
		if (!preg_match('/^(\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)$/', $host)) {
			return null;
		}
		$origin = $scheme . '://' . $host;
		if (isset($parts['port'])) {
			$port = (int) $parts['port'];
			if ($port < 1 || $port > 65535) {
				return null;
			}
			$origin .= ':' . $port;
		}
		return $origin;
	}

	/**
	 * Ensure private runtime directory and standard subdirectories exist with mode 02770.
	 * Ignores chown/chgrp warnings when invoked as a non-root user.
	 * @param  string $runtimePath
	 * @return void
	 */
	private static function ensureRuntimeDirectories(string $runtimePath): void {
		$runtimePath = rtrim(trim($runtimePath), '/');
		if ($runtimePath === '' || $runtimePath === '/') {
			return;
		}
		$subdirs = [
			'',
			'downloads',
			'plots_cache',
			'php_cache',
			'php_sessions',
			'uploads',
			'locks',
			'extract',
		];
		$isRoot = function_exists('posix_geteuid') && posix_geteuid() === 0;
		$oldUmask = umask(0);
		try {
			foreach ($subdirs as $sub) {
				$dir = $sub === '' ? $runtimePath : ($runtimePath . '/' . $sub);
				if (!is_dir($dir)) {
					@mkdir($dir, 02770, true);
				}
				if (is_dir($dir)) {
					@chmod($dir, 02770);
					@chgrp($dir, 'www-data');
					if ($isRoot) {
						@chown($dir, 'genular');
					}
				}
			}
		} finally {
			umask($oldUmask);
		}
	}

	/**
	 * [generateDockerConfiguration description]
	 * @param  Event  $event [description]
	 * @return [type]        [description]
	 */
	public static function generateDockerConfiguration(Event $event) {
		$config_file = "config.example.yml";
		if (is_array($event->getArguments()) && isset($event->getArguments()[0])) {
			$config_file = "config.yml";
		}
		$config_path = realpath(__DIR__ . '/../../../../' . $config_file);
		$config = new \Noodlehaus\Config($config_path);
		$config = $config->all();

		$configuration_example = json_encode($config, JSON_PRETTY_PRINT);
		$output_path = __DIR__ . '/../../../../documentation/docker_images/configuration.json';

		file_put_contents($output_path, $configuration_example);
		if ($config_file === 'config.yml') {
			@chmod($output_path, 0600);
		}
	}
	/**
	 * array_merge_recursive does indeed merge arrays, but it converts values with duplicate
	 * keys to arrays rather than overwriting the value in the first array with the duplicate
	 * value in the second array, as array_merge does. I.e., with array_merge_recursive,
	 * this happens (documented behavior):
	 *
	 * array_merge_recursive(array('key' => 'org value'), array('key' => 'new value'));
	 *     => array('key' => array('org value', 'new value'));
	 *
	 * array_merge_recursive_distinct does not change the datatypes of the values in the arrays.
	 * Matching keys' values in the second array overwrite those in the first array, as is the
	 * case with array_merge, i.e.:
	 *
	 * array_merge_recursive_distinct(array('key' => 'org value'), array('key' => 'new value'));
	 *     => array('key' => array('new value'));
	 *
	 * Parameters are passed by reference, though only for performance reasons. They're not
	 * altered by this function.
	 *
	 * @param array $array1
	 * @param array $array2
	 * @return array
	 * @author Daniel <daniel (at) danielsmedegaardbuus (dot) dk>
	 * @author Gabriel Sobrinho <gabriel (dot) sobrinho (at) gmail (dot) com>
	 */
	public static function array_merge_recursive_distinct(array &$array1, array &$array2) {
		$merged = $array1;
		foreach ($array2 as $key => &$value) {
			if (is_array($value) && isset($merged[$key]) && is_array($merged[$key])) {
				$merged[$key] = self::array_merge_recursive_distinct($merged[$key], $value);
			} else {
				$merged[$key] = $value;
			}
		}
		return $merged;
	}

public static function updateNginxConfig($arguments, $updatePorts) {

    $repoRoot = realpath(__DIR__ . '/../../../..');

    // Define paths to the Nginx configuration files
    $configPaths = [
        'backend' => realpath('/etc/nginx/sites-available/genular.conf') ?: realpath($repoRoot . '/documentation/docker_images/base_image/images/genular/etc/nginx/sites-available/genular.conf'),
        'frontend' => realpath('/etc/nginx/sites-available/default') ?: realpath($repoRoot . '/documentation/docker_images/base_image/images/genular/etc/nginx/sites-available/default')
    ];

    $hardenedTemplates = [
        'backend' => [
            'marker' => '#BACKEND_PORT',
            'path' => realpath($repoRoot . '/documentation/docker_images/base_image/configs/etc/nginx/sites-available/genular.conf'),
        ],
        'frontend' => [
            'marker' => '#FRONTEND_PORT',
            'path' => realpath($repoRoot . '/documentation/docker_images/base_image/configs/etc/nginx/sites-available/default'),
        ],
    ];

    $frontendOrigin = self::extractOrigin($arguments['default']['frontend']['server']['url'] ?? null);
    $cspOrigins = [];
    foreach (['frontend', 'backend', 'analysis', 'plots'] as $svc) {
        $origin = self::extractOrigin($arguments['default'][$svc]['server']['url'] ?? null);
        if ($origin !== null && !in_array($origin, $cspOrigins, true)) {
            $cspOrigins[] = $origin;
        }
    }
    $cspOriginsStr = count($cspOrigins) > 0
        ? implode(' ', $cspOrigins)
        : 'http://localhost:3010 http://localhost:3011 http://localhost:3012 http://localhost:3013';

    $success = false;

    // Check if configuration files exist
    foreach ($configPaths as $key => $path) {
        if (!$path) {
            echo ucfirst($key) . " Nginx configuration file not found!\n";
            continue;
        }
        
        // Load the Nginx config file
        $nginxConfig = file_get_contents($path);
        if ($nginxConfig === false) {
            echo "Failed to read " . ucfirst($key) . " Nginx configuration file!\n";
            continue;
        }

        // Upgrade legacy Docker marker-based vhosts in place to the hardened repo template
        $tplInfo = $hardenedTemplates[$key] ?? null;
        if (
            $tplInfo
            && $tplInfo['path']
            && is_readable($tplInfo['path'])
            && strpos($nginxConfig, $tplInfo['marker']) !== false
            && strpos($nginxConfig, '# PANDORA_HARDENED_VHOST_V2') === false
        ) {
            $tplContent = file_get_contents($tplInfo['path']);
            if ($tplContent !== false) {
                echo "==> Upgrading " . ucfirst($key) . " Docker Nginx configuration to hardened V2 template.\n";
                $nginxConfig = $tplContent;
            }
        }

		// Define markers and the corresponding URLs and ports from arguments
		$placeholders = [
		    '#BACKEND_URL' => $arguments['default']['backend']['server']['url'] ?? null,
		    '#ANALYSIS_URL' => $arguments['default']['analysis']['server']['url'] ?? null,
		    '#PLOTS_URL' => $arguments['default']['plots']['server']['url'] ?? null,
		    '#FRONTEND_URL' => $arguments['default']['frontend']['server']['url'] ?? null,

		    '#BACKEND_PORT' => $arguments['default']['backend']['server']['url'] ?? null,
		    '#ANALYSIS_PORT' => $arguments['default']['analysis']['server']['url'] ?? null,
		    '#PLOTS_PORT' => $arguments['default']['plots']['server']['url'] ?? null,
		    '#FRONTEND_PORT' => $arguments['default']['frontend']['server']['url'] ?? null,
		];

		// Replace each marker with the actual hostname and port if provided
		foreach ($placeholders as $marker => $value) {
		    if ($value && self::extractOrigin($value) !== null) {
		    	echo "==> Processing marker: $marker - $value\n";

	            $parsedUrl = parse_url(trim($value));
	            $hostname = $parsedUrl['host'] ?? null;

		        // If the marker is a URL, extract the hostname
		        if (strpos($marker, '_URL') !== false) {
		            // Replace URLs with hostname in server_name directives
		            if ($hostname && preg_match('/^(\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)$/', $hostname) && strpos($nginxConfig, $marker) !== false) {
		                echo "==> Updating Nginx configuration for $marker with new hostname: $hostname\n";
		                $nginxConfig = preg_replace(
		                    "/server_name\s+\S+\s*;\s*" . preg_quote($marker, '/') . "/m",
		                    "server_name $hostname; $marker",
		                    $nginxConfig
		                );
		            } else {
		                echo "==> No $marker found or hostname is invalid.\n";
		            }
		        }

		        // If the marker is a PORT, update the listen directive
		        if (strpos($marker, '_PORT') !== false && $updatePorts) {
		            $port = (int) ($parsedUrl['port'] ?? (strtolower($parsedUrl['scheme'] ?? 'http') === 'https' ? 443 : 80));
		            if ($port < 1 || $port > 65535) {
		                echo "==> Invalid port skipped for marker $marker.\n";
		                continue;
		            }
		            
		            echo "==> Updating Nginx configuration for $marker with new port: $port\n";
		            
		            // Split the configuration into lines to handle line-by-line replacements
		            $lines = explode("\n", $nginxConfig);
		            $newConfig = [];

		            foreach ($lines as $line) {
		                // Check if the line contains the #MARKER and replace if it matches
		                if (strpos($line, $marker) !== false) {
		                    preg_match('/^(\s*)/', $line, $indentMatch);
		                    $indent = $indentMatch[1] ?? '';
		                    echo "==> Replacing line with port: $port for marker $marker\n";
		                    
		                    // Determine if this is an IPv6 or IPv4 listen directive
		                    if (strpos($line, '[::]') !== false) {
		                        // IPv6 listen directive
		                        $newConfig[] = "{$indent}listen [::]:$port; $marker";
		                    } else {
		                        // IPv4 listen directive
		                        $newConfig[] = "{$indent}listen $port; $marker";
		                    }
		                } else {
		                    // Keep the line unchanged
		                    $newConfig[] = $line;
		                }
		            }

		            // Rebuild the config from modified lines
		            $nginxConfig = implode("\n", $newConfig);
		        }
		    }
		}

		// Sync CORS preflight origin marker for analysis/plots vhosts
		if ($frontendOrigin !== null && strpos($nginxConfig, '#FRONTEND_ORIGIN') !== false) {
		    $nginxConfig = preg_replace_callback(
		        '/^(\s*)add_header\s+"Access-Control-Allow-Origin"\s+.*?;\s*#FRONTEND_ORIGIN$/m',
		        function ($matches) use ($frontendOrigin) {
		            return $matches[1] . 'add_header "Access-Control-Allow-Origin" "' . $frontendOrigin . '" always; #FRONTEND_ORIGIN';
		        },
		        $nginxConfig
		    );
		}

		// Sync Content-Security-Policy allowed origins marker on frontend vhost
		if (strpos($nginxConfig, '#PANDORA_CSP') !== false) {
		    $cspPolicy = "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: blob: {$cspOriginsStr}; connect-src 'self' {$cspOriginsStr}; frame-src 'self' blob: {$cspOriginsStr}; worker-src 'self' blob:; object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self';";
		    $nginxConfig = preg_replace_callback(
		        '/^(\s*)add_header\s+Content-Security-Policy\s+.*?;\s*#PANDORA_CSP$/m',
		        function ($matches) use ($cspPolicy) {
		            return $matches[1] . 'add_header Content-Security-Policy "' . $cspPolicy . '" always; #PANDORA_CSP';
		        },
		        $nginxConfig
		    );
		}


        // Write updated config back to the file
        if (is_writable($path)) {
            $bytesWritten = file_put_contents($path, $nginxConfig);
            if ($bytesWritten === false) {
                echo "Failed to update " . ucfirst($key) . " Nginx configuration!\n";
            } else {
                echo ucfirst($key) . " Nginx configuration successfully updated with new hostnames and ports!\n";
                $success = true;
            }
        } else {
            echo "Permission denied: Cannot write to Nginx configuration at $path. Please adjust permissions.\n";
        }
    }

    // Reload Nginx if changes were made successfully and config syntax validates
    if ($success) {
        $output = [];
        $returnCode = 0;
        exec('sudo supervisorctl status nginx:nginx_00', $output, $returnCode);

        if ($returnCode === 0 || $returnCode === 3) { // Supervisor is running and managing Nginx
            $testOut = [];
            $testCode = 0;
            exec('sudo nginx -t 2>&1', $testOut, $testCode);
            if ($testCode !== 0) {
                echo "==> ERROR: nginx -t failed; skipping Nginx reload.\n";
                echo implode("\n", $testOut) . "\n";
                return;
            }
            echo "==> Reloading Nginx via Supervisor...\n";
            exec('sudo supervisorctl restart nginx:nginx_00', $output, $returnCode);
            
            if ($returnCode === 0) {
                echo "==> Nginx reloaded successfully.\n";
            } else {
                echo "==> Failed to reload Nginx via Supervisor.\n";
            }
        } else {
            echo "==> Supervisor not managing Nginx or not running. Skipping restart.\n";
        }
    }
}


	/**
	 * [updateConfiguration description]
	 * @param  Event  $event [description]
	 * @return [type]        [description]
	 */
	public static function updateConfiguration(Event $event) {

		if (is_array($event->getArguments()) && isset($event->getArguments()[0])) {
			$argument = trim($event->getArguments()[0]);


			$argument = self::get_content($argument);

			if (self::json_validate($argument)) {
				$arguments = json_decode($argument, true);
				if (!is_array($arguments)) {
					$arguments = [];
				}

				// Check for environment variables
				$frontendUrl = getenv('SERVER_FRONTEND_URL') ?: ($arguments['default']['frontend']['server']['url'] ?? null);

				$backendUrl = getenv('SERVER_BACKEND_URL') ?: ($arguments['default']['backend']['server']['url'] ?? null);
				$analysisUrl = getenv('SERVER_ANALYSIS_URL') ?: ($arguments['default']['analysis']['server']['url'] ?? null);
				$plotsUrl = getenv('SERVER_PLOTS_URL') ?: ($arguments['default']['plots']['server']['url'] ?? null);

				// Update $arguments with the environment variable values if they are set
				if ($frontendUrl) {
					$arguments['default']['frontend']['server']['url'] = $frontendUrl;
				}
				if ($backendUrl) {
					$arguments['default']['backend']['server']['url'] = $backendUrl;
				}
				if ($analysisUrl) {
					$arguments['default']['analysis']['server']['url'] = $analysisUrl;
				}
				if ($plotsUrl) {
					$arguments['default']['plots']['server']['url'] = $plotsUrl;
				}

				// Never let empty or template placeholder overlay entries overwrite existing generated secrets
				if (isset($arguments['default']['salt']) && self::isPlaceholderOrEmpty($arguments['default']['salt'])) {
					unset($arguments['default']['salt']);
				}
				if (isset($arguments['default']['secret']) && self::isPlaceholderOrEmpty($arguments['default']['secret'])) {
					unset($arguments['default']['secret']);
				}
				if (isset($arguments['default']['storage']['local']['data_path']) && self::isPlaceholderOrEmpty($arguments['default']['storage']['local']['data_path'])) {
					unset($arguments['default']['storage']['local']['data_path']);
				}

				// Bridge optional security and storage env vars into config.yml without clearing pre-existing values when unset
				$envAppKey = getenv('PANDORA_APP_KEY');
				$envAppKey = is_string($envAppKey) ? trim($envAppKey) : '';
				$envTrustedProxies = getenv('PANDORA_TRUSTED_PROXIES');
				$trustedProxiesList = [];
				if (is_string($envTrustedProxies) && trim($envTrustedProxies) !== '') {
					foreach (explode(',', $envTrustedProxies) as $proxyEntry) {
						$proxyEntry = trim($proxyEntry);
						if ($proxyEntry !== '') {
							$trustedProxiesList[] = $proxyEntry;
						}
					}
				}
				$envTrustCloudflare = self::parseEnvBool('PANDORA_TRUST_CLOUDFLARE_HEADERS');
				$envRuntimePath = getenv('PANDORA_RUNTIME_PATH');
				$envRuntimePath = is_string($envRuntimePath) ? rtrim(trim($envRuntimePath), '/') : '';

				if ($envAppKey !== '') {
					$arguments['default']['security']['app_key'] = $envAppKey;
				} elseif (isset($arguments['default']['security']['app_key']) && self::isPlaceholderOrEmpty($arguments['default']['security']['app_key'])) {
					unset($arguments['default']['security']['app_key']);
				}

				if (count($trustedProxiesList) > 0) {
					$arguments['default']['security']['trusted_proxies'] = $trustedProxiesList;
				} elseif (isset($arguments['default']['security']['trusted_proxies']) && empty($arguments['default']['security']['trusted_proxies'])) {
					unset($arguments['default']['security']['trusted_proxies']);
				}

				if ($envTrustCloudflare !== null) {
					$arguments['default']['security']['trust_cloudflare_headers'] = $envTrustCloudflare;
				}

				if ($envRuntimePath !== '' && $envRuntimePath !== '/') {
					$arguments['default']['storage']['runtime_path'] = $envRuntimePath;
				} elseif (isset($arguments['default']['storage']['runtime_path']) && self::isPlaceholderOrEmpty($arguments['default']['storage']['runtime_path'])) {
					unset($arguments['default']['storage']['runtime_path']);
				}

				if (isset($arguments['default']['security']) && empty($arguments['default']['security'])) {
					unset($arguments['default']['security']);
				}
				if (isset($arguments['default']['storage']) && empty($arguments['default']['storage'])) {
					unset($arguments['default']['storage']);
				}

				$repoRoot = realpath(__DIR__ . '/../../../..');
				$config_path = $repoRoot . '/config.yml';
				if (!file_exists($config_path)) {
					$example_path = $repoRoot . '/config.example.yml';
					if (file_exists($example_path)) {
						$oldUmask = umask(0027);
						try {
							copy($example_path, $config_path);
						} finally {
							umask($oldUmask);
						}
						@chmod($config_path, 0640);
					} else {
						echo "==> ERROR: Neither config.yml nor config.example.yml exists!\r\n";
						return;
					}
				}

				$config = new \Noodlehaus\Config($config_path);
				$config = $config->all();

				$result = self::array_merge_recursive_distinct($config, $arguments);
				if (count($trustedProxiesList) > 0) {
					$result['default']['security']['trusted_proxies'] = $trustedProxiesList;
				}

				// Ensure security defaults without overwriting existing user selections
				if (!isset($result['default']['security']) || !is_array($result['default']['security'])) {
					$result['default']['security'] = [];
				}
				if (empty($result['default']['security']['trusted_proxies']) || !is_array($result['default']['security']['trusted_proxies'])) {
					$result['default']['security']['trusted_proxies'] = ['127.0.0.1', '::1'];
				}
				if (!array_key_exists('trust_cloudflare_headers', $result['default']['security'])) {
					$result['default']['security']['trust_cloudflare_headers'] = false;
				}
				if (!array_key_exists('allow_http_system_reset', $result['default']['security'])) {
					$result['default']['security']['allow_http_system_reset'] = false;
				}

				// Auto-generate CSPRNG hex values when missing, empty, or placeholder
				if (self::isPlaceholderOrEmpty($result['default']['salt'] ?? null)) {
					$result['default']['salt'] = bin2hex(random_bytes(16));
					echo "==> Generated CSPRNG default.salt.\n";
				}
				if (self::isPlaceholderOrEmpty($result['default']['secret'] ?? null)) {
					$result['default']['secret'] = bin2hex(random_bytes(32));
					echo "==> Generated CSPRNG default.secret.\n";
				}
				if (self::isPlaceholderOrEmpty($result['default']['security']['app_key'] ?? null)) {
					$result['default']['security']['app_key'] = bin2hex(random_bytes(32));
					echo "==> Generated CSPRNG default.security.app_key.\n";
				}

				// Resolve private runtime directory outside /tmp and ensure subdirectories exist (02770)
				if (self::isPlaceholderOrEmpty($result['default']['storage']['runtime_path'] ?? null)) {
					$dataPath = $result['default']['storage']['local']['data_path'] ?? '';
					if (!self::isPlaceholderOrEmpty($dataPath)) {
						$normalizedDataPath = rtrim(trim($dataPath), '/');
						$parentDir = dirname($normalizedDataPath);
						if ($parentDir === '.' || $parentDir === '') {
							$runtimePath = $repoRoot . '/runtime';
						} elseif ($parentDir === '/') {
							$runtimePath = '/runtime';
						} else {
							$runtimePath = $parentDir . '/runtime';
						}
					} else {
						$runtimePath = $repoRoot . '/runtime';
					}
					$result['default']['storage']['runtime_path'] = $runtimePath;
				} else {
					$result['default']['storage']['runtime_path'] = rtrim(trim($result['default']['storage']['runtime_path']), '/');
				}
				self::ensureRuntimeDirectories($result['default']['storage']['runtime_path']);

				// Default debug to false for backend services unless explicitly overridden to true
				foreach (['analysis', 'plots', 'backend'] as $serviceKey) {
					if (array_key_exists('debug', $arguments['default'][$serviceKey]['server'] ?? [])) {
						$explicitDebug = $arguments['default'][$serviceKey]['server']['debug'];
						$parsedDebug = filter_var($explicitDebug, FILTER_VALIDATE_BOOLEAN, FILTER_NULL_ON_FAILURE);
						$result['default'][$serviceKey]['server']['debug'] = ($parsedDebug === true);
					} elseif (!array_key_exists('debug', $result['default'][$serviceKey]['server'] ?? [])) {
						$result['default'][$serviceKey]['server']['debug'] = false;
					}
				}
				if (isset($result['default']['analysis_python']['server']) && is_array($result['default']['analysis_python']['server'])) {
					if (array_key_exists('debug', $arguments['default']['analysis_python']['server'] ?? [])) {
						$parsedDebug = filter_var($arguments['default']['analysis_python']['server']['debug'], FILTER_VALIDATE_BOOLEAN, FILTER_NULL_ON_FAILURE);
						$result['default']['analysis_python']['server']['debug'] = ($parsedDebug === true);
					} elseif (!array_key_exists('debug', $result['default']['analysis_python']['server'])) {
						$result['default']['analysis_python']['server']['debug'] = false;
					}
				}

				// Check if any service URL is set before updating Nginx
				if ($frontendUrl || $backendUrl || $analysisUrl || $plotsUrl) {
					self::updateNginxConfig($result, true);
				} else {
					echo "Skipping Nginx configuration update: One or more environment variables are not set.\n";
				}

				try {
					$yaml = Yaml::dump($result, 6, 4);
					$oldUmask = umask(0027);
					try {
						file_put_contents($config_path, $yaml);
					} finally {
						umask($oldUmask);
					}
					@chmod($config_path, 0640);
					@chgrp($config_path, 'www-data');
					if (function_exists('posix_geteuid') && posix_geteuid() === 0) {
						@chown($config_path, 'genular');
					}
					echo "Configuration successfully changed!\r\n";
				} catch (\Throwable $exception) {
					printf('Unable to save the YAML string: %s', $exception->getMessage());
				}
			} else {
				echo "==> ERROR: Cannot validate JSON arguments, please check syntax!\r\n";
			}
		} else {
			echo "Cannot detect any arguments! Skipping... \r\n";
		}
	}
}
