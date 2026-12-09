#!/usr/bin/env Rscript
# Extracts authentic R/Bioconductor/Excel primary datasets into clean intermediate
# CSV files inside <raw_dir>/extracted/ for build_default_datasets.py.
# Usage: Rscript extract_r_datasets.R /tmp/pandora_atlas_raw

args <- commandArgs(trailingOnly = TRUE)
raw_dir <- if (length(args) >= 1) args[1] else "/tmp/pandora_atlas_raw"
out_dir <- file.path(raw_dir, "extracted")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

suppressPackageStartupMessages({
  library(SummarizedExperiment)
  library(SingleCellExperiment)
  library(Biobase)
  library(readxl)
  library(data.table)
})

load_eh_object <- function(path) {
  env <- new.env()
  tryCatch(
    readRDS(path),
    error = function(e) {
      nm <- load(path, envir = env)
      env[[nm[1]]]
    }
  )
}

clean_col <- function(x) {
  x <- trimws(as.character(x))
  x <- gsub("[^A-Za-z0-9_]+", "_", x)
  x <- gsub("_+", "_", x)
  x <- gsub("^_|_$", "", x)
  make.unique(ifelse(x == "", "feature", x), sep = "_")
}

# 1. Bodenmiller Human PBMC BCR-XL Phospho-CyTOF (EH2254, Nat. Biotechnol. 2012)
cat("[R] Extracting Bodenmiller BCR-XL Phospho-CyTOF (EH2254)...\n")
set.seed(42)
se_bod <- load_eh_object(file.path(raw_dir, "bodenmiller_eh2254.rds"))
expr_b <- as.matrix(assay(se_bod, "exprs"))
rd_b <- as.data.frame(rowData(se_bod))
cd_b <- as.data.frame(colData(se_bod))
keep_m <- which(as.character(cd_b$marker_class) %in% c("type", "state"))
marker_names <- clean_col(cd_b$marker_name[keep_m])

# Stratified balanced subsample (~1,000 primary PBMCs across stimulation x major population)
rd_b$stratum <- paste(as.character(rd_b$group_id), as.character(rd_b$population_id), sep = "||")
rd_b$.idx <- seq_len(nrow(rd_b))
valid_b <- rd_b[!is.na(rd_b$population_id) & !is.na(rd_b$group_id), ]
strata <- sort(unique(valid_b$stratum))
per_stratum <- ceiling(1000 / length(strata))
picked <- unlist(lapply(strata, function(st) {
  ids <- valid_b$.idx[valid_b$stratum == st]
  if (length(ids) <= per_stratum) ids else sample(ids, per_stratum)
}))
if (length(picked) > 1000) picked <- sample(picked, 1000)
picked <- sort(picked)

mat_b <- round(expr_b[picked, keep_m, drop = FALSE], 4)
colnames(mat_b) <- marker_names
df_bod <- data.frame(
  stimulation = ifelse(as.character(rd_b$group_id[picked]) == "BCR-XL", "BCR_XL", "Reference"),
  cell_type = as.character(rd_b$population_id[picked]),
  patient_id = as.character(rd_b$patient_id[picked]),
  mat_b,
  check.names = FALSE,
  stringsAsFactors = FALSE
)
fwrite(df_bod, file.path(out_dir, "bodenmiller_bcrxl_cytof.csv"))
cat(sprintf("    -> bodenmiller_bcrxl_cytof.csv (%d x %d)\n", nrow(df_bod), ncol(df_bod)))
rm(se_bod, expr_b, mat_b, df_bod); gc(FALSE)

# 2. Krieg Melanoma Anti-PD-1 Baseline PBMC CyTOF (EH2252, Nat. Med. 2018)
# Patient-level raw median intensity (compatible with native asinh5) & q75 marker signals
cat("[R] Extracting Krieg Anti-PD-1 Baseline PBMC CyTOF (EH2252)...\n")
se_kr <- load_eh_object(file.path(raw_dir, "krieg_eh2252.rds"))
expr_k <- as.matrix(assay(se_kr, "exprs"))
rd_k <- as.data.frame(rowData(se_kr))
cd_k <- as.data.frame(colData(se_kr))
keep_k <- which(as.character(cd_k$marker_class) %in% c("type", "state"))
mk_names <- clean_col(cd_k$marker_name[keep_k])
samples_k <- unique(as.character(rd_k$sample_id))

