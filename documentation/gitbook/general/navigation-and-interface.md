---
icon: compass
description: "Navigate the PANDORA v2.1.0 shell, Command Palette, workflow stepper, server gauge, localization, and mobile drawer."
---

# Navigation & interface

PANDORA v2.1.0 uses a responsive single-page application shell (Vue Router hash mode) designed to keep your active dataset, running AutoML tasks, publication figures, and live diagnostics one click away from any module.

## Collapsible sidebar

The dark left navigation rail displays the **PANDORA** hex brand badge with the **v2.1** pill (click to jump to [Dashboard](dashboard.md)) and lists every workspace area permitted by your account role:

| Sidebar label | Route | Access | Purpose |
| :--- | :--- | :--- | :--- |
| **Dashboard** | `#/dashboard` | All signed-in users | Monitor SIMON AutoML KPIs, task queues, and live model telemetry. |
| **Workspace** | `#/workspace/index` | All signed-in users | Upload tabular datasets, import from the 24-dataset Public Benchmark Atlas, profile columns, and run the Data Intake & Format Doctor. |
| **Predictive → Start** | `#/apps/supervised-learning/start-analysis` | All signed-in users | Configure Stage 2 SIMON AutoML runs (Classification, Continuous Regression, or Survival) on a selected `.csv` file. |
| **Predictive → Exploration** | `#/apps/supervised-learning/start-exploration` | All signed-in users | Explore Stage 3 metrics, ROC/PR/calibration/DCA diagnostics, variable importance, xAI, SAM, permutation checks, and external cohort validation for a selected queue. |
| **Discovery → Start** | `#/apps/unsupervised-learning/start-exploration` | All signed-in users | Launch Stage 1 exploratory analytics (Data Overview & Longitudinal Trajectories, Correlation, Hierarchical Clustering, PCA/MCA & PVCA, t-SNE, and UMAP) on a selected `.csv` file. |
| **API & Docs** | `#/api/index` | All signed-in users | Manage personal `pdr_live_` API keys and explore the role-filtered live OpenAPI 3.0.3 reference. |
| **Administration** | `#/admin/index` | Global Administrators only (`account_type = 1`) | Manage users, invite codes, global SIMON queues, storage hygiene, ML/public catalogs, host telemetry, and the persistent audit trail. |

Use the **hamburger toggle** at the top-left of the navbar to collapse the sidebar to a compact 50 px icon rail when inspecting wide heatmaps, tables, or scatter plots.

### Server Load gauge

When the sidebar is expanded and the viewport height is at least 600 px, a compact **SERVER LOAD** gauge sits above the bottom utility bar:

* **Readout:** Displays CPU utilization percentage along with core count and the Linux 1-minute load average (`N cores · 1m load X.XX`).
* **Hover tooltip:** Reports exact CPU %, 1-minute load average divided by core count, memory utilization %, and an explanation whenever load exceeds 100% of core capacity (indicating jobs queued for CPU time).
* **Visibility-aware polling:** Refreshes every **15 s** during normal visible browsing, backs off to **60 s** when backgrounded or when CPU load exceeds 75%, and pauses when the sidebar is collapsed or the browser tab is hidden.

### Bottom utility bar

Four persistent icon buttons line the footer of the sidebar (arranged horizontally when expanded and stacked vertically when collapsed):

