---
description: "Explore biomedical CSV datasets across six unsupervised Discovery tabs before predictive modeling."
icon: chart-scatter-bubble
---

# Discovery overview

**Stage 1 — Data Discovery** (`#/apps/unsupervised-learning/start-exploration`) is PANDORA's interactive exploratory data analysis (EDA) and unsupervised machine learning workspace. Before training supervised models, use Discovery to audit missingness, inspect distributions, compute paired longitudinal deltas, quantify feature collinearity, cluster co-regulated signatures, check for batch confounding, and isolate biologically distinct subpopulations.

Select any `.csv` file in the [Workspace](../../general/workspace.md) (or import one of the 24 curated cohorts in the [Public Benchmark Atlas](../../general/workspace/public-benchmark-atlas.md)) and launch **Data Discovery**. The header displays the active dataset filename pill, total detected column count, and a short description of the active tab. All six tabs preserve state while switching (`keep-alive`) and synchronize with URL query parameters (`file`, `tab`, and `sub`) for safe reloads and deep-linking.

## The six Discovery tabs

| Tab | What it reveals | Primary outputs | Best used when |
| :--- | :--- | :--- | :--- |
| [Data overview](data-overview.md) | Completeness, sorted column trends, feature spread, and repeated-visit shifts | Interactive Missingness Profile & `Boxplot` / `Histogram` explorer, publication `tabplot` & pairwise distribution matrix, and [Longitudinal trajectories](longitudinal-trajectories.md) | Auditing a newly uploaded CSV for missingness, skewness, outliers, or paired timepoints |
| [Correlation](correlation.md) | Pairwise linear or rank associations and redundant predictor blocks | Interactive ECharts heatmap (`Top Pairs`, clicked-pair readout) and publication `corrplot` with clustering order, p-value filtering, and CIs | Detecting co-expressed biomarker modules and collinearity (`\|r\| > 0.85`) |
| [Hierarchical clustering](hierarchical-clustering.md) | Two-way sample and feature hierarchies with synced annotation tracks | Interactive clustered heatmap with `Brush Samples` cohort export and publication `pheatmap` figure | Finding coherent patient subgroups and co-regulated feature signatures |
| [PCA & MCA analysis](pca-analysis.md) | Orthogonal linear variance axes for numeric (`PCA`) or categorical (`MCA`) matrices | Bartlett's sphericity & KMO, Scree & eigenvalues, Variables (`cos²`, contributions, `dimdesc`), interactive Individuals & Biplot, raw output, and [Batch & variance audit (PVCA & ComBat)](pca-analysis/batch-variance-audit.md) | Summarizing global variance, spotting outliers, and auditing batch vs. outcome variance |
| [t-SNE analysis](t-sne-analysis/README.md) | Fixed-2D nonlinear local neighborhoods (Barnes-Hut t-SNE) | Interactive embedding & clustered scatter (Louvain, Hierarchical, Mclust, Density/DBSCAN), [Cluster markers](t-sne-analysis/cluster-markers.md), and [Dataset analysis](t-sne-analysis/dataset-analysis.md) heatmap | Separating fine-grained local cellular or immune subpopulations |
| [UMAP analysis](umap.md) | Topology-preserving nonlinear 2D embedding (plus supervised metric learning) | Interactive unsupervised & per-group supervised UMAP tabs, clustering, marker ranking, and cluster heatmap | Exploring both local neighborhoods and broader manifold structure |

## Shared Discovery tools

Two companion pages document controls available across multiple Discovery tabs:

* [Side panel & preprocessing](side-panel.md) — Searchable column selectors, exclusions, `First (n) columns` cutoffs, grouping and continuous color variables, the conflict-guarded `PREPROCESS_ORDER` pipeline (16 active transforms), all 5 one-click Assay Presets, and the slide-over `R Style` publication drawer.
* [Interactive scatter, lasso & Express AutoML](interactive-scatter-and-lasso.md) — Shared `InteractiveScatter` canvas across PCA Individuals/Biplots, t-SNE, and UMAP, featuring Box and Polygon lasso selection, Cohort A vs. Rest and Dual Lasso (Cohort A vs. Cohort B) differential testing, inline effect bars / mini volcano plots, Workspace export, and 1-click **Express AutoML**.