rows_k <- lapply(samples_k, function(sid) {
  idx <- which(as.character(rd_k$sample_id) == sid)
  sub_m <- expr_k[idx, keep_k, drop = FALSE]
  meds <- apply(sub_m, 2, function(v) median(v, na.rm = TRUE))
  q75s <- apply(sub_m, 2, function(v) as.numeric(quantile(v, 0.75, na.rm = TRUE)))
  vals <- c(round(meds, 4), round(q75s, 4))
  names(vals) <- c(paste0(mk_names, "_median"), paste0(mk_names, "_q75"))
  c(
    list(
      sample_id = sid,
      immunotherapy_response = as.character(rd_k$group_id[idx[1]]),
      batch_id = as.character(rd_k$batch_id[idx[1]]),
      cell_count = length(idx)
    ),
    as.list(vals)
  )
})
df_krieg <- rbindlist(rows_k, use.names = TRUE, fill = TRUE)
fwrite(df_krieg, file.path(out_dir, "krieg_antipd1_cytof.csv"))
cat(sprintf("    -> krieg_antipd1_cytof.csv (%d x %d)\n", nrow(df_krieg), ncol(df_krieg)))
rm(se_kr, expr_k, df_krieg); gc(FALSE)

# 3. Kang IFN-beta Stimulated Human PBMC scRNA-seq (EH2259 / GSE96583, Nat. Biotechnol. 2018)
cat("[R] Extracting Kang18 IFN-beta Stimulated Human PBMC scRNA-seq (EH2259)...\n")
set.seed(42)
sce <- load_eh_object(file.path(raw_dir, "kang18_eh2259.rds"))
cd_s <- as.data.frame(colData(sce))
rd_s <- as.data.frame(rowData(sce))
singlet_idx <- which(
  as.character(cd_s$multiplets) == "singlet" &
    !is.na(cd_s$cell) &
    nzchar(trimws(as.character(cd_s$cell))) &
    !is.na(cd_s$stim)
)
cd_sub <- cd_s[singlet_idx, , drop = FALSE]
cd_sub$.orig_idx <- singlet_idx
cd_sub$stratum <- paste(as.character(cd_sub$cell), as.character(cd_sub$stim), sep = "||")
st_list <- sort(unique(cd_sub$stratum))
per_st <- 50L
picked_s <- unlist(lapply(st_list, function(st) {
  ids <- cd_sub$.orig_idx[cd_sub$stratum == st]
  if (length(ids) <= per_st) ids else sample(ids, per_st)
}))
picked_s <- sort(picked_s)

cnt_s <- as.matrix(assay(sce, "counts")[, picked_s, drop = FALSE])
syms <- trimws(as.character(rd_s$SYMBOL))
valid_g <- which(!is.na(syms) & nzchar(syms) & !grepl("^MT-|^RPS|^RPL", syms))
cnt_s <- cnt_s[valid_g, , drop = FALSE]
syms <- syms[valid_g]

# Collapse duplicate symbols by highest total count
if (any(duplicated(syms))) {
  rs <- rowSums(cnt_s)
  ord <- order(rs, decreasing = TRUE)
  cnt_s <- cnt_s[ord, , drop = FALSE]
  syms <- syms[ord]
  keep_u <- !duplicated(syms)
  cnt_s <- cnt_s[keep_u, , drop = FALSE]
  syms <- syms[keep_u]
}

# Library-size normalize to CP10K linear counts (so log2_lod works cleanly and library depth won't confound UMAP)
lib <- colSums(assay(sce, "counts")[, picked_s, drop = FALSE])
lib[lib <= 0] <- 1
cp10k <- sweep(cnt_s, 2, lib / 10000, "/")
log_cp <- log2(cp10k + 1)
vars <- apply(log_cp, 1, var)
det_frac <- rowMeans(cnt_s > 0)
anchor_genes <- c("CD3D", "CD3E", "IL7R", "CCR7", "CD8A", "MS4A1", "CD79A", "CD14", "LYZ", "S100A8",
                  "FCGR3A", "MS4A7", "GNLY", "NKG7", "FCER1A", "CST3", "PPBP", "PF4",
                  "ISG15", "IFIT1", "IFIT2", "IFIT3", "MX1", "IFI6", "OAS1", "CXCL10", "CCL2", "STAT1")
