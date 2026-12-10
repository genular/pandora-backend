---
description: Validate predictive signal against exact Combrisson-Jerbi binomial chance and empirical outer-CV label permutations, inspect PLS VIP stability, and forecast required sample size N*.
icon: dice
---

# Permutation & sample-size forecast

Even a carefully partitioned holdout split can exceed naive theoretical chance by luck when sample sizes are small (`N < 100`). The **Permutation & Chance** sub-tab pairs zero-latency analytical chance testing with repeated empirical outer cross-validation label permutations — and adds a subsampled inverse-power-law **Sample-Size Forecaster** to estimate the cohort size **`N*`** needed for a follow-up validation study or grant power calculation.

{% hint style="info" %}
Select a **real dataset split** in Stage 3 Step 1 and at least one trained model in Step 2. If you select a `Permuted Null → #<parentId>` twin split, the tab warns you to switch back to its paired parent split before launching permutations. Empirical permutation runs evaluate up to **3 models per request** (automatically using the top 3 checked models when more than 3 are selected).
{% endhint %}

## Empirical permutation toolbar

* **Target badge:** Displays the human-readable decoded outcome column name and class tags (no opaque internal `columnN` identifiers).
* **Cross-validation folds (`5-fold` | `10-fold`):** Outer CV scheme repeated across both real and permuted runs.
* **`Perms` (`20–200`, step `10`):** Number of outer permutation iterations `M`.
* **Null generator selector:**
  * **`Permute Labels (Exact)`** *(default)* — shuffles observed outcome labels randomly across folds without replacement, preserving marginal class counts or response distribution.
  * **`Random Baseline`** — scores uniform random predictions against observed fold labels as a fast sanity benchmark.
* **`PLS-DA VIP` / `PLS-R VIP` stability switch** *(Classification shows `PLS-DA VIP`; Continuous Regression shows `PLS-R VIP`; hidden in Survival)*: Optionally computes cross-fold Partial Least Squares Variable Importance in Projection (VIP) biomarker stability, with direct click-through handoff to [Model interpretation (xAI)](model-interpretation-xai.md) (`Feature Effects`).
* **`Advanced` popover:**
  * **`Feature Scaling`:** `Standard (Z-score)` or `Pareto`.
  * **`Random Seed` (`1–999999`):** Deterministic seed for reproducible null distributions.
  * **`PLS Components (ncomp)` (`1–5`):** Shown when the `PLS-DA VIP` / `PLS-R VIP` toggle is on.
* **Actions & exports:**
  * **`Run Empirical Permutations`** (plus cache-bypass circular refresh icon once computed).
  * **`Folds CSV`** — downloads raw fold-level real vs. permuted performance records.
  * **`VIP CSV`** — downloads cumulative cross-fold PLS-DA / PLS-R VIP biomarker stability rankings (shown when VIP was enabled).
  * **`Interactive | Publication | Split`** — toggles interactive ECharts visuals (with `SVG` export and `+ Pin` to the [Publication Figure Pack](../../../general/figure-pack.md)), server-rendered R publication plots, or side-by-side comparison.
