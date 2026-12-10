---
icon: list-check
description: Rank, filter, and export one-vs-rest Wilcoxon BH-FDR and omnibus Kruskal-Wallis differential markers shared by t-SNE and UMAP clustering.
---

# Cluster markers

The **`Cluster Markers`** tab runs automated **one-vs-rest differential abundance / expression testing** for every discovered cluster and renders an interactive, sortable, filterable biomarker table followed by a **`Top Cluster Marker Heatmap`**.

{% hint style="info" %}
**Shared across t-SNE and UMAP:** Both [t-SNE analysis](README.md) (`Cluster Markers`) and [UMAP](../umap.md) (`Cluster Markers`) use the exact same `ClusterMarkersPanel` component and backend statistical routine. Everything documented on this page applies identically to both tabs.
{% endhint %}

<figure><img src="../../../.gitbook/assets/discovery-tsne-markers.png" alt="Cluster Markers tab powered by ClusterMarkersPanel on the Yale IMPACT COVID-19 dataset showing summary tags (3 clusters, 50 features tested, 109 significant at FDR < 0.05, 150 / 150 shown), search and filter toolbar, Download Markers CSV button, and sortable one-vs-rest marker table"><figcaption><p><strong>Cluster Markers</strong> table on the Yale IMPACT COVID-19 flow cytometry dataset (3 Louvain clusters × 50 numeric features = 150 rows, with 109 meeting <code>BH FDR &lt; 0.05</code>). Example rows show <code>T_cells_of_Live_cells</code> (<code>↑ Up</code>) and <code>clinical_score</code> (<code>↓ Down</code>) distinguishing Cluster 1 while elevated <code>clinical_score</code> and <code>age</code> enrich Cluster 2.</p></figcaption></figure>

## Statistical Testing Method

Whenever clustering discovers **at least 2 clusters** across **at least 4 valid rows**, PANDORA evaluates every numeric analyzed feature on the clustered dataset matrix:

1. **One-vs-rest Wilcoxon rank-sum test:** For each cluster *c* and each numeric feature, finite sample values inside cluster *c* (`Cl`) are compared against all remaining finite samples outside cluster *c* (`Rest`) via a two-sided asymptotic Mann–Whitney / Wilcoxon rank-sum test (`stats::wilcox.test(..., exact = FALSE)`).
2. **Benjamini–Hochberg FDR (`BH FDR`):** All finite pairwise one-vs-rest Wilcoxon p-values across the entire cluster × feature grid are adjusted together using Benjamini–Hochberg false-discovery-rate control.
3. **Omnibus Kruskal–Wallis FDR (`Kruskal FDR`):** Independently, each feature is tested once across *all* clusters simultaneously using `stats::kruskal.test()`, and those feature-level omnibus p-values are BH-adjusted across all tested features.
4. **Effect size (`log2FC`) & direction (`Dir`):**
   - `meanDiff = meanCluster − meanRest` determines direction: **`↑ Up`** when `meanDiff ≥ 0`, **`↓ Down`** when `meanDiff < 0`.
   - When **both** group means are non-negative (`meanCluster ≥ 0` and `meanRest ≥ 0`), `log2FC` is computed as `log₂((meanCluster + 1e-6) / (meanRest + 1e-6))`.
   - When **either** group mean is negative (for instance, after `center` / `scale` standardization, CLR transformation, or baseline delta calculation), `log2FC` gracefully reports the raw signed mean difference `meanCluster − meanRest` so directions and rankings stay well-defined without invalid logarithms (as visible in the centered flow cytometry values above).

## Summary Strip & Toolbar Controls

At the top of the panel, four pill tags summarize the complete differential run:

- **`Clusters:`** Number of clusters evaluated (e.g., `3`).
- **`Features tested:`** Count of numeric features tested (e.g., `50`).
- **`Significant (FDR < 0.05):`** Total cluster × feature rows in the **full** result table with `BH FDR < 0.05` (highlighted green when `> 0`).
- **`Showing:`** Returned UI row count out of the full tested row count (e.g., `150 / 150`).

Directly below the pills, the filter toolbar provides instant client-side narrowing (automatically resetting pagination to page 1 on any change):

| Control | Function |
| :--- | :--- |
| **`Search feature...`** | Clearable, case-insensitive substring search matching feature names. |
| **Cluster dropdown (`All clusters`)** | Restricts the table to a single cluster (`Cluster 1`, `Cluster 2`, …). When sparse outlier cluster `100` is present, it is labeled **`Outlier (100)`**. |
| **Direction dropdown (`All directions`)** | Filters to **`All directions`**, **`Up (↑)`** (enriched in cluster), or **`Down (↓)`** (depleted in cluster). |
| **`FDR < 0.05` toggle switch** | Hides all rows where `BH FDR ≥ 0.05` or `NA`. |
| **`Download Markers CSV`** | Exports the **complete, uncapped** marker table as `<dataset>_tsne_markers.csv` (or `<dataset>_umap_markers.csv`). |

