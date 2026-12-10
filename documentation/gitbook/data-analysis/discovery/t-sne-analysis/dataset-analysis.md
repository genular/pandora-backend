---
icon: table-cells
description: Visualize row-scaled cluster-average feature signatures in the t-SNE Dataset Analysis heatmap and export or route clustered CSVs to SIMON AutoML.
---

# Dataset analysis

The **`Dataset Analysis`** tab maps cluster IDs discovered in [Clustered t-SNE analysis](clustered-t-sne-analysis.md) (`pandora_cluster`) back onto the original numeric feature matrix, displaying **`Heatmap of Clustered t-SNE on Main Data`**. By default, feature intensities are averaged per cluster and **row-scaled** (diverging blue–yellow–red scale centered near `0`) so distinct biomarker blocks pop out across `pandora_cluster` columns even when raw features span different units.

<figure><img src="../../../.gitbook/assets/discovery-tsne-heatmap.png" alt="Dataset Analysis tab showing Heatmap of Clustered t-SNE on Main Data scaled across pandora_cluster columns 1, 2, and 3 with the Dataset Actions dropdown, Zoom, PNG, SVG, and + Pin buttons"><figcaption><p><strong>Heatmap of Clustered t-SNE on Main Data</strong> on the Yale IMPACT COVID-19 dataset, contrasting row-scaled mean immune and clinical features across discovered <code>pandora_cluster</code> groups <code>1</code>, <code>2</code>, and <code>3</code>. Warm red blocks highlight features enriched relative to the cross-cluster average; cool blue blocks indicate depletion.</p></figcaption></figure>

## Toolbar & Dataset Actions

Every `PlotViewer` control sits along the top-right edge of the heatmap card:

| Control | Action |
| :--- | :--- |
| **`Dataset Actions`** → **`Analyze Clusters in SIMON`** | Saves the clustered dataset (with the appended `pandora_cluster` column) to your workspace and opens [Start analysis (SIMON AutoML)](../../predictive/simon/README.md) with `pandora_cluster` ready as the prediction target. |
| **`Dataset Actions`** → **`Start ML analysis (Quick)`** | Opens the **`Select columns for machine learning`** dialog showing the columns of the exported clustered dataset so you can explicitly include or exclude predictors (leaving `pandora_cluster` untouched as the automatic outcome) before proceeding to SIMON. |
| **`Dataset Actions`** → **`Download CSV`** | Exports the dataset with assigned `pandora_cluster` labels locally (`<dataset>_tsne_export.csv`). |
| **`Dataset Actions`** → **`Save to workspace`** | Persists the labeled clustered table (`<dataset>_tsne_clustered`) directly in your PANDORA Workspace for reuse across Discovery tabs or future modeling runs without re-running t-SNE. |
| **`Zoom`** | Opens an interactive fullscreen lightbox view — helpful for inspecting dense row labels on wide cytokine, proteomics, or gene panels. |
| **`PNG`** | Downloads the rendered raster heatmap image. |
| **`SVG`** | Downloads the scalable vector heatmap for figure layout and editing (shown whenever SVG output is produced). |
| **`+ Pin`** | Pins the heatmap into the [Publication Figure Pack](../../../general/figure-pack.md) alongside auto-generated reproducibility metadata. |

## Side-Panel Heatmap Options

Customize how the heatmap is aggregated and ordered inside the **Preprocessing & Heatmap** accordion of the left [side panel](README.md), then click **`Plot image`**:

- **`Dataset analysis type`:**
  - **`Heatmap`** *(default)* — Renders the ordered cluster matrix sorted by **`Sort column`** (default **`pandora_cluster`**).
  - **`Clustered Hierarchical Analysis`** — Adds **row and column dendrograms** to cluster co-regulated features and group the t-SNE clusters with the most similar overall profiles. Exposes **`Cluster linkage`** (`ward.D2` default, plus `single`, `complete`, `average`, `mcquitty`, `median`, `centroid`, `ward.D`) and **`Cluster ordering`** (canonical dendrogram leaf orderings `1–6`).
- **`Grouped display`** *(default **On**)* — Plots one aggregated, row-scaled column per cluster (showing mean feature levels across `pandora_cluster`). Disable to inspect ungrouped individual sample rows/columns instead.
- **`Remove outliers downstream`** *(default **On**; shown for `Hierarchical`, `Mclust`, and `Density`)* — Excludes DBSCAN-flagged sparse outlier rows (cluster `100`) from both the heatmap rendering and exported ML datasets.

## Reading Cluster Signatures

1. **Scan vertically by cluster column:** Consecutive red rows inside a single column identify that cluster's core positive signature (for example, in the screenshot above, `pandora_cluster` `1` is enriched for `B_cells_of_Live_cells`, `T_cells_of_Live_cells`, `T_cell_number`, `NK_cells_of_Live_cells`, and `HLA_neg_DR_pos` subsets while depleted in `clinical_score` and neutrophil populations).
2. **Compare horizontally across columns:** Contrasting color gradients across `1`, `2`, and `3` reveal whether a marker uniquely separates one subgroup or follows a gradual progression across states.
3. **Confirm quantitatively:** Pair visual inspection of scaled means here with p-values, medians, and full CSV rankings inside [Cluster markers](cluster-markers.md).

{% hint style="tip" %}
**Using UMAP instead?** The [UMAP](../umap.md) workbench includes the exact equivalent **`Dataset Analysis`** tab (`Heatmap of Clustered UMAP on Main Data`) with `Dataset Actions` (`Analyze Clusters in SIMON`, `Download Clustered CSV`, and `Save Clustered CSV to Workspace`), `Zoom`, `PNG`, `SVG`, and `+ Pin`.
{% endhint %}
