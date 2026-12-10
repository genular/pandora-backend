---
description: Reference for PANDORA's cohort-aware Regime Advisor, 6 curated algorithm presets, 4 per-model risk badges, and cohort warnings.
icon: compass-drafting
---

# Regime Advisor & curated presets

Choosing arbitrary machine learning algorithms on small-N or high-dimensional biomedical datasets frequently leads to singular covariance matrices, single-node decision-tree stumps, excessive tuning variance, or worker timeouts. PANDORA's **Regime Advisor** — displayed at the top of Step 2 in [Start analysis (SIMON AutoML)](README.md) — profiles your active dataset configuration deterministically and recommends an installed, mode-compatible algorithm suite before you launch training.

<figure><img src="../../../.gitbook/assets/predictive-regime-advisor-presets.png" alt="Regime Advisor banner and six curated preset chips above the algorithm selector showing detected regime, donor-aware N_train, P, P/N ratio, Apply Recommended Suite CTA, and per-model risk indicators"><figcaption><p>Regime Advisor banner inside Step 2 displaying detected dimensionality regime, effective training units, one-click Apply Recommended Suite button, and curated preset chips.</p></figcaption></figure>

## How regime scoring works

PANDORA combines **zero-latency client-side heuristics** (which update immediately as you change predictors, partition ratio, donor ID, outcome mode, preprocessing, or timeout) with authoritative server-side advice from `POST /backend/system/pandora/regime-advice` filtered against the instance's installed package catalog (and exposed programmatically via the [API keys & OpenAPI reference](../../../api-and-docs/README.md)).

### Donor-aware effective sample size

Rather than treating repeated longitudinal observations as independent subjects, the Regime Advisor computes effective training and holdout counts from unique groups whenever **`Donor / Batch Group ID`** has ≥ 2 distinct values:

* **Effective units (`N_eff`):** number of unique donors/groups when grouped (`donors` / `independent groups`), otherwise total CSV rows (`samples`).
* **Estimated training size (`N_train`):** `max(1, round(N_eff × partitionSplit / 100))`.
* **Estimated holdout size (`N_test`):** `max(0, N_eff − N_train)`.
* **Predictor count (`P`):** number of active predictor features after exclusions.
* **Dimensionality ratio (`P / N`):** `P / N_train`, rounded to two decimal places.

### Regime classification rules

Regimes are evaluated in priority order:

* **Survival (Cox) mode:**
  1. `high_dim_omics` if `P ≥ max(15, 1.5 × N_train)`.
  2. `small_n` if `N_train < 80` or observed event count `nEvents < 25`.
  3. `clinical_tabular` otherwise.
* **Classification and Continuous Regression modes:**
  1. `high_dim_omics` if `P ≥ 1.5 × N_train` and `P ≥ 10`.
  2. `small_n` if `N_train < 80` or smallest class count `minClassCount < 15`.
  3. `imbalanced` *(Classification only)* if majority-to-minority `imbalanceRatio ≥ 3.0`.
  4. `clinical_tabular` if `N_train ≥ 80` and `P ≤ 50`.
  5. `nonlinear_interaction` otherwise (`N_train ≥ 80`, `P > 50`, and `P < 1.5 × N_train`).

### One-click banner actions

* **`Apply Recommended Suite`:** Replaces the right-hand Selected list with every installed, eligible algorithm belonging to the detected regime preset (and tags that preset chip as **Recommended**).
* **`Enable <method> sampling`** *(conditional, Classification with imbalance ratio ≥ 3.0:1)*: Sets in-fold **CV Imbalance Sampling** in Step 1 directly to `down` (when smallest class `n ≥ 20`) or `smote` (when smallest class `n < 20`).
* **`Add medianImpute`** *(conditional, when missingness `> 0%` and no `*Impute` token is currently selected)*: Appends `medianImpute` to Step 1's preprocessing pipeline in one click.

## Curated algorithm presets

Six curated preset chips sit directly above the package dual-list. Each preset resolves strictly to algorithms that are enabled/installed on your instance and valid for the current outcome mode (and class cardinality — multiclass classification excludes learners tagged `Two Class Only`). Presets with no candidates for the active outcome mode are hidden automatically.

