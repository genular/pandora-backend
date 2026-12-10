---
icon: images
description: "Pin SVG and PNG figures from Discovery and Exploration, auto-draft Methods text, and export a publication .zip bundle."
---

# Publication Figure Pack

The **Publication Figure Pack** modal (`el-dialog`, `820 px` on desktop / `96%` width on compact screens) collects figures and companion CSV summary tables as you move through Stage 1 [Data Discovery](../data-analysis/discovery/README.md), Stage 3 [Exploration & validation](../data-analysis/predictive/exploration/README.md), and [External cohort validation](../data-analysis/predictive/exploration/external-cohort-validation.md), then packages them into a single manuscript-ready **`.zip`** archive right in your browser.

Open it at any time by clicking **`Figure Pack (N)`** on the right edge of the [Guided Workflow Stepper](navigation-and-interface.md#guided-workflow-stepper), or press `Ctrl+K` / `⌘K` and choose **Open Publication Figure Pack (.zip)**.

## Pinning panels & browser-local storage

* **How to pin:** Click the **`+ Pin`** button on supported interactive and publication charts across Discovery (Overview, Longitudinal Trajectories, Correlation, Hierarchical Clustering, PVCA-lite, Effect Bars / Mini Volcano) and Exploration (Training Summary, ROC/PR/Calibration/DCA, Variable Importance, xAI, SAM, Permutation & Sample-Size Forecast, and External Validation). Vector **`.svg`** panels (and companion raster **`.png`** images whenever present) are saved directly into the pack.
* **Local IndexedDB persistence:** Pinned items and registered data summaries persist across reloads inside your browser's IndexedDB database (`pandora_figure_pack_v1`, with an automatic in-memory fallback if browser storage is restricted). Because storage is local to the browser profile, pinned panels stay private on your device and are not synced across separate browsers.
* **Quota:** Up to **30 figures** or **40 MB** total per browser storage quota. Remove unused cards (or export and clear the pack) if you approach either limit.

## Tab 1: `Pinned Figures`

The **`Pinned Figures (N)`** tab manages your assembled multi-panel manuscript sequence:

* **Thumbnail cards & metadata badges:** Each card renders a live thumbnail preview, source workflow **stage pill**, and embedded format badges (**`SVG`**, **`PNG`**).
* **Auto-numbered panel labels:** New panels are assigned sequential tokens (`Fig1A`, `Fig1B`, `Fig1C`, …) that you can edit inline to match your journal layout.
* **Editable title & manuscript caption:** Update both the short panel title and full legend/caption text; edits automatically flow into the bundled `METHODS_AND_REPRODUCIBILITY.md` document and receipt JSON.
* **Reorder controls:** Move cards **up** or **down** to lock in final panel numbering.
* **Per-card `Ask AI` handoff:** Automatically rasterizes vector **SVG → PNG** and attaches the figure directly to the docked [AI Assistant](ai-assistant-and-console.md) composer for caption drafting or multimodal visual interpretation.
* **Single-panel download & removal:** Download an individual figure (`.svg` or `.png`), remove a single card, or click **`Clear All`** in the modal footer to start fresh.
* **Attached Data Summaries (`N`):** Lists auxiliary CSV summary artifacts registered during your closed-loop session with per-file **`Save`** buttons.

<figure><img src="../.gitbook/assets/figure-pack-pinned.png" alt="Publication Figure Pack modal Pinned Figures tab displaying auto-numbered Fig1A and Fig1B panel cards with editable titles, captions, reorder buttons, Ask AI action, and export zip button"><figcaption><p>The Pinned Figures tab inside the Publication Figure Pack modal showing panel labels, editable manuscript captions, ordering controls, and the Ask AI trigger.</p></figcaption></figure>

## Tab 2: `Methods & Receipt`

Switch to **`Methods & Receipt`** to inspect and copy machine-generated provenance synchronized with your active dataset, queue settings, and pinned panels:

* **`METHODS_AND_REPRODUCIBILITY.md`:** An auto-drafted methods and reproducibility paragraph summarizing the analysis pipeline and figure inventory, with one-click **`Copy Methods`** and **`Download .md`** buttons.
* **`reproducibility_receipt.json` (schema `1.0.0`):** An expandable, machine-readable provenance receipt capturing pinned panel metadata, labels, source stages, session identifiers, and timestamps, paired with a **`Copy JSON`** button for submission alongside code or supplementary materials.

<figure><img src="../.gitbook/assets/figure-pack-methods.png" alt="Publication Figure Pack Methods and Receipt tab showing auto-drafted METHODS_AND_REPRODUCIBILITY markdown text, Copy and Download buttons, and expandable reproducibility_receipt JSON preview"><figcaption><p>Auto-drafted METHODS_AND_REPRODUCIBILITY.md prose and the expandable reproducibility_receipt.json (schema 1.0.0) inside the Methods &amp; Receipt tab.</p></figcaption></figure>

## Exported `.zip` archive structure

The footer summarizes total pinned figures, companion data artifacts, and estimated bundle size. Click **`Download Publication Bundle (.zip)`** to build and download the archive entirely client-side (via pure-JS ZIP packaging):

```text
pandora_figure_pack_<timestamp>.zip
├── figures/
│   ├── Fig1A_<panel-slug>.svg
│   ├── Fig1A_<panel-slug>.png      # included when a raster companion PNG is present
│   ├── Fig1B_<panel-slug>.svg
│   └── ...
├── data/
│   ├── <summary-artifact>.csv      # all registered auxiliary CSV summaries
│   └── ...
├── METHODS_AND_REPRODUCIBILITY.md
└── reproducibility_receipt.json    # schema version 1.0.0
```

{% hint style="info" %}
**Looking for standalone HTML, BibTeX, or reproducible R scripts?** The Publication Figure Pack builds a **`.zip`** bundle containing `.svg`, `.png`, `.csv`, `.md`, and `.json` files — it does **not** export HTML. To generate a full standalone **`.html`**, **`.md`**, **`.bib`** (BibTeX), or reproducible **`.R`** TRIPOD+AI report for a trained SIMON queue, open the **`Manuscript / Report`** modal inside Stage 3 [Exploration & validation](../data-analysis/predictive/exploration/README.md).
{% endhint %}
