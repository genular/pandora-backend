---
description: Compare dataset splits and trained models, audit exact chance thresholds, launch external validation, and export manuscript reports in Stage 3.
icon: chart-scatter
---

# Exploration & validation

**Predictive → Exploration** (`#/apps/supervised-learning/start-exploration`) opens when you click **Explore** on any completed queue (`status = 5`) from the [Dashboard](../../../general/dashboard.md). Every Stage 3 visualization, statistical audit, and external-validation dialog keys off the dataset split selected in **Step 1** and the trained model(s) checked in **Step 2**.

<figure><img src="../../../.gitbook/assets/exploration-overview-splits-models.png" alt="Stage 3 Exploration overview displaying the Context Header bar, Step 1 dataset splits table, and Step 2 trained models leaderboard with the Combrisson-Jerbi exact binomial chance banner and Predict on CSV action"><figcaption><p>Stage 3 — Exploration &amp; validation overview showing the Context Header bar, Step 1 dataset splits selector, and Step 2 model comparison table with exact small-sample chance thresholds.</p></figcaption></figure>

## Context Header bar and global filters

Pinned across the top of the Exploration workspace, the Context Header bar tracks your active run and exposes two filter selectors:

* **Outcome mode badge:** Displays `Classification`, `Regression`, or `Survival` for the loaded queue.
* **Copyable context chips:** Click **`Queue #<id>`**, **`Split #<id>`**, or **`N models selected`** to copy the identifier immediately for notes, API calls, or the [AI Assistant & live console](../../../general/ai-assistant-and-console.md).
* **`Manuscript / Report` button:** Opens the full reporting modal (*Manuscript Methods, TRIPOD+AI & Reproducible Script*) described below.
* **`Outcome` filter:** Multi-select to focus leaderboard rows and metrics on specific target classes or modeled outcome columns.
* **`Performance metrics` picker:** Multi-select controlling which evaluation metric columns appear in the Step 1 and Step 2 tables. Metrics adapt automatically to the queue's outcome mode; see [Model metrics](model-metrics/README.md).

### Manuscript / Report modal

Click **`Manuscript / Report`** in the Context Header bar to compile exact queue parameters, study-design settings, top consensus features, pipeline metadata, and — whenever you have run [External cohort validation](external-cohort-validation.md) in the same session — an **`Includes External Cohort Validation`** section badge.

* **Toolbar controls:** Set **`Top-k Features`** (`1–100`, default `25`), click **`Regenerate`** to bypass cached output, use **`Copy Tab`** to copy the active pane to the clipboard (JSON for the TRIPOD+AI table), and export four standalone artifacts: **`.md`** (Markdown), **`.html`** (formatted standalone HTML report), **`.bib`** (BibTeX citations), and **`.R`** (reproducible script).
* **Four modal tabs:**
  1. **`STAR Methods`** — publication-ready Methods prose derived from exact queue configuration, preprocessing order, donor grouping, batch adjustment, CV strategy, and pipeline hashes, with **`Copy STAR Methods`**.
  2. **`TRIPOD+AI Checklist`** — structured compliance table (`#`, `Section / Domain`, `Requirement`, color-coded `Status`, and `Auto-Populated Evidence`) with top summary tag counts (`Reported`, `Partial`, `Missing / User Action`, `N/A`, `Total`).
  3. **`BibTeX Citations`** — ready-to-import bibliography entries covering PANDORA, modeling algorithms, and statistical validation libraries, with **`Copy BibTeX`**.
  4. **`Reproducible R Script`** — standalone script reproducing preprocessing, splits, model training, and evaluation, with **`Copy R Script`**.

<figure><img src="../../../.gitbook/assets/exploration-manuscript-modal.png" alt="Manuscript Methods, TRIPOD+AI and Reproducible Script modal displaying the four tabs, Top-k Features numeric input, Regenerate, Copy Tab, and .md, .html, .bib, and .R download buttons"><figcaption><p>The Manuscript / Report modal presenting STAR Methods, TRIPOD+AI Checklist, BibTeX Citations, and Reproducible R Script with standalone .md, .html, .bib, and .R downloads.</p></figcaption></figure>

