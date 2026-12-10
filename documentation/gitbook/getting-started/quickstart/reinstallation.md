---
icon: arrows-rotate
description: "Upgrade PANDORA in place preserving user data, back up MariaDB and Docker volumes, or perform a clean wipe and reinstall."
---

# Reinstallation & upgrades

Choose the procedure below that matches your goal. Most release updates only require **Path A (In-Place Upgrade)** — do not remove `genular_data_latest` unless you intentionally want to erase every account, dataset, queue, and trained model.

| Path | Preserves users, uploads, DB & models? | When to use |
| :--- | :--- | :--- |
| **A. Standard in-place container upgrade** | **Yes** (`genular_data_latest` kept intact) | Updating `genular/pandora:latest` to a newer release while retaining all research data. |
| **B. Mandatory backup checklist** | Read-only snapshot | **Always run before** major upgrades, server migrations, or any destructive wipe. |
| **C. Clean wipe & fresh reinstall** | **No** (permanently deletes everything) | Resetting a corrupted test instance or decommissioning a local deployment from scratch. |

{% hint style="info" %}
Container examples below use the standard name `genular_latest` from `documentation/docker_images/README_DOCKER.md`. If your existing container was named `genular` (or another custom name), inspect `docker ps -a` first and substitute that name.
{% endhint %}

---

## Path A: Standard In-Place Container Upgrade (Preserves Data)

All user-generated state lives inside the `genular_data_latest` volume mounted at `/mnt/usrdata` (MariaDB database at `/mnt/usrdata/mysql`, uploaded datasets and trained models at `/mnt/usrdata/users`, and runtime scratch data at `/mnt/usrdata/runtime`).

On startup, `prepare_docker_storage.sh` automatically preserves `/mnt/usrdata/mysql`, waits for MariaDB readiness, applies every `*.sql` migration in `documentation/installation/migrations/` idempotently, and launches the 6-worker PM2 R pool.