## Table Columns

The table displays **25 rows per page**, defaults to ascending sort by **`BH FDR`**, supports custom click-to-sort on the first nine columns, and scrolls horizontally on narrower screens so all **10 columns** remain accessible:

| Column Header | Sortable | Description |
| :--- | :--- | :--- |
| **`Cluster`** | Yes | Cluster badge (`Cluster 1`, `Cluster 2`, …, or muted gray `Outlier (100)`). |
| **`Feature`** | Yes | Original decoded numeric feature name (hover truncated headers/cells for the full tooltip). |
| **`Dir`** | Yes | Direction pill: green **`↑ Up`** or red **`↓ Down`**. |
| **`log2FC`** | Yes | Base-2 fold change (with `1e-6` pseudocount) when both means are `≥ 0`, or signed `meanCluster − meanRest` when either mean is negative (rounded to 3 decimals in the table; 5 decimals in JSON/full precision in CSV). |
| **`Mean (Cl / Rest)`** | Yes *(by cluster mean)* | Arithmetic mean inside the cluster alongside the mean across all remaining samples. |
| **`Median (Cl / Rest)`** | Yes *(by cluster median)* | Median inside the cluster alongside the median across remaining samples (useful to spot skewed distributions or single-sample outliers driving the mean). |
| **`Wilcoxon p`** | Yes | Raw two-sided one-vs-rest Wilcoxon rank-sum p-value (floating-point zero underflows are displayed as `<1e-300`; values `< 0.001` use scientific notation). |
| **`BH FDR`** | Yes *(default ascending)* | Benjamini–Hochberg adjusted Wilcoxon p-value across all cluster × feature tests. Highlighted with a green tag when `< 0.05`. |
| **`Kruskal FDR`** | Yes | Benjamini–Hochberg adjusted omnibus Kruskal–Wallis p-value across all clusters for that feature. |
| **`n (Cl / Rest)`** | No | Counts of finite observations inside the cluster vs. all other clusters combined. |

{% hint style="warning" %}
**500-row interactive UI cap (full results in CSV):** On wide panels where `clusters × features > 500`, the backend caps the JSON table returned to the browser at **500 rows** using a **balanced per-cluster quota** (`floor(500 / nClusters)` top rows per cluster ranked by ascending `BH FDR`, ascending `Wilcoxon p`, and descending `abs(meanDiff)`, filling any remaining slots globally up to 500). When capped, the summary strip displays *"Top balanced subset shown; download CSV for all N rows."* Always click **`Download Markers CSV`** to retrieve **every** row — the exported CSV also includes the raw **`meanDiff`** and unadjusted **`kruskalPValue`** columns.
{% endhint %}

## Top Cluster Marker Heatmap

Scroll below the paginated table to view the **`Top Cluster Marker Heatmap`** rendered via `PlotViewer` (when available). It condenses the highest-ranked discriminating features into a single visual matrix with **Zoom**, **PNG**, **SVG** (when generated), and **`+ Pin`** to add the panel straight to your [Publication Figure Pack](../../../general/figure-pack.md).

## Practical Workflow Tips

- **Triangulate parametric and rank summaries:** Strong, reproducible markers show low **`BH FDR`**, low **`Kruskal FDR`**, a meaningful **`log2FC`**, *and* consistent separation in both **`Mean (Cl / Rest)`** and **`Median (Cl / Rest)`**.
- **Check cluster sample sizes (`n (Cl / Rest)`):** Very small micro-clusters or **`Outlier (100)`** rows can yield large fold shifts driven by only a handful of observations; verify their position using [Clustered t-SNE analysis](clustered-t-sne-analysis.md) or [UMAP](../umap.md).
- **Avoid double-dipping p-values:** Because the same feature matrix was used both to form clusters and to compute one-vs-rest Wilcoxon tests, `BH FDR` values are best interpreted as **ranking scores** for marker discovery rather than confirmatory population p-values.
- **Validate downstream in SIMON:** Filter to top up-regulated signatures to annotate biological cell types or patient endotypes, compare against the full overview heatmap in [Dataset analysis](dataset-analysis.md), and confirm predictive value on independent outcomes or external validation cohorts in [Start analysis (SIMON AutoML)](../../predictive/simon/README.md).
- **Inspect with the AI Assistant:** Switch to the [AI Assistant](../../../general/ai-assistant-and-console.md) (`Ctrl+Shift+A`) to synthesize biological patterns across visible plots or cross-check features against trained predictive models (`search_feature_across_models`).