{% hint style="info" %}
**`Manuscript / Report` vs. `Publication Figure Pack`:** Use **`Manuscript / Report`** for structured text, checklist, citations, reproducible `.R` code, and **standalone `.html`** export (`.md`, `.html`, `.bib`, `.R`). Use the global **[Publication Figure Pack](../../../general/figure-pack.md)** (`+ Pin` on any chart → `Figure Pack (N)`) to organize up to 30 pinned panels and download a **`.zip`** bundle containing `.svg` / `.png` figures, auxiliary data `.csv` files, `METHODS_AND_REPRODUCIBILITY.md`, and `reproducibility_receipt.json` *(no HTML export)*.
{% endhint %}

## Step 1 — Dataset splits table

Each row represents a resample partition created when the queue ran. Check a split to load its models into Step 2 and activate the sub-tabs below.

* **Source tags in `IDs`:**
  * **`Initial`** — primary complete modeling matrix created from your Step 1 configuration (or each complete-case subset generated when [mulset - multiset intersection](../simon/mulset-multiset-intersection.md) ran).
  * **`Original RFE`** — reduced-feature split produced when [RFE - feature selection](../simon/rfe-feature-selection.md) was enabled.
  * **`Predicted`** — partition carrying stored prediction outputs.
  * **`Permuted Null → #<parentId>`** — matched shuffled-label twin (`data_source = 3`) generated when **Parallel Permuted-Label Null Control** was enabled in Stage 2, pointing to its real parent split ID.
* **Filtering, details, and downloads:** Click metric column headers to toggle filter ordering, use **`Filters (N)`** to reset active table filters, inspect **`Details`** (`total - train - test | models - features`), download the resample/training/testing `.csv` files or delete an individual split, and page at `5 / 10 / 25 / 50` rows.

## Step 2 — Compare trained models table

Displays every trained learner belonging to the active Step 1 split. Select one or more models using row checkboxes (or **`Select all` / `Clear`** and **`Clear all filters`**) to drive all downstream Stage 3 tabs.

* **Combrisson-Jerbi exact binomial chance banner *(Classification only)*:** Shown automatically above the leaderboard. Reports holdout **Test `N`**, number of **Classes**, **Theoretical Chance** along with exact binomial **`p < 0.05`** and **`p < 0.01`** accuracy cutoffs (Combrisson & Jerbi, 2015), and the **Majority-Class No-Information Rate (NIR)** with its **`p < 0.05`** cutoff. On small holdout cohorts, accuracy well above 50% can still fall inside random chance; each model row shows a matching green **`p=...`** pill when statistically above chance or an amber **`Small-sample chance`** pill when it is not.
* **`DELTA VS. NULL` column *(conditional)*:** Whenever the selected split has a completed **`Permuted Null → #<parentId>`** twin, this column reports each algorithm's performance gain over its own label-shuffled twin trained on the identical split and donor blocks.
* **`Predict on CSV (N)`:** Opens the batch inference & validation wizard for up to **10** selected models on an independent CSV cohort; see [External cohort validation](external-cohort-validation.md).
* **Bulk model download:** Exports the serialized R model objects (`.RData`) for all currently selected models.

{% hint style="info" %}
Note that individual Stage 3 diagnostic tabs (`Model diagnostics`, `Model interpretation (xAI)`, `Variable importance & BTM modules`, and `Permutation & chance`) also detect **degenerate flat-stump models** (learners predicting a constant value or probability across all rows) and mark them with flat-model guardrail pills/banners or exclude them automatically from consensus aggregation.
{% endhint %}

## Cross-tab analytical handoffs

Stage 3 tabs share live selection state so you can move directly from cohort-level ranking to mechanistic explanation without manually re-selecting models or searching column names:

