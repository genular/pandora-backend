#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @GET /plots/summary/render-plot
pandora$handle$plots$summary$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        data <- list(boxplot = NULL,  boxplot_png = NULL, info = list(summary = NULL, differences = NULL))


        plotUniqueHash <- ""

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
            plotUniqueHash <- paste0(plotUniqueHash, resampleID)
        }
        modelsIDs <- NULL
        if("modelsIDs" %in% names(args)){
            modelsIDs <- jsonlite::fromJSON(args$modelsIDs)
            plotUniqueHash <- paste0(plotUniqueHash, args$modelsIDs)
        }

        plotUniqueHash <-  digest::digest(plotUniqueHash, algo="md5", serialize=F)

        print(paste0("==> INFO: Training Summery - modelIDs: ", paste(modelsIDs, collapse = ", ")))

        ## 1st - Get all saved models for selected IDs
        modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0) {
            return(list(success = FALSE, message = data))
        }

        modelsResampleData = list()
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
                modelsResampleData[[key_name]] = modelData$training$raw$data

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

            tmp_path <- tempfile(pattern = "file", tmpdir = tempdir(), fileext = ".svg")
            tempdir(check = TRUE)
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

        return (list(success = TRUE, message = data))
    }
)


