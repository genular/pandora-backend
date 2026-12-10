---
description: Outcome-adaptive model diagnostics covering ROC with DeLong CIs, PR curves, calibration, DCA, operating cutoffs, regression residuals, and Cox survival curves.
icon: chart-area
---

# Model diagnostics (ROC, PR, calibration, DCA & cutoffs)

The **ROC Curve Analysis** sub-tab serves as PANDORA's complete, outcome-adaptive diagnostic workbench for **Classification** (6 views), **Continuous Regression** (3 views), and **Survival (Cox)** (3 views). Always compare **`Testing`** (unseen holdout) diagnostics against **`Training`** to spot overfitting before locking in an operating threshold or clinical risk stratification rule.

## Shared toolbar and guardrails

* **Ranked model selector pills:** Click any model pill to inspect it individually, or click **`Overlay All (N)`** to superimpose all selected learners on a single chart.
* **`Target Class` dropdown *(Classification)*:** Pick the focal positive class; in multiclass tasks (≥ 3 classes), pair this with the **`One-vs-All` | `One-vs-One`** radio switcher.
* **Right-hand utilities:**
  * **`Publication Style`** — slides open the R/ggplot2 styling drawer (theme, color palette, typography, line/point sizes, legend placement, aspect ratio, and dimensions; see [Side panel & preprocessing](../../discovery/side-panel.md)).
  * **`RData`** — downloads the cached R evaluation workspace (`.RData`) for custom offline plotting.
  * **`Describe`** — opens a structured plain-text diagnostic summary dialog of the active curve metrics (cancellable while loading).
  * **`Help`** — opens the inline diagnostic interpretation reference dialog.
* **Partition toggle (`Testing | Training | Side-by-Side`):** Switch cleanly between held-out test rows, training rows, or paired side-by-side plots to inspect train-vs-test separation.
* **Render toggle (`Interactive | Publication | Split`):** Toggle interactive ECharts exploration, server-rendered R publication figures, or split view. Views without a static R counterpart remain cleanly in `Interactive` mode.
* **4 mode-adaptive KPI cards:** Summarize headline discrimination, calibration, residual error, or hazard-ratio statistics for the active model and partition.
* **Flat-Stump Guardrail Banner:** If a selected learner outputs near-constant scores or probabilities (degenerate root-only tree stump or collapsed predictor), PANDORA tags it with an amber **`Flat`** warning badge and renders a banner with a one-click shortcut to switch directly to the highest-ranked non-flat model.

{% hint style="tip" %}
Every outcome mode includes **`Confounder Audit`** as its rightmost view pill (6th pill in Classification; 3rd pill in Continuous Regression and Survival) to verify whether predictions remain independent of age, sex, batch, or clinical baseline variables. See the dedicated [Confounder independence audit](confounder-audit.md) guide.
{% endhint %}

## Classification diagnostic views (5 + Confounder Audit)

{% tabs %}
{% tab title="ROC & DeLong" %}
Plots **Sensitivity (True Positive Rate)** against **1 − Specificity (False Positive Rate)** across all probability cutoffs. Curves bowing closer to the upper-left corner indicate stronger discrimination (`AUROC = 1.0` perfect; diagonal `0.5` random chance). Every active curve displays its exact **DeLong 95% confidence interval**; toggle **`Overlay All (N)`** to compare learners visually or use `Testing | Training | Side-by-Side` to check for overfitting.

<figure><img src="../../../.gitbook/assets/exploration-roc-delong.png" alt="Classification ROC and DeLong view displaying ranked model selector pills, Overlay All control, Target Class picker, four KPI cards, and ROC curves with exact DeLong 95 percent confidence intervals"><figcaption><p>ROC &amp; DeLong view displaying interactive ROC curves with exact DeLong 95% confidence intervals and partition/render controls.</p></figcaption></figure>
{% endtab %}

{% tab title="Precision-Recall" %}
Plots **Precision (PPV)** against **Recall (Sensitivity)** across all thresholds alongside a dashed horizontal baseline equal to the observed **positive-class prevalence**. Prefer PR-AUC alongside AUROC whenever positive events are uncommon, since ROC curves can remain optimistic despite high false-positive rates. **Click any point along the curve** to snap the active operating threshold directly to that trade-off.

