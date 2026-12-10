---
icon: table
description: Interpret the FactoMineR PCA and MCA numerical summary tables for eigenvalues, individuals, and variables, align rows, and export full matrices.
---

# PCA Output

The **PCA Output** sub-tab prints the verbatim console summary produced by `FactoMineR` (`summary()` on the fitted `PCA` or `MCA` object; PANDORA runs PCA and MCA only, not FAMD). The server retains `ncp_safe = max(2, min(10, p, n − 1))` components and records the exact modeling call at the top of the panel — including whether unit-variance scaling (`scale.unit`) was applied automatically (disabled when `scale`, `range`, or `pareto` was already applied during preprocessing to prevent double scaling).

<figure><img src="../../../.gitbook/assets/discovery-pca-output.png" alt="PCA Output sub-tab showing the monospace FactoMineR summary with Call, Eigenvalues for Dim.1 through Dim.10, and the first 10 Individuals and Variables tables"><figcaption><p><strong>PCA Output</strong> console summary on the Yale IMPACT COVID-19 dataset (<code>PCA</code> mode). <code>Eigenvalues</code> reports <code>Dim.1</code> through <code>Dim.10</code> (30.606% on Dim.1, 10.732% on Dim.2, 41.338% combined, 74.493% cumulative through Dim.10), followed by preview rows for the first 10 individuals and the first 10 variables.</p></figcaption></figure>

## Reading the Summary Sections

Scroll horizontally inside the dark console pane to inspect dimensions beyond `Dim.2`. The sections reflect the active `analysis_method` (`PCA` vs. `MCA`):

{% tabs %}
{% tab title="Eigenvalues" %}
Summarizes the variance retained by each computed principal component (up to `Dim.10` in the rendered summary; see [Eigenvalues / Variances](eigenvalues-variances.md) for the scree plot and full eigenvalue breakdown).

| Row | Meaning |
| :--- | :--- |
| **`Variance`** | The eigenvalue for that dimension — total variance captured along the axis. On standardized PCA inputs, an eigenvalue greater than `1.0` explains more variance than a single original variable (Guttman–Kaiser rule of thumb). |
| **`% of var.`** | Percentage of total dataset inertia (variance) captured by that individual component. |
| **`Cumulative % of var.`** | Running sum of variance explained from `Dim.1` through the listed component (in the example above, `30.606 + 10.732 = 41.338%` across the first two PCs). |
{% endtab %}

{% tab title="Individuals" %}
Lists the numeric sample results for the **first 10 rows** of the analyzed input matrix (`Individuals (the 10 first)`).

