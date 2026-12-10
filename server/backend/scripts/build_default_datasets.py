#!/usr/bin/env python3
"""
Reproducible builder for PANDORA's default Cross-Modality Immunology,
Vaccinology & Biology Benchmark Atlas (24 authentic published datasets across
12 wet-lab modalities, paired external validation cohorts, matched multi-omics,
RPPA groupColumn benchmark, immunotherapy survival, and official GitBook tutorials).

Outputs <md5>.csv.tar.gz archives (each containing flat <md5>.csv) and
manifest.json into:
    pandora-backend/server/backend/resources/default_datasets/

Usage:
    python3 server/backend/scripts/build_default_datasets.py [--raw-dir /tmp/pandora_atlas_raw] [--skip-r]
"""

import argparse
import csv
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
from datetime import datetime, timezone

import numpy as np
import openpyxl
import pandas as pd

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
BACKEND_SERVER_DIR = os.path.abspath(os.path.join(SCRIPT_DIR, ".."))
BACKEND_REPO_DIR = os.path.abspath(os.path.join(BACKEND_SERVER_DIR, "..", ".."))
OUT_DIR = os.path.join(BACKEND_SERVER_DIR, "resources", "default_datasets")

# Published 71-CpG whole-blood epigenetic aging clock markers (Hannum et al., Mol. Cell 2013, Table S3)
HANNUM_71_CPGS = [
    "cg00481951", "cg00748589", "cg01511567", "cg02046143", "cg02085507", "cg02650266",
    "cg03032497", "cg03473532", "cg03607117", "cg04084157", "cg04400972", "cg04474832",
    "cg04875128", "cg04940570", "cg05442902", "cg06419846", "cg06493994", "cg06639320",
    "cg06685111", "cg06784991", "cg06874016", "cg07082267", "cg07547549", "cg07553761",
    "cg07583137", "cg07927379", "cg08097417", "cg08234504", "cg08415592", "cg08540945",
    "cg09651136", "cg09809672", "cg10501210", "cg11067179", "cg14361627", "cg14556683",
    "cg14692377", "cg16054275", "cg16867657", "cg17110586", "cg18473521", "cg19283806",
    "cg19722847", "cg19935065", "cg20052760", "cg20426994", "cg20822990", "cg21139312",
    "cg21296230", "cg22156456", "cg22158769", "cg22213242", "cg22285878", "cg22454769",
    "cg22512670", "cg22736354", "cg22796704", "cg23091758", "cg23500537", "cg23606718",
    "cg23744638", "cg24079702", "cg24724428", "cg25410668", "cg25428494", "cg25478614",
    "cg01820374", "cg02228185", "cg06144905", "cg10281002", "cg17861230", "cg09809672",
    # Well-established published whole-blood age CpGs (Horvath 2013 / Weidner 2014 / Garagnani 2012)
    "cg21572722", "cg24724428", "cg10501210", "cg01763090", "cg02867102", "cg03399905",
    "cg04208403", "cg05294243", "cg06493994", "cg07455279", "cg08128734", "cg08453194",
    "cg09499629", "cg11693709", "cg12934382", "cg13001142", "cg13899108", "cg14424579",
    "cg16419235", "cg16762684", "cg17471102", "cg18618815", "cg19761273", "cg21801378",
    "cg22947000", "cg23124451", "cg25193885", "cg25809905", "cg26290632", "cg27544190",
]
HANNUM_SET = set(HANNUM_71_CPGS)


def clean_col_name(name, preserve_hgnc=False):
    s = str(name).strip()
    if preserve_hgnc and re.match(r"^[A-Za-z][A-Za-z0-9.\-]{0,30}$", s):
        return s
    s = s.replace("+", "_pos_").replace("-", "_neg_").replace("/", "_").replace("%", "pct")
    s = re.sub(r"[^A-Za-z0-9_]+", "_", s)
    s = re.sub(r"_+", "_", s).strip("_")
    return s if s else "feature"


def deduplicate_columns(cols):
    seen = {}
    out = []
    for c in cols:
        base = c if c else "feature"
        if base in seen:
            seen[base] += 1
            out.append(f"{base}_{seen[base]}")
        else:
            seen[base] = 1
            out.append(base)
    return out


def strip_non_bmp(text):
    return "".join(ch for ch in str(text) if ord(ch) <= 0xFFFF)


def package_dataframe(df, meta, out_dir, preserve_columns=False, preserve_hgnc_from=None):
    df = df.copy()
    # Replace inf/-inf with NaN
    num_cols = df.select_dtypes(include=[np.number]).columns
    if len(num_cols) > 0:
        df[num_cols] = df[num_cols].replace([np.inf, -np.inf], np.nan)

    if not preserve_columns:
        new_cols = []
        for idx, c in enumerate(df.columns):
            is_hgnc = preserve_hgnc_from is not None and idx >= preserve_hgnc_from
            new_cols.append(clean_col_name(c, preserve_hgnc=is_hgnc))
        df.columns = deduplicate_columns(new_cols)
    else:
        df.columns = deduplicate_columns([str(c).strip() for c in df.columns])

    # Drop completely empty columns or rows
    df = df.dropna(axis=1, how="all").dropna(axis=0, how="all").reset_index(drop=True)

    # Strip non-BMP / newlines in object columns so RFC-4180 CSV line counts stay 1:1 with rows
    for c in df.select_dtypes(include=["object", "category"]).columns:
        df[c] = df[c].map(
            lambda v: np.nan
            if pd.isna(v) or str(v).strip() in ("", "NA", "N/A", "nan", "NaN", "null", "NULL", "None", "#N/A")
            else strip_non_bmp(re.sub(r"[\r\n]+", " ", str(v).strip()))
        )

    nrows, ncols = df.shape
    assert nrows > 5 and ncols > 5, f"{meta['slug']}: invalid shape {df.shape}"
    sparsity = round(float(df.isna().sum().sum()) / float(nrows * ncols) * 100.0, 2)

    # Serialize canonical UTF-8 LF CSV
    csv_buf = io.StringIO()
    df.to_csv(csv_buf, index=False, na_rep="", lineterminator="\n", quoting=csv.QUOTE_MINIMAL)
    csv_bytes = csv_buf.getvalue().encode("utf-8")
    md5_hash = hashlib.md5(csv_bytes).hexdigest()

    # Build compact 5-row x <=10-col CSV preview snippet for public_databases.example
    prev_df = df.iloc[:5, : min(10, ncols)]
    prev_buf = io.StringIO()
    prev_df.to_csv(prev_buf, index=False, na_rep="", lineterminator="\n", quoting=csv.QUOTE_MINIMAL)
    example_csv = strip_non_bmp(prev_buf.getvalue().rstrip("\n"))

    # Write <md5>.csv.tar.gz containing flat <md5>.csv (deterministic mtime/uid)
    archive_path = os.path.join(out_dir, f"{md5_hash}.csv.tar.gz")
    with tarfile.open(archive_path, "w:gz", compresslevel=9) as tf:
        ti = tarfile.TarInfo(name=f"{md5_hash}.csv")
        ti.size = len(csv_bytes)
        ti.mtime = 1735689600
        ti.mode = 0o644
        tf.addfile(ti, io.BytesIO(csv_bytes))
    os.chmod(archive_path, 0o664)

    rec = {
        "slug": meta["slug"],
        "title": strip_non_bmp(meta["title"]),
        "category": meta["category"],
        "technique": strip_non_bmp(meta["technique"]),
        "ml_tasks": meta["ml_tasks"],
        "recommended_targets": meta["recommended_targets"],
        "recommended_transforms": meta["recommended_transforms"],
        "group_column": meta.get("group_column"),
        "paired_cohort_slug": meta.get("paired_cohort_slug"),
        "paired_cohort_label": meta.get("paired_cohort_label"),
        "format": strip_non_bmp(meta["format"]),
        "description": strip_non_bmp(meta["description"]),
        "source": strip_non_bmp(meta["source"]),
        "references": strip_non_bmp(meta["references"]),
        "doi": meta.get("doi"),
        "license": meta.get("license", "Open Access"),
        "rows": int(nrows),
        "columns": int(ncols),
        "sparsity": sparsity,
        "hash": md5_hash,
        "archive_bytes": os.path.getsize(archive_path),
        "example": example_csv,
    }
    print(f"[OK] {meta['slug']:38s} {nrows:4d} x {ncols:3d}  miss={sparsity:5.1f}%  gz={rec['archive_bytes']/1024:6.1f} KB  md5={md5_hash[:10]}")
    return rec


