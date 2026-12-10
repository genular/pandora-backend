---
description: Score up to 10 trained models on an independent cohort CSV with automatic header-name matching, optional median imputation, ROC/calibration, PCA Mahalanobis domain shift, and confounder auditing.
icon: file-circle-check
---

# External cohort validation

Internal cross-validation and single-dataset holdout splits measure reproducibility within one study, whereas **independent external cohort validation** tests whether your signature survives a new site, season, clinical center, or assay batch. Check **1 to 10 trained models** in Stage 3 **Step 2** (`Compare trained models`) and click **`Predict on CSV (N)`** to open the **Predict on New Cohort CSV** wizard (`PredictCohortDialog`). *(If more than 10 models are checked, a **`First 10 will run`** badge notes the per-batch backend cap of **10 models**.)*

{% hint style="tip" %}
Want to try external validation immediately? Filter the [Public Benchmark Atlas](../../../general/workspace/public-benchmark-atlas.md) by **`External Validation Pairs`** and click **`Import Discovery + External Test Pair`** to load matched training and validation CSVs into your [Workspace](../../../general/workspace.md).
{% endhint %}

## Step 1 — Select target CSV & pre-flight feature alignment

Supply an external `.csv` file in either of two ways without losing your Stage 3 context:

* **Workspace CSV selector:** Search and pick any `.csv` already stored in your [Workspace](../../../general/workspace.md) (click **`Refresh`** after external uploads or **`Open Workspace`** to inspect files separately).
* **Inline drag-and-drop / `Browse .csv` zone:** Drop a new external `.csv` directly inside the dialog (with live upload progress bar and **`Cancel`**; disabled on demo servers). The file is saved into your Workspace and immediately profiled **without navigating away from the dialog**.

### Automatic header-name matching pre-flight

Immediately upon selection, PANDORA compares the external CSV's column headers against the exact decoded predictor signature required by your trained split using **automatic header-name matching**:

* Displays a color-coded **Feature Overlap** bar and pill — for example, **`80 / 80 · 100.0%`** — alongside a **`+N extra cols preserved in export`** note confirming that patient IDs, clinical covariates, and unused biomarkers pass straight through into the output CSV untouched.
* Shows target dimensions (`rows × cols`), outcome mode pill (`Classification`, `Regression`, or `Survival`), modeled class badges, and amber `Transform: <token>` chips recording frozen assay transforms (`asinh5`, `asinh150`, `log2_lod`, `clr`) that will be reapplied automatically at inference time.
* **Missing required columns & optional training-median imputation:** When one or more required predictors are absent from the external CSV, an expandable **`Inspect missing (N)`** box lists each missing column name and reveals the optional checkbox **`Impute missing columns using training-set medians`**. Matched columns containing internal `NA` or non-numeric cells trigger an advisory notice reminding you that models without native imputation may output `NA` on affected rows.

{% hint style="warning" %}
**No manual column-remapping UI:** Header alignment is strictly matched by exact column name. If your external dataset uses different naming conventions, capitalization, or punctuation for the same analytes, harmonize headers before uploading (or inspect the file with [Data Intake & Format Doctor](../../../general/workspace/data-intake-doctor.md)) rather than relying on training-median imputation, which replaces a genuinely renamed biomarker with a constant training value.
{% endhint %}

### Optional ground-truth evaluation column(s)

* **`Ground-Truth Evaluation Column`** *(labeled **`Ground-Truth Event (0/1) Column`** in Survival mode)*: Defaults to **`None (Blind cohort prediction)`** when labels are unavailable, or auto-detects and badges a matching target header (**`Auto-detected`** / **`Match`**) to unlock full external validation metrics, calibration curves, and external confounder auditing.
* **`Survival Follow-Up Time Column`** *(Survival mode only)*: Optional follow-up duration selector (also auto-detected when matched) required for external C-index, log-rank `p`, and Hazard Ratio evaluation.
* Click **`Run Batch Inference (N models)`** (a **`Cancel`** button lets you abort in-flight requests cleanly).

