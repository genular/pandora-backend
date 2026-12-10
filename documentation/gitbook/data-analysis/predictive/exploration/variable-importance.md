---
description: Rank model-specific and cross-model consensus biomarkers, derive 1-SE sparse Pareto panels (k*), and run Blood Transcriptional Module enrichment.
icon: chart-gantt
---

# Variable importance & BTM modules

The **Variable Importance** sub-tab quantifies how strongly each predictor drives predictions for individual trained models **and** aggregates rankings across your entire selected ensemble to isolate stable, reproducible consensus biomarkers, a parsimonious **1-SE sparse panel (`k*`)**, and enriched immunological gene modules.

* **Higher normalized score:** Greater relative contribution to model predictions.
* **Cross-model concordance:** A biomarker ranked highly across distinct algorithm families (for instance, penalized regression, shrinkage discriminant analysis, and random forest) is far more likely to generalize than an analyte favored by only a single learner.

## KPI summary cards

Four top-level cards update automatically whenever you change the selected dataset split, models, or consensus parameters:

1. **`#1 Consensus Biomarker`** *(displays `#1 Ranked Biomarker` when viewing a single model)* — highest-consensus feature across non-flat selected models with its summary rank/score.
2. **`Cross-Model Concordance`** — quantitative agreement of feature rankings across the selected models.
3. **`Optimal 1-SE Sparse Panel` (`k*`)** — smallest compact biomarker subset size achieving cross-validated performance within one standard error of the peak Pareto curve.
4. **`Univariate BH-FDR Screen`** — count of features passing Benjamini-Hochberg false-discovery-rate screening, annotated with the number of enriched **BTM (Blood Transcriptional Module)** / Hallmark gene modules when HGNC gene symbols are detected.

## Left feature table and toolbar controls

The left pane provides a paginated, sortable table listing **Model**, **Outcome**, **Feature**, **Rank**, and **Score**:

* **Class filter & sort order:** Restrict rows to a specific modeled outcome class (multiclass/multi-outcome queues), pick the sort column (rank, name, or importance score), and toggle **`DESC` / `ASC`**.
* **Multi-select & xAI handoffs:** Check individual rows to accumulate feature selection chips, then click **`Plot PDP / ICE →`** (or **`Explain top 3 in PDP`**) to open those exact biomarkers inside [Model interpretation (xAI)](model-interpretation-xai.md) (`Feature Effects`). Every row also exposes a direct **`PDP`** icon for instant single-feature inspection.
* **Table export:** Download the ranked importance table (all features shown in the active selection) for supplemental manuscript tables.
* **Excluded flat-model notice:** Whenever one or more selected learners collapsed to constant predictions (zero variance across scores), PANDORA excludes them automatically from consensus aggregation and prints the excluded flat-model count so degenerate zeros do not dilute concordance.

Along the top of the right-hand visualization pane:

* **`Top features`:** Quick radio selector displaying the top **`10`**, **`20`**, **`25`**, or **`All`** predictors.
* **`Group by`:** Switch bar grouping between **`Model`** and **`Class`**.
* **`Parameters` popover** *(active on the four consensus-powered views: `Model Heatmap`, `Consensus Table`, `Pareto Panel`, and `BTM Modules`)*:
  * **Top-K Panel Limit (`5–50`):** Maximum panel size scanned along the Pareto curve.
  * **Pareto CV Folds (`3–10`):** Number of cross-validation folds used to score nested top-`k` panels.
  * **Pareto Engine (`Auto`, `ranger`, `rf`, `glmnet`):** Learner family evaluating nested consensus subsets.
  * **Min BTM Overlap (`2–15`):** Minimum number of matched HGNC genes required before testing a module.
  * Click **`Recompute Consensus`** to rerun with updated settings (bypassing cache).

## The 6 chart modes

Switch instantaneously between six views using the segmented pills above the stage.

{% tabs %}
{% tab title="Importance Bars" %}
Horizontal ranked bar chart of variable importance scores ordered from most influential to least influential, respecting the **`Top features`** (`10 / 20 / 25 / All`) and **`Group by`** (`Model / Class`) controls. Hover over any bar for the exact feature name, model, class, and normalized importance score. Supports zoom/export and pinning to the [Publication Figure Pack](../../../general/figure-pack.md).

<figure><img src="../../../.gitbook/assets/exploration-varimp-bars.png" alt="Variable Importance horizontal bar chart showing top-ranked biomarkers ordered in descending score across selected models alongside the four KPI cards and left feature table"><figcaption><p>Importance Bars view paired with the four consensus KPI cards and sortable left-hand feature table with direct PDP handoff icons.</p></figcaption></figure>
{% endtab %}

