---
description: Automated Recursive Feature Elimination (RFE) with donor-grouped cross-validation protection in SIMON AutoML.
icon: chart-pie
---

# RFE - feature selection

Feature selection identifies and retains the most informative subset of predictors prior to final model training. On high-dimensional biomedical matrices, eliminating noisy or redundant analytes can improve out-of-sample generalization, reduce computation time, lower overfitting risk, and produce leaner, clinically deployable biomarker signatures.

To activate automated feature selection, toggle on **`Backward Feature Selection` (RFE)** in the right-hand **Selected** panel of Step 2 in [Start analysis (SIMON AutoML)](README.md). Completed RFE-reduced splits appear in Stage 3's Step 1 splits table tagged **`Original RFE`** alongside the full **`Initial`** split so you can compare pruned and unpruned models directly.

<figure><img src="../../../.gitbook/assets/Algo1.png" alt="Algorithm workflow diagram of cross-validated Recursive Feature Elimination (RFE) iteratively ranking predictors, refitting reduced subsets, selecting the optimal subset size, and training the final model"><figcaption><p>Cross-validated Recursive Feature Elimination (RFE) procedure used when Backward Feature Selection is enabled in Stage 2 Step 2.</p></figcaption></figure>

## Step-by-step algorithm

When **Feature selection (RFE)** is enabled, PANDORA executes a recursive backward-elimination loop strictly inside the training partition (never touching the holdout test split):

1. **Initial model fit and feature ranking:** The learner is fitted using the complete set of training predictors. An importance score — intrinsic to the estimator where available (such as coefficient magnitude for linear models or impurity/Gini importance for tree ensembles) or permutation-based — ranks all predictors in descending order.
2. **Candidate subset grid:** A decreasing sequence of candidate subset sizes `S = {S₁, S₂, ..., Sₖ}` with `S₁ > S₂ > ... > Sₖ` defines how many top-ranked predictors to evaluate at each step.
3. **Cross-validated refitting and evaluation:** For each candidate size `Sᵢ` in `S`:
   * Retain the top `Sᵢ` ranked predictors inside each resampling fold.
   * Refit the learner using only those `Sᵢ` predictors.
   * Score validation performance using the configured cross-validation strategy and outcome-appropriate metric (for example, AUROC/Accuracy for classification or RMSE/R² for continuous regression).
4. **Optimal subset selection:** Compare aggregated resampling performance across every candidate size `Sᵢ` and identify `S_optimal`, the smallest or highest-performing feature subset maximizing the optimization criterion.
5. **Final model training:** Train the final model on the full training partition restricted to the `S_optimal` predictors, and evaluate it once on the held-out testing partition.

## Donor-grouped CV leakage protection

When a **`Donor / Batch Group ID`** column is configured in Step 1, PANDORA protects the recursive feature-ranking loop using **`pandoraGroupFolds()`** — the same donor-disjoint fold constructor used during main cross-validation (defaulting to 5 repeated group-blocked folds in RFE, strictly verifying that no donor ID spans a training/validation fold boundary and raising an error if overlap or an empty fold occurs). Repeated visits from the same subject therefore cannot leak into validation folds and artificially inflate importance scores for subject-specific noise features.

## Interaction with Parallel Permuted-Label Null Control

{% hint style="warning" %}
**Mutual exclusion:** **`Backward Feature Selection` (RFE)** and **`Parallel Permuted-Label Null Control`** (Step 1) are **mutually exclusive**. Turning RFE on automatically disables the permuted-label twin toggle in Step 1 (and vice versa). To validate a trained RFE-selected split against empirical label permutations afterward, open the completed `Original RFE` split in Stage 3 and run outer-CV testing inside [Permutation & sample-size forecast](../exploration/permutation-and-sample-size.md).
{% endhint %}

## Practical alternatives for sparse biomarker panels

* **Built-in embedded regularization:** Learners such as `glmnet`, `sparseLDA`, `spls`, `coxnet_lasso`, and `coxnet_elastic` perform sparse shrinkage natively inside CV folds and run substantially faster than wrapper-based RFE when `P >> N`.
* **Post-hoc Pareto panel distillation:** Even without enabling RFE up front, Stage 3's [Variable importance & BTM modules](../exploration/variable-importance.md) tab computes a cross-model consensus ranking and an **`Optimal 1-SE Sparse Panel` (`k*`)** curve under the **`Pareto Panel`** view.
* **Time limit budgeting:** Because RFE evaluates multiple nested subset sizes, raise the **Per-model time limit** in Step 2 (up to `1000` min) when combining RFE with tree ensembles or boosting algorithms.