1. **Quiesce running ML queues:** Open the [Dashboard](../../general/dashboard.md) and wait for any `Processing` or `Queued` SIMON jobs to finish (or pause them first).
2. **Complete a backup (recommended):** Capture at least the `mysqldump` and `config.yml` steps from [Path B](#path-b-mandatory-backup-checklist) so you retain `default.security.app_key` (`PANDORA_APP_KEY`), `default.salt`, `default.secret`, and `default.database` credentials.
3. **Pull the newest image:**

```bash
docker pull genular/pandora:latest
```

4. **Stop and remove only the old container:**

```bash
docker stop genular_latest
docker rm genular_latest
```

5. **Refresh the application code volumes (keep `genular_data_latest`!):** Docker only seeds a named volume from a newer image when that volume is empty. If you previously mounted `genular_frontend_latest` and `genular_backend_latest`, remove **only** those two code volumes after backing up `config.yml` (verify `genular_data_latest` is **not** in this command):

```bash
# Removes ONLY code volumes so the new image files are populated cleanly.
# Do NOT include genular_data_latest here.
docker volume rm genular_frontend_latest genular_backend_latest
```

6. **Start the updated container attached to the existing `genular_data_latest` volume:** Pass the exact `PANDORA_APP_KEY` saved from your previous `config.yml` (so previously encrypted per-user API keys remain readable). If the new image generated a different build-time database app password than the one stored inside `/mnt/usrdata/mysql`, restore the matching `default.database.password` entry into `/var/www/genular/pandora-backend/config.yml` (mode `0640`, owner `genular:www-data`) and run `docker restart genular_latest`.

{% code overflow="wrap" %}
```bash
docker run \
  --detach \
  --restart unless-stopped \
  --name genular_latest \
  --memory="16g" \
  --memory-swap="16g" \
  --env IS_DOCKER="true" \
  --env TZ="Europe/London" \
  --env PANDORA_APP_KEY="base64:YOUR_EXISTING_PANDORA_APP_KEY" \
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

7. **Verify migrations and services:**

```bash
docker exec genular_latest cat /var/log/prepare_storage_log
docker exec genular_latest supervisorctl -c /etc/supervisor/conf.d/supervisord.conf status
```

Confirm each migration prints `Applied idempotent migration: ...` and that `mariadb`, `php-fpm`, `nginx`, `pm2`, and `cron` report `RUNNING`.

8. **Sync newly bundled benchmark datasets (optional):** Sign in as a Global Administrator, open **Administration → ML & Public Catalog**, and click **Sync Default Atlas** to idempotently register any newly added datasets from the 24-dataset Public Benchmark Atlas without overwriting existing entries.

{% hint style="tip" %}
For deployments tracking clean upstream Git checkouts directly inside `genular_frontend_latest` / `genular_backend_latest`, Global Administrators can also run the built-in guarded **Update** workflow under **Administration → System & Audit Log** (automatically blocked if either repository has uncommitted local changes). See [Administration Center](../../administration/README.md).
{% endhint %}

---

## Path B: Mandatory Backup Checklist

Always capture these three artifacts **outside** Docker's internal storage directory (e.g., into `~/pandora-backups/<date>/` or remote encrypted storage) before performing a major upgrade or destructive reinstall:

```bash
BACKUP_DIR="$HOME/pandora-backups/$(date +%Y-%m-%d_%H%M)"
mkdir -p "$BACKUP_DIR"
chmod 0700 "$BACKUP_DIR"
```

### 1. Logical MariaDB dump (while container is running)

```bash
docker exec genular_latest \
  sh -c 'mysqldump --defaults-extra-file=/root/.my.cnf --single-transaction --routines --triggers genular' \
  | gzip -9 > "${BACKUP_DIR}/genular_db.sql.gz"
chmod 0600 "${BACKUP_DIR}/genular_db.sql.gz"
```

### 2. Backend configuration & encryption secrets

```bash
docker cp genular_latest:/var/www/genular/pandora-backend/config.yml "${BACKUP_DIR}/config.yml"
chmod 0600 "${BACKUP_DIR}/config.yml"
```

Verify that `${BACKUP_DIR}/config.yml` includes your `default.salt`, `default.secret`, `default.security.app_key`, and `default.database` values.

### 3. Full `genular_data_latest` volume tarball (cold backup)

Stop `genular_latest` briefly so InnoDB database files on disk are fully flushed and consistent, archive the volume with a minimal helper container, then restart PANDORA (unless continuing directly to Path C):

```bash
docker stop genular_latest

docker run --rm \
  --volume genular_data_latest:/source:ro \
  --volume "${BACKUP_DIR}:/backup" \
  debian:bookworm-slim \
  tar --numeric-owner -czf /backup/genular_data_latest.tar.gz -C /source .

chmod 0600 "${BACKUP_DIR}/genular_data_latest.tar.gz"
```

Check that all three backup files exist and are non-empty (`ls -lh "$BACKUP_DIR"`).

---

## Path C: Clean Wipe & Fresh Reinstall (Destructive)

{% hint style="danger" %}
**Irreversible data loss:** Deleting `genular_data_latest` permanently destroys the MariaDB database, all user accounts, personal API keys, recovery keys, uploaded Workspace files, queue history, and trained model artifacts. Complete [Path B: Mandatory Backup Checklist](#path-b-mandatory-backup-checklist) before running Step 4.
{% endhint %}

### Step 1: List existing Docker components

```bash
docker ps -a --filter "name=genular"
docker images "genular/*"
docker volume ls --filter "name=genular"
```

### Step 2: Stop and remove the container

```bash
docker stop genular_latest
docker rm genular_latest
```

*(If `docker ps -a` shows a legacy container named `genular` instead, substitute `genular`.)*

### Step 3: Remove the PANDORA image

```bash
docker rmi genular/pandora:latest
```

### Step 4: Remove the named Docker volumes

Confirm the exact volume names reported by `docker volume ls` and remove them:

```bash
docker volume rm \
  genular_frontend_latest \
  genular_backend_latest \
  genular_data_latest
```

### Step 5: Reinstall cleanly

Return to the [Installation](installation/README.md) guide to deploy a fresh `genular_latest` container, verify `supervisorctl status`, and register the new initial Global Administrator account at `http://localhost:3010`.
