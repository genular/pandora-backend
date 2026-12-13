#' @get /analysis/other/sam/renderOptions
pandora$handle$analysis$other$sam$renderOptions <- expression(
    function(req = NULL, res = NULL, ...){
        data <- list()

        data$deltaInput <- list(value = 0.01, min = 0.01, max = 10, step = 0.01)

        data$responseType_array <- list(
            list(title = "Two class unpaired", value = "Two class unpaired"),
            list(title = "Multiclass", value = "Multiclass"),
            list(title = "Quantitative", value = "Quantitative"),
            list(title = "Survival", value = "Survival"),
            list(title = "One class", value = "One class"),
            list(title = "Pattern discovery", value = "Pattern discovery")
        )

        data$testStatistic <- list(
            list(title = "T-statistic", value = "standard"),
            list(title = "Wilcoxon", value = "wilcoxon")
        )

        data$centerArrays <- list(
             list(title = "Yes", value = "Yes"),
             list(title = "No", value = "No")
        )

        data$analysisType <- list(
            list(title = "Standard (genes)", value = "Standard")
        )
        data$timeSummaryType <- list(
             list(title = "Slope", value = "slope"),
             list(title = "Signed Area", value = "signed.area")
        )

        data$numberOfNeighbors <- list(value = 10, min = 1, max = 50, step = 1)
        data$nperms <- list(value = 100, min = 25, max = 5000, step = 5)
        data$random_seed <- sample(1000:10000, 1)

        return(list(
            status = "success",
            message = data
        ))
    }
)

