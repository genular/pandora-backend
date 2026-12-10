---
icon: users
description: Explore individual sample scores, interactive biplots, lasso cohort selection, cos² representation quality, and individual contributions in PCA and MCA.
---

# Individuals

The **Individuals** sub-tab displays principal component results for individual samples (observations / rows) across both **PCA** (`FactoMineR::PCA` for continuous numeric features) and **MCA** (`FactoMineR::MCA` for categorical features). PANDORA supports PCA and MCA only (Factor Analysis of Mixed Data, FAMD, is not included).

Use this view to locate sample subgroups, inspect potential outliers, overlay variable loading vectors onto sample coordinates, evaluate how reliably each sample is projected onto the chosen axes (`cos²`), and send lasso-selected cohorts directly into differential testing or Express AutoML.

## Workbench View Modes & Styling

The **PCA Analysis Workbench** header opens in **`Interactive`** mode by default and provides three display states across the scatter views (`All individuals`, `Grouped`, `Biplot`, and `Contribution map`):

| Control | Purpose |
| :--- | :--- |
| **`Interactive`** *(default)* | Renders the live ECharts scatter plot with hover tooltips, pan/zoom, instant **`Color by`** switching, optional loading vectors, and lasso cohort selection. |
| **`Publication`** | Displays the static, server-rendered R (`factoextra` / `ggplot2`) figure with optional confidence/concentration ellipses and shaded feature arrows. |
| **`Split`** | Places `Interactive` and `Publication` panes side by side (automatically hidden on viewports narrower than 960 px). |
| **`R Style`** | Opens the right-hand slide-over drawer to adjust publication **Theme**, **Color** palette, **Font size**, **Point size**, **Label size**, **Ellipse alpha**, **Ratio**, **Plot size**, and the **Show confidence ellipses** toggle. Click **`Apply & Re-render`** inside the drawer to update server-rendered outputs. |
| **`Batch & PVCA`** | Shortcut button that jumps straight to the [Batch & Variance Audit (PVCA)](batch-variance-audit.md) sub-tab. |
| **`Re-render`** | Forces a fresh server computation, bypassing the local plot cache. |

Inside every interactive scatter pane, the toolbar lets you:

- Change coloring instantly with the **`Color by`** selector (for example `cos2`, `contrib`, or any selected metadata grouping variable) without re-running R.
- Toggle **`Show Loadings`** to overlay normalized variable loading vectors onto the live sample scatter plot.
- Switch pointer modes between **`Pan / Hover`**, **`Box Lasso`**, and **`Polygon Lasso`**, or restore the viewport with **`Reset Zoom`**. Dragging a lasso launches the cohort inspector (single-cohort **Cohort A vs. Rest** or dual-lasso **Cohort A vs. Cohort B** enrichment tests, effect-size / volcano chart, metadata enrichment, and 1-click **Express AutoML**) — see [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md).
- Export or collect graphics using **`Export PNG`**, **`SVG`**, or **`+ Pin`** to save the panel into the [Publication Figure Pack](../../../general/figure-pack.md).

<figure><img src="../../../.gitbook/assets/discovery-pca-individuals-interactive.png" alt="PCA Individuals factor map in default Interactive mode showing 223 samples colored by cos² with the Show Loadings toggle, Pan/Hover, Box Lasso, Polygon Lasso, and export toolbar"><figcaption><p><strong>Individuals factor map — All individuals</strong> in default <code>Interactive</code> mode (223 samples from the Yale IMPACT COVID-19 dataset, colored by <code>cos²</code> on Dim 1 vs. Dim 2). The toolbar provides the <code>Show Loadings</code> switch, lasso selection tools, PNG/SVG export, and <code>+ Pin</code> for Figure Pack.</p></figcaption></figure>

## Individuals Sub-Tabs

The left-hand vertical navigation rail inside **Individuals** organizes sample-level plots into three sections: **Individuals factor map**, **Quality of representation**, and **Contributions of individuals to PCs**.

{% tabs %}
{% tab title="Individuals factor map" %}
The factor map positions every sample row according to its principal component coordinates on the X and Y axes chosen under **PCA Settings** in the [side panel](../side-panel.md) (PC1 vs. PC2 by default; selectable across retained components up to PC10). Samples lying close together share similar overall profiles across the plotted axes, while samples far from the origin exhibit stronger variation along those dimensions.

Three top-level sub-tabs are available:

1. **All individuals** *(default)* — Colors every sample by its summed **quality of representation (`cos²`)** across the two displayed components (`Color by: cos2`). High-`cos²` samples (brighter yellow in the default viridis scale) are accurately represented in this 2D plane; low-`cos²` samples (dark purple) vary mostly along higher dimensions.
2. **Grouped** — Enabled when one or more categorical **Grouping variables** are chosen in the side panel, generating a right-hand tab for each grouping column. Points are colored by group membership to reveal whether experimental conditions, phenotypes, or batch labels separate cleanly.
   - In **`Publication`** and **`Split`** modes, enabling **Show confidence ellipses** inside the **`R Style`** drawer overlays group ellipses (adjusted via **Ellipse alpha**).
   - **Concentration ellipses** illustrate the general dispersion of individual points within a group (assuming approximate multivariate normality), whereas **confidence ellipses** summarize uncertainty around the group *mean* — well-separated confidence ellipses suggest distinct group centroids along the plotted components.
