#* Get available column stats
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/overview/getAvaliableColumns
pandora$handle$plots$editing$overview$getAvaliableColumns <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        response_data <- list(
            columns = NULL,
            summary = NULL, 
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

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        # Step 2 - Retrieve File Details (include file identity in cache key)
        message("==> Step 2: Retrieving file details")
        step_time <- Sys.time()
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
        profile_hash <- digest::digest(
            paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_profile_v4"),
            algo = "md5",
            serialize = FALSE
        )
        save_obj_hash_prefix <- digest::digest(
            paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_hash_v4"),
            algo = "md5",
            serialize = FALSE
        )
        profile_cache_path <- file.path(cache_dir, paste0(profile_hash, ".rds"))

        if (isTRUE(force_refresh)) {
            for (h_val in c(profile_hash, save_obj_hash_prefix)) {
                old_files <- list.files(cache_dir, full.names = TRUE, pattern = paste0("^", h_val))
                if (length(old_files) > 0L) invisible(unlink(old_files))
            }
        } else if (file.exists(profile_cache_path)) {
            cached_profile <- tryCatch(readRDS(profile_cache_path), error = function(e) NULL)
            if (is.list(cached_profile) &&
                !is.null(cached_profile$columns) &&
                !is.null(cached_profile$summary) &&
                is.character(cached_profile$saveObjectHash) &&
                length(cached_profile$saveObjectHash) == 1L &&
                !is.na(cached_profile$saveObjectHash) &&
                nzchar(cached_profile$saveObjectHash) &&
                file.exists(file.path(cache_dir, paste0(cached_profile$saveObjectHash, ".Rdata")))) {
                message("==> Serving getAvaliableColumns from cache")
                return(list(success = TRUE, message = cached_profile))
            }
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }
        message("==> Completed Step 2: File details retrieved in ", Sys.time() - step_time)


        # Step 3 - Process File Header (fast rbindlist for wide genomics tables)
        message("==> Step 3: Processing file header")
        step_time <- Sys.time()
        fileHeaderRaw <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fmt_hdr <- fileHeaderRaw$header$formatted
        if (is.data.frame(fmt_hdr)) {
            fileHeader <- as.data.frame(fmt_hdr, stringsAsFactors = FALSE)
        } else {
            fileHeader <- as.data.frame(data.table::rbindlist(fmt_hdr, fill = TRUE), stringsAsFactors = FALSE)
        }
        if (".id" %in% names(fileHeader)) {
            fileHeader$.id <- NULL
        }
        fileHeader$unique_count <- as.numeric(fileHeader$unique_count)
        fileHeader$position <- as.numeric(fileHeader$position)
        fileHeader$remapped <- as.character(fileHeader$remapped)
        fileHeader$original <- as.character(fileHeader$original)
        if (nrow(fileHeader) > 0L) {
            fileHeader <- fileHeader[order(fileHeader$position), , drop = FALSE]
            rownames(fileHeader) <- NULL
        }
        message("==> Completed Step 3: File header processed in ", Sys.time() - step_time)


        # Step 4 - Load Dataset (fast C reader; string trimming performed in single-pass profiler)
        message("==> Step 4: Loading dataset")
        step_time <- Sys.time()
        na_strings_vec <- if (exists("PANDORA_NA_STRINGS")) {
            PANDORA_NA_STRINGS
        } else {
            c("", "NA", "na", "N/A", "n/a", "NaN", "nan", "NaaN", "naan", "NULL", "null", "None", "none", "missing", "#N/A", "#VALUE!", "#REF!", "#DIV/0!", "#NAME?", "#NUM!")
        }
        dataset <- data.table::fread(selectedFilePath, header = TRUE, sep = ",", na.strings = na_strings_vec, stringsAsFactors = FALSE, data.table = FALSE)
        message("==> Completed Step 4: Dataset loaded in ", Sys.time() - step_time)


        # Step 5 & 6 - Single-pass vectorized column profiler & dataset summary
        message("==> Step 5: Profiling columns and computing summary")
        step_time <- Sys.time()
        missing_tokens <- na_strings_vec
        id_name_pattern <- "^(id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|row[_ .-]?id|index|accession|barcode|uuid|case[_ .-]?id)$"

        total_rows <- as.integer(nrow(dataset))
        total_cols <- as.integer(ncol(dataset))
        dataset_names <- names(dataset)
        n_header <- nrow(fileHeader)
        col_match_idx <- match(fileHeader$remapped, dataset_names)

        row_has_na <- logical(total_rows)
        col_unique_count <- as.numeric(fileHeader$unique_count)
        col_non_na_unique <- integer(n_header)
        col_valid_numeric <- integer(n_header)
        col_valid_zv <- integer(n_header)
        col_valid_10p <- integer(n_header)
        col_na_count <- integer(n_header)
        col_na_pct <- numeric(n_header)
        col_is_constant <- integer(n_header)
        col_is_id_like <- integer(n_header)
        col_data_type <- rep("categorical", n_header)
        col_min <- rep(NA_real_, n_header)
        col_median <- rep(NA_real_, n_header)
        col_max <- rep(NA_real_, n_header)
        col_min_class_count <- rep(NA_integer_, n_header)
        col_imbalance_ratio <- rep(NA_real_, n_header)
        top_levels_list <- rep(list(NA), n_header)
        top_levels_filled <- 0L
        max_top_levels_cols <- 100L

        for (k in seq_len(n_header)) {
            ds_idx <- col_match_idx[k]
            if (is.na(ds_idx)) {
                col_is_constant[k] <- 1L
                col_data_type[k] <- "constant"
                next
            }
            col <- dataset[[ds_idx]]
            is_num_i <- is.numeric(col)

            if (is.character(col)) {
                trimmed <- trimws(col)
                na_mask <- is.na(trimmed) | (trimmed %in% missing_tokens)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) trimmed else trimmed[!na_mask]
            } else if (is.factor(col)) {
                lvls <- trimws(levels(col))
                bad_lvls <- which(is.na(lvls) | (lvls %in% missing_tokens))
                col_int <- as.integer(col)
                na_mask <- if (length(bad_lvls) > 0L) is.na(col_int) | (col_int %in% bad_lvls) else is.na(col_int)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) lvls[col_int] else lvls[col_int[!na_mask]]
            } else {
                na_mask <- is.na(col)
                na_count_i <- sum(na_mask)
                non_na <- if (na_count_i == 0L) col else col[!na_mask]
            }

            if (na_count_i > 0L && total_rows > 0L) {
                row_has_na <- row_has_na | na_mask
            }

            non_na_n <- total_rows - na_count_i
            non_na_unique_i <- if (non_na_n <= 0L) 0L else as.integer(data.table::uniqueN(non_na))
            na_pct_i <- if (total_rows > 0L) round(na_count_i / total_rows, 4) else 0
            valid_num_i <- if (is_num_i) 1L else 0L
            valid_zv_i <- 0L

            if (is_num_i && non_na_n > 0L) {
                xf <- if (all(is.finite(non_na))) non_na else non_na[is.finite(non_na)]
                if (length(xf) > 0L) {
                    rng <- range(xf)
                    col_min[k] <- round(rng[1L], 4)
                    col_max[k] <- round(rng[2L], 4)
                    col_median[k] <- round(stats::median(xf), 4)
                    if (length(xf) >= 2L && rng[2L] != rng[1L]) {
                        valid_zv_i <- 1L
                    }
                }
            }

            valid_10p_i <- if (total_rows > 0L && (non_na_unique_i < total_rows / 10 || (non_na_unique_i >= 2L && non_na_unique_i <= 5L && total_rows <= 25L))) 1L else 0L
            is_const_i <- if (non_na_unique_i <= 1L) 1L else 0L

            orig_name <- fileHeader$original[k]
            is_id_i <- 0L
            if (total_rows >= 5L && na_count_i == 0L && non_na_unique_i == non_na_n) {
                if (valid_num_i == 0L ||
                    grepl(id_name_pattern, orig_name, ignore.case = TRUE) ||
                    (is_num_i && all(is.finite(col)) && all(col == floor(col)) && {
                        sc <- sort(as.double(col))
                        length(unique(diff(sc))) == 1L && sc[1L] %in% c(0, 1)
                    })) {
                    is_id_i <- 1L
                }
            }

            dtype_i <- if (is_const_i == 1L) {
                "constant"
            } else if (is_id_i == 1L && valid_num_i == 0L) {
                "text_id"
            } else if (non_na_unique_i == 2L) {
                "binary"
            } else if (valid_num_i == 1L && non_na_unique_i > 2L) {
                "numeric"
            } else {
                "categorical"
            }

            col_unique_count[k] <- as.numeric(non_na_unique_i)
            col_non_na_unique[k] <- non_na_unique_i
            col_valid_numeric[k] <- valid_num_i
            col_valid_zv[k] <- valid_zv_i
            col_valid_10p[k] <- valid_10p_i
            col_na_count[k] <- as.integer(na_count_i)
            col_na_pct[k] <- na_pct_i
            col_is_constant[k] <- is_const_i
            col_is_id_like[k] <- is_id_i
            col_data_type[k] <- dtype_i

            if (non_na_unique_i >= 2L && non_na_unique_i <= 12L && top_levels_filled < max_top_levels_cols) {
                vals_chr <- as.character(non_na)
                u_vals <- unique(vals_chr)
                cnts <- tabulate(match(vals_chr, u_vals), nbins = length(u_vals))
                ord_lvl <- order(-cnts, u_vals)
                u_vals <- u_vals[ord_lvl]
                cnts <- cnts[ord_lvl]
                pcts <- if (non_na_n > 0L) round(100 * cnts / non_na_n, 1) else rep(0, length(cnts))
                top_levels_list[[k]] <- data.frame(
                    label = u_vals,
                    count = as.integer(cnts),
                    pct = as.numeric(pcts),
                    stringsAsFactors = FALSE
                )
                min_cnt <- cnts[length(cnts)]
                col_min_class_count[k] <- as.integer(min_cnt)
                col_imbalance_ratio[k] <- if (min_cnt > 0L) round(cnts[1L] / min_cnt, 2) else NA_real_
                top_levels_filled <- top_levels_filled + 1L
            }
        }

        # Fold any dataset columns missing from fileHeader into row completeness & overall NA count
        extra_na_cells <- 0
        unmatched_ds_idx <- setdiff(seq_len(total_cols), col_match_idx[!is.na(col_match_idx)])
        for (ds_idx in unmatched_ds_idx) {
            col <- dataset[[ds_idx]]
            if (is.character(col)) {
                trimmed <- trimws(col)
                na_mask <- is.na(trimmed) | (trimmed %in% missing_tokens)
            } else if (is.factor(col)) {
                lvls <- trimws(levels(col))
                bad_lvls <- which(is.na(lvls) | (lvls %in% missing_tokens))
                col_int <- as.integer(col)
                na_mask <- if (length(bad_lvls) > 0L) is.na(col_int) | (col_int %in% bad_lvls) else is.na(col_int)
            } else {
                na_mask <- is.na(col)
            }
            na_c <- sum(na_mask)
            if (na_c > 0L && total_rows > 0L) {
                row_has_na <- row_has_na | na_mask
                extra_na_cells <- extra_na_cells + as.double(na_c)
            }
        }
        message("==> Completed Step 5: Columns profiled in ", Sys.time() - step_time)

        # Step 7 - Prepare Response Data
        message("==> Step 7: Preparing response data")
        step_time <- Sys.time()
        columns_df <- fileHeader
        columns_df$unique_count <- col_unique_count
        columns_df$non_na_unique <- col_non_na_unique
        columns_df$valid_numeric <- col_valid_numeric
        columns_df$valid_zv <- col_valid_zv
        columns_df$valid_10p <- col_valid_10p
        columns_df$na_count <- col_na_count
        columns_df$na_percentage <- col_na_pct
        columns_df$is_constant <- col_is_constant
        columns_df$is_id_like <- col_is_id_like
        columns_df$data_type <- col_data_type
        columns_df$min <- col_min
        columns_df$median <- col_median
        columns_df$max <- col_max
        columns_df$min_class_count <- col_min_class_count
        columns_df$imbalance_ratio <- col_imbalance_ratio
        columns_df$top_levels <- I(top_levels_list)

        if (nrow(columns_df) > 0L) {
            ord_cols <- order(columns_df$valid_10p, decreasing = TRUE)
            columns_df <- columns_df[ord_cols, , drop = FALSE]
            rownames(columns_df) <- NULL
        }
        response_data$columns <- columns_df

        matched_mask <- !is.na(col_match_idx) & !duplicated(col_match_idx)
        total_cells <- as.double(total_rows) * as.double(total_cols)
        total_na_cells <- sum(as.double(col_na_count[matched_mask])) + extra_na_cells
        complete_rows <- as.integer(sum(!row_has_na))

        response_data$summary <- list(
            total_rows = total_rows,
            total_cols = total_cols,
            numeric_cols = as.integer(sum(col_data_type[matched_mask] == "numeric")),
            categorical_cols = as.integer(sum(col_data_type[matched_mask] == "categorical")),
            binary_cols = as.integer(sum(col_data_type[matched_mask] == "binary")),
            id_like_cols = as.integer(sum(col_is_id_like[matched_mask] == 1L)),
            zero_variance_cols = as.integer(sum(col_is_constant[matched_mask] == 1L)),
            high_na_cols = as.integer(sum(col_na_pct[matched_mask] > 0.30)),
            overall_na_pct = if (total_cells > 0) round(100 * total_na_cells / total_cells, 2) else 0,
            complete_rows = complete_rows,
            complete_rows_pct = if (total_rows > 0L) round(100 * complete_rows / total_rows, 1) else 0,
            sample_feature_ratio = round(total_rows / max(1L, total_cols), 3),
            is_high_dimensional = isTRUE(total_cols > total_rows * 2L)
        )
        message("==> Completed Step 7: Response data prepared in ", Sys.time() - step_time)

        # Save downloadable .Rdata first, then atomically publish unified profile .rds cache
        rdata_path <- tempfile(pattern = save_obj_hash_prefix, tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            columns = response_data$columns,
            summary = response_data$summary,
            settings = settings,
            fileHeader = fileHeader
        )
        saveCachedList(rdata_path, processingData)
        response_data$saveObjectHash <- sub("\\.Rdata$", "", basename(rdata_path), ignore.case = TRUE)

        atomicSaveRDS(response_data, profile_cache_path)

        return (list(success = TRUE, message = response_data))
    }
)


