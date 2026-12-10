---
description: "Run PCA on numeric features or MCA on categorical features, inspect diagnostics, and audit batch variance."
icon: chart-scatter
---

# PCA & MCA analysis

The **PCA analysis** tab (`pcaAnalysisTab`) performs orthogonal linear dimensionality reduction to summarize global sources of variation, identify sample outliers and subgroups, quantify which original variables drive each axis, and audit technical batch effects before training predictive models.

{% hint style="info" %}
**PCA and MCA only — no FAMD mode:** PANDORA v2.1.0 executes **`FactoMineR::PCA`** for continuous/numeric features and **`FactoMineR::MCA`** (Multiple Correspondence Analysis) for categorical features. PANDORA does **not** include a FAMD (Factor Analysis of Mixed Data) mode. If your table combines numeric biomarkers with categorical clinical metadata, place the numeric measurements in **Columns** with **Analysis method = `PCA`** and place the categorical metadata in **Grouping variable** (or analyze it in [Batch & variance audit (PVCA & ComBat)](pca-analysis/batch-variance-audit.md)).
{% endhint %}

## PCA Analysis Workbench & KPI strip

Across the top of the stage, four live KPI cards track the active decomposition:

1. **Samples × Features** — Active matrix dimensions (`Complete rows analyzed` once rendered, or total rows × included columns with preprocessing count beforehand).
2. **PC1 + PC2 Variance** — Combined percentage of variance explained by the first two dimensions, with individual `PC1` and `PC2` percentages beneath.
3. **Kaiser PCs (λ > 1)** — Count of principal components whose eigenvalue exceeds `1` (appending `+` if capped at the top 15 reported rows while still above `1`), paired with overall `KMO` adequacy when computed.
4. **Method / View** — Active analysis mode and displayed axes (for example `PCA · PC1/PC2`) plus the current stage view (`Interactive`, `Publication`, or `Split`).

The unified action bar adds:

* **`Interactive | Publication | Split`** — Controls how individual scatter plots render on the **Individuals** sub-tab (default: **`Interactive`**; when viewing non-scatter diagnostic sub-tabs, an inline hint reads **`Interactive & Lasso on Individuals`** to jump there in one click).
* **`R Style`** — Opens the slide-over `Publication R Plot Style` drawer (`Theme`, `Color`, `Font size`, `Point size`, `Label size`, `Ellipse alpha`, `Ratio`, `Plot size`, and `Show confidence ellipses` toggle).
* **`Cached` chip & `Re-render` button** — Indicates when a result came from the scoped cache and lets you trigger a fresh R computation.
* **`Batch & PVCA` shortcut** — Jumps directly to the [Batch & variance audit (PVCA & ComBat)](pca-analysis/batch-variance-audit.md) sub-tab.

<figure><img src="../../.gitbook/assets/discovery-pca-individuals-interactive.png" alt="PCA Analysis Workbench opened on the Individuals factor map in default Interactive mode showing side-panel controls, KPI cards, stage switcher, Batch &amp; PVCA button, and InteractiveScatter plot with hover and lasso toolbar"><figcaption><p>PCA Analysis defaults to Interactive mode on the Individuals factor map, pairing FactoMineR coordinates and optional loading overlays with Box/Polygon lasso inspection.</p></figcaption></figure>

## Side-panel controls

Configure the decomposition across three collapsible panels:

### 1. Column Selection

* **Columns:** Select active variables explicitly. Leaving this empty includes all valid columns up to **First (n) columns** (`2–50,000`, step `100`, default `50,000`), automatically omitting columns listed in **Exclude Columns** or **Grouping variable**. In `PCA` mode, the backend retains strictly numeric non-constant columns (at least **2** required); in `MCA` mode, all active input columns are coerced to factors (at least **2** required).
* **Exclude Columns:** Exclude sample IDs, repeated donor IDs, timestamps, or leakage variables from the analysis.
* Green icon beside **Columns:** Export profiled column metadata to Excel.

### 2. Preprocessing

* **Remove by unique switch** (default: **ON**) + **Unique value threshold** (`1–10,000`, default `5`): Drops columns with fewer distinct values than the threshold — helpful in `PCA` mode for filtering coarse binary/ordinal flags out of the continuous matrix. *(Turn OFF when running `MCA` on low-cardinality categorical factors.)*
* **Remove < 10% unique switch** (default: **OFF**): Drops columns whose unique value count is less than 10% of total observations.
* **PreprocessControls (`Assay Presets` + multi-select):** Full 16-transform conflict-guarded pipeline. See [Side panel & preprocessing](side-panel.md). Note that `FactoMineR::PCA()` sets `scale.unit = TRUE` automatically **unless** you already selected `scale`, `range`, or `pareto` in **Preprocessing** (preventing accidental double scaling or overriding Pareto/min–max weights).
* **Remove NA switch** (default: **ON**): Drops rows containing missing entries before computing the decomposition.

