---
description: "Align repeated donor visits, visualize trajectory ribbons, test paired shifts, and export ML-ready delta CSVs."
icon: chart-line-up
---

# Longitudinal trajectories

The **Longitudinal Paired-Delta Workbench** (`LongitudinalDeltaWorkbench`) transforms repeated-measures tables — where the same donor, patient, or animal appears across multiple timepoints — into donor-aligned trajectory plots, paired hypothesis tests, and leak-safe delta CSV datasets ready for supervised modeling.

## Where to open it

You can launch the exact same workbench from two places in PANDORA:

1. **Stage 1 — Data Discovery:** Open [Data overview](data-overview.md) and either click the **Longitudinal Trajectories** sub-tab or click the **Longitudinal Δ** shortcut button on the right side of the workbench toolbar. If a `Grouping variable` is already set in Overview, it pre-fills **Outcome / Grouping**.
2. **Stage 2 — Predictive Modeling (SIMON):** Inside [Start analysis (SIMON AutoML)](../predictive/simon/README.md), selecting a `Timepoint / Visit Column (Longitudinal)` reveals a helper strip with **Build Paired Δ-Features / Inspect Trajectories**, which opens `LongitudinalDeltaWorkbench` inside a wide modal (`1120 px`) and can switch the setup directly onto the newly saved delta CSV.

## Aligning visits & selecting options

As soon as you choose both **Subject / Donor ID** and **Timepoint / Visit** (PANDORA guards against picking the same column for both), the workbench inspects the file and shows a live summary pill in the header (`totalDonors donors · pairedEstimate paired`, plus `· N dup` when duplicate donor × visit rows exist).

Visit labels are sorted automatically in **natural numeric-aware order** (`stringr::str_sort(..., numeric = TRUE)`), so `Day0`, `Day1`, `Day7`, `Day14`, and `Day28` stay in true chronological sequence instead of alphabetical order (`Day0`, `Day1`, `Day14`, `Day28`, `Day7`).

<figure><img src="../../.gitbook/assets/discovery-longitudinal-controls.png" alt="Longitudinal Paired-Delta Workbench setup card displaying Subject/Donor ID, Timepoint/Visit, Baseline T0, multi-select Target Timepoints Tk, optional Outcome/Grouping, Output Layout toggle, five Transform pills, Duplicates selector, Advanced Options button, and export actions"><figcaption><p>Configuration card for the Longitudinal Paired-Delta Workbench, supporting natural-sorted visit levels, five paired transformations, duplicate collapse, and non-destructive CSV export.</p></figcaption></figure>

### Core fields

| Field | Required | Behavior |
| :--- | :---: | :--- |
| **Subject / Donor ID** | Yes | Unique biological entity identifier (e.g., `donor_id`, `subject_id`, `patient_id`). Dropdown displays each column's unique count. |
| **Timepoint / Visit** | Yes | Visit label column (e.g., `Day0`, `Day7`, `Day28`, `V0`, `V1`). Sorted naturally with numeric awareness. |
| **Baseline (T0)** | Yes | Reference pre-treatment or baseline visit level against which contrasts are computed. |
| **Target Timepoints (Tk)** | Yes | Multi-select of one or more post-baseline visits (excludes the chosen `T0`). For `Per-Donor Slope`, the total count of selected levels (`T0` + selected `Tk`) must be at least **Minimum Timepoints for Slope**. |
| **Outcome / Grouping** | Optional | Stratifies trajectories into colored cohort medians and IQR ribbons (leave blank for a single-cohort summary). If an outcome varies across visits for a donor in wide or slope layout, PANDORA assigns the first non-`NA` target timepoint value (falling back to baseline) and emits a warning. |
| **Output Layout** | — | Choose **1 Row / Donor** (`wide_per_donor`, default) or **Long Post-Baseline Δ** (`long_delta`). Disabled when **Transform** is `Per-Donor Slope`, which always produces one row per donor. |
| **Duplicates** | — | Strategy to collapse multiple rows sharing the same `(donor, timepoint)` pair before differencing: **Mean** (default), **Median**, or **First**. |

### Output layouts & generated column names

