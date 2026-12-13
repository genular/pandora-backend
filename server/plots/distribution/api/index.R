#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @GET /plots/distribution/render-plot
pandora$handle$plots$distribution$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        response_data <- list(histogram = NULL, histogram_png = NULL, density = NULL, density_png = NULL, boxplot = NULL, boxplot_png = NULL)

        resampleID <- 0
        ## distributionTraining, distributionTesting, distributionResample
        remoteDataset <- "distributionTraining"

        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(success = FALSE, message = response_data))
        }

        if("remoteDataset" %in% names(args)){
            remoteDataset <- as.character(args$remoteDataset)
        }

        # Include remoteDataset and layout version in cache hash so renders never collide or serve stale clipped strips
        plot_unique_hash <- list(
            histogram = digest::digest(paste0(resampleID, "_", remoteDataset, "_histogram_distribution_v2"), algo="md5", serialize=F), 
            density = digest::digest(paste0(resampleID, "_", remoteDataset, "_density_distribution_v2"), algo="md5", serialize=F), 
            boxplot = digest::digest(paste0(resampleID, "_", remoteDataset, "_boxplot_distribution_v2"), algo="md5", serialize=F)
        )
        force_refresh <- isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1L])), "true")

        tmp_dir <- get_plots_cache_dir()
        try_serve_cached <- function() {
            resp_check <- getPreviouslySavedResponse(plot_unique_hash, response_data, 6L)
            if (is.list(resp_check) && isTRUE(resp_check$success)) {
                return(resp_check)
            }
            NULL
        }
        if (!isTRUE(force_refresh)) {
            cached_resp <- try_serve_cached()
            if (!is.null(cached_resp)) {
                return(cached_resp)
            }
        }

        run_dist_cold <- function() {
            if (isTRUE(force_refresh)) {
                for (h_val in unlist(plot_unique_hash)) {
                    old_files <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", h_val))
                    old_files <- old_files[!grepl("\\.tmp\\.", basename(old_files))]
                    if (length(old_files) > 0L) invisible(unlink(old_files))
                }
            } else {
                cached_resp <- try_serve_cached()
                if (!is.null(cached_resp)) {
                    return(cached_resp)
                }
            }

        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        if (!is.null(resampleDetails[[1]]$resampleChildID)) {
            childID <- resampleDetails[[1]]$resampleChildID
            childDetails <- db.apps.getFeatureSetData(childID)
            if (!is.null(childDetails) && length(childDetails) > 0L) {
                resampleDetails <- childDetails
                resampleID <- childID
            }
        }
        resampleMappings <- db.apps.getDatasetResamplesMappings(resampleID)

        remotePathMain <- resampleDetails[[1]]$remotePathMain
        remotePathTrain <- resampleDetails[[1]]$remotePathTrain
        remotePathTest <- resampleDetails[[1]]$remotePathTest

        remotePath <- remotePathMain
        if(remoteDataset == "distributionTraining"){
            remotePath <- remotePathTrain
        }else if(remoteDataset == "distributionTesting"){
            remotePath <- remotePathTest
        }else if(remoteDataset == "distributionResample"){
            remotePath <- remotePathMain
        }

        datasetPath <- downloadDataset(remotePath)
        if (isFALSE(datasetPath) || is.na(datasetPath)) {
            return(list(success = FALSE, message = response_data))
        }

        outcome_col <- as.character(resampleDetails[[1]]$outcome$remapped[1])
        outcome_label <- as.character(resampleDetails[[1]]$outcome$original[1])
        feat_remapped <- as.character(resampleDetails[[1]]$features$remapped)
        feat_original <- as.character(resampleDetails[[1]]$features$original)

        data <- loadDataFromFileSystem(datasetPath, retype = FALSE)
        ## Keep only selected features and outcome (preserve data.frame with drop = FALSE)
        keep_cols <- intersect(c(feat_remapped, outcome_col), names(data))
        if (!(outcome_col %in% keep_cols) || length(setdiff(keep_cols, outcome_col)) == 0L) {
            return(list(success = FALSE, message = response_data))
        }
        data <- data[, keep_cols, drop = FALSE]

        # Only training/testing split CSVs contain remapped outcome codes; main resample CSV already has original labels
        if (remoteDataset %in% c("distributionTraining", "distributionTesting") &&
            is.data.frame(resampleMappings) && nrow(resampleMappings) > 0L) {
            if ("class_column" %in% names(resampleMappings)) {
                outcome_map <- resampleMappings[as.character(resampleMappings$class_column) == outcome_col, , drop = FALSE]
            } else {
                outcome_map <- resampleMappings
            }
            if (nrow(outcome_map) > 0L) {
                print("Remapping outcome column values")
                data[[outcome_col]] <- plyr::mapvalues(
                    as.character(data[[outcome_col]]),
                    from = as.character(outcome_map$class_remapped),
                    to = as.character(outcome_map$class_original),
                    warn_missing = FALSE
                )
            }
        }
        data[[outcome_col]] <- as.factor(data[[outcome_col]])

        print("Melting data")
        data_plot <- reshape2::melt(data, id.vars = outcome_col)
        data_plot$value <- suppressWarnings(as.numeric(data_plot$value))

        print("Renaming variables")
        data_plot$variable <- plyr::mapvalues(
            data_plot$variable,
            from = feat_remapped,
            to = feat_original,
            warn_missing = FALSE
        )

        wrap_dist_label <- function(labels, width = 18L) {
            vapply(as.character(labels), function(s) {
                if (is.na(s) || !nzchar(s) || nchar(s) <= width) return(s)
                spaced <- gsub("_", "_ ", s, fixed = TRUE)
                wrapped <- paste(strwrap(spaced, width = width), collapse = "\n")
                gsub("_ ", "_", wrapped, fixed = TRUE)
            }, character(1), USE.NAMES = FALSE)
        }
        dist_labeller <- labeller(variable = wrap_dist_label)
        n_facets <- max(1L, length(unique(data_plot$variable)))
        n_cols <- if (n_facets <= 1L) 1L else if (n_facets <= 4L) 2L else if (n_facets <= 9L) 3L else if (n_facets <= 16L) 4L else 5L
        n_rows <- ceiling(n_facets / n_cols)
        dist_w <- if (n_cols <= 2L) 9 else if (n_cols == 3L) 11 else 13.5
        dist_h <- min(20, max(6.5, n_rows * 2.45 + 1.2))
        dist_theme <- theme(
            strip.text = element_text(size = 8.8, face = "bold", lineheight = 0.96, margin = margin(3, 5, 3, 5, "pt")),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            panel.spacing = unit(0.6, "lines"),
            plot.margin = margin(12, 16, 12, 12, "pt")
        )

        ## 1.1 Overlaid histograms (data-adaptive bins = 30 instead of fixed binwidth = 0.5, free scales)
        p_hist_paths <- pandora_alloc_atomic_svg(tmp_dir, plot_unique_hash[["histogram"]])
        on.exit(unlink(c(p_hist_paths$tmp_svg, p_hist_paths$tmp_png), force = TRUE), add = TRUE)
        pandora_open_svg(p_hist_paths$tmp_svg, width = dist_w, height = dist_h, pointsize = 12, family = "Arial", bg = "white")
        svg_dev_hist <- grDevices::dev.cur()
        tryCatch({
            p_hist <- ggplot(data_plot, aes(x = value, fill = .data[[outcome_col]])) +
                      geom_histogram(bins = 30, position = "dodge", na.rm = TRUE) +
                      facet_wrap(~variable, ncol = n_cols, scales = "free", labeller = dist_labeller) +
                      guides(fill = guide_legend(title = outcome_label)) +
                      ylab("Count") +
                      xlab("Value") +
                      dist_theme
            suppressWarnings(print(p_hist))
        }, finally = {
            if (svg_dev_hist > 1L && svg_dev_hist %in% grDevices::dev.list()) grDevices::dev.off(svg_dev_hist)
        })

        comm_hist <- pandora_commit_atomic_svg(p_hist_paths, convert_png = TRUE)
        response_data$histogram <- if (!is.null(comm_hist$final_svg)) optimizeSVGFile(comm_hist$final_svg) else FALSE
        response_data$histogram_png <- comm_hist$png_b64

        ## 1.2 Density plots
        p_dens_paths <- pandora_alloc_atomic_svg(tmp_dir, plot_unique_hash[["density"]])
        on.exit(unlink(c(p_dens_paths$tmp_svg, p_dens_paths$tmp_png), force = TRUE), add = TRUE)
        pandora_open_svg(p_dens_paths$tmp_svg, width = dist_w, height = dist_h, pointsize = 12, family = "Arial", bg = "white")
        svg_dev_dens <- grDevices::dev.cur()
        tryCatch({
            p_dens <- ggplot(data_plot, aes(x = value, colour = .data[[outcome_col]])) +
                      geom_density(na.rm = TRUE) +
                      facet_wrap(~variable, ncol = n_cols, scales = "free", labeller = dist_labeller) +
                      labs(color = outcome_label) +
                      ylab("Density") +
                      xlab("Value") +
                      dist_theme
            suppressWarnings(print(p_dens))
        }, finally = {
            if (svg_dev_dens > 1L && svg_dev_dens %in% grDevices::dev.list()) grDevices::dev.off(svg_dev_dens)
        })

        comm_dens <- pandora_commit_atomic_svg(p_dens_paths, convert_png = TRUE)
        response_data$density <- if (!is.null(comm_dens$final_svg)) optimizeSVGFile(comm_dens$final_svg) else FALSE
        response_data$density_png <- comm_dens$png_b64

        ## 1.3 Boxplot
        p_box_paths <- pandora_alloc_atomic_svg(tmp_dir, plot_unique_hash[["boxplot"]])
        on.exit(unlink(c(p_box_paths$tmp_svg, p_box_paths$tmp_png), force = TRUE), add = TRUE)
        pandora_open_svg(p_box_paths$tmp_svg, width = dist_w, height = dist_h, pointsize = 12, family = "Arial", bg = "white")
        svg_dev_box <- grDevices::dev.cur()
        tryCatch({
            p_box <- ggplot(data_plot, aes(x = .data[[outcome_col]], y = value, fill = .data[[outcome_col]])) +
                      geom_boxplot(na.rm = TRUE) +
                      facet_wrap(~variable, ncol = n_cols, scales = "free", labeller = dist_labeller) +
                      labs(fill = outcome_label) +
                      xlab(outcome_label) +
                      ylab("Value") +
                      dist_theme +
                      theme(axis.text.x = element_blank(),
                            axis.ticks.x = element_blank())
            suppressWarnings(print(p_box))
        }, finally = {
            if (svg_dev_box > 1L && svg_dev_box %in% grDevices::dev.list()) grDevices::dev.off(svg_dev_box)
        })

        comm_box <- pandora_commit_atomic_svg(p_box_paths, convert_png = TRUE)
        response_data$boxplot <- if (!is.null(comm_box$final_svg)) optimizeSVGFile(comm_box$final_svg) else FALSE
        response_data$boxplot_png <- comm_box$png_b64

        return (list(success = TRUE, message = response_data))
        }

        return(pandora_with_cache_lock(paste0("distribution:", req$uid, ":", plot_unique_hash$histogram), run_dist_cold()))
    }
)
