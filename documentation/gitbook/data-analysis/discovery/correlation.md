---
description: "Quantify and visualize pairwise Pearson, Spearman, and Kendall correlations with significance and clustering."
icon: chart-bullet
---

# Correlation

Use the **Correlation** tab (`correlationTab`) to measure pairwise associations across numeric features, uncover co-regulated biomarker blocks, check statistical significance with Benjamini-Hochberg (BH) false discovery rate adjustment, and flag redundant collinear predictors before training machine learning models.

## Correlation Matrix Workbench & KPI strip

Four responsive KPI cards summarize the active correlation run across the top of the stage:

1. **Features Analyzed** — Number of numeric columns included (noting either `Manually selected` or the active `First (n) numeric cutoff`).
2. **Method** — Active coefficient (`Pearson`, `Spearman`, or `Kendall`) with the selected matrix order (`Order: original | AOE | FPC | hclust | alphabet`).
3. **Top |r| Pair** — Highest-magnitude off-diagonal correlation coefficient (color-coded rose for `|r| ≥ 0.7`, amber for `0.4 ≤ |r| < 0.7`, green for `< 0.4`) with both variable names underneath.
4. **Missing Handling** — Active R `cor(use = ...)` strategy alongside whether imputation is enabled or how many selected columns contain `NA` values.