1. **VarImp → 1D PDP / ICE:** Click a row-level **`PDP`** button, click any cell in **`Model Heatmap`**, or use **`Plot PDP / ICE →`** / **`Explain top 3 in PDP`** in [Variable importance & BTM modules](variable-importance.md) to jump straight to `Model interpretation (xAI)` → `Feature Effects`.
2. **SAM → 1D PDP / ICE:** Click **`Explain Top Hits in PDP →`** (toolbar) or **`Inspect 1D PDP →`** (Top Up-Regulated / Top Down-Regulated KPI cards) inside [SAM differential analysis](sam-analysis.md) to verify whether univariate hits also drive non-linear multivariate model predictions.
3. **ROC Cutoff / Regression Residuals → Shapley waterfall:** Inside [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](roc-curve-analysis.md), filter misclassified or borderline holdout samples in `Cutoff & Samples` and click **`Explain in Shapley →`** — or click any red outlier point (`|z| ≥ 1.96`) in `Residuals & Outliers` — to inspect that exact subject in `Sample Explanations`.
4. **Cox HR Forest / Permutation VIP → Feature Effects:** Click a feature bar in `Cox HR Forest` or jump from `PLS-DA VIP` / `PLS-R VIP` rankings to plot marginal response curves.
5. **External Cohort Validation → 1D PDP / ICE:** Click **`Explain Top Drivers (PDP) →`** inside the `Predict on CSV (N)` results header to jump directly to the trained ensemble's top drivers in `Feature Effects`.

## Stage 3 & Stage 4 documentation directory

All **6 active exploration sub-tabs** plus the shared confounder audit, blind external cohort validation wizard, and metric references:

| Tool / Guide | Location in Stage 3 | Purpose |
| :--- | :--- | :--- |
| [Variable importance & BTM modules](variable-importance.md) | Sub-tab 1 (`Variable Importance`) | Consensus feature ranking, cross-model concordance heatmap, cohort dotplots, 1-SE Pareto sparse panel (`k*`), and Blood Transcriptional Module enrichment |
| [Training summary](training-summary.md) | Sub-tab 2 (`Training Summary`) | CV fold distributions / concordance benchmark, train-CV vs. holdout gap dumbbell (`> 0.12` overfit warning), Holm-adjusted pairwise tests, and hyperparameter tuning profiles |
| [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](roc-curve-analysis.md) | Sub-tab 3 (`ROC Curve Analysis`) | ROC & DeLong 95% CIs, Precision-Recall, Calibration (Brier/ECE), Decision Curve Analysis, Cutoff & Holdout Sample Explorer, Regression Obs-vs-Pred & Residuals, Survival KM & Cox HR Forest |
| [Confounder independence audit](confounder-audit.md) | 6th view in `Model diagnostics` *(3rd in Regression / Survival)* & 5th tab in `Predict on CSV (N)` | Multivariable adjusted OR / β / HR forest plot, nested incremental value (ΔAUC + LRT, ΔR², ΔC-index), VIF collinearity, proxy checks, and stratified subgroups |
| [Model interpretation (xAI)](model-interpretation-xai.md) | Sub-tab 4 (`Model Interpretation`) | Model-agnostic `iml` suite: 1D PDP/ICE/c-ICE/ALE, Friedman H-statistic & 2D ALE/PDP surfaces, permutation loss & decision-tree surrogate, and Shapley/LIME waterfalls |
| [SAM differential analysis](sam-analysis.md) | Sub-tab 5 (`SAM`) | Non-parametric Significance Analysis of Microarrays with 0 ms live Δ slider, FDR presets, Q-Q / Volcano / Δ-vs-FDR / Split views, and CSV + Excel export |
| [Permutation & sample-size forecast](permutation-and-sample-size.md) | Sub-tab 6 (`Permutation & Chance`) | Exact analytical binomial chance curve, outer-CV empirical label permutations (up to 3 models), PLS-DA/PLS-R VIP stability, and inverse power-law `N*` sample-size forecaster |
| [External cohort validation](external-cohort-validation.md) | Step 2 `Predict on CSV (N)` button | Automated header-matching pre-flight, training-median imputation option, batch scoring (up to 10 models), external ROC/calibration, PCA Mahalanobis domain shift, and confounder audit |
| [Model metrics](model-metrics/README.md) | Reference guide | Formulas, ranges, and interpretation guidance across Classification, Continuous Regression, Survival (Cox), `train_test_gap`, and Combrisson-Jerbi exact chance thresholds |
