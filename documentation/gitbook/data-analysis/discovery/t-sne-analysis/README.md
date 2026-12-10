---
icon: chart-scatter
description: Non-linear 2D Barnes-Hut t-SNE embedding, Louvain/Hierarchical/Mclust/DBSCAN clustering, differential cluster markers, and heatmap profiling.
---

# t-SNE analysis

Use the **t-SNE (t-distributed Stochastic Neighbor Embedding)** workbench to project high-dimensional numeric datasets into a **fixed 2D** non-linear embedding that emphasizes **local neighborhoods** and discrete subpopulations. Unlike [PCA](../pca-analysis.md), which constructs linear orthogonal axes ranked by variance explained, t-SNE converts pairwise similarities in high-dimensional space into probability distributions and optimizes a two-dimensional layout that keeps nearby samples together — making it well suited for flow cytometry, CyTOF, cytokine panels, proteomics, and transcriptomic profiles.

{% hint style="info" %}
**Fixed 2D execution:** PANDORA always runs **2D Barnes-Hut t-SNE** (`Rtsne::Rtsne(..., dims = 2)`, automatically delegating to GPU `cuML` when available on the host and falling back to `Rtsne`). There is no 3D or `dims` selector in the interface.
{% endhint %}

### Key Interpretation Caveats

- **Local structure first:** Points tightly grouped together inside the same island are usually similar in high-dimensional space.
- **Global distances are not exact:** Empty space *between* separate clusters and relative cluster diameters depend on density normalization and hyperparameters — do not treat inter-cluster gap size as a literal metric distance.
- **Uninterpretable axes:** `t-SNE 1` and `t-SNE 2` do not represent percentages of variance explained.
- **Parameter sensitivity:** Cluster compactness and splitting depend on perplexity, learning rate (`eta`), early exaggeration, and iterations.

<figure><img src="../../../.gitbook/assets/discovery-tsne-interactive.png" alt="t-SNE Embedding Workbench in default Interactive mode showing 223 samples from the Yale IMPACT COVID-19 dataset colored by discovered Louvain cluster across four sub-tabs"><figcaption><p><strong>t-SNE Embedding Workbench</strong> displaying 223 samples from the Yale IMPACT COVID-19 longitudinal dataset in default <code>Interactive</code> mode, with four output sub-tabs along the top and four collapsible configuration accordions in the left side panel.</p></figcaption></figure>

## Output Sub-Tabs

Clicking **`Plot image`** computes the 2D embedding, executes the selected clustering algorithm, runs one-vs-rest differential marker testing, and populates four linked sub-tabs:

| Sub-Tab | What It Contains | Guide |
| :--- | :--- | :--- |
| **`t-SNE plot(s)`** | Main 2D embedding plus dynamic right-hand tabs for each categorical `Grouping variable` and continuous `Color variable` (`colorby`) overlays, with interactive lasso cohort selection. | [t-SNE plot(s)](t-sne-plot-s.md) |
| **`Clustered t-SNE analysis`** | Cluster quality badge strip (`Space`, `Clusters`, `Avg. silhouette`, `Modularity`), one-click SIMON handoff, CSV export, and three vertical sub-tabs (`Clusters`, `Features`, `FoldChange`). | [Clustered t-SNE analysis](clustered-t-sne-analysis.md) |
| **`Cluster Markers`** | Searchable, filterable one-vs-rest Wilcoxon rank-sum (`BH FDR`) and omnibus Kruskal–Wallis (`Kruskal FDR`) differential marker table with full CSV export and `Top Cluster Marker Heatmap`. | [Cluster markers](cluster-markers.md) |
| **`Dataset Analysis`** | Cluster-average feature heatmap (`Heatmap of Clustered t-SNE on Main Data`) scaled across `pandora_cluster`, with `Dataset Actions` export/ML handoff and vector downloads. | [Dataset analysis](dataset-analysis.md) |

## Workbench Toolbar & `R Style` Drawer

At the top of the **t-SNE Embedding Workbench**, switch between **`Interactive`** *(default — live ECharts scatter with pan/hover, zoom, live `Color by`, and Box/Polygon lasso)*, **`Publication`** *(static ggplot2 rendering)*, and **`Split`** *(side-by-side on screens ≥ 960 px)*. Click **`R Style`** to open the slide-over styling drawer for publication graphics — **Theme** (default `theme_bw`), **Color** palette (default `Dark2`), **Legend position** (`left`, `right` [default], `none`), **Font size** (`4–48`, default `12`), **Point size** (`0.1–25`, default `2.5`), **Ratio** (`1–4`, default `1`), and **Plot size** (`1–48`, default `12`) — then click **`Apply & Re-render`**.

Action buttons at the bottom of the left side panel provide **`Reset defaults`**, **`Download`** (saves the complete `.Rdata` analysis archive once rendered), **`Plot image`**, and **`Cancel`** while a calculation is active.

## Side-Panel Configuration

