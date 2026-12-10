---
description: "Configure Discovery column selection, conflict-guarded preprocessing, assay presets, and R Style drawers."
icon: sliders
---

# Side panel & preprocessing

Every tab in [Data Discovery](README.md) splits into a collapsible left configuration panel and the right-hand `DiscoveryWorkbenchShell` stage. Action buttons anchored below the collapsible accordion reset the tab to defaults (`Reset defaults`), download saved R objects (and preprocessed CSVs on PCA/MCA), cancel an in-flight render (`Cancel`), or trigger computation (`Plot image`).

## Column selection & visual roles

All column pickers use a searchable, lazy-windowed dropdown (`ColumnSelect`, capping visible DOM rows to 60 at a time so wide omics tables stay fast).

| Control | Available on | Behavior |
| :--- | :--- | :--- |
| **Columns** | All 6 tabs | Explicitly chooses variables to inspect or model. *(On [Hierarchical clustering](hierarchical-clustering.md), **Columns** selects the top sample-annotation bars, while **Rows** selects the clustered numeric feature rows.)* |
| **First (n) columns** | All 6 tabs | Automatic fallback cap when **Columns** is left empty (defaults: `10` in Overview, `100` in Correlation, `5` annotation bars and `25` numeric **First (n) rows** in Clustering, `50,000` in PCA/MCA). |
| **Exclude Columns** | PCA/MCA, t-SNE, UMAP | Removes identifier, constant, leakage, or metadata columns without forcing manual selection of every remaining feature. |
| **Grouping variable** | Overview, PCA/MCA, t-SNE, UMAP | Categorical column(s) used strictly post-hoc for coloring, legend breakdown, and confidence ellipses — automatically excluded from preprocessing and coordinate math *(except when activating supervised metric-learning tabs in [UMAP](umap.md))*. Overview allows one grouping column with `2–15` unique levels; PCA, t-SNE, and UMAP support multiple columns meeting the `< 10%` unique-value check (`≥ 2` levels). |
| **Color variable** | t-SNE, UMAP | Continuous numeric feature(s) rendered as a color gradient overlay across the 2D scatter plot. |
| **Export column metadata (Excel)** | Overview, Correlation, Clustering, PCA/MCA | Green download icon beside **Columns** exports profiled column metadata (`unique_count`, numeric flags, missingness, and summary stats) as an Excel sheet. |

{% hint style="tip" %}
In [Data overview](data-overview.md), an info pill showing the selected column count appears beside the **Columns** label whenever at least one column is selected. Click it to open a bottom slide-up drawer inspecting each selected column's unique count, numeric status, zero-variance flag, and missing-value percentage.
{% endhint %}

## One-click Assay Presets

Correlation, Hierarchical clustering, PCA/MCA, t-SNE, and UMAP share the unified `PreprocessControls` widget. Above the multi-select box, **Assay Presets** apply validated domain pipelines in a single click:

| Assay Preset | Compact chip / key | Applied transforms (canonical order) | Typical use case |
| :--- | :--- | :--- | :--- |
| **CyTOF / Mass Cytometry** | `CyTOF` (`cytof`) | `asinh5`, `zv`, `nzv`, `pareto` | Metal-isotope mass cytometry intensities (small linear region around zero; cofactor `5`). |
| **Flow Cytometry** | `Flow` (`flow`) | `asinh150`, `zv`, `nzv`, `pareto` | Fluorescence MFI signals spanning bright multi-decade tails (cofactor `150`). |
| **Cytokines / Antibody Titers** | `Cytokine / Titer` (`cytokine`) | `log2_lod`, `zv`, `center`, `scale` | Multiplex cytokines, ELISA, HAI/neutralization titers, and positive skewed counts with lower limits of detection. |
| **Microbiome / Compositional** | `Compositional` (`compositional`) | `clr`, `zv`, `center`, `scale` | Relative abundances or immune cell frequencies constrained to a `[0, 1]` or `[0, 100]` simplex. |
| **Standard Z-score** | `Standard` (`standard`) | `center`, `scale` | Already signed, log-transformed, or approximately symmetric numeric variables on mixed units. |

