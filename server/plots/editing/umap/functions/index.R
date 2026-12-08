umap_build_palette <- function(n, palette_name = "RdPu") {
    n <- as.integer(n)
    if (is.na(n) || n <= 0L) {
        return(character(0))
    }
    valid_pals <- rownames(RColorBrewer::brewer.pal.info)
    if (is.null(palette_name) || length(palette_name) == 0L || !(palette_name %in% valid_pals)) {
        palette_name <- "Set1"
    }
    max_col <- as.integer(RColorBrewer::brewer.pal.info[palette_name, "maxcolors"])
    if (n <= max_col) {
        return(RColorBrewer::brewer.pal(max(3L, n), palette_name)[seq_len(n)])
    }
    base_colors <- RColorBrewer::brewer.pal(max(3L, max_col), palette_name)
    return(grDevices::colorRampPalette(base_colors)(n))
}

calculate_umap <- function(dataset, groupingVariable = NULL, settings, fileHeader){

    seed_val <- suppressWarnings(as.integer(settings$seed))
    if (length(seed_val) != 1L || is.na(seed_val)) seed_val <- 1337L
    set.seed(seed_val)

    # Detect CPU cores for parallel processing while respecting PANDORA_MAX_CORES cap
    detected_cores <- parallel::detectCores(logical = FALSE)
    if (is.na(detected_cores) || detected_cores < 1L) detected_cores <- 1L
    env_max_cores <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = "")))
    cpu_cores <- if (!is.na(env_max_cores) && env_max_cores >= 1L) min(detected_cores, env_max_cores) else detected_cores
    message(paste("==> Using CPU cores:", cpu_cores))

    names(dataset) <- plyr::mapvalues(names(dataset), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)

    if(!is.null(groupingVariable)){
        print(paste0("====> Removing grouping variable: ", groupingVariable))
        umap_data <- dataset %>% select(-any_of(groupingVariable))

        if(isFALSE(settings$includeOtherGroups)){
            print("====> Removing all other grouping variables")
            other_groups <- fileHeader %>% filter(remapped %in% settings$groupingVariables)
            other_groups <- other_groups$original

            umap_data <- umap_data %>% select(-any_of(other_groups))
        }
    }else{
        umap_data <- dataset
    }

    umap_data <- umap_data %>% select(where(is.numeric))

    # Drop zero-variance / all-NA numeric columns before PCA & UMAP
    if (ncol(umap_data) > 0L) {
        non_zv <- vapply(umap_data, function(col) {
            vx <- stats::var(col, na.rm = TRUE)
            is.finite(vx) && vx > 0
        }, logical(1))
        umap_data <- umap_data[, non_zv, drop = FALSE]
    }

    # Preserve exact input feature columns so test projection aligns identically
    feature_cols <- colnames(umap_data)

    # Dynamically adjust parameters based on the input data
    n_samples <- nrow(umap_data)
    n_features <- ncol(umap_data)
    if (n_samples < 3L || n_features < 2L) {
        stop(paste0("Insufficient data for UMAP: ", n_samples, " samples and ", n_features, " non-constant numeric features."))
    }

    # Cap PCA components strictly below min(n_samples, n_features) when reducing dimensionality,
    # and pass pca = NULL to uwot::umap() to eliminate double PCA!
    req_pca <- suppressWarnings(as.integer(settings$pca_clusters))
    if (is.na(req_pca) || req_pca < 2L) req_pca <- 25L
    max_rank <- max(2L, min(n_features, n_samples - 1L))
    pca_clusters <- min(req_pca, max_rank)
    pca_result <- NULL

    if (n_features > pca_clusters && n_samples > pca_clusters) {
        message("==> Reducing dimensions with PCA (", n_features, " -> ", pca_clusters, ")")
        pca_result <- stats::prcomp(umap_data, center = TRUE, scale. = TRUE, rank. = pca_clusters)
        umap_data <- as.data.frame(pca_result$x)
    }

    # Set UMAP parameters dynamically and clamp n_neighbors strictly below n_samples
    n_neighbors_base <- if (n_samples < 1000L) 30L else if (n_samples < 10000L) 40L else min(50L, as.integer(round(sqrt(n_samples) / 2)))
    n_neighbors <- max(2L, min(n_neighbors_base, n_samples - 1L))
    min_dist <- if (n_samples < 1000L) 0.01 else if (n_samples < 10000L) 0.05 else 0.1
    spread <- if (n_samples < 10000L) 1.0 else 1.2
    init_method <- if (n_samples > 50L && ncol(umap_data) >= 2L) "pca" else "random"
    learning_rate <- if (n_samples < 5000L) 1.5 else if (n_samples < 50000L) 2.0 else 2.5
    nn_method <- if (n_samples > 10000L) "annoy" else "nndescent"
    n_epochs <- if (n_samples > 10000L) 200L else 750L
    n_trees <- max(10L, min(50L, as.integer(ceiling(n_samples * 0.001))))

    # Metric setting
    metric <- "cosine"

    message("==> Running UMAP with dynamically adjusted parameters (n=", n_samples, ", p=", ncol(umap_data), ", k=", n_neighbors, ")")
    reduced_umap <- uwot::umap(
        X = umap_data,
        y = if (!is.null(groupingVariable)) as.factor(dataset[[groupingVariable]]) else NULL,
        n_neighbors = n_neighbors,
        n_components = 2L,
        metric = metric,
        n_epochs = n_epochs,
        learning_rate = learning_rate,
        init = init_method,
        target_weight = 0.5,
        ret_model = TRUE,
        spread = spread,
        min_dist = min_dist,
        nn_method = nn_method,
        n_trees = n_trees,
        pca = NULL,
        batch = TRUE,
        n_threads = cpu_cores,
        n_sgd_threads = "auto",
        verbose = TRUE
    )

    message("==> UMAP completed successfully")

    return(list(
        umap_data = reduced_umap,
        umap_dataset = umap_data,
        dataset = dataset,
        pca_result = pca_result,
        feature_cols = feature_cols
    ))
}


