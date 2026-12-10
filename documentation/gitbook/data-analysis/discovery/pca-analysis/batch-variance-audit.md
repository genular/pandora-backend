---
icon: sliders
description: Quantify technical batch versus biological variance with PVCA-lite, marginal PERMANOVA, confounding checks, exploratory previews, and train-only SIMON handoff.
---

# Batch & Variance Audit (PVCA)

The **Batch & Variance (PVCA)** sub-tab inside **PCA analysis** (also reachable via the **`Batch & PVCA`** shortcut button in the workbench header bar) embeds PANDORA's **Batch & Metadata Variance Audit** panel. Before training predictive models or interpreting unsupervised clusters, use this diagnostic workspace to measure how much variance comes from technical factors (such as assay plate, sequencing run, site, or operator) compared with biological variables of interest, test for severe batch × outcome confounding, and preview how four candidate harmonization methods behave.

Active preprocessing steps selected in the **PCA analysis** [side panel](../side-panel.md) are passed into the audit automatically and summarized in the top-right **`Pre-process:`** badge. Selected metadata, batch, and outcome columns are strictly excluded from the numeric feature matrix. Inside an isolated exploratory copy, PANDORA drops constant/zero-variance features, median-imputes any residual missing numeric cells, and — if more than 2,000 numeric features are present — caps the matrix to the top 2,000 most variable features.

{% hint style="warning" %}
**Exploratory diagnosis only — do not batch-correct across the full dataset before modeling.** The Before vs. After preview fits adjustment parameters across the *entire* displayed discovery table solely to diagnose technical variance structure. Exporting or feeding a full-dataset batch-corrected table into cross-validation leaks holdout distribution statistics and produces optimistically biased accuracy estimates. Always click **`Configure Train-Only Adjustment in SIMON →`** so PANDORA refits batch adjustment strictly inside each training fold with zero holdout leakage.
{% endhint %}

## Audit Controls

Configure the top control card and click **`Run Variance Audit`**:

| Control | Requirement / Range | Default | Behavior |
| :--- | :--- | :--- | :--- |
| **`Metadata Factors (1–8)`** | Required; 1 to 8 columns | Empty | Candidate categorical (≤ 50 unique levels, ≥ 2 levels) or numeric metadata columns entered jointly into PVCA-lite, marginal PERMANOVA, and the pairwise confounding matrix. Constant columns are omitted. |
| **`Primary Batch Column (optional)`** | Optional; ≤ 50 unique levels | Empty | Designates the technical batch variable. Automatically added to **`Metadata Factors`** (up to the 8-factor limit). Selecting a batch column unlocks the Before vs. After adjustment preview, the side-by-side PCA comparison, and the **`Configure Train-Only Adjustment in SIMON →`** button. |
| **`Primary Outcome Column (optional)`** | Optional; cannot equal Batch | Empty | Designates the biological target or phenotype. Automatically added to **`Metadata Factors`**, pins the **`Batch × Outcome`** row to the top of the confounding matrix, checks specifically for batch × outcome collinearity, and enables the **`Outcome`** coloring toggle on the Before/After PCA scatter plots. |
| **`Preview Method`** | 4 exploratory methods | `Empirical-Bayes ComBat` | Selects the adjustment routine reused from PANDORA's pure base-R batch harmonization engine (`batchAdjust.R`). All non-batch, non-outcome factors selected in **`Metadata Factors`** are passed as auxiliary covariates. |
| **`PERMANOVA Perms`** | `99` \| `199` \| `499` | `199` | Number of permutations used by baseline marginal `vegan::adonis2` (higher counts yield finer minimum p-values at slightly higher runtime). |

### Exploratory Preview Adjustment Methods

