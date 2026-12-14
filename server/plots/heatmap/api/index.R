#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/heatmap/renderPlot
pandora$handle$plots$heatmap$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        results <- list(status = FALSE, data = NULL, image = NULL, image_png = NULL)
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
        force_refresh <- isTRUE(if (is.list(settings)) settings$forceRefresh else FALSE) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1L])), "true")

        tmp_dir <- get_plots_cache_dir()
        try_serve_cached <- function() {
            cached_hit <- getPreviouslySavedResponse(list(image = plotUniqueHash), list(image = NULL, image_png = NULL), 2L, as_refs = TRUE)
            if (is.list(cached_hit) && isTRUE(cached_hit$success)) {
                return(list(status = TRUE, image = cached_hit$message$image, image_png = cached_hit$message$image_png))
            }
            NULL
        }
        if (!isTRUE(force_refresh)) {
            cached_resp <- try_serve_cached()
            if (!is.null(cached_resp)) {
                return(cached_resp)
            }
        }

        run_hm_cold <- function() {
            if (isTRUE(force_refresh)) {
                old_files <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", plotUniqueHash))
                old_files <- old_files[!grepl("\\.tmp\\.", basename(old_files))]
                if (length(old_files) > 0L) invisible(unlink(old_files))
            } else {
                cached_resp <- try_serve_cached()
                if (!is.null(cached_resp)) {
                    return(cached_resp)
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

            p_svg <- pandora_alloc_atomic_svg(tmp_dir, plotUniqueHash)
            on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
            pandora_open_svg(p_svg$tmp_svg, width = svg_width, height = svg_height, pointsize = 12, family = "Arial", bg = "white")
            svg_dev <- grDevices::dev.cur()
            on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
            grid::grid.newpage()
            grid::pushViewport(grid::viewport(x = 0.02, y = 0.5, width = 0.90, height = 0.94, just = c("left", "center")))
            grid::grid.draw(results$data$gtable)
            grid::popViewport()
            if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

            committed <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
            results$image <- committed$asset_ref
            results$image_png <- committed$asset_ref
            if (isFALSE(results$image)) results$status <- FALSE
        }

        return(list(status = results$status, image = results$image, image_png = results$image_png))
        }

        return(pandora_with_cache_lock(paste0("heatmap:", req$uid, ":", plotUniqueHash), run_hm_cold()))
    }
)


