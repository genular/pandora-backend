##  Extract the results for variables
plots_fviz_var <- function(analysis_results, settings){
    res <- NULL

    if(settings$analysis_method == "PCA"){
        res <- factoextra::get_pca_var(analysis_results)
    }else if(settings$analysis_method == "MCA"){
        res <- factoextra::get_mca_var(analysis_results)
    }

    return(res)
}
##  Extract the results for individuals
plots_fviz_ind <- function(analysis_results, settings){
    res <- NULL

    if(settings$analysis_method == "PCA"){
        res <- factoextra::get_pca_ind(analysis_results)
    }else if(settings$analysis_method == "MCA"){
        res <- factoextra::get_mca_ind(analysis_results)
    }

    return(res)
}

## Expand ColorBrewer / named palettes safely to arbitrary group counts (> 8 groups) without dropping observations
pca_build_palette <- function(n_cols, pal_name = "Set2") {
    n_cols <- max(1L, as.integer(n_cols))
    valid_pals <- rownames(RColorBrewer::brewer.pal.info)
    pal_use <- if (!is.null(pal_name) && length(pal_name) == 1L && pal_name %in% valid_pals) pal_name else "Set2"
    max_c <- as.integer(RColorBrewer::brewer.pal.info[pal_use, "maxcolors"])
    base_cols <- RColorBrewer::brewer.pal(max(3L, min(n_cols, max_c)), pal_use)
    if (n_cols <= length(base_cols)) {
        return(base_cols[seq_len(n_cols)])
    }
    grDevices::colorRampPalette(base_cols)(n_cols)
}

plots_fviz_eig <- function(inputData, settings, tmp_hash){

    theme_set(safe_ggplot_theme(settings$theme))
    bar_col <- pca_build_palette(3L, settings$colorPalette)[1]

    eig_tbl <- tryCatch(factoextra::get_eigenvalue(inputData), error = function(e) NULL)
    max_eig_pct <- if (!is.null(eig_tbl) && nrow(eig_tbl) > 0L && ncol(eig_tbl) >= 2L) {
        suppressWarnings(max(eig_tbl[, 2], na.rm = TRUE))
    } else {
        50
    }
    if (!is.finite(max_eig_pct) || max_eig_pct <= 0) max_eig_pct <- 50
    y_upper <- min(100, max(10, ceiling(max_eig_pct * 1.15)))

    plotData <- factoextra::fviz_eig(inputData, addlabels = TRUE, ylim = c(0, y_upper), barfill = bar_col, barcolor = bar_col) +
        theme(text = element_text(size = settings$fontSize))

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    print(plotData)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg)
}

 
resolve_pca_axes <- function(inputData, settings, axes = NULL) {
    n_dims <- tryCatch(ncol(inputData$ind$coord), error = function(e) 2L)
    if (length(n_dims) != 1L || is.na(n_dims) || n_dims < 1L) n_dims <- 2L
    raw_axes <- if (!is.null(axes) && length(axes) >= 2L) axes else if (!is.null(settings$axes) && length(settings$axes) >= 2L) settings$axes else c(1L, min(2L, n_dims))
    ax <- suppressWarnings(as.integer(raw_axes[1:2]))
    if (is.na(ax[1])) ax[1] <- 1L
    if (is.na(ax[2])) ax[2] <- min(2L, n_dims)
    ax <- pmax(1L, pmin(n_dims, ax))
    if (ax[1] == ax[2] && n_dims >= 2L) {
        ax[2] <- if (ax[1] == 1L) 2L else 1L
    }
    return(ax)
}