Switch between **Interactive** (default), **Publication**, and **Split** views from the stage bar, and click **R Style** to customize publication `corrplot` aesthetics (see [Interactive view vs. Publication `corrplot`](#interactive-view-vs-publication-corrplot)).

## Side-panel setup

The left accordion groups controls into four sections (**Column Selection**, **Preprocessing**, **Correlation Settings**, and **Significance**):

### Column Selection & Preprocessing

* **Columns:** Pick numeric variables explicitly (non-numeric and zero-variance columns are disabled). Leave empty to auto-select up to **First (n) columns** (`2–10,000`, step `10`, default `100`). An inline warning banner appears whenever selected columns contain `NA` values and no imputation step is active.
* **Correlation Method:**
  * **Pearson** (`pearson`, default) — Measures **linear** association; most efficient for roughly symmetric continuous measurements without extreme outliers.
  * **Spearman** (`spearman`) — Rank-based monotonic association; recommended for right-skewed assays, antibody titers, or data with outliers.
  * **Kendall** (`kendall`) — Rank-concordance measure (`tau`); conservative and well-suited to small samples or many tied ranks.
* **Preprocessing:** Full conflict-guarded `PreprocessControls` multi-select with all 5 one-click Assay Presets. See [Side panel & preprocessing](side-panel.md).

### Missing-value handling (`NA Action`)

**NA Action** maps directly to the `use` argument of R's `stats::cor()`. PANDORA defaults to **`pairwise.complete.obs`** in the Correlation tab (while Smart Guide's suggested correlation shortcut also applies `pairwise.complete.obs`). Choose carefully when columns contain missing entries and no imputation step is selected:

| `NA Action` option | Exact R `cor()` behavior | When to use |
| :--- | :--- | :--- |
| `pairwise.complete.obs` *(default)* | Computes each variable pair `(i, j)` using **all rows where both `i` and `j` are non-missing**. Rows missing unrelated column `k` are preserved for `(i, j)`. | Best general default for biomedical cohorts with scattered missing entries. Note that the resulting matrix is not guaranteed to be strictly positive semi-definite. |
| `everything` | Uses every row without dropping missing values; **propagates `NA` into every output cell** whenever either variable `i` or `j` contains even a single `NA`. | Use when your matrix is complete (or imputed) and you want any stray `NA` to stay visibly flagged rather than silently omitted. |
| `all.obs` | Requires **zero `NA` values across the entire selected matrix**; aborts with an error if any missing entry is present. | Strict completeness check for pre-imputed or curated assay panels. |
| `complete.obs` | Performs **listwise (casewise) deletion** — drops every row containing an `NA` in *any* selected variable before computing all pairs; errors if zero complete rows remain. | Ensures every correlation cell is estimated on the exact same sample subset `n` (comparable across cells and positive semi-definite). |
| `na.or.complete` | Same **listwise deletion** as `complete.obs`, except it returns a matrix filled with `NA` instead of raising an error when no complete rows remain. | Automated exploration across sparse subsets where empty complete-case overlaps should fail gracefully. |

{% hint style="warning" %}
Do **not** confuse `everything` with `pairwise.complete.obs`. In R, `everything` does **not** perform pairwise deletion — a single missing observation in a feature blanks out its entire row and column in the correlation matrix with `NA`. Select `pairwise.complete.obs` (or add `medianImpute` under **Preprocessing**) whenever incomplete columns are included.
{% endhint %}

### Matrix ordering (`Reorder Correlation`)

* **Original** (`original`, default) — Preserves the column order from the dataset / selection.
* **Hierarchical clustering** (`hclust`) — Groups similarly correlated features into coherent diagonal blocks. Reveals two extra controls:
  * **Method** (9 `corrplot` linkage values): `complete` (default), `ward`, `ward.D`, `ward.D2`, `single`, `average`, `mcquitty`, `median`, and `centroid`.
  * **Number of Rectangles:** Draws cluster-boundary boxes (`min: 1`, default `3`) over the publication `corrplot` heatmap.
* **Angular order of the eigenvectors** (`AOE`) — Orders features smoothly by the angular orientation of the first two eigenvectors of the correlation matrix.
* **First principal component** (`FPC`) — Orders features along the first principal component axis.
* **Alphabetical** (`alphabet`) — Sorts feature labels alphabetically.

### Significance testing

Expand **Significance** to compute pairwise hypothesis tests alongside the correlation matrix:

* **Significance Test:** Enables p-value computation for each feature pair.
* **Significance Level:** Alpha threshold `α` (`0–1`, step `0.05`, default `0.05`). Pairs with `p > α` (or BH-adjusted `q > α`) are treated as non-significant.
* **Insignificant Action:** Controls how non-significant cells appear on the publication `corrplot`:
  * `pch` *(default)* — Overlays a cross (`×`) glyph over non-significant cells.
  * `p-value` — Prints the numeric p-value inside non-significant cells.
  * `blank` — Hides non-significant cells, leaving white space.
  * `n` — Displays all cells with no masking (no action).
* **p-value comparisons (BH):** Applies Benjamini-Hochberg false discovery rate adjustment across tested pairs. Always enable BH adjustment before interpreting individual hits in matrices with many features (for example, 20 variables yield 190 unique pairwise tests).

## Interactive view vs. Publication `corrplot`

{% tabs %}
{% tab title="Interactive matrix" %}
The default **Interactive** view (`DiscoveryInteractiveCharts`) draws a crisp ECharts correlation heatmap capped at **120 features** for smooth browser responsiveness. (Above 120 features, PANDORA displays a limit notice, automatically reveals the `Top Pairs` table, and switches the canvas gracefully to the publication `corrplot` view — or reduce **First (n) columns** to stay interactive.)

Key interactive controls:

* **Right vertical `visualMap` colorbar:** Maps correlations continuously from strong negative (`-1`, cool blue) through `0` (neutral) to strong positive (`+1`, warm red).
* **`Show r values` toggle:** Overlays rounded correlation coefficients directly inside heatmap cells (best for compact matrices of roughly `≤ 20` features).
* **Hover tooltip & clicked-pair inspector:** Hover any cell for an immediate readout; **click any cell** to pin its exact comparison strip beneath the canvas (`Feature A vs Feature B · r = … · p = … · q = …`, with **Clear**).
* **`Top Pairs (N)` explorer:** Click the button in the chart toolbar to toggle a compact ranked table of the strongest off-diagonal correlations ordered by `|r|` (`#`, `Feature A`, `Feature B`, signed `r`, plus `p-value` and `q-value` columns when significance testing is enabled). Clicking any row selects that pair in the readout strip.
* **SVG** and **+ Pin:** Export the interactive heatmap as a vector `.svg` or add it to the [Publication Figure Pack](../../general/figure-pack.md).

<figure><img src="../../.gitbook/assets/discovery-correlation-interactive.png" alt="Interactive ECharts correlation matrix heatmap with right vertical visualMap colorbar, Show r values toggle, Top Pairs button, SVG and Pin buttons, and clicked-pair statistics hint"><figcaption><p>Interactive correlation heatmap featuring a vertical visualMap scale, inline coefficient overlay toggle, Top Pairs ranking explorer, and click-to-inspect statistics.</p></figcaption></figure>
{% endtab %}

{% tab title="Publication corrplot" %}
The **Publication** view renders R's `corrplot` output as a vector **SVG** suitable for manuscripts. Open the slide-over **`R Style`** drawer (`Corrplot Publication R Style`) to customize layout and uncertainty overlays, then click **Apply & Re-render**:

* **Plot method** *(when Confidence Interval is OFF)*: `circle` (default), `square`, `ellipse`, `number`, `shade`, `color`, `pie`, or **`mixed`**. Choosing `mixed` reveals independent **Lower Method** and **Upper Method** dropdowns (for example, ellipses in the upper triangle paired with printed coefficients in the lower triangle).
* **Plot type** *(when Plot method is not `mixed`)*: `full` (complete square matrix, default), `upper` (upper triangle), or `lower` (lower triangle).
* **Text size:** Scales axis feature labels (`0.2–3.0`, step `0.2`, default `0.4`).
* **Confidence Interval:** Enables interval visualization around each correlation estimate:
  * **Confidence Level:** Interval coverage (`0–1`, step `0.05`, default `0.95` for 95% CIs).
  * **Plotting Method:** `square` (default), `circle`, or `rect`, encoding both lower and upper confidence bounds graphically within each matrix cell.
* **Significance & `hclust` overlays:** Reflects the **Significance** accordion (`pch` cross-hatching, printed `p-value`, `blank`, or `n`) and draws rectangular cluster borders when `Reorder Correlation` is set to `hclust`.

<figure><img src="../../.gitbook/assets/discovery-correlation-publication.png" alt="Publication R corrplot matrix with circle glyphs encoding correlation magnitude and direction, right-side color scale, and clustered variable ordering inside the Publication viewer"><figcaption><p>Publication corrplot view rendered to vector SVG from R, configurable via the R Style drawer for glyph encoding, mixed upper/lower triangles, confidence intervals, and p-value masking.</p></figcaption></figure>
{% endtab %}
{% endtabs %}

{% hint style="tip" %}
Pairs with `|r| > 0.85` signal strong collinearity. While regularized models (such as `glmnet`) handle correlated markers gracefully, collinear groups split permutation variable importance and inflate variance in unregularized linear models. Consider adding `corr` (cutoff `0.9`) under [Preprocessing](side-panel.md#active-transforms-16) or auditing collinearity during Stage 3 interpretation.
{% endhint %}