anchor_idx <- which(syms %in% anchor_genes & det_frac >= 0.01)
cand_idx <- setdiff(which(det_frac >= 0.04), anchor_idx)
top_extra <- cand_idx[order(vars[cand_idx], decreasing = TRUE)][seq_len(max(0L, 200L - length(anchor_idx)))]
sel_g <- c(anchor_idx, top_extra)

mat_s <- round(t(cp10k[sel_g, , drop = FALSE]), 3)
colnames(mat_s) <- make.unique(syms[sel_g], sep = "_")
df_kang <- data.frame(
  cell_id = colnames(sce)[picked_s],
  stim = as.character(cd_s$stim[picked_s]),
  cell_type = as.character(cd_s$cell[picked_s]),
  donor_id = paste0("D", as.character(cd_s$ind[picked_s])),
  mat_s,
  check.names = FALSE,
  stringsAsFactors = FALSE
)
fwrite(df_kang, file.path(out_dir, "kang18_ifnb_pbmc_scrna.csv"))
cat(sprintf("    -> kang18_ifnb_pbmc_scrna.csv (%d x %d)\n", nrow(df_kang), ncol(df_kang)))
rm(sce, cnt_s, cp10k, log_cp, mat_s, df_kang); gc(FALSE)

# 4. UCI Mice Cortex RPPA Protein Expression (ID 342, CC BY 4.0, Higuera et al. PLoS ONE 2015)
cat("[R] Extracting UCI Mice Cortex RPPA Protein Expression...\n")
tmp_u <- tempfile()
dir.create(tmp_u)
unzip(file.path(raw_dir, "uci_mice_protein.zip"), exdir = tmp_u)
xls_path <- file.path(tmp_u, "Data_Cortex_Nuclear.xls")
df_u <- as.data.frame(read_excel(xls_path), stringsAsFactors = FALSE)
rep_id <- as.character(df_u$MouseID)
mouse_base <- sub("_[0-9]+$", "", rep_id)
meta_cols <- c("MouseID", "Genotype", "Treatment", "Behavior", "class")
prot_cols <- setdiff(colnames(df_u), meta_cols)
df_u_num <- as.data.frame(lapply(df_u[, prot_cols, drop = FALSE], function(col) {
  v <- suppressWarnings(as.numeric(col))
  round(v, 5)
}), check.names = FALSE)
colnames(df_u_num) <- clean_col(prot_cols)
df_mice <- data.frame(
  MouseID = mouse_base,
  replicate_id = rep_id,
  Genotype = as.character(df_u$Genotype),
  Treatment = as.character(df_u$Treatment),
  Behavior = ifelse(as.character(df_u$Behavior) == "C/S", "CS", ifelse(as.character(df_u$Behavior) == "S/C", "SC", as.character(df_u$Behavior))),
  class = as.character(df_u$class),
  df_u_num,
  check.names = FALSE,
  stringsAsFactors = FALSE
)
fwrite(df_mice, file.path(out_dir, "uci_mice_rppa.csv"))
cat(sprintf("    -> uci_mice_rppa.csv (%d x %d, unique mice=%d)\n", nrow(df_mice), ncol(df_mice), length(unique(df_mice$MouseID))))
unlink(tmp_u, recursive = TRUE)

# 5. IMvigor210 Anti-PD-L1 Cancer Immunotherapy Survival & RNA-seq (Mariathasan et al., Nature 2018)
cat("[R] Extracting IMvigor210 Anti-PD-L1 Survival & RNA-seq...\n")
tmp_im <- tempfile()
dir.create(tmp_im)
untar(file.path(raw_dir, "IMvigor210_1.0.1.tar.gz"), files = "IMvigor210CoreBiologies/data/cds.RData", exdir = tmp_im)
env_im <- new.env()
nm_im <- load(file.path(tmp_im, "IMvigor210CoreBiologies/data/cds.RData"), envir = env_im)
cds <- env_im[[nm_im[1]]]
pd <- attr(attr(cds, "phenoData"), "data")
fd <- attr(attr(cds, "featureData"), "data")
cnt <- as.matrix(attr(cds, "assayData")[["counts"]])

