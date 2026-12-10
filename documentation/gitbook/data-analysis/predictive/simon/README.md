---
description: Configure variables, study design, preprocessing, algorithms, and pre-flight validation in PANDORA's SIMON AutoML workspace.
icon: sliders
---

# Start analysis (SIMON AutoML)

**Predictive → Start** (`#/apps/supervised-learning/start-analysis`) builds leakage-safe supervised modeling queues powered by PANDORA's SIMON (Sequential Iterative Modeling Over Night) AutoML engine. After selecting a `.csv` file in the [Workspace](../../../general/workspace.md) — or arriving via **Save & Open in SIMON →** from [Longitudinal trajectories](../../discovery/longitudinal-trajectories.md) or **Configure Train-Only Adjustment in SIMON →** from [Batch & variance audit (PVCA & ComBat)](../../discovery/pca-analysis/batch-variance-audit.md) — work through the three numbered steps tracked across the top header: **1 Configure Variables → 2 Choose ML Algorithms → 3 Validate & Queue**.

{% hint style="info" %}
Looking for one-click subgroup modeling on a brushed PCA, t-SNE, or UMAP cluster? The lightweight **Express AutoML** dialog is mounted inside Stage 1's interactive scatter view; see [Interactive scatter, lasso & Express AutoML](../../discovery/interactive-scatter-and-lasso.md).
{% endhint %}

## Step 1 — Dataset & study design

The first card defines your prediction target, feature set, assay transforms, data partitioning, and anti-leakage study-design controls. A live formula tag strip at the top summarizes the active selection alongside a **Clear** button to reset the form.

<figure><img src="../../../.gitbook/assets/predictive-setup-classification-design.png" alt="Step 1 Dataset and Study Design panel configured for Classification, showing the Pre-Flight Assistant strip, Outcome Mode radio, assay preprocessing preset chips, partition split slider, donor group ID, CV imbalance sampling, and collapsible batch and CV panels"><figcaption><p>Step 1 — Dataset &amp; Study Design in Classification mode with the compact Pre-Flight Assistant banner, assay preprocessing presets, and anti-leakage controls.</p></figcaption></figure>

### Pre-Flight Assistant strip

At the top of Step 1, the compact **Pre-Flight Assistant** banner summarizes the active CSV automatically using compact status pills:

* **`rows × cols`** — total observations and columns in the uploaded file.
* **`NA%`** — overall missing-value rate across the table.
* **`Balanced` or `n << p`** — quick geometry cue highlighting whether predictors outnumber rows.
* **`N flagged`** — count of candidate identifier or constant columns that should usually be excluded from predictors.
* **`Full Profile`** — expands the interactive dataset profiler inline, letting you click directly to assign an outcome column, exclude flagged columns, or apply a suggested preprocessing transform without leaving Stage 2.

### Outcome Mode and Response variable

All three outcome modes are enabled directly through the **Outcome Mode** radio selector and feed into the main searchable **Response** multi-select:

* **`Classification`** — categorical binary or multiclass outcomes (≥ 2 discrete classes). When an outcome has more than 2 classes, Step 2 automatically filters out learners tagged `Two Class Only`.
* **`Continuous Regression`** — numeric response columns with **≥ 5 unique finite values**. Step 2 filters the catalog to installed regression engines and Stage 3 switches diagnostics to observed-vs-predicted and residual outlier views.
* **`Survival (Cox)`** — right-censored time-to-event modeling. Selecting this mode reveals the required **`Follow-up Time Column`** picker (single column, automatically excluded from predictors) while **`Response`** holds the binary `0/1` event indicator (`0` = censored, `1` = event). Step 2 restricts selection to PANDORA's four built-in Cox survival engines:
  * `coxnet_lasso` — L1-penalized Cox proportional hazards (`glmnet`).
  * `coxnet_elastic` — elastic-net penalized Cox proportional hazards (`glmnet`).
  * `coxnet_ridge` — L2-penalized Cox proportional hazards (`glmnet`).
  * `coxph` — unpenalized multivariable Cox proportional hazards (`survival::coxph`).

{% hint style="warning" %}
**Do not confuse `Continuous Regression` with the legacy `Regression` dropdown.** Numeric regression modeling is fully enabled by choosing **Continuous Regression** in the top **Outcome Mode** radio and selecting your target column in **Response**. Only the separate legacy **`Regression`** custom-formula dropdown directly beneath **Response** is disabled and labeled **`Coming soon`**.
{% endhint %}