### 3. PCA Settings

* **Grouping variable:** One or more categorical columns (`< 10%` unique values, `≥ 2` levels) used strictly **post-hoc** to color samples and draw confidence/concentration ellipses on grouped **Individuals** and **Biplot** maps. Grouping variables are excluded from both preprocessing and `PCA` / `MCA` calculation.
* **X axis / Y axis:** Choose any distinct pair from **`PC1` through `PC10`** (default `PC1` vs. `PC2`; the backend computes `ncp = max(2, min(10, ncol, nrow − 1))` dimensions and clamps requested axes safely within the available range).
* **Analysis method:**
  * **`PCA`** *(default)* — Principal Component Analysis for numeric variables (`FactoMineR::PCA`).
  * **`MCA`** — Multiple Correspondence Analysis for categorical variables (`FactoMineR::MCA`).
* **KMO / Bartlett limit:** Maximum numeric column count (`1–100,000`, step `100`, UI default `1,000`; backend fallback `1,500`) for running Bartlett's test of sphericity and KMO sampling adequacy in `PCA` mode.
* **Display loadings switch** (default: **ON**): Overlays variable loading vectors on biplots and the interactive **Individuals** scatter plot.

### Downloads & preprocessed CSV export

Once rendered, two download buttons appear alongside `Reset defaults` and `Plot image`:

* **Download (red `.Rdata` button):** Downloads the saved R analysis object (including full `FactoMineR` output, `res.desc` dimension descriptions, and plot objects) for downstream scripting in R.
* **CSV (green `CSV` button):** Downloads the **filtered and preprocessed `PCA` / `MCA` input dataset** (`<dataset>_pca_dataset.csv`) reflecting your exact column filters, exclusions, `Remove NA` setting, and assay/caret preprocessing pipeline.

## The six PCA & MCA sub-tabs

| Sub-tab | What it contains | Key purpose |
| :--- | :--- | :--- |
| [Bartlett's sphericity & KMO](pca-analysis/bartletts-sphericity.md) | Bartlett's test of sphericity (`psych::cortest.bartlett`) and overall + per-variable KMO sampling adequacy (`kmo_test`) | Verify that numeric variables share enough correlation structure for `PCA` (skipped when `p ≥ limit`, `NA`s remain, or `MCA` is selected) |
| [Eigenvalues & variances](pca-analysis/eigenvalues-variances.md) | `Scree Plot` (`factoextra::fviz_eig`) and `Eigenvalues` numeric summary table | Choose how many components to retain via elbow inspection, Kaiser criterion (`λ > 1`), and cumulative variance % |
| [Variables](pca-analysis/variables.md) | `Correlation circle(s)` (cos² & k-means clustered), `Quality of representation` (`cos²`), `Contributions of variables to PCs` (%), and `Dimension description` (`dimdesc`) | Identify which features define each axis, how tightly features co-vary, and how well they project onto the displayed 2D plane |
| [Individuals](pca-analysis/individuals.md) | `Individuals factor map` (`All individuals`, per-group `Grouped`, and per-group `Biplot` — default **Interactive** with lasso), plus `Quality of representation` and `Contributions of individuals to PCs` | Inspect sample separation, detect influential outliers, run Box/Polygon lasso enrichment tests, and trigger [Express AutoML](interactive-scatter-and-lasso.md) |
| [PCA output](pca-analysis/pca-output.md) | Raw `str(input_data)` preview and `summary(analysis_results)` text readout | Verify exact input column types, scaling, inertia totals, and coordinates for reproducibility logs |
| [Batch & variance audit (PVCA & ComBat)](pca-analysis/batch-variance-audit.md) | PVCA-lite variance decomposition, before-vs-after PCA scatter (`eb_combat`, `location_only`, `ols_residualize`, `combat_plus_ols`), marginal PERMANOVA, pairwise confounding matrix, and SIMON handoff | Detect plate, site, or cohort confounding against biology and configure leak-free train-only adjustment in [SIMON AutoML](../predictive/simon/README.md) |
