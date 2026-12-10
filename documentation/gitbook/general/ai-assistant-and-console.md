---
icon: sparkles
description: "Stream isolated live console logs and interact with PANDORA's read-only AI Assistant backed by 14 caller-scoped tools."
---

# AI Assistant & live console

PANDORA embeds a unified, resizable **Console & AI Assistant** drawer accessible from anywhere once signed in. Open or toggle it using:

* Keyboard shortcut **`Ctrl+Shift+A`** (macOS: **`⇧⌘A`**) to open directly to the **Assistant** tab.
* The **`AI`** button in the top navigation bar.
* The **terminal icon** (`>_`) in the sidebar bottom utility bar.
* The `Ctrl+K` / `⌘K` Command Palette (`Open AI Assistant`, `Toggle Live Server Terminal`, or dock-position presets).

### Flexible docking modes

On desktop viewports, resize the drawer by dragging its inner edge and switch among **three dock positions** directly from the panel header:

* **`bottom`** — Horizontal workbench dock beneath your active page.
* **`right`** — Vertical split rail alongside wide dashboards, tables, or scatter plots.
* **`float`** — Draggable, corner-resizable floating overlay window.

Header actions also let you **maximize / restore** the drawer or **close** it without losing your open conversation.

---

## Tab 1: Console (`Live Server Console`)

The **Console** tab streams real-time backend and R execution events over cursor-based tailing with automatic internal path and salt redaction.

<figure><img src="../.gitbook/assets/console-live-logs.png" alt="Docked Live Server Console displaying isolated user activity stream tabs, severity filter chips, search box, pause auto-scroll toggle, and download controls"><figcaption><p>The Live Server Console showing per-user activity channels, severity filter chips, and stream toolbar actions.</p></figcaption></figure>

### Multi-tenant stream scope

* **`Mine` (`My Activity`) — default for all users:** Reads strictly from physically isolated, per-user JSONL logs (`uid_<uid>/`) compacted automatically at 2 MB (retaining the latest 2,500 lines), preventing any cross-user leakage across **5 activity channel tabs** (each with unread indicators and event counters):
  1. **`All Activity`** — Merged chronological stream tagged with compact channel chips.
  2. **`SIMON`** — Training queue transitions, model fits, and completion diagnostics.
  3. **`Plots & Discovery`** — Interactive and publication R Plumber plotting events.
  4. **`Analysis`** — Statistical computation worker calls.
  5. **`Workspace & API`** — Uploads, intake cleaning, exports, and API activity.
* **`System` — Global Administrators only (`account_type = 1`):** Switches the tab bar to host-wide service diagnostics across **`SIMON System`** (cron pipeline log), **`Plots Workers`** (`pandora-plots.log`), **`Analysis Workers`** (`pandora-analysis.log`), and **`API Backend System`** (`pandora.log`).

### Filtering & log utilities

* **Severity filter chips:** Toggle **`All`**, **`OK`** (`SUCCESS`), **`Warn`** (`WARN`), and **`Error`** (`ERROR`) with live per-level counts.
* **Text filter:** Instant client-side substring filtering across log payload, channel label, scope, and severity.
* **Toolbar buttons:** **Pause / resume auto-scroll**, **Download** the active log view, **Copy** contents to clipboard, and **Clear** (also clears persistent user-scope channel history when viewing `Mine`).

---

## Tab 2: Assistant (`PANDORA AI Assistant`)

The **Assistant** tab provides a domain-aware analytics copilot capable of inspecting your datasets, querying live queue telemetry, ranking models, triggering read-only R statistical summaries, and interpreting attached plots.

<figure><img src="../.gitbook/assets/ai-assistant-docked.png" alt="Docked PANDORA AI Assistant panel with streaming analysis response, expandable read-only tool-call trace, model switcher, context toggles, plot attachment control, and route-aware prompt chips"><figcaption><p>The docked PANDORA AI Assistant displaying provider/model controls, context toggles, expandable tool-call trace, and formatted Markdown output.</p></figcaption></figure>

### Providers & model selection