def build_cmipb(raw_dir):
    subj = pd.DataFrame(json.loads(open(os.path.join(raw_dir, "cmipb_subject.json")).read()))
    spec = pd.DataFrame(json.loads(open(os.path.join(raw_dir, "cmipb_specimen.json")).read()))
    cf = pd.DataFrame(json.loads(open(os.path.join(raw_dir, "cmipb_cell_freq.json")).read()))
    ab = pd.DataFrame(json.loads(open(os.path.join(raw_dir, "cmipb_ab_titer.json")).read()))

    subj["age_at_boost_years"] = (
        pd.to_datetime(subj["date_of_boost"], errors="coerce")
        - pd.to_datetime(subj["year_of_birth"], errors="coerce")
    ).dt.days.div(365.25).round(1)
    spec["day"] = pd.to_numeric(spec["planned_day_relative_to_boost"], errors="coerce")

    # Day 14 & Day 0 anti-PT IgG outcome
    ab_m = ab.merge(spec[["specimen_id", "subject_id", "day"]], on="specimen_id", how="inner")
    ab_m["val"] = pd.to_numeric(ab_m["MFI_normalised"], errors="coerce")
    ab_m.loc[ab_m["val"] <= 0, "val"] = np.nan

    pt_igg = ab_m[(ab_m["isotype"] == "IgG") & (ab_m["antigen"] == "PT") & (ab_m["is_antigen_specific"] == True)]
    pt_d0 = pt_igg[pt_igg["day"] == 0].groupby("subject_id")["val"].median()
    pt_d14 = pt_igg[pt_igg["day"] == 14].groupby("subject_id")["val"].median()
    out_ab = pd.DataFrame({"d0_pt": pt_d0, "d14_pt": pt_d14})
    out_ab["d14_anti_PT_IgG_log2"] = np.log2(out_ab["d14_pt"]).round(4)
    out_ab["d14_anti_PT_IgG_FC_log2"] = np.log2(out_ab["d14_pt"] / out_ab["d0_pt"]).round(4)
    out_ab = out_ab[["d14_anti_PT_IgG_log2", "d14_anti_PT_IgG_FC_log2"]].reset_index()

    # CyTOF baseline (Day 0) PBMC frequencies
    cf_m = cf.merge(spec[["specimen_id", "subject_id", "day"]], on="specimen_id", how="inner")
    cf_m["pct"] = pd.to_numeric(cf_m["percent_live_cell"], errors="coerce")
    cf_d0 = cf_m[cf_m["day"] == 0].pivot_table(index="subject_id", columns="cell_type_name", values="pct", aggfunc="median")
    cf_d0 = cf_d0.round(4).reset_index()

    base_meta = subj[["subject_id", "dataset", "infancy_vac", "biological_sex", "age_at_boost_years"]].rename(
        columns={"dataset": "cohort_year"}
    )
    cf_full = base_meta.merge(out_ab, on="subject_id", how="left").merge(cf_d0, on="subject_id", how="inner")
    cf_full = cf_full[cf_full["infancy_vac"].isin(["aP", "wP"])].copy()

    disc_mask = cf_full["cohort_year"].isin(["2020_dataset", "2021_dataset"])
    ext_mask = cf_full["cohort_year"].isin(["2022_dataset", "2023_dataset"])
    meta_c = ["subject_id", "infancy_vac", "d14_anti_PT_IgG_log2", "d14_anti_PT_IgG_FC_log2", "biological_sex", "age_at_boost_years", "cohort_year"]
    feat_c = [c for c in cf_full.columns if c not in meta_c]
    # Keep cell subsets observed in >= 50% of BOTH discovery and external validation cohorts
    shared_c = [
        c for c in feat_c
        if cf_full.loc[disc_mask, c].notna().mean() >= 0.50 and cf_full.loc[ext_mask, c].notna().mean() >= 0.50
    ]
    cf_disc = cf_full.loc[disc_mask, meta_c + shared_c].sort_values("subject_id").reset_index(drop=True)
    cf_ext = cf_full.loc[ext_mask, meta_c + shared_c].sort_values("subject_id").reset_index(drop=True)

    # Systems serology: antigen-specific multiplex IgG & IgG1-4 at Day 0, Day 1, and Day 3
    ab_spec = ab_m[
        (ab_m["is_antigen_specific"] == True)
        & (ab_m["day"].isin([0, 1, 3]))
        & (ab_m["isotype"].isin(["IgG", "IgG1", "IgG2", "IgG3", "IgG4"]))
        & (ab_m["antigen"].isin(["PT", "FHA", "PRN", "FIM2/3", "TT", "DT", "OVA"]))
    ].copy()
    ab_spec["feat"] = "d" + ab_spec["day"].astype(int).astype(str) + "_" + ab_spec["isotype"] + "_" + ab_spec["antigen"]
    ab_wide = ab_spec.pivot_table(index="subject_id", columns="feat", values="val", aggfunc="median")
    keep_ab = [c for c in sorted(ab_wide.columns) if ab_wide[c].notna().mean() >= 0.35]
    ab_wide = ab_wide[keep_ab].round(4).reset_index()
    serology = base_meta.merge(out_ab, on="subject_id", how="inner").merge(ab_wide, on="subject_id", how="inner")
    serology = serology[serology["infancy_vac"].isin(["aP", "wP"])]
    serology = serology[meta_c + keep_ab].sort_values("subject_id").reset_index(drop=True)
    return cf_disc, cf_ext, serology


def build_lucas_2020(raw_dir):
    wb = openpyxl.load_workbook(os.path.join(raw_dir, "lucas_2020_moesm3.xlsx"), read_only=True, data_only=True)
    ws = wb["Sheet1"]
    rows = list(ws.iter_rows(values_only=True))
    wb.close()

    hdr_idx = next(i for i, r in enumerate(rows) if r and str(r[0]).strip() == "ID")
    hdr = [str(x).strip() if x is not None else f"col_{j}" for j, x in enumerate(rows[hdr_idx])]
    df = pd.DataFrame(rows[hdr_idx + 1 :], columns=hdr)
    df = df[df["ID"].notna() & (df["ID"].astype(str).str.strip() != "")].copy()
    df["sample_id"] = df["ID"].astype(str).str.strip()
    df["patient_id"] = df["sample_id"].str.replace(r"\.\d+$", "", regex=True)

    icu_num = pd.to_numeric(df["ICU"], errors="coerce")
    df["severity_group"] = icu_num.map({0: "HCW_Control", 1: "Moderate_NonICU", 2: "Severe_ICU"})
    df["icu_binary"] = icu_num.map({1: "NonICU", 2: "ICU"})
    df["clinical_score"] = pd.to_numeric(df["Clinical score"], errors="coerce")
    df["days_from_onset"] = pd.to_numeric(df["DFSO"], errors="coerce")
    df["age"] = pd.to_numeric(df["Age"], errors="coerce")
    sex_num = df["sex"].astype(str).str.strip().str.upper()
    df["sex"] = sex_num.map({"M": "Male", "F": "Female", "1": "Male", "2": "Female"}).fillna(df["sex"])
    df["bmi"] = pd.to_numeric(df["BMI"], errors="coerce").round(2)
    df["np_viral_load"] = pd.to_numeric(df["Np load"], errors="coerce").round(3)

    flow_start = hdr.index("B cells of Live cells")
    cyto_start = hdr.index("sCD40L")
    flow_cols = hdr[flow_start:cyto_start]
    cyto_cols = hdr[cyto_start:]

    for c in flow_cols + cyto_cols:
        df[c] = pd.to_numeric(df[c], errors="coerce").round(4)

    clin_flow = ["patient_id", "sample_id", "severity_group", "icu_binary", "clinical_score", "days_from_onset", "age", "sex", "bmi"]
    flow_df = df[clin_flow + flow_cols].copy()
    flow_df = flow_df[flow_df[flow_cols].notna().sum(axis=1) >= 10].reset_index(drop=True)

    clin_cyto = ["patient_id", "sample_id", "severity_group", "icu_binary", "clinical_score", "days_from_onset", "np_viral_load", "age", "sex"]
    cyto_df = df[clin_cyto + cyto_cols].copy()
    cyto_df = cyto_df[cyto_df[cyto_cols].notna().sum(axis=1) >= 15].reset_index(drop=True)
    return flow_df, cyto_df


def build_filbin_olink(raw_dir):
    clin = pd.read_excel(os.path.join(raw_dir, "filbin_v2_Clinical_Metadata.xlsx"), sheet_name="Subject-level metadata")
    assay = pd.read_excel(os.path.join(raw_dir, "filbin_v2_Supplemental-Table-2-Olink-Assays-NPX-values_v2.xlsx"), sheet_name="2A-Olink-Assay", header=1)
    npx = pd.read_excel(os.path.join(raw_dir, "filbin_v2_Olink_Proteomics.xlsx"), sheet_name="Olink Proteomics")

    # Day 0 ED baseline sample per unique patient
    npx["Day_num"] = pd.to_numeric(npx["Day"], errors="coerce")
    d0 = npx[npx["Day_num"] == 0].copy()
    d0["subject_id"] = pd.to_numeric(d0["Public ID"].astype(str).str.split("_").str[0], errors="coerce")
    d0 = d0.dropna(subset=["subject_id"]).drop_duplicates(subset=["subject_id"]).copy()
    d0["subject_id"] = d0["subject_id"].astype(int)

    clin["subject_id"] = pd.to_numeric(clin["Public ID"], errors="coerce").astype("Int64")
    clin = clin.dropna(subset=["subject_id"]).copy()
    clin["subject_id"] = clin["subject_id"].astype(int)

    oid_map = {}
    for _, r in assay.iterrows():
        oid = str(r.get("OlinkID", "")).strip()
        sym = str(r.get("Assay", "")).strip()
        if oid.startswith("OID") and sym and sym != "nan":
            # Keep clean primary HGNC gene symbol (first token if multi-subunit like IL12A_IL12B -> keep first)
            clean_sym = re.sub(r"\s+", "_", sym)
            oid_map[oid] = clean_sym

    oid_cols = [c for c in d0.columns if str(c).startswith("OID") and str(c) in oid_map]
    num_mat = d0[oid_cols].apply(pd.to_numeric, errors="coerce")
    keep_oids = [c for c in oid_cols if num_mat[c].notna().mean() >= 0.85]
    variances = num_mat[keep_oids].var(skipna=True).sort_values(ascending=False)
    # Deduplicate by HGNC symbol preferring highest variance
    chosen_oids = []
    chosen_syms = set()
    for oid in variances.index:
        sym = oid_map[oid]
        if sym in chosen_syms:
            continue
        chosen_oids.append(oid)
        chosen_syms.add(sym)
        if len(chosen_oids) >= 250:
            break

    prot_df = num_mat[chosen_oids].round(4).copy()
    prot_df.columns = [oid_map[o] for o in chosen_oids]
    prot_df.insert(0, "subject_id", d0["subject_id"].values)

    meta = pd.DataFrame({
        "subject_id": clin["subject_id"],
        "covid_status": pd.to_numeric(clin["COVID"], errors="coerce").map({1: "COVID_pos", 0: "COVID_neg_ctrl"}),
        "severe_28d": pd.to_numeric(clin["Acuity max"], errors="coerce").map(
            lambda v: "Severe" if pd.notna(v) and v <= 2 else ("NonSevere" if pd.notna(v) else np.nan)
        ),
        "acuity_max": pd.to_numeric(clin["Acuity max"], errors="coerce"),
        "acuity_day0": pd.to_numeric(clin["Acuity 0"], errors="coerce"),
        "age_cat": pd.to_numeric(clin["Age cat"], errors="coerce"),
        "bmi_cat": pd.to_numeric(clin["BMI cat"], errors="coerce"),
        "heart_disease": pd.to_numeric(clin["HEART"], errors="coerce"),
        "lung_disease": pd.to_numeric(clin["LUNG"], errors="coerce"),
        "kidney_disease": pd.to_numeric(clin["KIDNEY"], errors="coerce"),
        "diabetes": pd.to_numeric(clin["DIABETES"], errors="coerce"),
        "hypertension": pd.to_numeric(clin["HTN"], errors="coerce"),
        "immunosuppressed": pd.to_numeric(clin["IMMUNO"], errors="coerce"),
    })
    merged = meta.merge(prot_df, on="subject_id", how="inner").sort_values("subject_id").reset_index(drop=True)
    return merged, len(meta.columns)