<figure><img src="../../../.gitbook/assets/predictive-setup-survival.png" alt="Step 1 Dataset and Study Design panel switched to Survival (Cox) mode displaying the required Follow-up Time Column field alongside the binary event Response selector and disabled classification-only switches"><figcaption><p>Switching Outcome Mode to Survival (Cox) reveals the required Follow-up Time Column input and automatically disables classification-only CV imbalance sampling and permuted-label null controls.</p></figcaption></figure>

### Predictors, exclusions, partition, and exploration classes

* **Predictors & `ALL` switch:** Toggle the predictor switch on to include every eligible column automatically, or leave it off to search and pick individual biomarkers remotely by column name.
* **Exclude predictors:** Enabled whenever the `ALL` predictor mode is active. Use it to remove sample IDs, clinical covariates reserved for downstream auditing, redundant timestamps, or columns leaking the outcome label.
* **Training / Testing partition split (`50–95%`):** Drag the slider (step `5%`, default `75%`) or type an exact integer to set the fraction allocated to model training and cross-validation. The remainder forms the untouched holdout test split.
* **Timepoint / Visit Column (Longitudinal):** Optional single-column selector (automatically excluded from predictors) identifying repeat study visits. Once selected, a helper strip displays **`Build Paired Δ-Features / Inspect Trajectories`**, which launches the **Longitudinal Delta Workbench** inside an inline modal (`Δ = Tk − T0`, `log₂` fold-rise, `% Change`, `Baseline + Δ`, and per-donor slope) with a one-click option to save the derived dataset and load it directly into SIMON. See [Longitudinal trajectories](../../discovery/longitudinal-trajectories.md) for full details.
* **Additional Exploration Classes:** Optional remote multi-select for extra grouping or clinical metadata columns (such as sex, age group, study site, or treatment arm). These columns are excluded from model fitting but carried into Stage 3 exploration and [Confounder independence audit](../exploration/confounder-audit.md).

### Assay preprocessing presets and conflict-guarded pipeline

Apply a domain-tuned pipeline in one click using the **5 Assay Presets** row, or fine-tune tokens in the conflict-guarded **Preprocessing** multi-select:

| Assay Preset | Included Tokens (canonical execution order) | Typical Use Case |
| :--- | :--- | :--- |
| **`CyTOF`** | `asinh5`, `zv`, `nzv`, `pareto` | Mass cytometry intensities (arcsinh cofactor 5 + Pareto scaling) |
| **`Flow`** | `asinh150`, `zv`, `nzv`, `pareto` | Fluorescence flow cytometry MFI values (arcsinh cofactor 150) |
| **`Cytokine / Titer`** | `log2_lod`, `zv`, `center`, `scale` | Multiplex cytokines, Luminex, ELISA, and antibody titers spanning orders of magnitude |
| **`Compositional`** | `clr`, `zv`, `center`, `scale` | Relative abundances, microbiome fractions, and cell-type percentages summing to a constant |
| **`Standard`** | `center`, `scale` | Already-normalized continuous omics or clinical laboratory tables |

Full set of active conflict-guarded preprocessing tokens (applied in canonical order inside training data only):

* **Assay transforms:** `asinh5`, `asinh150`, `log2_lod`, `clr`.
* **Variance filtering:** `zv` (zero-variance removal), `nzv` (near-zero-variance removal).
* **Imputation:** `medianImpute`, `bagImpute`, `knnImpute`.
* **Power transforms:** `YeoJohnson`, `BoxCox`.
* **Scaling & centering:** `center`, `scale`, `range`, `pareto`.
* **Collinearity filtering:** `corr` (pairwise high-correlation filter).

Legacy incompatible tokens (`expoTrans`, `pca`, `spatialSign`, `conditionalX`) appear disabled in the selector to prevent unstable feature-name remapping during interpretation and external inference. See [Side panel & preprocessing](../../discovery/side-panel.md) for detailed token notes and conflict rules.

### Leakage-prevention and resampling controls

* **`Donor / Batch Group ID`:** Optional single-column identifier automatically excluded from predictors. When assigned, PANDORA performs **donor-disjoint** train/test partitioning and group-blocked cross-validation (`groupKFold` via `pandoraGroupFolds()`) so repeated samples from the same subject never span both training and validation partitions. If Step 1 scans your file and detects a repeated donor/subject ID column automatically, it renders an amber repeated-ID leakage warning banner with a one-click **`Assign as Subject / Donor ID`** button.
* **`CV Imbalance Sampling`** *(Classification only; disabled in Regression and Survival)*: Controls class rebalancing applied **strictly inside each CV training fold** so validation folds and the holdout split keep real-world prevalence:
  * `None (Default)` (`none`)
  * `Down-sample majority` (`down`)
  * `Up-sample minority` (`up`)
  * `SMOTE (Pure-R KNN)` (`smote`)
