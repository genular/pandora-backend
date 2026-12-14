## T-Distributed Stochastic Neighbor Embedding using a Barnes-Hut Implementation
## https://cran.r-project.org/web/packages/Rtsne/Rtsne.pdf
## The calculate_tsne function is designed to perform t-distributed Stochastic Neighbor Embedding (t-SNE) on a given dataset, 
## with careful handling of potential edge cases to ensure robustness across various use cases. 
## 
## Dimensionality Reduction: The primary purpose of the function is to reduce high-dimensional data into a 2-dimensional space 
## using t-SNE for visualization and analysis.
## Dynamic Parameter Adjustment: It dynamically adjusts t-SNE parameters based on the dataset's characteristics 
## to optimize performance and prevent errors.
## Data Validation: Implements several checks to ensure the input data is suitable for t-SNE, handling issues like 
## insufficient data, missing values, and non-numeric columns.

tsne_build_palette <- function(n, palette_name = "RdPu") {
    n <- as.integer(n)
    if (is.na(n) || n <= 0L) {
        return(character(0))
    }
    valid_pals <- rownames(RColorBrewer::brewer.pal.info)
    if (is.null(palette_name) || length(palette_name) == 0L || !(palette_name %in% valid_pals)) {
        palette_name <- "Set1"
    }
    max_col <- min(8L, as.integer(RColorBrewer::brewer.pal.info[palette_name, "maxcolors"]))
    if (n <= max_col) {
        return(RColorBrewer::brewer.pal(max(3L, n), palette_name)[seq_len(n)])
    }
    base_colors <- RColorBrewer::brewer.pal(max(3L, max_col), palette_name)
    return(grDevices::colorRampPalette(base_colors)(n))
}

compute_dbi_index <- function(coords, cluster_labels) {
    if (requireNamespace("clusterSim", quietly = TRUE)) {
        return(as.numeric(clusterSim::index.DB(coords, cluster_labels)$DB))
    }
    # Exact base-R Davies-Bouldin Index fallback when clusterSim is not installed
    X <- as.matrix(coords)
    storage.mode(X) <- "double"
    cl <- as.integer(as.factor(cluster_labels))
    valid <- stats::complete.cases(X) & !is.na(cl)
    X <- X[valid, , drop = FALSE]
    cl <- cl[valid]
    uniq_cl <- sort(unique(cl))
    k <- length(uniq_cl)
    if (k < 2L || nrow(X) < k) {
        return(NA_real_)
    }
    centroids <- matrix(NA_real_, nrow = k, ncol = ncol(X))
    scatters <- numeric(k)
    for (idx in seq_len(k)) {
        pts <- X[cl == uniq_cl[idx], , drop = FALSE]
        mu <- colMeans(pts)
        centroids[idx, ] <- mu
        diffs <- sweep(pts, 2L, mu, "-")
        scatters[idx] <- mean(sqrt(rowSums(diffs^2)))
    }
    max_ratios <- numeric(k)
    for (i in seq_len(k)) {
        ratios <- rep(-Inf, k)
        for (j in seq_len(k)) {
            if (i == j) next
            d_ij <- sqrt(sum((centroids[i, ] - centroids[j, ])^2))
            if (d_ij > 0) {
                ratios[j] <- (scatters[i] + scatters[j]) / d_ij
            } else if ((scatters[i] + scatters[j]) == 0) {
                ratios[j] <- 0
            } else {
                ratios[j] <- Inf
            }
        }
        max_ratios[i] <- max(ratios)
    }
    dbi <- mean(max_ratios)
    if (!is.finite(dbi)) return(NA_real_)
    return(as.numeric(dbi))
}

calculate_tsne <- function(dataset, settings, fileHeader, removeGroups = TRUE){
    seed_val <- if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337
    set.seed(seed_val)

    # Check if GPU is available and RAPIDS cuML is accessible (guard reticulate errors)
    gpu_available <- tryCatch(
        requireNamespace("reticulate", quietly = TRUE) &&
            isTRUE(reticulate::py_module_available("cuml")) &&
            isTRUE(reticulate::py_module_available("cupy")),
        error = function(e) FALSE
    )

    # Detect CPU cores for parallel processing while respecting PANDORA_MAX_CORES
    detected_cores <- parallel::detectCores(logical = FALSE)
    if (is.na(detected_cores) || detected_cores < 1L) detected_cores <- 1L
    env_max_cores <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = "")))
    cpu_cores <- if (!is.na(env_max_cores) && env_max_cores >= 1L) {
        min(detected_cores, env_max_cores)
    } else if (exists("pandora_max_psock_cores", mode = "function")) {
        min(detected_cores, pandora_max_psock_cores())
    } else {
        min(detected_cores, 4L)
    }
    message(paste("==> Using CPU cores:", cpu_cores))
    
    info.norm <- dataset
    # Remap column names in canonical fileHeader$position order
    info_cols <- names(info.norm)
    if (!is.null(fileHeader) && is.data.frame(fileHeader) &&
        all(c("remapped", "original") %in% names(fileHeader)) && nrow(fileHeader) > 0L) {
        fh <- fileHeader
        if ("position" %in% names(fh)) {
            pos_key <- suppressWarnings(as.numeric(fh$position))
            pos_key[is.na(pos_key)] <- Inf
            fh <- fh[order(pos_key, seq_len(nrow(fh))), , drop = FALSE]
        }
        fh_rem <- as.character(fh$remapped)
        keep_fh <- !is.na(fh_rem) & nzchar(fh_rem) & !duplicated(fh_rem)
        fh <- fh[keep_fh, , drop = FALSE]
        fh_rem <- as.character(fh$remapped)
        fh_orig <- as.character(fh$original)
        bad_orig <- is.na(fh_orig) | !nzchar(trimws(fh_orig))
        if (any(bad_orig)) {
            fh_orig[bad_orig] <- fh_rem[bad_orig]
        }
        extra_cols <- setdiff(info_cols, fh_rem)
        canon_cols <- c(fh_rem, extra_cols)
        canon_orig <- c(fh_orig, extra_cols)
    } else {
        canon_cols <- info_cols
        canon_orig <- info_cols
    }
    bad_canon <- is.na(canon_orig) | !nzchar(trimws(canon_orig))
    if (any(bad_canon)) {
        canon_orig[bad_canon] <- canon_cols[bad_canon]
    }
    if (anyDuplicated(canon_orig)) {
        canon_orig <- make.unique(canon_orig, sep = "_")
    }
    orig_by_remapped <- stats::setNames(canon_orig, canon_cols)
    names(info.norm) <- unname(orig_by_remapped[info_cols])

    if(!is.null(settings$groupingVariables) && isTRUE(removeGroups)){
        print(paste0("====> Removing grouping variables: ", paste(settings$groupingVariables, collapse = ", ")))
        dataset <- dataset %>% select(-any_of(settings$groupingVariables))
    }

    # Exclude color-only variables that were not selected as t-SNE features
    if (!is.null(settings$colorVariables) && !is.null(settings$selectedColumns)) {
        extra_color_vars <- setdiff(settings$colorVariables, settings$selectedColumns)
        if (length(extra_color_vars) > 0L) {
            dataset <- dataset %>% select(-any_of(extra_color_vars))
        }
    }

    # Remove non-numeric columns
    tsne_data <- dataset %>% select(where(is.numeric))

    # Check for sufficient numeric columns
    if(ncol(tsne_data) < 1L){
        stop("Not enough numeric columns to perform t-SNE.")
    }

    # Remove columns with zero or undefined variance
    non_zv <- vapply(tsne_data, function(col) {
        vx <- stats::var(col, na.rm = TRUE)
        is.finite(vx) && vx > 0
    }, logical(1))
    tsne_data <- tsne_data[, non_zv, drop = FALSE]
    if(ncol(tsne_data) < 1L){
        stop("Not enough variable numeric columns to perform t-SNE.")
    }

    # Check for NA values
    if(any(is.na(tsne_data))){
        stop("Input data for t-SNE contains missing values.")
    }

    num_samples <- nrow(tsne_data)
    num_features <- ncol(tsne_data)

    # Ensure sufficient samples
    if(num_samples < 4L){
        stop("Not enough data to perform t-SNE (minimum 4 samples required).")
    }

    # Only skip scaling inside PCA/Rtsne when user actually scaled, range-normalized, or pareto-scaled columns
    pca.scale <- !(is.character(settings$preProcessDataset) && any(c("scale", "range", "pareto") %in% settings$preProcessDataset))

    # Perform PCA to determine initial_dims (use truncated irlba SVD on wide/tall matrices with exact total variance)
    pca_result <- NULL
    total_var <- NA_real_
    if (requireNamespace("irlba", quietly = TRUE) && min(num_samples, num_features) >= 180L) {
        k_cap <- min(100L, num_samples - 1L, num_features - 1L)
        pca_result <- tryCatch(local({
            has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
            old_seed <- if (has_seed) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
            on.exit({
                if (has_seed) assign(".Random.seed", old_seed, envir = .GlobalEnv)
                else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) rm(".Random.seed", envir = .GlobalEnv)
            }, add = TRUE)
            set.seed(1337L)
            irlba::prcomp_irlba(tsne_data, n = k_cap, center = TRUE, scale. = pca.scale)
        }), error = function(e) NULL)
        if (!is.null(pca_result)) {
            total_var <- if (isTRUE(pca.scale)) {
                as.numeric(num_features)
            } else {
                ts_mat <- as.matrix(tsne_data)
                if (!is.double(ts_mat)) storage.mode(ts_mat) <- "double"
                sum(matrixStats::colVars(ts_mat, na.rm = TRUE))
            }
            if (!is.finite(total_var) || total_var <= 0) {
                total_var <- sum(pca_result$sdev^2)
            }
        }
    }
    if (is.null(pca_result)) {
        pca_result <- stats::prcomp(tsne_data, center = TRUE, scale. = pca.scale)
        total_var <- sum(pca_result$sdev^2)
    }
    explained_variance <- cumsum(pca_result$sdev^2) / total_var

    if(any(explained_variance <= 0.9)){
        initial_dims <- max(which(explained_variance <= 0.9))
    } else {
        initial_dims <- 1L
    }
    initial_dims <- min(initial_dims, ncol(tsne_data), num_samples - 1L, 100L)
    initial_dims <- max(initial_dims, 1L)

    # Adjust and clamp perplexity strictly to valid Rtsne range [1, floor((n - 1) / 3)]
    max_perplexity <- floor((num_samples - 1) / 3)
    if (max_perplexity < 1) {
        stop("Not enough data to compute perplexity.")
    }
    if (!is.null(settings$perplexity) && is.numeric(settings$perplexity) && is.finite(settings$perplexity) && settings$perplexity > 0){
        print("Using provided perplexity")
        perplexity <- min(settings$perplexity, max_perplexity)
        if (perplexity != settings$perplexity) {
            message("====> Clamping provided perplexity from ", settings$perplexity, " to ", perplexity)
        }
    }else{
        print("Using dynamic perplexity")
        default_perplexity <- 30
        perplexity <- min(default_perplexity, max_perplexity)
        if (perplexity != default_perplexity) {
            message("====> Adjusting perplexity to: ", perplexity)
        }
    }

    header_mapped <- fileHeader %>% filter(remapped %in% names(tsne_data))

    # Default max_iter, eta, and theta independently based on dataset size (fast Barnes-Hut defaults)
    if (num_samples < 150L) {
        default_max_iter <- 1500
        default_theta <- 0.2
        default_eta <- 200
    } else if (num_samples < 500L) {
        default_max_iter <- 1500
        default_theta <- 0.35
        default_eta <- 200
    } else {
        base_iter <- 1500
        complexity_factor <- sqrt(num_samples * num_features) / 500
        default_max_iter <- round(min(base_iter + (250 * complexity_factor), 3000), 0)
        if (num_samples < 5000L) {
            default_theta <- 0.4
            default_eta <- 250
        } else {
            default_theta <- 0.5
            default_eta <- 250
        }
    }

    auto_tune <- if (is.null(settings$autoTune) || length(settings$autoTune) == 0L) TRUE else isTRUE(settings$autoTune)

    raw_max_iter <- suppressWarnings(as.numeric(settings$max_iter))
    max_iter <- if (length(raw_max_iter) == 1L && !is.na(raw_max_iter) && is.finite(raw_max_iter) && raw_max_iter > 0) raw_max_iter else default_max_iter
    max_iter <- as.integer(min(3000, max(50, round(max_iter))))

    raw_eta <- suppressWarnings(as.numeric(settings$eta))
    eta <- if (length(raw_eta) == 1L && !is.na(raw_eta) && is.finite(raw_eta) && raw_eta > 0) raw_eta else default_eta

    raw_theta <- suppressWarnings(as.numeric(settings$theta))
    if (length(raw_theta) == 1L && !is.na(raw_theta) && is.finite(raw_theta) && raw_theta >= 0) {
        # Treat theta == 0 as auto when autoTune is TRUE (default), avoiding accidental O(N^2) exact t-SNE;
        # still allow explicit exact theta = 0 when autoTune is explicitly FALSE.
        if (raw_theta == 0 && isTRUE(auto_tune)) {
            theta <- default_theta
        } else {
            theta <- raw_theta
        }
    } else {
        theta <- default_theta
    }
    theta <- min(1, max(0, as.numeric(theta)))

    # Set exaggeration_factor
    if (!is.null(settings$exaggeration_factor) && is.numeric(settings$exaggeration_factor) && is.finite(settings$exaggeration_factor) && settings$exaggeration_factor > 0) {
        exaggeration_factor <- settings$exaggeration_factor
    } else {
        if (num_samples < 500L) {
            exaggeration_factor <- 4
        } else if (num_samples < 2000L) {
            exaggeration_factor <- 8
        } else {
            exaggeration_factor <- 12
        }
    }
    print(paste0("Using initial_dims: ", initial_dims))
    print(paste0("Using perplexity: ", perplexity))
    print(paste0("Using max_iter: ", max_iter))
    print(paste0("Using theta: ", theta))
    print(paste0("Using eta: ", eta))
    print(paste0("Using exaggeration_factor: ", exaggeration_factor))

    # Run t-SNE on GPU if available, otherwise fall back to Rtsne
    if (gpu_available) {
        print("GPU detected. Using cuML for t-SNE.")
        
        cuml <- reticulate::import("cuml")
        tsne_data_py <- reticulate::r_to_py(as.matrix(tsne_data))

        tsne_model <- cuml$TSNE(n_components = 2L, perplexity = perplexity, n_iter = as.integer(max_iter), learning_rate = eta)
        tsne_result <- tsne_model$fit_transform(tsne_data_py)

        tsne_data_r <- as.matrix(as.data.frame(tsne_result))
        tsne.norm <- list(Y = tsne_data_r)

        info.norm <- info.norm %>% mutate(tsne1 = tsne_data_r[, 1], tsne2 = tsne_data_r[, 2])
    } else {
        print("No GPU detected or cuML not available. Falling back to Rtsne.")

        tsne.norm <- R.utils::withTimeout(
            Rtsne::Rtsne(
                as.matrix(tsne_data),
                dims = 2,
                perplexity = perplexity,
                pca = TRUE,
                pca_center = TRUE,
                pca_scale = pca.scale,
                check_duplicates = FALSE,
                initial_dims = initial_dims,
                max_iter = max_iter,
                theta = theta,
                eta = eta,
                exaggeration_factor = exaggeration_factor,
                verbose = FALSE,
                num_threads = cpu_cores
            ),
            elapsed = 120,
            cpu = Inf,
            onTimeout = "error"
        )

        info.norm <- info.norm %>% mutate(tsne1 = tsne.norm$Y[, 1], tsne2 = tsne.norm$Y[, 2])
    }

    high_dim_matrix <- if (!is.null(pca_result) && !is.null(pca_result$x) && ncol(pca_result$x) >= 1L) {
        as.matrix(pca_result$x[, seq_len(min(ncol(pca_result$x), max(2L, initial_dims))), drop = FALSE])
    } else {
        as.matrix(tsne_data)
    }

    return(list(
        info.norm = info.norm,
        tsne.norm = tsne.norm, 
        tsne_columns = header_mapped$original, 
        feature_cols = colnames(tsne_data),
        feature_cols_orig = unname(orig_by_remapped[colnames(tsne_data)]),
        orig_by_remapped = orig_by_remapped,
        high_dim_matrix = high_dim_matrix,
        pca_scale = pca.scale,
        initial_dims = initial_dims, 
        perplexity = perplexity, 
        exaggeration_factor = exaggeration_factor,
        max_iter = max_iter, 
        theta = theta, 
        eta = eta
    ))
}

