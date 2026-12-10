---
icon: lasso
description: Interactive PCA, t-SNE, and UMAP scatter plots with Box/Polygon Lasso cohort selection, differential Bio-Inspector statistics, CSV export, and 1-Click Express AutoML Screening.
---

# Interactive scatter, lasso & Express AutoML

In PANDORA v2.1.0, embedding views across [PCA & MCA analysis](pca-analysis/individuals.md), [t-SNE analysis](t-sne-analysis/t-sne-plot-s.md), and [UMAP analysis](umap.md) open in **Interactive** mode by default via the shared `InteractiveScatter` workbench. Instead of treating dimensionality reduction as a static image, you can zoom into neighborhoods, circle subpopulations directly on the plot, test what distinguishes them statistically, save the labeled cohort back to [Workspace](../../general/workspace.md), or launch a leakage-guarded machine learning screen in a single click.

{% hint style="info" %}
`Express AutoML Screening` is available **exclusively** from the lasso cohort bar inside Stage 1 `InteractiveScatter` (PCA/MCA individuals, t-SNE, and UMAP). To configure full custom training runs — including Continuous Regression, Survival (Cox), donor-grouped cross-validation, train-only batch adjustment, or a parallel permuted-label null twin — use [Start analysis (SIMON AutoML)](../predictive/simon/README.md).
{% endhint %}

## Shared scatter toolbar

Every interactive embedding provides the same top control strip:

| Control | Function |
| --- | --- |
| **Color by** | Recolor samples dynamically by cluster assignment, grouping variable, or any loaded metadata column without re-running the R embedding. |
| **Loadings overlay** *(PCA/MCA only)* | Toggles top feature loading vectors on top of the sample scatter to inspect biplot drivers directly in interactive space. |
| **Pan / Hover** | Default exploration mode supporting scroll zoom, click-drag pan, and sample metadata tooltips. |
| **Box Lasso** | Draw a rectangular brush to select samples. |
| **Polygon Lasso** | Sketch a freehand closed region around irregularly shaped immune or transcriptional subsets. |
| **Reset Zoom** | Restores the full coordinate viewport. |
| **Export PNG / SVG** | Downloads the currently styled scatter as a raster PNG or editable vector SVG. |
| **+ Pin** | Sends the vector SVG (and, when a lasso bio-inspection has completed, the auxiliary `cohort_bio_shifts.csv` table) into the [Publication Figure Pack](../../general/figure-pack.md). |

Use the workbench switcher above the plot (`Interactive | Publication | Split`) whenever you want the classic static ggplot2 render or a side-by-side comparison styled via the slide-over [R Style drawer](side-panel.md).

## Single-cohort and dual-cohort lasso selection

When you draw a box or polygon selection, the cohort action strip unlocks directly beneath the embedding:

- **Cohort A vs. Rest (`vs_rest`):** The default mode after drawing a single lasso (`Cohort A`). All unselected points form the background comparator (`Rest`).
- **Dual-lasso Cohort A vs. B (`dual`):** Switch the active brush target to **Cohort B** to circle a second distinct subpopulation directly on the plot. PANDORA reports the sample count for each cohort plus how many points fall outside both regions (`outside A/B`). Dual-cohort Express AutoML requires at least **2 samples** in Cohort B.
- **Editable cohort labels:** Click either pill label (default `Selected` / `Cohort_B`) to rename populations (for example, `Cluster 1` vs. `Rest`).
- **AI context sync:** Active lasso cohort summaries and differential shift results are automatically published into the [AI Assistant](../../general/ai-assistant-and-console.md) session context (`lasso_cohort_inspect`) when `Page & plot stats` is enabled, so you can immediately ask what differentiates the selected samples.

## Cohort differential Bio-Inspector

As soon as a cohort is brushed, PANDORA automatically queries the differential cohort inspector endpoint and opens the collapsible **Bio-Inspector** drawer underneath the plot.

<figure><img src="../../.gitbook/assets/discovery-lasso-bio-inspector.png" alt="InteractiveScatter Bio-Inspector comparing brushed t-SNE Cluster 1 (42 samples) against Rest (181 samples) on the Yale IMPACT flow cytometry cohort, showing categorical enrichment pills, Leakage Shield notice, Wilcoxon effect bars, and top shifted features"><figcaption><p>Live Bio-Inspector for a 42-sample selection versus the remaining 181 samples on Yale IMPACT t-SNE, highlighting categorical purity, chi-square and Fisher exact enrichment, a 5-column Leakage Shield notice, and diverging Cohen's d effect bars</p></figcaption></figure>

### Key sections

1. **Header & Leakage Shield indicator:** Displays the active comparison (`Cohort A (n) vs. Rest (m)` or `Cohort A vs. Cohort B`) and flags detected ID-like or metadata columns (for example, `Leakage Shield: 5 metadata/ID cols detected`) so you do not mistake identifiers or clinical endpoints for biological predictors.
2. **Metadata Purity & Categorical Enrichment:** Quantifies the dominant category share inside the brushed cohort versus the comparator and runs automatic contingency tests: **χ²** or **Fisher's exact test** (when expected counts are sparse), reporting raw `p`, Benjamini-Hochberg FDR-adjusted `q`, and effect size **Cramér's V**.
3. **Numeric Shifts (`Wilcoxon` | `Welch t-test`):** Ranks up to the top **25** differential numeric features (expandable with `Show all 25`) using either non-parametric **Wilcoxon rank-sum** (default, robust to skewed cytometry/omics markers) or parametric **Welch t-test**, displaying Cohen's `d`, raw `p`, BH-FDR `q`, and group medians/means (`log₂` fold-change when positive intensities apply).
4. **Preview modes (`Hidden` | `Effect Bars` | `Mini Volcano`):**
   - **Effect Bars:** Horizontal diverging bar chart colored by direction (rose = higher in Cohort A, blue = lower in Cohort A).
   - **Mini Volcano:** Plots effect size against `−log₁₀(q)` to spotlight high-confidence, large-magnitude shifts simultaneously.
   - Both views include dedicated **`SVG`** and **`+ Pin`** buttons, and display a `cohort_bio_shifts.csv ready for Figure Pack` status tag so full statistical results travel alongside your figure.