| Preset Label (ID) | Chip Label | Primary Cohort Profile | Classification Models | Continuous Regression Models | Survival (Cox) Models |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **High-Dimensional Omics (P >> N)** (`high_dim_omics`) | `Omics (P >> N)` | Wide matrices (`P ≥ 1.5 × N_train`, `P ≥ 10`; Survival `P ≥ max(15, 1.5 × N_train)`) | `glmnet`, `sda`, `sparseLDA`, `spls`, `svmLinear`, `widekernelpls`, `ranger` | `glmnet`, `spls`, `pls`, `ridge`, `svmLinear`, `ranger` | `coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge` |
| **Small-N Regularized Screening** (`small_n`) | `Small-N Regularized` | Pilot cohorts (`N_train < 80`, minority class `n < 15`, or survival events `< 25`) | `glmnet`, `bayesglm`, `lda`, `naive_bayes`, `svmLinear`, `pls` | `glmnet`, `ridge`, `rlm`, `pls`, `bayesglm` | `coxnet_ridge`, `coxnet_lasso`, `coxph` |
| **Clinical Tabular** (`clinical_tabular`) | `Clinical Tabular` | Structured panels (`N_train ≥ 80` and `P ≤ 50`, or adequately powered survival) | `glmnet`, `glm`, `bayesglm`, `lda`, `ranger`, `xgbTree`, `svmRadial` | `lm`, `rlm`, `glmnet`, `ranger`, `xgbTree`, `cubist` | `coxph`, `coxnet_elastic`, `coxnet_lasso`, `coxnet_ridge` |
| **Non-Linear Interaction Suite** (`nonlinear_interaction`) | `Non-Linear Suite` | Larger multi-feature cohorts (`N_train ≥ 80`, `P > 50`, `P / N < 1.5`) | `ranger`, `rf`, `xgbTree`, `gbm`, `svmRadial`, `avNNet` | `ranger`, `rf`, `xgbTree`, `gbm`, `svmRadial`, `cubist` | *(not offered)* |
| **Imbalanced Cohort Suite** (`imbalanced`) | `Imbalanced Cohort` | Skewed classification prevalence (`imbalanceRatio ≥ 3.0:1`); pairs with `down` (`n ≥ 20`) or `smote` (`n < 20`) | `glmnet`, `ranger`, `xgbTree`, `svmLinearWeights2`, `svmRadialWeights`, `bayesglm` | *(not offered)* | *(not offered)* |
| **Fast Sanity Run** (`fast_sanity`) | `Fast Sanity` | Rapid pipeline smoke test verifying splits, preprocessing, and target signal | `glmnet`, `bayesglm`, `lda` | `lm`, `glmnet`, `ridge` | `coxph`, `coxnet_lasso` |

## Per-model risk badges

Individual rows in Step 2 display color-coded risk pills whenever your active dimensions, class count, or timeout make a learner prone to failure or degenerate output. Risk badges are **advisory** — you can still include a flagged learner for benchmarking, and Step 3 also summarizes active warnings above **`Validate data`**.

| Code | Severity | UI Badge (API Label) | Trigger Condition | Flagged Package IDs | Recommended Alternative / Fix |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`SMALL_N_COLLAPSE`** | `warning` (amber) | `Small-N collapse risk` (`May collapse on small N`) | `N_train < 80` **or** `minClassCount < 15` | `rpart`, `rpart1SE`, `rpart2`, `rpartCost`, `rpartScore`, `C5.0Tree`, `C5.0Rules`, `evtree`, `partDSA` | Single trees/rule learners frequently prune to a constant root node ("flat stump"). Prefer `glmnet`, `bayesglm`, `sda`, `pls`, or `ranger`. |
| **`P_GE_N_UNREGULARIZED`** | `danger` (red) | `Overparameterized (P >= N)` (`Unregularized at high P/N`) | `P ≥ max(3, 0.6 × N_train)` (or for `qda` / `QdaCov`, `P ≥ minClassCount`) | `glm`, `lm`, `lda`, `lda2`, `qda`, `QdaCov`, `multinom`, `polr`, `glmStepAIC`, `lmStepAIC`, `leapBackward`, `leapForward`, `leapSeq` | Unregularized design or class-covariance matrices become rank-deficient or singular. Switch to penalized or shrinkage methods (`glmnet`, `bayesglm`, `sda`, `sparseLDA`, `ridge`). |
| **`DATA_HUNGRY`** | `warning` (amber) | `Data-hungry` (`Data-hungry learner`) | `N_train < 120` | `dnn`, `mlp`, `mlpML`, `mlpWeightDecay`, `mlpWeightDecayML`, `avNNet`, `nnet`, `monmlp`, `xgbDART`, `FH.GBML`, `FIR.DM`, `FRBCS.CHI`, `FRBCS.W`, `FS.HGD`, `GFS.FR.MOGUL`, `GFS.LT.RS`, `GFS.THRIFT`, `HYFIS`, `SLAVE`, `WM`, `ANFIS`, `DENFIS` | Deep/MLP, DART, and genetic fuzzy-rule learners show high CV variance below ~120 training units. Wait for larger cohorts or benchmark against regularized linear/kernel models. |
| **`EST_SLOW`** | `warning` (amber) | `May hit timeout` (`May exceed time limit`) | `time_per_million × N_train × max(1, P) / 1,000,000 > timeLimitMinutes × 60,000` ms | Any enabled learner whose catalog `time_per_million` profile exceeds the configured per-model timeout | Raise **Per-model time limit** (up to `1000` min), reduce `P` via preprocessing or [RFE](rfe-feature-selection.md), or swap in faster implementations such as `ranger` or `glmnet`. |

