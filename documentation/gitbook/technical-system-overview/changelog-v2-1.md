---
icon: sparkles
description: "Release notes for PANDORA v2.1.0 spanning leakage-safe study design, Cox survival, interactive discovery, xAI, external validation, AI Assistant, and OpenAPI 3.0.3."
---

# What's new in v2.1.0

**PANDORA v2.1.0** (developed by [aTomic Lab](https://atomic-lab.org/) under **Dr. Adriana Tomic**) is a comprehensive release spanning leakage-guarded study design, Cox proportional-hazards survival modeling, interactive Stage 1 Discovery, expanded Stage 3 diagnostics and explainability, blind external cohort validation, a 24-dataset benchmark atlas, an embedded tool-using AI Assistant, Publication Figure Pack & TRIPOD+AI reporting, personal API keys with OpenAPI 3.0.3, and a full Global Administration Center.

| Release metric | v2.1.0 value |
| :--- | :--- |
| Reference runtime stack | Debian 12 (`bookworm`), PHP `8.2.36`, R `4.5.3`, MariaDB `10.11.19`, Nginx `1.22.1`, PM2 `5.3.0` |
| ML catalog (reference instance) | `163 / 243` installed packages (`Cls 129`, `Reg 94`, `Surv 4`) |
| Public Benchmark Atlas | `24` curated cohorts, `12` wet-lab techniques, `10` filter pills, `3` external validation pairs |
| Data Intake & Format Doctor | `24` automated diagnostic checks across pre-upload and existing files |
| Embedded AI Assistant | `14` strictly read-only, caller-scoped backend tools; up to `3` plot images |
| OpenAPI 3.0.3 specification | `137` Global Admin operations (`15` tags) / `106` Standard User operations (`14` tags) |
| R Plumber worker pool | `6` PM2 workers (`2` `pandora-analysis` + `4` `pandora-plots`) |
| UI localization | `25` user-selectable interface locales (`26` translation bundles shipped) |

---

## 1. Study Design & Leakage Prevention

* **Donor / group-aware splitting & CV:** Assign an optional **Donor / Batch Group ID** in [Start analysis (SIMON AutoML)](../data-analysis/predictive/simon/README.md) to enforce donor-disjoint train/test partitions and `groupKFold` cross-validation (excluded automatically from predictors), supported by an automatic repeated-ID detection banner with one-click assignment.
* **Train-only batch & covariate adjustment (pure base R):** Fit `Empirical-Bayes ComBat`, `Batch Mean-Centering`, `OLS Covariate Residualization` (up to 8 nuisance covariates), or `ComBat + OLS Residualization` strictly inside each cross-validation training fold without outcome labels; unseen external or holdout batches pass through unshifted.
* **Exploratory Batch & Variance Audit (PVCA & ComBat preview):** Quantify batch vs. outcome variance in [Batch & variance audit (PVCA & ComBat)](../data-analysis/discovery/pca-analysis/batch-variance-audit.md) using PVCA-lite (Type II SS via `car::Anova` with sequential Type I fallback), before-vs-after PCA scatter plots, marginal PERMANOVA (`vegan::adonis2`), and pairwise confounding tests (`Cramér's V`, `Kruskal ε²`, `Spearman ρ`), with a one-click handoff into SIMON's train-only adjustment panel.
* **In-fold CV imbalance sampling:** Configure `down`, `up`, or pure-R KNN `smote` sampling exclusively inside Classification CV training folds.
* **Configurable CV strategy & parallel permuted-label null controls:** Choose `repeatedcv` (`3–10` folds, `1–5` repeats) or `cv` with automatic `< k` clamp hints, and optionally launch a paired shuffled-label twin resample (`data_source = 3`) sharing the exact split and donor blocks (Classification, when RFE is off).

<figure><img src="../.gitbook/assets/discovery-pca-batch-pvca.png" alt="Stage 1 PCA Batch and Variance Audit panel showing PVCA-lite variance decomposition before and after preview adjustment, confounding risk KPI cards, and PCA comparison scatter plots"><figcaption><p>PVCA-lite batch variance decomposition and confounding audit preview inside Stage 1 PCA analysis</p></figcaption></figure>

---

## 2. Modeling, Survival & Live Execution Telemetry

* **Three enabled outcome modes:** Switch cleanly across **Classification**, **Continuous Regression** (numeric response with `≥ 5` unique values), and **Survival (Cox)** (binary `0/1` event + required follow-up time column) backed by four Cox engines (`coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, `coxph`). *(Only the separate legacy Regression formula selector remains marked `Coming soon` and disabled.)*
* **Regime Advisor & curated presets:** Automatic dataset regime diagnostics (`N_train`, `P`, `P/N`, missingness, balance) drive one-click **`Apply Recommended Suite`**, imbalance/imputation helper chips, **6 curated presets** (`High-Dimensional Omics (P >> N)`, `Small-N Regularized Screening`, `Clinical Tabular`, `Non-Linear Interaction Suite`, `Imbalanced Cohort Suite`, `Fast Sanity Run`), **4 per-model risk pills** (`SMALL_N_COLLAPSE`, `P_GE_N_UNREGULARIZED`, `DATA_HUNGRY`, `EST_SLOW`), and **3 cohort warnings**. See [Regime Advisor & curated presets](../data-analysis/predictive/simon/regime-advisor-and-presets.md).
* **Validation-issues recovery:** Pre-flight validation surfaces affected column chips with one-click **`Exclude these columns & Re-validate`** and **`Add medianImpute & Re-validate`**.
* **Live per-model telemetry drawer:** Expand any row in the [Dashboard](../general/dashboard.md) queue table (`GET /backend/queue/{id}/telemetry`) for study-design chips, segmented progress (`succeeded`, `failed`, `skipped`, `running`), active-model pulse banner with elapsed ticker, trimmed-median ETA, stale-heartbeat alerts, split filter tabs (including `(Null)` twins), and **12 normalized error codes** with remediation hints. Queue table polling adapts automatically (`2.5 s` active / `10 s` idle) and exports Excel (`.xlsx`).

---

## 3. Interactive Stage 1 Data Discovery

* **Smart Guide & unified workbench shell:** Auto-profiling **Smart Guide** across all six Discovery tabs (`overview`, `correlation`, `clustering`, `PCA/MCA`, `t-SNE`, `UMAP`) with grouping chips, assay cues, collapsible 4-card `Learn` panels, unified `Interactive | Publication | Split` stage switcher, and a slide-over `R Style` drawer for ggplot2 typography, theme, palette, and sizing. See [Discovery overview](../data-analysis/discovery/README.md) and [Side panel & preprocessing](../data-analysis/discovery/side-panel.md).
* **Five assay preprocessing presets:** Conflict-guarded transform picker enforcing canonical execution order (`asinh5`, `asinh150`, `log2_lod`, `clr`, `zv`, `nzv`, imputers, power transforms, `center`, `scale`, `range`, `pareto`, `corr`) with presets for `CyTOF`, `Flow`, `Cytokine / Titer`, `Compositional`, and `Standard`.
* **Longitudinal trajectories & Δ-feature workbench:** Compute wide (`1 Row / Donor`) or long post-baseline tables with five transforms (`Δ = Tk − T0`, `log₂ Fold-Rise`, `% Change`, `Baseline + Δ`, `Per-Donor Slope`), duplicate donor×visit collapsing, median + Q25–Q75 IQR spaghetti ribbons, paired statistics (`Cohen's dz`, BH-FDR `Paired-t` and `Wilcoxon`), and direct **`Save & Open in SIMON →`**. See [Longitudinal trajectories](../data-analysis/discovery/longitudinal-trajectories.md).
* **Interactive correlation & brushable clustering:** Interactive ECharts correlation matrices with clicked-pair inspector and `Top Pairs` explorer ([Correlation](../data-analysis/discovery/correlation.md)), plus annotated hierarchical clustering heatmaps with `Brush Samples` cohort export ([Hierarchical clustering](../data-analysis/discovery/hierarchical-clustering.md)).
* **Interactive scatter, dual lasso & Express AutoML:** Default interactive mode across [PCA & MCA](../data-analysis/discovery/pca-analysis.md), fixed-2D [t-SNE](../data-analysis/discovery/t-sne-analysis/README.md), and [UMAP](../data-analysis/discovery/umap.md) supporting Box/Polygon lasso enrichment (`Cohort A vs. Rest` and dual `Cohort A vs. B`, Wilcoxon/Welch + BH-FDR, Cohen's `d`, Effect Bars / Mini Volcano, `χ²`/Fisher + Cramér's `V`) and 1-click **Express AutoML** (3 ensemble presets + automatic leakage shield). See [Interactive scatter, lasso & Express AutoML](../data-analysis/discovery/interactive-scatter-and-lasso.md).

---

## 4. Stage 3 Diagnostics, Confounder Audit, xAI, SAM & Power Forecasting

* **Small-sample chance & flat-stump guardrails:** The [Exploration & validation](../data-analysis/predictive/exploration/README.md) models table computes exact Combrisson-Jerbi binomial chance cutoffs (`p < 0.05`, `p < 0.01`, majority-class NIR) alongside conditional `Delta vs. Null` columns, while Stage 3 diagnostic sub-tabs flag degenerate constant-prediction (`Flat`) models with one-click switching to the best non-flat model.
* **Variable importance & BTM modules (6 views):** `Importance Bars`, `Model Heatmap`, `Cohort Dotplot`, `Consensus Table`, `Pareto Panel`, and **`BTM Modules`** (Blood Transcription Module enrichment for HGNC symbols). See [Variable importance & BTM modules](../data-analysis/predictive/exploration/variable-importance.md).
* **Training summary (up to 4 views):** `CV Fold Distributions` (or `Concordance Benchmark` in Survival), `Train CV vs. Holdout Gap`, `Pairwise Significance` (paired t-test, Wilcoxon, Holm `p`), and hyperparameter `Tuning Profiles`. See [Training summary](../data-analysis/predictive/exploration/training-summary.md).
* **Outcome-aware model diagnostics:** Classification offers `ROC & DeLong`, `Precision-Recall`, `Calibration (Brier/ECE)`, `Decision Curve (DCA)`, interactive `Cutoff & Samples` (5 quick presets + `Explain in Shapley →` handoff), and `Confounder Audit`; Regression offers `Observed vs. Predicted`, `Residuals & Outliers`, and `Confounder Audit`; Survival offers `Kaplan-Meier Curves`, `Cox HR Forest`, and `Confounder Audit`. See [Model diagnostics](../data-analysis/predictive/exploration/roc-curve-analysis.md).
* **Confounder independence audit:** Available on both Stage 3 holdout splits and external cohorts with multivariable effect forest plots (adjusted OR / `β` / HR), nested incremental value (`ΔAUC` / `ΔR²` / `ΔC-index`), VIF, proxy correlations, EPV (`< 10`) warnings, and `BayesGLM` separation fallback. See [Confounder independence audit](../data-analysis/predictive/exploration/confounder-audit.md).
* **Modular Explainable AI (xAI):** Four analysis modes — `Feature Effects` (1D PDP, ICE, c-ICE, unbiased 1D ALE), `Interactions` (H-Statistic, 2D ALE, 2D joint PDP), `Global & Surrogate` (permutation loss + depth 2–4 surrogate tree), and `Sample Explanations` (`Shapley & LIME Waterfalls` with searchable cohort picker and contrast comparison). See [Model interpretation (xAI)](../data-analysis/predictive/exploration/model-interpretation-xai.md).
* **Interactive SAM analysis:** Instant client-side `Δ` threshold slider (`FDR ≤ 5%`, `10%`, `20%`, `Max Signal`) across `SAM Q-Q Corridor`, `Volcano Plot`, `Δ vs. FDR Tradeoff`, and split views with PDP handoff. See [SAM differential analysis](../data-analysis/predictive/exploration/sam-analysis.md).
* **Permutation testing & sample-size (`N*`) forecasting:** Analytical 0 ms null curves, empirical outer-CV real-vs-null density (up to 3 models per run), `p`-value convergence trace, `PLS-DA` / `PLS-R` VIP stability, and inverse power-law learning-curve extrapolation (`POST /plots/exploration/learning-curve`) with auto-drafted power statements. See [Permutation & sample-size forecast](../data-analysis/predictive/exploration/permutation-and-sample-size.md).

<figure><img src="../.gitbook/assets/exploration-learning-curve-forecast.png" alt="Stage 3 Sample-Size Forecast view plotting inverse power-law learning curve extrapolation across target cohort sizes N with confidence bands and power summary"><figcaption><p>Inverse power-law sample-size (N*) learning-curve forecast inside Stage 3 Permutation & Chance</p></figcaption></figure>

---

## 5. Blind External Cohort Validation

* Score up to **10** trained models per batch request in [External cohort validation](../data-analysis/predictive/exploration/external-cohort-validation.md) using either a Workspace CSV or an inline file upload.
* Includes automatic header-name pre-flight matching (`matched / required · %`), optional training-set median imputation for missing columns, frozen `batchAdjustmentReport` alerts for unseen or missing batches, and up to **5 result tabs**: `Summary & Validation`, `ROC / Calibration`, `Domain Shift`, `Samples`, and `Confounder Audit`, plus scored CSV download/save and Figure Pack pinning.

---

## 6. Data Intake Doctor & 24-Dataset Public Benchmark Atlas

* **Data Intake & Format Doctor:** Dual-mode repair dialog (pre-upload toggle + non-destructive `Clean & Fix` copy on existing [Workspace](../general/workspace.md) files) featuring a 0–100 readiness score ring, **24 diagnostic checks** (quotes, Excel multi-sheet workbooks, BOM/legacy encoding, preamble skipping, delimiters, disguised `NA`, infinities, decimal commas, thousands separators, duplicate/blank headers, ragged rows, units, censored `<LOD` handling with half-LOD option, mixed numerics, and sentinel values), before/after preview, and streaming server cleaning for files `> 25 MB`. See [Data Intake & Format Doctor](../general/workspace/data-intake-doctor.md).
* **24-Dataset Public Benchmark Atlas:** Curated seed cohorts across **12 wet-lab techniques**, **10 filter pills**, **3 external validation pairs** (including the paired Berry TB UK and South Africa cohorts used in the [5-minute first analysis](../getting-started/quickstart/first-analysis-walkthrough.md)), one-click paired cohort import, recommended target/transform recipes, DOI links, and 5-row inline previews. See [Public Benchmark Atlas](../general/workspace/public-benchmark-atlas.md).

---

## 7. Navigation, AI Assistant & Live Console

* **Guided shell navigation:** Collapsible 5-step workflow stepper (`Discover → AutoML → ROC & VarImp → IML / PDP → Validate CSV`), `Ctrl+K` / `⌘K` `Fuse.js` fuzzy Command Palette across views, datasets, queues, and actions, `QueueCompletionWatcher` toast notifications, mobile card layouts, and finger-scrollable tabs. See [Navigation & interface](../general/navigation-and-interface.md).
* **Dockable AI Assistant & Live Console:** Resizable panel (`bottom`, `right`, or floating) pairing multi-user isolated activity logs (`My Activity` + admin-only `System` stream) with the streaming **AI Assistant** (`Ctrl+Shift+A` / `⇧⌘A`): **14 strictly read-only, caller-scoped backend tools**, prompt-injection delimiter isolation, expandable tool-call trace, up to **3 attached plot images** (visible DOM charts, pinned Figure Pack panels, paste, or drag-and-drop), route-aware starter chips, Markdown chat export, external OpenAI-compatible HTTPS endpoints, and optional server-only host `agy-api` integration. See [AI Assistant & live console](../general/ai-assistant-and-console.md).

---

## 8. Publication Figure Pack & TRIPOD+AI Reports

* **Publication Figure Pack (`.zip`):** Browser-persisted `el-dialog` modal (IndexedDB `pandora_figure_pack_v1`, quota **30 figures / 40 MB**) supporting drag/reorder, editable `Fig1A`/`Fig1B` panel labels and captions, per-card **`Ask AI`** raster handoff, auxiliary CSV artifacts, `METHODS_AND_REPRODUCIBILITY.md`, and `reproducibility_receipt.json` bundled into a single `.zip`. See [Publication Figure Pack](../general/figure-pack.md).
* **Manuscript / Report modal:** Export TRIPOD+AI-aligned study documentation from the Stage 3 Exploration header as Markdown (`.md`), standalone HTML (`.html`), BibTeX citations (`.bib`), and a reproducible R script (`.R`).

---

## 9. Personal API Keys & OpenAPI 3.0.3

* **Personal API keys (`pdr_live_`):** Issue up to **10** named keys per account with optional expiration presets, hashed with `SHA-256` for verification and encrypted at rest with `AES-256-GCM` for session-authenticated temporary reveal (60 s TTL). Keys inherit the caller's exact role across PHP backend, R plots, and R analysis services via `Authorization: Bearer`, `X-API-Key`, or `X-TOKEN` headers; key-management endpoints remain strictly session-only.
* **Interactive OpenAPI 3.0.3 explorer:** Live role-scoped spec (`GET /backend/api/openapi.json`) exposing **137** operations for Global Administrators (`97` backend, `35` plots, `5` analysis; `15` tags) and **106** operations for Standard Users (`66` backend, `35` plots, `5` analysis; `14` tags), with copyable `cURL`, Python (`requests`), and R (`httr2`) quick-start snippets, a Base64 JSON payload helper, and an in-browser **Execute** runner. See [API keys & OpenAPI reference](../api-and-docs/README.md).

<figure><img src="../.gitbook/assets/api-openapi-reference.png" alt="Interactive OpenAPI 3.0.3 Reference explorer showing role-scoped endpoint counter, service and HTTP method filters, tag strip, and expandable operation documentation cards"><figcaption><p>Role-scoped interactive OpenAPI 3.0.3 Reference explorer inside API & Docs</p></figcaption></figure>

---

## 10. Administration Center & Security Hardening

* **6-tab Administration Center (Global Admin only):** Dedicated workspace (`#/admin/index`) featuring `Overview` (KPIs & disk usage), `Users & Invites` (invite codes, user dossier with per-session revocation, password reset), `SIMON Tasks` (cross-user monitor, stale stop-lock clearing), `Storage & Datasets` (orphan artifact cleanup, publish CSV to public catalog), `ML & Public Catalog` (package enable/disable toggles, `Sync Default Atlas`), and `System & Audit Log` (live `R Pool: 6/6` telemetry, guarded git `Update`, exportable `admin_audit.jsonl`). See [Administration Center](../administration/README.md).
* **Infrastructure & authentication hardening:** First-user Global Admin bootstrap, offline password resets via a **32-character personal recovery key** (shown once at signup or on rotation in [User settings](../general/user-account/user-settings.md)), adaptive captcha and lockout cooldowns, loopback-pinned MariaDB (`127.0.0.1`) with random 48-character build-time passwords, private setgid `2770` runtime tree outside `/tmp`, `0640` `config.yml`, authenticated download tokens (blocking direct `/downloads/` HTTP access), explicit reverse-proxy header trust (`PANDORA_TRUSTED_PROXIES`, `PANDORA_TRUST_CLOUDFLARE_HEADERS`), per-request `pandora.current_uid` reset hooks across all 6 PM2 R workers, and automatic idempotent startup SQL migrations (`2026_12_study_design_telemetry.sql`).

## Upgrading to v2.1.0

Existing Docker deployments reusing `genular_data_latest` upgrade smoothly via [Reinstallation & upgrades](../getting-started/quickstart/reinstallation.md) — `prepare_docker_storage.sh` automatically runs `documentation/installation/migrations/2026_12_study_design_telemetry.sql` idempotently on startup, and no extra base-image packages are required. Remember to preserve your `PANDORA_APP_KEY` value across container recreations so previously stored API keys stay decryptable.