#* Plot tableplot
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/overview/render-plot
pandora$handle$plots$editing$overview$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        start_time <- Sys.time()
        message("==> Step 1: Function start at ", start_time)

        response_data <- list(
            table_plot = NULL, table_plot_png = NULL, 
            distribution_plot = NULL, distribution_plot_png = NULL,
            saveObjectHash = NULL)

        selectedFileID <- if("selectedFileID" %in% names(args)) as.numeric(args$selectedFileID) else 0
        settings <- if("settings" %in% names(args)) jsonlite::fromJSON(args$settings) else NULL

        # Default settings
        settings$selectedColumns <- if(is_var_empty(settings$selectedColumns)) NULL else settings$selectedColumns
        settings$cutOffColumnSize <- if(is_var_empty(settings$cutOffColumnSize)) 50 else settings$cutOffColumnSize
        settings$groupingVariable <- if(is_var_empty(settings$groupingVariable)) NULL else settings$groupingVariable
        settings$preProcessDataset <- if(is_var_empty(settings$preProcessDataset)) NULL else settings$preProcessDataset
        settings$fontSize <- if(is_var_empty(settings$fontSize)) 12 else settings$fontSize
        settings$theme <- if(is_var_empty(settings$theme)) "theme_gray" else settings$theme
        settings$colorPalette <- if(is_var_empty(settings$colorPalette)) "RdPu" else settings$colorPalette
        settings$aspect_ratio <- if(is_var_empty(settings$aspect_ratio)) 1 else settings$aspect_ratio

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        # Step 2 - Retrieve file details (include file identity in cache key)
        message("==> Step 2: Retrieving file details")
        step_time <- Sys.time()
        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")

        # Generate unique hashes for caching
        plot_unique_hash <- list(
            table_plot = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_table_plot_v2"), algo = "md5", serialize = FALSE),
            distribution_plot = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_distribution_plot_v2"), algo = "md5", serialize = FALSE),
            saveObjectHash = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_render_plot_v2"), algo = "md5", serialize = FALSE)
        )
        message("==> Completed Step 2: Hash generation took ", Sys.time() - step_time)

        # Step 3 - Check cached response (bypass when forceRefresh is truthy)
        message("==> Step 3: Checking cache")
        step_time <- Sys.time()
        if (isTRUE(force_refresh)) {
            tmp_dir_clean <- resolve_plots_cache_dir()
            for (h_val in unlist(plot_unique_hash)) {
                old_files <- list.files(tmp_dir_clean, full.names = TRUE, pattern = paste0("^", h_val))
                if (length(old_files) > 0L) invisible(unlink(old_files))
            }
        } else {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 5)
            if (is.list(resp_check)) {
                message("==> Serving request from cache")
                return(resp_check)
            }
        }
        message("==> Completed Step 3: Cache check took ", Sys.time() - step_time)

        # Step 4 - Download dataset
        message("==> Step 4: Downloading dataset")
        step_time <- Sys.time()
        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }
        message("==> Completed Step 4: File details retrieval took ", Sys.time() - step_time)

        # Step 5 - Process file header
        message("==> Step 5: Processing file header")
        step_time <- Sys.time()
        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply(fileHeader$header$formatted, data.frame) %>%
            subset(select = -c(.id)) %>%
            mutate(unique_count = as.numeric(unique_count), position = as.numeric(position),
                   remapped = as.character(remapped), original = as.character(original))
        message("==> Completed Step 5: File header processing took ", Sys.time() - step_time)

        # Step 6 - Load dataset
        message("==> Step 6: Loading dataset")
        step_time <- Sys.time()
        dataset <- loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
        message("==> Completed Step 6: Dataset loading took ", Sys.time() - step_time)

        # Step 7 - Prepare columns and grouping variable
        message("==> Step 7: Preparing columns and grouping variable")
        step_time <- Sys.time()
        if(!is_null(settings$groupingVariable)){
            settings$groupingVariable <- fileHeader %>% filter(remapped %in% settings$groupingVariable) %>% pull(remapped)
        }
        if(is_null(settings$selectedColumns)) {
            cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
            candidateHeader <- if (!is_null(settings$groupingVariable)) {
                fileHeader %>% filter(!(remapped %in% settings$groupingVariable))
            } else {
                fileHeader
            }
            selectedColumns <- candidateHeader %>%
                arrange(desc(unique_count), position) %>%
                slice_head(n = cutoff_n) %>%
                arrange(position) %>%
                select(remapped)
            settings$selectedColumns <- selectedColumns$remapped
        }
        message("==> Completed Step 7: Columns and grouping preparation took ", Sys.time() - step_time)

        # Step 8 - Filter and preprocess dataset (fix preProcessedData -> preProcessDataset & exclude groupingVariable)
        message("==> Step 8: Filtering and preprocessing dataset")
        step_time <- Sys.time()
        dataset_filtered <- dataset[, names(dataset) %in% c(settings$selectedColumns, settings$groupingVariable), drop = FALSE]
        if (!is.null(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
            if (is.character(settings$preProcessDataset)) {
                pp_res <- preProcessResample(dataset_filtered, settings$preProcessDataset, settings$groupingVariable, settings$groupingVariable)
                if (!is.null(pp_res$datasetData)) {
                    dataset_filtered <- pp_res$datasetData
                }
            } else if (isTRUE(settings$preProcessDataset)) {
                pp_res <- preProcessResample(dataset_filtered, c("medianImpute", "center", "scale"), settings$groupingVariable, settings$groupingVariable)
                if (!is.null(pp_res$datasetData)) {
                    dataset_filtered <- pp_res$datasetData
                }
            }
        }
        message("==> Completed Step 8: Dataset filtering/preprocessing took ", Sys.time() - step_time)

        # Step 9 - Render table plot
        message("==> Step 9: Rendering table plot")
        step_time <- Sys.time()
        rendered_plot_tableplot <- plot_tableplot(dataset_filtered, settings, fileHeader)
        if(rendered_plot_tableplot$status == TRUE){
            tmp_path <- tempfile(pattern = plot_unique_hash[["table_plot"]], tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
            save_tableplot_info <- save_tableplot(rendered_plot_tableplot$data, tmp_path, settings)
            if(save_tableplot_info$status == TRUE){
                response_data$table_plot = optimizeSVGFile(tmp_path)
                response_data$table_plot_png =  convertSVGtoPNG(tmp_path)
            }
        }
        message("==> Completed Step 9: Table plot rendering took ", Sys.time() - step_time)

        # Step 10 - Render distribution plot
        message("==> Step 10: Rendering distribution plot")
        step_time <- Sys.time()
        rendered_plot_matrix <- plot_matrix_plot(dataset_filtered, settings, fileHeader)
        if(!is.null(rendered_plot_matrix)){
            tmp_path <- tempfile(pattern = plot_unique_hash[["distribution_plot"]], tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
            message("==> Saving distribution plot to ", tmp_path)
            
            svg(tmp_path, width = 12 * settings$aspect_ratio, height = 12, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
            tryCatch({
                print(rendered_plot_matrix)
            }, finally = {
                if (grDevices::dev.cur() > 1L) grDevices::dev.off()
            })
            
            message("==> Optimizing SVG file")
            response_data$distribution_plot = optimizeSVGFile(tmp_path)
            message("==> Converting SVG to PNG")
            response_data$distribution_plot_png = convertSVGtoPNG(tmp_path)
        }
        message("==> Completed Step 10: Distribution plot rendering took ", Sys.time() - step_time)

        # Step 11 - Save cached data
        message("==> Step 11: Caching data")
        step_time <- Sys.time()
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = resolve_plots_cache_dir(), fileext = ".Rdata")
        processingData <- list(
            plot_tableplot = if (exists("rendered_plot_tableplot") && length(rendered_plot_tableplot) > 0) rendered_plot_tableplot else FALSE,
            plot_matrix = if (exists("rendered_plot_matrix") && length(rendered_plot_matrix) > 0) rendered_plot_matrix else FALSE,
            settings = if (exists("settings") && length(settings) > 0) settings else FALSE,
            dataset_filtered_processed = if (exists("dataset_filtered") && length(dataset_filtered) > 0) dataset_filtered else FALSE
        )
        saveCachedList(tmp_path, processingData)
        response_data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path)) - 6)
        message("==> Completed Step 11: Data caching took ", Sys.time() - step_time)

        # Final Step - Return response
        end_time <- Sys.time()
        total_time <- end_time - start_time
        message("==> Function completed in total time: ", total_time)

        return(list(success = TRUE, message = response_data))
    }
)
