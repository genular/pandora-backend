#' @get /plots/correlation/renderOptions
pandora$handle$plots$correlation$renderOptions <- expression(
    function(req = NULL, res = NULL, ...){
        data <- list()

        data$correlation_method <- eval(formals(cor)$method)
        data$na_action <- c(
                            "everything",
                            "all.obs",
                            "complete.obs",
                            "na.or.complete",
                            "pairwise.complete.obs"
                        )
        ## Only if confidence interval is not selected
        data$plot_method <- c("mixed", eval(formals(corrplot)$method))
        data$plot_method_mixed = list()
        data$plot_method_mixed$lower_method <- eval(formals(corrplot)$method)
        data$plot_method_mixed$upper_method <- eval(formals(corrplot)$method)

        data$plot_type <- eval(formals(corrplot)$type)
        data$reorder_correlation <- eval(formals(corrplot)$order)
        data$reorder_correlation_hclust = list()
        data$reorder_correlation_hclust$method <- eval(formals(corrplot)$hclust.method)
        data$reorder_correlation_hclust$number_of_rectangles <- 3

        data$text_size <- list(value = 0.4, min = 0.2, max = 3, step = 0.2)

        data$significance = list()
        data$significance$level <- list(value = 0.05, min = 0, max = 1, step = 0.05)
        data$significance$insignificant_action <- eval(formals(corrplot)$insig)

        data$confidence = list()
        data$confidence$ploting_method <- eval(formals(corrplot)$plotCI)[-1]
        data$confidence$level <- list(value = 0.95, min = 0, max = 1, step = 0.05)

        return(list(
            status = "success",
            data = data
        ))
    }
)

