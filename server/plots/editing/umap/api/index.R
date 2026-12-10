#* Generate UMAP plot with endotype clustering, marker differential table, heatmap & SIMON handoff
#' @post /plots/editing/umap/renderPlot
pandora$handle$plots$editing$umap$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        start_time <- Sys.time()
        message("==> Start rendering UMAP plot")

        res.data <- list(
            umap_plot = list(
                main_plot = list(name = NULL, train = NULL)
            ),
            umap_cluster_plot = NULL, umap_cluster_plot_png = NULL,
            umap_cluster_heatmap_plot = NULL, umap_cluster_heatmap_plot_png = NULL,
            cluster_marker_heatmap = NULL, cluster_marker_heatmap_png = NULL,
            cluster_features_means = NULL, cluster_features_means_png = NULL,
            cluster_features_means_separated = NULL, cluster_features_means_separated_png = NULL,
            markerTable = list(),
            markerSummary = NULL,
            avg_silhouette_score = NULL,
            modularity = NULL,
            num_clusters = NULL,
            clusterSpace = NULL,
            clusteringMethod = NULL,
            saveDatasetHash = NULL,
            saveMarkerTableHash = NULL,
            simonHandoff = NULL,
            interactiveData = stats::setNames(list(), character(0))
        )

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
        }

        safe_atomic_save_rdata <- function(data, path) {
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            save(data, file = tmp_f, compress = FALSE)
            tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            invisible(path)
        }

        safe_atomic_write_csv <- function(df, path) {
            if (exists("pandora_neutralize_csv_df", mode = "function")) {
                df <- pandora_neutralize_csv_df(df)
            }
            if (exists("atomicWriteCSV", mode = "function")) {
                return(atomicWriteCSV(df, path))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            utils::write.csv(df, file = tmp_f, row.names = FALSE, na = "")
            tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            invisible(path)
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

            if (is.null(chosen_col)) {
                return(paste0("Row ", row_idx))
            }
            lbl <- trimws(as.character(raw_df[[chosen_col]][row_idx]))
            missing_lbl <- is.na(lbl) | !nzchar(lbl)
            if (any(missing_lbl)) {
                lbl[missing_lbl] <- paste0("Row ", row_idx[missing_lbl])
            }
            too_long <- nchar(lbl, type = "chars", allowNA = TRUE) > 64L
            too_long[is.na(too_long)] <- FALSE
            if (any(too_long)) {
                lbl[too_long] <- paste0(substr(lbl[too_long], 1L, 61L), "...")
            }
            as.character(lbl)
        }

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
        if (!is.list(settings)) settings <- list()

        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        }
        raw_cut_umap <- suppressWarnings(as.integer(if (is_var_empty(settings$cutOffColumnSize)) 50000 else settings$cutOffColumnSize)[1L])
        settings$cutOffColumnSize <- if (is.na(raw_cut_umap) || raw_cut_umap < 2L) 50000L else min(50000L, raw_cut_umap)
        if(is_var_empty(settings$excludedColumns) == TRUE){
            settings$excludedColumns = NULL
        }
        if(is_var_empty(settings$groupingVariables) == TRUE){
            settings$groupingVariables = NULL
        }
        if(is_var_empty(settings$colorVariables) == TRUE){
            settings$colorVariables = NULL
        }
        if(is_var_empty(settings$fontSize) == TRUE){
            settings$fontSize <- 12
        }
        raw_pt <- suppressWarnings(as.numeric(settings$pointSize))
        if (length(raw_pt) != 1L || is.na(raw_pt) || !is.finite(raw_pt)) {
            settings$pointSize <- 2.5
        } else {
            settings$pointSize <- min(10, max(0.5, raw_pt))
        }
        if(is_var_empty(settings$seed) == TRUE){
            settings$seed <- 1337L
        }
        if(is_var_empty(settings$theme) == TRUE){
            settings$theme <- "theme_gray"
        }
        if(is_var_empty(settings$colorPalette) == TRUE){
            settings$colorPalette <- "RdPu"
        }
        if(is_var_empty(settings$aspect_ratio) == TRUE){
            settings$aspect_ratio <- 1
        }
        if(is_var_empty(settings$removeNA) == TRUE){
            settings$removeNA = TRUE
        }
        if(is_var_empty(settings$plot_size) == TRUE){
            settings$plot_size <- 12
        }
        if(is_var_empty(settings$selectedPartitionSplit) == TRUE){
            settings$selectedPartitionSplit <- 85
        }
        if(is_var_empty(settings$pca_clusters) == TRUE){
            settings$pca_clusters <- 25
        }
        if(is_var_empty(settings$includeOtherGroups) == TRUE){
            settings$includeOtherGroups <- FALSE
        }
        if(is_var_empty(settings$anyNAValues) == TRUE){
            settings$anyNAValues <- FALSE
        }
        if(is_var_empty(settings$categoricalVariables) == TRUE){
            settings$categoricalVariables <- FALSE
        }

        dims <- pandora_clamp_plot_dims(settings$plot_size, settings$aspect_ratio, default_size = 12, default_ratio = 1)
        settings$plot_size <- dims$plot_size
        settings$aspect_ratio <- dims$aspect_ratio
        raw_pca_cl <- suppressWarnings(as.integer(settings$pca_clusters)[1L])
        settings$pca_clusters <- if (is.na(raw_pca_cl) || raw_pca_cl < 2L) 25L else min(200L, raw_pca_cl)
        settings <- normalize_clustering_settings(settings, default_space_mode = "auto_umap", default_knn = 30L)

        force_refresh <- isTRUE(if (is.list(settings)) settings$forceRefresh else FALSE) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        # Step 1 - Get file details from database (include file identity in cache key)
        message("==> Retrieving file details from database")
        db_time <- Sys.time()

        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = FALSE))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")
        cache_key_base <- pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_v3"), uid = req$uid, hex_len = 40L)

        plot_unique_hash <- list(
            umap_plot = list(
                main_plot = list(
                    train = digest::digest(paste0(cache_key_base, "_umap_plot_main_plot_train"), algo="md5", serialize=F)
                )
            ),
            umap_cluster_plot = digest::digest(paste0(cache_key_base, "_umap_cluster_plot"), algo="md5", serialize=F),
            umap_cluster_heatmap_plot = digest::digest(paste0(cache_key_base, "_umap_cluster_heatmap_plot"), algo="md5", serialize=F),
            cluster_marker_heatmap = digest::digest(paste0(cache_key_base, "_umap_cluster_marker_heatmap"), algo="md5", serialize=F),
            cluster_features_means = digest::digest(paste0(cache_key_base, "_umap_cluster_features_means"), algo="md5", serialize=F),
            cluster_features_means_separated = digest::digest(paste0(cache_key_base, "_umap_cluster_features_means_separated"), algo="md5", serialize=F),
            saveObjectHash = digest::digest(paste0(cache_key_base, "_editing_umap_render_plot"), algo="md5", serialize=F),
            saveDatasetHash = digest::digest(paste0(cache_key_base, "_editing_umap_dataset_export"), algo="md5", serialize=F),
            saveMarkerTableHash = digest::digest(paste0(cache_key_base, "_editing_umap_marker_table"), algo="md5", serialize=F)
        )

        if(!is.null(settings$groupingVariables)){
            for(groupVariable in settings$groupingVariables){
                res.data$umap_plot[[groupVariable]] <- list(name = NULL, train = NULL, test = NULL, text = NULL)

                plot_unique_hash$umap_plot[[groupVariable]]$train <- digest::digest(paste0(cache_key_base, "_umap_plot_train",groupVariable), algo="md5", serialize=F)
                plot_unique_hash$umap_plot[[groupVariable]]$test <- digest::digest(paste0(cache_key_base, "_umap_plot_test",groupVariable), algo="md5", serialize=F)
            }
        }

        resp_cache_path <- file.path(cache_dir, paste0("umap_resp_v3_", digest::digest(cache_key_base, algo = "md5", serialize = FALSE), ".rds"))
        try_read_cached <- function() {
            if (isTRUE(force_refresh) || !file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            ds_hash_ok <- !is.null(resp_check$message$saveDatasetHash) &&
                file.exists(file.path(cache_dir, paste0(resp_check$message$saveDatasetHash, ".csv")))
            mt_hash_ok <- is.null(resp_check$message$saveMarkerTableHash) ||
                file.exists(file.path(cache_dir, paste0(resp_check$message$saveMarkerTableHash, ".csv")))
            if (is.list(resp_check) && isTRUE(resp_check$success) && ds_hash_ok && mt_hash_ok) {
                try(pandora_register_temp_artifact(req$uid, file.path(cache_dir, paste0(resp_check$message$saveDatasetHash, ".csv")), "text/csv; charset=utf-8", resp_check$message$saveDatasetHash), silent = TRUE)
                if (!is.null(resp_check$message$saveMarkerTableHash)) {
                    try(pandora_register_temp_artifact(req$uid, file.path(cache_dir, paste0(resp_check$message$saveMarkerTableHash, ".csv")), "text/csv; charset=utf-8", resp_check$message$saveMarkerTableHash), silent = TRUE)
                }
                message("==> Serving UMAP response from cache")
                return(resp_check)
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        pandora_with_cache_lock(paste0("umap:", resp_cache_path), {
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }
        if (isTRUE(force_refresh) && file.exists(resp_cache_path)) {
            invisible(unlink(resp_cache_path))
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = FALSE))
        }
        message("==> Retrieved file details in ", Sys.time() - db_time)

        # Step 2 - Process file header
        message("==> Processing file header")
        header_time <- Sys.time()
        fileHeaderRaw <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fmt_hdr <- fileHeaderRaw$header$formatted
        if (is.null(fmt_hdr) || length(fmt_hdr) == 0L) {
            fileHeader <- data.frame(
                original = character(0),
                position = numeric(0),
                remapped = character(0),
                unique_count = numeric(0),
                stringsAsFactors = FALSE
            )
        } else if (is.data.frame(fmt_hdr)) {
            fileHeader <- as.data.frame(fmt_hdr, stringsAsFactors = FALSE)
        } else {
            fmt_rows <- lapply(fmt_hdr, function(el) {
                if (is.null(el) || length(el) == 0L) return(NULL)
                if (is.atomic(el) && !is.null(names(el))) el <- as.list(el)
                if (!is.list(el) || length(el) == 0L) return(NULL)
                el_clean <- lapply(el, function(v) {
                    if (is.null(v) || length(v) == 0L) return(NA)
                    if (is.list(v)) {
                        v <- unlist(v, use.names = FALSE)
                        if (length(v) == 0L) return(NA)
                    }
                    v[[1L]]
                })
                if (length(el_clean) == 0L) return(NULL)
                as.data.frame(el_clean, stringsAsFactors = FALSE)
            })
            fmt_rows <- Filter(Negate(is.null), fmt_rows)
            fileHeader <- if (length(fmt_rows) > 0L) {
                as.data.frame(data.table::rbindlist(fmt_rows, fill = TRUE), stringsAsFactors = FALSE)
            } else {
                data.frame(original = character(0), position = numeric(0), remapped = character(0), unique_count = numeric(0), stringsAsFactors = FALSE)
            }
        }
        if (".id" %in% names(fileHeader)) {
            fileHeader$.id <- NULL
        }
        for (req_col in c("remapped", "original")) {
            if (!(req_col %in% names(fileHeader))) {
                fileHeader[[req_col]] <- if (nrow(fileHeader) == 0L) character(0) else NA_character_
            }
            if (is.data.frame(fileHeader[[req_col]])) {
                df_col <- fileHeader[[req_col]]
                fileHeader[[req_col]] <- if (ncol(df_col) == 0L) {
                    rep(NA_character_, nrow(fileHeader))
                } else {
                    vapply(seq_len(nrow(df_col)), function(i) {
                        v <- unlist(df_col[i, , drop = FALSE], recursive = TRUE, use.names = FALSE)
                        if (length(v) > 0L) v <- v[!is.na(v)]
                        if (length(v) == 0L) return(NA_character_)
                        as.character(v[[1L]])
                    }, character(1))
                }
            } else if (is.list(fileHeader[[req_col]])) {
                fileHeader[[req_col]] <- vapply(fileHeader[[req_col]], function(v) {
                    if (is.null(v) || length(v) == 0L) return(NA_character_)
                    if (is.list(v)) {
                        v <- unlist(v, use.names = FALSE)
                        if (length(v) == 0L) return(NA_character_)
                    }
                    as.character(v[[1L]])
                }, character(1))
            } else {
                fileHeader[[req_col]] <- as.character(fileHeader[[req_col]])
            }
            fileHeader[[req_col]][is.na(fileHeader[[req_col]])] <- ""
        }
        for (req_col in c("unique_count", "position")) {
            if (!(req_col %in% names(fileHeader))) {
                fileHeader[[req_col]] <- if (nrow(fileHeader) == 0L) numeric(0) else NA_real_
            }
            if (is.data.frame(fileHeader[[req_col]])) {
                df_col <- fileHeader[[req_col]]
                fileHeader[[req_col]] <- if (ncol(df_col) == 0L) {
                    rep(NA_real_, nrow(fileHeader))
                } else {
                    vapply(seq_len(nrow(df_col)), function(i) {
                        v <- unlist(df_col[i, , drop = FALSE], recursive = TRUE, use.names = FALSE)
                        if (length(v) > 0L) v <- v[!is.na(v)]
                        if (length(v) == 0L) return(NA_real_)
                        suppressWarnings(as.numeric(v[[1L]]))
                    }, numeric(1))
                }
            } else if (is.list(fileHeader[[req_col]])) {
                fileHeader[[req_col]] <- vapply(fileHeader[[req_col]], function(v) {
                    if (is.null(v) || length(v) == 0L) return(NA_real_)
                    if (is.list(v)) {
                        v <- unlist(v, use.names = FALSE)
                        if (length(v) == 0L) return(NA_real_)
                    }
                    suppressWarnings(as.numeric(v[[1L]]))
                }, numeric(1))
            } else {
                fileHeader[[req_col]] <- suppressWarnings(as.numeric(fileHeader[[req_col]]))
            }
        }
        orig_by_remapped <- umap_build_orig_by_remapped(fileHeader)
        message("==> Processed file header in ", Sys.time() - header_time)

        # Step 3 - Filter grouping variables in settings
        message("==> Filtering grouping variables")
        group_time <- Sys.time()
        auto_select_cols <- is_null(settings$selectedColumns)
        if(!is.null(settings$groupingVariables)){
            settings$groupingVariables <- fileHeader %>% filter(remapped %in% settings$groupingVariables)
            settings$groupingVariables <- settings$groupingVariables$remapped
        }

        # Remove grouping variables from selectedColumns, excludedColumns, and colorVariables
        if(!is_null(settings$groupingVariables)) {
            if(!auto_select_cols && !is_null(settings$selectedColumns)) {
                settings$selectedColumns <- setdiff(settings$selectedColumns, settings$groupingVariables)
            }
            if(!is_null(settings$excludedColumns)) {
                settings$excludedColumns <- setdiff(settings$excludedColumns, settings$groupingVariables)
            }
            if(!is_null(settings$colorVariables)) {
                settings$colorVariables <- setdiff(settings$colorVariables, settings$groupingVariables)
            }
        }

        # Remove any excluded columns from selected columns
        if(!auto_select_cols && !is_null(settings$excludedColumns)) {
            settings$selectedColumns <- setdiff(settings$selectedColumns, settings$excludedColumns)
        }
        message("==> Grouping variables filtered in ", Sys.time() - group_time)

        # Step 4 - Load dataset
        message("==> Loading dataset")
        load_data_time <- Sys.time()
        dataset <- loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
        # Drop wholly non-numeric candidate feature columns (e.g. string sample_id) before castAllStringsToNA() and complete.cases()
        # while keeping full `dataset` intact for build_sample_labels() and preserving groupingVariables/colorVariables
        cand_pool <- if (auto_select_cols) {
            setdiff(fileHeader$remapped, unique(c(settings$groupingVariables, settings$excludedColumns)))
        } else {
            as.character(settings$selectedColumns)
        }
        cand_cols <- intersect(as.character(cand_pool), names(dataset))
        if (length(cand_cols) > 0L) {
            is_num_cand <- vapply(cand_cols, function(cn) {
                col <- dataset[[cn]]
                if (is.numeric(col) || is.integer(col)) {
                    any(is.finite(col))
                } else if (is.logical(col)) {
                    FALSE
                } else {
                    any(is.finite(suppressWarnings(as.numeric(as.character(col)))))
                }
            }, logical(1))
            valid_num_cols <- cand_cols[is_num_cand]
        } else {
            valid_num_cols <- character(0)
        }

        if (auto_select_cols) {
            cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
            selectedColumns <- fileHeader %>%
                filter(remapped %in% valid_num_cols) %>%
                arrange(desc(unique_count), position) %>%
                slice_head(n = cutoff_n) %>%
                arrange(position) %>%
                select(remapped)
            settings$selectedColumns <- selectedColumns$remapped
        } else {
            settings$selectedColumns <- valid_num_cols
        }
        if (is.null(settings$selectedColumns) || length(settings$selectedColumns) < 2L) {
            print("==> Not enough numeric columns to proceed with UMAP analysis")
            return(list(success = FALSE, message = "Not enough numeric columns (need at least 2) to run UMAP.", details = FALSE))
        }
        keep_cols <- unique(c(settings$selectedColumns, settings$groupingVariables, settings$colorVariables))
        dataset_raw <- dataset[, names(dataset) %in% keep_cols, drop = FALSE]
        vars_to_cast <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
        if (is.null(vars_to_cast) || length(vars_to_cast) == 0L) vars_to_cast <- character(0)
        if (exists("castAllStringsToNA", mode = "function")) {
            dataset_raw <- castAllStringsToNA(dataset_raw, vars_to_cast)
        }
        message("==> Dataset loaded in ", Sys.time() - load_data_time)

        # Prefix numeric grouping variables so they are treated as categorical labels
        num_test <- dataset_raw %>% select(where(is.numeric))
        for (groupVariable in settings$groupingVariables) {
            if(groupVariable %in% names(num_test)){
                dataset_raw[[groupVariable]] <- ifelse(
                    is.na(dataset_raw[[groupVariable]]),
                    NA_character_,
                    paste("g", dataset_raw[[groupVariable]], sep = "_")
                )
            }
        }

        has_preprocess <- !is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L

        # Step 5 - Full-dataset preprocessing ONLY for the unsupervised main_plot (no train/test split)
        dataset_filtered <- dataset_raw
        main_kept_rows <- seq_len(nrow(dataset))
        if(has_preprocess){
            message("==> Preprocessing full dataset for main unsupervised UMAP plot")
            preprocess_time <- Sys.time()
            exclude_pp <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
            preProcessMapping <- preProcessResample(dataset_filtered, settings$preProcessDataset, settings$groupingVariables, exclude_pp)
            dataset_filtered <- preProcessMapping$datasetData
            message("==> Dataset preprocessed in ", Sys.time() - preprocess_time)
        }

        # Step 6 - Remove NA values if specified (for full unsupervised main_plot)
        if(isTRUE(settings$removeNA)){
            message("==> Removing NA values")
            na_time <- Sys.time()
            cc_main <- stats::complete.cases(dataset_filtered)
            main_kept_rows <- main_kept_rows[cc_main]
            dataset_filtered <- dataset_filtered[cc_main, , drop = FALSE]
            message("==> NA values removed in ", Sys.time() - na_time)
        }

        if(nrow(dataset_filtered) <= 2L) {
            print("==> Not enough rows to proceed with UMAP analysis")
            return (list(success = FALSE, message = "Not enough complete rows remaining after NA filtering (need at least 3). Enable imputation or disable Remove NA.", details = FALSE))
        }
        dataset_aligned <- dataset[main_kept_rows, , drop = FALSE]

        # Ensure reproducible train/test splits and UMAP embeddings
        seed_val <- suppressWarnings(as.integer(settings$seed))
        if (length(seed_val) != 1L || is.na(seed_val)) seed_val <- 1337L
        set.seed(seed_val)

        # For supervised train/test UMAP splits, split RAW data FIRST and fit preprocessing ONLY on training (zero leakage)
        data_training <- list()
        data_testing <- list()
        train_kept_rows <- list()
        test_kept_rows <- list()
        if(as.numeric(settings$selectedPartitionSplit) < 100){
            if(!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L){
                groupingVariables <- settings$groupingVariables
                split_prop <- max(0.10, min(0.95, as.numeric(settings$selectedPartitionSplit) / 100))

                for(groupVariable in groupingVariables){
                    print(paste0("=====> Creating leak-free data partitions for grouping variable: ", groupVariable))
                    if(groupVariable %in% names(dataset_raw)){
                        sub_rows <- which(!is.na(dataset_raw[[groupVariable]]))
                        raw_sub <- dataset_raw[sub_rows, , drop = FALSE]
                        impute_methods <- c("bagImpute", "knnImpute", "medianImpute")
                        if (isTRUE(settings$removeNA) && (!has_preprocess || !any(settings$preProcessDataset %in% impute_methods))) {
                            cc_sub <- stats::complete.cases(raw_sub)
                            sub_rows <- sub_rows[cc_sub]
                            raw_sub <- raw_sub[cc_sub, , drop = FALSE]
                        }
                        if (nrow(raw_sub) <= 3L) {
                            settings$groupingVariables <- setdiff(settings$groupingVariables, groupVariable)
                            next
                        }

                        rownames(raw_sub) <- as.character(sub_rows)
                        partition_data <- createDataPartitions(raw_sub, groupVariable, split_prop)
                        tr_part <- partition_data$training
                        te_part <- partition_data$testing
                        tr_rows <- suppressWarnings(as.integer(rownames(tr_part)))
                        te_rows <- if (nrow(te_part) > 0L) suppressWarnings(as.integer(rownames(te_part))) else integer(0)

                        if (has_preprocess && nrow(tr_part) > 0L) {
                            exclude_pp <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
                            fit_pp <- preProcessResample(tr_part, settings$preProcessDataset, settings$groupingVariables, exclude_pp)
                            tr_part <- fit_pp$datasetData
                            if (nrow(te_part) > 0L) {
                                te_part <- applyPreProcessResample(te_part, fit_pp, exclude_pp)
                            }
                        }

                        if (isTRUE(settings$removeNA)) {
                            cc_tr <- stats::complete.cases(tr_part)
                            tr_rows <- tr_rows[cc_tr]
                            tr_part <- tr_part[cc_tr, , drop = FALSE]
                            if (nrow(te_part) > 0L) {
                                cc_te <- stats::complete.cases(te_part)
                                te_rows <- te_rows[cc_te]
                                te_part <- te_part[cc_te, , drop = FALSE]
                            }
                        }

                        if (nrow(tr_part) <= 2L) {
                            settings$groupingVariables <- setdiff(settings$groupingVariables, groupVariable)
                            next
                        }

                        data_training[[groupVariable]] <- tr_part
                        data_testing[[groupVariable]] <- te_part
                        train_kept_rows[[groupVariable]] <- tr_rows
                        test_kept_rows[[groupVariable]] <- te_rows

                        res.data$umap_plot[[groupVariable]]$text <- paste0(
                            "Partition split: ", round(split_prop, 4),
                            ". Total rows in Training: ", nrow(tr_part),
                            ". Total rows in Testing: ", nrow(te_part)
                        )
                    }else{
                        settings$groupingVariables <- setdiff(settings$groupingVariables, groupVariable)
                    }
                }
            }
        }else{
            data_training <- dataset_filtered
        }

        # Step 7 - Calculate and plot UMAP
        message("==> Calculating UMAP")
        umap_calc_time <- Sys.time()

        umap_calc <- list()
        ## Calculate main unsupervised umap
        umap_calc[["main_plot"]] <- calculate_umap(dataset_filtered, NULL, settings, fileHeader)
        message("==> UMAP calculation completed in ", Sys.time() - umap_calc_time)

        ## Plot main umap
        tmp_path <- plot_umap(
            umap_calc[["main_plot"]]$umap_data,
            umap_calc[["main_plot"]]$pca_result,
            umap_calc[["main_plot"]]$dataset,
            "train",
            NULL,
            settings,
            fileHeader,
            plot_unique_hash$umap_plot[["main_plot"]]$train,
            feature_cols = umap_calc[["main_plot"]]$feature_cols
        )

        res.data$umap_plot[["main_plot"]]$name <- "Main Plot"
        res.data$umap_plot[["main_plot"]]$train <- list(
            svg = optimizeSVGFile(tmp_path),
            png = convertSVGtoPNG(tmp_path)
        )

        ## Step 7B - Endotype Clustering, Marker Differential & Heatmap on Main UMAP
        main_obj <- umap_calc[["main_plot"]]
        emb_2d <- main_obj$umap_data$embedding[, 1:2, drop = FALSE]
        cluster_coords <- if (identical(settings$clusterSpace, "high_dim") && !is.null(main_obj$high_dim_matrix)) {
            main_obj$high_dim_matrix
        } else {
            emb_2d
        }
        umap_clust <- run_editing_clustering(
            info_df = main_obj$info.norm,
            cluster_coords = cluster_coords,
            emb_2d = emb_2d,
            dim1_col = "V1",
            dim2_col = "V2",
            dataset_aligned = dataset_aligned,
            calc_obj = main_obj,
            settings = settings
        )

        res.data$clusterSpace <- settings$clusterSpace
        res.data$clusteringMethod <- settings$clusterType
        res.data$avg_silhouette_score <- if (is.numeric(umap_clust$avg_silhouette_score) && is.finite(umap_clust$avg_silhouette_score)) {
            round(umap_clust$avg_silhouette_score, 4)
        } else {
            NA_real_
        }
        res.data$modularity <- if (is.numeric(umap_clust$modularity) && is.finite(umap_clust$modularity)) {
            round(umap_clust$modularity, 4)
        } else {
            NA_real_
        }
        res.data$num_clusters <- as.integer(umap_clust$num_clusters)

        # Attach pandora_cluster to dataset_with_clusters with original headers
        dataset_with_clusters <- dataset_aligned
        names(dataset_with_clusters) <- umap_map_dataset_names(names(dataset_with_clusters), orig_by_remapped)
        if ("pandora_cluster" %in% names(dataset_with_clusters)) {
            orig_target <- utils::tail(make.unique(c(names(dataset_with_clusters), "pandora_cluster_orig"), sep = "_"), 1L)
            names(dataset_with_clusters)[names(dataset_with_clusters) == "pandora_cluster"] <- orig_target
        }
        if (nrow(dataset_with_clusters) == nrow(umap_clust$info.norm)) {
            dataset_with_clusters$pandora_cluster <- as.character(umap_clust$info.norm$pandora_cluster)
            dataset_with_clusters <- remove_outliers_safe(dataset_with_clusters, settings)
        }

        data_for_heatmap <- remove_outliers_safe(umap_clust$info.norm, settings)

        # Plot clustered UMAP
        tmp_path <- plot_clustered_embedding(
            umap_clust$info.norm,
            umap_clust$cluster_data,
            "V1",
            "V2",
            "UMAP 1",
            "UMAP 2",
            settings,
            plot_unique_hash$umap_cluster_plot
        )
        res.data$umap_cluster_plot <- optimizeSVGFile(tmp_path)
        res.data$umap_cluster_plot_png <- convertSVGtoPNG(tmp_path)

        # Cluster heatmap
        tmp_path <- cluster_heatmap_shared(data_for_heatmap, settings, plot_unique_hash$umap_cluster_heatmap_plot, fileHeader = fileHeader, orig_by_remapped = main_obj$orig_by_remapped)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$umap_cluster_heatmap_plot <- optimizeSVGFile(tmp_path)
            res.data$umap_cluster_heatmap_plot_png <- convertSVGtoPNG(tmp_path)
        } else {
            res.data$umap_cluster_heatmap_plot <- FALSE
            res.data$umap_cluster_heatmap_plot_png <- FALSE
        }

        # Cluster feature means & fold-change
        tmp_path <- plot_cluster_features_means_shared(data_for_heatmap, settings, plot_unique_hash$cluster_features_means, fileHeader = fileHeader, orig_by_remapped = main_obj$orig_by_remapped)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$cluster_features_means <- optimizeSVGFile(tmp_path)
            res.data$cluster_features_means_png <- convertSVGtoPNG(tmp_path)
        } else {
            res.data$cluster_features_means <- FALSE
            res.data$cluster_features_means_png <- FALSE
        }

        tmp_path <- plot_cluster_features_means_separated_shared(data_for_heatmap, settings, plot_unique_hash$cluster_features_means_separated, fileHeader = fileHeader, orig_by_remapped = main_obj$orig_by_remapped)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$cluster_features_means_separated <- optimizeSVGFile(tmp_path)
            res.data$cluster_features_means_separated_png <- convertSVGtoPNG(tmp_path)
        } else {
            res.data$cluster_features_means_separated <- FALSE
            res.data$cluster_features_means_separated_png <- FALSE
        }

        # One-vs-rest Wilcoxon + Kruskal BH-FDR marker differential table & top-marker heatmap
        marker_res <- compute_cluster_marker_differential(
            feature_df = data_for_heatmap,
            cluster_vec = data_for_heatmap$pandora_cluster,
            feat_cols = main_obj$feature_cols
        )
        res.data$markerTable <- marker_res$json_table
        res.data$markerSummary <- marker_res$summary

        tmp_path <- plot_cluster_marker_heatmap(
            feature_df = data_for_heatmap,
            cluster_vec = data_for_heatmap$pandora_cluster,
            marker_table = marker_res$full_table,
            feat_cols = main_obj$feature_cols,
            settings = settings,
            tmp_hash = plot_unique_hash$cluster_marker_heatmap
        )
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$cluster_marker_heatmap <- optimizeSVGFile(tmp_path)
            res.data$cluster_marker_heatmap_png <- convertSVGtoPNG(tmp_path)
        } else {
            res.data$cluster_marker_heatmap <- FALSE
            res.data$cluster_marker_heatmap_png <- FALSE
        }

        umap_test_coords <- list()

        if(!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L){
            raw_orig_labels <- vapply(settings$groupingVariables, function(g) {
                mi <- match(g, fileHeader$remapped)
                if (!is.na(mi) && nzchar(trimws(as.character(fileHeader$original[mi])))) as.character(fileHeader$original[mi]) else as.character(g)
            }, character(1))
            has_dup_group_labels <- anyDuplicated(raw_orig_labels) > 0L

            for(groupVariable in settings$groupingVariables){
                message("==> Calculating UMAP for grouping variable: ", groupVariable)
                group_var_time <- Sys.time()

                mi_g <- match(groupVariable, fileHeader$remapped)
                raw_lbl <- if (!is.na(mi_g) && nzchar(trimws(as.character(fileHeader$original[mi_g])))) as.character(fileHeader$original[mi_g]) else as.character(groupVariable)
                groupingVariable_label <- if (has_dup_group_labels && (groupVariable %in% names(orig_by_remapped))) unname(orig_by_remapped[groupVariable]) else raw_lbl

                if(as.numeric(settings$selectedPartitionSplit) < 100){
                    umap_train_dataset <- data_training[[groupVariable]]
                }else{
                    umap_train_dataset <- dataset_filtered
                }

                ## Calculate umap for each target data for supervised dimension reduction (pass unambiguous remapped ID)
                umap_calc[[groupVariable]] <- calculate_umap(umap_train_dataset, groupVariable, settings, fileHeader)
                tmp_path <- plot_umap(
                    umap_calc[[groupVariable]]$umap_data,
                    umap_calc[[groupVariable]]$pca_result,
                    umap_calc[[groupVariable]]$dataset,
                    "train",
                    groupVariable,
                    settings,
                    fileHeader,
                    plot_unique_hash$umap_plot[[groupVariable]]$train,
                    feature_cols = umap_calc[[groupVariable]]$feature_cols
                )

                res.data$umap_plot[[groupVariable]]$name <- groupingVariable_label
                res.data$umap_plot[[groupVariable]]$train <- list(
                    svg = optimizeSVGFile(tmp_path),
                    png = convertSVGtoPNG(tmp_path)
                )

                if(as.numeric(settings$selectedPartitionSplit) < 100 &&
                   !is.null(data_testing[[groupVariable]]) &&
                   nrow(data_testing[[groupVariable]]) >= 1L){
                    test_embed <- transform_umap_test(
                        umap_data = umap_calc[[groupVariable]]$umap_data,
                        pca_result = umap_calc[[groupVariable]]$pca_result,
                        umap_dataset = data_testing[[groupVariable]],
                        groupingVariable = groupVariable,
                        fileHeader = fileHeader,
                        feature_cols = umap_calc[[groupVariable]]$feature_cols,
                        settings = settings
                    )
                    umap_test_coords[[groupVariable]] <- test_embed
                    tmp_path <- plot_umap(
                        umap_calc[[groupVariable]]$umap_data,
                        umap_calc[[groupVariable]]$pca_result,
                        data_testing[[groupVariable]],
                        "test",
                        groupVariable,
                        settings,
                        fileHeader,
                        plot_unique_hash$umap_plot[[groupVariable]]$test,
                        feature_cols = umap_calc[[groupVariable]]$feature_cols,
                        precomputed_embedding = test_embed
                    )
                    res.data$umap_plot[[groupVariable]]$name <- groupingVariable_label
                    res.data$umap_plot[[groupVariable]]$test <- list(
                        svg = optimizeSVGFile(tmp_path),
                        png = convertSVGtoPNG(tmp_path)
                    )
                }
                message("==> Completed UMAP for grouping variable ", groupVariable, " in ", Sys.time() - group_var_time)
            }
        }

        # Step 8 - Build compact interactive scatter payloads keyed by "main_plot" and each groupVariable
        res.data$interactiveData <- tryCatch({
            build_umap_groups <- function(row_idx, primary_grp = NULL) {
                g_map <- stats::setNames(list(), character(0))
                ordered_grps <- unique(c(primary_grp, settings$groupingVariables))
                ordered_grps <- ordered_grps[!is.null(ordered_grps) & !is.na(ordered_grps) & nzchar(ordered_grps)]
                for (remapped_grp in ordered_grps) {
                    if (!(remapped_grp %in% names(dataset))) next
                    orig_grp <- if (remapped_grp %in% names(orig_by_remapped)) {
                        unname(orig_by_remapped[remapped_grp])
                    } else {
                        mi <- match(remapped_grp, fileHeader$remapped)
                        if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_grp)
                    }
                    g_map[[orig_grp]] <- I(as.character(dataset[row_idx, remapped_grp, drop = TRUE]))
                }
                g_map
            }

            build_umap_colors <- function(row_idx) {
                c_map <- stats::setNames(list(), character(0))
                if (!is.null(settings$colorVariables) && length(settings$colorVariables) > 0L) {
                    for (remapped_col in settings$colorVariables) {
                        if (!(remapped_col %in% names(dataset))) next
                        orig_col <- if (remapped_col %in% names(orig_by_remapped)) {
                            unname(orig_by_remapped[remapped_col])
                        } else {
                            mi <- match(remapped_col, fileHeader$remapped)
                            if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_col)
                        }
                        num_vals <- round(suppressWarnings(as.numeric(dataset[row_idx, remapped_col, drop = TRUE])), 4)
                        num_vals[!is.finite(num_vals)] <- NA_real_
                        c_map[[orig_col]] <- I(num_vals)
                    }
                }
                c_map
            }

            id_out <- stats::setNames(list(), character(0))

            main_cl_vec <- NULL
            if (!is.null(umap_clust) && !is.null(umap_clust$info.norm) &&
                "pandora_cluster" %in% names(umap_clust$info.norm) &&
                nrow(umap_clust$info.norm) == length(main_kept_rows)) {
                raw_cl <- as.character(umap_clust$info.norm$pandora_cluster)
                cl_labels <- ifelse(is.na(raw_cl) | raw_cl == "100", "Outlier (100)", paste0("Cluster ", raw_cl))
                main_cl_vec <- I(as.character(cl_labels))
            }

            main_emb <- umap_calc[["main_plot"]]$umap_data$embedding
            if (!is.null(main_emb) && nrow(main_emb) == length(main_kept_rows) &&
                ncol(main_emb) >= 2L && length(main_kept_rows) > 0L && length(main_kept_rows) <= 25000L) {
                mx <- round(as.numeric(main_emb[, 1]), 5)
                my <- round(as.numeric(main_emb[, 2]), 5)
                mx[!is.finite(mx)] <- NA_real_
                my[!is.finite(my)] <- NA_real_
                id_out[["main_plot"]] <- list(
                    mode = "umap",
                    title = "UMAP Embedding",
                    xLabel = "UMAP 1",
                    yLabel = "UMAP 2",
                    rowIndices = I(as.integer(main_kept_rows)),
                    sampleLabels = I(as.character(build_sample_labels(dataset, fileHeader, main_kept_rows))),
                    x = I(mx),
                    y = I(my),
                    split = I(rep("Train", length(main_kept_rows))),
                    clusters = main_cl_vec,
                    groups = build_umap_groups(main_kept_rows),
                    colorVars = build_umap_colors(main_kept_rows),
                    topLoadings = list()
                )
            }

            if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
                for (groupVariable in settings$groupingVariables) {
                    if (is.null(umap_calc[[groupVariable]])) next
                    tr_emb <- umap_calc[[groupVariable]]$umap_data$embedding
                    if (is.null(tr_emb) || ncol(tr_emb) < 2L) next
                    tr_rows <- if (as.numeric(settings$selectedPartitionSplit) < 100) {
                        train_kept_rows[[groupVariable]]
                    } else {
                        main_kept_rows
                    }
                    if (is.null(tr_rows) || length(tr_rows) != nrow(tr_emb) || any(is.na(tr_rows))) next

                    te_emb <- umap_test_coords[[groupVariable]]
                    te_rows <- test_kept_rows[[groupVariable]]
                    has_test <- !is.null(te_emb) && nrow(te_emb) > 0L && ncol(te_emb) >= 2L &&
                        !is.null(te_rows) && length(te_rows) == nrow(te_emb) && !any(is.na(te_rows))

                    all_rows <- if (has_test) c(tr_rows, te_rows) else tr_rows
                    if (length(all_rows) == 0L || length(all_rows) > 25000L) next

                    x_all <- round(c(as.numeric(tr_emb[, 1]), if (has_test) as.numeric(te_emb[, 1]) else numeric(0)), 5)
                    y_all <- round(c(as.numeric(tr_emb[, 2]), if (has_test) as.numeric(te_emb[, 2]) else numeric(0)), 5)
                    x_all[!is.finite(x_all)] <- NA_real_
                    y_all[!is.finite(y_all)] <- NA_real_
                    split_all <- c(rep("Train", length(tr_rows)), if (has_test) rep("Test", length(te_rows)) else character(0))

                    orig_grp <- if (groupVariable %in% names(orig_by_remapped)) {
                        unname(orig_by_remapped[groupVariable])
                    } else {
                        mi <- match(groupVariable, fileHeader$remapped)
                        if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(groupVariable)
                    }

                    grp_cl_vec <- if (as.numeric(settings$selectedPartitionSplit) >= 100 && !has_test && length(all_rows) == length(main_kept_rows)) {
                        main_cl_vec
                    } else {
                        NULL
                    }

                    id_out[[groupVariable]] <- list(
                        mode = "umap",
                        title = paste0("UMAP Embedding \u2014 ", orig_grp),
                        xLabel = "UMAP 1",
                        yLabel = "UMAP 2",
                        rowIndices = I(as.integer(all_rows)),
                        sampleLabels = I(as.character(build_sample_labels(dataset, fileHeader, all_rows))),
                        x = I(x_all),
                        y = I(y_all),
                        split = I(as.character(split_all)),
                        clusters = grp_cl_vec,
                        groups = build_umap_groups(all_rows, primary_grp = groupVariable),
                        colorVars = build_umap_colors(all_rows),
                        topLoadings = list()
                    )
                }
            }
            id_out
        }, error = function(e) {
            warning(paste0("==> WARNING: Failed to build UMAP interactiveData: ", conditionMessage(e)))
            stats::setNames(list(), character(0))
        })

        # Step 9 - Cache processed data, clustered CSV, and marker DE CSV
        message("==> Caching processed data")
        cache_time <- Sys.time()

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            umap_calc = umap_calc,
            umap_clust = umap_clust,
            umap_test_coords = umap_test_coords,
            dataset_filtered = dataset_filtered,
            dataset_with_clusters = dataset_with_clusters,
            marker_table = marker_res$full_table,
            data_training = data_training,
            settings = settings,
            fileHeader = fileHeader,
            plot_unique_hash = plot_unique_hash
        )
        safe_atomic_save_rdata(processingData, tmp_path)
        res.data$saveObjectHash <- substr(basename(tmp_path), 1, nchar(basename(tmp_path)) - 6)
        try(pandora_register_temp_artifact(req$uid, tmp_path, "application/octet-stream", res.data$saveObjectHash), silent = TRUE)

        ds_csv_path <- file.path(cache_dir, paste0(plot_unique_hash[["saveDatasetHash"]], ".csv"))
        safe_atomic_write_csv(pandora_neutralize_csv_df(dataset_with_clusters), ds_csv_path)
        res.data$saveDatasetHash <- plot_unique_hash[["saveDatasetHash"]]
        try(pandora_register_temp_artifact(req$uid, ds_csv_path, "text/csv; charset=utf-8", res.data$saveDatasetHash), silent = TRUE)

        mt_csv_path <- file.path(cache_dir, paste0(plot_unique_hash[["saveMarkerTableHash"]], ".csv"))
        safe_atomic_write_csv(pandora_neutralize_csv_df(marker_res$full_table), mt_csv_path)
        res.data$saveMarkerTableHash <- plot_unique_hash[["saveMarkerTableHash"]]
        try(pandora_register_temp_artifact(req$uid, mt_csv_path, "text/csv; charset=utf-8", res.data$saveMarkerTableHash), silent = TRUE)

        cl_vals <- sort_cluster_labels_numeric(as.character(dataset_with_clusters$pandora_cluster))
        res.data$simonHandoff <- list(
            saveDatasetHash = res.data$saveDatasetHash,
            outcomeColumn = "pandora_cluster",
            nRows = as.integer(nrow(dataset_with_clusters)),
            nCols = as.integer(ncol(dataset_with_clusters)),
            nClusters = as.integer(length(cl_vals)),
            clusters = I(as.character(cl_vals)),
            downloadUrl = paste0("/plots/general/download-saved-object?objectHash=", res.data$saveDatasetHash, "&downloadFilename=umap_clustered_dataset"),
            tempPathUrl = paste0("/plots/general/get-temp-file-path?objectHash=", res.data$saveDatasetHash)
        )

        message("==> Caching completed in ", Sys.time() - cache_time)

        end_time <- Sys.time()
        message("==> UMAP plot rendering completed in ", end_time - start_time)

        final_response <- list(success = TRUE, message = res.data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        top_markers_umap <- tryCatch({
            mt <- marker_res$full_table
            if (is.data.frame(mt) && nrow(mt) > 0L && "feature" %in% names(mt)) {
                sig_mt <- if ("q_wilcox" %in% names(mt)) mt[!is.na(mt$q_wilcox) & mt$q_wilcox < 0.05, , drop = FALSE] else mt
                head_feats <- unique(as.character((if (nrow(sig_mt) > 0L) sig_mt else mt)$feature))
                if (length(head_feats) > 0L) paste0("; top markers: ", paste(utils::head(head_feats, 4L), collapse = ", ")) else ""
            } else {
                ""
            }
        }, error = function(e) "")
        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = "SUCCESS",
            scope = pandora_resolve_file_label(selectedFileID),
            event = "plots.umap.done",
            message = sprintf(
                "Computed UMAP & %s endotype clustering - %d samples, %d cluster(s) in %s space%s",
                as.character(settings$clustMethod %||% "Louvain"),
                nrow(dataset_with_clusters),
                length(cl_vals),
                as.character(settings$clusterSpace %||% "embedding"),
                top_markers_umap
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE
        return(final_response)
        })
    }
)