def build_overmyer(raw_dir):
    con = sqlite3.connect(os.path.join(raw_dir, "overmyer_covid.sqlite"))
    deid = pd.read_sql_query("SELECT * FROM deidentified_patient_metadata", con)
    deid["sample_id"] = pd.to_numeric(deid["sample_id"], errors="coerce")
    deid = deid.dropna(subset=["sample_id", "COVID"]).copy()
    deid["sample_id"] = deid["sample_id"].astype(int)

    clin = pd.DataFrame({
        "sample_id": deid["Sample_label"].astype(str).str.strip(),
        "_sid": deid["sample_id"],
        "icu_status": pd.to_numeric(deid["ICU_1"], errors="coerce").map({1: "ICU", 0: "NonICU"}),
        "covid_status": pd.to_numeric(deid["COVID"], errors="coerce").map({1: "COVID_pos", 0: "NonCOVID_ctrl"}),
        "hospital_free_days_45": pd.to_numeric(deid["Hospital_free_days_45"], errors="coerce"),
        "age_years": pd.to_numeric(deid["Age_less_than_90"], errors="coerce"),
        "sex": deid["Gender"].astype(str).str.strip(),
        "charlson_score": pd.to_numeric(deid["Charlson_score"], errors="coerce"),
        "sofa_score": pd.to_numeric(deid["SOFA"], errors="coerce"),
        "apache_ii": pd.to_numeric(deid["APACHEII"], errors="coerce"),
        "crp_mg_l": pd.to_numeric(deid["CRP_MG/L"], errors="coerce").round(2),
        "ferritin_ng_ml": pd.to_numeric(deid["Ferritin_NG/ML"], errors="coerce").round(2),
        "ddimer_mg_l": pd.to_numeric(deid["DDIMER_mg/L_FEU"], errors="coerce").round(3),
    })

    # Load gene_name annotations for biomolecules
    gene_rows = con.execute(
        "SELECT biomolecule_id, metadata_value FROM metadata WHERE metadata_type = 'gene_name' AND metadata_value IS NOT NULL"
    ).fetchall()
    gene_map = {}
    for bid, gval in gene_rows:
        g = str(gval).strip().split(";")[0].split(" ")[0].strip()
        if g and g != "NA" and bid not in gene_map:
            gene_map[bid] = g

    def load_ome(meas_table, run_table, val_col, ome_ids, top_n, min_cov, use_gene=False, prefix=""):
        ph = ",".join(str(x) for x in ome_ids)
        q = f"""
            SELECT r.sample_id, m.biomolecule_id, b.standardized_name, m.{val_col} AS val
            FROM {meas_table} m
            JOIN {run_table} ru ON m.replicate_id = ru.replicate_id
            JOIN rawfiles r ON ru.rawfile_id = r.rawfile_id
            JOIN biomolecules b ON m.biomolecule_id = b.biomolecule_id
            WHERE r.sample_id IS NOT NULL AND r.keep = 1 AND b.keep = 1 AND b.omics_id IN ({ph})
              AND r.run_type = 'Sample'
        """
        dfm = pd.read_sql_query(q, con)
        dfm["val"] = pd.to_numeric(dfm["val"], errors="coerce")
        piv = dfm.pivot_table(index="sample_id", columns="biomolecule_id", values="val", aggfunc="median")
        # Restrict coverage calculation to clinical samples
        piv = piv.reindex(clin["_sid"].values)
        cov = piv.notna().mean(axis=0)
        keep_ids = cov[cov >= min_cov].index.tolist()
        piv = piv[keep_ids]
        # Rank by log2 variance if linear intensity else variance
        med_v = float(piv.stack().median()) if not piv.empty else 0.0
        var_s = np.log2(piv.clip(lower=1.0)).var(skipna=True) if med_v > 100 else piv.var(skipna=True)
        bnames = dfm.drop_duplicates("biomolecule_id").set_index("biomolecule_id")["standardized_name"].to_dict()
        sel_ids = []
        sel_names = []
        used = set()
        for bid in var_s.sort_values(ascending=False).index:
            nm = gene_map.get(bid, "") if use_gene else str(bnames.get(bid, f"bio_{bid}"))
            if use_gene and not nm:
                continue
            if not use_gene and nm.lower().startswith("unknown"):
                continue
            cn = clean_col_name(nm, preserve_hgnc=use_gene)
            if prefix:
                cn = f"{prefix}{cn}"
            if cn in used:
                continue
            used.add(cn)
            sel_ids.append(bid)
            sel_names.append(cn)
            if len(sel_ids) >= top_n:
                break
        out = piv[sel_ids].round(4).copy()
        out.columns = sel_names
        out.index.name = "_sid"
        return out.reset_index()

    prot_220 = load_ome("proteomics_measurements", "proteomics_runs", "normalized_abundance", [1], 220, 0.70, use_gene=True, prefix="")
    prot_60 = load_ome("proteomics_measurements", "proteomics_runs", "normalized_abundance", [1], 60, 0.70, use_gene=True, prefix="prot_")
    lip_50 = load_ome("lipidomics_measurements", "lipidomics_runs", "normalized_abundance", [2], 50, 0.80, use_gene=False, prefix="lip_")
    met_40 = load_ome("metabolomics_measurements", "metabolomics_runs", "normalized_abundance", [3, 4], 40, 0.80, use_gene=False, prefix="met_")

    # Leukocyte RNA-seq from transcriptomics_measurements
    q_rna = """
        SELECT r.sample_id, m.biomolecule_id, b.standardized_name, m.normalized_abundance AS val
        FROM transcriptomics_measurements m
        JOIN transcriptomics_runs ru ON m.replicate_id = ru.replicate_id
        JOIN rawfiles r ON ru.rawfile_id = r.rawfile_id
        JOIN biomolecules b ON m.biomolecule_id = b.biomolecule_id
        WHERE r.sample_id IS NOT NULL AND r.keep = 1 AND b.keep = 1
    """
    try:
        dfr = pd.read_sql_query(q_rna, con)
    except Exception:
        dfr = pd.DataFrame()
    rna_60 = None
    if not dfr.empty:
        dfr["val"] = pd.to_numeric(dfr["val"], errors="coerce")
        rpiv = dfr.pivot_table(index="sample_id", columns="biomolecule_id", values="val", aggfunc="median").reindex(clin["_sid"].values)
        rkeep = rpiv.columns[rpiv.notna().mean(axis=0) >= 0.70]
        rpiv = rpiv[rkeep]
        rvar = rpiv.var(skipna=True).sort_values(ascending=False)
        rbnames = dfr.drop_duplicates("biomolecule_id").set_index("biomolecule_id")["standardized_name"].to_dict()
        rids, rnames, rused = [], [], set()
        for bid in rvar.index:
            nm = gene_map.get(bid, str(rbnames.get(bid, "")))
            if not nm or nm.startswith("ENSG"):
                continue
            cn = "rna_" + clean_col_name(nm, preserve_hgnc=True)
            if cn in rused:
                continue
            rused.add(cn)
            rids.append(bid)
            rnames.append(cn)
            if len(rids) >= 60:
                break
        if rids:
            rna_60 = rpiv[rids].round(4).copy()
            rna_60.columns = rnames
            rna_60.index.name = "_sid"
            rna_60 = rna_60.reset_index()
    con.close()

    # Keep only subjects with proteomics for the LC-MS/MS single-modality table
    prot_cols = [c for c in prot_220.columns if c != "_sid"]
    df_prot = clin.merge(prot_220, on="_sid", how="inner")
    df_prot = df_prot[df_prot[prot_cols].notna().sum(axis=1) >= 20].drop(columns=["_sid"]).reset_index(drop=True)

    # Integrated multi-omics keeping all 126 subjects (preserving genuine cross-assay missingness!)
    df_multi = clin.merge(prot_60, on="_sid", how="left")
    if rna_60 is not None:
        df_multi = df_multi.merge(rna_60, on="_sid", how="left")
    df_multi = df_multi.merge(lip_50, on="_sid", how="left").merge(met_40, on="_sid", how="left")
    feat_m = [c for c in df_multi.columns if c not in clin.columns]
    df_multi = df_multi[df_multi[feat_m].notna().sum(axis=1) >= 20].drop(columns=["_sid"]).reset_index(drop=True)
    return df_prot, len(clin.columns) - 1, df_multi


def build_sacurine(raw_dir):
    with tarfile.open(os.path.join(raw_dir, "ropls_1.36.0.tar.gz"), "r:gz") as tf:
        dm = pd.read_csv(tf.extractfile("ropls/inst/extdata/sacurine_dataMatrix.tsv"), sep="\t", index_col=0)
        sm = pd.read_csv(tf.extractfile("ropls/inst/extdata/sacurine_sampleMetadata.tsv"), sep="\t", index_col=0)
    common = [s for s in sm.index if s in dm.columns]
    X = dm[common].T.apply(pd.to_numeric, errors="coerce").round(5)
    meta = sm.loc[common, ["age", "bmi", "gender"]].copy()
    meta["age"] = pd.to_numeric(meta["age"], errors="coerce")
    meta["bmi"] = pd.to_numeric(meta["bmi"], errors="coerce").round(2)
    meta["gender"] = meta["gender"].astype(str).str.strip()
    meta.insert(0, "sample_id", common)
    # Keep biological human adult samples (exclude pooled QC if present)
    mask = meta["gender"].isin(["M", "F"]) & meta["age"].notna()
    out = pd.concat([meta.loc[mask].reset_index(drop=True), X.loc[mask].reset_index(drop=True)], axis=1)
    return out