If the active dataset contains missing values (`hasNa = true`), clicking any Assay Preset **automatically inserts `medianImpute`** into the selection at its canonical position in `PREPROCESS_ORDER`.

<figure><img src="../../.gitbook/assets/discovery-side-panel-preprocess.png" alt="Discovery side panel showing Assay Presets chips above the conflict-guarded Preprocessing multi-select dropdown with transform keys and incompatibility notes"><figcaption><p>The shared Preprocessing accordion exposes five one-click Assay Presets and the conflict-guarded multi-select dropdown ordered by canonical execution sequence.</p></figcaption></figure>

## Canonical `PREPROCESS_ORDER` reference

No matter what order you click items in the dropdown, PANDORA sorts every selected pipeline into the canonical `PREPROCESS_ORDER` shared across the Vue UI, PHP validation, and R execution engine (`normalizePreProcessMethods()`). Execution runs across four ordered stages: **Stage 1** assay transforms → **Stage 2** `caret` variance filtering, imputation, power transforms, and centering/scaling → **Stage 3** assay Pareto scaling → **Stage 4** `caret` collinearity filtering.

### Active transforms (16)

| Order | Key | Stage | Description | Mathematical / runtime behavior |
| :---: | :--- | :--- | :--- | :--- |
| 1 | `asinh5` | 1 — Assay | Arcsinh (cofactor = 5) — CyTOF | Computes `asinh(x / 5)` on finite values; compresses high intensities while staying near-linear around zero and allowing slight negatives from background subtraction. |
| 2 | `asinh150` | 1 — Assay | Arcsinh (cofactor = 150) — Flow cytometry | Computes `asinh(x / 150)` on finite values for conventional and spectral fluorescence MFI scales. |
| 3 | `log2_lod` | 1 — Assay | Log₂ with LOD pseudo-count | Learns each feature's smallest positive value (`lod_j`, fallback `1.0`), floors non-positive entries at `max(lod_j / 2, .Machine$double.xmin)`, and applies `log₂`. |
| 4 | `clr` | 1 — Assay | Centered Log-Ratio (CLR) — Compositional | Clamps finite entries to `max(min_positive / 2, 1e-12)` (fallback `1e-6`), takes the natural log, and subtracts each sample row's mean log value across the selected features. |
| 5 | `zv` | 2 — `caret` | Remove Zero-Variance | Drops constant columns whose values do not vary across rows. |
| 6 | `nzv` | 2 — `caret` | Remove near Zero-Variance | Drops near-constant features with very few unique values and heavily dominated frequency ratios. |
| 7 | `medianImpute` | 2 — `caret` | Median Impute | Replaces `NA` entries with the column median of observed values. Fast and robust to outliers. |
| 8 | `bagImpute` | 2 — `caret` | Bagging of regression trees | Predicts missing entries using bootstrap-aggregated regression trees fitted on the remaining variables. |
| 9 | `knnImpute` | 2 — `caret` | K-Nearest neighbors Imputation | Estimates missing values from the nearest observed samples (implicitly centers and scales during neighbor matching inside `caret`). |
| 10 | `YeoJohnson` | 2 — `caret` | Yeo–Johnson transform | Estimates a stabilizing power parameter that handles negative, zero, and positive values alike. |
| 11 | `BoxCox` | 2 — `caret` | Box–Cox transformation | Estimates a normalizing power parameter; requires strictly positive, non-zero values. |
| 12 | `center` | 2 — `caret` | Subtract mean from values | Shifts each feature column to mean `0`. |
| 13 | `scale` | 2 — `caret` | Divide by standard deviation | Divides each feature column by its standard deviation (unit variance `1`). Combine with `center` for standard Z-scores. |
| 14 | `range` | 2 — `caret` | Normalize values | Linearly rescales each feature column to the `[0, 1]` range. |
| 15 | `pareto` | 3 — Assay | Pareto scaling (divide by sqrt SD) | Subtracts the column mean and divides by `sqrt(SD)` (fallback divisor `1.0` if constant), keeping medium-to-strong fold-change markers weighted above low-level instrument noise. |
| 16 | `corr` | 4 — `caret` | Correlation filtering | Computes pairwise correlations and removes redundant predictors exceeding the `0.9` absolute-correlation cutoff. |