* **Instant 0 ms 4-KPI strip:** Summarizes headline analytical chance bounds immediately on tab open and updates with empirical separation statistics (mean real vs. null performance, Cohen's `d`, and empirical `p`-value) once permutations complete.

### Donor group-blocked Survival Branch B

In **Survival (Cox)** mode, empirical validation routes through a dedicated fast concordance runner (Survival Branch B) evaluating Harrell's **`C-index`** across `coxph`, penalized Cox `glmnet`, or survival ensembles while enforcing **donor group-blocked** resampling whenever `Donor / Batch Group ID` was configured in Stage 2 (ensuring events are present in both train and test folds and skipping the PLS VIP toggle).

## Four interactive views

### 1. Analytical Null Curve

Renders instantly in **0 ms** before running any permutations. Plots the exact closed-form **Combrisson-Jerbi binomial chance accuracy** and critical **`p < 0.05` / `p < 0.01`** thresholds as a function of holdout sample size `N`, alongside your selected models' observed scores. Use this to see immediately how fast random-guessing variance shrinks as cohort size grows.

### 2. Empirical Real vs. Null Density

Overlaps the kernel density distribution of repeated outer-CV scores on the **real labels** against the **permuted-label null distribution**. Vertical markers show each distribution's mean, annotated with **Cohen's `d`** effect separation and the paired empirical **`p`-value**. Clean separation with minimal tail overlap and `p < 0.05` supports genuine multivariate signal rather than pipeline overfitting.

<figure><img src="../../../.gitbook/assets/exploration-permutation-density.png" alt="Empirical Real vs. Null Density plot overlaying outer-CV kernel density distributions for true labels and permuted labels with distribution means, Cohen's d separation, and empirical p-value"><figcaption><p>Empirical Real vs. Null Density view comparing repeated outer-CV performance on true labels against the exact label-permuted null distribution.</p></figcaption></figure>

### 3. p-Value Convergence Trace

Tracks the running empirical `p`-value sequentially across permutation iterations `1 … M`. If the trace flattens well below (or well above) your significance cutoff `α`, the chosen permutation count is sufficient; if it hovers noisily around `0.05`, raise **`Perms`** (up to `200`) and rerun for tighter Monte Carlo precision.

### 4. Sample-Size Forecast (`N*` learning curve)

Select the **`Sample-Size Forecast`** pill to open the inline learning-curve toolbar backed by `POST /plots/exploration/learning-curve`. PANDORA repeatedly subsamples increasing fractions of your cohort, refits your pipeline (preserving train-only batch adjustment when configured), and fits a bounded **inverse power-law learning curve** (`a ± b × N^(−c)`) with **`B = 200` bootstrap 95% confidence bands**.

* **Forecast controls:**
  * **`Metric`:** Mode-specific optimization metric:
    * *Classification:* `Auto (default)`, `AUROC`, `Accuracy`, or `Balanced Accuracy`.
    * *Continuous Regression:* `Auto (default)`, `R-Squared (R2)`, or `RMSE`.
    * *Survival (Cox):* `Auto (C-Index)` or `Harrell's C-Index`.
  * **`Repeats` (`5–30`, step `5`):** Number of independent random subsampling replicates per cohort fraction.
  * **`Target Grid` (3 presets):** `Standard (50–500)`, `Clinical (100–1000)`, or `Pilot (30–250)`.
  * **`α`:** Significance threshold (`0.05`, `0.01`, or `0.001`) used by the statistical power solver.
  * **`Run Forecast`**, cache-bypass refresh button, and **`Download Forecast CSV`**.
* **Donor-aware effective sampling unit:** When `Donor / Batch Group ID` (`groupColumn`) was set during training in Stage 2, subsampling and projected `N*` counts are expressed strictly in **unique donors** (never splitting a subject's visits across subsamples). Otherwise, projections report **samples**.
* **Power estimates & uncertainty guardrails:**
  * **`N*(80%)` and `N*(90%)`:** Estimated cohort size required to reach 80% and 90% detection power at the chosen `α`, together with bootstrap confidence intervals.
  * **Amber `> 3× pilot` extrapolation shading:** Any projected target exceeding **`3×`** your observed pilot sample/donor count is shaded in amber with a dotted cutoff line and footnote warning that long-range extrapolation carries elevated uncertainty and should be treated as directional.
  * **`flat_signal` status tag:** Triggered automatically when the fitted gain slope is negligible (`b < 1e-4` or total gain across observed subsample sizes falls below threshold), indicating that the empirical curve stayed flat over the pilot range — either because performance has already plateaued or because sample size/signal is too weak to extrapolate reliably.
  * **60-second cooperative runtime budget:** Each learning-curve request honors a **60-second** wall-clock execution cap (`wall_budget_sec = 60`). On heavy learners or high repeat counts, PANDORA terminates cleanly once the budget expires, summarizes all completed subsample fits, and displays a transparent budget-truncation notice.
  * **Auto-drafted grant / power justification paragraph:** Renders ready-to-edit prose summarizing pilot unit count, fitted learning-curve asymptote, projected `N*(80%)` / `N*(90%)`, and any `flat_signal` or `> 3× pilot` caveat so you can paste it straight into study protocols, ethics applications, or grant proposals.

<figure><img src="../../../.gitbook/assets/exploration-learning-curve-forecast.png" alt="Sample-Size Forecast inverse power-law learning curve displaying subsampled pilot scores, B=200 bootstrap 95 percent confidence bands, amber greater-than-3x pilot extrapolation shading, N*(80%) and N*(90%) targets, and forecast controls"><figcaption><p>Sample-Size Forecast view fitting a bounded inverse power-law curve with B = 200 bootstrap 95% confidence bands, amber &gt; 3× pilot extrapolation shading, and N*(80%) / N*(90%) power projections.</p></figcaption></figure>

## Reference

* Combrisson, E., & Jerbi, K. (2015). Exceeding chance level by chance: The caveat of theoretical chance levels in brain signal classification and statistical assessment of decoding accuracy. *Journal of Neuroscience Methods*, 250, 126–136.
