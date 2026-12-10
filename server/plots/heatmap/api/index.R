#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/heatmap/renderPlot
pandora$handle$plots$heatmap$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        results <- list(status = FALSE, data = NULL, image = NULL)
        plotUniqueHash <- ""

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
            plotUniqueHash <- paste0(plotUniqueHash, resampleID)
        }
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(status = FALSE, image = NULL, message = "Forbidden"))
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
            plotUniqueHash <- paste0(plotUniqueHash, args$settings)
        }

        if(length(settings$removeNA) == 0){
            settings$removeNA = FALSE
        }
        if(length(settings$scale) == 0){
            settings$scale = "column"
        }
        # Honor explicit boolean display flags when displayOptions array is omitted
        settings$displayNumbers <- isTRUE(settings$displayNumbers)
        settings$displayLegend <- isTRUE(settings$displayLegend)
        settings$displayColnames <- isTRUE(settings$displayColnames)
        settings$displayRownames <- isTRUE(settings$displayRownames)

        if(length(settings$displayOptions) > 0) {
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

        if(length(settings$plotWidth) == 0){
            settings$plotWidth = 20
        }
        if(length(settings$plotRatio) == 0){
            settings$plotRatio = 0.8
        }
        if(length(settings$clustDistance) == 0){
            settings$clustDistance = "correlation"
        }
        if(length(settings$clustLinkage) == 0){
            settings$clustLinkage = "ward.D2"
        }
        if(length(settings$clustOrdering) == 0){
            settings$clustOrdering = 1
        }
        if(length(settings$fontSizeGeneral) == 0){
            settings$fontSizeGeneral = 10
        }
        if(length(settings$fontSizeRow) == 0){
            settings$fontSizeRow = 9
        }
        if(length(settings$fontSizeCol) == 0){
            settings$fontSizeCol = 9
        }
        if(length(settings$fontSizeNumbers) == 0){
            settings$fontSizeNumbers = 7
        }

        plotUniqueHash <- digest::digest(paste0(plotUniqueHash, "_hm_v2"), algo = "md5", serialize = FALSE)

        tmp_dir <- get_plots_cache_dir()
        cachedFiles <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", plotUniqueHash, ".*\\.svg$"))
        cachedFiles <- cachedFiles[!grepl("\\.tmp\\.", basename(cachedFiles))]
        ## Check if some files were found in cache dir that match our unique hash
        if (length(cachedFiles) > 0L) {
            best_idx <- if (length(cachedFiles) > 1L) which.max(as.numeric(file.info(cachedFiles)$mtime)) else 1L
            if (length(best_idx) == 0L || is.na(best_idx)) best_idx <- 1L
            cachedFile <- cachedFiles[best_idx]
            fsize <- if (file.exists(cachedFile)) file.info(cachedFile)$size else NA_real_
            if (!is.na(fsize) && fsize > 0 && fsize <= 100 * 1024^2) {
                results$status <- TRUE
                results$image <- as.character(RCurl::base64Encode(readBin(cachedFile, "raw", n = fsize), "txt"))
                return(list(status = results$status, image = results$image))
            }
        }

        ## 1st - Get JOB and his Info from database
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(status = FALSE, image = NULL))
        }
        if (!is.null(resampleDetails[[1]]$resampleChildID)) {
            childDetails <- db.apps.getFeatureSetData(resampleDetails[[1]]$resampleChildID)
            if (!is.null(childDetails) && length(childDetails) > 0L) {
                resampleDetails <- childDetails
            }
        }

        if(length(settings$selectedColumns) == 0) {
            settings$selectedColumns <- tail(resampleDetails[[1]]$outcome$remapped, 2)
        } 
        if(length(settings$selectedRows) == 0) {
            settings$selectedRows <- tail(resampleDetails[[1]]$features$remapped, 20)
        }

        resamplePath <- downloadDataset(resampleDetails[[1]]$remotePathMain)
        if (isFALSE(resamplePath) || is.na(resamplePath)) {
            return(list(status = FALSE, image = NULL))
        }
        
        data <- loadDataFromFileSystem(resamplePath)

        ## Build fileHeader data.frame from resampleDetails[[1]] (outcome may be a list rather than data.frame)
        header_parts <- list()
        for (slot_nm in c("features", "outcome", "classes")) {
            part <- resampleDetails[[1]][[slot_nm]]
            if (is.data.frame(part) && all(c("remapped", "original") %in% names(part)) && nrow(part) > 0L) {
                header_parts[[slot_nm]] <- data.frame(
                    remapped = as.character(part$remapped),
                    original = as.character(part$original),
                    stringsAsFactors = FALSE
                )
            } else if (is.list(part) && !is.null(part$remapped) && !is.null(part$original) && length(part$remapped) > 0L) {
                header_parts[[slot_nm]] <- data.frame(
                    remapped = as.character(part$remapped),
                    original = as.character(part$original),
                    stringsAsFactors = FALSE
                )
            }
        }
        fileHeader <- if (length(header_parts) > 0L) {
            fh <- do.call(rbind, header_parts)
            fh[!duplicated(fh$remapped), , drop = FALSE]
        } else {
            NULL
        }

        ## Remove all other than necessary selectedColumns
        data <- data[, names(data) %in% c(settings$selectedRows, settings$selectedColumns), drop = FALSE]

        input_args <- list(
            data = data,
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

        process.execution <- tryCatch(
            garbage <- R.utils::captureOutput(
                results$data <- R.utils::withTimeout(do.call(plot.heatmap, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
            ),
            error = function(e) { return(e) }
        )
        if(!inherits(process.execution, "error") && !inherits(results$data, 'try-error') && !is.null(results$data)){
            results$status <- TRUE
        }else{
            if(inherits(results$data, 'try-error')){
                message <- base::geterrmessage()
                process.execution$message <- message
            }
            results$data <- process.execution$message
            cat("===> ERROR (heatmap/render-plot): ", as.character(results$data), "\n")
        }

        if(isTRUE(results$status)){
            raw_w_cm <- suppressWarnings(as.numeric(settings$plotWidth))
            if (length(raw_w_cm) != 1L || is.na(raw_w_cm) || !is.finite(raw_w_cm) || raw_w_cm <= 0) raw_w_cm <- 20
            raw_ratio <- suppressWarnings(as.numeric(settings$plotRatio))
            if (length(raw_ratio) != 1L || is.na(raw_ratio) || !is.finite(raw_ratio) || raw_ratio <= 0) raw_ratio <- 0.8
            raw_ratio <- min(2.0, max(0.4, raw_ratio))

            svg_width <- min(18, max(9.5, (raw_w_cm / 2.54) + 1.4))
            svg_height <- min(16, max(6.5, (raw_w_cm / 2.54) * raw_ratio + 0.6))

            tmp_path <- tempfile(pattern = plotUniqueHash, tmpdir = get_plots_cache_dir(), fileext = ".svg")
            svg(tmp_path, width = svg_width, height = svg_height, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
            on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
            grid::grid.newpage()
            grid::pushViewport(grid::viewport(x = 0.02, y = 0.5, width = 0.90, height = 0.94, just = c("left", "center")))
            grid::grid.draw(results$data$gtable)
            grid::popViewport()
            grDevices::dev.off()

            results$image <- optimizeSVGFile(tmp_path)
            if (isFALSE(results$image)) results$status <- FALSE
        }

        return(list(status = results$status, image = results$image))
    }
)


