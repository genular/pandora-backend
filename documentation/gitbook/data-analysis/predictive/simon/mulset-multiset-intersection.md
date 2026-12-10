---
description: Extract complete-case overlapping feature subsets from sparse multi-panel cohorts using the mulset algorithm without imputation.
icon: chart-scatter-3d
---

# mulset - multiset intersection

Real-world translational and multi-omics cohorts often suffer from **block-wise missingness** — for example, when subsets of patients were profiled on different cytokine panels, flow cytometry antibody cocktails, or clinical assay batches. When imputation is scientifically inappropriate (such as filling in an entire unmeasured assay block for half the cohort), enable the **`Intersection Extraction` (Multi-set intersection)** switch in Step 2 of [Start analysis (SIMON AutoML)](README.md).

## How it works

When enabled, PANDORA runs the **`mulset`** algorithm during Step 3 (`Validate data`) to identify shared combinations of predictors that have **zero missing values** across overlapping subsets of subjects. Instead of dropping almost every column (naive complete-case column pruning) or almost every patient (naive row pruning), `mulset` enumerates multiple rectangular, complete-case resample matrices trading off **more features on fewer subjects** against **fewer features on more subjects**.

<figure><img src="../../../.gitbook/assets/mulset.png" alt="Schematic diagram illustrating how the mulset multiset intersection algorithm partitions a sparse dataset into multiple complete-case overlapping feature-by-subject subsets"><figcaption><p>Conceptual overview of mulset: partitioning a sparse matrix with missing assay blocks into multiple complete-case datasets with differing numbers of subjects and shared features.</p></figcaption></figure>

## Using Multi-set intersection in Stage 2

1. In [Start analysis (SIMON AutoML)](README.md) **Step 1**, select your predictors and response without adding a mandatory imputation token if you want strictly observed measurements analyzed.
2. In **Step 2** (right-hand **Selected** panel), toggle on **Intersection Extraction** (`mulset`).
3. In **Step 3**, click **`Validate data`**. The confirmation dialog displays overall `Sparsity %` and lists every complete-case resample partition discovered by `mulset` with its `totalFeatures`, `totalSamples`, and `totalDatapoints` counts.
4. Select one or more well-powered resamples (you can also download individual resample CSVs directly from the dialog for inspection) and click **`Process`** to train your chosen algorithms on each selected subset.
5. Once training finishes, switch between generated resamples in Step 1 of [Exploration & validation](../exploration/README.md) to compare performance across feature-breadth vs. sample-size trade-offs.

{% hint style="tip" %}
If missing values are sparse and scattered randomly within an otherwise shared panel (e.g., `< 10–15%` missing entries rather than whole missing assays), adding `medianImpute`, `knnImpute`, or `bagImpute` in Step 1 usually preserves higher statistical power than splitting the cohort with `mulset`.
{% endhint %}

## When to avoid `mulset`

* **Completely dense tables (`0%` NA):** Produces only the single full matrix, adding unnecessary validation overhead.
* **Random cell-level missingness across hundreds of features:** Almost every sample has a distinct missingness mask, yielding tiny fragmented subsets with too few samples for reliable cross-validation.
* **Below-LOD censored values:** Handle left-censored `<LOD` strings first with **Half-LOD (`<x → x/2`)** in the [Data Intake & Format Doctor](../../../general/workspace/data-intake-doctor.md) before modeling.

## Reference

* `mulset` R package on CRAN: [https://cran.r-project.org/web/packages/mulset/index.html](https://cran.r-project.org/web/packages/mulset/index.html)
