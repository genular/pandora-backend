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

        plot_unique_hash <- list(
            columns = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_columns_v2"), algo = "md5", serialize = FALSE),
            saveObjectHash = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_overview_getAvaliableColumns_hash_v2"), algo = "md5", serialize = FALSE)
        )

        if (isTRUE(force_refresh)) {
            tmp_dir_clean <- tempdir(check = TRUE)
            for (h_val in unlist(plot_unique_hash)) {
                old_files <- list.files(tmp_dir_clean, full.names = TRUE, pattern = paste0("^", h_val))
                if (length(old_files) > 0L) invisible(unlink(old_files))
            }
        } else {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 2)
            if (is.list(resp_check)) {
                message("==> Serving getAvaliableColumns from cache")
                return(resp_check)
            }
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }
        message("==> Completed Step 2: File details retrieved in ", Sys.time() - step_time)


        # Step 3 - Process File Header
        message("==> Step 3: Processing file header")
        step_time <- Sys.time()
        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply(fileHeader$header$formatted, data.frame)
        fileHeader <- subset(fileHeader, select = -c(.id))
        fileHeader <- fileHeader %>% mutate(
            unique_count = as.numeric(unique_count), 
            position = as.numeric(position),
            remapped = as.character(remapped), 
            original = as.character(original)
        )
        message("==> Completed Step 3: File header processed in ", Sys.time() - step_time)


        # Step 4 - Load Dataset
        message("==> Step 4: Loading dataset")
        step_time <- Sys.time()
        dataset <- loadDataFromFileSystem(selectedFilePath, header = T, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE)
        message("==> Completed Step 4: Dataset loaded in ", Sys.time() - step_time)


        # Step 5 - Filter Columns (preserve data.frame with drop = FALSE & guard all-NA columns)
        message("==> Step 5: Filtering columns")
        step_time <- Sys.time()
        num_mask <- vapply(dataset, is.numeric, logical(1))
        col_check <- dataset[, num_mask, drop = FALSE]
        valid_numeric <- colnames(col_check)
        if (ncol(col_check) > 0L) {
            non_zv_mask <- vapply(col_check, function(x) {
                xf <- x[is.finite(x)]
                length(xf) >= 2L && max(xf) != min(xf)
            }, logical(1))
            valid_zv <- colnames(col_check)[non_zv_mask]
        } else {
            valid_zv <- character(0)
        }
        
        col_10p_mask <- vapply(seq_len(ncol(dataset)), function(i) {
            unique_values_count <- length(unique(dataset[, i]))
            total_values_count <- nrow(dataset)
            unique_values_count < total_values_count / 10 || 
            (unique_values_count >= 2 && unique_values_count <= 5 && total_values_count <= 25)
        }, logical(1))
        valid_10p <- colnames(dataset)[col_10p_mask]
        message("==> Completed Step 5: Columns filtered in ", Sys.time() - step_time)


        # Step 6 - Calculate NA Percentage (vectorized named lookup aligned by match())
        message("==> Step 6: Calculating NA percentage")
        step_time <- Sys.time()
        na_pct_vec <- round(vapply(dataset, function(col) mean(is.na(col)), numeric(1)), digits = 2)
        message("==> Completed Step 6: NA percentage calculated in ", Sys.time() - step_time)

        # Step 7 - Prepare Response Data
        message("==> Step 7: Preparing response data")
        step_time <- Sys.time()
        response_data$columns <- fileHeader %>%
            mutate(
                valid_numeric = if_else(remapped %in% valid_numeric, 1, 0),
                valid_zv = if_else(remapped %in% valid_zv, 1, 0),
                valid_10p = if_else(remapped %in% valid_10p, 1, 0),
                na_percentage = unname(na_pct_vec[match(remapped, names(na_pct_vec))])
            ) %>% arrange(desc(valid_10p))
        message("==> Completed Step 7: Response data prepared in ", Sys.time() - step_time)



        tmp_path <- tempfile(pattern = plot_unique_hash[["columns"]], tmpdir = tempdir(), fileext = ".RDS")
        saveCachedList(tmp_path, response_data$columns)

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = tempdir(), fileext = ".Rdata")
        processingData <- list(
            columns = response_data$columns,
            settings = settings,
            fileHeader = fileHeader
        )
        saveCachedList(tmp_path, processingData)
        response_data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)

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
            tmp_dir_clean <- tempdir(check = TRUE)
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
            tmp_path <- tempfile(pattern = plot_unique_hash[["table_plot"]], tmpdir = tempdir(), fileext = ".svg")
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
            tmp_path <- tempfile(pattern = plot_unique_hash[["distribution_plot"]], tmpdir = tempdir(), fileext = ".svg")
            message("==> Saving distribution plot to ", tmp_path)
            
            svg(tmp_path, width = 12 * settings$aspect_ratio, height = 12, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
                print(rendered_plot_matrix)
            dev.off()
            
            message("==> Optimizing SVG file")
            response_data$distribution_plot = optimizeSVGFile(tmp_path)
            message("==> Converting SVG to PNG")
            response_data$distribution_plot_png = convertSVGtoPNG(tmp_path)
        }
        message("==> Completed Step 10: Distribution plot rendering took ", Sys.time() - step_time)

        # Step 11 - Save cached data
        message("==> Step 11: Caching data")
        step_time <- Sys.time()
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = tempdir(), fileext = ".Rdata")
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