## Smart Guide (`DiscoverySmartGuide`)

Every Discovery tab opens with a collapsible **Smart Guide** banner directly above the controls. It runs strictly on the column metadata returned when loading the file — with zero extra network calls — to profile your table and propose a sensible starting point for the active method.

<figure><img src="../../.gitbook/assets/discovery-smart-guide.png" alt="Smart Guide banner at the top of a Discovery tab displaying dataset profiling pills, clickable grouping and feature preset chips, recommended method and preprocessing cues, repeated-ID alert, and Apply or Apply &amp; Plot actions"><figcaption><p>The context-aware Smart Guide profiles rows, numeric columns, missingness, and assay cues across every Discovery tab and offers one-click starter configurations.</p></figcaption></figure>

Key elements inside the **Smart Guide**:

* **Auto-profiling header strip:** Displays compact stat pills summarizing dataset geometry and scale characteristics — row count, numeric column count, candidate grouping column count, overall `NA%` (when missing values exist), and the leading detected cue (for example `Compositional (CLR)`, `Cytokine / Count (log2_lod)`, `Flow MFI (asinh150)`, `CyTOF (asinh5)`, `Right-skewed`, or `Mixed scales`).
* **Starter recipe & actions:** Summarizes the tailored tab configuration beneath the header. Use **Apply** to populate the side-panel controls for review, **Apply & Plot** to populate controls and render immediately, or **Hide** / **Show** to collapse the banner (your collapsed state persists locally in the browser).
* **Collapsible 4-card Learn panel:** Click **Learn** (toggles to **Hide tips**) to expand four inline educational cards customized to the active tab and dataset metrics: **What this reveals**, **How to read it**, **Watch out for**, and **Tip for this dataset**.
* **Grouping & annotation chips:** Suggests up to 5 ranked categorical columns (with class count, hover breakdown of top levels and imbalance ratio, and a compact stacked class-balance bar). Chip warning borders highlight minor class sizes (`< 5` samples) or strong imbalance (`≥ 4:1`). On t-SNE and UMAP, an extra **Color by Value** row surfaces continuous marker or clinical-endpoint chips.
* **Starter feature presets & individual chips:** One-click pills populate tab-appropriate selections (for example, in Correlation: `+ Top 12 cleanest variable`, `+ Endpoints / fold-change`, and `+ Top 20 features`; in Data overview: top 4/6 and endpoint/clinical columns; in Clustering: top 20/35 feature rows and endpoints; in PCA, t-SNE, and UMAP: up to the top 50 clean numeric columns plus `Compact top 25`). Individual ranked feature chips display inline `% NA` or `skew` tags and toggle columns on or off.
* **Hygiene, method & preprocessing cues:** One-click inline actions let you exclude detected ID-like and constant columns (on PCA, t-SNE, and UMAP), apply the suggested Correlation recipe (`spearman` or `pearson`, `hclust`, `pairwise.complete.obs`), apply **Recommended prep** based on missingness, zero variance, dimensionality (`p > n`), and mixed scales, or apply a detected **Assay cue** transform bundle (with `medianImpute` automatically appended if missing entries exist). On t-SNE, an inline note also prints the rule-of-thumb perplexity for your sample count `n`.
* **Caution banner:** Highlights dataset-specific analytical hazards along the bottom edge, including a **repeated subject/donor ID warning** whenever longitudinal entity columns (such as `donor_id`, `subject_id`, `patient_id`, or `subid`) repeat across rows — automatically withholding those columns from suggested numeric inputs to avoid donor-ID distortion — plus alerts for small sample sizes (`n < 30`) on nonlinear embeddings and columns with `> 10%` missing values on Overview and Correlation.

{% hint style="warning" %}
If Smart Guide flags a repeated donor or subject ID column, avoid treating multiple rows from the same participant as independent observations. Use [Longitudinal trajectories](longitudinal-trajectories.md) to engineer paired per-donor delta tables, and assign the column as `Donor / Batch Group ID` when training models in [SIMON AutoML](../predictive/simon/README.md).
{% endhint %}

## Unified workbench shell (`DiscoveryWorkbenchShell`)