| Column | Meaning |
| :--- | :--- |
| **Row index (`1`, `2`, …)** | 1-based position of the sample inside the filtered, preprocessed input matrix (`input_data`). See [Row Alignment & Exporting Full Tables](#row-alignment-sorting-and-exporting-full-tables) below before joining back to your raw CSV. |
| **`Dist`** | Euclidean distance of the sample from the origin (dataset centroid) in the full factorial space. Larger values mark samples with stronger deviation from the mean profile. |
| **`Dim.k`** | Sample coordinate (score) on dimension `k` (`Dim.1`, `Dim.2`, …). Coordinates determine point positions in the [Individuals](individuals.md) factor map. |
| **`ctr`** | Percentage contribution of that individual to the variance of dimension `k` (sums to `100%` across all *n* individuals for each dimension). |
| **`cos2`** | Quality of representation (squared cosine) of that individual on dimension `k`, equal to `Dim.k² / Dist²`. Values range from `0` to `1` and sum to `1` across all dimensions for each sample. |
{% endtab %}

{% tab title="Variables (PCA) / Categories (MCA)" %}
Lists the first 10 active variables for **PCA** (`Variables (the 10 first)` — e.g., `clinical_score`, `age`, `bmi`, `B_cells_of_Live_cells` above). In **MCA** mode, `FactoMineR::summary.MCA()` replaces this block with **`Categories (the 10 first)`** (adding `v.test` standard-normal test statistics alongside `Dim.k`, `ctr`, and `cos2`) and **`Categorical variables (eta2)`** (squared correlation ratios per factor).

| Column | Meaning |
| :--- | :--- |
| **`Dim.k`** | For standardized PCA, the coordinate (loading) equals the Pearson correlation between the variable and principal component `k` (`−1` to `+1`). |
| **`ctr`** | Percentage contribution of the variable (or category in MCA) to the total variance of dimension `k`. High values pinpoint the primary drivers defining that axis. |
| **`cos2`** | Squared cosine representation quality of the variable on dimension `k`. Values close to `1` place the variable near the circumference of the [Variables](variables.md) correlation circle. |
{% endtab %}
{% endtabs %}

## Row Alignment, Sorting, and Exporting Full Tables

The **PCA Output** panel is a compact, read-only text preview limited to the first 10 individuals and 10 variables (`FactoMineR`'s default `nbelements = 10`). For large cohorts, sorting, filtering, or downstream analysis across **every** row, variable, and retained component, use the two export buttons located at the bottom of the left-hand [side panel](../side-panel.md) after clicking **`Plot image`**:

- **`CSV` (green button):** Downloads the exact filtered and preprocessed matrix (`input_data`, saved as `<dataset>_pca_dataset.csv`) passed into `FactoMineR::PCA()` or `MCA()`. Its row order matches row indices `1, 2, …, n` in the **Individuals** summary and exported coordinates **1-to-1**.
- **`Download` (red button):** Downloads the saved `.Rdata` workspace archive containing the full `processingData` list:
  - `res.pca` — complete `FactoMineR` result object (`eig`, `ind`, and `var`, each holding full `coord`, `cos2`, and `contrib` matrices, plus `ind` distances `dist`).
  - `input_data` — filtered, preprocessed matrix used to fit `res.pca`.
  - `dataset_filtered` — filtered dataset retaining excluded/metadata columns aligned with the analyzed rows before strictly numeric subsetting.
  - `fileHeader`, `settings`, `res.km` (variable k-means grouping), `res.info`, and `res.data`.

{% hint style="info" %}
**Verifying row alignment:** If rows with missing (`NA`) values were dropped prior to PCA/MCA, numeric label `10` in `Individuals` refers to the 10th row of **`input_data` / `dataset_filtered`**, *not* necessarily line 10 of your uncleaned Workspace CSV. Always bind exported scores onto `input_data` or `dataset_filtered` from the same run (or use row IDs preserved inside `dataset_filtered`).
{% endhint %}

### Sorting & Exporting in R

Load the downloaded `.Rdata` archive in R or RStudio to sort components by contribution or `cos²` and write full CSV tables aligned to sample rows:

```r
obj_names <- load("your_dataset_pca.Rdata")
bundle <- get(obj_names[1])
res_pca <- bundle[["res.pca"]]

# 1. Full eigenvalues table
eig_df <- as.data.frame(res_pca[["eig"]])
write.csv(eig_df, "pca_eigenvalues.csv", row.names = TRUE)

# 2. Sample PC scores aligned 1-to-1 with the analyzed rows
ind_scores <- cbind(
  bundle[["dataset_filtered"]],
  as.data.frame(res_pca[["ind"]][["coord"]])
)
write.csv(ind_scores, "pca_individuals_scores.csv", row.names = FALSE)

# 3. Variables ranked by Dim.1 percentage contribution (descending)
var_contrib <- as.data.frame(res_pca[["var"]][["contrib"]])
var_contrib <- var_contrib[order(-var_contrib[["Dim.1"]]), , drop = FALSE]
write.csv(var_contrib, "pca_variables_contrib_sorted.csv", row.names = TRUE)
```

For quick statistical summaries of top loadings and explained variance without leaving the browser, you can also ask the [AI Assistant](../../../general/ai-assistant-and-console.md) (which calls the read-only `compute_dataset_pca` tool on your workspace file).

## Related Pages

- [Eigenvalues / Variances](eigenvalues-variances.md) — Visual scree plot and cumulative variance table.
- [Variables](variables.md) — Correlation circles and `Dimension description` correlation p-values (`Dim.1` and `Dim.2`).
- [Individuals](individuals.md) — Interactive factor maps, biplots, and lasso cohort selection.
- [Batch & Variance Audit (PVCA)](batch-variance-audit.md) — Decompose PC variance across technical batch and biological metadata factors.
