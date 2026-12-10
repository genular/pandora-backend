---
description: "Interpret PCA/MCA variable correlation circles, cos² representation quality, percent contributions, and dimdesc."
icon: arrows-up-down-left-right
---

# Variables

The **Variables** sub-tab (`tab_variables`) inside [PCA & MCA analysis](../pca-analysis.md) connects the abstract principal components back to your original biomedical measurements. Use it to see which variables move together, how faithfully each marker is projected onto the chosen 2D plane (`X axis` vs. `Y axis`), which features contribute the largest share of variance to each component, and which correlations with `Dim.1` and `Dim.2` are statistically significant.

All graphics in this sub-tab respect the active **X axis** / **Y axis** selectors (`PC1`–`PC10`), use automatic `ggrepel` label placement when available to curb overlapping text, render to vector **SVG** (with **Zoom**, **PNG**, **SVG**, and **+ Pin** viewer actions), and work in both `PCA` (`fviz_pca_var`) and `MCA` (`fviz_mca_var`) modes.

## Reading the geometry at a glance

In a standardized `PCA` correlation circle, each original variable is drawn as an arrow radiating from the origin `(0, 0)` whose coordinates `(x, y)` equal its Pearson correlations with the displayed horizontal and vertical principal components:

* **Arrow length (distance from origin):** Equal to `sqrt(cos²)` on the displayed 2D plane. Arrows reaching close to the outer unit circle (radius `1`, `cos² → 1`) are **well represented** by these two PCs. Short arrows clustered near the origin (`cos² → 0`) carry most of their variance on *other* dimensions not currently plotted — avoid drawing strong conclusions about their relationships from this 2D view alone.
* **Angle between two long arrows:**
  * **Small acute angle (near `0°`, same quadrant/direction):** Strong **positive correlation** (`cos(0°) = +1`).
  * **Right angle (`≈ 90°`, perpendicular / orthogonal):** **Linearly uncorrelated** (`cos(90°) = 0`).
  * **Opposite directions (`≈ 180°`, across the origin):** Strong **negative correlation** (`cos(180°) = −1`).
* **Alignment with an axis:** Arrows lying horizontally near `+1` or `−1` drive the X-axis component strongly positively or negatively; vertical arrows drive the Y-axis component.

## Sub-tab visualizations & outputs

The **Variables** view contains three left-side sections (switching to top tabs on compact screens): **Correlation circle(s)**, **Quality of representation**, and **Contributions of variables to PCs** (which also houses **Dimension description**).

{% tabs %}
{% tab title="Correlation circle(s)" %}
Inspect the geometric layout of variables across two views:

1. **Correlation plot:** Plots variable arrows on the active axes colored continuously by quality of representation (`cos²`) along a teal → gold → orange-red gradient (`#00AFBB` → `#E7B800` → `#FC4E07`). Orange-red arrows near the rim are your highest-fidelity visual anchors; pale teal arrows near the center lie mostly outside the selected plane.
2. **Correlation plot clustered:** Runs k-means clustering (`kmeans(var$coord, centers = min(3, n_unique_var), nstart = 25)`) on variable coordinates to group features into **up to 3 clusters** colored with your chosen `R Style` ColorBrewer palette — useful for rapidly isolating opposing or orthogonal co-regulated biomarker programs.

<figure><img src="../../../.gitbook/assets/discovery-pca-variables-circle.png" alt="PCA Variables Correlation Circle colored by cos² quality of representation using teal, gold, and orange-red arrows inside the PCA Analysis Workbench"><figcaption><p>Variables correlation circle (cos²): arrow angles capture pairwise correlations while arrow length and warmer coloring denote stronger representation on the displayed principal components.</p></figcaption></figure>
{% endtab %}

{% tab title="Quality of representation (cos²)" %}
A variable's **squared cosine (`cos²`)** on dimension `i` is its squared coordinate (squared loading correlation in standardized PCA). Summing a variable's `cos²` across **all** extracted principal components equals **`1.0`**, so `cos²` on `(Dim X, Dim Y)` measures the exact fraction of that variable's variance preserved inside the 2D projection.

Two views are available:

