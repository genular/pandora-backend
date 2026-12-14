# Vectorized C-level CSV ingestion, wide-omics column catalog writer, and fast
# dataset intersection helper powered by data.table::fread / fwrite.
#
# Designed to run in a minimal Rscript --vanilla process (only data.table,
# jsonlite, digest; zero tidyverse/MySQL/Plumber overhead) so 1,000 x 50,000
# omics CSVs profile, rewrite headers, and intersect in ~0.5-2.0 seconds.

PANDORA_INGEST_NA_STRINGS <- c("", "NA", "N/A", "NaN", "nan", "NULL", "null", "Inf", "-Inf", "inf", "-inf")

pandora_fast_normalize_header_names <- function(raw_names) {
    raw_names <- as.character(raw_names)
    if (length(raw_names) > 0L) {
        # Strip UTF-8 BOM from first header cell if present
        raw_names[1L] <- sub("^\ufeff", "", raw_names[1L], useBytes = FALSE)
        raw_names[1L] <- sub("^\xef\xbb\xbf", "", raw_names[1L], useBytes = TRUE)
    }
    raw_names <- trimws(raw_names)
    empty_idx <- which(is.na(raw_names) | !nzchar(raw_names))
    if (length(empty_idx) > 0L) {
        raw_names[empty_idx] <- paste0("column_", empty_idx - 1L)
    }
    raw_names
}

pandora_fast_md5_hex <- function(text_vec) {
    vapply(text_vec, function(s) {
        digest::digest(s, algo = "md5", serialize = FALSE)
    }, character(1L), USE.NAMES = FALSE)
}

