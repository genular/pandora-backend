#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @post /plots/variableImportance/renderPlot
pandora$handle$plots$variableImportance$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())
        results <- list(status = TRUE, data = NULL, image = NULL, image_png = NULL)
        plotUniqueHash <- ""

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
            plotUniqueHash <- paste0(plotUniqueHash, resampleID)
        }
        variables <- NULL
        if("variables" %in% names(args)){
            variables <- jsonlite::fromJSON(args$variables)
            plotUniqueHash <- paste0(plotUniqueHash, args$variables)
        }
        modelsID <- NULL
        if("modelsID" %in% names(args)){
            modelsID <- jsonlite::fromJSON(args$modelsID)
            plotUniqueHash <- paste0(plotUniqueHash, args$modelsID)
        }
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(status = FALSE, image = NULL, image_png = NULL, message = "Forbidden"))
        }
        if (!is.null(modelsID) && length(unlist(modelsID)) > 0L) {
            if (!pandora_assert_owns_models(req, res, modelsID)) {
                return(list(status = FALSE, image = NULL, image_png = NULL, message = "Forbidden"))
            }
        }

        selectedOutcomeOptionsIDs <- NULL
        if("selectedOutcomeOptionsIDs" %in% names(args)){
            selectedOutcomeOptionsIDs <- jsonlite::fromJSON(args$selectedOutcomeOptionsIDs)
            plotUniqueHash <- paste0(plotUniqueHash, args$selectedOutcomeOptionsIDs)
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
            plotUniqueHash <- paste0(plotUniqueHash, args$settings)
        }

        if(length(settings$dotsize) == 0) {
            settings$dotsize <- 0.50
        }
        if(length(settings$theme) == 0) {
            settings$theme <- "theme_gray"
        }
        if(length(settings$colorPalette) == 0) {
            settings$colorPalette <- "Set1"
        }
        if(length(settings$fontSize) == 0) {
            settings$fontSize <- 12
        }
        if(length(settings$aspect_ratio) == 0) {
            settings$aspect_ratio <- 1
        }

        plotUniqueHash <-  digest::digest(paste0(plotUniqueHash, "_vi_v2"), algo="md5", serialize=F)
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

        run_vi_cold <- function() {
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
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }
        resamplePath <- downloadDataset(resampleDetails[[1]]$remotePathMain)
        if (isFALSE(resamplePath) || is.na(resamplePath)) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }
        data <- loadDataFromFileSystem(resamplePath)
        outcome_col <- as.character(resampleDetails[[1]]$outcome$remapped[1])

        ## Remove all other than necessary columns (keep data.frame with drop = FALSE)
        keep_cols <- intersect(c(as.character(variables), outcome_col), names(data))
        if (!(outcome_col %in% keep_cols) || length(setdiff(keep_cols, outcome_col)) == 0L) {
            return(list(status = FALSE, image = NULL, image_png = NULL))
        }
        data <- data[, keep_cols, drop = FALSE]

        ## Map remapped outcome labels to class_original and safely apply selectedOutcomeOptionsIDs filter
        outcome_maps <- tryCatch(db.apps.getDatasetResamplesMappings(resampleID), error = function(e) NULL)
        if (!is.null(outcome_maps) && is.data.frame(outcome_maps) && nrow(outcome_maps) > 0L) {
            outcome_maps <- outcome_maps[as.character(outcome_maps$class_column) == outcome_col, , drop = FALSE]
        }

        if (!is.null(selectedOutcomeOptionsIDs) && length(selectedOutcomeOptionsIDs) > 0L &&
            !is.null(outcome_maps) && is.data.frame(outcome_maps) && nrow(outcome_maps) > 0L) {
            sel_ids <- suppressWarnings(as.integer(unlist(selectedOutcomeOptionsIDs)))
            sel_ids <- sel_ids[!is.na(sel_ids)]
            if (length(sel_ids) > 0L && !(0L %in% sel_ids)) {
                matched_maps <- outcome_maps[suppressWarnings(as.integer(outcome_maps$id)) %in% sel_ids, , drop = FALSE]
                if (nrow(matched_maps) > 0L) {
                    allowed_vals <- unique(c(as.character(matched_maps$class_remapped), as.character(matched_maps$class_original)))
                    filtered <- data[as.character(data[[outcome_col]]) %in% allowed_vals, , drop = FALSE]
                    if (nrow(filtered) > 0L) {
                        data <- filtered
                    }
                }
            }
        }

        raw_outcome <- as.character(data[[outcome_col]])
        if (!is.null(outcome_maps) && is.data.frame(outcome_maps) && nrow(outcome_maps) > 0L) {
            if ("class_possition" %in% names(outcome_maps)) {
                outcome_maps <- outcome_maps[order(suppressWarnings(as.integer(outcome_maps$class_possition))), , drop = FALSE]
            }
            m_idx <- match(raw_outcome, as.character(outcome_maps$class_remapped))
            mapped_outcome <- as.character(outcome_maps$class_original[m_idx])
            use_mapped <- !is.na(mapped_outcome) & nzchar(mapped_outcome)
            raw_outcome[use_mapped] <- mapped_outcome[use_mapped]
            ordered_levels <- unique(c(
                intersect(as.character(outcome_maps$class_original), raw_outcome),
                unique(raw_outcome)
            ))
            data[[outcome_col]] <- factor(raw_outcome, levels = ordered_levels)
        } else {
            data[[outcome_col]] <- as.factor(raw_outcome)
        }

        data <- reshape2::melt(data, id = c(outcome_col))
        data$value <- suppressWarnings(as.numeric(data$value))

        # Safe color palette supporting > maxcolors outcome levels
        n_groups <- max(1L, nlevels(data[[outcome_col]]))
        valid_pals <- rownames(RColorBrewer::brewer.pal.info)
        pal_name <- if (!is.null(settings$colorPalette) && settings$colorPalette %in% valid_pals) settings$colorPalette else "Set1"
        max_col <- as.integer(RColorBrewer::brewer.pal.info[pal_name, "maxcolors"])
        fill_colors <- if (n_groups <= max_col) {
            RColorBrewer::brewer.pal(max(3L, n_groups), pal_name)[seq_len(n_groups)]
        } else {
            grDevices::colorRampPalette(RColorBrewer::brewer.pal(max_col, pal_name))(n_groups)
        }

        feat_df <- resampleDetails[[1]]$features

        # Dynamic canvas sizing scaled to facet count for crisp legibility
        n_facets <- max(1L, length(unique(data$variable)))
        n_cols <- if (n_facets <= 1L) 1L else if (n_facets <= 4L) 2L else if (n_facets <= 9L) 3L else if (n_facets <= 16L) 4L else 5L
        n_rows <- ceiling(n_facets / n_cols)
        aspect_ratio <- suppressWarnings(as.numeric(settings$aspect_ratio))
        if (length(aspect_ratio) != 1L || is.na(aspect_ratio) || !is.finite(aspect_ratio) || aspect_ratio <= 0) {
            aspect_ratio <- 1
        }
        aspect_ratio <- min(2.5, max(0.5, aspect_ratio))
        svg_width <- min(16, max(7, n_cols * 3.2 * aspect_ratio))
        svg_height <- min(18, max(5.2, n_rows * 3.0 + 1.5))

        base_font <- suppressWarnings(as.numeric(settings$fontSize))
        if (length(base_font) != 1L || is.na(base_font) || !is.finite(base_font)) {
            base_font <- 12
        }
        eff_font <- min(28, max(10, round(base_font * (svg_width / 9.5)^0.3, 1)))

        p_svg <- pandora_alloc_atomic_svg(tmp_dir, plotUniqueHash)
        on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
        pandora_open_svg(p_svg$tmp_svg, height = svg_height, width = svg_width, pointsize = 12, family = "Arial", bg = "white")
        svg_dev <- grDevices::dev.cur()
        on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)

        theme_set(safe_ggplot_theme(settings$theme))

        suppressPackageStartupMessages(require("ggplot2", quietly = TRUE))
        results$data <- ggplot(data, aes(x = .data[[outcome_col]], fill = .data[[outcome_col]], y = value)) +
                        ## https://ggplot2.tidyverse.org/reference/geom_dotplot.html
                        geom_dotplot(binaxis = 'y', stackdir = 'center', stackratio = 1.5, dotsize = settings$dotsize, colour = NA, na.rm = TRUE) + 
                        stat_summary(geom = "crossbar", width = 0.65, fatten = 0, color = "black", na.rm = TRUE,
                                     fun.data = function(x) {
                                         m <- stats::median(x, na.rm = TRUE)
                                         return(c(y = m, ymin = m, ymax = m))
                                     }) +
                        facet_wrap(~variable, ncol = n_cols, scales = "free_y", labeller = labeller(variable = function(inputValue) {
                            idx <- match(as.character(inputValue), as.character(feat_df$remapped))
                            lbls <- as.character(feat_df$original[idx])
                            lbls[is.na(lbls)] <- as.character(inputValue[is.na(lbls)])
                            vapply(lbls, function(s) {
                                if (is.na(s) || !nzchar(s) || nchar(s) <= 22L) return(s)
                                spaced <- gsub("_", "_ ", s, fixed = TRUE)
                                gsub("_ ", "_", paste(strwrap(spaced, width = 22L), collapse = "\n"), fixed = TRUE)
                            }, character(1), USE.NAMES = FALSE)
                        })) +
                        scale_fill_manual(values = fill_colors) + 
                        theme(
                            text = element_text(size = eff_font),
                            strip.text = element_text(face = "bold", size = rel(0.9), lineheight = 0.96, margin = margin(3, 5, 3, 5, "pt")),
                            legend.position = "bottom",
                            legend.title = element_text(face = "bold"),
                            panel.spacing = unit(0.8, "lines"),
                            plot.margin = margin(12, 18, 12, 12, "pt"),
                            axis.title.x = element_blank(),
                            axis.text.x = element_blank(),
                            axis.ticks.x = element_blank()
                        ) + 
                        ylab("Value") + 
                        guides(fill = guide_legend(title = resampleDetails[[1]]$outcome$original, nrow = ceiling(n_groups / 5), byrow = TRUE))

        suppressWarnings(print(results$data))
        if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

        committed <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
        results$image <- committed$asset_ref
        results$image_png <- committed$asset_ref
        results$status <- !isFALSE(results$image)

        return(list(status = results$status, image = results$image, image_png = results$image_png))
        }

        return(pandora_with_cache_lock(paste0("varimp:", req$uid, ":", plotUniqueHash), run_vi_cold()))
    }
)