{% hint style="info" %}
In [Stage 2 SIMON AutoML](../predictive/simon/README.md), every one of these transforms — including learned `log2_lod` floors, `clr` pseudocounts, and `pareto` means/scales — is fitted strictly inside each cross-validation training fold and then applied unchanged to holdout and external validation cohorts to prevent data leakage.
{% endhint %}

### Disabled legacy transforms (4)

Four legacy `caret` entries remain registered in `PREPROCESS_RULES` with `disabled: true` for backwards compatibility with older saved jobs. They are hidden in the Discovery dropdown by default (`includeDisabled: false`), rejected automatically by `resolvePreProcessSelection()`, and cannot be newly enabled:

| Legacy key | Slot in `PREPROCESS_ORDER` | Original role | Why disabled |
| :--- | :---: | :--- | :--- |
| `conditionalX` | Between `nzv` and `medianImpute` | Exclude predictors with only 1 unique value conditional on an outcome class | Unsupervised Discovery has no modeling outcome; superseded by `zv` / `nzv`. |
| `expoTrans` | Between `knnImpute` and `YeoJohnson` | Exponential power transform | Superseded by `YeoJohnson` and `BoxCox`, which behave better on biomedical ranges. |
| `pca` | Between `pareto` and `spatialSign` | Inline orthogonal PCA feature projection | Obscures individual biomarker interpretability; run dedicated [PCA & MCA analysis](pca-analysis.md) instead. |
| `spatialSign` | Between `pca` and `corr` | Project sample vectors onto a unit circle/sphere | Incompatible with centering/scaling expectations across downstream visual diagnostics. |

*(The internal canonical sorting array also reserves a slot for `ica` between `pca` and `spatialSign` for legacy compatibility, though it is not exposed as an active UI rule.)*

### Incompatible-pair conflict guards

`PREPROCESS_CONFLICT_MAP` builds a symmetric mutual-exclusion graph enforced in three layers (UI option disabling with inline `(conflicts with …)` hint text, programmatic resolution where the **most-recent selection wins**, and defensive R-side guards):

| Conflict group / transform | Mutually exclusive with | Reason |
| :--- | :--- | :--- |
| Primary assay transforms (`asinh5`, `asinh150`, `log2_lod`, `clr`) | Each other | Applying two variance-stabilizing or compositional transforms back-to-back corrupts the measurement scale. |
| Imputation (`medianImpute`, `bagImpute`, `knnImpute`) | Each other | Only one strategy should fill missing entries so imputation semantics remain unambiguous. |
| Power transforms (`BoxCox`, `YeoJohnson`) | Each other | Both estimate monotonic power families to reduce skewness. |
| `pareto` | `center`, `scale`, `range` | Pareto scaling already centers each feature and scales by `sqrt(SD)`. |
| `range` | `center`, `scale`, `pareto`, `BoxCox`, `knnImpute` | Min–max `[0, 1]` rescaling conflicts with Z-score/Pareto scaling, Box–Cox positivity assumptions, and `caret` `knnImpute` standardization. |

*(Legacy disabled rules also record `pca` as incompatible with `ica`, `scale`, and `center`, and `spatialSign` as incompatible with `scale` and `center`.)*

### Data overview toggle & row-level `Remove NA`