plot_tsne <- function(info.norm, groupingVariable = NULL, settings, tmp_hash){ 
    theme_set(safe_ggplot_theme(settings$theme))
    
    if (!is.null(groupingVariable) && length(groupingVariable) == 1L && groupingVariable %in% names(info.norm)) {
        info.norm[[groupingVariable]] <- as.factor(info.norm[[groupingVariable]])
        num_groups <- length(unique(info.norm[[groupingVariable]]))
        
        if (num_groups <= 8L) {
            plot_palette <- tsne_build_palette(num_groups, settings$colorPalette)
        } else {
            plot_palette <- viridisLite::viridis(num_groups, option = "D")
        }
        
        plotData <- ggplot(info.norm, aes(x = tsne1, y = tsne2, colour = .data[[groupingVariable]])) +
                    geom_point(size = settings$pointSize, alpha = 0.82) +
                    scale_color_manual(values = plot_palette)
    } else {
        plotData <- ggplot(info.norm, aes(x = tsne1, y = tsne2)) +
                    geom_point(size = settings$pointSize, color = "#2563eb", alpha = 0.78)
    }

    plotData <- plotData + 
        labs(x = "t-SNE dimension 1", y = "t-SNE dimension 2") + 
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = settings$legendPosition,
            plot.margin = margin(12, 18, 12, 12, "pt")
        )

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}



plot_tsne_color_by <- function(info.norm, groupingVariable = NULL, colorVariable, settings, tmp_hash){ 
    theme_set(safe_ggplot_theme(settings$theme))

    has_group <- !is.null(groupingVariable) && length(groupingVariable) == 1L && groupingVariable %in% names(info.norm)
    if (has_group) {
        info.norm[[groupingVariable]] <- as.factor(info.norm[[groupingVariable]])
    }

    if (is.numeric(info.norm[[colorVariable]])) {
        plotData <- ggplot(info.norm, aes(x = tsne1, y = tsne2, colour = .data[[colorVariable]])) +
            geom_point(size = settings$pointSize) +
            scale_color_continuous(low = "gray", high = "red", guide = "colourbar", aesthetics = "colour")
    } else {
        info.norm[[colorVariable]] <- as.factor(info.norm[[colorVariable]])
        n_col <- length(unique(info.norm[[colorVariable]]))
        plotData <- ggplot(info.norm, aes(x = tsne1, y = tsne2, colour = .data[[colorVariable]])) +
            geom_point(size = settings$pointSize) +
            scale_color_manual(values = tsne_build_palette(n_col, settings$colorPalette))
    }

    if (has_group) {
        plotData <- plotData + facet_wrap(ggplot2::vars(.data[[groupingVariable]]))
    }

    plotData <- plotData +
        labs(x = "t-SNE dimension 1", y = "t-SNE dimension 2") +
        theme(text = element_text(size = settings$fontSize), legend.position = settings$legendPosition)

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}



#' Perform KNN and Louvain Clustering on t-SNE Results
#'
#' This function performs clustering on t-SNE results by first applying K-Nearest Neighbors (KNN) to construct a graph, 
#' and then using the Louvain method for community detection. The function dynamically adjusts KNN parameters based on the 
#' size of the dataset, ensuring scalability. Additionally, it computes the silhouette score to evaluate cluster quality 
#' and calculates cluster centroids for visualization.
#'
#' @param info.norm A data frame containing the normalized data on which the t-SNE analysis was carried out.
#' @param tsne.norm A list containing the t-SNE results, including a 2D t-SNE coordinate matrix in the `Y` element.
#' @param settings A list of settings for the analysis, including:
#' \itemize{
#'   \item `knn_clusters`: The number of nearest neighbors to use for KNN (default: 250).
#'   \item `target_clusters_range`: A numeric vector specifying the target range for the number of clusters.
#'   \item `start_resolution`: The starting resolution for Louvain clustering.
#'   \item `end_resolution`: The maximum resolution to test.
#'   \item `min_modularity`: The minimum acceptable modularity for valid clusterings.
#' }
#' @param resolution_increment The step size for incrementing the Louvain clustering resolution. Defaults to 0.1.
#' @param min_modularity The minimum modularity score allowed for a valid clustering. Defaults to 0.5.
#'
#' @importFrom FNN get.knn
#' @importFrom igraph graph_from_data_frame simplify cluster_louvain membership modularity
#' @importFrom dplyr group_by select summarise across left_join n mutate
#' @importFrom cluster silhouette
#' @importFrom stats dist median
#'
#' @return A list containing the following elements:
#' \itemize{
#'   \item `info.norm`: The input data frame with an additional `pandora_cluster` column for cluster assignments.
#'   \item `cluster_data`: A data frame containing cluster centroids and cluster labels.
#'   \item `avg_silhouette_score`: The average silhouette score, a measure of clustering quality.
#'   \item `modularity`: The modularity score of the Louvain clustering.
#'   \item `num_clusters`: The number of clusters found.
#' }
#'
#' @details 
#' This function begins by constructing a KNN graph from the t-SNE results, then applies the Louvain algorithm for 
#' community detection. The KNN parameter is dynamically adjusted based on the size of the dataset to ensure scalability. 
#' The function evaluates clustering quality using silhouette scores and calculates cluster centroids for visualization. 
#' NA cluster assignments are handled by assigning them to a separate cluster labeled as "100."
#'
#' @keywords internal
cluster_tsne_knn_louvain <- function(info.norm, tsne.norm, settings, resolution_increment = 0.1, min_modularity = 0.5){

    # Determine the dimensionality of the dataset
    n_obs <- nrow(tsne.norm$Y)
    n_vars <- ncol(tsne.norm$Y)
    if (n_obs < 2L) {
        stop("Not enough observations for KNN-Louvain clustering.")
    }

    # Adjust KNN clusters strictly below n_obs (FNN::get.knn requires k <= n_obs - 1)
    knn_clusters <- as.integer(settings$knn_clusters)
    if (is.na(knn_clusters) || knn_clusters < 1L || n_obs <= knn_clusters) {
        knn_clusters <- max(1L, min(as.integer(round(n_obs / 2)), n_obs - 1L))
        message(paste0("===> INFO: Adjusted KNN clusters to: ", knn_clusters))
    }

    # Choose the nearest neighbor algorithm based on dimensionality
    algorithm <- if (n_vars > n_obs * 0.15) {
        "cover_tree"  # Preferred for higher dimensionality
    } else if (n_vars < 30) {
        "kd_tree"  # Better suited for lower dimensions
    } else {
        "brute"  # Default option for general cases
    }

    knn.norm <- FNN::get.knn(as.matrix(tsne.norm$Y), k = knn_clusters, algorithm = algorithm)
    knn.norm <- data.frame(
                    from = rep(seq_len(nrow(knn.norm$nn.index)), knn_clusters), 
                    to = as.vector(knn.norm$nn.index), 
                    weight = 1 / (1 + as.vector(knn.norm$nn.dist)))

    # Build graph with explicit vertex order 1..n_obs so membership aligns to row index
    nw.norm <- igraph::graph_from_data_frame(knn.norm, directed = FALSE, vertices = data.frame(name = seq_len(n_obs)))
    nw.norm <- igraph::simplify(nw.norm)

    # Find optimal resolution for Louvain clustering
    resolution <- find_optimal_resolution(nw.norm, 
                                            start_resolution = 0.1, 
                                            end_resolution = 10, 
                                            resolution_increment = resolution_increment, 
                                            min_modularity = min_modularity, 
                                            target_clusters_range = settings$target_clusters_range
                                         )
    if (is.null(resolution)) {
        optimal_resolution <- NULL
    } else {
        optimal_resolution <- resolution$selected$optimal_resolution
    }
    
    # Initialize a list to store the results
    cluster_results <- list()
    num_clusters_list <- numeric(10)

    for (i in 1:10) {
        if (is.null(optimal_resolution)) {
            lc.norm <- igraph::cluster_louvain(nw.norm)
        }else{
            lc.norm <- igraph::cluster_louvain(nw.norm, resolution = optimal_resolution)
        }
        num_clusters <- length(unique(igraph::membership(lc.norm)))
        cluster_results[[i]] <- lc.norm
        num_clusters_list[i] <- num_clusters
    }
    
    # Find the most frequent number of clusters
    most_frequent_clusters <- as.numeric(names(sort(table(num_clusters_list), decreasing = TRUE)[1]))
    lc.norm <- cluster_results[[which(num_clusters_list == most_frequent_clusters)[1]]]

    mem_vec <- igraph::membership(lc.norm)
    aligned_mem <- as.character(mem_vec[as.character(seq_len(n_obs))])
    if (all(is.na(aligned_mem)) && length(mem_vec) == n_obs) {
        aligned_mem <- as.character(mem_vec)
    }
    num_na <- sum(is.na(aligned_mem))
    if (num_na > 0L) {
        warning(paste0("===> INFO: Number of NA clusters in pandora_cluster: ", num_na))
        aligned_mem[is.na(aligned_mem)] <- "100"
        message(paste0("===> INFO: Replaced ", num_na, " NA cluster assignments with '100'"))
    }

    num_clusters <- length(unique(aligned_mem))
    message(paste0("===> INFO: Number of clusters found: ", num_clusters))
    modularity <- igraph::modularity(lc.norm)
    message(paste0("===> INFO: Modularity score: ", modularity))

    info.norm$pandora_cluster <- factor(aligned_mem, levels = unique(aligned_mem))

    # Calculate silhouette scores only when >= 2 clusters exist
    avg_silhouette_score <- NA_real_
    if (num_clusters >= 2L && n_obs > num_clusters) {
        distance_matrix <- stats::dist(tsne.norm$Y)
        silhouette_scores <- cluster::silhouette(as.integer(info.norm$pandora_cluster), distance_matrix)
        if (is.matrix(silhouette_scores)) {
            avg_silhouette_score <- mean(silhouette_scores[, "sil_width"], na.rm = TRUE)
            message(paste0("===> INFO: Average silhouette score: ", avg_silhouette_score))
        } else {
            message("===> WARNING: Silhouette score calculation did not return a matrix.")
        }
    }

    # Compute cluster centers
    lc.cent <- info.norm %>%
        group_by(pandora_cluster) %>%
        summarise(across(c(tsne1, tsne2), ~ median(.x, na.rm = TRUE)), .groups = 'drop')

    message(paste0("===> INFO: Cluster centers computed for ", nrow(lc.cent), " clusters"))

    cluster_sizes <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(num_samples = n(), .groups = 'drop')

    lc.cent <- lc.cent %>%
      left_join(cluster_sizes, by = "pandora_cluster") %>%
      mutate(label = paste(pandora_cluster, "-", num_samples)) %>%
      select(-num_samples)

    return(list(info.norm = info.norm, cluster_data = lc.cent, 
        avg_silhouette_score = avg_silhouette_score, modularity = modularity, 
        num_clusters = num_clusters,
        resolution = resolution))
}