#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/correlation/renderPlot
pandora$handle$plots$correlation$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        results <- list(status = FALSE, data = NULL, image = NULL, image_png = NULL)

        plotUniqueHash <- ""

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
            plotUniqueHash <- paste0(plotUniqueHash, resampleID)
        }
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(status = FALSE, image = NULL, image_png = NULL, message = "Forbidden"))
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
            plotUniqueHash <- paste0(plotUniqueHash, args$settings)
        }

        plotUniqueHash <-  digest::digest(plotUniqueHash, algo="md5", serialize=F)

        tmp_dir <- get_plots_cache_dir()
        cachedFiles <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", plotUniqueHash, ".*\\.svg$"))
        cachedFiles <- cachedFiles[!grepl("\\.tmp\\.", basename(cachedFiles))]
        ## Check if some files were found in cache dir that match our unique hash
        if (length(cachedFiles) > 0L) {
            best_idx <- if (length(cachedFiles) > 1L) which.max(as.numeric(file.info(cachedFiles)$mtime)) else 1L
            if (length(best_idx) == 0L || is.na(best_idx)) best_idx <- 1L
            cachedFile <- cachedFiles[best_idx]
            fsize <- if (file.exists(cachedFile)) file.info(cachedFile)$size else NA_real_
            cachedFile_png <- sub("\\.svg$", ".png", cachedFile, ignore.case = TRUE)
            png_size <- if (file.exists(cachedFile_png)) file.info(cachedFile_png)$size else NA_real_
            if (!is.na(fsize) && fsize > 0 && fsize <= 100 * 1024^2 && !is.na(png_size) && png_size > 0 && png_size <= 100 * 1024^2) {
                results$status <- TRUE
                results$image <- as.character(RCurl::base64Encode(readBin(cachedFile, "raw", n = fsize), "txt"))
                results$image_png <- as.character(RCurl::base64Encode(readBin(cachedFile_png, "raw", n = png_size), "txt"))
                return(list(status = results$status, image = results$image, image_png = results$image_png))
            }
        }

        ## 1st - Get JOB and his Info from database
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }
        if(!is.null(resampleDetails[[1]]$resampleChildID)){
            print(paste0("===> Detected shadow re-sample: ",resampleID," switching to child one: ", resampleDetails[[1]]$resampleChildID))
            resampleDetails <- db.apps.getFeatureSetData(resampleDetails[[1]]$resampleChildID)
            if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
                return(list(status = FALSE, image = NULL, image_png = NULL))
            }
        }

        resamplePath <- downloadDataset(resampleDetails[[1]]$remotePathMain)
        if (isFALSE(resamplePath) || is.na(resamplePath)) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }

        dataset <- loadDataFromFileSystem(resamplePath)
        
        ## Remove all columns except selected numeric features (preserve data.frame with drop = FALSE)
        dataset <- dataset[, names(dataset) %in% c(resampleDetails[[1]]$features$remapped), drop = FALSE]
        num_mask <- vapply(dataset, is.numeric, logical(1))
        dataset <- dataset[, num_mask, drop = FALSE]
        if (ncol(dataset) < 2L) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }

        names(dataset) <- plyr::mapvalues(names(dataset), from = resampleDetails[[1]]$features$remapped, to = resampleDetails[[1]]$features$original, warn_missing = FALSE)

        cor_method <- if (!is.null(settings$correlation_method) && nzchar(settings$correlation_method)) settings$correlation_method else "pearson"
        na_action <- if (!is.null(settings$na_action) && nzchar(settings$na_action)) settings$na_action else "pairwise.complete.obs"
        sig_enabled <- isTRUE(settings$significance$enable)
        adj_p_enabled <- isTRUE(settings$significance$adjust_p_value)
        ci_enabled <- isTRUE(settings$confidence$enable)
        conf_lvl <- if (!is.null(settings$confidence$level$value)) as.numeric(settings$confidence$level$value) else 0.95

        data <- stats::cor(dataset, use = na_action, method = cor_method)

        p.mat <- NULL
        if (sig_enabled || ci_enabled) {
            # Pass RAW numeric observations (never the correlation matrix!) with matching method
            p.mat <- corTest(dataset, conf.level = conf_lvl, method = cor_method)
            if (sig_enabled && adj_p_enabled) {
                # Adjust ONLY the unique upper-triangular pairs (not duplicates or diagonal)
                p.mat[[1]] <- adjustCorPMatrix(p.mat[[1]], method = "BH")
            }
        }

        has_valid_ci <- !is.null(p.mat) && any(is.finite(p.mat[[2]][upper.tri(p.mat[[2]])]))
        plot_order <- if (identical(settings$reorder_correlation, "manual")) "original" else settings$reorder_correlation
        n_rect <- suppressWarnings(as.integer(settings$reorder_correlation_hclust$number_of_rectangles))
        safe_addrect <- if (identical(plot_order, "hclust") && !is.na(n_rect) && n_rect >= 1L) min(n_rect, ncol(data)) else NULL

        use_mixed <- !(ci_enabled && has_valid_ci) && identical(settings$plot_method, "mixed")
        plot_fn <- if (use_mixed) corrplot::corrplot.mixed else corrplot::corrplot
        colors_num <- max(3L, as.integer(max(ncol(data), nrow(data)) * 5))
        cor_palette <- grDevices::colorRampPalette(rev(RColorBrewer::brewer.pal(11, "RdBu")))(colors_num)

        if (use_mixed) {
            lower_m <- if (!is.null(settings$plot_method_mixed$lower_method) && nzchar(settings$plot_method_mixed$lower_method)) {
                settings$plot_method_mixed$lower_method
            } else {
                "number"
            }
            upper_m <- if (!is.null(settings$plot_method_mixed$upper_method) && nzchar(settings$plot_method_mixed$upper_method)) {
                settings$plot_method_mixed$upper_method
            } else {
                "circle"
            }
            input_args <- list(
                corr = data,
                lower = lower_m,
                upper = upper_m,
                lower.col = cor_palette,
                upper.col = cor_palette,
                number.cex = 7 / ncol(dataset),
                tl.cex = settings$text_size$value,
                cl.cex = settings$text_size$value,
                mar = c(0, 0, 1, 0),
                order = plot_order,
                hclust.method = settings$reorder_correlation_hclust$method,
                sig.level = if (sig_enabled) settings$significance$level$value else 0.05,
                insig = if (sig_enabled) settings$significance$insignificant_action else "pch",
                p.mat = if (sig_enabled) p.mat[[1]] else NULL,
                plotCI = "n",
                tl.col = "black",
                addgrid.col = "transparent"
            )
            if (!is.null(safe_addrect)) {
                input_args$addrect <- safe_addrect
            }
        } else {
            base_args <- list(
                data,
                number.cex = 7 / ncol(dataset),
                tl.cex = settings$text_size$value,
                cl.cex = settings$text_size$value,
                mar = c(0, 0, 1, 0),
                order = plot_order,
                hclust.method = settings$reorder_correlation_hclust$method,
                addrect = safe_addrect,
                is.corr = TRUE,
                sig.level = if (sig_enabled) settings$significance$level$value else 0.05,
                insig = if (sig_enabled) settings$significance$insignificant_action else "pch",
                p.mat = if (sig_enabled) p.mat[[1]] else NULL,
                lowCI.mat = if (ci_enabled && has_valid_ci) p.mat[[2]] else NULL,
                uppCI.mat = if (ci_enabled && has_valid_ci) p.mat[[3]] else NULL,
                plotCI = if (ci_enabled && has_valid_ci) settings$confidence$ploting_method else "n",
                tl.col = "black",
                addgrid.col = "transparent",
                col = cor_palette
            )
            if (ci_enabled && has_valid_ci) {
                input_args <- c(list(type = settings$plot_type), base_args)
            } else {
                input_args <- c(list(method = settings$plot_method, type = settings$plot_type), base_args)
            }
        }

        tmp_path <- tempfile(pattern = plotUniqueHash, tmpdir = get_plots_cache_dir(), fileext = ".svg")
        svg(tmp_path, width = 8, height = 8, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
        on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)

        process.execution <- tryCatch(
            garbage <- R.utils::captureOutput(
                results$data <- R.utils::withTimeout(do.call(plot_fn, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
            ),
            error = function(e) { return(e) }
        )
        grDevices::dev.off()

        if (inherits(process.execution, "error") || !file.exists(tmp_path)) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }

        results$image <- optimizeSVGFile(tmp_path)
        results$image_png <- convertSVGtoPNG(tmp_path)
        results$status <- !isFALSE(results$image)

        return(list(status = results$status, image = results$image, image_png = results$image_png))
    }
)
