---
description: Supervised machine learning, cross-validated benchmarking, explainable AI, and blind external cohort validation in PANDORA v2.1.0.
icon: brain-circuit
---

# Predictive overview

The **Predictive** workspace guides biomedical and clinical datasets from leakage-safe supervised modeling to mechanistic interpretation, statistical robustness testing, and external cohort validation. It connects seamlessly to the exploratory workflow in [Discovery overview](../discovery/README.md) and tracks active runs through the 5-step workflow stepper across the top of the interface.

* **Stage 2 — [Start analysis (SIMON AutoML)](simon/README.md):** Configure outcome mode, assay-specific preprocessing, donor-disjoint splitting, train-only batch adjustment, and cross-validation; receive cohort-aware recommendations from the [Regime Advisor & curated presets](simon/regime-advisor-and-presets.md); select algorithms across the installed catalog; validate feature hygiene; and queue asynchronous training jobs monitored on the [Dashboard](../../general/dashboard.md).
* **Stage 3 — [Exploration & validation](exploration/README.md):** Inspect completed splits and trained models side by side with exact small-sample chance thresholds and permuted-null comparisons; examine [Variable importance & BTM modules](exploration/variable-importance.md), [Training summary](exploration/training-summary.md), [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](exploration/roc-curve-analysis.md), [Confounder independence audit](exploration/confounder-audit.md), [Model interpretation (xAI)](exploration/model-interpretation-xai.md), [SAM differential analysis](exploration/sam-analysis.md), and [Permutation & sample-size forecast](exploration/permutation-and-sample-size.md); and generate submission-ready drafts in the **Manuscript / Report** modal.
* **Stage 4 — [External cohort validation](exploration/external-cohort-validation.md):** Launch `Predict on CSV (N)` directly from Stage 3 to score up to 10 trained models on an independent cohort CSV (blind or labeled), inspect calibration and Mahalanobis PCA domain shift, run an external confounder audit, and export or save the fully annotated predictions back to your [Workspace](../../general/workspace.md).

{% hint style="tip" %}
Need a rapid subgroup model directly from a PCA, t-SNE, or UMAP embedding? Use the one-click **Express AutoML** dialog inside Stage 1's interactive scatter lasso workflow; see [Interactive scatter, lasso & Express AutoML](../discovery/interactive-scatter-and-lasso.md).
{% endhint %}

<figure><img src="../../.gitbook/assets/predictive-setup-classification-design.png" alt="PANDORA Stage 2 Start analysis view showing the Pre-Flight Assistant strip, three-way Outcome Mode radio, assay preprocessing presets, donor group ID, and leakage-safe study-design options for Classification"><figcaption><p>Stage 2 — Start analysis (SIMON AutoML) configured for Classification with donor-aware grouping, assay preprocessing presets, and collapsible batch-adjustment and cross-validation panels.</p></figcaption></figure>

## Workspace sections

{% tabs %}
{% tab title="1. Start analysis (SIMON AutoML)" %}
Open **Predictive → Start** (`#/apps/supervised-learning/start-analysis`) after selecting a CSV dataset in the [Workspace](../../general/workspace.md).

* **Step 1 — Dataset & Study Design:** Review the compact **Pre-Flight Assistant** summary strip, choose an **Outcome Mode** (`Classification`, `Continuous Regression`, or `Survival (Cox)`), apply one-click assay preprocessing presets, define predictors/exclusions and a `50–95%` train/test partition, and configure longitudinal Δ-feature extraction, donor-disjoint splitting, in-fold class-imbalance sampling, parallel permuted-label null controls, train-only batch/covariate adjustment, and cross-validation.
* **Step 2 — Algorithm Selection:** Use the [Regime Advisor & curated presets](simon/regime-advisor-and-presets.md) to load an installed model suite suited to your cohort's `P / N` ratio and sample size, or drag and drop algorithms between the available and selected lists with task and feature-tag filters, per-model execution timeouts (`1–1000` min), [mulset - multiset intersection](simon/mulset-multiset-intersection.md), and [RFE - feature selection](simon/rfe-feature-selection.md).
* **Step 3 — Pre-Flight Validation & Launch:** Run `Validate data`, inspect sparsity and candidate resamples, resolve any missing or invalid predictor columns with one-click recovery buttons, and submit the queue.
{% endtab %}