# Hierarchical clustering
cluster_tsne_hierarchical <- function(info.norm, tsne.norm, settings) {
    set.seed(if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337)
    if (!"clustLinkage" %in% names(settings) || !"clustGroups" %in% names(settings)) {
        stop("Settings must include 'clustLinkage' and 'clustGroups'.")
    }

    avg_silhouette_score <- NA_real_
    tsne_data <- as.matrix(tsne.norm$Y)
    n_obs <- nrow(tsne_data)

    # Calculate minPts and eps dynamically (clamped strictly so k = minPts - 1 < n_obs)
    minPts_baseline <- if (ncol(tsne_data) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(tsne_data) * 2L
    minPts <- max(2L, min(as.integer(round(settings$minPtsAdjustmentFactor * minPts_baseline)), max(2L, n_obs - 1L)))
    k_dist <- dbscan::kNNdist(tsne_data, k = minPts - 1L)
    eps_quantile <- settings$epsQuantile
    eps <- stats::quantile(k_dist, eps_quantile)
    dbscan_result <- dbscan::dbscan(tsne_data, eps = eps, minPts = minPts)

    # Build cluster assignments in a character vector BEFORE converting to factor
    # (prevents factor level mismatch from silently turning clusters 2..k into NA -> "100")
    cluster_vec <- as.character(dbscan_result$cluster)
    cluster_vec[cluster_vec == "0" | is.na(cluster_vec)] <- "100"
    non_noise_indices <- which(cluster_vec != "100")
    noise_indices <- which(cluster_vec == "100")

    exclude_outliers <- isTRUE(settings$excludeOutliers) && length(non_noise_indices) >= 2L
    data_for_clustering <- if (exclude_outliers) tsne_data[non_noise_indices, , drop = FALSE] else tsne_data
    indices_for_clustering <- if (exclude_outliers) non_noise_indices else seq_len(n_obs)

    if (exclude_outliers) {
        message("Excluding outliers from hierarchical clustering.")
    } else {
        message("Including outliers in hierarchical clustering.")
    }

    if (length(indices_for_clustering) >= 2L) {
        dist_matrix <- stats::dist(data_for_clustering, method = settings$distMethod)
        hc.norm <- stats::hclust(dist_matrix, method = settings$clustLinkage)
        k_groups <- max(1L, min(as.integer(settings$clustGroups), length(indices_for_clustering)))
        h_clusters <- stats::cutree(hc.norm, k = k_groups)

        cluster_vec[indices_for_clustering] <- as.character(h_clusters)
        cluster_vec[is.na(cluster_vec)] <- "100"

        if (length(unique(cluster_vec[indices_for_clustering])) >= 2L) {
            distance_matrix <- stats::dist(data_for_clustering)
            cluster_labels <- as.integer(factor(cluster_vec[indices_for_clustering]))
            silhouette_scores <- cluster::silhouette(cluster_labels, distance_matrix)
            if (is.matrix(silhouette_scores)) {
                avg_silhouette_score <- mean(silhouette_scores[, "sil_width"], na.rm = TRUE)
            }
        }

        if (exclude_outliers && length(noise_indices) > 0L) {
            cluster_vec[noise_indices] <- "100"
        }
    } else {
        warning("Not enough data points for hierarchical clustering.")
    }

    info.norm$pandora_cluster <- factor(cluster_vec, levels = unique(cluster_vec))

    # Compute cluster centers based on final clustering results
    lc.cent <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(tsne1 = if (as.character(dplyr::first(pandora_cluster)) == "100") min(tsne1, na.rm = TRUE) + settings$pointSize / 2 else median(tsne1, na.rm = TRUE),
                tsne2 = if (as.character(dplyr::first(pandora_cluster)) == "100") min(tsne2, na.rm = TRUE) + settings$pointSize / 2 else median(tsne2, na.rm = TRUE),
                .groups = 'drop')
    cluster_sizes <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(num_samples = n(), .groups = 'drop')
    lc.cent <- lc.cent %>%
      left_join(cluster_sizes, by = "pandora_cluster") %>%
      mutate(label = paste(pandora_cluster, "-", num_samples)) %>%
      select(-num_samples)

    return(list(info.norm = info.norm, cluster_data = lc.cent, avg_silhouette_score = avg_silhouette_score))
}



# Mclust clustering
cluster_tsne_mclust <- function(info.norm, tsne.norm, settings) {
    set.seed(if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337)
    print(paste("==> cluster_tsne_mclust clustGroups: ", settings$clustGroups))

    avg_silhouette_score <- NA_real_
    tsne_data <- as.matrix(tsne.norm$Y)
    n_obs <- nrow(tsne_data)

    # Calculate minPts and eps dynamically (clamped strictly so k = minPts - 1 < n_obs)
    minPts_baseline <- if (ncol(tsne_data) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(tsne_data) * 2L
    minPts <- max(2L, min(as.integer(round(settings$minPtsAdjustmentFactor * minPts_baseline)), max(2L, n_obs - 1L)))
    k_dist <- dbscan::kNNdist(tsne_data, k = minPts - 1L)
    eps_quantile <- settings$epsQuantile
    eps <- stats::quantile(k_dist, eps_quantile)
    dbscan_result <- dbscan::dbscan(tsne_data, eps = eps, minPts = minPts)

    # Build cluster assignments in a character vector BEFORE converting to factor
    cluster_vec <- as.character(dbscan_result$cluster)
    cluster_vec[cluster_vec == "0" | is.na(cluster_vec)] <- "100"
    non_noise_indices <- which(cluster_vec != "100")
    noise_indices <- which(cluster_vec == "100")

    exclude_outliers <- isTRUE(settings$excludeOutliers) && length(non_noise_indices) >= 2L
    data_for_clustering <- if (exclude_outliers) tsne_data[non_noise_indices, , drop = FALSE] else tsne_data
    indices_for_clustering <- if (exclude_outliers) non_noise_indices else seq_len(n_obs)

    if (exclude_outliers) {
        message("Excluding outliers from Mclust clustering.")
    } else {
        message("Including outliers in Mclust clustering.")
    }

    if (length(indices_for_clustering) >= 2L) {
        # mclust::Mclust() looks up mclustBIC on the search path internally
        suppressPackageStartupMessages(require("mclust", quietly = TRUE, character.only = TRUE))
        data_mc <- if (ncol(data_for_clustering) > 15L) data_for_clustering[, seq_len(15L), drop = FALSE] else data_for_clustering
        g_target <- max(1L, min(as.integer(settings$clustGroups), length(indices_for_clustering)))
        mc.norm <- tryCatch({
            bic_obj <- mclust::mclustBIC(data_mc, G = g_target, verbose = FALSE)
            mclust::Mclust(data_mc, x = bic_obj, verbose = FALSE)
        }, error = function(e) {
            warning(paste0("Mclust failed with G = ", g_target, ": ", conditionMessage(e)))
            NULL
        })
        if (is.null(mc.norm) || is.null(mc.norm$classification)) {
            mc.norm <- tryCatch({
                bic_fallback <- mclust::mclustBIC(data_mc, G = seq_len(g_target), verbose = FALSE)
                mclust::Mclust(data_mc, x = bic_fallback, verbose = FALSE)
            }, error = function(e) NULL)
        }

        if (!is.null(mc.norm) && !is.null(mc.norm$classification)) {
            cluster_vec[indices_for_clustering] <- as.character(mc.norm$classification)
            cluster_vec[is.na(cluster_vec)] <- "100"

            if (length(unique(cluster_vec[indices_for_clustering])) >= 2L) {
                distance_matrix <- stats::dist(data_for_clustering)
                cluster_labels <- as.integer(factor(cluster_vec[indices_for_clustering]))
                silhouette_scores <- cluster::silhouette(cluster_labels, distance_matrix)
                if (is.matrix(silhouette_scores)) {
                    avg_silhouette_score <- mean(silhouette_scores[, "sil_width"], na.rm = TRUE)
                }
            }
        } else {
            warning("Mclust returned NULL; retaining DBSCAN cluster assignments.")
        }

        if (exclude_outliers && length(noise_indices) > 0L) {
            cluster_vec[noise_indices] <- "100"
        }
    } else {
        warning("Not enough data points for Mclust clustering.")
    }

    info.norm$pandora_cluster <- factor(cluster_vec, levels = unique(cluster_vec))

    # Compute cluster centers based on final clustering results
    lc.cent <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(tsne1 = if (as.character(dplyr::first(pandora_cluster)) == "100") min(tsne1, na.rm = TRUE) + settings$pointSize / 2 else median(tsne1, na.rm = TRUE),
                tsne2 = if (as.character(dplyr::first(pandora_cluster)) == "100") min(tsne2, na.rm = TRUE) + settings$pointSize / 2 else median(tsne2, na.rm = TRUE),
                .groups = 'drop')
    cluster_sizes <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(num_samples = n(), .groups = 'drop')
    lc.cent <- lc.cent %>%
      left_join(cluster_sizes, by = "pandora_cluster") %>%
      mutate(label = paste(pandora_cluster, "-", num_samples)) %>%
      select(-num_samples)

    return(list(info.norm = info.norm, cluster_data = lc.cent, avg_silhouette_score = avg_silhouette_score))
}


#Density-based clustering
cluster_tsne_density <- function(info.norm, tsne.norm, settings){
    set.seed(if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337)

    avg_silhouette_score <- NA_real_
    tsne_data <- as.matrix(tsne.norm$Y)
    n_obs <- nrow(tsne_data)

    # Calculate minPts and eps dynamically (clamped strictly so k = minPts - 1 < n_obs)
    minPts_baseline <- if (ncol(tsne_data) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(tsne_data) * 2L
    minPts <- max(2L, min(as.integer(round(settings$minPtsAdjustmentFactor * minPts_baseline)), max(2L, n_obs - 1L)))
    k_dist <- dbscan::kNNdist(tsne_data, k = minPts - 1L)

    eps_quantile <- settings$epsQuantile
    eps <- stats::quantile(k_dist, eps_quantile)

    ds.norm <- fpc::dbscan(tsne_data, eps = eps, MinPts = minPts)
    cluster_vec <- as.character(ds.norm$cluster)
    cluster_vec[is.na(cluster_vec)] <- "100"
    info.norm$pandora_cluster <- factor(cluster_vec, levels = unique(cluster_vec))

    print("====> Density-based clustering")

    # Compute silhouette score only when >= 2 distinct clusters exist
    if (length(unique(cluster_vec)) >= 2L && n_obs > length(unique(cluster_vec))) {
        distance_matrix <- stats::dist(tsne_data)
        silhouette_scores <- cluster::silhouette(as.integer(info.norm$pandora_cluster), distance_matrix)
        if (is.matrix(silhouette_scores)) {
            avg_silhouette_score <- mean(silhouette_scores[, "sil_width"], na.rm = TRUE)
        }
    }

    lc.cent <- info.norm %>%
        group_by(pandora_cluster) %>%
        summarize(across(c(tsne1, tsne2), ~ median(.x, na.rm = TRUE)), .groups = 'drop')

    cluster_sizes <- info.norm %>%
      group_by(pandora_cluster) %>%
      summarise(num_samples = n(), .groups = 'drop')
    lc.cent <- lc.cent %>%
      left_join(cluster_sizes, by = "pandora_cluster") %>%
      mutate(label = paste(pandora_cluster, "-", num_samples)) %>%
      select(-num_samples)

    return(list(info.norm = info.norm, cluster_data = lc.cent, avg_silhouette_score = avg_silhouette_score))
}


plot_clustered_tsne <- function(info.norm, cluster_data, settings, tmp_hash){
    theme_set(safe_ggplot_theme(settings$theme))

    info.norm$pandora_cluster <- as.numeric(as.character(info.norm$pandora_cluster))
    cluster_data$pandora_cluster <- as.numeric(as.character(cluster_data$pandora_cluster))

    unique_clusters <- sort(unique(c(info.norm$pandora_cluster, cluster_data$pandora_cluster)))

    info.norm$pandora_cluster <- factor(info.norm$pandora_cluster, levels = unique_clusters)
    cluster_data$pandora_cluster <- factor(cluster_data$pandora_cluster, levels = unique_clusters)

    colorsTemp <- tsne_build_palette(length(unique_clusters), settings$colorPalette)

    plotData <- ggplot(info.norm, aes(x = tsne1, y = tsne2)) + 
                    geom_point(aes(color = pandora_cluster), size = settings$pointSize, alpha = 0.78) +
                    scale_color_manual(values = colorsTemp) +
                    labs(x = "t-SNE dimension 1", y = "t-SNE dimension 2", color = "Cluster") +
                    safe_ggplot_theme(settings$theme) +
                    theme(text = element_text(size = settings$fontSize),
                          legend.position = settings$legendPosition,
                          legend.key.size = unit(0.5, "cm"),
                          legend.title = element_text(face = "bold"),
                          axis.title.x = element_text(size = settings$fontSize * 1.1),
                          axis.title.y = element_text(size = settings$fontSize * 1.1),
                          plot.margin = margin(12, 18, 12, 12, "pt"))

    plotData <- plotData +
                geom_label(data = cluster_data, aes(x = tsne1, y = tsne2, label = as.character(label), color = pandora_cluster),
                           fill = "white",
                           size = settings$fontSize / 2,
                           fontface = "bold",
                           show.legend = FALSE)

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}


resolve_tsne_grouping_names <- function(grouping_vars, fileHeader = NULL, orig_by_remapped = NULL, data_names = NULL, protected_cols = NULL) {
    if (is.null(grouping_vars) || length(grouping_vars) == 0L) {
        return(character(0))
    }
    gv <- as.character(grouping_vars)
    gv <- gv[!is.na(gv) & nzchar(gv)]
    if (length(gv) == 0L) {
        return(character(0))
    }

    canon_map <- stats::setNames(character(0), character(0))
    if (!is.null(orig_by_remapped) && length(orig_by_remapped) > 0L && !is.null(names(orig_by_remapped))) {
        canon_map <- stats::setNames(as.character(unname(orig_by_remapped)), as.character(names(orig_by_remapped)))
    } else if (!is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader)) && nrow(fileHeader) > 0L) {
        fh <- fileHeader
        if ("position" %in% names(fh)) {
            pos_num <- suppressWarnings(as.numeric(fh$position))
            if (any(is.finite(pos_num))) {
                pos_num[!is.finite(pos_num)] <- Inf
                fh <- fh[order(pos_num, seq_len(nrow(fh))), , drop = FALSE]
            }
        }
        rem_vec <- as.character(fh$remapped)
        keep_idx <- !is.na(rem_vec) & nzchar(rem_vec) & !duplicated(rem_vec)
        fh <- fh[keep_idx, , drop = FALSE]
        rem_vec <- as.character(fh$remapped)
        orig_vec <- as.character(fh$original)
        empty_orig <- is.na(orig_vec) | !nzchar(trimws(orig_vec))
        if (any(empty_orig)) {
            orig_vec[empty_orig] <- rem_vec[empty_orig]
        }
        if (anyDuplicated(orig_vec)) {
            orig_vec <- make.unique(orig_vec, sep = "_")
        }
        canon_map <- stats::setNames(orig_vec, rem_vec)
    }

    prot_raw <- if (!is.null(protected_cols) && length(protected_cols) > 0L) as.character(protected_cols) else character(0)
    prot_canon <- if (length(prot_raw) > 0L) {
        vapply(prot_raw, function(p) {
            if (p %in% names(canon_map)) unname(canon_map[p]) else p
        }, character(1))
    } else {
        character(0)
    }

    out <- character(0)
    for (gv_i in gv) {
        if (gv_i %in% names(canon_map)) {
            mapped_i <- unname(canon_map[gv_i])
            if (!is.null(data_names) && !(mapped_i %in% data_names) && (gv_i %in% data_names) && !(gv_i %in% prot_raw)) {
                out <- c(out, gv_i)
            } else {
                out <- c(out, mapped_i)
            }
        } else if (!(gv_i %in% prot_canon)) {
            out <- c(out, gv_i)
        }
    }
    unique(out)
}

plot_cluster_features_means <- function(data, settings, tmp_hash, fileHeader = NULL){
    theme_set(safe_ggplot_theme(settings$theme))

    excl_groups <- resolve_tsne_grouping_names(settings$groupingVariables, fileHeader, data_names = names(data), protected_cols = settings$selectedColumns)
    if(length(excl_groups) > 0L){
        data <- data %>% select(-any_of(excl_groups))
    }

    specific_cols <- c("tsne1", "tsne2", "pandora_cluster")
    cols_to_keep <- vapply(data, is.numeric, logical(1)) | names(data) %in% specific_cols
    data_filtered <- select(data, which(cols_to_keep))
    feat_cols <- setdiff(names(data_filtered), specific_cols)
    if (length(feat_cols) == 0L || nrow(data_filtered) == 0L) {
        return(FALSE)
    }

    cluster_means <- data_filtered %>%
        select(-any_of(c("tsne1", "tsne2"))) %>%
        group_by(pandora_cluster) %>%
        summarise(across(everything(), ~ mean(.x, na.rm = TRUE)), .groups = "drop")

    cluster_feature_means <- tidyr::pivot_longer(cluster_means, -pandora_cluster, names_to = "feature", values_to = "mean_value")

    unique_features <- unique(cluster_feature_means$feature)
    n_feats <- length(unique_features)
    colorsTemp <- tsne_build_palette(n_feats, settings$colorPalette)
    hide_legend <- n_feats > 20L
    subtitle_txt <- if (hide_legend) {
        paste0("Showing ", n_feats, " features (legend hidden to prevent overflow; inspect exported CSV/RData)")
    } else {
        NULL
    }

    plotData <- ggplot(cluster_feature_means, aes(x = factor(pandora_cluster), y = mean_value, fill = feature)) +
        geom_bar(stat = "identity", position = "dodge") +
        scale_fill_manual(values = colorsTemp) +
        labs(
            title = "Mean Values of Features by Cluster",
            subtitle = subtitle_txt,
            x = "Cluster",
            y = "Mean Feature Value",
            fill = "Feature"
        ) +
        theme(
            text = element_text(size = settings$fontSize),
            axis.text.x = element_text(angle = 45, hjust = 1),
            legend.position = if (hide_legend) "none" else if (n_feats > 10L) "bottom" else settings$legendPosition,
            legend.key.size = unit(if (n_feats > 10L) 0.35 else 0.5, "cm"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )
    if (!hide_legend && n_feats > 10L) {
        plotData <- plotData + guides(fill = guide_legend(ncol = 4, byrow = TRUE))
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    suppressWarnings(print(plotData))
    grDevices::dev.off()

    return(tmp_path)
}

plot_cluster_features_means_separated <- function(data, settings, tmp_hash, fileHeader = NULL){
    theme_set(safe_ggplot_theme(settings$theme))

    excl_groups <- resolve_tsne_grouping_names(settings$groupingVariables, fileHeader, data_names = names(data), protected_cols = settings$selectedColumns)
    if(length(excl_groups) > 0L){
        data <- data %>% select(-any_of(excl_groups))
    }

    specific_cols <- c("tsne1", "tsne2", "pandora_cluster")
    cols_to_keep <- vapply(data, is.numeric, logical(1)) | names(data) %in% specific_cols
    data_filtered <- select(data, which(cols_to_keep))
    feat_cols <- setdiff(names(data_filtered), specific_cols)
    if (length(feat_cols) == 0L || nrow(data_filtered) == 0L) {
        return(FALSE)
    }

    cluster_means <- data_filtered %>%
        dplyr::select(-any_of(c("tsne1", "tsne2"))) %>%
        dplyr::group_by(pandora_cluster) %>%
        dplyr::summarise(across(everything(), ~ mean(.x, na.rm = TRUE)), .groups = "drop")

    overall_means <- base::colMeans(data_filtered[, feat_cols, drop = FALSE], na.rm = TRUE)

    # Guard against division by zero / opposite signs (e.g. centered/z-scored features with mean ~ 0)
    eps <- 1e-8
    cluster_feature_means_separated <- cluster_means %>%
        tidyr::pivot_longer(-pandora_cluster, names_to = "feature", values_to = "cluster_mean") %>%
        mutate(
            overall_mean = unname(overall_means[feature]),
            fold_change = dplyr::case_when(
                !is.finite(cluster_mean) | !is.finite(overall_mean) ~ NA_real_,
                abs(cluster_mean - overall_mean) < eps ~ 0.0,
                abs(overall_mean) >= eps & abs(cluster_mean) >= eps & sign(cluster_mean) == sign(overall_mean) & cluster_mean > overall_mean ~ cluster_mean / overall_mean,
                abs(overall_mean) >= eps & abs(cluster_mean) >= eps & sign(cluster_mean) == sign(overall_mean) & cluster_mean < overall_mean ~ -1 * overall_mean / cluster_mean,
                TRUE ~ cluster_mean - overall_mean
            )
        )

    unique_features <- unique(cluster_feature_means_separated$feature)
    n_feats <- length(unique_features)
    colorsTemp <- tsne_build_palette(n_feats, settings$colorPalette)
    hide_legend <- n_feats > 20L
    subtitle_txt <- if (hide_legend) {
        paste0("Showing ", n_feats, " features (legend hidden to prevent overflow; inspect exported CSV/RData)")
    } else {
        NULL
    }

    plotData <- ggplot(cluster_feature_means_separated, aes(x = factor(pandora_cluster), y = fold_change, fill = feature)) +
        geom_col(na.rm = TRUE) +
        coord_flip() +
        scale_fill_manual(values = colorsTemp) +
        labs(
            title = "Fold Change of Features Across Clusters",
            subtitle = subtitle_txt,
            x = "Cluster",
            y = "Fold Change",
            fill = "Feature"
        ) +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = if (hide_legend) "none" else if (n_feats > 10L) "bottom" else settings$legendPosition,
            legend.key.size = unit(if (n_feats > 10L) 0.35 else 0.5, "cm"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )
    if (!hide_legend && n_feats > 10L) {
        plotData <- plotData + guides(fill = guide_legend(ncol = 4, byrow = TRUE))
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    suppressWarnings(print(plotData))
    grDevices::dev.off()

    return(tmp_path)
}



cluster_heatmap <-function(cluster_data, settings, tmp_hash, fileHeader = NULL){

    cluster_data$pandora_cluster <- as.character(cluster_data$pandora_cluster) # First, convert factors to characters to preserve the actual labels
    cluster_data$pandora_cluster <- as.numeric(cluster_data$pandora_cluster) # Now convert characters to numeric

    if(length(unique(cluster_data$pandora_cluster)) <= 1){
        print(paste0("===> WARNING: Skipping heatmap generation. Not enough clusters in pandora_cluster: ", length(cluster_data$pandora_cluster)))
        return(FALSE)
    }

    excl_groups <- resolve_tsne_grouping_names(settings$groupingVariables, fileHeader, data_names = names(cluster_data), protected_cols = settings$selectedColumns)
    sort_col <- if (!is.null(settings$datasetAnalysisSortColumn) && nzchar(as.character(settings$datasetAnalysisSortColumn)[1])) {
        sc <- as.character(settings$datasetAnalysisSortColumn)[1]
        canon_sc <- resolve_tsne_grouping_names(sc, fileHeader = fileHeader, data_names = names(cluster_data))
        if (length(canon_sc) > 0L) canon_sc[1L] else sc
    } else {
        "pandora_cluster"
    }

	info.norm.num <- cluster_data %>% select(where(is.numeric))
	all_columns <- colnames(info.norm.num)

	selectedRows <- all_columns[! all_columns %in% c("tsne1", "tsne2", "pandora_cluster", excl_groups)] 
	input_data <- info.norm.num %>% select(any_of(all_columns[! all_columns %in% c("tsne1", "tsne2", excl_groups)]))

    ann_cols <- c("pandora_cluster")
    if (!isTRUE(settings$datasetAnalysisGrouped) && nzchar(sort_col) && sort_col %in% names(cluster_data) && !(sort_col %in% names(input_data))) {
        input_data[[sort_col]] <- as.character(cluster_data[[sort_col]])
        if (sort_col %in% excl_groups) {
            ann_cols <- unique(c("pandora_cluster", sort_col))
        }
    }

    heatmapScale = "column"
    if(settings$datasetAnalysisGrouped == TRUE){
        input_data <- input_data %>%
          group_by(pandora_cluster) %>%
          summarise(across(where(is.numeric), mean, na.rm = TRUE), .groups = 'drop')

        input_data <- as.data.frame(input_data)
        heatmapScale = "row"
        ann_cols <- c("pandora_cluster")
        if (!(sort_col %in% names(input_data))) {
            sort_col <- "pandora_cluster"
        }
    }

    if(settings$datasetAnalysisType == "heatmap"){
    	plotClustered <- FALSE
    }else{
    	plotClustered <- TRUE
    }

	# Dynamic font size adjustment based on the number of rows and columns
	num_columns <- nrow(input_data)
	num_rows <- length(selectedRows)

    # Settings from the user
    min_font_size <- settings$fontSize # Minimum font size
    max_font_size <- max(min_font_size + 10, 24) # Maximum font size, set a reasonable default or user-defined
    plotWidth <- settings$plot_size # Plot width in cm as defined by the user
    plotRatio <- settings$aspect_ratio # Plot aspect ratio as defined by the user

    # Calculate image dimensions in inches and then in dots (pixels)
    picwIn <- plotWidth / 2.54 # Width in inches
    pichIn <- picwIn * plotRatio # Height in inches, calculated using aspect ratio
    dotsPerCm <- 96 / 2.54 # Dots per cm (assuming standard 96 DPI)
    picw <- picwIn * 2.54 * dotsPerCm # Width in dots (pixels)
    pich <- pichIn * 2.54 * dotsPerCm # Height in dots (pixels)

    aspect_ratio_factor <- sqrt(picw / pich)
    data_density_factor <- sqrt(num_rows * num_columns) / 100

    # Base font size could initially be set as the user-defined minimum font size
    base_font_size <- min_font_size

    scaling_factor_col_base <- 25 # Remains the same for column adjustments

    if (num_rows > 100) {
        # Increase the aggressiveness of the scaling for datasets with more than 100 rows
        scaling_factor_row_base <- 5; # More aggressive scaling for rows
    } else {
        scaling_factor_row_base <- 30; # Less aggressive scaling for smaller datasets
    }


    adjusted_scaling_factor_col <- base_font_size / (num_columns / scaling_factor_col_base)


    # Use the non-linearly adjusted scaling factors to determine font sizes
    if (num_rows > 200) {
        # For large numbers of rows, adjust the formula to reduce the font size more significantly
        adjusted_font_size_row <- 4
    }else if (num_rows > 100) {
        # For large numbers of rows, adjust the formula to reduce the font size more significantly
        adjusted_font_size_row <- max(min_font_size, (base_font_size - sqrt(num_rows) / scaling_factor_row_base) / 2)
    } else {
        # For smaller datasets, use a less aggressive adjustment
        adjusted_font_size_row <- max(min_font_size, base_font_size - sqrt(num_rows) / scaling_factor_row_base)
    }
    adjusted_font_size_col <- max(min_font_size, base_font_size - num_columns / adjusted_scaling_factor_col)
    adjusted_font_size_general <- min(adjusted_font_size_row, adjusted_font_size_col)

    # Ensure the adjusted font size is within the user-defined limits
    adjusted_font_size_general = max(adjusted_font_size_general, min_font_size)
    adjusted_font_size_general = min(adjusted_font_size_general, max_font_size)

    input_args <- c(list(data=input_data, 
						fileHeader=NULL,

						selectedColumns=ann_cols,
						selectedRows=selectedRows,

						removeNA=TRUE,

						scale=heatmapScale,

						displayNumbers=FALSE,
						displayLegend=TRUE,
						displayColnames=FALSE,
						displayRownames=TRUE,

						plotWidth=settings$plot_size,
						plotRatio=settings$aspect_ratio,

						clustDistance="euclidean",
						clustLinkage=settings$datasetAnalysisClustLinkage, 
						clustOrdering=settings$datasetAnalysisClustOrdering,

						fontSizeGeneral = adjusted_font_size_general,
						fontSizeRow = adjusted_font_size_row,
						fontSizeCol = adjusted_font_size_col,
						fontSizeNumbers = max(adjusted_font_size_general - 2, 3),  # Ensure numbers are slightly smaller for clarity

						settings=settings,

						plotClustered = plotClustered,
						orederingColumn = sort_col))


    clustering_out <- FALSE
    clustering_out_status <- FALSE

    process.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            clustering_out <- R.utils::withTimeout(do.call(plot.heatmap, input_args), elapsed = 300, cpu = Inf, onTimeout = "error")
        ),
        error = function(e) { return(e) }
    )
    if (!inherits(process.execution, "error") && !inherits(clustering_out, "try-error") && !is.null(clustering_out)) {
        clustering_out_status <- TRUE
    } else {
        if (inherits(clustering_out, "try-error")) {
            message <- base::geterrmessage()
            process.execution$message <- message
        }
        clustering_out <- process.execution$message
    }

    if (isTRUE(clustering_out_status)) {
        tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
        if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
        on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
        grid::grid.newpage()
        grid::grid.draw(clustering_out$gtable)
        grDevices::dev.off()
        return(tmp_path)
    } else {
        print("===> Error while processing:")
        print(clustering_out)
        return(FALSE)
    }
}


remove_outliers <- function(dataset, settings) {
    if (exists("remove_outliers_safe", mode = "function")) {
        return(remove_outliers_safe(dataset, settings))
    }
    if(isTRUE(settings$datasetAnalysisRemoveOutliersDownstream)) {
        if("pandora_cluster" %in% names(dataset)) {
            cl_chr <- as.character(dataset$pandora_cluster)
            non_out <- !is.na(cl_chr) & cl_chr != "100"
            if(any(cl_chr == "100", na.rm = TRUE) && sum(non_out) >= 2L) {
                dataset <- dataset[non_out, , drop = FALSE]
            }
        }
    }
    return(dataset)
}



#' Find Optimal Resolution for Louvain Clustering
#'
#' This function iterates over a range of resolution values to find the optimal resolution for 
#' Louvain clustering, balancing the number of clusters and modularity. It aims to identify a 
#' resolution that results in a reasonable number of clusters while maintaining a high modularity score.
#'
#' @param graph An \code{igraph} object representing the graph to be clustered.
#' @param start_resolution Numeric. The starting resolution for the Louvain algorithm. Default is 0.1.
#' @param end_resolution Numeric. The maximum resolution to test. Default is 10.
#' @param resolution_increment Numeric. The increment to adjust the resolution at each step. Default is 0.1.
#' @param min_modularity Numeric. The minimum acceptable modularity for valid clusterings. Default is 0.3.
#' @param target_clusters_range Numeric vector of length 2. Specifies the acceptable range for the number of clusters (inclusive). Default is \code{c(3, 6)}.
#'
#' @return A list containing:
#' \item{selected}{A list with the optimal resolution, best modularity, and number of clusters.}
#' \item{frequent_clusters_results}{A data frame containing results for resolutions that yielded the most frequent number of clusters.}
#' \item{all_results}{A data frame with the resolution, number of clusters, and modularity for all tested resolutions.}
#'
#' @details
#' The function performs Louvain clustering at different resolutions, starting from \code{start_resolution} and 
#' ending at \code{end_resolution}, incrementing by \code{resolution_increment} at each step. At each resolution, 
#' the function calculates the number of clusters and modularity. The results are filtered to select those 
#' where modularity exceeds \code{min_modularity} and the number of clusters falls within the specified range 
#' \code{target_clusters_range}. The optimal resolution is chosen based on the most frequent number of clusters and 
#' the median resolution that satisfies these criteria.
find_optimal_resolution <- function(graph, 
    start_resolution = 0.1, 
    end_resolution = 10, 
    resolution_increment = 0.1, 
    min_modularity = 0.3, 
    target_clusters_range = c(3, 6)) {
    results <- data.frame(
        resolution = numeric(),
        num_clusters = integer(),
        modularity = numeric(),
        stringsAsFactors = FALSE
    )
    
    res <- start_resolution
    
    # Iterate over resolutions from start_resolution to end_resolution
    while (res <= end_resolution) {
        lc <- igraph::cluster_louvain(graph, resolution = res)  # Perform Louvain clustering
        modularity_value <- igraph::modularity(lc)  # Calculate modularity
        num_clusters <- length(unique(igraph::membership(lc)))  # Get the number of clusters

        # Skip clusterings that are not within the target_clusters_range
        if (num_clusters < target_clusters_range[1] || num_clusters > target_clusters_range[2]) {
            res <- res + resolution_increment
            next
        }
        # Collect the results into a dataframe
        results <- rbind(results, data.frame(resolution = res, num_clusters = num_clusters, modularity = modularity_value))
        
        # Increment resolution by 0.1 for the next iteration
        res <- res + resolution_increment
    }
    
    # Filter results for modularity above threshold and number of clusters within the target range
    valid_results <- results[results$modularity >= min_modularity &
                               results$num_clusters >= target_clusters_range[1] &
                               results$num_clusters <= target_clusters_range[2], ]
    
    if (nrow(valid_results) == 0) {
        message("===> INFO: No valid resolutions found")
        return(NULL)
    }
    
    # Find the most frequent number of clusters
    most_frequent_clusters <- as.numeric(names(sort(table(valid_results$num_clusters), decreasing = TRUE)[1]))
    
    # Subset the results where the number of clusters matches the most frequent one
    frequent_clusters_results <- valid_results[valid_results$num_clusters == most_frequent_clusters, ]
    
    # Find the median resolution from the frequent clusters subset
    median_resolution <- median(frequent_clusters_results$resolution)
    
    # Get the row with the median resolution
    best_row <- frequent_clusters_results[which.min(abs(frequent_clusters_results$resolution - median_resolution)), ]
    
    # Output the selected clustering result
    message(paste0("===> INFO: Selected resolution: ", best_row$resolution, 
                   " Modularity: ", best_row$modularity, 
                   " Clusters: ", best_row$num_clusters))

    return(list(
            selected = list(optimal_resolution = best_row$resolution, 
                best_modularity = best_row$modularity, 
                best_clusters = best_row$num_clusters),
            frequent_clusters_results = frequent_clusters_results,
            all_results = results
        ))
}

#' Automated Machine Learning Model Building
#'
#' This function automates the process of building machine learning models using the caret package. 
#' It supports both binary and multi-class classification and allows users to specify a list of 
#' machine learning algorithms to be trained on the dataset. The function splits the dataset into 
#' training and testing sets, applies preprocessing steps, and trains models using cross-validation.
#' It computes relevant performance metrics such as confusion matrix, AUROC (for binary classification), 
#' and prAUC (for binary classification).
#'
#' @param dataset_ml A data frame containing the dataset for training. All columns except the outcome 
#'   column should contain the features.
#' @param settings A list containing the following parameters:
#'   \itemize{
#'     \item{\code{outcome}}: A string specifying the name of the outcome column in \code{dataset_ml}. Defaults to "immunaut" if not provided.
#'     \item{\code{excludedColumns}}: A vector of column names to be excluded from the training data. Defaults to \code{NULL}.
#'     \item{\code{preProcessDataset}}: A vector of preprocessing steps to be applied (e.g., \code{c("center", "scale", "medianImpute")}). Defaults to \code{NULL}.
#'     \item{\code{selectedPartitionSplit}}: A numeric value specifying the proportion of data to be used for training. Must be between 0 and 1. Defaults to 0.7.
#'     \item{\code{selectedPackages}}: A character vector specifying the machine learning algorithms to be used for training (e.g., \code{"nb"}, \code{"rpart"}). Defaults to \code{c("nb", "rpart")}.
#'   }
#'
#' @details
#' The function performs preprocessing (e.g., centering, scaling, and imputation of missing values) on the dataset based on the provided settings. 
#' It splits the data into training and testing sets using the specified partition, trains models using cross-validation, and computes performance metrics.
#' 
#' For binary classification problems, the function calculates AUROC and prAUC. For multi-class classification, it calculates macro-averaged AUROC, though prAUC is not used.
#' 
#' The function returns a list of trained models along with their performance metrics, including confusion matrix, variable importance, and post-resample metrics.
#'
#' @return A list where each element corresponds to a trained model for one of the algorithms specified in 
#'   \code{settings$selectedPackages}. Each element contains:
#'   \itemize{
#'     \item{\code{info}}: General information about the model, including resampling indices, problem type, 
#'         and outcome mapping.
#'     \item{\code{training}}: The trained model object and variable importance.
#'     \item{\code{predictions}}: Predictions on the test set, including probabilities, confusion matrix, 
#'         post-resample statistics, AUROC (for binary classification), and prAUC (for binary classification).
#'   }
#'
#' @importFrom caret train createDataPartition trainControl confusionMatrix varImp postResample
#' @importFrom pROC roc auc
#' @importFrom PRROC pr.curve
#' @importFrom stats as.formula
#' @importFrom R.utils withTimeout
#' @importFrom parallel detectCores makePSOCKcluster stopCluster
#' @importFrom doParallel registerDoParallel
#'
#' @examples
#' \dontrun{
#' dataset <- read.csv("fc_wo_noise.csv", header = TRUE, row.names = 1)
#' 
#' # Generate a file header for the dataset to use in downstream analysis
#' file_header <- generate_file_header(dataset)
#' 
#' settings <- list(
#'     fileHeader = file_header,
#'     # Columns selected for analysis
#'     selectedColumns = c("ExampleColumn1", "ExampleColumn2"), 
#'     clusterType = "Louvain",
#'     removeNA = TRUE,
#'     preProcessDataset = c("scale", "center", "medianImpute", "corr", "zv", "nzv"),
#'     target_clusters_range = c(3,4),
#'     resolution_increments = c(0.01, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5),
#'     min_modularities = c(0.4, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9),
#'     pickBestClusterMethod = "Modularity",
#'     seed = 1337
#' )
#' 
#' result <- immunaut(dataset, settings)
#' dataset_ml <- result$dataset$original
#' dataset_ml$pandora_cluster <- tsne_clust[[i]]$info.norm$pandora_cluster
#' dataset_ml <- dplyr::rename(dataset_ml, immunaut = pandora_cluster)
#' dataset_ml <- dataset_ml[, c("immunaut", setdiff(names(dataset_ml), "immunaut"))]
#' settings_ml <- list(
#'     excludedColumns = c("ExampleColumn0"),
#'     preProcessDataset = c("scale", "center", "medianImpute", "corr", "zv", "nzv"),
#'     selectedPartitionSplit = split,  # Use the current partition split
#'     selectedPackages = c("rf", "RRF", "RRFglobal", "rpart2", "c5.0", "sparseLDA", 
#'     "gcvEarth", "cforest", "gaussPRPoly", "monmlp", "slda", "spls"),
#'     trainingTimeout = 180  # Timeout 3 minutes
#' )
#' ml_results <- auto_simon_ml(dataset_ml, settings_ml)
#' }
#'
#' @export
auto_simon_ml <- function(dataset_ml, settings, manage_cluster = TRUE) {
    if (is_var_empty(settings$seed) == TRUE || !is.numeric(settings$seed)) {
        settings$seed <- 1337
    }
    set.seed(settings$seed)

    if (is_var_empty(settings$outcome) == TRUE) {
        settings$outcome <- "immunaut"
    }
    settings$outcome <- as.character(settings$outcome)[1L]
    if (is.na(settings$outcome) || !grepl("^[A-Za-z0-9_.]+$", settings$outcome)) {
        stop("Invalid outcome column identifier.")
    }

    if (is_var_empty(settings$selectedColumnsSIMON) == TRUE) {
        settings$selectedColumnsSIMON <- NULL
    }

    if (is_var_empty(settings$excludedColumns) == TRUE) {
        settings$excludedColumns <- NULL
    }

    raw_tt <- suppressWarnings(as.numeric(if (is_var_empty(settings$trainingTimeout)) 120 else settings$trainingTimeout)[1L])
    settings$trainingTimeout <- if (is.na(raw_tt) || !is.finite(raw_tt) || raw_tt <= 0) 120 else min(120, max(5, raw_tt))

    if (is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)) {
        settings$preProcessDataset <- NULL
    }
    if (is_var_empty(settings$selectedPartitionSplit) == TRUE) {
        settings$selectedPartitionSplit <- 0.7
    }
    if (is_var_empty(settings$selectedPackages) == TRUE) {
        settings$selectedPackages <- c("naive_bayes", "rpart")
    }
    pkgs_clean <- unique(trimws(as.character(unlist(settings$selectedPackages))))
    pkgs_clean <- pkgs_clean[!is.na(pkgs_clean) & grepl("^[A-Za-z0-9._-]+$", pkgs_clean)]
    settings$selectedPackages <- utils::head(pkgs_clean, 12L)
    
    ## If the outcome column is not found, return an error
    if (!settings$outcome %in% colnames(dataset_ml)) {
        stop(paste(
            "Outcome column",
            settings$outcome,
            "not found in the dataset."
        ))
    }
    ## Retain selected columns if specified
    if (!is.null(settings$selectedColumnsSIMON)) {
        keep_simon <- intersect(unique(c(settings$outcome, settings$selectedColumnsSIMON)), colnames(dataset_ml))
        message(paste("Selected columns (selectedColumnsSIMON): ", paste(keep_simon, collapse = ", ")))
        dataset_ml <- dataset_ml[, keep_simon, drop = FALSE]
    }

    ## Exclude columns from the dataset if specified
    if (!is.null(settings$excludedColumns)) {
        excl_cols <- setdiff(settings$excludedColumns, settings$outcome)
        message(paste("Excluding columns: ", paste(excl_cols, collapse = ", ")))
        dataset_ml <- dataset_ml[, !(colnames(dataset_ml) %in% excl_cols), drop = FALSE]
    }
    
    ## If no packages are selected, return an error
    if (length(settings$selectedPackages) == 0L) {
        stop("No machine learning packages selected for training.")
    }
    
    ## If the selected partition split is invalid, return an error
    if (settings$selectedPartitionSplit <= 0 ||
        settings$selectedPartitionSplit >= 1) {
        stop("Invalid partition split value. Please choose a value between 0 and 1.")
    }

    # Drop rows with missing outcome and coerce non-outcome predictors to numeric (dataset_aligned uses retype = FALSE)
    dataset_ml <- dataset_ml[!is.na(dataset_ml[[settings$outcome]]), , drop = FALSE]
    for (pcol in setdiff(colnames(dataset_ml), settings$outcome)) {
        if (!is.numeric(dataset_ml[[pcol]])) {
            dataset_ml[[pcol]] <- suppressWarnings(as.numeric(as.character(dataset_ml[[pcol]])))
        }
    }

    # Encode outcome to factor with syntactically valid R level names AND write back to dataset_ml
    outcome_col <- factor(as.character(dataset_ml[[settings$outcome]]))
    levels(outcome_col) <- make.names(levels(outcome_col), unique = TRUE)
    dataset_ml[[settings$outcome]] <- outcome_col

    if (nlevels(outcome_col) < 2L) {
        stop("Outcome column must contain at least 2 distinct classes for classification.")
    }

    message(paste0("===> INFO: Unique outcome levels: ", paste(levels(dataset_ml[[settings$outcome]]), collapse = ", ")))
    
    # Split BEFORE any preprocessing so test statistics never leak into training or CV folds
    trainIndex <- caret::createDataPartition(
        outcome_col,
        p = settings$selectedPartitionSplit,
        list = FALSE
    )
    trainData <- dataset_ml[trainIndex, , drop = FALSE]
    testData <- dataset_ml[-trainIndex, , drop = FALSE]

    # Drop predictors that are 100%-NA in training (and apply identical removal to testing)
    pred_cols <- setdiff(colnames(trainData), settings$outcome)
    non_all_na <- vapply(trainData[, pred_cols, drop = FALSE], function(col) !all(is.na(col)), logical(1))
    keep_preds <- pred_cols[non_all_na]
    trainData <- trainData[, c(settings$outcome, keep_preds), drop = FALSE]
    testData <- testData[, c(settings$outcome, keep_preds), drop = FALSE]

    # Align outcome factor levels on both splits
    train_levels <- levels(outcome_col)
    trainData[[settings$outcome]] <- factor(as.character(trainData[[settings$outcome]]), levels = train_levels)
    testData[[settings$outcome]] <- factor(as.character(testData[[settings$outcome]]), levels = train_levels)

    # Determine leak-free preProcess vector to pass directly inside caret::train() (no double center/scale)
    if (!is.null(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
        pp_methods <- as.character(settings$preProcessDataset)
    } else if (anyNA(trainData[, keep_preds, drop = FALSE]) || anyNA(testData[, keep_preds, drop = FALSE])) {
        message("No preprocessing steps specified, but missing values detected. Using leak-free fold-wise medianImpute + center + scale.")
        pp_methods <- c("medianImpute", "center", "scale")
    } else {
        pp_methods <- c("center", "scale")
    }
    if (exists("normalizePreProcessMethods", mode = "function")) {
        pp_methods <- normalizePreProcessMethods(pp_methods)
    }
    if (any(c("scale", "pca", "ica") %in% pp_methods) && !any(c("zv", "nzv") %in% pp_methods)) {
        pp_methods <- c("zv", pp_methods)
    }
    pp_split <- if (exists("splitPreProcessMethods", mode = "function")) {
        splitPreProcessMethods(pp_methods)
    } else {
        list(all = pp_methods, assay_all = character(0), caret_all = pp_methods)
    }

    message(paste0("===> INFO: Dataset columns for training: ", paste(colnames(trainData), collapse = ", ")))
    
    # Determine if the problem is binary or multi-class classification
    is_binary_classification <- length(train_levels) == 2L
    message(paste("===> INFO: Problem type:", if (is_binary_classification) "Binary Classification" else "Multi-Class Classification"))

    # Cap CV folds to smallest class size in training
    cls_counts_tr <- table(trainData[[settings$outcome]])
    min_cls_tr <- min(cls_counts_tr[cls_counts_tr > 0])
    cv_folds <- max(2L, min(5L, as.integer(min_cls_tr)))

    old_rng_threads <- options(ranger.num.threads = 1L)
    on.exit(options(old_rng_threads), add = TRUE)

    if (isTRUE(manage_cluster)) {
        detected_cores <- parallel::detectCores(logical = TRUE)
        if (is.na(detected_cores) || detected_cores < 2L) detected_cores <- 2L
        max_allowed <- if (exists("pandora_max_psock_cores", mode = "function")) {
            pandora_max_psock_cores()
        } else {
            env_mc <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = ""))[1L])
            if (!is.na(env_mc) && env_mc >= 1L) min(env_mc, 2L) else 2L
        }
        worker_cores <- min(max(1L, detected_cores - 1L), max_allowed)

        cl <- NULL
        if (worker_cores > 1L) {
            cl <- tryCatch(parallel::makePSOCKcluster(worker_cores), error = function(e) NULL)
            if (!is.null(cl)) {
                try(parallel::clusterEvalQ(cl, {
                    Sys.setenv(
                        OMP_NUM_THREADS = "1",
                        OPENBLAS_NUM_THREADS = "1",
                        MKL_NUM_THREADS = "1",
                        R_DATATABLE_NUM_THREADS = "1"
                    )
                    if (requireNamespace("data.table", quietly = TRUE)) {
                        try(data.table::setDTthreads(1L), silent = TRUE)
                    }
                    options(
                        ranger.num.threads = 1L,
                        device = function(...) {
                            dots <- list(...)
                            dots$file <- NULL
                            do.call(grDevices::pdf, c(list(file = NULL), dots))
                        }
                    )
                    NULL
                }), silent = TRUE)
                doParallel::registerDoParallel(cl)
            }
        }
        on.exit({
            if (!is.null(cl)) {
                try(parallel::stopCluster(cl), silent = TRUE)
            }
            try(foreach::registerDoSEQ(), silent = TRUE)
        }, add = TRUE)
    }

    model_list <- list()
    train_metric <- if (is_binary_classification) "ROC" else "AUC"
    if (!grepl("^[A-Za-z0-9_.]+$", settings$outcome) || !(settings$outcome %in% colnames(dataset_ml))) {
        stop("Invalid outcome column identifier for model training formula.")
    }
    train_formula <- stats::as.formula(bquote(.(as.name(settings$outcome)) ~ .), env = environment())

    # Iterate through each model in selectedPackages for training and evaluation
    for (model_name in settings$selectedPackages) {
        message(paste("===> INFO: Training model:", model_name))
        
        tryCatch({
            R.utils::withTimeout({
                train_control <- caret::trainControl(
                    method = "cv",
                    number = cv_folds,
                    savePredictions = "final",
                    classProbs = TRUE,
                    summaryFunction = if (is_binary_classification)
                        caret::twoClassSummary
                    else
                        caret::multiClassSummary
                )

                extra_train_args <- list()
                if (identical(model_name, "ranger")) {
                    extra_train_args$num.threads <- 1L
                } else if (grepl("^xgb", model_name)) {
                    extra_train_args$nthread <- 1L
                }

                use_wrapped <- length(pp_split$assay_all) > 0L && exists("pandoraCaretWrap", mode = "function")
                if (use_wrapped) {
                    orig_info <- tryCatch(caret::getModelInfo(model_name, regex = FALSE)[[1L]], error = function(e) NULL)
                    if (!is.null(orig_info)) {
                        wrapped_spec <- pandoraCaretWrap(orig_info, pp_split)
                        trained_model <- do.call(caret::train, c(list(
                            train_formula,
                            data = trainData,
                            method = wrapped_spec,
                            trControl = train_control,
                            metric = train_metric,
                            preProcess = NULL,
                            na.action = stats::na.pass
                        ), extra_train_args))
                    } else {
                        trained_model <- do.call(caret::train, c(list(
                            train_formula,
                            data = trainData,
                            method = model_name,
                            trControl = train_control,
                            metric = train_metric,
                            preProcess = pp_split$caret_all,
                            na.action = stats::na.pass
                        ), extra_train_args))
                    }
                } else {
                    trained_model <- do.call(caret::train, c(list(
                        train_formula,
                        data = trainData,
                        method = model_name,
                        trControl = train_control,
                        metric = train_metric,
                        preProcess = pp_split$caret_all,
                        na.action = stats::na.pass
                    ), extra_train_args))
                }
                
                predictions <- predict(trained_model, newdata = testData, na.action = stats::na.pass)
                predictions <- factor(as.character(predictions), levels = train_levels)
                probabilities <- predict(trained_model, newdata = testData, type = "prob", na.action = stats::na.pass)
                
                confusion_matrix <- caret::confusionMatrix(predictions, testData[[settings$outcome]])
                post_resample_metrics <- caret::postResample(predictions, testData[[settings$outcome]])
                
                auroc <- NA_real_
                prAUC <- NA_real_
                weighted_auroc <- NA_real_
                macro_f1 <- NA_real_
                test_obs_chr <- as.character(testData[[settings$outcome]])
                
                if (is_binary_classification) {
                    pos_cls <- train_levels[2]
                    bin_obs <- as.integer(test_obs_chr == pos_cls)
                    pos_prob <- as.numeric(probabilities[, pos_cls])
                    valid <- !is.na(bin_obs) & is.finite(pos_prob)
                    if (length(unique(bin_obs[valid])) == 2L) {
                        roc_curve <- pROC::roc(
                            response = bin_obs[valid],
                            predictor = pos_prob[valid],
                            levels = c(0L, 1L),
                            direction = "<",
                            quiet = TRUE
                        )
                        auroc <- as.numeric(pROC::auc(roc_curve))
                        pr_obj <- tryCatch(
                            PRROC::pr.curve(
                                scores.class0 = pos_prob[valid],
                                weights.class0 = bin_obs[valid] == 1L
                            ),
                            error = function(e) NULL
                        )
                        if (!is.null(pr_obj)) prAUC <- as.numeric(pr_obj$auc.integral)
                    }
                } else {
                    # One-vs-Rest AUROC per class with explicit levels = c(0, 1) and direction = "<"
                    class_aucs <- vapply(train_levels, function(cls) {
                        if (!(cls %in% colnames(probabilities))) return(NA_real_)
                        bin_obs <- as.integer(test_obs_chr == cls)
                        cls_prob <- as.numeric(probabilities[, cls])
                        valid <- !is.na(bin_obs) & is.finite(cls_prob)
                        if (length(unique(bin_obs[valid])) < 2L) return(NA_real_)
                        rc <- tryCatch(
                            pROC::roc(response = bin_obs[valid], predictor = cls_prob[valid], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                            error = function(e) NULL
                        )
                        if (is.null(rc)) NA_real_ else as.numeric(pROC::auc(rc))
                    }, numeric(1))

                    auroc <- if (any(is.finite(class_aucs))) mean(class_aucs, na.rm = TRUE) else NA_real_

                    # Support-weighted AUROC across classes with finite AUC
                    class_counts <- vapply(train_levels, function(cls) sum(test_obs_chr == cls, na.rm = TRUE), numeric(1))
                    valid_auc <- is.finite(class_aucs) & class_counts > 0
                    if (any(valid_auc)) {
                        weighted_auroc <- sum(class_aucs[valid_auc] * class_counts[valid_auc]) / sum(class_counts[valid_auc])
                    }

                    # Macro-averaged F1 across classes from confusionMatrix(..., mode = "prec_recall")$byClass[, "F1"]
                    cm_pr <- tryCatch(
                        caret::confusionMatrix(predictions, testData[[settings$outcome]], mode = "prec_recall"),
                        error = function(e) NULL
                    )
                    if (!is.null(cm_pr) && !is.null(cm_pr$byClass)) {
                        if (is.matrix(cm_pr$byClass) && "F1" %in% colnames(cm_pr$byClass)) {
                            f1_vals <- as.numeric(cm_pr$byClass[, "F1"])
                            if (any(is.finite(f1_vals))) macro_f1 <- mean(f1_vals, na.rm = TRUE)
                        } else if (is.numeric(cm_pr$byClass) && "F1" %in% names(cm_pr$byClass)) {
                            macro_f1 <- as.numeric(cm_pr$byClass["F1"])
                        }
                    }
                }

                vi_obj <- tryCatch(caret::varImp(trained_model), error = function(e) NULL)
                
                model_list[[model_name]] <- list(
                    info = list(
                        resampleID = trainIndex,
                        problemType = if (is_binary_classification) "Binary Classification" else "Multi-Class Classification",
                        data = trainData,
                        outcome = settings$outcome,
                        outcome_mapping = train_levels
                    ),
                    training = list(
                        raw = trained_model,
                        varImportance = vi_obj
                    ),
                    predictions = list(
                        raw = predictions,
                        processed = probabilities,
                        prAUC = prAUC,
                        AUROC = auroc,
                        weightedAUROC = if (!is_binary_classification) weighted_auroc else NA_real_,
                        macroF1 = if (!is_binary_classification) macro_f1 else NA_real_,
                        postResample = post_resample_metrics,
                        confusionMatrix = confusion_matrix
                    )
                )
                
                message(paste("===> INFO: Finished training model:", model_name))
            }, elapsed = settings$trainingTimeout, cpu = Inf)
        }, TimeoutException = function(ex) {
            message(paste("===> ERROR: Model training for", model_name, "timed out."))
        }, error = function(e) {
            message(paste("===> ERROR: Failed to train model:", model_name, "Error message:", conditionMessage(e)))
        })
    }

    return(list(models = model_list, dataset = dataset_ml, trainData = trainData, testData = testData, is_binary_classification = is_binary_classification))
}