| UI Label | Internal Code | Description & When to Consider |
| :--- | :--- | :--- |
| **`Empirical-Bayes ComBat`** *(default)* | `eb_combat` | Parametric location-and-scale Empirical-Bayes batch adjustment (Johnson, Li & Rabinovic, 2007). Shrinks per-feature batch mean and variance shifts toward pooled priors; strong default when batches differ in both baseline offset and spread. |
| **`Batch Mean-Centering`** | `location_only` | Additive location-only ComBat (centers each batch's mean shift without rescaling variance). Preferable when individual batches have very few samples and variance estimates are noisy. |
| **`OLS Residualization`** | `ols_residualize` | Ridge-stabilized ordinary least squares regression that removes linear additive effects of the batch column and any auxiliary covariates without variance shrinkage. Useful for continuous covariate adjustment or simple linear drift. |
| **`ComBat + OLS`** | `combat_plus_ols` | Two-stage harmonization applying Empirical-Bayes ComBat for batch location/scale shifts followed by ridge-stabilized OLS residualization for remaining auxiliary covariates. |

## Severe Confounding Alerts & KPI Cards

Once the audit completes, PANDORA renders:

1. **Exploratory disclaimer banner:** Confirms the preview fit runs on the displayed discovery table, whereas SIMON AutoML refits parameters strictly inside every training fold.
2. **Conditional confounding alert banner:**
   - **Error (red) banner — `Severe Batch × Outcome Confounding Detected — Batch Adjustment May Remove True Biological Signal`:** Triggered when the primary batch and primary outcome have pairwise association strength `≥ 0.70`, or when any batch contains observations from only a single outcome class (*pure batch*). In this regime, statistical batch removal cannot cleanly separate technical shifts from true biology.
   - **Warning (amber) banner — `Severe Pairwise Confounding Detected Among Selected Metadata Factors`:** Triggered when any other pair of selected metadata columns meets `≥ 0.70` or pure-cell criteria, alerting you to interpret marginal variance splits cautiously.
3. **Four summary KPI cards:**
   - **`Batch Variance (Before → After)`:** Weighted PVCA-lite percentage attributed to the primary batch column, with the percentage-point (`pp`) shift underneath.
   - **`Outcome Variance (Before → After)`:** Weighted PVCA-lite percentage attributed to the primary outcome column (and `pp` shift). A healthy, unconfounded harmonization sharply reduces batch variance while preserving or amplifying the relative share of outcome variance.
   - **`Residual Unexplained`:** Variance not explained by the selected metadata factors, along with the count of variable numeric features evaluated (e.g., `7 variable features`, or `2000 / N variable features` when capped).
   - **`Confounding Risk`:** Summarizes the highest risk tier across evaluated pairs — `Low`, `Mild`, `Moderate`, `Severe` (highlighted amber or red), or `Single Factor` when fewer than two factors are selected.

## PVCA-lite Variance Partitioning

PVCA-lite computes a standardized PCA (up to 25 components) on the numeric feature matrix and retains the smallest number of PCs reaching **80% cumulative variance** (clamped between 2 and 10 PCs). On each retained PC, PANDORA fits a linear model containing all active metadata factors using safe synthetic internal aliases (never parsing raw user headers into R formulas) and weights each factor's sum-of-squares share by that PC's proportion of explained variance.

- **Default estimator — Type II SS:** Computed with `car::Anova(..., type = 2)` so each factor's share reflects its marginal variance adjusted for every other factor, independent of column selection order.
- **Automatic fallback — Type I sequential fallback:** If factors are aliased/nested (for example perfectly collinear metadata columns), strongly rank-deficient, or leave zero residual degrees of freedom (saturated design), PANDORA automatically falls back to order-dependent sequential Type I sum of squares (`stats::anova()`). The chart subtitle switches from `Type II SS` to `Type I sequential fallback`, and the specific aliased pairs are listed inside **Audit Notes & Warnings** at the bottom of the panel.

Use the **`SVG`** and **`+ Pin`** buttons in the card toolbar to export the stacked bar chart or pin it directly to the [Publication Figure Pack](../../../general/figure-pack.md). Hover over any bar segment to inspect exact percentages rounded to two decimal places.

<figure><img src="../../../.gitbook/assets/discovery-pca-batch-pvca.png" alt="Batch and Metadata Variance Audit panel on vaccine_longitudinal_plates.csv showing KPI cards and PVCA-lite stacked bars where plate variance drops from 78.1% to 0.3% and responder variance rises from 4.4% to 58.0% after Empirical-Bayes ComBat"><figcaption><p><strong>Batch &amp; Metadata Variance Audit</strong> on a multi-plate longitudinal vaccine dataset (<code>n = 90</code> complete rows, 7 variable features, 2 retained PCs capturing 93.8% cumulative variance, <code>Type II SS</code>). Because <code>plate</code> is balanced with respect to <code>responder</code> (<code>Confounding Risk: Low</code>), previewing <strong>Empirical-Bayes ComBat</strong> reduces plate variance from <strong>78.1% → 0.3% (−77.8 pp)</strong> while uncovering the biological responder variance from <strong>4.4% → 58.0% (+53.6 pp)</strong>.</p></figcaption></figure>

## Before vs. After PCA PC1–PC2 Preview

When a **Primary Batch Column** is selected, the side-by-side **PCA PC1 – PC2 Preview** compares sample clustering before adjustment against the selected exploratory preview method. For large datasets (> 2,500 rows), PANDORA displays a deterministic stratified subsample of up to 2,500 points (stratified by batch, seed `1337`).

- Toggle **`Batch` | `Outcome`** in the card header (shown whenever a primary outcome column is supplied) to confirm both that technical batches overlap tightly *and* that biological outcome classes remain separated after adjustment.
- Export the paired preview with **`SVG`** or add it to the figure pack with **`+ Pin`**.

<figure><img src="../../../.gitbook/assets/discovery-pca-batch-before-after.png" alt="Side-by-side PCA PC1-PC2 preview before and after Empirical-Bayes ComBat colored by plate, followed by the Marginal PERMANOVA vegan::adonis2 table"><figcaption><p><strong>Before vs. After PCA PC1–PC2 preview</strong> (top) and <strong>Marginal PERMANOVA</strong> (bottom). Before adjustment, <code>PlateA</code> and <code>PlateB</code> split completely along PC1 (79.5%). After the <strong>Empirical-Bayes ComBat</strong> preview, samples from both plates intermingle evenly across two underlying biological groups along PC1 (54.9%) and PC2 (16.1%).</p></figcaption></figure>

## Marginal PERMANOVA (`vegan::adonis2`)

Below the PCA preview, PANDORA tests the joint multivariate association between the active metadata factors and the **baseline (unadjusted)** scaled numeric feature matrix using Euclidean-distance marginal PERMANOVA (`vegan::adonis2(..., by = "margin")`, fixed seed `1337`). Datasets exceeding 800 complete rows are automatically reduced via stratified subsampling to 800 rows for interactive responsiveness (noted in the card subtitle and warnings box).

| Column | Meaning |
| :--- | :--- |
| **`Factor`** | Metadata factor tested marginally (adjusting for all other listed factors), plus the unexplained **`Residual`** row. |
| **`Df`** | Degrees of freedom consumed by the factor (`levels − 1` for categorical columns; `1` for numeric columns). |
| **`R² (%)`** | Percentage of total Euclidean distance sum of squares uniquely attributed to that factor. |
| **`Pseudo-F`** | Marginal F-ratio comparing factor variance to residual variance. |
| **`p-value`** | Permutation p-value based on the selected permutation count (`99`, `199`, or `499`). The smallest attainable p-value is `1 / (permutations + 1)` — e.g., `0.0050` at `199` permutations (highlighted in blue when `< 0.05`). |

In the vaccine plate example shown above (`199` permutations, `n = 90`), **`plate`** uniquely accounts for **69.80%** of Euclidean variance (`Df = 1`, `Pseudo-F = 304.454`, `p = 0.0050`), **`responder`** accounts for **6.29%** (`Df = 1`, `Pseudo-F = 27.434`, `p = 0.0050`), and **`sex`** is negligible at **0.23%** (`Df = 1`, `Pseudo-F = 0.988`, `p = 0.3750`).

{% hint style="info" %}
PERMANOVA is intentionally reported once on the **unadjusted** matrix to avoid presenting artificially deflated or inflated post-hoc p-values computed on whole-dataset-adjusted data. Use the PVCA-lite stacked bar chart and the `Before → After` KPI cards to compare variance shifts under each exploratory preview method.
{% endhint %}

## Pairwise Confounding Matrix

The **Pairwise Confounding Matrix** evaluates statistical dependence between every unique pair among the valid metadata factors, primary batch column, and primary outcome column (requires at least 2 valid factors). The **`Batch × Outcome`** pair is tagged and pinned to the top, with remaining pairs ordered by severity and descending strength.

| Factor Pair Type | Association Metric | Hypothesis Test |
| :--- | :--- | :--- |
| Categorical × Categorical | **Cramér's V** (`0` to `1`) | Pearson χ² test without continuity correction; switches automatically to Monte Carlo simulated Fisher's exact test (`B = 1,000`, deterministic seed) whenever any expected cell count is `< 5`. |
| Categorical × Numeric | **Kruskal ε²** (`0` to `1`) | Non-parametric Kruskal–Wallis test (falls back to one-way **ANOVA η²** if ε² cannot be computed cleanly). |
| Numeric × Numeric | **Spearman ρ** (magnitude `0` to `1`) | Asymptotic Spearman rank correlation test (`abs(ρ)` governs severity tier). |

The matrix renders seven columns: **`Factor A`**, **`Factor B`**, **`Metric`**, **`Strength`**, **`p-value`**, **`Pure Batch / Zero Cells`**, and **`Severity`**.

- **`Pure Batch / Zero Cells`:** Flags **`Pure batch`** when at least one level contains observations from only a single category of the paired factor (making batch and label completely confounded inside that batch), and **`Zero cells`** when the contingency table contains at least one empty combination.
- **`Severity` thresholds:**
  - **`Severe`:** Strength `≥ 0.70`, *or* **`Pure batch`** is present.
  - **`Moderate`:** `0.40 ≤` strength `< 0.70`.
  - **`Mild`:** `0.20 ≤` strength `< 0.40`.
  - **`Low`:** Strength `< 0.20`.

## Audit Notes & Warnings

When applicable, an **Audit Notes & Warnings** card appears at the bottom of the report summarizing dropped factors (missing, constant, > 50 unique levels, or collapsed on complete cases), dropped zero-variance features, count of median-imputed cells in the exploratory copy, top-2,000 variance feature capping, PERMANOVA stratification subsampling, any Type II → Type I sequential SS fallback with aliased pair names, and preview fallback notices from `batchAdjust.R`.

## Handoff to Train-Only Adjustment in SIMON

Once you confirm a meaningful, unconfounded batch effect and select a suitable method, click **`Configure Train-Only Adjustment in SIMON →`** at the top of the panel. PANDORA passes your active dataset ID, **`Primary Batch Column`**, **`Preview Method`**, and (when selected) **`Primary Outcome Column`** straight into [Start analysis (SIMON AutoML)](../../predictive/simon/README.md). Inside SIMON setup you can verify those pre-filled controls, attach any additional adjustment covariates or donor-disjoint grouping columns, review [Regime Advisor & presets](../../predictive/simon/regime-advisor-and-presets.md), and launch leak-free cross-validation where batch parameters are fit strictly on training folds.

{% hint style="tip" %}
You can also trigger the same backend audit programmatically or conversationally through the [AI Assistant](../../../general/ai-assistant-and-console.md) (`compute_dataset_stats` with mode `batch_variance`).
{% endhint %}

## Related Pages

- [PCA analysis overview](../pca-analysis.md) & [Individuals](individuals.md) — Inspect full PC axes, grouped factor maps, and lasso-selected subgroups.
- [Start analysis (SIMON AutoML)](../../predictive/simon/README.md) — Configure strictly train-only batch harmonization inside supervised cross-validation.
- [Regime Advisor & presets](../../predictive/simon/regime-advisor-and-presets.md) — Cohort size, balance, and batch-confounding guidance before running AutoML.
- [Publication Figure Pack](../../../general/figure-pack.md) — Export pinned PVCA-lite and Before/After PCA SVGs with auto-generated methods prose.