transform_umap_test <- function(umap_data, pca_result = NULL, umap_dataset, groupingVariable = NULL, fileHeader, feature_cols = NULL) {
    ds <- umap_dataset
    names(ds) <- plyr::mapvalues(names(ds), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)

    if (!is.null(feature_cols) && length(feature_cols) > 0L) {
        missing_cols <- setdiff(feature_cols, names(ds))
        if (length(missing_cols) > 0L) {
            stop(paste0("Test dataset is missing required UMAP feature columns: ", paste(missing_cols, collapse = ", ")))
        }
        data_input_test <- ds[, feature_cols, drop = FALSE]
    } else {
        data_input_test <- ds %>% dplyr::select(where(is.numeric))
        if (!is.null(groupingVariable)) {
            data_input_test <- data_input_test %>% dplyr::select(-dplyr::any_of(groupingVariable))
        }
    }

    if (!is.null(pca_result)) {
        pca_test_result <- stats::predict(pca_result, newdata = data_input_test)
        emb <- as.data.frame(uwot::umap_transform(pca_test_result, umap_data))
    } else {
        reduced_umap <- uwot::umap_transform(data_input_test, umap_data)
        emb <- as.data.frame(reduced_umap)
    }
    colnames(emb)[1:2] <- c("V1", "V2")
    return(emb)
}


plot_umap <- function(umap_data, pca_result = NULL, umap_dataset, type = "train", groupingVariable = NULL, settings, fileHeader, tmp_hash, feature_cols = NULL, precomputed_embedding = NULL){
    theme_set(safe_ggplot_theme(settings$theme))

    if(type == "train"){
        inputData <- if (!is.null(precomputed_embedding)) as.data.frame(precomputed_embedding) else as.data.frame(umap_data$embedding)
    }else if(type == "test"){
        if (!is.null(precomputed_embedding)) {
            inputData <- as.data.frame(precomputed_embedding)
        } else {
            inputData <- transform_umap_test(
                umap_data = umap_data,
                pca_result = pca_result,
                umap_dataset = umap_dataset,
                groupingVariable = groupingVariable,
                fileHeader = fileHeader,
                feature_cols = feature_cols
            )
        }
        names(umap_dataset) <- plyr::mapvalues(names(umap_dataset), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)
    }

    colnames(inputData)[1:2] <- c("V1", "V2")

    raw_pt <- suppressWarnings(as.numeric(settings$pointSize))
    pt_size <- if (length(raw_pt) == 1L && !is.na(raw_pt) && is.finite(raw_pt)) min(10, max(0.5, raw_pt)) else 2.5

    # Resolve human-readable legend label for groupingVariable if remapped code was supplied
    group_label <- groupingVariable
    if (!is.null(groupingVariable) && !is.null(fileHeader) && "remapped" %in% names(fileHeader) && "original" %in% names(fileHeader)) {
        match_idx <- match(as.character(groupingVariable)[1], as.character(fileHeader$remapped))
        if (!is.na(match_idx) && nzchar(as.character(fileHeader$original[match_idx]))) {
            group_label <- as.character(fileHeader$original[match_idx])
        }
    }

    # If a grouping variable is provided, use it for coloring
    if(!is.null(groupingVariable)){
        inputData$Categories <- as.factor(umap_dataset[[groupingVariable]])

        num_categories <- max(1L, nlevels(inputData$Categories))
        palette <- umap_build_palette(num_categories, settings$colorPalette)
        plot_title <- if (identical(type, "test")) {
            paste0("UMAP Projection (Testing) \u2014 ", group_label)
        } else {
            paste0("UMAP Embedding \u2014 ", group_label)
        }

        plotData <- ggplot(inputData, aes(x = V1, y = V2, color = Categories)) +
                    geom_point(alpha = 0.78, size = pt_size) +
                    scale_color_manual(values = palette) +
                    safe_ggplot_theme(settings$theme) +
                    labs(title = plot_title, x = "UMAP 1", y = "UMAP 2", color = group_label) +
                    theme(
                        text = element_text(size = settings$fontSize),
                        legend.position = "right",
                        legend.title = element_text(face = "bold"),
                        plot.margin = margin(12, 18, 12, 12, "pt")
                    ) +
                    guides(color = guide_legend(override.aes = list(size = max(3.5, min(6, pt_size + 1.5)), alpha = 1)))
    }else{
        plotData <- ggplot(inputData, aes(x = V1, y = V2)) +
                    geom_point(color = "#2563eb", alpha = 0.78, size = pt_size) +
                    safe_ggplot_theme(settings$theme) +
                    labs(title = "UMAP Embedding", x = "UMAP 1", y = "UMAP 2") +
                    theme(
                        text = element_text(size = settings$fontSize),
                        plot.margin = margin(12, 18, 12, 12, "pt")
                    )
    }

    # Save plot to SVG
    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}
