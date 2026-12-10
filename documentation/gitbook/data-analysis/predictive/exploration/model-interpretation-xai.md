---
description: Model-agnostic explainable AI powered by iml — 1D PDP/ICE/ALE, Friedman H interactions and 2D surfaces, permutation loss, decision-tree surrogates, and Shapley/LIME waterfalls.
icon: diagram-project
---

# Model interpretation (xAI)

The **Model Interpretation** sub-tab provides a modern, model-agnostic explainable AI (**xAI**) workbench built on the R **`iml`** framework. Because every method treats the trained pipeline as a black box taking inputs to predictions, you can inspect linear models, kernel SVMs, random forests, gradient boosters, neural nets, and Cox survival engines on a single unified scale.

## Ranked model bar, toolbar, and KPI strip

* **Ranked model selector bar:** Lists your selected Step 2 learners ordered by performance, marking the top non-flat model with a **trophy** badge and flagging degenerate constant-prediction learners with an amber **`Flat`** guardrail pill. Toggle **`Compare All (N)`** to overlay multiple non-flat models on the same 1D effect plot.
* **`Target Class` selector *(Classification)*:** Choose which predicted class probability to explain.
* **Render switcher (`Interactive | Publication | Split`):** Explore responsive interactive ECharts graphics (with `SVG` download and `+ Pin` to the [Publication Figure Pack](../../../general/figure-pack.md)), server-rendered R publication outputs, or both side by side.
* **`Publication Figure Styling & Advanced Parameters` drawer:** Collapsible RTL drawer exposing ggplot2 theme, color palette, typography, aspect ratio, grid resolution, and sampling settings without cluttering the analysis canvas (see [Side panel & preprocessing](../../discovery/side-panel.md)).
* **KPI summary strip:** Adapts automatically to the active mode (for example, highlighting cross-model directional consensus, peak interaction strength, 80% global attribution footprint, surrogate fidelity `R²`, or exact additive Shapley closure).
* **Stale-plot banner:** Whenever you alter model selection, target class, or parameters after computing a chart, a non-blocking banner prompts you to refresh so displayed plots never silently fall out of sync with active controls.

{% hint style="tip" %}
Computing global H-statistics, 2D surfaces, or Shapley values across dozens of complex models can be expensive. Select a focused group of 2–5 top non-flat learners in Step 2 (and start with consensus-ranked top biomarkers) for snappy turnaround.
{% endhint %}

## Four stepped interpretation modes

{% tabs %}
{% tab title="Feature Effects" %}
Visualizes how varying a single biomarker shifts the model's predicted outcome across its observed range:

* **Effect estimators:**
  * **`PDP + ICE`** — combines the bold cohort-average **Partial Dependence Plot (PDP)** with thin per-patient **Individual Conditional Expectation (ICE)** trajectories. Parallel ICE lines signal an additive main effect; fanning or crossing lines reveal heterogeneous responses or hidden interactions.
  * **`Centered c-ICE`** — anchors every subject's ICE curve at the left edge (`0` change from baseline value) so slope heterogeneity and crossover patterns stand out clearly.
  * **`1D ALE (Unbiased)`** — **Accumulated Local Effects**, preferred when predictors are strongly correlated (common in cytokine panels and gene-coexpression modules) because it avoids evaluating the model on unrealistic extrapolated feature combinations.
* **Instant client-side layer toggles:** Independently toggle the **mean curve**, individual **ICE lines**, shaded **`25–75% IQR`** band *(available on PDP/c-ICE)*, smooth **`LOESS Trend`** macro overlay, and bottom **`Rug`** distribution ticks indicating true sample density.
* **Biomarker selection & multi-feature presets:** Click consensus-ranked feature chips directly, use **`Top 3`** or **`Top 5`** quick buttons for small-multiple comparisons, or click **`Screen 2D Interactions →`** whenever heterogeneous ICE slopes hint at an interaction.
* **Cross-model directional consensus card:** When multiple models are selected, summarizes whether independent algorithm families agree on effect direction (for example, **`5/5 Increase ↑`**).

<figure><img src="../../../.gitbook/assets/exploration-xai-feature-effects.png" alt="Model Interpretation Feature Effects mode showing ranked model pills, PDP plus ICE curve with 25-75 percent IQR shading, LOESS trend, rug ticks, cross-model directional consensus card, and Screen 2D Interactions shortcut"><figcaption><p>Feature Effects mode displaying a 1D PDP + ICE curve with instant IQR, LOESS, and rug overlays alongside the cross-model directional consensus summary.</p></figcaption></figure>
{% endtab %}

{% tab title="Interactions" %}
Quantifies and maps **non-additive two-way biomarker synergies** (cases where the joint effect of features `X` and `Y` differs from the sum of their individual effects):