| Layout | Row grain | Exported column structure | Best for |
| :--- | :--- | :--- | :--- |
| **1 Row / Donor** (`wide_per_donor`) | One row per paired donor (no repeated subjects) | `<subject>`, optional `<outcome>` & carried metadata, optional `<feature>__base_<T0>` (for `Baseline + Δ`), and `<feature>__<tag>_<Tk>_vs_<T0>` for every target visit `Tk` (where `<tag>` is `delta`, `log2fc`, or `pct`). In `slope` mode, writes `<subject>`, `n_timepoints`, metadata, and `<feature>__slope`. | **SIMON AutoML** training (eliminates repeated-donor leakage across CV folds and lets models combine multiple visit kinetics per participant). |
| **Long Post-Baseline Δ** (`long_delta`) | One row per observed `(donor, target_timepoint)` pair | `<subject>`, `baseline_timepoint`, `target_timepoint`, `contrast` (`<Tk>_vs_<T0>`), optional `<outcome>` & carried metadata, optional `<feature>__base`, and `<feature>__<tag>`. | Faceted multi-visit plotting, longitudinal exploration, or downstream mixed-effects analysis in R/Python. |

### The 5 longitudinal transforms

| Transform label | Internal key | Formula / definition | Notes & edge cases |
| :--- | :--- | :--- | :--- |
| **Δ = Tk − T0** | `diff` | `Tk − T0` | Default. Safe for signed, centered, z-scored, or already `log₂`-transformed measurements. |
| **log₂ Fold-Rise** | `log2_fc` | `log₂((Tk + c) / (T0 + c))` | Suited to non-negative antibody titers, cytokines, and intensities. Features containing **any negative value** are skipped automatically (counted in `featuresSkippedNegative` with a warning banner; use `diff` for signed inputs). Pseudocount `c` is applied only to features containing zeros. |
| **% Change** | `pct_change` | `100 × (Tk − T0) / max(\|T0\|, 0.5 × min_nonzero)` | Expresses shift relative to baseline magnitude. When any baseline entry is zero or near-zero, the denominator is clamped to half the smallest non-zero absolute value in that feature and a warning is raised. |
| **Baseline + Δ** | `both_baseline_and_delta` | Retains raw `T0` column(s) alongside `Tk − T0` | Ideal when vaccine/treatment responses depend strongly on starting baseline state (pre-existing immunity or baseline disease severity). |
| **Per-Donor Slope** | `slope` | Ordinary least-squares (OLS) slope per donor across selected visits | Extracts numeric time offsets from visit labels (e.g., `Day0 → 0`, `Day28 → 28`). Requires at least **Minimum Timepoints for Slope** distinct non-missing visits per donor (`default: 3`, configurable `2–10`). Always outputs 1 row per donor. |

### Advanced Options popover

Click **Advanced Options** (displays an active override badge `(N)` when modified from defaults; includes **Reset** and **Done**) to configure:

* **Numeric Feature Subset:** Restrict transformation to chosen numeric columns. Leave empty to auto-detect all numeric columns (excluding `Subject`, `Timepoint`, `Outcome`, and carried metadata).
* **Carry Metadata Columns:** Retain static donor covariates (such as age, sex, or batch/site) in the exported CSV. If a carried column varies over time in wide or slope layout, PANDORA keeps the baseline value (falling back to the first non-`NA` target visit) and displays a warning.
* **Zero Pseudocount (log₂ FC):** Controls the offset `c` added to non-negative features that contain at least one exact zero:
  * **Auto (0.5 × min positive)** (`auto_half_min`, default) — computes `0.5 × min(x > 0)` independently per feature (falling back to the numeric pseudocount value if a column has no strictly positive entries).
  * **Fixed value** (`fixed`) — user-supplied positive constant (`min: 0.000001`, default `1`, step `0.5`, precision `4`).
* **Minimum Timepoints for Slope (2–10):** Shown only when `Per-Donor Slope` is active (default `3`). Donors with fewer observed timepoints are dropped and counted in the summary card.
* **Numeric Time Map (optional override):** Shown only in `Per-Donor Slope` mode to map non-numeric labels (such as `Pre`, `Acute`, `Convalescent`) or override auto-parsed numeric timestamps. If any selected label lacks a detectable number and has no manual mapping, an amber hint prompts you to fill it before running.

## Preview KPIs & trajectory plot

Click **Preview Trajectories** to run the alignment without writing any file yet. Four KPI cards summarize cohort retention immediately above any analytical warnings:

1. **Total Donors** — Unique donors detected (sub-label: total input rows).
2. **Paired Complete** — Donors retained with baseline and qualifying target observations (sub-label: `% of total donors`).
3. **Features Transformed** — Count of transformed numeric features out of total numeric inputs (appends `(N neg skipped)` whenever `log₂ Fold-Rise` skips negative-valued columns).
4. **Duplicates Collapsed / Dropped** — Count of duplicate `(donor, visit)` pairs aggregated alongside excluded donors, with a breakdown sub-label (for example `No donors excluded`, `N no T0`, `N no Tk`, or `N < min visits` for slope mode).

<figure><img src="../../.gitbook/assets/discovery-longitudinal-trajectories.png" alt="Longitudinal trajectory preview showing four KPI cards, Interactive trajectory plot with bold group median lines, shaded Q25-Q75 IQR ribbons, thin individual donor curves toggle, SVG and Pin buttons, and Paired-Change Summary Statistics table"><figcaption><p>Interactive trajectory explorer overlays individual donor spaghetti curves with bold cohort medians and shaded Q25–Q75 interquartile ribbons above the sortable paired-change statistics table.</p></figcaption></figure>

### Interactive vs. Publication plot toolbar

* **Mode switch (`Interactive | Publication`):** View an interactive single-feature ECharts curve (with rich hover readouts and legend toggling) or switch to the server-rendered ASCII-safe `ggplot2` **Publication** multi-panel summary image.
* **Feature selector (Interactive):** Searchable dropdown switching smoothly among returned feature trajectories — or simply click any row in the statistics table below to jump straight to that feature.
* **Show individual donor curves (Interactive):** Toggle switch (default: **ON**) controlling thin per-donor spaghetti trajectories behind the **bold group median line** and **shaded Q25–Q75 IQR ribbon**.
* **SVG** and **+ Pin:** Download the currently displayed interactive or publication chart as a vector `.svg`, or pin it straight into the [Publication Figure Pack](../../general/figure-pack.md).

## Paired-Change Summary Statistics table

Below the plot, a searchable, paginated table (`15` rows per page, sorted by ascending `Wilcoxon q` by default) summarizes every `(feature, target visit)` contrast (or per-donor slope vs. `0`). Click any column header to sort or click any row to focus its curve in the chart above.

| Column | Description |
| :--- | :--- |
| **Feature** | Original measurement column name (highlighted when active in the trajectory plot). |
| **Target** | Target timepoint `Tk` (or slope contrast label). |
| **n Paired** | Number of donors with finite paired baseline and target values (`n` finite slopes in slope mode). |
| **Med T0 / Tk** | Unpaired-label display of median baseline value (`T0`) and median target value (`Tk`) across paired donors. |
| **Mean Δ** | Signed mean of the transformed paired changes (or per-donor slopes). |
| **Median Δ** | Signed median of the transformed paired changes, color-coded by direction. |
| **Cohen's dz** | Paired standardized effect size computed as `Mean Δ / SD(Δ)` (requires `n ≥ 2` and `SD > 0`). |
| **Paired-t p** | Two-sided one-sample Student's t-test p-value testing `H₀: mean(Δ) = 0`. |
| **Paired-t q** | Benjamini-Hochberg (BH) FDR-adjusted `Paired-t p` across all rows in the preview (highlighted when significant). |
| **Wilcoxon p** | Two-sided Wilcoxon signed-rank test p-value (`stats::wilcox.test(d, mu = 0, exact = FALSE)`). |
| **Wilcoxon q** | Benjamini-Hochberg (BH) FDR-adjusted `Wilcoxon p` across all rows in the preview (highlighted when significant). |

## Saving delta CSVs safely

Both save buttons are **strictly non-destructive** — your original longitudinal CSV remains untouched in Workspace — and every character cell and header written to disk is sanitized against spreadsheet CSV formula injection (`pandora_neutralize_csv_df()`, prefixing non-numeric text beginning with `=`, `+`, `-`, `@`, tab, or carriage return with a leading single quote `'`).

* **Save Δ-CSV to Workspace:** Materializes the configured delta table, uploads it into your [Workspace](../../general/workspace.md) folder, and displays a green confirmation banner with the new filename.
* **Save & Open in SIMON →:** Saves the delta CSV to Workspace, selects it as the active dataset (carrying your chosen `Outcome / Grouping` as the pending target column), and navigates directly into [Start analysis (SIMON AutoML)](../predictive/simon/README.md).
