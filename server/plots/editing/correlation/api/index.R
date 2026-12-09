#' @get /plots/correlation/renderOptions
pandora$handle$plots$editing$correlation$renderOptions <- expression(
    function(){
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
pandora$handle$plots$editing$correlation$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        response_data <- list(
            correlation_plot = NULL, correlation_plot_png = NULL, 
            saveObjectHash = NULL
        )


        selectedFileID <- 0
        if("selectedFileID" %in% names(args)){
            selectedFileID <- as.numeric(args$selectedFileID)
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }

        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        }

        if(is_var_empty(settings$cutOffColumnSize) == TRUE){
            settings$cutOffColumnSize = 100
        }

        if(is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)){
            settings$preProcessDataset = NULL
        } else {
            pp <- as.character(unlist(settings$preProcessDataset))
            pp <- pp[!is.na(pp) & nzchar(trimws(pp))]
            settings$preProcessDataset <- if (length(pp) > 0L) pp else NULL
        }

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        ## 1st - Get JOB and his Info from database (include file identity in cache key)
        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")

        plot_unique_hash <- list(
            correlation_plot = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_correlation_plot_v2"), algo = "md5", serialize = FALSE),
            saveObjectHash = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_correlation_render_plot_v2"), algo = "md5", serialize = FALSE)
        )

        if (isTRUE(force_refresh)) {
            tmp_dir_clean <- resolve_plots_cache_dir()
            for (h_val in unlist(plot_unique_hash)) {
                old_files <- list.files(tmp_dir_clean, full.names = TRUE, pattern = paste0("^", h_val))
                if (length(old_files) > 0L) invisible(unlink(old_files))
            }
        } else {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 3)
            if (is.list(resp_check)) {
                print("==> Serving request response from cache")
                return(resp_check)
            }
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }


        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply (fileHeader$header$formatted, data.frame)
        fileHeader <- subset (fileHeader, select = -c(.id))

        fileHeader <- fileHeader %>% mutate(unique_count = as.numeric(unique_count)) %>% mutate(position = as.numeric(position))
        fileHeader$remapped = as.character(fileHeader$remapped)
        fileHeader$original = as.character(fileHeader$original)

        dataset <- loadDataFromFileSystem(selectedFilePath)

        if(is_null(settings$selectedColumns)) {
            cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
            selectedColumns <- fileHeader %>%
                arrange(desc(unique_count), position) %>%
                slice_head(n = cutoff_n) %>%
                arrange(position) %>%
                select(remapped)
            settings$selectedColumns <- selectedColumns$remapped
        }

        ## Remove all columns except selected features
        keep_cols <- intersect(as.character(settings$selectedColumns), names(dataset))
        dataset <- dataset[, keep_cols, drop = FALSE]

        remapping_header <- fileHeader %>%
                            filter(remapped %in% keep_cols) %>%
                            select(remapped, original)

        ## Rename remapped columns to original ones (dplyr::rename_ is defunct in dplyr 1.2+)
        if (nrow(remapping_header) > 0L) {
            names(dataset) <- plyr::mapvalues(
                names(dataset),
                from = as.character(remapping_header$remapped),
                to = as.character(remapping_header$original),
                warn_missing = FALSE
            )
            names(dataset) <- make.unique(names(dataset))
        }

        dataset_filtered <- dataset
        print(paste("==> Selected Columns 4: ", length(settings$selectedColumns), " Dataset columns:", ncol(dataset_filtered)))
        if(!is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L){
            print(paste0("=====> Preprocessing dataset: ", paste(settings$preProcessDataset, collapse = ", ")))

            preProcessMapping <- preProcessResample(dataset_filtered, 
                settings$preProcessDataset, 
                NULL, 
                NULL)

            dataset_filtered <- preProcessMapping$datasetData

            print(paste("==> Selected Columns 4.1: ", length(settings$selectedColumns), " Dataset columns: ", ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))
        }

        print("==> Selected Columns 4.2: Dropping all non numeric columns")
        num_mask <- vapply(dataset_filtered, is.numeric, logical(1))
        numeric_columns <- colnames(dataset_filtered)[num_mask]
        dropped_columns <- setdiff(colnames(dataset_filtered), numeric_columns)
        if (length(dropped_columns) > 0L) {
            print(paste("==> Dropping non numeric columns: ", paste(dropped_columns, collapse = ", ")))
        }
        dataset_filtered <- dataset_filtered[, numeric_columns, drop = FALSE]

        ### DEFINE ALL RETURN VARIABLES 
        data <- NULL
        p.mat <- NULL
        input_args <- NULL
        corrplot_out <- NULL

        if (ncol(dataset_filtered) <= 1L) {
            error_check <- TRUE
        } else {
            error_check <- FALSE
        }

        if (error_check == FALSE) {
            cor_method <- if (!is.null(settings$correlation_method) && nzchar(settings$correlation_method)) settings$correlation_method else "pearson"
            na_action <- if (!is.null(settings$na_action) && nzchar(settings$na_action)) settings$na_action else "pairwise.complete.obs"
            sig_enabled <- isTRUE(settings$significance$enable)
            adj_p_enabled <- isTRUE(settings$significance$adjust_p_value)
            ci_enabled <- isTRUE(settings$confidence$enable)
            conf_lvl <- if (!is.null(settings$confidence$level$value)) as.numeric(settings$confidence$level$value) else 0.95

            data <- stats::cor(dataset_filtered, use = na_action, method = cor_method)

            if (sig_enabled || ci_enabled) {
                print("==> Info: significance enable corTest")
                # Pass RAW numeric observations (never the correlation matrix!) with matching method
                p.mat <- corTest(dataset_filtered, conf.level = conf_lvl, method = cor_method)

                if (sig_enabled && adj_p_enabled) {
                    print("==> Info: Adjusting p-values (upper triangle BH)")
                    p.mat[[1]] <- adjustCorPMatrix(p.mat[[1]], method = "BH")
                }
            }

            has_valid_ci <- !is.null(p.mat) && any(is.finite(p.mat[[2]][upper.tri(p.mat[[2]])]))
            plot_order <- if (identical(settings$reorder_correlation, "manual")) "original" else settings$reorder_correlation
            hclust_cfg <- if (is.list(settings$reorder_correlation_hclust)) settings$reorder_correlation_hclust else list()
            n_rect <- suppressWarnings(as.integer(unlist(hclust_cfg$number_of_rectangles, use.names = FALSE)))
            safe_addrect <- if (identical(plot_order, "hclust") && length(n_rect) == 1L && !is.na(n_rect) && n_rect >= 1L) min(n_rect, ncol(data)) else NULL

            n_vars <- ncol(data)
            max_lbl_len <- max(c(1L, nchar(colnames(data))), na.rm = TRUE)
            raw_text_size <- if (is.list(settings$text_size)) settings$text_size$value else settings$text_size
            user_text_size <- suppressWarnings(as.numeric(raw_text_size))
            auto_tl_cex <- min(1.05, max(0.32, min(14 / max(n_vars, 12), 18 / max(max_lbl_len, 14))))
            tl_cex <- if (length(user_text_size) == 1L && !is.na(user_text_size) && is.finite(user_text_size) && user_text_size > 0) {
                min(1.8, max(0.28, if (abs(user_text_size - 0.4) < 1e-6) auto_tl_cex else user_text_size))
            } else {
                auto_tl_cex
            }
            number_cex <- min(0.95, max(0.28, 6.5 / max(n_vars, 6)))

            colors_num <- max(3L, as.integer(max(ncol(data), nrow(data)) * 5))
            cor_palette <- grDevices::colorRampPalette(rev(RColorBrewer::brewer.pal(11, "RdBu")))(colors_num)
            plot_mar <- c(1.5, 1.5, 2.5, 1.5)
            sig_level_val <- if (sig_enabled) {
                lv <- if (is.list(settings$significance$level)) settings$significance$level$value else settings$significance$level
                as.numeric(lv)
            } else {
                0.05
            }
            insig_action <- if (sig_enabled) settings$significance$insignificant_action else "pch"
            p_mat_arg <- if (sig_enabled) p.mat[[1]] else NULL

            use_mixed <- !(ci_enabled && has_valid_ci) && identical(settings$plot_method, "mixed")
            plot_fn <- if (use_mixed) corrplot::corrplot.mixed else corrplot::corrplot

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
                    number.cex = number_cex,
                    tl.cex = tl_cex,
                    cl.cex = tl_cex,
                    tl.srt = 45,
                    tl.col = "black",
                    mar = plot_mar,
                    order = plot_order,
                    hclust.method = settings$reorder_correlation_hclust$method,
                    sig.level = sig_level_val,
                    insig = insig_action,
                    p.mat = p_mat_arg,
                    plotCI = "n",
                    addgrid.col = "transparent"
                )
                if (!is.null(safe_addrect)) {
                    input_args$addrect <- safe_addrect
                }
            } else {
                args <- list(
                    data,
                    number.cex = number_cex,
                    tl.cex = tl_cex,
                    cl.cex = tl_cex,
                    tl.srt = 45,
                    mar = plot_mar,
                    order = plot_order,
                    hclust.method = settings$reorder_correlation_hclust$method,
                    addrect = safe_addrect,
                    is.corr = TRUE,

                    sig.level = sig_level_val,
                    insig = insig_action,

                    p.mat = p_mat_arg,
                    lowCI.mat = if (ci_enabled && has_valid_ci) p.mat[[2]] else NULL,
                    uppCI.mat = if (ci_enabled && has_valid_ci) p.mat[[3]] else NULL,

                    plotCI = if (ci_enabled && has_valid_ci) settings$confidence$ploting_method else "n",
                    tl.col = "black",
                    addgrid.col = "transparent",
                    col = cor_palette
                )

                if (ci_enabled && has_valid_ci) {
                    input_args <- c(list(type = settings$plot_type), args)
                } else {
                    input_args <- c(list(method = settings$plot_method, type = settings$plot_type), args)
                }
            }

            svg_dim <- min(15, max(9.5, 6.5 + n_vars * 0.22 + max_lbl_len * 0.06))
            tmp_path <- tempfile(pattern = plot_unique_hash[["correlation_plot"]], tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
            svg(tmp_path, width = svg_dim, height = svg_dim, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
            on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)

            corrplot_out <- FALSE
            process.execution <- tryCatch(
                garbage <- R.utils::captureOutput(
                    corrplot_out <- R.utils::withTimeout(do.call(plot_fn, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
                ),
                error = function(e) { return(e) }
            )
            grDevices::dev.off()

            if (!inherits(process.execution, "error") && file.exists(tmp_path)) {
                response_data$correlation_plot <- optimizeSVGFile(tmp_path)
                response_data$correlation_plot_png <- convertSVGtoPNG(tmp_path)
            }
        }

        ## save data for latter use
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = resolve_plots_cache_dir(), fileext = ".Rdata")

        processingData = list(
            data = data,
            p.mat = p.mat,
            input_args = input_args,
            corrplot = corrplot_out,
            settings = settings,
            dataset_filtered_processed = dataset_filtered
        )
        saveCachedList(tmp_path, processingData)

        response_data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)

        return (list(success = TRUE, message = response_data))
    }
)
