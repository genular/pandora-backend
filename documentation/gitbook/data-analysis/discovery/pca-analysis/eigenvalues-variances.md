---
description: "Inspect the PCA scree plot, eigenvalues, explained variance, and Kaiser criterion to retain key components."
icon: chart-column
---

# Eigenvalues & variances

The **Eigenvalues / Variances** sub-tab (`tab_eigenvalues`) inside [PCA & MCA analysis](../pca-analysis.md) quantifies how much total dataset variance (inertia) each ordered dimension captures. Use it right after rendering PCA to decide how many principal components carry meaningful biological or technical signal versus random noise.

An **eigenvalue (`λ`)** measures the variance projected onto its corresponding principal component. Components are always ranked in strictly descending order (`λ₁ ≥ λ₂ ≥ … ≥ λₖ`), and for standardized `PCA` (`scale.unit = TRUE` across `p` non-constant numeric variables), the eigenvalues sum to `p`.

<figure><img src="../../../.gitbook/assets/discovery-pca-scree.png" alt="PCA Scree Plot sub-tab rendered inside PCA Analysis Workbench displaying bars of percentage of explained variances connected by a descending line with numeric percentage labels, plus sibling Eigenvalues tab and Zoom, PNG, SVG, and Pin buttons"><figcaption><p>The Scree Plot charts decreasing percentage of explained variances per dimension with data labels, helping locate the elbow while the companion Eigenvalues tab reports running cumulative totals.</p></figcaption></figure>

## Sub-views

{% tabs %}
{% tab title="Scree Plot" %}
Rendered on the server as a vector **SVG** via `factoextra::fviz_eig(analysis_results, addlabels = TRUE)`, styled using your active `R Style` theme, leading palette color, font size, aspect ratio, and plot size:

* **X-axis (`Dimensions`):** Ordered principal components (`1, 2, 3, …`, up to the top 10 returned dimensions).
* **Y-axis (`Percentage of explained variances`):** Share of total inertia captured by each individual dimension (`100 × λᵢ / Σλ`), annotated directly above each bar.
* **Descent curve:** The connected line across bar peaks emphasizes the rate of drop-off between adjacent dimensions so abrupt bends ("elbows") stand out immediately.
* **Viewer actions:** Use **Zoom** to inspect closely, download **PNG** or vector **SVG**, or click **+ Pin** to add the scree panel to the [Publication Figure Pack](../../../general/figure-pack.md).
{% endtab %}

{% tab title="Eigenvalues" %}
Displays the exact numerical table returned by `factoextra::get_eigenvalue(analysis_results)` across every extracted dimension (up to `max(2, min(10, p, n − 1))` computed axes, or full inertia breakdown):

| Column | Definition | Formula (for dimension `i`) |
| :--- | :--- | :--- |
| `eigenvalue` | Raw variance (inertia) captured by dimension `i` | `λᵢ` (in standardized PCA, `Σλᵢ = p`) |
| `variance.percent` | Percentage of total variance explained by dimension `i` alone | `100 × λᵢ / Σλ` |
| `cumulative.variance.percent` | Running cumulative variance explained by dimensions `1` through `i` (traces the cumulative variance curve numerically) | `100 × (λ₁ + … + λᵢ) / Σλ` |

**Quick glance in the header KPI cards:** You do not have to switch tabs to read the headline numbers — the workbench KPI strip continuously summarizes **`PC1 + PC2 Variance`** (with each axis listed separately) and **`Kaiser PCs (λ > 1)`** (displaying `+` if the 15th summarized row is still strictly greater than `1`).
{% endtab %}
{% endtabs %}

## Criteria for deciding how many PCs to retain

No single rule fits every biomedical modality; combine all three criteria below when choosing how many components to examine (using **X axis** and **Y axis** under **PCA Settings**, `PC1`–`PC10`):

| Criterion | Rule | Strengths | Caveats |
| :--- | :--- | :--- | :--- |
| **Scree test (elbow inspection)** | Locate where the steep downward slope bends sharply into a flat trailing "scree" shelf and retain components **to the left of the elbow**. | Visually intuitive and invariant to whether variables are scaled. | High-dimensional omics tables sometimes decay smoothly with no single sharp elbow, or show two elbows (major batch/tissue axes followed by subtler immune axes). |
| **Kaiser (Guttman-Kaiser) criterion (`λ > 1`)** | In **standardized `PCA`** (correlation matrix where each original variable has variance `1.0`), retain components with **`λ > 1`**, meaning each retained PC explains more variance than a single raw feature. | Objective, automatic, and summarized straight in the `Kaiser PCs (λ > 1)` KPI card. | Applies **only** to standardized unit-variance PCA (do **not** apply `λ > 1` literally when `scale.unit = FALSE` after `pareto` or `range` scaling, or to raw `MCA` inertia). With large `p` (e.g., `p > 40`), Kaiser tends to over-retain noisy tail components. |
| **Cumulative variance target** | Read `cumulative.variance.percent` in the **Eigenvalues** tab and keep the smallest `k` reaching your target threshold (commonly **70–80%** for exploratory visualization, or **80–90%** for low-loss compression). | Directly states how much signal stays represented and how much is discarded (`100% − cumulative %`). | Wide noisy assay tables may require many dimensions to reach 80%; a 2D `PC1` vs. `PC2` plot explaining 35–45% can still expose a genuine dominant cohort driver — just verify lower axes too. |

## Practical tips

* **Check `PC1 + PC2` before trusting a 2D scatter plot:** If `PC1 + PC2` captures `60%+` of variance, the default [Individuals](individuals.md) factor map summarizes most of the global geometry. If `PC1 + PC2` captures `< 30%`, inspect higher pairs (`PC1` vs. `PC3`, `PC2` vs. `PC3`, `PC3` vs. `PC4`) via **X axis** / **Y axis** in **PCA Settings**, and pair PCA with [UMAP](../umap.md) or [t-SNE](../t-sne-analysis/README.md).
* **Watch for a single runaway `PC1` (`> 70–80%`):** An unusually dominant first eigenvalue often reflects unscaled mixed-unit variables, an extreme outlier sample, or a strong technical batch/plate offset. Confirm scaling under [Preprocessing](../side-panel.md), check the [Individuals](individuals.md) contribution tab for outliers, and run [Batch & variance audit (PVCA & ComBat)](batch-variance-audit.md).
* **Interpret `MCA` percentages cautiously:** In Multiple Correspondence Analysis, indicator-matrix encoding inflates the dimensionality and makes raw `variance.percent` values appear systematically lower than in numeric `PCA`. Focus on relative eigenvalue drops between adjacent dimensions rather than expecting `PC1 + PC2` to exceed 70%.
* **Ask the AI Assistant:** When reviewing wide tables, the [AI Assistant](../../../general/ai-assistant-and-console.md) tool `compute_dataset_pca` automatically reports eigenvalues, variance shares, Kaiser count, and the exact number of PCs needed to reach 80% and 90% cumulative variance.
