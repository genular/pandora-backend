#* Generate t-SNE plot
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/tsne/renderPlot
pandora$handle$plots$editing$tsne$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        res.data <- list(
            tsne_plot = list(
                main_plot = NULL
            ),
            tsne_cluster_plot = NULL, tsne_cluster_plot_png = NULL,
            tsne_cluster_heatmap_plot = NULL, tsne_cluster_heatmap_plot_png = NULL,
            cluster_marker_heatmap = NULL, cluster_marker_heatmap_png = NULL,

            cluster_features_means = NULL, cluster_features_means_png = NULL,
            cluster_features_means_separated = NULL, cluster_features_means_separated_png = NULL,

            interactiveData = NULL,
            panel = NULL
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

        safe_atomic_save_rds <- function(obj, path) {
            if (exists("atomicSaveRDS", mode = "function")) {
                return(atomicSaveRDS(obj, path))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            saveRDS(obj, tmp_f, compress = FALSE)
            tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            invisible(path)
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
            return(list(success = FALSE, message = "Forbidden", details = FALSE))
        }
        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }

        if(is_var_empty(settings$selectedColumns, "selectedColumns") == TRUE){
            settings$selectedColumns = NULL
        }

        raw_cut_tsne <- suppressWarnings(as.integer(if (is_var_empty(settings$cutOffColumnSize, "cutOffColumnSize")) 50000 else settings$cutOffColumnSize)[1L])
        settings$cutOffColumnSize <- if (is.na(raw_cut_tsne) || raw_cut_tsne < 2L) 50000L else min(50000L, raw_cut_tsne)

        if(is_var_empty(settings$excludedColumns, "excludedColumns") == TRUE){
            settings$excludedColumns = NULL
        }

        if(is_var_empty(settings$groupingVariables, "groupingVariables") == TRUE){
            settings$groupingVariables = NULL
        }

        if(is_var_empty(settings$colorVariables, "colorVariables") == TRUE){
            settings$colorVariables = NULL
        }

        if(is_var_empty(settings$preProcessDataset, "preProcessDataset") == TRUE || is.logical(settings$preProcessDataset)){
            settings$preProcessDataset = NULL
        }

        if(is_var_empty(settings$seed, "seed") == TRUE){
            settings$seed <- 1337
        }

        if(is_var_empty(settings$fontSize, "fontSize") == TRUE){
            settings$fontSize <- 12
        }

        if(is_var_empty(settings$pointSize, "pointSize") == TRUE){
            settings$pointSize <- 1.5
        }

        if(is_var_empty(settings$theme, "theme") == TRUE){
            settings$theme <- "theme_gray"
        }

        if(is_var_empty(settings$colorPalette, "colorPalette") == TRUE){
            settings$colorPalette <- "RdPu"
        }

        if(is_var_empty(settings$aspect_ratio, "aspect_ratio") == TRUE){
            settings$aspect_ratio <- 1
        }

        if(is_var_empty(settings$clusterType, "clusterType") == TRUE){
            settings$clusterType <- "Louvain"
        }

        ## Louvain Specific START (immunaut) - default 4x3 grid for responsive clustering
        if(is_var_empty(settings$resolution_increments) == TRUE){
            settings$resolution_increments <- c(0.05, 0.1, 0.2, 0.4)
        }

        if(is_var_empty(settings$min_modularities) == TRUE){
            settings$min_modularities <- c(0.4, 0.6, 0.8)
        }

        if(is_var_empty(settings$target_clusters_range) == TRUE){
            settings$target_clusters_range <- c(3, 6)
        }

        if(is_var_empty(settings$pickBestClusterMethod) == TRUE){
            settings$pickBestClusterMethod <- "Modularity" ## Modularity, Silhouette, Overall, SIMON
        }

        if(is_var_empty(settings$selectedColumnsSIMON) == TRUE){
            settings$selectedColumnsSIMON <- NULL
        }

        ## Louvain pickBestClusterMethod SIMON specific

        if(is_var_empty(settings$weights) == TRUE){
            settings$weights <- list(AUROC = 0.5, modularity = 0.3, silhouette = 0.2)
        }

        if(is_var_empty(settings$selectedPackages) == TRUE){
            settings$selectedPackages <- c("rf", "ranger", "rpart", "glmnet", "naive_bayes", "lda")
        }

        if(is_var_empty(settings$trainingTimeout) == TRUE){
            settings$trainingTimeout <- 360
        }

        ## Louvain Specific END


        if(is_var_empty(settings$removeNA, "removeNA") == TRUE){
            settings$removeNA = FALSE
        }

        if(is_var_empty(settings$datasetAnalysisGrouped, "datasetAnalysisGrouped") == TRUE){
            settings$datasetAnalysisGrouped = FALSE
        }

        if(is_var_empty(settings$plot_size, "plot_size") == TRUE){
            settings$plot_size <- 12
        }

        if(is_var_empty(settings$knn_clusters, "knn_clusters") == TRUE){
            settings$knn_clusters <- 250
        }

        if(is_var_empty(settings$perplexity, "perplexity") == TRUE){
            settings$perplexity <- NULL
        }
        if(is_var_empty(settings$exaggeration_factor, "exaggeration_factor") == TRUE){
            settings$exaggeration_factor <- NULL
        }
        if(is_var_empty(settings$max_iter, "max_iter") == TRUE){
            settings$max_iter <- NULL
        }
        if(is.null(settings$autoTune) || length(settings$autoTune) == 0L){
            settings$autoTune <- TRUE
        } else {
            settings$autoTune <- isTRUE(settings$autoTune)
        }
        if(is_var_empty(settings$theta, "theta") == TRUE){
            settings$theta <- NULL
        }
        if(is_var_empty(settings$eta, "eta") == TRUE){
            settings$eta <- NULL
        }

        if(is_var_empty(settings$clustLinkage, "clustLinkage") == TRUE){
            settings$clustLinkage = "ward.D2"
        }

        if(is_var_empty(settings$clustGroups, "clustGroups") == TRUE){
            settings$clustGroups = 9
        }

        ## OUTLIER DETECTION START
        if(is_var_empty(settings$distMethod, "distMethod") == TRUE){
            settings$distMethod = "euclidean"
        }

        if(is_var_empty(settings$minPtsAdjustmentFactor, "minPtsAdjustmentFactor") == TRUE){
            settings$minPtsAdjustmentFactor = 1
        }

        if(is_var_empty(settings$epsQuantile, "epsQuantile") == TRUE){
            settings$epsQuantile = 0.9
        }

        if(is_var_empty(settings$assignOutliers, "assignOutliers") == TRUE){
            settings$assignOutliers = TRUE
        }
        
        if(is_var_empty(settings$excludeOutliers, "excludeOutliers") == TRUE){
            settings$excludeOutliers = TRUE
        }

        ## OUTLIER DETECTION END

        if(is_var_empty(settings$legendPosition, "legendPosition") == TRUE){
            settings$legendPosition = "right"
        }

        ## dataset analysis settings
        if(is_var_empty(settings$datasetAnalysisClustLinkage, "datasetAnalysisClustLinkage") == TRUE){
            settings$datasetAnalysisClustLinkage = "ward.D2"
        }

        if(is_var_empty(settings$datasetAnalysisType, "datasetAnalysisType") == TRUE){
            settings$datasetAnalysisType = "heatmap"
        }

        if(is_var_empty(settings$datasetAnalysisRemoveOutliersDownstream, "datasetAnalysisRemoveOutliersDownstream") == TRUE){
            settings$datasetAnalysisRemoveOutliersDownstream = TRUE
        }


        if(is_var_empty(settings$datasetAnalysisSortColumn, "datasetAnalysisSortColumn") == TRUE){
            settings$datasetAnalysisSortColumn = "pandora_cluster"
        }

        if(is_var_empty(settings$datasetAnalysisClustOrdering, "datasetAnalysisClustOrdering") == TRUE){
            settings$datasetAnalysisClustOrdering = 1
        }

        if(is_var_empty(settings$anyNAValues, "anyNAValues") == TRUE){
            settings$anyNAValues <- FALSE
        }
        
        if(is_var_empty(settings$categoricalVariables, "categoricalVariables") == TRUE){
            settings$categoricalVariables <- FALSE
        }


        dims <- pandora_clamp_plot_dims(settings$plot_size, settings$aspect_ratio, default_size = 12, default_ratio = 1)
        settings$plot_size <- dims$plot_size
        settings$aspect_ratio <- dims$aspect_ratio
        if (!is.null(settings$max_iter) && length(settings$max_iter) >= 1L) {
            mi_val <- suppressWarnings(as.integer(settings$max_iter[1L]))
            settings$max_iter <- if (!is.na(mi_val) && mi_val >= 50L) min(3000L, mi_val) else NULL
        }
        if (!is.null(settings$trainingTimeout) && length(settings$trainingTimeout) >= 1L) {
            tt_val <- suppressWarnings(as.numeric(settings$trainingTimeout[1L]))
            settings$trainingTimeout <- if (is.finite(tt_val) && tt_val > 0) min(120, max(5, tt_val)) else 120
        } else {
            settings$trainingTimeout <- 120
        }
        settings <- normalize_clustering_settings(settings, default_space_mode = "embedding_2d", default_knn = 250L)

        panel <- tolower(trimws(as.character(settings$panel %||% "all")[1L]))
        if (is.na(panel) || !nzchar(panel)) {
            panel <- "all"
        }
        panel_slug <- tolower(gsub("[^a-z0-9_-]+", "_", panel))
        if (!nzchar(panel_slug)) panel_slug <- "all"
        if (nchar(panel_slug) > 48L) {
            panel_slug <- paste0(substr(panel_slug, 1L, 24L), "_", substr(digest::digest(panel, algo = "md5", serialize = FALSE), 1L, 12L))
        }

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
            settings_for_hash$panel <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")

        ## 1st - Get JOB and his Info from database (include file identity in cache key)
        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = FALSE, details = FALSE))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")
        cache_key_base <- pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_v4"), uid = req$uid, hex_len = 40L)
        core_hash <- digest::digest(cache_key_base, algo = "md5", serialize = FALSE)

        plot_unique_hash <- list(
            tsne_plot = list(
                main_plot = digest::digest(paste0(cache_key_base, "_tsne_plot_main"), algo="md5", serialize=F)
            ),

            tsne_cluster_plot = digest::digest(paste0(cache_key_base, "_tsne_cluster_plot"), algo="md5", serialize=F),
            tsne_cluster_heatmap_plot = digest::digest(paste0(cache_key_base, "_tsne_cluster_heatmap_plot"), algo="md5", serialize=F),
            cluster_marker_heatmap = digest::digest(paste0(cache_key_base, "_tsne_cluster_marker_heatmap"), algo="md5", serialize=F),
            cluster_features_means = digest::digest(paste0(cache_key_base, "_cluster_features_means"), algo="md5", serialize=F),
            cluster_features_means_separated = digest::digest(paste0(cache_key_base, "_cluster_features_means_separated"), algo="md5", serialize=F),
            saveObjectHash = digest::digest(paste0(cache_key_base, "_editing_tsne_render_plot"), algo="md5", serialize=F),
            saveDatasetHash = digest::digest(paste0(cache_key_base, "_editing_tsne_dataset_export"), algo="md5", serialize=F),
            saveMarkerTableHash = digest::digest(paste0(cache_key_base, "_editing_tsne_marker_table"), algo="md5", serialize=F)
        )

        tsne_state_path <- file.path(cache_dir, paste0("tsne_state_v4_", core_hash, ".rds"))
        resp_cache_path <- file.path(cache_dir, paste0("tsne_resp_v4_", core_hash, "_", panel_slug, ".rds"))

        register_tsne_downloads <- function(msg) {
            if (!is.list(msg)) return(invisible(NULL))
            soh <- msg$saveObjectHash
            if (is.character(soh) && length(soh) == 1L && !is.na(soh) && nzchar(soh)) {
                rp <- file.path(cache_dir, paste0(soh, ".Rdata"))
                if (file.exists(rp)) {
                    try(pandora_register_temp_artifact(req$uid, rp, "application/octet-stream", soh), silent = TRUE)
                }
            }
            sdh <- msg$saveDatasetHash
            if (is.character(sdh) && length(sdh) == 1L && !is.na(sdh) && nzchar(sdh)) {
                dp <- file.path(cache_dir, paste0(sdh, ".csv"))
                if (file.exists(dp)) {
                    try(pandora_register_temp_artifact(req$uid, dp, "text/csv; charset=utf-8", sdh), silent = TRUE)
                }
            }
            smh <- msg$saveMarkerTableHash
            if (is.character(smh) && length(smh) == 1L && !is.na(smh) && nzchar(smh)) {
                mp <- file.path(cache_dir, paste0(smh, ".csv"))
                if (file.exists(mp)) {
                    try(pandora_register_temp_artifact(req$uid, mp, "text/csv; charset=utf-8", smh), silent = TRUE)
                }
            }
        }

        try_read_cached <- function() {
            if (isTRUE(force_refresh) || !file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (!is.list(resp_check) || !isTRUE(resp_check$success) || !is.list(resp_check$message)) {
                return(NULL)
            }
            ds_hash_ok <- !is.null(resp_check$message$saveDatasetHash) &&
                file.exists(file.path(cache_dir, paste0(resp_check$message$saveDatasetHash, ".csv")))
            mt_hash_ok <- is.null(resp_check$message$saveMarkerTableHash) ||
                file.exists(file.path(cache_dir, paste0(resp_check$message$saveMarkerTableHash, ".csv")))
            if (ds_hash_ok && mt_hash_ok) {
                if (exists("pandora_verify_response_assets", mode = "function") &&
                    !isTRUE(pandora_verify_response_assets(resp_check$message, cache_dir = cache_dir))) {
                    return(NULL)
                }
                register_tsne_downloads(resp_check$message)
                print("==> Serving request response from cache")
                return(resp_check)
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        build_or_load_tsne_state <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(tsne_state_path)) invisible(unlink(tsne_state_path))
            } else if (file.exists(tsne_state_path)) {
                st <- tryCatch(readRDS(tsne_state_path), error = function(e) NULL)
                if (is.list(st) && !is.null(st$tsne_calc) && !is.null(st$tsne_clust)) {
                    ds_ok <- !is.null(st$saveDatasetHash) && file.exists(file.path(cache_dir, paste0(st$saveDatasetHash, ".csv")))
                    mt_ok <- is.null(st$saveMarkerTableHash) || file.exists(file.path(cache_dir, paste0(st$saveMarkerTableHash, ".csv")))
                    if (ds_ok && mt_ok) {
                        return(list(ok = TRUE, state = st, from_cache = TRUE))
                    }
                }
            }

            selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
            if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
                return(list(ok = FALSE, response = list(success = FALSE, message = FALSE, details = FALSE)))
            }

            fileHeader <- pandora_load_file_header(selectedFileDetails)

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

            # Step 4 - Load Dataset
            message("==> Step 4: Loading dataset")
            step_time <- Sys.time()
            dataset <- loadDataFromFileSystem(selectedFilePath, header = T, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
            message("==> Completed Step 4: Dataset loaded in ", Sys.time() - step_time)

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
                print("==> Not enough numeric columns to proceed with t-SNE analysis")
                return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough numeric columns (need at least 2) to run t-SNE.", details = FALSE)))
            }

            # Filtering dataset (retain selectedColumns, groupingVariables, AND colorVariables)
            message("==> Step 5: Filtering dataset")
            step_time <- Sys.time()
            keep_cols <- unique(c(settings$selectedColumns, settings$groupingVariables, settings$colorVariables))
            dataset_filtered <- dataset[, names(dataset) %in% keep_cols, drop = FALSE]
            canonical_cols <- names(dataset_filtered)
            kept_rows <- seq_len(nrow(dataset))
            message("==> Completed Step 5: Dataset filtered in ", Sys.time() - step_time)

            # Casting non-numeric values to NA
            message("==> Step 6: Casting non-numeric values to NA")
            step_time <- Sys.time()
            vars_to_cast <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
            if (is.null(vars_to_cast) || length(vars_to_cast) == 0L){
                vars_to_cast <- character(0)
            } else {
                vars_to_cast <- as.character(vars_to_cast)
                print(paste("==> Preserving non-numeric columns: ", paste(vars_to_cast, collapse = ", ")))
            }
            dataset_filtered <- castAllStringsToNA(dataset_filtered, vars_to_cast)
            message("==> Completed Step 6: Casting values in ", Sys.time() - step_time)

            # Checking if variables are numeric
            message("==> Step 7: Checking if variables are numeric and modifying grouping variables")
            step_time <- Sys.time()
            num_test <- dataset_filtered %>% select(where(is.numeric))
            for (groupVariable in settings$groupingVariables) {
                if (groupVariable %in% names(num_test)) {
                    dataset_filtered[[groupVariable]] <- ifelse(
                        is.na(dataset_filtered[[groupVariable]]),
                        NA_character_,
                        paste("g", dataset_filtered[[groupVariable]], sep = "_")
                    )
                }
            }
            message("==> Completed Step 7: Numeric check and modification in ", Sys.time() - step_time)

            # Preprocessing dataset (exclude grouping variables and color-only variables)
            if (!is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
                message("==> Step 9: Preprocessing dataset")
                step_time <- Sys.time()
                exclude_pp <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
                preProcessMapping <- preProcessResample(dataset_filtered,
                                                        settings$preProcessDataset,
                                                        settings$groupingVariables,
                                                        exclude_pp)
                dataset_filtered <- preProcessMapping$datasetData
                ordered_cols <- c(intersect(canonical_cols, names(dataset_filtered)), setdiff(names(dataset_filtered), canonical_cols))
                dataset_filtered <- dataset_filtered[, ordered_cols, drop = FALSE]
                message("==> Completed Step 9: Preprocessing in ", Sys.time() - step_time)
            }

            # Removing NA values while tracking surviving row indices
            if (isTRUE(settings$removeNA)) {
                message("==> Step 10: Removing NA values")
                step_time <- Sys.time()
                cc_mask <- stats::complete.cases(dataset_filtered)
                kept_rows <- kept_rows[cc_mask]
                dataset_filtered <- dataset_filtered[cc_mask, , drop = FALSE]
                message("==> Completed Step 10: NA removal in ", Sys.time() - step_time)
            }

            if(nrow(dataset_filtered) <= 2L) {
                print("==> Not enough rows to proceed with t-SNE analysis")
                return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough complete rows remaining after NA filtering (need at least 3). Enable imputation or disable Remove NA.", details = FALSE)))
            }
            dataset_aligned <- dataset[kept_rows, , drop = FALSE]

            # Setting seed and calculating t-SNE
            message("==> Step 13: Calculating t-SNE")
            step_time <- Sys.time()
            set.seed(settings$seed)
            tsne_calc <- R.utils::withTimeout(
                calculate_tsne(dataset_filtered, settings, fileHeader),
                elapsed = 120,
                cpu = Inf,
                onTimeout = "error"
            )
            message("==> Completed Step 13: t-SNE calculation in ", Sys.time() - step_time)

            resolve_info_col_local <- function(remapped_id) {
                if (is.null(remapped_id) || length(remapped_id) != 1L) return(character(0))
                rid <- as.character(remapped_id)
                if (is.na(rid) || !nzchar(rid)) return(character(0))
                if (!is.null(tsne_calc$orig_by_remapped) && !is.null(names(tsne_calc$orig_by_remapped)) &&
                    rid %in% names(tsne_calc$orig_by_remapped)) {
                    val <- as.character(unname(tsne_calc$orig_by_remapped[[rid]])[1L])
                    if (!is.na(val) && nzchar(trimws(val))) return(val)
                    return(rid)
                }
                hits <- fileHeader$original[fileHeader$remapped %in% rid]
                if (length(hits) > 0L) {
                    h <- as.character(hits[1L])
                    if (!is.na(h) && nzchar(trimws(h))) return(h)
                    return(rid)
                }
                character(0)
            }

            print(paste0("===> Clustering using ", settings$clusterType, " (", settings$clusterSpace, ")"))
            set.seed(settings$seed)
            clustering_time <- Sys.time()

            emb_2d <- tsne_calc$tsne.norm$Y[, 1:2, drop = FALSE]
            cluster_coords <- if (identical(settings$clusterSpace, "high_dim") && !is.null(tsne_calc$high_dim_matrix)) {
                tsne_calc$high_dim_matrix
            } else {
                emb_2d
            }
            tsne_clust <- run_editing_clustering(
                info_df = tsne_calc$info.norm,
                cluster_coords = cluster_coords,
                emb_2d = emb_2d,
                dim1_col = "tsne1",
                dim2_col = "tsne2",
                dataset_aligned = dataset_aligned,
                calc_obj = tsne_calc,
                settings = settings
            )
            message("==> Completed Step 20: Clustering in ", Sys.time() - clustering_time)

            avg_silhouette_score <- if (is.numeric(tsne_clust$avg_silhouette_score) && is.finite(tsne_clust$avg_silhouette_score)) {
                round(tsne_clust$avg_silhouette_score, 2)
            } else {
                NA
            }
            modularity <- if (is.numeric(tsne_clust$modularity) && is.finite(tsne_clust$modularity)) {
                round(tsne_clust$modularity, 4)
            } else {
                NA_real_
            }
            num_clusters <- as.integer(tsne_clust$num_clusters)

            dataset_with_clusters <- dataset_aligned
            dwc_cols <- as.character(names(dataset_with_clusters))
            mapped_names <- dwc_cols
            if (!is.null(tsne_calc$orig_by_remapped) && length(tsne_calc$orig_by_remapped) > 0L && !is.null(names(tsne_calc$orig_by_remapped))) {
                hit <- dwc_cols %in% names(tsne_calc$orig_by_remapped)
                mapped_names[hit] <- as.character(unname(tsne_calc$orig_by_remapped[dwc_cols[hit]]))
                if (any(!hit) && !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
                    mapped_names[!hit] <- as.character(plyr::mapvalues(dwc_cols[!hit], from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE))
                }
            } else if (!is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
                mapped_names <- as.character(plyr::mapvalues(dwc_cols, from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE))
            }
            bad_mapped <- is.na(mapped_names) | !nzchar(trimws(mapped_names))
            if (any(bad_mapped)) {
                mapped_names[bad_mapped] <- dwc_cols[bad_mapped]
            }
            if (anyDuplicated(mapped_names)) {
                mapped_names <- make.unique(mapped_names, sep = "_")
            }
            names(dataset_with_clusters) <- mapped_names
            if ("pandora_cluster" %in% names(dataset_with_clusters)) {
                orig_target <- utils::tail(make.unique(c(names(dataset_with_clusters), "pandora_cluster_orig"), sep = "_"), 1L)
                names(dataset_with_clusters)[names(dataset_with_clusters) == "pandora_cluster"] <- orig_target
            }
            if(nrow(dataset_with_clusters) == nrow(tsne_clust$info.norm)){
                dataset_with_clusters$pandora_cluster <- as.character(tsne_clust$info.norm$pandora_cluster)
                dataset_with_clusters <- remove_outliers_safe(dataset_with_clusters, settings)
            }

            data_for_heatmap <- remove_outliers_safe(tsne_clust$info.norm, settings)

            # One-vs-rest Wilcoxon + Kruskal BH-FDR marker differential table
            feat_cols_tsne <- character(0)
            if (!is.null(tsne_calc$feature_cols_orig) && length(tsne_calc$feature_cols_orig) > 0L) {
                feat_cols_tsne <- intersect(as.character(tsne_calc$feature_cols_orig), names(data_for_heatmap))
            }
            if (length(feat_cols_tsne) == 0L && !is.null(tsne_calc$feature_cols)) {
                fc_chr <- as.character(tsne_calc$feature_cols)
                mapped_fc <- plyr::mapvalues(fc_chr, from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)
                if (anyDuplicated(mapped_fc)) {
                    mapped_fc <- make.unique(as.character(mapped_fc), sep = "_")
                }
                feat_cols_tsne <- intersect(as.character(mapped_fc), names(data_for_heatmap))
                if (length(feat_cols_tsne) == 0L) {
                    feat_cols_tsne <- intersect(fc_chr, names(data_for_heatmap))
                }
            }
            if (length(feat_cols_tsne) == 0L && !is.null(tsne_calc$tsne_columns)) {
                feat_cols_tsne <- intersect(as.character(tsne_calc$tsne_columns), names(data_for_heatmap))
            }
            marker_res <- compute_cluster_marker_differential(
                feature_df = data_for_heatmap,
                cluster_vec = data_for_heatmap$pandora_cluster,
                feat_cols = feat_cols_tsne
            )

            # Build compact interactive scatter payload for client-side lasso/cohort selection (2.4)
            interactiveData <- tryCatch({
                if (!is.null(tsne_calc) && !is.null(tsne_calc$tsne.norm) && !is.null(tsne_calc$tsne.norm$Y) &&
                    nrow(tsne_calc$tsne.norm$Y) == length(kept_rows) &&
                    ncol(tsne_calc$tsne.norm$Y) >= 2L &&
                    length(kept_rows) > 0L && length(kept_rows) <= 25000L) {
                    sample_labels <- build_sample_labels(dataset, fileHeader, kept_rows)

                    cl_vec <- NULL
                    if (!is.null(tsne_clust) && !is.null(tsne_clust$info.norm) &&
                        "pandora_cluster" %in% names(tsne_clust$info.norm) &&
                        nrow(tsne_clust$info.norm) == length(kept_rows)) {
                        raw_cl <- as.character(tsne_clust$info.norm$pandora_cluster)
                        cl_labels <- ifelse(is.na(raw_cl) | raw_cl == "100", "Outlier (100)", paste0("Cluster ", raw_cl))
                        cl_vec <- I(as.character(cl_labels))
                    }

                    groups_map <- stats::setNames(list(), character(0))
                    if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
                        for (remapped_grp in settings$groupingVariables) {
                            if (!(remapped_grp %in% names(dataset))) next
                            orig_grp <- resolve_info_col_local(remapped_grp)
                            if (length(orig_grp) != 1L || !nzchar(orig_grp)) orig_grp <- as.character(remapped_grp)
                            groups_map[[orig_grp]] <- I(as.character(dataset[kept_rows, remapped_grp, drop = TRUE]))
                        }
                    }

                    color_map <- stats::setNames(list(), character(0))
                    if (!is.null(settings$colorVariables) && length(settings$colorVariables) > 0L) {
                        for (remapped_col in settings$colorVariables) {
                            if (!(remapped_col %in% names(dataset))) next
                            orig_col <- resolve_info_col_local(remapped_col)
                            if (length(orig_col) != 1L || !nzchar(orig_col)) orig_col <- as.character(remapped_col)
                            num_vals <- round(suppressWarnings(as.numeric(dataset[kept_rows, remapped_col, drop = TRUE])), 4)
                            num_vals[!is.finite(num_vals)] <- NA_real_
                            color_map[[orig_col]] <- I(num_vals)
                        }
                    }

                    x_coords <- round(as.numeric(tsne_calc$tsne.norm$Y[, 1]), 5)
                    y_coords <- round(as.numeric(tsne_calc$tsne.norm$Y[, 2]), 5)
                    x_coords[!is.finite(x_coords)] <- NA_real_
                    y_coords[!is.finite(y_coords)] <- NA_real_

                    list(
                        mode = "tsne",
                        title = "t-SNE Embedding",
                        xLabel = "t-SNE 1",
                        yLabel = "t-SNE 2",
                        rowIndices = I(as.integer(kept_rows)),
                        sampleLabels = I(as.character(sample_labels)),
                        x = I(x_coords),
                        y = I(y_coords),
                        clusters = cl_vec,
                        groups = groups_map,
                        colorVars = color_map,
                        topLoadings = list()
                    )
                } else {
                    NULL
                }
            }, error = function(e) {
                warning(paste0("==> WARNING: Failed to build t-SNE interactiveData: ", conditionMessage(e)))
                NULL
            })

            dataset_size <- object.size(dataset) / (1024^2)
            message("Dataset size: ", round(dataset_size, 2), " MB")

            tmp_rdata <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
            processingData <- list(
                tsne_results = tsne_calc,
                analysis_settings = settings,
                tsne_cluster_results = tsne_clust,
                dataset_with_clusters = dataset_with_clusters,
                heatmap_data = data_for_heatmap,
                marker_table = marker_res$full_table
            )
            if (dataset_size <= 500) {
                processingData$raw_dataset <- dataset
                processingData$filtered_dataset <- dataset_filtered
            } else {
                message("Dataset exceeds 500MB, excluding raw_dataset and filtered_dataset from processingData.")
            }
            safe_atomic_save_rdata(processingData, tmp_rdata)
            saveObjectHash <- substr(basename(tmp_rdata), 1, nchar(basename(tmp_rdata)) - 6)
            try(pandora_register_temp_artifact(req$uid, tmp_rdata, "application/octet-stream", saveObjectHash), silent = TRUE)

            ds_csv_path <- file.path(cache_dir, paste0(plot_unique_hash[["saveDatasetHash"]], ".csv"))
            safe_atomic_write_csv(pandora_neutralize_csv_df(dataset_with_clusters), ds_csv_path)
            saveDatasetHash <- plot_unique_hash[["saveDatasetHash"]]
            try(pandora_register_temp_artifact(req$uid, ds_csv_path, "text/csv; charset=utf-8", saveDatasetHash), silent = TRUE)

            mt_csv_path <- file.path(cache_dir, paste0(plot_unique_hash[["saveMarkerTableHash"]], ".csv"))
            safe_atomic_write_csv(pandora_neutralize_csv_df(marker_res$full_table), mt_csv_path)
            saveMarkerTableHash <- plot_unique_hash[["saveMarkerTableHash"]]
            try(pandora_register_temp_artifact(req$uid, mt_csv_path, "text/csv; charset=utf-8", saveMarkerTableHash), silent = TRUE)

            cl_vals <- sort_cluster_labels_numeric(as.character(dataset_with_clusters$pandora_cluster))
            simonHandoff <- list(
                saveDatasetHash = saveDatasetHash,
                outcomeColumn = "pandora_cluster",
                nRows = as.integer(nrow(dataset_with_clusters)),
                nCols = as.integer(ncol(dataset_with_clusters)),
                nClusters = as.integer(length(cl_vals)),
                clusters = I(as.character(cl_vals)),
                downloadUrl = paste0("/plots/general/download-saved-object?objectHash=", saveDatasetHash, "&downloadFilename=tsne_clustered_dataset"),
                tempPathUrl = paste0("/plots/general/get-temp-file-path?objectHash=", saveDatasetHash)
            )

            core_state <- list(
                tsne_calc = tsne_calc,
                tsne_clust = tsne_clust,
                data_for_heatmap = data_for_heatmap,
                marker_res = marker_res,
                feat_cols_tsne = feat_cols_tsne,
                fileHeader = fileHeader,
                settings = settings,
                interactiveData = interactiveData,
                avg_silhouette_score = avg_silhouette_score,
                modularity = modularity,
                num_clusters = num_clusters,
                saveObjectHash = saveObjectHash,
                saveDatasetHash = saveDatasetHash,
                saveMarkerTableHash = saveMarkerTableHash,
                simonHandoff = simonHandoff,
                n_rows_clustered = as.integer(nrow(dataset_with_clusters)),
                n_clusters_clustered = as.integer(length(cl_vals))
            )
            tryCatch(safe_atomic_save_rds(core_state, tsne_state_path), error = function(e) NULL)
            list(ok = TRUE, state = core_state, from_cache = FALSE)
        }

        pandora_with_cache_lock(paste0("tsne_resp_v4:", core_hash, ":", panel_slug), {
            cached_resp <- try_read_cached()
            if (!is.null(cached_resp)) {
                return(cached_resp)
            }
            if (isTRUE(force_refresh) && file.exists(resp_cache_path)) {
                invisible(unlink(resp_cache_path))
            }

            state_res <- pandora_with_cache_lock(paste0("tsne_state_v4:", core_hash), build_or_load_tsne_state())
            if (!isTRUE(state_res$ok)) {
                return(state_res$response)
            }
            st <- state_res$state
            tsne_calc <- st$tsne_calc
            tsne_clust <- st$tsne_clust
            data_for_heatmap <- st$data_for_heatmap
            marker_res <- st$marker_res
            feat_cols_tsne <- st$feat_cols_tsne
            fileHeader <- st$fileHeader
            eff_settings <- st$settings

            resolve_info_col_name <- function(remapped_id) {
                if (is.null(remapped_id) || length(remapped_id) != 1L) return(character(0))
                rid <- as.character(remapped_id)
                if (is.na(rid) || !nzchar(rid)) return(character(0))
                if (!is.null(tsne_calc$orig_by_remapped) && !is.null(names(tsne_calc$orig_by_remapped)) &&
                    rid %in% names(tsne_calc$orig_by_remapped)) {
                    val <- as.character(unname(tsne_calc$orig_by_remapped[[rid]])[1L])
                    if (!is.na(val) && nzchar(trimws(val))) return(val)
                    return(rid)
                }
                hits <- fileHeader$original[fileHeader$remapped %in% rid]
                if (length(hits) > 0L) {
                    h <- as.character(hits[1L])
                    if (!is.na(h) && nzchar(trimws(h))) return(h)
                    return(rid)
                }
                character(0)
            }

            res.data$panel <- panel
            res.data$tsne_perplexity <- tsne_calc$perplexity
            res.data$tsne_exaggeration_factor <- tsne_calc$exaggeration_factor
            res.data$tsne_max_iter <- tsne_calc$max_iter
            res.data$tsne_theta <- tsne_calc$theta
            res.data$tsne_eta <- tsne_calc$eta
            res.data$clusterSpace <- eff_settings$clusterSpace
            res.data$clusteringMethod <- eff_settings$clusterType
            res.data$avg_silhouette_score <- st$avg_silhouette_score
            res.data$modularity <- st$modularity
            res.data$num_clusters <- st$num_clusters
            res.data$markerTable <- marker_res$json_table
            res.data$markerSummary <- marker_res$summary
            res.data$interactiveData <- st$interactiveData
            res.data$saveObjectHash <- st$saveObjectHash
            res.data$saveDatasetHash <- st$saveDatasetHash
            res.data$saveMarkerTableHash <- st$saveMarkerTableHash
            res.data$simonHandoff <- st$simonHandoff
            register_tsne_downloads(res.data)

            # Initialize group/colorby metadata structure (lazy = TRUE by default until rendered)
            main_colorby_meta <- list()
            if (!is.null(eff_settings$colorVariables)) {
                for (colorVariable in eff_settings$colorVariables) {
                    if (colorVariable %in% fileHeader$remapped) {
                        coloringVariable <- resolve_info_col_name(colorVariable)
                        if (length(coloringVariable) == 1L && coloringVariable %in% colnames(tsne_calc$info.norm)) {
                            plot_unique_hash$tsne_plot[[paste0("main_plot", colorVariable)]] <- digest::digest(paste0(cache_key_base, "_tsne_plot_main_", colorVariable), algo = "md5", serialize = FALSE)
                            main_colorby_meta[[colorVariable]] <- list(name = coloringVariable, lazy = TRUE, svg = NULL, png = NULL)
                        }
                    }
                }
            }
            res.data$tsne_plot[["main_plot"]] <- list(
                name = "Main plot",
                lazy = TRUE,
                svg = NULL,
                png = NULL,
                colorby = main_colorby_meta
            )
            if (!is.null(eff_settings$groupingVariables)) {
                for (groupVariable in eff_settings$groupingVariables) {
                    groupingVariable <- resolve_info_col_name(groupVariable)
                    if (length(groupingVariable) != 1L || !(groupingVariable %in% colnames(tsne_calc$info.norm))) next
                    plot_unique_hash$tsne_plot[[groupVariable]] <- digest::digest(paste0(cache_key_base, "_tsne_plot_", groupVariable), algo = "md5", serialize = FALSE)
                    grp_cb_meta <- list()
                    if (!is.null(eff_settings$colorVariables)) {
                        for (colorVariable in eff_settings$colorVariables) {
                            coloringVariable <- resolve_info_col_name(colorVariable)
                            if (length(coloringVariable) == 1L && coloringVariable %in% colnames(tsne_calc$info.norm)) {
                                plot_unique_hash$tsne_plot[[paste0(groupVariable, colorVariable)]] <- digest::digest(paste0(cache_key_base, "_tsne_plot_", groupVariable, "_", colorVariable), algo = "md5", serialize = FALSE)
                                grp_cb_meta[[colorVariable]] <- list(name = coloringVariable, lazy = TRUE, svg = NULL, png = NULL)
                            }
                        }
                    }
                    res.data$tsne_plot[[groupVariable]] <- list(
                        name = groupingVariable,
                        lazy = TRUE,
                        svg = NULL,
                        png = NULL,
                        colorby = grp_cb_meta
                    )
                }
            }

            is_all <- identical(panel, "all")
            want_tsne_plot <- is_all || (panel %in% c("tsne_plot", "main_plot"))
            want_clusters <- is_all || (panel %in% c("tsne_cluster_plot", "clusters"))
            want_markers <- is_all || (panel %in% c("tsne_markers", "markers"))
            want_heatmap <- is_all || (panel %in% c("tsne_cluster_heatmap_plot", "heatmap"))

            render_tsne_slot <- function(h_val, render_fn) {
                if (!isTRUE(force_refresh)) {
                    existing <- pandora_existing_plot_asset_ref(h_val, cache_dir = cache_dir, require_png = TRUE)
                    if (!is.null(existing)) {
                        return(existing)
                    }
                }
                tmp_path <- render_fn()
                pandora_publish_plot_asset(tmp_path, asset_hash = h_val, convert_png = TRUE, cache_dir = cache_dir, force_png = isTRUE(force_refresh))
            }

            if (want_tsne_plot) {
                h_main <- plot_unique_hash$tsne_plot[["main_plot"]]
                ref_main <- render_tsne_slot(h_main, function() plot_tsne(tsne_calc$info.norm, NULL, eff_settings, h_main))
                res.data$tsne_plot[["main_plot"]]$lazy <- FALSE
                res.data$tsne_plot[["main_plot"]]$svg <- ref_main
                res.data$tsne_plot[["main_plot"]]$png <- ref_main

                if (!is.null(eff_settings$colorVariables)) {
                    for (colorVariable in eff_settings$colorVariables) {
                        if (is.null(res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]])) next
                        coloringVariable <- res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]]$name
                        h_cb <- plot_unique_hash$tsne_plot[[paste0("main_plot", colorVariable)]]
                        ref_cb <- render_tsne_slot(h_cb, function() plot_tsne_color_by(tsne_calc$info.norm, NULL, coloringVariable, eff_settings, h_cb))
                        res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]] <- list(name = coloringVariable, lazy = FALSE, svg = ref_cb, png = ref_cb)
                    }
                }

                if (!is.null(eff_settings$groupingVariables)) {
                    for (groupVariable in eff_settings$groupingVariables) {
                        if (is.null(res.data$tsne_plot[[groupVariable]])) next
                        groupingVariable <- res.data$tsne_plot[[groupVariable]]$name
                        h_g <- plot_unique_hash$tsne_plot[[groupVariable]]
                        ref_g <- render_tsne_slot(h_g, function() plot_tsne(tsne_calc$info.norm, groupingVariable, eff_settings, h_g))
                        res.data$tsne_plot[[groupVariable]]$lazy <- FALSE
                        res.data$tsne_plot[[groupVariable]]$svg <- ref_g
                        res.data$tsne_plot[[groupVariable]]$png <- ref_g

                        if (!is.null(eff_settings$colorVariables)) {
                            for (colorVariable in eff_settings$colorVariables) {
                                if (is.null(res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]])) next
                                coloringVariable <- res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]]$name
                                h_gc <- plot_unique_hash$tsne_plot[[paste0(groupVariable, colorVariable)]]
                                ref_gc <- render_tsne_slot(h_gc, function() plot_tsne_color_by(tsne_calc$info.norm, groupingVariable, coloringVariable, eff_settings, h_gc))
                                res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]] <- list(name = coloringVariable, lazy = FALSE, svg = ref_gc, png = ref_gc)
                            }
                        }
                    }
                }
            }

            if (want_clusters) {
                ref_cl <- render_tsne_slot(plot_unique_hash$tsne_cluster_plot, function() plot_clustered_embedding(tsne_clust$info.norm, tsne_clust$cluster_data, "tsne1", "tsne2", "t-SNE dimension 1", "t-SNE dimension 2", eff_settings, plot_unique_hash$tsne_cluster_plot))
                res.data$tsne_cluster_plot <- ref_cl
                res.data$tsne_cluster_plot_png <- ref_cl

                ref_fm <- render_tsne_slot(plot_unique_hash$cluster_features_means, function() plot_cluster_features_means_shared(data_for_heatmap, eff_settings, plot_unique_hash$cluster_features_means, fileHeader = fileHeader, orig_by_remapped = tsne_calc$orig_by_remapped))
                if (!isFALSE(ref_fm)) {
                    res.data$cluster_features_means <- ref_fm
                    res.data$cluster_features_means_png <- ref_fm
                }

                ref_fms <- render_tsne_slot(plot_unique_hash$cluster_features_means_separated, function() plot_cluster_features_means_separated_shared(data_for_heatmap, eff_settings, plot_unique_hash$cluster_features_means_separated, fileHeader = fileHeader, orig_by_remapped = tsne_calc$orig_by_remapped))
                if (!isFALSE(ref_fms)) {
                    res.data$cluster_features_means_separated <- ref_fms
                    res.data$cluster_features_means_separated_png <- ref_fms
                }
            }

            if (want_markers) {
                ref_mk <- render_tsne_slot(plot_unique_hash$cluster_marker_heatmap, function() {
                    plot_cluster_marker_heatmap(
                        feature_df = data_for_heatmap,
                        cluster_vec = data_for_heatmap$pandora_cluster,
                        marker_table = marker_res$full_table,
                        feat_cols = feat_cols_tsne,
                        settings = eff_settings,
                        tmp_hash = plot_unique_hash$cluster_marker_heatmap
                    )
                })
                res.data$cluster_marker_heatmap <- ref_mk
                res.data$cluster_marker_heatmap_png <- ref_mk
            }

            if (want_heatmap) {
                ref_hm <- render_tsne_slot(plot_unique_hash$tsne_cluster_heatmap_plot, function() cluster_heatmap_shared(data_for_heatmap, eff_settings, plot_unique_hash$tsne_cluster_heatmap_plot, fileHeader = fileHeader, orig_by_remapped = tsne_calc$orig_by_remapped))
                if (!isFALSE(ref_hm)) {
                    res.data$tsne_cluster_heatmap_plot <- ref_hm
                    res.data$tsne_cluster_heatmap_plot_png <- ref_hm
                }
            }

            final_response <- list(success = TRUE, message = res.data)
            tryCatch(safe_atomic_save_rds(final_response, resp_cache_path), error = function(e) NULL)

            pandora_log_user(
                uid = req$uid,
                channel = "plots",
                level = "SUCCESS",
                scope = pandora_resolve_file_label(selectedFileID),
                event = "plots.tsne.done",
                message = sprintf(
                    "Computed t-SNE [%s] & %s endotype clustering - %d samples, %d cluster(s)",
                    panel,
                    as.character(eff_settings$clusterType %||% "Louvain"),
                    as.integer(st$n_rows_clustered %||% 0L),
                    as.integer(st$n_clusters_clustered %||% 0L)
                ),
                duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
            )
            req$.pandora_logged_custom <- TRUE

            return(final_response)
        })
    }
)
