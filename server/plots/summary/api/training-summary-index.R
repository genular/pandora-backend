#* Plot out training summary across 1+ models (classification, regression, survival)
#' @GET /plots/summary/render-plot
pandora$handle$plots$summary$renderPlot <- expression(
    function(req, res, ...) {
        `%||%` <- function(a, b) if (is.null(a)) b else a
        args <- as.list(match.call())

        data <- list(
            boxplot = NULL,
            boxplot_png = NULL,
            info = list(summary = NULL, differences = NULL),
            structured = NULL
        )

        resampleID <- 0
        if ("resampleID" %in% names(args)) {
            resampleID <- suppressWarnings(as.numeric(args$resampleID))[1L]
            if (is.na(resampleID)) resampleID <- 0
        }
        modelsIDs <- NULL
        if ("modelsIDs" %in% names(args)) {
            modelsIDs <- tryCatch(jsonlite::fromJSON(args$modelsIDs), error = function(e) args$modelsIDs)
        }

        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required"))
        }
        if ("resampleID" %in% names(args) && !is.na(resampleID) && resampleID != 0) {
            if (!pandora_assert_owns_resamples(req, res, resampleID)) {
                return(list(success = FALSE, message = "Forbidden"))
            }
        }
        if (!pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden"))
        }

        force_refresh <- isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1L])), "true")

        clean_model_ids <- sort(unique(suppressWarnings(as.integer(unlist(modelsIDs)))))
        clean_model_ids <- clean_model_ids[!is.na(clean_model_ids) & clean_model_ids > 0L]
        if (length(clean_model_ids) == 0L) {
            return(list(success = FALSE, message = data))
        }

        norm_model_ids <- paste(clean_model_ids, collapse = ",")
        hash_seed <- paste0("training_summary_", as.integer(resampleID), "_", norm_model_ids, "_v5")
        plotUniqueHash <- if (exists("pandora_make_scoped_hash", mode = "function")) {
            pandora_make_scoped_hash(hash_seed, uid = req$uid, hex_len = 32L)
        } else {
            digest::digest(hash_seed, algo = "md5", serialize = FALSE)
        }

        cache_dir <- if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir(uid = req$uid)
        } else if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }

        resp_cache_path <- file.path(cache_dir, paste0("training_summary_resp_v5_", plotUniqueHash, ".rds"))
        try_serve_cached_ts <- function() {
            if (!file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                if (exists("pandora_verify_response_assets", mode = "function") &&
                    !isTRUE(pandora_verify_response_assets(resp_check$message, cache_dir = cache_dir))) {
                    return(NULL)
                }
                return(resp_check)
            }
            NULL
        }
        if (!isTRUE(force_refresh)) {
            resp_check <- try_serve_cached_ts()
            if (!is.null(resp_check)) {
                print("==> Serving training summary v4 response from cache")
                return(resp_check)
            }
        }

        run_ts_cold <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
            } else {
                resp_check <- try_serve_cached_ts()
                if (!is.null(resp_check)) {
                    print("==> Serving training summary v4 response from cache (post-lock)")
                    return(resp_check)
                }
            }

        print(paste0("==> INFO: Training Summary v4 - modelIDs: ", paste(clean_model_ids, collapse = ", ")))

        is_metric_lower_better <- function(m_name) {
            m_str <- as.character(m_name %||% "")[1L]
            m_str %in% c("RMSE", "MAE", "MedAE", "logLoss", "LogLoss", "PredictLogLoss", "TrainlogLoss", "Brier", "IntegratedBrier", "LogRankPValue")
        }

        safe_num <- function(x) {
            v <- suppressWarnings(as.numeric(x)[1L])
            if (is.na(v) || !is.finite(v)) NULL else round(v, 6)
        }

        ## 1. Fetch model metadata + processing_time + holdout performance from DB
        modelsDetails <- db.apps.getModelsDetailsData(clean_model_ids)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0L) {
            return(list(success = FALSE, message = data))
        }

        meta_map <- list()
        perf_map <- list()
        if (exists("databasePool")) {
            meta_sql <- paste0(
                "SELECT m.id AS modelID, m.processing_time AS processing_time, m.training_time AS training_time, ",
                "mp.internal_id AS internal_id, mp.label AS model_label ",
                "FROM models m LEFT JOIN models_packages mp ON mp.id = m.mpid ",
                "WHERE m.id IN (", paste(clean_model_ids, collapse = ", "), ");"
            )
            meta_df <- tryCatch(DBI::dbGetQuery(databasePool, meta_sql), error = function(e) NULL)
            if (is.data.frame(meta_df) && nrow(meta_df) > 0L) {
                for (ri in seq_len(nrow(meta_df))) {
                    mid_chr <- as.character(meta_df$modelID[ri])
                    pt_val <- suppressWarnings(as.numeric(meta_df$processing_time[ri]))
                    if (is.na(pt_val) || pt_val <= 0) {
                        pt_val <- suppressWarnings(as.numeric(meta_df$training_time[ri]))
                    }
                    meta_map[[mid_chr]] <- list(
                        processingTimeMs = if (is.finite(pt_val) && pt_val > 0) round(pt_val, 2) else NULL,
                        modelLabel = as.character(meta_df$model_label[ri] %||% meta_df$internal_id[ri] %||% "")[1L]
                    )
                }
            }

            perf_sql <- paste0(
                "SELECT mp.mid AS modelID, mpv.value AS metric, mp.prefValue AS prefValue ",
                "FROM models_performance mp ",
                "INNER JOIN models_performance_variables mpv ON mpv.id = mp.mpvid ",
                "WHERE mp.mid IN (", paste(clean_model_ids, collapse = ", "), ") AND mp.drm_id = 0;"
            )
            perf_df <- tryCatch(DBI::dbGetQuery(databasePool, perf_sql), error = function(e) NULL)
            if (is.data.frame(perf_df) && nrow(perf_df) > 0L) {
                for (ri in seq_len(nrow(perf_df))) {
                    mid_chr <- as.character(perf_df$modelID[ri])
                    m_nm <- as.character(perf_df$metric[ri])
                    m_vl <- suppressWarnings(as.numeric(perf_df$prefValue[ri]))
                    if (nzchar(m_nm) && is.finite(m_vl)) {
                        if (is.null(perf_map[[mid_chr]])) perf_map[[mid_chr]] <- list()
                        perf_map[[mid_chr]][[m_nm]] <- m_vl
                    }
                }
            }
        }

        resolve_holdout_metric <- function(mid_int, cv_metric) {
            mid_chr <- as.character(mid_int)
            pm <- perf_map[[mid_chr]]
            if (is.null(pm) || length(pm) == 0L) return(NULL)
            cv_m <- as.character(cv_metric)[1L]
            candidates <- switch(
                cv_m,
                "ROC" = c("PredictAUC", "AUC", "ROC"),
                "AUC" = c("PredictAUC", "AUC", "ROC"),
                "Sens" = c("Sensitivity", "Recall"),
                "Sensitivity" = c("Sensitivity", "Recall"),
                "Mean_Sensitivity" = c("Sensitivity", "Recall"),
                "Spec" = c("Specificity"),
                "Specificity" = c("Specificity"),
                "Mean_Specificity" = c("Specificity"),
                "Accuracy" = c("Accuracy"),
                "Balanced_Accuracy" = c("BalancedAccuracy", "Balanced Accuracy"),
                "Mean_Balanced_Accuracy" = c("BalancedAccuracy", "Balanced Accuracy"),
                "BalancedAccuracy" = c("BalancedAccuracy", "Balanced Accuracy"),
                "Kappa" = c("Kappa"),
                "F" = c("F1"),
                "F1" = c("F1"),
                "Mean_F1" = c("F1"),
                "Precision" = c("Precision", "PosPredValue", "Pos Pred Value"),
                "Mean_Precision" = c("Precision", "PosPredValue", "Pos Pred Value"),
                "Pos_Pred_Value" = c("PosPredValue", "Pos Pred Value", "Precision"),
                "Mean_Pos_Pred_Value" = c("PosPredValue", "Pos Pred Value", "Precision"),
                "Neg_Pred_Value" = c("NegPredValue", "Neg Pred Value"),
                "Mean_Neg_Pred_Value" = c("NegPredValue", "Neg Pred Value"),
                "Recall" = c("Recall", "Sensitivity"),
                "Mean_Recall" = c("Recall", "Sensitivity"),
                "prAUC" = c("prAUC"),
                "logLoss" = c("PredictLogLoss", "logLoss"),
                "LogLoss" = c("PredictLogLoss", "LogLoss", "logLoss"),
                "RMSE" = c("RMSE"),
                "Rsquared" = c("Rsquared"),
                "MAE" = c("MAE"),
                "CIndex" = c("CIndex"),
                "HazardRatio" = c("HazardRatio"),
                "LogRankPValue" = c("LogRankPValue"),
                c(cv_m)
            )
            for (cand in candidates) {
                if (!is.null(pm[[cand]]) && is.finite(pm[[cand]])) {
                    return(round(as.numeric(pm[[cand]]), 6))
                }
            }
            NULL
        }

        ## 2. Load saved R model objects
        modelsResampleData <- list()
        modelsFullData <- list()
        modelKeyToId <- list()

        for (i in seq_len(nrow(modelsDetails))) {
            model <- modelsDetails[i, ]
            modelPath <- downloadDataset(model$remotePathMain)
            if (isFALSE(modelPath) || is.na(modelPath)) {
                next
            }
            modelData <- loadRObject(modelPath)

            if (!is.null(modelData) && isTRUE(modelData$training$raw$status)) {
                key_name <- as.character(model$modelInternalID)
                if (key_name %in% names(modelsResampleData)) {
                    key_name <- paste0(key_name, "_", model$modelID)
                }
                modelsResampleData[[key_name]] <- modelData$training$raw$data
                modelsFullData[[key_name]] <- modelData
                modelKeyToId[[key_name]] <- as.integer(model$modelID)
            }
        }

        if (length(modelsResampleData) == 0L) {
            return(list(success = FALSE, message = data))
        }

        pandora_cols <- c(
            "#2563eb", "#059669", "#d97706", "#7c3aed", "#dc2626",
            "#0891b2", "#db2777", "#4f46e5", "#65a30d", "#ea580c"
        )

        is_survival_set <- any(vapply(modelsResampleData, function(x) is.list(x) && isTRUE(x$isSurvival), logical(1L)))

        ## --------------------------------------------------------------------
        ## SURVIVAL MODE (1+ models)
        ## --------------------------------------------------------------------
        if (is_survival_set) {
            surv_rows <- do.call(rbind, lapply(names(modelsFullData), function(m_key) {
                md <- modelsFullData[[m_key]]
                mid_int <- modelKeyToId[[m_key]]
                sp <- md$predictions$survival
                tr_c <- if (!is.null(sp$trainCIndex)) suppressWarnings(as.numeric(sp$trainCIndex))
                    else if (!is.null(md$training$raw$data$trainPerf$TrainCIndex)) suppressWarnings(as.numeric(md$training$raw$data$trainPerf$TrainCIndex[1L]))
                    else resolve_holdout_metric(mid_int, "TrainCIndex") %||% NA_real_
                te_c <- if (!is.null(sp$testCIndex)) suppressWarnings(as.numeric(sp$testCIndex))
                    else resolve_holdout_metric(mid_int, "CIndex") %||% NA_real_
                lr_p <- if (!is.null(sp$logRankPValue)) suppressWarnings(as.numeric(sp$logRankPValue))
                    else resolve_holdout_metric(mid_int, "LogRankPValue") %||% NA_real_
                hr_v <- if (!is.null(sp$hazardRatio)) suppressWarnings(as.numeric(sp$hazardRatio))
                    else resolve_holdout_metric(mid_int, "HazardRatio") %||% NA_real_
                data.frame(
                    Model = m_key,
                    ModelID = as.integer(mid_int),
                    Engine = as.character(md$training$raw$data$engine %||% m_key)[1L],
                    TrainCIndex = tr_c,
                    TestCIndex = te_c,
                    LogRankPValue = lr_p,
                    HazardRatio = hr_v,
                    stringsAsFactors = FALSE
                )
            }))

            ord_s <- order(
                -ifelse(is.finite(surv_rows$TestCIndex), surv_rows$TestCIndex, -Inf),
                -ifelse(is.finite(surv_rows$TrainCIndex), surv_rows$TrainCIndex, -Inf)
            )
            surv_rows <- surv_rows[ord_s, , drop = FALSE]
            rownames(surv_rows) <- NULL

            long_df <- rbind(
                data.frame(Model = surv_rows$Model, Partition = "Training C-index", Value = surv_rows$TrainCIndex, stringsAsFactors = FALSE),
                data.frame(Model = surv_rows$Model, Partition = "Testing C-index", Value = surv_rows$TestCIndex, stringsAsFactors = FALSE)
            )
            long_df <- long_df[is.finite(long_df$Value), , drop = FALSE]

            if (nrow(long_df) > 0L) {
                long_df$Model <- factor(long_df$Model, levels = rev(surv_rows$Model))

                p_svg <- pandora_alloc_atomic_svg(cache_dir, plotUniqueHash)
                svg_h <- max(4.5, min(14, 0.58 * length(unique(long_df$Model)) + 2.5))
                pandora_open_svg(p_svg$tmp_svg, width = 9.5, height = svg_h, pointsize = 12, family = "Arial", bg = "white")
                svg_dev <- grDevices::dev.cur()
                on.exit({
                    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE)
                    unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE)
                }, add = TRUE)

                p_surv <- ggplot2::ggplot(long_df, ggplot2::aes(x = Model, y = Value, fill = Partition)) +
                    ggplot2::geom_col(position = ggplot2::position_dodge(width = 0.72), width = 0.62, color = "#1f2937", linewidth = 0.3) +
                    ggplot2::geom_hline(yintercept = 0.5, linetype = "dashed", color = "#64748b", linewidth = 0.7) +
                    ggplot2::coord_flip() +
                    ggplot2::scale_fill_manual(values = c("Training C-index" = "#2563eb", "Testing C-index" = "#0f766e")) +
                    ggplot2::scale_y_continuous(limits = c(0, 1)) +
                    ggplot2::labs(
                        title = "Survival Model Concordance (Harrell C-index) Benchmark",
                        subtitle = "Dashed reference at C-index = 0.50 (non-informative chance concordance)",
                        x = NULL,
                        y = "Harrell C-index",
                        fill = "Partition"
                    ) +
                    ggplot2::theme_minimal(base_size = 12) +
                    ggplot2::theme(legend.position = "bottom", legend.title = ggplot2::element_text(face = "bold"))
                print(p_surv)
                if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

                comm <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
                data$boxplot <- comm$asset_ref
                data$boxplot_png <- comm$asset_ref
            }

            summary_lines <- c(
                "Survival Models Summary (Harrell C-index, Log-Rank p, Hazard Ratio)",
                paste(rep("-", 72), collapse = ""),
                sprintf("%-18s %-16s %-10s %-10s %-12s %-10s", "Model", "Engine", "TrainCIdx", "TestCIdx", "LogRankP", "HR")
            )
            models_summary_list <- list()
            for (r_i in seq_len(nrow(surv_rows))) {
                m_k <- surv_rows$Model[r_i]
                mid_i <- surv_rows$ModelID[r_i]
                mid_c <- as.character(mid_i)
                m_meta <- meta_map[[mid_c]] %||% list()
                tr_v <- safe_num(surv_rows$TrainCIndex[r_i])
                te_v <- safe_num(surv_rows$TestCIndex[r_i])
                hr_val <- safe_num(surv_rows$HazardRatio[r_i])
                lr_val <- safe_num(surv_rows$LogRankPValue[r_i])
                gap_v <- if (!is.null(tr_v) && !is.null(te_v)) round(tr_v - te_v, 6) else NULL

                summary_lines <- c(summary_lines, sprintf(
                    "%-18s %-16s %-10.4f %-10.4f %-12.4g %-10.3f",
                    m_k,
                    surv_rows$Engine[r_i],
                    surv_rows$TrainCIndex[r_i],
                    surv_rows$TestCIndex[r_i],
                    surv_rows$LogRankPValue[r_i],
                    surv_rows$HazardRatio[r_i]
                ))

                by_m <- list(
                    CIndex = list(
                        mean = tr_v,
                        sd = 0,
                        median = tr_v,
                        q25 = tr_v,
                        q75 = tr_v,
                        iqr = 0,
                        min = tr_v,
                        max = tr_v,
                        lowerIsBetter = FALSE,
                        foldValues = if (!is.null(tr_v)) unname(as.list(tr_v)) else list(),
                        foldNames = if (!is.null(tr_v)) unname(as.list("Training")) else list(),
                        holdout = te_v,
                        generalizationGap = gap_v
                    )
                )
                models_summary_list[[length(models_summary_list) + 1L]] <- list(
                    model = m_k,
                    modelLabel = if (nzchar(m_meta$modelLabel %||% "")) m_meta$modelLabel else m_k,
                    modelID = mid_i,
                    engine = surv_rows$Engine[r_i],
                    processingTimeMs = m_meta$processingTimeMs,
                    nFolds = 1L,
                    cvMean = tr_v,
                    cvSD = 0,
                    cvMedian = tr_v,
                    cvQ25 = tr_v,
                    cvQ75 = tr_v,
                    cvIQR = 0,
                    cvMin = tr_v,
                    cvMax = tr_v,
                    holdoutScore = te_v,
                    generalizationGap = gap_v,
                    hazardRatio = hr_val,
                    logRankPValue = lr_val,
                    byMetric = by_m
                )
            }

            data$info$summary <- toString(RCurl::base64Encode(paste(summary_lines, collapse = "\n"), "txt"))
            data$info$differences <- FALSE
            data$structured <- list(
                outcomeMode = "survival",
                metrics = unname(as.list("CIndex")),
                primaryMetric = "CIndex",
                lowerIsBetter = FALSE,
                modelsSummary = unname(models_summary_list),
                pairwiseDiffs = list(),
                tuningProfiles = list()
            )

            final_response <- list(success = TRUE, message = data)
            if (exists("atomicSaveRDS", mode = "function")) {
                tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
            }
            return(final_response)
        }

        ## --------------------------------------------------------------------
        ## CLASSIFICATION & REGRESSION MODE (1+ models)
        ## --------------------------------------------------------------------
        extract_single_model_folds <- function(tr_raw, m_key) {
            rs_df <- tr_raw$resample
            bt_cols <- if (is.data.frame(tr_raw$bestTune)) names(tr_raw$bestTune) else character(0)
            if (is.data.frame(rs_df) && nrow(rs_df) > 0L) {
                cand <- setdiff(names(rs_df), c("Resample", "rowIndex", bt_cols))
                cand <- cand[vapply(cand, function(cn) is.numeric(rs_df[[cn]]), logical(1L))]
                if (!is.null(tr_raw$perfNames)) {
                    pref <- intersect(as.character(tr_raw$perfNames), cand)
                    cand <- unique(c(pref, cand))
                }
                if (length(cand) > 0L) {
                    resamp_col <- if ("Resample" %in% names(rs_df)) {
                        as.character(rs_df$Resample)
                    } else {
                        sprintf("Fold%02d", seq_len(nrow(rs_df)))
                    }
                    rows <- lapply(cand, function(mc) {
                        data.frame(
                            Resample = resamp_col,
                            Model = m_key,
                            Metric = mc,
                            value = suppressWarnings(as.numeric(rs_df[[mc]])),
                            stringsAsFactors = FALSE
                        )
                    })
                    return(do.call(rbind, rows))
                }
            }
            ## Fallback to optimal tuning row in tr_raw$results if method = "none"
            res_grid <- tr_raw$results
            if (is.data.frame(res_grid) && nrow(res_grid) > 0L) {
                sd_cols <- grep("SD$", names(res_grid), value = TRUE)
                cand <- setdiff(names(res_grid), c(bt_cols, sd_cols, "Resample", "rowIndex"))
                cand <- cand[vapply(cand, function(cn) is.numeric(res_grid[[cn]]), logical(1L))]
                if (!is.null(tr_raw$perfNames)) {
                    pref <- intersect(as.character(tr_raw$perfNames), cand)
                    cand <- unique(c(pref, cand))
                }
                row_idx <- 1L
                if (is.data.frame(tr_raw$bestTune) && nrow(tr_raw$bestTune) >= 1L && length(bt_cols) > 0L) {
                    m_mask <- rep(TRUE, nrow(res_grid))
                    for (bc in intersect(bt_cols, names(res_grid))) {
                        m_mask <- m_mask & (as.character(res_grid[[bc]]) == as.character(tr_raw$bestTune[[bc]][1L]))
                    }
                    if (any(m_mask)) row_idx <- which(m_mask)[1L]
                }
                if (length(cand) > 0L) {
                    rows <- lapply(cand, function(mc) {
                        data.frame(
                            Resample = "TrainFit",
                            Model = m_key,
                            Metric = mc,
                            value = suppressWarnings(as.numeric(res_grid[[mc]][row_idx])),
                            stringsAsFactors = FALSE
                        )
                    })
                    return(do.call(rbind, rows))
                }
            }
            NULL
        }

        resamps <- NULL
        if (length(modelsResampleData) >= 2L) {
            resamps <- tryCatch(caret::resamples(modelsResampleData), error = function(e) {
                cat("===> WARNING: caret::resamples failed, falling back to per-model fold extraction:", conditionMessage(e), "\n")
                NULL
            })
        }

        plotData <- NULL
        metric_names <- character(0)

        if (!is.null(resamps)) {
            melted <- reshape2::melt(resamps$values, id.vars = "Resample")
            tmp <- strsplit(as.character(melted$variable), "~", fixed = TRUE)
            melted$Model <- vapply(tmp, function(x) as.character(x[1L]), character(1L))
            melted$Metric <- vapply(tmp, function(x) as.character(x[2L]), character(1L))
            melted$value <- suppressWarnings(as.numeric(melted$value))
            plotData <- melted[melted$Model %in% resamps$models & melted$Metric %in% resamps$metric, c("Resample", "Model", "Metric", "value"), drop = FALSE]
            metric_names <- as.character(resamps$metric)
        } else {
            extracted_list <- lapply(names(modelsResampleData), function(mk) {
                extract_single_model_folds(modelsResampleData[[mk]], mk)
            })
            extracted_list <- extracted_list[!vapply(extracted_list, is.null, logical(1L))]
            if (length(extracted_list) > 0L) {
                plotData <- do.call(rbind, extracted_list)
                metric_names <- unique(as.character(plotData$Metric))
            }
        }

        if (is.null(plotData) || nrow(plotData) == 0L || length(metric_names) == 0L) {
            return(list(success = FALSE, message = data))
        }

        is_regression_set <- any(vapply(modelsResampleData, function(x) {
            is.list(x) && identical(tolower(as.character(x$modelType %||% "")[1L]), "regression")
        }, logical(1L))) || any(c("RMSE", "Rsquared") %in% metric_names)
        outcome_mode <- if (is_regression_set) "regression" else "classification"

        pref_order <- if (identical(outcome_mode, "regression")) {
            c("RMSE", "Rsquared", "MAE")
        } else {
            c("ROC", "AUC", "Accuracy", "Balanced_Accuracy", "Sens", "Spec", "Kappa", "F", "F1", "prAUC", "logLoss")
        }
        ordered_pref <- intersect(pref_order, metric_names)
        metric_names <- unique(c(ordered_pref, metric_names))
        primary_metric <- metric_names[1L]
        primary_lower_better <- is_metric_lower_better(primary_metric)

        ## Rank models best-first on primary_metric CV mean (tie-break by median)
        present_models <- unique(as.character(plotData$Model))
        model_rank_scores <- vapply(present_models, function(mk) {
            v <- plotData$value[plotData$Model == mk & plotData$Metric == primary_metric]
            v <- v[is.finite(v)]
            if (length(v) == 0L) return(if (primary_lower_better) Inf else -Inf)
            mean(v)
        }, numeric(1L))
        rank_ord <- if (primary_lower_better) order(model_rank_scores) else order(-model_rank_scores)
        ranked_models <- present_models[rank_ord]

        ## Build ggplot2 Faceted CV Fold Boxplot + Jittered Fold Dots (1+ models)
        plotData_fin <- plotData[is.finite(plotData$value), , drop = FALSE]
        if (nrow(plotData_fin) > 0L) {
            ## rev(ranked_models) places the #1 ranked model at the TOP after coord_flip()
            plotData_fin$Model <- factor(as.character(plotData_fin$Model), levels = rev(ranked_models))
            plotData_fin$Metric <- factor(as.character(plotData_fin$Metric), levels = metric_names)

            n_metrics <- max(1L, length(unique(plotData_fin$Metric)))
            n_models <- max(1L, length(unique(plotData_fin$Model)))
            n_cols <- if (n_metrics <= 2L) n_metrics else if (n_metrics <= 6L) 2L else 3L
            n_rows <- ceiling(n_metrics / n_cols)
            svg_width <- min(16, max(9.2, n_cols * 4.5 + 1.6))
            svg_height <- min(18, max(5.2, n_rows * max(2.5, 0.48 * n_models + 1.5) + 1.5))

            fill_vals <- stats::setNames(rep_len(pandora_cols, length(ranked_models)), ranked_models)

            p_svg <- pandora_alloc_atomic_svg(cache_dir, plotUniqueHash)
            pandora_open_svg(p_svg$tmp_svg, width = svg_width, height = svg_height, pointsize = 12, family = "Arial", bg = "white")
            svg_dev <- grDevices::dev.cur()
            on.exit({
                if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE)
                unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE)
            }, add = TRUE)

            title_txt <- if (n_models == 1L) {
                paste0("Cross-Validation Fold Diagnostic Distribution (", ranked_models[1L], ")")
            } else {
                paste0("Cross-Validation Resampling Benchmark (", n_models, " Models)")
            }
            sub_txt <- paste0(
                "Primary metric: ", primary_metric,
                if (primary_lower_better) " (lower is better)" else " (higher is better)",
                " | Boxplot median & IQR with individual CV fold evaluations"
            )

            p_box <- ggplot2::ggplot(plotData_fin, ggplot2::aes(x = Model, y = value, fill = Model)) +
                ggplot2::geom_boxplot(colour = "#1e293b", linewidth = 0.38, width = 0.58, outlier.shape = NA, alpha = 0.78, na.rm = TRUE) +
                ggplot2::geom_jitter(width = 0.14, height = 0, size = 1.65, alpha = 0.68, colour = "#0f172a", show.legend = FALSE, na.rm = TRUE) +
                ggplot2::coord_flip() +
                ggplot2::facet_wrap(~Metric, ncol = n_cols, scales = "free") +
                ggplot2::scale_fill_manual(values = fill_vals, breaks = ranked_models) +
                ggplot2::labs(
                    title = title_txt,
                    subtitle = sub_txt,
                    x = NULL,
                    y = "Cross-Validation Fold Score",
                    fill = "Model"
                ) +
                ggplot2::theme_minimal(base_size = 12) +
                ggplot2::theme(
                    plot.title = ggplot2::element_text(face = "bold", size = ggplot2::rel(1.08), colour = "#0f172a"),
                    plot.subtitle = ggplot2::element_text(size = ggplot2::rel(0.88), colour = "#475569"),
                    legend.position = if (n_models > 1L) "bottom" else "none",
                    legend.title = ggplot2::element_text(face = "bold"),
                    strip.text = ggplot2::element_text(face = "bold", size = ggplot2::rel(1.0)),
                    axis.text.y = ggplot2::element_text(face = "bold", size = ggplot2::rel(0.95)),
                    axis.text.x = ggplot2::element_text(size = ggplot2::rel(0.88)),
                    panel.spacing = grid::unit(0.85, "lines"),
                    plot.margin = ggplot2::margin(12, 20, 12, 12, "pt")
                ) +
                ggplot2::guides(fill = ggplot2::guide_legend(nrow = ceiling(n_models / 6), byrow = TRUE))
            print(p_box)
            if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

            comm <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
            data$boxplot <- comm$asset_ref
            data$boxplot_png <- comm$asset_ref
        }

        ## Raw R console summary & pairwise diff captureOutput (works for binary, multiclass, AND regression!)
        if (!is.null(resamps)) {
            sum_out <- tryCatch(R.utils::captureOutput(summary(resamps)), error = function(e) NULL)
            if (!is.null(sum_out) && length(sum_out) > 0L) {
                data$info$summary <- toString(RCurl::base64Encode(paste(sum_out, collapse = "\n"), "txt"))
            }
            diff_out <- tryCatch(R.utils::captureOutput(summary(diff(resamps))), error = function(e) NULL)
            if (!is.null(diff_out) && length(diff_out) > 0L) {
                data$info$differences <- toString(RCurl::base64Encode(paste(diff_out, collapse = "\n"), "txt"))
            } else {
                data$info$differences <- FALSE
            }
        } else {
            mk1 <- ranked_models[1L]
            tr1 <- modelsResampleData[[mk1]]
            hdr_lines <- c(
                paste0("Single-Model Cross-Validation Summary: ", mk1),
                paste(rep("-", 72), collapse = ""),
                sprintf("%-18s %-8s %-10s %-10s %-10s %-10s %-10s", "Metric", "Folds", "Min", "Median", "Mean", "SD", "Max")
            )
            for (mc in metric_names) {
                vv <- plotData$value[plotData$Model == mk1 & plotData$Metric == mc]
                vv <- vv[is.finite(vv)]
                if (length(vv) > 0L) {
                    hdr_lines <- c(hdr_lines, sprintf(
                        "%-18s %-8d %-10.4f %-10.4f %-10.4f %-10.4f %-10.4f",
                        mc, length(vv), min(vv), stats::median(vv), mean(vv),
                        if (length(vv) >= 2L) stats::sd(vv) else 0, max(vv)
                    ))
                }
            }
            if (inherits(tr1, "train")) {
                suppressWarnings(suppressPackageStartupMessages(requireNamespace("caret", quietly = TRUE)))
            }
            raw_print <- tryCatch(R.utils::captureOutput(print(tr1)), error = function(e) character(0))
            if (length(raw_print) > 0L) {
                hdr_lines <- c(hdr_lines, "", paste(rep("-", 72), collapse = ""), raw_print)
            }
            data$info$summary <- toString(RCurl::base64Encode(paste(hdr_lines, collapse = "\n"), "txt"))
            data$info$differences <- FALSE
        }

        ## 3. Build structured modelsSummary
        models_summary_list <- list()
        for (mk in ranked_models) {
            mid_int <- modelKeyToId[[mk]]
            mid_chr <- as.character(mid_int)
            m_meta <- meta_map[[mid_chr]] %||% list()
            by_metric <- list()

            for (mc in metric_names) {
                sub_f <- plotData[plotData$Model == mk & plotData$Metric == mc, , drop = FALSE]
                fin_mask <- is.finite(sub_f$value)
                sub_f <- sub_f[fin_mask, , drop = FALSE]
                vals <- as.numeric(sub_f$value)
                fnames <- as.character(sub_f$Resample)
                m_low <- is_metric_lower_better(mc)
                ho_val <- resolve_holdout_metric(mid_int, mc)

                if (length(vals) > 0L) {
                    qs <- as.numeric(stats::quantile(vals, probs = c(0.25, 0.5, 0.75), na.rm = TRUE, names = FALSE))
                    m_mean <- round(mean(vals), 6)
                    m_sd <- if (length(vals) >= 2L) round(stats::sd(vals), 6) else 0
                    m_iqr <- round(qs[3L] - qs[1L], 6)
                    gap_val <- if (!is.null(ho_val) && is.finite(ho_val)) {
                        round(if (m_low) (ho_val - m_mean) else (m_mean - ho_val), 6)
                    } else {
                        NULL
                    }
                    by_metric[[mc]] <- list(
                        mean = m_mean,
                        sd = m_sd,
                        median = round(qs[2L], 6),
                        q25 = round(qs[1L], 6),
                        q75 = round(qs[3L], 6),
                        iqr = m_iqr,
                        min = round(min(vals), 6),
                        max = round(max(vals), 6),
                        nFolds = length(vals),
                        lowerIsBetter = m_low,
                        foldValues = unname(as.list(round(vals, 6))),
                        foldNames = unname(as.list(fnames)),
                        holdout = ho_val,
                        generalizationGap = gap_val
                    )
                } else {
                    by_metric[[mc]] <- list(
                        mean = NULL, sd = NULL, median = NULL, q25 = NULL, q75 = NULL, iqr = NULL,
                        min = NULL, max = NULL, nFolds = 0L, lowerIsBetter = m_low,
                        foldValues = list(), foldNames = list(),
                        holdout = ho_val, generalizationGap = NULL
                    )
                }
            }

            pm_obj <- by_metric[[primary_metric]] %||% list()
            models_summary_list[[length(models_summary_list) + 1L]] <- list(
                model = mk,
                modelLabel = if (nzchar(m_meta$modelLabel %||% "")) m_meta$modelLabel else mk,
                modelID = as.integer(mid_int),
                processingTimeMs = m_meta$processingTimeMs,
                nFolds = as.integer(pm_obj$nFolds %||% 0L),
                cvMean = pm_obj$mean,
                cvSD = pm_obj$sd,
                cvMedian = pm_obj$median,
                cvQ25 = pm_obj$q25,
                cvQ75 = pm_obj$q75,
                cvIQR = pm_obj$iqr,
                cvMin = pm_obj$min,
                cvMax = pm_obj$max,
                holdoutScore = pm_obj$holdout,
                generalizationGap = pm_obj$generalizationGap,
                byMetric = by_metric
            )
        }

        ## 4. Build structured pairwiseDiffs (paired t-test, Wilcoxon signed-rank, Holm adjustment)
        pairwise_rows <- list()
        if (length(ranked_models) >= 2L) {
            for (mc in metric_names) {
                mc_pairs <- list()
                for (i_a in seq_len(length(ranked_models) - 1L)) {
                    for (i_b in seq.int(i_a + 1L, length(ranked_models))) {
                        mA <- ranked_models[i_a]
                        mB <- ranked_models[i_b]
                        dfA <- plotData[plotData$Model == mA & plotData$Metric == mc, c("Resample", "value"), drop = FALSE]
                        dfB <- plotData[plotData$Model == mB & plotData$Metric == mc, c("Resample", "value"), drop = FALSE]
                        merged_ab <- base::merge(dfA, dfB, by = "Resample", suffixes = c("_A", "_B"))
                        ok_ab <- is.finite(merged_ab$value_A) & is.finite(merged_ab$value_B)
                        vA <- as.numeric(merged_ab$value_A[ok_ab])
                        vB <- as.numeric(merged_ab$value_B[ok_ab])
                        n_f <- length(vA)
                        if (n_f < 2L) next

                        d_vec <- vA - vB
                        mean_d <- mean(d_vec)
                        med_d <- stats::median(d_vec)
                        sd_d <- stats::sd(d_vec)

                        ci_lo <- mean_d
                        ci_hi <- mean_d
                        t_pval <- 1.0
                        if (is.finite(sd_d) && sd_d > 1e-12) {
                            tt <- tryCatch(stats::t.test(vA, vB, paired = TRUE), error = function(e) NULL)
                            if (!is.null(tt)) {
                                if (!is.null(tt$conf.int) && length(tt$conf.int) >= 2L && all(is.finite(tt$conf.int[1:2]))) {
                                    ci_lo <- as.numeric(tt$conf.int[1L])
                                    ci_hi <- as.numeric(tt$conf.int[2L])
                                }
                                if (is.finite(tt$p.value)) {
                                    t_pval <- as.numeric(tt$p.value)
                                }
                            }
                        } else if (abs(mean_d) > 1e-12) {
                            t_pval <- 0.0
                        }

                        w_pval <- tryCatch({
                            if (all(abs(d_vec) <= 1e-12)) {
                                1.0
                            } else {
                                wt <- suppressWarnings(stats::wilcox.test(vA, vB, paired = TRUE, exact = FALSE))
                                if (is.finite(wt$p.value)) as.numeric(wt$p.value) else 1.0
                            }
                        }, error = function(e) 1.0)

                        mc_pairs[[length(mc_pairs) + 1L]] <- data.frame(
                            metric = mc,
                            modelA = mA,
                            modelB = mB,
                            nFolds = as.integer(n_f),
                            meanDiff = round(mean_d, 6),
                            medianDiff = round(med_d, 6),
                            ciLower = round(ci_lo, 6),
                            ciUpper = round(ci_hi, 6),
                            pairedTPVal = round(t_pval, 6),
                            wilcoxPVal = round(w_pval, 6),
                            holmPVal = NA_real_,
                            stringsAsFactors = FALSE
                        )
                    }
                }
                if (length(mc_pairs) > 0L) {
                    mc_df <- do.call(rbind, mc_pairs)
                    mc_df$holmPVal <- round(stats::p.adjust(mc_df$pairedTPVal, method = "holm"), 6)
                    pairwise_rows[[length(pairwise_rows) + 1L]] <- mc_df
                }
            }
        }
        pairwise_df <- if (length(pairwise_rows) > 0L) {
            out_pw <- do.call(rbind, pairwise_rows)
            rownames(out_pw) <- NULL
            out_pw
        } else {
            list()
        }

        ## 5. Build structured tuningProfiles (models with >1 hyperparameter grid evaluations)
        tuning_profiles <- list()
        for (mk in ranked_models) {
            tr_raw <- modelsResampleData[[mk]]
            res_grid <- tr_raw$results
            if (!is.data.frame(res_grid) || nrow(res_grid) <= 1L) next

            bt_df <- tr_raw$bestTune
            param_cols <- if (is.data.frame(bt_df) && ncol(bt_df) > 0L) {
                intersect(names(bt_df), names(res_grid))
            } else {
                sd_cols <- grep("SD$", names(res_grid), value = TRUE)
                setdiff(names(res_grid), c(metric_names, sd_cols, "Resample", "rowIndex"))
            }
            if (length(param_cols) == 0L) next

            is_best <- rep(FALSE, nrow(res_grid))
            best_label_parts <- character(0)
            if (is.data.frame(bt_df) && nrow(bt_df) >= 1L) {
                mask_b <- rep(TRUE, nrow(res_grid))
                for (pc in param_cols) {
                    bv <- bt_df[[pc]][1L]
                    bv_str <- if (is.numeric(bv)) format(signif(bv, 4), trim = TRUE) else as.character(bv)
                    best_label_parts <- c(best_label_parts, paste0(pc, "=", bv_str))
                    mask_b <- mask_b & (as.character(res_grid[[pc]]) == as.character(bv))
                }
                if (any(mask_b)) {
                    is_best[which(mask_b)[1L]] <- TRUE
                }
            }
            if (!any(is_best) && (primary_metric %in% names(res_grid))) {
                pv <- suppressWarnings(as.numeric(res_grid[[primary_metric]]))
                if (any(is.finite(pv))) {
                    best_idx <- if (primary_lower_better) which.min(pv) else which.max(pv)
                    is_best[best_idx[1L]] <- TRUE
                }
            }

            ## Cap very large grids to 60 rows while preserving bestTune row
            if (nrow(res_grid) > 60L) {
                keep_idx <- sort(unique(c(which(is_best), round(seq(1L, nrow(res_grid), length.out = 60L)))))
                res_grid <- res_grid[keep_idx, , drop = FALSE]
                is_best <- is_best[keep_idx]
            }

            varying_cols <- param_cols[vapply(param_cols, function(pc) length(unique(res_grid[[pc]])) > 1L, logical(1L))]
            active_pcols <- if (length(varying_cols) > 0L) varying_cols else param_cols

            grid_labels <- vapply(seq_len(nrow(res_grid)), function(ri) {
                parts <- vapply(active_pcols, function(pc) {
                    val <- res_grid[[pc]][ri]
                    v_str <- if (is.numeric(val)) format(signif(val, 4), trim = TRUE) else as.character(val)
                    paste0(pc, "=", v_str)
                }, character(1L))
                paste(parts, collapse = ", ")
            }, character(1L))

            grid_metrics <- list()
            for (mc in intersect(metric_names, names(res_grid))) {
                m_vals <- suppressWarnings(as.numeric(res_grid[[mc]]))
                sd_col <- paste0(mc, "SD")
                s_vals <- if (sd_col %in% names(res_grid)) {
                    suppressWarnings(as.numeric(res_grid[[sd_col]]))
                } else {
                    rep(0, nrow(res_grid))
                }
                m_list <- lapply(m_vals, function(z) if (is.finite(z)) round(z, 6) else NULL)
                s_list <- lapply(s_vals, function(z) if (is.finite(z)) round(z, 6) else 0)
                grid_metrics[[mc]] <- list(
                    means = unname(m_list),
                    sds = unname(s_list)
                )
            }

            if (length(grid_metrics) > 0L) {
                best_lbl <- if (length(best_label_parts) > 0L) {
                    paste(best_label_parts, collapse = ", ")
                } else if (any(is_best)) {
                    grid_labels[which(is_best)[1L]]
                } else {
                    ""
                }
                tuning_profiles[[length(tuning_profiles) + 1L]] <- list(
                    model = mk,
                    modelID = as.integer(modelKeyToId[[mk]]),
                    paramNames = unname(as.list(as.character(param_cols))),
                    varyingParams = unname(as.list(as.character(active_pcols))),
                    bestTuneLabel = best_lbl,
                    nGridPoints = as.integer(nrow(res_grid)),
                    gridLabels = unname(as.list(grid_labels)),
                    isBest = unname(as.list(as.logical(is_best))),
                    metrics = grid_metrics
                )
            }
        }

        data$structured <- list(
            outcomeMode = outcome_mode,
            metrics = unname(as.list(as.character(metric_names))),
            primaryMetric = primary_metric,
            lowerIsBetter = primary_lower_better,
            modelsSummary = unname(models_summary_list),
            pairwiseDiffs = pairwise_df,
            tuningProfiles = unname(tuning_profiles)
        )

        final_response <- list(success = TRUE, message = data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        return(final_response)
        }

        return(pandora_with_cache_lock(paste0("training_summary:", plotUniqueHash), run_ts_cold()))
    }
)
