#!/bin/bash
# @Author: LogIN-
# @Date:   2019-04-08 13:15:08
# @Last Modified by:   LogIN-
# @Last Modified time: 2019-04-15 08:30:26

CUSTOM_MOUNT=n
BACKEND_DIR="/var/www/genular/pandora-backend"
CONFIG_FILE="${BACKEND_DIR}/config.yml"

ensure_runtime_tree() {
	local base_dir="${1%/}"
	sudo mkdir -p \
		"${base_dir}" \
		"${base_dir}/downloads" \
		"${base_dir}/plots_cache" \
		"${base_dir}/php_cache" \
		"${base_dir}/php_sessions" \
		"${base_dir}/uploads" \
		"${base_dir}/locks" \
		"${base_dir}/locks/cancel" \
		"${base_dir}/extract" \
		"${base_dir}/tmp"
	sudo chown -R genular:www-data "${base_dir}"
	sudo chmod 2770 \
		"${base_dir}" \
		"${base_dir}/downloads" \
		"${base_dir}/plots_cache" \
		"${base_dir}/php_cache" \
		"${base_dir}/php_sessions" \
		"${base_dir}/uploads" \
		"${base_dir}/locks" \
		"${base_dir}/locks/cancel" \
		"${base_dir}/extract" \
		"${base_dir}/tmp"
	# Atomically maintain /mnt/runtime_active symlink for Nginx X-Accel-Redirect plots_cache streaming
	local runtime_link_tmp="/mnt/.runtime_active.tmp.$$"
	if sudo ln -sfn "${base_dir}" "${runtime_link_tmp}" && sudo mv -Tf "${runtime_link_tmp}" /mnt/runtime_active; then
		:
	else
		sudo rm -f "${runtime_link_tmp}" 2>/dev/null || true
		sudo ln -sfn "${base_dir}" /mnt/runtime_active
	fi
}

needs_storage_post_install() {
	local target_data="${1%/}"
	local target_runtime="${2%/}"
	local site_conf

	for site_conf in /etc/nginx/sites-available/genular.conf /etc/nginx/sites-available/default; do
		if [ -f "$site_conf" ] && ! grep -q '# PANDORA_HARDENED_VHOST_V2' "$site_conf"; then
			return 0
		fi
	done

	if [ ! -r "$CONFIG_FILE" ] || [ ! -r "${BACKEND_DIR}/server/backend/vendor/autoload.php" ]; then
		return 0
	fi

	if /usr/bin/php8.2 -r '
		$cfgFile = $argv[1];
		$autoload = $argv[2];
		$wantData = rtrim($argv[3], "/");
		$wantRuntime = rtrim($argv[4], "/");
		require_once $autoload;
		try {
			$y = \Symfony\Component\Yaml\Yaml::parseFile($cfgFile);
		} catch (\Throwable $e) {
			exit(1);
		}
		$gotData = rtrim(trim((string)($y["default"]["storage"]["local"]["data_path"] ?? "")), "/");
		$gotRuntime = rtrim(trim((string)($y["default"]["storage"]["runtime_path"] ?? "")), "/");
		exit(($gotData === $wantData && $gotRuntime === $wantRuntime) ? 0 : 1);
	' "$CONFIG_FILE" "${BACKEND_DIR}/server/backend/vendor/autoload.php" "$target_data" "$target_runtime" >/dev/null 2>&1; then
		return 1
	fi
	return 0
}

# Keep MariaDB bound strictly to loopback
if [ -f /etc/mysql/mariadb.conf.d/50-server.cnf ]; then
	sudo sed -i 's/^[[:space:]]*skip-bind-address/# skip-bind-address/' /etc/mysql/mariadb.conf.d/50-server.cnf
	if grep -qE '^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=' /etc/mysql/mariadb.conf.d/50-server.cnf; then
		sudo sed -i -E 's/^[[:space:]]*#?[[:space:]]*bind-address[[:space:]]*=.*/bind-address\t\t= 127.0.0.1/' /etc/mysql/mariadb.conf.d/50-server.cnf
	else
		sudo sed -i '/^\[mysqld\]/a bind-address\t\t= 127.0.0.1' /etc/mysql/mariadb.conf.d/50-server.cnf
	fi
fi

if mountpoint -q /mnt/usrdata
then
	CUSTOM_MOUNT=y
	INITIAL_RUNTIME_DIR="${PANDORA_RUNTIME_PATH:-/mnt/usrdata/runtime}"
