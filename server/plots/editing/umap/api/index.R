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
            )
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
            dataset_filtered <- na.omit(dataset_filtered)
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
        if(as.numeric(settings$selectedPartitionSplit) < 100){
            if(!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L){
                groupingVariables <- settings$groupingVariables
                split_prop <- max(0.10, min(0.95, as.numeric(settings$selectedPartitionSplit) / 100))

                for(groupVariable in groupingVariables){
                    print(paste0("=====> Creating leak-free data partitions for grouping variable: ", groupVariable))
                    if(groupVariable %in% names(dataset_raw)){
                        raw_sub <- dataset_raw[!is.na(dataset_raw[[groupVariable]]), , drop = FALSE]
                        # If removing NAs and no imputation method is requested, drop incomplete rows prior to split
                        impute_methods <- c("bagImpute", "knnImpute", "medianImpute")
                        if (isTRUE(settings$removeNA) && (!has_preprocess || !any(settings$preProcessDataset %in% impute_methods))) {
                            raw_sub <- na.omit(raw_sub)
                        }
                        if (nrow(raw_sub) <= 3L) {
                            settings$groupingVariables <- setdiff(settings$groupingVariables, groupVariable)
                            next
                        }

                        partition_data <- createDataPartitions(raw_sub, groupVariable, split_prop)
                        tr_part <- partition_data$training
                        te_part <- partition_data$testing

                        if (has_preprocess && nrow(tr_part) > 0L) {
                            fit_pp <- preProcessResample(tr_part, settings$preProcessDataset, settings$groupingVariables, settings$groupingVariables)
                            tr_part <- fit_pp$datasetData
                            if (nrow(te_part) > 0L) {
                                te_part <- applyPreProcessResample(te_part, fit_pp, settings$groupingVariables)
                            }
                        }

                        if (isTRUE(settings$removeNA)) {
                            tr_part <- na.omit(tr_part)
                            te_part <- na.omit(te_part)
                        }

                        if (nrow(tr_part) <= 2L) {
                            settings$groupingVariables <- setdiff(settings$groupingVariables, groupVariable)
                            next
                        }

                        data_training[[groupVariable]] <- tr_part
                        data_testing[[groupVariable]] <- te_part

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
                    tmp_path <- plot_umap(
                        umap_calc[[groupVariable]]$umap_data,
                        umap_calc[[groupVariable]]$pca_result,
                        data_testing[[groupVariable]],
                        "test",
                        groupingVariable,
                        settings,
                        fileHeader,
                        plot_unique_hash$umap_plot[[groupVariable]]$test,
                        feature_cols = umap_calc[[groupVariable]]$feature_cols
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

        # Step 9 - Cache processed data
        message("==> Caching processed data")
        cache_time <- Sys.time()
        
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = tempdir(), fileext = ".Rdata")
        processingData <- list(
            umap_calc = umap_calc,
            dataset_filtered = dataset_filtered,
            data_training = data_training,
            settings = settings,
            fileHeader = fileHeader,
            plot_unique_hash = plot_unique_hash
        )
        saveCachedList(tmp_path, processingData)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)
        message("==> Caching completed in ", Sys.time() - cache_time)

        end_time <- Sys.time()
        message("==> UMAP plot rendering completed in ", end_time - start_time)

        return (list(success = TRUE, message = res.data))
    }
)
