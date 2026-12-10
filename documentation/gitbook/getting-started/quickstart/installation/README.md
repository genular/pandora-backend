---
icon: laptop
description: "Install and run a persistent self-hosted PANDORA v2.1.0 instance with Docker Engine or Docker Desktop on Linux, macOS, or Windows."
---

# Installation

The supported way to self-host **PANDORA v2.1.0** is via the official all-in-one Docker image (`genular/pandora:latest`), built on `genular/base_image:master` (`Debian GNU/Linux 12 (bookworm)`). The image bundles Nginx, PHP 8.2 (with OPcache), MariaDB 10.11, R 4.5.3, a cgroup-aware PM2 R Plumber pool (split across analysis, fast plots, and heavy plots), multi-slot `cron`, and the compiled Vue 2 frontend inside a single container supervised by `supervisord`.

{% hint style="info" %}
Only looking to try PANDORA without managing infrastructure? Use the hosted deployment at [https://pandora.atomic-lab.org](https://pandora.atomic-lab.org) and follow the [5-minute first analysis](../first-analysis-walkthrough.md).
{% endhint %}

## 1. Prerequisites

* **Operating system:** Linux (x86_64 recommended), macOS, or Windows 10/11 (with WSL2 backend enabled).
* **Docker runtime:** **Docker Engine 24.0+** (Linux) or current **Docker Desktop** (macOS / Windows). Install from [docs.docker.com/get-docker](https://docs.docker.com/get-docker/).
* **Hardware resources:** Minimum **4 CPU cores / 8 GB RAM**; **8 CPU cores / 16 GB RAM** recommended for daily multi-omics discovery and SIMON AutoML queues, plus at least **30–50 GB** of free disk space for the image, database, uploads, and trained model archives. Review [Docker configuration](docker-configuration.md) *before* running large training jobs.

## 2. Port Mapping & Persistent Volumes

By default, PANDORA exposes four HTTP ports (`3010–3013`) while keeping MariaDB bound strictly to container loopback (`127.0.0.1:3306`):

| Container port | Default host URL | Service | Upstream inside container |
| :--- | :--- | :--- | :--- |
| `3010` | `http://localhost:3010` | Frontend Web UI (`genular/pandora`) | Static Vue 2 bundle served by Nginx (`/var/www/genular/pandora/compiled/web`) |
| `3011` | `http://localhost:3011` | Main REST API (`pandora-backend`) | PHP 8.2 / Slim API via Nginx → `unix:/run/php/php8.2-fpm.sock` |
| `3012` | `http://localhost:3012` | Statistical Analysis API (`pandora-analysis`) | Nginx `pandora_analysis_pool` (`8181–8182`, overflow `8201+`) |
| `3013` | `http://localhost:3013` | Plots & Diagnostics API (`pandora-plots`) | Nginx `pandora_plots_fast_pool` (`8184–8187`, overflow `8221+`) & `pandora_plots_heavy_pool` (`8251+`) |

Three named Docker volumes persist code, backend configuration, database files, uploads, and private runtime scratch space across container restarts:

| Docker volume name | Container mount path | Stored contents |
| :--- | :--- | :--- |
| `genular_frontend_latest` | `/var/www/genular/pandora` | Frontend repository and compiled web bundle (`compiled/web`). |
| `genular_backend_latest` | `/var/www/genular/pandora-backend` | Backend PHP/R codebase, `ecosystem.config.js`, `config.yml` (mode `0640`), and service logs. |
| `genular_data_latest` | `/mnt/usrdata` | MariaDB data directory (`/mnt/usrdata/mysql`), uploaded datasets and trained model artifacts (`/mnt/usrdata/users`), and private runtime tree (`/mnt/usrdata/runtime`, mode `2770`). |

## 3. Generate an Application Encryption Key (Recommended)

On first launch, PANDORA automatically generates cryptographically random values for `default.salt`, `default.secret`, and `default.security.app_key` inside `config.yml` if none are supplied. For persistent servers, generating and pinning `PANDORA_APP_KEY` explicitly guarantees that encrypted per-user API keys remain readable even if you recreate the backend code volume while keeping `genular_data_latest`:

```bash
echo "base64:$(openssl rand -base64 32)"
```

Store the generated value in your password manager or secrets vault. Do not rotate it after users save API keys unless you expect those stored keys to be re-entered.

## 4. Deploy the PANDORA Container

Open a terminal (Linux/macOS) or PowerShell (Windows — replace trailing `\` line continuations with backticks `` ` ``) and launch a **persistent** container using `--restart unless-stopped`:

{% tabs %}
{% tab title="Standard (localhost:3010–3013)" %}
{% code overflow="wrap" %}
```bash
docker run \
  --detach \
  --restart unless-stopped \
  --name genular_latest \
  --memory="16g" \
  --memory-swap="16g" \
  --env IS_DOCKER="true" \
  --env PANDORA_APP_KEY="base64:REPLACE_WITH_32_BYTE_BASE64_KEY" \
  --volume /etc/localtime:/etc/localtime:ro \
  --volume /etc/timezone:/etc/timezone:ro \
  --volume genular_frontend_latest:/var/www/genular/pandora \
  --volume genular_backend_latest:/var/www/genular/pandora-backend \
  --volume genular_data_latest:/mnt/usrdata \
  --publish 3010:3010 \
  --publish 3011:3011 \
  --publish 3012:3012 \
  --publish 3013:3013 \
  genular/pandora:latest
```
{% endcode %}

Omit `--env PANDORA_APP_KEY=...` on quick single-machine tests if you prefer PANDORA to auto-generate and save the key inside `config.yml` automatically. Adjust `--memory` and `--memory-swap` to match the RAM budget allocated to Docker (see [Docker configuration](docker-configuration.md)).
{% endtab %}

{% tab title="Custom host ports (example: 4010–4013)" %}
To bind PANDORA to alternate ports or hostnames, pass the matching `SERVER_*_URL` variables and `--publish` mappings. On startup, `entrypoint.sh` detects changes in `SERVER_*_URL` against its `.pandora_build_urls` stamp file, rebuilds the frontend static bundle via Webpack only when the URLs have changed (skipping redundant rebuilds on subsequent restarts), and updates `config.yml` and Nginx ports automatically (allow an extra 1–2 minutes when URLs change):

{% code overflow="wrap" %}
```bash
docker run \
  --detach \
  --restart unless-stopped \
  --name genular_latest \
  --memory="16g" \
  --memory-swap="16g" \
  --env IS_DOCKER="true" \
  --env PANDORA_APP_KEY="base64:REPLACE_WITH_32_BYTE_BASE64_KEY" \
  --volume /etc/localtime:/etc/localtime:ro \
  --volume /etc/timezone:/etc/timezone:ro \
  --env SERVER_FRONTEND_URL="http://localhost:4010" \
  --env SERVER_HOMEPAGE_URL="http://localhost:4010" \
  --env SERVER_BACKEND_URL="http://localhost:4011" \
  --env SERVER_ANALYSIS_URL="http://localhost:4012" \
  --env SERVER_PLOTS_URL="http://localhost:4013" \
  --volume genular_frontend_latest:/var/www/genular/pandora \
  --volume genular_backend_latest:/var/www/genular/pandora-backend \
  --volume genular_data_latest:/mnt/usrdata \
  --publish 4010:4010 \
  --publish 4011:4011 \
  --publish 4012:4012 \
  --publish 4013:4013 \
  genular/pandora:latest
```
{% endcode %}
{% endtab %}
{% endtabs %}

**Key container flags:**

* `--detach`: Runs the container in the background and prints its ID.
* `--restart unless-stopped`: Keeps the container registered across exits and automatically restarts it after a reboot or Docker restart, unless you explicitly run `docker stop`. Avoid adding `--rm` to a persistent deployment, because `--rm` deletes the container when stopped and makes subsequent `docker start` commands fail.
* `--name genular_latest`: Assigns a predictable name for lifecycle, backup, and log commands.
* `--memory="16g" --memory-swap="16g"`: Caps container RAM usage cleanly so an oversized model matrix cannot starve the host OS.

{% hint style="warning" %}
**Do not pass an unguarded `--oom-kill-disable` flag.** Disabling the Linux kernel OOM killer without a carefully sized `--memory` limit can lock up the entire host system (requiring a hard reboot) when a high-dimensional R job exhausts memory. Use Docker memory limits (`--memory` / `--memory-swap`) and Stage 2's per-model time limit instead.
{% endhint %}

## 5. Environment Variables Reference

No extra security environment variables are required for a standalone `http://localhost:3010` or direct LAN deployment. Set the variables below only when your topology requires them:

| Variable | Default | Scope | Description |
| :--- | :--- | :--- | :--- |
| `IS_DOCKER` | `true` | Runtime | Enables Docker-specific storage and runtime handling across PHP-FPM and startup scripts. |
| `TZ` | Inherited from mounted `/etc/localtime` (fallback `UTC`) | Runtime | Optional IANA timezone override (e.g., `America/New_York`, `Europe/Berlin`). On Linux, mounting `--volume /etc/localtime:/etc/localtime:ro` (and optionally `/etc/timezone:ro`) automatically syncs Nginx, PHP-FPM, PHP CLI, MariaDB, R Plumber workers, and `cron` with the host timezone without setting `TZ`. On macOS/Windows Docker Desktop, pass `--env TZ="..."` if you prefer an explicit override. |
| `SERVER_FRONTEND_URL` | `http://localhost:3010` | Runtime / build | Public browser URL of the Vue frontend. Triggers frontend rebuild and `composer post-install` together with `SERVER_BACKEND_URL` and `SERVER_HOMEPAGE_URL`. |
| `SERVER_HOMEPAGE_URL` | `http://localhost:3010` | Runtime / build | Redirect homepage URL embedded in the compiled frontend bundle. |
| `SERVER_BACKEND_URL` | `http://localhost:3011` | Runtime / build | Browser-reachable URL of the PHP 8.2 backend API (`pandora-backend`). |
| `SERVER_ANALYSIS_URL` | `http://localhost:3012` | Runtime / build | Browser-reachable URL of the R Plumber analysis API (`pandora-analysis`). |
| `SERVER_PLOTS_URL` | `http://localhost:3013` | Runtime / build | Browser-reachable URL of the R Plumber plots API (`pandora-plots`). |
| `PANDORA_APP_KEY` | Auto-generated in `config.yml` | Runtime | 32-byte symmetric key (`base64:...` or 64-character hex) for `AES-256-GCM` at-rest encryption (`enc:v1:...`) of stored per-user API keys (`users_details.llm_api_key` and personal API keys). Preserve this exact value across container recreations reusing `/mnt/usrdata/mysql`. |
| `PANDORA_TRUSTED_PROXIES` | `127.0.0.1,::1` | Runtime | Comma-separated reverse-proxy IPs or CIDR ranges trusted to pass `X-Forwarded-For`, `X-Real-IP` (and `CF-Connecting-IP` when enabled). Example: `127.0.0.1,::1,172.18.0.0/16`. |
| `PANDORA_TRUST_CLOUDFLARE_HEADERS` | `false` | Runtime | Boolean (`true` / `false`). Enable **only** when traffic is strictly terminated by Cloudflare Tunnel or a Cloudflare reverse proxy. |
| `PANDORA_RUNTIME_PATH` | `/mnt/usrdata/runtime` (if mounted) else `/mnt/runtime` | Runtime | Private scratch/runtime root outside `/tmp` (created with `genular:www-data`, mode `2770`) holding `downloads`, `plots_cache`, `php_cache`, `php_sessions`, `uploads`, `locks`, `extract`, and the generated `worker_pool.json` manifest. |
| `PANDORA_ANALYSIS_WORKERS`, `PANDORA_PLOTS_FAST_WORKERS`, `PANDORA_PLOTS_HEAVY_WORKERS`, `PANDORA_CRON_SLOTS` | Auto-sized from cgroup RAM/CPU | Runtime | Optional worker-count and concurrent SIMON training-slot overrides for `configure_runtime_pool.sh` and `ecosystem.config.js`. See [Docker configuration](docker-configuration.md) (and `documentation/docker_images/README_DOCKER.md`) for the three automatic resource tiers and per-pool core, DB pool, LRU cache, PHP-FPM, and MariaDB overrides. |
| `PHP_FPM_MAX_CHILDREN`, `MARIADB_INNODB_BUFFER_POOL_SIZE`, `MARIADB_MAX_CONNECTIONS` | Auto-sized from cgroup RAM/CPU | Runtime | Optional PHP 8.2-FPM worker ceiling and MariaDB memory/connection overrides (`MARIADB_MAX_CONNECTIONS` is automatically raised when needed to stay above PHP-FPM, all R `dbPool` connections, cron slots, and headroom). |
| `PANDORA_AGY_API_URL`, `PANDORA_AGY_API_SOCKET`, `PANDORA_AGY_API_BIN`, `PANDORA_AGY_API_KEY`, `PANDORA_AGY_API_ACCESS` | Unset (hidden in UI); access defaults to `all` | Runtime | Optional server-only bridge to a host `agy-api` daemon for the embedded AI Assistant (also reads `AGY_API_*` fallbacks or `default.security.agy_api_*` in `config.yml`). Example container bridge: `PANDORA_AGY_API_URL="http://host.docker.internal:8787"` with an appropriate `--add-host` route, or a mounted Unix socket via `PANDORA_AGY_API_SOCKET`. Set `PANDORA_AGY_API_ACCESS` to `all`, `admin` (Global Admins only), or `disabled`. When absent, the local provider stays hidden and users supply their own OpenAI-compatible HTTPS key. |
| `MYSQL_ROOT_PASSWORD`, `MYSQL_APP_PASSWORD` | Random 48-char hex | **Base-image build only** | Optional overrides consumed only while running `documentation/docker_images/base_image/make_image.sh` / `debootstrap`. When unset, `debootstrap` writes random credentials into `/root/.my.cnf` and `/root/.my-app.cnf` (mode `0600`), restricts `root` and `genular` to `localhost`, and binds MariaDB to `127.0.0.1`. |

## 6. Automatic Startup Initialization & Idempotent SQL Migrations

Each time the container starts, `/entrypoint.sh` and `supervisord`'s priority-1 task `/tmp/prepare_docker_storage.sh` execute the following steps automatically:

1. **Private runtime & PHP hardening:** Creates the runtime subdirectories under `PANDORA_RUNTIME_PATH` with ownership `genular:www-data` and setgid mode `2770`, writes hardened PHP-FPM defaults (`/etc/php/8.2/fpm/conf.d/99-pandora.ini`: `display_errors = Off`, `expose_php = Off`, `cgi.fix_pathinfo = 0`, `128M` upload cap, `HttpOnly` / `SameSite=Lax` strict sessions), removes any stray public archive from `public/downloads/`, and keeps `config.yml` restricted to mode `0640`.
2. **MariaDB initialization & loopback pinning:** Enforces `bind-address = 127.0.0.1` in `/etc/mysql/mariadb.conf.d/50-server.cnf`. When `/mnt/usrdata` is mounted for the first time, it copies `/var/lib/mysql` to `/mnt/usrdata/mysql` preserving ownership (`mysql:mysql`); on subsequent launches it reuses `/mnt/usrdata/mysql` untouched.
3. **Configuration repair:** Calls `composer post-install` automatically whenever `config.yml` is absent, still contains placeholder secrets, or receives URL/security env overrides.
4. **Automatic idempotent SQL migrations:** Starts `mariadb:mariadb_00`, waits up to 30 seconds for `mysqladmin ping`, and applies every `*.sql` file inside `documentation/installation/migrations/` in sorted lexical order (idempotent across fresh installs and upgrades reusing `/mnt/usrdata/mysql`).
5. **Dynamic pool sizing & R worker startup:** Runs `configure_runtime_pool.sh` to auto-size Nginx upstream pools (`/etc/nginx/conf.d/pandora-upstreams.conf`), PHP-FPM children and OPcache, MariaDB tuning drop-ins, multi-slot `/etc/cron.d/genular`, `/etc/pandora-pool.env`, and `<runtime_path>/worker_pool.json` from the container's cgroup v2/v1 CPU and memory limits, and starts `pm2:pm2_00` once migrations finish. No extra R/Bioconductor, PHP, or Node packages are needed beyond the base image.

## 7. Verify Services & Bootstrap the First Global Admin

Wait roughly 30–60 seconds on first launch (longer if custom `SERVER_*_URL` triggered a Webpack rebuild), then verify every supervised service is healthy:

```bash
docker ps --filter name=genular_latest
docker exec genular_latest supervisorctl -c /etc/supervisor/conf.d/supervisord.conf status
```

You should see `mariadb:mariadb_00`, `php-fpm:php-fpm_00`, `nginx:nginx_00`, `pm2:pm2_00`, and `cron:cron_00` in state `RUNNING`, and `prepare_storage` in state `EXITED` (completed cleanly). To inspect migration or startup output, run:

```bash
docker exec genular_latest cat /var/log/prepare_storage_log
```

Next, open **`http://localhost:3010`** in your browser:

1. Switch to the **Create Account** tab and register your personal account (see [Account creation](../../../general/user-account/account-creation.md)).
2. **First-user Global Admin bootstrap:** On a fresh PANDORA database with zero existing accounts, the very first registered user is automatically granted **Global Administrator** privileges (`account_type = 1`), unlocking the [Administration Center](../../../administration/README.md).
3. Copy and store the **32-character personal password recovery key** shown on the Step 2 welcome screen — it is required for offline password resets (see [Reset password](../../../general/user-account/reset-password.md)).

{% hint style="info" %}
**Deploying behind HTTPS on a shared server:** Terminate TLS at a reverse proxy (Nginx, Caddy, Traefik, or Cloudflare Tunnel), map all four origins over HTTPS, add the proxy's IP/CIDR to `PANDORA_TRUSTED_PROXIES`, and uncomment `session.cookie_secure = 1` in `/etc/php/8.2/fpm/conf.d/99-pandora.ini`.
{% endhint %}

## 8. Managing an Existing Container

Because the container was created with `--restart unless-stopped` (without `--rm`), you can stop, start, restart, or open a shell inside it directly:

```bash
# Stop PANDORA gracefully
docker stop genular_latest

# Start a stopped PANDORA container
docker start genular_latest

# Restart PANDORA (re-runs entrypoint checks and idempotent migrations)
docker restart genular_latest

# Open an interactive shell inside the running container
docker exec -it genular_latest /bin/bash
```

You can also start and stop `genular_latest` from **Docker Desktop → Containers** using the play/stop icons, then reopen `http://localhost:3010`. Wait to stop the container until active SIMON training runs finish (or pause them first in the [Dashboard](../../../general/dashboard.md)).

To pull a newer release without losing your data, follow [Reinstallation & upgrades](../reinstallation.md).
