---
icon: shield-halved
description: "Administer users, invites, global SIMON queues, orphan storage, 243 ML packages, the 24-dataset Atlas, and audit logs."
---

# Administration Center

The **Administration Center** (`#/admin/index`) provides instance-wide governance, capacity diagnostics, and catalog management restricted strictly to **Global Administrators (`account_type = 1`)**. Standard users attempting to browse directly to `#/admin/index` are redirected automatically to `/401`.

The page header displays a live **`R Pool: <online>/<total>`** worker health pill (discovered dynamically from `<runtime_path>/worker_pool.json` and probed concurrently across all `analysis`, `plots · fast`, and `plots · heavy` PM2 Plumber workers) and a global **`Refresh`** button. Six query-synced pill tabs organize administrative tasks (`?tab=overview|users|queues|storage|catalog|system`).

{% hint style="warning" %}
Every privileged mutation performed inside the Administration Center — including user creation, role promotion, session revocation, password resets, orphan cleanup, catalog edits, and updates — is recorded in the persistent append-only audit log (`server/backend/source/logs/admin_audit.jsonl`).
{% endhint %}

---

## 1. `Overview` (`?tab=overview`)

The landing telemetry cockpit summarizes cluster health, storage consumption, and recent cross-tenant activity at a glance:

* **4 instance KPI cards:**
  1. **`Users & Sessions`** — Registered user accounts, active statuses, and live authenticated sessions.
  2. **`SIMON Tasks & Models`** — Instance-wide queue totals, active runs, and cumulative trained models.
  3. **`Workspace & Artifact Storage`** — Combined disk utilization bar spanning uploaded CSVs and serialized model artifacts.
  4. **`ML Packages & Catalog`** — Enabled versus registered SIMON learners and public catalog depth (for example, **`163 / 243`** — `Cls 129`, `Reg 94`, `Surv 4`, and **`24 Public DBs`**). *(Some caret engines support both classification and regression, so mode counts overlap.)*