else
	INITIAL_RUNTIME_DIR="${PANDORA_RUNTIME_PATH:-/mnt/runtime}"
fi
RUNTIME_DIR="$INITIAL_RUNTIME_DIR"

# Atomically publish startup phase milestones for GET /backend/system/ready (0640 genular:www-data)
write_startup_state() {
	local stage="$1"
	local storage_done="$2"
	local config_done="$3"
	local migrations_done="$4"
	local ready="$5"
	local now_iso target_dir tmp_file base_runtime
	base_runtime="${RUNTIME_DIR:-$INITIAL_RUNTIME_DIR}"
	now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "")"
	for target_dir in "$base_runtime" "/mnt/runtime"; do
		[ -n "$target_dir" ] || continue
		[ -d "$target_dir" ] || continue
		tmp_file="$(sudo mktemp "${target_dir}/.startup_state.XXXXXX" 2>/dev/null)" || continue
		printf '{"stage":"%s","storage_done":%s,"config_done":%s,"migrations_done":%s,"ready":%s,"updated_at":"%s"}\n' \
			"$stage" "$storage_done" "$config_done" "$migrations_done" "$ready" "$now_iso" | sudo tee "$tmp_file" >/dev/null
		sudo chown genular:www-data "$tmp_file" 2>/dev/null || true
		sudo chmod 0640 "$tmp_file" 2>/dev/null || true
		sudo mv -f "$tmp_file" "${target_dir}/startup_state.json" 2>/dev/null || sudo rm -f "$tmp_file"
		if [ "$base_runtime" = "/mnt/runtime" ]; then
			break
		fi
	done
}

write_startup_state "storage" false false false false

## If custom mount is detected and its empty initialize database
if [ "$CUSTOM_MOUNT" == y ] ; then

	echo "Custom mount-point requested"

	## MYSQL
	## If directory doesn't exists
	if [ ! -d /mnt/usrdata/mysql ]; then
		echo "/mnt/usrdata/mysql doesn't exists creating new one!"
		# Copy all files in default directory, to new one, retaining perms (-p)
		sudo cp -R -p /var/lib/mysql /mnt/usrdata

		# Set ownership of new directory to match existing one
		sudo chown --reference=/var/lib/mysql /mnt/usrdata/mysql

		# Set permissions on new directory to match existing one
		sudo chmod --reference=/var/lib/mysql /mnt/usrdata/mysql

		# Fix for Debian 12
		sudo chown mysql:mysql /var/log/mysql
		sudo chown mysql:mysql -hR /mnt/usrdata/mysql

		## Change mysql configuration
		sed -i '/datadir/c\datadir		= /mnt/usrdata/mysql' /etc/mysql/mariadb.conf.d/50-server.cnf

		## SHOW VARIABLES WHERE Variable_Name = "datadir";
	else
		echo "/mnt/usrdata/mysql already exists skipping!"
		## Just in case change mysql configuration but this should be already changed!
		sed -i '/datadir/c\datadir		= /mnt/usrdata/mysql' /etc/mysql/mariadb.conf.d/50-server.cnf
	fi

	## FILES
	## If old data dir exists (/mnt/data/users) and new one doesn't (/mnt/usrdata/users)
	if [ -d /mnt/data/users ]; then

		echo "/mnt/data/users exists"

		if [ ! -d /mnt/usrdata/users ]; then
			echo "/mnt/data/users doesn't exists, creating one"

			# Create new directory for user data
			sudo mkdir -p /mnt/usrdata/users

			## Check if old directory is empty
			if [ ! -z "$(ls -A /mnt/data/users)" ]; then

				echo "Copying old files /mnt/data/users /mnt/usrdata/users"
				# Copy contents of old user directory into new one without nesting users/users
				sudo cp -a /mnt/data/users/. /mnt/usrdata/users/
			fi

			# Set hardened group-shared ownership and permissions on user data directory
			sudo chown -R genular:www-data /mnt/usrdata/users
			sudo chmod 2770 /mnt/usrdata/users
		fi
	fi

	# Keep mount root traverseable (2771) so mysql can access /mnt/usrdata/mysql, while users/ and runtime/ stay strictly 2770
	sudo chown genular:www-data /mnt/usrdata
	sudo chmod 2771 /mnt/usrdata
	if [ -d /mnt/usrdata/users ]; then
		sudo chown genular:www-data /mnt/usrdata/users
		sudo chmod 2770 /mnt/usrdata/users
	fi
	RUNTIME_DIR="${PANDORA_RUNTIME_PATH:-/mnt/usrdata/runtime}"
	ensure_runtime_tree "$RUNTIME_DIR"
	write_startup_state "config" true false false false

	## Change data and runtime directories in PANDORA backend configuration file when needed
	if needs_storage_post_install "/mnt/usrdata" "$RUNTIME_DIR"; then
		cd "${BACKEND_DIR}/server/backend/" && COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" composer post-install '{"default":{"storage":{"local":{"data_path":"/mnt/usrdata"}}}}'
	else
		echo "config.yml paths and V2 Nginx vhosts already match /mnt/usrdata; skipping redundant composer post-install."
	fi