{% tab title="2. Exploration & validation" %}
Open **Predictive → Exploration** (`#/apps/supervised-learning/start-exploration`) by clicking **Explore** on any completed queue in the [Dashboard](../../general/dashboard.md).

* **Splits & Models Overview:** Choose a dataset split (`Initial`, `Original RFE`, `Predicted`, or `Permuted Null → #<id>`) and select trained models from the ranked leaderboard displaying exact Combrisson-Jerbi chance tags and `DELTA VS. NULL` gains.
* **Performance & Discrimination:** Compare metrics across [Model metrics](exploration/model-metrics/README.md), inspect fold stability and overfitting gaps in [Training summary](exploration/training-summary.md), and run mode-specific diagnostic plots in [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](exploration/roc-curve-analysis.md).
* **Mechanistic & Biological Insight:** Rank consensus drivers and Blood Transcriptional Modules in [Variable importance & BTM modules](exploration/variable-importance.md), decompose global and per-sample behavior in [Model interpretation (xAI)](exploration/model-interpretation-xai.md), and run non-parametric permutation screens in [SAM differential analysis](exploration/sam-analysis.md).
* **Independence, Robustness & Reporting:** Test adjusted incremental value in [Confounder independence audit](exploration/confounder-audit.md), run outer-CV label permutations and power-law `N*` curves in [Permutation & sample-size forecast](exploration/permutation-and-sample-size.md), score independent cohorts via [External cohort validation](exploration/external-cohort-validation.md), and bundle outputs with **Manuscript / Report** or the [Publication Figure Pack](../../general/figure-pack.md).
{% endtab %}
{% endtabs %}

## Outcome-mode UI availability matrix

All three outcome modes — **Classification**, **Continuous Regression**, and **Survival (Cox)** — are live and selectable via the `Outcome Mode` radio in Stage 2 Step 1. *(Only the separate legacy `Regression` formula dropdown field remains disabled and marked `Coming soon`.)* Stage 2 algorithm filtering and Stage 3 diagnostic tabs adapt automatically to the queue's outcome mode.