plots_fviz_ind_grouped <- function(inputData, dataset, settings, groupingVariable, fileHeader, tmp_hash){
    theme_set(safe_ggplot_theme(settings$theme))
    grp_vec <- as.factor(dataset[[groupingVariable]])
    pal_vec <- pca_build_palette(nlevels(grp_vec), settings$colorPalette)
    pca_axes <- resolve_pca_axes(inputData, settings)
    use_repel <- requireNamespace("ggrepel", quietly = TRUE)

    if(settings$analysis_method == "PCA"){
        plotData <- factoextra::fviz_pca_ind(inputData,
                                    axes = pca_axes,
                                    geom.ind = "point", # show points only (not "text")
                                    col.ind = grp_vec, # color by groups
                                    palette = pal_vec,
                                    addEllipses = settings$addEllipses,
                                    ellipse.alpha = settings$ellipseAlpha,
                                    label = "var",
                                    pointsize = settings$pointSize,
                                    labelsize = settings$labelSize,
                                    col.var = "black",
                                    repel = use_repel, 
                                    legend.title = groupingVariable) + 
                                    theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt"))
    }else if(settings$analysis_method == "MCA"){
        plotData <- factoextra::fviz_mca_ind(inputData,
                                    axes = pca_axes,
                                    geom.ind = "point", # show points only (not "text")
                                    col.ind = grp_vec, # color by groups
                                    palette = pal_vec,
                                    addEllipses = settings$addEllipses,
                                    ellipse.alpha = settings$ellipseAlpha,
                                    label = "var",
                                    pointsize = settings$pointSize,
                                    labelsize = settings$labelSize,
                                    col.var = "black",
                                    repel = use_repel, 
                                    legend.title = groupingVariable) + 
                                    theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt"))
    }


    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(plotData))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg) 
}


plots_fviz_biplot_grouped <- function(inputData, dataset, settings, groupingVariable, fileHeader, tmp_hash){

    theme_set(safe_ggplot_theme(settings$theme))
    grp_vec <- as.factor(dataset[[groupingVariable]])
    pal_vec <- pca_build_palette(nlevels(grp_vec), settings$colorPalette)
    grad_cols <- pca_build_palette(3L, settings$colorPalette)
    show_loadings <- is.null(settings$displayLoadings) || isTRUE(settings$displayLoadings)
    invis_arg <- if (show_loadings) "none" else "var"
    pca_axes <- resolve_pca_axes(inputData, settings)
    use_repel <- requireNamespace("ggrepel", quietly = TRUE)

    if(settings$analysis_method == "PCA"){
        n_pca_vars <- tryCatch(nrow(inputData$var$coord), error = function(e) 0L)
        sel_var_arg <- if (is.numeric(n_pca_vars) && length(n_pca_vars) == 1L && !is.na(n_pca_vars) && n_pca_vars > 150L) list(contrib = 50) else NULL
        plotData <- factoextra::fviz_pca_biplot(inputData,
                                    axes = pca_axes,
                                    invisible = invis_arg,
                                    select.var = sel_var_arg,
                                    # Individuals
                                    geom.ind = "point",
                                    fill.ind = grp_vec,
                                    col.ind = "black",
                                    pointshape = 21, 
                                    pointsize = settings$pointSize,
                                    labelsize = settings$labelSize,

                                    palette = pal_vec,
                                    addEllipses = settings$addEllipses,
                                    ellipse.alpha = settings$ellipseAlpha,

                                    # Variables
                                    alpha.var = "contrib",
                                    col.var = "contrib",
                                    gradient.cols = grad_cols,
                                    repel = use_repel,
                                    
                                    legend.title = list(
                                        fill = groupingVariable,
                                        color = "Contrib",
                                        alpha = "Contrib")
                                    ) + 
                                    theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt"))
    }else if(settings$analysis_method == "MCA"){
        plotData <- factoextra::fviz_mca_biplot(inputData,
                                    axes = pca_axes,
                                    invisible = invis_arg,
                                    # Individuals
                                    geom.ind = "point",
                                    fill.ind = grp_vec,
                                    col.ind = "black",
                                    pointshape = 21, 
                                    pointsize = settings$pointSize,
                                    labelsize = settings$labelSize,

                                    palette = pal_vec,
                                    addEllipses = settings$addEllipses,
                                    ellipse.alpha = settings$ellipseAlpha,

                                    # Variables
                                    alpha.var = "contrib",
                                    col.var = "contrib",
                                    gradient.cols = grad_cols,
                                    repel = use_repel,
                                    
                                    legend.title = list(
                                        fill = groupingVariable,
                                        color = "Contrib",
                                        alpha = "Contrib")
                                    ) + 
                                    theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt"))
    }

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(plotData))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg) 
}



