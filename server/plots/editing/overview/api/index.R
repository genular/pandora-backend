#* Get available column stats
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/overview/getAvaliableColumns
pandora$handle$plots$editing$overview$getAvaliableColumns <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        response_data <- list(
            columns = NULL,
            summary = NULL, 
            saveObjectHash = NULL
        )

        selectedFileID <- 0
        if("selectedFileID" %in% names(args)){
            selectedFileID <- as.numeric(args$selectedFileID)
        }
        if (!pandora_assert_owns_files(req, res, selectedFileID)) {
            return(list(success = FALSE, message = "Forbidden"))
        }
        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        # Step 2 - Retrieve File Details (include file identity in cache key)
        message("==> Step 2: Retrieving file details")
        step_time <- Sys.time()
        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")

        cache_dir <- resolve_plots_cache_dir()
        profile_hash <- pandora_make_scoped_hash(
            paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_profile_v5"),
            uid = req$uid,
            hex_len = 40L
        )
        save_obj_hash_prefix <- pandora_make_scoped_hash(
            paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_hash_v5"),
            uid = req$uid,
            hex_len = 40L
        )
        profile_cache_path <- file.path(cache_dir, paste0(profile_hash, ".rds"))

        try_serve_cached_profile <- function() {
            if (!file.exists(profile_cache_path)) {
                return(NULL)
            }
            cached_profile <- tryCatch(readRDS(profile_cache_path), error = function(e) NULL)
            cached_rdata_path <- if (is.list(cached_profile) && is.character(cached_profile$saveObjectHash) && length(cached_profile$saveObjectHash) == 1L && !is.na(cached_profile$saveObjectHash) && nzchar(cached_profile$saveObjectHash)) {
                file.path(cache_dir, paste0(cached_profile$saveObjectHash, ".Rdata"))
            } else {
                ""
            }
            if (is.list(cached_profile) &&
                !is.null(cached_profile$columns) &&
                !is.null(cached_profile$summary) &&
                nzchar(cached_rdata_path) &&
                file.exists(cached_rdata_path)) {
                try(pandora_register_temp_artifact(req$uid, cached_rdata_path, "application/octet-stream", cached_profile$saveObjectHash), silent = TRUE)
                message("==> Serving getAvaliableColumns from cache")
                return(list(success = TRUE, message = cached_profile))
            }
            NULL
        }

        if (!isTRUE(force_refresh)) {
            cached_hit <- try_serve_cached_profile()
            if (!is.null(cached_hit)) {
                return(cached_hit)
            }
        }

        run_ov_cols_cold <- function() {
            if (isTRUE(force_refresh)) {
                for (h_val in c(profile_hash, save_obj_hash_prefix)) {
                    old_files <- list.files(cache_dir, full.names = TRUE, pattern = paste0("^", h_val))
                    old_files <- old_files[!grepl("\\.tmp\\.", basename(old_files))]
                    if (length(old_files) > 0L) invisible(unlink(old_files))
                }
            } else {
                cached_hit <- try_serve_cached_profile()
                if (!is.null(cached_hit)) {
                    return(cached_hit)
                }
            }

        # Step 3 - Process File Header (fast .catalog.rds / .catalog.tsv.gz / rbindlist loader)
        message("==> Step 3: Processing file header")
        step_time <- Sys.time()
        fileHeader <- pandora_load_file_header(selectedFileDetails)
        if (nrow(fileHeader) > 0L) {
            rownames(fileHeader) <- NULL
        }
        message("==> Completed Step 3: File header processed in ", Sys.time() - step_time)

        cat_src <- attr(fileHeader, "catalog_source")
        cat_rows <- attr(fileHeader, "rows_total")
        cat_top_levels <- attr(fileHeader, "top_levels")
        has_fast_catalog <- identical(cat_src, "rds") &&
            !is.null(cat_rows) && length(cat_rows) == 1L && is.finite(as.numeric(cat_rows)) &&
            nrow(fileHeader) > 0L &&
            all(c("unique_count", "na_count", "is_numeric", "is_constant") %in% names(fileHeader))

        id_name_pattern <- "^(id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|row[_ .-]?id|index|accession|barcode|uuid|case[_ .-]?id)$"

        if (isTRUE(has_fast_catalog)) {
            # Fast-path: reuse precomputed .catalog.rds stats for <30 ms cold load on wide datasets
            message("==> Step 4-5: Using precomputed .catalog.rds profile stats (zero CSV read)")
            step_time <- Sys.time()
            total_rows <- as.integer(cat_rows)
            total_cols <- as.integer(nrow(fileHeader))
            n_header <- total_cols

            col_non_na_unique <- as.integer(ifelse(is.na(fileHeader$unique_count), 0L, fileHeader$unique_count))
            col_na_count <- as.integer(ifelse(is.na(fileHeader$na_count), 0L, fileHeader$na_count))
            non_na_n_vec <- pmax(0L, total_rows - col_na_count)
            col_na_pct <- if (total_rows > 0L) round(col_na_count / total_rows, 4) else rep(0, n_header)

            is_num_vec <- !is.na(fileHeader$is_numeric) & as.logical(fileHeader$is_numeric)
            col_valid_numeric <- as.integer(is_num_vec)
            is_const_vec <- (!is.na(fileHeader$is_constant) & as.logical(fileHeader$is_constant)) | (col_non_na_unique <= 1L)
            col_is_constant <- as.integer(is_const_vec)
            col_valid_zv <- as.integer(is_num_vec & !is_const_vec & col_non_na_unique >= 2L)
            col_valid_10p <- as.integer(total_rows > 0L & (col_non_na_unique < (total_rows / 10) | (col_non_na_unique >= 2L & col_non_na_unique <= 5L & total_rows <= 25L)))
            col_is_id_like <- as.integer(total_rows >= 5L & col_na_count == 0L & col_non_na_unique == non_na_n_vec & (!is_num_vec | grepl(id_name_pattern, as.character(fileHeader$original), ignore.case = TRUE)))

            col_data_type <- rep("categorical", n_header)
            col_data_type[col_valid_numeric == 1L & col_non_na_unique > 2L] <- "numeric"
            col_data_type[col_non_na_unique == 2L] <- "binary"
            col_data_type[col_is_id_like == 1L & col_valid_numeric == 0L] <- "text_id"
            col_data_type[col_is_constant == 1L] <- "constant"

            col_min <- rep(NA_real_, n_header)
            col_median <- rep(NA_real_, n_header)
            col_max <- rep(NA_real_, n_header)
            col_min_class_count <- rep(NA_integer_, n_header)
            col_imbalance_ratio <- rep(NA_real_, n_header)
            top_levels_list <- rep(list(NA), n_header)

            if (is.list(cat_top_levels) && length(cat_top_levels) == n_header) {
                tl_cand_idx <- which(col_non_na_unique >= 2L & col_non_na_unique <= 12L)
                top_levels_filled <- 0L
                max_top_levels_cols <- 100L
                for (k in tl_cand_idx) {
                    tl_entry <- cat_top_levels[[k]]
                    if (is.list(tl_entry) && length(tl_entry$values) >= 2L && length(tl_entry$counts) == length(tl_entry$values)) {
                        u_vals <- as.character(tl_entry$values)
                        cnts <- as.integer(tl_entry$counts)
                        ord_lvl <- order(-cnts, u_vals)
                        u_vals <- u_vals[ord_lvl]
                        cnts <- cnts[ord_lvl]
                        non_na_n <- non_na_n_vec[k]
                        pcts <- if (non_na_n > 0L) round(100 * cnts / non_na_n, 1) else rep(0, length(cnts))
                        top_levels_list[[k]] <- data.frame(
                            label = u_vals,
                            count = cnts,
                            pct = as.numeric(pcts),
                            stringsAsFactors = FALSE
                        )
                        min_cnt <- cnts[length(cnts)]
                        col_min_class_count[k] <- as.integer(min_cnt)
                        col_imbalance_ratio[k] <- if (min_cnt > 0L) round(cnts[1L] / min_cnt, 2) else NA_real_
                        top_levels_filled <- top_levels_filled + 1L
                        if (top_levels_filled >= max_top_levels_cols) break
                    }
                }
            }

            columns_df <- data.frame(
                original = as.character(fileHeader$original),
                position = as.numeric(fileHeader$position),
                remapped = as.character(fileHeader$remapped),
                unique_count = as.numeric(col_non_na_unique),
                non_na_unique = col_non_na_unique,
                valid_numeric = col_valid_numeric,
                valid_zv = col_valid_zv,
                valid_10p = col_valid_10p,
                na_count = col_na_count,
                na_percentage = col_na_pct,
                is_constant = col_is_constant,
                is_id_like = col_is_id_like,
                data_type = col_data_type,
                min = col_min,
                median = col_median,
                max = col_max,
                min_class_count = col_min_class_count,
                imbalance_ratio = col_imbalance_ratio,
                stringsAsFactors = FALSE
            )
            columns_df$top_levels <- I(top_levels_list)

            if (nrow(columns_df) > 0L) {
                ord_cols <- order(columns_df$valid_10p, decreasing = TRUE)
                columns_df <- columns_df[ord_cols, , drop = FALSE]
                rownames(columns_df) <- NULL
            }
            response_data$columns <- columns_df

            total_cells <- as.double(total_rows) * as.double(total_cols)
            total_na_cells <- sum(as.double(col_na_count))
            summary_obj <- list(
                total_rows = total_rows,
                total_cols = total_cols,
                numeric_cols = as.integer(sum(col_data_type == "numeric")),
                categorical_cols = as.integer(sum(col_data_type == "categorical")),
                binary_cols = as.integer(sum(col_data_type == "binary")),
                id_like_cols = as.integer(sum(col_is_id_like == 1L)),
                zero_variance_cols = as.integer(sum(col_is_constant == 1L)),
                high_na_cols = as.integer(sum(col_na_pct > 0.30)),
                overall_na_pct = if (total_cells > 0) round(100 * total_na_cells / total_cells, 2) else 0,
                sample_feature_ratio = round(total_rows / max(1L, total_cols), 3),
                is_high_dimensional = isTRUE(total_cols > total_rows * 2L)
            )
            if (total_na_cells == 0) {
                summary_obj$complete_rows <- total_rows
                summary_obj$complete_rows_pct <- if (total_rows > 0L) 100 else 0
            }
            response_data$summary <- summary_obj
            message("==> Completed Step 4-7 (.catalog.rds fast path) in ", Sys.time() - step_time)
        } else {
        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }
        message("==> Completed Step 2: File details retrieved in ", Sys.time() - step_time)

        # Step 4 - Load Dataset (fast C reader; string trimming performed in single-pass profiler)
        message("==> Step 4: Loading dataset")
        step_time <- Sys.time()
        na_strings_vec <- if (exists("PANDORA_NA_STRINGS")) {
            PANDORA_NA_STRINGS
        } else {
            c("", "NA", "na", "N/A", "n/a", "NaN", "nan", "NaaN", "naan", "NULL", "null", "None", "none", "missing", "#N/A", "#VALUE!", "#REF!", "#DIV/0!", "#NAME?", "#NUM!")
        }
        dataset <- data.table::fread(selectedFilePath, header = TRUE, sep = ",", na.strings = na_strings_vec, stringsAsFactors = FALSE, data.table = FALSE)
        message("==> Completed Step 4: Dataset loaded in ", Sys.time() - step_time)


        # Step 5 & 6 - Single-pass vectorized column profiler & dataset summary
        message("==> Step 5: Profiling columns and computing summary")
        step_time <- Sys.time()
        missing_tokens <- na_strings_vec

        total_rows <- as.integer(nrow(dataset))
        total_cols <- as.integer(ncol(dataset))
        dataset_names <- names(dataset)
        n_header <- nrow(fileHeader)
        col_match_idx <- match(fileHeader$remapped, dataset_names)

        row_has_na <- logical(total_rows)
        col_unique_count <- as.numeric(fileHeader$unique_count)
        col_non_na_unique <- integer(n_header)
        col_valid_numeric <- integer(n_header)
        col_valid_zv <- integer(n_header)
        col_valid_10p <- integer(n_header)
        col_na_count <- integer(n_header)
        col_na_pct <- numeric(n_header)
        col_is_constant <- integer(n_header)
        col_is_id_like <- integer(n_header)
        col_data_type <- rep("categorical", n_header)
        col_min <- rep(NA_real_, n_header)
        col_median <- rep(NA_real_, n_header)
        col_max <- rep(NA_real_, n_header)
        col_min_class_count <- rep(NA_integer_, n_header)
        col_imbalance_ratio <- rep(NA_real_, n_header)
        top_levels_list <- rep(list(NA), n_header)
        top_levels_filled <- 0L
        max_top_levels_cols <- 100L

        for (k in seq_len(n_header)) {
            ds_idx <- col_match_idx[k]
            if (is.na(ds_idx)) {
                col_is_constant[k] <- 1L
                col_data_type[k] <- "constant"
                next
            }
            col <- dataset[[ds_idx]]
            is_num_i <- is.numeric(col)

            if (is.character(col)) {
                trimmed <- trimws(col)
                na_mask <- is.na(trimmed) | (trimmed %in% missing_tokens)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) trimmed else trimmed[!na_mask]
            } else if (is.factor(col)) {
                lvls <- trimws(levels(col))
                bad_lvls <- which(is.na(lvls) | (lvls %in% missing_tokens))
                col_int <- as.integer(col)
                na_mask <- if (length(bad_lvls) > 0L) is.na(col_int) | (col_int %in% bad_lvls) else is.na(col_int)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) lvls[col_int] else lvls[col_int[!na_mask]]
            } else {
                na_mask <- is.na(col)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) col else col[!na_mask]
            }

            if (na_count_i > 0L && total_rows > 0L) {
                row_has_na <- row_has_na | na_mask
            }

            non_na_n <- total_rows - na_count_i
            non_na_unique_i <- if (non_na_n <= 0L) 0L else as.integer(data.table::uniqueN(non_na))
            na_pct_i <- if (total_rows > 0L) round(na_count_i / total_rows, 4) else 0
            valid_num_i <- if (is_num_i) 1L else 0L
            valid_zv_i <- 0L

            if (is_num_i && non_na_n > 0L) {
                xf <- if (all(is.finite(non_na))) non_na else non_na[is.finite(non_na)]
                if (length(xf) > 0L) {
                    rng <- range(xf)
                    col_min[k] <- round(rng[1L], 4)
                    col_max[k] <- round(rng[2L], 4)
                    col_median[k] <- round(stats::median(xf), 4)
                    if (length(xf) >= 2L && rng[2L] != rng[1L]) {
                        valid_zv_i <- 1L
                    }
                }
            }

            valid_10p_i <- if (total_rows > 0L && (non_na_unique_i < total_rows / 10 || (non_na_unique_i >= 2L && non_na_unique_i <= 5L && total_rows <= 25L))) 1L else 0L
            is_const_i <- if (non_na_unique_i <= 1L) 1L else 0L

            orig_name <- fileHeader$original[k]
            is_id_i <- 0L
            if (total_rows >= 5L && na_count_i == 0L && non_na_unique_i == non_na_n) {
                if (valid_num_i == 0L ||
                    grepl(id_name_pattern, orig_name, ignore.case = TRUE) ||
                    (is_num_i && all(is.finite(col)) && all(col == floor(col)) && {
                        sc <- sort(as.double(col))
                        length(unique(diff(sc))) == 1L && sc[1L] %in% c(0, 1)
                    })) {
                    is_id_i <- 1L
                }
            }

            dtype_i <- if (is_const_i == 1L) {
                "constant"
            } else if (is_id_i == 1L && valid_num_i == 0L) {
                "text_id"
            } else if (non_na_unique_i == 2L) {
                "binary"
            } else if (valid_num_i == 1L && non_na_unique_i > 2L) {
                "numeric"
            } else {
                "categorical"
            }

            col_unique_count[k] <- as.numeric(non_na_unique_i)
            col_non_na_unique[k] <- non_na_unique_i
            col_valid_numeric[k] <- valid_num_i
            col_valid_zv[k] <- valid_zv_i
            col_valid_10p[k] <- valid_10p_i
            col_na_count[k] <- as.integer(na_count_i)
            col_na_pct[k] <- na_pct_i
            col_is_constant[k] <- is_const_i
            col_is_id_like[k] <- is_id_i
            col_data_type[k] <- dtype_i

            if (non_na_unique_i >= 2L && non_na_unique_i <= 12L && top_levels_filled < max_top_levels_cols) {
                vals_chr <- as.character(non_na)
                u_vals <- unique(vals_chr)
                cnts <- tabulate(match(vals_chr, u_vals), nbins = length(u_vals))
                ord_lvl <- order(-cnts, u_vals)
                u_vals <- u_vals[ord_lvl]
                cnts <- cnts[ord_lvl]
                pcts <- if (non_na_n > 0L) round(100 * cnts / non_na_n, 1) else rep(0, length(cnts))
                top_levels_list[[k]] <- data.frame(
                    label = u_vals,
                    count = as.integer(cnts),
                    pct = as.numeric(pcts),
                    stringsAsFactors = FALSE
                )
                min_cnt <- cnts[length(cnts)]
                col_min_class_count[k] <- as.integer(min_cnt)
                col_imbalance_ratio[k] <- if (min_cnt > 0L) round(cnts[1L] / min_cnt, 2) else NA_real_
                top_levels_filled <- top_levels_filled + 1L
            }
        }

        # Fold any dataset columns missing from fileHeader into row completeness & overall NA count
        extra_na_cells <- 0
        unmatched_ds_idx <- setdiff(seq_len(total_cols), col_match_idx[!is.na(col_match_idx)])
        for (ds_idx in unmatched_ds_idx) {
            col <- dataset[[ds_idx]]
            if (is.character(col)) {
                trimmed <- trimws(col)
                na_mask <- is.na(trimmed) | (trimmed %in% missing_tokens)
            } else if (is.factor(col)) {
                lvls <- trimws(levels(col))
                bad_lvls <- which(is.na(lvls) | (lvls %in% missing_tokens))
                col_int <- as.integer(col)
                na_mask <- if (length(bad_lvls) > 0L) is.na(col_int) | (col_int %in% bad_lvls) else is.na(col_int)
            } else {
                na_mask <- is.na(col)
            }
            na_c <- sum(na_mask)
            if (na_c > 0L && total_rows > 0L) {
                row_has_na <- row_has_na | na_mask
                extra_na_cells <- extra_na_cells + as.double(na_c)
            }
        }
        message("==> Completed Step 5: Columns profiled in ", Sys.time() - step_time)

        # Step 7 - Prepare Response Data
        message("==> Step 7: Preparing response data")
        step_time <- Sys.time()
        columns_df <- data.frame(
            original = as.character(fileHeader$original),
            position = as.numeric(fileHeader$position),
            remapped = as.character(fileHeader$remapped),
            unique_count = col_unique_count,
            non_na_unique = col_non_na_unique,
            valid_numeric = col_valid_numeric,
            valid_zv = col_valid_zv,
            valid_10p = col_valid_10p,
            na_count = col_na_count,
            na_percentage = col_na_pct,
            is_constant = col_is_constant,
            is_id_like = col_is_id_like,
            data_type = col_data_type,
            min = col_min,
            median = col_median,
            max = col_max,
            min_class_count = col_min_class_count,
            imbalance_ratio = col_imbalance_ratio,
            stringsAsFactors = FALSE
        )
        columns_df$top_levels <- I(top_levels_list)

        if (nrow(columns_df) > 0L) {
            ord_cols <- order(columns_df$valid_10p, decreasing = TRUE)
            columns_df <- columns_df[ord_cols, , drop = FALSE]
            rownames(columns_df) <- NULL
        }
        response_data$columns <- columns_df

        matched_mask <- !is.na(col_match_idx) & !duplicated(col_match_idx)
        total_cells <- as.double(total_rows) * as.double(total_cols)
        total_na_cells <- sum(as.double(col_na_count[matched_mask])) + extra_na_cells
        complete_rows <- as.integer(sum(!row_has_na))

        response_data$summary <- list(
            total_rows = total_rows,
            total_cols = total_cols,
            numeric_cols = as.integer(sum(col_data_type[matched_mask] == "numeric")),
            categorical_cols = as.integer(sum(col_data_type[matched_mask] == "categorical")),
            binary_cols = as.integer(sum(col_data_type[matched_mask] == "binary")),
            id_like_cols = as.integer(sum(col_is_id_like[matched_mask] == 1L)),
            zero_variance_cols = as.integer(sum(col_is_constant[matched_mask] == 1L)),
            high_na_cols = as.integer(sum(col_na_pct[matched_mask] > 0.30)),
            overall_na_pct = if (total_cells > 0) round(100 * total_na_cells / total_cells, 2) else 0,
            complete_rows = complete_rows,
            complete_rows_pct = if (total_rows > 0L) round(100 * complete_rows / total_rows, 1) else 0,
            sample_feature_ratio = round(total_rows / max(1L, total_cols), 3),
            is_high_dimensional = isTRUE(total_cols > total_rows * 2L)
        )
        message("==> Completed Step 7: Response data prepared in ", Sys.time() - step_time)
        }

        # Save downloadable .Rdata first, then atomically publish unified profile .rds cache
        rdata_path <- tempfile(pattern = save_obj_hash_prefix, tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            columns = response_data$columns,
            summary = response_data$summary,
            settings = settings,
            fileHeader = fileHeader
        )
        saveCachedList(rdata_path, processingData)
        response_data$saveObjectHash <- sub("\\.Rdata$", "", basename(rdata_path), ignore.case = TRUE)
        try(pandora_register_temp_artifact(req$uid, rdata_path, "application/octet-stream", response_data$saveObjectHash), silent = TRUE)

        atomicSaveRDS(response_data, profile_cache_path)

        return (list(success = TRUE, message = response_data))
        }

        return(pandora_with_cache_lock(paste0("edit_ov_cols:", profile_hash), run_ov_cols_cold()))
    }
)


