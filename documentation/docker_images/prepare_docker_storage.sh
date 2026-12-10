#!/bin/bash
# @Author: LogIN-
# @Date:   2019-04-08 13:15:08
# @Last Modified by:   LogIN-
# @Last Modified time: 2019-04-15 08:30:26

CUSTOM_MOUNT=n
BACKEND_DIR="/var/www/genular/pandora-backend"
CONFIG_FILE="${BACKEND_DIR}/config.yml"

ensure_runtime_tree() {
	local base_dir="$1"
	sudo mkdir -p \
		"${base_dir}" \
		"${base_dir}/downloads" \
		"${base_dir}/plots_cache" \
		"${base_dir}/php_cache" \
		"${base_dir}/php_sessions" \
		"${base_dir}/uploads" \
		"${base_dir}/locks" \
		"${base_dir}/extract"
	sudo chown -R genular:www-data "${base_dir}"
	sudo chmod 2770 \
		"${base_dir}" \
		"${base_dir}/downloads" \
		"${base_dir}/plots_cache" \
		"${base_dir}/php_cache" \
		"${base_dir}/php_sessions" \
		"${base_dir}/uploads" \
		"${base_dir}/locks" \
		"${base_dir}/extract"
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
fi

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
				# Copy all files from old to new one
				sudo cp -R -p /mnt/data/users /mnt/usrdata/users
			fi

			# Set hardened group-shared ownership and permissions on user data directory
			sudo chown -R genular:www-data /mnt/usrdata/users
			sudo chmod 2770 /mnt/usrdata/users
		fi
	fi

	# Ensure mount root and private runtime directory use hardened genular:www-data 2770 permissions (without altering /mnt/usrdata/mysql)
	sudo chown genular:www-data /mnt/usrdata
	sudo chmod 2770 /mnt/usrdata
	if [ -d /mnt/usrdata/users ]; then
		sudo chown genular:www-data /mnt/usrdata/users
		sudo chmod 2770 /mnt/usrdata/users
	fi
	RUNTIME_DIR="${PANDORA_RUNTIME_PATH:-/mnt/usrdata/runtime}"
	ensure_runtime_tree "$RUNTIME_DIR"

	## Change data and runtime directories in PANDORA backend configuration file
	cd "${BACKEND_DIR}/server/backend/" && COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" composer post-install '{"default":{"storage":{"local":{"data_path":"/mnt/usrdata"}}}}'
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

	## Change data and runtime directories in PANDORA backend configuration file
	cd "${BACKEND_DIR}/server/backend/" && COMPOSER_ALLOW_SUPERUSER=1 PANDORA_RUNTIME_PATH="$RUNTIME_DIR" composer post-install '{"default":{"storage":{"local":{"data_path":"/mnt/data"}}}}'
fi

# Enforce non-world-readable config.yml permissions and clean any stray public archives
if [ -f "$CONFIG_FILE" ]; then
	sudo chown genular:www-data "$CONFIG_FILE"
	sudo chmod 0640 "$CONFIG_FILE"
fi
sudo rm -f "${BACKEND_DIR}/server/backend/public/downloads/"*.tar.gz

## Restart dependent services with new configuration
## cron:cron_00      
## nginx:nginx_00    
## php-fpm:php-fpm_00
## prepare_storage
#
## pm2:pm2_00    
## mariadb:mariadb_00
sudo supervisorctl -c /etc/supervisor/conf.d/supervisord.conf start mariadb:mariadb_00

# Apply idempotent SQL migrations (e.g. when mounting an existing /mnt/usrdata/mysql volume)
MIGRATIONS_DIR="${BACKEND_DIR}/documentation/installation/migrations"
if [ -d "$MIGRATIONS_DIR" ] && [ -r "$CONFIG_FILE" ] && [ -r "${BACKEND_DIR}/server/backend/vendor/autoload.php" ]; then
	for i in $(seq 1 30); do
		if mysqladmin --silent --host=127.0.0.1 ping >/dev/null 2>&1 || sudo mysqladmin --silent ping >/dev/null 2>&1; then
			break
		fi
		sleep 1
	done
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

sudo supervisorctl -c /etc/supervisor/conf.d/supervisord.conf start pm2:pm2_00
