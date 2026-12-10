---
icon: diagram-project
description: Compute auto-tuned 2D unsupervised and supervised metric-learning UMAP embeddings with train/test projection, clustering, marker tables, and heatmaps.
---

# UMAP

Use the **UMAP (Uniform Manifold Approximation and Projection)** workbench to build fast, non-linear **2D** embeddings that preserve **local sample neighborhoods** while typically retaining more **global manifold continuity** than t-SNE. PANDORA runs `uwot::umap()` across two modes within a single request:

- **Unsupervised UMAP (`Main Plot`):** Always computed using strictly the eligible non-constant numeric features (all categorical **Grouping variables** are excluded from the embedding calculation).
- **Supervised metric-learning UMAP (per-group tabs):** Whenever you pick one or more categorical **Grouping variables** (`< 10%` unique values, `≥ 2` distinct levels), PANDORA fits an additional supervised UMAP embedding (`target_weight = 0.5`) for each selected grouping column, guiding the neighborhood graph with class labels while hiding any other grouping columns (`includeOtherGroups = false`).
- **Optional leak-free train/test projection:** With at least one **Grouping variable** selected, lowering **`Partition split (%)`** below `100%` (under **Preprocessing & Split**, range `50–100%`, step `5`) fits preprocessing transforms, optional internal PCA, and `uwot::umap()` **strictly on the Training split** and projects held-out Testing samples onto the frozen manifold using `uwot::umap_transform()`. This lets you visually verify whether supervised class separation generalizes to unseen observations rather than memorizing training labels.

{% hint style="info" %}
**Server-side auto-tuned UMAP hyperparameters (no manual embedding sliders):** PANDORA executes `uwot::umap()` with **automatic, dataset-scaled parameters** on the server — there are intentionally **no** manual `n_neighbors`, `min_dist`, or distance `metric` sliders in the UI. Before calling `uwot::umap(..., pca = NULL)` (which avoids double PCA), PANDORA also applies an internal PCA step (`stats::prcomp`, skipping double scaling if `scale`, `range`, or `pareto` was already applied in preprocessing) whenever both sample count *n* and feature count *p* exceed the internal target `25`, strictly capping retained components to `min(25, max(2, min(p, n − 1)))` — bounded safely below `min(n, p)`.
{% endhint %}

### Automatic `uwot::umap()` Parameter Schedule

All UMAP runs use fixed 2D output (`n_components = 2`), cosine distance (`metric = "cosine"`), batch optimization (`batch = TRUE`), deterministic seeding (default seed `1337`), and a 120-second timeout per fit:

| Parameter | Automatic Rule (by Sample Count *n*) |
| :--- | :--- |
| **`n_neighbors`** | `30` (*n* < 1,000) · `40` (1,000 ≤ *n* < 10,000) · `min(50, round(sqrt(n) / 2))` (*n* ≥ 10,000), clamped to `[2, min(100, n − 1)]`. |
| **`min_dist`** | `0.01` (*n* < 1,000) · `0.05` (1,000 ≤ *n* < 10,000) · `0.1` (*n* ≥ 10,000). |
| **`spread`** | `1.0` (*n* < 10,000) · `1.2` (*n* ≥ 10,000). |
| **`metric`** | `"cosine"` (fixed). |
| **`init`** | `"pca"` when *n* > 50 and *p* ≥ 2; otherwise `"random"`. |
| **`learning_rate`** | `1.5` (*n* < 5,000) · `2.0` (5,000 ≤ *n* < 50,000) · `2.5` (*n* ≥ 50,000). |
| **`nn_method` / `n_epochs`** | `"nndescent"` with `750` epochs (*n* ≤ 10,000) · `"annoy"` with `200` epochs (*n* > 10,000); `n_trees` clamped to `[10, 50]`. |
| **`target_weight`** | `0.5` on supervised grouping-variable tabs (`y = NULL` on unsupervised `Main Plot`). |

<figure><img src="../../.gitbook/assets/discovery-umap-interactive.png" alt="UMAP Embedding Workbench in default Interactive mode showing 223 samples from the Yale IMPACT COVID-19 dataset colored by Cluster with Main Plot and sex tabs on the right"><figcaption><p><strong>UMAP Embedding Workbench</strong> on the Yale IMPACT COVID-19 dataset (223 samples) in default <code>Interactive</code> mode. Right-hand vertical tabs switch between the unsupervised <code>Main Plot</code> and supervised metric-learning tabs generated for each selected <code>Grouping variable</code> (here <code>sex</code>).</p></figcaption></figure>