pandora_fast_profile_and_rewrite_csv <- function(
    input_csv,
    output_csv,
    catalog_rds = NULL,
    catalog_tsv_gz = NULL,
    inline_threshold = 500L,
    n_threads = 4L
) {
    if (!file.exists(input_csv)) {
        stop("Input CSV does not exist: ", input_csv)
    }

    threads <- suppressWarnings(as.integer(n_threads))
    if (is.na(threads) || threads < 1L) threads <- 2L
    max_t <- suppressWarnings(as.integer(Sys.getenv("PANDORA_FAST_INGEST_THREADS", "")))
    if (!is.na(max_t) && max_t >= 1L) threads <- min(threads, max_t)
    data.table::setDTthreads(threads)

    # 1. Read raw first line strictly as character header (preserves exact display names)
    hdr_dt <- tryCatch(
        data.table::fread(
            file = input_csv,
            nrows = 1L,
            header = FALSE,
            colClasses = "character",
            data.table = TRUE,
            showProgress = FALSE,
            fill = TRUE,
            na.strings = character(0)
        ),
        error = function(e) NULL
    )
    if (is.null(hdr_dt) || ncol(hdr_dt) < 2L) {
        return(list(
            success = FALSE,
            errorCode = "delimiters_check",
            message = "Unable to parse at least 2 CSV header columns."
        ))
    }

    orig_names <- pandora_fast_normalize_header_names(unlist(hdr_dt[1L, ], use.names = FALSE))
    n_cols <- length(orig_names)
    if (n_cols < 2L) {
        return(list(
            success = FALSE,
            errorCode = "delimiters_check",
            message = "CSV requires at least 2 columns."
        ))
    }

    remapped_names <- paste0("column", seq_len(n_cols) - 1L)

    # 2. Parse body in C via data.table::fread (skipping header line 1)
    dt <- tryCatch(
        data.table::fread(
            file = input_csv,
            skip = 1L,
            header = FALSE,
            data.table = TRUE,
            showProgress = FALSE,
            na.strings = PANDORA_INGEST_NA_STRINGS,
            fill = TRUE,
            nThread = threads
        ),
        error = function(e) NULL
    )

    if (is.null(dt)) {
        return(list(
            success = FALSE,
            errorCode = "delimiters_check",
            message = "Unable to parse CSV body rows."
        ))
    }

    # Align column count cleanly if trailing empty columns or ragged rows exist
    body_cols <- ncol(dt)
    if (body_cols < n_cols) {
        for (j in seq.int(body_cols + 1L, n_cols)) {
            data.table::set(dt, j = paste0("V", j), value = rep(NA_character_, nrow(dt)))
        }
    } else if (body_cols > n_cols) {
        dt <- dt[, seq_len(n_cols), with = FALSE]
    }
    data.table::setnames(dt, remapped_names)

    n_rows <- nrow(dt)

    # 3. Single-pass vectorized per-column profiling
    unique_counts <- integer(n_cols)
    na_counts <- integer(n_cols)
    is_numeric_vec <- logical(n_cols)
    is_constant_vec <- logical(n_cols)
    valid_10p_vec <- logical(n_cols)
    top_levels_list <- vector("list", n_cols)

    total_cells <- as.numeric(n_rows) * as.numeric(n_cols)
    total_na_cells <- 0

    for (j in seq_len(n_cols)) {
        col_val <- dt[[j]]
        if (is.numeric(col_val) || is.integer(col_val)) {
            # Treat non-finite numeric values as NA for uniqueness/sparsity consistency
            bad <- is.na(col_val) | !is.finite(col_val)
            na_c <- sum(bad)
            is_num <- TRUE
            non_na <- if (na_c > 0L) col_val[!bad] else col_val
        } else if (is.logical(col_val)) {
            na_c <- sum(is.na(col_val))
            is_num <- FALSE
            non_na <- if (na_c > 0L) col_val[!is.na(col_val)] else col_val
        } else {
            chr <- trimws(as.character(col_val))
            bad <- is.na(chr) | !nzchar(chr) | (chr %in% PANDORA_INGEST_NA_STRINGS)
            na_c <- sum(bad)
            non_na <- if (na_c > 0L) chr[!bad] else chr
            is_num <- FALSE
            if (length(non_na) > 0L) {
                # Quick numeric check on string columns with occasional formatting
                probe_n <- min(length(non_na), 200L)
                probe_num <- suppressWarnings(as.numeric(non_na[seq_len(probe_n)]))
                if (all(is.finite(probe_num))) {
                    full_num <- suppressWarnings(as.numeric(non_na))
                    if (all(is.finite(full_num))) {
                        is_num <- TRUE
                        non_na <- full_num
                    }
                }
            }
        }

        na_counts[j] <- as.integer(na_c)
        total_na_cells <- total_na_cells + as.numeric(na_c)
        is_numeric_vec[j] <- is_num

        u_cnt <- if (length(non_na) == 0L) 0L else as.integer(data.table::uniqueN(non_na))
        unique_counts[j] <- u_cnt
        is_constant_vec[j] <- (u_cnt <= 1L)
        valid_10p_vec[j] <- if (n_rows > 0L) ((as.numeric(na_c) / as.numeric(n_rows)) <= 0.10) else FALSE

        # Capture top levels for categorical / low-cardinality columns (<= 12 unique non-NA values)
        if (u_cnt >= 1L && u_cnt <= 12L && length(non_na) > 0L) {
            tb <- sort(table(as.character(non_na)), decreasing = TRUE)
            top_levels_list[[j]] <- list(
                values = names(tb),
                counts = as.integer(tb)
            )
        }
    }

    sparsity <- if (total_cells > 0) round(total_na_cells / total_cells, 6) else 0

    # 4. Write rewritten CSV ("column0","column1",...) atomically via multi-threaded fwrite
    tmp_out <- paste0(output_csv, ".tmp.", Sys.getpid())
    on.exit(if (file.exists(tmp_out)) unlink(tmp_out), add = TRUE)
    data.table::fwrite(
        dt,
        file = tmp_out,
        sep = ",",
        quote = "auto",
        na = "NA",
        nThread = threads,
        showProgress = FALSE
    )
    if (!file.rename(tmp_out, output_csv)) {
        file.copy(tmp_out, output_csv, overwrite = TRUE)
        unlink(tmp_out)
    }
    Sys.chmod(output_csv, mode = "0660")

    rewritten_sha256 <- digest::digest(file = output_csv, algo = "sha256", serialize = FALSE)
    rewritten_size <- as.numeric(file.info(output_csv)$size)

    # 5. Build canonical catalog data.table
    positions <- seq_len(n_cols) - 1L
    catalog_dt <- data.table::data.table(
        position = positions,
        remapped = remapped_names,
        original = orig_names,
        unique_count = unique_counts,
        na_count = na_counts,
        is_numeric = is_numeric_vec,
        is_constant = is_constant_vec,
        valid_10p = valid_10p_vec
    )

    if (!is.null(catalog_rds) && nzchar(catalog_rds)) {
        tmp_rds <- paste0(catalog_rds, ".tmp.", Sys.getpid())
        saveRDS(list(
            schema_version = 2L,
            rows_total = as.integer(n_rows),
            columns_total = as.integer(n_cols),
            sparsity = sparsity,
            catalog = catalog_dt,
            top_levels = top_levels_list
        ), file = tmp_rds, compress = TRUE)
        if (!file.rename(tmp_rds, catalog_rds)) {
            file.copy(tmp_rds, catalog_rds, overwrite = TRUE)
            unlink(tmp_rds)
        }
        Sys.chmod(catalog_rds, mode = "0660")
    }

    if (!is.null(catalog_tsv_gz) && nzchar(catalog_tsv_gz)) {
        tmp_tsv <- paste0(catalog_tsv_gz, ".tmp.", Sys.getpid(), ".tsv")
        clean_orig <- gsub("[\t\r\n]", " ", orig_names, perl = TRUE)
        tsv_dt <- data.table::data.table(
            position = positions,
            remapped = remapped_names,
            original = clean_orig,
            unique_count = unique_counts,
            na_count = na_counts,
            is_numeric = as.integer(is_numeric_vec),
            is_constant = as.integer(is_constant_vec)
        )
        data.table::fwrite(tsv_dt, file = tmp_tsv, sep = "\t", quote = FALSE, col.names = TRUE, nThread = threads)
        gz_con <- gzfile(paste0(catalog_tsv_gz, ".tmp.", Sys.getpid()), open = "wb")
        raw_con <- file(tmp_tsv, open = "rb")
        repeat {
            buf <- readBin(raw_con, what = "raw", n = 262144L)
            if (length(buf) == 0L) break
            writeBin(buf, gz_con)
        }
        close(raw_con)
        close(gz_con)
        unlink(tmp_tsv)
        tmp_gz <- paste0(catalog_tsv_gz, ".tmp.", Sys.getpid())
        if (!file.rename(tmp_gz, catalog_tsv_gz)) {
            file.copy(tmp_gz, catalog_tsv_gz, overwrite = TRUE)
            unlink(tmp_gz)
        }
        Sys.chmod(catalog_tsv_gz, mode = "0660")
    }

    # 6. Build slim metadata structure for users_files.details
    build_col_entry <- function(idx) {
        list(
            original = orig_names[idx],
            position = as.integer(idx - 1L),
            remapped = remapped_names[idx],
            unique_count = as.integer(unique_counts[idx]),
            na_count = as.integer(na_counts[idx]),
            is_numeric = isTRUE(is_numeric_vec[idx])
        )
    }

    preview_n <- min(n_cols, 50L)
    preview_entries <- lapply(seq_len(preview_n), build_col_entry)

    # Always include up to 200 non-numeric / categorical / low-cardinality metadata columns
    # so outcome/group/batch/pandora_cluster lookups work in O(1) without touching sidecar.
    non_num_idx <- which(!is_numeric_vec | (unique_counts >= 2L & unique_counts <= 20L))
    if (length(non_num_idx) > 200L) {
        non_num_idx <- non_num_idx[seq_len(200L)]
    }
    non_num_entries <- lapply(non_num_idx, build_col_entry)

    is_wide <- (n_cols > as.integer(inline_threshold))
    formatted_inline <- structure(list(), names = character(0))
    orig_header_str <- ""
    if (!is_wide) {
        keys <- pandora_fast_md5_hex(paste0(positions, "\x01", orig_names))
        formatted_inline <- lapply(seq_len(n_cols), build_col_entry)
        names(formatted_inline) <- keys
        orig_header_str <- paste(orig_names, collapse = ",")
    }

    details_obj <- list(
        schema_version = 2L,
        rows_total = as.integer(n_rows),
        columns_total = as.integer(n_cols),
        numeric_columns_total = as.integer(sum(is_numeric_vec)),
        constant_columns_total = as.integer(sum(is_constant_vec)),
        all_na_columns_total = as.integer(sum(na_counts >= n_rows & n_rows > 0L)),
        sparsity = sparsity,
        header = list(
            original = orig_header_str,
            truncated = is_wide,
            preview = preview_entries,
            non_numeric = non_num_entries,
            formatted = formatted_inline
        )
    )

    list(
        success = TRUE,
        rows_total = as.integer(n_rows),
        columns_total = as.integer(n_cols),
        sparsity = sparsity,
        rewritten_sha256 = rewritten_sha256,
        rewritten_size = rewritten_size,
        is_wide = is_wide,
        details = details_obj
    )
}