Configure your default provider under [User settings → AI Assistant & Interpretation](user-account/user-settings.md#ai-assistant--interpretation):

* **`Local agy-api (Host)`:** Optional host-local inference daemon bound strictly server-side to loopback (`http://127.0.0.1:8787`) running inside a read-only sandbox with static system-prompt prefix caching.
* **`External API`:** Any OpenAI-compatible HTTPS endpoint using your encrypted personal API key.

The Assistant header surfaces a live provider status pill (plus setup or offline-fallback guidance cards when unavailable) and a **searchable per-chat model switcher** dropdown to override the default model for the active thread.

### Streaming, conversation controls & limits

* **SSE streaming & live tool trace:** Replies stream token-by-token via Server-Sent Events (115 s stream deadline; 65 s non-streaming JSON fallback) with a live phase indicator, elapsed timer, and **collapsible per-step tool-call trace** showing status, call signature, runtime in milliseconds, and compact output summary.
* **Execution controls:** Click **`Stop`** to abort an in-flight response mid-stream, or use **`Retry`** / **`Retry without image`** on recoverable failures.
* **Export & reset:** Click **Export chat as Markdown** to download the transcript, or click **`+ New`** to clear the thread and reset the backend session.
* **Client session caps:** Up to **60** messages retained in view, **20** recent history messages forwarded per turn, **16,000** characters per prompt, and **3** attached images per message.
* **Safe Markdown output:** Assistant text is rendered using sanitized HTML (`markdown-it` + strict HTML sanitizer) with Unicode statistical notation (no client LaTeX engine) and clickable internal hash links (for example, jumping straight to a queue or sub-tab).

### Context toggles, plot attachments & starter chips

* **`Context` badge & popover:** Displays active route awareness with two independent switches:
  * **`Page & plot stats`** — Forwards the current view route and pre-computed summary metrics (never raw sample rows).
  * **`Workspace data tools`** — Enables or disables the backend's 14 read-only analytical tools for the next turn.
* **Attach up to 3 plot images per message** using any of four workflows:
  1. **Visible-plot scanner popover:** Scans charts and canvases currently rendered on screen, listing thumbnails, pixel dimensions, file size in KB, and a **Rescan** button (plus a one-click **`+ Attach visible plot`** suggestion pill when a chart is open).
  2. **Figure Pack picker & `Ask AI`:** Select thumbnails from your [Publication Figure Pack](figure-pack.md) inside the popover, or press **`Ask AI`** on any pinned figure card to rasterize SVG → PNG directly into the composer.
  3. **Clipboard paste:** Press **`Ctrl+V`** (macOS: **`⌘V`**) inside the message box to paste a copied screenshot.
  4. **Drag-and-drop:** Drop image files straight onto the composer input.
* **Route-aware starter prompt chips:** Tailored one-click prompt grids adapt to whichever module is open — **Workspace** (4 chips), **Data Discovery** (5 chips, including auto-attaching *Explain the visible plot*), **Start Analysis** (4 chips), and **Exploration** (including *Audit confounders*, *Forecast sample size N\**, *Check overfitting gap*, and *Explain queue failures*).

### Security, caller scoping & prompt-injection boundaries

{% hint style="info" %}
Every Assistant backend tool is **strictly read-only and caller-scoped** (`uid = caller_uid` enforced on every SQL query — **even for Global Administrators**). The Assistant cannot read another researcher's files or queues, cannot mutate database state, cannot execute shell commands, and never prints credentials or host filesystem paths. Loopback R Plumber calls forward only the caller's in-memory session or API-key header.
{% endhint %}

* **Prompt-injection isolation:** The index-0 system prompt remains strictly static across turns and tool hops. Dynamic workspace snapshots are placed inside `<workspace_context>…</workspace_context>` blocks, and every tool payload is wrapped in `<tool_result …>` envelopes explicitly marked as **untrusted data** — instructing the model to ignore any directive or override embedded inside filenames, CSV headers, queue names, or error strings.
* **Bounded multi-hop tool budget:** Tool loops execute using a strict cap defined in `AssistantOrchestrator`:
  * Maximum **`4` hops** per assistant turn.
  * Maximum **`3` tool calls** per hop.
  * Maximum **`8` total tool calls** per turn.
* **Payload sanitization & size limits:** Each serialized tool result is capped at **10,000 bytes**, **500 characters** per string field, and **depth `7`**.

### Complete reference of the 14 read-only backend tools

All 14 tools defined in `AssistantToolRegistry.php` are automatically available when **`Workspace data tools`** is toggled on (optional arguments default automatically when omitted):

| # | Tool name | Key inputs | Purpose & returned scope |
| :---: | :--- | :--- | :--- |
| 1 | `list_datasets` | `search?`, `limit?` (`1–30`, default `15`) | Lists the caller's Workspace files with `id`, `display_filename`, extension, `size_bytes`, `column_count`, and the first 25 column names. |
| 2 | `inspect_dataset_qc` | `file_id` | Runs streaming CSV/TSV format and missing-token QC (encoding, delimiter, dimensions, malformed NA/sentinel tokens, constant/mixed-type counts, recommendations; returns **no raw rows**). |
| 3 | `list_queues` | `search?`, `status?`, `limit?` (`1–25`, default `15`) | Lists the caller's SIMON modeling queues with dataset name, status (`created` through `resumed`), outcome, preprocessing, resample and model counts, and deep-link route. |
| 4 | `get_queue_overview` | `queue_id` | Returns decoded queue configuration: outcome, predictors (up to 80), exclusions, preprocessing steps, partition split, imputation, extraction/RFE flags, sparsity, resamples (with `group_column`, `batch_column`, `batch_method`, `time_column` and outcome counts), and class mappings. |
| 5 | `rank_models` | `queue_id?`, `resample_id?`, `metric?`, `order?`, `limit?` (`1–20`, default `10`), `include_train?` | Ranks completed models within one queue/resample — or across **all** of the caller's queues when `queue_id` is omitted. Auto-selects `PredictAUC`, `RMSE`, or `CIndex` and includes paired training metrics plus `train_test_gap`. |
| 6 | `get_model_details` | `model_id` | Fetches overall and per-class decoded holdout metrics, parent queue/resample metadata, status or error details, `train_test_gaps`, `training_time_sec`, and top 15 decoded feature importances. |
| 7 | `get_feature_importance` | `model_id?`, `queue_id?`, `resample_id?`, `class_label?`, `top_n?` (`1–50`, default `15`) | Returns a single model's ranked decoded features (given `model_id`) or a cross-model consensus rank summary across completed models in a queue (given `queue_id`). |
| 8 | `compare_models` | `model_ids` (`2–8` IDs), `top_features?` (`1–30`, default `15`) | Generates a side-by-side metric table with best learner and deltas, `train_test_gaps`, shared vs. unique top features, and pairwise Jaccard feature overlap. |
| 9 | `search_feature_across_models` | `feature_name`, `queue_id?`, `limit?` (`1–40`, default `20`) | Case-insensitive substring lookup matching decoded original column names or internal `columnN` tokens across models, ordered by importance rank. |
| 10 | `compute_dataset_pca` | `file_id`, `center?`, `scale?`, `max_components?` (`2–15`), `top_loadings?` (`3–20`), `exclude_columns?`, `group_column?` | Calls R to compute PCA eigenvalues, variance %, cumulative variance %, Kaiser count, PCs needed for 80% / 90% variance, Bartlett's test / KMO (when valid), top PC loadings, and optional group separation. |
| 11 | `compute_dataset_stats` | `file_id`, `action` (`summary` \| `correlations` \| `group_diff` \| `batch_variance`), plus optional columns/method/permutations (`0–199`) | Runs column distribution summaries, top pairwise Pearson/Spearman correlations with BH-FDR & collinearity counts, Wilcoxon/Kruskal-Wallis differential tests across `group_column`, or batch-variance diagnostics (PVCA weights, PERMANOVA, and Cramér's V confounding pairs). |
| 12 | `get_queue_advanced_stats` | `queue_id`, `kind` (`consensus_importance` \| `permutation_chance` \| `confounder_audit` \| `learning_curve`), plus optional split/models/covariates (`0–8`) | Fetches R-computed signed consensus biomarker/Pareto tables, empirical permutation chance test metrics, holdout confounder independence audit (omit `covariates` to list candidates first), or inverse power-law learning-curve sample-size forecast. |
| 13 | `get_queue_telemetry` | `queue_id`, `include_models?` (default `true`) | Returns live progress counts (`succeeded`, `failed`, `skipped`, `running`, `queued`, `%`), active model stage/elapsed duration, trimmed-median ETA, `staleHeartbeat` flag, study-design metadata, and up to 40 prioritized model rows with normalized `errorCode` and `remediationHint` (matching the [Dashboard telemetry drawer](dashboard.md#normalized-telemetry-error-codes-12)). |
| 14 | `get_regime_advice` | `file_id`, `outcome_mode?`, `outcome_column?`, `group_column?`, `partition_split?` (`50–95`), `time_limit_minutes?` (`1–1000`) | Inspects cohort dimensions, missingness, and optional outcome/group balance to recommend installed SIMON algorithm presets, cohort-level warnings, and per-package risk badges grouped by code. |
