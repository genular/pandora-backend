---
icon: code
description: "Two-repository PANDORA v2.1.0 architecture, supervisord and 6-worker PM2 R pool, database migrations, auth design, and least-privilege dev setup."
---

# Source code & architecture

**PANDORA** is developed and maintained by [aTomic Lab](https://atomic-lab.org/) under **Dr. Adriana Tomic**. The source code is split across two GitHub repositories that evolve independently and are packaged together into `genular/pandora:latest`:

* **Frontend — [`genular/pandora`](https://github.com/genular/pandora):** Vue `2.6.12` + Element UI single-page application built with Node `v14.21.2`, Yarn, and Webpack `4` (11 top-level Vue Router records in hash mode; 26 translation JSON files managed through [Crowdin](https://crowdin.com/project/genular), 25 selectable in the UI after excluding the pseudo-locale `ach`).
* **Backend & R Services — [`genular/pandora-backend`](https://github.com/genular/pandora-backend):**
  * `server/backend/` — PHP `8.2.36` Slim REST API (`13` route modules), OpenAPI `3.0.3` builder (`GET /backend/api/openapi.json`: **137** operations for Global Admin, **106** for Standard User), Data Intake Doctor streaming endpoints, AI Assistant orchestrator (`14` read-only caller-scoped tools), `DefaultDatasetsSeeder.php`, and the 24-dataset builder script `server/backend/scripts/build_default_datasets.py`.
  * `server/analysis/index.R` — R `4.5.3` Plumber statistical analysis API (`5` operations).
  * `server/plots/index.R` — R `4.5.3` Plumber interactive and publication visualization, diagnostics, longitudinal, PVCA/ComBat preview, confounder audit, and sample-size forecast API (`35` operations).
  * `cron/main.R` & `cron/maintenance.sh` — Asynchronous SIMON AutoML training runner, train-only batch adjustment (`cron/functions/batchAdjust.R`), telemetry snapshot writer, and maintenance tasks.
  * `documentation/installation/` — Base relational schema (`schema.sql`) and sorted idempotent migrations (`migrations/*.sql`).
  * `documentation/docker_images/` — `Dockerfile`, `entrypoint.sh`, `prepare_docker_storage.sh`, `supervisord.conf`, Nginx vhosts, cron fragments, and `base_image/make_image.sh`.

<figure><img src="../.gitbook/assets/file.excalidraw.svg" alt="PANDORA two-repository architecture diagram linking the Vue.js frontend, Slim PHP backend API, MariaDB database, R Plumber analysis and plots services, and asynchronous cron runner"><figcaption><p>High-level PANDORA service and repository architecture connecting the Vue.js frontend, PHP backend API, MariaDB database, R Plumber workers, and cron training engine</p></figcaption></figure>

## Runtime Service Architecture

### Container Process Supervision (`supervisord.conf`)

Inside Docker, `/entrypoint.sh` finishes directory, PHP-FPM, Nginx, and `config.yml` hardening and hands PID 1 to `supervisord -n -c /etc/supervisor/conf.d/supervisord.conf`, which coordinates six named programs (control socket `/var/run/supervisor.sock`, mode `0700`):

| Program | Process name | Command | `autostart` | Log file |
| :--- | :--- | :--- | :--- | :--- |
| `prepare_storage` | `prepare_storage` | `/tmp/prepare_docker_storage.sh` (priority `1`) | `true` | `/var/log/prepare_storage_log` |
| `mariadb` | `mariadb_00` | `mysqld` | `false` (started by `prepare_storage`) | `/var/log/mariadb_log` |
| `php-fpm` | `php-fpm_00` | `php-fpm8.2 -F -c /etc/php/8.2/fpm` | `true` | `/var/log/php_log` |
| `nginx` | `nginx_00` | `nginx -c /etc/nginx/nginx.conf` | `true` | `/var/log/nginx_log` |
| `pm2` | `pm2_00` | `pm2 start /var/www/genular/pandora-backend/ecosystem.config.js --no-daemon` | `false` (started after migrations) | `/var/log/pm2_log` |
| `cron` | `cron_00` | `cron -f` | `true` | `/var/log/cron_log` |

Starting `mariadb` and `pm2` sequentially inside `prepare_storage` guarantees `/mnt/usrdata/mysql` is mounted and every SQL migration completes before any R worker opens a database connection.

### 6-Worker PM2 R Plumber Pool (`ecosystem.config.example.js`)

PM2 `5.3.0` launches six loopback-bound R Plumber workers (`PANDORA_MAX_CORES=6` per worker) writing to shared stdout/stderr log files consumed by `/backend/system/live-logs`:

* **Analysis pool (2 workers):** `pandora-analysis-1` and `pandora-analysis-2` running `./server/analysis/index.R` (argument `analysis`) on `127.0.0.1:8181–8182`, logging to `server/backend/source/logs/pandora-analysis.log` and `pandora-analysis-error.log`.
* **Plots pool (4 workers):** `pandora-plots-1` through `pandora-plots-4` running `./server/plots/index.R` (argument `plots`) on `127.0.0.1:8184–8187`, logging to `server/backend/source/logs/pandora-plots.log` and `pandora-plots-error.log`.

The stock Docker Nginx configuration (`documentation/docker_images/base_image/configs/etc/nginx/sites-available/genular.conf`) forwards port `3012` to `127.0.0.1:8181` and port `3013` to `127.0.0.1:8184`; multi-user deployments can point those two `proxy_pass` blocks at Nginx `upstream` pools covering all `8181–8182` and `8184–8187` workers. Every Plumber router registers `postroute` (and `postserialize` on plots) cleanup hooks that reset `options(pandora.current_uid = NULL)` so caller context never leaks across sequential requests reusing the same R worker.

### Asynchronous Cron Runner (`/etc/cron.d/genular`)

Two minute-granularity jobs execute under `cron`:

* `cron/main.R cron_analysis` guarded by `/usr/bin/flock -n /mnt/runtime/locks/pandora_cron.lock` to train queued SIMON jobs without overlapping scheduler launches (logging to `/var/log/pandora-cron.log`).
* `cron/maintenance.sh` for periodic runtime housekeeping and maintenance tasks.

### Database, Idempotent Migrations & Benchmark Atlas Seeder

* **MariaDB `10.11.19`** binds strictly to `127.0.0.1:3306` with `skip-bind-address` disabled in `50-server.cnf`. Fresh databases load `documentation/installation/schema.sql`.
* **Automatic SQL migration runner:** After waiting for MariaDB readiness (`mysqladmin ping`), `prepare_docker_storage.sh` executes every `*.sql` file in `documentation/installation/migrations/` in lexical order. For example, `2026_12_study_design_telemetry.sql` idempotently adds `dataset_queue.progress_json`, study-design columns on `dataset_resamples` (`group_column`, `batch_column`, `batch_method`, `time_column`), lifecycle telemetry columns on `models` (`started_at`, `stage`, `error_code`), updated status metadata (`2=Running`, `3=Skipped`), and composite index `idx_models_drid_status`.
* **24-Dataset Public Benchmark Atlas:** Reproducible generator script `server/backend/scripts/build_default_datasets.py` compiles `server/backend/resources/default_datasets/manifest.json` alongside compressed `<md5>.csv.tar.gz` archives covering **24** curated datasets across 12 wet-lab techniques and 3 external validation pairs. `DefaultDatasetsSeeder.php` (invoked programmatically or via **Administration → ML & Public Catalog → Sync Default Atlas**) imports the manifest idempotently.

### Unified API Key Auth & Optional Host `agy-api`

* **Personal API keys (`pdr_live_`):** Up to 10 active keys per account are accepted uniformly by the PHP backend and both R Plumber services via `Authorization: Bearer`, `X-API-Key`, or `X-TOKEN` headers (query-string API keys are rejected). Each key is indexed and verified using its `SHA-256` hash and stored encrypted at rest with `AES-256-GCM` (`enc:v1:...`) under `PANDORA_APP_KEY` (`default.security.app_key`), enabling session-authenticated temporary reveal (60 s TTL). Creating, revealing, and deleting keys remain strictly session-only endpoints. See [API keys & OpenAPI reference](../api-and-docs/README.md).
* **Optional host-local `agy-api`:** Configured strictly server-side via `AgyApiService.php` (`PANDORA_AGY_API_*` environment variables, `AGY_API_*` fallbacks, or `default.security.agy_api_*` in `config.yml`), defaulting to `http://127.0.0.1:8787` when a local binary is present. The AI Assistant orchestrator enforces static system-prompt boundaries, wraps dynamic context and tool outputs in untrusted XML-style delimiters (`<workspace_context>`, `<tool_result>`), and caps execution to `4` hops / `3` calls per hop / `8` total calls across `14` read-only, caller-scoped (`uid = $callerUid`) tools.

---

## Running PANDORA from Source (Local Development)

For production deployments, use the official [Docker installation](../getting-started/quickstart/installation/README.md). Follow the steps below on Debian 12 / Ubuntu Linux when modifying PANDORA's frontend or backend code locally.

### Prerequisites

* **Core runtimes:** Git, **Node.js `v14.21.2`** + Yarn (required for the Webpack 4 / Vue `2.6.12` frontend toolchain; use `nvm` on hosts with newer system Node), **PHP `8.2`** + Composer, **R `4.5.x`**, JDK (for `R CMD javareconf`), Python 3 + `python3-pandas`, **MariaDB `10.11`** (or MySQL 8.0+), **PM2 `5.3+`**, Nginx `1.22+` (optional for single-developer testing), and `flock` (`util-linux`).
* **Native build headers (for compiling R packages):** `build-essential`, `gfortran`, `libssl-dev`, `libxml2-dev`, `libcurl4-openssl-dev`, `libssh2-1-dev`, `libopenblas-dev`, `mesa-common-dev`, `libglu1-mesa-dev`, `freeglut3-dev`, and `librsvg2-bin`.

### 1. Clone Both Repositories

```bash
sudo install -d -m 0750 -o "$USER" -g www-data /var/www/genular
cd /var/www/genular

git clone --recursive https://github.com/genular/pandora.git
git clone --recursive https://github.com/genular/pandora-backend.git

export GIT_FRONTEND_LOCAL="/var/www/genular/pandora"
export GIT_BACKEND_LOCAL="/var/www/genular/pandora-backend"
```

### 2. Configure the R Environment

Configure a CRAN mirror, timezone, and Java bridge (add `GITHUB_PAT` to `~/.Renviron` with mode `0600` only if installing packages from private repositories):

```bash
mkdir -p ~/.R
cat >> ~/.Rprofile <<'EOF'
local({
  r <- getOption("repos")
  r["CRAN"] <- "https://cloud.r-project.org"
  options(repos = r)
})
EOF
echo 'TZ="Europe/London"' >> ~/.Renviron
chmod 0600 ~/.Renviron

sudo R CMD javareconf
```

### 3. Initialize MariaDB & Apply Migrations

Ensure MariaDB listens on `127.0.0.1` (`bind-address = 127.0.0.1`), create a localhost-scoped account with a strong random password, import `schema.sql`, and run all migrations:

```sql
CREATE DATABASE genular CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'genular'@'127.0.0.1' IDENTIFIED BY 'REPLACE_WITH_STRONG_PASSWORD';
GRANT ALL PRIVILEGES ON genular.* TO 'genular'@'127.0.0.1';
FLUSH PRIVILEGES;
```

```bash
mysql -h 127.0.0.1 -u genular -p genular < "${GIT_BACKEND_LOCAL}/documentation/installation/schema.sql"

for sql in "${GIT_BACKEND_LOCAL}/documentation/installation/migrations/"*.sql; do
  mysql -h 127.0.0.1 -u genular -p genular < "$sql"
done
```

### 4. Configure Backend & Least-Privilege Permissions

1. Copy the template config and generate strong secrets (or let `composer post-install` populate `default.salt`, `default.secret`, and `default.security.app_key` automatically):

```bash
cd "${GIT_BACKEND_LOCAL}"
cp config.example.yml config.yml
cp ecosystem.config.example.js ecosystem.config.js
```

2. Edit `config.yml` following its `default:` root schema:
   * `default.details`: `title`, `email` (e.g., `support@example.org`).
   * `default.salt`: 32-char hex (`openssl rand -hex 16`).
   * `default.secret`: 64-char hex (`openssl rand -hex 32`).
   * `default.security.app_key`: 32-byte key (`echo "base64:$(openssl rand -base64 32)"`).
   * `default.storage.local.data_path`: e.g., `/mnt/data` (no trailing slash).
   * `default.storage.runtime_path`: e.g., `/mnt/runtime`.
   * `default.database`: `host` (`127.0.0.1`), `port` (`3306`), `user`, `password`, `dbname`.
   * `default.{frontend,backend,analysis,plots}.server.url`: `http://localhost:3010` through `http://localhost:3013`.
3. Edit `ecosystem.config.js` and replace `const backendPath = PLACEHOLDER;` with `const backendPath = "/var/www/genular/pandora-backend";`.
4. Install PHP dependencies and apply **least-privilege ownership and permissions** (assuming service user `genular` — or `$USER` — and web group `www-data`):

```bash
cd "${GIT_BACKEND_LOCAL}/server/backend"
composer install --ignore-platform-reqs

# Restrict application directories (0750) and sensitive config (0640)
sudo chown -R genular:www-data "${GIT_BACKEND_LOCAL}"
find "${GIT_BACKEND_LOCAL}" -type d -exec sudo chmod 0750 {} +
sudo chmod 0640 "${GIT_BACKEND_LOCAL}/config.yml"

# Shared writable data, runtime, and log directories (setgid group-writable 2770)
sudo install -d -m 2770 -o genular -g www-data \
  /mnt/data \
  /mnt/runtime \
  /mnt/runtime/downloads \
  /mnt/runtime/plots_cache \
  /mnt/runtime/php_cache \
  /mnt/runtime/php_sessions \
  /mnt/runtime/uploads \
  /mnt/runtime/locks \
  /mnt/runtime/extract \
  "${GIT_BACKEND_LOCAL}/server/backend/public/assets" \
  "${GIT_BACKEND_LOCAL}/server/backend/source/logs"

sudo touch "${GIT_BACKEND_LOCAL}/server/backend/source/logs/pandora.log"
sudo chown genular:www-data "${GIT_BACKEND_LOCAL}/server/backend/source/logs/pandora.log"
sudo chmod 0660 "${GIT_BACKEND_LOCAL}/server/backend/source/logs/pandora.log"
```

{% hint style="warning" %}
Never grant world-writable permissions to web roots, configuration files, logs, or data directories. In production, Nginx also blocks direct requests to `/downloads/` (`404`) so user archives are served exclusively through authenticated tokens (`/backend/system/filesystem/fetch-download/{token}`).
{% endhint %}

### 5. Start the PHP API and R Plumber Worker Pool

Install the required R packages referenced by `documentation/docker_images/base_image/debootstrap` (core runtime packages include `plumber`, `config`, `DBI`, `RMariaDB`, `data.table`, `jsonlite`, `tidyverse`, `caret`, `glmnet`, `survival`, `ggplot2`, `pheatmap`, `FactoMineR`, `Rtsne`, `uwot`, `vegan`, and `car`), then start the backend services:

```bash
# Development PHP API (use PHP-FPM 8.2 + Nginx in shared/production setups)
cd "${GIT_BACKEND_LOCAL}/server/backend"
php -S 127.0.0.1:3011 -t public

# Start the 6-worker PM2 R Plumber pool (2 analysis: 8181–8182, 4 plots: 8184–8187)
cd "${GIT_BACKEND_LOCAL}"
pm2 start ecosystem.config.js
pm2 status
```

To run a single Plumber server directly in the foreground during interactive R debugging:

```bash
cd "${GIT_BACKEND_LOCAL}"
PANDORA_PORT=8181 Rscript ./server/analysis/index.R analysis
PANDORA_PORT=8184 Rscript ./server/plots/index.R plots
```

### 6. Build and Serve the Frontend (`http://localhost:3010`)

Using Node `v14.21.2`, install dependencies and compile the static bundle into `${GIT_FRONTEND_LOCAL}/compiled/web`:

```bash
cd "${GIT_FRONTEND_LOCAL}"
yarn install --check-files --ignore-engines
yarn run webpack:web:prod \
  --isDemoServer=false \
  --server_frontend="http://localhost:3010" \
  --server_backend="http://localhost:3011" \
  --server_homepage="http://localhost:3010" \
  --server_analysis="http://localhost:3012" \
  --server_plots="http://localhost:3013"
```

Serve `${GIT_FRONTEND_LOCAL}/compiled/web` with Nginx using `documentation/docker_images/base_image/configs/etc/nginx/sites-available/default` and `genular.conf` (restrict site files to `root:www-data`, mode `0640`).

### 7. Schedule or Trigger the ML Cron Runner

Keep `cron/main.R` executable only for the owning user and service group (`0750`), prepare `/var/log/pandora-cron.log` (`0660`), and run it behind `flock`:

```bash
sudo chmod 0750 "${GIT_BACKEND_LOCAL}/cron/main.R" "${GIT_BACKEND_LOCAL}/cron/maintenance.sh"
sudo touch /var/log/pandora-cron.log
sudo chown genular:www-data /var/log/pandora-cron.log
sudo chmod 0660 /var/log/pandora-cron.log

# Single manual execution
/usr/bin/flock -n /mnt/runtime/locks/pandora_cron.lock \
  /usr/bin/Rscript "${GIT_BACKEND_LOCAL}/cron/main.R" cron_analysis >> /var/log/pandora-cron.log 2>&1
```

For recurring execution in `/etc/cron.d/genular` (owned `root:root`, mode `0644`):

```cron
* * * * * genular install -d -m 2770 -o genular -g www-data /mnt/runtime/locks && /usr/bin/flock -n /mnt/runtime/locks/pandora_cron.lock /usr/bin/Rscript /var/www/genular/pandora-backend/cron/main.R cron_analysis >>/var/log/pandora-cron.log 2>&1
* * * * * genular /usr/bin/bash /var/www/genular/pandora-backend/cron/maintenance.sh >>/var/log/pandora-cron.log 2>&1
```