* **[Data overview](data-overview.md)** uses a single **Preprocess** switch instead of the full multi-select widget; when enabled (default: ON), it runs `medianImpute`, `center`, and `scale` on numeric columns while leaving any selected `Grouping variable` untouched.
* **Clustering, PCA/MCA, t-SNE, and UMAP** also provide a **Remove NA** switch to drop incomplete rows before computation if you prefer complete-case filtering over imputation.

## `R Style` publication drawer

Click **R Style** on the right side of the `DiscoveryWorkbenchShell` action bar to open the slide-over **Publication R Plot Style** drawer (`390 px` wide on desktop, `92%` wide on compact screens `< 960 px`). Changes inside this drawer customize the server-rendered R **Publication** (and **Split**) figures — click **Apply & Re-render** at the bottom of the drawer to regenerate the graphic.

<figure><img src="../../.gitbook/assets/discovery-r-style-drawer.png" alt="Slide-over Publication R Plot Style drawer showing Theme, Color palette with preview tooltip icon, Font size, Point size, Label size, Ellipse alpha, Ratio, Plot size, confidence ellipses toggle, and Apply &amp; Re-render button"><figcaption><p>The right-hand R Style slide-over drawer isolates ggplot2, corrplot, and pheatmap publication styling from analytical inputs.</p></figcaption></figure>

### Available controls by tab

| Control | Range / options | Tabs where shown |
| :--- | :--- | :--- |
| **Theme** | **8** `ggplot2` themes (`Gray`, `Black&White`, `Line Draw`, `Light`, `Dark`, `Minimal`, `Classic`, `Empty`) with inline SVG thumbnail tooltips | Overview, PCA/MCA, t-SNE, UMAP |
| **Color** palette | **35** RColorBrewer palettes (**27** marked `colorblind: true` in the hover ⓘ preview tooltip across diverging, qualitative, and sequential families) | Overview, PCA/MCA, t-SNE, UMAP |
| **Font size** | `8–24` pt (step `1`) | Overview, PCA/MCA, t-SNE, UMAP |
| **Point size** | `0.1–25` (step `0.5`) on PCA/MCA & t-SNE; `0.5–10` (step `0.5`) on UMAP | PCA/MCA, t-SNE, UMAP |
| **Label size** | `1–25` (step `1`) | PCA/MCA |
| **Ellipse alpha** & **Show confidence ellipses** | Alpha `0–1` (step `0.01`) + switch toggling group ellipses on grouped Individuals & Biplots | PCA/MCA |
| **Legend position** | `ggplot2` legend placement selector | t-SNE, UMAP |
| **Plot ratio / Ratio** | `1–4` (step `0.1`, width-to-height multiplier; backend clamps ratio safely to `0.3–3.0`) | Overview, PCA/MCA, t-SNE, UMAP |
| **Plot size** | `1–48` inches base height (`width = plot_size × aspect_ratio`) | PCA/MCA, t-SNE, UMAP |
| **Corrplot styling** | `Plot method` (incl. `mixed` lower/upper pickers), `Plot type` (`full`, `lower`, `upper`), `Text size` (`0.2–3`, step `0.2`), and `Confidence Interval` toggle (`level` + `circle` / `rect` / `square`) | Correlation |
| **pheatmap styling** | `Display` checkboxes (`Legend`, `Colnames`, `Rownames`, `Numbers`), `Plot width`, `Plot ratio (height / width)`, `Overall font-size`, plus conditional `Numbers size`, `Colnames size`, and `Rownames size` | Hierarchical clustering |

{% hint style="info" %}
**Vector resolution (no DPI knob needed):** PANDORA renders R publication plots directly to scalable vector graphics (`svg()`), so journals get resolution-independent typography and crisp lines at any physical size controlled via **Plot size** (or **Plot width**) and **Ratio**. To package panels with captions and reproducibility metadata, click **+ Pin** to send them to the [Publication Figure Pack](../../general/figure-pack.md).
{% endhint %}
