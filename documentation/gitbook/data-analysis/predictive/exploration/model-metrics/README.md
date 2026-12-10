---
description: Complete metric definitions, ranges, and interpretation guidance for Classification, Continuous Regression, Survival (Cox), and generalization gaps.
icon: circle-info
---

# Model metrics

PANDORA evaluates every trained learner across both **internal cross-validation (training)** and **held-out testing** partitions — and again on independent datasets inside [External cohort validation](../external-cohort-validation.md). Selecting the right metric for your outcome type, prevalence, and study cost structure is essential for judging whether a signature is genuinely predictive.

## The golden rule: training CV vs. holdout performance

In Stage 3 leaderboards, columns prefixed with `Train...` (such as `TrainAUC`, `TrainAccuracy`, or `TrainMean_Balanced_Accuracy`) summarize resampling performance **inside the training partition**. Columns without the `Train` prefix (or prefixed with `Predict...`, such as `PredictAUC`, `Accuracy`, `RMSE`, or `CIndex`) report performance on the **unseen holdout test split**:

* **Well-generalized model:** High training CV metrics and similarly high holdout metrics (small positive gap).
* **Overfitting:** High training CV metrics accompanied by a steep drop on the holdout split — the learner memorized training noise, donor idiosyncrasies, or tuning grid quirks.
* **Underfitting:** Weak scores on both training CV and holdout — the predictors lack sufficient signal or the model class is overly constrained.
* **`TrainMean_...` prefix:** Macro-averaged score across all classes and CV resamples in multiclass classification.

### `train_test_gap` overfitting diagnostic

For higher-is-better metrics (such as AUROC, Accuracy, Balanced Accuracy, R², or C-index), PANDORA computes the generalization gap as:

`train_test_gap = CV_train_score − Holdout_test_score`

*(For lower-is-better error metrics such as RMSE, MAE, or LogLoss, direction is reversed so positive excess error on the holdout split signals overfitting.)* Inside [Training summary](../training-summary.md)'s **`Train CV vs. Holdout Gap`** dumbbell plot and KPI card:

* **Teal (`|gap| ≤ 0.06`):** Tight agreement between internal CV and holdout performance.
* **Amber (`0.06 < |gap| ≤ 0.12`):** Moderate discrepancy — watch fold IQR width and holdout size `N_test`.
* **Red (`gap > 0.12` — `Overfit Warning`):** CV exceeds holdout performance by more than `0.12`, indicating likely overfitting or small-sample holdout optimism/instability. Check the **Parallel Permuted-Label Null Control** twin and [Permutation & sample-size forecast](../permutation-and-sample-size.md).

## Classification metrics

For an intuitive clinical walkthrough of 2×2 confusion-matrix trade-offs (`TP`, `TN`, `FP`, `FN`) and how disease prevalence reshapes predictive values, read [Sensitivity, specificity, and predictive values: what do they mean?](sensitivity-specificity-and-predictive-values-what-do-they-mean.md).

### Threshold-independent discrimination metrics

| Metric (Common Table Columns) | What It Measures | Range | Better | Notes & Cautions |
| :--- | :--- | :--- | :--- | :--- |
| **AUROC / ROC AUC** (`PredictAUC`, `TrainAUC`, `ROC`) | Area under the Sensitivity vs. `(1 − Specificity)` curve across all probability thresholds | `0.0–1.0` (`0.5` = chance) | Higher | Probability that a randomly chosen positive ranks above a randomly chosen negative. Exact **DeLong 95% CIs** are shown in [Model diagnostics](../roc-curve-analysis.md). Can look overly optimistic under severe class imbalance. |
| **PR-AUC / AUPRC** (`TrainprAUC`, `prAUC`) | Area under the Precision (PPV) vs. Recall (Sensitivity) curve across all thresholds | `prevalence–1.0` | Higher | **Preferred alongside AUROC when the positive class is rare.** Always compare against the dashed horizontal baseline equal to positive-class prevalence, not `0.5`. |

### Threshold-dependent confusion-matrix metrics

Evaluated at the default probability threshold (`0.50`) in leaderboard summaries, or tuned interactively across `0.01–0.99` in the **`Cutoff & Samples`** workbench of [Model diagnostics](../roc-curve-analysis.md).