| Stage / Capability | Classification | Continuous Regression | Survival (Cox) |
| :--- | :--- | :--- | :--- |
| **Stage 2 `Outcome Mode` & `Response` picker** | Enabled (≥ 2 classes; multiclass excludes `Two Class Only` learners) | Enabled (numeric response with ≥ 5 unique values) | Enabled (binary `0/1` event indicator + required `Follow-up Time Column`) |
| **Stage 2 legacy `Regression` formula dropdown** | Not applicable | Disabled (`Coming soon`) | Not applicable |
| **Stage 2 eligible algorithm catalog** | Installed classification learners filtered by class count | Installed regression learners | 4 built-in Cox engines (`coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, `coxph`) |
| **Stage 2 Regime Advisor & curated presets** | Enabled (all 6 presets eligible when packages installed) | Enabled (5 presets; excludes `Imbalanced Cohort Suite`) | Enabled (4 presets; excludes `Non-Linear Interaction Suite` and `Imbalanced Cohort Suite`) |
| **Stage 2 Donor Group ID, Longitudinal Time col, Train-Only Batch Adjust & CV Config** | Enabled | Enabled | Enabled |
| **Stage 2 CV Imbalance Sampling (`none` / `down` / `up` / `smote`)** | Enabled (in-fold only) | Disabled | Disabled |
| **Stage 2 Parallel Permuted-Label Null Control** | Enabled (disabled while RFE is active) | Disabled | Disabled |
| **Stage 2 Mulset (`Intersection Extraction`) & `RFE`** | Enabled | Enabled | Enabled (with donor-grouped CV folds when Group ID is set) |
| **Stage 3 Context Header & `Manuscript / Report` modal** | Enabled (4 tabs; `.md`, `.html`, `.bib`, `.R`) | Enabled (4 tabs; `.md`, `.html`, `.bib`, `.R`) | Enabled (4 tabs; `.md`, `.html`, `.bib`, `.R`) |
| **Stage 3 Combrisson-Jerbi exact chance banner & `p` pills** | Enabled | Hidden | Hidden |
| **Stage 3 `DELTA VS. NULL` column** | Shown when a Permuted Null Twin split ran | Not applicable | Not applicable |
| **Stage 3 `Variable Importance` (6 views incl. BTM Modules)** | Enabled | Enabled | Enabled |
| **Stage 3 `Training Summary` — fold distribution / benchmark** | Enabled (`CV Fold Distributions`) | Enabled (`CV Fold Distributions`) | Enabled (`Concordance Benchmark`, `C-Index`) |
| **Stage 3 `Training Summary` — `Train CV vs. Holdout Gap`** | Enabled | Enabled | Enabled |
| **Stage 3 `Training Summary` — `Pairwise Significance`** | Enabled (≥ 2 models; Holm paired t & Wilcoxon) | Enabled (≥ 2 models; Holm paired t & Wilcoxon) | Disabled (no paired `caret` CV folds) |
| **Stage 3 `Training Summary` — `Tuning Profiles`** | Conditional (when tuning grids exist) | Conditional (when tuning grids exist) | Conditional (when tuning grids exist) |
| **Stage 3 `Model diagnostics` (`ROC Curve Analysis`) views** | 6 views (`ROC & DeLong`, `Precision-Recall`, `Calibration (Brier/ECE)`, `Decision Curve (DCA)`, `Cutoff & Samples`, `Confounder Audit`) | 3 views (`Observed vs. Predicted`, `Residuals & Outliers`, `Confounder Audit`) | 3 views (`Kaplan-Meier Curves`, `Cox HR Forest`, `Confounder Audit`) |
| **Stage 3 `Confounder Audit` regression model** | Logistic regression (`arm::bayesglm` separation fallback) + LRT & DeLong ΔAUC | Linear regression with HC3 robust SE + ΔR² | Cox proportional hazards + `cox.zph` test + ΔC-index |
| **Stage 3 `Model Interpretation` (xAI — 4 stepped modes)** | Enabled (with target class selector) | Enabled | Enabled |
| **Stage 3 `SAM` differential analysis** | Enabled (`Two class unpaired` / `Multiclass`) | Enabled (`Quantitative`) | Enabled (`Survival`; plus `One class` & `Pattern discovery`) |
| **Stage 3 `Permutation & Chance` empirical CV & forecast** | Enabled (`PLS-DA VIP` toggle available) | Enabled (`PLS-R VIP` toggle available) | Enabled (donor group-blocked survival branch; VIP toggle hidden) |
| **Stage 4 `Predict on CSV (N)` external validation** | Enabled (up to 10 models; AUROC, accuracy, ROC/calibration, PCA shift, confounder audit) | Enabled (up to 10 models; R², RMSE, MAE, PCA shift, confounder audit) | Enabled (up to 10 models; optional event + time cols, C-index, HR, PCA shift, confounder audit) |

## Typical end-to-end checklist

1. **Audit your data first:** Upload and repair formatting issues with the [Data Intake & Format Doctor](../../general/workspace/data-intake-doctor.md), and inspect variance structure or batch effects in [Batch & variance audit (PVCA & ComBat)](../discovery/pca-analysis/batch-variance-audit.md).
2. **Prevent leakage at setup:** Assign repeated-subject columns to **Donor / Batch Group ID**, keep outcome-defining variables out of **Predictors**, and configure **Train-Only Batch & Covariate Adjustment** rather than adjusting the full matrix offline before splitting.
3. **Match model complexity to cohort size:** Start with the suite highlighted by the [Regime Advisor & curated presets](simon/regime-advisor-and-presets.md) and enable the **Parallel Permuted-Label Null Control** on pilot classification cohorts.
4. **Validate before interpreting:** Confirm generalization gap, calibration, confounder independence, and permutation significance before drawing mechanistic conclusions from variable importance or Shapley waterfalls.
5. **Test on an independent cohort:** Score an external CSV with [External cohort validation](exploration/external-cohort-validation.md), then export figures via the [Publication Figure Pack](../../general/figure-pack.md) and text/code via **Manuscript / Report**.