plots_fviz_ind_vars <- function(inputData, choice = "cos2", type = "var", settings, tmp_hash, dataset, fileHeader, cluster = FALSE){
    theme_set(safe_ggplot_theme(settings$theme))
    pca_axes <- resolve_pca_axes(inputData, settings)
    use_repel <- requireNamespace("ggrepel", quietly = TRUE)

    if(type == "var"){
        n_pca_vars <- tryCatch(nrow(inputData$var$coord), error = function(e) 0L)
        sel_var_arg <- if (is.numeric(n_pca_vars) && length(n_pca_vars) == 1L && !is.na(n_pca_vars) && n_pca_vars > 150L) list(contrib = 50) else NULL
        if(cluster == TRUE){
            # Color variables by groups (expand palette safely if > 8 clusters)
            n_var_clusters <- length(unique(choice[!is.na(choice)]))
            var_pal_vec <- pca_build_palette(max(1L, n_var_clusters), settings$colorPalette)
            if(settings$analysis_method == "PCA"){
                plotData <- factoextra::fviz_pca_var(inputData,
                                axes = pca_axes,
                                col.var = choice, 
                                palette = var_pal_vec,
                                select.var = sel_var_arg,
                                labelsize = settings$labelSize,
                                repel = use_repel,
                                legend.title = "Cluster")
            }else if(settings$analysis_method == "MCA"){
                plotData <- factoextra::fviz_mca_var(inputData,
                                axes = pca_axes,
                                col.var = choice, 
                                palette = var_pal_vec,
                                labelsize = settings$labelSize,
                                repel = use_repel,
                                legend.title = "Cluster")
            }

        }else{
            if(settings$analysis_method == "PCA"){
                plotData <- factoextra::fviz_pca_var(inputData,
                                axes = pca_axes,
                                col.var = choice,
                                select.var = sel_var_arg,
                                labelsize = settings$labelSize,
                                gradient.cols = c("#00AFBB", "#E7B800", "#FC4E07"), 
                                repel = use_repel)
            }else if(settings$analysis_method == "MCA"){
                plotData <- factoextra::fviz_mca_var(inputData,
                                axes = pca_axes,
                                col.var = choice,
                                labelsize = settings$labelSize,
                                gradient.cols = c("#00AFBB", "#E7B800", "#FC4E07"), 
                                repel = use_repel)
            }
        }
    }else{
        n_ind <- tryCatch(nrow(inputData$ind$coord), error = function(e) 0L)
        geom_ind_mode <- if (is.numeric(n_ind) && length(n_ind) == 1L && !is.na(n_ind) && n_ind > 35L) "point" else c("point", "text")
        if(settings$analysis_method == "PCA"){
            plotData <- factoextra::fviz_pca_ind(inputData,
                            axes = pca_axes,
                            geom.ind = geom_ind_mode,
                            col.ind = choice,
                            pointsize = settings$pointSize,
                            labelsize = settings$labelSize,
                            gradient.cols = c("#00AFBB", "#E7B800", "#FC4E07"), 
                            repel = if (identical(geom_ind_mode, "point")) FALSE else use_repel)
        }else if(settings$analysis_method == "MCA"){
            plotData <- factoextra::fviz_mca_ind(inputData,
                            axes = pca_axes,
                            geom.ind = geom_ind_mode,
                            col.ind = choice,
                            pointsize = settings$pointSize,
                            labelsize = settings$labelSize,
                            gradient.cols = c("#00AFBB", "#E7B800", "#FC4E07"), 
                            repel = if (identical(geom_ind_mode, "point")) FALSE else use_repel)
        }
    }

    plotData <- plotData +
        theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt"))

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(plotData))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg)
}