#' Select the Best Clustering Based on Weighted Scores: AUROC, Modularity, and Silhouette
#'
#' This function selects the optimal clustering configuration from a list of `t-SNE` clustering results
#' by evaluating each configuration's AUROC, modularity, and silhouette scores. These scores are combined
#' using a weighted average, allowing for a more comprehensive assessment of each configuration's relevance.
#'
#' @param dataset A data frame representing the original dataset, where each observation will be assigned cluster labels
#'                from each clustering configuration in \code{tsne_clust}.
#' @param tsne_clust A list of clustering results from different t-SNE configurations, with each element containing 
#'                   \code{pandora_cluster} assignments and clustering information.
#' @param tsne_calc An object containing t-SNE results on \code{dataset}.
#' @param settings A list of settings for machine learning model training and scoring, including:
#' \describe{
#'   \item{excludedColumns}{A character vector of columns to exclude from the analysis.}
#'   \item{preProcessDataset}{A character vector of preprocessing steps (e.g., scaling, centering).}
#'   \item{selectedPartitionSplit}{Numeric; the partition split ratio for train/test splits.}
#'   \item{selectedPackages}{Character vector of machine learning models to train.}
#'   \item{trainingTimeout}{Numeric; time limit (in seconds) for training each model.}
#'   \item{weights}{A list of weights for scoring criteria: \code{weights$AUROC}, \code{weights$modularity}, 
#'   and \code{weights$silhouette} (default is 0.4, 0.3, and 0.3 respectively).}
#' }
#'
#' @details
#' For each clustering configuration in \code{tsne_clust}, this function:
#' \enumerate{
#'   \item Assigns cluster labels to the dataset.
#'   \item Trains machine learning models specified in \code{settings} on the dataset with cluster labels.
#'   \item Evaluates each model based on AUROC, modularity, and silhouette scores.
#'   \item Selects the clustering configuration with the highest weighted average score as the best clustering result.
#' }
#'
#' @return A list containing the best clustering configuration (with the highest weighted score) and its associated information.
#'
#' @import dplyr
#' 
#' @keywords internal
pick_best_cluster_simon <- function(dataset, tsne_clust, tsne_calc, settings) {
    if (length(tsne_clust) == 0) {
        stop("The tsne_clust list is empty.")
    }

    # Initialize arrays for holding each metric
    all_aurocs <- numeric(length(tsne_clust))
    all_modularities <- numeric(length(tsne_clust))
    all_silhouettes <- numeric(length(tsne_clust))

    # Hoist a single shared PSOCK cluster across all candidate Louvain clusterings
    detected_cores <- parallel::detectCores(logical = TRUE)
    if (is.na(detected_cores) || detected_cores < 2L) detected_cores <- 2L
    max_allowed <- if (exists("pandora_max_psock_cores", mode = "function")) {
        pandora_max_psock_cores()
    } else {
        env_mc <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = ""))[1L])
        if (!is.na(env_mc) && env_mc >= 1L) min(env_mc, 2L) else 2L
    }
    worker_cores <- min(max(1L, detected_cores - 1L), max_allowed)
    shared_cl <- NULL
    if (worker_cores > 1L) {
        shared_cl <- tryCatch(parallel::makePSOCKcluster(worker_cores), error = function(e) NULL)
        if (!is.null(shared_cl)) {
            try(parallel::clusterEvalQ(shared_cl, {
                Sys.setenv(
                    OMP_NUM_THREADS = "1",
                    OPENBLAS_NUM_THREADS = "1",
                    MKL_NUM_THREADS = "1",
                    R_DATATABLE_NUM_THREADS = "1"
                )
                if (requireNamespace("data.table", quietly = TRUE)) {
                    try(data.table::setDTthreads(1L), silent = TRUE)
                }
                options(
                    ranger.num.threads = 1L,
                    device = function(...) {
                        dots <- list(...)
                        dots$file <- NULL
                        do.call(grDevices::pdf, c(list(file = NULL), dots))
                    }
                )
                NULL
            }), silent = TRUE)
            doParallel::registerDoParallel(shared_cl)
        }
    }
    on.exit({
        if (!is.null(shared_cl)) {
            try(parallel::stopCluster(shared_cl), silent = TRUE)
        }
        try(foreach::registerDoSEQ(), silent = TRUE)
    }, add = TRUE)

    # Gather AUROC, modularity, and silhouette for all clusters
    for (i in seq_along(tsne_clust)) {
        dataset_ml <- dataset
        dataset_ml$pandora_cluster <- tsne_clust[[i]]$info.norm$pandora_cluster
        dataset_ml <- dplyr::rename(dataset_ml, immunaut = pandora_cluster)
        dataset_ml <- dataset_ml[, c("immunaut", setdiff(names(dataset_ml), "immunaut"))]

        # Train models on current cluster configuration and calculate average AUROC
        settings$outcome <- "immunaut"
        ml_results <- auto_simon_ml(dataset_ml, settings, manage_cluster = FALSE)
        model_auroc_table <- data.frame(Model = character(), AUROC = numeric(), stringsAsFactors = FALSE)

        for (model_name in names(ml_results$models)) {
            auroc_value <- if (ml_results$is_binary_classification) {
                ml_results$models[[model_name]][["predictions"]][["AUROC"]]
            } else {
                if (!is.na(ml_results$models[[model_name]][["predictions"]][["weightedAUROC"]])) {
                    ml_results$models[[model_name]][["predictions"]][["weightedAUROC"]]
                } else {
                    ml_results$models[[model_name]][["predictions"]][["AUROC"]]
                }
            }
            if (!is.na(auroc_value)) {
                model_auroc_table <- rbind(model_auroc_table, data.frame(Model = model_name, AUROC = auroc_value))
            }
        }

        # Calculate the average AUROC for the top 5 models (guard empty model_auroc_table)
        if (nrow(model_auroc_table) > 0L) {
            top_aucs <- utils::head(model_auroc_table[order(model_auroc_table$AUROC, decreasing = TRUE), "AUROC"], 5L)
            all_aurocs[i] <- mean(top_aucs, na.rm = TRUE)
        } else {
            all_aurocs[i] <- NA_real_
        }
        all_modularities[i] <- as.numeric(tsne_clust[[i]]$modularity)
        all_silhouettes[i] <- as.numeric(tsne_clust[[i]]$avg_silhouette_score)
    }

    # Only skip normalization if AUROC is the sole metric with weight > 0
    if (settings$weights$AUROC == 1 && settings$weights$modularity == 0 && settings$weights$silhouette == 0) {
        norm_aurocs <- all_aurocs
        norm_modularities <- all_modularities
        norm_silhouettes <- all_silhouettes
    } else {
        norm_aurocs <- normalize(all_aurocs)
        norm_modularities <- normalize(all_modularities)
        norm_silhouettes <- normalize(all_silhouettes)
    }

    best_score <- -Inf
    best_cluster <- NULL

    for (i in seq_along(tsne_clust)) {
        combined_score <- (settings$weights$AUROC * norm_aurocs[i]) + 
                          (settings$weights$modularity * norm_modularities[i]) + 
                          (settings$weights$silhouette * norm_silhouettes[i])

        message(paste("===> SIMON: Cluster", i,
                      " Clusters: ", tsne_clust[[i]]$num_clusters,
                      " MOD:", round(norm_modularities[i], 3),
                      " SILH:", round(norm_silhouettes[i], 3),
                      " AUROC:", round(norm_aurocs[i], 3),
                      " CS:", round(combined_score, 3)))

        if (is.finite(combined_score) && combined_score > best_score) {
            best_score <- combined_score
            best_cluster <- list(
                tsne_clust = tsne_clust[[i]],
                combined_score = combined_score,
                modularity = all_modularities[i],
                silhouette = all_silhouettes[i],
                auroc = all_aurocs[i]
            )
        }
    }

    if (is.null(best_cluster)) {
        print("===> ERROR: No valid clustering result found with non-missing values for AUROC, modularity, and silhouette. Selecting the first cluster as a fallback.")
        best_cluster <- list(
            tsne_clust = tsne_clust[[1]],
            combined_score = (settings$weights$AUROC * norm_aurocs[1]) + 
                             (settings$weights$modularity * norm_modularities[1]) + 
                             (settings$weights$silhouette * norm_silhouettes[1]),
            modularity = all_modularities[1],
            silhouette = all_silhouettes[1],
            auroc = all_aurocs[1]
        )
    }

    best_auc_display <- if (any(is.finite(best_cluster$auroc))) round(max(best_cluster$auroc, na.rm = TRUE), 3) else NA
    message(paste0(
        "===> INFO: Best clustering selected with combined score: ", 
        round(best_cluster$combined_score, 3),
        " | Clusters: ", best_cluster$tsne_clust$num_clusters, 
        " | MOD: ", round(best_cluster$tsne_clust$modularity, 3), 
        " | SIL: ", round(best_cluster$tsne_clust$avg_silhouette_score, 3),
        " | AUC: ", best_auc_display,
        "\n===> INFO: Weights settings: AUROC = ", settings$weights$AUROC, 
        ", Modularity = ", settings$weights$modularity, 
        ", Silhouette = ", settings$weights$silhouette
    ))

    return(best_cluster)
}