| Metric (Common Table Columns) | Formula / Plain-Language Definition | Range | Better | Notes & Cautions |
| :--- | :--- | :--- | :--- | :--- |
| **Accuracy** (`Accuracy`, `TrainAccuracy`) | `(TP + TN) / N` — overall fraction of correct calls | `0.0–1.0` | Higher | Misleading when classes are skewed (a trivial majority classifier hits `0.90` at 90:10 prevalence). Always compare against the No-Information Rate (NIR). |
| **Balanced Accuracy** (`BalancedAccuracy`, `TrainBalanced_Accuracy`, `TrainMean_Balanced_Accuracy`) | `(Sensitivity + Specificity) / 2` (macro-averaged recall across classes in multiclass) | `0.0–1.0` (`0.5` = chance binary) | Higher | Robust baseline for imbalanced datasets. |
| **Sensitivity / Recall / TPR** (`Sensitivity`, `Recall`, `Sens`, `TrainMean_Sensitivity`) | `TP / (TP + FN)` — fraction of true positives correctly detected | `0.0–1.0` | Higher | Prioritize when missed positives carry high clinical cost (screening tests). |
| **Specificity / TNR** (`Specificity`, `Spec`, `TrainMean_Specificity`) | `TN / (TN + FP)` — fraction of true negatives correctly cleared | `0.0–1.0` | Higher | Prioritize when false alarms lead to invasive or costly intervention. |
| **PPV / Precision** (`Precision`, `Pos_Pred_Value`, `TrainMean_Precision`) | `TP / (TP + FP)` — probability a positive prediction is truly positive | `0.0–1.0` | Higher | Strongly depends on cohort prevalence; verify on external cohorts if base rates shift. |
| **NPV** (`Neg_Pred_Value`, `TrainNeg_Pred_Value`) | `TN / (TN + FN)` — probability a negative prediction is truly negative | `0.0–1.0` | Higher | Complements PPV for rule-out workflows; prevalence-dependent. |
| **F1 Score** (`F1`, `F`, `TrainF1`, `TrainMean_F1`) | `2 × (Precision × Recall) / (Precision + Recall)` — harmonic mean of PPV and Recall | `0.0–1.0` | Higher | Balances finding positives with limiting false positives; ignores `TN`. |
| **Cohen's Kappa** (`Kappa`, `TrainKappa`) | Chance-corrected agreement between predicted and observed classes | `−1.0–1.0` | Higher | `0` = agreement expected solely by chance given class marginals; values `> 0.6` typically indicate substantial agreement. |
| **Detection Rate** (`Detection_Rate`) | `TP / N` — fraction of the entire cohort that are correctly called true positives | `0.0–prevalence` | Higher | Bounded above by positive-class prevalence. |
| **Youden's J** *(Cutoff workbench)* | `Sensitivity + Specificity − 1` | `−1.0–1.0` | Higher | Vertical height of the ROC curve above the diagonal chance line; `Max Youden's J` selects the balanced operating cutoff giving equal weight to sensitivity and specificity. |

### Probability calibration metrics

A classifier can achieve high AUROC while outputting poorly scaled probabilities (for example, clustered near `0.5` or pushed rigidly to `0.01` and `0.99`). Inspect these in the **`Calibration (Brier/ECE)`** diagnostic view:

| Metric | What It Measures | Range | Better | Notes & Cautions |
| :--- | :--- | :--- | :--- | :--- |
| **LogLoss** (`logLoss`, `LogLoss`, `TrainlogLoss`, `PredictLogLoss`) | Mean negative log-likelihood assigned to the true outcome class | `0.0–∞` | Lower | Strictly proper scoring rule; heavily penalizes confident wrong predictions. |
| **Brier Score** (`Brier`) | Mean squared error between predicted positive probability and binary `0/1` outcome | `0.0–1.0` | Lower | `0.25` corresponds to predicting constant `0.50` on a balanced dataset. The Calibration view also reports the **Brier Skill Score** (improvement relative to a constant prevalence baseline) and logistic **calibration slope** (`1.0` ideal; `< 1.0` overconfident/extreme probabilities; `> 1.0` underconfident). |
| **ECE (Expected Calibration Error)** | Sample-weighted mean absolute gap between average predicted probability and observed event fraction across probability bins | `0.0–1.0` | Lower | Summarizes departure from the 45-degree perfect-calibration diagonal; interpret alongside the smooth LOESS reliability curve on small holdout splits where bins contain few observations. |

### Combrisson-Jerbi small-sample chance threshold

With `K` balanced classes, the *asymptotic* random-guessing accuracy is `1 / K` (`50%` for binary tasks), **but only as `N → ∞`**. On small holdout test splits (for instance, `N = 20` or `N = 30`), a coin-flip classifier regularly hits `60–70%` purely by sampling noise. Following **Combrisson & Jerbi (2015)**, PANDORA computes exact upper-tail **binomial distribution** cutoffs for both theoretical chance (`1 / K`) and the observed **Majority-Class No-Information Rate (NIR)** at `p < 0.05` and `p < 0.01`. These exact cutoffs appear automatically inside the Stage 3 Step 2 leaderboard banner and as the 0 ms **`Analytical Null Curve`** inside [Permutation & sample-size forecast](../permutation-and-sample-size.md).

## Continuous Regression metrics

Displayed whenever a queue runs with **Outcome Mode = `Continuous Regression`** (numeric target with ≥ 5 unique values):

| Metric | What It Measures | Range | Better | Notes & Cautions |
| :--- | :--- | :--- | :--- | :--- |
| **`RMSE`** (Root Mean Squared Error) | Square root of average squared residual `y − ŷ` (in original response units) | `0.0–∞` | Lower | Penalizes large outlier errors more strongly than MAE; compare against the target column's standard deviation. |
| **`MAE`** (Mean Absolute Error) | Mean absolute residual `|y − ŷ|` (in original response units) | `0.0–∞` | Lower | More robust to extreme outliers than RMSE; a large `RMSE / MAE` ratio flags heavy-tailed residual errors. |
| **`R²`** (`Rsquared`, Coefficient of Determination) | Proportion of outcome variance explained by predictions | `≤ 1.0` (0–1 typical in CV correlation form) | Higher | Inspect together with `RMSE` / `MAE` and standardized residuals (`|z| ≥ 1.96`) in [Model diagnostics](../roc-curve-analysis.md) to verify linearity and rule out leverage points. |
| **Pearson `r`** | Linear correlation between observed (`y`) and predicted (`ŷ`) values | `−1.0–1.0` | Higher (closer to `+1`) | Measures linear association only — invariant to systematic additive shift or scaling bias, so always pair with `RMSE` and the `y = x` identity line. |
| **Spearman `ρ`** | Rank-order (monotonic) correlation between observed and predicted values | `−1.0–1.0` | Higher (closer to `+1`) | Non-parametric complement to Pearson `r`; confirms preserved patient ordering even with skewed targets or outliers. |

## Survival (Cox) metrics

Displayed for right-censored time-to-event queues using PANDORA's four built-in Cox engines (`coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, `coxph`):