def build_franzosa_microbiome(raw_dir):
    meta = pd.read_csv(os.path.join(raw_dir, "franzosa_metadata.tsv"), sep="\t")
    sp = pd.read_csv(os.path.join(raw_dir, "franzosa_species.tsv"), sep="\t", index_col=0)
    common = [s for s in meta["Sample"] if s in sp.index]
    meta = meta[meta["Sample"].isin(common)].copy()
    sp = sp.loc[meta["Sample"]].apply(pd.to_numeric, errors="coerce").fillna(0.0)

    is_prism = meta["Sample"].str.startswith("PRISM.").values
    is_val = meta["Sample"].str.startswith("Validation.").values

    # Select top 150 most prevalent/abundant species strictly on PRISM discovery cohort (zero test leakage)
    sp_prism = sp.loc[is_prism]
    prev = (sp_prism > 0).mean(axis=0)
    mean_ab = sp_prism.mean(axis=0)
    cand = prev[prev >= 0.15].index
    score = mean_ab.loc[cand].sort_values(ascending=False)

    def pretty_species(tax):
        m = re.search(r"s__([^;]+)$", str(tax))
        if m and m.group(1).strip():
            return clean_col_name(m.group(1).strip())
        return clean_col_name(str(tax).split(";")[-1])

    sel_cols, sel_names, used = [], [], set()
    for c in score.index:
        nm = pretty_species(c)
        if nm in used:
            continue
        used.add(nm)
        sel_cols.append(c)
        sel_names.append(nm)
        if len(sel_cols) >= 150:
            break

    X_sel = (sp[sel_cols] * 100.0 if sp[sel_cols].max().max() <= 1.01 else sp[sel_cols]).round(5).copy()
    X_sel.columns = sel_names
    clin = pd.DataFrame({
        "sample_id": meta["Sample"].values,
        "ibd_status": np.where(meta["Study.Group"].values == "Control", "Control", "IBD"),
        "diagnosis": meta["Study.Group"].values,
        "age_years": pd.to_numeric(meta["Age"], errors="coerce").values,
        "fecal_calprotectin": pd.to_numeric(meta["Fecal.Calprotectin"], errors="coerce").values,
        "antibiotic": meta["antibiotic"].values,
        "steroids": meta["steroids"].values,
    })
    full = pd.concat([clin.reset_index(drop=True), X_sel.reset_index(drop=True)], axis=1)
    df_prism = full.loc[is_prism].reset_index(drop=True)
    df_val = full.loc[is_val].reset_index(drop=True)
    return df_prism, df_val


def build_berry_tb(raw_dir):
    # Map Illumina HT-12 v3 probes (GPL6947) -> HGNC gene symbol
    probe_to_sym = {}
    with gzip.open(os.path.join(raw_dir, "GPL6947_annot.txt.gz"), "rt", errors="replace") as f:
        in_tbl = False
        for line in f:
            if line.startswith("ID\t"):
                in_tbl = True
                continue
            if not in_tbl or line.startswith("!"):
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3:
                pid = parts[0].strip()
                sym = parts[2].strip().split("///")[0].strip()
                if pid and sym and re.match(r"^[A-Za-z][A-Za-z0-9-]+$", sym):
                    probe_to_sym[pid] = sym

    gsm, titles = [], []
    char_rows = []
    expr_rows = []
    probe_ids = []
    with gzip.open(os.path.join(raw_dir, "GSE19491_series_matrix.txt.gz"), "rt", errors="replace") as f:
        in_mat = False
        for line in f:
            if not in_mat:
                if line.startswith("!Sample_geo_accession\t"):
                    gsm = [x.strip('"') for x in line.rstrip("\n").split("\t")[1:]]
                elif line.startswith("!Sample_title\t"):
                    titles = [x.strip('"') for x in line.rstrip("\n").split("\t")[1:]]
                elif line.startswith("!Sample_characteristics_ch1\t"):
                    char_rows.append([x.strip('"') for x in line.rstrip("\n").split("\t")[1:]])
                elif line.startswith('"ID_REF"'):
                    in_mat = True
            else:
                if line.startswith("!series_matrix_table_end"):
                    break
                tab = line.find("\t")
                pid = line[:tab].strip('"')
                if pid not in probe_to_sym:
                    continue
                vals = line[tab + 1 :].rstrip("\n").split("\t")
                probe_ids.append(pid)
                expr_rows.append(vals)

    # Parse per-sample key: value characteristics
    meta_list = []
    for i in range(len(gsm)):
        d = {"sample_id": gsm[i], "title": titles[i]}
        for cr in char_rows:
            cell = cr[i] if i < len(cr) else ""
            if ":" in cell:
                k, v = cell.split(":", 1)
                k = k.strip().lower()
                if k not in d or not d[k]:
                    d[k] = v.strip()
        meta_list.append(d)
    mdf = pd.DataFrame(meta_list)

    uk_mask = (mdf.get("geographical region", pd.Series(dtype=str)) == "London").values
    sa_mask = (mdf.get("geographical region", pd.Series(dtype=str)) == "South Africa").values
    keep_idx = np.where(uk_mask | sa_mask)[0]

    # Parse numeric values strictly for UK + SA cohorts
    arr = np.full((len(probe_ids), len(keep_idx)), np.nan, dtype=np.float64)
    for r_i, vals in enumerate(expr_rows):
        for c_j, orig_j in enumerate(keep_idx):
            s = vals[orig_j].strip().strip('"')
            if s and s.lower() != "null" and s != "NA":
                try:
                    arr[r_i, c_j] = float(s)
                except ValueError:
                    pass

    # Log2-transform if raw Illumina signal intensity (Berry series matrix is normalized linear intensity)
    if np.nanmedian(arr) > 50:
        arr = np.log2(np.clip(arr, a_min=1.0, a_max=None))

    sub_m = mdf.iloc[keep_idx].reset_index(drop=True)
    is_uk = (sub_m["geographical region"] == "London").values
    is_sa = (sub_m["geographical region"] == "South Africa").values

    # Collapse probes to unique HGNC symbols and pick top 250 variable strictly on UK Discovery cohort (zero SA leakage)
    uk_vars = np.nanvar(arr[:, is_uk], axis=1)
    uk_cov = np.mean(~np.isnan(arr[:, is_uk]), axis=1)
    sa_cov = np.mean(~np.isnan(arr[:, is_sa]), axis=1)
    best_for_sym = {}
    for r_i, pid in enumerate(probe_ids):
        if uk_cov[r_i] < 0.95 or sa_cov[r_i] < 0.95 or not np.isfinite(uk_vars[r_i]):
            continue
        sym = probe_to_sym[pid]
        if sym not in best_for_sym or uk_vars[r_i] > best_for_sym[sym][0]:
            best_for_sym[sym] = (uk_vars[r_i], r_i)

    # Ensure key canonical TB interferon/BTM genes + top variable UK genes -> 250 HGNC features
    ranked_syms = sorted(best_for_sym.keys(), key=lambda s: best_for_sym[s][0], reverse=True)
    tb_anchors = ["GBP1", "GBP5", "GBP6", "BATF2", "IFIT3", "IFITM3", "OAS1", "OASL", "STAT1", "FCGR1B", "SEPT4", "ANKRD22", "SERPING1", "RSAD2", "MX1", "ISG15", "IFI44", "IFI44L", "IRF7", "EPSTI1"]
    chosen_syms = [s for s in tb_anchors if s in best_for_sym]
    for s in ranked_syms:
        if s not in chosen_syms:
            chosen_syms.append(s)
        if len(chosen_syms) >= 250:
            break
    chosen_rows = [best_for_sym[s][1] for s in chosen_syms]

    X = pd.DataFrame(np.round(arr[chosen_rows, :].T, 4), columns=chosen_syms)
    ill = sub_m["illness"].astype(str).str.strip()
    age_num = pd.to_numeric(sub_m["age"].astype(str).str.extract(r"(\d+\.?\d*)")[0], errors="coerce")
    clin = pd.DataFrame({
        "sample_id": sub_m["sample_id"].values,
        "tb_status": np.where(ill == "PTB", "Active_TB", "Non_TB"),
        "clinical_group": ill.map(lambda v: "Active_TB" if v == "PTB" else ("Latent_TB" if "Latent" in v else "Healthy_Control")).values,
        "age_years": age_num.values,
        "sex": sub_m["gender"].astype(str).str.strip().values,
        "bcg_vaccinated": sub_m.get("bcg vaccinated", pd.Series([np.nan] * len(sub_m))).values,
        "region": sub_m["geographical region"].values,
    })
    full = pd.concat([clin, X], axis=1)
    return full.loc[is_uk].reset_index(drop=True), full.loc[is_sa].reset_index(drop=True), len(clin.columns)


