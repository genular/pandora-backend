---
description: "Cluster samples and features in interactive or publication heatmaps with annotation tracks and sample brushing."
icon: circle-nodes
---

# Hierarchical clustering

Use the **Hierarchical clustering** tab (`clusteringTab`) to group samples and measured numeric features simultaneously using agglomerative hierarchical clustering and scaled expression heatmaps. Unlike static dendrograms, PANDORA renders an interactive ECharts heatmap with synchronized categorical and numeric annotation tracks and a horizontal **Brush Samples** tool for sending newly spotted sample clusters straight to your [Workspace](../../general/workspace.md) or [SIMON AutoML](../predictive/simon/README.md).

{% hint style="info" %}
**Heatmap orientation convention:** In PANDORA hierarchical clustering heatmaps, **Columns** represent top **sample annotation bars** (categorical cohort labels or metadata tracks drawn above the samples), while **Rows** represent the **numeric feature measurements** being clustered.
{% endhint %}

## Clustered Heatmap Workbench & KPI strip

Four live KPI cards span the top of `Clustered Heatmap Workbench`:

1. **Features (Rows)** — Count of numeric feature rows plotted (indicating manual selection or `Auto-selected lowest-NA rows` up to the cutoff).
2. **Samples / Groups** — Number of individual sample columns rendered with the active annotation track count (or `N groups` / `Aggregated by group mean` when **Grouped display** is active).
3. **Scaling** — Heatmap display scaling mode (`Row`, `Column`, or `None`) together with any active preprocessing transforms.
4. **Distance · Linkage** — Selected dissimilarity metric and linkage rule (for example `correlation · ward.D2`) plus the active dendrogram leaf ordering index.

Toggle **`Interactive | Publication | Split`** from the stage toolbar, and click **`R Style`** to open the `pheatmap Publication R Style` drawer.

## Side-panel setup

Controls are organized into four collapsible accordion panels:

### 1. Column Selection

* **Columns (Annotation Tracks):** Choose categorical or metadata columns rendered as synced color strips across the top of the heatmap. Leaving this empty auto-selects up to **First (n) columns** (`1–15`, step `1`, default `5`).
* **Rows (Numeric Features):** Choose the numeric biomarker/assay features forming heatmap rows. Leaving this empty auto-selects the lowest-missingness numeric columns up to **First (n) rows** (`2–10,000`, step `10`, default `25`).
* Click the green icon beside **Columns** to export profiled column metadata as Excel.

### 2. Preprocessing

* Shared conflict-guarded `PreprocessControls` dropdown plus all 5 one-click **Assay Presets** (`CyTOF / Mass Cytometry`, `Flow Cytometry`, `Cytokines / Antibody Titers`, `Microbiome / Compositional`, `Standard Z-score`). See [Side panel & preprocessing](side-panel.md).
* **Remove NA? switch** (default: **ON**): Drops rows containing missing values before clustering if you have not selected an imputation method (`medianImpute`, `bagImpute`, or `knnImpute`).

### 3. Clustering Settings

#### Scaling modes (`Scale`)

Standardizes expression values before mapping to the heatmap color gradient (and when comparing markers on mixed units, also consider applying `center` + `scale` or `pareto` under **Preprocessing**):

| `Scale` value | Behavior | Best used when |
| :--- | :--- | :--- |
| `column` *(default)* | Centers and scales within each **sample column** independently. | Comparing relative feature profiles within each participant or sample. |
| `row` | Centers and scales within each **feature row** (Z-score across samples) independently. Forced automatically when **Grouped display** is enabled. | Comparing which samples sit high or low relative to the cohort average for each marker across differing dynamic ranges. |
| `none` | Displays raw or preprocessed values directly on a single shared color scale. | Features already share a harmonized unit (for example `log₂` fold-changes or CLR values) and absolute magnitude differences carry meaning. |

#### Distance metrics (7)

Select how dissimilarity is measured between rows and between columns via **Clustering distance**:

| Key | Label | Definition & guidance |
| :--- | :--- | :--- |
| `correlation` *(default)* | Correlation | Pearson correlation distance (`1 − r`). Groups features or samples sharing matching **up/down pattern shapes** even when their baseline offsets or amplitudes differ. |
| `euclidean` | Euclidean | Straight-line L₂ distance in multivariate space. Sensitive to absolute magnitude and outliers — standardize mixed-unit assays first. |
| `maximum` | Maximum | Chebyshev (L∞) distance defined by the single largest coordinate difference across dimensions. |
| `manhattan` | Manhattan | City-block (L₁) sum of absolute coordinate differences; somewhat less sensitive to isolated outlier markers than Euclidean distance. |
| `canberra` | Canberra | Weighted L₁ distance scaled by the sum of absolute magnitudes per coordinate; emphasizes small non-zero values near zero. |
| `binary` | Binary | Asymmetric Jaccard-style dissimilarity treating non-zero entries as present (`1`) and zeros as absent (`0`). Useful for sparse presence/absence flags. |
| `minkowski` | Minkowski | Generalized Lₚ norm interpolating between Manhattan and Euclidean distances. |

#### Linkage methods (8)

Select how clusters merge at each step of the dendrogram via **Clustering method**:

| Key | Label | Merging rule |
| :--- | :--- | :--- |
| `ward.D2` *(default)* | Ward.D2 | Minimizes total within-cluster error sum of squares using properly squared Ward (1963) dissimilarities; yields compact, balanced clusters. |
| `ward.D` | Ward.D | Legacy Ward implementation (does not automatically square input dissimilarities before updating). Prefer `ward.D2` for standard Euclidean Ward clustering. |
| `complete` | Complete | Farthest-neighbor distance between the two most distant members across clusters; produces tight, spherical clusters but can split large groups. |
| `average` | Average | Unweighted Pair Group Method with Arithmetic Mean (UPGMA) — average distance over all inter-cluster pairs. Balanced compromise between `single` and `complete`. |
| `single` | Single | Nearest-neighbor minimum inter-cluster distance; detects elongated structures and isolated outliers, though prone to "chaining." |
| `mcquitty` | mcquitty | Weighted Pair Group Method with Arithmetic Mean (WPGMA), weighting the two most recently merged subclusters equally. |
| `median` | Median | Weighted Pair Group Method with Centroid Averaging (WPGMC); note that dendrogram inversions can occasionally occur. |
| `centroid` | Centroid | Unweighted distance between cluster centroids (UPGMC); sensitive to cluster size and can exhibit dendrogram inversions. |

#### Dendrogram leaf ordering (`Tree ordering`)

Reorders rotated branches purely for visual clarity without altering the clustering tree structure or merge heights:

1. `Tightest cluster first` *(default)*
2. `Higher median value first`
3. `Higher mean value first`
4. `Lower median value first`
5. `Original`
6. `Reverse original`

### 4. Grouping

* **Grouped display switch:** Aggregates numeric feature values by the **group mean** of the chosen **Grouped column** instead of plotting one column per individual sample (automatically applies row scaling for contrast across groups). Helpful when summarizing hundreds of patients across a handful of clinical subtypes or timepoints.

## Interactive heatmap & `Brush Samples` cohort export

The default **Interactive** canvas renders the clustered matrix in ECharts up to a safeguard cap of **120 features × 400 samples**. Above that threshold, PANDORA shows an informational notice suggesting fewer rows, **Grouped display** aggregation, or switching to **Publication** view.

<figure><img src="../../.gitbook/assets/discovery-clustering-interactive.png" alt="Interactive clustered ECharts heatmap showing synced colored annotation tracks with legend below, Brush Samples crop button, SVG and Pin toolbar actions, and four Clustering KPI cards"><figcaption><p>Interactive clustered heatmap with synchronized categorical and numeric annotation strips, legend bar, vector SVG export, Figure Pack pinning, and the Brush Samples selection control.</p></figcaption></figure>

Key interactive capabilities:

* **Synced annotation strips & legends:** Every annotation column renders directly above the aligned sample columns in dendrogram order. Beneath the canvas, the legend renders discrete colored swatches for categorical tracks (truncating extra rare categories with a `+N more` note) and continuous `min → max` gradient bars for numeric metadata tracks.
* **Hover inspection:** Move across any heatmap cell or annotation strip to inspect exact feature name, sample ID, scaled value, and metadata values.
* **`Brush Samples` selection (`lineX`):** *(Available on ungrouped sample heatmaps.)*
  1. Click **Brush Samples** in the chart toolbar (button activates to **Brushing On**).
  2. Drag horizontally across adjacent sample columns to highlight a cluster of interest. The brush action strip displays **`K` of `N` samples selected**.
  3. Export the brushed cohort directly to your [Workspace](../../general/workspace.md) (non-destructive; original CSV is untouched):
     * **Save Subset CSV** (`subset`) — Writes a new CSV (`<dataset>_cluster_subset_<K>_<timestamp>.csv`) containing **only** the `K` brushed sample rows.
     * **Save Annotated (`Cluster_Selection`)** (`annotated`) — Writes a copy of the **full dataset** (`<dataset>_cluster_annotated_<K>_<timestamp>.csv`) with a new binary column named **`Cluster_Selection`** labeling selected rows as **`Brushed`** and unselected rows as **`Rest`**. *(Requires leaving at least 1 sample unselected.)*
     * **Clear** — Clears the active horizontal brush selection.
  4. When upload finishes, a green notification toast provides a one-click **`Open in SIMON →`** link to launch predictive biomarker discovery directly on the newly created cohort file. *(Cohort export is disabled on demo servers.)*
* **SVG** and **+ Pin:** Save the interactive clustered heatmap as a vector `.svg` or pin it to the [Publication Figure Pack](../../general/figure-pack.md).

## Publication `pheatmap` view

Switch to **Publication** (or **Split** on screens `≥ 960 px`) to inspect the server-rendered R `pheatmap` vector SVG with full row and column dendrogram trees. Open **`R Style`** (`pheatmap Publication R Style`) and click **Apply & Re-render** to adjust:

* **Display checkboxes:** Toggle `Legend`, `Colnames`, `Rownames` (all enabled by default), and `Numbers` (prints numeric cell values on small heatmaps).
* **Plot width** (default `20`) and **Plot ratio (height / width)** (default `0.8`).
* **Typography:** `Overall font-size` (default `10`), plus conditional inputs for `Colnames size` (`9`), `Rownames size` (`9`), and `Numbers size` (`7`) whenever the corresponding **Display** checkbox is enabled.
* Use the viewer buttons to zoom, force re-render, download `.png` or vector `.svg`, or pin the publication heatmap to the [Publication Figure Pack](../../general/figure-pack.md). You can also download the saved `.Rdata` object from the left side panel once rendered.