* **`Parallel Permuted-Label Null Control`** *(Classification only; disabled in Regression, Survival, and whenever Backward Feature Selection / RFE is enabled)*: Queues a matched shuffled-label twin split (`data_source = 3`) alongside the real dataset using the identical train/test partition and donor group blocks. In Stage 3, the twin powers the `DELTA VS. NULL` leaderboard column and lets you audit end-to-end modeling bias under a true null hypothesis.

### Train-Only Batch & Covariate Adjustment (collapsible)

Expand **`Train-Only Batch & Covariate Adjustment`** when technical plate, batch, or site effects were identified (for example, in Stage 1's [Batch & variance audit (PVCA & ComBat)](../../discovery/pca-analysis/batch-variance-audit.md)):

* **`Batch / Plate / Site Column`:** Optional single column (excluded from predictors) encoding technical batch membership.
* **`Adjustment Method`:**
  * `None` (`none`)
  * `Empirical-Bayes ComBat (train-only)` (`eb_combat`)
  * `Batch Mean-Centering (location-only)` (`location_only`)
  * `OLS Covariate Residualization` (`ols_residualize`)
  * `ComBat + OLS Residualization` (`combat_plus_ols`)
* **`Nuisance Covariates to Residualize`:** Multi-select (up to **8** covariates), displayed when `ols_residualize` or `combat_plus_ols` is selected.

All adjustment parameters are fitted **strictly inside the training data / CV training folds without ever accessing outcome labels**, guaranteeing zero holdout or target leakage. Frozen parameters are then applied to the holdout partition and during [External cohort validation](../exploration/external-cohort-validation.md); samples from unseen batches (or rows with missing batch labels) pass through unshifted and are flagged transparently.

{% hint style="warning" %}
If you assign the **same column** to both **`Batch / Plate / Site Column`** and **`Donor / Batch Group ID`**, SIMON displays an amber inline alert: because donor-disjoint splitting puts held-out donors strictly into the test set, every holdout batch becomes unseen at test time and passes through unshifted. Keep **Donor / Batch Group ID** for biological subjects and **Batch / Plate / Site Column** for technical batches shared across training and testing whenever possible.
{% endhint %}

### Cross-Validation Strategy (collapsible)

Expand **`Cross-Validation Strategy`** to tune internal resampling during hyperparameter selection:

* **`Method`:** `Repeated k-Fold` (`repeatedcv`) or `k-Fold` (`cv`).
* **`Folds (k)`:** Integer from **`3` to `10`**.
* **`Repeats`:** Integer from **`1` to `5`** (disabled when `Method` is set to `cv`).

When the smallest class or unique donor count is smaller than the configured `k`, PANDORA shows a clamp hint and automatically bounds effective folds during training to avoid empty validation folds.

## Step 2 — Algorithm selection

The second card hosts the **Regime Advisor** banner and a drag-and-drop dual-list package picker. On the standard live PANDORA catalog, **`163 / 243`** algorithms are enabled globally and automatically filtered to match your chosen **Outcome Mode** and class cardinality (including the 4 built-in Cox engines in Survival mode; administrators can toggle catalog availability in the [Administration Center](../../../administration/README.md)).

<figure><img src="../../../.gitbook/assets/predictive-package-selection-risks.png" alt="Step 2 Algorithm Selection dual-list transfer interface displaying task filter toggles, curated preset chips, search box, per-algorithm risk badges, per-model timeout input, and Mulset and RFE switches"><figcaption><p>Step 2 — Algorithm Selection showing live per-algorithm risk badges, curated preset chips, dual-list selection, per-model time limit, and Mulset / RFE switches.</p></figcaption></figure>

### Regime Advisor and curated presets

Above the dual list, the **Regime Advisor** banner combines instant local rules with the backend recommendation service (`POST /backend/system/pandora/regime-advice`). It displays the detected data regime, donor-aware training size (`N_train`), predictor count (`P`), ratio `P / N`, and one-click action buttons (**`Apply Recommended Suite`**, conditional **`Enable <method> sampling`**, and conditional **`Add medianImpute`**), plus **6 curated preset chips** (`High-Dimensional Omics (P >> N)`, `Small-N Regularized Screening`, `Clinical Tabular`, `Non-Linear Interaction Suite`, `Imbalanced Cohort Suite`, and `Fast Sanity Run`). See [Regime Advisor & curated presets](regime-advisor-and-presets.md) for full algorithm tables, warning codes, and cohort-design guidance.

### Available vs. Selected package lists

* **Toolbar task filters:** Quick toggle chips for `Classification`, `Regression`, `Survival`, and `Hide unavailable`.
* **Left panel (Available):** Displays the enabled/total counter, a `Select all` toggle, debounced free-text search, a multi-select **`Filter by model features`** tag picker (e.g., `Regularization`, `Tree-Based Model`, `Two Class Only`), `Reset filters`, and `Add all N filtered`. Expand any row to inspect its method type labels, optional `Survival` tag, citation tooltip, and feature tags. Amber or red **per-algorithm risk badges** (`SMALL_N_COLLAPSE`, `P_GE_N_UNREGULARIZED`, `DATA_HUNGRY`, `EST_SLOW`) warn before you queue unstable or overly slow learners. Click **`+`** or drag a row across to select it.
* **Right panel (Selected):** Shows the selected model count, `Clear selected`, reorderable selected entries with remove buttons, and three run-level execution controls:
  * **Per-model time limit:** Maximum runtime allowed per individual learner in minutes (**`1–1000` min**, default `5` min). Models exceeding this cap abort cleanly with telemetry error code `TIMEOUT` without stalling the rest of the queue.
  * **Multi-set intersection (`Intersection Extraction` / Mulset):** Partitions sparse multi-panel cohorts into complete-case overlapping subsets without imputation. See [mulset - multiset intersection](mulset-multiset-intersection.md).
  * **Feature selection (`Backward Feature Selection` / RFE):** Runs recursive feature elimination with donor-grouped CV folds prior to final fitting. Enabling RFE disables `Parallel Permuted-Label Null Control` (and vice versa). See [RFE - feature selection](rfe-feature-selection.md).

## Step 3 — Pre-flight validation & launch

Before queuing models on the background R workers, Step 3 verifies geometry, column types, missingness, and resample feasibility:

1. Review the optional **regime advisory strip** if any selected algorithms carry risk warnings.
2. Click **`Validate data`**. While the backend checks your dataset and constructs candidate resample partitions (including any Mulset intersections), an elapsed timer and a **`Cancel`** button let you abort long scans.
3. If required fields (such as `Response`, `Predictors`, or `Follow-up Time Column` in Survival mode) are missing, a **missing-inputs dialog** highlights what must be completed first.

<figure><img src="../../../.gitbook/assets/predictive-validation-confirm-dialog.png" alt="Step 3 validation confirmation dialog showing overall dataset Sparsity percentage, per-outcome tab with selectable resample rows, feature and sample counts, CSV download button, and Cancel and Process actions"><figcaption><p>Confirmation dialog returned by Validate data, showing overall Sparsity %, per-outcome candidate resamples, dimensions, and the Process button to enqueue training.</p></figcaption></figure>

### Confirmation dialog

When validation passes, review the summary dialog before submitting:

* Overall **`Sparsity %`** metric across the selected modeling matrix.
* Per-outcome tabs listing each candidate resample with columns for `totalFeatures`, `totalSamples`, and `totalDatapoints`, an individual resample `.csv` download link, checkboxes to select which resamples to train, and a warning popover on any invalid resample.
* Click **`Process`** to enqueue the selected resamples (or **`Cancel`** to adjust configuration).

### Dataset validation issue recovery modal

If validation detects problematic predictor columns (for example, missing values without an active imputation step, non-numeric entries, or constant/invalid columns), PANDORA opens the **`Dataset validation issue`** recovery modal listing every affected column as a chip and offering two instant single-click fixes:

* **`Exclude these columns & Re-validate`** — appends all listed columns to **Exclude predictors** and immediately reruns validation.
* **`Add medianImpute & Re-validate`** — adds `medianImpute` to your **Preprocessing** pipeline and immediately reruns validation.

You can also click **Close** to inspect or repair the source file with the [Data Intake & Format Doctor](../../../general/workspace/data-intake-doctor.md).

{% hint style="tip" %}
**Renaming and monitoring your queue:** Step 3 does not include a custom queue-name field; each newly submitted queue inherits its source CSV filename. After submission, open the [Dashboard](../../../general/dashboard.md) to **rename the queue inline** inside the Queue Table and click its expand chevron to inspect the live **Queue Telemetry Drawer** (per-model progress, trimmed-median ETA, study-design summary chips, and 12 normalized error codes with remediation hints).
{% endhint %}
