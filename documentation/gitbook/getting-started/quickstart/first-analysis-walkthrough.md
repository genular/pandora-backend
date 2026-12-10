---
icon: rocket
description: "Five-minute end-to-end tutorial running Discovery, SIMON AutoML, live telemetry, external validation, and report export on the Berry TB cohorts."
---

# 5-minute first analysis

This walkthrough takes you through the full PANDORA v2.1.0 scientific loop — from curated data import to blind external validation and TRIPOD+AI report export — using a landmark paired whole-blood transcriptomics benchmark bundled inside every installation (Berry M.P.R. et al., *Nature* 466, 973–977, 2010; NCBI GEO `GSE19491`; DOI `10.1038/nature09247`).

## Tutorial Cohorts

| Cohort slug | Role | Dimensions | Target `tb_status` breakdown | Notes |
| :--- | :--- | :--- | :--- | :--- |
| `berry_tb_uk_transcriptomics` | Discovery (London, UK) | `140` samples × `257` columns (`0.0%` sparsity) | `62 Active_TB`, `78 Non_TB` | 7 metadata columns (`sample_id`, `tb_status`, `clinical_group`, `age_years`, `sex`, `bcg_vaccinated`, `region`) + 250 unique HGNC genes (e.g., `GBP1`, `GBP5`, `BATF2`, `IFIT3`, `OAS1`, `STAT1`, `FCGR1B`). |
| `berry_tb_sa_transcriptomics` | External test (South Africa) | `51` samples × `257` columns (`0.0%` sparsity) | `20 Active_TB`, `31 Non_TB` | Optional independent geographic cohort aligned to the exact same 250 HGNC gene symbols for Step 5 external validation. |