#' @get /analysis/other/sam/renderPlot
pandora$handle$analysis$other$sam$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        resampleID <- 0
        if ("resampleID" %in% names(args)) {
            resampleID <- as.numeric(args$resampleID)
        }

        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(status = "error", message = "Forbidden: you do not have access to this resample."))
        }

        settings <- list()
        if ("settings" %in% names(args)) {
            raw_settings <- trimws(URLdecode(as.character(args$settings)[1L]))
            if (nzchar(raw_settings)) {
                parsed_settings <- if (startsWith(raw_settings, "{") || startsWith(raw_settings, "[")) {
                    jsonlite::fromJSON(raw_settings)
                } else {
                    jsonlite::fromJSON(RCurl::base64Decode(raw_settings))
                }
                if (is.list(parsed_settings)) {
                    settings <- parsed_settings
                }
            }
        }

        ## Get JOB and its Info from database (resolve RFE shadow parent to child resample if needed)
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(status = "error", message = "Resample not found."))
        }
        if (!is.null(resampleDetails[[1]]$resampleChildID)) {
            childDetails <- db.apps.getFeatureSetData(resampleDetails[[1]]$resampleChildID)
            if (!is.null(childDetails) && length(childDetails) > 0L) {
                resampleDetails <- childDetails
            }
        }

        rd <- resampleDetails[[1]]

        force_refresh <- FALSE
        if ("force_refresh" %in% names(args)) {
            fr_raw <- tolower(trimws(as.character(args$force_refresh)[1L]))
            force_refresh <- fr_raw %in% c("1", "true", "yes")
        } else if (!is.null(settings$force_refresh)) {
            fr_raw <- tolower(trimws(as.character(settings$force_refresh)[1L]))
            force_refresh <- isTRUE(settings$force_refresh) || (fr_raw %in% c("1", "true", "yes"))
        }

        ## Resolve local dataset file(s) prior to parsing so UID-scoped disk cache hits skip CSV loading
        main_path <- NULL
        if (!is.null(rd$remotePathMain) && length(rd$remotePathMain) > 0L && !is.na(rd$remotePathMain[1L]) && nzchar(trimws(as.character(rd$remotePathMain[1L])))) {
            p_cand <- downloadDataset(rd$remotePathMain)
            if (!isFALSE(p_cand) && !is.na(p_cand) && file.exists(p_cand)) {
                main_path <- p_cand
            }
        }
        split_paths <- character(0)
        if (is.null(main_path)) {
            if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1L]) && nzchar(trimws(as.character(rd$remotePathTrain[1L])))) {
                p_tr <- downloadDataset(rd$remotePathTrain)
                if (!isFALSE(p_tr) && !is.na(p_tr) && file.exists(p_tr)) {
                    split_paths <- c(split_paths, p_tr)
                }
            }
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1L]) && nzchar(trimws(as.character(rd$remotePathTest[1L])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && !is.na(p_te) && file.exists(p_te)) {
                    split_paths <- c(split_paths, p_te)
                }
            }
        }
        source_paths <- if (!is.null(main_path)) main_path else split_paths

        uid_int <- suppressWarnings(as.integer(if (!is.null(req) && !is.null(req$uid)) req$uid else NA_integer_)[1L])
        can_cache <- !is.na(uid_int) && uid_int > 0L && length(source_paths) > 0L && all(file.exists(source_paths))
        sam_cache_path <- NULL
        sam_lock_key <- NULL
        if (can_cache) {
            cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
                resolve_plots_cache_dir()
            } else if (exists("TEMP_DIR")) {
                file.path(TEMP_DIR, "plots_cache")
            } else {
                tempdir(check = TRUE)
            }
            if (!dir.exists(cache_dir)) {
                dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
            }
            finfo <- file.info(source_paths)
            src_sig <- paste(
                normalizePath(source_paths, winslash = "/", mustWork = FALSE),
                as.numeric(finfo$mtime),
                as.numeric(finfo$size),
                sep = ":",
                collapse = "|"
            )
            settings_for_key <- settings
            settings_for_key$force_refresh <- NULL
            settings_json <- tryCatch(
                as.character(jsonlite::toJSON(settings_for_key, auto_unbox = TRUE, null = "null", na = "null", digits = NA)),
                error = function(e) paste(deparse(settings_for_key), collapse = "")
            )
            resolved_rid <- if (!is.null(rd$resampleID) && length(rd$resampleID) > 0L) as.character(rd$resampleID[1L]) else as.character(resampleID)
            cache_key_raw <- paste("sam_resp_v1", uid_int, resampleID, resolved_rid, src_sig, settings_json, sep = "||")
            cache_digest <- substr(digest::digest(cache_key_raw, algo = "sha256", serialize = FALSE), 1L, 32L)
            sam_lock_key <- paste0("sam_resp_v1_u", uid_int, "_", cache_digest)
            sam_cache_path <- file.path(cache_dir, paste0(sam_lock_key, ".rds"))

            if (!isTRUE(force_refresh) && file.exists(sam_cache_path)) {
                cached_resp <- tryCatch(readRDS(sam_cache_path), error = function(e) NULL)
                if (is.list(cached_resp) && identical(cached_resp$status, "success")) {
                    return(cached_resp)
                }
            }
        }

        run_sam_cold <- function() {
            if (isTRUE(can_cache) && !is.null(sam_cache_path)) {
                if (isTRUE(force_refresh)) {
                    if (file.exists(sam_cache_path)) invisible(unlink(sam_cache_path))
                } else if (file.exists(sam_cache_path)) {
                    cached_resp <- tryCatch(readRDS(sam_cache_path), error = function(e) NULL)
                    if (is.list(cached_resp) && identical(cached_resp$status, "success")) {
                        return(cached_resp)
                    }
                }
            }

        ## Load dataset (fallback to train + test split if main is unavailable or empty)
        dataset <- NULL
        if (!is.null(main_path) && file.exists(main_path)) {
            dataset <- loadDataFromFileSystem(main_path, retype = FALSE)
        }
        if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) == 0L) {
            parts <- list()
            fb_paths <- split_paths
            if (length(fb_paths) == 0L && !is.null(main_path)) {
                if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1L]) && nzchar(trimws(as.character(rd$remotePathTrain[1L])))) {
                    p_tr <- downloadDataset(rd$remotePathTrain)
                    if (!isFALSE(p_tr) && !is.na(p_tr) && file.exists(p_tr)) fb_paths <- c(fb_paths, p_tr)
                }
                if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1L]) && nzchar(trimws(as.character(rd$remotePathTest[1L])))) {
                    p_te <- downloadDataset(rd$remotePathTest)
                    if (!isFALSE(p_te) && !is.na(p_te) && file.exists(p_te)) fb_paths <- c(fb_paths, p_te)
                }
            }
            for (fp in fb_paths) {
                if (file.exists(fp)) {
                    parts[[length(parts) + 1L]] <- loadDataFromFileSystem(fp, retype = FALSE)
                }
            }
            if (length(parts) > 0L) {
                dataset <- do.call(rbind, parts)
            }
        }
        if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) == 0L) {
            return(list(status = "error", message = "Cannot locate and load dataset file."))
        }

        outcome_col <- as.character(rd$outcome$remapped[1L])
        if (!(outcome_col %in% names(dataset))) {
            return(list(status = "error", message = "Outcome column not found in dataset."))
        }
        feat_remapped <- as.character(rd$features$remapped)
        feat_original <- as.character(rd$features$original)

        outcome_mode <- tolower(trimws(as.character(if (!is.null(rd$outcomeMode)) rd$outcomeMode else "classification")[1L]))
        if (!(outcome_mode %in% c("classification", "regression", "survival"))) {
            outcome_mode <- "classification"
        }
        surv_col <- if (!is.null(rd$survivalTime) && length(rd$survivalTime) > 0L && !is.na(rd$survivalTime[1L])) {
            trimws(as.character(rd$survivalTime[1L]))
        } else {
            ""
        }
        has_surv_col <- nzchar(surv_col) && (surv_col %in% names(dataset))
        grp_col <- if (!is.null(rd$groupColumn) && length(rd$groupColumn) > 0L && !is.na(rd$groupColumn[1L])) {
            trimws(as.character(rd$groupColumn[1L]))
        } else {
            ""
        }

        raw_y <- dataset[[outcome_col]]
        n <- nrow(dataset)
        rownames(dataset) <- paste0(seq_len(n), "_", as.character(raw_y))

        ## Drop all columns that are not in analyzed feature set of the resample (exclude outcome/survival/group columns)
        excluded_meta_cols <- unique(c(outcome_col, surv_col, grp_col))
        excluded_meta_cols <- excluded_meta_cols[nzchar(excluded_meta_cols)]
        keep_feats <- setdiff(intersect(feat_remapped, names(dataset)), excluded_meta_cols)
        if (length(keep_feats) < 1L) {
            return(list(status = "error", message = "No analyzed features found in dataset."))
        }
        data <- dataset[, keep_feats, drop = FALSE]

        ## Coerce features to numeric and drop all-NA / constant (zero-variance) columns so samr::samr never divides 0/0
        for (cn in names(data)) {
            if (!is.numeric(data[[cn]])) {
                data[[cn]] <- suppressWarnings(as.numeric(as.character(data[[cn]])))
            }
        }
        data_mat <- as.matrix(data)
        if (!is.double(data_mat)) storage.mode(data_mat) <- "double"
        col_vars <- matrixStats::colVars(data_mat, na.rm = TRUE)
        valid_num_cols <- is.finite(col_vars) & (col_vars > 0)
        if (!any(valid_num_cols)) {
            return(list(status = "error", message = "No valid non-constant numeric features available for SAM."))
        }
        data_mat <- data_mat[, valid_num_cols, drop = FALSE]

        ## Rename columns back to original names (preserve uniqueness if any duplicate display labels exist)
        mapped_names <- plyr::mapvalues(names(data)[valid_num_cols], from = feat_remapped, to = feat_original, warn_missing = FALSE)
        if (anyDuplicated(mapped_names)) {
            mapped_names <- make.unique(as.character(mapped_names))
        }
        colnames(data_mat) <- mapped_names

        x_mat <- t(data_mat)
        storage.mode(x_mat) <- "double"

        resp_type <- if (!is.null(settings$responseType_array) && nzchar(as.character(settings$responseType_array)[1L])) {
            as.character(settings$responseType_array)[1L]
        } else {
            "Two class unpaired"
        }
        supported_resp_types <- c("Two class unpaired", "Multiclass", "Quantitative", "Survival", "One class", "Pattern discovery")
        if (!(resp_type %in% supported_resp_types)) {
            return(list(status = "error", message = paste0("Unsupported SAM response type '", resp_type, "' for single-outcome dataset.")))
        }

        explicit_resp <- isTRUE(settings$explicitResponseType)
        non_na_raw_y <- raw_y[!is.na(raw_y) & trimws(as.character(raw_y)) != ""]
        n_distinct_classes <- length(unique(as.character(non_na_raw_y)))
        numeric_non_na_y <- suppressWarnings(as.numeric(as.character(non_na_raw_y)))
        is_all_numeric_y <- length(non_na_raw_y) > 0L && all(is.finite(numeric_non_na_y))

        ## Auto-harmonize default response type with survival / regression / multiclass outcome metadata
        if ((identical(outcome_mode, "survival") || has_surv_col) && has_surv_col && resp_type == "Two class unpaired" && !explicit_resp && identical(outcome_mode, "survival")) {
            resp_type <- "Survival"
            settings$responseType_array <- "Survival"
        } else if (identical(outcome_mode, "regression") && resp_type == "Two class unpaired" && (n_distinct_classes > 8L || (!explicit_resp && is_all_numeric_y))) {
            resp_type <- "Quantitative"
            settings$responseType_array <- "Quantitative"
        } else if (resp_type == "Two class unpaired" && n_distinct_classes > 8L && is_all_numeric_y && !explicit_resp) {
            resp_type <- "Quantitative"
            settings$responseType_array <- "Quantitative"
        } else if (resp_type == "Two class unpaired" && n_distinct_classes >= 3L) {
            resp_type <- "Multiclass"
            settings$responseType_array <- "Multiclass"
        } else if (resp_type == "Multiclass" && n_distinct_classes == 2L) {
            resp_type <- "Two class unpaired"
            settings$responseType_array <- "Two class unpaired"
        }

        ## Resolve optional human-readable class mapping from dataset_resamples_mappings
        maps_df <- tryCatch(db.apps.getDatasetResamplesMappings(rd$resampleID), error = function(e) NULL)
        outcome_map_sub <- if (is.data.frame(maps_df) && nrow(maps_df) > 0L && "class_column" %in% names(maps_df)) {
            maps_df[as.character(maps_df$class_column) == outcome_col, , drop = FALSE]
        } else {
            NULL
        }
        translate_class_labels <- function(lbls) {
            if (is.null(outcome_map_sub) || nrow(outcome_map_sub) == 0L || length(lbls) == 0L) {
                return(lbls)
            }
            idx_m <- match(lbls, as.character(outcome_map_sub$class_remapped))
            out_lbls <- lbls
            valid_m <- !is.na(idx_m) & nzchar(as.character(outcome_map_sub$class_original[idx_m]))
            out_lbls[valid_m] <- as.character(outcome_map_sub$class_original[idx_m[valid_m]])
            out_lbls
        }

        ## Encode y (and censoring.status for Survival) according to samr::samr() specification
        raw_y_clean <- ifelse(is.na(raw_y) | trimws(as.character(raw_y)) == "", NA_character_, trimws(as.character(raw_y)))
        class_levels <- stringr::str_sort(unique(raw_y_clean[!is.na(raw_y_clean)]), numeric = TRUE)
        sam_censoring <- NULL

        if (resp_type == "Survival") {
            if (!has_surv_col) {
                return(list(status = "error", message = "Survival SAM requires a survival time column in the selected resample."))
            }
            raw_time <- suppressWarnings(as.numeric(as.character(dataset[[surv_col]])))
            ev_labels <- translate_class_labels(raw_y_clean)
            ev_num <- suppressWarnings(as.numeric(ev_labels))
            cens_vec <- rep(NA_integer_, length(raw_y_clean))
            if (any(is.finite(ev_num))) {
                fin_vals <- unique(ev_num[is.finite(ev_num)])
                if (all(fin_vals %in% c(0, 1))) {
                    cens_vec[is.finite(ev_num)] <- as.integer(ev_num[is.finite(ev_num)])
                } else if (all(fin_vals %in% c(1, 2)) && !(0 %in% fin_vals)) {
                    cens_vec[is.finite(ev_num)] <- as.integer(ev_num[is.finite(ev_num)] - 1L)
                }
            }
            unresolved <- is.na(cens_vec) & !is.na(ev_labels)
            if (any(unresolved)) {
                low_ev <- tolower(trimws(ev_labels[unresolved]))
                is_event_tok <- low_ev %in% c("1", "event", "dead", "deceased", "yes", "true", "failed", "progressed", "relapse", "death")
                is_cens_tok <- low_ev %in% c("0", "censored", "alive", "living", "no", "false", "event-free", "censor")
                tmp_c <- rep(NA_integer_, length(low_ev))
                tmp_c[is_event_tok] <- 1L
                tmp_c[is_cens_tok] <- 0L
                cens_vec[unresolved] <- tmp_c
            }
            keep_samples <- is.finite(raw_time) & (raw_time >= 0) & !is.na(cens_vec) & (cens_vec %in% c(0L, 1L))
            if (sum(keep_samples) < 4L || sum(cens_vec[keep_samples] == 1L) < 1L) {
                return(list(status = "error", message = "Survival SAM requires nonnegative survival times and binary censoring status (0 = censored, 1 = event) with at least 1 observed event."))
            }
            x_mat <- x_mat[, keep_samples, drop = FALSE]
            sam_y <- as.numeric(raw_time[keep_samples])
            sam_censoring <- as.integer(cens_vec[keep_samples])
            class_levels <- c("Censored (0)", "Event (1)")
        } else if (resp_type == "Quantitative") {
            sam_y <- suppressWarnings(as.numeric(raw_y_clean))
            if (any(is.na(sam_y))) {
                keep_samples <- !is.na(sam_y)
                x_mat <- x_mat[, keep_samples, drop = FALSE]
                sam_y <- sam_y[keep_samples]
            }
            if (length(sam_y) < 3L || length(unique(sam_y)) < 2L) {
                return(list(status = "error", message = "Quantitative SAM requires a numeric outcome column with at least 2 distinct numeric values."))
            }
        } else if (resp_type %in% c("Two class unpaired", "Multiclass")) {
            keep_samples <- !is.na(raw_y_clean)
            x_mat <- x_mat[, keep_samples, drop = FALSE]
            y_sub <- raw_y_clean[keep_samples]
            tab_cls <- table(y_sub)
            valid_cls <- names(tab_cls)[tab_cls >= 2L]
            if (length(valid_cls) < 2L) {
                return(list(status = "error", message = "Outcome column must have at least 2 distinct classes with >= 2 samples per class for SAM."))
            }
            if (length(valid_cls) < length(tab_cls)) {
                keep_cls <- y_sub %in% valid_cls
                x_mat <- x_mat[, keep_cls, drop = FALSE]
                y_sub <- y_sub[keep_cls]
            }
            class_levels <- stringr::str_sort(unique(y_sub), numeric = TRUE)
            if (length(class_levels) == 2L && resp_type == "Multiclass") {
                resp_type <- "Two class unpaired"
                settings$responseType_array <- "Two class unpaired"
            } else if (length(class_levels) >= 3L && resp_type == "Two class unpaired") {
                resp_type <- "Multiclass"
                settings$responseType_array <- "Multiclass"
            }
            sam_y <- as.integer(factor(y_sub, levels = class_levels))
        } else if (resp_type == "One class") {
            sam_y <- rep(1L, ncol(x_mat))
        } else if (resp_type == "Pattern discovery") {
            sam_y <- NULL
        } else {
            sam_y <- raw_y_clean
        }

        ## Re-verify non-zero variance after sample filtering and guard <3-row NA imputation
        row_vars <- matrixStats::rowVars(x_mat, na.rm = TRUE)
        keep_rows <- is.finite(row_vars) & (row_vars > 0)
        if (!all(keep_rows)) {
            x_mat <- x_mat[keep_rows, , drop = FALSE]
        }
        if (nrow(x_mat) < 1L || ncol(x_mat) < 2L) {
            return(list(status = "error", message = "Insufficient non-constant numeric features or samples for SAM permutation testing."))
        }
        if (anyNA(x_mat) && nrow(x_mat) < 3L) {
            for (ri in seq_len(nrow(x_mat))) {
                na_idx <- is.na(x_mat[ri, ])
                if (any(na_idx)) {
                    med_r <- stats::median(x_mat[ri, !na_idx], na.rm = TRUE)
                    x_mat[ri, na_idx] <- if (is.finite(med_r)) med_r else 0
                }
            }
        }

        center_arrays <- identical(settings$centerArrays, "Yes") || isTRUE(settings$centerArrays)
        nperms_val <- suppressWarnings(as.integer(if (is.list(settings$nperms)) settings$nperms$value else settings$nperms)[1L])
        if (is.na(nperms_val) || nperms_val < 1L) nperms_val <- 100L
        nperms_val <- min(2000L, nperms_val)
        knn_val <- suppressWarnings(as.integer(if (is.list(settings$numberOfNeighbors)) settings$numberOfNeighbors$value else settings$numberOfNeighbors)[1L])
        if (is.na(knn_val) || knn_val < 1L) knn_val <- 10L
        knn_val <- min(100L, knn_val)
        delta_val <- suppressWarnings(as.numeric(if (is.list(settings$deltaInput)) settings$deltaInput$value else settings$deltaInput)[1L])
        if (!is.finite(delta_val) || delta_val <= 0) delta_val <- 0.01
        seed_val <- suppressWarnings(as.integer(settings$random_seed)[1L])
        if (is.na(seed_val) || seed_val < 1L) seed_val <- 6187L

        ## Use logged2 = TRUE automatically when negative/centered feature values exist so fold-change never divides across negative numbers
        use_logged2 <- isTRUE(center_arrays) || any(x_mat < 0, na.rm = TRUE)
        disp_classes <- if (resp_type %in% c("Two class unpaired", "Multiclass")) translate_class_labels(class_levels) else class_levels

        sam_data <- list(
            x = x_mat,
            y = sam_y,
            geneid = row.names(x_mat),
            genenames = row.names(x_mat),
            logged2 = use_logged2,
            censoring.status = sam_censoring,
            eigengene.number = if (resp_type == "Pattern discovery") 1L else NULL,
            imputedX = NULL,
            originalX = NULL
        )

        test_stat_arg <- if (!is.null(settings$testStatistic) && nzchar(as.character(settings$testStatistic)[1L])) {
            as.character(settings$testStatistic)[1L]
        } else {
            "standard"
        }
        time_sum_arg <- if (!is.null(settings$timeSummaryType) && nzchar(as.character(settings$timeSummaryType)[1L])) {
            as.character(settings$timeSummaryType)[1L]
        } else {
            "slope"
        }

        ## Run SAM permutation engine and delta threshold table safely
        sam_fit_err <- NULL
        SAM <- NULL
        pv <- NULL
        delta.table <- NULL
        tryCatch({
            invisible(utils::capture.output({
                SAM <- samr::samr(
                    sam_data,
                    resp.type = resp_type,
                    s0.perc = NULL,
                    nperms = as.integer(nperms_val),
                    center.arrays = center_arrays,
                    testStatistic = test_stat_arg,
                    time.summary.type = time_sum_arg,
                    regression.method = "standard",
                    random.seed = seed_val,
                    knn.neighbors = min(as.integer(knn_val), max(1L, nrow(x_mat) - 1L))
                )
                pv <- samr::samr.pvalues.from.perms(SAM$tt, SAM$ttstar)
                delta.table <- samr::samr.compute.delta.table(SAM, min.foldchange = 0)
            }))
        }, error = function(e) {
            sam_fit_err <<- conditionMessage(e)
        })

        if (!is.null(sam_fit_err) || is.null(SAM) || is.null(delta.table)) {
            return(list(
                status = "error",
                message = paste0("SAM permutation analysis failed: ", if (!is.null(sam_fit_err)) sam_fit_err else "unable to compute permutation thresholds.")
            ))
        }

        ## Exact isotonic SAM q-value(%) computation across all features (matches samr:::qvalue.func & samr.compute.siggenes.table)
        compute_all_feature_qvalues <- function(sam_obj, s_data, dt_mat) {
            p_len <- length(sam_obj$tt)
            q_out <- rep(NA_real_, p_len)

            extract_from_tbl <- function(tbl_mat) {
                if (is.null(tbl_mat) || length(tbl_mat) == 0L) return(NULL)
                if (!is.matrix(tbl_mat) && !is.data.frame(tbl_mat)) {
                    tbl_mat <- matrix(tbl_mat, nrow = 1L, dimnames = list(NULL, names(tbl_mat)))
                }
                if (nrow(tbl_mat) == 0L || !all(c("Row", "q-value(%)") %in% colnames(tbl_mat))) return(NULL)
                r_idx <- suppressWarnings(as.integer(tbl_mat[, "Row"])) - 1L
                q_vals <- suppressWarnings(as.numeric(tbl_mat[, "q-value(%)"]))
                ok <- !is.na(r_idx) & r_idx >= 1L & r_idx <= p_len & is.finite(q_vals)
                if (any(ok)) {
                    q_out[r_idx[ok]] <<- q_vals[ok]
                }
            }

            tryCatch({
                st_all <- samr::samr.compute.siggenes.table(sam_obj, 1e-5, s_data, dt_mat, all.genes = TRUE)
                extract_from_tbl(st_all$genes.up)
                extract_from_tbl(st_all$genes.lo)
            }, error = function(e) NULL)

            ## Exact fallback matching samr:::qvalue.func for any unresolved features (e.g. single-row Multiclass dimnames edge case)
            if (any(!is.finite(q_out))) {
                tt_v <- as.numeric(sam_obj$tt)
                pup <- which(is.finite(tt_v) & tt_v >= 0)
                plo <- which(is.finite(tt_v) & tt_v < 0)
                cutlo_v <- as.numeric(dt_mat[, 7])
                cutup_v <- as.numeric(dt_mat[, 8])
                fdr_v <- as.numeric(dt_mat[, 5])

                if (length(pup) > 0L) {
                    qv_up <- vapply(pup, function(idx_i) {
                        diffs <- abs(cutup_v - tt_v[idx_i])
                        diffs[!is.finite(diffs)] <- 1e10
                        min_d <- min(diffs)
                        pos <- which(diffs == min_d)
                        val <- fdr_v[pos[length(pos)]]
                        if (is.finite(val)) val else 1.0
                    }, numeric(1))
                    o_up <- order(tt_v[pup])
                    qv_s <- qv_up[o_up]
                    if (length(qv_s) > 1L) {
                        for (k in 2:length(qv_s)) {
                            if (qv_s[k] > qv_s[k - 1L]) qv_s[k] <- qv_s[k - 1L]
                        }
                    }
                    qv_up_final <- numeric(length(pup))
                    qv_up_final[o_up] <- 100.0 * qv_s
                    need_up <- !is.finite(q_out[pup])
                    q_out[pup[need_up]] <- qv_up_final[need_up]
                }

                if (length(plo) > 0L) {
                    qv_lo <- vapply(plo, function(idx_i) {
                        diffs <- abs(cutlo_v - tt_v[idx_i])
                        diffs[!is.finite(diffs)] <- 1e10
                        min_d <- min(diffs)
                        pos <- which(diffs == min_d)
                        val <- fdr_v[pos[length(pos)]]
                        if (is.finite(val)) val else 1.0
                    }, numeric(1))
                    o_lo <- order(tt_v[plo])
                    qv_s <- qv_lo[o_lo]
                    if (length(qv_s) > 1L) {
                        for (k in 2:length(qv_s)) {
                            if (qv_s[k] < qv_s[k - 1L]) qv_s[k] <- qv_s[k - 1L]
                        }
                    }
                    qv_lo_final <- numeric(length(plo))
                    qv_lo_final[o_lo] <- 100.0 * qv_s
                    need_lo <- !is.finite(q_out[plo])
                    q_out[plo[need_lo]] <- qv_lo_final[need_lo]
                }
            }
            q_out
        }

        q_all_vec <- compute_all_feature_qvalues(SAM, sam_data, delta.table)

        ## Build all_features ordered ascending by SAM$tt so SAM$tt[ord_d] pairs 1-to-1 with SAM$evo
        tt_vec <- as.numeric(SAM$tt)
        p_total <- length(tt_vec)
        evo_vec <- if (!is.null(SAM$evo) && length(SAM$evo) == p_total) {
            as.numeric(SAM$evo)
        } else if (!is.null(SAM$evo) && length(SAM$evo) > 0L) {
            sort(as.numeric(SAM$evo))[seq_len(min(p_total, length(SAM$evo)))]
        } else {
            rep(NA_real_, p_total)
        }
        if (length(evo_vec) < p_total) {
            evo_vec <- c(evo_vec, rep(NA_real_, p_total - length(evo_vec)))
        }

        ord_d <- order(tt_vec, na.last = TRUE)
        gene_names_ord <- as.character(row.names(x_mat))[ord_d]
        tt_ord <- tt_vec[ord_d]
        d_obs_col <- ifelse(is.finite(tt_ord), round(tt_ord, 5), NA_real_)
        d_exp_col <- ifelse(is.finite(evo_vec), round(evo_vec, 5), NA_real_)
        diff_d_col <- ifelse(is.finite(d_obs_col) & is.finite(d_exp_col), round(d_obs_col - d_exp_col, 5), NA_real_)

        has_fc <- !is.null(SAM$foldchange) && length(SAM$foldchange) == nrow(x_mat)
        fc_ord <- if (has_fc) as.numeric(SAM$foldchange)[ord_d] else rep(NA_real_, p_total)
        fc_col <- ifelse(is.finite(fc_ord), round(fc_ord, 5), NA_real_)
        log2_fc_col <- ifelse(is.finite(fc_ord) & fc_ord > 0, round(log2(fc_ord), 5), NA_real_)

        pv_vec <- if (length(pv) == p_total) as.numeric(pv)[ord_d] else rep(NA_real_, p_total)
        perm_p_col <- ifelse(is.finite(pv_vec), round(pmin(1, pmax(0, pv_vec)), 6), NA_real_)
        neg_log10_p_col <- ifelse(is.finite(pv_vec), round(-log10(pmax(pv_vec, 1e-6)), 4), NA_real_)

        sd_ord <- if (!is.null(SAM$sd) && length(SAM$sd) == p_total) as.numeric(SAM$sd)[ord_d] else rep(NA_real_, p_total)
        s_std_col <- ifelse(is.finite(sd_ord), round(sd_ord, 5), NA_real_)

        q_ord <- q_all_vec[ord_d]
        q_pct_col <- ifelse(is.finite(q_ord), round(pmin(100.0, pmax(0, q_ord)), 4), NA_real_)

        all_features_df <- data.frame(
            gene_name = gene_names_ord,
            d_obs = d_obs_col,
            d_exp = d_exp_col,
            diff_d = diff_d_col,
            fold_change = fc_col,
            log2_fc = log2_fc_col,
            perm_p = perm_p_col,
            neg_log10_p = neg_log10_p_col,
            s_std = s_std_col,
            q_value_pct = q_pct_col,
            stringsAsFactors = FALSE
        )

        ## Build clean delta_table data.frame (cols 1..8 of samr.compute.delta.table)
        dt_mat <- as.matrix(delta.table)
        raw_del <- as.numeric(dt_mat[, 1])
        raw_med_fp <- as.numeric(dt_mat[, 2])
        raw_p90_fp <- as.numeric(dt_mat[, 3])
        raw_ncalled <- as.numeric(dt_mat[, 4])
        raw_fdr50 <- as.numeric(dt_mat[, 5])
        raw_fdr90 <- as.numeric(dt_mat[, 6])
        raw_cutlo <- as.numeric(dt_mat[, 7])
        raw_cutup <- as.numeric(dt_mat[, 8])

        ## Note: samr returns median FDR & 90th perc FDR as 0..1 proportions (multiply by 100 for %)
        ## Sentinels +/-1e10 in cutlo/cuthi when no features are called in that tail are converted to NA_real_ -> null
        delta_table_df <- data.frame(
            delta = ifelse(is.finite(raw_del), round(raw_del, 6), NA_real_),
            med_false_pos = ifelse(is.finite(raw_med_fp), round(raw_med_fp, 4), 0),
            p90_false_pos = ifelse(is.finite(raw_p90_fp), round(raw_p90_fp, 4), 0),
            n_called = ifelse(is.finite(raw_ncalled), as.integer(round(raw_ncalled)), 0L),
            fdr_median_pct = ifelse(is.finite(raw_fdr50), round(pmin(100.0, pmax(0, raw_fdr50 * 100.0)), 4), NA_real_),
            fdr_90_pct = ifelse(is.finite(raw_fdr90), round(pmin(100.0, pmax(0, raw_fdr90 * 100.0)), 4), NA_real_),
            cutlow = ifelse(is.finite(raw_cutlo) & abs(raw_cutlo) < 1e9, round(raw_cutlo, 5), NA_real_),
            cutup = ifelse(is.finite(raw_cutup) & abs(raw_cutup) < 1e9, round(raw_cutup, 5), NA_real_),
            stringsAsFactors = FALSE
        )

        ## Backward-compatible sig_table at requested delta_val (guarded against single-row Multiclass bug in CRAN samr)
        siggenes.table <- tryCatch(
            samr::samr.compute.siggenes.table(SAM, as.numeric(delta_val), sam_data, delta.table),
            error = function(e) NULL
        )

        to_gene_df <- function(g_obj, status_lbl) {
            if (is.null(g_obj) || length(g_obj) == 0L) return(NULL)
            if (!is.matrix(g_obj) && !is.data.frame(g_obj)) {
                g_obj <- matrix(g_obj, nrow = 1L, dimnames = list(NULL, names(g_obj)))
            }
            df <- as.data.frame(g_obj, stringsAsFactors = FALSE)
            if (nrow(df) == 0L) return(NULL)
            df$status <- status_lbl
            return(df)
        }

        if (!is.null(siggenes.table)) {
            data_up <- if (!is.null(siggenes.table$ngenes.up) && siggenes.table$ngenes.up > 0L) {
                to_gene_df(siggenes.table$genes.up, "UP")
            } else {
                NULL
            }
            data_down <- if (!is.null(siggenes.table$ngenes.lo) && siggenes.table$ngenes.lo > 0L) {
                to_gene_df(siggenes.table$genes.lo, "DOWN")
            } else {
                NULL
            }

            rename_from <- c("Row", "Gene ID", "Gene Name", "Score(d)", "Numerator(r)", "Denominator(s+s0)", "Fold Change", "q-value(%)", "status")
            rename_to <- c("row", "gene_id", "gene_name", "score", "numerator", "denominator", "fold_change", "q_value", "status")

            if (is.null(data_up) && is.null(data_down)) {
                output <- data.frame(
                    row = numeric(0),
                    gene_id = character(0),
                    gene_name = character(0),
                    score = numeric(0),
                    numerator = numeric(0),
                    denominator = numeric(0),
                    fold_change = numeric(0),
                    q_value = numeric(0),
                    status = character(0),
                    stringsAsFactors = FALSE
                )
            } else {
                output <- dplyr::bind_rows(data_up, data_down)
                names(output) <- plyr::mapvalues(names(output), from = rename_from, to = rename_to, warn_missing = FALSE)
                numeric_cols <- intersect(c("row", "score", "numerator", "denominator", "fold_change", "q_value"), names(output))
                for (col_nm in numeric_cols) {
                    output[[col_nm]] <- suppressWarnings(as.numeric(output[[col_nm]]))
                }
            }
            n_up <- if (!is.null(data_up) && is.data.frame(data_up)) nrow(data_up) else 0L
            n_down <- if (!is.null(data_down) && is.data.frame(data_down)) nrow(data_down) else 0L
        } else {
            ## Safe slab fallback when CRAN samr.compute.siggenes.table errors on 1-hit Multiclass
            up_hits <- which(is.finite(d_obs_col) & is.finite(d_exp_col) & (d_obs_col - d_exp_col > delta_val) & (d_exp_col > 0))
            lo_hits <- which(is.finite(d_obs_col) & is.finite(d_exp_col) & (d_exp_col - d_obs_col > delta_val) & (d_exp_col < 0))
            up_seq <- if (length(up_hits) > 0L) rev(seq.int(up_hits[1L], p_total)) else integer(0)
            lo_seq <- if (length(lo_hits) > 0L) seq.int(1L, lo_hits[length(lo_hits)]) else integer(0)
            comb_seq <- c(up_seq, lo_seq)
            if (length(comb_seq) == 0L) {
                output <- data.frame(
                    row = numeric(0), gene_id = character(0), gene_name = character(0),
                    score = numeric(0), numerator = numeric(0), denominator = numeric(0),
                    fold_change = numeric(0), q_value = numeric(0), status = character(0),
                    stringsAsFactors = FALSE
                )
            } else {
                orig_idx <- ord_d[comb_seq]
                num_vec <- if (!is.null(SAM$numer) && length(SAM$numer) == p_total) as.numeric(SAM$numer)[orig_idx] else rep(NA_real_, length(orig_idx))
                output <- data.frame(
                    row = as.numeric(orig_idx + 1L),
                    gene_id = all_features_df$gene_name[comb_seq],
                    gene_name = all_features_df$gene_name[comb_seq],
                    score = all_features_df$d_obs[comb_seq],
                    numerator = round(num_vec, 5),
                    denominator = all_features_df$s_std[comb_seq],
                    fold_change = all_features_df$fold_change[comb_seq],
                    q_value = all_features_df$q_value_pct[comb_seq],
                    status = c(rep("UP", length(up_seq)), rep("DOWN", length(lo_seq))),
                    stringsAsFactors = FALSE
                )
            }
            n_up <- length(up_seq)
            n_down <- length(lo_seq)
        }

        contrast_info <- list(
            response_type = resp_type,
            outcome_mode = outcome_mode,
            has_survival_time = has_surv_col,
            logged2_used = use_logged2,
            classes = disp_classes,
            n_samples = as.integer(ncol(x_mat)),
            n_features = as.integer(nrow(x_mat)),
            n_perms = as.integer(if (!is.null(SAM$nperms.act) && length(SAM$nperms.act) > 0L) SAM$nperms.act[1L] else nperms_val),
            s0 = if (!is.null(SAM$s0) && is.finite(as.numeric(SAM$s0)[1L])) round(as.numeric(SAM$s0)[1L], 5) else NA_real_,
            pi0 = if (!is.null(SAM$pi0) && is.finite(as.numeric(SAM$pi0)[1L])) round(as.numeric(SAM$pi0)[1L], 4) else NA_real_,
            direction_note = if (resp_type == "Two class unpaired" && length(disp_classes) >= 2L) {
                paste0("UP = higher in '", disp_classes[2], "' vs '", disp_classes[1], "'  |  DOWN = lower in '", disp_classes[2], "' vs '", disp_classes[1], "'")
            } else if (resp_type == "Multiclass") {
                paste0("Multiclass SAM contrast across ", length(disp_classes), " groups (", paste(disp_classes, collapse = ", "), ")")
            } else if (resp_type == "Quantitative") {
                "UP = positive association with outcome  |  DOWN = negative association with outcome"
            } else if (resp_type == "Survival") {
                "UP = higher hazard (shorter survival)  |  DOWN = lower hazard (longer survival)"
            } else if (resp_type == "One class") {
                "UP = mean expression significantly > 0  |  DOWN = mean expression significantly < 0"
            } else if (resp_type == "Pattern discovery") {
                "UP = positive loading on top eigengene  |  DOWN = negative loading on top eigengene"
            } else {
                paste0("SAM response mode: ", resp_type)
            }
        )

        pandora_log_user(
            uid = req$uid,
            channel = "analysis",
            level = "SUCCESS",
            scope = pandora_resolve_resample_scope(resampleID, uid = req$uid),
            event = "analysis.sam.done",
            message = sprintf(
                "Completed SAM differential analysis (%s) - %d features profiled (%d up-regulated, %d down-regulated at delta=%.3f)",
                resp_type,
                nrow(all_features_df),
                n_up,
                n_down,
                delta_val
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE

        final_resp <- list(
            status = "success",
            message = list(
                pv = pv,
                sig_table = output,
                all_features = all_features_df,
                delta_table = delta_table_df,
                request = settings,
                contrast_info = contrast_info
            )
        )
        if (isTRUE(can_cache) && !is.null(sam_cache_path)) {
            tryCatch({
                if (exists("atomicSaveRDS", mode = "function") && "compress" %in% names(formals(atomicSaveRDS))) {
                    atomicSaveRDS(final_resp, sam_cache_path, compress = FALSE)
                } else {
                    tmp_f <- paste0(sam_cache_path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
                    on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
                    saveRDS(final_resp, tmp_f, compress = FALSE)
                    tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
                    if (!file.rename(tmp_f, sam_cache_path)) {
                        file.copy(tmp_f, sam_cache_path, overwrite = TRUE)
                        unlink(tmp_f)
                    }
                    tryCatch(suppressWarnings(Sys.chmod(sam_cache_path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
                }
            }, error = function(e) NULL)
        }
        return(final_resp)
        }

        if (isTRUE(can_cache) && !is.null(sam_lock_key) && exists("pandora_with_cache_lock", mode = "function")) {
            return(pandora_with_cache_lock(lock_key = sam_lock_key, expr = run_sam_cold(), timeout_ms = 180000L))
        }
        return(run_sam_cold())
    }
)
