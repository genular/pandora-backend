#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/heatmap/renderPlot
pandora$handle$plots$editing$heatmap$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        response_data <- list(
            clustering_plot = NULL, clustering_plot_png = NULL, 
            saveObjectHash = NULL,
            interactiveData = NULL)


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

        MAX_HEATMAP_FEATURES <- 1500L

        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        }

        if(is_var_empty(settings$selectedRows) == TRUE){
            settings$selectedRows = NULL
        } else {
            sel_rows_vec <- unique(as.character(unlist(settings$selectedRows)))
            sel_rows_vec <- sel_rows_vec[!is.na(sel_rows_vec) & nzchar(sel_rows_vec)]
            sel_cols_excl <- if (!is.null(settings$selectedColumns)) as.character(unlist(settings$selectedColumns)) else character(0)
            sel_rows_eff <- setdiff(sel_rows_vec, sel_cols_excl)
            if (length(sel_rows_eff) > MAX_HEATMAP_FEATURES) {
                return(list(
                    success = FALSE,
                    errorCode = "TOO_MANY_FEATURES",
                    message = sprintf(
                        "Heatmap clustering supports at most %d features (%d selected). Please filter or select a top-variance subset.",
                        MAX_HEATMAP_FEATURES,
                        length(sel_rows_eff)
                    ),
                    maxFeatures = MAX_HEATMAP_FEATURES
                ))
            }
            settings$selectedRows <- if (length(sel_rows_vec) > 0L) sel_rows_vec else NULL
        }

        if(is_var_empty(settings$removeNA) == TRUE){
            settings$removeNA = TRUE
        }
        if(is_var_empty(settings$scale) == TRUE){
            settings$scale = "column"
        }
        # Define default values
        settings$displayNumbers = FALSE
        settings$displayLegend = FALSE
        settings$displayColnames = FALSE
        settings$displayRownames = FALSE

        if(is_var_empty(settings$displayOptions) == FALSE) {
            if("numbers" %in% settings$displayOptions){
                settings$displayNumbers = TRUE
            }
            if("legend" %in% settings$displayOptions){
                settings$displayLegend = TRUE
            }
            if("colnames" %in% settings$displayOptions){
                settings$displayColnames = TRUE
            }
            if("rownames" %in% settings$displayOptions){
                settings$displayRownames = TRUE
            }
        }

        if(is_var_empty(settings$plotWidth) == TRUE){
            settings$plotWidth = 20
        }
        if(is_var_empty(settings$plotRatio) == TRUE){
            settings$plotRatio = 0.8
        }
        if(is_var_empty(settings$clustDistance) == TRUE){
            settings$clustDistance = "correlation"
        }
        if(is_var_empty(settings$clustLinkage) == TRUE){
            settings$clustLinkage = "ward.D2"
        }
        if(is_var_empty(settings$clustOrdering) == TRUE){
            settings$clustOrdering = 1
        }
        if(is_var_empty(settings$fontSizeGeneral) == TRUE){
            settings$fontSizeGeneral = 10
        }
        if(is_var_empty(settings$fontSizeRow) == TRUE){
            settings$fontSizeRow = 9
        }
        if(is_var_empty(settings$fontSizeCol) == TRUE){
            settings$fontSizeCol = 9
        }
        if(is_var_empty(settings$fontSizeNumbers) == TRUE){
            settings$fontSizeNumbers = 7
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

        ## 1st - Get JOB and his Info from database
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
            clustering_plot = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_clustering_plot_v3"), uid = req$uid, hex_len = 40L),
            saveObjectHash = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_clustering_render_plot_v3"), uid = req$uid, hex_len = 40L),
            interactiveData = pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_clustering_interactive_v3"), uid = req$uid, hex_len = 40L)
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

        run_edit_hm_cold <- function() {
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
        raw_dataset_for_labels <- dataset
        surviving_row_indices <- seq_len(nrow(dataset))

        if(is_null(settings$selectedColumns)) {
            print("Selected Columns are not set, taking initial ones")
            selectedColumns <- fileHeader %>% arrange(unique_count) %>% slice(1) %>% arrange(position) %>% select(remapped)
            settings$selectedColumns <- tail(selectedColumns$remapped, 1)
        } 
        if(is_null(settings$selectedRows)) {
            print("Selected Rows are not set, taking initial top 100 features")
            cand_rows <- fileHeader %>% filter(!(remapped %in% settings$selectedColumns))
            if ("is_numeric" %in% names(cand_rows)) {
                num_flag <- !is.na(cand_rows$is_numeric) & as.logical(cand_rows$is_numeric)
                if (any(num_flag)) {
                    cand_rows <- cand_rows[num_flag, , drop = FALSE]
                }
            }
            selectedRows <- cand_rows %>% arrange(desc(unique_count), position) %>% head(100L) %>% arrange(position) %>% select(remapped)
            settings$selectedRows <- as.character(selectedRows$remapped)
        }
        settings$selectedRows <- setdiff(as.character(settings$selectedRows), as.character(settings$selectedColumns))
        if (length(settings$selectedRows) > MAX_HEATMAP_FEATURES) {
            return(list(
                success = FALSE,
                errorCode = "TOO_MANY_FEATURES",
                message = sprintf(
                    "Heatmap clustering supports at most %d features (%d selected). Please filter or select a top-variance subset.",
                    MAX_HEATMAP_FEATURES,
                    length(settings$selectedRows)
                ),
                maxFeatures = MAX_HEATMAP_FEATURES
            ))
        }

        dataset <- dataset[, names(dataset) %in% c(settings$selectedRows, settings$selectedColumns), drop = FALSE]
        rownames(dataset) <- paste0("__row_", surviving_row_indices)

        num_test <- dataset %>% select(where(is.numeric))
        orig_numeric_ann_cols <- intersect(as.character(settings$selectedColumns), names(num_test))
        for (groupVariable in settings$selectedColumns) {
            if(groupVariable %in% names(num_test)){
                dataset[[groupVariable]] <- ifelse(
                    is.na(dataset[[groupVariable]]),
                    NA_character_,
                    paste("g", dataset[[groupVariable]], sep = "_")
                )
            }
        }

        dataset_filtered <- dataset
        print(paste("==> Selected Columns 4: ", length(settings$selectedColumns), " Dataset columns:", ncol(dataset_filtered)))
        if(!is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L){
            print(paste0("=====> Preprocessing dataset: ", paste(settings$preProcessDataset, collapse = ", ")))

            # Exclude annotation columns (settings$selectedColumns), not undefined settings$groupingVariables
            preProcessMapping <- preProcessResample(
                dataset_filtered,
                settings$preProcessDataset,
                settings$selectedColumns,
                settings$selectedColumns
            )

            dataset_filtered <- preProcessMapping$datasetData
            rn_after_pp <- rownames(dataset_filtered)
            if (!is.null(rn_after_pp) && length(rn_after_pp) == nrow(dataset_filtered) && all(grepl("^__row_[0-9]+$", rn_after_pp))) {
                surviving_row_indices <- as.integer(sub("^__row_", "", rn_after_pp))
            } else if (nrow(dataset_filtered) != length(surviving_row_indices)) {
                surviving_row_indices <- NULL
            }

            print(paste("==> Selected Columns 4.1: ", length(settings$selectedColumns), " Dataset columns: ", ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))
        }

        if(isTRUE(settings$removeNA)){
            keep_cc_mask <- stats::complete.cases(dataset_filtered)
            dataset_filtered <- dataset_filtered[keep_cc_mask, , drop = FALSE]
            if (!is.null(surviving_row_indices) && length(surviving_row_indices) == length(keep_cc_mask)) {
                surviving_row_indices <- surviving_row_indices[keep_cc_mask]
            }
        }

        is_grouped_applied <- FALSE
        if (isTRUE(settings$datasetAnalysisGrouped)) {
            group_column <- settings$datasetAnalysisGroupedColumn
            if (is.null(group_column) || !(group_column %in% colnames(dataset_filtered))) {
                print(paste0("Error: Column '", group_column, "' does not exist in dataset_filtered."))
            } else {
                print(paste0("Grouping dataset by column '", group_column, "'"))
                dataset_filtered <- dataset_filtered %>%
                    group_by(across(all_of(group_column))) %>%
                    summarise(across(where(is.numeric), ~ mean(.x, na.rm = TRUE)), .groups = 'drop')

                dataset_filtered <- as.data.frame(dataset_filtered)
                settings$selectedColumns <- group_column
                settings$scale <- "row"
                surviving_row_indices <- NULL
                is_grouped_applied <- TRUE
            }
        }


        input_args <- list(
            data = dataset_filtered,
            fileHeader = fileHeader,
            selectedColumns = settings$selectedColumns,
            selectedRows = settings$selectedRows,
            removeNA = settings$removeNA,
            scale = settings$scale,
            displayNumbers = settings$displayNumbers,
            displayLegend = settings$displayLegend,
            displayColnames = settings$displayColnames,
            displayRownames = settings$displayRownames,
            plotWidth = settings$plotWidth,
            plotRatio = settings$plotRatio,
            clustDistance = settings$clustDistance,
            clustLinkage = settings$clustLinkage,
            clustOrdering = settings$clustOrdering,
            fontSizeGeneral = settings$fontSizeGeneral,
            fontSizeRow = settings$fontSizeRow,
            fontSizeCol = settings$fontSizeCol,
            fontSizeNumbers = settings$fontSizeNumbers
        )

        clustering_out <- FALSE
        clustering_out_status <- FALSE

        process.execution <- tryCatch(
            garbage <- R.utils::captureOutput(
                clustering_out <- R.utils::withTimeout(do.call(plot.heatmap, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
            ),
            error = function(e) { return(e) }
        )
        if(!inherits(process.execution, "error") && !inherits(clustering_out, 'try-error') && !is.null(clustering_out)){
            clustering_out_status <- TRUE
        }else{
            if(inherits(clustering_out, 'try-error')){
                message <- base::geterrmessage()
                process.execution$message <- message
            }
            clustering_out <- process.execution$message
        }

        if(isTRUE(clustering_out_status)){
            print("===> Plotting clustering plot")
            raw_w_cm <- suppressWarnings(as.numeric(settings$plotWidth))
            if (length(raw_w_cm) != 1L || is.na(raw_w_cm) || !is.finite(raw_w_cm) || raw_w_cm <= 0) raw_w_cm <- 25
            raw_ratio <- suppressWarnings(as.numeric(settings$plotRatio))
            if (length(raw_ratio) != 1L || is.na(raw_ratio) || !is.finite(raw_ratio) || raw_ratio <= 0) raw_ratio <- 0.8
            raw_ratio <- min(2.0, max(0.4, raw_ratio))

            svg_width <- min(16, max(8, raw_w_cm / 2.54))
            svg_height <- min(16, max(6, svg_width * raw_ratio))

            p_svg <- pandora_alloc_atomic_svg(cache_dir, plot_unique_hash[["clustering_plot"]])
            on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
            pandora_open_svg(p_svg$tmp_svg, width = svg_width, height = svg_height, pointsize = 12, family = "Arial", bg = "white")
            svg_dev <- grDevices::dev.cur()
            on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
            grid::grid.newpage()
            grid::pushViewport(grid::viewport(width = 0.96, height = 0.96))
            grid::grid.draw(clustering_out$gtable)
            grid::popViewport()
            if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

            committed <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
            if (!isFALSE(committed$asset_ref)) {
                response_data$clustering_plot <- committed$asset_ref
                response_data$clustering_plot_png <- committed$asset_ref
            }
        }else{
            print("===> Error while plot.heatmap")
            print("=============> Columns used in clustering")
            header_mapped <- fileHeader %>% filter(remapped %in% names(dataset_filtered))
            print(header_mapped$original)
            print("=============> Clustering output:")
            print(clustering_out)
        }

        # Build compact interactive clustered heatmap payload aligned with pheatmap ordering and scaling
        response_data$interactiveData <- tryCatch({
            df_plot <- as.data.frame(dataset_filtered, stringsAsFactors = FALSE)
            if (nrow(df_plot) == 0L || ncol(df_plot) == 0L) {
                NULL
            } else {
                fh_remapped <- as.character(fileHeader$remapped)
                fh_original <- trimws(as.character(fileHeader$original))
                decode_col_names <- function(rm_vec) {
                    rm_chr <- as.character(rm_vec)
                    mi <- match(rm_chr, fh_remapped)
                    out <- rm_chr
                    ok <- !is.na(mi) & !is.na(fh_original[mi]) & nzchar(fh_original[mi])
                    out[ok] <- fh_original[mi[ok]]
                    out
                }

                build_sample_labels <- function(raw_df, header_df, row_idx) {
                    row_idx <- as.integer(row_idx)
                    if (is.null(raw_df) || !is.data.frame(raw_df) || nrow(raw_df) == 0L || length(row_idx) == 0L) {
                        return(character(0))
                    }
                    n_tot <- nrow(raw_df)
                    col_names <- names(raw_df)
                    orig_names <- col_names
                    if (!is.null(header_df) && is.data.frame(header_df) && all(c("remapped", "original") %in% names(header_df))) {
                        mi <- match(col_names, as.character(header_df$remapped))
                        ok_m <- !is.na(mi) & nzchar(trimws(as.character(header_df$original[mi])))
                        orig_names[ok_m] <- as.character(header_df$original[mi[ok_m]])
                    }
                    id_regex <- "^(id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|name|label|barcode|case)"
                    regex_hits <- which(grepl(id_regex, trimws(orig_names), ignore.case = TRUE))
                    is_char_like <- vapply(raw_df, function(col) !is.numeric(col) && !is.logical(col), logical(1))

                    chosen_col <- NULL
                    for (ci in regex_hits[is_char_like[regex_hits]]) {
                        v <- trimws(as.character(raw_df[[ci]]))
                        if (!any(is.na(v) | !nzchar(v)) && length(unique(v)) == n_tot) {
                            chosen_col <- col_names[ci]
                            break
                        }
                    }
                    if (is.null(chosen_col)) {
                        for (ci in regex_hits[is_char_like[regex_hits]]) {
                            v <- trimws(as.character(raw_df[[ci]]))
                            v_ok <- v[!is.na(v) & nzchar(v)]
                            if (length(v_ok) > 0L && length(unique(v_ok)) >= max(1L, ceiling(0.5 * n_tot))) {
                                chosen_col <- col_names[ci]
                                break
                            }
                        }
                    }
                    if (is.null(chosen_col)) {
                        for (ci in which(is_char_like)) {
                            v <- trimws(as.character(raw_df[[ci]]))
                            if (!any(is.na(v) | !nzchar(v)) && length(unique(v)) == n_tot) {
                                max_nc <- suppressWarnings(max(nchar(v, type = "chars", allowNA = TRUE), na.rm = TRUE))
                                if (is.finite(max_nc) && max_nc <= 64L) {
                                    chosen_col <- col_names[ci]
                                    break
                                }
                            }
                        }
                    }
                    if (is.null(chosen_col)) {
                        for (ci in regex_hits[!is_char_like[regex_hits]]) {
                            col_v <- raw_df[[ci]]
                            if (is.numeric(col_v) && !any(is.na(col_v)) && all(is.finite(col_v) & col_v == floor(col_v)) && length(unique(col_v)) == n_tot) {
                                chosen_col <- col_names[ci]
                                break
                            }
                        }
                    }
                    if (!is.null(chosen_col)) {
                        lbl <- trimws(as.character(raw_df[row_idx, chosen_col, drop = TRUE]))
                        miss <- is.na(lbl) | !nzchar(lbl)
                        if (any(miss)) lbl[miss] <- paste0("Row ", row_idx[miss])
                        return(lbl)
                    }
                    paste0("Row ", row_idx)
                }

                present_ann_cols <- intersect(as.character(settings$selectedColumns), names(df_plot))
                feat_df <- df_plot[, !(names(df_plot) %in% present_ann_cols), drop = FALSE]
                num_mask <- vapply(feat_df, is.numeric, logical(1))
                feat_df <- feat_df[, num_mask, drop = FALSE]
                if (ncol(feat_df) == 0L) {
                    NULL
                } else {
                    feat_labels <- decode_col_names(names(feat_df))
                    t_mat <- t(as.matrix(feat_df))
                    storage.mode(t_mat) <- "double"

                    scale_rows_pheatmap <- function(x) {
                        m <- apply(x, 1L, mean, na.rm = TRUE)
                        s <- apply(x, 1L, stats::sd, na.rm = TRUE)
                        s[!is.finite(s) | s == 0] <- NA_real_
                        (x - m) / s
                    }
                    scale_mode <- if (!is.null(settings$scale) && length(settings$scale) >= 1L && nzchar(as.character(settings$scale)[1L])) {
                        as.character(settings$scale)[1L]
                    } else {
                        "none"
                    }
                    if (identical(scale_mode, "row")) {
                        t_mat <- scale_rows_pheatmap(t_mat)
                    } else if (identical(scale_mode, "column")) {
                        t_mat <- t(scale_rows_pheatmap(t(t_mat)))
                    }

                    row_ord <- if (isTRUE(clustering_out_status) && is.list(clustering_out) &&
                        !is.null(clustering_out$tree_row) && inherits(clustering_out$tree_row, "hclust") &&
                        length(clustering_out$tree_row$order) == nrow(t_mat)) {
                        clustering_out$tree_row$order
                    } else {
                        seq_len(nrow(t_mat))
                    }
                    col_ord <- if (isTRUE(clustering_out_status) && is.list(clustering_out) &&
                        !is.null(clustering_out$tree_col) && inherits(clustering_out$tree_col, "hclust") &&
                        length(clustering_out$tree_col$order) == ncol(t_mat)) {
                        clustering_out$tree_col$order
                    } else {
                        seq_len(ncol(t_mat))
                    }

                    t_mat <- t_mat[row_ord, col_ord, drop = FALSE]
                    feat_labels <- as.character(feat_labels[row_ord])

                    if (is_grouped_applied && length(present_ann_cols) >= 1L) {
                        sample_labels <- as.character(df_plot[[present_ann_cols[1L]]])[col_ord]
                        ordered_row_indices <- NULL
                    } else if (!is.null(surviving_row_indices) && length(surviving_row_indices) == nrow(df_plot)) {
                        ordered_row_indices <- as.integer(surviving_row_indices[col_ord])
                        sample_labels <- build_sample_labels(raw_dataset_for_labels, fileHeader, ordered_row_indices)
                    } else {
                        ordered_row_indices <- NULL
                        sample_labels <- paste0("Sample ", col_ord)
                    }

                    n_features <- as.integer(nrow(t_mat))
                    n_samples <- as.integer(ncol(t_mat))

                    if (n_features <= 120L && n_samples <= 400L) {
                        fin_pos <- which(is.finite(t_mat), arr.ind = TRUE)
                        values_list <- if (nrow(fin_pos) > 0L) {
                            rm_ord <- order(fin_pos[, 1L], fin_pos[, 2L])
                            fin_pos <- fin_pos[rm_ord, , drop = FALSE]
                            ri_v <- fin_pos[, 1L]
                            ci_v <- fin_pos[, 2L]
                            vv <- round(as.numeric(t_mat[fin_pos]), 4)
                            lapply(seq_along(vv), function(k) {
                                c(ci_v[k] - 1L, ri_v[k] - 1L, vv[k])
                            })
                        } else {
                            list()
                        }

                        fin_vals <- as.numeric(t_mat[is.finite(t_mat)])
                        if (length(fin_vals) == 0L) {
                            value_range <- c(-1, 1)
                        } else {
                            q_rng <- as.numeric(stats::quantile(fin_vals, probs = c(0.02, 0.98), names = FALSE, type = 7))
                            if (scale_mode %in% c("row", "column")) {
                                m_abs <- max(abs(q_rng))
                                if (!is.finite(m_abs) || m_abs == 0) m_abs <- max(abs(fin_vals))
                                if (!is.finite(m_abs) || m_abs == 0) m_abs <- 1
                                m_rnd <- round(m_abs, 3)
                                if (m_rnd == 0) m_rnd <- signif(m_abs, 3)
                                value_range <- c(-m_rnd, m_rnd)
                            } else {
                                lo <- round(q_rng[1L], 3)
                                hi <- round(q_rng[2L], 3)
                                if (lo == hi) {
                                    lo <- round(min(fin_vals), 3)
                                    hi <- round(max(fin_vals), 3)
                                }
                                if (lo == hi) {
                                    pad <- if (lo == 0) 1 else abs(lo) * 0.1
                                    lo <- round(lo - pad, 3)
                                    hi <- round(hi + pad, 3)
                                }
                                value_range <- c(lo, hi)
                            }
                        }

                        annotations_list <- lapply(present_ann_cols, function(ac) {
                            ann_name <- decode_col_names(ac)[1L]
                            if (!is_grouped_applied && !is.null(ordered_row_indices) && (ac %in% orig_numeric_ann_cols)) {
                                rv <- suppressWarnings(as.numeric(raw_dataset_for_labels[ordered_row_indices, ac, drop = TRUE]))
                                rv_fin <- rv[is.finite(rv)]
                                if (length(rv_fin) > 0L && (any(rv_fin != floor(rv_fin)) || length(unique(rv_fin)) > 12L)) {
                                    rv_out <- ifelse(is.finite(rv), round(rv, 4), NA_real_)
                                    return(list(name = ann_name, type = "numeric", values = I(rv_out)))
                                }
                            }
                            list(
                                name = ann_name,
                                type = "categorical",
                                values = I(as.character(df_plot[[ac]])[col_ord])
                            )
                        })

                        list(
                            featureLabels = I(feat_labels),
                            sampleLabels = I(as.character(sample_labels)),
                            scale = scale_mode,
                            grouped = is_grouped_applied,
                            nFeatures = n_features,
                            nSamples = n_samples,
                            interactiveTruncated = FALSE,
                            interactiveLimitReason = NULL,
                            values = values_list,
                            valueRange = I(as.numeric(value_range)),
                            annotations = annotations_list,
                            rowIndices = if (is.null(ordered_row_indices)) NULL else I(ordered_row_indices)
                        )
                    } else {
                        list(
                            featureLabels = if (n_features <= 2000L) I(feat_labels) else I(character(0)),
                            sampleLabels = if (n_samples <= 2000L) I(as.character(sample_labels)) else I(character(0)),
                            scale = scale_mode,
                            grouped = is_grouped_applied,
                            nFeatures = n_features,
                            nSamples = n_samples,
                            interactiveTruncated = TRUE,
                            interactiveLimitReason = "Interactive clustered heatmap is capped at 120 features x 400 samples. Narrow row count, enable grouped aggregation, or switch to Publication view.",
                            values = list(),
                            valueRange = NULL,
                            annotations = list(),
                            rowIndices = NULL
                        )
                    }
                }
            }
        }, error = function(e) {
            warning(paste0("==> WARNING: Failed to build heatmap interactiveData: ", conditionMessage(e)))
            NULL
        })

        ## save data for latter use (use if/else, never ifelse(), so full objects aren't truncated to length 1!)
        if (!is.null(response_data$interactiveData)) {
            try(atomicSaveRDS(response_data$interactiveData, file.path(cache_dir, paste0(plot_unique_hash[["interactiveData"]], ".rds"))), silent = TRUE)
        }
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            input_args = if (exists("input_args")) input_args else FALSE,
            clustering_out = if (exists("clustering_out")) clustering_out else FALSE,
            settings = if (exists("settings")) settings else FALSE,
            dataset = if (exists("dataset")) dataset else FALSE,
            dataset_filtered_processed = if (exists("dataset_filtered")) dataset_filtered else FALSE
        )
        saveCachedList(tmp_path, processingData)
        response_data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)
        try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", response_data$saveObjectHash), silent = TRUE)

        return (list(success = TRUE, message = response_data))
        }

        return(pandora_with_cache_lock(paste0("edit_hm:", plot_unique_hash$clustering_plot), run_edit_hm_cold()))
    }
)


