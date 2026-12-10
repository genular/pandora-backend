---
icon: docker
description: "Configure CPU, RAM, swap, disk, and Windows WSL2 resources for PANDORA's 6-worker PM2 R pool and SIMON AutoML training jobs."
---

# Docker configuration

## Why Resource Sizing Matters

Unlike a lightweight static web app, the PANDORA container runs a full biomedical analytics stack simultaneously:

* **Nginx 1.22.1** serving the compiled frontend and reverse-proxying API traffic.
* **PHP-FPM 8.2.36** handling authentication, Workspace file operations, Data Intake Doctor streaming, OpenAPI dispatch, and the AI Assistant orchestrator.
* **MariaDB 10.11.19** storing user metadata, datasets, queues, telemetry snapshots, and trained model metrics.
* **6-worker PM2 R Plumber pool** — `2` `pandora-analysis` workers (`127.0.0.1:8181–8182`) plus `4` `pandora-plots` workers (`127.0.0.1:8184–8187`). Each R worker ships with `PANDORA_MAX_CORES=6` configured in `ecosystem.config.js` so multi-threaded plotting, UMAP, PVCA/PERMANOVA, permutation tests, and Shapley explanations stay responsive.
* **Asynchronous `cron` ML runner** (`cron/main.R`) executing queued SIMON AutoML models, repeated cross-validation resamples, RFE iterations, and permuted-label null-control twins in parallel behind a `flock` lock.

Under-allocating RAM causes R workers or `caret` training fits to terminate mid-run (surfaced in the Dashboard telemetry drawer with normalized error codes such as `MEMORY` or `WORKER_INTERRUPTED`). Under-allocating CPU slows down cross-validation and forces multiple R processes to contend for the same cores.

## Recommended Resource Tiers

Always reserve at least **2 CPU cores** and **2–4 GB RAM** for your host operating system (Windows, macOS, or Linux desktop) when choosing a tier.

| Tier | Workload profile | CPU cores | RAM | Swap | Virtual disk |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Minimum** | Bundled tutorials (e.g., Berry TB 140 × 257), Data Discovery on `< 1,000` samples, `Fast Sanity Run` ML preset | `4` vCPUs | `8 GB` | `2 GB` | `30 GB` |
| **Recommended** | Daily omics analysis (1–10k features), repeated `k`-fold CV, parallel permuted-label null controls, SAM, xAI Shapley waterfalls, external cohort validation | `8` vCPUs | `16 GB` | `4 GB` | `60 GB` |
| **Heavy Multi-Omics / Lab** | Wide transcriptomics/epigenetics matrices (`P > 10,000`), high-event CyTOF/flow cohorts, full non-linear tree/boosting suites, sample-size (`N*`) forecasting, or several simultaneous users | `12–16+` vCPUs | `32–64 GB` | `8 GB` | `120+ GB` |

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

## Timezone Configuration

Pass an IANA timezone string via `--env TZ="..."` when creating the container (for example `Europe/London`, `America/New_York`, or `Asia/Tokyo`). Setting `TZ` aligns:

* Dashboard queue creation timestamps and processing durations.
* `cron` schedules and `/var/log/pandora-cron.log` entries.
* Admin audit records written to `server/backend/source/logs/admin_audit.jsonl`.

## Health & Resource Verification Commands

Run these checks from your host terminal while `genular_latest` is running:

```bash
# 1. Live CPU, memory, and I/O usage of the container
docker stats --no-stream genular_latest

# 2. Supervised process states (mariadb, php-fpm, nginx, pm2, cron should be RUNNING)
docker exec genular_latest supervisorctl -c /etc/supervisor/conf.d/supervisord.conf status

# 3. 6-worker PM2 R Plumber pool (2 analysis + 4 plots workers online)
docker exec genular_latest pm2 status

# 4. Volume disk breakdown inside the container
docker exec genular_latest df -h /mnt/usrdata /var/www/genular

# 5. Recent startup migration and ML cron logs
docker exec genular_latest tail -n 30 /var/log/prepare_storage_log
docker exec genular_latest tail -n 30 /var/log/pandora-cron.log
```

In the web UI, Global Administrators can also confirm the **`R Pool: 6/6`** health indicator at the top of the [Administration Center](../../../administration/README.md), and every authenticated user can monitor live host saturation using the **Server Load** gauge at the bottom of the left sidebar.

{% hint style="tip" %}
Seeing sustained memory spikes during a single heavy algorithm run? On Step 2 of Stage 2 SIMON setup, lower the **Per-model time limit** (default tunable `1–1000` min), switch from a heavy tree suite to a regularized [Regime Advisor preset](../../../data-analysis/predictive/simon/regime-advisor-and-presets.md), or reduce the number of CV repeats under **Cross-Validation Strategy**.
{% endhint %}