<figure><img src="../../../.gitbook/assets/exploration-roc-pr-curve.png" alt="Precision-Recall diagnostic curve plotting Precision against Recall with PR-AUC readout and dashed horizontal baseline at positive-class prevalence"><figcaption><p>Precision-Recall (PR) curve plotted against the dashed horizontal class-prevalence baseline; clicking a point snaps the operating cutoff.</p></figcaption></figure>
{% endtab %}

{% tab title="Calibration (Brier/ECE)" %}
Assesses whether predicted probabilities reflect true observed event frequencies. Displays binned **reliability points** against the 45-degree identity diagonal, a smooth **LOESS calibration curve**, **Brier Score**, **Brier Skill Score** (relative to a constant prevalence model), **Expected Calibration Error (ECE)**, and logistic **calibration slope** (`1.0` ideal; `< 1.0` overconfident extreme probabilities; `> 1.0` underconfident predictions pushed toward the mean).

<figure><img src="../../../.gitbook/assets/exploration-roc-calibration.png" alt="Calibration reliability diagram showing binned observed frequencies, smooth LOESS calibration curve, 45-degree ideal diagonal, Brier score, Brier skill score, ECE, and calibration slope"><figcaption><p>Calibration (Brier/ECE) reliability plot combining binned observed proportions, a smooth LOESS trend, Brier Skill Score, and calibration slope.</p></figcaption></figure>
{% endtab %}

{% tab title="Decision Curve (DCA)" %}
Evaluates **clinical net benefit** across decision threshold probabilities `p_t` compared against two default policies: **`Treat-All`** (intervene on every patient) and **`Treat-None`** (intervene on nobody, horizontal line at `0`). A model adds practical decision value over the range of `p_t` where its curve lies strictly above both default reference strategies.

<figure><img src="../../../.gitbook/assets/exploration-roc-dca.png" alt="Decision Curve Analysis plot comparing model clinical net benefit against Treat-All and Treat-None reference curves across threshold probabilities p_t"><figcaption><p>Decision Curve Analysis (DCA) quantifying net benefit across threshold probabilities p_t relative to Treat-All and Treat-None strategies.</p></figcaption></figure>
{% endtab %}

{% tab title="Cutoff & Samples" %}
Interactive threshold-tuning and error-analysis workbench composed of two linked sections:

* **Operating Threshold Tradeoff curves & Decision Cutoff controls:** Pick one of **5 quick presets** — **`0.50 Default`**, **`Max Youden's J`**, **`Max F1`**, **`Sens ≥ 90%`**, or **`Spec ≥ 90%`** — or drag the continuous slider (`0.01–0.99`, with numeric input). Live readout tiles recalculate the full 2×2 confusion matrix (`TP`, `FP`, `FN`, `TN`) plus `Sensitivity`, `Specificity`, `Precision (PPV)`, `NPV`, `F1 Score`, `Balanced Acc`, and `Youden's J` instantaneously.
* **Holdout Sample Explorer:** Filter individual rows with **`All`**, **`Errors`** (false positives and false negatives at the active cutoff), or **`Borderline`** (probabilities clustered near the cutoff). Click **`Explain in Shapley →`** on any sample row to jump straight to its additive per-feature explanation inside [Model interpretation (xAI)](model-interpretation-xai.md) (`Sample Explanations`).

<figure><img src="../../../.gitbook/assets/exploration-roc-cutoff-samples.png" alt="Cutoff and Samples workbench showing the Operating Threshold Tradeoff curves, five quick threshold presets, slider, live 2x2 confusion metrics, All/Errors/Borderline tabs, and Explain in Shapley handoff buttons"><figcaption><p>Cutoff &amp; Samples workbench pairing operating-threshold tradeoff curves and five quick presets with live confusion counts and per-sample Shapley waterfall handoffs.</p></figcaption></figure>
{% endtab %}
{% endtabs %}

## Continuous Regression diagnostic views (2 + Confounder Audit)

