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

            cluster_features_means = NULL, cluster_features_means_png = NULL, 
            cluster_features_means_separated = NULL, cluster_features_means_separated_png = NULL,

            interactiveData = NULL
        )

        cache_dir <- if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else if (exists("PLOTS_CACHE_DIR")) {
            PLOTS_CACHE_DIR
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0777")
        }

        safe_atomic_save_rds <- function(obj, path) {
            if (exists("atomicSaveRDS", mode = "function")) {
                return(atomicSaveRDS(obj, path))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0777")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            saveRDS(obj, tmp_f)
            tryCatch(Sys.chmod(tmp_f, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(Sys.chmod(path, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            invisible(path)
        }

        safe_atomic_save_rdata <- function(data, path) {
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0777")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            save(data, file = tmp_f)
            tryCatch(Sys.chmod(tmp_f, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(Sys.chmod(path, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            invisible(path)
        }

        safe_atomic_write_csv <- function(df, path) {
            if (exists("atomicWriteCSV", mode = "function")) {
                return(atomicWriteCSV(df, path))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0777")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            utils::write.csv(df, file = tmp_f, row.names = FALSE, na = "")
            tryCatch(Sys.chmod(tmp_f, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(Sys.chmod(path, mode = "0666", use_umask = FALSE), error = function(e) NULL)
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
        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }

        if(is_var_empty(settings$selectedColumns, "selectedColumns") == TRUE){
            settings$selectedColumns = NULL
        }

        if(is_var_empty(settings$cutOffColumnSize, "cutOffColumnSize") == TRUE){
            settings$cutOffColumnSize = 50000
        }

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
            return(list(success = FALSE, message = FALSE, details = FALSE))
        }
        file_identity <- paste(c(
            as.character(selectedFileDetails[1, ]$file_path),
            if ("file_size" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$file_size) else "",
            if ("updated" %in% names(selectedFileDetails)) as.character(selectedFileDetails[1, ]$updated) else ""
        ), collapse = "|")
        cache_key_base <- paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_v2")

        plot_unique_hash <- list(
            tsne_plot = list(
                main_plot = digest::digest(paste0(cache_key_base, "_tsne_plot_main"), algo="md5", serialize=F)
            ),

            tsne_cluster_plot = digest::digest(paste0(cache_key_base, "_tsne_cluster_plot"), algo="md5", serialize=F),
            tsne_cluster_heatmap_plot = digest::digest(paste0(cache_key_base, "_tsne_cluster_heatmap_plot"), algo="md5", serialize=F),
            cluster_features_means = digest::digest(paste0(cache_key_base, "_cluster_features_means"), algo="md5", serialize=F),
            cluster_features_means_separated = digest::digest(paste0(cache_key_base, "_cluster_features_means_separated"), algo="md5", serialize=F),
            saveObjectHash = digest::digest(paste0(cache_key_base, "_editing_tsne_render_plot"), algo="md5", serialize=F),
            saveDatasetHash = digest::digest(paste0(cache_key_base, "_editing_tsne_dataset_export"), algo="md5", serialize=F)
        )

        if(!is.null(settings$groupingVariables)){
            for(groupVariable in settings$groupingVariables){

                unique_hash <- paste0(cache_key_base, "_tsne_plot_", groupVariable)
                plot_unique_hash$tsne_plot[[groupVariable]] <- digest::digest(unique_hash, algo="md5", serialize=F)

                res.data$tsne_plot[[groupVariable]] <- list(name = NULL, svg = NULL, png = NULL, colorby = list())
                ## Color-by placeholder
                res.data$tsne_plot[[groupVariable]]$colorby <- list()
                if(!is.null(settings$colorVariables)){
                    for(colorVariable in settings$colorVariables){
                        unique_hash <- paste0(unique_hash,"_",colorVariable)
                        
                        plot_unique_hash$tsne_plot[[paste0(groupVariable,colorVariable)]] <- digest::digest(unique_hash, algo="md5", serialize=F)
                    }
                }
            }
        }

        resp_cache_path <- file.path(cache_dir, paste0("tsne_resp_v2_", digest::digest(cache_key_base, algo = "md5", serialize = FALSE), ".rds"))
        if (isTRUE(force_refresh)) {
            if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
        } else if (file.exists(resp_cache_path)) {
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                print("==> Serving request response from cache")
                return(resp_check)
            }
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = FALSE, details = FALSE))
        }

        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply (fileHeader$header$formatted, data.frame)
        fileHeader <- subset (fileHeader, select = -c(.id))

        fileHeader <- fileHeader %>% mutate(unique_count = as.numeric(unique_count)) %>% mutate(position = as.numeric(position))
        fileHeader$remapped = as.character(fileHeader$remapped)
        fileHeader$original = as.character(fileHeader$original)

        if(!is.null(settings$groupingVariables)){
            settings$groupingVariables <- fileHeader %>% filter(remapped %in% settings$groupingVariables)
            settings$groupingVariables <- settings$groupingVariables$remapped
        }

        # If no columns are selected, select by cutoff size
        if(is_null(settings$selectedColumns)) {
            cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
            selectedColumns <- fileHeader %>%
                arrange(desc(unique_count), position) %>%
                slice_head(n = cutoff_n) %>%
                arrange(position) %>%
                select(remapped)
            settings$selectedColumns <- selectedColumns$remapped
        }

        # Remove grouping variables from selectedColumns, excludedColumns, and colorVariables
        if(!is_null(settings$groupingVariables)) {
            if(!is_null(settings$selectedColumns)) {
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
        if(!is_null(settings$excludedColumns)) {
            settings$selectedColumns <- setdiff(settings$selectedColumns, settings$excludedColumns)
        }


        # Step 4 - Load Dataset
        message("==> Step 4: Loading dataset")
        step_time <- Sys.time()
        dataset <- loadDataFromFileSystem(selectedFilePath, header = T, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
        message("==> Completed Step 4: Dataset loaded in ", Sys.time() - step_time)

        # Filtering dataset (retain selectedColumns, groupingVariables, AND colorVariables)
        message("==> Step 5: Filtering dataset")
        step_time <- Sys.time()
        keep_cols <- unique(c(settings$selectedColumns, settings$groupingVariables, settings$colorVariables))
        dataset_filtered <- dataset[, names(dataset) %in% keep_cols, drop = FALSE]
        kept_rows <- seq_len(nrow(dataset))
        message("==> Completed Step 5: Dataset filtered in ", Sys.time() - step_time)
        print(paste("==> Selected Columns 1: ", length(settings$selectedColumns), 
                    " Dataset columns: ", ncol(dataset_filtered), 
                    " Dataset rows: ", nrow(dataset_filtered)))


        # Casting non-numeric values to NA
        message("==> Step 6: Casting non-numeric values to NA")
        step_time <- Sys.time()
        vars_to_cast <- unique(c(settings$colorVariables, settings$groupingVariables))
        if (is.null(vars_to_cast) || length(vars_to_cast) == 0L){
            vars_to_cast <- character(0)
        } else {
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


        print(paste("==> Selected Columns: ", length(settings$selectedColumns), " Dataset columns:",ncol(dataset_filtered)))

        # Preprocessing dataset (exclude grouping variables and color-only variables)
        if (!is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
            message("==> Step 9: Preprocessing dataset")
            step_time <- Sys.time()
            
            print(paste0("=====> Preprocessing dataset: ", paste(settings$preProcessDataset, collapse = ", ")))
            exclude_pp <- unique(c(settings$groupingVariables, setdiff(settings$colorVariables, settings$selectedColumns)))
            preProcessMapping <- preProcessResample(dataset_filtered, 
                                                    settings$preProcessDataset, 
                                                    settings$groupingVariables, 
                                                    exclude_pp)
            dataset_filtered <- preProcessMapping$datasetData
            print(paste("==> Selected Columns 4.1: ", length(settings$selectedColumns), 
                        " Dataset columns: ", ncol(dataset_filtered), 
                        " Dataset rows: ", nrow(dataset_filtered)))
                        
            message("==> Completed Step 9: Preprocessing in ", Sys.time() - step_time)
        }

        # Removing NA values while tracking surviving row indices
        if (isTRUE(settings$removeNA)) {
            message("==> Step 10: Removing NA values")
            step_time <- Sys.time()
            
            print("=====> Removing NA Values")
            cc_mask <- stats::complete.cases(dataset_filtered)
            kept_rows <- kept_rows[cc_mask]
            dataset_filtered <- dataset_filtered[cc_mask, , drop = FALSE]
            message("==> Completed Step 10: NA removal in ", Sys.time() - step_time)
        }

        if(nrow(dataset_filtered) <= 2L) {
            print("==> Not enough rows to proceed with t-SNE analysis")
            return (list(success = FALSE, message = FALSE, details = FALSE))
        }
        dataset_aligned <- dataset[kept_rows, , drop = FALSE]

        # Setting seed and calculating t-SNE
        message("==> Step 13: Calculating t-SNE")
        step_time <- Sys.time()
        set.seed(settings$seed)
        tsne_calc <- calculate_tsne(dataset_filtered, settings, fileHeader)
        message("==> Completed Step 13: t-SNE calculation in ", Sys.time() - step_time)


        res.data$tsne_perplexity <- tsne_calc$perplexity
        res.data$tsne_exaggeration_factor <- tsne_calc$exaggeration_factor
        res.data$tsne_max_iter <- tsne_calc$max_iter
        res.data$tsne_theta <- tsne_calc$theta
        res.data$tsne_eta <- tsne_calc$eta


        # Generating t-SNE plot
        message("==> Step 14: Generating t-SNE plot")
        step_time <- Sys.time()
        tmp_path <- plot_tsne(tsne_calc$info.norm, NULL, settings, plot_unique_hash$tsne_plot[["main_plot"]])
        message("==> Completed Step 14: t-SNE plot generation in ", Sys.time() - step_time)

        ## Color-by placeholder
        res.data$tsne_plot[["main_plot"]]$colorby <- list()
        res.data$tsne_plot[["main_plot"]]$name <- "Main plot"
        # Optimizing SVG file
        message("==> Step 16: Optimizing SVG file")
        step_time <- Sys.time()
        res.data$tsne_plot[["main_plot"]]$svg <- optimizeSVGFile(tmp_path)
        message("==> Completed Step 16: SVG optimization in ", Sys.time() - step_time)

        # Converting SVG to PNG
        message("==> Step 17: Converting SVG to PNG")
        step_time <- Sys.time()
        res.data$tsne_plot[["main_plot"]]$png <- convertSVGtoPNG(tmp_path)
        message("==> Completed Step 17: SVG to PNG conversion in ", Sys.time() - step_time)

        # Processing color variables
        if (!is.null(settings$colorVariables)) {
            message("==> Step 18: Processing color variables")
            step_time <- Sys.time()
            
            for (colorVariable in settings$colorVariables) {
                print(paste("Processing colorVariable:", colorVariable))
                
                # Check if colorVariable exists in both fileHeader and tsne_calc$info.norm
                if (colorVariable %in% fileHeader$remapped) {
                    message(paste("==> Step 18.1: Found colorVariable", colorVariable, "in fileHeader"))
                    sub_step_time <- Sys.time()
                    
                    # Continue with processing if found
                    coloringVariable <- fileHeader %>% filter(remapped == colorVariable)
                    coloringVariable <- coloringVariable$original
                    
                    if (coloringVariable %in% colnames(tsne_calc$info.norm)) {
                        message(paste("==> Step 18.2: Found colorVariable", coloringVariable, "in tsne_calc$info.norm"))
                        color_plot_time <- Sys.time()
                        
                        # Generate plot hash and paths
                        plot_unique_hash$tsne_plot[[paste0("main_plot", colorVariable)]] <- 
                            digest::digest(paste0(selectedFileID, "_", args$settings, "_tsne_plot_main_", colorVariable), algo = "md5", serialize = FALSE)
                        
                        tmp_path_c <- plot_tsne_color_by(tsne_calc$info.norm, NULL, coloringVariable, settings, plot_unique_hash$tsne_plot[[paste0("main_plot", colorVariable)]])
                        
                        # Update results with color-by plot details
                        res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]]$name <- coloringVariable
                        res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]]$svg <- optimizeSVGFile(tmp_path_c)
                        res.data$tsne_plot[["main_plot"]]$colorby[[colorVariable]]$png <- convertSVGtoPNG(tmp_path_c)
                        
                        message("==> Completed Step 18.2: Color-by plot generation and updates for", coloringVariable, "in ", Sys.time() - color_plot_time)
                    } else {
                        print(paste("Warning: colorVariable", colorVariable, "not found in tsne_calc$info.norm"))
                    }
                    
                    message("==> Completed Step 18.1: Processing colorVariable", colorVariable, "in ", Sys.time() - sub_step_time)
                } else {
                    print(paste("Warning: colorVariable", colorVariable, "not found in file header"))
                }
            }
            
            message("==> Completed Step 18: Color variable processing in ", Sys.time() - step_time)
        }

        # Processing grouping variables
        if (!is.null(settings$groupingVariables)) {
            message("==> Step 19: Processing grouping variables")
            step_time <- Sys.time()
            
            for (groupVariable in settings$groupingVariables) {
                message(paste("==> Step 19.1: Processing groupVariable:", groupVariable))
                group_step_time <- Sys.time()
                
                # groupVariable is remapped value
                groupingVariable <- fileHeader %>% filter(remapped %in% groupVariable)
                groupingVariable <- groupingVariable$original
                
                # Generate t-SNE plot for grouping variable
                tmp_path <- plot_tsne(tsne_calc$info.norm, groupingVariable, settings, plot_unique_hash$tsne_plot[[groupVariable]])
                res.data$tsne_plot[[groupVariable]]$name <- groupingVariable
                res.data$tsne_plot[[groupVariable]]$svg <- optimizeSVGFile(tmp_path)
                res.data$tsne_plot[[groupVariable]]$png <- convertSVGtoPNG(tmp_path)
                message("==> Completed Step 19.1: t-SNE plot for grouping variable", groupVariable, "in ", Sys.time() - group_step_time)
                
                # Processing color variables for each grouping variable
                if (!is.null(settings$colorVariables)) {
                    message("==> Step 19.2: Processing color variables for groupVariable", groupVariable)
                    color_step_time <- Sys.time()
                    
                    for (colorVariable in settings$colorVariables) {
                        message(paste("==> Processing colorVariable:", colorVariable, "for groupVariable:", groupVariable))
                        
                        coloringVariable <- fileHeader %>% filter(remapped %in% colorVariable)
                        coloringVariable <- coloringVariable$original
                        if (length(coloringVariable) == 0L || !(coloringVariable[1] %in% colnames(tsne_calc$info.norm))) {
                            print(paste("Warning: colorVariable", colorVariable, "not found in tsne_calc$info.norm"))
                            next
                        }
                        coloringVariable <- coloringVariable[1]
                        
                        # Generate color-by plot for current grouping and color variables
                        tmp_path_c <- plot_tsne_color_by(tsne_calc$info.norm, groupingVariable, coloringVariable, settings, plot_unique_hash$tsne_plot[[paste0(groupVariable, colorVariable)]])
                        res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]]$name <- coloringVariable
                        res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]]$svg <- optimizeSVGFile(tmp_path_c)
                        res.data$tsne_plot[[groupVariable]]$colorby[[colorVariable]]$png <- convertSVGtoPNG(tmp_path_c)
                        
                        message("==> Completed color-by plot for colorVariable", colorVariable, "and groupVariable", groupVariable, "in ", Sys.time() - color_step_time)
                    }
                }
                
                message("==> Completed Step 19.1: Group variable processing for", groupVariable, "in ", Sys.time() - group_step_time)
            }
            
            message("==> Completed Step 19: Grouping variable processing in ", Sys.time() - step_time)
        }

        print(paste0("===> Clustering using ", settings$clusterType))
        set.seed(settings$seed)
        clustering_time <- Sys.time()

        run_louvain_grid <- function() {
            in_range <- list()
            all_candidates <- list()
            min_target <- min(settings$target_clusters_range)
            max_target <- max(settings$target_clusters_range)

            for (res_increment in settings$resolution_increments) {
                for (min_modularity in settings$min_modularities) {
                    loop_time <- Sys.time()
                    tmp <- tryCatch(
                        cluster_tsne_knn_louvain(tsne_calc$info.norm, tsne_calc$tsne.norm, settings, res_increment, min_modularity),
                        error = function(e) {
                            message("===> WARNING: Louvain iteration failed: ", conditionMessage(e))
                            NULL
                        }
                    )
                    if (is.null(tmp)) next
                    all_candidates[[length(all_candidates) + 1L]] <- tmp

                    if (tmp$num_clusters < min_target || tmp$num_clusters > max_target) {
                        message("===> INFO: Skipping cluster with ", tmp$num_clusters, " clusters")
                        next
                    }

                    in_range[[length(in_range) + 1L]] <- tmp
                    message("==> Completed Louvain clustering iteration in ", Sys.time() - loop_time)
                }
            }

            # Fallback to closest clustering(s) if no run hit target_clusters_range
            if (length(in_range) == 0L && length(all_candidates) > 0L) {
                message("===> WARNING: No Louvain runs landed in target_clusters_range [", min_target, ", ", max_target, "]; falling back to closest candidate(s).")
                dists <- vapply(all_candidates, function(cand) {
                    k <- cand$num_clusters
                    if (k < min_target) min_target - k else if (k > max_target) k - max_target else 0
                }, numeric(1))
                in_range <- all_candidates[dists == min(dists)]
            }

            if (length(in_range) == 0L) {
                stop("No valid Louvain clustering results produced.")
            }

            select_time <- Sys.time()
            selected <- if (settings$pickBestClusterMethod == "Modularity") {
                pick_best_cluster_modularity(in_range)
            } else if (settings$pickBestClusterMethod == "Silhouette") {
                pick_best_cluster_silhouette(in_range)
            } else if (settings$pickBestClusterMethod == "Overall") {
                pick_best_cluster_overall(in_range, tsne_calc)
            } else if (settings$pickBestClusterMethod == "SIMON") {
                if (is.null(settings$selectedColumnsSIMON)) {
                    settings$selectedColumnsSIMON <- settings$selectedColumns
                    print(paste0("===> SIMON: Using selectedColumns: ", paste(settings$selectedColumnsSIMON, collapse = ", ")))
                }
                pick_best_cluster_simon(dataset_aligned, in_range, tsne_calc, settings)$tsne_clust
            } else {
                pick_best_cluster_modularity(in_range)
            }
            message("==> Completed best cluster selection in ", Sys.time() - select_time)
            return(selected)
        }

        if (settings$clusterType == "Hierarchical") {
            message("==> Step 20: Hierarchical clustering")
            cluster_time <- Sys.time()
            tsne_clust <- cluster_tsne_hierarchical(tsne_calc$info.norm, tsne_calc$tsne.norm, settings)
            message("==> Completed Hierarchical clustering in ", Sys.time() - cluster_time)

        } else if (settings$clusterType == "Mclust") {
            message("==> Step 20: Mclust clustering")
            cluster_time <- Sys.time()
            tsne_clust <- cluster_tsne_mclust(tsne_calc$info.norm, tsne_calc$tsne.norm, settings)
            message("==> Completed Mclust clustering in ", Sys.time() - cluster_time)

        } else if (settings$clusterType == "Density") {
            message("==> Step 20: Density clustering")
            cluster_time <- Sys.time()
            tsne_clust <- cluster_tsne_density(tsne_calc$info.norm, tsne_calc$tsne.norm, settings)
            message("==> Completed Density clustering in ", Sys.time() - cluster_time)

        } else {
            message("==> Step 20: Louvain clustering")
            tsne_clust <- run_louvain_grid()
        }

        message("==> Completed Step 20: Clustering in ", Sys.time() - clustering_time)


        res.data$avg_silhouette_score <- if (is.numeric(tsne_clust$avg_silhouette_score) && is.finite(tsne_clust$avg_silhouette_score)) {
            round(tsne_clust$avg_silhouette_score, 2)
        } else {
            NA
        }

        ## Attach pandora_cluster strictly to the surviving (aligned) rows even after na.omit()
        dataset_with_clusters <- dataset_aligned
        if(nrow(dataset_with_clusters) == nrow(tsne_clust$info.norm)){
            dataset_with_clusters$pandora_cluster <- tsne_clust$info.norm$pandora_cluster
        }


        # Renaming column names to their original values
        message("==> Step 21: Renaming column names to originals")
        rename_time <- Sys.time()
        names(dataset_with_clusters) <- plyr::mapvalues(names(dataset_with_clusters), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)
        message("==> Completed Step 21: Column renaming in ", Sys.time() - rename_time)

        # Removing outliers from dataset with clusters
        message("==> Step 22: Removing outliers from dataset_with_clusters")
        outlier_removal_time <- Sys.time()
        dataset_with_clusters <- remove_outliers(dataset_with_clusters, settings)
        message("==> Completed Step 22: Outlier removal for dataset_with_clusters in ", Sys.time() - outlier_removal_time)

        # Removing outliers from data for heatmap
        message("==> Step 23: Removing outliers from data_for_heatmap")
        heatmap_outlier_time <- Sys.time()
        data_for_heatmap <- remove_outliers(tsne_clust$info.norm, settings)
        message("==> Completed Step 23: Outlier removal for data_for_heatmap in ", Sys.time() - heatmap_outlier_time)


        # Plotting clustered t-SNE
        message("==> Step 24: Plotting clustered t-SNE")
        tsne_plot_time <- Sys.time()
        tmp_path <- plot_clustered_tsne(tsne_clust$info.norm, tsne_clust$cluster_data, settings, plot_unique_hash$tsne_cluster_plot)
        res.data$tsne_cluster_plot <- optimizeSVGFile(tmp_path)
        res.data$tsne_cluster_plot_png <- convertSVGtoPNG(tmp_path)
        message("==> Completed Step 24: Clustered t-SNE plot generation in ", Sys.time() - tsne_plot_time)

        # Generating cluster heatmap
        message("==> Step 25: Generating cluster heatmap")
        heatmap_time <- Sys.time()
        tmp_path <- cluster_heatmap(data_for_heatmap, settings, plot_unique_hash$tsne_cluster_heatmap_plot, fileHeader = fileHeader)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$tsne_cluster_heatmap_plot <- optimizeSVGFile(tmp_path)
            res.data$tsne_cluster_heatmap_plot_png <- convertSVGtoPNG(tmp_path)
        }
        message("==> Completed Step 25: Cluster heatmap generation in ", Sys.time() - heatmap_time)

        # Plotting cluster feature means
        message("==> Step 26: Plotting cluster feature means")
        feature_means_time <- Sys.time()
        tmp_path <- plot_cluster_features_means(data_for_heatmap, settings, plot_unique_hash$cluster_features_means, fileHeader = fileHeader)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$cluster_features_means <- optimizeSVGFile(tmp_path)
            res.data$cluster_features_means_png <- convertSVGtoPNG(tmp_path)
        }
        message("==> Completed Step 26: Cluster feature means plot generation in ", Sys.time() - feature_means_time)

        # Plotting separated cluster feature means
        message("==> Step 27: Plotting separated cluster feature means")
        separated_means_time <- Sys.time()
        tmp_path <- plot_cluster_features_means_separated(data_for_heatmap, settings, plot_unique_hash$cluster_features_means_separated, fileHeader = fileHeader)
        if (!isFALSE(tmp_path) && !is.null(tmp_path)) {
            res.data$cluster_features_means_separated <- optimizeSVGFile(tmp_path)
            res.data$cluster_features_means_separated_png <- convertSVGtoPNG(tmp_path)
        }
        message("==> Completed Step 27: Separated cluster feature means plot generation in ", Sys.time() - separated_means_time)

        # Build compact interactive scatter payload for client-side lasso/cohort selection (2.4)
        res.data$interactiveData <- tryCatch({
            if (!is.null(tsne_calc) && !is.null(tsne_calc$tsne.norm) && !is.null(tsne_calc$tsne.norm$Y) &&
                nrow(tsne_calc$tsne.norm$Y) == length(kept_rows) &&
                ncol(tsne_calc$tsne.norm$Y) >= 2L &&
                length(kept_rows) > 0L && length(kept_rows) <= 25000L) {
                sample_labels <- build_sample_labels(dataset, fileHeader, kept_rows)

                # tsne_clust$info.norm retains all kept_rows (remove_outliers is only applied to copies)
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
                        mi <- match(remapped_grp, fileHeader$remapped)
                        orig_grp <- if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_grp)
                        groups_map[[orig_grp]] <- I(as.character(dataset[kept_rows, remapped_grp, drop = TRUE]))
                    }
                }

                color_map <- stats::setNames(list(), character(0))
                if (!is.null(settings$colorVariables) && length(settings$colorVariables) > 0L) {
                    for (remapped_col in settings$colorVariables) {
                        if (!(remapped_col %in% names(dataset))) next
                        mi <- match(remapped_col, fileHeader$remapped)
                        orig_col <- if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_col)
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

        # Check if dataset size is greater than 500MB
        dataset_size <- object.size(dataset) / (1024^2) # Convert size to MB
        message("Dataset size: ", round(dataset_size, 2), " MB")

        ## save data for latter use
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")

        # Prepare data for saving
        processingData <- list(
            # The result of the t-SNE calculation, including the transformed data points (low-dimensional representation) and additional information like normalization.
            tsne_results = tsne_calc,
            # The user-defined settings and parameters used for generating plots, t-SNE, clustering, and other analysis (e.g., point size, color palette, clustering method).
            analysis_settings = settings,
            # The results of clustering applied on the t-SNE output, including cluster assignments and silhouette scores.
            tsne_cluster_results = tsne_clust,
            # The original dataset enriched with the cluster assignments from the t-SNE clustering process, where each row now belongs to a cluster.
            dataset_with_clusters = dataset_with_clusters,
            # The data prepared for heatmap visualization, usually consisting of the clustered t-SNE output with additional features used for heatmap plotting.
            heatmap_data = data_for_heatmap
        )

        # Conditionally include raw and filtered datasets if size is under 500MB
        if (dataset_size <= 500) {
            processingData$raw_dataset <- dataset
            processingData$filtered_dataset <- dataset_filtered
        } else {
            message("Dataset exceeds 500MB, excluding raw_dataset and filtered_dataset from processingData.")
        }

        safe_atomic_save_rdata(processingData, tmp_path)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveDatasetHash"]], tmpdir = cache_dir, fileext = ".csv")
        safe_atomic_write_csv(dataset_with_clusters, tmp_path)
        res.data$saveDatasetHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-4)

        final_response <- list(success = TRUE, message = res.data)
        tryCatch(safe_atomic_save_rds(final_response, resp_cache_path), error = function(e) NULL)

        return(final_response)
    }
)
