---
description: Test whether trained model scores retain independent predictive value after adjusting for demographic, batch, and clinical covariates.
icon: shield-check
---

# Confounder independence audit

A high holdout AUROC, R², or C-index does not by itself prove that a molecular signature adds value beyond routine covariates — it can inadvertently track age, sex, clinical center, assay batch, or baseline disease severity. PANDORA's shared **Confounder Independence Auditor** (`ConfounderAuditPanel`) tests whether your model score remains statistically predictive after multivariable covariate adjustment, quantifies incremental value over nested baseline models, screens for proxy associations and variance inflation (VIF), and checks discrimination inside each covariate stratum.

It runs in two places using the identical statistical engine (`POST /plots/exploration/confounder-audit`):

* **Internal holdout cohort:** Click the **`Confounder Audit`** view pill in [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](roc-curve-analysis.md) (6th button in Classification; 3rd button in Continuous Regression and Survival).
* **Independent external cohort:** Open the **`Confounder Audit`** tab (5th tab) inside [External cohort validation](external-cohort-validation.md) (`Predict on CSV (N)`) whenever a ground-truth evaluation column is provided.

<figure><img src="../../../.gitbook/assets/exploration-confounder-toolbar.png" alt="Confounder Independence Auditor toolbar showing model selector, auto-preselected Covariates (1-8) dropdown with type and missingness metadata, collinearity audit switch, Per 1-SD vs Raw score toggle, alignment and EPV badges, verdict banner, and four KPI cards"><figcaption><p>Confounder Audit toolbar displaying covariate selection (1–8 variables), Per 1-SD vs. Raw score scaling, provenance and EPV status pills, verdict banner, and four headline KPI cards.</p></figcaption></figure>

## Toolbar controls

* **`Model` *(holdout)* / `Score Column` *(external)*:** Choose which trained learner (or exported ensemble/model score column in an external CSV) to audit.
* **`Positive Class` *(multiclass classification, > 2 classes)*:** Select the binary one-vs-rest focal outcome level for logistic adjustment.
* **`Covariates (1–8)`:** Filterable multi-select that scans auxiliary cohort metadata and auto-preselects eligible candidate confounders. Each option displays its inferred data type (`numeric` or `categorical`), `% NA` when missing entries exist, a **`predictor`** tag if the column entered model training, and an **`excluded`** tag with reason when ineligible (e.g., constant values, excessive missingness, or `high_cardinality_id`).
* **`Include model predictors (collinearity audit)` toggle:** Disabled by default so you adjust strictly against external/excluded covariates. Switch it on to include columns that were actually used inside the trained model and inspect adjusted Variance Inflation Factors (**Adj. VIF**).
* **`Per 1-SD` | `Raw` score scaling toggle:** Defaults to **`Per 1-SD`**, standardizing the model score to unit standard deviation so odds ratios (`OR`), regression slopes (`β`), and hazard ratios (`HR`) are directly comparable across models with different probability or risk-score spreads. Switch to **`Raw`** to report effects per 1.0 raw unit.
* **`Run Audit` & refresh icon:** Execute the audit (or click the circular refresh button to recompute bypassing cached results).
* **`CSV`:** Downloads the structured confounder audit results table as CSV.
* **`Interactive | Publication` toggle:** Switch between interactive ECharts panels (with per-panel `SVG` and `+ Pin` export) and the server-rendered multi-panel R publication figure (`Download SVG`).

## Statistical estimators and built-in guardrails

PANDORA selects the regression engine matching your queue's outcome mode and applies conservative statistical fallbacks automatically:

| Outcome Mode | Primary Adjusted Estimator | Effect Measure | Nested Incremental Value Test | Mode-Specific Diagnostic / Fallback |
| :--- | :--- | :--- | :--- | :--- |
| **Classification** | Multivariable binary logistic regression (`glm`, binomial logit) | Odds Ratio (`OR`, 95% CI) | **`ΔAUC`** across nested models; **Likelihood-Ratio Test (`lrPValue`)** is primary, paired DeLong **`deltaPValue`** is companion | Automatically falls back to weakly informative penalized **`arm::bayesglm`** and shows the amber **`BayesGLM separation fallback`** pill when quasi-complete or complete separation occurs |
| **Continuous Regression** | Multivariable ordinary least squares linear regression (`lm`) | Slope (`β`, 95% CI) | **`ΔR²`** across nested models | Heteroscedasticity-consistent **`HC3` robust standard errors** (`sandwich::vcovHC(..., type = "HC3")`) |
| **Survival (Cox)** | Multivariable Cox proportional-hazards regression (`survival::coxph`) | Hazard Ratio (`HR`, 95% CI) | **`ΔC-index`** + Likelihood-Ratio Test (`lrPValue`) | Tests proportional hazards via **`survival::cox.zph`**, displaying global PH pill (highlighted in amber when `p < 0.05`) |

### Row-alignment provenance and status badges

Every audit header reports sample size `n = total (complete)` plus color-coded provenance and sample-adequacy pills:

* **Row-alignment badges (4 modes):**
  1. **`Exact row index`** *(emerald)* — holdout covariates joined using exact persisted row indices from the split artifact.
  2. **`Verified split replay`** *(blue)* — holdout rows reconstructed and verified by replaying the exact stored split seed/grouping metadata against the source file.
  3. **`Partition auxiliary only`** *(amber)* — only auxiliary columns persisted directly inside the test partition artifact were joined (accompanied by an explanatory alignment notice).
  4. **`External cohort`** *(indigo)* — covariates read directly row-for-row from the scored external CSV inside [External cohort validation](external-cohort-validation.md).
