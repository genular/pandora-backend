---
description: Non-parametric Significance Analysis of Microarrays (SAM) differential testing with live 0 ms Delta slider, FDR presets, four views, and CSV/Excel exports.
icon: wave-square
---

# SAM differential analysis

The **SAM** sub-tab runs **Significance Analysis of Microarrays** (`samr`) — a classic non-parametric permutation test tailored to correlated, high-dimensional omics and immunology matrices (Tusher, Tibshirani & Chu, 2001). Instead of assuming strict Gaussian variance across every analyte, SAM adds a small exchangeability fudge factor (`s₀`) to stabilize test statistics on low-variance features and estimates empirical **median** and **90th-percentile False Discovery Rates (FDR)** directly from label permutations.

Select any dataset split in Stage 3 **Step 1** (`Datasets`) to activate **SAM** — it does not require selecting a specific predictive model, making it a rigorous univariate companion to multivariate variable importance.

## Toolbar and advanced permutation parameters

* **Active contrast pill:** Displays the active comparison direction (e.g., positive vs. reference class) so `UP` (`d > 0`) and `DOWN` (`d < 0`) directions remain unambiguous.
* **`Response` type (all 6 supported modes):**
  1. `Two class unpaired` — default for binary case-vs-control comparisons.
  2. `Multiclass` — multi-group dispersion score (`d ≥ 0`; detects features differing across ≥ 3 classes, so the down-regulated card reports `N/A (Multiclass d ≥ 0)`).
  3. `Quantitative` — association with a continuous numeric outcome.
  4. `Survival` — right-censored time-to-event Cox score statistic.
  5. `One class` — tests whether feature means/medians depart from zero (useful on pre-computed paired `Δ = Tk − T0` matrices from [Longitudinal trajectories](../../discovery/longitudinal-trajectories.md)).
  6. `Pattern discovery` — unsupervised eigengene pattern association.
* **`Statistic` toggle:** Choose **`T-statistic`** (exchangeability-stabilized parametric numerator) or **`Wilcoxon`** (non-parametric rank test, more resilient to heavy outliers or skewed cytokine distributions).
* **Collapsible `Advanced` drawer:**
  * **`Permutations` (`nperms`, up to `2000`, step `25`):** Number of random permutations generating the expected null order statistics.
  * **`KNN Neighbors`:** Neighbor count used by `samr`'s internal missing-value imputer if any `NA` cells remain.
  * **`Median Center` (`No` | `Yes`):** Optionally median-centers each sample profile before scoring.
  * **`Random Seed` (`1–10000`):** Ensures deterministic, repeatable permutation thresholds.
  * **`Time Summary` (`Slope` | `Signed Area`):** Shown automatically for time-course response types to summarize each donor's longitudinal trajectory before testing.
* **Primary actions:**
  * **`Run Permutations`** *(switches to **`Cancel (<elapsed>)`** while executing)* — runs `samr` on the selected split and populates the full `delta_table` across all biomarkers.
  * **`Explain Top Hits in PDP →`** — sends the highest-ranked significant SAM features straight to [Model interpretation (xAI)](model-interpretation-xai.md) (`Feature Effects`) so you can verify whether univariate hits also exhibit strong multivariate PDP/ICE effects inside your trained model.
  * **`CSV`** — exports the biomarker results table as a plain `.csv` file.
  * **`Excel`** — exports the biomarker results table directly as a formatted Excel workbook (`.xlsx`).

## Instant 0 ms Delta (`Δ`) slider and FDR presets

Once permutations finish, **no server rerun is needed** to explore stricter or looser significance stringency. The second toolbar row recomputes called genes, corridor boundaries (`cutup` / `cutlow`), KPI cards, plots, and the results table client-side in **0 ms**:

* **`Delta (Δ)` slider + 3-decimal numeric input:** Widening `Δ` expands the diagonal null corridor in the Q-Q plot, calling fewer biomarkers at a lower FDR; narrowing `Δ` increases sensitivity at higher FDR.
* **4 quick `FDR Target` presets:**
  * **`FDR ≤ 5%`** — snaps to the smallest `Δ` achieving Median FDR ≤ 5% (or the lowest achievable FDR if none reaches 5%).
  * **`FDR ≤ 10%`** — moderate discovery threshold.
  * **`FDR ≤ 20%`** — exploratory hypothesis-generating threshold.
  * **`Max Signal`** — picks the discovery cutoff maximizing precision-weighted true signal.

## Four quantitative KPI cards

1. **`Significant Biomarkers`** — total features called significant at the active `Δ` (e.g., `69 Called`), split badge (`UP / DOWN`), active `Δ` value, and total profiled feature count.
2. **`Estimated Median FDR`** — live empirical Median FDR, **`90th`**-percentile FDR badge, expected false-positive count, and permutation count.
3. **`Top Up-Regulated Biomarker`** — highest positive-score hit with signed `d`-score, subtitle details, and an inline **`Inspect 1D PDP →`** jump straight to its 1D effect curve in [Model interpretation (xAI)](model-interpretation-xai.md).
4. **`Top Down-Regulated Biomarker`** — strongest negative-score hit with signed `d`-score and inline **`Inspect 1D PDP →`** button *(displays `N/A (Multiclass d ≥ 0)` in Multiclass mode)*.

## Visualization views and chart toggles

Switch between **4 interactive views** via the segmented **`View`** bar, refine readability with the inline **`Top Labels`** (annotate leading hits) and **`Cutoffs`** (toggle corridor/threshold dashed guides) switches, export crisp vector **`SVG`**, or click **`+ Pin`** to add the figure to the [Publication Figure Pack](../../../general/figure-pack.md):

* **`SAM Q-Q Corridor`** — observed ordered `d`-scores (`d_obs`) plotted against expected permutation order statistics (`d_exp`), bounded by parallel diagonal bands at `± Δ` plus horizontal `cutup` / `cutlow` lines marking UP (emerald/red highlight) and DOWN calls.
* **`Volcano Plot`** — magnitude/fold-change separation against statistical significance (`d`-score / `-log₁₀` q-value) for rapid visual triage of high-effect, low-FDR hits.
* **`Δ vs. FDR Tradeoff`** — curve showing how called biomarker count and estimated Median FDR evolve simultaneously across the full grid of `Δ` thresholds; click any point along the curve to jump directly to that `Δ`.
* **`Side-by-Side (Q-Q + Volcano)`** — paired dual-panel view combining the SAM Q-Q corridor and volcano profile in one frame.

<figure><img src="../../../.gitbook/assets/exploration-sam-split.png" alt="SAM Differential Omics Workbench in Side-by-Side view showing Response and Statistic selectors, Run Permutations, Explain Top Hits in PDP, CSV and Excel export buttons, live Delta slider with four FDR presets, four KPI cards with Inspect 1D PDP links, and paired SAM Q-Q Corridor and Volcano plots"><figcaption><p>SAM differential analysis in Side-by-Side view displaying the 0 ms live Delta (Δ) slider, four FDR target presets, Top Labels and Cutoffs chart toggles, KPI cards with Inspect 1D PDP shortcuts, and CSV / Excel exports.</p></figcaption></figure>

## Significant biomarkers table

Below the chart, a searchable, paginated table tracks all biomarkers currently called outside the active `Δ` corridor, with live pill filters for **`All`**, **`UP`**, and **`DOWN`**, instant name filtering via **`Search biomarker…`**, click-through single-feature PDP inspection, and full export via the toolbar **`CSV`** and **`Excel`** buttons.

## Reference

* Tusher, V. G., Tibshirani, R., & Chu, G. (2001). Significance analysis of microarrays applied to the ionizing radiation response. *Proceedings of the National Academy of Sciences (PNAS)*, 98(9), 5116–5121.