{% hint style="warning" %}
**Small-selection guardrail:** When a brushed selection has fewer than **3 samples** (`n < 3`), the Bio-Inspector displays an **underpowered** status banner instead of noisy significance cards to prevent over-interpreting one- or two-point outliers.
{% endhint %}

## Saving cohorts to Workspace

From the cohort action bar, enter an annotation column name (default **`Cluster_Selection`**) and save the labeled table back to your Workspace as a new non-destructive CSV — leaving the original upload intact:

- **Save to Workspace:** Writes either the full dataset annotated with the new `Cluster_Selection` column (in `vs_rest` mode) or the labeled A/B subset (in `dual` mode).
- **Save & Send to SIMON:** Saves the annotated CSV and immediately switches to [Start analysis (SIMON AutoML)](../predictive/simon/README.md) with the new file selected so you can customize splits, grouping, preprocessing, and algorithms.

## 1-Click Express AutoML Screening

To test whether a newly discovered embedding subgroup is genuinely predictable from numeric biomarkers, click the Express AutoML button in the lasso cohort strip to open the **Express AutoML Screening** dialog.

<figure><img src="../../.gitbook/assets/discovery-express-automl-dialog.png" alt="Express AutoML Screening modal for Cluster_1 (42 samples, 18.8%) vs Other (181 samples, 81.2%) showing class imbalance in-fold up-sampling toggle, Automatic Leakage Shield excluding 5 metadata and ID columns, and 3 curated model ensemble presets"><figcaption><p>1-Click Express AutoML Screening modal with automatic class-imbalance detection, 5 excluded ID/metadata columns in the Automatic Leakage Shield, and 3 curated ensemble presets</p></figcaption></figure>

### Configuration sections

1. **Target Subgroup Definition:** Customize `Cohort A Label`, `Rest Label` (or `Cohort B Label` in dual mode), and `Target Column Name` (default **`lasso_cohort`**, sanitized to a safe identifier). A proportional split bar visualizes class balance; when imbalance is detected and the minority group has at least **4 samples**, **`Up-sample minority class (in-fold)`** is enabled automatically so resampling stays strictly inside cross-validation folds.
2. **Automatic Leakage Shield:** Automatically strikes through and excludes ID-like columns (such as `patient_id`, `sample_id`) and known grouping/metadata variables (such as `severity_group`, `icu_binary`, `sex`) so trained models learn from measured numeric biomarkers rather than leaking sample metadata. Click any chip to toggle it, or use `Exclude all` / `Keep all`.
3. **Model Ensemble Preset:** Choose one of three preconfigured suites, all trained with in-fold leak-free `zv, nzv, medianImpute, center, scale` preprocessing and a `75/25` stratified split:

| Preset | Included models | Best for |
| --- | --- | --- |
| **Fast 5-Model Screening** *(default)* | `rpart`, `lda`, `glmnet`, `nb`, `rf` | Fastest closed-loop screening across linear, Bayesian, and tree baselines. |
| **Interpretable Clinical** | `glm`, `glmnet`, `bayesglm`, `lda`, `rpart`, `C5.0` | Transparent coefficients, regularized linear weights, and readable rules. |
| **Tree & Boosting Power** | `rf`, `ranger`, `xgbTree`, `gbm`, `C5.0`, `rpart` | High-capacity non-linear ensembles for complex omics interactions. |

Click **`Customize in Full Setup →`** at the bottom left if you prefer to adjust donor grouping, batch harmonization, CV folds, or extra algorithms inside [Start analysis (SIMON AutoML)](../predictive/simon/README.md).

### Execution progress & recovery

Clicking **`Launch Express AutoML`** runs a live 4-step pipeline right inside the modal:

1. `1/4 Exporting cohort CSV`
2. `2/4 Uploading to Workspace`
3. `3/4 Validating split & packages`
4. `4/4 Queueing models`

If Step 3 detects invalid, constant, or degenerate columns in the exported subset, the dialog offers a one-click column-exclusion retry path so you do not have to redraw your lasso or reconfigure the screen.

{% hint style="warning" %}
**Avoid double-dipping in confirmatory claims:** Classifiers trained directly on clusters discovered on the *same* dataset measure cluster separability and highlight candidate feature combinations ("circular inference" / post-selection optimism). Always validate candidate subgroup signatures on an independent cohort using [External cohort validation](../predictive/exploration/external-cohort-validation.md).
{% endhint %}

## Related pages

- [Discovery overview](README.md)
- [PCA individuals & biplot](pca-analysis/individuals.md)
- [t-SNE plot(s)](t-sne-analysis/t-sne-plot-s.md)
- [UMAP analysis](umap.md)
- [Start analysis (SIMON AutoML)](../predictive/simon/README.md)
- [Publication Figure Pack](../../general/figure-pack.md)
