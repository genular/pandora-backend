#' @get /plots/correlation/renderOptions
pandora$handle$plots$editing$correlation$renderOptions <- expression(
    function(req = NULL, res = NULL, ...){
        if (!requireNamespace("corrplot", quietly = TRUE)) {
            return(list(status = "error", message = "Package 'corrplot' is not installed."))
        }
        cp_formals <- formals(corrplot::corrplot)
        data <- list()

        data$correlation_method <- eval(formals(stats::cor)$method)
        data$na_action <- c(
                            "everything",
                            "all.obs",
                            "complete.obs",
                            "na.or.complete",
                            "pairwise.complete.obs"
                        )
        ## Only if confidence interval is not selected
        data$plot_method <- c("mixed", eval(cp_formals$method))
        data$plot_method_mixed = list()
        data$plot_method_mixed$lower_method <- eval(cp_formals$method)
        data$plot_method_mixed$upper_method <- eval(cp_formals$method)

        data$plot_type <- eval(cp_formals$type)
        data$reorder_correlation <- eval(cp_formals$order)
        data$reorder_correlation_hclust = list()
        data$reorder_correlation_hclust$method <- eval(cp_formals$hclust.method)
        data$reorder_correlation_hclust$number_of_rectangles <- 3

        data$text_size <- list(value = 0.4, min = 0.2, max = 3, step = 0.2)

        data$significance = list()
        data$significance$level <- list(value = 0.05, min = 0, max = 1, step = 0.05)
        data$significance$insignificant_action <- eval(cp_formals$insig)

        data$confidence = list()
        data$confidence$ploting_method <- eval(cp_formals$plotCI)[-1]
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
            saveObjectHash = NULL,
            interactiveData = NULL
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

        MAX_CORRELATION_FEATURES <- 500L

        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        } else {
            sel_cols_vec <- unique(as.character(unlist(settings$selectedColumns)))
            sel_cols_vec <- sel_cols_vec[!is.na(sel_cols_vec) & nzchar(sel_cols_vec)]
            if (length(sel_cols_vec) > MAX_CORRELATION_FEATURES) {
                return(list(
                    status = FALSE,
                    success = FALSE,
                    errorCode = "TOO_MANY_FEATURES",
                    message = sprintf(
                        "Correlation matrix supports at most %d features (%d selected). Please filter or select a top-variance subset.",
                        MAX_CORRELATION_FEATURES,
                        length(sel_cols_vec)
                    ),
                    maxFeatures = MAX_CORRELATION_FEATURES
                ))
            }
            settings$selectedColumns <- if (length(sel_cols_vec) > 0L) sel_cols_vec else NULL
        }

        if(is_var_empty(settings$cutOffColumnSize) == TRUE){
            settings$cutOffColumnSize = 100
        }
        raw_cut <- suppressWarnings(as.integer(settings$cutOffColumnSize)[1L])
        settings$cutOffColumnSize <- if (is.na(raw_cut) || raw_cut < 2L) 100L else min(MAX_CORRELATION_FEATURES, raw_cut)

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

        cache_dir <- resolve_plots_cache_dir()
        plot_unique_hash <- list(
            correlation_plot = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_correlation_plot_v3"), uid = req$uid, hex_len = 40L),
            saveObjectHash = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_correlation_render_plot_v3"), uid = req$uid, hex_len = 40L),
            interactiveData = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_correlation_interactive_v3"), uid = req$uid, hex_len = 40L)
        )

        try_serve_cached <- function() {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 4L, as_refs = TRUE)
            if (is.list(resp_check)) {
                cached_soh <- resp_check$message$saveObjectHash
                if (is.character(cached_soh) && length(cached_soh) == 1L && !is.na(cached_soh) && nzchar(cached_soh)) {
                    try(pandora_register_temp_artifact(req$uid, file.path(cache_dir, paste0(cached_soh, ".Rdata")), "application/octet-stream", cached_soh), silent = TRUE)
                }
                print("==> Serving request response from cache")
                return(resp_check)
            }
            NULL
        }

        if (!isTRUE(force_refresh)) {
            cached_hit <- try_serve_cached()
            if (!is.null(cached_hit)) {
                return(cached_hit)
            }
        }

        run_edit_corr_cold <- function() {
            if (isTRUE(force_refresh)) {
                for (h_val in unlist(plot_unique_hash)) {
                    old_files <- list.files(cache_dir, full.names = TRUE, pattern = paste0("^", h_val))
                    old_files <- old_files[!grepl("\\.tmp\\.", basename(old_files))]
                    if (length(old_files) > 0L) invisible(unlink(old_files))
                }
            } else {
                cached_hit <- try_serve_cached()
                if (!is.null(cached_hit)) {
                    return(cached_hit)
                }
            }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }


        fileHeader <- pandora_load_file_header(selectedFileDetails)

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
        p_raw_mat <- NULL
        q_mat <- NULL
        input_args <- NULL
        corrplot_out <- NULL

        cor_method <- if (!is.null(settings$correlation_method) && nzchar(settings$correlation_method)) as.character(settings$correlation_method)[1L] else "pearson"
        na_action <- if (!is.null(settings$na_action) && nzchar(settings$na_action)) as.character(settings$na_action)[1L] else "pairwise.complete.obs"
        sig_enabled <- isTRUE(settings$significance$enable)
        adj_p_enabled <- isTRUE(settings$significance$adjust_p_value)
        ci_enabled <- isTRUE(settings$confidence$enable)
        conf_lvl <- if (!is.null(settings$confidence$level$value)) as.numeric(settings$confidence$level$value) else 0.95
        sig_level_val <- if (sig_enabled) {
            lv <- if (is.list(settings$significance$level)) settings$significance$level$value else settings$significance$level
            suppressWarnings(as.numeric(lv)[1L])
        } else {
            0.05
        }
        if (length(sig_level_val) != 1L || is.na(sig_level_val) || !is.finite(sig_level_val)) sig_level_val <- 0.05
        plot_order <- if (identical(settings$reorder_correlation, "manual")) "original" else settings$reorder_correlation
        hclust_cfg <- if (is.list(settings$reorder_correlation_hclust)) settings$reorder_correlation_hclust else list()
        use_mixed <- FALSE

        if (ncol(dataset_filtered) <= 1L) {
            error_check <- TRUE
        } else {
            error_check <- FALSE
        }

        if (error_check == FALSE) {
            data <- stats::cor(dataset_filtered, use = na_action, method = cor_method)

            if (sig_enabled || ci_enabled) {
                print("==> Info: significance enable corTest")
                # Pass RAW numeric observations (never the correlation matrix!) with matching method
                p.mat <- corTest(dataset_filtered, conf.level = conf_lvl, method = cor_method)
                p_raw_mat <- p.mat[[1]]
                q_mat <- adjustCorPMatrix(p_raw_mat, method = "BH")

                if (sig_enabled && adj_p_enabled) {
                    print("==> Info: Adjusting p-values (upper triangle BH)")
                    p.mat[[1]] <- q_mat
                }
            }

            has_valid_ci <- !is.null(p.mat) && any(is.finite(p.mat[[2]][upper.tri(p.mat[[2]])]))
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
            p_svg <- pandora_alloc_atomic_svg(cache_dir, plot_unique_hash[["correlation_plot"]])
            on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
            pandora_open_svg(p_svg$tmp_svg, width = svg_dim, height = svg_dim, pointsize = 12, family = "Arial", bg = "white")
            svg_dev <- grDevices::dev.cur()
            on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)

            corrplot_out <- FALSE
            process.execution <- tryCatch(
                garbage <- R.utils::captureOutput(
                    corrplot_out <- R.utils::withTimeout(do.call(plot_fn, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
                ),
                error = function(e) { return(e) }
            )
            if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

            if (!inherits(process.execution, "error") && file.exists(p_svg$tmp_svg)) {
                committed <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
                if (!isFALSE(committed$asset_ref)) {
                    response_data$correlation_plot <- committed$asset_ref
                    response_data$correlation_plot_png <- committed$asset_ref
                }
            }
        }

        # Build compact interactive correlation heatmap payload
        response_data$interactiveData <- tryCatch({
            raw_pt <- if (!is.null(settings$plot_type) && length(settings$plot_type) >= 1L && nzchar(as.character(settings$plot_type)[1L])) {
                tolower(as.character(settings$plot_type)[1L])
            } else {
                "full"
            }
            plot_type_out <- if (isTRUE(use_mixed) || !(raw_pt %in% c("full", "lower", "upper"))) "full" else raw_pt

            if (is.null(data) || !is.matrix(data) || nrow(data) == 0L) {
                list(
                    featureCount = as.integer(ncol(dataset_filtered)),
                    method = cor_method,
                    naAction = na_action,
                    significanceEnabled = sig_enabled,
                    significanceLevel = sig_level_val,
                    pAdjusted = adj_p_enabled,
                    plotType = plot_type_out,
                    interactiveTruncated = FALSE,
                    interactiveLimitReason = NULL,
                    labels = I(as.character(colnames(dataset_filtered))),
                    cells = list(),
                    topPairs = list()
                )
            } else {
                corr_mat <- data
                p_raw_ord <- p_raw_mat
                q_ord <- q_mat
                orig_rn <- rownames(corr_mat)
                if (is.null(orig_rn)) orig_rn <- colnames(corr_mat)

                ord_names <- NULL
                if (is.list(corrplot_out) && !is.null(corrplot_out$corr) && is.matrix(corrplot_out$corr) && !is.null(rownames(corrplot_out$corr))) {
                    ord_names <- rownames(corrplot_out$corr)
                } else if (is.matrix(corrplot_out) && !is.null(rownames(corrplot_out))) {
                    ord_names <- rownames(corrplot_out)
                }
                if (!is.null(ord_names) && !is.null(orig_rn) && length(ord_names) == nrow(corr_mat) && all(ord_names %in% orig_rn)) {
                    idx_ord <- match(ord_names, orig_rn)
                    corr_mat <- corr_mat[idx_ord, idx_ord, drop = FALSE]
                    if (!is.null(p_raw_ord)) p_raw_ord <- p_raw_ord[idx_ord, idx_ord, drop = FALSE]
                    if (!is.null(q_ord)) q_ord <- q_ord[idx_ord, idx_ord, drop = FALSE]
                } else if (!is.null(plot_order) && !(plot_order %in% c("original", "manual")) && nrow(corr_mat) >= 2L && nrow(corr_mat) <= 120L) {
                    hc_method <- if (!is.null(hclust_cfg$method) && length(hclust_cfg$method) >= 1L && nzchar(as.character(hclust_cfg$method)[1L])) {
                        as.character(hclust_cfg$method)[1L]
                    } else {
                        "complete"
                    }
                    idx_ord <- tryCatch(corrplot::corrMatOrder(corr_mat, order = plot_order, hclust.method = hc_method), error = function(e) NULL)
                    if (!is.null(idx_ord) && length(idx_ord) == nrow(corr_mat)) {
                        corr_mat <- corr_mat[idx_ord, idx_ord, drop = FALSE]
                        if (!is.null(p_raw_ord)) p_raw_ord <- p_raw_ord[idx_ord, idx_ord, drop = FALSE]
                        if (!is.null(q_ord)) q_ord <- q_ord[idx_ord, idx_ord, drop = FALSE]
                    }
                }

                n_feat <- as.integer(nrow(corr_mat))
                lbls_all <- as.character(rownames(corr_mat))

                # Top 25 strongest |r| unique upper-triangle pairs
                top_pairs <- list()
                if (n_feat >= 2L) {
                    upper_lin <- which(upper.tri(corr_mat, diag = FALSE))
                    upper_r <- as.numeric(corr_mat[upper_lin])
                    fin_idx <- which(is.finite(upper_r))
                    if (length(fin_idx) > 0L) {
                        take_k <- min(25L, length(fin_idx))
                        best_ord <- order(-abs(upper_r[fin_idx]))[seq_len(take_k)]
                        best_lin <- upper_lin[fin_idx[best_ord]]
                        rc_mat <- arrayInd(best_lin, dim(corr_mat))
                        top_pairs <- lapply(seq_len(take_k), function(k) {
                            ri <- rc_mat[k, 1L]
                            ci <- rc_mat[k, 2L]
                            pv <- if (!is.null(p_raw_ord) && is.finite(p_raw_ord[ri, ci])) signif(as.numeric(p_raw_ord[ri, ci]), 6) else NULL
                            qv <- if (!is.null(q_ord) && is.finite(q_ord[ri, ci])) signif(as.numeric(q_ord[ri, ci]), 6) else NULL
                            list(
                                featureA = lbls_all[ri],
                                featureB = lbls_all[ci],
                                r = round(as.numeric(corr_mat[ri, ci]), 4),
                                pValue = pv,
                                qValue = qv
                            )
                        })
                    }
                }

                if (n_feat <= 120L) {
                    fin_pos <- which(is.finite(corr_mat), arr.ind = TRUE)
                    cells_list <- if (nrow(fin_pos) > 0L) {
                        rm_ord <- order(fin_pos[, 1L], fin_pos[, 2L])
                        fin_pos <- fin_pos[rm_ord, , drop = FALSE]
                        ri_v <- fin_pos[, 1L]
                        ci_v <- fin_pos[, 2L]
                        rv_v <- round(as.numeric(corr_mat[fin_pos]), 4)
                        pv_v <- if (!is.null(p_raw_ord)) {
                            tmp_p <- as.numeric(p_raw_ord[fin_pos])
                            ifelse(is.finite(tmp_p), signif(tmp_p, 6), NA_real_)
                        } else {
                            rep(NA_real_, length(rv_v))
                        }
                        qv_v <- if (!is.null(q_ord)) {
                            tmp_q <- as.numeric(q_ord[fin_pos])
                            ifelse(is.finite(tmp_q), signif(tmp_q, 6), NA_real_)
                        } else {
                            rep(NA_real_, length(rv_v))
                        }
                        lapply(seq_along(rv_v), function(k) {
                            c(ci_v[k] - 1L, ri_v[k] - 1L, rv_v[k], pv_v[k], qv_v[k])
                        })
                    } else {
                        list()
                    }
                    list(
                        featureCount = n_feat,
                        method = cor_method,
                        naAction = na_action,
                        significanceEnabled = sig_enabled,
                        significanceLevel = sig_level_val,
                        pAdjusted = adj_p_enabled,
                        plotType = plot_type_out,
                        interactiveTruncated = FALSE,
                        interactiveLimitReason = NULL,
                        labels = I(lbls_all),
                        cells = cells_list,
                        topPairs = top_pairs
                    )
                } else {
                    list(
                        featureCount = n_feat,
                        method = cor_method,
                        naAction = na_action,
                        significanceEnabled = sig_enabled,
                        significanceLevel = sig_level_val,
                        pAdjusted = adj_p_enabled,
                        plotType = plot_type_out,
                        interactiveTruncated = TRUE,
                        interactiveLimitReason = "Interactive correlation heatmap is capped at 120 features. Lower the column cutoff or switch to Publication view.",
                        labels = I(character(0)),
                        cells = list(),
                        topPairs = top_pairs
                    )
                }
            }
        }, error = function(e) {
            warning(paste0("==> WARNING: Failed to build correlation interactiveData: ", conditionMessage(e)))
            NULL
        })

        ## save data for latter use
        if (!is.null(response_data$interactiveData)) {
            try(atomicSaveRDS(response_data$interactiveData, file.path(cache_dir, paste0(plot_unique_hash[["interactiveData"]], ".rds"))), silent = TRUE)
        }
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")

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
        try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", response_data$saveObjectHash), silent = TRUE)

        return (list(success = TRUE, message = response_data))
        }

        return(pandora_with_cache_lock(paste0("edit_corr:", plot_unique_hash$correlation_plot), run_edit_corr_cold()))
    }
)
