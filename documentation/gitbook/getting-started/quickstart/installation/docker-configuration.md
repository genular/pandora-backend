---
icon: docker
description: "Configure CPU, RAM, swap, disk, cgroup auto-sizing tiers, and Windows WSL2 resources for PANDORA's dynamic PM2 R pool and multi-slot SIMON training."
---

# Docker configuration

## Why Resource Sizing Matters

Unlike a lightweight static web app, the PANDORA container runs a full biomedical analytics stack simultaneously:

* **Nginx 1.22.1** serving the compiled frontend and reverse-proxying API traffic.
* **PHP-FPM 8.2.36** handling authentication, Workspace file operations, Data Intake Doctor streaming, OpenAPI dispatch, and the AI Assistant orchestrator.
* **MariaDB 10.11.19** storing user metadata, datasets, queues, telemetry snapshots, and trained model metrics.
* **Dynamic cgroup-aware PM2 R Plumber pool** — Automatically scaled on startup by `configure_runtime_pool.sh` and `ecosystem.config.js` into three tiers: `pandora-analysis-*` (`127.0.0.1:8181–8182`, overflow `8201+`), `pandora-plots-*` fast interactive workers (`127.0.0.1:8184–8187`, overflow `8221+`), and `pandora-plots-heavy-*` dedicated compute workers (`127.0.0.1:8251+`) so long-running permutation, learning-curve, t-SNE, UMAP, Shapley xAI, and batch variance-audit requests cannot stall fast plots. Every worker pins BLAS/OpenMP/MKL threads to `1` to avoid fork deadlocks.
* **Multi-slot asynchronous `cron` ML runner** (`cron/main.R --slot=<N>`) executing queued SIMON AutoML models, repeated cross-validation resamples, RFE iterations, and permuted-label null-control twins concurrently behind per-slot `flock` locks (`pandora_cron_slot_<N>.lock`) and fair, lease-backed MariaDB `FOR UPDATE SKIP LOCKED` claims.

Under-allocating RAM causes R workers or `caret` training fits to terminate mid-run (surfaced in the Dashboard telemetry drawer with normalized error codes such as `MEMORY` or `WORKER_INTERRUPTED`). Under-allocating CPU slows down cross-validation and forces multiple R processes to contend for the same cores.

## Automatic cgroup Sizing Tiers & Overrides

On every container launch, `documentation/docker_images/configure_runtime_pool.sh` inspects cgroup v2 (`memory.max`, `cpu.max`) or cgroup v1 (`memory.limit_in_bytes`, `cpu.cfs_quota_us` / `cpu.cfs_period_us`) limits — falling back to host totals when unconstrained — and applies one of three resource tiers automatically. Always reserve at least **2 CPU cores** and **2–4 GB RAM** for your host operating system.

| Container RAM tier | Typical allocation / disk | Analysis workers (`×cores`) | Plots fast (`×cores`) | Plots heavy (`×cores`) | Cron slots (`×cores`, mem) | R `dbPool` / LRU / restart | PHP-FPM max (`memory_limit`) | MariaDB InnoDB / `max_connections` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`<= 10 GiB` (Minimum)** | `4` vCPUs, `8 GB` RAM, `30 GB` disk | `1` (`max(1, cpu/2)`) | `2` (`1`) | `1` (`max(2, cpu/2)`) | `1` (`max(1, cpu/2)`, `4096 MB`) | `3` / `256 MB` / `2G` | `16` (`1G`) | `512M` / `150` |
| **`11–32 GiB` (Recommended)** | `8` vCPUs, `16 GB` RAM, `60 GB` disk | `2` (`4`) | `4` (`2`) | `2` (`4`) | `2` (`4`, `12288 MB`) | `4` / `384 MB` / `4G` | `24` (`1G`) | `1G` / `250` |
| **`> 32 GiB` (Heavy / Multi-user)** | `12–16+` vCPUs, `32–64+ GB` RAM, `120+ GB` disk | `4` (`4`) | `8` (`2`) | `4` (`6`) | `2–4` (`clamp(cpu/12, 2, 4)`, `8` cores, `32768 MB`) | `4` / `512 MB` / `8G` | `48` (`2G`) | `4G` / `400` |

Any auto-selected value can be overridden at `docker run` time via environment variables:

* **PM2 workers & threads:** `PANDORA_ANALYSIS_WORKERS`, `PANDORA_PLOTS_FAST_WORKERS`, `PANDORA_PLOTS_HEAVY_WORKERS`, `PANDORA_ANALYSIS_MAX_CORES`, `PANDORA_PLOTS_FAST_MAX_CORES`, `PANDORA_PLOTS_HEAVY_MAX_CORES`, `PANDORA_R_DB_POOL_MAX`, `PANDORA_R_LRU_MAX_MB`, `PANDORA_R_MAX_MEMORY_RESTART`, and `PANDORA_PM2_WATCH` (defaults to `false`).
* **SIMON training slots:** `PANDORA_CRON_SLOTS`, `PANDORA_CRON_MAX_CORES`, and `PANDORA_CRON_MAX_MEM_MB`.
* **PHP-FPM & MariaDB:** `PHP_FPM_MAX_CHILDREN`, `PHP_MEMORY_LIMIT`, `MARIADB_INNODB_BUFFER_POOL_SIZE`, and `MARIADB_MAX_CONNECTIONS` (automatically raised if lower than `PHP_FPM_MAX_CHILDREN + total_r_workers * PANDORA_R_DB_POOL_MAX + PANDORA_CRON_SLOTS * 4 + 32`).

## Configuring Your Docker Backend

Select the tab matching your operating system and Docker backend:

{% tabs %}
{% tab title="Docker Desktop (macOS / Hyper-V)" %}
1. Open **Docker Desktop** and click the gear icon (**Settings** / **Preferences**).
2. Go to **Resources → Advanced**.
3. Set **CPU limit**, **Memory limit**, **Swap**, and **Virtual disk limit** using the tier table above.
   * On macOS with Apple Silicon or Intel, **VirtioFS** (under **General → File sharing implementation**) offers the best I/O speed for container filesystems.
   * Keep PANDORA's storage in Docker **named volumes** (`genular_data_latest`, `genular_backend_latest`, `genular_frontend_latest`) rather than host bind mounts on macOS/Windows so MariaDB InnoDB I/O remains fast and POSIX permissions (`2770` / `0640`) are preserved cleanly.
4. Click **Apply & restart**.
{% endtab %}

{% tab title="Windows (WSL2 .wslconfig)" %}
When Docker Desktop uses the **WSL2 engine** (default on Windows 10/11), CPU, RAM, and swap limits are governed by Windows' global WSL2 configuration file rather than sliders inside Docker Desktop.

1. Open PowerShell or Notepad and create or edit `%UserProfile%\.wslconfig` (for example, `C:\Users\<your-username>\.wslconfig`).
2. Paste settings matching your hardware (example below targets the **Recommended** tier on a 12-core / 24–32 GB host):

```ini
[wsl2]
memory=16GB
processors=8
swap=4GB
localhostForwarding=true
```

3. Save the file as plain UTF-8 text (ensure Notepad does not append `.txt`).
4. Quit **Docker Desktop** from the system tray, then shut down the WSL2 VM in PowerShell so the new limits take effect:

```powershell
wsl --shutdown
```

5. Reopen **Docker Desktop** and verify the applied ceiling inside WSL with `wsl free -h` and `wsl nproc`.

