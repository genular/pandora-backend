#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/editing/heatmap/renderPlot
pandora$handle$plots$editing$heatmap$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        response_data <- list(
            clustering_plot = NULL, clustering_plot_png = NULL, 
            saveObjectHash = NULL)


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

        if(is_var_empty(settings$selectedRows) == TRUE){
            settings$selectedRows = NULL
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

        plot_unique_hash <- list(
            clustering_plot = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_clustering_plot_v2"), algo = "md5", serialize = FALSE),
            saveObjectHash = digest::digest(paste0(selectedFileID, "_", file_identity, "_", settings_hash_str, "_editing_clustering_render_plot_v2"), algo = "md5", serialize = FALSE)
        )

        if (isTRUE(force_refresh)) {
            tmp_dir_clean <- resolve_plots_cache_dir()
            for (h_val in unlist(plot_unique_hash)) {
                old_files <- list.files(tmp_dir_clean, full.names = TRUE, pattern = paste0("^", h_val))
                if (length(old_files) > 0L) invisible(unlink(old_files))
            }
        } else {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 3)
            if (is.list(resp_check)) {
                print("==> Serving request response from cache")
                return(resp_check)
            }
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1,]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath)) {
            return(list(success = FALSE, message = response_data))
        }

        fileHeader <- jsonlite::fromJSON(selectedFileDetails[1,]$details)
        fileHeader <- plyr::ldply (fileHeader$header$formatted, data.frame)
        fileHeader <- subset (fileHeader, select = -c(.id))

        fileHeader <- fileHeader %>% mutate(unique_count = as.numeric(unique_count)) %>% mutate(position = as.numeric(position))
        fileHeader$remapped = as.character(fileHeader$remapped)
        fileHeader$original = as.character(fileHeader$original)

        dataset <- loadDataFromFileSystem(selectedFilePath)

        if(is_null(settings$selectedColumns)) {
            print("Selected Columns are not set, taking initial ones")
            selectedColumns <- fileHeader %>% arrange(unique_count) %>% slice(1) %>% arrange(position) %>% select(remapped)
            settings$selectedColumns <- tail(selectedColumns$remapped, 1)
        } 
        if(is_null(settings$selectedRows)) {
            print("Selected Rows are not set, taking initial ones")
            selectedRows <- fileHeader %>% arrange(unique_count) %>% slice(2:n()) %>% arrange(position) %>% select(remapped)
            settings$selectedRows <- tail(selectedRows$remapped, -1)
        }
        settings$selectedRows <- setdiff(settings$selectedRows, settings$selectedColumns)

        dataset <- dataset[, names(dataset) %in% c(settings$selectedRows, settings$selectedColumns), drop = FALSE]

        num_test <- dataset %>% select(where(is.numeric))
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

            print(paste("==> Selected Columns 4.1: ", length(settings$selectedColumns), " Dataset columns: ", ncol(dataset_filtered), " Dataset rows: ", nrow(dataset_filtered)))
        }

        if(isTRUE(settings$removeNA)){
            dataset_filtered <- na.omit(dataset_filtered)
        }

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

            tmp_path <- tempfile(pattern = plot_unique_hash[["clustering_plot"]], tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
            svg(tmp_path, width = svg_width, height = svg_height, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
            on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
            grid::grid.newpage()
            grid::pushViewport(grid::viewport(width = 0.96, height = 0.96))
            grid::grid.draw(clustering_out$gtable)
            grid::popViewport()
            grDevices::dev.off()

            response_data$clustering_plot <- optimizeSVGFile(tmp_path)
            response_data$clustering_plot_png <- convertSVGtoPNG(tmp_path)
        }else{
            print("===> Error while plot.heatmap")
            print("=============> Columns used in clustering")
            header_mapped <- fileHeader %>% filter(remapped %in% names(dataset_filtered))
            print(header_mapped$original)
            print("=============> Clustering output:")
            print(clustering_out)
        }

        ## save data for latter use (use if/else, never ifelse(), so full objects aren't truncated to length 1!)
        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = resolve_plots_cache_dir(), fileext = ".Rdata")
        processingData <- list(
            input_args = if (exists("input_args")) input_args else FALSE,
            clustering_out = if (exists("clustering_out")) clustering_out else FALSE,
            settings = if (exists("settings")) settings else FALSE,
            dataset = if (exists("dataset")) dataset else FALSE,
            dataset_filtered_processed = if (exists("dataset_filtered")) dataset_filtered else FALSE
        )
        saveCachedList(tmp_path, processingData)
        response_data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)

        return (list(success = TRUE, message = response_data))
    }
)