## Side-Panel Configuration & Clustering Controls

The left side panel pairs PANDORA's collapsible Smart Guide (see [Side panel](side-panel.md)) with four accordions — **`Column Selection`**, **`Clustering Settings`**, **`Preprocessing & Split`**, and **`Dataset Analysis`** — plus bottom actions for **`Reset defaults`**, **`Download`** (saves the full `.Rdata` object), **`Plot image`**, and **`Cancel`**:

1. **`Column Selection`:**
   - **`Columns`**, **`First (n) columns`** (`2–50,000`, default `50,000`), and **`Exclude Columns`** (with an inline Excel column-metadata download button).
   - **`Grouping variable`:** Optional categorical column(s) (`< 10%` unique values, `≥ 2` levels) creating supervised metric-learning UMAP tabs and unlocking **`Partition split (%)`**.
   - **`Color variable`:** Optional continuous numeric column(s) exposed for scatter coloring (automatically included in the selected features).
2. **`Clustering Settings`:** Uses the same four algorithms and options as [t-SNE analysis](t-sne-analysis/README.md), with UMAP-tuned defaults emphasizing high-dimensional graph clustering:
   - **`Clustering algorithm` (`clusterType`):** **`KNN graph and Louvain`** (`Louvain`, *default*), **`Hierarchical clustering`** (`Hierarchical`, 8 linkages, `ward.D2` default), **`Mclust`** (Gaussian finite mixtures), and **`Density-based clustering`** (`Density` / DBSCAN).
   - **`Clustering Space` (`clusterSpace`):** Defaults to **`High-dim Features`** (`high_dim`) for `Louvain` (clustering on the standardized feature / PCA matrix rather than the distorted 2D layout) and switches its default automatically to **`2D Embedding`** (`embedding_2d`) when you choose `Hierarchical`, `Mclust`, or `Density` (you can override either option manually at any time).
   - **Louvain controls:** **`K neighbors`** (`2–2,048`, default **`30`**), **`Best cluster`** (`Modularity` [default], `Silhouette`, `Overall`, or `SIMON`), **`Resolution increments`** (`0.01–0.5`, default `0.05, 0.1, 0.2, 0.4`), **`Minimum modularity`** (`0.4–0.9`, default `0.4, 0.6, 0.8`), and **`Target clusters range`** (`1–64`, default `3` to `6`). When **`Best cluster`** is set to **`SIMON`**, configure **`Selected Columns (SIMON)`** and composite **`Weights`** summing to `1.00` (UMAP default: **`AUROC: 0.50`**, **`Modularity: 0.30`**, **`Silhouette: 0.20`**, with a one-click **`Balance`** button).
   - **Hierarchical, Mclust & Density controls:** **`epsQuantile`** (`0–1`, step `0.05`, default `0.9`), plus **`Exclude outliers`** (default **On**) and **`Cluster groups`** (`2–128`, default `3`) for `Hierarchical` and `Mclust`.
3. **`Preprocessing & Split`:**
   - Conflict-guarded preprocessing multi-select and 5 assay presets (`CyTOF`, `Flow`, `Cytokine / Titer`, `Compositional`, `Standard`). When `Partition split (%) < 100%`, preprocessing parameters are fit **strictly on Training rows**.
   - **`Remove NA`** switch (default **On**; UMAP requires zero remaining `NA` values — either drop rows or select an imputation transform).
   - **`Partition split (%)`** slider (`50–100%`, step `5`, default **`100%`**; enabled only when a **Grouping variable** is selected).
4. **`Dataset Analysis`:** **`Dataset analysis type`** (`Heatmap` [default] or `Clustered Hierarchical Analysis`), **`Grouped display`** (default **On**), **`Remove outliers downstream`** (default **On** for `Hierarchical`, `Mclust`, and `Density`), **`Sort column`** (default `pandora_cluster`), and **`Cluster linkage`** / **`Cluster ordering`** when hierarchical clustering mode is selected.

Click **`R Style`** in the workbench header bar to configure static ggplot2 publication aesthetics (**Theme** default `theme_bw`, **Color** palette default `Set1`, **Legend position**, **Font size**, **Point size**, **Ratio**, **Plot size**) and click **`Apply & Re-render`**.