For additional WSL2 options (such as `swapFile` or `autoMemoryReclaim`), consult [Microsoft's `.wslconfig` reference](https://learn.microsoft.com/en-us/windows/wsl/wsl-config).
{% endtab %}

{% tab title="Linux (Docker Engine)" %}
Native Docker Engine on Linux shares the host kernel and exposes all host CPUs and memory to containers by default — no VM file is needed. On shared lab servers, apply explicit cgroup ceilings in your `docker run` command instead of leaving memory unconstrained:

```bash
docker run \
  --detach \
  --restart unless-stopped \
  --name genular_latest \
  --cpus="8.0" \
  --memory="16g" \
  --memory-swap="20g" \
  --shm-size="2g" \
  ...
  genular/pandora:latest
```

* `--cpus`: Limits sustained CPU share across PM2 R workers and `cron/main.R`.
* `--memory` / `--memory-swap`: Sets the RAM cap (`16g`) and total RAM + swap cap (`20g`, i.e., `4g` swap headroom). Avoid setting unguarded `--oom-kill-disable`.
* `--shm-size`: Provides ample POSIX shared memory if custom parallel workloads allocate shared buffers.

If Docker's default `/var/lib/docker` lives on a small root partition, relocate `data-root` in `/etc/docker/daemon.json` to a larger SSD/NVMe mount before creating `genular_data_latest`.
{% endtab %}
{% endtabs %}

## Disk Allocation & Storage Housekeeping

Over time, `genular_data_latest` (`/mnt/usrdata`) grows with:

* Uploaded raw datasets (`.csv`, `.tsv`, `.xlsx`, `.fcs`) and cleaned copies created by the Data Intake Doctor.
* Persisted resample files and serialized trained R models (`.rds`) inside `/mnt/usrdata/users`. Large tree/boosting ensembles (e.g., `rf`, `ranger`, `xgbTree`, `gbm`, `cforest`) across wide datasets and repeated splits consume the majority of disk space.
* Private runtime caches and downloads inside `/mnt/usrdata/runtime` (`plots_cache`, `downloads`, `uploads`, `extract`).
* MariaDB tables and binary/InnoDB files inside `/mnt/usrdata/mysql`.

Global Administrators can inspect live disk usage under **Administration → Overview** and reclaim unreferenced artifacts using the **cleanup orphans** action in **Administration → Storage & Datasets** (see [Administration Center](../../../administration/README.md)). Use the container's **Delete** action on retired queues to purge both database entries and saved model objects cleanly.

## Timezone Configuration (Sync with Host Clock)

Docker containers share the host kernel's UTC clock automatically. To match the main host's **local timezone** across Nginx, PHP-FPM, PHP CLI, MariaDB (`default-time-zone = 'SYSTEM'`), PM2 R Plumber workers, and `cron`, mount the host zoneinfo read-only when launching the container (recommended on Linux):

```bash
--volume /etc/localtime:/etc/localtime:ro \
--volume /etc/timezone:/etc/timezone:ro
```

On startup, `configure_runtime_pool.sh` detects the canonical IANA timezone in priority order — explicit `TZ` env var, `/etc/localtime` symlink target, byte-verified `/etc/timezone`, or zoneinfo content match (even when only `/etc/localtime:ro` is mounted as a regular file) — and propagates it without mutating host bind mounts. On Windows/macOS Docker Desktop (or to override the host timezone explicitly), pass `--env TZ="America/New_York"` (or any valid IANA zone). Raw from-source installs follow the host OS `/etc/localtime` dynamically without hardcoding `TZ`. Aligning the timezone keeps:

* Dashboard queue creation timestamps and processing durations.
* `cron` schedules and `/var/log/pandora-cron.log` entries.
* Admin audit records written to `server/backend/source/logs/admin_audit.jsonl`.
* PHP-FPM, PHP CLI, MariaDB, and R Plumber timestamps aligned with the host clock.

## Health & Resource Verification Commands

Run these checks from your host terminal while `genular_latest` is running:

```bash
# 1. Live CPU, memory, and I/O usage of the container
docker stats --no-stream genular_latest

# 2. Supervised process states (mariadb, php-fpm, nginx, pm2, cron should be RUNNING)
docker exec genular_latest supervisorctl -c /etc/supervisor/conf.d/supervisord.conf status

# 3. Auto-sized PM2 R Plumber pool (analysis, fast plots, and heavy plots workers online)
docker exec genular_latest pm2 status

# 4. Volume disk breakdown inside the container
docker exec genular_latest df -h /mnt/usrdata /var/www/genular

# 5. Recent startup migration and ML cron logs
docker exec genular_latest tail -n 30 /var/log/prepare_storage_log
docker exec genular_latest tail -n 30 /var/log/pandora-cron.log
```

In the web UI, Global Administrators can also confirm the live **`R Pool: <online>/<total>`** health indicator (for example, `8/8` on the `11–32 GiB` tier or `16/16` on `> 32 GiB` hosts) at the top of the [Administration Center](../../../administration/README.md), and every authenticated user can monitor live host saturation using the **Server Load** gauge at the bottom of the left sidebar.

{% hint style="tip" %}
Seeing sustained memory spikes during a single heavy algorithm run? On Step 2 of Stage 2 SIMON setup, lower the **Per-model time limit** (default tunable `1–1000` min), switch from a heavy tree suite to a regularized [Regime Advisor preset](../../../data-analysis/predictive/simon/regime-advisor-and-presets.md), or reduce the number of CV repeats under **Cross-Validation Strategy**.
{% endhint %}
