---
icon: object-group
description: Inspect algorithmically discovered t-SNE clusters, quality metrics (space, silhouette, modularity), feature means, fold changes, and SIMON handoff.
---

# Clustered t-SNE analysis

The **`Clustered t-SNE analysis`** tab displays algorithmic community detection or clustering applied according to your **Clustering Settings** in the [t-SNE side panel](README.md) (`Louvain` [default], `Hierarchical`, `Mclust`, or `Density` / DBSCAN), evaluated in either **`2D Embedding`** space *(default for t-SNE)* or **`High-dim Features`** space.

<figure><img src="../../../.gitbook/assets/discovery-tsne-clustered.png" alt="Clustered t-SNE analysis tab on the Yale IMPACT COVID-19 dataset showing Louvain clustering in 2D Embedding space with 3 clusters, average silhouette 0.51, modularity 0.9444, Analyze Clusters in SIMON and Download Clustered CSV buttons, and Clusters, Features, and FoldChange tabs"><figcaption><p><strong>Clustered t-SNE analysis</strong> tab using <strong>Louvain</strong> clustering on the Yale IMPACT COVID-19 flow cytometry dataset (223 samples). The summary strip displays <code>Space: 2D Embedding</code>, <code>Clusters: 3</code>, <code>Avg. silhouette: 0.51</code>, and <code>Modularity: 0.9444</code> alongside direct buttons to send clusters to SIMON or download the labeled CSV.</p></figcaption></figure>

## Quality Metrics Strip & Quick Actions

Directly beneath the top tab bar, PANDORA summarizes the active clustering solution with compact status tags and two export actions:

| Badge / Button | Meaning & Interpretation |
| :--- | :--- |
| **Algorithm summary** | Reports the active clustering method (for example, *Clustered t-SNE plot using **Louvain** clustering.*). |
| **`Space:` badge** | Displays **`2D Embedding`** or **`High-dim Features`**, matching the `Clustering Space` option used to assign clusters (note that embeddings always render in 2D regardless of where clustering was computed). |
| **`Clusters:` badge** | Total number of discovered clusters (excluding none unless `Exclude outliers` dropped sparse rows; when DBSCAN-flagged noise points are retained, they receive cluster ID `100` / **`Outlier (100)`**). |
| **`Avg. silhouette:` badge** | Mean silhouette width across clustered samples (`−1` to `+1`). Values closer to **`+1`** indicate compact, well-separated clusters; values near **`0`** indicate boundary overlap; negative values suggest samples sit closer to a neighboring cluster than their assigned cluster. Note that silhouette widths computed on `2D Embedding` coordinates are typically numerically higher than those computed in `High-dim Features` space. |
| **`Modularity:` badge** | Graph community modularity shown when using `Louvain` (for example `0.9444` above). Higher modularity indicates substantially denser intra-cluster neighbor connections than expected in a comparable randomized graph. |
| **`Analyze Clusters in SIMON`** | Saves the dataset with the appended `pandora_cluster` assignment column to your workspace and launches [Start analysis (SIMON AutoML)](../../predictive/simon/README.md) with `pandora_cluster` pre-targeted so you can train supervised signatures distinguishing the discovered clusters. |
| **`Download Clustered CSV`** | Downloads the full dataset with the assigned `pandora_cluster` column straight to your computer for offline statistical analysis or plotting. |

{% hint style="info" %}
**Interpreting models trained on discovered clusters:** When you click **`Analyze Clusters in SIMON`**, cross-validated accuracy measures how predictably your features reconstruct the unsupervised `pandora_cluster` partition — useful for ranking concise multi-marker signatures and comparing models, *not* as an independent hypothesis test against a held-out clinical outcome.
{% endhint %}

## Vertical Sub-Tabs

Use the three right-hand vertical tabs to move from the spatial map to cluster-level feature summaries:

{% tabs %}
{% tab title="Clusters" %}
Shows the 2D t-SNE embedding colored by assigned cluster label (`Color by: Cluster` by default).

- **`Interactive` mode *(default)*:** Supports hover tooltips, pan/zoom, instant recoloring via **`Color by`** (for example toggling between `Cluster` and a clinical label such as `sex` to inspect alignment), **`Box Lasso`** and **`Polygon Lasso`** subgroup inspection (see [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md)), plus **`Export PNG`**, **`SVG`**, and **`+ Pin`**.
- **`Publication` & `Split` modes:** Renders the server-generated ggplot2 plot (`Clustered t-SNE (<method>)`) styled by the **`R Style`** drawer, including cluster labels (with per-cluster counts where rendered) and optional vector SVG export.
- Compare the **`Clusters`** map visually against known metadata tabs in [t-SNE plot(s)](t-sne-plot-s.md) and test whether switching `Clustering Space` to **`High-dim Features`** recovers consistent communities.
{% endtab %}

{% tab title="Features" %}
Renders **`Cluster Feature Means`** — a grouped summary bar chart comparing the average value of analyzed numeric features inside each discovered cluster (computed on the active dataset scale, reflecting any preprocessing or scaling enabled in **Preprocessing & Heatmap**).

- **X-axis:** Discovered cluster IDs (`1`, `2`, `3`, …).
- **Y-axis:** Mean value of each feature within that cluster; matching colors trace the same feature across clusters.
- **How to read it:** Scan across clusters for features whose bar height rises sharply in one group and drops in the others — those candidate markers help distinguish subpopulations before formal significance ranking in [Cluster markers](cluster-markers.md).
- Use the `PlotViewer` toolbar to zoom, download **PNG** / **SVG**, or click **`+ Pin`** for the [Publication Figure Pack](../../../general/figure-pack.md).
{% endtab %}

{% tab title="FoldChange" %}
Renders **`Cluster Feature Fold Change (Separated)`** — a horizontal view highlighting each feature's relative enrichment or depletion across the discovered clusters.

- **Y-axis:** Identified cluster labels.
- **X-axis:** Relative fold-change / shift magnitude (positive values extending **right** mark features elevated in that cluster relative to baseline; negative values extending **left** mark features depleted in that cluster).
- **How to read it:** Longer excursions from zero flag the strongest candidate up- and down-regulated markers defining each cluster's biological identity.
- Export as **PNG** / **SVG** or pin directly to the [Publication Figure Pack](../../../general/figure-pack.md).
{% endtab %}
{% endtabs %}

## Next Steps

- Quantify per-cluster statistical significance (`Wilcoxon p`, `BH FDR`, and `Kruskal FDR`) in [Cluster markers](cluster-markers.md).
- Inspect row-scaled cluster signatures on the main matrix in [Dataset analysis](dataset-analysis.md).
- Compare cluster stability against auto-tuned [UMAP](../umap.md) (`Clustered UMAP`, which defaults Louvain to **`High-dim Features`** space).