| Metric | What It Measures | Range | Better | Notes & Cautions |
| :--- | :--- | :--- | :--- | :--- |
| **Harrell's `C-index`** (`CIndex`, Concordance Index) | Fraction of all comparable patient pairs where the individual with the higher predicted risk score experienced the event earlier | `0.0–1.0` (`0.5` = chance) | Higher | Survival analog of AUROC accounting for right-censoring. Primary ranking metric across Step 2, `Concordance Benchmark`, and external validation. |
| **Log-rank `p`** (`LogRankPValue`) | Non-parametric chi-square test comparing Kaplan-Meier survival curves between **High-risk** and **Low-risk** strata | `0.0–1.0` | Lower | PANDORA stratifies test and external cohorts using the **frozen training-median linear-predictor cutoff** (never tuned on the test set) to avoid optimistic post-hoc cutpoint bias. |
| **Hazard Ratio (`HR`) + 95% Wald CI** | Relative instantaneous event rate between High-risk vs. Low-risk strata (in KM views) or per-unit / per-1-SD score increase (in `Cox HR Forest` and [Confounder independence audit](../confounder-audit.md)) | `> 0` (`1.0` = no effect) | Farther from `1.0` (`> 1` higher hazard; `< 1` protective) | Displayed on a logarithmic axis so `HR = 0.5` and `HR = 2.0` sit symmetrically around `1.0`. Wide CIs reflect low observed event counts (`nEvents`). |
| **Proportional-hazards `cox.zph` test** | Schoenfeld-residual test evaluating whether the hazard ratio stays constant across follow-up time | `p` in `0.0–1.0` | Non-significant (`p ≥ 0.05`) | Reported inside [Confounder independence audit](../confounder-audit.md) (`survival::cox.zph`). A significant global `p < 0.05` warns that predictor effects vary over time (e.g., strong early separation that converges late). |

## Practical checklist for judging a model

1. **Match the metric to the biology and cost:** Use `PR-AUC`, `Balanced Accuracy`, `F1`, and `Kappa` alongside `AUROC` when classes are imbalanced; favor `Sensitivity` for screening and `Specificity` / `PPV` for confirmatory selection.
2. **Prioritize unseen data and gap size:** Trust holdout and external-cohort metrics over training CV scores, and investigate any `train_test_gap > 0.12`.
3. **Clear the statistical null:** On small test splits, require accuracy above the Combrisson-Jerbi exact cutoff and confirm signal with a Permuted Null Twin or [Permutation & sample-size forecast](../permutation-and-sample-size.md).
4. **Never rely on a single number:** Combine discrimination (`AUROC` / `R²` / `C-index`), calibration (`Brier` / `ECE` / `RMSE`), clinical net benefit (`DCA`), and multivariable independence ([Confounder independence audit](../confounder-audit.md)).

## References

* Combrisson, E., & Jerbi, K. (2015). Exceeding chance level by chance: The caveat of theoretical chance levels in brain signal classification and statistical assessment of decoding accuracy. *Journal of Neuroscience Methods*, 250, 126–136.
* Beyer, W. H. (2002). *CRC Standard Mathematical Tables and Formulae* (31st ed.). CRC Press.
* Dodge, Y. (2008). *The Concise Encyclopedia of Statistics*. Springer.
* Everitt, B. S., & Skrondal, A. (2010). *The Cambridge Dictionary of Statistics*. Cambridge University Press.
* Kotz, S., et al., eds. (2006). *Encyclopedia of Statistical Sciences*. Wiley.