* **`R Compute & Visualization Worker Pool`:** Responsive per-worker heartbeat cards discovered dynamically from `<runtime_path>/worker_pool.json` (showing each worker's tier label and per-worker `max_cores` tooltip):
  * **`analysis` workers:** `pandora-analysis-*` starting on loopback ports `:8181–8182` (overflow `:8201+`).
  * **`plots · fast` workers:** `pandora-plots-*` starting on loopback ports `:8184–8187` (overflow `:8221+`).
  * **`plots · heavy` workers:** `pandora-plots-heavy-*` starting on loopback ports `:8251+` for isolated long-running compute plots.
* **`User Storage & Compute Footprint`:** Ranked per-account breakdown of disk space and modeling footprint.
* **`Recent SIMON Tasks Across Instance`:** Latest runs from all accounts with inline **`Inspect`** triggers and a jump to the full `SIMON Tasks` tab.
* **`Recent Administrator Audit Trail`:** Most recent entries from `admin_audit.jsonl` with a shortcut to `System & Audit Log`.

<figure><img src="../.gitbook/assets/admin-overview.png" alt="Administration Center Overview tab displaying four instance KPI cards, R Compute and Visualization Worker Pool health status, User Storage footprint, recent SIMON tasks, and recent audit trail"><figcaption><p>Administration Center → Overview showing cluster KPIs, the dynamic R Plumber worker pool, user storage footprints, and recent activity.</p></figcaption></figure>

---

## 2. `Users & Invites` (`?tab=users`)

Control how new researchers join the instance and manage existing accounts across the platform.

<figure><img src="../.gitbook/assets/admin-users-invites.png" alt="Administration Center Users and Invites tab featuring registration policy switches, Manage Invite Codes panel, searchable Platform Users table, and Create User, Dossier, Edit, and Password controls"><figcaption><p>Users &amp; Invites tab managing registration policy flags, invite codes, account privileges, and per-user session revocation.</p></figcaption></figure>

### Registration policy toggles

* **`Open Public Registration`:** Allows self-registration at [`#/authenticate?action=register`](../general/user-account/account-creation.md) without entering a single-use or multi-use invite code. Leave **off** for invite-only institutional instances.
* **`Allow Shared "atomiclab" Standard-User Bypass`:** Controls whether the convenience phrase `atomiclab` is accepted during **standard-user** registration. It **never** grants Global Administrator privileges and **cannot** be used to reset passwords.

### Invite codes

Click **`Manage Invite Codes (N)`** to toggle the collapsible invite manager, create scoped codes with **`+ New Invite Code`**, copy codes for distribution, toggle individual codes enabled/disabled, or delete expired entries.

### `Platform Users` roster & actions

Filter and search accounts (for example, `dr.alex` / `alex.researcher@example.org`) and manage them via:

* **`+ Create User`:** Provisions a new account directly and displays its newly generated **one-time 32-character personal recovery key** with a copy button to hand off securely.
* **`Dossier` drawer:** Opens a consolidated per-user inspection panel covering profile metadata, storage/task statistics, API key counts, and the **per-user active sessions table** — including client IP (for example, `198.51.100.12`), individual **`Revoke`**, and **`Revoke all sessions`** controls.
* **`Edit`:** Update account details, active status, and role/privileges (promote or demote **Global Administrator** status).
* **`Password`:** Perform an administrator-assisted password reset for researchers who have lost their 32-character personal recovery key. (Users should still rotate their recovery key afterwards in [User settings](../general/user-account/user-settings.md#personal-recovery-key).)
* **Delete:** Permanently removes the user account and its associated workspace/model artifacts. *(Self-deletion of the currently signed-in administrator account is blocked.)*

---

## 3. `SIMON Tasks` (`?tab=queues`)

Monitor and govern modeling jobs submitted by every user inside the **`Global SIMON Analysis Tasks`** table:

* **Search & filtering:** Filter cross-user runs by task ID, dataset/queue name, owner, task status (`0–8`), or outcome mode.
* **`Permuted Null` tags:** Clearly identify queues carrying paired shuffled-label negative-control resamples.
* **Stale stop-lock indicators & clearing:** Detects lingering cooperative stop locks in `<runtime_path>/locks/stop_cron_analysis_<id>` (and clears stale slot lease columns `claimed_by`, `claimed_at`, `heartbeat_at`, `lease_expires_at`) left behind by interrupted jobs, exposing one-click lock removal so queued tasks resume cleanly.
* **`Inspect` (`SIMON Task Inspector` modal):** Opens a tabbed deep-inspection view containing **`Trained Models (N)`**, **`Dataset Splits (N)`**, **`Top Predictors (N)`**, and **`Execution Logs`**.
* **`Explore` deep-link:** Jumps straight into Stage 3 Exploration for completed runs.
* **Lifecycle controls:** Cooperatively **pause**, **resume**, or **cancel** active tasks, clear stale stop locks, or **delete** a task together with its serialized model artifacts.

<figure><img src="../.gitbook/assets/admin-queues.png" alt="Administration Center SIMON Tasks tab showing the Global SIMON Analysis Tasks table with cross-user search, status filters, Permuted Null tags, Inspect modal launcher, and lifecycle controls"><figcaption><p>Global SIMON Analysis Tasks monitor with task inspection, Permuted Null tagging, stale lock clearing, and lifecycle actions.</p></figcaption></figure>

---

## 4. `Storage & Datasets` (`?tab=storage`)

Audit global disk usage across user-uploaded datasets and generated artifacts, reclaim orphaned storage, and promote curated cohorts into the shared catalog.

<figure><img src="../.gitbook/assets/admin-storage.png" alt="Administration Center Storage and Datasets tab displaying the Storage Hygiene and Orphan Scanner summary bar, Clean Orphaned Records action, global file inventory, and Preview CSV button"><figcaption><p>Storage &amp; Datasets tab featuring the orphan artifact scanner, CSV inspector preview, and one-click catalog publishing.</p></figcaption></figure>

* **`Storage Hygiene & Orphan Scanner`:** Summarizes four integrity counters:
  * **`Unreferenced Artifacts`** — Files or model archives on storage no longer linked to an active database row.
  * **`Dangling User Files`** — User file records referencing stale entries.
  * **`Missing on Disk`** — Database records whose backing file is absent from the storage volume.
  * **`Reclaimable`** — Total disk bytes recoverable.
  * Click **`Clean Orphaned Records`** (invokes the `cleanup_orphans` action after confirmation) to prune orphaned entries and reclaim storage safely.
* **Global workspace & artifact table:** Search across all uploaded and generated files with per-row actions:
  * **`Preview CSV` / `Inspect`:** Opens a read-only tabular/metadata file inspector modal.
  * **`Publish to Public Catalog`:** Opens the *Publish dataset to Public Datasets Catalog* modal to share a vetted `.csv` dataset with every user on the instance.
  * **Delete:** Permanently removes the stored file record and payload.

---

## 5. `ML & Public Catalog` (`?tab=catalog`)

Contains two focused catalog management sub-tabs:

{% tabs %}
{% tab title="SIMON ML Packages (243)" %}
Inspect and control all **243** registered SIMON modeling algorithms across Classification, Regression, and Survival (Cox):

* Filter by keyword, **problem type** (`Classification`, `Regression`, `Survival`), and **enabled / installed state**.
* View cumulative **trained model counts** for each package across the instance.
* Toggle the per-algorithm **`Enabled`** switch to expose or hide individual learners in Stage 2 SIMON algorithm pickers.
* Click **`Sync from R Pool`** after installing new R modeling packages into the container or host library to refresh package availability metadata live.
{% endtab %}

{% tab title="Public Datasets Catalog (24)" %}
Curate the cohorts visible to researchers inside Workspace → [Public Benchmark Atlas](../general/workspace/public-benchmark-atlas.md):

* Click **`Sync Default Atlas`** to idempotently seed or reconcile all **24** bundled cross-modality benchmark datasets and compressed `.csv.tar.gz` archives from `server/backend/resources/default_datasets/manifest.json`.
* Add custom entries via **`Add Public Dataset`**, update descriptions, recommended targets/transforms, DOIs, or licenses via **`Edit Public Dataset`**, or **Remove** entries with confirmation.
{% endtab %}
{% endtabs %}

<figure><img src="../.gitbook/assets/admin-catalog.png" alt="Administration Center ML and Public Catalog tab showing SIMON ML Packages toggle switches, Sync from R Pool button, trained model counts, and Public Datasets Catalog sub-tab"><figcaption><p>ML &amp; Public Catalog tab for syncing and toggling the 243 SIMON ML packages and reconciling the 24-dataset Public Benchmark Atlas.</p></figcaption></figure>

---

## 6. `System & Audit Log` (`?tab=system`)

Verify host health, manage Git-based updates safely, and audit administrative activity:

<figure><img src="../.gitbook/assets/admin-system-audit.png" alt="Administration Center System and Audit Log tab showing Host and Runtime Telemetry, Frontend and Backend git status with update controls, and the searchable Persistent Administrator Audit Trail"><figcaption><p>System &amp; Audit Log tab combining runtime telemetry probing, dirty-repo guarded updates, and the searchable admin_audit.jsonl trail.</p></figcaption></figure>

* **`Host & Runtime Telemetry`:** Click **`Probe`** to inspect live load averages, memory consumption, mounted storage volume capacity, **MySQL / MariaDB** ping latency, **PHP runtime** version & configured timezone, active SIMON cron log size, and cooperative stop-flag presence.
* **`Repositories & Privileged System Operations`:**
  * Displays checked-out **Frontend** and **Backend** Git branch names, commit hashes, ahead/behind counts, and dirty working-tree indicators.
  * **`Open Live System Terminal`** — Opens the docked [Live Server Console](../general/ai-assistant-and-console.md#tab-1-console-live-server-console) in administrator `System` mode.
  * **`Export Server Log Archives`** — Downloads bundled backend, cron, and R worker logs (`.tar.gz`).
  * **`Check Git Updates`** — Queries upstream remotes for newer commits.
  * **`Run System Update`** — Triggers a coordinated platform upgrade with a **dirty-repo safety guard** (disabled whenever uncommitted local changes exist in either the frontend or backend repository to prevent merge breakage). Active browsers show a full-screen update overlay and reload automatically once complete.
* **`Persistent Administrator Audit Trail`:** Searchable, paginated viewer backed by **`server/backend/source/logs/admin_audit.jsonl`** recording timestamps, acting administrator (for example, `dr.alex`), client IP (`198.51.100.12`), action code, target resource, and details — complete with one-click **`Export CSV`** for compliance reviews.