1. **GitHub** — Opens the upstream repository ([github.com/genular/pandora](https://github.com/genular/pandora)).
2. **Crowdin** — Opens the community translation project ([crowdin.com/project/genular](https://crowdin.com/project/genular)). To switch your active interface language inside the app, use the globe selector in the top navbar.
3. **About PANDORA** — Opens the 600 px About modal displaying the running version (`2.1.0`), platform background and quote from **aTomic Lab** and **Dr. Adriana Tomic**, and quick resource cards linking to `atomic-lab.org`, GitHub, and Crowdin.
4. **Live Console & AI drawer toggle** — Opens or hides the docked [AI Assistant & live console](ai-assistant-and-console.md) panel.

<figure><img src="../.gitbook/assets/shell-about-dialog.png" alt="About PANDORA modal displaying version metadata, aTomic Lab attribution, and links to GitHub and Crowdin"><figcaption><p>The About PANDORA modal opened from the sidebar footer bar or the UpdateWatcher popover.</p></figcaption></figure>

## Top navigation bar

Moving from left to right across the navbar gives access to context tracking, global search, AI assistance, localization, and account controls:

* **Sidebar toggle & breadcrumbs:** Expand/collapse the sidebar and track your current section and active view.
* **Active dataset & queue chips:** Shows your currently selected context across modules.
  * When no file is chosen, click **Select file** to open [Workspace](workspace.md).
  * Selected `.csv` datasets appear as highlighted yellow pills — click to navigate or click **`×`** to clear the selection.
  * An active exploration task appears as a **`Queue #<id>`** pill — click to return to Exploration or click **`×`** to clear active exploration query parameters.
* **Command Palette (`Ctrl+K` / `⌘K`):** Click **Search…** or press `Ctrl+K` (Windows/Linux) or `⌘K` (macOS) to jump anywhere without leaving the keyboard.
* **AI button (`Ctrl+Shift+A` / `⇧⌘A`):** Opens the [AI Assistant & live console](ai-assistant-and-console.md) straight to the Assistant tab (visible to authenticated users).
* **Error log badge:** Appears conditionally when client-side JavaScript errors have been captured during the current browser session.
* **Language selector (25 locales):** Click the globe icon to switch languages dynamically without reloading. PANDORA ships 26 translation JSON bundles and exposes **25 user-selectable locales** (excluding the Crowdin pseudo-locale `ach`): `ar`, `az`, `be`, `cs`, `da`, `de`, `en`, `et`, `fr`, `hr`, `hu`, `it`, `ka`, `lv`, `mn`, `nl`, `no`, `pl`, `ro`, `ru`, `sk`, `sr`, `tr`, `vi`, and `zh`. Both UI copy and Element UI widget strings are lazy-loaded on selection.
* **User profile menu:** Shortcuts to [Dashboard](dashboard.md), [Administration](../administration/README.md) (Global Administrators only), [API & Docs](../api-and-docs/README.md), [User settings](user-account/user-settings.md), and **Logout**.
* **UpdateWatcher popover:** Shows the running version, online/update status pill, and live server load. Global Administrators additionally see Frontend and Backend git ahead/behind status with a **Check for updates** button. Quick links launch the Interactive Guide, **About PANDORA**, Administration Center (admin only), API Keys & OpenAPI Docs, User Settings, and Live Server Terminal.

{% hint style="info" %}
When a Global Administrator triggers a platform upgrade, PANDORA displays a full-screen **System update in progress. Please wait!** overlay across open sessions and automatically reloads the page as soon as the backend update completes.
{% endhint %}

## Command Palette (`Ctrl+K` / `⌘K`)

The Command Palette runs **Fuse.js** fuzzy search (backed by a 30 s client cache) across four indexed groups:

1. **Views & sub-tabs (23+ targets):** Dashboard, Workspace, Start Predictive Analysis, Results Exploration (plus Datasets, Variable Importance, ROC Curve Analysis, Training Summary, and Model Interpretation sub-tabs), Data Discovery (plus Overview, Correlation, Hierarchical Clustering, PCA/MCA, t-SNE, and UMAP sub-tabs), Account Settings, and all 6 Administration Center tabs when signed in as a Global Administrator.
2. **Workspace CSV datasets:** Up to 8 matching `.csv` files with inline **Discovery**, **Train ML**, and **Workspace** action buttons.
3. **SIMON queue tasks:** Up to 8 matching queues searched by `#ID` or name, annotated with color-coded badges for task statuses `0–8`.
4. **Workspace & shell actions:** One-keystroke triggers for *Open Publication Figure Pack (.zip)*, *Open AI Assistant*, *Toggle Live Server Terminal*, *Dock Terminal & AI to Right / Bottom / Float*, *Start Interactive Guide*, *Clear Local Plot Cache*, and *System Settings*.

Use `↑` and `↓` to move between matches, `Enter` (`↵`) to execute the highlighted result, and `Esc` to dismiss the overlay.

<figure><img src="../.gitbook/assets/shell-command-palette.png" alt="PANDORA Command Palette showing fuzzy search across views, sub-tabs, CSV datasets, queue tasks, and quick actions"><figcaption><p>Global Command Palette (Ctrl+K / ⌘K) powered by Fuse.js fuzzy search.</p></figcaption></figure>

## TagsView multi-tab strip

Directly beneath the navbar, **TagsView** maintains a horizontally scrollable strip of routes visited during your session. The active route is highlighted with a status dot. Click any tab's `×` icon to dismiss it (available whenever more than one tab is open), or right-click a tab for **Close**, **Close Others**, and **Close All**.

## Guided Workflow Stepper

Whenever you have an active dataset, running queue, exploration queue, closed-loop session record, or at least one pinned figure, PANDORA mounts the collapsible **5-step Guided Workflow Stepper** underneath TagsView:

`1 Discover → 2 AutoML → 3 ROC & VarImp → 4 IML / PDP → 5 Validate CSV`

| Step | Destination | Live contextual indicator |
| :--- | :--- | :--- |
| **1 Discover** | Stage 1 [Data Discovery](../data-analysis/discovery/README.md) | Displays an optional lasso cohort pill (`n=A` or `AvB`) after selecting cells or samples in an interactive scatter plot. |
| **2 AutoML** | Stage 2 [Start analysis (SIMON AutoML)](../data-analysis/predictive/simon/README.md) | Shows a live spinner with an elapsed `MM:SS` timer while training runs, switches to an emerald **Explore Models →** button the moment a queue finishes, or displays an error state on queue status `6`. |
| **3 ROC & VarImp** | Stage 3 [Model diagnostics](../data-analysis/predictive/exploration/roc-curve-analysis.md) | Enabled once a queue is active; displays a badge with the best cross-validation metric. |
| **4 IML / PDP** | Stage 3 [Model interpretation (xAI)](../data-analysis/predictive/exploration/model-interpretation-xai.md) | Enabled once a queue is active for PDP, ICE, ALE, surrogate tree, Shapley, and LIME inspection. |
| **5 Validate CSV** | Stage 3 [External cohort validation](../data-analysis/predictive/exploration/external-cohort-validation.md) | Enabled once a queue is active; displays `AUC X.XX` after labeled validation or `Blind N` after unlabeled scoring. |

On the right edge of the stepper, click **`Figure Pack (N)`** to open the [Publication Figure Pack](figure-pack.md) modal, or click the minimize arrow to collapse the bar into a slim micro-strip that preserves `Workflow`, the live elapsed timer (or `Models ready` badge), and the `Figure Pack (N)` counter.

A background, visibility-aware completion watcher checks your active queues every **3 s** while training runs (and every **12 s** when idle), keeping the stepper synchronized and firing 9-second toast notifications when a task finishes or encounters an error.

<figure><img src="../.gitbook/assets/shell-workflow-stepper.png" alt="Collapsible 5-step Guided Workflow Stepper showing Discover, AutoML, ROC and VarImp, IML or PDP, Validate CSV, and the Figure Pack trigger"><figcaption><p>The 5-step Guided Workflow Stepper connects Discovery, SIMON AutoML, diagnostics, xAI, external validation, and Figure Pack bundling.</p></figcaption></figure>

## QuickTour interactive guide & local plot caching

* **6-step QuickTour guide:** New users can launch a guided walkthrough overlay from the **Guide** button in the Dashboard toolbar, the **UpdateWatcher** popover, or the Command Palette (`Start Interactive Guide`).
* **Local IndexedDB plot cache:** Rendered Discovery and Exploration responses are cached locally inside your browser's IndexedDB so switching between tabs or revisiting completed splits loads instantaneously without hitting R worker pools twice. To purge cached plots manually, open `Ctrl+K` / `⌘K` and select **Clear Local Plot Cache** (or use cache-bypass refresh inside supported panels).

## Responsive mobile layout (`390×844`)

On narrow viewports (tablets and phones, verified at `390×844`), the left sidebar retracts into a touch-friendly **slide-over drawer** backed by a dimmed scrim overlay, opened via the top-left hamburger icon. Active dataset and queue chips relocate to a dedicated compact selection sub-bar beneath the navbar so touch targets remain uncluttered, while wide analytics tabs become horizontally finger-scrollable.

<figure><img src="../.gitbook/assets/shell-mobile-nav.png" alt="Mobile responsive slide-over navigation drawer in PANDORA on a 390 by 844 viewport"><figcaption><p>Responsive mobile navigation drawer with darkened backdrop on a 390×844 viewport.</p></figcaption></figure>

## Keyboard shortcuts summary

| Shortcut (Windows / Linux) | Shortcut (macOS) | Context | Action |
| :--- | :--- | :--- | :--- |
| `Ctrl+K` | `⌘K` | Anywhere (signed in) | Open or close the Command Palette |
| `↑` / `↓` / `Enter` | `↑` / `↓` / `↵` | Command Palette | Navigate and open highlighted match |
| `Esc` | `Esc` | Command Palette / Auth tabs | Close palette or return to the Sign In tab |
| `Ctrl+Shift+A` | `⇧⌘A` | Anywhere (signed in) | Toggle the docked AI Assistant |
| `Alt+Shift+P` | `⌥⇧P` | Sign In & Register password inputs | Peek / hide entered password |
| `Ctrl+V` | `⌘V` | AI Assistant composer | Paste a screenshot image directly (up to 3 per message) |

## Related pages

* [Account creation](user-account/account-creation.md)
* [Dashboard](dashboard.md)
* [Publication Figure Pack](figure-pack.md)
* [AI Assistant & live console](ai-assistant-and-console.md)