* **`EPV` (Events-Per-Parameter) badge:** Displayed as amber whenever **`EPV < 10`**, signaling sparse events relative to the number of fitted parameters (wider CIs and higher separation risk; trim the covariate list or reduce categorical levels).
* **`BayesGLM separation fallback` pill:** Shown in amber when standard maximum-likelihood logistic regression hits complete or quasi-complete separation and switches to `arm::bayesglm`.
* **Permuted Null Twin warning banner:** Alerts you immediately if the selected split is a shuffled-label twin (`data_source = 3`), whose associations reflect null behavior.
* **Flat-score & HTTP 422 guardrails:**
  * Constant / near-constant model scores return a dedicated **`Flat / Constant Model Score Detected`** diagnostic state (`verdict = "flat_score"`) rather than misleading infinite or `NaN` estimates.
  * Malformed requests — including categorical covariates exceeding the adaptive maximum cardinality ceiling `min(20, max(3, floor(0.5 × n_total)))`, fewer than 2 holdout rows, single-class outcomes, missing alignment rows, or missing required external `scoreColumn` / `truthColumn` / `timeColumn` — are rejected cleanly with descriptive **HTTP 422** validation errors.
  * Informational alerts summarize small complete-case sample size, listwise row drops caused by covariate `NA` values, separation fallback transitions, and aliased/dropped collinear terms.

## Verdict banner and 4 KPI cards

Directly beneath the toolbar, a verdict banner summarizes overall independence (`Independent Predictor`, `Marginal Independence`, `Attenuated by Covariates`, or `Not Statistically Significant`) alongside a plain-language headline, followed by **4 KPI cards**:

1. **`Unadjusted Effect`** — crude score-only `OR`, `β`, or `HR` (95% CI and `p`-value) prior to covariate adjustment.
2. **`Adjusted Effect & p`** — multivariable model-score estimate, 95% CI, and `p`-value holding all selected covariates constant.
3. **`Incremental Gain`** — nested gain achieved when adding the model score on top of clinical/demographic covariates (`ΔAUC` with `lrPValue` / `deltaPValue`, `ΔR²`, or `ΔC-index`).
4. **`Max Proxy Assoc / Max VIF`** — strongest pairwise association between the model score and any audited covariate together with the highest generalized adjusted Variance Inflation Factor (**Adj. VIF**).

## Flagship visualizations

Both interactive ECharts panels sit side by side and provide individual **`SVG`** download and **`+ Pin`** buttons for the [Publication Figure Pack](../../../general/figure-pack.md).

<figure><img src="../../../.gitbook/assets/exploration-confounder-forest-nested.png" alt="Side-by-side Multivariable Effect Forest Plot on a log odds ratio scale with arrows marking clipped 95 percent CI bounds and Nested Incremental Value comparison across Model Score Only, Covariates Only, and Covariates plus Score"><figcaption><p>Interactive Confounder Audit figures: Multivariable Effect Forest Plot (left, with clipping arrows when ratio CIs exceed [0.02, 50]) and Nested Incremental Value bar comparison (right).</p></figcaption></figure>

### Multivariable Effect Forest Plot

Plots the adjusted point estimate and 95% confidence interval for the model score alongside every non-aliased covariate term (aliased collinear terms dropped during fitting are listed in the footnote beneath the chart). For **Classification (`OR`)** and **Survival (`HR`)**, the horizontal axis uses a **logarithmic scale** anchored at `1.0`, and directional **arrows indicate 95% CI bounds clipped to `[0.02, 50]`** so a single wide nuisance level never squashes the rest of the forest plot. For **Continuous Regression (`β`)**, the axis uses a linear scale anchored at `0`.

### Nested Incremental Value

Compares three nested specifications fitted on the **exact same complete-case rows**:

1. **`Model Score Only`** — univariable trained signature alone.
2. **`Covariates Only`** — baseline multivariable model containing only the selected confounders.
3. **`Covariates + Score`** — combined model adding your trained score on top of the confounders.

{% hint style="info" %}
For **binary Classification**, the header pill and footnote highlight **`lrPValue`** (the nested **Likelihood-Ratio Test**) as the **primary statistical test** of incremental predictive value, while the paired **DeLong `deltaPValue`** comparing nested AUROCs is reported as a companion metric (because DeLong's test on nested predicted probabilities is known to be overly conservative). Continuous Regression reports **`ΔR²`**, and Survival reports **`ΔC-index`** with nested LRT `lrPValue` plus the global `cox.zph` pill.
{% endhint %}

## Detailed result tables

Three tabbed tables appear beneath the charts and are also captured by the toolbar **`CSV`** download:

1. **`Adjusted Regression`:** Full multivariable regression table with columns `Term` (tagged **`Score`** for the model score and **`Aliased`** if dropped), `Covariate`, `Measure` (`OR` / `beta` / `HR`), `Estimate (95% CI)`, `SE`, `p-value`, `BH q-value`, color-coded **`Adj. VIF`** (generalized adjusted variance inflation factor), and `Estimator`.
2. **`Proxy Checks`:** Bivariate tests checking whether the raw model score correlates strongly with each individual covariate (`Covariate`, `Type`, `Test`, `Strength`, `Rank-Biserial`, `n`, `p-value`, `BH q-value`, and **`Potential Proxy`** vs. **`Low Assoc.`** flag).
3. **`Stratified Subgroups`:** Evaluates model discrimination and calibration inside each level of categorical covariates (and median-split strata of numeric covariates), listing `Covariate`, `Stratum`, `n`, `Events`, `Primary Metric (95% CI)`, `Secondary Metric`, `Pred. vs. Observed`, and an **`Adequate`** vs. **`Underpowered`** status tag so you can verify consistent performance across sexes, age brackets, or sites.