<figure><img src="../../../.gitbook/assets/exploration-external-preflight.png" alt="Predict on New Cohort CSV Step 1 pre-flight dialog showing Workspace CSV selector, inline drag-and-drop CSV upload zone, 80 of 80 100.0 percent automatic Feature Overlap bar, auto-detected Ground-Truth Evaluation Column picker, and Run Batch Inference button"><figcaption><p>Step 1 pre-flight alignment inside Predict on New Cohort CSV showing inline .csv upload, automatic header-name overlap status (80 / 80 · 100.0%), extra preserved columns, and optional auto-detected ground truth.</p></figcaption></figure>

### Frozen train-only batch adjustment banner

If the training queue applied **Train-Only Batch & Covariate Adjustment** (`eb_combat`, `location_only`, `ols_residualize`, or `combat_plus_ols`), PANDORA applies the **frozen training-fit parameters** automatically (never refitting on the external cohort) and displays a **`batchAdjustmentReport`** banner at the top of `Summary & Validation`:

* **Blue informational banner:** All external batch labels matched batches observed during training (reporting matched batch count).
* **Amber warning banner (`unseen_passthrough`):** One or more external batches were **unseen** during training — or rows carried missing batch labels. Unseen and unlabeled rows **pass through unshifted** and their batch names and exact row counts are listed transparently so you can evaluate potential residual shift in **`Domain Shift (PCA)`**.

## Results header & 5 summary KPIs

The Step 2 results header tags whether output is **`Blind Prediction`** or **`Validated vs. <column>`**, shows a saved-filename pill once written back to your Workspace, and provides a one-click **`Explain Top Drivers (PDP) →`** handoff straight to [Model interpretation (xAI)](model-interpretation-xai.md) (`Feature Effects`).

Five KPI cards summarize the batch run *(the first three always display; the final two highlighted cards appear when ground truth is selected and adapt to the outcome mode)*:

1. **`Rows Predicted`** — total rows scored (with count of valid evaluated ground-truth rows beneath).
2. **`Active Models`** — succeeded vs. requested learners (for example, `5 / 5`), noting the ensemble aggregation rule (soft-voting **probability average** across active classifiers; averaged predictions/risk scores in Regression and Survival) or surfacing any failed-model alert details.
3. **`Ensemble Agreement`** *(Classification ensemble; displays **`Mean Confidence`** for a single classifier, **`Predicted Mean`** in Regression, or **`Mean Risk Score`** in Survival)* — average percentage of active models agreeing on the consensus predicted class alongside average top-class probability.
4. **`Ensemble AUROC`** *(Regression: **`R²`** with Pearson `r` & Spearman `ρ`; Survival: **`C-Index`** with log-rank `p`)* — headline discrimination card with DeLong 95% CI when binary ground truth is available.
5. **`Ensemble Accuracy`** *(Regression: **`RMSE`** with `MAE`; Survival: **`Hazard Ratio`** with 95% CI)* — headline overall accuracy card alongside Balanced Accuracy and exact Combrisson-Jerbi binomial chance `p`-value.

## Five interactive result tabs

{% tabs %}
{% tab title="Summary & Validation" %}
Model-by-model comparison table pinning the aggregated **Ensemble** row at the top alongside every individual trained model (`Model` with frozen assay-transform chip, `Status` OK/Error pill, `Mean Conf.` bar, `Predicted Class Split` stacked proportion bar — or `Mean ± SD` / `Risk Score (Mean ± SD)` — plus all ground-truth performance columns). When any model encounters a prediction error, an itemized warning alert above the KPIs leaves all surviving models intact.

<figure><img src="../../../.gitbook/assets/exploration-external-summary.png" alt="External validation Summary and Validation tab displaying the five KPI summary cards, Explain Top Drivers PDP handoff, soft-voting Ensemble row, and per-model external performance comparison table"><figcaption><p>Summary &amp; Validation tab with the five KPI cards (Rows Predicted, Active Models, Ensemble Agreement, Ensemble AUROC, and Ensemble Accuracy) and ranked per-model comparison table.</p></figcaption></figure>
{% endtab %}

