---
description: "Audit missingness, inspect column distributions, and launch longitudinal trajectory analysis in Data overview."
icon: chart-candlestick
---

# Data overview

The **Data overview** tab (`overviewTab`) is the default landing stage in [Data Discovery](README.md). Use it to inspect row completeness, identify linked missingness patterns, check feature skewness or outliers by experimental group, and jump straight into paired repeated-measures modeling via [Longitudinal trajectories](longitudinal-trajectories.md).

## Dataset Overview Workbench & KPI strip

The top of the stage (`Dataset Overview Workbench`) displays four live KPI cards updated from column metadata and the active render:

1. **Total Rows** — Observation count, annotated with whether `Preprocess enabled` or `Raw values` is active.
2. **Total Columns** — Total columns in the CSV, noting either how many columns were profiled interactively or the active `First (n) columns` cutoff.
3. **Overall Missing %** — Dataset-wide missing rate (color-coded green `< 5%`, amber `5% – < 20%`, rose `≥ 20%`) along with the count of columns containing at least one `NA`.
4. **Complete Rows** *(switches to **Complete / High-Dim** when `p > 2n`)* — Count and percentage of rows with zero missing cells, plus the sample-to-feature ratio (`n/p`).

On the **Table Plot** and **Distribution Plot** sub-tabs, the unified action bar exposes:

* **`Interactive | Publication | Split`** — Toggle between interactive ECharts inspection, server-rendered R publication SVGs, or both side by side (desktop `≥ 960 px`).
* **`R Style`** — Opens the slide-over `Overview Publication R Style` drawer (`Theme`, `Color`, `Font size`, `Plot ratio`, and **Apply & Re-render**). See [R Style publication drawer](side-panel.md#r-style-publication-drawer).
* **`Refresh Interactive`** — Shown conditionally if an older cached render lacks interactive JSON data; forces a fresh backend payload.
* **`Longitudinal Δ`** — Shortcut button in the header bar that switches directly to the **Longitudinal Trajectories** sub-tab (passing your chosen `Grouping variable` as the initial `Outcome / Grouping` field).

## Side-panel controls

Configure **Data overview** inside the left **Column Selection** accordion (see [Side panel & preprocessing](side-panel.md) for shared picker details):

* **Columns:** Searchable multi-select for the variables to profile. Leaving this blank lets PANDORA pick automatically up to **First (n) columns**. Use the green icon beside the label to export column metadata to Excel, or click the rounded count badge (`N`) to open the bottom slide-up **Selected Column Details** drawer showing unique counts, numeric status, zero-variance (`zv`) flags, and missing-value percentages.
* **Grouping variable:** Optional categorical column with `2–15` unique levels. Colors the grouped interactive distributions and the publication pairwise distribution matrix; automatically excluded from preprocessing.
* **First (n) columns:** Fallback limit (`2–50,000`, step `10`, default `10`) used when **Columns** is empty.
* **Preprocess switch:** Quick toggle (default: **ON**) that applies `medianImpute`, `center`, and `scale` to numeric columns before plotting so heavily skewed or mixed-unit variables can be compared cleanly. Toggle **OFF** to verify raw measurement units, zeros, and extreme values.
* **Action buttons:** `Reset defaults`, raw R object export (`.Rdata`, once rendered), `Cancel` (while rendering), and `Plot image`.

{% hint style="tip" %}
The **first column** you place in **Columns** also acts as the sort key for the publication `tabplot` Table Plot. Picking an outcome, visit, or batch variable first makes missingness blocks concentrated in a single subgroup immediately visible.
{% endhint %}

## Sub-tabs

**Data overview** provides three nested sub-tabs: **Table Plot**, **Distribution Plot**, and **Longitudinal Trajectories**.

{% tabs %}
{% tab title="Table Plot" %}
Compare missingness quantitatively across profiled columns in **Interactive** mode, or view a sorted whole-table aggregate profile in **Publication** mode (or view both together in **Split** mode).

### Interactive — Missingness Profile

Renders a horizontal bar chart sorted by missing-value percentage, color-coded with three severity bands along the bottom key strip:

* **Green (`< 5%` missing):** Well-populated columns safe for routine modeling or light imputation.
* **Amber (`5% – < 20%` missing):** Moderate sparsity; confirm missingness is not tied to a single clinical group or batch before imputing.
* **Rose (`≥ 20%` missing):** Heavy missingness; consider dropping the feature or documenting imputation sensitivity.

An inline toolbar lets you flip directly between **Missingness** and **Distributions**, download the active view as a vector **SVG**, or click **+ Pin** to add it to the [Publication Figure Pack](../../general/figure-pack.md).

<figure><img src="../../.gitbook/assets/discovery-overview-missingness.png" alt="Interactive Missingness Profile bar chart inside the Dataset Overview Workbench showing KPI cards, Interactive/Publication/Split toggle, R Style and Longitudinal Delta buttons, and color-coded missing-value thresholds"><figcaption><p>Interactive Table Plot mode renders the sorted Missingness Profile with &lt; 5%, 5% – &lt; 20%, and ≥ 20% severity bands, vector SVG export, and one-click pinning.</p></figcaption></figure>

### Publication — `tabplot` Table Plot

Calls R's `tabplot::tableplot()` (guarded by a 120-second server timeout) to bin every row sorted by the leading column and stack miniature distribution summaries across all selected variables side by side. Missing observations appear distinctly within each column strip, helping reveal systematic block missingness or technical artifacts across large cohorts.
{% endtab %}

{% tab title="Distribution Plot" %}
Inspect univariate spread and class overlap interactively for any profiled column, or render a publication pairwise distribution matrix.

### Interactive — Distribution Explorer

Uses the unified ECharts toolbar with:

* **Column switcher:** Searchable dropdown tagging each profiled column as numeric (`num`) or categorical (`cat`).
* **Chart type toggle (numeric columns):** Switch seamlessly between **Boxplot** (grouped automatically when a `Grouping variable` is selected) and **Histogram** to expose skewness, multimodality, zero inflation, and extreme outliers. Categorical columns display category frequency counts.
* **Export actions:** Download vector **SVG** or click **+ Pin** to save the panel into the [Publication Figure Pack](../../general/figure-pack.md).

<figure><img src="../../.gitbook/assets/discovery-overview-distribution.png" alt="Interactive Distribution Explorer showing numeric feature switcher, Boxplot and Histogram toggle, grouped distribution view, and SVG or Pin controls"><figcaption><p>Interactive Distribution Explorer supports per-feature Boxplot and Histogram switching, grouping splits, hover quantiles, SVG download, and Figure Pack pinning.</p></figcaption></figure>

### Publication — Pairwise Distribution Matrix (`GGally::ggpairs`)

Generates a publication pairwise matrix displaying:

* **Lower triangle:** Pairwise scatterplots between numeric columns.
* **Diagonal:** Univariate density curves / marginal distributions (colored by `Grouping variable` when set).
* **Upper triangle:** Pairwise Pearson correlation coefficients.

{% hint style="info" %}
To keep panel matrices crisp and readable, the publication `ggpairs` matrix plots **up to 5 columns** (when more than 5 columns are selected, the last 5 are drawn) and automatically drops high-cardinality discrete columns (`> 15` unique levels). Use the interactive **Distribution Explorer** above or the [Correlation](correlation.md) tab when examining wider feature sets.
{% endhint %}
{% endtab %}

{% tab title="Longitudinal Trajectories" %}
The third sub-tab embeds the full **Longitudinal Paired-Delta Workbench** (`LongitudinalDeltaWorkbench`) directly inside Data overview — also reachable from the **Longitudinal Δ** button in the top workbench toolbar.

Use it whenever donors or subjects have repeated measurements across visits (for example `Day0`, `Day7`, `Day28`) to:

* Inspect individual donor spaghetti curves overlaid with bold group medians and shaded Q25–Q75 IQR ribbons.
* Compute paired `Δ = Tk − T0`, `log₂ Fold-Rise`, `% Change`, `Baseline + Δ`, or `Per-Donor Slope` transformations with duplicate collapse and negative-value guards.
* Rank shifting biomarkers with paired t-tests, Wilcoxon signed-rank tests (both Benjamini-Hochberg FDR-adjusted), and `Cohen's dz`.
* Save a clean, non-destructive `1 Row / Donor` or `Long Post-Baseline Δ` CSV to Workspace or launch it straight into SIMON AutoML.

Read the complete walkthrough on the dedicated [Longitudinal trajectories](longitudinal-trajectories.md) page.
{% endtab %}
{% endtabs %}