else
	echo "Custom mount-point not requested, reseting configuration to default"
	## Just in case change mysql configuration but this should be already changed!
	sed -i '/datadir/c\datadir		= /var/lib/mysql' /etc/mysql/mariadb.conf.d/50-server.cnf

	sudo mkdir -p /mnt/data
	if [ ! -d /mnt/data/users ]; then
		if [ -d /mnt/usrdata/users ]; then
			echo "Copying old files /mnt/usrdata/users /mnt/data/users"
			# Copy all files from old to new one
			sudo cp -R -p /mnt/usrdata/users /mnt/data/users
		fi
	fi
	sudo chown genular:www-data /mnt/data
	sudo chmod 2770 /mnt/data
	if [ -d /mnt/data/users ]; then
		sudo chown genular:www-data /mnt/data/users
		sudo chmod 2770 /mnt/data/users
	fi
	RUNTIME_DIR="${PANDORA_RUNTIME_PATH:-/mnt/runtime}"
	ensure_runtime_tree "$RUNTIME_DIR"
	write_startup_state "config" true false false false

	## Change data and runtime directories in PANDORA backend configuration file when needed
	if needs_storage_post_install "/mnt/data" "$RUNTIME_DIR"; then
		cd "${BACKEND_DIR}/server/backend/" && COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" composer post-install '{"default":{"storage":{"local":{"data_path":"/mnt/data"}}}}'
	else
		echo "config.yml paths and V2 Nginx vhosts already match /mnt/data; skipping redundant composer post-install."
	fi
fi

# Enforce non-world-readable config.yml permissions and clean any stray public archives
if [ -f "$CONFIG_FILE" ]; then
	sudo chown genular:www-data "$CONFIG_FILE"
	sudo chmod 0640 "$CONFIG_FILE"
fi
sudo rm -f "${BACKEND_DIR}/server/backend/public/downloads/"*.tar.gz "${BACKEND_DIR}/Rplots.pdf"

# Refresh dynamic runtime pool outputs when /mnt/usrdata shifts RUNTIME_DIR (or pool env/manifest is missing/stale)
CURRENT_POOL_RUNTIME=""
if [ -f /etc/pandora-pool.env ]; then
	CURRENT_POOL_RUNTIME="$(sed -n "s/^export PANDORA_RUNTIME_PATH='\(.*\)'$/\1/p" /etc/pandora-pool.env | head -n 1)"
fi
POOL_SCRIPT="/usr/local/bin/configure_runtime_pool.sh"
if [ ! -x "$POOL_SCRIPT" ] && [ -f "${BACKEND_DIR}/documentation/docker_images/configure_runtime_pool.sh" ]; then
	POOL_SCRIPT="${BACKEND_DIR}/documentation/docker_images/configure_runtime_pool.sh"
fi
if [ -f "$POOL_SCRIPT" ] && { [ "$CURRENT_POOL_RUNTIME" != "$RUNTIME_DIR" ] || [ ! -f "${RUNTIME_DIR}/worker_pool.json" ] || ! grep -q '"cron_slots"' "${RUNTIME_DIR}/worker_pool.json" 2>/dev/null; }; then
	if [ "$(id -u)" -eq 0 ]; then
		PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /bin/bash "$POOL_SCRIPT"
	else
		sudo -E PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /bin/bash "$POOL_SCRIPT"
	fi
fi

## Restart dependent services with new configuration
## cron:cron_00      
## nginx:nginx_00    
## php-fpm:php-fpm_00
## prepare_storage
#
## pm2:pm2_00    
## mariadb:mariadb_00
write_startup_state "database" true true false false
sudo supervisorctl -c /etc/supervisor/conf.d/supervisord.conf start mariadb:mariadb_00

