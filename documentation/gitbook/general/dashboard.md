---
icon: gauge-min
description: "Monitor SIMON AutoML queues, KPI cards, Excel exports, Queue Details, live per-model telemetry, and error codes."
---

# Dashboard

The **Dashboard** (`#/dashboard`) is your home console after signing in and is shared across both standard users and Global Administrators (showing your own personal analysis tasks). Each row represents one **SIMON Queue Task** containing the dataset split(s), preprocessing pipeline, study-design controls, and machine-learning algorithms queued from [Predictive modeling](../data-analysis/predictive/README.md). Select any completed task to open Stage 3 [Exploration & validation](../data-analysis/predictive/exploration/README.md).

<figure><img src="../.gitbook/assets/dashboard-overview.png" alt="PANDORA Dashboard overview showing four animated KPI cards, Quick-start workflow strip, and the SIMON QueueTable with live status pills"><figcaption><p>The Dashboard (#/dashboard) combining animated workspace KPIs, the collapsible Quick-start workflow card, and the live-polling QueueTable.</p></figcaption></figure>

## KPI summary strip

Four animated KPI cards sit at the top of the page and refresh automatically every **30 s** (visibility-aware with MD5 diffing so unchanged cards do not flicker):

* **Tasks** (`total_queue`) — Total SIMON queue runs submitted under your account (*Total runs*).
* **Datasets** (`total_resamples`) — Total uploaded/resampled tables associated with your workspace (*Uploaded CSVs*).
* **Models** (`total_models`) — Cumulative trained models across all queue runs (*Trained classifiers*).
* **Features** (`total_features`) — Cumulative analyzed predictor columns (*Analyzed columns*).

## Quick-start workflow card & interactive Guide

Directly beneath the KPI row is a collapsible 3-step **Quick-start workflow** card (your collapsed preference is persisted in browser `localStorage` under `pandora-hide-quickstart`; click **Show workflow guide** to expand it again):

1. **Select Dataset** — Opens [Workspace](workspace.md) to upload a CSV or import a benchmark cohort.
2. **Discover or Train** — Once a `.csv` file is selected, displays inline **Discovery** ([Stage 1](../data-analysis/discovery/README.md)) and **Train ML** ([Stage 2](../data-analysis/predictive/simon/README.md)) launch pills.
3. **Explore Results** — Highlights and deep-links straight into your latest completed queue in [Exploration & validation](../data-analysis/predictive/exploration/README.md).

To walk through the interface interactively, click **Guide** in the right side of the QueueTable toolbar to start the **6-step QuickTour** overlay (also available from the **UpdateWatcher** popover and `Ctrl+K` / `⌘K`).

## QueueTable toolbar & live polling

Use the QueueTable toolbar above the task list to find, sort, monitor, export, or clean up runs:

* **Search:** Filter queues by numeric task ID or queue name.
* **Sort:** Switch between **Ascending** and **Descending** order.
* **Refresh:** Fetch the latest queue state immediately.
* **Export table (`.xlsx`):** Downloads the queue metadata summary (10 columns) as an **Excel workbook (`.xlsx`)** named `table-list.xlsx` (not CSV).
* **Bulk selection & delete:** Check multiple queues across pages (selection is preserved across pagination) to reveal the conditional bulk **Delete** button with an active selection count.
* **Live polling pill:** Displays a pulsing indicator and adapts automatically to queue activity — polling every **2.5 s** whenever any visible row or open modal is in an active state (`0`, `1`, `3`, `4`, or `8`), and relaxing to **10 s** while all queues are idle.

## Columns, inline rename & operations

{% tabs %}
{% tab title="Table columns" %}
* **Expand chevron (`>`):** Opens the live inline [`QueueTelemetryDrawer`](#live-queue-telemetry-drawer) powered by `GET /backend/queue/{id}/telemetry`.
* **Checkbox:** Selects one or more tasks for bulk deletion.
* **ID:** Numeric SIMON queue identifier.
* **Queue Name (inline rename):** Queues inherit their source dataset name upon submission (there is no custom name field in Stage 2's validation button). Click the edit trigger inside the name cell to **rename a queue inline** and save or cancel immediately.
* **Created:** Task creation timestamp (GMT).
* **Processing Time:** Wall-clock duration elapsed while training and testing the task's resamples and models.
* **Status:** Color-coded status tag with a pulsing dot, completion `%`, and active model subtitle while running (see [Task status codes](#task-status-codes)).
* **Extraction (`Yes` / `No`):** Indicates whether **RFE** ([Recursive Feature Elimination / Backward Selection](../data-analysis/predictive/simon/rfe-feature-selection.md)) is enabled for the run.
* **Sparsity:** Indicator icon plus percentage of missing values across the source table. Datasets below 50% sparsity are generally preferred, or pair sparse assays with [mulset multiset intersection](../data-analysis/predictive/simon/mulset-multiset-intersection.md).
* **Resamples:** Number of dataset splits generated and tested for this task (including multiple subsets produced by [mulset](../data-analysis/predictive/simon/mulset-multiset-intersection.md) or a paired permuted-null twin).
* **Models Total:** Planned number of algorithm training runs across all splits.
* **Models Success:** Count of models that completed training and testing successfully.
{% endtab %}

{% tab title="Operations column" %}
The pinned **Operations** column provides per-task lifecycle and inspection controls:

* **Explore:** Enabled once a queue completes (status `5`). Loads the task into Stage 3 [Exploration & validation](../data-analysis/predictive/exploration/README.md).
* **Queue Details (Info):** Opens the **Queue Details & Resamples** modal showing status/outcome-mode pills, top metric KPI, timestamps, dataset splits table, and interactive Models Leaderboard.
* **Download archive:** Downloads the queue archive containing the dataset and selected configuration outputs.
* **Pause / Resume / Cancel:** Cooperative lifecycle controls displayed while a run is queued, running, or paused.
* **Delete:** Permanently deletes the queue record and its trained model artifacts.
{% endtab %}
{% endtabs %}

### Task status codes

| Code | Dashboard label | Telemetry label | State | Meaning |
| :---: | :--- | :--- | :--- | :--- |
| `0` | `Created` | `created` | Active | Queue record created during Stage 2 validation, awaiting confirmation. |
| `1` | `Confirmed` | `queued` | Active | Selected resamples confirmed by the user and queued for pickup. |
| `2` | `Canceled` | `canceled` | Terminal | Stopped and canceled before finishing. |
| `3` | `Queued` | `preparing` | Active | Worker claimed the task and is preparing splits, scaling, or batch adjustment. |
| `4` | `Processing` | `running` | Active | R analysis cron pipeline is actively training and evaluating models. |
| `5` | `Completed` | `completed` | Terminal | Processing finished; ready to open via **Explore**. |
| `6` | `Error` | `failed` | Terminal | Task terminated due to an unrecoverable error — expand the telemetry drawer to inspect normalized error codes and hints. |
| `7` | `Paused` | `paused` | Paused | Cooperatively suspended; can be restarted with **Resume**. |
| `8` | `Resumed` | `resumed` | Active | Marked to resume remaining unfinished models on the next worker poll. |

## Queue Details & Resamples modal

Clicking the **Info** icon in the Operations column opens the **Queue Details & Resamples** dialog without leaving the Dashboard:

* **Hero header:** Displays status and outcome-mode pills (`Classification`, `Continuous Regression`, or `Survival`), timestamps, and the **top metric KPI** card across trained models.
* **Splits table:** Summarizes each resample's sample counts, feature counts, source tag (initial, RFE, or permuted-null twin), and completion totals.
* **Interactive Models Leaderboard:** Sortable model roster accented with compact metric chips so you can benchmark top learners at a glance.
* **Footer shortcuts:** Trigger **Download queue** or jump straight into **Explore results**.

<figure><img src="../.gitbook/assets/dashboard-queue-details-dialog.png" alt="Queue Details and Resamples modal displaying top metric KPI, splits table, interactive Models Leaderboard with metric chips, and Explore results button"><figcaption><p>The Queue Details & Resamples modal summarizing splits and ranking completed models directly from the Dashboard.</p></figcaption></figure>

## Live Queue Telemetry Drawer

Click the expand chevron (`>`) on any queue row (or **Live Telemetry** on mobile) to inspect real-time execution telemetry returned by `GET /backend/queue/{id}/telemetry`.

<figure><img src="../.gitbook/assets/dashboard-telemetry-badges.png" alt="Expanded QueueTelemetryDrawer displaying study-design badge chips for outcome mode, donor grouping, time column, train-only batch adjustment, cross-validation strategy, and permuted null twin"><figcaption><p>Study-design badges and live progress header inside the expandable QueueTelemetryDrawer.</p></figcaption></figure>

Key elements inside the drawer:

* **Study-design badge strip:** Summarizes active leakage guards and statistical settings configured in Stage 2:
  * **Outcome mode** (`Classification`, `Continuous Regression`, or `Survival`)
  * **`Group: <col>`** — Donor/subject-disjoint train/test split and grouped cross-validation
  * **`Time: <col>`** — Longitudinal timepoint column (excluded from predictors)
  * **Train-only batch/covariate adjustment** — e.g., `EB ComBat (plate)`, `Batch Centering (<col>)`, `OLS Residualize (train-only)`, or `ComBat + OLS (<col>)`
  * **`CV: <k>-fold CV`** (or `<k>-fold × <r> repeated CV`)
  * **`Permuted Null Twin`** — Indicates a paired shuffled-label negative-control resample inheriting the exact split and donor blocks
* **Timing controls:** A **1-second client elapsed ticker** (clamped to ≤ 30 s drift between polls), a **trimmed-median ETA** (*Estimating after 1st model...* until the first learner completes), and a manual **Refresh** button.
* **Active model pulse banner:** While running, highlights `Running <label> (<internalId>) · stage: <stage> · split #<id>` with live elapsed time.
* **Stale heartbeat warning banner:** Alerts you automatically whenever `staleHeartbeat` is flagged because the worker has not emitted a recent progress update.
* **Segmented progress bar & status filter pills:** Visualizes proportional counts of **succeeded**, **failed**, **skipped**, and **running** models with `% (completed/totalPlanned)`, paired with clickable filter pills: **All**, **Running**, **Succeeded**, **Failed**, **Skipped**, **Queued** (plus **Not run** when present).
* **Multi-split tabs:** When a queue contains more than one split, radio pills switch between **All Splits (N)** and individual splits — tagging shuffled-label negative controls with **`(Null)`**.
* **Per-model diagnostic roster:** Prioritizes rows in the order `running → failed → skipped → queued → succeeded → not_run`, displaying **Algorithm**, **Split**, **Status**, **Stage**, **Duration**, and **Diagnostic / Remediation** (with a normalized error code pill, concise plain-language summary, actionable remediation hint, and an expandable **Show detail** block containing a path-sanitized, ≤ 500-character raw R excerpt).

<figure><img src="../.gitbook/assets/dashboard-telemetry-completed.png" alt="Completed QueueTelemetryDrawer showing the segmented progress bar, clickable status filter pills, and per-model roster with durations and diagnostic hints"><figcaption><p>Expanded QueueTelemetryDrawer for a completed run showing segmented completion counts, filter chips, and the prioritized model roster.</p></figcaption></figure>

### Normalized telemetry error codes (12)

`TelemetryService` maps explicit worker error codes and raw R failure patterns into **12 canonical error codes** and strips absolute server filesystem paths (replacing them with `[path]`) before surfacing them in the UI or via the AI Assistant's `get_queue_telemetry` tool:

| Error code | Summary | Remediation hint |
| :--- | :--- | :--- |
| `TIMEOUT` | Training exceeded the per-model time limit. | Increase the per-model time limit, reduce cross-validation folds or repeats, filter predictors, or use a faster regularized model. |
| `PKG_MISSING` | A required R modeling package or shared library is not installed. | Use an alternative installed algorithm from the recommended preset, or ask an administrator to install the missing package. |
| `ZERO_VARIANCE` | One or more predictors have zero or near-zero variance inside training folds. | Enable `zv` or `nzv` filtering in preprocessing or exclude constant features before rerunning. |
| `RANK_DEFICIENT` | Predictors are collinear or outnumber training observations for an unregularized fit. | Switch to a regularized or projection learner (e.g., `glmnet`, `ridge`, `pls`, `spls`, `sda`), drop correlated predictors, or apply PCA. |
| `CONVERGENCE` | Model optimization failed to converge within its iteration budget. | Add `center` and `scale` (or `YeoJohnson`) preprocessing, remove strongly collinear features, or try a regularized variant such as `glmnet` or `bayesglm`. |
| `SINGLE_CLASS` | A training split or resample fold contained fewer than two outcome classes (or zero survival events). | Provide more samples per class, decrease CV fold count, adjust the train/test split ratio, or verify outcome labels. |
| `CLASS_COLLAPSE` | The learner predicted only a single class or encountered an empty class during resampling. | Consider imbalance sampling (down-sampling or SMOTE), fewer CV folds, or a regularized model less prone to majority-class collapse. |
| `MEMORY` | Model training ran out of available worker memory. | Reduce feature dimensionality (variance filter, PCA, or feature selection), reduce CV repeats, or drop memory-heavy kernel/ensemble models. |
| `SAVE_FAILED` | The trained model artifact could not be saved or uploaded to storage. | Check runtime disk space and storage permissions, then resume or retry the task. |
| `UNSUPPORTED` | The algorithm is incompatible with this cohort outcome type, class count, or missing values. | Add imputation (e.g., `medianImpute`) if missing values exist, or pick an algorithm supporting your outcome mode and number of classes. |
| `WORKER_INTERRUPTED` | Execution was interrupted before this model completed (pause, cancel, or worker restart). | Resume the task from the queue monitor to continue running unfinished models. |
| `UNKNOWN` | Model training failed with an unexpected error. | Inspect the diagnostic excerpt under **Show detail**, verify preprocessing (`center`, `scale`, `nzv`, imputation), or compare against a baseline `glmnet` run. |

{% hint style="tip" %}
You can also ask the docked [AI Assistant](ai-assistant-and-console.md) *"Explain queue failures"* on any queue — it invokes `get_queue_telemetry` and groups failing algorithms by normalized error code with suggested preprocessing or preset changes.
{% endhint %}

## Responsive mobile view (`390×844`)

On viewports narrower than `768 px`, the horizontal QueueTable automatically switches to stacked touch-friendly **queue cards**. Each card displays a status-colored accent border, selection checkbox, `#ID`, inline rename action, status pill with a slim 3 px progress bar, compact metadata chips, action strip, and a collapsible **Live Telemetry** / **Hide Telemetry** toggle exposing the full telemetry drawer.

<figure><img src="../.gitbook/assets/dashboard-mobile-telemetry.png" alt="Mobile Dashboard queue card view at 390 by 844 with slim progress bar and expanded Live Telemetry panel"><figcaption><p>Responsive mobile card layout (&lt; 768 px, shown at 390×844) with inline expandable Live Telemetry.</p></figcaption></figure>