**Prerequisite:** Sign in at [https://pandora.atomic-lab.org](https://pandora.atomic-lab.org) or your self-hosted Docker instance at `http://localhost:3010`. If you have not created an account yet, see [Account creation](../../general/user-account/account-creation.md).

---

## Step 1: Import from the Public Benchmark Atlas

1. Open **Workspace** from the left sidebar (`#/workspace/index`).
2. Click **Public Benchmark Datasets Atlas** in the upload toolbar.
3. Click the **External Validation Pairs** filter pill (or search `berry`).
4. Expand the row for **Berry Tuberculosis Whole-Blood Transcriptome - UK Discovery (GSE19491)** (`berry_tb_uk_transcriptomics`) to review its recommended target (`tb_status`), suggested transforms (`center`, `scale`), license, DOI link, and 5-row inline CSV preview.
5. Click **Import Discovery + External Test Pair** to copy both `berry_tb_uk_transcriptomics` and `berry_tb_sa_transcriptomics` into your private Workspace in one step (or select only the UK cohort and click **Import Selected**).
6. Close the Atlas dialog and select the imported UK CSV row in the Workspace file browser.

<figure><img src="../../.gitbook/assets/workspace-benchmark-atlas-expanded.png" alt="Expanded row in the PANDORA Public Benchmark Datasets Atlas showing quick-start target and transform recipe, paired cohort import button, citation metadata, and 5-row preview"><figcaption><p>Expanded entry inside the Public Benchmark Datasets Atlas with one-click paired cohort import and inline data preview</p></figcaption></figure>

{% hint style="tip" %}
When uploading your own `.csv`, `.tsv`, `.txt`, `.xlsx`, `.xls`, `.gz`, or `.fcs` files later, keep **Inspect uploads** enabled (or click **Clean & Fix** on an existing file) to run the 24-check [Data Intake & Format Doctor](../../general/workspace/data-intake-doctor.md) before analysis.
{% endhint %}

---

## Step 2: Explore in Stage 1 Data Discovery

1. With `berry_tb_uk_transcriptomics` selected, click **Data Discovery** (from the Workspace action bar, the right-click menu, or the 5-step workflow bar at the top).
2. At the top of the **Data overview** tab, review the **Smart Guide** banner. It automatically profiles columns, suggests grouping variables (`tb_status`, `clinical_group`) with mini class-balance bars, warns on ID-like fields (`sample_id`), and offers a collapsible **Learn** panel explaining what each view shows and what caveats to check. Click **Apply & Plot** to render an initial check quickly.

<figure><img src="../../.gitbook/assets/discovery-smart-guide.png" alt="Stage 1 Data Discovery Smart Guide displaying detected column profiles, grouping chips with class balance bars, preprocessing suggestions, and Apply and Plot controls"><figcaption><p>Stage 1 Discovery Smart Guide highlighting detected assay cues, grouping chips, and quick-start presets</p></figcaption></figure>

3. Switch to the **PCA analysis** tab (`PCA` mode is selected automatically for numeric gene matrices; `MCA` is available for all-categorical tables).
4. In the left **Side panel**, apply the **Standard** preprocessing preset (`center`, `scale`), select `tb_status` (and optionally `clinical_group`) as grouping variables, and exclude the non-gene metadata columns (`sample_id`, `age_years`, `sex`, `bcg_vaccinated`, `region`) from the principal component calculation.
5. Open **Individuals → Individuals factor map → Grouped** (or **Biplot**). The default **Interactive** renderer shows clear separation between `Active_TB` and `Non_TB` samples along the leading interferon-driven axis. You can toggle `Interactive | Publication | Split` at any time, drag a **Box Lasso** or **Polygon Lasso** to compute on-the-fly differential enrichment (`Wilcoxon` or `Welch t-test` with Benjamini-Hochberg FDR `q`-values), and click **+ Pin** to save the plot into your Publication Figure Pack.

<figure><img src="../../.gitbook/assets/discovery-pca-individuals-interactive.png" alt="Interactive PCA Individuals factor map in Stage 1 Discovery with sample grouping colors, mode switcher, and lasso cohort selection toolbar"><figcaption><p>Interactive PCA Individuals factor map with unified Interactive, Publication, and Split controls and lasso selection tools</p></figcaption></figure>

{% hint style="info" %}
Working with a multi-plate, multi-site, or multi-batch dataset? Open **PCA analysis → Batch & Variance (PVCA)** to quantify batch vs. outcome variance with PVCA-lite and marginal PERMANOVA before locking in a train-only correction in Stage 2. See [Batch & variance audit (PVCA & ComBat)](../../data-analysis/discovery/pca-analysis/batch-variance-audit.md).
{% endhint %}

---

## Step 3: Configure Stage 2 SIMON AutoML

1. Click **AutoML** in the top guided workflow bar (or **Predictive → Start** in the sidebar) while `berry_tb_uk_transcriptomics` remains active.
2. In **1. Configure Variables**:
   * Leave **Outcome Mode** set to **Classification**.
   * Set **Response** to `tb_status`.
   * Keep predictor filtering enabled and **exclude all non-gene metadata columns** from predictors: `sample_id`, `clinical_group`, `age_years`, `sex`, `bcg_vaccinated`, and `region`. Excluding `clinical_group` is essential because it encodes `Active_TB` directly and would leak the label; excluding `age_years`, `sex`, and `bcg_vaccinated` keeps them available as external covariates for the Stage 3 [Confounder independence audit](../../data-analysis/predictive/exploration/confounder-audit.md).
   * Click the **Standard** assay preprocessing preset (and optionally include `zv` and `nzv`) so scaling parameters are fitted strictly inside cross-validation training folds.
   * Set **Partition split** to `75%` or `80%` (stratified train/holdout split).
   * *(Optional)* Enable **Parallel Permuted-Label Null Control** to train a paired shuffled-label twin resample (`data_source = 3`) sharing the exact same partition split, so you can verify your real models outperform a true permutation baseline. Leave **Backward Feature Selection (RFE)** turned off when enabling the null control.
3. In **2. Choose ML Algorithms**, review the **Regime Advisor** banner. Because `P = 250` genes exceed `N_train`, it surfaces the cohort's `P/N` ratio, rationale, and per-algorithm risk pills (such as `P_GE_N_UNREGULARIZED` or `EST_SLOW`).
   * For the fastest completion (typically 1–2 minutes depending on host CPU count), click the **Fast Sanity Run** preset chip, or click **Apply Recommended Suite** (`High-Dimensional Omics (P >> N)`) for regularized high-dimensional models such as penalized logistic regression.

<figure><img src="../../.gitbook/assets/predictive-regime-advisor-presets.png" alt="Stage 2 SIMON Package Selection displaying the Regime Advisor banner, P over N diagnostics, six curated algorithm preset chips, and Apply Recommended Suite button"><figcaption><p>Regime Advisor banner and curated preset chips guiding algorithm selection for high-dimensional omics cohorts</p></figcaption></figure>

4. Scroll to **3. Validate & Queue** and click **Validate data**.
5. In the confirmation dialog, review overall sparsity (`0.0%`), sample/feature counts per resample (plus the paired `(Null)` split if toggled), and click **Process** to submit the job. (Queues inherit the dataset filename and can be renamed inline on the Dashboard.)

---

## Step 4: Monitor Live Per-Model Execution Telemetry

1. Navigate to **Dashboard** (`#/dashboard`). While any job is active (`Created`, `Confirmed`, `Queued`, `Processing`, or `Resumed`), the queue table automatically switches to fast polling (`2.5 s`) and shows a live progress badge.
2. Click the expand chevron (`>`) on your new queue row to open the **Live Queue Telemetry** drawer:
   * Inspect header study-design chips (outcome mode, cross-validation strategy, and `Permuted Null Twin` badge when enabled).
   * Track the segmented progress bar (`succeeded`, `failed`, `skipped`, `running`), active-model banner with live elapsed ticker, and trimmed-median ETA (calculated after the first model finishes).
   * Filter the per-model roster table by status or split tab. If any learner skips or hits a constraint, PANDORA reports one of **12 normalized error codes** (such as `TIMEOUT`, `PKG_MISSING`, or `CONVERGENCE`) alongside a remediation hint and expandable raw detail log.
3. Wait for the status badge to turn **Completed** (a completion toast notification also pops up automatically even if you browse another page).

<figure><img src="../../.gitbook/assets/dashboard-telemetry-completed.png" alt="Expanded Dashboard Queue Telemetry drawer for a completed SIMON AutoML run showing study-design chips, full green progress bar, split filter tabs, and per-model duration and status table"><figcaption><p>Completed run inside the expandable Dashboard Queue Telemetry drawer summarizing split counts, timings, and per-model status</p></figcaption></figure>

---

## Step 5: Explore Results & Validate on South Africa Cohort

1. Click **Explore** in the queue's **Operations** column (or **Explore Models →** on the workflow stepper) to open Stage 3 **Exploration** (`#/apps/supervised-learning/start-exploration`).
2. In **Step 1 — Dataset splits**, ensure the primary `Initial` split is checked (if you ran the permuted-label null twin, it appears tagged `Permuted Null -> #<parentId>`).
3. In **Step 2 — Compare trained models**, inspect the **Combrisson-Jerbi Small-Sample Exact Chance** banner above the table showing exact binomial `p < 0.05` and `p < 0.01` thresholds for your holdout size `N`, alongside green `p=...` or amber `Small-sample chance` row pills (and `Delta vs. Null` when a permuted twin completed). Check the top 2–5 non-flat models you want to compare.

<figure><img src="../../.gitbook/assets/exploration-overview-splits-models.png" alt="Stage 3 Predictive Exploration splits and trained models comparison tables showing Combrisson-Jerbi exact chance threshold banner, p-value pills, and evaluation metrics"><figcaption><p>Stage 3 Exploration selector cards displaying dataset splits, Combrisson-Jerbi small-sample chance thresholds, and ranked trained models</p></figcaption></figure>

4. Scroll through the six active analytical sub-tabs below the models table (see the [Exploration & validation](../../data-analysis/predictive/exploration/README.md) section for full details):
   * **Variable Importance** — Inspect ranked biomarkers (`GBP1`, `GBP5`, `BATF2`, `IFIT3`, `OAS1`, `STAT1`, `FCGR1B` commonly rank near the top), switch to **Model Heatmap** or **Consensus Table**, and click **BTM Modules** to see Blood Transcription Module interferon/myeloid enrichment driven by HGNC symbols.
   * **Training Summary** — Compare **CV Fold Distributions**, check the **Train CV vs. Holdout Gap** for overfitting, inspect **Pairwise Significance** (Holm-adjusted paired tests), and view **Tuning Profiles**.
   * **ROC Curve Analysis** — Switch among `ROC & DeLong`, `Precision-Recall`, `Calibration (Brier/ECE)`, `Decision Curve (DCA)`, **`Cutoff & Samples`** (preset thresholds such as `Max Youden's J`, plus an **Explain in Shapley →** button on any individual holdout sample), and **`Confounder Audit`** (select `age_years`, `sex`, and `bcg_vaccinated` to verify the signature's adjusted odds ratio and incremental `ΔAUC`).
   * **Model Interpretation** — View 1D/2D **PDP / ICE / c-ICE / ALE** curves, **H-Statistic** interactions, **Global & Surrogate** decision trees, and local **Shapley & LIME Waterfalls** for individual patients.
   * **SAM** — Drag the live zero-latency **Delta (`Δ`)** slider across the Q-Q corridor and volcano plot to identify FDR-controlled differentially expressed genes.
   * **Permutation & Chance** — Inspect the closed-form analytical null curve, optionally run empirical outer-CV permutations, or open **Sample-Size Forecast** to project performance across larger cohort sizes (`N*`).
5. **Validate on the independent South Africa cohort:**
   * Back in **Step 2 — Compare trained models**, click **Predict on CSV (N)** (scores up to **10** selected models in one batch).
   * Pick `berry_tb_sa_transcriptomics` from your Workspace (or drop a local CSV straight into the dialog).
   * Confirm the automatic header-name pre-flight check matches `250 / 250` (`100%`) required gene columns. (For cohorts missing a few columns, you can optionally tick **Impute missing columns using training-set medians**.)
   * Select `tb_status` as the ground-truth evaluation column (choose **None (Blind cohort prediction)** whenever scoring unlabeled prospective samples) and run validation.
   * Review the five result tabs: **Summary & Validation**, **ROC / Calibration**, **Domain Shift**, **Samples**, and **Confounder Audit**. Download the scored CSV, save it back to Workspace, or click **+ Pin** to add the validation chart to your Figure Pack.

<figure><img src="../../.gitbook/assets/exploration-external-summary.png" alt="Blind External Cohort Validation dialog Summary and Validation tab comparing trained model AUC and classification metrics on the independent South Africa tuberculosis cohort"><figcaption><p>External cohort validation summary scoring trained UK discovery models on the independent South Africa tuberculosis cohort</p></figcaption></figure>

---

## Step 6: Export Reproducible Outputs

PANDORA provides two complementary export tools tailored to manuscript submission and reproducibility archiving:

* **Publication Figure Pack (`.zip`)** — Click **Figure Pack (N)** on the top workflow stepper (or press `Ctrl+K` / `⌘K` and choose `Open Publication Figure Pack (.zip)`). Reorder any charts you pinned across Steps 2–5, edit panel labels (`Fig1A`, `Fig1B`, …) and captions, review the auto-assembled `METHODS_AND_REPRODUCIBILITY.md` and `reproducibility_receipt.json`, and click **Download Publication Bundle (.zip)** to collect all `SVG`/`PNG` panels, auxiliary CSVs, methods text, and JSON provenance in one archive.
* **Manuscript / Report (TRIPOD+AI)** — Click **Manuscript / Report** in the Stage 3 Exploration context header bar to open the report modal, preview the structured sections, copy a tab, or export Markdown (`.md`), standalone formatted HTML (`.html`), BibTeX references (`.bib`), and a reproducible R script (`.R`).

<figure><img src="../../.gitbook/assets/exploration-manuscript-modal.png" alt="Stage 3 Manuscript and Report modal displaying structured TRIPOD+AI methods documentation with download buttons for Markdown, HTML, BibTeX, and reproducible R script"><figcaption><p>Stage 3 Manuscript / Report modal providing TRIPOD+AI methods copy alongside .md, .html, .bib, and .R exports</p></figcaption></figure>

{% hint style="tip" %}
Want an interactive narrative check before writing up results? Press `Ctrl+Shift+A` (`⇧⌘A` on macOS) to open the [AI Assistant](../../general/ai-assistant-and-console.md). You can attach up to 3 visible or pinned plot images and click starter chips such as `Check overfitting gap`, `Audit confounders`, or `Forecast sample size N*`.
{% endhint %}

## Where to Go Next

* Explore the rest of the 24 curated cohorts (including Cox survival, CyTOF, cytokine, and longitudinal multi-omics datasets) in the [Public Benchmark Atlas](../../general/workspace/public-benchmark-atlas.md).
* Learn how to compute per-donor change features (`Δ = Tk − T0`, `log₂ Fold-Rise`, slope) in [Longitudinal trajectories](../../data-analysis/discovery/longitudinal-trajectories.md).
* Configure Continuous Regression or Cox proportional-hazards survival modeling in [Start analysis (SIMON AutoML)](../../data-analysis/predictive/simon/README.md).
* Automate dataset checks, telemetry polling, or plotting calls with [API keys & OpenAPI reference](../../api-and-docs/README.md).