* **Friedman H-statistic ranking:** Switch between **`Overall H`** (share of prediction variance driven by a feature's interactions with *all* other variables) and **`Pairwise H`** (interaction strength between the focal biomarker and each candidate partner). **Click any bar** to load its 2D response surface immediately.
* **2D response surfaces:** Compare **`2D ALE (Second-Order)`** (pure interaction term unbiased by correlation between `X` and `Y`) against **`2D Joint PDP`** (combined marginal prediction surface). Pick any pair via the **`X × Y`** dropdowns and flip axes with **`Swap`**.
* **Support overlays:** Enable **`Convex Hull`** to outline the empirical joint data boundary and **`Samples`** to scatter actual holdout observations across the surface — avoid over-interpreting extreme corner colors lying outside the observed convex hull.

<figure><img src="../../../.gitbook/assets/exploration-xai-interactions-2d.png" alt="Model Interpretation Interactions mode combining Friedman H-statistic bar rankings with a 2D response surface overlaid with the empirical Convex Hull and observed holdout samples"><figcaption><p>Interactions mode pairing Friedman H-statistic interaction bars with a clickable 2D ALE / Joint PDP surface overlaid with Convex Hull and holdout sample markers.</p></figcaption></figure>
{% endtab %}

{% tab title="Global & Surrogate" %}
Distills complex black-box ensembles into holdout-grounded global attribution rankings and interpretable decision rules across three sub-modes (`Permutation Loss`, `Decision-Tree Surrogate`, or `Combined`):

* **Holdout `Permutation Loss`:** Shuffles one predictor at a time on the holdout set and measures the resulting increase in prediction error (for example, **Brier Score Loss Increase (MSE)** for probabilistic classification). Because it is computed on unseen data, noise features memorized during training stay near `0`. The companion KPI reports the **80% attribution footprint** — how many top features account for 80% of total loss increase. **Click any bar** to open that feature's 1D effect curve in `Feature Effects`.
* **`Decision-Tree Surrogate`:** Fits a shallow, human-readable regression/classification tree of configurable depth (**`2`**, **`3`**, or **`4`**) directly to the black-box model's predictions, displaying the resulting **fidelity `R²`** (how faithfully the tree mirrors the black box), tree diagram, and leaf-level rule summary table (sample count, cohort share, and black-box mean `[IQR]`).
* **`Top 3 in Feature Effects`:** One-click shortcut plotting the top three permutation-loss drivers in `Feature Effects`.

<figure><img src="../../../.gitbook/assets/exploration-xai-global-surrogate.png" alt="Model Interpretation Global and Surrogate mode displaying holdout Permutation Loss Increase bars alongside a depth-limited Decision-Tree Surrogate with fidelity R-squared and leaf rule breakdown"><figcaption><p>Global &amp; Surrogate Combined view pairing holdout Permutation Loss Increase with a depth-controlled Decision-Tree Surrogate and fidelity R² metric.</p></figcaption></figure>
{% endtab %}

{% tab title="Sample Explanations" %}
Decomposes predictions for **individual patients / holdout samples**, ideal for clinical case review and diagnosing false positives, false negatives, or regression outliers:

* **`Shapley` additive waterfall:** Game-theoretic feature attributions (`φ`) stepping cumulatively from the cohort baseline expectation **`E[f(X)]`** to the individual subject's exact prediction **`f(x)`**. Verifies **`Exact Σφ Closure`** and annotates each bar with the patient's raw measured feature value and cohort percentile.
* **`LIME` local surrogate:** Fits a sparse weighted linear model in the local neighborhood of the selected patient, contrasting features supporting (`+`) versus contradicting (`−`) the prediction alongside local **Explanation Fit** (`R²`).
* **`SamplePickerBar`:** Filter holdout observations by cohort chips (e.g., class or error state), search by sample identifier, and activate **side-by-side auto-contrast comparison** to compare the focal sample directly against a contrasting second patient (such as a true responder next to a misclassified non-responder).

<figure><img src="../../../.gitbook/assets/exploration-xai-shapley-waterfall.png" alt="Model Interpretation Sample Explanations mode featuring SamplePickerBar and a Shapley additive waterfall decomposing an individual holdout prediction from baseline E[f(X)] to f(x) with exact closure, feature values, and cohort percentiles"><figcaption><p>Sample Explanations mode displaying an additive Shapley waterfall with Exact Σφ Closure from cohort baseline E[f(X)] to the selected sample's f(x).</p></figcaption></figure>
{% endtab %}
{% endtabs %}

## Incoming cross-tab handoffs

`Model Interpretation` automatically activates the right mode, model, feature(s), or sample when triggered from elsewhere in PANDORA:

* [Variable importance & BTM modules](variable-importance.md) → row **`PDP`**, **`Model Heatmap`** cell click, **`Plot PDP / ICE →`**, or **`Explain top 3 in PDP`** → opens **`Feature Effects`**.
* [SAM differential analysis](sam-analysis.md) → **`Explain Top Hits in PDP →`** or KPI card **`Inspect 1D PDP →`** → opens **`Feature Effects`**.
* [Model diagnostics (ROC, PR, calibration, DCA & cutoffs)](roc-curve-analysis.md) → `Cutoff & Samples` **`Explain in Shapley →`** or `Residuals & Outliers` point click → opens **`Sample Explanations`** (`Shapley`); `Cox HR Forest` feature click → opens **`Feature Effects`**.
* [Permutation & sample-size forecast](permutation-and-sample-size.md) → `PLS-DA VIP` / `PLS-R VIP` feature handoff → opens **`Feature Effects`**.
* [External cohort validation](external-cohort-validation.md) → **`Explain Top Drivers (PDP) →`** → opens **`Feature Effects`**.