## Plot correlation matrix (with optional top-row cap to avoid hair-thin unreadable strips)
plots_corrplot <- function(inputData, settings, tmp_hash, max_rows = NULL){

    mat <- as.matrix(inputData)
    title_txt <- ""
    if (!is.null(max_rows) && is.numeric(max_rows) && nrow(mat) > as.integer(max_rows)) {
        cap_n <- as.integer(max_rows)
        score_cols <- seq_len(min(2L, ncol(mat)))
        row_scores <- rowSums(mat[, score_cols, drop = FALSE], na.rm = TRUE)
        top_idx <- order(row_scores, decreasing = TRUE)[seq_len(cap_n)]
        title_txt <- paste0("Top ", cap_n, " of ", nrow(mat))
        mat <- mat[top_idx, , drop = FALSE]
    }

    colors_num <- ifelse(ncol(mat) > nrow(mat), ncol(mat), nrow(mat))
    colors_num <- max(3L, as.integer(as.numeric(colors_num) * 5))
    max_lbl <- max(c(1L, nchar(rownames(mat))), na.rm = TRUE)
    tl_cex <- min(1.0, max(0.38, min(18 / max(nrow(mat), 14), 18 / max(max_lbl, 14))))

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    corrplot::corrplot(mat, 
            is.corr = FALSE,
            title = title_txt,
            tl.col = "black",
            tl.cex = tl_cex,
            cl.cex = max(0.55, tl_cex),
            tl.srt = 45,
            mar = c(1, 1, if (nzchar(title_txt)) 2.5 else 1.5, 1),
            addgrid.col = "transparent",
            col = grDevices::colorRampPalette(rev(RColorBrewer::brewer.pal(11, "RdBu")))(colors_num)
        )
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg)
}

plots_fviz_cos2 <- function(inputData, choice = "var", settings, tmp_hash, axes = NULL, top = NULL){

    theme_set(safe_ggplot_theme(settings$theme))
    pca_axes <- resolve_pca_axes(inputData, settings, axes = axes)

    n_items <- tryCatch(
        if (identical(choice, "ind")) nrow(inputData$ind$coord) else nrow(inputData$var$coord),
        error = function(e) 0L
    )
    cap_top <- if (!is.null(top) && is.numeric(top) && is.finite(top)) {
        if (is.numeric(n_items) && length(n_items) == 1L && !is.na(n_items) && n_items > as.integer(top)) as.integer(top) else Inf
    } else if (is.numeric(n_items) && length(n_items) == 1L && !is.na(n_items) && n_items > 30L) {
        30L
    } else {
        Inf
    }

    bar_col <- pca_build_palette(3L, settings$colorPalette)[1]
    plotData <- factoextra::fviz_cos2(inputData, choice = choice, axes = pca_axes, top = cap_top, fill = bar_col, color = bar_col) +
        theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt")) +
        coord_flip()

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    print(plotData)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg)
}

plots_fviz_contrib <- function(inputData, choice, axes, top, settings, tmp_hash){

    theme_set(safe_ggplot_theme(settings$theme))
    pca_axes <- resolve_pca_axes(inputData, settings, axes = axes)
    top_val <- suppressWarnings(as.integer(top))
    if (length(top_val) != 1L || is.na(top_val) || top_val < 1L) {
        top_val <- 10L
    }
    top_val <- min(30L, top_val)

    bar_col <- pca_build_palette(3L, settings$colorPalette)[1]
    plotData <- factoextra::fviz_contrib(inputData, choice = choice, axes = pca_axes, top = top_val, fill = bar_col, color = bar_col) +
        theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 18, 12, 12, "pt")) +
        coord_flip()

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    print(plotData)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    return(committed$final_svg)
}
