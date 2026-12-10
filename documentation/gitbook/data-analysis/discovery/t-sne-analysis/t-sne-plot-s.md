---
icon: bullseye
description: Explore interactive 2D Barnes-Hut t-SNE scatter plots, dynamic grouping and continuous color-by tabs, lasso cohort selection, and publication exports.
---

# t-SNE plot(s)

The **`t-SNE plot(s)`** tab is the default landing view after computing a 2D Barnes-Hut embedding in [t-SNE analysis](README.md). It renders the main sample map together with dynamic sub-tabs for every categorical **Grouping variable** and continuous **Color variable** configured in the side panel, opening in **`Interactive`** mode by default.

<figure><img src="../../../.gitbook/assets/discovery-tsne-interactive.png" alt="t-SNE plot(s) tab in default Interactive mode showing 223 embedded samples colored by Cluster with right-hand vertical tabs for Main plot and sex"><figcaption><p><strong>t-SNE plot(s)</strong> tab on the Yale IMPACT COVID-19 dataset (223 points) in default <code>Interactive</code> mode. Use the <code>Color by</code> menu to switch variables instantly, drag a box or polygon lasso to profile any subgroup, or click the right-hand vertical tabs (<code>Main plot</code>, <code>sex</code>) to jump directly to a preset grouping view.</p></figcaption></figure>

## Interactive Scatter Toolbar & Lasso Selection

In **`Interactive`** mode (powered by `InteractiveScatter`), you can explore individual samples without waiting for an R re-render:

- **`Color by` dropdown:** Recolors points live across discovered **`Cluster`** assignments, any selected categorical **Grouping variables**, or continuous numeric features (**Color variables**).
- **`Pan / Hover`:** Default inspection tool displaying per-sample hover tooltips and drag-to-pan navigation; scroll to zoom in on dense neighborhoods.
- **`Box Lasso` & `Polygon Lasso`:** Draw a rectangular or freehand selection directly around any island or transitional bridge in the 2D map to launch the **Biologically Grounded Cohort Inspector**. Run **Cohort A vs. Rest** or **Dual Lasso (Cohort A vs. Cohort B)** differential enrichment tests (Wilcoxon rank-sum or Welch t-test with BH-FDR, Cohen's *d*, and `log₂` fold change), inspect `Effect Bars` / `Mini Volcano` charts, review categorical metadata enrichment (χ² / Fisher's exact and Cramér's V), save a `Cluster_Selection` column, or kick off 1-click **Express AutoML**. See [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md) for the complete walkthrough.
- **`Reset Zoom`:** Restores the default full-embedding viewport.
- **`Export PNG` / `SVG` / `+ Pin`:** Save the active interactive canvas as PNG or scalable SVG, or click **`+ Pin`** to bundle the panel with metadata directly into the [Publication Figure Pack](../../../general/figure-pack.md).

## Dynamic Sub-Tabs (Main, Grouping & Color-by)

All tabs within **`t-SNE plot(s)`** share the exact same underlying 2D coordinates — selecting extra grouping or coloring columns overlays visual mappings without altering the plot layout (except noting that continuous `Color variables` are included in the input numeric feature matrix automatically if not already selected).

{% tabs %}
{% tab title="Main plot" %}
- **Always generated** as the first right-hand vertical tab (`Main plot`).
- Computed purely from the active numeric features (categorical **Grouping variables** are strictly excluded from the t-SNE distance calculation).
- In **`Interactive`** mode, opens colored by discovered cluster (when clustering succeeded) or default styling, ready for instant recoloring via **`Color by`** and lasso subgrouping.
- In **`Publication`** mode, renders the clean server-generated 2D embedding via `PlotViewer` with zoom, PNG, SVG (when available), and `+ Pin` controls.
{% endtab %}

{% tab title="Grouping variable tabs" %}
- Generates **one right-hand vertical tab per selected categorical `Grouping variable`** (for example `sex` in the screenshot above; eligible columns have `< 10%` unique values and `≥ 2` distinct levels).
- Selecting a grouping tab in **`Interactive`** or **`Split`** mode automatically pre-selects that column in **`Color by`**.
- In **`Publication`** mode, displays the ggplot2 scatter colored discretely by class using the **Color** palette and **Legend position** configured inside the **`R Style`** drawer.
- Use grouping tabs to check whether known experimental arms, disease severities, or potential technical batches align with naturally separated neighborhoods in the embedding.
{% endtab %}

{% tab title="Color variable overlays (colorby)" %}
- When you assign one or more continuous numeric columns under **`Color variable`** in **Column Selection**, PANDORA generates gradient-colored **`colorby`** plots for each continuous feature alongside `Main plot` and every grouping tab.
- **`Publication` mode:** Places the **`colorby`** columns as nested **left-hand vertical tabs** and renders the continuous-gradient plot **side by side** next to the corresponding main or categorical grouping plot so you can visually cross-reference expression gradients against phenotype labels.
- **`Split` mode:** Displays the interactive canvas on the left and nested top-bar **`colorby`** publication cards on the right.
- **`Interactive` mode:** Switch smoothly between continuous gradients directly from the **`Color by`** dropdown without changing sub-tabs.
- **Note on calculation:** Unlike categorical grouping columns, selected **Color variables** are included automatically among the numeric features entering t-SNE.
{% endtab %}
{% endtabs %}

## Publication & Split Exports

To prepare journal-ready static figures:

1. Switch the workbench header toggle from **`Interactive`** to **`Publication`** (or **`Split`** on wide screens ≥ 960 px to inspect both side by side).
2. Click **`R Style`** to adjust the ggplot2 **Theme**, colorblind-friendly **Color** palette, **Legend position**, **Font size**, **Point size**, **Ratio**, and **Plot size**, then click **`Apply & Re-render`**.
3. Use the `PlotViewer` toolbar above any rendered figure to download **PNG** or vector **SVG**, or click **`+ Pin`** to collect multiple panels in the [Publication Figure Pack](../../../general/figure-pack.md).

## Reading the Embedding & Reproducibility

- Look for coherent islands corresponding to candidate subpopulations, and verify whether known metadata categories mix evenly (expected when a factor has little global effect or after removing batch effects) or partition strictly into isolated pockets.
- Avoid inferring quantitative dissimilarity from the empty gap between distant islands; check [PCA Individuals](../pca-analysis/individuals.md) when global distances matter.
- Record the effective **`Perplexity`**, **`Exaggeration`**, **`Max iterations`**, **`Theta`**, and **`Eta`** tags shown immediately beneath the tab container whenever you report a figure or compare parameter sweeps.

## Next Steps

- Quantify automatically discovered communities in [Clustered t-SNE analysis](clustered-t-sne-analysis.md).
- Rank statistically enriched features per cluster in [Cluster markers](cluster-markers.md).
- Inspect cluster-level expression signatures in [Dataset analysis](dataset-analysis.md).