#' Pick Best Cluster by Modularity
#'
#' This function selects the best cluster from a list of clustering results
#' based on the highest modularity score.
#'
#' @param tsne_clust A list of clustering results where each element contains clustering information,
#' including the modularity score.
#'
#' @return Returns the clustering result with the highest modularity score.
#' 
#' @details The function iterates over a list of clustering results (`tsne_clust`) and 
#' selects the cluster with the highest modularity score. If no clusters are valid or 
#' the `tsne_clust` list is empty, the function will stop and return an error.
#' 
#'
#' @keywords internal
pick_best_cluster_modularity <- function(tsne_clust) {
    if (length(tsne_clust) == 0) {
        stop("The tsne_clust list is empty.")
    }
    
    best_modularity <- -Inf
    best_cluster <- NULL
    
    # Iterate through tsne_clust to find the cluster with the highest modularity
    for (i in seq_along(tsne_clust)) {
        modularity <- suppressWarnings(as.numeric(tsne_clust[[i]]$modularity))
        
        if (length(modularity) == 1L && is.finite(modularity) && modularity > best_modularity) {
            best_modularity <- modularity
            best_cluster <- tsne_clust[[i]]
        }
    }
    
    if (is.null(best_cluster)) {
        best_cluster <- tsne_clust[[1]]
        best_modularity <- best_cluster$modularity
    }
    
    message(paste("===> INFO: Best cluster selected with modularity: ", best_modularity, " Clusters: ", best_cluster$num_clusters))
    
    return(best_cluster)
}