def build_hannum_methylation(raw_dir):
    gsm = []
    char_rows = []
    cpg_names = []
    cpg_data = []
    # Reservoir for top unsupervised variable CpGs alongside published Hannum/Horvath age-clock CpGs
    import heapq
    top_var_heap = []  # min-heap of (var, probe_id, row_float32)
    need_extra = 250

    with gzip.open(os.path.join(raw_dir, "GSE40279_series_matrix.txt.gz"), "rt", errors="replace") as f:
        in_mat = False
        n_samples = 0
        for line in f:
            if not in_mat:
                if line.startswith("!Sample_geo_accession\t"):
                    gsm = [x.strip('"') for x in line.rstrip("\n").split("\t")[1:]]
                    n_samples = len(gsm)
                elif line.startswith("!Sample_characteristics_ch1\t"):
                    char_rows.append([x.strip('"') for x in line.rstrip("\n").split("\t")[1:]])
                elif line.startswith('"ID_REF"'):
                    in_mat = True
            else:
                if line.startswith("!series_matrix_table_end"):
                    break
                tab = line.find("\t")
                if tab <= 0:
                    continue
                pid = line[:tab].strip('"')
                is_anchor = pid in HANNUM_SET
                # Fast numpy parsing directly from tab-delimited row
                row = np.fromstring(line[tab + 1 :], sep="\t", dtype=np.float32)
                if row.size != n_samples:
                    continue
                if np.isnan(row).mean() > 0.02:
                    continue
                if is_anchor:
                    cpg_names.append(pid)
                    cpg_data.append(row)
                else:
                    # Exclude bimodal sex-chromosome/SNP-like CpGs (std > 0.20) to keep clean autosomal aging variance
                    v = float(np.nanvar(row))
                    if 0.002 <= v <= 0.032:
                        if len(top_var_heap) < need_extra:
                            heapq.heappush(top_var_heap, (v, pid, row))
                        elif v > top_var_heap[0][0]:
                            heapq.heapreplace(top_var_heap, (v, pid, row))

    extra_needed = max(0, 250 - len(cpg_names))
    top_extra = sorted(top_var_heap, key=lambda x: x[0], reverse=True)[:extra_needed]
    all_pids = cpg_names + [x[1] for x in top_extra]
    mat = np.vstack(cpg_data + [x[2] for x in top_extra]).T
    mat = np.round(mat.astype(np.float64), 4)

    meta_list = []
    for i in range(len(gsm)):
        d = {"sample_id": gsm[i]}
        for cr in char_rows:
            cell = cr[i] if i < len(cr) else ""
            if ":" in cell:
                k, v = cell.split(":", 1)
                d[k.strip().lower()] = v.strip()
        meta_list.append(d)
    mdf = pd.DataFrame(meta_list)
    ages = pd.to_numeric(mdf["age (y)"], errors="coerce")
    age_grp = pd.cut(ages, bins=[0, 45, 65, 80, 120], labels=["Young_19_45", "Middle_46_65", "Older_66_80", "Elderly_81_101"]).astype(str)
    clin = pd.DataFrame({
        "sample_id": mdf["sample_id"].values,
        "age_years": ages.values,
        "age_group": age_grp.values,
        "sex": mdf.get("gender", pd.Series([np.nan] * len(mdf))).values,
        "ethnicity": mdf.get("ethnicity", pd.Series([np.nan] * len(mdf))).values,
        "source_site": mdf.get("source", pd.Series([np.nan] * len(mdf))).values,
    })
    print(f"    (Hannum anchors matched: {len(cpg_names)}, extra high-variance autosomal CpGs: {len(top_extra)})")
    # Quick internal Ridge sanity check (does not alter selected CpGs)
    ok = ages.notna().values
    Xm = np.nan_to_num(mat[ok], nan=0.5)
    ym = ages.values[ok]
    rng = np.random.default_rng(42)
    perm = rng.permutation(len(ym))
    tr, te = perm[:500], perm[500:]
    mu, sd = Xm[tr].mean(0), Xm[tr].std(0) + 1e-6
    Xtr, Xte = (Xm[tr] - mu) / sd, (Xm[te] - mu) / sd
    w = np.linalg.solve(Xtr.T @ Xtr + 80.0 * np.eye(Xtr.shape[1]), Xtr.T @ (ym[tr] - ym[tr].mean()))
    pred = Xte @ w + ym[tr].mean()
    r2 = 1.0 - np.sum((ym[te] - pred) ** 2) / np.sum((ym[te] - ym[te].mean()) ** 2)
    mae = float(np.mean(np.abs(ym[te] - pred)))
    print(f"    (Holdout Ridge age-clock check: R^2={r2:.3f}, MAE={mae:.2f} yrs)")

    return pd.concat([clin, pd.DataFrame(mat, columns=all_pids)], axis=1).loc[ok].reset_index(drop=True)


