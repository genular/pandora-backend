---
description: "Assess whether numeric features share enough common correlation structure for PCA using Bartlett's test and KMO."
icon: check-double
---

# Bartlett's sphericity & KMO

The **Bartlett's sphericity** sub-tab (`bartlett`) inside [PCA & MCA analysis](../pca-analysis.md) reports two classic pre-PCA sampling adequacy diagnostics computed on the zero-variance-filtered Pearson correlation matrix of your active numeric input columns: **Bartlett's test of sphericity** and the **Kaiser-Meyer-Olkin (KMO)** index.

<figure><img src="../../../.gitbook/assets/discovery-pca-bartlett.png" alt="Bartlett's sphericity and Kaiser-Meyer-Olkin KMO diagnostic output sub-tab inside the PCA Analysis Workbench showing chi-square statistic, p-value, degrees of freedom, overall KMO score, qualitative report, and individual variable MSA values"><figcaption><p>Text diagnostics panel reporting Bartlett's test of sphericity and the Kaiser-Meyer-Olkin (KMO) Measure of Sampling Adequacy for the filtered PCA input matrix.</p></figcaption></figure>

## Diagnostic reference

{% tabs %}
{% tab title="Bartlett's test of sphericity" %}
Computed via `psych::cortest.bartlett(cor_matrix, n = nrow)`.

* **Null hypothesis (`H₀`):** The population correlation matrix equals the identity matrix (all pairwise off-diagonal correlations are zero, meaning variables are linearly orthogonal and PCA cannot meaningfully compress variance).
* **Output fields:**
  * `chisq` — Bartlett's chi-square test statistic (`χ²`).
  * `p.value` — Two-sided p-value against the `χ²` distribution.
  * `df` — Degrees of freedom, equal to `p × (p − 1) / 2` for `p` numeric variables.
* **How to interpret:**
  * **`p.value < 0.05`:** Reject `H₀`; correlations differ significantly from zero, supporting dimensionality reduction via PCA.
  * **`p.value ≥ 0.05`:** Insufficient evidence of shared linear correlation among features; principal components will mostly mirror single raw axes.

{% hint style="info" %}
In large cohorts (`n > 200`), even tiny, biologically negligible correlations routinely produce highly significant Bartlett p-values (`p < 0.001`). Always evaluate Bartlett's test **together with** the KMO index and the [Scree Plot](eigenvalues-variances.md).
{% endhint %}
{% endtab %}

{% tab title="Kaiser-Meyer-Olkin (KMO)" %}
Computed via PANDORA's internal `kmo_test()` helper using the Moore-Penrose pseudoinverse (`MASS::ginv()`) of the Pearson correlation matrix to compare squared observed correlations against squared partial (anti-image) correlations.

* **Purpose:** Estimates the share of variance across your numeric columns that is **common variance** (shared across multiple markers) rather than unique noise. Values fall in `[0, 1]`.
* **Output fields:**
  * `overall` — Global KMO statistic across the full matrix (also echoed in the **Kaiser PCs (λ > 1)** / **KMO Overall** KPI card in the workbench header).
  * `report` — Exact qualitative verdict mapped directly to the Kaiser (1974) scale below.
  * `individual` — Per-variable Measure of Sampling Adequacy (`MSA`). Removing individual markers with `MSA < 0.50` often raises the overall KMO noticeably.
  * `AIS` / `AIR` — Anti-image covariance matrix (`AIS`) and anti-image correlation matrix (`AIR`, with individual `MSA` placed along the diagonal).

### KMO interpretation thresholds (Kaiser scale)

| Overall KMO range | Qualitative label | Exact PANDORA verdict message | Practical guidance |
| :--- | :--- | :--- | :--- |
| **`≥ 0.90`** | **Marvelous** | *The KMO test yields a degree of common variance marvelous.* | Strong shared covariance blocks; PCA compresses the matrix efficiently. |
| **`0.80 – < 0.90`** | **Meritorious** | *The KMO test yields a degree of common variance meritorious.* | Very well suited to PCA and latent factor exploration. |
| **`0.70 – < 0.80`** | **Middling** | *The KMO test yields a degree of common variance middling.* | Solid common structure; standard PCA interpretation is reliable. |
| **`0.60 – < 0.70`** | **Mediocre** | *The KMO test yields a degree of common variance mediocre.* | Common minimum rule of thumb; inspect individual `MSA` values for noisy features. |
| **`0.50 – < 0.60`** | **Miserable** | *The KMO test yields a degree of common variance miserable.* | Weak shared structure; drop poorly correlated noise variables or inspect [Correlation](../correlation.md) directly. |
| **`< 0.50`** | **Unacceptable** | *The KMO test yields a degree of common variance unacceptable for FA.* | Variables lack cohesive shared variance (or the matrix is severely rank-deficient); reassess feature selection before relying on factor structure. |
{% endtab %}
{% endtabs %}