#' Pick Best Cluster by Silhouette Score
#'
#' This function selects the best cluster from a list of clustering results
#' based on the highest average silhouette score.
#'
#' @param tsne_clust A list of clustering results where each element contains clustering information,
#' including the average silhouette score.
#'
#' @return Returns the clustering result with the highest average silhouette score.
#' 
#' @details The function iterates over a list of clustering results (`tsne_clust`) and 
#' selects the cluster with the highest average silhouette score. If no clusters are valid or 
#' the `tsne_clust` list is empty, the function will stop and return an error.
#' 
#'
#' @keywords internal
pick_best_cluster_silhouette <- function(tsne_clust) {
    if (length(tsne_clust) == 0) {
        stop("The tsne_clust list is empty.")
    }
    
    best_silhouette <- -Inf
    best_cluster <- NULL
    
    # Iterate through tsne_clust to find the cluster with the highest average silhouette score
    for (i in seq_along(tsne_clust)) {
        silhouette <- suppressWarnings(as.numeric(tsne_clust[[i]]$avg_silhouette_score))
        
        if (length(silhouette) == 1L && is.finite(silhouette) && silhouette > best_silhouette) {
            best_silhouette <- silhouette
            best_cluster <- tsne_clust[[i]]
        }
    }
    
    if (is.null(best_cluster)) {
        best_cluster <- tsne_clust[[1]]
        best_silhouette <- best_cluster$avg_silhouette_score
    }
    
    message(paste("Best cluster selected with silhouette score:", best_silhouette, " Clusters: ", best_cluster$num_clusters))
    return(best_cluster)
}