{% tab title="External ROC & Calibration" %}
Displayed when ground truth supports curve evaluation. Pairs the external **ROC curve** (highlighting the optimal **Youden's J** diamond marker across the ensemble and individual models) with the external **Brier / ECE reliability calibration curve**. Drag the interactive **operating cutoff slider** — or click the quick **`Youden`** (`Optimal Youden's J`) button — to inspect real-time threshold sensitivity/specificity trade-offs on the external population without re-running inference. Includes **`+ Pin`** to add directly to the [Publication Figure Pack](../../../general/figure-pack.md).

<figure><img src="../../../.gitbook/assets/exploration-external-roc-calib.png" alt="External ROC and Calibration tab showing interactive operating cutoff slider with Youden button, external ROC curve with Youden diamond marker, and external Brier and ECE calibration reliability curve"><figcaption><p>External ROC &amp; Calibration tab featuring the interactive decision cutoff slider, one-click Youden button, and external reliability curve for checking calibration drift.</p></figcaption></figure>
{% endtab %}

{% tab title="Domain Shift (PCA)" %}
Projects external cohort rows onto a **training-only reference PCA** (PC1 vs. PC2 fitted strictly on the training matrix — external samples never alter the projection axes) and draws the **95% Mahalanobis distance envelope** (`χ² = 5.99` for 2 degrees of freedom).

* **`% OOD` tab badge & drift banner:** Reports the exact count and percentage of external observations falling outside the 95% training envelope together with a drift-level summary (`in-domain` vs. elevated out-of-distribution drift). High `% OOD` warns of covariate shift, unit mismatch, scaling discrepancies, or an unshifted unseen assay batch — interpret predictions for flagged points cautiously.
* **Color-by toggles:** Switch external point coloring across **`Predicted Class`** *(classification)*, **`In-Domain vs. OOD Drift`**, and **`Confidence`** *(classification top-class probability)*. Export as SVG or `+ Pin` to the Figure Pack.

<figure><img src="../../../.gitbook/assets/exploration-external-domain-shift.png" alt="Domain Shift PCA tab projecting external validation rows onto the training-only PC1-PC2 space with the 95 percent Mahalanobis chi-square 5.99 envelope, OOD percentage badge, and color-by toggles"><figcaption><p>Domain Shift (PCA) projecting external samples onto the frozen training-only PCA reference space bounded by the 95% Mahalanobis envelope (χ² = 5.99).</p></figcaption></figure>
{% endtab %}

{% tab title="Sample Predictions" %}
Row-level scored prediction table preserving original identifiers and extra metadata alongside each model's predicted probability/value, soft-voting ensemble call, ensemble agreement, confidence, optional ground-truth match indicator, and in-domain / OOD flag.
{% endtab %}

{% tab title="Confounder Audit" %}
Shown automatically whenever a ground-truth evaluation column is supplied (plus follow-up time in Survival mode). Embeds the full shared **`ConfounderAuditPanel`** in **`External cohort`** alignment mode so you can verify that the exported **Ensemble** or any individual model score stays independent of external site, batch, age, or sex covariates — complete with multivariable `OR` / `β` / `HR` forest plot, nested incremental value (`ΔAUC` + LRT / `ΔR²` / `ΔC-index`), `Adj. VIF`, proxy checks, and stratified subgroups. See [Confounder independence audit](confounder-audit.md) for full details.
{% endtab %}
{% endtabs %}

## Exporting & saving annotated predictions

Two footer buttons export the full external table containing all original uploaded columns, every per-model prediction/probability, ensemble consensus outputs, confidence/agreement metrics, and domain-shift flags:

* **`Download Full Annotated CSV`** — downloads the scored `.csv` straight to your computer.
* **`Save Annotated CSV to Workspace`** — persists the annotated `.csv` directly into your PANDORA [Workspace](../../../general/workspace.md) (confirming the generated filename in the header badge) so you can reopen it in Stage 1 Discovery for follow-up clustering or longitudinal visualization.
* **Manuscript integration:** Opening **`Manuscript / Report`** in Stage 3 after completing an external validation run automatically attaches an **`Includes External Cohort Validation`** section inside the generated `STAR Methods`, `TRIPOD+AI Checklist`, and `.md` / `.html` exports.
