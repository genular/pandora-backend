#* Plot out data from the selected dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/pcaAnalysis/renderPlot
pandora$handle$plots$editing$pcaAnalysis$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        res.data <- list(
            plot_scree = NULL, plot_scree_png = NULL,
            plot_var_cos2_correlation = NULL, plot_var_cos2_correlation_png = NULL,
            plot_var_cos2_correlation_cluster = NULL, plot_var_cos2_correlation_cluster_png = NULL,
            plot_var_cos2_corrplot = NULL, plot_var_cos2_corrplot_png = NULL,
            plot_var_bar_plot = NULL, plot_var_bar_plot_png = NULL,
            
            plot_var_contrib_correlation = NULL, plot_var_contrib_correlation_png = NULL,
            plot_var_contrib_corrplot = NULL, plot_var_contrib_corrplot_png = NULL,
            plot_var_contrib_bar_plot = NULL, plot_var_contrib_bar_plot_png = NULL,
            
            plot_ind_cos2_correlation = NULL, plot_ind_cos2_correlation_png = NULL,

            plot_ind_cos2_correlation_grouped = NULL,
            plot_ind_cos2_correlation_grouped_biplot = NULL,

            plot_ind_cos2_corrplot = NULL, plot_ind_cos2_corrplot_png = NULL,
            plot_ind_bar_plot = NULL, plot_ind_bar_plot_png = NULL,
            
            plot_ind_contrib_correlation = NULL, plot_ind_contrib_correlation_png = NULL,
            plot_ind_contrib_corrplot = NULL, plot_ind_contrib_corrplot_png = NULL,
            plot_ind_contrib_bar_plot = NULL, plot_ind_contrib_bar_plot_png = NULL,

            interactiveData = NULL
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
            # 1a) ID-named non-numeric column with 100% unique non-empty values
            for (ci in regex_hits[is_char_like[regex_hits]]) {
                v <- trimws(as.character(raw_df[[ci]]))
                if (!any(is.na(v) | !nzchar(v)) && length(unique(v)) == n_tot) {
                    chosen_col <- col_names[ci]
                    break
                }
            }
            # 1b) ID-named non-numeric column with predominantly unique values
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
            # 2) First non-numeric column with unique count == nrow(dataset) and max nchar <= 64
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
            # 3) Fallback: ID-named integer column with 100% unique values (e.g. retyped numeric patient_id)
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

        res.info <- list(
            input_dataset_example = NULL,
            bartlett = NULL,
            kmo = NULL,
            pca = NULL,
            eig = NULL,
            desc_dim_1 = NULL,
            desc_dim_2 = NULL,
            var = list(
                coord = NULL,
                cos2 =  NULL,
                contrib = NULL
            ),
            ind = list(
                coord = NULL,
                cos2 =  NULL,
                contrib = NULL
            )
        )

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

        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        }

        raw_cut_pca <- suppressWarnings(as.integer(if (is_var_empty(settings$cutOffColumnSize)) 50000 else settings$cutOffColumnSize)[1L])
        settings$cutOffColumnSize <- if (is.na(raw_cut_pca) || raw_cut_pca < 2L) 50000L else min(50000L, raw_cut_pca)

        if(is_var_empty(settings$excludedColumns) == TRUE){
            settings$excludedColumns = NULL
        }

        if(is_var_empty(settings$cutOffUnique) == TRUE){
            settings$cutOffUnique = TRUE
        }

        if(is_var_empty(settings$cutOffUniqueSize) == TRUE){
            settings$cutOffUniqueSize = 5
        }

        if(is_var_empty(settings$remove_less_10p) == TRUE){
            settings$remove_less_10p = FALSE
        }

        if(is_var_empty(settings$groupingVariables) == TRUE){
            settings$groupingVariables = NULL
        }

        if(is_var_empty(settings$pcaComponentsDisplayX) == TRUE){
            settings$pcaComponentsDisplayX = "PC1"
        }
        
        if(is_var_empty(settings$pcaComponentsDisplayY) == TRUE){
            settings$pcaComponentsDisplayY = "PC2"
        }

        if(is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)){
            settings$preProcessDataset = NULL
        } else {
            pp <- as.character(unlist(settings$preProcessDataset))
            pp <- pp[!is.na(pp) & nzchar(trimws(pp))]
            settings$preProcessDataset <- if (length(pp) > 0L) pp else NULL
        }

        if(is_var_empty(settings$removeNA) == TRUE){
            settings$removeNA = TRUE
        }

        if(is_var_empty(settings$displayLoadings) == TRUE){
            settings$displayLoadings = TRUE
        }
        
        if(is_var_empty(settings$fontSize) == TRUE){
            settings$fontSize <- 12
        }

        if(is_var_empty(settings$pointSize) == TRUE){
            settings$pointSize <- 2
        }

        if(is_var_empty(settings$labelSize) == TRUE){
            settings$labelSize <- 4
        }

        if(is_var_empty(settings$ellipseAlpha) == TRUE){
            settings$ellipseAlpha <- 0.05
        }

        if(is_var_empty(settings$addEllipses) == TRUE){
            settings$addEllipses <- TRUE
        }

        if(is_var_empty(settings$theme) == TRUE){
            settings$theme <- "theme_gray"
        }

        if(is_var_empty(settings$colorPalette) == TRUE){
            settings$colorPalette <- "RdPu"
        }

        dims <- pandora_clamp_plot_dims(settings$plot_size, settings$aspect_ratio, default_size = 12, default_ratio = 1)
        settings$plot_size <- dims$plot_size
        settings$aspect_ratio <- dims$aspect_ratio

        if(is_var_empty(settings$kmo_bartlett_limit) == TRUE){
            settings$kmo_bartlett_limit <- 500L
        } else {
            kmo_raw <- suppressWarnings(as.integer(settings$kmo_bartlett_limit)[1L])
            settings$kmo_bartlett_limit <- if (is.na(kmo_raw) || kmo_raw < 2L) 500L else min(500L, kmo_raw)
        }

        ## Method: PCA or MCA
        ## http://factominer.free.fr/factomethods/
        if(is_var_empty(settings$analysis_method) == TRUE){
            settings$analysis_method <- "PCA"
        }

        if(is_var_empty(settings$anyNAValues) == TRUE){
            settings$anyNAValues <- FALSE
        }

        if(is_var_empty(settings$categoricalVariables) == TRUE){
            settings$categoricalVariables <- FALSE
        }

        raw_panel <- trimws(as.character(settings$panel %||% "all")[1L])
        if (is.na(raw_panel) || !nzchar(raw_panel)) {
            raw_panel <- "all"
        }
        panel <- tolower(raw_panel)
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
        cache_key_base <- pandora_make_scoped_hash(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_v2"), uid = req$uid, hex_len = 40L)

        plot_unique_hash <- list(
            plot_scree = digest::digest(paste0(cache_key_base, "plot_scree"), algo="md5", serialize=F),
            plot_var_cos2_correlation = digest::digest(paste0(cache_key_base, "plot_var_cos2_correlation"), algo="md5", serialize=F),
            plot_var_cos2_correlation_cluster = digest::digest(paste0(cache_key_base, "plot_var_cos2_correlation_cluster"), algo="md5", serialize=F),
            plot_var_cos2_corrplot = digest::digest(paste0(cache_key_base, "plot_var_cos2_corrplot"), algo="md5", serialize=F),
            plot_var_bar_plot = digest::digest(paste0(cache_key_base, "plot_var_bar_plot"), algo="md5", serialize=F),
            plot_var_contrib_correlation = digest::digest(paste0(cache_key_base, "plot_var_contrib_correlation"), algo="md5", serialize=F),
            plot_var_contrib_corrplot = digest::digest(paste0(cache_key_base, "plot_var_contrib_corrplot"), algo="md5", serialize=F),
            plot_var_contrib_bar_plot = digest::digest(paste0(cache_key_base, "plot_var_contrib_bar_plot"), algo="md5", serialize=F),
            plot_ind_cos2_correlation = digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation"), algo="md5", serialize=F),

            plot_ind_cos2_correlation_grouped = list(),
            plot_ind_cos2_correlation_grouped_biplot =  list(),

            plot_ind_cos2_corrplot = digest::digest(paste0(cache_key_base, "plot_ind_cos2_corrplot"), algo="md5", serialize=F),
            plot_ind_bar_plot = digest::digest(paste0(cache_key_base, "plot_ind_bar_plot"), algo="md5", serialize=F),
            plot_ind_contrib_correlation = digest::digest(paste0(cache_key_base, "plot_ind_contrib_correlation"), algo="md5", serialize=F),
            plot_ind_contrib_corrplot = digest::digest(paste0(cache_key_base, "plot_ind_contrib_corrplot"), algo="md5", serialize=F),
            plot_ind_contrib_bar_plot = digest::digest(paste0(cache_key_base, "plot_ind_contrib_bar_plot"), algo="md5", serialize=F),

            saveObjectHash = digest::digest(paste0(cache_key_base, "_plot_pca_all"), algo="md5", serialize=F),
            saveDatasetHash = digest::digest(paste0(cache_key_base, "_plot_pca_input_dataset"), algo="md5", serialize=F)
        )

        if(!is.null(settings$groupingVariables)){
            for(groupVariable in settings$groupingVariables){
                plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_", groupVariable), algo="md5", serialize=F)
                plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_biplot_", groupVariable), algo="md5", serialize=F)
            }
        }

        pca_cache_hash <- digest::digest(cache_key_base, algo = "md5", serialize = FALSE)
        pca_state_path <- file.path(cache_dir, paste0("pca_state_v4_", pca_cache_hash, ".rds"))
        resp_cache_path <- file.path(cache_dir, paste0("pca_resp_v4_", pca_cache_hash, "_", panel_slug, ".rds"))

        register_pca_downloads <- function(msg) {
            if (is.list(msg)) {
                soh <- msg$saveObjectHash
                if (is.character(soh) && length(soh) == 1L && !is.na(soh) && nzchar(soh)) {
                    rdata_p <- file.path(cache_dir, paste0(soh, ".Rdata"))
                    if (file.exists(rdata_p)) {
                        try(pandora_register_temp_artifact(req$uid, rdata_p, "application/octet-stream", soh), silent = TRUE)
                    }
                }
                sdh <- msg$saveDatasetHash
                if (is.character(sdh) && length(sdh) == 1L && !is.na(sdh) && nzchar(sdh)) {
                    csv_p <- file.path(cache_dir, paste0(sdh, ".csv"))
                    if (file.exists(csv_p)) {
                        try(pandora_register_temp_artifact(req$uid, csv_p, "text/csv; charset=utf-8", sdh), silent = TRUE)
                    }
                }
            }
        }

        try_serve_cached_pca <- function() {
            if (!file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                if (exists("pandora_verify_response_assets", mode = "function") &&
                    !isTRUE(pandora_verify_response_assets(resp_check$message, cache_dir = cache_dir))) {
                    return(NULL)
                }
                register_pca_downloads(resp_check$message)
                return(resp_check)
            }
            NULL
        }
        if (!isTRUE(force_refresh)) {
            resp_check <- try_serve_cached_pca()
            if (!is.null(resp_check)) {
                print("==> Serving request response from cache")
                return(resp_check)
            }
        }

        build_or_load_pca_state <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(pca_state_path)) invisible(unlink(pca_state_path))
            } else if (file.exists(pca_state_path)) {
                st <- tryCatch(readRDS(pca_state_path), error = function(e) NULL)
                if (is.list(st) && !is.null(st$analysis_results) && !is.null(st$var) && !is.null(st$ind)) {
                    return(list(ok = TRUE, state = st, from_cache = TRUE))
                }
            }

            selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
            if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
                return(list(ok = FALSE, response = list(success = FALSE, message = FALSE, details = FALSE)))
            }

            fileHeader <- pandora_load_file_header(selectedFileDetails)

            if(!is.null(settings$groupingVariables)){
                settings$groupingVariables <- fileHeader %>% filter(remapped %in% settings$groupingVariables)
                settings$groupingVariables <- settings$groupingVariables$remapped
            }

            if(is_null(settings$selectedColumns)) {
                selectedColumns <- fileHeader
                if(isTRUE(settings$cutOffUnique)) {
                    selectedColumns <- selectedColumns %>% filter(unique_count >= settings$cutOffUniqueSize)
                }
                cutoff_n <- max(2L, as.integer(settings$cutOffColumnSize))
                selectedColumns <- selectedColumns %>%
                    arrange(desc(unique_count), position) %>%
                    slice_head(n = cutoff_n) %>%
                    arrange(position) %>%
                    select(remapped)
                settings$selectedColumns <- selectedColumns$remapped
            }

            # Remove grouping variables from selectedColumns, excludedColumns, and colorVariables
            if(!is_null(settings$groupingVariables)) {
                if(!is_null(settings$selectedColumns)) {
                    settings$selectedColumns <-  setdiff(settings$selectedColumns, settings$groupingVariables)
                }
                if(!is_null(settings$excludedColumns)) {
                    settings$excludedColumns <-  setdiff(settings$excludedColumns, settings$groupingVariables)
                }
                if(!is_null(settings$colorVariables)) {
                    settings$colorVariables <-  setdiff(settings$colorVariables, settings$groupingVariables)
                }
            }

            # Remove any excluded columns from selected columns
            if(!is_null(settings$excludedColumns)) {
                ## Remove excluded from selected columns
                settings$selectedColumns <-  setdiff(settings$selectedColumns, settings$excludedColumns)
            }
            print(paste("==> Selected Columns 1: ", length(settings$selectedColumns)))
            print(paste("==> Grouping Columns 1: ", length(settings$groupingVariables)))


            ## Remove grouping variable from selected columns
            settings$selectedColumns <-  setdiff(settings$selectedColumns, settings$groupingVariables)
            print(paste("==> Selected Columns 2: ", length(settings$selectedColumns)))

            dataset <- loadDataFromFileSystem(selectedFilePath)
            ## Drop all columns except selected and grouping ones
            dataset_filtered <- dataset[, names(dataset) %in% c(settings$selectedColumns, settings$groupingVariables), drop = FALSE]
            kept_rows <- seq_len(nrow(dataset))

            info_msg <- paste0("=====> Total selected columns + grouping variables before filtering: ",ncol(dataset_filtered))
            print(info_msg)

            ## TODO: add this information to fileHeader and make check when selectingColumns
            if(settings$remove_less_10p == TRUE) {

                col_check <- sapply(seq(1, ncol(dataset_filtered)), function(i) {
                    unique_values_count <- length(unique(dataset_filtered[,i]))
                    total_values_count <- nrow(dataset_filtered)

                    valid_value = unique_values_count < total_values_count/10 || 
                                  (total_values_count < 20 && unique_values_count == 2)

                    return(valid_value)
                })

                valid_10p <- names(dataset_filtered[, col_check, drop = FALSE])

                settings$selectedColumns <-  setdiff(settings$selectedColumns, valid_10p)
            }

            if(length(settings$selectedColumns) <= 2) {
                print("==> No enough columns to proceed with PCA analysis")
                return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough eligible columns (need at least 3) to run PCA/MCA.", details = FALSE)))
            }else{
                print(paste("==> Selected Columns 3: ", length(settings$selectedColumns), " Dataset columns:",ncol(dataset_filtered)))
            }

            ## Check if grouping variable is numeric and add prefix to it (preserving NA_character_)
            num_test <- dataset_filtered %>% select(where(is.numeric))
            for (groupVariable in settings$groupingVariables) {
                if(groupVariable %in% names(num_test)){
                    dataset_filtered[[groupVariable]] <- ifelse(
                        is.na(dataset_filtered[[groupVariable]]),
                        NA_character_,
                        paste("g", dataset_filtered[[groupVariable]], sep = "_")
                    )
                }
            }

            print(paste("==> Selected Columns 4: ", length(settings$selectedColumns), " Dataset columns:",ncol(dataset_filtered)))
            if(!is.null(settings$preProcessDataset) && is.character(settings$preProcessDataset) && length(settings$preProcessDataset) > 0){
                ## Preprocess data except grouping variables
                print(paste0("=====> Preprocessing dataset: ", paste(settings$preProcessDataset, collapse = ", ")))

                ## Preprocess resample data
                preProcessMapping <- preProcessResample(dataset_filtered, 
                    settings$preProcessDataset, 
                    settings$groupingVariables, 
                    settings$groupingVariables)

                dataset_filtered <- preProcessMapping$datasetData

                print(paste("==> Selected Columns 4.1: ", length(settings$selectedColumns), " Dataset columns: ",ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))
            }

            print(paste("==> Selected Columns 5: ", length(settings$selectedColumns), " Dataset columns: ",ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))
            if(isTRUE(settings$removeNA)){
                print(paste0("=====> Removing NA Values"))
                cc_mask <- stats::complete.cases(dataset_filtered)
                kept_rows <- kept_rows[cc_mask]
                dataset_filtered <- dataset_filtered[cc_mask, , drop = FALSE]
            }
            print(paste("==> Selected Columns 6: ", length(settings$selectedColumns), " Dataset columns: ",ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))

            if(nrow(dataset_filtered) <= 2) {
                print("==> No enough rows to proceed with PCA analysis")
                return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough complete rows remaining after NA filtering (need at least 3). Enable imputation or disable Remove NA.", details = FALSE)))
            }

            input_data <- dataset_filtered
            if(!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L){
                grp_idx <- which(names(input_data) %in% settings$groupingVariables)
                if (length(grp_idx) > 0L) {
                    input_data <- input_data[, -grp_idx, drop = FALSE]
                }
            }
            ## Data with grouping variables mapped to original names
            names(dataset_filtered) <- plyr::mapvalues(names(dataset_filtered), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)
            
            ## Data without grouping variables mapped to original names
            names(input_data) <- plyr::mapvalues(names(input_data), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)

            ## START PCA
            print(paste("==> Selected Columns 7: ", length(settings$selectedColumns), " PCA Dataset columns:",ncol(input_data), " Dataset rows: ", nrow(dataset_filtered)))

            # Only disable FactoMineR unit scaling when the user actually scaled, range-normalized, or pareto-scaled columns
            scale.unit <- !(is.character(settings$preProcessDataset) && any(c("scale", "range", "pareto") %in% settings$preProcessDataset))
            
            print(paste("==> Using METHOD: ", settings$analysis_method))

            if (settings$analysis_method != "MCA") {
                # Keep strictly numeric columns and drop zero-variance columns before PCA & cor()
                num_mask <- vapply(input_data, is.numeric, logical(1))
                input_data <- input_data[, num_mask, drop = FALSE]
                if (ncol(input_data) > 0L) {
                    non_zv <- vapply(input_data, function(col) {
                        vx <- stats::var(col, na.rm = TRUE)
                        is.finite(vx) && vx > 0
                    }, logical(1))
                    input_data <- input_data[, non_zv, drop = FALSE]
                }
                if (ncol(input_data) < 2L) {
                    print("==> Not enough non-constant numeric columns to proceed with PCA analysis")
                    return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough non-constant numeric columns (need at least 2) to run PCA.", details = FALSE)))
                }
            } else if (ncol(input_data) < 2L) {
                print("==> Not enough columns to proceed with MCA analysis")
                return(list(ok = FALSE, response = list(success = FALSE, message = "Not enough columns (need at least 2) to run MCA.", details = FALSE)))
            }

            res.info$input_dataset_example <- convertToString(str(input_data))
            ncp_safe <- max(2L, min(10L, ncol(input_data), nrow(input_data) - 1L))

            # Lazily load FactoMineR/factoextra namespaces at request time so summary.PCA / summary.MCA S3 methods are registered
            suppressWarnings(suppressPackageStartupMessages(requireNamespace("FactoMineR", quietly = TRUE)))
            suppressWarnings(suppressPackageStartupMessages(requireNamespace("factoextra", quietly = TRUE)))

            if(settings$analysis_method == "PCA"){
                analysis_results <- if (exists("pandora_fast_pca", mode = "function")) pandora_fast_pca(input_data, scale.unit = scale.unit, ncp = ncp_safe) else FactoMineR::PCA(input_data, scale.unit = scale.unit, ncp = ncp_safe, graph = FALSE)
            }else if(settings$analysis_method == "MCA"){
                ## Convert to factors
                col_names <- names(input_data)
                input_data[, col_names] <- lapply(input_data[, col_names, drop = FALSE], factor)

                analysis_results <- FactoMineR::MCA(input_data, ncp = ncp_safe, graph = FALSE)
            }else{
                settings$analysis_method <- "PCA"
                analysis_results <- if (exists("pandora_fast_pca", mode = "function")) pandora_fast_pca(input_data, scale.unit = scale.unit, ncp = ncp_safe) else FactoMineR::PCA(input_data, scale.unit = scale.unit, ncp = ncp_safe, graph = FALSE)
            }
            print(paste("==> analysis completed"))

            res.info$pca <- convertToString(summary(analysis_results))

            ## Strictly numeric dataframe for kmo and cor methods
            input_data_numeric <- input_data[, vapply(input_data, is.numeric, logical(1)), drop = FALSE]
            pca_n_obs <- as.integer(nrow(input_data_numeric))
            pca_p_vars <- as.integer(ncol(input_data_numeric))
            kmo_max_p <- min(500L, suppressWarnings(as.integer(settings$kmo_bartlett_limit)[1L]))
            if (is.na(kmo_max_p) || kmo_max_p < 2L) kmo_max_p <- 500L

            if (pca_p_vars >= 2L && pca_p_vars <= kmo_max_p && pca_p_vars < pca_n_obs) {

                columns_with_na <- names(which(colSums(is.na(input_data_numeric)) > 0))

                if(length(columns_with_na) == 0 && settings$analysis_method == "PCA"){
                    print("=====> Calculating KMO and bartlett")
                    data_correlation <- cor(input_data_numeric)
                    
                    res.info$kmo <- tryCatch(
                        convertToString(kmo_test(data_correlation)),
                        error = function(e) convertToString(paste0("KMO test could not be computed: ", conditionMessage(e)))
                    )
                    res.info$bartlett <- tryCatch(
                        convertToString(psych::cortest.bartlett(data_correlation, n = pca_n_obs)),
                        error = function(e) convertToString(paste0("Bartlett test could not be computed: ", conditionMessage(e)))
                    )
                }else{
                    if(length(columns_with_na) > 0){
                        info_msg <- paste0("=====> Skipping calculation of KMO and bartlett, because of NA values in following columns: ",paste(columns_with_na, collapse = ", "))
                    }else if(settings$analysis_method == "MCA"){
                        info_msg <- paste0("=====> Skipping calculation of KMO and bartlett. Not supported for MCA method")
                    }
                    res.info$kmo <-  convertToString(info_msg)
                    res.info$bartlett <-  convertToString(info_msg)
                    print(info_msg)
                }
            }else{
                info_msg <- if (pca_p_vars < 2L) {
                    "=====> Skipping calculation of KMO and bartlett, fewer than 2 numeric columns detected."
                } else {
                    sprintf(
                        "Skipped Bartlett's sphericity / KMO (requires p <= %d and p < n; current matrix is %d x %d).",
                        kmo_max_p,
                        pca_n_obs,
                        pca_p_vars
                    )
                }

                res.info$kmo <-  convertToString(info_msg)
                res.info$bartlett <-  convertToString(info_msg)

                print(info_msg)
            }


            print("=====> INFO: Eigenvalues / Variances")
            eig.val <- factoextra::get_eigenvalue(analysis_results)
            res.info$eig <- convertToString(eig.val)
            print("=====> INFO: Eigenvalues DONE")

            print("=====> INFO: Dimension description START")
            n_dims_avail <- if (!is.null(analysis_results$ind$coord)) ncol(analysis_results$ind$coord) else 1L
            parse_pc_idx <- function(val, fallback) {
                if (is.null(val) || length(val) == 0L) return(fallback)
                num <- suppressWarnings(as.integer(gsub("[^0-9]", "", as.character(val)[1])))
                if (is.na(num) || num < 1L) fallback else num
            }
            if (!is.null(settings$axes) && length(settings$axes) >= 2L) {
                pc_x <- parse_pc_idx(settings$axes[1], 1L)
                pc_y <- parse_pc_idx(settings$axes[2], min(2L, n_dims_avail))
            } else {
                raw_x <- if (!is.null(settings$pcX) && length(settings$pcX) > 0L) settings$pcX else settings$pcaComponentsDisplayX
                raw_y <- if (!is.null(settings$pcY) && length(settings$pcY) > 0L) settings$pcY else settings$pcaComponentsDisplayY
                pc_x <- parse_pc_idx(raw_x, 1L)
                pc_y <- parse_pc_idx(raw_y, min(2L, n_dims_avail))
            }
            pc_x <- max(1L, min(n_dims_avail, pc_x))
            pc_y <- max(1L, min(n_dims_avail, pc_y))
            if (pc_x == pc_y && n_dims_avail >= 2L) {
                pc_y <- if (pc_x == 1L) 2L else 1L
            }
            settings$axes <- c(pc_x, pc_y)

            axes_to_desc <- sort(unique(c(seq_len(min(2L, n_dims_avail)), settings$axes)))
            res.desc <- tryCatch({
                if (!identical(settings$analysis_method, "MCA") && ncol(input_data) > 250L &&
                    !is.null(analysis_results$call$X) && !is.null(analysis_results$ind$coord)) {
                    X_mat <- as.matrix(analysis_results$call$X)
                    if (!is.double(X_mat)) storage.mode(X_mat) <- "double"
                    if (nrow(X_mat) <= 2L) {
                        NULL
                    } else {
                        scores <- as.matrix(analysis_results$ind$coord[, axes_to_desc, drop = FALSE])
                        r <- suppressWarnings(as.matrix(stats::cor(X_mat, scores, use = "pairwise.complete.obs")))
                        df_t <- if (anyNA(X_mat)) {
                            matrixStats::colSums2(is.finite(X_mat)) - 2L
                        } else {
                            rep.int(nrow(X_mat) - 2L, ncol(X_mat))
                        }
                        t_val <- r * sqrt(pmax(df_t, 0) / pmax(1 - r^2, 1e-300))
                        p_val <- 2 * stats::pt(-abs(t_val), df = pmax(df_t, 1))
                        feat_rn <- colnames(X_mat)
                        desc_out <- list()
                        for (k_ax in seq_along(axes_to_desc)) {
                            r_col <- r[, k_ax]
                            p_col <- p_val[, k_ax]
                            keep <- which(df_t >= 1L & is.finite(r_col) & is.finite(p_col) & p_col < 0.05)
                            if (length(keep) > 0L) {
                                ord <- order(r_col[keep], decreasing = TRUE)
                                sel <- keep[ord]
                                mat <- cbind(correlation = r_col[sel], p.value = p_col[sel])
                                rownames(mat) <- if (!is.null(feat_rn)) feat_rn[sel] else as.character(sel)
                                desc_out[[paste0("Dim.", axes_to_desc[k_ax])]] <- list(quanti = mat)
                            }
                        }
                        desc_out
                    }
                } else {
                    FactoMineR::dimdesc(analysis_results, axes = axes_to_desc, proba = 0.05)
                }
            }, error = function(e) {
                cat("=====> WARNING: dimdesc failed:", conditionMessage(e), "\n")
                NULL
            })
            print("=====> INFO: Dimension description DONE")

            if(settings$analysis_method == "PCA"){
                d1 <- if (!is.null(res.desc) && !is.null(res.desc$Dim.1$quanti)) round_df(res.desc$Dim.1$quanti, 4) else "No significant correlations on Dim.1 (p < 0.05)"
                d2 <- if (!is.null(res.desc) && !is.null(res.desc$Dim.2$quanti)) round_df(res.desc$Dim.2$quanti, 4) else "No significant correlations on Dim.2 (p < 0.05)"
                res.info$desc_dim_1 <- convertToString(d1)
                res.info$desc_dim_2 <- convertToString(d2)
            }else if(settings$analysis_method == "MCA"){
                d1 <- if (!is.null(res.desc) && !is.null(res.desc$Dim.1$quali)) res.desc$Dim.1$quali else if (!is.null(res.desc) && !is.null(res.desc$Dim.1$category)) res.desc$Dim.1$category else "No significant associations on Dim.1 (p < 0.05)"
                d2 <- if (!is.null(res.desc) && !is.null(res.desc$Dim.2$quali)) res.desc$Dim.2$quali else if (!is.null(res.desc) && !is.null(res.desc$Dim.2$category)) res.desc$Dim.2$category else "No significant associations on Dim.2 (p < 0.05)"
                res.info$desc_dim_1 <- convertToString(d1)
                res.info$desc_dim_2 <- convertToString(d2)
            }

            var <- plots_fviz_var(analysis_results, settings)
            res.info$var$coord <- var$coord
            res.info$var$cos2 <- var$cos2
            res.info$var$contrib <- var$contrib

            set.seed(1337)
            n_unique_var <- nrow(unique(var$coord))
            if (n_unique_var >= 2L) {
                res.km <- kmeans(var$coord, centers = min(3L, n_unique_var), nstart = 25)
                grp <- as.factor(res.km$cluster)
            } else {
                res.km <- NULL
                grp <- factor(rep("1", nrow(var$coord)))
            }

            ind <- plots_fviz_ind(analysis_results, settings)
            res.info$ind$coord <- ind$coord
            res.info$ind$cos2 <- ind$cos2
            res.info$ind$contrib <- ind$contrib

            # Build compact interactive scatter payload for client-side lasso/cohort selection (2.4)
            interactiveData <- tryCatch({
                if (!is.null(ind) && !is.null(ind$coord) &&
                    nrow(ind$coord) == length(kept_rows) &&
                    length(kept_rows) > 0L && length(kept_rows) <= 25000L &&
                    ncol(ind$coord) >= max(pc_x, pc_y)) {
                    method_label <- if (!is.null(settings$analysis_method) && nzchar(as.character(settings$analysis_method)[1])) {
                        as.character(settings$analysis_method)[1]
                    } else if (!is.null(settings$analysisType) && nzchar(as.character(settings$analysisType)[1])) {
                        as.character(settings$analysisType)[1]
                    } else {
                        "PCA"
                    }

                    var_pct_x <- if (!is.null(eig.val) && nrow(eig.val) >= pc_x && "variance.percent" %in% colnames(eig.val)) {
                        suppressWarnings(as.numeric(eig.val[pc_x, "variance.percent"]))
                    } else NA_real_
                    var_pct_y <- if (!is.null(eig.val) && nrow(eig.val) >= pc_y && "variance.percent" %in% colnames(eig.val)) {
                        suppressWarnings(as.numeric(eig.val[pc_y, "variance.percent"]))
                    } else NA_real_

                    x_label <- if (is.finite(var_pct_x)) paste0("Dim ", pc_x, " (", round(var_pct_x, 1), "%)") else paste0("Dim ", pc_x)
                    y_label <- if (is.finite(var_pct_y)) paste0("Dim ", pc_y, " (", round(var_pct_y, 1), "%)") else paste0("Dim ", pc_y)

                    sample_labels <- build_sample_labels(dataset, fileHeader, kept_rows)

                    groups_map <- stats::setNames(list(), character(0))
                    if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
                        for (remapped_grp in settings$groupingVariables) {
                            if (!(remapped_grp %in% names(dataset))) next
                            mi <- match(remapped_grp, fileHeader$remapped)
                            orig_grp <- if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_grp)
                            groups_map[[orig_grp]] <- I(as.character(dataset[kept_rows, remapped_grp, drop = TRUE]))
                        }
                    }

                    axes_u <- unique(c(pc_x, pc_y))
                    cos2_vals <- if (!is.null(ind$cos2) && ncol(ind$cos2) >= max(axes_u)) {
                        v <- round(as.numeric(rowSums(ind$cos2[, axes_u, drop = FALSE], na.rm = TRUE)), 4)
                        v[!is.finite(v)] <- NA_real_
                        v
                    } else {
                        rep(NA_real_, length(kept_rows))
                    }
                    contrib_vals <- if (!is.null(ind$contrib) && ncol(ind$contrib) >= max(axes_u)) {
                        v <- round(as.numeric(rowSums(ind$contrib[, axes_u, drop = FALSE], na.rm = TRUE)), 4)
                        v[!is.finite(v)] <- NA_real_
                        v
                    } else {
                        rep(NA_real_, length(kept_rows))
                    }

                    top_loadings <- list()
                    if (identical(method_label, "PCA") &&
                        !is.null(var) && !is.null(var$coord) && !is.null(var$contrib) &&
                        nrow(var$coord) > 0L &&
                        ncol(var$coord) >= max(pc_x, pc_y) &&
                        ncol(var$contrib) >= max(axes_u)) {
                        comb_contrib <- as.numeric(rowSums(var$contrib[, axes_u, drop = FALSE], na.rm = TRUE))
                        ord <- order(comb_contrib, decreasing = TRUE, na.last = TRUE)
                        k_top <- min(15L, length(ord))
                        feat_names <- rownames(var$coord)
                        if (is.null(feat_names)) feat_names <- paste0("Var", seq_len(nrow(var$coord)))
                        for (ii in seq_len(k_top)) {
                            idx <- ord[ii]
                            cx <- as.numeric(var$coord[idx, pc_x])
                            cy <- as.numeric(var$coord[idx, pc_y])
                            cc <- comb_contrib[idx]
                            if (!is.finite(cx) || !is.finite(cy)) next
                            top_loadings[[length(top_loadings) + 1L]] <- list(
                                name = as.character(feat_names[idx]),
                                x = round(cx, 4),
                                y = round(cy, 4),
                                contrib = if (is.finite(cc)) round(cc, 2) else 0
                            )
                        }
                    }

                    x_coords <- round(as.numeric(ind$coord[, pc_x]), 5)
                    y_coords <- round(as.numeric(ind$coord[, pc_y]), 5)
                    x_coords[!is.finite(x_coords)] <- NA_real_
                    y_coords[!is.finite(y_coords)] <- NA_real_

                    list(
                        mode = "pca",
                        title = paste0(method_label, " Individuals"),
                        xLabel = x_label,
                        yLabel = y_label,
                        rowIndices = I(as.integer(kept_rows)),
                        sampleLabels = I(as.character(sample_labels)),
                        x = I(x_coords),
                        y = I(y_coords),
                        clusters = NULL,
                        groups = groups_map,
                        colorVars = list(
                            cos2 = I(cos2_vals),
                            contrib = I(contrib_vals)
                        ),
                        topLoadings = top_loadings
                    )
                } else {
                    NULL
                }
            }, error = function(e) {
                warning(paste0("==> WARNING: Failed to build PCA interactiveData: ", conditionMessage(e)))
                NULL
            })

            tmp_rdata <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
            processingData <- list(
                res.info = res.info,
                res.pca = analysis_results,
                input_data = input_data,
                settings = settings,
                dataset_filtered = dataset_filtered,
                fileHeader = fileHeader,
                res.km = res.km,
                interactiveData = interactiveData
            )
            safe_atomic_save_rdata(processingData, tmp_rdata)
            saveObjectHash <- substr(basename(tmp_rdata), 1, nchar(basename(tmp_rdata)) - 6)
            try(pandora_register_temp_artifact(req$uid, tmp_rdata, "application/octet-stream", saveObjectHash), silent = TRUE)

            tmp_csv <- tempfile(pattern = plot_unique_hash[["saveDatasetHash"]], tmpdir = cache_dir, fileext = ".csv")
            safe_atomic_write_csv(input_data, tmp_csv)
            saveDatasetHash <- substr(basename(tmp_csv), 1, nchar(basename(tmp_csv)) - 4)
            try(pandora_register_temp_artifact(req$uid, tmp_csv, "text/csv; charset=utf-8", saveDatasetHash), silent = TRUE)

            # Omit large unused var/ind raw matrices from JSON response (retained inside exported .Rdata)
            res.info.response <- res.info
            res.info.response$eigenvalues <- tryCatch({
                ev <- if (!is.null(eig.val)) eig.val else factoextra::get_eigenvalue(analysis_results)
                if (!is.null(ev) && (is.matrix(ev) || is.data.frame(ev)) && nrow(ev) > 0L && ncol(ev) >= 3L) {
                    n_ev <- min(15L, nrow(ev))
                    out_ev <- vector("list", n_ev)
                    for (ei in seq_len(n_ev)) {
                        e_val <- suppressWarnings(as.numeric(ev[ei, 1]))
                        v_pct <- suppressWarnings(as.numeric(ev[ei, 2]))
                        c_pct <- suppressWarnings(as.numeric(ev[ei, 3]))
                        out_ev[[ei]] <- list(
                            component = paste0("PC", ei),
                            eigenvalue = if (is.finite(e_val)) round(e_val, 4L) else NULL,
                            variance_pct = if (is.finite(v_pct)) round(v_pct, 4L) else NULL,
                            cumulative_pct = if (is.finite(c_pct)) round(c_pct, 4L) else NULL
                        )
                    }
                    out_ev
                } else {
                    NULL
                }
            }, error = function(e) NULL)
            res.info.response$top_var_loadings <- tryCatch({
                v_src <- if (!is.null(res.info$var) && is.list(res.info$var)) res.info$var else tryCatch(plots_fviz_var(analysis_results, settings), error = function(e) NULL)
                v_coord <- if (!is.null(v_src)) v_src$coord else NULL
                v_contrib <- if (!is.null(v_src)) v_src$contrib else NULL
                v_cos2 <- if (!is.null(v_src)) v_src$cos2 else NULL
                if (!is.null(v_coord) && !is.null(v_contrib) &&
                    (is.matrix(v_coord) || is.data.frame(v_coord)) &&
                    (is.matrix(v_contrib) || is.data.frame(v_contrib)) &&
                    nrow(v_coord) > 0L && ncol(v_coord) > 0L &&
                    nrow(v_contrib) == nrow(v_coord) && ncol(v_contrib) > 0L) {
                    n_pcs <- min(5L, ncol(v_coord), ncol(v_contrib))
                    feat_names <- rownames(v_coord)
                    if (is.null(feat_names) || length(feat_names) != nrow(v_coord)) {
                        feat_names <- paste0("Var", seq_len(nrow(v_coord)))
                    }
                    has_cos2 <- !is.null(v_cos2) && (is.matrix(v_cos2) || is.data.frame(v_cos2)) && nrow(v_cos2) == nrow(v_coord)
                    out_loadings <- stats::setNames(vector("list", n_pcs), paste0("PC", seq_len(n_pcs)))
                    for (pc_i in seq_len(n_pcs)) {
                        contrib_vec <- suppressWarnings(as.numeric(v_contrib[, pc_i]))
                        coord_vec <- suppressWarnings(as.numeric(v_coord[, pc_i]))
                        cos2_vec <- if (has_cos2 && ncol(v_cos2) >= pc_i) suppressWarnings(as.numeric(v_cos2[, pc_i])) else rep(NA_real_, nrow(v_coord))
                        ord <- order(ifelse(is.finite(contrib_vec), contrib_vec, -Inf), decreasing = TRUE)
                        k_top <- min(10L, length(ord))
                        pc_items <- list()
                        for (ii in seq_len(k_top)) {
                            idx <- ord[ii]
                            c_val <- contrib_vec[idx]
                            x_val <- coord_vec[idx]
                            q_val <- cos2_vec[idx]
                            if (!is.finite(c_val) && !is.finite(x_val)) next
                            pc_items[[length(pc_items) + 1L]] <- list(
                                feature = as.character(feat_names[idx]),
                                coord = if (is.finite(x_val)) round(x_val, 4L) else NULL,
                                contrib_pct = if (is.finite(c_val)) round(c_val, 4L) else NULL,
                                cos2 = if (is.finite(q_val)) round(q_val, 4L) else NULL
                            )
                        }
                        out_loadings[[pc_i]] <- pc_items
                    }
                    out_loadings
                } else {
                    NULL
                }
            }, error = function(e) NULL)
            res.info.response$var <- NULL
            res.info.response$ind <- NULL

            core_state <- list(
                analysis_results = analysis_results,
                eig.val = eig.val,
                var = var,
                ind = ind,
                res.km = res.km,
                grp = grp,
                dataset_filtered = dataset_filtered,
                fileHeader = fileHeader,
                res.info.response = res.info.response,
                interactiveData = interactiveData,
                saveObjectHash = saveObjectHash,
                saveDatasetHash = saveDatasetHash,
                settings_axes = settings$axes,
                groupingVariables = settings$groupingVariables,
                analysis_method = settings$analysis_method,
                n_samples = nrow(input_data),
                n_features = ncol(input_data)
            )
            tryCatch(safe_atomic_save_rds(core_state, pca_state_path), error = function(e) NULL)
            list(ok = TRUE, state = core_state, from_cache = FALSE)
        }

        pca_state_lock_key <- paste0("pca_state_v4_", pca_cache_hash)
        pca_resp_lock_key <- paste0("pca_resp_v4_", pca_cache_hash, "_", panel_slug)

        run_pca_cold <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
            } else {
                resp_check <- try_serve_cached_pca()
                if (!is.null(resp_check)) {
                    print("==> Serving request response from cache (post-lock)")
                    return(resp_check)
                }
            }

            state_res <- if (exists("pandora_with_cache_lock", mode = "function")) {
                pandora_with_cache_lock(lock_key = pca_state_lock_key, expr = build_or_load_pca_state(), timeout_ms = 180000L)
            } else {
                build_or_load_pca_state()
            }
            if (!isTRUE(state_res$ok)) {
                return(state_res$response)
            }
            st <- state_res$state
            analysis_results <- st$analysis_results
            eig.val <- st$eig.val
            var <- st$var
            ind <- st$ind
            grp <- st$grp
            dataset_filtered <- st$dataset_filtered
            fileHeader <- st$fileHeader
            res.info.response <- st$res.info.response
            settings$axes <- st$settings_axes
            settings$groupingVariables <- st$groupingVariables
            if (!is.null(st$analysis_method)) settings$analysis_method <- st$analysis_method

            res.data$panel <- panel
            res.data$availablePanels <- I(c("scree", "var_cos2", "var_contrib", "ind_cos2", "ind_contrib"))
            res.data$interactiveData <- st$interactiveData
            res.data$saveObjectHash <- st$saveObjectHash
            res.data$saveDatasetHash <- st$saveDatasetHash
            register_pca_downloads(res.data)

            if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
                res.data$plot_ind_cos2_correlation_grouped <- list()
                res.data$plot_ind_cos2_correlation_grouped_biplot <- list()
                for (groupVariable in settings$groupingVariables) {
                    if (is.null(plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]])) {
                        plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_", groupVariable), algo="md5", serialize=F)
                    }
                    if (is.null(plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]])) {
                        plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_biplot_", groupVariable), algo="md5", serialize=F)
                    }
                    mi <- match(groupVariable, fileHeader$remapped)
                    orig_name <- if (!is.na(mi) && nzchar(as.character(fileHeader$original[mi]))) as.character(fileHeader$original[mi]) else as.character(groupVariable)
                    res.data$plot_ind_cos2_correlation_grouped[[groupVariable]] <- list(name = orig_name, lazy = TRUE, svg = NULL, png = NULL)
                    res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- list(name = orig_name, lazy = TRUE, svg = NULL, png = NULL)
                }
            }

            is_all <- identical(panel, "all")
            is_interactive <- identical(panel, "interactive")
            want_scree <- is_all || identical(panel, "scree")
            want_var_cos2 <- is_all || identical(panel, "var_cos2")
            want_var_contrib <- is_all || identical(panel, "var_contrib")
            want_ind_cos2 <- is_all || identical(panel, "ind_cos2")
            want_grouped_single <- startsWith(panel, "grouped:")
            want_biplot_single <- startsWith(panel, "biplot:")
            want_ind_contrib <- is_all || identical(panel, "ind_contrib")

            if (!is_interactive) {
                suppressWarnings(suppressPackageStartupMessages(requireNamespace("FactoMineR", quietly = TRUE)))
                suppressWarnings(suppressPackageStartupMessages(requireNamespace("factoextra", quietly = TRUE)))
            }

            render_pca_slot <- function(h_val, render_fn) {
                if (!isTRUE(force_refresh)) {
                    existing <- pandora_existing_plot_asset_ref(h_val, cache_dir = cache_dir, require_png = TRUE)
                    if (!is.null(existing)) {
                        return(existing)
                    }
                }
                tmp_path <- render_fn()
                pandora_publish_plot_asset(tmp_path, asset_hash = h_val, convert_png = TRUE, cache_dir = cache_dir, force_png = isTRUE(force_refresh))
            }

            if (want_scree) {
                print("=====> INFO: Visualize the eigenvalues START")
                ref <- render_pca_slot(plot_unique_hash[["plot_scree"]], function() plots_fviz_eig(analysis_results, settings, plot_unique_hash[["plot_scree"]]))
                res.data$plot_scree <- ref
                res.data$plot_scree_png <- ref
                print("=====> INFO: Visualize the eigenvalues DONE")
            }

            if (want_var_cos2) {
                ref1 <- render_pca_slot(plot_unique_hash[["plot_var_cos2_correlation"]], function() plots_fviz_ind_vars(analysis_results, "cos2", "var", settings, plot_unique_hash[["plot_var_cos2_correlation"]], dataset_filtered, fileHeader))
                res.data$plot_var_cos2_correlation <- ref1
                res.data$plot_var_cos2_correlation_png <- ref1

                ref2 <- render_pca_slot(plot_unique_hash[["plot_var_cos2_correlation_cluster"]], function() plots_fviz_ind_vars(analysis_results, grp, "var", settings, plot_unique_hash[["plot_var_cos2_correlation_cluster"]], dataset_filtered, fileHeader, TRUE))
                res.data$plot_var_cos2_correlation_cluster <- ref2
                res.data$plot_var_cos2_correlation_cluster_png <- ref2

                ref3 <- render_pca_slot(plot_unique_hash[["plot_var_cos2_corrplot"]], function() plots_corrplot(var$cos2, settings, plot_unique_hash[["plot_var_cos2_corrplot"]], max_rows = 50L))
                res.data$plot_var_cos2_corrplot <- ref3
                res.data$plot_var_cos2_corrplot_png <- ref3

                ref4 <- render_pca_slot(plot_unique_hash[["plot_var_bar_plot"]], function() plots_fviz_cos2(analysis_results, "var", settings, plot_unique_hash[["plot_var_bar_plot"]], axes = settings$axes))
                res.data$plot_var_bar_plot <- ref4
                res.data$plot_var_bar_plot_png <- ref4
            }

            if (want_var_contrib) {
                ref1 <- render_pca_slot(plot_unique_hash[["plot_var_contrib_correlation"]], function() plots_fviz_ind_vars(analysis_results, "contrib", "var", settings, plot_unique_hash[["plot_var_contrib_correlation"]], dataset_filtered, fileHeader))
                res.data$plot_var_contrib_correlation <- ref1
                res.data$plot_var_contrib_correlation_png <- ref1

                ref2 <- render_pca_slot(plot_unique_hash[["plot_var_contrib_corrplot"]], function() plots_corrplot(var$contrib, settings, plot_unique_hash[["plot_var_contrib_corrplot"]], max_rows = 50L))
                res.data$plot_var_contrib_corrplot <- ref2
                res.data$plot_var_contrib_corrplot_png <- ref2

                ref3 <- render_pca_slot(plot_unique_hash[["plot_var_contrib_bar_plot"]], function() plots_fviz_contrib(analysis_results, "var", settings$axes, 10, settings, plot_unique_hash[["plot_var_contrib_bar_plot"]]))
                res.data$plot_var_contrib_bar_plot <- ref3
                res.data$plot_var_contrib_bar_plot_png <- ref3
            }

            if (want_ind_cos2) {
                ref1 <- render_pca_slot(plot_unique_hash[["plot_ind_cos2_correlation"]], function() plots_fviz_ind_vars(analysis_results, "cos2", "ind", settings, plot_unique_hash[["plot_ind_cos2_correlation"]], dataset_filtered, fileHeader))
                res.data$plot_ind_cos2_correlation <- ref1
                res.data$plot_ind_cos2_correlation_png <- ref1

                ref2 <- render_pca_slot(plot_unique_hash[["plot_ind_cos2_corrplot"]], function() plots_corrplot(ind$cos2, settings, plot_unique_hash[["plot_ind_cos2_corrplot"]], max_rows = 30L))
                res.data$plot_ind_cos2_corrplot <- ref2
                res.data$plot_ind_cos2_corrplot_png <- ref2

                ref3 <- render_pca_slot(plot_unique_hash[["plot_ind_bar_plot"]], function() plots_fviz_cos2(analysis_results, "ind", settings, plot_unique_hash[["plot_ind_bar_plot"]], axes = settings$axes, top = 30L))
                res.data$plot_ind_bar_plot <- ref3
                res.data$plot_ind_bar_plot_png <- ref3
            }

            if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L &&
                (want_ind_cos2 || want_grouped_single || want_biplot_single)) {
                target_grp_col <- if (want_grouped_single) trimws(sub("^grouped:", "", raw_panel, ignore.case = TRUE)) else ""
                target_bi_col <- if (want_biplot_single) trimws(sub("^biplot:", "", raw_panel, ignore.case = TRUE)) else ""

                for (groupVariable in settings$groupingVariables) {
                    mi <- match(groupVariable, fileHeader$remapped)
                    groupingVariable <- if (!is.na(mi) && nzchar(as.character(fileHeader$original[mi]))) as.character(fileHeader$original[mi]) else as.character(groupVariable)

                    match_grp <- want_ind_cos2 || (want_grouped_single && nzchar(target_grp_col) && (
                        identical(tolower(groupVariable), tolower(target_grp_col)) ||
                        identical(tolower(groupingVariable), tolower(target_grp_col))
                    ))
                    match_bi <- want_ind_cos2 || (want_biplot_single && nzchar(target_bi_col) && (
                        identical(tolower(groupVariable), tolower(target_bi_col)) ||
                        identical(tolower(groupingVariable), tolower(target_bi_col))
                    ))

                    if (match_grp) {
                        h_g <- plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]]
                        ref_g <- render_pca_slot(h_g, function() plots_fviz_ind_grouped(analysis_results, dataset_filtered, settings, groupingVariable, fileHeader, h_g))
                        res.data$plot_ind_cos2_correlation_grouped[[groupVariable]] <- list(name = groupingVariable, lazy = FALSE, svg = ref_g, png = ref_g)
                    }
                    if (match_bi) {
                        h_b <- plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]]
                        ref_b <- render_pca_slot(h_b, function() plots_fviz_biplot_grouped(analysis_results, dataset_filtered, settings, groupingVariable, fileHeader, h_b))
                        res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- list(name = groupingVariable, lazy = FALSE, svg = ref_b, png = ref_b)
                    }
                }
            }

            if (want_ind_contrib) {
                ref1 <- render_pca_slot(plot_unique_hash[["plot_ind_contrib_correlation"]], function() plots_fviz_ind_vars(analysis_results, "contrib", "ind", settings, plot_unique_hash[["plot_ind_contrib_correlation"]], dataset_filtered, fileHeader))
                res.data$plot_ind_contrib_correlation <- ref1
                res.data$plot_ind_contrib_correlation_png <- ref1

                ref2 <- render_pca_slot(plot_unique_hash[["plot_ind_contrib_corrplot"]], function() plots_corrplot(ind$contrib, settings, plot_unique_hash[["plot_ind_contrib_corrplot"]], max_rows = 30L))
                res.data$plot_ind_contrib_corrplot <- ref2
                res.data$plot_ind_contrib_corrplot_png <- ref2

                ref3 <- render_pca_slot(plot_unique_hash[["plot_ind_contrib_bar_plot"]], function() plots_fviz_contrib(analysis_results, "ind", settings$axes, 10, settings, plot_unique_hash[["plot_ind_contrib_bar_plot"]]))
                res.data$plot_ind_contrib_bar_plot <- ref3
                res.data$plot_ind_contrib_bar_plot_png <- ref3
            }

            final_response <- list(success = TRUE, message = res.data, details = res.info.response)
            tryCatch(safe_atomic_save_rds(final_response, resp_cache_path), error = function(e) NULL)

            eig_pct <- tryCatch(as.numeric(eig.val[, 2]), error = function(e) numeric(0))
            var_txt <- if (length(eig_pct) >= 2L && all(is.finite(eig_pct[1:2]))) {
                sprintf(" (PC1: %.1f%%, PC2: %.1f%% variance)", eig_pct[1], eig_pct[2])
            } else {
                ""
            }
            pp_txt <- if (!is.null(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
                paste(settings$preProcessDataset, collapse = ", ")
            } else {
                "standard scale"
            }
            pandora_log_user(
                uid = req$uid,
                channel = "plots",
                level = "SUCCESS",
                scope = pandora_resolve_file_label(selectedFileID),
                event = "plots.pca.done",
                message = sprintf(
                    "Rendered PCA [%s] (%d samples x %d features, preprocess: %s)%s",
                    panel,
                    as.integer(st$n_samples %||% 0L),
                    as.integer(st$n_features %||% 0L),
                    pp_txt,
                    var_txt
                ),
                duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
            )
            req$.pandora_logged_custom <- TRUE

            return(final_response)
        }

        if (exists("pandora_with_cache_lock", mode = "function")) {
            return(pandora_with_cache_lock(lock_key = pca_resp_lock_key, expr = run_pca_cold(), timeout_ms = 180000L))
        }
        return(run_pca_cold())
    }
)
