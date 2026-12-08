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
            plot_ind_contrib_bar_plot = NULL, plot_ind_contrib_bar_plot_png = NULL
        )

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

        if(is_var_empty(settings$aspect_ratio) == TRUE){
            settings$aspect_ratio <- 1
        }

        if(is_var_empty(settings$plot_size) == TRUE){
            settings$plot_size <- 12
        }

        if(is_var_empty(settings$kmo_bartlett_limit) == TRUE){
            settings$kmo_bartlett_limit <- 1500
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
            res.data$plot_ind_cos2_correlation_grouped = list()
            res.data$plot_ind_cos2_correlation_grouped_biplot = list()

            for(groupVariable in settings$groupingVariables){
                res.data$plot_ind_cos2_correlation_grouped[[groupVariable]] <- list(name = NULL, svg = NULL, png = NULL)
                res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- list(name = NULL, svg = NULL, png = NULL)

                plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_", groupVariable), algo="md5", serialize=F)
                plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]] <- digest::digest(paste0(cache_key_base, "plot_ind_cos2_correlation_grouped_biplot_", groupVariable), algo="md5", serialize=F)
            }
        }

        resp_cache_path <- file.path(tempdir(check = TRUE), paste0("pca_resp_", digest::digest(cache_key_base, algo = "md5", serialize = FALSE), ".rds"))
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
            return (list(success = FALSE, message = FALSE, details = FALSE))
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
            dataset_filtered <- na.omit(dataset_filtered)
        }
        print(paste("==> Selected Columns 6: ", length(settings$selectedColumns), " Dataset columns: ",ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))

        if(nrow(dataset_filtered) <= 2) {
            print("==> No enough rows to proceed with PCA analysis")
            return (list(success = FALSE, message = FALSE, details = FALSE))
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

        # Only disable FactoMineR unit scaling when the user actually scaled/range-normalized columns
        scale.unit <- !(is.character(settings$preProcessDataset) && any(c("scale", "range") %in% settings$preProcessDataset))
        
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
                return(list(success = FALSE, message = FALSE, details = FALSE))
            }
        } else if (ncol(input_data) < 2L) {
            print("==> Not enough columns to proceed with MCA analysis")
            return(list(success = FALSE, message = FALSE, details = FALSE))
        }

        res.info$input_dataset_example <- convertToString(str(input_data))
        ncp_safe <- max(2L, min(10L, ncol(input_data), nrow(input_data) - 1L))

        if(settings$analysis_method == "PCA"){
            analysis_results <- PCA(input_data, scale.unit = scale.unit, ncp = ncp_safe, graph = FALSE)
        }else if(settings$analysis_method == "MCA"){
            ## Convert to factors
            col_names <- names(input_data)
            input_data[, col_names] <- lapply(input_data[, col_names, drop = FALSE], factor)

            analysis_results <- MCA(input_data, ncp = ncp_safe, graph = FALSE)
        }else{
            settings$analysis_method <- "PCA"
            analysis_results <- PCA(input_data, scale.unit = scale.unit, ncp = ncp_safe, graph = FALSE)
        }
        print(paste("==> analysis completed"))

        res.info$pca <- convertToString(summary(analysis_results))

        ## Strictly numeric dataframe for kmo and cor methods
        input_data_numeric <- input_data[, vapply(input_data, is.numeric, logical(1)), drop = FALSE]

        if(ncol(input_data_numeric) >= 2L && ncol(input_data_numeric) < settings$kmo_bartlett_limit){

            columns_with_na <- names(which(colSums(is.na(input_data_numeric)) > 0))

            if(length(columns_with_na) == 0 && settings$analysis_method == "PCA"){
                print("=====> Calculating KMO and bartlett")
                data_correlation <- cor(input_data_numeric)
                
                res.info$kmo <- tryCatch(
                    convertToString(kmo_test(data_correlation)),
                    error = function(e) convertToString(paste0("KMO test could not be computed: ", conditionMessage(e)))
                )
                res.info$bartlett <- tryCatch(
                    convertToString(psych::cortest.bartlett(data_correlation, n = nrow(input_data_numeric))),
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
            info_msg <- if (ncol(input_data_numeric) < 2L) {
                "=====> Skipping calculation of KMO and bartlett, fewer than 2 numeric columns detected."
            } else {
                paste0("=====> Skipping calculation of KMO and bartlett, more than ", settings$kmo_bartlett_limit, " columns detected: ", ncol(input_data_numeric))
            }

            res.info$kmo <-  convertToString(info_msg)
            res.info$bartlett <-  convertToString(info_msg)

            print(info_msg)
        }


        print("=====> INFO: Eigenvalues / Variances")
        # Eigenvalues / Variances
        eig.val <- get_eigenvalue(analysis_results)

        res.info$eig <- convertToString(eig.val)

        print("=====> INFO: Eigenvalues DONE")

        # Dimension description & resolved PC axes (supports settings$axes, pcX/pcY, pcaComponentsDisplayX/Y)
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

        res.desc <- tryCatch(
            dimdesc(analysis_results, axes = sort(unique(c(seq_len(min(2L, n_dims_avail)), settings$axes))), proba = 0.05),
            error = function(e) {
                cat("=====> WARNING: dimdesc failed:", conditionMessage(e), "\n")
                NULL
            }
        )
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

        # Visualize the eigenvalues
        print("=====> INFO: Visualize the eigenvalues START")
        tmp_path <- plots_fviz_eig(analysis_results, settings, plot_unique_hash[["plot_scree"]]) 
        res.data$plot_scree = optimizeSVGFile(tmp_path)
        res.data$plot_scree_png = convertSVGtoPNG(tmp_path)
        print("=====> INFO: Visualize the eigenvalues DONE")

        ############# Graph of variables
        print("=====> INFO: Visualize variables START")
        var <- plots_fviz_var(analysis_results, settings)
        print("=====> INFO: Visualize variables DONE")

        ## Coordinates
        res.info$var$coord <- var$coord
        ## Cos2: quality on the factore map
        res.info$var$cos2 <- var$cos2
        ## Contributions to the principal components
        res.info$var$contrib <- var$contrib

        # Visualize the results individuals and variables, respectively.
        print("=====> INFO: Visualize individuals and variables START")
        tmp_path <- plots_fviz_ind_vars(analysis_results, "cos2", "var", settings, plot_unique_hash[["plot_var_cos2_correlation"]], dataset_filtered, fileHeader)

        res.data$plot_var_cos2_correlation = optimizeSVGFile(tmp_path)
        res.data$plot_var_cos2_correlation_png = convertSVGtoPNG(tmp_path)
        print("=====> INFO: Visualize individuals and variables DONE")

        # Classify the variables into up to 3 groups using kmeans (bounded by unique variable coordinates)
        set.seed(1337)
        print("=====> INFO: kmeans START")
        n_unique_var <- nrow(unique(var$coord))
        if (n_unique_var >= 2L) {
            res.km <- kmeans(var$coord, centers = min(3L, n_unique_var), nstart = 25)
            grp <- as.factor(res.km$cluster)
        } else {
            res.km <- NULL
            grp <- factor(rep("1", nrow(var$coord)))
        }
        print("=====> INFO: kmeans END")

        tmp_path <- plots_fviz_ind_vars(analysis_results, grp, "var", settings, plot_unique_hash[["plot_var_cos2_correlation_cluster"]], dataset_filtered, fileHeader, TRUE)

        res.data$plot_var_cos2_correlation_cluster = optimizeSVGFile(tmp_path)
        res.data$plot_var_cos2_correlation_cluster_png = convertSVGtoPNG(tmp_path)

        # Visualize the cos2 of variables on all the dimensions using the corrplot package (cap wide matrices cleanly)
        tmp_path <- plots_corrplot(var$cos2, settings, plot_unique_hash[["plot_var_cos2_corrplot"]], max_rows = 50L)
        res.data$plot_var_cos2_corrplot = optimizeSVGFile(tmp_path)
        res.data$plot_var_cos2_corrplot_png = convertSVGtoPNG(tmp_path)
        #  bar plot of variables cos2 
        tmp_path <- plots_fviz_cos2(analysis_results, "var", settings, plot_unique_hash[["plot_var_bar_plot"]], axes = settings$axes)
        res.data$plot_var_bar_plot = optimizeSVGFile(tmp_path)
        res.data$plot_var_bar_plot_png = convertSVGtoPNG(tmp_path)

        # The most important (or, contributing) variables highlighted on the correlation plot
        tmp_path <- plots_fviz_ind_vars(analysis_results, "contrib", "var", settings, plot_unique_hash[["plot_var_contrib_correlation"]], dataset_filtered, fileHeader)
        res.data$plot_var_contrib_correlation = optimizeSVGFile(tmp_path)
        res.data$plot_var_contrib_correlation_png = convertSVGtoPNG(tmp_path)
        # Highlight the most contributing variables for each dimension:
        tmp_path <- plots_corrplot(var$contrib, settings, plot_unique_hash[["plot_var_contrib_corrplot"]], max_rows = 50L)
        res.data$plot_var_contrib_corrplot = optimizeSVGFile(tmp_path)
        res.data$plot_var_contrib_corrplot_png = convertSVGtoPNG(tmp_path)
        # Draw a bar plot of variable contributions
        tmp_path <- plots_fviz_contrib(analysis_results, "var", settings$axes, 10, settings, plot_unique_hash[["plot_var_contrib_bar_plot"]])
        res.data$plot_var_contrib_bar_plot = optimizeSVGFile(tmp_path)
        res.data$plot_var_contrib_bar_plot_png = convertSVGtoPNG(tmp_path)

        ############# Graph of individuals
        ind <- plots_fviz_ind(analysis_results, settings)

        ## Coordinates
        res.info$ind$coord <- ind$coord
        ## Cos2: quality on the factore map
        res.info$ind$cos2 <- ind$cos2
        ## Contributions to the principal components
        res.info$ind$contrib <- ind$contrib

        # Correlation circle
        tmp_path <- plots_fviz_ind_vars(analysis_results, "cos2", "ind", settings, plot_unique_hash[["plot_ind_cos2_correlation"]], dataset_filtered, fileHeader)
        res.data$plot_ind_cos2_correlation = optimizeSVGFile(tmp_path)
        res.data$plot_ind_cos2_correlation_png = convertSVGtoPNG(tmp_path)

        if(!is.null(settings$groupingVariables)){

            for(groupVariable in settings$groupingVariables){
                # groupVariable is remaped value
                groupingVariable <- fileHeader %>% filter(remapped %in% groupVariable)
                groupingVariable <- groupingVariable$original

                tmp_path <- plots_fviz_ind_grouped(analysis_results, dataset_filtered, settings, groupingVariable, fileHeader, plot_unique_hash$plot_ind_cos2_correlation_grouped[[groupVariable]])
                res.data$plot_ind_cos2_correlation_grouped[[groupVariable]]$name <- groupingVariable
                res.data$plot_ind_cos2_correlation_grouped[[groupVariable]]$svg <- optimizeSVGFile(tmp_path)
                res.data$plot_ind_cos2_correlation_grouped[[groupVariable]]$png <- convertSVGtoPNG(tmp_path)

                tmp_path <- plots_fviz_biplot_grouped(analysis_results, dataset_filtered, settings, groupingVariable, fileHeader, plot_unique_hash$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]])
                res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]]$name <- groupingVariable
                res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]]$svg <- optimizeSVGFile(tmp_path)
                res.data$plot_ind_cos2_correlation_grouped_biplot[[groupVariable]]$png <- convertSVGtoPNG(tmp_path)
            }
        }

        print("=====> INFO: Generating images for PCA")

        # Quality of representation (top 30 individuals when nrow > 30)
        tmp_path <- plots_corrplot(ind$cos2, settings, plot_unique_hash[["plot_ind_cos2_corrplot"]], max_rows = 30L)
        res.data$plot_ind_cos2_corrplot = optimizeSVGFile(tmp_path)
        res.data$plot_ind_cos2_corrplot_png = convertSVGtoPNG(tmp_path)
        # bar plot of individuals cos2 (top 30 when nrow > 30)
        tmp_path <- plots_fviz_cos2(analysis_results, "ind", settings, plot_unique_hash[["plot_ind_bar_plot"]], axes = settings$axes, top = 30L)
        res.data$plot_ind_bar_plot = optimizeSVGFile(tmp_path)
        res.data$plot_ind_bar_plot_png = convertSVGtoPNG(tmp_path)
        # The most important (or, contributing) individuals highlighted on the factor map
        tmp_path <- plots_fviz_ind_vars(analysis_results, "contrib", "ind", settings, plot_unique_hash[["plot_ind_contrib_correlation"]], dataset_filtered, fileHeader)
        res.data$plot_ind_contrib_correlation = optimizeSVGFile(tmp_path)
        res.data$plot_ind_contrib_correlation_png = convertSVGtoPNG(tmp_path)
        # Contributions of individuals to PCs (top 30 individuals when nrow > 30)
        tmp_path <- plots_corrplot(ind$contrib, settings, plot_unique_hash[["plot_ind_contrib_corrplot"]], max_rows = 30L)
        res.data$plot_ind_contrib_corrplot = optimizeSVGFile(tmp_path)
        res.data$plot_ind_contrib_corrplot_png = convertSVGtoPNG(tmp_path)
        # Contributions of individuals to selected PCs
        tmp_path <- plots_fviz_contrib(analysis_results, "ind", settings$axes, 10, settings, plot_unique_hash[["plot_ind_contrib_bar_plot"]])
        res.data$plot_ind_contrib_bar_plot = optimizeSVGFile(tmp_path)
        res.data$plot_ind_contrib_bar_plot_png = convertSVGtoPNG(tmp_path)

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = tempdir(), fileext = ".Rdata")
        processingData <- list(
            res.info = res.info, 
            res.pca = analysis_results, 
            input_data = input_data, 
            settings = settings, 
            dataset_filtered = dataset_filtered, 
            fileHeader = fileHeader,
            res.km = res.km,
            res.data = res.data
        )
        saveCachedList(tmp_path, processingData)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)


        tmp_path <- tempfile(pattern = plot_unique_hash[["saveDatasetHash"]], tmpdir = tempdir(), fileext = ".csv")
        saveCachedList(tmp_path, input_data, type = "csv")
        res.data$saveDatasetHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-4)

        # Omit large unused var/ind raw matrices from JSON response (retained inside exported .Rdata)
        res.info.response <- res.info
        res.info.response$var <- NULL
        res.info.response$ind <- NULL

        final_response <- list(success = TRUE, message = res.data, details = res.info.response)
        tryCatch(saveRDS(final_response, resp_cache_path), error = function(e) NULL)

        return(final_response)
    }
)
