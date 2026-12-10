sort_hclust <- function(...) as.hclust(dendsort::dendsort(as.dendrogram(...), isReverse = FALSE))

calcClustering = function(mat, distance = "correlation", linkage = "complete"){
  #calculate distances between rows of mat and clustering
  if (is.null(distance) || is.na(distance) || nrow(mat) < 2L) {
    return(NA)
  } else if (distance == "correlation") {
    sds <- apply(mat, 1, sd, na.rm = TRUE)
    if (any(is.na(sds) | (sds == 0))) {
      print("some objects have zero standard deviation, please choose a distance other than correlation!")
      return(NA)
    }
    cor_mat <- suppressWarnings(stats::cor(t(mat), use = "pairwise.complete.obs"))
    cor_mat[!is.finite(cor_mat)] <- 0
    diag(cor_mat) <- 1
    d <- stats::as.dist(1 - cor_mat)
  } else {
    d <- stats::dist(mat, method = distance)
    if (any(!is.finite(d))) {
      fill_val <- if (any(is.finite(d))) max(d[is.finite(d)]) else 1
      d[!is.finite(d)] <- fill_val
    }
  }
  stats::hclust(d, method = linkage)
}

#' @param linkage One from \code{"single"}, \code{"complete"}, \code{"average"}  (default), \code{"mcquitty"}, \code{"median"}, \code{"centroid"}, \code{"ward.D2"} or \code{"ward.D"}.
#' @param distance One from \code{"correlation"} (default), \code{"euclidean"}, \code{"maximum"}, \code{"manhattan"}, \code{"canberra"}, \code{"binary"}, \code{"minkowski"} or \code{NA} for no clustering.
#' @param ordering
## { id: 1, value: "tightest cluster first" },
## { id: 2, value: "higher median value first" },
## { id: 3, value: "higher mean value first" },
## { id: 4, value: "lower median value first" },
## { id: 5, value: "original" },
## { id: 6, value: "reverse original" },
## { id: 7, value: "lower mean value first" } (optional)

calcOrdering = function(mat, distance, linkage, ordering){
    hc <- calcClustering(mat, distance, linkage)

    if (!inherits(hc, "hclust")) {
        return(hc)
    }
    if ((length(unique(hc$height)) < length(hc$height)) && !is.na(ordering)) {
        print("====> multiple objects have same distance, only tree ordering 'tightest cluster first' is supported!")
        return(hc)
    }
    if (!(all(hc$height == sort(hc$height)))) {
        print("====> some clusters have distance lower than its subclusters, please choose a method other than median or centroid!")
        return(hc)
    }
    ordering <- suppressWarnings(as.integer(ordering))
    if (length(ordering) != 1L || is.na(ordering) || ordering == 1L) {
        return(hc) # default hclust() output: tightest cluster first
    } else if (ordering == 2L) {
        wts <- rank(-apply(mat, 1, median, na.rm = TRUE))
    } else if (ordering == 3L) {
        wts <- rank(-base::rowMeans(base::as.matrix(mat), na.rm = TRUE)) # faster than apply
    } else if (ordering == 4L) {
        wts <- rank(apply(mat, 1, median, na.rm = TRUE))
    } else if (ordering == 5L) {
        wts <- seq_len(nrow(mat)) # original
    } else if (ordering == 6L) {
        wts <- rev(seq_len(nrow(mat))) # reverse original
    } else if (ordering == 7L) {
        wts <- rank(base::rowMeans(base::as.matrix(mat), na.rm = TRUE)) # lower mean value first
    } else {
        return(NA)
    }
    hc2 <- as.hclust(reorder(as.dendrogram(hc), wts, agglo.FUN = mean))
    return(hc2)
}