1. **Correlation plot (`cos²` matrix):** A diverging `RdBu` `corrplot` dot matrix (`is.corr = FALSE`) showing each variable's `cos²` across individual dimensions side by side. When a dataset contains **more than 50 variables**, PANDORA caps the matrix to the **top 50 rows** scored by summed `cos²` on the first two dimensions (`Top 50 of N`) so labels stay legible.
2. **Bar plot (`Variables cos² Bar Plot`):** Flipped horizontal bar chart (`factoextra::fviz_cos2`) ranking variables by their summed `cos²` across the two currently selected axes (`X axis` + `Y axis`), automatically capped at the **top 30 variables** when more than 30 exist.

{% hint style="tip" %}
Use the `cos²` dot matrix whenever an important biomarker looks tiny near the origin of the `PC1` vs. `PC2` circle — scanning rightward quickly reveals whether that marker actually lives cleanly on `PC3`, `PC4`, or `PC5`.
{% endhint %}
{% endtab %}

{% tab title="Contributions to PCs (percent)" %}
A variable's **contribution (`contrib`)** measures the percentage of a given principal component's variance (`eigenvalue`) accounted for by that variable. Within any single dimension `i`, contributions sum to **`100%`**:

* `contrib(j, i) = 100 × cos²(j, i) / Σ cos²(·, i)`
* **Expected average contribution reference line (`100% / p`):** If all `p` active variables contributed uniformly to a component (or set of components), each would contribute exactly **`100% / p`**. For example, with `p = 20` variables, the uniform baseline is **`5.0%`**; with `p = 50` variables, it is **`2.0%`**. On the horizontal bar plot, `factoextra::fviz_contrib` draws a **dashed red reference line** at this expected threshold — variables extending beyond that line carry **above-average influence** on the displayed axes.

Three graphical views are provided:

1. **Correlation plot (`Variable Contributions Matrix (%)`):** Dot matrix displaying percentage contribution per variable across each dimension (capped at the **top 50 variables** when `p > 50`).
2. **Bar plot (`Top Variable Contributions Bar Plot`):** Flipped horizontal bar chart displaying the **top 10 contributing variables** combined across the selected `X axis` and `Y axis`, overlaid with the dashed red `100% / p` expected average cutoff line.
3. **Correlation Circle (by Contribution):** Draws the standard correlation circle with arrows colored continuously from teal (`#00AFBB`, lower contribution) through gold (`#E7B800`) to orange-red (`#FC4E07`, highest contribution) so direction, correlation structure, and axis weight read together.

<figure><img src="../../../.gitbook/assets/discovery-pca-variables-contrib.png" alt="Horizontal bar plot of top 10 contributing variables to the selected PCA dimensions with percentage contributions and dashed red reference line indicating the uniform expected threshold"><figcaption><p>Top Variable Contributions bar plot ranking the 10 strongest drivers across the active PC pair against the dashed red 100% / p expected average contribution reference line.</p></figcaption></figure>
{% endtab %}

{% tab title="Dimension description (dimdesc)" %}
Located as the fourth panel inside **Contributions of variables to PCs**, **Dimension description** runs `FactoMineR::dimdesc()` (significance threshold `proba = 0.05`) to test formally which original variables correlate significantly with the principal axes.

* **What it shows:** Monospace statistical tables for **Dimension 1 (`Dim.1`)** and **Dimension 2 (`Dim.2`)**, listing each significantly associated variable sorted by correlation p-value (rounded to 4 digits):
  * For quantitative variables (`PCA`), prints the Pearson correlation (`correlation`) with the component score and its exact two-sided `p.value` (showing both strong positive drivers at the top and strong negative drivers at the bottom).
  * For categorical variables (`MCA`), summarizes overall `R²` variance tests (`quali`) and per-category coordinates (`category`) significantly shifted from zero.
* **Accessing additional dimensions (`Dim.3`–`Dim.10`):** When you pick higher axes in **PCA Settings**, `dimdesc()` also computes descriptions for those selected axes. Click the red **Download** button in the side panel to save the `.Rdata` archive and inspect the `res.desc` list entries (`Dim.1`, `Dim.2`, and your selected axes) directly in R.
{% endtab %}
{% endtabs %}

## Next steps

* Combine variable direction with sample positions on the **Biplot** and lasso cohorts in [Individuals](individuals.md) (and see [Interactive scatter, lasso & Express AutoML](../interactive-scatter-and-lasso.md)).
* Check whether top-contributing variables on `PC1` or `PC2` track a technical batch/plate rather than biology in [Batch & variance audit (PVCA & ComBat)](batch-variance-audit.md).
* Save clean vector panels straight into your manuscript zip via the **+ Pin** button and [Publication Figure Pack](../../../general/figure-pack.md).