pandora_fast_dataset_intersect <- function(
    input_csv,
    output_dir,
    selected_features,
    outcome_col,
    classes_cols = character(0),
    time_series_cols = character(0),
    survival_time_col = NULL,
    group_col = NULL,
    batch_col = NULL,
    residualize_cols = character(0),
    outcome_mode = "classification",
    partition_split = 75,
    cv_folds = 10L,
    extraction = FALSE,
    impute = FALSE,
    n_threads = 4L
) {
    if (!file.exists(input_csv)) {
        stop("Input CSV does not exist: ", input_csv)
    }
    threads <- suppressWarnings(as.integer(n_threads))
    if (is.na(threads) || threads < 1L) threads <- 2L
    data.table::setDTthreads(threads)

    selected_features <- unique(as.character(selected_features))
    selected_features <- selected_features[nzchar(selected_features)]
    outcome_col <- as.character(outcome_col)[1L]
    classes_cols <- unique(as.character(classes_cols))
    classes_cols <- classes_cols[nzchar(classes_cols)]
    time_series_cols <- unique(as.character(time_series_cols))
    time_series_cols <- time_series_cols[nzchar(time_series_cols)]
    residualize_cols <- unique(as.character(residualize_cols))
    residualize_cols <- residualize_cols[nzchar(residualize_cols)]

    role_cols <- unique(c(
        outcome_col,
        classes_cols,
        time_series_cols,
        if (!is.null(survival_time_col) && nzchar(survival_time_col)) as.character(survival_time_col)[1L] else character(0),
        if (!is.null(group_col) && nzchar(group_col)) as.character(group_col)[1L] else character(0),
        if (!is.null(batch_col) && nzchar(batch_col)) as.character(batch_col)[1L] else character(0),
        residualize_cols
    ))
    role_cols <- role_cols[!is.na(role_cols) & nzchar(role_cols)]

    # Read header only to verify requested columns exist
    hdr_only <- data.table::fread(
        file = input_csv,
        nrows = 0L,
        header = TRUE,
        data.table = TRUE,
        showProgress = FALSE
    )
    all_hdr <- names(hdr_only)

    keep_cols <- unique(c(selected_features, role_cols))
    keep_cols <- keep_cols[keep_cols %in% all_hdr]
    if (!(outcome_col %in% keep_cols)) {
        return(list(
            success = FALSE,
            errorCode = "INVALID_OUTCOME_COLUMN",
            message = paste0("Outcome column not found in dataset: ", outcome_col)
        ))
    }

    dt <- data.table::fread(
        file = input_csv,
        select = keep_cols,
        header = TRUE,
        data.table = TRUE,
        na.strings = PANDORA_INGEST_NA_STRINGS,
        showProgress = FALSE,
        nThread = threads
    )

    n_total <- nrow(dt)
    if (n_total < 4L) {
        return(list(
            success = FALSE,
            errorCode = "INSUFFICIENT_SAMPLES",
            message = sprintf("Dataset has only %d rows; at least 4 valid rows are required.", n_total)
        ))
    }

    # Filter rows where outcome (and required survival_time/group/batch) is non-NA
    out_raw <- dt[[outcome_col]]
    valid_row <- !is.na(out_raw) & nzchar(trimws(as.character(out_raw)))

    if (identical(outcome_mode, "survival") && !is.null(survival_time_col) && nzchar(survival_time_col) && (survival_time_col %in% names(dt))) {
        st_num <- suppressWarnings(as.numeric(dt[[survival_time_col]]))
        valid_row <- valid_row & is.finite(st_num) & (st_num > 0)
    }
    if (!is.null(group_col) && nzchar(group_col) && (group_col %in% names(dt))) {
        g_raw <- dt[[group_col]]
        valid_row <- valid_row & !is.na(g_raw) & nzchar(trimws(as.character(g_raw)))
    }
    if (!is.null(batch_col) && nzchar(batch_col) && (batch_col %in% names(dt))) {
        b_raw <- dt[[batch_col]]
        valid_row <- valid_row & !is.na(b_raw) & nzchar(trimws(as.character(b_raw)))
    }

    dt <- dt[valid_row]
    pred_cols <- intersect(selected_features, names(dt))
    pred_cols <- setdiff(pred_cols, role_cols)

    # Check predictor health: count non-constant, non-all-NA predictors (pre-allocated O(P))
    n_preds <- length(pred_cols)
    is_non_const <- logical(n_preds)
    has_na_pred <- logical(n_preds)
    const_count <- 0L
    all_na_count <- 0L
    n_dt <- nrow(dt)

    for (idx_p in seq_len(n_preds)) {
        v <- dt[[pred_cols[idx_p]]]
        if (is.numeric(v) || is.integer(v)) {
            na_mask <- is.na(v) | !is.finite(v)
        } else {
            chr <- trimws(as.character(v))
            na_mask <- is.na(chr) | !nzchar(chr)
        }
        na_n <- sum(na_mask)
        if (na_n >= n_dt) {
            all_na_count <- all_na_count + 1L
            next
        }
        if (na_n > 0L) {
            has_na_pred[idx_p] <- TRUE
        }
        non_na_v <- if (na_n > 0L) v[!na_mask] else v
        # Fast O(n) non-constant check: compare against first element before calling uniqueN
        first_v <- non_na_v[1L]
        if (length(non_na_v) <= 1L || all(non_na_v == first_v)) {
            const_count <- const_count + 1L
        } else {
            is_non_const[idx_p] <- TRUE
        }
    }
    non_const_preds <- pred_cols[is_non_const]
    na_pred_cols <- pred_cols[has_na_pred]

    if (length(non_const_preds) == 0L) {
        return(list(
            success = FALSE,
            errorCode = "NO_VALID_PREDICTORS",
            message = "All selected predictor columns are constant (zero variance) or completely missing.",
            diagnostics = list(
                constant_predictors = const_count,
                all_na_predictors = all_na_count,
                valid_predictors = 0L
            )
        ))
    }

    # Build row filter when extraction == FALSE and impute == FALSE (complete cases on predictors)
    complete_mask <- rep(TRUE, nrow(dt))
    if (!isTRUE(impute) && !isTRUE(extraction) && length(na_pred_cols) > 0L) {
        for (cn in na_pred_cols) {
            v <- dt[[cn]]
            if (is.numeric(v) || is.integer(v)) {
                complete_mask <- complete_mask & !is.na(v) & is.finite(v)
            } else {
                complete_mask <- complete_mask & !is.na(v) & nzchar(trimws(as.character(v)))
            }
        }
    }

    # Evaluate pre-flight outcome & group health on the rows that will actually enter training
    dt_eff <- if (!isTRUE(extraction)) dt[complete_mask] else dt
    n_eff <- nrow(dt_eff)
    split_frac <- max(0.5, min(0.9, as.numeric(partition_split) / 100))
    train_est <- as.integer(floor(n_eff * split_frac))
    test_est <- as.integer(n_eff - train_est)

    diagnostics <- list(
        rows_after_filter = as.integer(n_eff),
        train_est = train_est,
        test_est = test_est,
        valid_predictors = as.integer(length(non_const_preds)),
        constant_predictors = as.integer(const_count),
        all_na_predictors = as.integer(all_na_count),
        warnings = list()
    )

    if (n_eff < 10L || train_est < 5L || test_est < 5L) {
        return(list(
            success = FALSE,
            errorCode = "INSUFFICIENT_SAMPLES",
            message = sprintf(
                "Only %d complete rows remain (estimated %d train / %d test); at least 5 train and 5 test samples are required.",
                n_eff, train_est, test_est
            ),
            diagnostics = diagnostics
        ))
    }

    out_eff <- dt_eff[[outcome_col]]
    if (identical(outcome_mode, "classification")) {
        out_chr <- trimws(as.character(out_eff))
        cls_tab <- sort(table(out_chr), decreasing = FALSE)
        n_classes <- length(cls_tab)
        diagnostics$class_counts <- as.list(as.integer(cls_tab))
        names(diagnostics$class_counts) <- names(cls_tab)

        if (n_classes < 2L) {
            return(list(
                success = FALSE,
                errorCode = "OUTCOME_SINGLE_CLASS",
                message = "Outcome column contains fewer than 2 distinct classes after filtering missing values.",
                diagnostics = diagnostics
            ))
        }
        if (n_classes > 702L) {
            return(list(
                success = FALSE,
                errorCode = "OUTCOME_TOO_MANY_CLASSES",
                message = sprintf("Outcome has %d unique classes (maximum supported for classification is 702; switch to Regression for continuous targets).", n_classes),
                diagnostics = diagnostics
            ))
        }
        min_cls_cnt <- as.integer(cls_tab[1L])
        rare_classes <- names(cls_tab)[as.integer(cls_tab) < 2L]
        train_min_cls <- as.integer(floor(min_cls_cnt * split_frac))
        test_min_cls <- as.integer(min_cls_cnt - train_min_cls)
        if (length(rare_classes) > 0L || train_min_cls < 1L || test_min_cls < 1L) {
            return(list(
                success = FALSE,
                errorCode = "OUTCOME_RARE_CLASS_UNSPLITABLE",
                message = sprintf(
                    "Rare outcome class(es) [%s] have too few samples (%d) for a %.0f/%.0f stratified train/test split.",
                    paste(head(rare_classes, 5L), collapse = ", "),
                    min_cls_cnt,
                    split_frac * 100,
                    (1 - split_frac) * 100
                ),
                diagnostics = diagnostics
            ))
        }

        if (!is.null(group_col) && nzchar(group_col) && (group_col %in% names(dt_eff))) {
            g_chr <- trimws(as.character(dt_eff[[group_col]]))
            total_groups <- data.table::uniqueN(g_chr)
            if (total_groups < 3L) {
                return(list(
                    success = FALSE,
                    errorCode = "GROUP_OUTCOME_CONFOUNDED",
                    message = sprintf("Subject/Group column has only %d distinct group(s); at least 3 are required for group-aware train/test splitting.", total_groups),
                    diagnostics = diagnostics
                ))
            }
            for (cls_nm in names(cls_tab)) {
                cls_groups <- data.table::uniqueN(g_chr[out_chr == cls_nm])
                if (cls_groups < 2L) {
                    return(list(
                        success = FALSE,
                        errorCode = "GROUP_OUTCOME_CONFOUNDED",
                        message = sprintf("Outcome class '%s' appears in only %d distinct group/donor; group-aware splitting would leave zero '%s' samples in train or test.", cls_nm, cls_groups, cls_nm),
                        diagnostics = diagnostics
                    ))
                }
            }
        }

        if (train_min_cls < as.integer(cv_folds)) {
            diagnostics$warnings <- c(diagnostics$warnings, list(list(
                code = "MINORITY_BELOW_CV_FOLDS",
                message = sprintf("Minority class has ~%d training samples, which is fewer than %d CV folds.", train_min_cls, as.integer(cv_folds)),
                recommended_folds = max(2L, min(as.integer(cv_folds), train_min_cls))
            )))
        }
        if (n_classes > 20L) {
            diagnostics$warnings <- c(diagnostics$warnings, list(list(
                code = "HIGH_CARDINALITY_CLASSIFICATION",
                message = sprintf("Classification target has %d classes; consider Regression if this target is continuous.", n_classes)
            )))
        }
    } else if (identical(outcome_mode, "regression")) {
        out_num <- suppressWarnings(as.numeric(out_eff))
        fin_out <- out_num[is.finite(out_num)]
        if (length(fin_out) < 10L || data.table::uniqueN(fin_out) < 5L) {
            return(list(
                success = FALSE,
                errorCode = "INVALID_REGRESSION_OUTCOME",
                message = "Regression outcome requires at least 10 finite values and 5 unique numeric values.",
                diagnostics = diagnostics
            ))
        }
    } else if (identical(outcome_mode, "survival")) {
        out_num <- suppressWarnings(as.numeric(out_eff))
        events <- sum(out_num == 1, na.rm = TRUE)
        if (!all(out_num %in% c(0, 1)) || events < 3L) {
            return(list(
                success = FALSE,
                errorCode = "INVALID_SURVIVAL_OUTCOME",
                message = "Survival status column must be binary (0/1) with at least 3 observed events.",
                diagnostics = diagnostics
            ))
        }
    }

    if (const_count > 0L) {
        diagnostics$warnings <- c(diagnostics$warnings, list(list(
            code = "CONSTANT_PREDICTORS_PRESENT",
            message = sprintf("%d selected predictor column(s) have zero variance and will be dropped or ignored.", const_count)
        )))
    }

    # Generate resamples CSV(s) into output_dir via multi-threaded fwrite
    dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
    resamples <- list()

    # Helper to emit a single resample CSV
    emit_resample <- function(sub_dt, feat_vec, idx_id) {
        final_cols <- unique(c(feat_vec, role_cols))
        final_cols <- final_cols[final_cols %in% names(sub_dt)]
        out_dt <- if (identical(final_cols, names(sub_dt))) sub_dt else sub_dt[, final_cols, with = FALSE]
        fname <- sprintf("genSysFile_queue_resample_%d.csv", as.integer(idx_id))
        fpath <- file.path(output_dir, fname)
        data.table::fwrite(out_dt, file = fpath, sep = ",", quote = "auto", na = "NA", nThread = threads, showProgress = FALSE)
        Sys.chmod(fpath, mode = "0660")
        n_r <- nrow(out_dt)
        n_tr <- as.integer(floor(n_r * split_frac))
        n_te <- as.integer(n_r - n_tr)
        list(
            resample_index = as.integer(idx_id),
            file_path = fpath,
            samples_total = as.integer(n_r),
            samples_training = n_tr,
            samples_testing = n_te,
            features_total = as.integer(length(feat_vec)),
            datapoints = as.integer(min(.Machine$integer.max, as.numeric(n_r) * as.numeric(length(feat_vec)))),
            features = unname(as.list(feat_vec))
        )
    }

    if (!isTRUE(extraction)) {
        resamples[[1L]] <- emit_resample(dt_eff, pred_cols, 1L)
    } else {
        # Fast multi-set intersection by predictor missingness pattern (capped to top 10 non-redundant complete subsets)
        # Group predictors by exact NA row signature (MD5 of missing row indices)
        na_sigs <- character(length(pred_cols))
        na_rows_by_pred <- vector("list", length(pred_cols))
        for (i in seq_along(pred_cols)) {
            v <- dt[[pred_cols[i]]]
            if (is.numeric(v) || is.integer(v)) {
                m <- which(is.na(v) | !is.finite(v))
            } else {
                m <- which(is.na(v) | !nzchar(trimws(as.character(v))))
            }
            na_rows_by_pred[[i]] <- m
            na_sigs[i] <- if (length(m) == 0L) "COMPLETE" else digest::digest(m, algo = "md5")
        }

        # Group predictors sharing identical missingness pattern
        sig_groups <- split(seq_along(pred_cols), na_sigs)
        # Build progressive subsets sorted by fewest missing rows (highest sample coverage first)
        sig_na_counts <- vapply(sig_groups, function(idxs) length(na_rows_by_pred[[idxs[1L]]]), integer(1L))
        ord <- order(sig_na_counts)
        sig_groups <- sig_groups[ord]

        acc_feats <- character(0)
        acc_na_mask <- rep(FALSE, nrow(dt))
        emitted_keys <- character(0)
        r_idx <- 0L

        for (grp in sig_groups) {
            cand_feats <- c(acc_feats, pred_cols[grp])
            cand_mask <- acc_na_mask
            m_idx <- na_rows_by_pred[[grp[1L]]]
            if (length(m_idx) > 0L) cand_mask[m_idx] <- TRUE
            keep_r <- which(!cand_mask)
            if (length(keep_r) < 10L) {
                next
            }
            sub_key <- paste0(length(keep_r), ":", length(cand_feats))
            acc_feats <- cand_feats
            acc_na_mask <- cand_mask
            if (!(sub_key %in% emitted_keys) && length(cand_feats) >= 1L) {
                emitted_keys <- c(emitted_keys, sub_key)
                r_idx <- r_idx + 1L
                resamples[[r_idx]] <- emit_resample(dt[keep_r], cand_feats, r_idx)
                if (r_idx >= 10L) break
            }
        }

        if (length(resamples) == 0L) {
            resamples[[1L]] <- emit_resample(dt_eff, pred_cols, 1L)
        }
    }

    list(
        success = TRUE,
        diagnostics = diagnostics,
        resamples = resamples
    )
}
