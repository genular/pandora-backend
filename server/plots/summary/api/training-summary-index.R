#* Plot out training summary across multiple models (classification, regression, survival)
#' @GET /plots/summary/render-plot
pandora$handle$plots$summary$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        data <- list(boxplot = NULL,  boxplot_png = NULL, info = list(summary = NULL, differences = NULL))


        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }
        modelsIDs <- NULL
        if("modelsIDs" %in% names(args)){
            modelsIDs <- jsonlite::fromJSON(args$modelsIDs)
        }

        force_refresh <- isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")

        norm_model_ids <- paste(sort(suppressWarnings(as.integer(unlist(modelsIDs)))), collapse = ",")
        plotUniqueHash <- digest::digest(paste0(resampleID, "_", norm_model_ids, "_v2"), algo = "md5", serialize = FALSE)

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        resp_cache_path <- file.path(cache_dir, paste0("training_summary_resp_v2_", plotUniqueHash, ".rds"))
        if (isTRUE(force_refresh)) {
            if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
        } else if (file.exists(resp_cache_path)) {
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                print("==> Serving training summary response from cache")
                return(resp_check)
            }
        }

        print(paste0("==> INFO: Training Summary - modelIDs: ", paste(modelsIDs, collapse = ", ")))

        ## 1st - Get all saved models for selected IDs
        modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0) {
            return(list(success = FALSE, message = data))
        }

        modelsResampleData <- list()
        modelsFullData <- list()
        modelPredictionData <- NULL

        for(i in seq_len(nrow(modelsDetails))) {
            model <- modelsDetails[i,]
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

                if (!is.null(modelData$training$raw$data$pred) && nrow(modelData$training$raw$data$pred) > 0) {
                    pred_tmp <- modelData$training$raw$data$pred
                    pred_tmp$method <- key_name
                    if(is.null(modelPredictionData)){
                        modelPredictionData <- pred_tmp
                    }else{
                        modelPredictionData <- dplyr::bind_rows(modelPredictionData, pred_tmp)
                    }
                }
            }
        }

        print("===> modelsResampleData")

        is_survival_set <- length(modelsResampleData) > 0L && any(vapply(modelsResampleData, function(x) is.list(x) && isTRUE(x$isSurvival), logical(1)))

        if (is_survival_set && length(modelsResampleData) >= 1L) {
            surv_rows <- do.call(rbind, lapply(names(modelsFullData), function(m_key) {
                md <- modelsFullData[[m_key]]
                sp <- md$predictions$survival
                tr_c <- if (!is.null(sp$trainCIndex)) suppressWarnings(as.numeric(sp$trainCIndex))
                    else if (!is.null(md$training$raw$data$trainPerf$TrainCIndex)) suppressWarnings(as.numeric(md$training$raw$data$trainPerf$TrainCIndex[1L]))
                    else NA_real_
                te_c <- if (!is.null(sp$testCIndex)) suppressWarnings(as.numeric(sp$testCIndex)) else NA_real_
                lr_p <- if (!is.null(sp$logRankPValue)) suppressWarnings(as.numeric(sp$logRankPValue)) else NA_real_
                hr_v <- if (!is.null(sp$hazardRatio)) suppressWarnings(as.numeric(sp$hazardRatio)) else NA_real_
                data.frame(
                    Model = m_key,
                    Engine = as.character(md$training$raw$data$engine %||% m_key)[1L],
                    TrainCIndex = tr_c,
                    TestCIndex = te_c,
                    LogRankPValue = lr_p,
                    HazardRatio = hr_v,
                    stringsAsFactors = FALSE
                )
            }))

            long_df <- rbind(
                data.frame(Model = surv_rows$Model, Partition = "Training C-index", Value = surv_rows$TrainCIndex, stringsAsFactors = FALSE),
                data.frame(Model = surv_rows$Model, Partition = "Testing C-index", Value = surv_rows$TestCIndex, stringsAsFactors = FALSE)
            )
            long_df <- long_df[is.finite(long_df$Value), , drop = FALSE]

            if (nrow(long_df) > 0L) {
                ord_tbl <- aggregate(Value ~ Model, data = long_df, FUN = function(z) max(z, na.rm = TRUE))
                ord_tbl <- ord_tbl[order(ord_tbl$Value), , drop = FALSE]
                long_df$Model <- factor(long_df$Model, levels = ord_tbl$Model)

                tmp_path <- tempfile(pattern = plotUniqueHash, tmpdir = cache_dir, fileext = ".svg")
                svg_h <- max(4.5, min(14, 0.55 * length(unique(long_df$Model)) + 2.5))
                svg(tmp_path, width = 9.5, height = svg_h, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
                on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)

                p_surv <- ggplot(long_df, aes(x = Model, y = Value, fill = Partition)) +
                    geom_col(position = position_dodge(width = 0.72), width = 0.62, color = "#1f2937", linewidth = 0.3) +
                    geom_hline(yintercept = 0.5, linetype = "dashed", color = "#64748b", linewidth = 0.7) +
                    coord_flip() +
                    scale_fill_manual(values = c("Training C-index" = "#2563eb", "Testing C-index" = "#0f766e")) +
                    scale_y_continuous(limits = c(0, 1)) +
                    labs(
                        title = "Survival Model Concordance (C-index) Comparison",
                        x = NULL,
                        y = "Harrell's C-index",
                        fill = "Partition"
                    ) +
                    theme_minimal(base_size = 12) +
                    theme(legend.position = "bottom", legend.title = element_text(face = "bold"))
                print(p_surv)
                grDevices::dev.off()

                data$boxplot <- optimizeSVGFile(tmp_path)
                data$boxplot_png <- convertSVGtoPNG(tmp_path)
            }

            summary_lines <- c(
                "Survival Models Summary (Harrell's C-index, Log-Rank p, Hazard Ratio)",
                paste(rep("-", 72), collapse = ""),
                sprintf("%-18s %-16s %-10s %-10s %-12s %-10s", "Model", "Engine", "TrainCIdx", "TestCIdx", "LogRankP", "HR")
            )
            for (r_i in seq_len(nrow(surv_rows))) {
                summary_lines <- c(summary_lines, sprintf(
                    "%-18s %-16s %-10.4f %-10.4f %-12.4g %-10.3f",
                    surv_rows$Model[r_i],
                    surv_rows$Engine[r_i],
                    surv_rows$TrainCIndex[r_i],
                    surv_rows$TestCIndex[r_i],
                    surv_rows$LogRankPValue[r_i],
                    surv_rows$HazardRatio[r_i]
                ))
            }
            data$info$summary <- toString(RCurl::base64Encode(paste(summary_lines, collapse = "\n"), "txt"))
            data$info$differences <- FALSE

            final_response <- list(success = TRUE, message = data)
            if (exists("atomicSaveRDS", mode = "function")) {
                tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
            }
            return(final_response)
        }

        if(length(modelsResampleData) > 1){
            resamps <- tryCatch(caret::resamples(modelsResampleData), error = function(e) {
                cat("===> WARNING: caret::resamples failed:", conditionMessage(e), "\n")
                NULL
            })
            if (is.null(resamps)) {
                return(list(success = FALSE, message = data))
            }

            ## 1. BOX PLOT
            plotData <- reshape2::melt(resamps$values, id.vars = "Resample")
            tmp <- strsplit(as.character(plotData$variable), "~", fixed = TRUE)
            plotData$Model <- unlist(lapply(tmp, function(x) x[1]))
            plotData$Metric <- unlist(lapply(tmp, function(x) x[2]))
            plotData <- base::subset(plotData, Model %in% resamps$models & Metric  %in% resamps$metric)

            avPerf <- plyr::ddply(subset(plotData, Metric == resamps$metric[1]),plyr::.(Model),function(x) c(Median = median(x$value, na.rm = TRUE)))
            avPerf <- avPerf[order(avPerf$Median),]
            plotData$Model <- factor(as.character(plotData$Model),
                                     levels = avPerf$Model)


            n_metrics <- max(1L, length(unique(plotData$Metric)))
            n_models <- max(1L, length(unique(plotData$Model)))
            n_cols <- if (n_metrics <= 2L) n_metrics else if (n_metrics <= 6L) 2L else 3L
            n_rows <- ceiling(n_metrics / n_cols)
            svg_width <- min(16, max(9, n_cols * 4.5 + 1.5))
            svg_height <- min(18, max(5.5, n_rows * max(2.6, 0.45 * n_models + 1.4) + 1.4))

            tmp_path <- tempfile(pattern = plotUniqueHash, tmpdir = cache_dir, fileext = ".svg")
            svg(tmp_path, width = svg_width, height = svg_height, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
            on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)

                plot <- ggplot(plotData, aes(x = Model, y = value, fill = Model)) +
                            geom_boxplot(position = position_dodge(1), colour = "#1f2937", linewidth = 0.35, width = 0.65, outlier.size = 1.4, na.rm = TRUE) +
                            coord_flip() +
                            facet_wrap(~Metric, ncol = n_cols, scales = "free") +
                            labs(x = NULL, y = "Resample Score", fill = "Model") +
                            theme_minimal(base_size = 12) +
                            theme(
                                legend.position = "bottom",
                                legend.title = element_text(face = "bold"),
                                strip.text = element_text(face = "bold", size = rel(1.0)),
                                axis.text.y = element_text(size = rel(0.95)),
                                axis.text.x = element_text(size = rel(0.88)),
                                panel.spacing = unit(0.8, "lines"),
                                plot.margin = margin(12, 20, 12, 12, "pt")
                            ) +
                            guides(fill = guide_legend(nrow = ceiling(n_models / 6), byrow = TRUE))
                print(plot)
            grDevices::dev.off()

            data$boxplot <- optimizeSVGFile(tmp_path)
            data$boxplot_png <- convertSVGtoPNG(tmp_path)

            ## 2. SUMMARY
            data$info$summary <- R.utils::captureOutput(summary(resamps))
            data$info$summary <- paste(data$info$summary, collapse="\n")
            data$info$summary <- toString(RCurl::base64Encode(data$info$summary, "txt"))


            unique_pred_levels <- if (!is.null(modelPredictionData)) {
                unique(c(as.character(modelPredictionData$pred), as.character(modelPredictionData$obs)))
            } else {
                character(0)
            }
            unique_pred_levels <- unique_pred_levels[!is.na(unique_pred_levels)]

            if(length(unique_pred_levels) <= 2){
                diff_out <- tryCatch(R.utils::captureOutput(summary(diff(resamps))), error = function(e) NULL)
                if (!is.null(diff_out)) {
                    data$info$differences <- toString(RCurl::base64Encode(paste(diff_out, collapse = "\n"), "txt"))
                } else {
                    data$info$differences <- FALSE
                }
            }else{
                data$info$differences <- FALSE
            }
        }

        final_response <- list(success = TRUE, message = data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        return(final_response)
    }
)