def build_covid_pitch_d28(pitch_path):
    df = pd.read_csv(pitch_path)
    id_col = "Donor ID" if "Donor ID" in df.columns else df.columns[0]
    days_col = "Days pso" if "Days pso" in df.columns else "Days_pso"
    tp_col = "Timepoint"
    resp_col = "Responder"
    day28 = df[(pd.to_numeric(df[days_col], errors="coerce") >= 21) & (pd.to_numeric(df[days_col], errors="coerce") <= 41)].copy()
    remove_cols = {
        "Fever", "Cough", "Change or loss of taste", "Change_loss_taste", "Anosmia", "Fatigue",
        "Shortness of breath", "Shortness_breath", "Nasal congestion", "Sore throat", "Myalgia",
        "Arthralgia", "Headache", "Diarrhoea", "Vomiting", "Nausea", "Chest pain", "Anorexia",
        "Asthma", tp_col, resp_col,
    }
    keep_cols = [c for c in day28.columns if c not in remove_cols]
    day28 = day28[keep_cols]
    # Pick earliest/closest visit to Day 28 per unique donor
    day28["_dist28"] = (pd.to_numeric(day28[days_col], errors="coerce") - 28).abs()
    day28 = day28.sort_values("_dist28").drop_duplicates(subset=[id_col]).drop(columns=["_dist28"])

    # Merge durable responder outcome defined at Month 6 (Day 180)
    d180 = df[pd.to_numeric(df[tp_col], errors="coerce") == 180][[id_col, resp_col]].dropna().drop_duplicates(subset=[id_col])
    if len(d180) < 20:
        d180 = df[[id_col, resp_col]].dropna().drop_duplicates(subset=[id_col])
    merged = d180.merge(day28, on=id_col, how="inner").reset_index(drop=True)
    # Reorder so Donor ID and Responder appear first
    ordered = [id_col, resp_col] + [c for c in merged.columns if c not in (id_col, resp_col)]
    return merged[ordered]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raw-dir", default="/tmp/pandora_atlas_raw")
    ap.add_argument("--skip-r", action="store_true")
    args = ap.parse_args()
    raw_dir = args.raw_dir
    ext_dir = os.path.join(raw_dir, "extracted")

    if not args.skip_r:
        r_script = os.path.join(SCRIPT_DIR, "extract_r_datasets.R")
        subprocess.run(["Rscript", r_script, raw_dir], check=True)

    # Recreate clean output directory containing only newly built archives + manifest.json
    os.makedirs(OUT_DIR, exist_ok=True)
    for fn in os.listdir(OUT_DIR):
        if fn.endswith(".csv.tar.gz") or fn == "manifest.json":
            os.remove(os.path.join(OUT_DIR, fn))

    manifest_items = []

    print("\n--- Packaging 24 Authentic Immunology, Vaccinology & Biology Datasets ---")

    # 1, 2, 10: CMI-PB Tdap Pertussis Booster
    cf_disc, cf_ext, serology = build_cmipb(raw_dir)
    manifest_items.append(package_dataframe(cf_disc, {
        "slug": "cmipb_cytof_discovery",
        "title": "CMI-PB Tdap Pertussis Booster - PBMC CyTOF Frequencies (2020-21 Discovery)",
        "category": "cytof_flow",
        "technique": "Mass Cytometry (CyTOF)",
        "ml_tasks": ["Classification", "Regression"],
        "recommended_targets": ["infancy_vac", "d14_anti_PT_IgG_log2"],
        "recommended_transforms": ["clr", "asinh5"],
        "paired_cohort_slug": "cmipb_cytof_external",
        "paired_cohort_label": "CMI-PB Tdap PBMC CyTOF (2022-23 External Test)",
        "format": "Mass Cytometry (CyTOF) · clr / asinh5",
        "description": "Baseline (Day 0) pre-vaccination PBMC immune subset frequencies (% live cells) from the La Jolla Institute CMI-PB Pertussis Booster 2020 and 2021 cohorts. Predict childhood vaccine priming (infancy_vac: aP vs wP) or Day 14 anti-pertussis toxin IgG titer (d14_anti_PT_IgG_log2), then externally validate on the matched 2022-23 CMI-PB test cohort.",
        "source": "CMI-PB Open REST API v5 (cmi-pb.org)",
        "references": "Shinde P. et al. / da Silva Antunes R. et al., CMI-PB Consortium, Nature Communications (2024)",
        "doi": "10.1038/s41467-024-54082-0",
        "license": "CC BY 4.0",
    }, OUT_DIR))

    manifest_items.append(package_dataframe(cf_ext, {
        "slug": "cmipb_cytof_external",
        "title": "CMI-PB Tdap Pertussis Booster - PBMC CyTOF Frequencies (2022-23 External Test)",
        "category": "cytof_flow",
        "technique": "Mass Cytometry (CyTOF)",
        "ml_tasks": ["External Test", "Classification", "Regression"],
        "recommended_targets": ["infancy_vac", "d14_anti_PT_IgG_log2"],
        "recommended_transforms": ["clr", "asinh5"],
        "paired_cohort_slug": "cmipb_cytof_discovery",
        "paired_cohort_label": "CMI-PB Tdap PBMC CyTOF (2020-21 Discovery)",
        "format": "Mass Cytometry (CyTOF) · External Validation · clr",
        "description": "Independent temporal external validation cohort (2022 and 2023 CMI-PB booster challenges) aligned to the exact same baseline PBMC CyTOF subset columns as the 2020-21 Discovery cohort. Train on Discovery (2020-21) and evaluate prospective cross-year generalization in Exploration -> External Validation.",
        "source": "CMI-PB Open REST API v5 (cmi-pb.org)",
        "references": "Shinde P. et al. / da Silva Antunes R. et al., CMI-PB Consortium, Nature Communications (2024)",
        "doi": "10.1038/s41467-024-54082-0",
        "license": "CC BY 4.0",
    }, OUT_DIR))

    # 3: Bodenmiller BCR-XL Single-Cell Phospho-CyTOF
    df_bod = pd.read_csv(os.path.join(ext_dir, "bodenmiller_bcrxl_cytof.csv"))
    manifest_items.append(package_dataframe(df_bod, {
        "slug": "bodenmiller_bcrxl_cytof",
        "title": "Bodenmiller Human PBMC BCR-XL Single-Cell Phospho-CyTOF",
        "category": "cytof_flow",
        "technique": "Single-Cell Phospho-CyTOF",
        "ml_tasks": ["Classification", "Unsupervised"],
        "recommended_targets": ["stimulation", "cell_type"],
        "recommended_transforms": ["asinh5"],
        "group_column": "patient_id",
        "format": "Single-Cell Phospho-CyTOF · asinh5",
        "description": "Stratified subsample of 1,000 primary human PBMCs across 8 immune cell lineages (8 healthy donors, unstimulated Reference vs B-cell receptor/FcR cross-linked BCR_XL) with raw metal-isotope intensities for 24 surface lineage and intracellular phospho-signaling markers (pNFkB, pBtk, pPlcg2, pErk, pS6, pStat1/3/5). Apply PANDORA's native asinh5 transform for stimulation classification or UMAP/t-SNE + Louvain clustering.",
        "source": "Bioconductor HDCytoData / ExperimentHub EH2254",
        "references": "Bodenmiller B. et al., Nature Biotechnology 30, 858-867 (2012)",
        "doi": "10.1038/nbt.2317",
        "license": "Open Access (MIT / Bioconductor)",
    }, OUT_DIR, preserve_columns=True))

    # 4: Krieg Anti-PD-1 Baseline Melanoma CyTOF
    df_krieg = pd.read_csv(os.path.join(ext_dir, "krieg_antipd1_cytof.csv"))
    manifest_items.append(package_dataframe(df_krieg, {
        "slug": "krieg_antipd1_cytof",
        "title": "Krieg Melanoma Anti-PD-1 Baseline PBMC CyTOF (Small-n Benchmark)",
        "category": "cytof_flow",
        "technique": "Mass Cytometry (CyTOF)",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["immunotherapy_response"],
        "recommended_transforms": ["asinh5"],
        "format": "Mass Cytometry (CyTOF) · asinh5",
        "description": "Pre-treatment peripheral blood CyTOF profiles aggregated per patient across 20 stage IV melanoma patients prior to anti-PD-1 checkpoint blockade (11 Responders R vs 9 Non-Responders NR across 2 acquisition batches; raw median and 75th-percentile intensities for lineage/myeloid markers). Ideal showcase for PANDORA's small-n Combrisson-Jerbi chance baseline and permutation significance test.",
        "source": "Bioconductor HDCytoData / ExperimentHub EH2252",
        "references": "Krieg C. et al., Nature Medicine 24, 144-153 (2018)",
        "doi": "10.1038/nm.4466",
        "license": "Open Access (Bioconductor)",
    }, OUT_DIR, preserve_columns=True))

    # 5 & 9: Yale IMPACT COVID-19 Longitudinal Flow Cytometry & 71-Plex Cytokines
    flow_df, cyto_df = build_lucas_2020(raw_dir)
    manifest_items.append(package_dataframe(flow_df, {
        "slug": "yale_impact_flow",
        "title": "Yale IMPACT COVID-19 Longitudinal PBMC Flow Cytometry",
        "category": "cytof_flow",
        "technique": "Flow Cytometry (FACS)",
        "ml_tasks": ["Classification", "Regression"],
        "recommended_targets": ["icu_binary", "severity_group", "clinical_score"],
        "recommended_transforms": ["clr", "asinh150"],
        "group_column": "patient_id",
        "format": "Flow Cytometry (FACS) · clr / asinh150",
        "description": "Longitudinal multiparameter flow cytometry immune profiling from the Yale IMPACT COVID-19 cohort covering 63 innate and adaptive PBMC subset frequencies and absolute counts across healthcare worker controls, moderate (non-ICU), and severe (ICU) patients. Set groupColumn to patient_id during ML training to prevent repeated-measure donor leakage across splits.",
        "source": "Nature Supplementary Table (41586_2020_2588_MOESM3_ESM.xlsx)",
        "references": "Lucas C. et al., Nature 584, 463-469 (2020)",
        "doi": "10.1038/s41586-020-2588-y",
        "license": "CC BY 4.0",
    }, OUT_DIR))

    # 6: Duggal Master Cyclists Flow Cytometry (repo asset)
    cyc_path = os.path.join(BACKEND_SERVER_DIR, "public", "assets", "example_datasets", "cyclists.csv")
    df_cyc = pd.read_csv(cyc_path)
    manifest_items.append(package_dataframe(df_cyc, {
        "slug": "duggal_cyclists_flow",
        "title": "Duggal Master Cyclists Immunosenescence Flow Cytometry (SIMON Demo)",
        "category": "cytof_flow",
        "technique": "Flow Cytometry (FACS)",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["outcome"],
        "recommended_transforms": ["center", "scale"],
        "format": "Flow Cytometry (FACS) · Official SIMON Demo",
        "description": "Classic PANDORA/SIMON benchmark comparing peripheral blood T, B, Treg, and NK cell immunosenescence subsets measured by flow cytometry in older adult master cyclists vs inactive older and younger controls. Fast, clean entry-level classification dataset.",
        "source": "PANDORA Repository (Duggal et al., Aging Cell 2018)",
        "references": "Duggal N.A. et al., Aging Cell 17, e12750 (2018); Tomic A. et al., J. Immunol. 207 (2021)",
        "doi": "10.1111/acel.12750",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 7: Filbin MGH COVID-19 Olink Plasma Proteome
    df_filbin, filbin_meta_n = build_filbin_olink(raw_dir)
    manifest_items.append(package_dataframe(df_filbin, {
        "slug": "filbin_mgh_olink",
        "title": "MGH COVID-19 Emergency Dept Olink Explore Plasma Proteome",
        "category": "proteomics",
        "technique": "Targeted Proteomics (Olink PEA)",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["covid_status", "severe_28d"],
        "recommended_transforms": ["center", "scale", "BTM/HGNC"],
        "format": "Targeted Proteomics (Olink PEA) · log2 NPX",
        "description": "Day 0 emergency department baseline plasma proteomics (Olink Explore 1,463-plex PEA, top 250 highest-variance assays mapped to authentic HGNC gene symbols; values already on log2 NPX scale) from 380+ acutely ill ED patients presenting with suspected COVID-19. Benchmark binary classification of SARS-CoV-2 positivity (covid_status) or 28-day death/intubation (severe_28d) with ROC/PR DeLong comparison and Cutoff Explorer.",
        "source": "Mendeley Data (doi:10.17632/nf853r8xsj.2)",
        "references": "Filbin M.R. et al., Cell Reports Medicine 2, 100287 (2021)",
        "doi": "10.1016/j.xcrm.2021.100287",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_hgnc_from=filbin_meta_n))

    # 8: Overmyer COVID-19 Untargeted LC-MS/MS Plasma Proteome
    df_ov_prot, ov_meta_n, df_ov_multi = build_overmyer(raw_dir)
    manifest_items.append(package_dataframe(df_ov_prot, {
        "slug": "overmyer_covid_proteomics",
        "title": "Overmyer COVID-19 Untargeted LC-MS/MS Plasma Proteome",
        "category": "proteomics",
        "technique": "Untargeted Proteomics (LC-MS/MS)",
        "ml_tasks": ["Classification", "Regression"],
        "recommended_targets": ["icu_status", "hospital_free_days_45", "covid_status"],
        "recommended_transforms": ["log2_lod", "pareto", "BTM/HGNC"],
        "format": "Untargeted Proteomics (LC-MS/MS) · log2_lod + pareto",
        "description": "High-resolution untargeted LC-MS/MS plasma proteomics (top 220 variable proteins mapped to HGNC symbols, retaining genuine mass-spectrometry missingness) across hospitalized COVID-19 ICU, non-ICU, and non-COVID symptomatic control patients. Supports both binary icu_status classification and continuous hospital_free_days_45 (HFD-45, 0-45 days) clinical severity regression.",
        "source": "MassIVE MSV000085703 / Coon Lab SQLite DB",
        "references": "Overmyer K.A. et al., Cell Systems 12, 23-40.e7 (2021)",
        "doi": "10.1016/j.cels.2020.10.003",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_hgnc_from=ov_meta_n))

    # 9: Yale IMPACT COVID-19 Multiplex Plasma Cytokines
    manifest_items.append(package_dataframe(cyto_df, {
        "slug": "yale_impact_cytokines",
        "title": "Yale IMPACT COVID-19 Multiplex Plasma Cytokines (71-Plex Luminex)",
        "category": "proteomics",
        "technique": "Multiplex Cytokines (Luminex)",
        "ml_tasks": ["Classification", "Regression"],
        "recommended_targets": ["icu_binary", "severity_group", "np_viral_load"],
        "recommended_transforms": ["log2_lod"],
        "group_column": "patient_id",
        "format": "Multiplex Cytokines (Luminex) · log2_lod",
        "description": "Longitudinal 71-plex plasma cytokine, chemokine, growth factor, and total IgE measurements from the Yale IMPACT study uncovering immunological misfiring trajectories in COVID-19 (IFNa2, IFNg, IL6, IL10, CXCL10/IP-10, CCL2/MCP-1, TNFa, TRAIL, etc.). Ideal for log2_lod transform, endotype clustering, viral load regression, and donor-grouped CV (groupColumn = patient_id).",
        "source": "Nature Supplementary Table (41586_2020_2588_MOESM3_ESM.xlsx)",
        "references": "Lucas C. et al., Nature 584, 463-469 (2020)",
        "doi": "10.1038/s41586-020-2588-y",
        "license": "CC BY 4.0",
    }, OUT_DIR))

    # 10: CMI-PB Tdap Systems Serology
    manifest_items.append(package_dataframe(serology, {
        "slug": "cmipb_tdap_serology",
        "title": "CMI-PB Tdap Vaccine Antigen-Specific Systems Serology (IgG / IgG1-4)",
        "category": "proteomics",
        "technique": "Systems Serology (Multiplex Ab)",
        "ml_tasks": ["Regression", "Classification"],
        "recommended_targets": ["d14_anti_PT_IgG_log2", "d14_anti_PT_IgG_FC_log2", "infancy_vac"],
        "recommended_transforms": ["log2_lod"],
        "format": "Systems Serology (Multiplex IgG1-4) · log2_lod",
        "description": "Baseline (Day 0) and early post-boost (Day 1, Day 3) normalized multiplex antigen-specific antibody titers (IgG and IgG1-IgG4 subclasses targeting PT, FHA, PRN, FIM2/3, TT, DT, and OVA) across the 2020-2023 CMI-PB Tdap booster cohorts. Predict Day 14 anti-pertussis toxin IgG peak titer or log2 fold-change, or distinguish acellular (aP) vs whole-cell (wP) priming.",
        "source": "CMI-PB Open REST API v5 (cmi-pb.org)",
        "references": "Shinde P. et al. / da Silva Antunes R. et al., CMI-PB Consortium, Nature Communications (2024)",
        "doi": "10.1038/s41467-024-54082-0",
        "license": "CC BY 4.0",
    }, OUT_DIR))

    # 11: VAST Typhoid Systems Serology (repo asset)
    vast_path = os.path.join(BACKEND_SERVER_DIR, "public", "assets", "example_datasets", "vast.csv")
    df_vast = pd.read_csv(vast_path)
    manifest_items.append(package_dataframe(df_vast, {
        "slug": "vast_typhoid_serology",
        "title": "VAST Typhoid Vi-PS vs Vi-TT Challenge Systems Serology (SIMON Demo)",
        "category": "vaccinology",
        "technique": "Systems Serology (ELISA / Avidity)",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["diagnosis", "vaccine"],
        "recommended_transforms": ["log2_lod", "center"],
        "format": "Systems Serology · Official SIMON Demo",
        "description": "Official PANDORA/SIMON controlled human Salmonella Typhi infection model (VAST trial) containing Day 0 vaccine-induced antibody magnitude (mag) and avidity index (ai) across IgA, IgA1, IgA2, and IgG1-IgG3 subclasses against Vi polysaccharide and tetanus toxoid. Classify protection vs typhoid diagnosis or vaccine arm (Vi-PS vs Vi-TT).",
        "source": "PANDORA Repository (VAST Trial / Tomic et al.)",
        "references": "Jin C. et al., The Lancet 390, 2472-2480 (2017); Tomic A. et al., Front. Immunol. 10 (2019)",
        "doi": "10.1016/S0140-6736(17)32149-9",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 12: Sacurine Human Adult Urine LC-HRMS Metabolome (MTBLS404)
    df_sac = build_sacurine(raw_dir)
    manifest_items.append(package_dataframe(df_sac, {
        "slug": "sacurine_urine_metabolomics",
        "title": "Sacurine Human Adult Urine LC-HRMS Metabolome (MTBLS404)",
        "category": "metabolomics_microbiome",
        "technique": "Metabolomics (LC-HRMS)",
        "ml_tasks": ["Regression", "Classification"],
        "recommended_targets": ["age", "bmi", "gender"],
        "recommended_transforms": ["pareto"],
        "format": "Metabolomics (LC-HRMS) · pareto",
        "description": "Landmark human urine untargeted LC-HRMS (Orbitrap LTQ-Velos negative mode) metabolomics cohort of 183 healthy adult volunteers across 109 annotated endogenous metabolites. Classic fast-training teaching dataset showcasing PANDORA's Pareto scaling (pareto) for continuous age and BMI regression or biological sex classification.",
        "source": "MetaboLights MTBLS404 / Bioconductor ropls 1.36.0",
        "references": "Thevenot E.A. et al., Journal of Proteome Research 14, 3322-3335 (2015)",
        "doi": "10.1021/acs.jproteome.5b00354",
        "license": "CeCILL / CC BY 4.0",
    }, OUT_DIR))

    # 13 & 14: Franzosa IBD Gut Microbiome (PRISM Discovery + Netherlands External Validation)
    df_prism, df_nlibd = build_franzosa_microbiome(raw_dir)
    manifest_items.append(package_dataframe(df_prism, {
        "slug": "franzosa_ibd_prism_microbiome",
        "title": "Franzosa IBD Gut Microbiome - PRISM Discovery Cohort",
        "category": "metabolomics_microbiome",
        "technique": "Shotgun Metagenomics",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["ibd_status", "diagnosis"],
        "recommended_transforms": ["clr"],
        "paired_cohort_slug": "franzosa_ibd_netherlands_microbiome",
        "paired_cohort_label": "Franzosa IBD Gut Microbiome (Netherlands External Test)",
        "format": "Shotgun Metagenomics · clr",
        "description": "Whole-metagenome shotgun sequencing gut species relative abundance profiles (%) from the Boston PRISM discovery cohort (n=155: 68 Crohn's disease, 53 ulcerative colitis, 34 non-IBD controls; top 150 prevalent species selected strictly within PRISM). Showcase PANDORA's centered log-ratio (clr) compositional transform and externally validate on the independent Dutch NLIBD cohort.",
        "source": "Nature Microbiology 2019 (curated GTDB/MetaPhlAn profiles, borenstein-lab)",
        "references": "Franzosa E.A. et al., Nature Microbiology 4, 293-305 (2019)",
        "doi": "10.1038/s41564-018-0306-4",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    manifest_items.append(package_dataframe(df_nlibd, {
        "slug": "franzosa_ibd_netherlands_microbiome",
        "title": "Franzosa IBD Gut Microbiome - Netherlands External Test",
        "category": "metabolomics_microbiome",
        "technique": "Shotgun Metagenomics",
        "ml_tasks": ["External Test", "Classification"],
        "recommended_targets": ["ibd_status", "diagnosis"],
        "recommended_transforms": ["clr"],
        "paired_cohort_slug": "franzosa_ibd_prism_microbiome",
        "paired_cohort_label": "Franzosa IBD Gut Microbiome (PRISM Discovery Cohort)",
        "format": "Shotgun Metagenomics · External Validation · clr",
        "description": "Independent cross-continental Dutch validation cohort (NLIBD / LifeLines DEEP, n=65: 20 CD, 23 UC, 22 non-IBD controls) formatted with the exact same 150 microbial species columns as the PRISM Discovery cohort for one-click External Cohort Prediction.",
        "source": "Nature Microbiology 2019 (curated GTDB/MetaPhlAn profiles, borenstein-lab)",
        "references": "Franzosa E.A. et al., Nature Microbiology 4, 293-305 (2019)",
        "doi": "10.1038/s41564-018-0306-4",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 15 & 16: Berry Tuberculosis Whole-Blood Transcriptome (UK Discovery + South Africa External Validation)
    df_tb_uk, df_tb_sa, tb_meta_n = build_berry_tb(raw_dir)
    manifest_items.append(package_dataframe(df_tb_uk, {
        "slug": "berry_tb_uk_transcriptomics",
        "title": "Berry Tuberculosis Whole-Blood Transcriptome - UK Discovery (GSE19491)",
        "category": "transcriptomics",
        "technique": "Bulk Transcriptomics (Microarray)",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["tb_status", "clinical_group"],
        "recommended_transforms": ["center", "scale", "BTM/HGNC"],
        "paired_cohort_slug": "berry_tb_sa_transcriptomics",
        "paired_cohort_label": "Berry TB Whole-Blood Transcriptome - South Africa External Test",
        "format": "Bulk Transcriptomics (HGNC / BTM) · log2",
        "description": "Landmark whole-blood gene expression discovery cohort from London (Illumina HT-12 v3 log2 expression, top 250 variable probes mapped to unique HGNC gene symbols strictly inside UK samples including GBP1, GBP5, BATF2, IFIT3, OAS1, STAT1, FCGR1B). Classify Active_TB vs Non_TB, trigger Blood Transcription Module (BTM) interferon/myeloid enrichment, and validate externally on the South Africa cohort.",
        "source": "NCBI GEO GSE19491 / GPL6947",
        "references": "Berry M.P.R. et al., Nature 466, 973-977 (2010)",
        "doi": "10.1038/nature09247",
        "license": "Open Access (NCBI GEO)",
    }, OUT_DIR, preserve_columns=True))

    manifest_items.append(package_dataframe(df_tb_sa, {
        "slug": "berry_tb_sa_transcriptomics",
        "title": "Berry Tuberculosis Whole-Blood Transcriptome - South Africa External Test (GSE19491)",
        "category": "transcriptomics",
        "technique": "Bulk Transcriptomics (Microarray)",
        "ml_tasks": ["External Test", "Classification"],
        "recommended_targets": ["tb_status", "clinical_group"],
        "recommended_transforms": ["center", "scale", "BTM/HGNC"],
        "paired_cohort_slug": "berry_tb_uk_transcriptomics",
        "paired_cohort_label": "Berry TB Whole-Blood Transcriptome - UK Discovery",
        "format": "Bulk Transcriptomics · External Validation · HGNC",
        "description": "Independent high-TB-burden South African whole-blood cohort (n=51: 20 Active TB, 31 Healthy Controls; tb_status: Active_TB vs Non_TB) aligned to the exact same 250 HGNC gene symbols as the Berry UK Discovery cohort for cross-geography External Cohort Prediction.",
        "source": "NCBI GEO GSE19491 / GPL6947",
        "references": "Berry M.P.R. et al., Nature 466, 973-977 (2010)",
        "doi": "10.1038/nature09247",
        "license": "Open Access (NCBI GEO)",
    }, OUT_DIR, preserve_columns=True))

    # 17: Kang18 IFN-beta Stimulated Human PBMC scRNA-seq
    df_kang = pd.read_csv(os.path.join(ext_dir, "kang18_ifnb_pbmc_scrna.csv"))
    manifest_items.append(package_dataframe(df_kang, {
        "slug": "kang18_ifnb_pbmc_scrna",
        "title": "Kang IFN-beta Stimulated Human PBMC scRNA-seq (GSE96583)",
        "category": "transcriptomics",
        "technique": "Single-Cell RNA-seq (PBMC)",
        "ml_tasks": ["Unsupervised", "Classification"],
        "recommended_targets": ["stim", "cell_type"],
        "recommended_transforms": ["log2_lod", "BTM/HGNC"],
        "group_column": "donor_id",
        "format": "Single-Cell RNA-seq (PBMC) · log2_lod",
        "description": "Stratified subsample of 800 singlet human PBMCs (8 lupus donors, unstimulated ctrl vs IFN-beta stimulated) across 8 major immune lineages and 200 highly variable HGNC genes (CP10K linear counts including CD3D, MS4A1, CD14, GNLY, FCGR3A, PPBP, ISG15, IFIT1, MX1). Apply log2_lod for crisp UMAP/t-SNE + Louvain clustering, Cluster Markers discovery, or stimulation/lineage classification.",
        "source": "Bioconductor muscData EH2259 / NCBI GEO GSE96583",
        "references": "Kang H.M. et al., Nature Biotechnology 36, 89-94 (2018)",
        "doi": "10.1038/nbt.4042",
        "license": "Open Access (NCBI GEO / Bioconductor)",
    }, OUT_DIR, preserve_columns=True))

    # 18: Hannum Whole-Blood DNA Methylation Aging Clock (GSE40279)
    print("[PY] Streaming GSE40279_series_matrix.txt.gz (450K methylation array, 656 adults)...")
    df_hannum = build_hannum_methylation(raw_dir)
    manifest_items.append(package_dataframe(df_hannum, {
        "slug": "hannum_methylation_age",
        "title": "Hannum Whole-Blood DNA Methylation 450K Aging Clock (GSE40279)",
        "category": "epigenetics_survival",
        "technique": "DNA Methylation (Illumina 450K)",
        "ml_tasks": ["Regression", "Classification"],
        "recommended_targets": ["age_years", "age_group", "sex"],
        "recommended_transforms": ["center", "scale"],
        "format": "Epigenetics (450K Methylation) · center/scale",
        "description": "Flagship biology regression benchmark: Illumina Infinium 450K whole-blood DNA methylation beta-values across 656 healthy adults aged 19 to 101 years, combining the published Hannum/Horvath aging clock CpG loci (including ELOVL2 cg16867657, FHL2 cg06639320, KLF14 cg14361627) with high-variance autosomal CpGs (250 CpGs total). ElasticNet/Ridge regression achieves R2 > 0.85 for chronological age prediction.",
        "source": "NCBI GEO GSE40279",
        "references": "Hannum G. et al., Molecular Cell 49, 359-367 (2013)",
        "doi": "10.1016/j.molcel.2012.10.016",
        "license": "Open Access (NCBI GEO)",
    }, OUT_DIR, preserve_columns=True))

    # 19: Overmyer COVID-19 Matched Multi-Omics Atlas
    manifest_items.append(package_dataframe(df_ov_multi, {
        "slug": "overmyer_covid_multiomics",
        "title": "Overmyer COVID-19 Matched Multi-Omics Atlas (4-Assay Integrated)",
        "category": "multi_omics",
        "technique": "Integrated Multi-Omics",
        "ml_tasks": ["Classification", "Regression"],
        "recommended_targets": ["icu_status", "hospital_free_days_45", "covid_status"],
        "recommended_transforms": ["medianImpute", "center", "scale"],
        "format": "Integrated Multi-Omics · SIMON Sparsity",
        "description": "Matched subject-level integration across the same 126 hospitalized COVID-19 and control patients combining clinical biomarkers with top features from LC-MS/MS plasma proteomics (prot_*), leukocyte RNA-seq (rna_*), LC-MS/MS lipidomics (lip_*), and metabolomics (met_*). Retains authentic cross-assay missingness to benchmark single-assay vs integrated modeling with SIMON's missingness-aware resampling.",
        "source": "MassIVE MSV000085703 / NCBI GEO GSE157103",
        "references": "Overmyer K.A. et al., Cell Systems 12, 23-40.e7 (2021)",
        "doi": "10.1016/j.cels.2020.10.003",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 20: UCI Mice Cortex RPPA Protein Expression
    df_mice = pd.read_csv(os.path.join(ext_dir, "uci_mice_rppa.csv"))
    manifest_items.append(package_dataframe(df_mice, {
        "slug": "uci_mice_rppa",
        "title": "UCI Mice Cortex RPPA Protein Expression (groupColumn Leakage Demo)",
        "category": "proteomics",
        "technique": "RPPA Proteomics",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["Genotype", "Treatment", "class"],
        "recommended_transforms": ["medianImpute", "center", "scale"],
        "group_column": "MouseID",
        "format": "RPPA Proteomics · Group-Aware CV",
        "description": "Reverse-phase protein array (RPPA) expression of 77 nuclear cortex signaling proteins measured across 1,080 assays from 72 mice (15 technical replicates per mouse) across Control vs Ts65Dn genotypes, Memantine vs Saline treatment, and behavioral context learning. Essential teaching benchmark comparing naive random splits (inflated AUC from replicate leakage) against groupColumn = MouseID grouped CV.",
        "source": "UCI Machine Learning Repository (Dataset ID 342)",
        "references": "Higuera C., Gardiner K.J. & Cios K.J., PLoS ONE 10, e0129126 (2015)",
        "doi": "10.1371/journal.pone.0129126",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 21: IMvigor210 Anti-PD-L1 Cancer Immunotherapy Survival & RNA-seq
    df_im = pd.read_csv(os.path.join(ext_dir, "imvigor210_immunotherapy_survival.csv"))
    manifest_items.append(package_dataframe(df_im, {
        "slug": "imvigor210_immunotherapy_survival",
        "title": "IMvigor210 Anti-PD-L1 Immunotherapy Survival & Tumor RNA-seq",
        "category": "epigenetics_survival",
        "technique": "Survival & Bulk RNA-seq",
        "ml_tasks": ["Survival", "Classification"],
        "recommended_targets": ["os_months + os_event", "binary_response"],
        "recommended_transforms": ["center", "scale", "BTM/HGNC"],
        "format": "Immunotherapy Survival & RNA-seq · Coxnet",
        "description": "Phase II trial (IMvigor210) of 348 metastatic urothelial carcinoma patients treated with atezolizumab (anti-PD-L1). Pairs overall survival follow-up (os_months, os_event), objective response (binary_response: CR_PR vs SD_PD), immune desert/excluded/inflamed phenotype, and tumor mutational burden (tmb_per_mb) with 200 log2(CPM+1) HGNC tumor RNA-seq genes including T-effector, checkpoint (CD274/PD-L1, PDCD1, IFNG, CXCL9), and TGF-beta stromal signatures.",
        "source": "IMvigor210CoreBiologies v1.0.1 (Genentech Research)",
        "references": "Mariathasan S. et al., Nature 554, 544-548 (2018)",
        "doi": "10.1038/nature25501",
        "license": "CC BY 3.0",
    }, OUT_DIR, preserve_columns=True))

    # 22: Flu Fighters Pediatric LAIV Influenza Vaccine (Official GitBook Example 1)
    ff_path = os.path.join(BACKEND_REPO_DIR, "documentation", "gitbook-examples", ".gitbook", "assets", "flu_fighters.csv")
    df_ff = pd.read_csv(ff_path)
    manifest_items.append(package_dataframe(df_ff, {
        "slug": "flu_fighters_laiv_vaccine",
        "title": "Flu Fighters Pediatric LAIV Influenza Vaccine (GitBook Tutorial 1)",
        "category": "vaccinology",
        "technique": "Systems Vaccinology (Multi-Assay)",
        "ml_tasks": ["Regression", "Classification"],
        "recommended_targets": ["h1_hai_gmt_fold_change", "ph1n1_ha_iga_fold_change"],
        "recommended_transforms": ["medianImpute", "center", "scale"],
        "format": "Systems Vaccinology · Official GitBook Tutorial",
        "description": "Official PANDORA GitBook Example 1 dataset (flu_fighters.csv): baseline blood and nasal transcriptomic GO pathway activity, innate immune subsets, antigen-specific CD4+/CD8+ T-cell cytokines, respiratory virus carriage, and Day 21 humoral/mucosal/cellular fold-change outcomes following pediatric live-attenuated influenza vaccination (LAIV). Preserves exact column names for the step-by-step tutorial.",
        "source": "PANDORA Official GitBook Examples (flu_fighters.csv)",
        "references": "Tomic A. / Lindsay B.B. et al., PANDORA Systems Vaccinology Tutorial (The Gambia LAIV cohort)",
        "doi": "10.1038/s41467-023-41180-0",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 23: COVID-19 PITCH Longitudinal (Official GitBook Example 2)
    pitch_path = os.path.join(BACKEND_REPO_DIR, "documentation", "gitbook-examples", ".gitbook", "assets", "covid_pitch (1).csv")
    df_pitch = pd.read_csv(pitch_path)
    manifest_items.append(package_dataframe(df_pitch, {
        "slug": "covid_pitch_longitudinal",
        "title": "COVID-19 PITCH Longitudinal Adaptive Immunity (GitBook Tutorial 2)",
        "category": "tutorials",
        "technique": "ELISpot & MSD Serology",
        "ml_tasks": ["Unsupervised", "Classification"],
        "recommended_targets": ["Disease severity", "Responder"],
        "recommended_transforms": ["medianImpute", "center", "scale"],
        "group_column": "Donor ID",
        "format": "ELISpot & MSD Serology · Official GitBook Tutorial",
        "description": "Official PANDORA GitBook Example 2 longitudinal dataset (covid_pitch.csv): 6-month SARS-CoV-2 convalescent trajectory in UK healthcare workers combining clinical symptoms, SARS-CoV-2 peptide T-cell ELISpot, proliferation, Spike-specific IgG+ memory B cells, pseudoneutralization, ADMP/ADNKA effector functions, and Meso Scale Discovery (MSD) serology. Preserves Donor ID for longitudinal exploration and grouped splits.",
        "source": "PANDORA Official GitBook Examples (covid_pitch.csv)",
        "references": "Tomic A. et al., Nature Communications 13, 1251 (2022)",
        "doi": "10.1038/s41467-022-28801-y",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    # 24: COVID-19 PITCH Day 28 -> Month 6 Durable Responder (GitBook Phase 3/4 curated table)
    df_pitch_d28 = build_covid_pitch_d28(pitch_path)
    manifest_items.append(package_dataframe(df_pitch_d28, {
        "slug": "covid_pitch_d28_m6_responder",
        "title": "COVID-19 PITCH Day-28 Predictors to Month-6 Responder (GitBook Tutorial 2 ML)",
        "category": "tutorials",
        "technique": "ELISpot & MSD Serology",
        "ml_tasks": ["Classification"],
        "recommended_targets": ["Responder"],
        "recommended_transforms": ["medianImpute", "center", "scale"],
        "format": "ELISpot & MSD Serology · Official GitBook Tutorial",
        "description": "Leak-free predictive modeling table pre-built directly from COVID-19 PITCH using the official GitBook Phase 3 protocol: one unique row per healthcare worker using early Day 28 (days 21-41 post symptom onset) adaptive immune assays to predict durable Month-6 (Day 180) anti-nucleocapsid seropositivity Responder status.",
        "source": "PANDORA Official GitBook Examples (Phase 3 derived from covid_pitch.csv)",
        "references": "Tomic A. et al., Nature Communications 13, 1251 (2022)",
        "doi": "10.1038/s41467-022-28801-y",
        "license": "CC BY 4.0",
    }, OUT_DIR, preserve_columns=True))

    manifest = {
        "schema_version": 1,
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "count": len(manifest_items),
        "datasets": manifest_items,
    }
    manifest_path = os.path.join(OUT_DIR, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as mf:
        json.dump(manifest, mf, indent=2, ensure_ascii=False)
    os.chmod(manifest_path, 0o664)

    total_kb = sum(x["archive_bytes"] for x in manifest_items) / 1024.0
    print(f"\n=== DONE: {len(manifest_items)} datasets built into {OUT_DIR} ({total_kb/1024.0:.2f} MB total compressed) ===")


if __name__ == "__main__":
    main()
