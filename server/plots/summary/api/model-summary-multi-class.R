#Model Summary multi-class / regression / survival plot handler
#' @GET /plots/model-summary/render-plot/multi-class
pandora$handle$plots$modelsummary$renderPlot$multiClass <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        res.data <- list(training = list(), testing = list())

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }
        modelsIDs <- NULL
        if("modelsIDs" %in% names(args)){
            modelsIDs <- jsonlite::fromJSON(args$modelsIDs)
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

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }
        if (!is.list(settings)) settings <- list()

        if(is_var_empty(settings$theme) == TRUE){
            settings$theme <- "theme_gray"
        }
        if(is_var_empty(settings$colorPalette) == TRUE){
            settings$colorPalette <- "Set1"
        }
        if(is_var_empty(settings$fontSize) == TRUE){
            settings$fontSize <- 12
        }
        if(is_var_empty(settings$pointSize) == TRUE){
            settings$pointSize <- 0.5
        }
        if(is_var_empty(settings$labelSize) == TRUE){
            settings$labelSize <- 3.88
        }
        dims <- pandora_clamp_plot_dims(settings$plot_size, settings$aspect_ratio, default_size = 12, default_ratio = 1)
        settings$plot_size <- dims$plot_size
        settings$aspect_ratio <- dims$aspect_ratio
        if(is_var_empty(settings$selectedOutcomeOptionsIDs) == TRUE){
            settings$selectedOutcomeOptionsIDs <- c(0)
        }

        force_refresh <- isTRUE(if (is.list(settings)) settings$forceRefresh else FALSE) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")
        norm_model_ids <- paste(sort(suppressWarnings(as.integer(unlist(modelsIDs)))), collapse = ",")

        plot_unique_hash <- list(
            training = list(
                auc_roc = list(),
                auc_roc_multiclass = list(),
                comparison = list(),
                pr_curves = list(),
                pr_comparison = list()
            ),
            testing = list(
                auc_roc = list(),
                auc_roc_multiclass = list(),
                comparison = list(),
                pr_curves = list(),
                pr_comparison = list()
            ),
            saveObjectHash = pandora_make_scoped_hash(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_exploration_modelsummary_v4"), uid = req$uid, hex_len = 32L)
        )

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        resp_cache_path <- file.path(cache_dir, paste0("model_summary_mc_resp_v4_", plot_unique_hash[["saveObjectHash"]], ".rds"))
        try_serve_cached_ms_mc <- function() {
            if (!file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                if (is.list(resp_check$message)) {
                    soh <- resp_check$message$saveObjectHash
                    if (is.character(soh) && length(soh) == 1L && !is.na(soh) && nzchar(soh)) {
                        rdata_p <- file.path(cache_dir, paste0(soh, ".Rdata"))
                        if (file.exists(rdata_p)) {
                            try(pandora_register_temp_artifact(req$uid, rdata_p, "application/octet-stream", soh), silent = TRUE)
                        }
                    }
                }
                return(resp_check)
            }
            NULL
        }
        if (!isTRUE(force_refresh)) {
            resp_check <- try_serve_cached_ms_mc()
            if (!is.null(resp_check)) {
                print("==> Serving multi-class model summary response from cache")
                return(resp_check)
            }
        }

        run_ms_mc_cold <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
            } else {
                resp_check <- try_serve_cached_ms_mc()
                if (!is.null(resp_check)) {
                    print("==> Serving multi-class model summary response from cache (post-lock)")
                    return(resp_check)
                }
            }

        ## 1st - Get all saved models for selected IDs
        modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0) {
            return(list(success = FALSE, message = "No matching models found for selected IDs."))
        }

        loaded_models <- list()
        last_modelData <- NULL

        for(i in seq_len(nrow(modelsDetails))) {
            model <- modelsDetails[i,]
            modelPath <- downloadDataset(model$remotePathMain)
            if(isFALSE(modelPath) || is.na(modelPath)){
                return (list(success = FALSE, message = "Remote download error. Cannot locate and load model file."))
            }
            modelData <- loadRObject(modelPath)
            if (is.null(modelData) || !isTRUE(modelData$training$raw$status)) {
                next
            }
            last_modelData <- modelData
            method <- if (!is.null(model$modelInternalID) && nzchar(as.character(model$modelInternalID)[1])) {
                as.character(model$modelInternalID)[1]
            } else {
                as.character(modelData$training$raw$data$method)[1]
            }
            if (method %in% names(loaded_models)) {
                method <- paste0(method, "_", model$modelID)
            }
            loaded_models[[method]] <- list(method = method, model = model, modelData = modelData)
        }

        if (length(loaded_models) == 0L || is.null(last_modelData)) {
            return(list(success = FALSE, message = "No valid trained models found for selected IDs."))
        }

        raw_mode <- tolower(trimws(as.character(
            if (!is.null(last_modelData$info$outcomeMode)) last_modelData$info$outcomeMode
            else if (!is.null(last_modelData$info$problemType)) last_modelData$info$problemType
            else ""
        )[1L]))
        if (!nzchar(raw_mode) || !(raw_mode %in% c("classification", "regression", "survival"))) {
            if (isTRUE(last_modelData$training$raw$data$isSurvival)) {
                raw_mode <- "survival"
            } else if (identical(tolower(as.character(last_modelData$training$raw$data$modelType %||% "")), "regression")) {
                raw_mode <- "regression"
            } else {
                raw_mode <- "classification"
            }
        }
        res.data$outcomeMode <- raw_mode

        ## =====================================================================
        ## BRANCH A: CONTINUOUS REGRESSION DIAGNOSTICS
        ## =====================================================================
        if (identical(raw_mode, "regression")) {
            res.data$training <- list(
                obs_pred = list(),
                obs_pred_png = list(),
                residuals_pred = list(),
                residuals_pred_png = list(),
                comparison = list(),
                comparison_png = list()
            )
            res.data$testing <- list(
                obs_pred = list(),
                obs_pred_png = list(),
                residuals_pred = list(),
                residuals_pred_png = list(),
                comparison = list(),
                comparison_png = list()
            )
            res.data$regressionMetrics <- list(training = list(), testing = list())

            tr_all <- list()
            te_all <- list()
            tr_metrics_rows <- list()
            te_metrics_rows <- list()
            struct_reg_tr <- list()
            struct_reg_te <- list()
            reg_rank_rows <- list()

            build_reg_struct_points <- function(df_sub, max_pts = 400L) {
                if (is.null(df_sub) || nrow(df_sub) < 1L) return(list())
                res_v <- df_sub$Observed - df_sub$Predicted
                sd_r <- stats::sd(res_v, na.rm = TRUE)
                std_r <- if (is.finite(sd_r) && sd_r > 1e-12) res_v / sd_r else rep(0, length(res_v))
                idx_seq <- seq_len(nrow(df_sub))
                if (length(idx_seq) > max_pts) {
                    ord_out <- order(-abs(std_r))
                    idx_seq <- sort(ord_out[seq_len(max_pts)])
                }
                lapply(idx_seq, function(k) {
                    list(
                        sampleId = as.character(df_sub$SampleId[k]),
                        observed = round(as.numeric(df_sub$Observed[k]), 5),
                        predicted = round(as.numeric(df_sub$Predicted[k]), 5),
                        residual = round(as.numeric(res_v[k]), 5),
                        stdResidual = round(as.numeric(std_r[k]), 3),
                        isOutlier = isTRUE(abs(std_r[k]) >= 1.96)
                    )
                })
            }

            for (entry in loaded_models) {
                method <- entry$method
                model <- entry$model
                modelData <- entry$modelData
                outcome_col <- as.character(modelData$info$outcome)[1L]
                te_rmse_rank <- Inf
                tr_rmse_rank <- Inf
                is_flat_reg <- FALSE

                tr_pred_df <- modelData$training$raw$data$pred
                if (!is.null(tr_pred_df) && is.data.frame(tr_pred_df) && all(c("obs", "pred") %in% names(tr_pred_df))) {
                    tr_sids <- if ("rowIndex" %in% names(tr_pred_df)) sprintf("Train_%03d", suppressWarnings(as.integer(tr_pred_df$rowIndex))) else sprintf("Train_%03d", seq_len(nrow(tr_pred_df)))
                    tr_df <- data.frame(
                        SampleId = tr_sids,
                        Observed = suppressWarnings(as.numeric(tr_pred_df$obs)),
                        Predicted = suppressWarnings(as.numeric(tr_pred_df$pred)),
                        Method = method,
                        stringsAsFactors = FALSE
                    )
                    tr_df <- tr_df[is.finite(tr_df$Observed) & is.finite(tr_df$Predicted), , drop = FALSE]
                    if (nrow(tr_df) >= 2L) {
                        m_tr <- compute_regression_summary_metrics(tr_df$Observed, tr_df$Predicted)
                        res.data$regressionMetrics$training[[method]] <- m_tr
                        if (is.finite(m_tr$RMSE)) tr_rmse_rank <- m_tr$RMSE
                        m_tr_row <- data.frame(Method = method, RMSE = m_tr$RMSE, MAE = m_tr$MAE, Rsquared = m_tr$Rsquared, PearsonR = m_tr$PearsonR, SpearmanRho = m_tr$SpearmanRho, stringsAsFactors = FALSE)
                        tr_metrics_rows[[method]] <- m_tr_row
                        tr_all[[method]] <- tr_df
                        struct_reg_tr[[method]] <- list(metrics = m_tr, points = build_reg_struct_points(tr_df))

                        sub_tr <- sprintf("Training CV - RMSE=%.3f, MAE=%.3f, R^2=%.3f, r=%.3f, rho=%.3f", m_tr$RMSE, m_tr$MAE, m_tr$Rsquared, m_tr$PearsonR, m_tr$SpearmanRho)
                        h_op <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_tr_op_", method), algo = "md5", serialize = FALSE)
                        p_op <- tryCatch(plot_regression_obs_pred(tr_df, m_tr_row, paste0("Observed vs. Predicted - ", method), sub_tr, settings, h_op), error = function(e) FALSE)
                        res.data$training$obs_pred[[method]] <- if (!isFALSE(p_op) && file.exists(p_op)) optimizeSVGFile(p_op) else FALSE
                        res.data$training$obs_pred_png[[method]] <- if (!isFALSE(p_op) && file.exists(p_op)) convertSVGtoPNG(p_op) else FALSE

                        h_rs <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_tr_res_", method), algo = "md5", serialize = FALSE)
                        p_rs <- tryCatch(plot_regression_residuals(tr_df, paste0("Residuals vs. Predicted - ", method), sub_tr, settings, h_rs), error = function(e) FALSE)
                        res.data$training$residuals_pred[[method]] <- if (!isFALSE(p_rs) && file.exists(p_rs)) optimizeSVGFile(p_rs) else FALSE
                        res.data$training$residuals_pred_png[[method]] <- if (!isFALSE(p_rs) && file.exists(p_rs)) convertSVGtoPNG(p_rs) else FALSE
                    }
                }

                te_raw_df <- modelData$info$data$testing
                te_obs_raw <- if (!is.null(te_raw_df) && outcome_col %in% names(te_raw_df)) {
                    te_raw_df[[outcome_col]]
                } else NULL
                te_pred_raw <- if (!is.null(modelData$predictions$processed)) modelData$predictions$processed else modelData$predictions$raw$predictions
                if (!is.null(te_obs_raw) && !is.null(te_pred_raw) && length(te_obs_raw) == length(te_pred_raw)) {
                    te_sids <- derive_eval_sample_ids(te_raw_df, length(te_obs_raw))
                    te_df <- data.frame(
                        SampleId = te_sids,
                        Observed = suppressWarnings(as.numeric(te_obs_raw)),
                        Predicted = suppressWarnings(as.numeric(te_pred_raw)),
                        Method = method,
                        stringsAsFactors = FALSE
                    )
                    te_df <- te_df[is.finite(te_df$Observed) & is.finite(te_df$Predicted), , drop = FALSE]
                    if (nrow(te_df) >= 2L) {
                        is_flat_reg <- !(stats::sd(te_df$Predicted, na.rm = TRUE) > 1e-8)
                        m_te <- compute_regression_summary_metrics(te_df$Observed, te_df$Predicted)
                        res.data$regressionMetrics$testing[[method]] <- m_te
                        if (is.finite(m_te$RMSE)) te_rmse_rank <- m_te$RMSE
                        m_te_row <- data.frame(Method = method, RMSE = m_te$RMSE, MAE = m_te$MAE, Rsquared = m_te$Rsquared, PearsonR = m_te$PearsonR, SpearmanRho = m_te$SpearmanRho, stringsAsFactors = FALSE)
                        te_metrics_rows[[method]] <- m_te_row
                        te_all[[method]] <- te_df
                        struct_reg_te[[method]] <- list(metrics = m_te, points = build_reg_struct_points(te_df))

                        sub_te <- sprintf("Testing set - RMSE=%.3f, MAE=%.3f, R^2=%.3f, r=%.3f, rho=%.3f", m_te$RMSE, m_te$MAE, m_te$Rsquared, m_te$PearsonR, m_te$SpearmanRho)
                        h_op <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_te_op_", method), algo = "md5", serialize = FALSE)
                        p_op <- tryCatch(plot_regression_obs_pred(te_df, m_te_row, paste0("Observed vs. Predicted - ", method), sub_te, settings, h_op), error = function(e) FALSE)
                        res.data$testing$obs_pred[[method]] <- if (!isFALSE(p_op) && file.exists(p_op)) optimizeSVGFile(p_op) else FALSE
                        res.data$testing$obs_pred_png[[method]] <- if (!isFALSE(p_op) && file.exists(p_op)) convertSVGtoPNG(p_op) else FALSE

                        h_rs <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_te_res_", method), algo = "md5", serialize = FALSE)
                        p_rs <- tryCatch(plot_regression_residuals(te_df, paste0("Residuals vs. Predicted - ", method), sub_te, settings, h_rs), error = function(e) FALSE)
                        res.data$testing$residuals_pred[[method]] <- if (!isFALSE(p_rs) && file.exists(p_rs)) optimizeSVGFile(p_rs) else FALSE
                        res.data$testing$residuals_pred_png[[method]] <- if (!isFALSE(p_rs) && file.exists(p_rs)) convertSVGtoPNG(p_rs) else FALSE
                    }
                }

                reg_rank_rows[[method]] <- list(
                    id = method,
                    modelID = suppressWarnings(as.integer(model$modelID)[1L]),
                    isFlat = isTRUE(is_flat_reg),
                    primaryMetricName = "RMSE",
                    primaryMetricValue = if (is.finite(te_rmse_rank)) round(te_rmse_rank, 4) else (if (is.finite(tr_rmse_rank)) round(tr_rmse_rank, 4) else NA_real_),
                    teRmse = te_rmse_rank,
                    trRmse = tr_rmse_rank
                )
            }

            if (length(tr_all) >= 1L) {
                tr_comb <- do.call(rbind, tr_all)
                tr_met_comb <- do.call(rbind, tr_metrics_rows)
                h_cmp_op <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_tr_cmp_op"), algo = "md5", serialize = FALSE)
                p_cmp_op <- tryCatch(plot_regression_obs_pred(tr_comb, tr_met_comb, "Observed vs. Predicted (Model Comparison)", "Training Cross-Validation", settings, h_cmp_op), error = function(e) FALSE)
                svg_op <- if (!isFALSE(p_cmp_op) && file.exists(p_cmp_op)) optimizeSVGFile(p_cmp_op) else FALSE
                png_op <- if (!isFALSE(p_cmp_op) && file.exists(p_cmp_op)) convertSVGtoPNG(p_cmp_op) else FALSE
                res.data$training$comparison[["obs_pred"]] <- svg_op
                res.data$training$comparison_png[["obs_pred"]] <- png_op
                res.data$training$comparison[["comparison"]] <- svg_op
                res.data$training$comparison_png[["comparison"]] <- png_op

                h_cmp_rs <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_tr_cmp_res"), algo = "md5", serialize = FALSE)
                p_cmp_rs <- tryCatch(plot_regression_residuals(tr_comb, "Residuals vs. Predicted (Model Comparison)", "Training Cross-Validation", settings, h_cmp_rs), error = function(e) FALSE)
                res.data$training$comparison[["residuals_pred"]] <- if (!isFALSE(p_cmp_rs) && file.exists(p_cmp_rs)) optimizeSVGFile(p_cmp_rs) else FALSE
                res.data$training$comparison_png[["residuals_pred"]] <- if (!isFALSE(p_cmp_rs) && file.exists(p_cmp_rs)) convertSVGtoPNG(p_cmp_rs) else FALSE
            }

            if (length(te_all) >= 1L) {
                te_comb <- do.call(rbind, te_all)
                te_met_comb <- do.call(rbind, te_metrics_rows)
                h_cmp_op <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_te_cmp_op"), algo = "md5", serialize = FALSE)
                p_cmp_op <- tryCatch(plot_regression_obs_pred(te_comb, te_met_comb, "Observed vs. Predicted (Model Comparison)", "Testing Hold-Out Partition", settings, h_cmp_op), error = function(e) FALSE)
                svg_op <- if (!isFALSE(p_cmp_op) && file.exists(p_cmp_op)) optimizeSVGFile(p_cmp_op) else FALSE
                png_op <- if (!isFALSE(p_cmp_op) && file.exists(p_cmp_op)) convertSVGtoPNG(p_cmp_op) else FALSE
                res.data$testing$comparison[["obs_pred"]] <- svg_op
                res.data$testing$comparison_png[["obs_pred"]] <- png_op
                res.data$testing$comparison[["comparison"]] <- svg_op
                res.data$testing$comparison_png[["comparison"]] <- png_op

                h_cmp_rs <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_reg_te_cmp_res"), algo = "md5", serialize = FALSE)
                p_cmp_rs <- tryCatch(plot_regression_residuals(te_comb, "Residuals vs. Predicted (Model Comparison)", "Testing Hold-Out Partition", settings, h_cmp_rs), error = function(e) FALSE)
                res.data$testing$comparison[["residuals_pred"]] <- if (!isFALSE(p_cmp_rs) && file.exists(p_cmp_rs)) optimizeSVGFile(p_cmp_rs) else FALSE
                res.data$testing$comparison_png[["residuals_pred"]] <- if (!isFALSE(p_cmp_rs) && file.exists(p_cmp_rs)) convertSVGtoPNG(p_cmp_rs) else FALSE
            }

            if (length(reg_rank_rows) > 0L) {
                ord_reg <- order(
                    vapply(reg_rank_rows, function(x) isTRUE(x$isFlat), logical(1)),
                    vapply(reg_rank_rows, function(x) if (is.finite(x$teRmse)) x$teRmse else Inf, numeric(1)),
                    vapply(reg_rank_rows, function(x) if (is.finite(x$trRmse)) x$trRmse else Inf, numeric(1))
                )
                ranked_reg <- unname(lapply(reg_rank_rows[ord_reg], function(x) {
                    x$teRmse <- NULL
                    x$trRmse <- NULL
                    x
                }))
            } else {
                ranked_reg <- list()
            }
            res.data$structured <- list(
                mode = "regression",
                rankedModels = ranked_reg,
                partitions = list(
                    testing = struct_reg_te,
                    training = struct_reg_tr
                )
            )

            tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
            saveCachedList(tmp_path, list(res.data = res.data, modelData = last_modelData))
            res.data$saveObjectHash <- substr(basename(tmp_path), 1, nchar(basename(tmp_path)) - 6)
            try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", res.data$saveObjectHash), silent = TRUE)
            final_response <- list(success = TRUE, message = res.data)
            if (exists("atomicSaveRDS", mode = "function")) {
                tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
            }
            return(final_response)
        }

        ## =====================================================================
        ## BRANCH B: TIME-TO-EVENT SURVIVAL DIAGNOSTICS (PURE GGPLOT2 + PATCHWORK)
        ## =====================================================================
        if (identical(raw_mode, "survival")) {
            res.data$training <- list(
                km_curve = list(),
                km_curve_png = list(),
                comparison = list(),
                comparison_png = list()
            )
            res.data$testing <- list(
                km_curve = list(),
                km_curve_png = list(),
                hr_forest = list(),
                hr_forest_png = list(),
                comparison = list(),
                comparison_png = list()
            )
            res.data$survivalMetrics <- list()

            best_te_method <- NULL
            best_te_cidx <- -Inf
            struct_surv_models <- list()
            surv_rank_rows <- list()

            for (entry in loaded_models) {
                method <- entry$method
                model <- entry$model
                modelData <- entry$modelData
                surv_pred <- modelData$predictions$survival

                if (is.null(surv_pred) && exists("computeSurvivalMetrics", mode = "function") && !is.null(modelData$info$survivalMeta)) {
                    surv_pred <- tryCatch({
                        sm_ev <- computeSurvivalMetrics(
                            modelData$training$raw$data,
                            modelData$info$data$training,
                            modelData$info$data$testing,
                            modelData$info$outcome,
                            modelData$info$survivalMeta$timeCol
                        )
                        list(
                            trainCIndex = unname(sm_ev$metrics["TrainCIndex"]),
                            testCIndex = unname(sm_ev$metrics["CIndex"]),
                            logRankPValue = unname(sm_ev$metrics["LogRankPValue"]),
                            hazardRatio = unname(sm_ev$metrics["HazardRatio"]),
                            hrCI = sm_ev$hrCI,
                            riskMedianTrain = sm_ev$riskMedianTrain,
                            train = sm_ev$trainData,
                            test = sm_ev$testData,
                            coefTable = modelData$training$raw$data$coefTable
                        )
                    }, error = function(e) NULL)
                }

                if (is.null(surv_pred)) next

                hr_ci <- surv_pred$hrCI
                hr_lo <- if (!is.null(hr_ci) && "lower95" %in% names(hr_ci)) unname(hr_ci[["lower95"]]) else if (length(hr_ci) >= 1L) unname(hr_ci[[1L]]) else NA_real_
                hr_hi <- if (!is.null(hr_ci) && "upper95" %in% names(hr_ci)) unname(hr_ci[["upper95"]]) else if (length(hr_ci) >= 2L) unname(hr_ci[[2L]]) else NA_real_
                coef_tbl <- surv_pred$coefTable %||% modelData$training$raw$data$coefTable %||% modelData$info$survivalMeta$coefTable

                res.data$survivalMetrics[[method]] <- list(
                    engine = modelData$training$raw$data$engine %||% method,
                    trainCIndex = unname(surv_pred$trainCIndex %||% NA_real_),
                    testCIndex = unname(surv_pred$testCIndex %||% NA_real_),
                    logRankPValue = unname(surv_pred$logRankPValue %||% NA_real_),
                    hazardRatio = unname(surv_pred$hazardRatio %||% NA_real_),
                    hrLower95 = hr_lo,
                    hrUpper95 = hr_hi,
                    riskMedianTrain = unname(surv_pred$riskMedianTrain %||% NA_real_),
                    nActiveFeatures = if (is.data.frame(coef_tbl)) sum(abs(suppressWarnings(as.numeric(coef_tbl$beta))) > 1e-8, na.rm = TRUE) else 0L
                )

                te_cidx <- suppressWarnings(as.numeric(surv_pred$testCIndex %||% NA_real_))
                tr_cidx <- suppressWarnings(as.numeric(surv_pred$trainCIndex %||% NA_real_))
                if (is.null(best_te_method) || (is.finite(te_cidx) && te_cidx > best_te_cidx)) {
                    best_te_method <- method
                    best_te_cidx <- if (is.finite(te_cidx)) te_cidx else -Inf
                }

                struct_surv_models[[method]] <- list(
                    metrics = res.data$survivalMetrics[[method]],
                    testingKm = extract_survival_km_structured(surv_pred$test),
                    trainingKm = extract_survival_km_structured(surv_pred$train),
                    hrForest = extract_survival_hr_structured(coef_tbl)
                )
                surv_rank_rows[[method]] <- list(
                    id = method,
                    modelID = suppressWarnings(as.integer(model$modelID)[1L]),
                    isFlat = isTRUE(is.finite(te_cidx) && abs(te_cidx - 0.5) < 1e-6 && res.data$survivalMetrics[[method]]$nActiveFeatures == 0L),
                    primaryMetricName = "C-index",
                    primaryMetricValue = if (is.finite(te_cidx)) round(te_cidx, 4) else (if (is.finite(tr_cidx)) round(tr_cidx, 4) else NA_real_),
                    teC = if (is.finite(te_cidx)) te_cidx else -Inf,
                    trC = if (is.finite(tr_cidx)) tr_cidx else -Inf
                )

                stats_te <- list(
                    cIndex = surv_pred$testCIndex,
                    logRankPValue = surv_pred$logRankPValue,
                    hazardRatio = surv_pred$hazardRatio,
                    hrLower95 = hr_lo,
                    hrUpper95 = hr_hi,
                    riskMedianTrain = surv_pred$riskMedianTrain
                )
                if (!is.null(surv_pred$test) && is.data.frame(surv_pred$test) && nrow(surv_pred$test) >= 2L) {
                    h_km_te <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_surv_km_te_", method), algo = "md5", serialize = FALSE)
                    p_km_te <- tryCatch(plot_survival_km_with_nar(surv_pred$test, stats_te, paste0("Testing Survival - ", method), settings, h_km_te), error = function(e) FALSE)
                    res.data$testing$km_curve[[method]] <- if (!isFALSE(p_km_te) && file.exists(p_km_te)) optimizeSVGFile(p_km_te) else FALSE
                    res.data$testing$km_curve_png[[method]] <- if (!isFALSE(p_km_te) && file.exists(p_km_te)) convertSVGtoPNG(p_km_te) else FALSE
                } else {
                    res.data$testing$km_curve[[method]] <- FALSE
                    res.data$testing$km_curve_png[[method]] <- FALSE
                }

                stats_tr <- list(
                    cIndex = surv_pred$trainCIndex,
                    logRankPValue = NA_real_,
                    hazardRatio = NA_real_,
                    hrLower95 = NA_real_,
                    hrUpper95 = NA_real_,
                    riskMedianTrain = surv_pred$riskMedianTrain
                )
                if (!is.null(surv_pred$train) && is.data.frame(surv_pred$train) && nrow(surv_pred$train) >= 2L) {
                    h_km_tr <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_surv_km_tr_", method), algo = "md5", serialize = FALSE)
                    p_km_tr <- tryCatch(plot_survival_km_with_nar(surv_pred$train, stats_tr, paste0("Training Survival - ", method), settings, h_km_tr), error = function(e) FALSE)
                    res.data$training$km_curve[[method]] <- if (!isFALSE(p_km_tr) && file.exists(p_km_tr)) optimizeSVGFile(p_km_tr) else FALSE
                    res.data$training$km_curve_png[[method]] <- if (!isFALSE(p_km_tr) && file.exists(p_km_tr)) convertSVGtoPNG(p_km_tr) else FALSE
                } else {
                    res.data$training$km_curve[[method]] <- FALSE
                    res.data$training$km_curve_png[[method]] <- FALSE
                }

                if (!is.null(coef_tbl) && is.data.frame(coef_tbl) && nrow(coef_tbl) >= 1L) {
                    h_hr <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_surv_hr_", method), algo = "md5", serialize = FALSE)
                    p_hr <- tryCatch(plot_survival_hr_forest(coef_tbl, method, paste0("Cox Hazard Ratios - ", method), settings, h_hr), error = function(e) FALSE)
                    res.data$testing$hr_forest[[method]] <- if (!isFALSE(p_hr) && file.exists(p_hr)) optimizeSVGFile(p_hr) else FALSE
                    res.data$testing$hr_forest_png[[method]] <- if (!isFALSE(p_hr) && file.exists(p_hr)) convertSVGtoPNG(p_hr) else FALSE
                } else {
                    res.data$testing$hr_forest[[method]] <- FALSE
                    res.data$testing$hr_forest_png[[method]] <- FALSE
                }
            }

            if (!is.null(best_te_method)) {
                res.data$testing$comparison[["km_curve"]] <- res.data$testing$km_curve[[best_te_method]]
                res.data$testing$comparison_png[["km_curve"]] <- res.data$testing$km_curve_png[[best_te_method]]
                res.data$testing$comparison[["hr_forest"]] <- res.data$testing$hr_forest[[best_te_method]]
                res.data$testing$comparison_png[["hr_forest"]] <- res.data$testing$hr_forest_png[[best_te_method]]
                res.data$testing$comparison[["comparison"]] <- res.data$testing$km_curve[[best_te_method]]
                res.data$testing$comparison_png[["comparison"]] <- res.data$testing$km_curve_png[[best_te_method]]
                res.data$training$comparison[["comparison"]] <- res.data$training$km_curve[[best_te_method]]
                res.data$training$comparison_png[["comparison"]] <- res.data$training$km_curve_png[[best_te_method]]
            }

            if (length(surv_rank_rows) > 0L) {
                ord_surv <- order(
                    vapply(surv_rank_rows, function(x) isTRUE(x$isFlat), logical(1)),
                    -vapply(surv_rank_rows, function(x) x$teC, numeric(1)),
                    -vapply(surv_rank_rows, function(x) x$trC, numeric(1))
                )
                ranked_surv <- unname(lapply(surv_rank_rows[ord_surv], function(x) {
                    x$teC <- NULL
                    x$trC <- NULL
                    x
                }))
            } else {
                ranked_surv <- list()
            }
            res.data$structured <- list(
                mode = "survival",
                rankedModels = ranked_surv,
                models = struct_surv_models
            )

            tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
            saveCachedList(tmp_path, list(res.data = res.data, modelData = last_modelData))
            res.data$saveObjectHash <- substr(basename(tmp_path), 1, nchar(basename(tmp_path)) - 6)
            try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", res.data$saveObjectHash), silent = TRUE)
            final_response <- list(success = TRUE, message = res.data)
            if (exists("atomicSaveRDS", mode = "function")) {
                tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
            }
            return(final_response)
        }

        ## =====================================================================
        ## BRANCH C: CLASSIFICATION (LEGACY ROC + DELONG CI + PR + THRESHOLDS)
        ## =====================================================================
        trainingPredictions <- NULL
        testingPredictions <- NULL
        testingPredictionsHasProb <- FALSE
        testingPredictionsProb <- NULL
        testingPredictionsRaw <- NULL
        outcome_mappings <- NULL
        outcome_mapping_primary <- NULL
        outcome_mapping_secondary <- NULL

        res.data$delongCI <- list(training = list(), testing = list())
        res.data$ciRibbons <- list(enabled = isTRUE(settings$showCiRibbon) || isTRUE(settings$ciRibbon))
        res.data$prCurves <- list(training = list(), testing = list(), comparison = list())
        res.data$thresholdExplorer <- list(training = list(), testing = list())
        res.data$training$pr_curves <- list()
        res.data$training$pr_curves_png <- list()
        res.data$training$pr_comparison <- list()
        res.data$training$pr_comparison_png <- list()
        res.data$testing$pr_curves <- list()
        res.data$testing$pr_curves_png <- list()
        res.data$testing$pr_comparison <- list()
        res.data$testing$pr_comparison_png <- list()

        tr_pr_comp_list <- list()
        te_pr_comp_list <- list()
        struct_cls_tr <- list()
        struct_cls_te <- list()
        tr_primary_roc_objs <- list()
        te_primary_roc_objs <- list()
        cls_rank_rows <- list()

        for(entry in loaded_models) {
            method <- entry$method
            model <- entry$model
            modelData <- entry$modelData

            if (isTRUE(modelData$training$raw$status)) {
                struct_cls_tr[[method]] <- list(rocCurves = list(), calibration = list(), dca = list())
                struct_cls_te[[method]] <- list(rocCurves = list(), calibration = list(), dca = list(), holdoutSamples = list())
                m_is_flat <- FALSE
                m_te_auc <- NA_real_
                m_tr_auc <- NA_real_

                all_mappings <- db.apps.getDatasetResamplesMappings(resampleID)
                if (!is.null(modelData$info$outcome) && "class_column" %in% names(all_mappings)) {
                    outcome_mappings <- all_mappings[as.character(all_mappings$class_column) == as.character(modelData$info$outcome), , drop = FALSE]
                } else {
                    outcome_mappings <- all_mappings
                }
                if (nrow(outcome_mappings) == 0 && !is.null(modelData$info$outcome_mapping)) {
                    outcome_mappings <- modelData$info$outcome_mapping
                }

                selected_ids <- settings$selectedOutcomeOptionsIDs
                selected_ids <- selected_ids[selected_ids != 0]
                if (length(selected_ids) > 0) {
                    outcome_mappings_filtered <- outcome_mappings[outcome_mappings$id %in% selected_ids, , drop = FALSE]
                }else{
                    outcome_mappings_filtered <- outcome_mappings
                }
                if (nrow(outcome_mappings_filtered) == 0) {
                    outcome_mappings_filtered <- outcome_mappings
                }
                outcome_mappings_filtered <- outcome_mappings_filtered[order(outcome_mappings_filtered$id, decreasing = TRUE), , drop = FALSE]

                print(paste0("===> INFO: Selected outcomes: ", length(selected_ids), " Selected models: ", nrow(modelsDetails)))
                print(paste0("===> INFO: Calculating single models comparisons"))

                if(is.null(outcome_mapping_primary) && nrow(outcome_mappings_filtered) > 0){
                    outcome_mapping_primary <- head(outcome_mappings_filtered, n=1)
                    outcome_mappings_excluding_primary <- subset(outcome_mappings, as.character(class_remapped) != as.character(outcome_mapping_primary$class_remapped[1]))
                    outcome_mapping_secondary <- head(outcome_mappings_excluding_primary, n=1)
                }

                primary_orig_lbl <- if (!is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0) as.character(outcome_mapping_primary$class_original[1]) else ""
                primary_remapped_code <- if (!is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0) as.character(outcome_mapping_primary$class_remapped[1]) else ""

                print(paste0("==> INFO: Outcome Primary class: ", outcome_mapping_primary$class_remapped))
                print(paste0("==> INFO: Outcome Secondary class: ", outcome_mapping_secondary$class_remapped))

                if (!is.null(modelData$training$raw$data$pred) && nrow(modelData$training$raw$data$pred) > 0) {
                    tr_pred_df <- modelData$training$raw$data$pred
                    tr_pred_df$method <- method
                    if (is.null(trainingPredictions)) {
                        trainingPredictions <- tr_pred_df
                    } else {
                        trainingPredictions <- dplyr::bind_rows(trainingPredictions, tr_pred_df)
                    }
                }

                if(!is.null(modelData$predictions$raw$predictions) && !is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0){
                    raw_preds <- modelData$predictions$raw$predictions
                    ref_chr <- as.character(modelData$info$data$testing[[modelData$info$outcome]])
                    primary_code <- as.character(outcome_mapping_primary$class_remapped[1])
                    secondary_code <- if (!is.null(outcome_mapping_secondary) && nrow(outcome_mapping_secondary) > 0) as.character(outcome_mapping_secondary$class_remapped[1]) else ""

                    if((is.data.frame(raw_preds) || is.matrix(raw_preds)) && primary_code %in% colnames(raw_preds)){
                        p_vec_check <- suppressWarnings(as.numeric(raw_preds[, primary_code]))
                        p_vec_fin <- p_vec_check[is.finite(p_vec_check)]
                        if (length(p_vec_fin) >= 2L && !(stats::sd(p_vec_fin) > 1e-8)) {
                            m_is_flat <- TRUE
                        }
                        prob_df <- data.frame(
                            referenceData = ref_chr,
                            predictionObject = p_vec_check,
                            method = rep(method, length(ref_chr)),
                            stringsAsFactors = FALSE
                        )
                        testingPredictionsProb <- if (is.null(testingPredictionsProb)) prob_df else dplyr::bind_rows(testingPredictionsProb, prob_df)
                        testingPredictionsHasProb <- TRUE
                    } else {
                        pred_chr <- as.character(raw_preds)
                        if (length(unique(pred_chr[!is.na(pred_chr)])) <= 1L) {
                            m_is_flat <- TRUE
                        }
                        raw_df <- data.frame(
                            referenceData = ref_chr,
                            predictionObject = ifelse(pred_chr == primary_code, primary_code, secondary_code),
                            method = rep(method, length(ref_chr)),
                            stringsAsFactors = FALSE
                        )
                        testingPredictionsRaw <- if (is.null(testingPredictionsRaw)) raw_df else dplyr::bind_rows(testingPredictionsRaw, raw_df)
                    }
                }

                if (!"auc_roc" %in% names(res.data$training)) {
                    res.data$training$auc_roc <- list()
                    res.data$training$auc_roc_png <- list()
                }

                objExists <- safe_access(modelData, "training")
                if(objExists){
                    ## (PLOT 1) TRAINING ROC - SINGLE (One-vs-All):
                    print(paste0("===> INFO: Calculating ROC TRAINING (PLOT 1)"))
                    results <- tryCatch(
                        roc_training_single(modelData, settings, resampleID, outcome_mappings_filtered),
                        error = function(e) { cat("===> WARNING: roc_training_single failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["training"]]$auc_roc[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_training_auc_roc_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_training_single(results$roc_data, results$auc_labels, settings, plot_unique_hash[["training"]]$auc_roc[[method]], method, ci_ribbon_df = results$ci_ribbon_df)

                        res.data$training$auc_roc[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$training$auc_roc_png[[method]] <- convertSVGtoPNG(tmp_path)
                        struct_cls_tr[[method]]$rocCurves <- downsample_roc_points(results$roc_data)
                        if (!is.null(results$delong_ci)) {
                            res.data$delongCI$training[[method]] <- results$delong_ci
                            if (nzchar(primary_orig_lbl) && !is.null(results$delong_ci[[primary_orig_lbl]]$auc)) {
                                m_tr_auc <- suppressWarnings(as.numeric(results$delong_ci[[primary_orig_lbl]]$auc))
                            } else if (length(results$delong_ci) >= 1L && !is.null(results$delong_ci[[1L]]$auc)) {
                                m_tr_auc <- suppressWarnings(as.numeric(results$delong_ci[[1L]]$auc))
                            }
                        }
                        if (!is.null(results$roc_objs) && nzchar(primary_orig_lbl) && inherits(results$roc_objs[[primary_orig_lbl]], "roc")) {
                            tr_primary_roc_objs[[method]] <- results$roc_objs[[primary_orig_lbl]]
                        }
                    }else{
                        res.data$training$auc_roc[[method]] <- FALSE
                        res.data$training$auc_roc_png[[method]] <- FALSE
                    }

                    ## Training PR curves, Threshold Explorer, Calibration & DCA
                    tr_df_m <- modelData$training$raw$data$pred
                    if (!is.null(tr_df_m) && is.data.frame(tr_df_m) && nrow(tr_df_m) > 0L && "obs" %in% names(tr_df_m)) {
                        tr_obs_chr <- as.character(tr_df_m$obs)
                        tr_pr_dfs <- list()
                        tr_pr_lbls <- character(0)
                        tr_prev <- NA_real_
                        res.data$prCurves$training[[method]] <- list()
                        res.data$thresholdExplorer$training[[method]] <- list()

                        for (r_idx in seq_len(nrow(outcome_mappings_filtered))) {
                            c_code <- as.character(outcome_mappings_filtered$class_remapped[r_idx])
                            c_orig <- as.character(outcome_mappings_filtered$class_original[r_idx])
                            if (!(c_code %in% names(tr_df_m))) next
                            probs_c <- suppressWarnings(as.numeric(tr_df_m[[c_code]]))
                            bin_obs <- ifelse(tr_obs_chr == c_code, 1L, 0L)
                            pr_c <- compute_pr_curve_data(bin_obs, probs_c, c_orig)
                            if (!is.null(pr_c)) {
                                tr_pr_dfs[[c_orig]] <- pr_c$curve_df
                                tr_pr_lbls[c_orig] <- sprintf("%s - PR-AUC %.3f", c_orig, pr_c$summary$prAucIntegral)
                                if (is.na(tr_prev)) tr_prev <- pr_c$summary$prevalenceBaseline
                                res.data$prCurves$training[[method]][[c_orig]] <- pr_c$summary
                                if (!is.null(outcome_mapping_primary) && identical(c_code, as.character(outcome_mapping_primary$class_remapped[1L]))) {
                                    cmp_c <- compute_pr_curve_data(bin_obs, probs_c, method)
                                    if (!is.null(cmp_c)) tr_pr_comp_list[[method]] <- cmp_c
                                    if (is.null(tr_primary_roc_objs[[method]])) {
                                        ok_r <- is.finite(probs_c) & !is.na(bin_obs)
                                        if (sum(ok_r) >= 2L && length(unique(bin_obs[ok_r])) >= 2L) {
                                            r_fb <- tryCatch(pROC::roc(response = bin_obs[ok_r], predictor = probs_c[ok_r], levels = c(0L, 1L), direction = "<", quiet = TRUE), error = function(e) NULL)
                                            if (!is.null(r_fb)) tr_primary_roc_objs[[method]] <- r_fb
                                        }
                                    }
                                }
                            }
                            te_c <- compute_threshold_explorer(bin_obs, probs_c)
                            if (!is.null(te_c)) {
                                res.data$thresholdExplorer$training[[method]][[c_orig]] <- te_c
                            }
                            cal_c <- tryCatch(compute_calibration_diagnostics(bin_obs, probs_c), error = function(e) NULL)
                            if (!is.null(cal_c)) {
                                struct_cls_tr[[method]]$calibration[[c_orig]] <- cal_c
                            }
                            dca_c <- tryCatch(compute_decision_curve_analysis(bin_obs, probs_c), error = function(e) NULL)
                            if (!is.null(dca_c)) {
                                struct_cls_tr[[method]]$dca[[c_orig]] <- dca_c
                            }
                        }

                        if (length(tr_pr_dfs) > 0L) {
                            tr_pr_df_all <- do.call(rbind, tr_pr_dfs)
                            plot_unique_hash[["training"]]$pr_curves[[method]] <- digest::digest(paste0(resampleID, "_", args$settings, "_training_pr_", method), algo = "md5", serialize = FALSE)
                            p_pr <- tryCatch(
                                plot_pr_curves(tr_pr_df_all, tr_pr_lbls, tr_prev, paste0("Precision-Recall Curves for ", method), "Training CV - One-vs-All", settings, plot_unique_hash[["training"]]$pr_curves[[method]]),
                                error = function(e) FALSE
                            )
                            res.data$training$pr_curves[[method]] <- if (!isFALSE(p_pr) && file.exists(p_pr)) optimizeSVGFile(p_pr) else FALSE
                            res.data$training$pr_curves_png[[method]] <- if (!isFALSE(p_pr) && file.exists(p_pr)) convertSVGtoPNG(p_pr) else FALSE
                        } else {
                            res.data$training$pr_curves[[method]] <- FALSE
                            res.data$training$pr_curves_png[[method]] <- FALSE
                        }
                    } else {
                        res.data$training$pr_curves[[method]] <- FALSE
                        res.data$training$pr_curves_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_training_single"))
                    res.data$training$auc_roc[[method]] <- FALSE
                    res.data$training$auc_roc_png[[method]] <- FALSE
                    res.data$training$pr_curves[[method]] <- FALSE
                    res.data$training$pr_curves_png[[method]] <- FALSE
                }


                if (!"auc_roc_multiclass" %in% names(res.data$training)) {
                    res.data$training$auc_roc_multiclass <- list()
                    res.data$training$auc_roc_multiclass_png <- list()
                }

                objExists <- safe_access(modelData, "training") && nrow(outcome_mappings) >= 3
                if(objExists){
                    ## (PLOT 2) TRAINING ROC - MULTI (One-vs-One for >= 3 classes):
                    print(paste0("===> INFO: Calculating ROC TRAINING (PLOT 2)"))
                    results <- tryCatch(
                        roc_training_multi(modelData, settings, resampleID, outcome_mappings, selected_classes = unique(as.character(outcome_mappings_filtered$class_remapped))),
                        error = function(e) { cat("===> WARNING: roc_training_multi failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )
                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["training"]]$auc_roc_multiclass[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_training_auc_roc_multiclass_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_training(results$roc_data, settings, plot_unique_hash[["training"]]$auc_roc_multiclass[[method]], method, ci_ribbon_df = results$ci_ribbon_df)

                        res.data$training$auc_roc_multiclass[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$training$auc_roc_multiclass_png[[method]] <- convertSVGtoPNG(tmp_path)
                        if (!is.null(results$delong_ci)) {
                            res.data$delongCI$training[[paste0(method, "_multiclass")]] <- results$delong_ci
                        }
                    }else{
                        res.data$training$auc_roc_multiclass[[method]] <- FALSE
                        res.data$training$auc_roc_multiclass_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_training_multi"))
                    res.data$training$auc_roc_multiclass[[method]] <- FALSE
                    res.data$training$auc_roc_multiclass_png[[method]] <- FALSE
                }


                if (!"auc_roc" %in% names(res.data$testing)) {
                    res.data$testing$auc_roc <- list()
                    res.data$testing$auc_roc_png <- list()
                }

                objExists <- safe_access(modelData, "predictions", "AUROC")
                if(objExists){
                    ## (PLOT 1) TESTING ROC - SINGLE (One-vs-All):
                    print(paste0("===> INFO: Calculating ROC TESTING (PLOT 1)"))
                    results <- tryCatch(
                        roc_testing_single(modelData, settings, resampleID, outcome_mappings_filtered),
                        error = function(e) { cat("===> WARNING: roc_testing_single failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["testing"]]$auc_roc[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_testing_auc_roc_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_testing_single(results$roc_data, results$auc_labels, settings, plot_unique_hash[["testing"]]$auc_roc[[method]], method, ci_ribbon_df = results$ci_ribbon_df)

                        res.data$testing$auc_roc[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$testing$auc_roc_png[[method]] <- convertSVGtoPNG(tmp_path)
                        struct_cls_te[[method]]$rocCurves <- downsample_roc_points(results$roc_data)
                        if (!is.null(results$delong_ci)) {
                            res.data$delongCI$testing[[method]] <- results$delong_ci
                            if (nzchar(primary_orig_lbl) && !is.null(results$delong_ci[[primary_orig_lbl]]$auc)) {
                                m_te_auc <- suppressWarnings(as.numeric(results$delong_ci[[primary_orig_lbl]]$auc))
                            } else if (length(results$delong_ci) >= 1L && !is.null(results$delong_ci[[1L]]$auc)) {
                                m_te_auc <- suppressWarnings(as.numeric(results$delong_ci[[1L]]$auc))
                            }
                        }
                        if (!is.null(results$roc_objs) && nzchar(primary_orig_lbl) && inherits(results$roc_objs[[primary_orig_lbl]], "roc")) {
                            te_primary_roc_objs[[method]] <- results$roc_objs[[primary_orig_lbl]]
                        }
                    }else{
                        res.data$testing$auc_roc[[method]] <- FALSE
                        res.data$testing$auc_roc_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_testing_single"))
                    res.data$testing$auc_roc[[method]] <- FALSE
                    res.data$testing$auc_roc_png[[method]] <- FALSE
                }

                ## Testing PR curves, Threshold Explorer, Calibration, DCA & Per-Sample Holdout Explorer
                raw_preds_te <- modelData$predictions$raw$predictions
                te_obs_raw <- if (!is.null(modelData$info$data$testing) && !is.null(modelData$info$outcome) && modelData$info$outcome %in% names(modelData$info$data$testing)) {
                    as.character(modelData$info$data$testing[[modelData$info$outcome]])
                } else NULL
                if (!is.null(te_obs_raw) && !is.null(raw_preds_te) && (is.data.frame(raw_preds_te) || is.matrix(raw_preds_te))) {
                    te_pr_dfs <- list()
                    te_pr_lbls <- character(0)
                    te_prev <- NA_real_
                    res.data$prCurves$testing[[method]] <- list()
                    res.data$thresholdExplorer$testing[[method]] <- list()

                    for (r_idx in seq_len(nrow(outcome_mappings_filtered))) {
                        c_code <- as.character(outcome_mappings_filtered$class_remapped[r_idx])
                        c_orig <- as.character(outcome_mappings_filtered$class_original[r_idx])
                        if (!(c_code %in% colnames(raw_preds_te))) next
                        probs_c <- suppressWarnings(as.numeric(raw_preds_te[, c_code]))
                        bin_obs <- ifelse(te_obs_raw == c_code, 1L, 0L)
                        pr_c <- compute_pr_curve_data(bin_obs, probs_c, c_orig)
                        if (!is.null(pr_c)) {
                            te_pr_dfs[[c_orig]] <- pr_c$curve_df
                            te_pr_lbls[c_orig] <- sprintf("%s - PR-AUC %.3f", c_orig, pr_c$summary$prAucIntegral)
                            if (is.na(te_prev)) te_prev <- pr_c$summary$prevalenceBaseline
                            res.data$prCurves$testing[[method]][[c_orig]] <- pr_c$summary
                            if (!is.null(outcome_mapping_primary) && identical(c_code, as.character(outcome_mapping_primary$class_remapped[1L]))) {
                                cmp_c <- compute_pr_curve_data(bin_obs, probs_c, method)
                                if (!is.null(cmp_c)) te_pr_comp_list[[method]] <- cmp_c
                                if (is.null(te_primary_roc_objs[[method]])) {
                                    ok_r <- is.finite(probs_c) & !is.na(bin_obs)
                                    if (sum(ok_r) >= 2L && length(unique(bin_obs[ok_r])) >= 2L) {
                                        r_fb <- tryCatch(pROC::roc(response = bin_obs[ok_r], predictor = probs_c[ok_r], levels = c(0L, 1L), direction = "<", quiet = TRUE), error = function(e) NULL)
                                        if (!is.null(r_fb)) te_primary_roc_objs[[method]] <- r_fb
                                    }
                                }
                            }
                        }
                        th_c <- compute_threshold_explorer(bin_obs, probs_c)
                        if (!is.null(th_c)) {
                            res.data$thresholdExplorer$testing[[method]][[c_orig]] <- th_c
                        }
                        cal_c <- tryCatch(compute_calibration_diagnostics(bin_obs, probs_c), error = function(e) NULL)
                        if (!is.null(cal_c)) {
                            struct_cls_te[[method]]$calibration[[c_orig]] <- cal_c
                        }
                        dca_c <- tryCatch(compute_decision_curve_analysis(bin_obs, probs_c), error = function(e) NULL)
                        if (!is.null(dca_c)) {
                            struct_cls_te[[method]]$dca[[c_orig]] <- dca_c
                        }
                    }

                    if (nzchar(primary_remapped_code)) {
                        struct_cls_te[[method]]$holdoutSamples <- tryCatch(
                            extract_holdout_sample_predictions(
                                modelData$info$data$testing,
                                as.character(modelData$info$outcome)[1L],
                                raw_preds_te,
                                outcome_mappings,
                                primary_remapped_code
                            ),
                            error = function(e) list()
                        )
                    }

                    if (length(te_pr_dfs) > 0L) {
                        te_pr_df_all <- do.call(rbind, te_pr_dfs)
                        plot_unique_hash[["testing"]]$pr_curves[[method]] <- digest::digest(paste0(resampleID, "_", args$settings, "_testing_pr_", method), algo = "md5", serialize = FALSE)
                        p_pr <- tryCatch(
                            plot_pr_curves(te_pr_df_all, te_pr_lbls, te_prev, paste0("Precision-Recall Curves for ", method), "Testing set - One-vs-All", settings, plot_unique_hash[["testing"]]$pr_curves[[method]]),
                            error = function(e) FALSE
                        )
                        res.data$testing$pr_curves[[method]] <- if (!isFALSE(p_pr) && file.exists(p_pr)) optimizeSVGFile(p_pr) else FALSE
                        res.data$testing$pr_curves_png[[method]] <- if (!isFALSE(p_pr) && file.exists(p_pr)) convertSVGtoPNG(p_pr) else FALSE
                    } else {
                        res.data$testing$pr_curves[[method]] <- FALSE
                        res.data$testing$pr_curves_png[[method]] <- FALSE
                    }
                } else {
                    res.data$testing$pr_curves[[method]] <- FALSE
                    res.data$testing$pr_curves_png[[method]] <- FALSE
                }

                if (!"auc_roc_multiclass" %in% names(res.data$testing)) {
                    res.data$testing$auc_roc_multiclass <- list()
                    res.data$testing$auc_roc_multiclass_png <- list()
                }

                objExists <- safe_access(modelData, "predictions", "AUROC", "Multiclass", "ROC", "rocs") && nrow(outcome_mappings) >= 3
                if(objExists){
                    ## (PLOT 2) TESTING ROC - MULTI (One-vs-One for >= 3 classes):
                    print(paste0("===> INFO: Calculating ROC TESTING (PLOT 2)"))
                    results <- tryCatch(
                        roc_testing_multi(modelData, settings, resampleID, outcome_mappings, selected_classes = unique(as.character(outcome_mappings_filtered$class_remapped))),
                        error = function(e) { cat("===> WARNING: roc_testing_multi failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["testing"]]$auc_roc_multiclass[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_testing_auc_roc_multiclass_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_testing(results$roc_data, settings, plot_unique_hash[["testing"]]$auc_roc_multiclass[[method]], method, ci_ribbon_df = results$ci_ribbon_df)

                        res.data$testing$auc_roc_multiclass[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$testing$auc_roc_multiclass_png[[method]] <- convertSVGtoPNG(tmp_path)
                        if (!is.null(results$delong_ci)) {
                            res.data$delongCI$testing[[paste0(method, "_multiclass")]] <- results$delong_ci
                        }
                    }else{
                        res.data$testing$auc_roc_multiclass[[method]] <- FALSE
                        res.data$testing$auc_roc_multiclass_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_testing_multi"))
                    res.data$testing$auc_roc_multiclass[[method]] <- FALSE
                    res.data$testing$auc_roc_multiclass_png[[method]] <- FALSE
                }

                cls_rank_rows[[method]] <- list(
                    id = method,
                    modelID = suppressWarnings(as.integer(model$modelID)[1L]),
                    isFlat = isTRUE(m_is_flat),
                    primaryMetricName = "AUROC",
                    primaryMetricValue = if (is.finite(m_te_auc)) round(m_te_auc, 4) else (if (is.finite(m_tr_auc)) round(m_tr_auc, 4) else NA_real_),
                    teAuc = if (is.finite(m_te_auc)) m_te_auc else -Inf,
                    trAuc = if (is.finite(m_tr_auc)) m_tr_auc else -Inf
                )
            }
        }

        print(paste0("===> INFO: Plotting model comparisons"))

        if (!"comparison" %in% names(res.data$training)) {
            res.data$training$comparison <- list()
            res.data$training$comparison_png <- list()
        }

        has_outcome_comparison <- !is.null(outcome_mappings) && nrow(outcome_mappings) >= 2 && !is.null(outcome_mapping_primary)

        if(!is.null(trainingPredictions) && has_outcome_comparison){
            print(paste0("===> INFO: Plotting ROC Training"))
            plot_unique_hash[["training"]]$comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", args$settings, "_training_comparison_comparison_v3"), algo="md5", serialize=F)
            primary_code <- as.character(outcome_mapping_primary$class_remapped[1])

            if (!is.null(trainingPredictions[[primary_code]]) && any(is.finite(suppressWarnings(as.numeric(trainingPredictions[[primary_code]]))))) {
                tr_cmp_ci <- list()
                for (m_cmp in unique(as.character(trainingPredictions$method))) {
                    sub_m <- trainingPredictions[as.character(trainingPredictions$method) == m_cmp, , drop = FALSE]
                    sc_m <- suppressWarnings(as.numeric(sub_m[[primary_code]]))
                    ob_m <- as.integer(as.character(sub_m$obs) == primary_code)
                    ok_m <- is.finite(sc_m) & !is.na(ob_m)
                    if (sum(ok_m) >= 2L && length(unique(ob_m[ok_m])) >= 2L) {
                        r_m <- tryCatch(pROC::roc(response = ob_m[ok_m], predictor = sc_m[ok_m], levels = c(0L, 1L), direction = "<", quiet = TRUE), error = function(e) NULL)
                        if (!is.null(r_m)) tr_cmp_ci[[m_cmp]] <- compute_roc_delong_ci(r_m)
                    }
                }
                if (length(tr_cmp_ci) > 0L) res.data$delongCI$training$comparison <- tr_cmp_ci
            }

            tmp_path <- tryCatch({
                if (!is.null(trainingPredictions[[primary_code]]) && any(is.finite(suppressWarnings(as.numeric(trainingPredictions[[primary_code]]))))) {
                    plot_auc_roc_training_probabilities(trainingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["training"]]$comparison[["comparison"]])
                } else {
                    plot_auc_roc_class_labels(trainingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["training"]]$comparison[["comparison"]])
                }
            }, error = function(e) { cat("===> WARNING: training comparison ROC failed:", conditionMessage(e), "\n"); FALSE })

            if (!isFALSE(tmp_path) && !is.null(tmp_path) && file.exists(tmp_path)) {
                res.data$training$comparison[["comparison"]] <- optimizeSVGFile(tmp_path)
                res.data$training$comparison_png[["comparison"]] <- convertSVGtoPNG(tmp_path)
            } else {
                res.data$training$comparison[["comparison"]] <- FALSE
                res.data$training$comparison_png[["comparison"]] <- FALSE
            }
        }else{
            print(paste0("===> INFO: Skipping: plot_auc_roc_training"))
            res.data$training$comparison[["comparison"]] <- FALSE
            res.data$training$comparison_png[["comparison"]] <- FALSE
        }

        if (length(tr_pr_comp_list) > 0L && !is.null(outcome_mapping_primary)) {
            tr_pr_comb_df <- do.call(rbind, lapply(tr_pr_comp_list, function(x) x$curve_df))
            tr_pr_comb_lbls <- vapply(names(tr_pr_comp_list), function(m) sprintf("%s - PR-AUC %.3f", m, tr_pr_comp_list[[m]]$summary$prAucIntegral), character(1))
            names(tr_pr_comb_lbls) <- names(tr_pr_comp_list)
            tr_pr_prev <- tr_pr_comp_list[[1L]]$summary$prevalenceBaseline
            res.data$prCurves$comparison$training <- lapply(tr_pr_comp_list, function(x) x$summary)

            plot_unique_hash[["training"]]$pr_comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_", args$settings, "_training_pr_comparison"), algo = "md5", serialize = FALSE)
            p_pr_cmp <- tryCatch(
                plot_pr_curves(tr_pr_comb_df, tr_pr_comb_lbls, tr_pr_prev, paste0("PR Curves by Model - Positive class: ", outcome_mapping_primary$class_original[1]), "Training set - Model Comparison", settings, plot_unique_hash[["training"]]$pr_comparison[["comparison"]]),
                error = function(e) FALSE
            )
            res.data$training$pr_comparison[["comparison"]] <- if (!isFALSE(p_pr_cmp) && file.exists(p_pr_cmp)) optimizeSVGFile(p_pr_cmp) else FALSE
            res.data$training$pr_comparison_png[["comparison"]] <- if (!isFALSE(p_pr_cmp) && file.exists(p_pr_cmp)) convertSVGtoPNG(p_pr_cmp) else FALSE
        } else {
            res.data$training$pr_comparison[["comparison"]] <- FALSE
            res.data$training$pr_comparison_png[["comparison"]] <- FALSE
        }

        if (!"comparison" %in% names(res.data$testing)) {
            res.data$testing$comparison <- list()
            res.data$testing$comparison_png <- list()
        }

        testingPredictions <- if (testingPredictionsHasProb) testingPredictionsProb else testingPredictionsRaw

        if(!is.null(testingPredictions) && has_outcome_comparison){
            print(paste0("===> INFO: Plotting ROC Testing"))
            plot_unique_hash[["testing"]]$comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_", args$settings, "_testing_comparison_comparison_v4"), algo="md5", serialize=F)
            primary_code <- as.character(outcome_mapping_primary$class_remapped[1])

            if (testingPredictionsHasProb) {
                te_cmp_ci <- list()
                for (m_cmp in unique(as.character(testingPredictionsProb$method))) {
                    sub_m <- testingPredictionsProb[as.character(testingPredictionsProb$method) == m_cmp, , drop = FALSE]
                    sc_m <- suppressWarnings(as.numeric(sub_m$predictionObject))
                    ob_m <- as.integer(as.character(sub_m$referenceData) == primary_code)
                    ok_m <- is.finite(sc_m) & !is.na(ob_m)
                    if (sum(ok_m) >= 2L && length(unique(ob_m[ok_m])) >= 2L) {
                        r_m <- tryCatch(pROC::roc(response = ob_m[ok_m], predictor = sc_m[ok_m], levels = c(0L, 1L), direction = "<", quiet = TRUE), error = function(e) NULL)
                        if (!is.null(r_m)) {
                            te_cmp_ci[[m_cmp]] <- compute_roc_delong_ci(r_m)
                            if (is.null(te_primary_roc_objs[[m_cmp]])) {
                                te_primary_roc_objs[[m_cmp]] <- r_m
                            }
                        }
                    }
                }
                if (length(te_cmp_ci) > 0L) res.data$delongCI$testing$comparison <- te_cmp_ci
            }

            tmp_path <- tryCatch({
                if (testingPredictionsHasProb) {
                    plot_auc_roc_testing_probabilities(testingPredictionsProb, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["testing"]]$comparison[["comparison"]])
                } else {
                    plot_auc_roc_class_labels(testingPredictionsRaw, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["testing"]]$comparison[["comparison"]])
                }
            }, error = function(e) { cat("===> WARNING: testing comparison ROC failed:", conditionMessage(e), "\n"); FALSE })

            if (!isFALSE(tmp_path) && !is.null(tmp_path) && file.exists(tmp_path)) {
                res.data$testing$comparison[["comparison"]] <- optimizeSVGFile(tmp_path)
                res.data$testing$comparison_png[["comparison"]] <- convertSVGtoPNG(tmp_path)
            } else {
                res.data$testing$comparison[["comparison"]] <- FALSE
                res.data$testing$comparison_png[["comparison"]] <- FALSE
            }
        }else{
            print(paste0("===> INFO: Skipping: plot_auc_roc_testing"))
            res.data$testing$comparison[["comparison"]] <- FALSE
            res.data$testing$comparison_png[["comparison"]] <- FALSE
        }

        if (length(te_pr_comp_list) > 0L && !is.null(outcome_mapping_primary)) {
            te_pr_comb_df <- do.call(rbind, lapply(te_pr_comp_list, function(x) x$curve_df))
            te_pr_comb_lbls <- vapply(names(te_pr_comp_list), function(m) sprintf("%s - PR-AUC %.3f", m, te_pr_comp_list[[m]]$summary$prAucIntegral), character(1))
            names(te_pr_comb_lbls) <- names(te_pr_comp_list)
            te_pr_prev <- te_pr_comp_list[[1L]]$summary$prevalenceBaseline
            res.data$prCurves$comparison$testing <- lapply(te_pr_comp_list, function(x) x$summary)

            plot_unique_hash[["testing"]]$pr_comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_", args$settings, "_testing_pr_comparison"), algo = "md5", serialize = FALSE)
            p_pr_cmp <- tryCatch(
                plot_pr_curves(te_pr_comb_df, te_pr_comb_lbls, te_pr_prev, paste0("PR Curves by Model - Positive class: ", outcome_mapping_primary$class_original[1]), "Testing set - Model Comparison", settings, plot_unique_hash[["testing"]]$pr_comparison[["comparison"]]),
                error = function(e) FALSE
            )
            res.data$testing$pr_comparison[["comparison"]] <- if (!isFALSE(p_pr_cmp) && file.exists(p_pr_cmp)) optimizeSVGFile(p_pr_cmp) else FALSE
            res.data$testing$pr_comparison_png[["comparison"]] <- if (!isFALSE(p_pr_cmp) && file.exists(p_pr_cmp)) convertSVGtoPNG(p_pr_cmp) else FALSE
        } else {
            res.data$testing$pr_comparison[["comparison"]] <- FALSE
            res.data$testing$pr_comparison_png[["comparison"]] <- FALSE
        }

        if (length(cls_rank_rows) > 0L) {
            ord_cls <- order(
                vapply(cls_rank_rows, function(x) isTRUE(x$isFlat), logical(1)),
                -vapply(cls_rank_rows, function(x) x$teAuc, numeric(1)),
                -vapply(cls_rank_rows, function(x) x$trAuc, numeric(1))
            )
            ranked_cls <- unname(lapply(cls_rank_rows[ord_cls], function(x) {
                x$teAuc <- NULL
                x$trAuc <- NULL
                x
            }))
        } else {
            ranked_cls <- list()
        }

        res.data$structured <- list(
            mode = "classification",
            isBinary = isTRUE(!is.null(outcome_mappings) && nrow(outcome_mappings) == 2L),
            primaryClass = if (!is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0L) as.character(outcome_mapping_primary$class_original[1L]) else "",
            primaryClassCode = if (!is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0L) as.character(outcome_mapping_primary$class_remapped[1L]) else "",
            classes = if (!is.null(outcome_mappings) && nrow(outcome_mappings) > 0L) as.character(outcome_mappings$class_original) else character(0),
            rankedModels = ranked_cls,
            pairwiseDeLong = list(
                testing = tryCatch(compute_pairwise_delong_matrix(te_primary_roc_objs), error = function(e) list(models = character(0), pairs = list())),
                training = tryCatch(compute_pairwise_delong_matrix(tr_primary_roc_objs), error = function(e) list(models = character(0), pairs = list()))
            ),
            partitions = list(
                testing = struct_cls_te,
                training = struct_cls_tr
            )
        )

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            res.data = res.data,
            modelData = last_modelData
        )
        saveCachedList(tmp_path, processingData)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)
        try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", res.data$saveObjectHash), silent = TRUE)

        final_response <- list(success = TRUE, message = res.data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        return(final_response)
        }

        return(pandora_with_cache_lock(paste0("model_summary_mc:", plot_unique_hash[["saveObjectHash"]]), run_ms_mc_cold()))
    }
)