Above the accordions, PANDORA's collapsible Smart Guide offers dataset-aware grouping chips, feature presets, repeated-ID warnings, and preprocessing suggestions (see [Side panel](../side-panel.md)). The side panel itself contains four collapsible accordions:

{% tabs %}
{% tab title="t-SNE Settings" %}
Controls the core 2D Barnes-Hut t-SNE optimization:

| Control | Range (Step) | Default | Notes |
| :--- | :--- | :--- | :--- |
| **`Auto-tune parameters`** (`autoTune`) | Switch (`On` / `Off`) | **On** (`true`) | Automatically tunes `Perplexity`, `Exaggeration Factor`, and `Learning Rate (Eta)` based on dataset size. Disable to unlock those three sliders manually. |
| **`Theta`** (`theta`) | `0–1` (`0.05`) | `0.5` | Barnes-Hut speed/accuracy trade-off. Higher values run faster with coarser approximation. When `Auto-tune parameters` is **On**, setting `0` maps to a size-based default (`0.35`–`0.5`) to avoid accidental exact O(N²) runtime; disable auto-tune to run true exact t-SNE at `theta = 0`. |
| **`Maximum Iterations`** (`max_iter`) | Slider `0–10,000` (`100`) | `1,500` | Optimization steps (`0` auto-selects by dataset size). To keep interactive jobs bounded, the R server clamps effective iterations to **`50–3,000`**. |
| **`Perplexity`** (`perplexity`) | `0–100` (`1`) | `0` *(auto)* | Effective local neighborhood size balancing fine clusters vs. broader structure (typically `5–50` when tuned manually). Disabled while auto-tune is **On**. |
| **`Exaggeration Factor`** (`exaggeration_factor`) | `0–128` (`2`) | `0` *(auto)* | Multiplier separating natural clusters during early optimization. When auto-tuned (`0`), scales by sample count (`4` for n < 500, `8` for n < 2,000, `12` for n ≥ 2,000). Disabled while auto-tune is **On**. |
| **`Learning Rate (Eta)`** (`eta`) | `0–1,000` (`10`) | `0` *(auto)* | Gradient descent step size. When auto-tuned (`0`), uses `200` for n < 500 and `250` for n ≥ 500. Disabled while auto-tune is **On**. |

After every run, a tag strip beneath the plot frame reports the exact effective values applied (**`Perplexity`**, **`Exaggeration`**, **`Max iterations`**, **`Theta`**, and **`Eta`**) so you can record and reproduce auto-tuned layouts accurately.
{% endtab %}

{% tab title="Clustering Settings" %}
Controls automatic sample clustering reported in [Clustered t-SNE analysis](clustered-t-sne-analysis.md), [Cluster markers](cluster-markers.md), and [Dataset analysis](dataset-analysis.md).

- **`Clustering algorithm` (`clusterType`):**
  - **`KNN graph and Louvain`** (`Louvain`, *default*) — Nearest-neighbor graph construction followed by Louvain community detection across a parameter grid.
  - **`Hierarchical clustering`** (`Hierarchical`) — Agglomerative clustering supporting 8 linkages (`single`, `complete`, `average`, `mcquitty`, `median`, `centroid`, `ward.D2` [default], `ward.D`).
  - **`Mclust`** — Model-based clustering using Gaussian finite mixture models.
  - **`Density-based clustering`** (`Density`) — DBSCAN density-reachability clustering; sparse noise points are assigned outlier label `100` (`Outlier (100)`).
- **`Clustering Space` (`clusterSpace`):**
  - **`2D Embedding`** (`embedding_2d`, *default for t-SNE*) — Clusters directly on the 2D `t-SNE 1` / `t-SNE 2` coordinates so labels mirror visible islands closely.
  - **`High-dim Features`** (`high_dim`) — Runs clustering on the preprocessed high-dimensional feature space and overlays the resulting labels onto the 2D t-SNE map to guard against 2D projection distortion.

**Louvain-specific options:**

| Control | Allowed Values / Range | Default | Purpose |
| :--- | :--- | :--- | :--- |
| **`K neighbors`** (`knn_clusters`) | `2–2,048` | `25` | Nearest neighbors searched when constructing the KNN graph (a common starting heuristic is roughly the square root of sample count *N*). |
| **`Best cluster`** (`pickBestClusterMethod`) | `Modularity`, `Silhouette`, `Overall`, `SIMON` | `Modularity` | Criterion choosing the winning resolution: graph **`Modularity`**, average **`Silhouette`**, **`Overall`** (combines modularity, silhouette, Davies–Bouldin, and Calinski–Harabasz indices), or **`SIMON`** supervised predictability validation across 6 learners (`rf`, `ranger`, `rpart`, `glmnet`, `naive_bayes`, `lda`). |
| **`Resolution increments`** | Multi-select: `0.01, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5` | `0.05, 0.1, 0.2, 0.4` | Resolution grid step sizes evaluated during Louvain optimization (smaller steps inspect finer splits). |
| **`Minimum modularity`** | Multi-select: `0.4, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9` | `0.4, 0.6, 0.8` | Thresholds required to accept community divisions. |
| **`Target clusters range`** | `1–64` (min to max) | `3` to `6` | Preferred minimum and maximum cluster counts during candidate selection. |
| **`Selected Columns (SIMON)`** | Column multi-select | Empty *(all active)* | Shown only when **`Best cluster`** is set to **`SIMON`**. Restricts features evaluated during cluster cross-validation. |
| **`Weights`** (`AUROC`, `Modularity`, `Silhouette`) | Each `0.00–1.00` (step `0.05`; must sum to `1.00`) | `1.00 / 0.00 / 0.00` | Shown only when **`Best cluster`** is **`SIMON`**. Multi-objective composite weights with a live `Sum:` badge and one-click **`Balance`** auto-normalizer. |