DB_PING_OK=0
for i in $(seq 1 90); do
	if mysqladmin --silent --host=127.0.0.1 ping >/dev/null 2>&1 || sudo mysqladmin --silent ping >/dev/null 2>&1; then
		DB_PING_OK=1
		break
	fi
	sleep 1
done

# Apply idempotent SQL migrations (e.g. when mounting an existing /mnt/usrdata/mysql volume)
MIGRATIONS_DIR="${BACKEND_DIR}/documentation/installation/migrations"
if [ "$DB_PING_OK" -eq 1 ]; then
	write_startup_state "migrations" true true false false
else
	echo "[prepare_docker_storage] WARNING: MariaDB did not answer ping within 90s; skipping SQL migration hook." >&2
fi
if [ "$DB_PING_OK" -eq 1 ] && [ -d "$MIGRATIONS_DIR" ] && [ -r "$CONFIG_FILE" ] && [ -r "${BACKEND_DIR}/server/backend/vendor/autoload.php" ]; then
	/usr/bin/php8.2 -r '
		$cfgFile = $argv[1];
		$autoload = $argv[2];
		$migDir = $argv[3];
		require_once $autoload;
		try {
			$y = \Symfony\Component\Yaml\Yaml::parseFile($cfgFile);
			$db = $y["default"]["database"] ?? [];
			$host = $db["host"] ?? "127.0.0.1";
			$port = (int)($db["port"] ?? 3306);
			$name = $db["name"] ?? ($db["database"] ?? ($db["dbname"] ?? ""));
			$user = $db["user"] ?? ($db["username"] ?? "");
			$pass = $db["pass"] ?? ($db["password"] ?? "");
			if ($name === "" || $user === "") {
				exit(0);
			}
			$files = glob(rtrim($migDir, "/") . "/*.sql");
			sort($files, SORT_STRING);
			foreach ($files as $sqlFile) {
				$cmd = [
					"mysql",
					"--host=" . $host,
					"--port=" . (string)$port,
					"--user=" . $user,
					"--database=" . $name,
				];
				$env = $_ENV;
				$env["MYSQL_PWD"] = $pass;
				$sql = file_get_contents($sqlFile);
				$proc = proc_open($cmd, [0 => ["pipe", "r"], 1 => ["pipe", "w"], 2 => ["pipe", "w"]], $pipes, null, $env);
				if (is_resource($proc)) {
					fwrite($pipes[0], $sql);
					fclose($pipes[0]);
					$stdout = stream_get_contents($pipes[1]);
					$stderr = stream_get_contents($pipes[2]);
					fclose($pipes[1]);
					fclose($pipes[2]);
					$code = proc_close($proc);
					if ($code !== 0) {
						fwrite(STDERR, "[prepare_docker_storage] Migration warning (" . basename($sqlFile) . "): exit " . $code . "\n");
					} else {
						fwrite(STDOUT, "[prepare_docker_storage] Applied idempotent migration: " . basename($sqlFile) . "\n");
					}
				}
			}
		} catch (\Throwable $e) {
			fwrite(STDERR, "[prepare_docker_storage] Migration hook skipped: " . $e->getMessage() . "\n");
		}
	' "$CONFIG_FILE" "${BACKEND_DIR}/server/backend/vendor/autoload.php" "$MIGRATIONS_DIR" || true
fi