All six tabs share a consistent analysis stage built around four components:

1. **4-card responsive KPI strip:** Summarizes key counts and quantitative metrics at the top of the stage using tabular numerals and semantic accent borders (for example, row/column completeness in Data overview, `Top |r| Pair` and `Missing Handling` in Correlation, `Scaling` and `Distance · Linkage` in Hierarchical clustering, or `PC1 + PC2 Variance` and `Kaiser PCs (λ > 1)` in PCA).
2. **Stage mode switcher (`Interactive | Publication | Split`):**
   * **Interactive** (default wherever interactive data is available) renders responsive client-side ECharts plots with hover tooltips, cell/point inspection, inline toggles, and lasso or brush cohort selection.
   * **Publication** displays the high-resolution server-rendered R vector **SVG** figure (with pan/zoom viewer, cache status badge, force re-render, and SVG download).
   * **Split** places the Interactive and Publication canvases side by side on wide screens (`≥ 960 px`) for simultaneous exploration and print-layout verification.
3. **Slide-over `R Style` drawer:** Opens from the right edge of the screen to adjust ggplot2/R themes, ColorBrewer palettes, typography, sizing, and tab-specific publication parameters without crowding the main configuration sidebar. See [R Style publication drawer](side-panel.md#r-style-publication-drawer) for details.
4. **Vector export, Figure Pack & AI context:** Interactive charts provide inline **SVG** download and **+ Pin** buttons to save vector panels straight into the [Publication Figure Pack](../../general/figure-pack.md) (up to 30 figures / 40 MB exported as `.zip` with reproducibility receipts). Active Discovery metrics are also readable by the [AI Assistant & live console](../../general/ai-assistant-and-console.md) (`Ctrl+Shift+A` / `⇧⌘A`) when `Page & plot stats` is enabled, without sending raw patient rows.

## Mobile & compact screens

Discovery adapts cleanly to tablets and phones (`< 960 px`):

* The six top-level tabs become compact horizontal finger-scrollable strips.
* The side-panel form stacks neatly above the workbench stage.
* The 4-card KPI strip wraps from a 4-column bar into a 2 × 2 grid with condensed numerals.
* The **Split** mode button is automatically hidden on viewports below `960 px` (falling back to **Interactive** or **Publication**), and the `R Style` drawer expands from `390 px` to `92%` of the viewport width.

<figure><img src="../../.gitbook/assets/discovery-mobile.png" alt="Mobile responsive view of PANDORA Data Discovery showing finger-scrollable tab bar, stacked controls, 2-by-2 KPI cards, and Interactive versus Publication switcher without Split mode"><figcaption><p>Responsive compact layout (&lt; 960 px): the KPI strip collapses into a 2 × 2 grid, Split mode hides automatically, and tabs remain horizontally scrollable.</p></figcaption></figure>

## Closed-loop handoff to Stage 2 SIMON AutoML

Discovery connects directly to supervised modeling in [Start analysis (SIMON AutoML)](../predictive/simon/README.md) through the top 5-step guided workflow stepper (`Discover → AutoML → ROC & VarImp → IML / PDP → Validate CSV`) and four non-destructive handoff actions:

* **Paired delta datasets:** Generate wide `1 Row / Donor` change tables in [Longitudinal trajectories](longitudinal-trajectories.md) and click **Save & Open in SIMON →**.
* **Clustered heatmap brushing:** Drag horizontally across samples with **Brush Samples** in [Hierarchical clustering](hierarchical-clustering.md), export a subset or `Cluster_Selection`-annotated CSV to Workspace, and follow the notification's **Open in SIMON →** link.
* **Lasso cohort labeling & Express AutoML:** Draw Box or Polygon selections on PCA, t-SNE, or UMAP embeddings to save labeled cohorts (`Save & Send to SIMON`) or launch an ensemble immediately via **Express AutoML**. See [Interactive scatter, lasso & Express AutoML](interactive-scatter-and-lasso.md).
* **Train-only batch adjustment:** After quantifying technical variation in the [Batch & variance audit (PVCA & ComBat)](pca-analysis/batch-variance-audit.md) sub-tab, click **Configure Train-Only Adjustment in SIMON →** to carry the recommended method into leak-free cross-validation.