plot.heatmap <- function(data,
                         fileHeader = NULL,
                         selectedColumns,
                         selectedRows,
                         removeNA,
                         scale,
                         displayNumbers,
                         displayLegend,
                         displayColnames,
                         displayRownames,
                         plotWidth,
                         plotRatio,
                         clustDistance,
                         clustLinkage,
                         clustOrdering,
                         fontSizeGeneral,
                         fontSizeRow,
                         fontSizeCol,
                         fontSizeNumbers,
                         settings = NULL,
                         pallets = c("Blues", "Greens", "Greys", "Oranges", "Purples", "Reds"),
                         plotClustered = TRUE,
                         orederingColumn = "") {
    data <- as.data.frame(data, stringsAsFactors = FALSE)
    if (!is.null(removeNA) && isTRUE(removeNA)) {
        data <- data[stats::complete.cases(data), , drop = FALSE]
    }
    if (nrow(data) == 0L || ncol(data) == 0L) {
        stop("No complete rows left for heatmap rendering.")
    }

    if (isFALSE(plotClustered) && !is.null(orederingColumn) && nzchar(orederingColumn) && orederingColumn %in% names(data)) {
        data <- data[order(data[[orederingColumn]]), , drop = FALSE]
    }

    # Ensure explicit character rownames so t_data colnames and annotation_col rownames always align (even for tibble inputs)
    rownames(data) <- paste0("s_", seq_len(nrow(data)))

    present_ann_cols <- intersect(as.character(selectedColumns), names(data))
    annotationColumn <- NA
    legendColors <- NA

    if (length(present_ann_cols) > 0L) {
        annotationColumn <- NULL
        legendColors <- list()
        valid_pals <- rownames(RColorBrewer::brewer.pal.info)
        counter <- 0L

        for (column in present_ann_cols) {
            counter <- counter + 1L

            unique_levels <- unique(as.character(data[[column]]))
            data[[column]] <- factor(as.character(data[[column]]), levels = unique_levels)

            if (is.null(annotationColumn)) {
                annotationColumn <- data.frame(col_tmp = data[[column]], stringsAsFactors = FALSE)
                colnames(annotationColumn) <- column
            } else {
                annotationColumn[[column]] <- data[[column]]
            }

            nb.cols <- length(unique_levels)
            if (nb.cols > 8L) {
                pal_choice <- if (!is.null(settings) && !is.null(settings$colorPalette) && settings$colorPalette %in% valid_pals) {
                    settings$colorPalette
                } else {
                    "Set2"
                }
                max_c <- min(8L, as.integer(RColorBrewer::brewer.pal.info[pal_choice, "maxcolors"]))
                colorsTemp <- grDevices::colorRampPalette(RColorBrewer::brewer.pal(max(3L, max_c), pal_choice))(nb.cols)
            } else {
                colors.cutoff <- max(nb.cols, 3L)
                pal_name <- pallets[min(counter, length(pallets))]
                # Slice strictly to seq_len(nb.cols) when nb.cols < 3 so setNames() lengths always match
                colorsTemp <- RColorBrewer::brewer.pal(colors.cutoff, pal_name)[seq_len(nb.cols)]
            }
            legendColors[[column]] <- setNames(colorsTemp, unique_levels)
        }

        rownames(annotationColumn) <- rownames(data)

        if (!is.null(fileHeader)) {
            names(annotationColumn) <- plyr::mapvalues(
                names(annotationColumn),
                from = fileHeader$remapped,
                to = fileHeader$original,
                warn_missing = FALSE
            )
            names(legendColors) <- plyr::mapvalues(
                names(legendColors),
                from = fileHeader$remapped,
                to = fileHeader$original,
                warn_missing = FALSE
            )
        }
    }

    data <- data[, !(names(data) %in% present_ann_cols), drop = FALSE]
    if (!is.null(fileHeader)) {
        names(data) <- plyr::mapvalues(
            names(data),
            from = fileHeader$remapped,
            to = fileHeader$original,
            warn_missing = FALSE
        )
    }

    num_mask <- vapply(data, is.numeric, logical(1))
    data <- data[, num_mask, drop = FALSE]
    if (ncol(data) == 0L || nrow(data) == 0L) {
        stop("No numeric columns available for heatmap rendering.")
    }

    ## Transform data for pheatmap (features as rows, samples as columns)
    t_data <- t(as.matrix(data))
    colnames(t_data) <- rownames(data)
    if (isTRUE(plotClustered)) {
        hClustRows <- calcOrdering(t_data, clustDistance, clustLinkage, clustOrdering)
        if (!inherits(hClustRows, "hclust")) hClustRows <- FALSE
        hClustCols <- calcOrdering(t(t_data), clustDistance, clustLinkage, clustOrdering)
        if (!inherits(hClustCols, "hclust")) hClustCols <- FALSE
    } else {
        hClustRows <- FALSE
        hClustCols <- FALSE
    }

    # Clamp image dimensions in inches (8-16 in width, 6-16 in height) to prevent giant bitmaps
    safe_w_cm <- suppressWarnings(as.numeric(plotWidth))
    if (length(safe_w_cm) != 1L || is.na(safe_w_cm) || !is.finite(safe_w_cm) || safe_w_cm <= 0) safe_w_cm <- 25
    safe_ratio <- suppressWarnings(as.numeric(plotRatio))
    if (length(safe_ratio) != 1L || is.na(safe_ratio) || !is.finite(safe_ratio) || safe_ratio <= 0) safe_ratio <- 0.8
    safe_ratio <- min(2.0, max(0.4, safe_ratio))
    picwIn <- min(16, max(8, safe_w_cm / 2.54))
    pichIn <- min(16, max(6, picwIn * safe_ratio))
    cell_border <- if (ncol(t_data) > 40L || nrow(t_data) > 40L) NA else "grey85"
    effective_show_colnames <- isTRUE(displayColnames) && ncol(t_data) <= 60L
    effective_show_rownames <- isTRUE(displayRownames) && nrow(t_data) <= 80L

    # Start with the base list of input arguments for pheatmap
    input_args <- list(
        t_data,
        cluster_rows = hClustRows,
        cluster_cols = hClustCols,

        scale = scale,
        annotation_col = annotationColumn,
        annotation_colors = legendColors,

        annotation_legend = displayLegend,
        legend = displayLegend,

        show_colnames = effective_show_colnames,
        show_rownames = effective_show_rownames,
        angle_col = "45",
        border_color = cell_border,

        fontsize = fontSizeGeneral,
        fontsize_row = fontSizeRow,
        fontsize_col = fontSizeCol,

        display_numbers = displayNumbers,
        number_format = "%.2f",
        fontsize_number = fontSizeNumbers,
        width = picwIn,
        height = pichIn,
        silent = TRUE
    )

    out <- do.call(pheatmap::pheatmap, input_args)

    return(out)
}