3. **Biplot** — Also generates a right-hand tab for each selected **Grouping variable**, pairing grouped individual coordinates with variable loadings so you can evaluate *why* sample groups separate:
   - In **`Interactive`** mode, the scatter initializes with points colored by the active grouping factor (`sex` in the example below). Turn on the **`Show Loadings`** switch above the toolbar to project normalized feature loading vectors directly onto the interactive canvas while retaining full hover and lasso inspection.
   - In **`Publication`** and **`Split`** modes, PANDORA draws the grouped `factoextra` biplot overlaying variable arrows shaded by contribution (alongside optional group ellipses).
   - **Combined reading:** Sample clusters positioned in the same direction as a long variable arrow tend to have elevated values for that variable; clusters positioned opposite the arrow tend to have lower values. Compare closely with the [Variables](variables.md) correlation circle to verify individual feature correlations (`cos²`).

<figure><img src="../../../.gitbook/assets/discovery-pca-individuals-biplot.png" alt="PCA Individuals Biplot sub-tab grouped by sex in Interactive mode showing 223 colored points and the Show Loadings switch for overlaying feature vectors"><figcaption><p><strong>Individuals factor map — Biplot</strong> sub-tab for the <code>sex</code> grouping variable (223 samples). Toggle <strong>Show Loadings</strong> on to overlay feature vectors directly inside <code>Interactive</code> mode, or switch to <code>Publication</code> / <code>Split</code> to inspect the static contribution-shaded R biplot with optional ellipses.</p></figcaption></figure>
{% endtab %}

{% tab title="Quality of representation (cos²)" %}
The squared cosine (`cos²`) quantifies how faithfully each individual sample is represented by a given component (or pair of components). For any single sample, `cos²` equals the squared coordinate divided by the squared Euclidean distance from the origin, and the values across **all** components sum to `1`.

Two `PlotViewer` views are provided (each with zoom, PNG/SVG download, and `+ Pin`):

1. **Correlation plot** (*Individuals Quality of Representation (cos² matrix)*) — A dot-matrix plot listing individual samples along one axis and principal components along the other. Larger, more intensely shaded circles mark the specific dimensions that capture most of each sample's variance.
2. **Bar plot** (*Individuals cos² Bar Plot*) — Displays each individual's cumulative `cos²` summed across the displayed components (for example Dim 1 + Dim 2), ordered from highest to lowest.
   - **Tall bars (high total `cos²`):** Sample positions on the 2D factor map are reliable; these samples usually sit farther from the origin.
   - **Short bars (low total `cos²`):** Most of the sample's variance resides in later components (such as PC3 or PC4). Switch the displayed PC X/Y axes in **PCA Settings** before drawing conclusions about closely spaced origin-adjacent points.
{% endtab %}

{% tab title="Contributions of individuals to PCs" %}
Contribution scores measure the **percentage of variance** on each principal component explained by each individual sample (summing to 100% per component across all *n* samples). Reviewing contributions distinguishes broad biological gradients driven by whole cohorts from axes tilted by a handful of extreme outliers.

Three inner sub-tabs are provided:

1. **Correlation plot** (*Individual Contributions Matrix (%)*) — Dot matrix displaying each sample's percentage contribution to every retained dimension separately, pinpointing which rows pull individual axes such as PC1 versus PC2.
2. **Bar plot** (*Top Individual Contributions Bar Plot*) — Highlights the **top 10 individuals** contributing the most to the currently displayed pair of dimensions. A dashed reference line marks the uniform expected contribution (`100 / n`%) that would occur if every sample influenced the axes equally; bars substantially above that line warrant outlier or data-quality review.
3. **Contribution map** (*Individuals Factor Map (by Contribution)*) — Displays the sample scatter plot with **`Color by: contrib`** active by default, supporting **`Interactive`**, **`Publication`**, and **`Split`** modes. Samples that are both far from the origin *and* brightly colored exert the strongest leverage on axis orientation. Use **`Box Lasso`** or **`Polygon Lasso`** to inspect which features separate high-leverage samples from the rest of the cohort.
{% endtab %}
{% endtabs %}

{% hint style="tip" %}
If a single technical artifact or suspected batch separates samples dramatically on PC1–PC2, switch to [Batch & Variance Audit (PVCA)](batch-variance-audit.md) to quantify variance explained by plate, batch, or metadata factors before filtering samples or modeling.
{% endhint %}

## Related Pages

- [PCA analysis overview](../pca-analysis.md) — Selecting PCA vs. MCA, PC axes, preprocessing, and column filters.
- [Bartlett's sphericity](bartletts-sphericity.md) & [Eigenvalues / Variances](eigenvalues-variances.md) — Suitability diagnostics and scree cutoff selection.
- [Variables](variables.md) — Correlation circles, variable `cos²`, and top loadings per dimension.
- [PCA Output](pca-output.md) — Console summary tables, row-index alignment, and `.Rdata` / `CSV` exports.
- [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md) — Full guide to lasso enrichment testing and launching quick models from selected points.