## Output Sub-Tabs

The **UMAP Embedding Workbench** opens in **`Interactive`** mode by default (with **`Publication`** and **`Split`** toggles in the header) and organizes outputs into four sub-tabs:

{% tabs %}
{% tab title="UMAP" %}
Houses the primary embedding plots with right-hand vertical tabs for **`Main Plot`** (unsupervised) and one tab per selected **`Grouping variable`** (supervised metric learning, accompanied by split summary text when `Partition split (%) < 100%`).

- **`Interactive` mode *(default)*:** Uses `InteractiveScatter` with the **`Color by`** selector, **`Pan / Hover`**, **`Box Lasso`**, **`Polygon Lasso`**, **`Reset Zoom`**, **`Export PNG`**, **`SVG`**, and **`+ Pin`**. Drag a box or polygon lasso over any cluster or gradient tail to run **Cohort A vs. Rest** or **Dual Lasso (Cohort A vs. Cohort B)** enrichment testing and launch 1-click **Express AutoML** — see [Interactive scatter, lasso & Express AutoML](interactive-scatter-and-lasso.md).
- **`Publication` & `Split` modes:** When **`Partition split (%)`** is below `100%` on a supervised tab, PANDORA displays **both** **`<Group> — Training`** and **`<Group> — Testing`** projection panels (side by side in `Publication`, stacked in the right pane in `Split`) so you can judge generalization to held-out rows visually.
{% endtab %}

{% tab title="Clustered UMAP" %}
Visualizes algorithmic cluster assignments overlaid on the unsupervised 2D UMAP layout. The header strip reports the active algorithm, **`Space`** badge (`High-dim Features` or `2D Embedding`), **`Clusters`**, **`Avg. silhouette`**, and **`Modularity`**, alongside direct buttons for **`Analyze Clusters in SIMON`** (routes to [Start analysis (SIMON AutoML)](../predictive/simon/README.md) with `pandora_cluster`) and **`Download Clustered CSV`**.

Three right-hand vertical sub-tabs mirror [Clustered t-SNE analysis](t-sne-analysis/clustered-t-sne-analysis.md):

1. **`Clusters`** — 2D UMAP colored by cluster assignment (`Interactive | Publication | Split`, with full lasso cohort inspection).
2. **`Features`** — `Cluster Feature Means` summary bar plot comparing average feature values per cluster.
3. **`FoldChange`** — `Cluster Feature Fold Change (Separated)` view highlighting enriched (right) and depleted (left) features across clusters.

<figure><img src="../../.gitbook/assets/discovery-umap-clustered.png" alt="Clustered UMAP sub-tab showing Louvain clustering in High-dim Features space on the Yale IMPACT COVID-19 dataset with 3 clusters, average silhouette 0.1817, and modularity 0.7811"><figcaption><p><strong>Clustered UMAP</strong> tab using default <strong>Louvain</strong> clustering in <strong><code>High-dim Features</code></strong> space (223 samples, <code>Clusters: 3</code>, <code>Avg. silhouette: 0.1817</code>, <code>Modularity: 0.7811</code>). Because silhouette width here is measured on the full high-dimensional space rather than 2D projection coordinates, it is naturally lower than a 2D-space silhouette even when graph community modularity (<code>0.7811</code>) confirms strong cluster structure.</p></figcaption></figure>
{% endtab %}

{% tab title="Cluster Markers" %}
Displays the shared **`ClusterMarkersPanel`** with one-vs-rest Wilcoxon rank-sum testing (`BH FDR`), omnibus Kruskal–Wallis testing (`Kruskal FDR`), live search, cluster/direction/`FDR < 0.05` filters, the balanced 500-row interactive cap notice with full uncapped **`Download Markers CSV`** export (`<dataset>_umap_markers.csv`), and the **`Top Cluster Marker Heatmap`**.

See the complete guide in [Cluster markers](t-sne-analysis/cluster-markers.md).
{% endtab %}

{% tab title="Dataset Analysis" %}
Renders **`Heatmap of Clustered UMAP on Main Data`** showing aggregated, row-scaled feature profiles across `pandora_cluster` columns, complete with **`Zoom`**, **`PNG`**, **`SVG`**, **`+ Pin`** to the [Publication Figure Pack](../../general/figure-pack.md), and the **`Dataset Actions`** menu:

- **`Analyze Clusters in SIMON`** — Saves the labeled dataset and opens [Start analysis (SIMON AutoML)](../predictive/simon/README.md) targeting `pandora_cluster`.
- **`Download Clustered CSV`** — Downloads the full table with the appended `pandora_cluster` column.
- **`Save Clustered CSV to Workspace`** — Writes a reusable clustered CSV file directly into your PANDORA Workspace.

For heatmap reading tips and hierarchical dendrogram options, see [Dataset analysis](t-sne-analysis/dataset-analysis.md).
{% endtab %}
{% endtabs %}

## PCA vs. t-SNE vs. UMAP — When to Use Each

| Dimension | [PCA / MCA](pca-analysis.md) | [t-SNE](t-sne-analysis/README.md) | UMAP |
| :--- | :--- | :--- | :--- |
| **Transformation** | Linear orthogonal decomposition (`FactoMineR::PCA` / `MCA`; no FAMD). | Non-linear probabilistic neighbor embedding (fixed 2D Barnes-Hut `Rtsne`). | Non-linear manifold approximation (fixed 2D `uwot::umap()`, cosine metric). |
| **Structure preserved** | Global variance and linear correlation geometry. | Fine local neighborhoods and tight cluster islands. | Local neighborhoods with better retention of broader global trajectories. |
| **Axis interpretability** | Direct: each axis reports `% of variance` explained and exact variable loadings / `cos²`. | None (`t-SNE 1` / `t-SNE 2` have arbitrary units; inter-cluster gaps are not metric distances). | None (`UMAP 1` / `UMAP 2` have arbitrary units; relative topology is more informative than raw distances). |
| **Supervised & holdout projection** | Unsupervised (grouping variables color points / ellipses only). | Unsupervised (grouping variables color points only; no out-of-sample projection). | Unsupervised `Main Plot` **plus** per-group supervised metric learning and leak-free `Partition split (%)` holdout projection (`umap_transform`). |
| **Embedding parameters in UI** | PC X/Y axis pickers (`PC1–PC10`), `PCA` vs. `MCA`. | `Auto-tune` toggle, `Theta`, `Maximum Iterations`, `Perplexity`, `Exaggeration Factor`, `Learning Rate (Eta)`. | Auto-tuned server-side with internal PCA cap `< min(n, p)` (no manual `n_neighbors`/`min_dist`/`metric` sliders). |
| **Default Louvain clustering space** | N/A (supports interactive lasso cohort selection on [Individuals](pca-analysis/individuals.md)). | `2D Embedding` (`High-dim Features` optional). | `High-dim Features` (`2D Embedding` optional). |
| **Best use cases** | QC, outlier leverage, feature loadings, and [batch variance auditing (PVCA / PERMANOVA)](pca-analysis/batch-variance-audit.md). | Separating discrete local subpopulations (e.g., immune subsets in flow/CyTOF panels). | Large cohorts, continuous developmental/progression trajectories, high-dimensional Louvain discovery, and supervised split checks. |
| **Primary watch-out** | Misses curved or complex non-linear subpopulations. | Sensitive to perplexity; empty gaps between clusters can be misleading. | Supervised UMAP with `Partition split = 100%` can visually exaggerate class separation — lower the split below `100%` or validate formally in [SIMON AutoML](../predictive/simon/README.md). |

## Related Pages

- [Data Discovery overview](README.md) & [Side panel](side-panel.md) — Smart Guide, shared preprocessing presets, and export behavior.
- [Interactive scatter, lasso & Express AutoML](interactive-scatter-and-lasso.md) — Cohort enrichment testing and 1-click AutoML from lassoed points.
- [Cluster markers](t-sne-analysis/cluster-markers.md) — Shared differential marker testing table and CSV export guide.
- [t-SNE analysis](t-sne-analysis/README.md) & [PCA analysis](pca-analysis.md) — Complementary linear and non-linear embeddings.
- [Batch & Variance Audit (PVCA)](pca-analysis/batch-variance-audit.md) — Quantify and inspect batch effects before interpreting clusters.
- [AI Assistant & Live Console](../../general/ai-assistant-and-console.md) — Attach visible UMAP plots for interactive interpretation.
