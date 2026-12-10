---
description: Benchmark CV fold distributions, inspect train-vs-holdout overfitting gaps, run Holm-adjusted pairwise significance tests, and review tuning profiles.
icon: chart-line
---

# Training summary

The **Training Summary** sub-tab benchmarks cross-validation performance, holdout generalization, fold-to-fold stability, pairwise statistical differences, and hyperparameter sensitivity across all models selected in Step 2 (available with **1 or more** selected models; **≥ 2** non-survival models are required for pairwise significance testing).

## Toolbar controls and metric pill bar

* **Metric pill bar:** Switch the active benchmarking metric with a single click. Available pills populate from the resampling summary returned for your queue's outcome mode:
  * **Classification:** `AUROC` (`ROC`/`AUC`), `Accuracy`, `Bal. Acc` (`Balanced_Accuracy` / `Mean_Balanced_Accuracy`), `Kappa`, `F1` (`F` / `F1` / `Mean_F1`), `prAUC`, `LogLoss` (`logLoss`), `Detection_Rate`, `Neg_Pred_Value`, `Pos_Pred_Value`, `Precision`, `Recall`, `Sens` (`Sensitivity` / `Mean_Sensitivity`), and `Spec` (`Specificity` / `Mean_Specificity`).
  * **Continuous Regression:** `RMSE`, `R-Squared` (`Rsquared`), and `MAE`.
  * **Survival (Cox):** `C-Index` (`CIndex`).
* **Render switcher (`Interactive | Publication | Split`):** View dynamic hover-enabled ECharts graphics, the server-rendered publication R graphic, or both side by side (`Split` hides automatically on narrow screens `< 960 px`).
* **`Refresh`:** Forces backend recomputation bypassing the browser plot cache.
* **`SVG` / `+ Pin`:** Download the active interactive chart as a crisp vector `.svg` or pin it directly into the [Publication Figure Pack](../../../general/figure-pack.md).

## Four KPI benchmark cards

1. **`#1 CV Benchmark Leader (<metric>)`** — top-ranked learner based on aggregated cross-validation performance (automatically inverting direction for lower-is-better error metrics such as `RMSE`, `MAE`, and `LogLoss`).
2. **`Train-vs-Holdout Generalization`** — highlights the largest generalization gap between internal CV and unseen holdout scores alongside the tightest-calibrated learner. Displays a green **`Well-Calibrated`** pill when gaps stay controlled and switches to an **`Overfit Warning`** badge whenever CV exceeds holdout performance by **`> 0.12`**. *(In Survival mode, an additional **`Survival Risk Stratification`** summary reflects holdout risk separation.)*
3. **`Fold-to-Fold Stability`** — identifies the most reproducible learner using resampling dispersion (**IQR / SD** across CV folds).
4. **`Pareto Speed-vs-Score`** — spotlights the best efficiency frontier trade-off combining high validation performance with fast training runtime.

## Interactive sub-views

{% tabs %}
{% tab title="CV Fold Distributions" %}
Box-and-whisker / fold-distribution plots summarizing every model's score across all cross-validation folds and repeats for the active metric, sorted from strongest to weakest. Narrow boxes with tightly clustered points signal stable fits; long whiskers reveal sensitivity to which patients land in each fold (common in small-N cohorts or unregularized models).

*In **Survival (Cox)** mode, this view switches automatically to **`Concordance Benchmark`**, plotting Harrell's **`C-Index`** across the selected Cox engines.*

<figure><img src="../../../.gitbook/assets/exploration-summary-folds.png" alt="Training Summary CV Fold Distributions view displaying the metric pill bar, four KPI benchmark cards, Interactive/Publication/Split toggle, and ranked cross-validation fold boxplots across trained models"><figcaption><p>CV Fold Distributions (rendered as Concordance Benchmark in Survival mode) with metric quick-switch pills and the four generalization and stability KPI cards.</p></figcaption></figure>
{% endtab %}

{% tab title="Train CV vs. Holdout Gap" %}
Horizontal **dumbbell plot** pairing each model's mean cross-validation training score against its unseen holdout test score on the same axis. Connecting segments are color-coded by gap severity so overfitting stands out at a glance:

* **Teal (`|gap| ≤ 0.06`):** Well-aligned generalization.
* **Amber (`0.06 < |gap| ≤ 0.12`):** Moderate divergence worth reviewing alongside holdout sample size.
* **Red (`gap > 0.12`):** **`Overfit Warning`** — internal CV exceeds holdout by more than `0.12`. Prefer learners sitting high *and* close together rather than chasing the highest CV-only score.

<figure><img src="../../../.gitbook/assets/exploration-summary-gap.png" alt="Train CV vs. Holdout Gap dumbbell plot pairing mean cross-validation scores with holdout test scores per model and color-coding gaps exceeding 0.12 in red"><figcaption><p>Train CV vs. Holdout Gap dumbbell comparison making optimistic cross-validation curves (&gt; 0.12 gap) immediately visible relative to tightly calibrated models.</p></figcaption></figure>
{% endtab %}

{% tab title="Pairwise Significance" %}
Square **signed mean fold-difference matrix** evaluating whether apparent ranking differences between every pair of algorithms are statistically distinguishable across identical CV resamples. Each cell reports the directional mean difference together with **Holm-Bonferroni adjusted paired t-test** and **Wilcoxon signed-rank** `p`-values so you avoid claiming a winner when two learners are statistically tied.

{% hint style="info" %}
`Pairwise Significance` requires **≥ 2 selected models** and is **disabled in Survival (Cox) mode** because Cox engines do not share paired `caret::resamples()` fold objects.
{% endhint %}

<figure><img src="../../../.gitbook/assets/exploration-summary-pairwise.png" alt="Pairwise Significance heatmap matrix displaying signed mean CV fold differences and Holm-Bonferroni adjusted paired t-test and Wilcoxon signed-rank p-values between trained models"><figcaption><p>Pairwise Significance matrix showing signed mean fold differences and Holm-Bonferroni corrected significance levels across paired CV resamples.</p></figcaption></figure>
{% endtab %}

{% tab title="Tuning Profiles" %}
Shown **conditionally** whenever one or more selected models include recorded hyperparameter tuning grids (for example, `alpha` and `lambda` in `glmnet`, `mtry` in `ranger`, or tree depth and shrinkage in `xgbTree` / `gbm`). Plots cross-validated metric trajectories across evaluated tuning settings so you can verify whether optimal performance lies cleanly inside the interior of the grid or is pinned against a boundary.
{% endtab %}
{% endtabs %}

## Collapsible raw summary tables

Below the interactive stage, two collapsible monospaced panels preserve the exact verbatim `caret::resamples()` statistical printout for archival audits, each equipped with a one-click **Copy** button:

* **`Resampling Summary`:** Per-metric five-number summary (`Min.`, `1st Qu.`, `Median`, `Mean`, `3rd Qu.`, `Max.`, and `NA's`) for every selected model.
* **`Pairwise performance differences`:** Exact upper-diagonal signed mean fold differences and lower-diagonal multiplicity-adjusted `p`-values.
