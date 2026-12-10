---
icon: books
description: "Browse and import 24 curated cross-modality immunology and biology benchmark datasets, including 3 external validation pairs."
---

# Public Benchmark Atlas

Click **`Public Import`** in the [Workspace](../workspace.md) toolbar to open the **Public Benchmark Datasets Atlas** modal. PANDORA v2.1.0 ships **24 curated, bundled benchmark datasets** spanning **12 wet-lab techniques** (18 specific assay labels), backed locally by `server/backend/resources/default_datasets/manifest.json` and pre-compressed `.csv.tar.gz` archives so imports complete instantaneously — even in offline or air-gapped deployments.

<figure><img src="../../.gitbook/assets/workspace-benchmark-atlas.png" alt="Public Benchmark Datasets Atlas modal showing ten category filter pills, search input, sortable dataset table, Import Selected button, and row action controls"><figcaption><p>The Public Benchmark Datasets Atlas modal launched from Workspace → Public Import with live modality filter pills and multi-select import.</p></figcaption></figure>

## Filtering, search & bulk actions

* **10 modality & workflow filter pills** with live match counts:
  * `All Datasets` (**24**)
  * `Vaccinology` (**5**)
  * `CyTOF & Flow` (**6**)
  * `Proteomics & Cytokines` (**10**)
  * `Transcriptomics & scRNA` (**6**)
  * `Metabolomics & Microbiome` (**5**)
  * `Epigenetics & Survival` (**2**)
  * `Multi-Omics` (**2**)
  * `External Validation Pairs` (**6** — 3 matched Discovery + External Test pairs)
  * `Official Tutorials` (**5**)
  *(Datasets spanning multiple domains appear under each applicable pill — for example, paired vaccine CyTOF cohorts appear in `Vaccinology`, `CyTOF & Flow`, and `External Validation Pairs`.)*
* **Keyword search:** Filter across disease area, assay/platform, transform cue (`clr`, `BTM`, `asinh5`), task (`Survival`, `Regression`), author/source, or DOI.
* **Sorting & pagination:** Sortable table showing **12** datasets per page.
* **Multi-select & export:** Select checkboxes across rows and click **`Import Selected (N)`** to copy multiple CSVs straight into your active Workspace directory, or click **`Export List`** to export catalog metadata.
* **Per-row actions:**
  * **Eye icon (preview):** Expands the quick-start recipe drawer with an inline **5-row × 10-column** CSV preview.
  * **Download icon:** Downloads the raw `.csv` directly to your workstation.
  * **`+ Import`:** Copies that single benchmark CSV directly into your Workspace.

## Expandable quick-start recipes & paired cohorts

Click any row to open its expandable recipe card, which gives everything needed to reproduce a leak-free PANDORA workflow immediately:

* **Recommended Target(s):** Suggested classification outcomes, continuous regression endpoints, or paired survival time + event columns.
* **Native PANDORA Transform(s):** Suggested assay scaling (`asinh5`, `asinh150`, `log2_lod`, `clr`, `pareto`, `medianImpute`, `center`, `scale`) and whether feature names map to HGNC gene symbols for `BTM/HGNC` Blood Transcription Module enrichment.
* **Group-Aware Split Column:** Highlights the exact subject/donor/mouse identifier (when present) to assign as `groupColumn` in Stage 2 SIMON to block repeated-measure leakage.
* **Provenance:** Plain-language cohort summary, upstream source repository, full literature citation, clickable **DOI** link, and **license badge**.
* **Inline sample preview:** First **5 rows × 10 columns** directly inside the modal plus a **Download Raw CSV** link.
* **One-click paired cohort import:** On any of the 6 paired entries, click **`Import Discovery + External Test Pair`** to place both aligned CSVs into your Workspace together for [External cohort validation](../../data-analysis/predictive/exploration/external-cohort-validation.md):
  1. **CMI-PB Tdap Pertussis Booster PBMC CyTOF** — `cmipb_cytof_discovery` (2020–21, 53 × 52) + `cmipb_cytof_external` (2022–23, 69 × 52).
  2. **Franzosa IBD Gut Microbiome** — `franzosa_ibd_prism_microbiome` (Boston PRISM, 155 × 157) + `franzosa_ibd_netherlands_microbiome` (Dutch NLIBD, 65 × 157).
  3. **Berry Tuberculosis Whole-Blood Transcriptome (GSE19491)** — `berry_tb_uk_transcriptomics` (UK, 140 × 257) + `berry_tb_sa_transcriptomics` (South Africa, 51 × 257).