## Cohort-level warning codes

In addition to per-model pills, the instant Regime Advisor evaluates three core cohort-level warnings:

| Code (Frontend UI) | Backend API Code (`regime-advice`) | Severity | Trigger Condition | Recommended Action |
| :--- | :--- | :--- | :--- | :--- |
| **`MISSING_VALUES`** | `MISSING_WITHOUT_IMPUTATION` | `warning` | `missingPct > 0%` and no `*Impute` token (`medianImpute`, `bagImpute`, `knnImpute`) is selected in Step 1 | Click the one-click **`Add medianImpute`** pill in the Regime Advisor banner, pick another imputer, or enable [mulset - multiset intersection](mulset-multiset-intersection.md) if avoiding imputation. |
| **`SMALL_HOLDOUT`** | `SMALL_HOLDOUT_SET` | `info` (UI) / `warning` (API) | `N_test < 10` effective units (UI requires `N_test > 0`; API checks `N_eff > 0`) | Single-split test metrics have wide confidence intervals. Verify performance using repeated CV in [Training summary](../exploration/training-summary.md), enable the **Parallel Permuted-Label Null Control**, and run [Permutation & sample-size forecast](../exploration/permutation-and-sample-size.md). |
| **`CLASS_IMBALANCE`** | `CLASS_IMBALANCE` | `warning` | `Classification` mode with majority-to-minority `imbalanceRatio ≥ 3.0` | Prioritize AUROC, PR-AUC, Balanced Accuracy, F1, and Kappa over raw Accuracy, and click **`Enable down sampling`** (`minClassCount ≥ 20`) or **`Enable smote sampling`** (`minClassCount < 20`). |

{% hint style="info" %}
When calling `POST /backend/system/pandora/regime-advice` directly (or via the AI Assistant's `get_regime_advice` tool), the backend also emits two supplementary advisory items alongside the three checks above: **`HIGH_DIMENSIONAL`** (`info`, when `P / N ≥ 1.5` and `P ≥ 10`) and **`LOW_EVENT_COUNT`** (`warning`, in Survival mode when `nEvents < 25`).
{% endhint %}

## Study-design guidance: donor grouping vs. train-only batch adjustment

Pairing `Donor / Batch Group ID` with **Train-Only Batch & Covariate Adjustment** protects your model against two distinct failure modes — **biological leakage** (same person in train and test) and **technical shift** (plate, kit lot, or processing batch differences):

* **Cross-sectional multi-batch study (1 row per donor, multiple plates/sites):** Leave `Donor / Batch Group ID` unset (or set it to `batch` only if your scientific question strictly requires **leave-batch-out** generalization) and select the plate/site column inside **Train-Only Batch & Covariate Adjustment** (`eb_combat` or `location_only`). Because every batch appears in both training and test splits under stratified partitioning, frozen training shift estimates calibrate holdout rows cleanly without using outcome labels.
* **Repeated-measures / longitudinal multi-batch study (multiple visits per donor):** Always assign the subject identifier to **`Donor / Batch Group ID`** so all visits from a donor remain strictly inside either training or testing (and inside the same CV fold). Put the separate technical plate/run column in **`Batch / Plate / Site Column`** — or collapse paired visits into one row per donor (`Δ = Tk − T0` or `log₂` fold-rise) with [Longitudinal trajectories](../../discovery/longitudinal-trajectories.md) before training.
* **Avoid `batch == group` collinearity:** Do **not** set the exact same column as both `Donor / Batch Group ID` and `Batch / Plate / Site Column`. Step 1 flags this with an amber warning because donor-disjoint splitting ensures zero overlap between training and holdout IDs — every holdout or leave-site-out batch is treated as **unseen** at test time and passes through **unshifted**. When evaluating true leave-one-site-out transfer, inspect cross-site shift first in [Batch & variance audit (PVCA & ComBat)](../../discovery/pca-analysis/batch-variance-audit.md) and confirm unseen-cohort behavior in [External cohort validation](../exploration/external-cohort-validation.md).