#' Pick the Best Clustering Result Based on Multiple Metrics
#'
#' This function evaluates multiple clustering results based on various metrics such as modularity, silhouette score, 
#' Davies-Bouldin Index (DBI), and Calinski-Harabasz Index (CH). It normalizes the scores across all metrics, 
#' calculates a combined score for each clustering result, and selects the best clustering result.
#'
#' @param tsne_clust A list of clustering results. Each result should contain metrics such as modularity, silhouette score, 
#' and cluster assignments for the dataset.
#' @param tsne_calc A list containing the t-SNE results. It includes the t-SNE coordinates of the dataset used for clustering.
#'
#' @return The clustering result with the highest combined score based on modularity, silhouette score, 
#' Davies-Bouldin Index (DBI), and Calinski-Harabasz Index (CH).
#'
#' @details 
#' The function computes four different metrics for each clustering result:
#' \itemize{
#'   \item Modularity: A measure of the quality of the division of the network into clusters.
#'   \item Silhouette score: A measure of how similar data points are to their own cluster compared to other clusters.
#'   \item Davies-Bouldin Index (DBI): A ratio of within-cluster distances to between-cluster distances, with lower values being better.
#'   \item Calinski-Harabasz Index (CH): The ratio of the sum of between-cluster dispersion to within-cluster dispersion, with higher values being better.
#' }
#' The scores for each metric are normalized between 0 and 1, and an overall score is calculated for each clustering result. The clustering result with the highest overall score is selected as the best.
#'
#' @importFrom clusterSim index.DB
#' @importFrom fpc cluster.stats
#' @importFrom dplyr filter
#' 
#'
#' @keywords internal
pick_best_cluster_overall <- function(tsne_clust, tsne_calc) {
    if (length(tsne_clust) == 0L) {
        stop("The tsne_clust list is empty.")
    }

    # Evaluate DBI and CH on numeric 2D t-SNE coordinates (never mixed-type info.norm)
    coords <- if (!is.null(tsne_calc$tsne.norm$Y)) {
        as.matrix(tsne_calc$tsne.norm$Y)
    } else if (!is.null(tsne_calc$info.norm) && all(c("tsne1", "tsne2") %in% names(tsne_calc$info.norm))) {
        as.matrix(tsne_calc$info.norm[, c("tsne1", "tsne2"), drop = FALSE])
    } else {
        stop("Numeric t-SNE coordinate matrix is missing.")
    }
    dist_mat <- stats::dist(coords)

    n_cand <- length(tsne_clust)
    mod_vec <- rep(NA_real_, n_cand)
    sil_vec <- rep(NA_real_, n_cand)
    dbi_vec <- rep(NA_real_, n_cand)
    ch_vec <- rep(NA_real_, n_cand)

    for (i in seq_len(n_cand)) {
        clust <- tsne_clust[[i]]
        m_val <- suppressWarnings(as.numeric(clust$modularity))
        s_val <- suppressWarnings(as.numeric(clust$avg_silhouette_score))
        mod_vec[i] <- if (length(m_val) == 1L && is.finite(m_val)) m_val else NA_real_
        sil_vec[i] <- if (length(s_val) == 1L && is.finite(s_val)) s_val else NA_real_

        cluster_labels <- as.integer(as.factor(clust$info.norm$pandora_cluster))
        if (length(unique(cluster_labels[!is.na(cluster_labels)])) >= 2L) {
            dbi_vec[i] <- tryCatch(
                compute_dbi_index(coords, cluster_labels),
                error = function(e) NA_real_
            )
            ch_vec[i] <- tryCatch(
                as.numeric(fpc::cluster.stats(d = dist_mat, clustering = cluster_labels)$ch),
                error = function(e) NA_real_
            )
        }
    }

    # Preserve original indices into tsne_clust so filtering never shifts the returned item
    valid_idx <- which(is.finite(mod_vec) & is.finite(sil_vec))
    if (length(valid_idx) == 0L) {
        valid_idx <- which(is.finite(mod_vec) | is.finite(sil_vec) | is.finite(dbi_vec) | is.finite(ch_vec))
    }
    if (length(valid_idx) == 0L) {
        warning("No valid clustering metrics found; returning first candidate.")
        return(tsne_clust[[1]])
    }

    message("Valid score list calculated: ", length(valid_idx), " valid results")

    # Normalize each metric VECTOR across all valid candidates (never scalars!)
    norm_mod <- normalize(mod_vec[valid_idx])
    norm_sil <- normalize(sil_vec[valid_idx])
    norm_dbi_inv <- 1 - normalize(dbi_vec[valid_idx])  # Lower DBI is better
    norm_ch <- normalize(ch_vec[valid_idx])

    score_mat <- cbind(norm_mod, norm_sil, norm_dbi_inv, norm_ch)
    combined_scores <- apply(score_mat, 1L, function(row_vals) {
        if (all(!is.finite(row_vals))) return(NA_real_)
        mean(row_vals[is.finite(row_vals)])
    })

    message("Combined scores: ", paste(round(combined_scores, 4), collapse = ", "))

    if (all(!is.finite(combined_scores))) {
        warning("No finite combined scores found; returning first valid candidate.")
        return(tsne_clust[[valid_idx[1]]])
    }

    best_pos <- which.max(combined_scores)
    return(tsne_clust[[valid_idx[best_pos]]])
}
