#* Generate umap plot
#* @serializer contentType list(type='image/png')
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
            interactiveData = stats::setNames(list(), character(0))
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
        if(is_var_empty(settings$selectedColumns) == TRUE){
            settings$selectedColumns = NULL
        }
        if(is_var_empty(settings$cutOffColumnSize) == TRUE){
            settings$cutOffColumnSize = 50000
        }
        if(is_var_empty(settings$excludedColumns) == TRUE){
            settings$excludedColumns = NULL
        }
        if(is_var_empty(settings$groupingVariables) == TRUE){
            settings$groupingVariables = NULL
        }
        if(is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)){
            settings$preProcessDataset = NULL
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
        if(is_var_empty(settings$knn_clusters) == TRUE){
            settings$knn_clusters <- 2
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

        plot_unique_hash <- list(
            umap_plot = list(
                main_plot = list(
                    train = digest::digest(paste0(selectedFileID, "_",args$settings,"_umap_plot_main_plot_train"), algo="md5", serialize=F)
                )
            ),

            saveObjectHash = digest::digest(paste0(selectedFileID, "_",args$settings,"_editing_umap_render_plot"), algo="md5", serialize=F)
        )

        if(!is.null(settings$groupingVariables)){
            for(groupVariable in settings$groupingVariables){
                res.data$umap_plot[[groupVariable]] <- list(name = NULL, train = NULL, test = NULL, text = NULL)

                plot_unique_hash$umap_plot[[groupVariable]]$train <- digest::digest(paste0(selectedFileID, "_",args$settings,"_umap_plot_train",groupVariable), algo="md5", serialize=F)
                plot_unique_hash$umap_plot[[groupVariable]]$test <- digest::digest(paste0(selectedFileID, "_",args$settings,"_umap_plot_test",groupVariable), algo="md5", serialize=F)
            }
        }

        # Step 1 - Get file details from database
        message("==> Retrieving file details from database")
        db_time <- Sys.time()

        selectedFileDetails <- db.apps.getFileDetails(selectedFileID)
        if (is.null(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            return(list(success = FALSE, message = FALSE))
        }
        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = FALSE))
        }
        message("==> Retrieved file details in ", Sys.time() - db_time)

        # Step 2 - Process file header
        message("==> Processing file header")
        header_time <- Sys.time()
        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply (fileHeader$header$formatted, data.frame)
        fileHeader <- subset (fileHeader, select = -c(.id))

        fileHeader <- fileHeader %>% mutate(unique_count = as.numeric(unique_count)) %>% mutate(position = as.numeric(position))
        fileHeader$remapped = as.character(fileHeader$remapped)
        fileHeader$original = as.character(fileHeader$original)
        message("==> Processed file header in ", Sys.time() - header_time)

        # Step 3 - Filter grouping variables in settings
        message("==> Filtering grouping variables")
        group_time <- Sys.time()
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
        message("==> Grouping variables filtered in ", Sys.time() - group_time)

        # Step 4 - Load dataset
        message("==> Loading dataset")
        load_data_time <- Sys.time()
        dataset <- loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
        dataset_raw <- dataset[, names(dataset) %in% c(settings$selectedColumns, settings$groupingVariables), drop = FALSE]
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
            preProcessMapping <- preProcessResample(dataset_filtered, settings$preProcessDataset, settings$groupingVariables, settings$groupingVariables)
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
            return (list(success = FALSE, message = FALSE, details = FALSE))
        }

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
                        # If removing NAs and no imputation method is requested, drop incomplete rows prior to split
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
                            fit_pp <- preProcessResample(tr_part, settings$preProcessDataset, settings$groupingVariables, settings$groupingVariables)
                            tr_part <- fit_pp$datasetData
                            if (nrow(te_part) > 0L) {
                                te_part <- applyPreProcessResample(te_part, fit_pp, settings$groupingVariables)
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

        umap_test_coords <- list()

        if(!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L){
            for(groupVariable in settings$groupingVariables){
                message("==> Calculating UMAP for grouping variable: ", groupVariable)
                group_var_time <- Sys.time()

                groupingVariable <- fileHeader %>% filter(remapped %in% groupVariable)
                groupingVariable <- groupingVariable$original[1]

                if(as.numeric(settings$selectedPartitionSplit) < 100){
                    umap_train_dataset <- data_training[[groupVariable]]
                }else{
                    umap_train_dataset <- dataset_filtered
                }

                ## Calculate umap for each target data for supervised dimension reduction
                umap_calc[[groupVariable]] <- calculate_umap(umap_train_dataset, groupingVariable, settings, fileHeader)
                tmp_path <- plot_umap(
                    umap_calc[[groupVariable]]$umap_data,
                    umap_calc[[groupVariable]]$pca_result,
                    umap_calc[[groupVariable]]$dataset,
                    "train",
                    groupingVariable,
                    settings,
                    fileHeader,
                    plot_unique_hash$umap_plot[[groupVariable]]$train,
                    feature_cols = umap_calc[[groupVariable]]$feature_cols
                )

                res.data$umap_plot[[groupVariable]]$name <- groupingVariable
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
                        groupingVariable = groupingVariable,
                        fileHeader = fileHeader,
                        feature_cols = umap_calc[[groupVariable]]$feature_cols
                    )
                    umap_test_coords[[groupVariable]] <- test_embed
                    tmp_path <- plot_umap(
                        umap_calc[[groupVariable]]$umap_data,
                        umap_calc[[groupVariable]]$pca_result,
                        data_testing[[groupVariable]],
                        "test",
                        groupingVariable,
                        settings,
                        fileHeader,
                        plot_unique_hash$umap_plot[[groupVariable]]$test,
                        feature_cols = umap_calc[[groupVariable]]$feature_cols,
                        precomputed_embedding = test_embed
                    )
                    res.data$umap_plot[[groupVariable]]$name <- groupingVariable
                    res.data$umap_plot[[groupVariable]]$test <- list(
                        svg = optimizeSVGFile(tmp_path),
                        png = convertSVGtoPNG(tmp_path)
                    )
                }
                message("==> Completed UMAP for grouping variable ", groupVariable, " in ", Sys.time() - group_var_time)
            }
        }

        # Step 8 - Build compact interactive scatter payloads keyed by "main_plot" and each groupVariable (2.4)
        res.data$interactiveData <- tryCatch({
            build_umap_groups <- function(row_idx, primary_grp = NULL) {
                g_map <- stats::setNames(list(), character(0))
                ordered_grps <- unique(c(primary_grp, settings$groupingVariables))
                ordered_grps <- ordered_grps[!is.null(ordered_grps) & !is.na(ordered_grps) & nzchar(ordered_grps)]
                for (remapped_grp in ordered_grps) {
                    if (!(remapped_grp %in% names(dataset))) next
                    mi <- match(remapped_grp, fileHeader$remapped)
                    orig_grp <- if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(remapped_grp)
                    g_map[[orig_grp]] <- I(as.character(dataset[row_idx, remapped_grp, drop = TRUE]))
                }
                g_map
            }

            id_out <- stats::setNames(list(), character(0))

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
                    clusters = NULL,
                    groups = build_umap_groups(main_kept_rows),
                    colorVars = stats::setNames(list(), character(0)),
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

                    mi <- match(groupVariable, fileHeader$remapped)
                    orig_grp <- if (!is.na(mi) && nzchar(fileHeader$original[mi])) as.character(fileHeader$original[mi]) else as.character(groupVariable)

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
                        clusters = NULL,
                        groups = build_umap_groups(all_rows, primary_grp = groupVariable),
                        colorVars = stats::setNames(list(), character(0)),
                        topLoadings = list()
                    )
                }
            }
            id_out
        }, error = function(e) {
            warning(paste0("==> WARNING: Failed to build UMAP interactiveData: ", conditionMessage(e)))
            stats::setNames(list(), character(0))
        })

        # Step 9 - Cache processed data
        message("==> Caching processed data")
        cache_time <- Sys.time()
        
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")
        processingData <- list(
            umap_calc = umap_calc,
            umap_test_coords = umap_test_coords,
            dataset_filtered = dataset_filtered,
            data_training = data_training,
            settings = settings,
            fileHeader = fileHeader,
            plot_unique_hash = plot_unique_hash
        )
        safe_atomic_save_rdata(processingData, tmp_path)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)
        message("==> Caching completed in ", Sys.time() - cache_time)

        end_time <- Sys.time()
        message("==> UMAP plot rendering completed in ", end_time - start_time)

        return (list(success = TRUE, message = res.data))
    }
)