{% tab title="Model Heatmap" %}
Displays the **Cross-Model Biomarker Concordance Matrix (`0–100%`)**, plotting top consensus biomarkers on the rows against each non-flat selected model on the columns. Bright consistent bands across diverse model families spotlight robust signatures, whereas isolated hot cells reveal algorithm-specific reliance. **Click any cell** to jump directly to that biomarker's 1D PDP / ICE curve in [Model interpretation (xAI)](model-interpretation-xai.md) for the clicked model.

<figure><img src="../../../.gitbook/assets/exploration-varimp-heatmap.png" alt="Cross-Model Biomarker Concordance Matrix heatmap scaled from 0 to 100 percent comparing normalized feature importance ranks across multiple trained models"><figcaption><p>Model Heatmap (Cross-Model Biomarker Concordance Matrix 0–100%) highlighting shared top drivers across independent algorithm families.</p></figcaption></figure>
{% endtab %}

{% tab title="Cohort Dotplot" %}
Plots raw feature value distributions per outcome group from the base resample matrix (prior to model fitting), allowing you to inspect effect direction, variance, overlap, and outlier points for up to 25 selected features. Customize typography, palettes, and themes with the shared styling controls described in [Side panel & preprocessing](../../discovery/side-panel.md), and download static SVG/PNG output or `+ Pin` to the Figure Pack.
{% endtab %}

{% tab title="Consensus Table" %}
Structured cross-model leaderboard combining each biomarker's aggregated consensus rank, cross-model mean/dispersion importance, number of models ranking the feature, and univariate BH-FDR statistics. Sort by any column to export a clean reproducible biomarker panel table or click straight into 1D PDP/ICE inspection.
{% endtab %}

{% tab title="Pareto Panel" %}
Evaluates nested forward subsets (`k = 1, 2, …, Top-K`) ordered by consensus rank using cross-validated resampling inside the configured **Pareto Engine** (`Auto`, `ranger`, `rf`, or `glmnet`) and **Pareto CV Folds** (`3–10`). Marks both the peak CV subset and the **`Optimal 1-SE Sparse Panel` (`k*`)** — the smallest feature count lying within one standard error of peak performance — helping translate wide omics hits into cost-effective targeted panels (e.g., qPCR or multiplex ELISA).
{% endtab %}

{% tab title="BTM Modules" %}
Tests curated **Hallmark** and **Li et al. (2014) Blood Transcriptional Module (BTM)** gene sets directly against your consensus ranking using case-normalized human **HGNC gene symbol** matching.

* **Results table columns:** `ID`, `BTM Module`, `Overlap` (number of matched panel genes meeting **Min BTM Overlap**), **`ORA q`** (over-representation analysis BH-FDR adjusted q-value for top consensus hits), and **`Wilcox q`** (rank-based Wilcoxon enrichment BH-FDR adjusted q-value across the full ranked list, capturing coordinated moderate shifts without an arbitrary top-`k` cutoff).
* **Enrichment dotplot viewer:** Displays top enriched modules below the table with **`Zoom`**, **`PNG`**, **`SVG`**, and **`+ Pin`** actions for the [Publication Figure Pack](../../../general/figure-pack.md).

{% hint style="info" %}
BTM enrichment requires human **HGNC gene symbols** (for example, `IFI44L`, `MX1`, `ISG15`, `STAT1`). Non-gene analytes such as metabolites, untargeted m/z peaks, cytokines labeled with arbitrary assay codes, or clinical covariates display an explanatory status notice when overlap falls below **Min BTM Overlap**.
{% endhint %}

<figure><img src="../../../.gitbook/assets/exploration-varimp-btm-modules.png" alt="BTM Modules enrichment tab showing curated Hallmark and Blood Transcriptional Module table with Overlap, ORA q, and Wilcox q columns alongside the enrichment dotplot with Zoom, PNG, SVG, and Pin toolbar"><figcaption><p>BTM Modules view reporting dual ORA q and Wilcoxon rank q enrichment scores across matched HGNC symbols together with the exportable enrichment dotplot.</p></figcaption></figure>
{% endtab %}
{% endtabs %}

## Reference

* Li, S., Rouphael, N., Duraisingham, S., Romero-Steiner, S., Presnell, S., Davis, C., et al. (2014). Molecular signatures of antibody responses derived from a systems biology study of five human vaccines. *Nature Immunology*, 15(2), 195–204.