{% tabs %}
{% tab title="Observed vs. Predicted" %}
Scatter plot of model predictions (`ŷ`) against actual observed numeric measurements (`y`) relative to the dashed `y = x` identity line and fitted trend. Headline KPI cards report **`RMSE`**, **`MAE`**, **`R²`**, **Pearson `r`**, and **Spearman `ρ`** (see [Model metrics](model-metrics/README.md) for definitions). Systematic deviation of points from the `y = x` diagonal highlights compression toward the mean (shrinkage) or non-linear bias.

<figure><img src="../../../.gitbook/assets/exploration-regression-obs-pred.png" alt="Continuous Regression Observed vs. Predicted scatter plot against the y equals x identity line with RMSE, MAE, R-squared, Pearson r, and Spearman rho metrics"><figcaption><p>Observed vs. Predicted diagnostic scatter plot for Continuous Regression displaying goodness-of-fit and rank-order correlation metrics.</p></figcaption></figure>
{% endtab %}

{% tab title="Residuals & Outliers" %}
Plots residuals against predicted values around the zero-error reference line to diagnose heteroscedasticity (fanning variance), curvature, and extreme errors. Holdout observations with standardized residual **`|z| ≥ 1.96`** are flagged automatically in **red**. **Click any holdout sample point** to inspect which predictors pushed its prediction away from the true value inside [Model interpretation (xAI)](model-interpretation-xai.md) (`Sample Explanations` → Shapley).

<figure><img src="../../../.gitbook/assets/exploration-regression-residuals.png" alt="Continuous Regression Residuals and Outliers plot showing standardized residuals against predicted values with outliers exceeding absolute z of 1.96 highlighted in red"><figcaption><p>Residuals &amp; Outliers plot highlighting potential holdout outliers (|z| ≥ 1.96) in red with click-through handoff to Shapley explanations.</p></figcaption></figure>
{% endtab %}
{% endtabs %}

## Survival (Cox) diagnostic views (2 + Confounder Audit)

{% tabs %}
{% tab title="Kaplan-Meier Curves" %}
Splits patients into **High-risk** and **Low-risk** survival groups strictly using the **frozen training-median risk-score cutoff** (`riskMedianTrain`) so holdout separation is never inflated by post-hoc cutpoint searching. Displays step-wise survival trajectories with censoring ticks alongside **Harrell's `C-index`**, two-sided **log-rank `p`-value**, and univariable **Hazard Ratio (`HR`) with 95% Wald confidence interval**.

<figure><img src="../../../.gitbook/assets/exploration-survival-km-curve.png" alt="Kaplan-Meier survival curves comparing High-risk and Low-risk cohorts split at the training-median Cox linear predictor cutoff with Harrell's C-index, log-rank p-value, and Hazard Ratio with 95 percent Wald CI"><figcaption><p>Kaplan-Meier Curves separating High- vs. Low-risk patients using the frozen training-median risk cutoff, annotated with C-index, log-rank p, and HR (95% Wald CI).</p></figcaption></figure>
{% endtab %}

{% tab title="Cox HR Forest" %}
Displays a **`log₁₀` hazard-ratio forest plot** for every predictor retaining a non-zero coefficient in the selected Cox engine (`coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, or `coxph`), sorted by effect magnitude with horizontal 95% confidence bounds centered on the null line (`HR = 1.0`). **Click any feature** to inspect its 1D marginal effect inside [Model interpretation (xAI)](model-interpretation-xai.md).

<figure><img src="../../../.gitbook/assets/exploration-survival-cox-forest.png" alt="Cox proportional hazards log10 hazard-ratio forest plot listing non-zero survival predictors with point estimates and confidence intervals centered around HR equals 1"><figcaption><p>Cox HR Forest view displaying log₁₀ hazard ratios for non-zero Cox predictors; click any biomarker to inspect its 1D effect profile.</p></figcaption></figure>
{% endtab %}
{% endtabs %}

## Next step: test confounder independence

Strong discrimination or Kaplan-Meier separation alone does not guarantee that a model captures novel biology — it could be acting as a proxy for age, sex, processing plate, or baseline clinical severity. Click the **`Confounder Audit`** pill directly inside this toolbar to run adjusted multivariable regression, nested incremental-value tests, proxy association screens, and stratified subgroup checks; see [Confounder independence audit](confounder-audit.md).