syms_im <- trimws(as.character(fd$symbol))
valid_im <- which(!is.na(syms_im) & nzchar(syms_im) & grepl("^[A-Za-z][A-Za-z0-9-]+$", syms_im))
cnt <- cnt[valid_im, , drop = FALSE]
syms_im <- syms_im[valid_im]
if (any(duplicated(syms_im))) {
  rs <- rowSums(cnt)
  ord <- order(rs, decreasing = TRUE)
  cnt <- cnt[ord, , drop = FALSE]
  syms_im <- syms_im[ord]
  ku <- !duplicated(syms_im)
  cnt <- cnt[ku, , drop = FALSE]
  syms_im <- syms_im[ku]
}
lib_im <- colSums(cnt)
lib_im[lib_im <= 0] <- 1
cpm_im <- sweep(cnt, 2, lib_im / 1e6, "/")
log_cpm <- log2(cpm_im + 1)
vars_im <- apply(log_cpm, 1, var)
means_im <- rowMeans(log_cpm)

# Anchor Mariathasan et al. 2018 canonical T-effector, checkpoint, and TGF-beta stroma genes + top variable HGNC genes
im_anchors <- c("CD274", "PDCD1", "PDCD1LG2", "CTLA4", "LAG3", "TIGIT", "HAVCR2",
                "CD8A", "CD8B", "CD3D", "CD3E", "IFNG", "GZMA", "GZMB", "PRF1",
                "CXCL9", "CXCL10", "CXCL11", "CXCL13", "TBX21", "STAT1", "IDO1",
                "TGFB1", "TGFBR1", "TGFBR2", "VIM", "ACTA2", "COL4A1", "FAP", "POSTN",
                "MMP9", "MKI67", "CCNB1", "CCNE1", "CDK2", "FGFR3", "KRT5", "KRT14", "GATA3", "FOXA1")
a_idx <- which(syms_im %in% im_anchors & means_im >= 0.5)
c_idx <- setdiff(which(means_im >= 2.0), a_idx)
top_im <- c_idx[order(vars_im[c_idx], decreasing = TRUE)][seq_len(max(0L, 200L - length(a_idx)))]
sel_im <- c(a_idx, top_im)

mat_im <- round(t(log_cpm[sel_im, , drop = FALSE]), 4)
colnames(mat_im) <- make.unique(syms_im[sel_im], sep = "_")

bin_resp <- as.character(pd$binaryResponse)
bin_resp <- ifelse(bin_resp == "CR/PR", "CR_PR", ifelse(bin_resp == "SD/PD", "SD_PD", NA_character_))
best_resp <- as.character(pd[["Best Confirmed Overall Response"]])
best_resp[best_resp == "NE"] <- NA_character_

df_im <- data.frame(
  sample_id = rownames(pd),
  os_months = round(as.numeric(pd$os), 4),
  os_event = as.integer(pd$censOS),
  binary_response = bin_resp,
  best_response = best_resp,
  immune_phenotype = as.character(pd[["Immune phenotype"]]),
  ic_level = as.character(pd[["IC Level"]]),
  tc_level = as.character(pd[["TC Level"]]),
  tmb_per_mb = round(as.numeric(pd[["FMOne mutation burden per MB"]]), 3),
  sex = as.character(pd$Sex),
  ecog_score = suppressWarnings(as.integer(as.character(pd[["Baseline ECOG Score"]]))),
  lund_subtype = as.character(pd$Lund),
  mat_im,
  check.names = FALSE,
  stringsAsFactors = FALSE
)
# Keep subjects with valid positive survival follow-up
df_im <- df_im[!is.na(df_im$os_months) & df_im$os_months > 0 & !is.na(df_im$os_event), ]
fwrite(df_im, file.path(out_dir, "imvigor210_immunotherapy_survival.csv"))
cat(sprintf("    -> imvigor210_immunotherapy_survival.csv (%d x %d, events=%d)\n", nrow(df_im), ncol(df_im), sum(df_im$os_event)))
unlink(tmp_im, recursive = TRUE)
cat("[R] All R extractions finished successfully.\n")