<figure><img src="../../.gitbook/assets/workspace-benchmark-atlas-expanded.png" alt="Expanded row drawer in the Public Benchmark Atlas displaying recommended targets, native PANDORA transforms, Import Discovery plus External Test Pair button, DOI reference, license badge, and 5-row CSV preview"><figcaption><p>An expanded Atlas entry showing quick-start targets, transforms, provenance/DOI metadata, inline 5-row preview, and paired Discovery + External Test import.</p></figcaption></figure>

{% hint style="tip" %}
Global Administrators can re-sync the 24 bundled datasets at any time (or publish additional institution-specific CSVs into the catalog) under [Administration Center → ML & Public Catalog](../../administration/README.md) using **Sync Default Atlas**.
{% endhint %}

## Complete 24-dataset reference table

All metrics, recommended targets, transforms, grouping columns, paired cohorts, licenses, and DOIs below match `pandora-backend/server/backend/resources/default_datasets/manifest.json` (`schema_version: 1`, `count: 24`).

| # | Dataset title & slug | Technique | Rows × Cols | Sparsity | ML tasks | Recommended target(s) | Native transform(s) | Group col / paired cohort | License & DOI |
| :---: | :--- | :--- | :---: | :---: | :--- | :--- | :--- | :--- | :--- |
| 1 | **CMI-PB Tdap Pertussis Booster - PBMC CyTOF Frequencies (2020-21 Discovery)**<br>`cmipb_cytof_discovery` | Mass Cytometry (CyTOF) | 53 × 52 | 20.28% | Classification, Regression | `infancy_vac`, `d14_anti_PT_IgG_log2` | `clr`, `asinh5` | Paired: `cmipb_cytof_external` | CC BY 4.0<br>[10.1038/s41467-024-54082-0](https://doi.org/10.1038/s41467-024-54082-0) |
| 2 | **CMI-PB Tdap Pertussis Booster - PBMC CyTOF Frequencies (2022-23 External Test)**<br>`cmipb_cytof_external` | Mass Cytometry (CyTOF) | 69 × 52 | 6.27% | External Test, Classification, Regression | `infancy_vac`, `d14_anti_PT_IgG_log2` | `clr`, `asinh5` | Paired: `cmipb_cytof_discovery` | CC BY 4.0<br>[10.1038/s41467-024-54082-0](https://doi.org/10.1038/s41467-024-54082-0) |
| 3 | **Bodenmiller Human PBMC BCR-XL Single-Cell Phospho-CyTOF**<br>`bodenmiller_bcrxl_cytof` | Single-Cell Phospho-CyTOF | 1,000 × 27 | 0.0% | Classification, Unsupervised | `stimulation`, `cell_type` | `asinh5` | Group: `patient_id` | Open Access (MIT / Bioconductor)<br>[10.1038/nbt.2317](https://doi.org/10.1038/nbt.2317) |
| 4 | **Krieg Melanoma Anti-PD-1 Baseline PBMC CyTOF (Small-n Benchmark)**<br>`krieg_antipd1_cytof` | Mass Cytometry (CyTOF) | 20 × 52 | 0.0% | Classification | `immunotherapy_response` | `asinh5` | — | Open Access (Bioconductor)<br>[10.1038/nm.4466](https://doi.org/10.1038/nm.4466) |
| 5 | **Yale IMPACT COVID-19 Longitudinal PBMC Flow Cytometry**<br>`yale_impact_flow` | Flow Cytometry (FACS) | 223 × 72 | 9.06% | Classification, Regression | `icu_binary`, `severity_group`, `clinical_score` | `clr`, `asinh150` | Group: `patient_id` | CC BY 4.0<br>[10.1038/s41586-020-2588-y](https://doi.org/10.1038/s41586-020-2588-y) |
| 6 | **Duggal Master Cyclists Immunosenescence Flow Cytometry (SIMON Demo)**<br>`duggal_cyclists_flow` | Flow Cytometry (FACS) | 195 × 32 | 8.04% | Classification | `outcome` | `center`, `scale` | — | CC BY 4.0<br>[10.1111/acel.12750](https://doi.org/10.1111/acel.12750) |
| 7 | **MGH COVID-19 Emergency Dept Olink Explore Plasma Proteome**<br>`filbin_mgh_olink` | Targeted Proteomics (Olink PEA) | 383 × 263 | 0.01% | Classification | `covid_status`, `severe_28d` | `center`, `scale`, `BTM/HGNC` | — | CC BY 4.0<br>[10.1016/j.xcrm.2021.100287](https://doi.org/10.1016/j.xcrm.2021.100287) |
| 8 | **Overmyer COVID-19 Untargeted LC-MS/MS Plasma Proteome**<br>`overmyer_covid_proteomics` | Untargeted Proteomics (LC-MS/MS) | 129 × 232 | 0.6% | Classification, Regression | `icu_status`, `hospital_free_days_45`, `covid_status` | `log2_lod`, `pareto`, `BTM/HGNC` | — | CC BY 4.0<br>[10.1016/j.cels.2020.10.003](https://doi.org/10.1016/j.cels.2020.10.003) |
| 9 | **Yale IMPACT COVID-19 Multiplex Plasma Cytokines (71-Plex Luminex)**<br>`yale_impact_cytokines` | Multiplex Cytokines (Luminex) | 215 × 81 | 1.64% | Classification, Regression | `icu_binary`, `severity_group`, `np_viral_load` | `log2_lod` | Group: `patient_id` | CC BY 4.0<br>[10.1038/s41586-020-2588-y](https://doi.org/10.1038/s41586-020-2588-y) |
| 10 | **CMI-PB Tdap Vaccine Antigen-Specific Systems Serology (IgG / IgG1-4)**<br>`cmipb_tdap_serology` | Systems Serology (Multiplex Ab) | 133 × 104 | 26.94% | Regression, Classification | `d14_anti_PT_IgG_log2`, `d14_anti_PT_IgG_FC_log2`, `infancy_vac` | `log2_lod` | — | CC BY 4.0<br>[10.1038/s41467-024-54082-0](https://doi.org/10.1038/s41467-024-54082-0) |
| 11 | **VAST Typhoid Vi-PS vs Vi-TT Challenge Systems Serology (SIMON Demo)**<br>`vast_typhoid_serology` | Systems Serology (ELISA / Avidity) | 72 × 23 | 19.26% | Classification | `diagnosis`, `vaccine` | `log2_lod`, `center` | — | CC BY 4.0<br>[10.1016/S0140-6736(17)32149-9](https://doi.org/10.1016/S0140-6736(17)32149-9) |
| 12 | **Sacurine Human Adult Urine LC-HRMS Metabolome (MTBLS404)**<br>`sacurine_urine_metabolomics` | Metabolomics (LC-HRMS) | 183 × 113 | 0.0% | Regression, Classification | `age`, `bmi`, `gender` | `pareto` | — | CeCILL / CC BY 4.0<br>[10.1021/acs.jproteome.5b00354](https://doi.org/10.1021/acs.jproteome.5b00354) |
| 13 | **Franzosa IBD Gut Microbiome - PRISM Discovery Cohort**<br>`franzosa_ibd_prism_microbiome` | Shotgun Metagenomics | 155 × 157 | 0.28% | Classification | `ibd_status`, `diagnosis` | `clr` | Paired: `franzosa_ibd_netherlands_microbiome` | CC BY 4.0<br>[10.1038/s41564-018-0306-4](https://doi.org/10.1038/s41564-018-0306-4) |
| 14 | **Franzosa IBD Gut Microbiome - Netherlands External Test**<br>`franzosa_ibd_netherlands_microbiome` | Shotgun Metagenomics | 65 × 157 | 0.26% | External Test, Classification | `ibd_status`, `diagnosis` | `clr` | Paired: `franzosa_ibd_prism_microbiome` | CC BY 4.0<br>[10.1038/s41564-018-0306-4](https://doi.org/10.1038/s41564-018-0306-4) |
| 15 | **Berry Tuberculosis Whole-Blood Transcriptome - UK Discovery (GSE19491)**<br>`berry_tb_uk_transcriptomics` | Bulk Transcriptomics (Microarray) | 140 × 257 | 0.0% | Classification | `tb_status`, `clinical_group` | `center`, `scale`, `BTM/HGNC` | Paired: `berry_tb_sa_transcriptomics` | Open Access (NCBI GEO)<br>[10.1038/nature09247](https://doi.org/10.1038/nature09247) |
| 16 | **Berry Tuberculosis Whole-Blood Transcriptome - South Africa External Test (GSE19491)**<br>`berry_tb_sa_transcriptomics` | Bulk Transcriptomics (Microarray) | 51 × 257 | 0.0% | External Test, Classification | `tb_status`, `clinical_group` | `center`, `scale`, `BTM/HGNC` | Paired: `berry_tb_uk_transcriptomics` | Open Access (NCBI GEO)<br>[10.1038/nature09247](https://doi.org/10.1038/nature09247) |
| 17 | **Kang IFN-beta Stimulated Human PBMC scRNA-seq (GSE96583)**<br>`kang18_ifnb_pbmc_scrna` | Single-Cell RNA-seq (PBMC) | 800 × 204 | 0.0% | Unsupervised, Classification | `stim`, `cell_type` | `log2_lod`, `BTM/HGNC` | Group: `donor_id` | Open Access (NCBI GEO / Bioconductor)<br>[10.1038/nbt.4042](https://doi.org/10.1038/nbt.4042) |
| 18 | **Hannum Whole-Blood DNA Methylation 450K Aging Clock (GSE40279)**<br>`hannum_methylation_age` | DNA Methylation (Illumina 450K) | 656 × 256 | 0.0% | Regression, Classification | `age_years`, `age_group`, `sex` | `center`, `scale` | — | Open Access (NCBI GEO)<br>[10.1016/j.molcel.2012.10.016](https://doi.org/10.1016/j.molcel.2012.10.016) |
| 19 | **Overmyer COVID-19 Matched Multi-Omics Atlas (4-Assay Integrated)**<br>`overmyer_covid_multiomics` | Integrated Multi-Omics | 129 × 222 | 1.46% | Classification, Regression | `icu_status`, `hospital_free_days_45`, `covid_status` | `medianImpute`, `center`, `scale` | — | CC BY 4.0<br>[10.1016/j.cels.2020.10.003](https://doi.org/10.1016/j.cels.2020.10.003) |
| 20 | **UCI Mice Cortex RPPA Protein Expression (groupColumn Leakage Demo)**<br>`uci_mice_rppa` | RPPA Proteomics | 1,080 × 83 | 1.56% | Classification | `Genotype`, `Treatment`, `class` | `medianImpute`, `center`, `scale` | Group: `MouseID` | CC BY 4.0<br>[10.1371/journal.pone.0129126](https://doi.org/10.1371/journal.pone.0129126) |
| 21 | **IMvigor210 Anti-PD-L1 Immunotherapy Survival & Tumor RNA-seq**<br>`imvigor210_immunotherapy_survival` | Survival & Bulk RNA-seq | 348 × 212 | 0.33% | Survival, Classification | `os_months + os_event`, `binary_response` | `center`, `scale`, `BTM/HGNC` | — | CC BY 3.0<br>[10.1038/nature25501](https://doi.org/10.1038/nature25501) |
| 22 | **Flu Fighters Pediatric LAIV Influenza Vaccine (GitBook Tutorial 1)**<br>`flu_fighters_laiv_vaccine` | Systems Vaccinology (Multi-Assay) | 244 × 161 | 18.98% | Regression, Classification | `h1_hai_gmt_fold_change`, `ph1n1_ha_iga_fold_change` | `medianImpute`, `center`, `scale` | — | CC BY 4.0<br>[10.1038/s41467-023-41180-0](https://doi.org/10.1038/s41467-023-41180-0) |
| 23 | **COVID-19 PITCH Longitudinal Adaptive Immunity (GitBook Tutorial 2)**<br>`covid_pitch_longitudinal` | ELISpot & MSD Serology | 432 × 73 | 39.09% | Unsupervised, Classification | `Disease severity`, `Responder` | `medianImpute`, `center`, `scale` | Group: `Donor ID` | CC BY 4.0<br>[10.1038/s41467-022-28801-y](https://doi.org/10.1038/s41467-022-28801-y) |
| 24 | **COVID-19 PITCH Day-28 Predictors to Month-6 Responder (GitBook Tutorial 2 ML)**<br>`covid_pitch_d28_m6_responder` | ELISpot & MSD Serology | 74 × 55 | 26.29% | Classification | `Responder` | `medianImpute`, `center`, `scale` | — | CC BY 4.0<br>[10.1038/s41467-022-28801-y](https://doi.org/10.1038/s41467-022-28801-y) |