**Hierarchical, Mclust & Density options:**

- **`epsQuantile`** (`0–1`, step `0.05`, default `0.9`) — KNN-distance quantile setting the DBSCAN neighborhood density radius (`eps`). Lower values mark more sparse points as outliers.
- **`Exclude outliers`** (switch, default **On**; `Hierarchical` and `Mclust`) — Excludes DBSCAN-flagged sparse outliers prior to fitting clusters.
- **`Cluster groups`** (`clustGroups`, `2–128`, default `3`; `Hierarchical` and `Mclust`) — Target number of clusters.
{% endtab %}

{% tab title="Column Selection" %}
- **`Columns`:** Choose specific numeric features to embed (leaving this empty uses all eligible numeric columns minus excluded columns). Inline action icons let you download column metadata as Excel or open the **Selected Column Details** bottom drawer displaying unique counts, numeric status, zero-variance flags, `< 10%` unique flags, and missingness percentage.
- **`First (n) columns`:** Numeric cutoff (`2–50,000`, step `10`, default `50,000`) capping how many leading columns are considered when no explicit subset is selected.
- **`Exclude Columns`:** Explicitly drop sample IDs, timestamps, or leakage columns from the run.
- **`Grouping variable`:** One or more categorical columns (`< 10%` unique values, `≥ 2` levels) used solely to color embedding views. **Excluded** from the t-SNE distance computation.
- **`Color variable`:** One or more continuous numeric columns used to draw continuous gradient overlays on the t-SNE map. Automatically **included** in the selected feature set.
{% endtab %}

{% tab title="Preprocessing & Heatmap" %}
- **Preprocessing (`PreprocessControls`):** Conflict-guarded transform selector plus five one-click assay presets — **`CyTOF`** (`asinh5, zv, nzv, pareto`), **`Flow`** (`asinh150, zv, nzv, pareto`), **`Cytokine / Titer`** (`log2_lod, zv, center, scale`), **`Compositional`** (`clr, zv, center, scale`), and **`Standard`** (`center, scale`). See [Side panel](../side-panel.md).
- **`Remove NA?`:** Drops rows containing missing (`NA`) values before running t-SNE (default **On**). Disable only when an imputation step such as `medianImpute`, `bagImpute`, or `knnImpute` is selected above.
- **`Dataset analysis type`:** Switches the [Dataset Analysis](dataset-analysis.md) rendering between **`Heatmap`** *(default)* and **`Clustered Hierarchical Analysis`** (adds row and column dendrograms).
- **`Grouped display`:** Aggregates and row-scales mean feature values per cluster (default **On**) instead of drawing every individual row.
- **`Remove outliers downstream`:** Shown for `Hierarchical`, `Mclust`, and `Density` (default **On**); omits outlier cluster `100` rows from the cluster heatmap and exported ML dataset.
- **`Sort column`** *(when `Heatmap` is chosen)*: Ordering column for heatmap layout (default `pandora_cluster`).
- **`Cluster linkage` & `Cluster ordering`** *(when `Clustered Hierarchical Analysis` is chosen)*: Agglomerative linkage (`ward.D2` default) and canonical dendrogram leaf ordering rule (`1–6`).
{% endtab %}
{% endtabs %}

## Related Pages

- [t-SNE plot(s)](t-sne-plot-s.md) — Explore interactive scatter layouts, dynamic grouping/color tabs, and lasso selection.
- [Clustered t-SNE analysis](clustered-t-sne-analysis.md) — Review silhouette/modularity scores, feature means, and fold-change plots.
- [Cluster markers](cluster-markers.md) — Inspect statistically ranked one-vs-rest biomarkers (shared with UMAP).
- [Dataset analysis](dataset-analysis.md) — Visualize cluster signatures as heatmaps and hand clustered data off to SIMON.
- [UMAP](../umap.md) — Auto-tuned 2D unsupervised and supervised metric-learning alternative with a side-by-side comparison table (PCA vs. t-SNE vs. UMAP).
- [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md) — Cohort bio-inspector workflow available directly on t-SNE plots.