# Release orphaned dataset_queue worker leases left behind by a prior container stop/crash (loopback DB only)
if [ "$DB_PING_OK" -eq 1 ] && [ -x /usr/bin/php8.2 ] && [ -r "$CONFIG_FILE" ] && [ -r "${BACKEND_DIR}/server/backend/vendor/autoload.php" ]; then
	/usr/bin/php8.2 -r '
		$cfgFile = $argv[1];
		$autoload = $argv[2];
		require_once $autoload;
		try {
			$y = \Symfony\Component\Yaml\Yaml::parseFile($cfgFile);
			$db = $y["default"]["database"] ?? [];
			$host = trim((string)($db["host"] ?? "127.0.0.1"));
			if (!in_array(strtolower($host), ["127.0.0.1", "localhost", "::1"], true)) {
				exit(0);
			}
			$port = (int)($db["port"] ?? 3306);
			$name = trim((string)($db["name"] ?? ($db["database"] ?? ($db["dbname"] ?? ""))));
			$user = trim((string)($db["user"] ?? ($db["username"] ?? "")));
			$pass = (string)($db["pass"] ?? ($db["password"] ?? ""));
			if ($name === "" || $user === "") {
				exit(0);
			}
			$dsn = strtolower($host) === "localhost"
				? "mysql:host=localhost;dbname=" . $name . ";charset=utf8mb4"
				: "mysql:host=" . $host . ";port=" . ($port > 0 ? $port : 3306) . ";dbname=" . $name . ";charset=utf8mb4";
			$pdo = new \PDO($dsn, $user, $pass, [
				\PDO::ATTR_TIMEOUT => 5,
				\PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION,
				\PDO::ATTR_DEFAULT_FETCH_MODE => \PDO::FETCH_ASSOC,
			]);
			$colStmt = $pdo->query("SELECT COUNT(*) AS cnt FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '\''dataset_queue'\'' AND COLUMN_NAME = '\''claimed_by'\''");
			$colRow = $colStmt ? $colStmt->fetch() : null;
			if (!$colRow || (int)($colRow["cnt"] ?? 0) < 1) {
				exit(0);
			}
			$myHost = (string)gethostname();
			$rows = $pdo->query("SELECT id, claimed_by FROM dataset_queue WHERE status IN (1, 3, 4, 8) AND claimed_by IS NOT NULL")->fetchAll();
			$releaseIds = [];
			foreach ($rows as $row) {
				$claim = trim((string)($row["claimed_by"] ?? ""));
				$isAliveLocal = false;
				if ($myHost !== "" && preg_match("/^(.+):slot[0-9]+:(?:pid)?([0-9]+)$/", $claim, $m)) {
					if ($m[1] === $myHost && (int)$m[2] > 0 && is_dir("/proc/" . (int)$m[2])) {
						$isAliveLocal = true;
					}
				}
				if (!$isAliveLocal) {
					$releaseIds[] = (int)$row["id"];
				}
			}
			if (!empty($releaseIds)) {
				$upd = $pdo->prepare("UPDATE dataset_queue SET claimed_by = NULL, claimed_at = NULL, heartbeat_at = NULL, lease_expires_at = NULL WHERE id = ? AND status IN (1, 3, 4, 8)");
				$released = 0;
				foreach ($releaseIds as $qid) {
					$upd->execute([$qid]);
					$released += $upd->rowCount();
				}
				fwrite(STDOUT, "[prepare_docker_storage] Released " . $released . " orphaned dataset_queue lease(s) from previous container run.\n");
			}
		} catch (\Throwable $e) {
			fwrite(STDERR, "[prepare_docker_storage] Orphaned lease check skipped.\n");
		}
	' "$CONFIG_FILE" "${BACKEND_DIR}/server/backend/vendor/autoload.php" || true
fi

if [ "$DB_PING_OK" -eq 1 ]; then
	write_startup_state "workers" true true true false
else
	write_startup_state "database" true true false false
fi

sudo supervisorctl -c /etc/supervisor/conf.d/supervisord.conf start pm2:pm2_00

# Wait briefly for at least one analysis and one plots R worker socket before marking startup_state.json ready.
# Even if this loop hits its cap on a slower machine, migrations_done stays true so /backend/system/ready flips
# to HTTP 200 live the moment both worker pools begin accepting loopback connections.
if [ "$DB_PING_OK" -eq 1 ] && [ -x /usr/bin/php8.2 ] && [ -r "${BACKEND_DIR}/server/backend/vendor/autoload.php" ]; then
	WORKERS_READY=0
	for i in $(seq 1 45); do
		if PANDORA_RUNTIME_PATH="$RUNTIME_DIR" /usr/bin/php8.2 -r '
			require_once $argv[1];
			$cfg = \PANDORA\System\SystemReadinessService::loadConfigSafely();
			$probe = \PANDORA\Helpers\Helpers::probeWorkerTargets(\PANDORA\Helpers\Helpers::resolveWorkerPoolTargets($cfg), 0.35);
			$a = 0; $p = 0;
			foreach ($probe["nodes"] as $n) {
				if (!empty($n["online"])) {
					if (($n["service"] ?? "") === "analysis") { $a++; }
					if (($n["service"] ?? "") === "plots") { $p++; }
				}
			}
			exit(($a >= 1 && $p >= 1) ? 0 : 1);
		' "${BACKEND_DIR}/server/backend/vendor/autoload.php" >/dev/null 2>&1; then
			WORKERS_READY=1
			break
		fi
		sleep 1
	done
	if [ "$WORKERS_READY" -eq 1 ]; then
		write_startup_state "ready" true true true true
	fi
fi
