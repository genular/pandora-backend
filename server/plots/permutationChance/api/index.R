# Plumber API handler for POST /plots/exploration/permutation-chance

pandora$handle$plots$exploration$permutationChance <- expression(
    function(req, res, ...) {
        `%||%` <- function(a, b) if (is.null(a)) b else a
        args <- as.list(match.call())

        parse_bool_val <- function(x, default = FALSE) {
            if (is.null(x) || length(x) == 0L) return(default)
            if (is.logical(x)) return(isTRUE(x[1]))
            s <- tolower(trimws(as.character(x[1])))
            if (s %in% c("true", "1", "yes", "on")) return(TRUE)
            if (s %in% c("false", "0", "no", "off")) return(FALSE)
            default
        }

        parse_int_vec_val <- function(x) {
            if (is.null(x) || length(x) == 0L) return(integer(0))
            if (is.character(x) && length(x) == 1L && grepl("^\\[", trimws(x))) {
                parsed <- tryCatch(jsonlite::fromJSON(x), error = function(e) NULL)
                if (!is.null(parsed)) x <- parsed
            }
            vals <- suppressWarnings(as.integer(unlist(x)))
            vals[!is.na(vals)]
        }

        raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1])) {
            req$postBody[1]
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

        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA)[1])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        resampleID <- suppressWarnings(as.integer(unlist(payload$resampleID))[1])
        if (is.na(resampleID) || resampleID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive resampleID is required."))
        }

        # Fail-closed ownership check BEFORE RFE child resolution
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
        }
        own_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT dq.uid AS uid, dr.data_source AS data_source, dr.problemType AS problemType, dr.samples_testing AS samples_testing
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

        eff_resampleID <- resampleID
        if (identical(as.integer(own_df$data_source[1]), 2L)) {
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
        rd <- resampleDetails[[1]]
        pt_int <- suppressWarnings(as.integer(rd$problemType %||% own_df$problemType[1])[1])
        mode_str <- tolower(trimws(as.character(rd$outcomeMode %||% "")[1]))
        if (!(mode_str %in% c("classification", "regression", "survival"))) {
            mode_str <- if (!is.na(pt_int) && pt_int == 2L) {
                "regression"
            } else if (!is.na(pt_int) && pt_int == 4L) {
                "survival"
            } else {
                "classification"
            }
        }

        modelsIDs <- unique(parse_int_vec_val(payload$modelsIDs %||% payload$selectedModels))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        extra_warnings <- character(0)
        if (length(modelsIDs) > 3L) {
            extra_warnings <- c(extra_warnings, sprintf("Capped selectedModels/modelsIDs from %d to 3 models per request.", length(modelsIDs)))
            modelsIDs <- modelsIDs[seq_len(3L)]
        }

        if (length(modelsIDs) > 0L) {
            if (!pandora_assert_owns_models(req, res, modelsIDs)) {
                return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
            }
        }

        default_remapped_out <- as.character(rd$outcome$remapped[1] %||% "")[1]
        default_original_out <- trimws(as.character(rd$outcome$original[1] %||% default_remapped_out)[1])
        outcome_col <- if (!is.null(payload$outcomeColumn) && length(payload$outcomeColumn) > 0L && !is.na(payload$outcomeColumn[1]) && nzchar(trimws(as.character(payload$outcomeColumn[1])))) {
            req_oc <- trimws(as.character(payload$outcomeColumn[1]))
            if (nzchar(default_original_out) && identical(req_oc, default_original_out) && nzchar(default_remapped_out)) {
                default_remapped_out
            } else {
                req_oc
            }
        } else {
            default_remapped_out
        }
        outcome_display <- if (nzchar(default_original_out)) default_original_out else outcome_col

        time_col <- as.character(rd$survivalTime %||% rd$survivalTimeColumn %||% "")[1]
        time_display <- time_col

        iter <- suppressWarnings(as.integer(payload$iter %||% 10L)[1])
        iter <- if (!is.na(iter) && iter == 5L) 5L else 10L
        iter2 <- suppressWarnings(as.integer(payload$iter2 %||% 100L)[1])
        if (is.na(iter2)) iter2 <- 100L
        iter2 <- max(20L, min(200L, iter2))
        perm_mode <- tolower(trimws(as.character(payload$permMode %||% "permute")[1]))
        if (!(perm_mode %in% c("permute", "uniform_rand"))) perm_mode <- "permute"
        scale_mode <- tolower(trimws(as.character(payload$scaleMode %||% "standard")[1]))
        if (!(scale_mode %in% c("standard", "pareto"))) scale_mode <- "standard"
        include_plsda <- parse_bool_val(payload$includePlsda, default = identical(mode_str, "classification"))
        if (identical(mode_str, "survival")) {
            include_plsda <- FALSE
        }
        ncomp <- suppressWarnings(as.integer(payload$ncomp %||% 3L)[1])
        if (is.na(ncomp)) ncomp <- 3L
        ncomp <- max(1L, min(5L, ncomp))
        seed <- suppressWarnings(as.integer(payload$seed %||% 34L)[1])
        if (is.na(seed)) seed <- 34L
        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_key <- pandora_make_scoped_hash(
            list(
                rid = eff_resampleID,
                mode = mode_str,
                mids = sort(modelsIDs),
                outcome = outcome_col,
                iter = iter,
                iter2 = iter2,
                permMode = perm_mode,
                scaleMode = scale_mode,
                includePlsda = include_plsda,
                ncomp = ncomp,
                seed = seed,
                v = 4L
            ),
            uid = req_uid,
            hex_len = 40L
        )
        cache_dir <- get_plots_cache_dir(uid = req_uid)
        rds_path <- file.path(cache_dir, paste0("perm_chance_resp_v4_", cache_key, ".rds"))

        try_read_cached <- function() {
            if (isTRUE(force_refresh) || !file.exists(rds_path)) {
                return(NULL)
            }
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            raw_csv_c <- if (is.list(cached) && is.character(cached$rawFoldsCsvHash) && nzchar(cached$rawFoldsCsvHash)) {
                file.path(cache_dir, paste0(cached$rawFoldsCsvHash, ".csv"))
            } else {
                ""
            }
            vip_ok <- TRUE
            if (is.list(cached) && is.character(cached$vipCumCsvHash) && nzchar(cached$vipCumCsvHash)) {
                vip_csv_c <- file.path(cache_dir, paste0(cached$vipCumCsvHash, ".csv"))
                vip_ok <- file.exists(vip_csv_c)
            } else {
                vip_csv_c <- ""
            }
            dist_ref <- if (is.list(cached) && is.list(cached$plots)) cached$plots$distributions else NULL
            has_dist_plot <- is.list(dist_ref) && (
                (is.character(dist_ref$svgHash) && length(dist_ref$svgHash) == 1L && nzchar(dist_ref$svgHash)) ||
                (is.character(dist_ref$pngHash) && length(dist_ref$pngHash) == 1L && nzchar(dist_ref$pngHash))
            )
            if (is.list(cached) &&
                nzchar(raw_csv_c) && file.exists(raw_csv_c) &&
                vip_ok &&
                isTRUE(has_dist_plot) &&
                isTRUE(pandora_verify_response_assets(cached, cache_dir = cache_dir))) {
                cached$rawFoldsCsvPath <- NULL
                cached$vipCumCsvPath <- NULL
                try(pandora_register_temp_artifact(req_uid, raw_csv_c, "text/csv; charset=utf-8", cached$rawFoldsCsvHash), silent = TRUE)
                if (nzchar(vip_csv_c) && file.exists(vip_csv_c)) {
                    try(pandora_register_temp_artifact(req_uid, vip_csv_c, "text/csv; charset=utf-8", cached$vipCumCsvHash), silent = TRUE)
                }
                return(list(success = TRUE, message = cached))
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        pandora_with_cache_lock(paste0("perm_chance:", rds_path), {
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }
        if (force_refresh && file.exists(rds_path)) {
            try(unlink(rds_path), silent = TRUE)
        }

        # Load dataset strictly BEFORE mclapply
        main_df <- NULL
        if (!is.null(rd$remotePathMain) && length(rd$remotePathMain) > 0L && !is.na(rd$remotePathMain[1]) && nzchar(trimws(as.character(rd$remotePathMain[1])))) {
            p_main <- downloadDataset(rd$remotePathMain)
            if (!isFALSE(p_main) && file.exists(p_main)) {
                main_df <- loadDataFromFileSystem(p_main, retype = TRUE)
            }
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) == 0L) {
            parts <- list()
            if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1]) && nzchar(trimws(as.character(rd$remotePathTrain[1])))) {
                p_tr <- downloadDataset(rd$remotePathTrain)
                if (!isFALSE(p_tr) && file.exists(p_tr)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_tr, retype = TRUE)
            }
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1]) && nzchar(trimws(as.character(rd$remotePathTest[1])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && file.exists(p_te)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_te, retype = TRUE)
            }
            if (length(parts) > 0L) main_df <- do.call(rbind, parts)
        }
        if (!is.null(main_df) && is.data.frame(main_df) && !(outcome_col %in% names(main_df)) && nzchar(default_remapped_out) && (default_remapped_out %in% names(main_df))) {
            outcome_col <- default_remapped_out
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) < 4L || !(outcome_col %in% names(main_df))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Unable to load valid resample dataset for permutation validation."))
        }

        # Map outcome labels via dataset_resamples_mappings ONLY for classification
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

        # Load selected models metadata BEFORE mclapply
        caret_specs <- list()
        if (length(modelsIDs) > 0L) {
            m_details_df <- tryCatch(db.apps.getModelsDetailsData(modelsIDs), error = function(e) NULL)
            if (is.data.frame(m_details_df) && nrow(m_details_df) > 0L) {
                for (r_i in seq_len(nrow(m_details_df))) {
                    m_id <- as.integer(m_details_df$modelID[r_i])
                    m_method <- as.character(m_details_df$modelInternalID[r_i])
                    m_remote <- m_details_df$remotePathMain[r_i]
                    if (is.null(m_remote) || length(m_remote) == 0L || is.na(m_remote) || !nzchar(trimws(as.character(m_remote)))) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) file path missing and skipped.", m_method, m_id))
                        next
                    }
                    m_path <- downloadDataset(m_remote)
                    if (isFALSE(m_path) || !file.exists(m_path)) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) file missing and skipped.", m_method, m_id))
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
                        mi <- tryCatch(caret::getModelInfo(m_method, regex = FALSE)[[1]], error = function(e) NULL)
                        libs <- if (!is.null(mi$library)) as.character(mi$library) else if (!is.null(fit_obj$modelInfo$library)) as.character(fit_obj$modelInfo$library) else character(0)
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
                            extra_warnings <- c(extra_warnings, sprintf("Model ID %d is not a classification caret model and was skipped.", m_id))
                            next
                        }
                        mi <- tryCatch(caret::getModelInfo(m_method, regex = FALSE)[[1]], error = function(e) NULL)
                        libs <- if (!is.null(mi$library)) as.character(mi$library) else if (!is.null(fit_obj$modelInfo$library)) as.character(fit_obj$modelInfo$library) else character(0)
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

        if (identical(mode_str, "survival") && (!nzchar(time_col) || !(time_col %in% names(main_df)))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Survival time column could not be resolved in the selected resample dataset."))
        }

        feat_df <- rd$features
        feature_cols <- if (is.data.frame(feat_df) && "remapped" %in% names(feat_df)) {
            as.character(feat_df$remapped)
        } else {
            setdiff(names(main_df), c(outcome_col, time_col, rd$survivalTime, rd$groupColumn))
        }
        feature_cols <- setdiff(intersect(feature_cols, names(main_df)), c(outcome_col, time_col, rd$survivalTime, rd$groupColumn))
        feature_orig_map <- if (is.data.frame(feat_df) && all(c("remapped", "original") %in% names(feat_df))) {
            stats::setNames(as.character(feat_df$original), as.character(feat_df$remapped))
        } else {
            NULL
        }

        if (identical(mode_str, "survival") && nzchar(time_col) && identical(time_display, time_col) && is.data.frame(rd$classes) && all(c("remapped", "original") %in% names(rd$classes))) {
            tc_idx <- which(as.character(rd$classes$remapped) == time_col)
            if (length(tc_idx) >= 1L) {
                td_c <- trimws(as.character(rd$classes$original[tc_idx[1L]]))
                if (nzchar(td_c)) time_display <- td_c
            }
        }

        group_vec <- if (!is.null(rd$groupColumn) && length(rd$groupColumn) > 0L && !is.na(rd$groupColumn[1]) && nzchar(trimws(as.character(rd$groupColumn[1]))) && (rd$groupColumn %in% names(main_df))) {
            as.character(main_df[[rd$groupColumn]])
        } else {
            NULL
        }

        n_test_val <- suppressWarnings(as.integer(own_df$samples_testing[1]))
        if (is.na(n_test_val) || n_test_val <= 0L) {
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1]) && nzchar(trimws(as.character(rd$remotePathTest[1])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && file.exists(p_te)) {
                    n_test_val <- nrow(loadDataFromFileSystem(p_te, retype = FALSE))
                }
            }
        }

        out <- tryCatch(
            run_permutation_chance_engine(
                data_df = main_df,
                outcome_col = outcome_col,
                levels_y = levels_y,
                feature_cols = feature_cols,
                feature_orig_map = feature_orig_map,
                group_vec = group_vec,
                n_test = n_test_val,
                caret_specs = caret_specs,
                iter = iter,
                iter2 = iter2,
                perm_mode = perm_mode,
                scale_mode = scale_mode,
                include_plsda = include_plsda,
                ncomp = ncomp,
                seed = seed,
                resample_id = eff_resampleID,
                cache_key = cache_key,
                write_artifacts = TRUE,
                outcome_mode = mode_str,
                outcome_display = outcome_display,
                time_col = time_col,
                time_display = time_display
            ),
            error = function(e) e
        )
        if (inherits(out, "error")) {
            res$status <- 422L
            return(list(success = FALSE, message = conditionMessage(out)))
        }
        if (length(extra_warnings) > 0L) {
            out$warnings <- I(unique(c(as.character(out$warnings), extra_warnings)))
        }
        out$rawFoldsCsvPath <- NULL
        out$vipCumCsvPath <- NULL
        if (is.character(out$rawFoldsCsvHash) && nzchar(out$rawFoldsCsvHash)) {
            raw_p <- file.path(cache_dir, paste0(out$rawFoldsCsvHash, ".csv"))
            if (file.exists(raw_p)) {
                try(pandora_register_temp_artifact(req_uid, raw_p, "text/csv; charset=utf-8", out$rawFoldsCsvHash), silent = TRUE)
            }
        }
        if (is.character(out$vipCumCsvHash) && nzchar(out$vipCumCsvHash)) {
            vip_p <- file.path(cache_dir, paste0(out$vipCumCsvHash, ".csv"))
            if (file.exists(vip_p)) {
                try(pandora_register_temp_artifact(req_uid, vip_p, "text/csv; charset=utf-8", out$vipCumCsvHash), silent = TRUE)
            }
        }
        try(perm_atomic_save_rds(out, rds_path), silent = TRUE)
        p_perm_txt <- tryCatch({
            if (is.data.frame(out$summaryStats) && nrow(out$summaryStats) > 0L && !is.null(out$summaryStats$pPermPaired)) {
                sprintf(" (top model p_perm = %.4g)", as.numeric(out$summaryStats$pPermPaired[1L]))
            } else {
                ""
            }
        }, error = function(e) "")
        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = "SUCCESS",
            scope = pandora_resolve_resample_scope(eff_resampleID),
            event = "plots.permutation.done",
            message = sprintf(
                "Completed %s permutation & chance validation - %d repeat(s) x %d-fold CV%s",
                mode_str,
                as.integer(iter2),
                as.integer(iter),
                p_perm_txt
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE
        list(success = TRUE, message = out)
        })
    }
)