## High-dimensional cap & automatic skip conditions

Matrix inversion scales cubically with feature count (`O(p³)`), so PANDORA evaluates both tests only when **all** of the following conditions hold (`ncol >= 2` and `ncol < kmo_bartlett_limit`):

1. **Column-count limit (`KMO / Bartlett limit`):** Configurable under **PCA Settings** (`1–100,000`, step `100`). The UI defaults to **`1,000`** columns (if omitted in an API call, the backend defaults to **`1,500`**). When `p ≥ kmo_bartlett_limit`, both tests are skipped cleanly with an informational message (`more than <limit> columns detected: <p>`). Raise the cap cautiously on wide omics tables — `PCA` itself still completes normally even when Bartlett/KMO are skipped.
2. **Minimum column count:** Fewer than `2` non-constant numeric columns skips both tests (`fewer than 2 numeric columns detected`).
3. **Zero remaining `NA` values:** If any retained numeric column still contains missing entries (`colSums(is.na(...)) > 0`), both tests are skipped and PANDORA lists the exact column names containing `NA`. Enable **Remove NA** or add an imputation transform (`medianImpute`, `bagImpute`, or `knnImpute`) under **Preprocessing** to unlock them.
4. **`PCA` mode only:** Bartlett's test and KMO require a numeric correlation matrix and are automatically skipped when **Analysis method** is set to **`MCA`**.

## Troubleshooting singular or high-dimensional matrices (`p ≥ n`)

When a dataset has at least as many features as complete samples (`p ≥ n`), exact duplicates, linearly dependent summary columns (for example `total = part_A + part_B`), or closed compositional proportions summing to 100%, the sample correlation matrix is **singular (rank-deficient)** — its determinant equals `0` and `log(det(R))` is undefined.

Common symptoms and fixes:

| Symptom | Root cause | Recommended fix |
| :--- | :--- | :--- |
| KMO reports `"singular or ill-conditioned correlation matrix"`, `"non-positive anti-image covariance diagonal"`, or `"undefined statistic"` — or yields an artificially distorted score near `0` or `1` | `MASS::ginv()` supplies a generalized inverse when `p ≥ n` or exact collinearity makes the correlation matrix non-invertible, destabilizing partial correlations | Reduce feature count strictly below sample size (`p < n`), remove derived totals/duplicates via **Exclude Columns**, add `corr` filtering (cutoff `0.9`) in [Preprocessing](../side-panel.md#active-transforms-16), and apply `clr` if features are constant-sum proportions. |
| Bartlett's test warns of a non-positive-definite matrix, returns `Inf` / `NA` for `chisq`, or outputs an error string | Determinant of the correlation matrix is `≤ 0` (typically `p ≥ n` or collinear pairs with `|r| = 1.0`) | Select a compact subset of informative markers (e.g., Smart Guide's `Compact top 25` chip) or filter collinearity with `zv`, `nzv`, and `corr`. Note that `FactoMineR::PCA` itself uses singular value decomposition (SVD), so PCA scores and loadings remain mathematically valid even when `p > n`. |
| Sub-tab shows skipped message listing columns with `NA` | Incomplete matrix passed to `cor()` | Toggle **Remove NA** ON under **Preprocessing** or apply `medianImpute` and click **Plot image**. |
| Need statistical QC when `p >> n` without Bartlett/KMO | High-dimensional assay (transcriptomics, proteomics, methylation) | Rely on the [Scree Plot & eigenvalues](eigenvalues-variances.md), inspect [Variables](variables.md) loadings and `cos²`, verify sample structure in [Individuals](individuals.md), and audit confounding in [Batch & variance audit (PVCA & ComBat)](batch-variance-audit.md). |