#* Plot tableplot
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/overview/render-plot
pandora$handle$plots$editing$overview$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        start_time <- Sys.time()
        message("==> Step 1: Function start at ", start_time)

        response_data <- list(
            table_plot = NULL, table_plot_png = NULL,
            distribution_plot = NULL, distribution_plot_png = NULL,
            saveObjectHash = NULL,
            interactiveData = NULL,
            panel = NULL
        )

        selectedFileID <- if("selectedFileID" %in% names(args)) as.numeric(args$selectedFileID) else 0
        if (!pandora_assert_owns_files(req, res, selectedFileID)) {
            return(list(success = FALSE, message = "Forbidden"))
        }
        settings <- if("settings" %in% names(args)) jsonlite::fromJSON(args$settings) else NULL

        # Default settings
        settings$selectedColumns <- if(is_var_empty(settings$selectedColumns)) NULL else settings$selectedColumns
        raw_cut_ov <- suppressWarnings(as.integer(if (is_var_empty(settings$cutOffColumnSize)) 50 else settings$cutOffColumnSize)[1L])
        settings$cutOffColumnSize <- if (is.na(raw_cut_ov) || raw_cut_ov < 2L) 50L else min(50000L, raw_cut_ov)
        settings$groupingVariable <- if(is_var_empty(settings$groupingVariable)) NULL else settings$groupingVariable
        settings$preProcessDataset <- if(is_var_empty(settings$preProcessDataset)) NULL else settings$preProcessDataset
        settings$fontSize <- if(is_var_empty(settings$fontSize)) 12 else settings$fontSize
        settings$theme <- if(is_var_empty(settings$theme)) "theme_gray" else settings$theme
        settings$colorPalette <- if(is_var_empty(settings$colorPalette)) "RdPu" else settings$colorPalette
        settings$aspect_ratio <- pandora_clamp_plot_dims(12, settings$aspect_ratio, default_size = 12, default_ratio = 1)$aspect_ratio

        panel <- tolower(trimws(as.character(settings$panel %||% "all")[1L]))
        if (is.na(panel) || !nzchar(panel)) {
            panel <- "all"
        }

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
            settings_for_hash$panel <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        # Step 2 - Retrieve file details (include file identity in cache key)
        message("==> Step 2: Retrieving file details")
        step_time <- Sys.time()
        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")

        # Generate deterministic hashes for caching (keyed WITHOUT panel)
        cache_dir <- resolve_plots_cache_dir()
        core_hash <- pandora_make_scoped_hash(
            paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_core_v4"),
            uid = req$uid,
            hex_len = 40L
        )
        ov_state_path <- file.path(cache_dir, paste0("ov_state_v4_", core_hash, ".rds"))
        plot_unique_hash <- list(
            table_plot = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_table_plot_v4"), uid = req$uid, hex_len = 40L),
            distribution_plot = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_distribution_plot_v4"), uid = req$uid, hex_len = 40L),
            saveObjectHash = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_render_plot_v4"), uid = req$uid, hex_len = 40L)
        )
        message("==> Completed Step 2: Hash generation took ", Sys.time() - step_time)

        is_all <- identical(panel, "all")
        is_interactive <- identical(panel, "interactive")
        want_table <- is_all || identical(panel, "table_plot")
        want_dist <- is_all || identical(panel, "distribution_plot")

        register_ov_download <- function(soh) {
            if (is.character(soh) && length(soh) == 1L && !is.na(soh) && nzchar(soh)) {
                rdata_p <- file.path(cache_dir, paste0(soh, ".Rdata"))
                if (file.exists(rdata_p)) {
                    try(pandora_register_temp_artifact(req$uid, rdata_p, "application/octet-stream", soh), silent = TRUE)
                }
            }
        }

        try_serve_cached_ov <- function() {
            if (!file.exists(ov_state_path)) {
                return(NULL)
            }
            st <- tryCatch(readRDS(ov_state_path), error = function(e) NULL)
            if (!is.list(st) || is.null(st$dataset_filtered) || is.null(st$fileHeader)) {
                return(NULL)
            }
            tbl_ref <- NULL
            dist_ref <- NULL
            if (want_table) {
                tbl_ref <- pandora_existing_plot_asset_ref(plot_unique_hash[["table_plot"]], cache_dir = cache_dir, require_png = TRUE)
                if (is.null(tbl_ref)) return(NULL)
            }
            if (want_dist) {
                dist_ref <- pandora_existing_plot_asset_ref(plot_unique_hash[["distribution_plot"]], cache_dir = cache_dir, require_png = TRUE)
                if (is.null(dist_ref)) return(NULL)
            }
            out <- response_data
            out$panel <- panel
            out$interactiveData <- st$interactiveData
            out$saveObjectHash <- st$saveObjectHash
            if (want_table) {
                out$table_plot <- tbl_ref
                out$table_plot_png <- tbl_ref
            }
            if (want_dist) {
                out$distribution_plot <- dist_ref
                out$distribution_plot_png <- dist_ref
            }
            register_ov_download(out$saveObjectHash)
            message("==> Serving overview renderPlot [", panel, "] from cache")
            list(success = TRUE, message = out)
        }

        if (!isTRUE(force_refresh)) {
            cached_hit <- try_serve_cached_ov()
            if (!is.null(cached_hit)) {
                return(cached_hit)
            }
        }

        build_or_load_ov_state <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(ov_state_path)) invisible(unlink(ov_state_path))
            } else if (file.exists(ov_state_path)) {
                st <- tryCatch(readRDS(ov_state_path), error = function(e) NULL)
                if (is.list(st) && !is.null(st$dataset_filtered) && !is.null(st$fileHeader)) {
                    return(list(ok = TRUE, state = st, from_cache = TRUE))
                }
            }

            # Step 4 - Download dataset
            message("==> Step 4: Downloading dataset")
            step_time <- Sys.time()
            selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
            if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
                return(list(ok = FALSE, response = list(success = FALSE, message = response_data)))
            }
            message("==> Completed Step 4: File details retrieval took ", Sys.time() - step_time)

            # Step 5 - Process file header
            message("==> Step 5: Processing file header")
            step_time <- Sys.time()
            fileHeader <- pandora_load_file_header(selectedFileDetails)
            message("==> Completed Step 5: File header processing took ", Sys.time() - step_time)

            # Step 6 - Load dataset
            message("==> Step 6: Loading dataset")
            step_time <- Sys.time()
            dataset <- loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
            message("==> Completed Step 6: Dataset loading took ", Sys.time() - step_time)

            # Step 7 - Prepare columns and grouping variable
            message("==> Step 7: Preparing columns and grouping variable")
            step_time <- Sys.time()
            if(!is_null(settings$groupingVariable)){
                settings$groupingVariable <- fileHeader %>% filter(remapped %in% settings$groupingVariable) %>% pull(remapped)
            }
            if(is_null(settings$selectedColumns)) {
                cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
                candidateHeader <- if (!is_null(settings$groupingVariable)) {
                    fileHeader %>% filter(!(remapped %in% settings$groupingVariable))
                } else {
                    fileHeader
                }
                selectedColumns <- candidateHeader %>%
                    arrange(desc(unique_count), position) %>%
                    slice_head(n = cutoff_n) %>%
                    arrange(position) %>%
                    select(remapped)
                settings$selectedColumns <- selectedColumns$remapped
            }
            message("==> Completed Step 7: Columns and grouping preparation took ", Sys.time() - step_time)

            # Step 8 - Filter and preprocess dataset
            message("==> Step 8: Filtering and preprocessing dataset")
            step_time <- Sys.time()
            dataset_filtered <- dataset[, names(dataset) %in% c(settings$selectedColumns, settings$groupingVariable), drop = FALSE]
            if (!is.null(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
                if (is.character(settings$preProcessDataset)) {
                    pp_res <- preProcessResample(dataset_filtered, settings$preProcessDataset, settings$groupingVariable, settings$groupingVariable)
                    if (!is.null(pp_res$datasetData)) {
                        dataset_filtered <- pp_res$datasetData
                    }
                } else if (isTRUE(settings$preProcessDataset)) {
                    pp_res <- preProcessResample(dataset_filtered, c("medianImpute", "center", "scale"), settings$groupingVariable, settings$groupingVariable)
                    if (!is.null(pp_res$datasetData)) {
                        dataset_filtered <- pp_res$datasetData
                    }
                }
            }
            message("==> Completed Step 8: Dataset filtering/preprocessing took ", Sys.time() - step_time)

            # Build compact interactive summary payload (missingness + feature distributions)
            interactiveData <- tryCatch({
                na_tokens <- if (exists("PANDORA_NA_STRINGS")) {
                    PANDORA_NA_STRINGS
                } else {
                    c("", "NA", "na", "N/A", "n/a", "NaN", "nan", "NaaN", "naan", "NULL", "null", "None", "none", "missing", "#N/A", "#VALUE!", "#REF!", "#DIV/0!", "#NAME?", "#NUM!")
                }
                fh_remapped <- as.character(fileHeader$remapped)
                fh_original <- trimws(as.character(fileHeader$original))
                fh_position <- suppressWarnings(as.numeric(fileHeader$position))

                decode_col_names <- function(rm_vec) {
                    rm_chr <- as.character(rm_vec)
                    mi <- match(rm_chr, fh_remapped)
                    out <- rm_chr
                    ok <- !is.na(mi) & !is.na(fh_original[mi]) & nzchar(fh_original[mi])
                    out[ok] <- fh_original[mi[ok]]
                    out
                }

                extract_non_na <- function(col) {
                    if (is.character(col)) {
                        tr <- trimws(col)
                        na_m <- is.na(tr) | (tr %in% na_tokens)
                        list(na_mask = na_m, non_na = if (any(na_m)) tr[!na_m] else tr)
                    } else if (is.factor(col)) {
                        lvls <- trimws(levels(col))
                        bad_lvls <- which(is.na(lvls) | (lvls %in% na_tokens))
                        ci <- as.integer(col)
                        na_m <- if (length(bad_lvls) > 0L) is.na(ci) | (ci %in% bad_lvls) else is.na(ci)
                        list(na_mask = na_m, non_na = if (any(na_m)) lvls[ci[!na_m]] else lvls[ci])
                    } else {
                        na_m <- is.na(col)
                        list(na_mask = na_m, non_na = if (any(na_m)) col[!na_m] else col)
                    }
                }

                grp_remapped <- if (!is.null(settings$groupingVariable) && length(settings$groupingVariable) > 0L) {
                    g_cand <- tail(as.character(settings$groupingVariable), 1L)
                    if (!is.na(g_cand) && nzchar(g_cand) && (g_cand %in% names(dataset_filtered))) g_cand else NULL
                } else {
                    NULL
                }
                grp_original <- if (!is.null(grp_remapped)) decode_col_names(grp_remapped)[1L] else NULL

                filt_cols <- names(dataset_filtered)
                n_filt_cols <- length(filt_cols)
                n_filt_rows <- as.integer(nrow(dataset_filtered))
                missingness_list <- list()
                if (n_filt_cols > 0L) {
                    filt_orig <- decode_col_names(filt_cols)
                    mi_pos <- match(filt_cols, fh_remapped)
                    filt_pos <- ifelse(!is.na(mi_pos) & is.finite(fh_position[mi_pos]), fh_position[mi_pos], seq_len(n_filt_cols) + 1e7)

                    miss_na_cnt <- integer(n_filt_cols)
                    miss_na_pct <- numeric(n_filt_cols)
                    miss_comp_cnt <- integer(n_filt_cols)
                    miss_uniq_cnt <- integer(n_filt_cols)
                    miss_dtype <- character(n_filt_cols)

                    for (k in seq_len(n_filt_cols)) {
                        col <- dataset_filtered[[k]]
                        ex <- extract_non_na(col)
                        na_c <- as.integer(sum(ex$na_mask))
                        comp_c <- as.integer(n_filt_rows - na_c)
                        uniq_c <- if (comp_c > 0L) as.integer(data.table::uniqueN(ex$non_na)) else 0L
                        miss_na_cnt[k] <- na_c
                        miss_comp_cnt[k] <- comp_c
                        miss_na_pct[k] <- if (n_filt_rows > 0L) round(100 * na_c / n_filt_rows, 2) else 0
                        miss_uniq_cnt[k] <- uniq_c
                        miss_dtype[k] <- if (uniq_c <= 1L) {
                            "constant"
                        } else if (uniq_c == 2L) {
                            "binary"
                        } else if (is.numeric(col)) {
                            "numeric"
                        } else {
                            "categorical"
                        }
                    }

                    ord_miss <- order(-miss_na_pct, filt_pos)
                    take_miss <- ord_miss[seq_len(min(60L, n_filt_cols))]
                    missingness_list <- lapply(take_miss, function(k) {
                        list(
                            column = filt_orig[k],
                            dataType = miss_dtype[k],
                            naCount = miss_na_cnt[k],
                            naPct = miss_na_pct[k],
                            completeCount = miss_comp_cnt[k],
                            uniqueCount = miss_uniq_cnt[k]
                        )
                    })
                }

                grp_vals <- NULL
                top_groups <- character(0)
                if (!is.null(grp_remapped)) {
                    raw_g <- trimws(as.character(dataset_filtered[[grp_remapped]]))
                    raw_g[is.na(raw_g) | (raw_g %in% na_tokens)] <- NA_character_
                    grp_vals <- raw_g
                    g_non_na <- raw_g[!is.na(raw_g)]
                    if (length(g_non_na) > 0L) {
                        ug <- unique(g_non_na)
                        gc <- tabulate(match(g_non_na, ug), nbins = length(ug))
                        g_ord <- order(-gc, ug)
                        top_groups <- ug[g_ord[seq_len(min(10L, length(ug)))]]
                    }
                }

                summarize_num <- function(v, grp_label) {
                    qs <- as.numeric(stats::quantile(v, probs = c(0.25, 0.5, 0.75), names = FALSE, type = 7))
                    list(
                        group = as.character(grp_label),
                        n = as.integer(length(v)),
                        mean = round(mean(v), 4),
                        sd = if (length(v) >= 2L) round(stats::sd(v), 4) else 0,
                        min = round(min(v), 4),
                        q25 = round(qs[1L], 4),
                        median = round(qs[2L], 4),
                        q75 = round(qs[3L], 4),
                        max = round(max(v), 4)
                    )
                }

                dist_candidates <- intersect(as.character(settings$selectedColumns), filt_cols)
                if (!is.null(grp_remapped)) {
                    dist_candidates <- setdiff(dist_candidates, grp_remapped)
                }
                distributions_list <- list()
                for (cn in dist_candidates) {
                    if (length(distributions_list) >= 12L) break
                    col <- dataset_filtered[[cn]]
                    orig_nm <- decode_col_names(cn)[1L]
                    if (is.numeric(col)) {
                        fin_mask <- is.finite(col)
                        v_all <- as.numeric(col[fin_mask])
                        if (length(v_all) < 2L) next

                        groups_list <- list(summarize_num(v_all, "All"))
                        if (length(top_groups) > 0L) {
                            for (g_lbl in top_groups) {
                                vg <- as.numeric(col[fin_mask & !is.na(grp_vals) & grp_vals == g_lbl])
                                if (length(vg) >= 1L) {
                                    groups_list[[length(groups_list) + 1L]] <- summarize_num(vg, g_lbl)
                                }
                            }
                        }

                        vmin <- min(v_all)
                        vmax <- max(v_all)
                        is_const <- (vmin == vmax)
                        if (is_const) {
                            pad <- if (vmin == 0) 0.5 else abs(vmin) * 0.05
                            raw_edges <- c(vmin - pad, vmax + pad)
                            raw_counts <- as.integer(length(v_all))
                        } else {
                            h_obj <- tryCatch(
                                graphics::hist(v_all, breaks = 20L, plot = FALSE),
                                error = function(e) NULL
                            )
                            if (is.null(h_obj) || length(h_obj$breaks) < 2L) {
                                pad <- if (vmin == 0) 0.5 else abs(vmin) * 0.05
                                raw_edges <- c(vmin - pad, vmax + pad)
                                raw_counts <- as.integer(length(v_all))
                                is_const <- TRUE
                            } else {
                                raw_edges <- as.numeric(h_obj$breaks)
                                raw_counts <- as.integer(h_obj$counts)
                            }
                        }

                        hist_entry <- list(
                            edges = I(signif(raw_edges, 6)),
                            counts = I(raw_counts)
                        )
                        if (length(top_groups) > 0L) {
                            by_grp <- stats::setNames(list(), character(0))
                            e_lo <- raw_edges[1L]
                            e_hi <- raw_edges[length(raw_edges)]
                            for (g_lbl in top_groups) {
                                vg <- as.numeric(col[fin_mask & !is.na(grp_vals) & grp_vals == g_lbl])
                                if (length(vg) == 0L) {
                                    by_grp[[g_lbl]] <- I(integer(length(raw_counts)))
                                } else if (is_const) {
                                    by_grp[[g_lbl]] <- I(as.integer(length(vg)))
                                } else {
                                    vg_clamped <- pmin(pmax(vg, e_lo), e_hi)
                                    hg <- tryCatch(
                                        graphics::hist(vg_clamped, breaks = raw_edges, plot = FALSE, include.lowest = TRUE, right = TRUE),
                                        error = function(e) NULL
                                    )
                                    by_grp[[g_lbl]] <- if (!is.null(hg)) I(as.integer(hg$counts)) else I(integer(length(raw_counts)))
                                }
                            }
                            if (length(by_grp) > 0L) {
                                hist_entry$byGroup <- by_grp
                            }
                        }

                        distributions_list[[length(distributions_list) + 1L]] <- list(
                            column = orig_nm,
                            type = "numeric",
                            groups = groups_list,
                            histogram = hist_entry
                        )
                    } else {
                        ex <- extract_non_na(col)
                        vals_chr <- as.character(ex$non_na)
                        n_valid <- length(vals_chr)
                        if (n_valid == 0L) next
                        u_vals <- unique(vals_chr)
                        cnts <- tabulate(match(vals_chr, u_vals), nbins = length(u_vals))
                        ord_c <- order(-cnts, u_vals)
                        take_c <- ord_c[seq_len(min(15L, length(u_vals)))]
                        cats_list <- lapply(take_c, function(i) {
                            list(
                                label = u_vals[i],
                                count = as.integer(cnts[i]),
                                pct = round(100 * cnts[i] / n_valid, 1)
                            )
                        })
                        distributions_list[[length(distributions_list) + 1L]] <- list(
                            column = orig_nm,
                            type = "categorical",
                            categories = cats_list
                        )
                    }
                }

                list(
                    totalRows = as.integer(nrow(dataset)),
                    totalCols = as.integer(ncol(dataset)),
                    shownCols = as.integer(length(missingness_list)),
                    groupingVariable = grp_original,
                    missingness = missingness_list,
                    distributions = distributions_list
                )
            }, error = function(e) {
                warning(paste0("==> WARNING: Failed to build overview interactiveData: ", conditionMessage(e)))
                NULL
            })

            tmp_rdata <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
            processingData <- list(
                settings = settings,
                dataset_filtered_processed = dataset_filtered,
                interactiveData = interactiveData
            )
            saveCachedList(tmp_rdata, processingData)
            saveObjectHash <- substr(basename(tmp_rdata), 1, nchar(basename(tmp_rdata)) - 6)
            try(pandora_register_temp_artifact(req$uid, tmp_rdata, "application/octet-stream", saveObjectHash), silent = TRUE)

            core_state <- list(
                dataset_filtered = dataset_filtered,
                fileHeader = fileHeader,
                interactiveData = interactiveData,
                saveObjectHash = saveObjectHash,
                settings = settings
            )
            try(atomicSaveRDS(core_state, ov_state_path), silent = TRUE)
            list(ok = TRUE, state = core_state, from_cache = FALSE)
        }

        run_ov_plot_cold <- function() {
            if (!isTRUE(force_refresh)) {
                cached_hit <- try_serve_cached_ov()
                if (!is.null(cached_hit)) {
                    return(cached_hit)
                }
            }

            state_res <- pandora_with_cache_lock(paste0("edit_ov_state_v4:", core_hash), build_or_load_ov_state())
            if (!isTRUE(state_res$ok)) {
                return(state_res$response)
            }
            st <- state_res$state
            dataset_filtered <- st$dataset_filtered
            fileHeader <- st$fileHeader
            eff_settings <- st$settings
            # Keep current rendering settings (fontSize/theme/colorPalette/aspect_ratio already match core_hash)
            response_data$panel <- panel
            response_data$interactiveData <- st$interactiveData
            response_data$saveObjectHash <- st$saveObjectHash
            register_ov_download(response_data$saveObjectHash)

            if (is_interactive) {
                message("==> Overview interactive panel complete (0 static plots rendered)")
                return(list(success = TRUE, message = response_data))
            }

            # Step 9 - Render table plot
            if (want_table) {
                existing_tbl <- if (!isTRUE(force_refresh)) pandora_existing_plot_asset_ref(plot_unique_hash[["table_plot"]], cache_dir = cache_dir, require_png = TRUE) else NULL
                if (!is.null(existing_tbl)) {
                    response_data$table_plot <- existing_tbl
                    response_data$table_plot_png <- existing_tbl
                } else {
                    message("==> Step 9: Rendering table plot")
                    step_time <- Sys.time()
                    rendered_plot_tableplot <- plot_tableplot(dataset_filtered, eff_settings, fileHeader)
                    if (isTRUE(rendered_plot_tableplot$status)) {
                        p_tbl <- pandora_alloc_atomic_svg(cache_dir, plot_unique_hash[["table_plot"]])
                        on.exit(unlink(c(p_tbl$tmp_svg, p_tbl$tmp_png), force = TRUE), add = TRUE)
                        save_tableplot_info <- save_tableplot(rendered_plot_tableplot$data, p_tbl$tmp_svg, eff_settings)
                        if (isTRUE(save_tableplot_info$status) && file.exists(p_tbl$tmp_svg)) {
                            comm_tbl <- pandora_commit_atomic_svg(p_tbl, convert_png = TRUE, return_b64 = FALSE)
                            if (!isFALSE(comm_tbl$asset_ref)) {
                                response_data$table_plot <- comm_tbl$asset_ref
                                response_data$table_plot_png <- comm_tbl$asset_ref
                            }
                        }
                    }
                    message("==> Completed Step 9: Table plot rendering took ", Sys.time() - step_time)
                }
            }

            # Step 10 - Render distribution plot
            if (want_dist) {
                existing_dist <- if (!isTRUE(force_refresh)) pandora_existing_plot_asset_ref(plot_unique_hash[["distribution_plot"]], cache_dir = cache_dir, require_png = TRUE) else NULL
                if (!is.null(existing_dist)) {
                    response_data$distribution_plot <- existing_dist
                    response_data$distribution_plot_png <- existing_dist
                } else {
                    message("==> Step 10: Rendering distribution plot")
                    step_time <- Sys.time()
                    rendered_plot_matrix <- plot_matrix_plot(dataset_filtered, eff_settings, fileHeader)
                    if (!is.null(rendered_plot_matrix)) {
                        p_dist <- pandora_alloc_atomic_svg(cache_dir, plot_unique_hash[["distribution_plot"]])
                        on.exit(unlink(c(p_dist$tmp_svg, p_dist$tmp_png), force = TRUE), add = TRUE)
                        message("==> Saving distribution plot to ", p_dist$tmp_svg)

                        pandora_open_svg(p_dist$tmp_svg, width = 12 * eff_settings$aspect_ratio, height = 12, pointsize = 12, family = "Arial", bg = "white")
                        svg_dev_dist <- grDevices::dev.cur()
                        tryCatch({
                            print(rendered_plot_matrix)
                        }, finally = {
                            if (svg_dev_dist > 1L && svg_dev_dist %in% grDevices::dev.list()) grDevices::dev.off(svg_dev_dist)
                        })

                        if (file.exists(p_dist$tmp_svg)) {
                            message("==> Committing atomic SVG and PNG")
                            comm_dist <- pandora_commit_atomic_svg(p_dist, convert_png = TRUE, return_b64 = FALSE)
                            if (!isFALSE(comm_dist$asset_ref)) {
                                response_data$distribution_plot <- comm_dist$asset_ref
                                response_data$distribution_plot_png <- comm_dist$asset_ref
                            }
                        }
                    }
                    message("==> Completed Step 10: Distribution plot rendering took ", Sys.time() - step_time)
                }
            }

            end_time <- Sys.time()
            total_time <- end_time - start_time
            message("==> Function completed in total time: ", total_time)

            return(list(success = TRUE, message = response_data))
        }

        return(pandora_with_cache_lock(paste0("edit_ov_plot_v4:", core_hash, ":", panel), run_ov_plot_cold()))
    }
)
