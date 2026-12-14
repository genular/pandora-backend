# Plumber API handler for POST /plots/exploration/learning-curve

pandora$handle$plots$exploration$learningCurve <- expression(
    function(req, res, ...) {
        `%||%` <- function(a, b) if (is.null(a)) b else a
        args <- as.list(match.call())

        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required."))
        }
        req_uid <- suppressWarnings(as.integer(req$uid)[1L])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        parse_bool_val <- function(x, default = FALSE) {
            if (is.null(x) || length(x) == 0L) return(default)
            if (is.logical(x)) return(isTRUE(x[1L]))
            s <- tolower(trimws(as.character(x[1L])))
            if (s %in% c("true", "1", "yes", "on")) return(TRUE)
            if (s %in% c("false", "0", "no", "off")) return(FALSE)
            default
        }

        parse_num_vec_val <- function(x) {
            if (is.null(x) || length(x) == 0L) return(numeric(0))
            if (is.character(x) && length(x) == 1L) {
                s <- trimws(x)
                if (grepl("^\\[", s)) {
                    parsed <- tryCatch(jsonlite::fromJSON(s, simplifyVector = TRUE), error = function(e) NULL)
                    if (!is.null(parsed)) x <- parsed
                } else if (grepl(",", s, fixed = TRUE)) {
                    x <- unlist(strsplit(s, ",", fixed = TRUE), use.names = FALSE)
                }
            }
            vals <- suppressWarnings(as.numeric(unlist(x, use.names = FALSE)))
            vals[is.finite(vals)]
        }

        parse_int_vec_val <- function(x) {
            vals <- suppressWarnings(as.integer(round(parse_num_vec_val(x))))
            vals[!is.na(vals)]
        }

        raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1L])) {
            req$postBody[1L]
        } else {
            NULL
        }
        payload <- if (!is.null(raw_body)) {
            tryCatch(jsonlite::fromJSON(raw_body, simplifyVector = TRUE), error = function(e) NULL)
        } else {
            args
        }
        if (is.null(payload) || !is.list(payload)) {
            res$status <- 400L
            return(list(success = FALSE, message = "Invalid JSON request body."))
        }

        resampleID <- suppressWarnings(as.integer(unlist(payload$resampleID))[1L])
        if (is.na(resampleID) || resampleID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive resampleID is required."))
        }

        # Fail-closed ownership verification BEFORE RFE child resolution or any DB/disk read
        if (!pandora_assert_owns_resamples(req, res, resampleID, allow_admin = FALSE)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
        }
        own_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT dq.uid AS uid, dr.data_source AS data_source, dr.problemType AS problemType,
                    dq.selectedOptions AS queueOptions
             FROM dataset_resamples dr
             INNER JOIN dataset_queue dq ON dq.id = dr.dqid
             WHERE dr.id = ?rid AND dq.uid = ?uid LIMIT 1;",
            rid = resampleID,
            uid = req_uid
        )
        own_df <- tryCatch(DBI::dbGetQuery(databasePool, own_sql), error = function(e) NULL)
        if (is.null(own_df) || !is.data.frame(own_df) || nrow(own_df) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Resample was not found."))
        }

        is_permuted_null <- identical(suppressWarnings(as.integer(own_df$data_source[1L])), 3L)
        eff_resampleID <- resampleID
        if (identical(suppressWarnings(as.integer(own_df$data_source[1L])), 2L)) {
            child_id <- tryCatch(db.apps.getChildForResample(resampleID), error = function(e) NULL)
            if (!is.null(child_id) && !is.na(as.integer(child_id)) && as.integer(child_id) > 0L) {
                eff_resampleID <- as.integer(child_id)
            }
        }

        resampleDetails <- tryCatch(db.apps.getFeatureSetData(eff_resampleID), error = function(e) NULL)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Unable to load resample metadata."))
        }
        rd <- resampleDetails[[1L]]
        pt_int <- suppressWarnings(as.integer(rd$problemType %||% own_df$problemType[1L])[1L])
        mode_str <- tolower(trimws(as.character(rd$outcomeMode %||% "")[1L]))
        if (!(mode_str %in% c("classification", "regression", "survival"))) {
            mode_str <- if (!is.na(pt_int) && pt_int == 2L) "regression" else if (!is.na(pt_int) && pt_int == 4L) "survival" else "classification"
        }

        modelsIDs <- unique(parse_int_vec_val(payload$modelsIDs %||% payload$selectedModels))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        extra_warnings <- character(0)
        if (is_permuted_null) {
            extra_warnings <- c(extra_warnings, "Notice: this resample is a permuted-label null control dataset (data_source = 3). Projected learning curves reflect chance baseline behavior.")
        }
        if (length(modelsIDs) > 3L) {
            extra_warnings <- c(extra_warnings, sprintf("Capped modelsIDs from %d to 3 models per request.", length(modelsIDs)))
            modelsIDs <- modelsIDs[seq_len(3L)]
        }
        if (length(modelsIDs) > 0L) {
            if (!pandora_assert_owns_models(req, res, modelsIDs, allow_admin = FALSE)) {
                return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
            }
        }

        default_remapped_out <- as.character(rd$outcome$remapped[1L] %||% "")[1L]
        default_original_out <- trimws(as.character(rd$outcome$original[1L] %||% default_remapped_out)[1L])
        outcome_col <- if (!is.null(payload$outcomeColumn) && length(payload$outcomeColumn) > 0L && !is.na(payload$outcomeColumn[1L]) && nzchar(trimws(as.character(payload$outcomeColumn[1L])))) {
            req_oc <- trimws(as.character(payload$outcomeColumn[1L]))
            if (nzchar(default_original_out) && identical(req_oc, default_original_out) && nzchar(default_remapped_out)) default_remapped_out else req_oc
        } else {
            default_remapped_out
        }
        outcome_display <- if (nzchar(default_original_out)) default_original_out else outcome_col
        time_col <- as.character(rd$survivalTime %||% rd$survivalTimeColumn %||% "")[1L]
        time_display <- time_col

        metric_req <- if (!is.null(payload$metric) && length(payload$metric) >= 1L && !is.na(payload$metric[1L])) {
            trimws(as.character(payload$metric[1L]))
        } else {
            ""
        }
        fractions <- sort(unique(parse_num_vec_val(payload$fractions)))
        fractions <- fractions[fractions > 0.1 & fractions <= 1.0]
        if (length(fractions) < 3L) {
            fractions <- c(0.25, 0.40, 0.55, 0.70, 0.85, 1.00)
        } else if (length(fractions) > 8L) {
            fractions <- fractions[as.integer(round(seq(1, length(fractions), length.out = 8L)))]
        }
        repeats <- suppressWarnings(as.integer(payload$repeats %||% 15L)[1L])
        if (is.na(repeats)) repeats <- 15L
        repeats <- max(5L, min(30L, repeats))

        eval_split <- suppressWarnings(as.numeric(payload$evalSplit %||% 0.25)[1L])
        if (!is.finite(eval_split)) eval_split <- 0.25
        if (eval_split > 1 && eval_split < 50) eval_split <- eval_split / 100.0
        eval_split <- max(0.15, min(0.45, eval_split))

        alpha <- suppressWarnings(as.numeric(payload$alpha %||% 0.05)[1L])
        if (!is.finite(alpha)) alpha <- 0.05
        alpha <- max(0.001, min(0.20, alpha))

        power_levels <- sort(unique(parse_num_vec_val(payload$powerLevels)))
        power_levels <- ifelse(power_levels > 1 & power_levels <= 99, power_levels / 100.0, power_levels)
        power_levels <- sort(unique(power_levels[power_levels >= 0.50 & power_levels <= 0.99]))
        if (length(power_levels) == 0L) power_levels <- c(0.80, 0.90)
        if (length(power_levels) > 4L) power_levels <- power_levels[seq_len(4L)]

        target_sizes <- sort(unique(parse_int_vec_val(payload$targetSizes)))
        target_sizes <- target_sizes[target_sizes >= 10L & target_sizes <= 5000L]
        if (length(target_sizes) == 0L) target_sizes <- c(50L, 100L, 150L, 200L, 300L, 500L)
        if (length(target_sizes) > 10L) target_sizes <- target_sizes[seq_len(10L)]

        scale_mode <- tolower(trimws(as.character(payload$scaleMode %||% "standard")[1L]))
        if (!(scale_mode %in% c("standard", "pareto"))) scale_mode <- "standard"
        seed <- suppressWarnings(as.integer(payload$seed %||% 42L)[1L])
        if (is.na(seed)) seed <- 42L
        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_dir <- get_plots_cache_dir(uid = req_uid)
        cache_key <- pandora_make_scoped_hash(
            list(
                rid = eff_resampleID,
                mode = mode_str,
                mids = sort(modelsIDs),
                outcome = outcome_col,
                metric = metric_req,
                fractions = round(fractions, 4L),
                repeats = repeats,
                evalSplit = round(eval_split, 4L),
                alpha = round(alpha, 5L),
                powerLevels = round(power_levels, 4L),
                targetSizes = target_sizes,
                scaleMode = scale_mode,
                seed = seed,
                v = 2L
            ),
            uid = req_uid,
            hex_len = 40L
        )
        rds_path <- file.path(cache_dir, paste0("learning_curve_resp_v2_", cache_key, ".rds"))

        try_read_cached <- function() {
            if (isTRUE(force_refresh) || !file.exists(rds_path)) {
                return(NULL)
            }
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            csv_p <- if (is.list(cached) && is.character(cached$saveCsvHash) && nzchar(cached$saveCsvHash)) {
                file.path(cache_dir, paste0(cached$saveCsvHash, ".csv"))
            } else {
                ""
            }
            svg_p <- if (is.list(cached) && is.character(cached$plotSvgHash) && nzchar(cached$plotSvgHash)) {
                file.path(cache_dir, paste0(cached$plotSvgHash, ".svg"))
            } else {
                ""
            }
            if (is.list(cached) &&
                nzchar(csv_p) && file.exists(csv_p) &&
                nzchar(svg_p) && file.exists(svg_p) &&
                isTRUE(pandora_verify_response_assets(cached, cache_dir = cache_dir))) {
                try(pandora_register_temp_artifact(req_uid, csv_p, "text/csv; charset=utf-8", cached$saveCsvHash), silent = TRUE)
                try(pandora_register_temp_artifact(req_uid, svg_p, "image/svg+xml", cached$plotSvgHash), silent = TRUE)
                return(list(success = TRUE, message = cached))
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        pandora_with_cache_lock(paste0("learning_curve:", rds_path), {
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }
        if (force_refresh && file.exists(rds_path)) {
            try(unlink(rds_path), silent = TRUE)
        }

        ## =====================================================================
        ## PRE-FORK SAFETY: Complete ALL DB queries and disk reads strictly
        ## BEFORE calling run_learning_curve_engine() (which invokes mclapply).
        ## =====================================================================
        main_df <- NULL
        if (!is.null(rd$remotePathMain) && length(rd$remotePathMain) > 0L && !is.na(rd$remotePathMain[1L]) && nzchar(trimws(as.character(rd$remotePathMain[1L])))) {
            p_main <- downloadDataset(rd$remotePathMain)
            if (!isFALSE(p_main) && file.exists(p_main)) {
                main_df <- loadDataFromFileSystem(p_main, retype = TRUE)
            }
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) == 0L) {
            parts <- list()
            if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1L]) && nzchar(trimws(as.character(rd$remotePathTrain[1L])))) {
                p_tr <- downloadDataset(rd$remotePathTrain)
                if (!isFALSE(p_tr) && file.exists(p_tr)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_tr, retype = TRUE)
            }
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1L]) && nzchar(trimws(as.character(rd$remotePathTest[1L])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && file.exists(p_te)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_te, retype = TRUE)
            }
            if (length(parts) > 0L) main_df <- do.call(rbind, parts)
        }
        if (!is.null(main_df) && is.data.frame(main_df) && !(outcome_col %in% names(main_df)) && nzchar(default_remapped_out) && (default_remapped_out %in% names(main_df))) {
            outcome_col <- default_remapped_out
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) < 8L || !(outcome_col %in% names(main_df))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Unable to load a valid resample dataset (minimum 8 rows required)."))
        }

        levels_y <- character(0)
        if (identical(mode_str, "classification")) {
            raw_out <- as.character(main_df[[outcome_col]])
            maps <- tryCatch(db.apps.getDatasetResamplesMappings(eff_resampleID), error = function(e) NULL)
            levels_y <- unique(raw_out[!is.na(raw_out) & nzchar(trimws(raw_out))])
            if (is.data.frame(maps) && nrow(maps) > 0L && "class_column" %in% names(maps)) {
                sub_m <- maps[as.character(maps$class_column) == outcome_col, , drop = FALSE]
                if (nrow(sub_m) > 0L) {
                    if ("class_possition" %in% names(sub_m)) {
                        sub_m <- sub_m[order(suppressWarnings(as.integer(sub_m$class_possition))), , drop = FALSE]
                    }
                    idx_m <- match(raw_out, as.character(sub_m$class_remapped))
                    mapped <- as.character(sub_m$class_original[idx_m])
                    has_m <- !is.na(mapped) & nzchar(mapped)
                    raw_out[has_m] <- mapped[has_m]
                    main_df[[outcome_col]] <- raw_out
                    levels_y <- unique(c(intersect(as.character(sub_m$class_original), raw_out), unique(raw_out[!is.na(raw_out) & nzchar(trimws(raw_out))])))
                }
            }
        }

        # Load selected model specifications BEFORE forking
        caret_specs <- list()
        libs_to_preload <- c("glmnet", "survival", "pROC")
        if (length(modelsIDs) > 0L) {
            m_details_df <- tryCatch(db.apps.getModelsDetailsData(modelsIDs), error = function(e) NULL)
            if (is.data.frame(m_details_df) && nrow(m_details_df) > 0L) {
                for (r_i in seq_len(nrow(m_details_df))) {
                    m_id <- as.integer(m_details_df$modelID[r_i])
                    m_method <- as.character(m_details_df$modelInternalID[r_i])
                    m_remote <- m_details_df$remotePathMain[r_i]
                    if (is.null(m_remote) || length(m_remote) == 0L || is.na(m_remote) || !nzchar(trimws(as.character(m_remote)))) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) artifact path missing and skipped.", m_method, m_id))
                        next
                    }
                    m_path <- downloadDataset(m_remote)
                    if (isFALSE(m_path) || !file.exists(m_path)) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) artifact missing and skipped.", m_method, m_id))
                        next
                    }
                    loaded_m <- loadRObject(m_path, FALSE)
                    fit_obj <- loaded_m$training$raw$data
                    if (is.null(fit_obj)) {
                        extra_warnings <- c(extra_warnings, sprintf("Model ID %d training fit missing and skipped.", m_id))
                        next
                    }
                    if (!is.null(loaded_m$info$dataset_queue_options$outcome)) {
                        om_info <- loaded_m$info$dataset_queue_options$outcome
                        if (is.data.frame(om_info) && nrow(om_info) > 0L && "original" %in% names(om_info)) {
                            orig_cand <- trimws(as.character(om_info$original[1L]))
                            if (nzchar(orig_cand)) outcome_display <- orig_cand
                        }
                    }
                    m_lbl <- paste0(m_method, " (#", m_id, ")")
                    is_surv_fit <- isTRUE(fit_obj$isSurvival) || !is.null(loaded_m$info$survivalMeta) || !is.null(loaded_m$predictions$survival)
                    is_reg_fit <- !is_surv_fit && (identical(tolower(as.character(fit_obj$modelType %||% "")), "regression") || any(c("RMSE", "Rsquared") %in% names(fit_obj$results %||% list())))

                    if (identical(mode_str, "survival")) {
                        if (!is_surv_fit) {
                            extra_warnings <- c(extra_warnings, sprintf("Model ID %d is not a survival model and was skipped.", m_id))
                            next
                        }
                        if ((!nzchar(time_col) || !(time_col %in% names(main_df))) && !is.null(loaded_m$info$survivalMeta$timeCol)) {
                            time_col <- as.character(loaded_m$info$survivalMeta$timeCol)[1L]
                        }
                        if (!is.null(loaded_m$info$survivalMeta$timeOriginal)) {
                            td_cand <- trimws(as.character(loaded_m$info$survivalMeta$timeOriginal)[1L])
                            if (nzchar(td_cand)) time_display <- td_cand
                        }
                        caret_specs[[length(caret_specs) + 1L]] <- list(
                            modelID = m_id,
                            method = m_method,
                            engine = as.character(fit_obj$engine %||% m_method)[1L],
                            alpha = fit_obj$alpha,
                            label = m_lbl,
                            bestTune = fit_obj$bestTune,
                            library = c("survival", "glmnet")
                        )
                    } else if (identical(mode_str, "regression")) {
                        if (is_surv_fit || !is_reg_fit) {
                            extra_warnings <- c(extra_warnings, sprintf("Model ID %d is not a regression model and was skipped.", m_id))
                            next
                        }
                        mi <- tryCatch(caret::getModelInfo(m_method, regex = FALSE)[[1L]], error = function(e) NULL)
                        libs <- if (!is.null(mi$library)) as.character(mi$library) else if (!is.null(fit_obj$modelInfo$library)) as.character(fit_obj$modelInfo$library) else character(0)
                        libs_to_preload <- unique(c(libs_to_preload, libs))
                        caret_specs[[length(caret_specs) + 1L]] <- list(
                            modelID = m_id,
                            method = m_method,
                            label = m_lbl,
                            bestTune = fit_obj$bestTune,
                            hasProb = FALSE,
                            library = libs
                        )
                    } else {
                        if (is_surv_fit || is_reg_fit) {
                            extra_warnings <- c(extra_warnings, sprintf("Model ID %d is not a classification model and was skipped.", m_id))
                            next
                        }
                        mi <- tryCatch(caret::getModelInfo(m_method, regex = FALSE)[[1L]], error = function(e) NULL)
                        libs <- if (!is.null(mi$library)) as.character(mi$library) else if (!is.null(fit_obj$modelInfo$library)) as.character(fit_obj$modelInfo$library) else character(0)
                        libs_to_preload <- unique(c(libs_to_preload, libs))
                        has_prob <- isTRUE(fit_obj$control$classProbs) || (!is.null(mi) && is.function(mi$prob))
                        caret_specs[[length(caret_specs) + 1L]] <- list(
                            modelID = m_id,
                            method = m_method,
                            label = m_lbl,
                            bestTune = fit_obj$bestTune,
                            hasProb = has_prob,
                            library = libs
                        )
                    }
                }
            }
        }
        for (lb in unique(libs_to_preload)) {
            if (!is.na(lb) && nzchar(lb)) suppressPackageStartupMessages(try(requireNamespace(lb, quietly = TRUE), silent = TRUE))
        }

        if (identical(mode_str, "survival") && (!nzchar(time_col) || !(time_col %in% names(main_df)))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Survival time column could not be resolved in the selected resample dataset."))
        }

        # Extract optional batch adjustment configuration from queueOptions (strictly train-slice refit)
        q_opts <- tryCatch(jsonlite::fromJSON(as.character(own_df$queueOptions[1L]), simplifyVector = TRUE), error = function(e) list())
        batch_col <- ""
        batch_covs <- character(0)
        batch_method <- "eb_combat"
        if (is.list(q_opts)) {
            bc_raw <- q_opts$batchColumn %||% (if (is.list(q_opts$batchAdjustment)) q_opts$batchAdjustment$batchColumn else NULL)
            if (is.list(bc_raw) && !is.null(bc_raw$remapped)) {
                batch_col <- trimws(as.character(bc_raw$remapped)[1L])
            } else if (is.character(bc_raw) && length(bc_raw) >= 1L) {
                batch_col <- trimws(as.character(bc_raw)[1L])
            }
            if (is.list(q_opts$batchAdjustment)) {
                if (!is.null(q_opts$batchAdjustment$method)) batch_method <- as.character(q_opts$batchAdjustment$method)[1L]
                if (!is.null(q_opts$batchAdjustment$covariateColumns)) {
                    cc_raw <- q_opts$batchAdjustment$covariateColumns
                    batch_covs <- if (is.data.frame(cc_raw) && "remapped" %in% names(cc_raw)) as.character(cc_raw$remapped) else as.character(unlist(cc_raw))
                }
            }
        }
        meta_cols <- unique(c(batch_col, batch_covs))
        meta_cols <- intersect(meta_cols[nzchar(meta_cols)], names(main_df))
        batch_config <- if (length(meta_cols) > 0L) {
            list(
                enabled = TRUE,
                batch_col = if (nzchar(batch_col) && batch_col %in% names(main_df)) batch_col else NULL,
                cov_cols = intersect(batch_covs, names(main_df)),
                method = batch_method
            )
        } else {
            NULL
        }
        batch_meta <- if (!is.null(batch_config)) main_df[, meta_cols, drop = FALSE] else NULL

        feat_df <- rd$features
        excl_cols <- unique(c(outcome_col, time_col, rd$survivalTime, rd$groupColumn, meta_cols))
        excl_cols <- excl_cols[!is.na(excl_cols) & nzchar(excl_cols)]
        feature_cols <- if (is.data.frame(feat_df) && "remapped" %in% names(feat_df)) {
            as.character(feat_df$remapped)
        } else {
            setdiff(names(main_df), excl_cols)
        }
        feature_cols <- setdiff(intersect(feature_cols, names(main_df)), excl_cols)

        if (identical(mode_str, "survival") && nzchar(time_col) && identical(time_display, time_col) &&
            is.data.frame(rd$classes) && all(c("remapped", "original") %in% names(rd$classes))) {
            tc_idx <- which(as.character(rd$classes$remapped) == time_col)
            if (length(tc_idx) >= 1L) {
                td_c <- trimws(as.character(rd$classes$original[tc_idx[1L]]))
                if (nzchar(td_c)) time_display <- td_c
            }
        }

        group_vec <- if (!is.null(rd$groupColumn) && length(rd$groupColumn) > 0L && !is.na(rd$groupColumn[1L]) &&
                         nzchar(trimws(as.character(rd$groupColumn[1L]))) && (rd$groupColumn %in% names(main_df))) {
            as.character(main_df[[rd$groupColumn]])
        } else {
            NULL
        }

        out <- tryCatch(
            run_learning_curve_engine(
                data_df = main_df,
                outcome_col = outcome_col,
                levels_y = levels_y,
                feature_cols = feature_cols,
                group_vec = group_vec,
                caret_specs = caret_specs,
                outcome_mode = mode_str,
                outcome_display = outcome_display,
                time_col = time_col,
                time_display = time_display,
                metric = if (nzchar(metric_req)) metric_req else NULL,
                fractions = fractions,
                repeats = repeats,
                eval_split = eval_split,
                alpha = alpha,
                power_levels = power_levels,
                target_sizes = target_sizes,
                scale_mode = scale_mode,
                seed = seed,
                batch_meta = batch_meta,
                batch_config = batch_config,
                resample_id = eff_resampleID,
                cache_key = cache_key,
                cache_dir = cache_dir,
                write_artifacts = TRUE,
                wall_budget_sec = 60,
                fit_timeout_sec = 10
            ),
            error = function(e) e
        )
        if (inherits(out, "error")) {
            res$status <- 422L
            return(list(success = FALSE, message = lc_strip_paths(conditionMessage(out))))
        }

        out$isPermutedNull <- isTRUE(is_permuted_null)
        if (length(extra_warnings) > 0L) {
            out$warnings <- I(unique(c(extra_warnings, as.character(out$warnings))))
        }

        if (is.character(out$saveCsvHash) && length(out$saveCsvHash) == 1L && nzchar(out$saveCsvHash)) {
            csv_p <- file.path(cache_dir, paste0(out$saveCsvHash, ".csv"))
            if (file.exists(csv_p)) {
                try(pandora_register_temp_artifact(req_uid, csv_p, "text/csv; charset=utf-8", out$saveCsvHash), silent = TRUE)
            }
        }
        if (is.character(out$plotSvgHash) && length(out$plotSvgHash) == 1L && nzchar(out$plotSvgHash)) {
            svg_p <- file.path(cache_dir, paste0(out$plotSvgHash, ".svg"))
            if (file.exists(svg_p)) {
                try(pandora_register_temp_artifact(req_uid, svg_p, "image/svg+xml", out$plotSvgHash), silent = TRUE)
            }
        }
        try(perm_atomic_save_rds(out, rds_path), silent = TRUE)

        if (exists("pandora_log_user", mode = "function")) {
            try({
                pandora_log_user(
                    uid = req$uid,
                    channel = "plots",
                    level = "SUCCESS",
                    scope = pandora_resolve_resample_scope(eff_resampleID),
                    event = "plots.learning_curve.done",
                    message = sprintf(
                        "Completed %s learning-curve forecast (%s) - %d repeat(s), pilot N = %d %s",
                        mode_str,
                        as.character(out$metric),
                        as.integer(repeats),
                        as.integer(out$pilotUnits),
                        as.character(out$unitLabel)
                    ),
                    duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
                )
                req$.pandora_logged_custom <- TRUE
            }, silent = TRUE)
        }

        list(success = TRUE, message = out)
        })
    }
)
