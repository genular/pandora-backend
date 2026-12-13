# Shared Endotype Clustering, Marker Differential & Heatmap Module for UMAP and t-SNE

if (!exists("splitPreProcessMethods", mode = "function") && file.exists("cron/functions/helpers.R")) {
    tryCatch(source("cron/functions/helpers.R"), error = function(e) NULL)
}
if (!exists("pandoraCaretWrap", mode = "function") && file.exists("cron/functions/caretPredict.R")) {
    tryCatch(source("cron/functions/caretPredict.R"), error = function(e) NULL)
}

editing_build_palette <- function(n, palette_name = "RdPu") {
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
    grDevices::colorRampPalette(base_colors)(n)
}

sort_cluster_labels_numeric <- function(cl_vec) {
    u <- unique(as.character(cl_vec))
    u <- u[!is.na(u)]
    if (length(u) <= 1L) return(u)
    num_v <- suppressWarnings(as.numeric(u))
    is_num <- is.finite(num_v)
    ord <- order(!is_num, ifelse(is_num, num_v, Inf), u)
    u[ord]
}

normalize_cluster_space <- function(raw_space, cluster_type = "Louvain", default_mode = "embedding_2d") {
    auto_val <- if (identical(default_mode, "auto_umap")) {
        if (identical(cluster_type, "Louvain")) "high_dim" else "embedding_2d"
    } else {
        default_mode
    }
    if (is.null(raw_space) || length(raw_space) == 0L || is.na(raw_space[1L])) {
        return(auto_val)
    }
    s <- tolower(trimws(as.character(raw_space)[1L]))
    if (!nzchar(s)) {
        return(auto_val)
    }
    if (s %in% c("embedding", "embedding_2d", "2d")) {
        return("embedding_2d")
    }
    if (s %in% c("high_dim", "high-dim", "pca", "feature", "features")) {
        return("high_dim")
    }
    auto_val
}

normalize_clustering_settings <- function(settings, default_space_mode = "embedding_2d", default_knn = 250L) {
    if (!is.list(settings)) settings <- list()

    if (is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)) {
        settings$preProcessDataset <- NULL
    } else {
        pp <- as.character(unlist(settings$preProcessDataset))
        pp <- pp[!is.na(pp) & nzchar(trimws(pp))]
        settings$preProcessDataset <- if (length(pp) > 0L) pp else NULL
    }

    if (is_var_empty(settings$clusterType) == TRUE) {
        settings$clusterType <- "Louvain"
    } else {
        ct <- as.character(settings$clusterType)[1L]
        if (!(ct %in% c("Louvain", "Hierarchical", "Mclust", "Density"))) ct <- "Louvain"
        settings$clusterType <- ct
    }

    settings$clusterSpace <- normalize_cluster_space(settings$clusterSpace, settings$clusterType, default_mode = default_space_mode)

    if (is_var_empty(settings$knn_clusters) == TRUE) {
        settings$knn_clusters <- as.integer(default_knn)
    } else {
        settings$knn_clusters <- suppressWarnings(as.integer(settings$knn_clusters)[1L])
        if (is.na(settings$knn_clusters)) settings$knn_clusters <- as.integer(default_knn)
        settings$knn_clusters <- max(2L, min(500L, settings$knn_clusters))
    }

    if (is_var_empty(settings$resolution_increments) == TRUE) {
        settings$resolution_increments <- c(0.05, 0.1, 0.2, 0.4)
    } else {
        ri <- suppressWarnings(as.numeric(unlist(settings$resolution_increments)))
        ri <- unique(ri[is.finite(ri) & ri >= 0.001 & ri <= 5.0])
        settings$resolution_increments <- if (length(ri) > 0L) utils::head(ri, 10L) else c(0.05, 0.1, 0.2, 0.4)
    }
    if (is_var_empty(settings$min_modularities) == TRUE) {
        settings$min_modularities <- c(0.4, 0.6, 0.8)
    } else {
        mm <- suppressWarnings(as.numeric(unlist(settings$min_modularities)))
        mm <- unique(mm[is.finite(mm) & mm >= 0 & mm <= 1])
        settings$min_modularities <- if (length(mm) > 0L) utils::head(mm, 8L) else c(0.4, 0.6, 0.8)
    }
    if (is_var_empty(settings$target_clusters_range) == TRUE) {
        settings$target_clusters_range <- c(3, 6)
    }
    if (is_var_empty(settings$pickBestClusterMethod) == TRUE) {
        settings$pickBestClusterMethod <- "Modularity"
    }
    if (is_var_empty(settings$selectedColumnsSIMON) == TRUE) {
        settings$selectedColumnsSIMON <- NULL
    }
    if (is_var_empty(settings$weights) == TRUE) {
        settings$weights <- list(AUROC = 0.5, modularity = 0.3, silhouette = 0.2)
    }
    if (is_var_empty(settings$selectedPackages) == TRUE) {
        settings$selectedPackages <- c("rf", "ranger", "rpart", "glmnet", "naive_bayes", "lda")
    } else {
        sp <- unique(trimws(as.character(unlist(settings$selectedPackages))))
        sp <- sp[!is.na(sp) & grepl("^[A-Za-z0-9._-]+$", sp)]
        settings$selectedPackages <- if (length(sp) > 0L) utils::head(sp, 12L) else c("naive_bayes", "rpart")
    }
    raw_tt_cl <- suppressWarnings(as.numeric(if (is_var_empty(settings$trainingTimeout)) 120 else settings$trainingTimeout)[1L])
    settings$trainingTimeout <- if (is.na(raw_tt_cl) || !is.finite(raw_tt_cl) || raw_tt_cl <= 0) 120 else min(120, max(5, raw_tt_cl))
    if (is_var_empty(settings$clustLinkage) == TRUE) {
        settings$clustLinkage <- "ward.D2"
    }
    if (is_var_empty(settings$clustGroups) == TRUE) {
        settings$clustGroups <- 9
    }
    if (is_var_empty(settings$distMethod) == TRUE) {
        settings$distMethod <- "euclidean"
    }
    if (is_var_empty(settings$minPtsAdjustmentFactor) == TRUE) {
        settings$minPtsAdjustmentFactor <- 1
    }
    if (is_var_empty(settings$epsQuantile) == TRUE) {
        settings$epsQuantile <- 0.9
    }
    if (is_var_empty(settings$assignOutliers) == TRUE) {
        settings$assignOutliers <- TRUE
    }
    if (is_var_empty(settings$excludeOutliers) == TRUE) {
        settings$excludeOutliers <- TRUE
    }
    if (is_var_empty(settings$legendPosition) == TRUE) {
        settings$legendPosition <- "right"
    }
    if (is_var_empty(settings$datasetAnalysisClustLinkage) == TRUE) {
        settings$datasetAnalysisClustLinkage <- "ward.D2"
    }
    if (is_var_empty(settings$datasetAnalysisType) == TRUE) {
        settings$datasetAnalysisType <- "heatmap"
    }
    if (is_var_empty(settings$datasetAnalysisGrouped) == TRUE) {
        settings$datasetAnalysisGrouped <- FALSE
    }
    if (is_var_empty(settings$datasetAnalysisRemoveOutliersDownstream) == TRUE) {
        settings$datasetAnalysisRemoveOutliersDownstream <- TRUE
    }
    if (is_var_empty(settings$datasetAnalysisSortColumn) == TRUE) {
        settings$datasetAnalysisSortColumn <- "pandora_cluster"
    }
    if (is_var_empty(settings$datasetAnalysisClustOrdering) == TRUE) {
        settings$datasetAnalysisClustOrdering <- 1
    }

    settings
}

compute_cluster_centroids <- function(info_df, dim1_col, dim2_col, point_size = 1.5, outlier_min_offset = FALSE) {
    cl_vals <- as.character(info_df$pandora_cluster)
    lvls <- sort_cluster_labels_numeric(cl_vals)
    d1 <- suppressWarnings(as.numeric(info_df[[dim1_col]]))
    d2 <- suppressWarnings(as.numeric(info_df[[dim2_col]]))
    pt_off <- if (is.finite(point_size)) as.numeric(point_size) / 2 else 0.75

    out_rows <- lapply(lvls, function(cl) {
        mask <- !is.na(cl_vals) & cl_vals == cl
        n_samp <- as.integer(sum(mask))
        if (isTRUE(outlier_min_offset) && identical(cl, "100")) {
            x_c <- min(d1[mask], na.rm = TRUE) + pt_off
            y_c <- min(d2[mask], na.rm = TRUE) + pt_off
        } else {
            x_c <- stats::median(d1[mask], na.rm = TRUE)
            y_c <- stats::median(d2[mask], na.rm = TRUE)
        }
        df <- data.frame(
            pandora_cluster = cl,
            v1_val = x_c,
            v2_val = y_c,
            label = paste(cl, "-", n_samp),
            stringsAsFactors = FALSE
        )
        names(df)[2:3] <- c(dim1_col, dim2_col)
        df
    })
    cent_df <- do.call(rbind, out_rows)
    cent_df$pandora_cluster <- factor(cent_df$pandora_cluster, levels = lvls)
    cent_df
}

find_optimal_resolution_shared <- function(graph,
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
    inc <- max(0.01, suppressWarnings(as.numeric(resolution_increment)[1L]))
    if (!is.finite(inc)) inc <- 0.1

    while (res <= end_resolution) {
        lc <- igraph::cluster_louvain(graph, resolution = res)
        modularity_value <- igraph::modularity(lc)
        num_clusters <- length(unique(igraph::membership(lc)))
        if (num_clusters >= target_clusters_range[1] && num_clusters <= target_clusters_range[2]) {
            results <- rbind(results, data.frame(resolution = res, num_clusters = num_clusters, modularity = modularity_value))
        }
        res <- res + inc
    }

    valid_results <- results[
        results$modularity >= min_modularity &
            results$num_clusters >= target_clusters_range[1] &
            results$num_clusters <= target_clusters_range[2],
        ,
        drop = FALSE
    ]
    if (nrow(valid_results) == 0L) {
        return(NULL)
    }

    most_frequent_clusters <- as.numeric(names(sort(table(valid_results$num_clusters), decreasing = TRUE)[1L]))
    frequent_clusters_results <- valid_results[valid_results$num_clusters == most_frequent_clusters, , drop = FALSE]
    median_resolution <- stats::median(frequent_clusters_results$resolution)
    best_row <- frequent_clusters_results[which.min(abs(frequent_clusters_results$resolution - median_resolution)), , drop = FALSE]

    list(
        selected = list(
            optimal_resolution = best_row$resolution,
            best_modularity = best_row$modularity,
            best_clusters = best_row$num_clusters
        ),
        frequent_clusters_results = frequent_clusters_results,
        all_results = results
    )
}

cluster_embedding_knn_louvain <- function(info_df,
                                          cluster_coords,
                                          emb_2d,
                                          dim1_col,
                                          dim2_col,
                                          settings,
                                          resolution_increment = 0.1,
                                          min_modularity = 0.5) {
    X <- as.matrix(cluster_coords)
    storage.mode(X) <- "double"
    n_obs <- nrow(X)
    n_vars <- ncol(X)
    if (n_obs < 2L) {
        stop("Not enough observations for KNN-Louvain clustering.")
    }

    knn_k <- suppressWarnings(as.integer(settings$knn_clusters)[1L])
    if (is.na(knn_k) || knn_k < 1L || n_obs <= knn_k) {
        knn_k <- max(1L, min(as.integer(round(n_obs / 2)), n_obs - 1L))
    }

    algorithm <- if (n_vars > n_obs * 0.15) {
        "cover_tree"
    } else if (n_vars < 30L) {
        "kd_tree"
    } else {
        "brute"
    }

    knn_res <- tryCatch(
        FNN::get.knn(X, k = knn_k, algorithm = algorithm),
        error = function(e) {
            rn <- RANN::nn2(X, k = min(n_obs, knn_k + 1L))
            list(
                nn.index = rn$nn.idx[, -1L, drop = FALSE],
                nn.dist = rn$nn.dists[, -1L, drop = FALSE]
            )
        }
    )

    k_eff <- ncol(knn_res$nn.index)
    edge_df <- data.frame(
        from = rep(seq_len(n_obs), times = k_eff),
        to = as.vector(knn_res$nn.index),
        weight = 1 / (1 + as.vector(knn_res$nn.dist))
    )
    edge_df <- edge_df[edge_df$from != edge_df$to & is.finite(edge_df$weight), , drop = FALSE]

    nw <- igraph::graph_from_data_frame(edge_df, directed = FALSE, vertices = data.frame(name = seq_len(n_obs)))
    nw <- igraph::simplify(nw)

    res_info <- find_optimal_resolution_shared(
        nw,
        start_resolution = 0.1,
        end_resolution = 10,
        resolution_increment = resolution_increment,
        min_modularity = min_modularity,
        target_clusters_range = settings$target_clusters_range
    )
    optimal_resolution <- if (is.null(res_info)) NULL else res_info$selected$optimal_resolution

    cluster_results <- vector("list", 10L)
    num_clusters_list <- numeric(10L)
    for (i in seq_len(10L)) {
        lc <- if (is.null(optimal_resolution)) {
            igraph::cluster_louvain(nw)
        } else {
            igraph::cluster_louvain(nw, resolution = optimal_resolution)
        }
        cluster_results[[i]] <- lc
        num_clusters_list[i] <- length(unique(igraph::membership(lc)))
    }
    most_freq <- as.numeric(names(sort(table(num_clusters_list), decreasing = TRUE)[1L]))
    lc_best <- cluster_results[[which(num_clusters_list == most_freq)[1L]]]

    mem_vec <- igraph::membership(lc_best)
    aligned_mem <- as.character(mem_vec[as.character(seq_len(n_obs))])
    if (all(is.na(aligned_mem)) && length(mem_vec) == n_obs) {
        aligned_mem <- as.character(mem_vec)
    }
    aligned_mem[is.na(aligned_mem)] <- "100"

    num_clusters <- length(unique(aligned_mem))
    modularity_val <- igraph::modularity(lc_best)

    out_df <- info_df
    out_df[[dim1_col]] <- as.numeric(emb_2d[, 1L])
    out_df[[dim2_col]] <- as.numeric(emb_2d[, 2L])
    out_df$pandora_cluster <- factor(aligned_mem, levels = sort_cluster_labels_numeric(aligned_mem))

    avg_sil <- NA_real_
    if (num_clusters >= 2L && n_obs > num_clusters) {
        dist_m <- stats::dist(X)
        sil <- tryCatch(cluster::silhouette(as.integer(out_df$pandora_cluster), dist_m), error = function(e) NULL)
        if (is.matrix(sil)) {
            avg_sil <- mean(sil[, "sil_width"], na.rm = TRUE)
        }
    }

    cent_df <- compute_cluster_centroids(out_df, dim1_col, dim2_col, point_size = settings$pointSize, outlier_min_offset = FALSE)

    list(
        info.norm = out_df,
        cluster_data = cent_df,
        avg_silhouette_score = avg_sil,
        modularity = modularity_val,
        num_clusters = num_clusters,
        resolution = res_info
    )
}

cluster_embedding_hierarchical <- function(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings) {
    seed_val <- if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337L
    set.seed(seed_val)

    X <- as.matrix(cluster_coords)
    storage.mode(X) <- "double"
    n_obs <- nrow(X)
    avg_sil <- NA_real_

    minPts_base <- if (ncol(X) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(X) * 2L
    minPts <- max(2L, min(as.integer(round(as.numeric(settings$minPtsAdjustmentFactor %||% 1) * minPts_base)), max(2L, n_obs - 1L)))

    cluster_vec <- rep("1", n_obs)
    if (n_obs >= 3L && (minPts - 1L) < n_obs) {
        k_dist <- dbscan::kNNdist(X, k = minPts - 1L)
        eps <- stats::quantile(k_dist, as.numeric(settings$epsQuantile %||% 0.9), na.rm = TRUE)
        dbscan_res <- dbscan::dbscan(X, eps = eps, minPts = minPts)
        cluster_vec <- as.character(dbscan_res$cluster)
        cluster_vec[cluster_vec == "0" | is.na(cluster_vec)] <- "100"
    }

    non_noise <- which(cluster_vec != "100")
    noise_idx <- which(cluster_vec == "100")
    exclude_outliers <- isTRUE(settings$excludeOutliers) && length(non_noise) >= 2L
    data_for_clust <- if (exclude_outliers) X[non_noise, , drop = FALSE] else X
    idx_for_clust <- if (exclude_outliers) non_noise else seq_len(n_obs)

    if (length(idx_for_clust) >= 2L) {
        dist_m <- stats::dist(data_for_clust, method = settings$distMethod %||% "euclidean")
        hc <- stats::hclust(dist_m, method = settings$clustLinkage %||% "ward.D2")
        k_groups <- max(1L, min(as.integer(settings$clustGroups %||% 9L), length(idx_for_clust)))
        h_cl <- stats::cutree(hc, k = k_groups)
        cluster_vec[idx_for_clust] <- as.character(h_cl)
        cluster_vec[is.na(cluster_vec)] <- "100"

        if (length(unique(cluster_vec[idx_for_clust])) >= 2L && length(idx_for_clust) > length(unique(cluster_vec[idx_for_clust]))) {
            sil <- tryCatch(cluster::silhouette(as.integer(factor(cluster_vec[idx_for_clust])), stats::dist(data_for_clust)), error = function(e) NULL)
            if (is.matrix(sil)) avg_sil <- mean(sil[, "sil_width"], na.rm = TRUE)
        }
        if (exclude_outliers && length(noise_idx) > 0L) {
            cluster_vec[noise_idx] <- "100"
        }
    }

    out_df <- info_df
    out_df[[dim1_col]] <- as.numeric(emb_2d[, 1L])
    out_df[[dim2_col]] <- as.numeric(emb_2d[, 2L])
    out_df$pandora_cluster <- factor(cluster_vec, levels = sort_cluster_labels_numeric(cluster_vec))
    cent_df <- compute_cluster_centroids(out_df, dim1_col, dim2_col, point_size = settings$pointSize, outlier_min_offset = TRUE)

    list(
        info.norm = out_df,
        cluster_data = cent_df,
        avg_silhouette_score = avg_sil,
        modularity = NA_real_,
        num_clusters = length(unique(cluster_vec))
    )
}

cluster_embedding_mclust <- function(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings) {
    seed_val <- if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337L
    set.seed(seed_val)

    X <- as.matrix(cluster_coords)
    storage.mode(X) <- "double"
    n_obs <- nrow(X)
    avg_sil <- NA_real_

    minPts_base <- if (ncol(X) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(X) * 2L
    minPts <- max(2L, min(as.integer(round(as.numeric(settings$minPtsAdjustmentFactor %||% 1) * minPts_base)), max(2L, n_obs - 1L)))

    cluster_vec <- rep("1", n_obs)
    if (n_obs >= 3L && (minPts - 1L) < n_obs) {
        k_dist <- dbscan::kNNdist(X, k = minPts - 1L)
        eps <- stats::quantile(k_dist, as.numeric(settings$epsQuantile %||% 0.9), na.rm = TRUE)
        dbscan_res <- dbscan::dbscan(X, eps = eps, minPts = minPts)
        cluster_vec <- as.character(dbscan_res$cluster)
        cluster_vec[cluster_vec == "0" | is.na(cluster_vec)] <- "100"
    }

    non_noise <- which(cluster_vec != "100")
    noise_idx <- which(cluster_vec == "100")
    exclude_outliers <- isTRUE(settings$excludeOutliers) && length(non_noise) >= 2L
    data_for_clust <- if (exclude_outliers) X[non_noise, , drop = FALSE] else X
    idx_for_clust <- if (exclude_outliers) non_noise else seq_len(n_obs)

    if (length(idx_for_clust) >= 2L) {
        suppressPackageStartupMessages(require("mclust", quietly = TRUE, character.only = TRUE))
        data_mc <- if (ncol(data_for_clust) > 15L) data_for_clust[, seq_len(15L), drop = FALSE] else data_for_clust
        g_target <- max(1L, min(as.integer(settings$clustGroups %||% 9L), length(idx_for_clust)))

        mc_fit <- tryCatch({
            bic_obj <- mclust::mclustBIC(data_mc, G = g_target, verbose = FALSE)
            mclust::Mclust(data_mc, x = bic_obj, verbose = FALSE)
        }, error = function(e) NULL)
        if (is.null(mc_fit) || is.null(mc_fit$classification)) {
            mc_fit <- tryCatch({
                bic_fb <- mclust::mclustBIC(data_mc, G = seq_len(g_target), verbose = FALSE)
                mclust::Mclust(data_mc, x = bic_fb, verbose = FALSE)
            }, error = function(e) NULL)
        }

        if (!is.null(mc_fit) && !is.null(mc_fit$classification)) {
            cluster_vec[idx_for_clust] <- as.character(mc_fit$classification)
            cluster_vec[is.na(cluster_vec)] <- "100"
            if (length(unique(cluster_vec[idx_for_clust])) >= 2L && length(idx_for_clust) > length(unique(cluster_vec[idx_for_clust]))) {
                sil <- tryCatch(cluster::silhouette(as.integer(factor(cluster_vec[idx_for_clust])), stats::dist(data_for_clust)), error = function(e) NULL)
                if (is.matrix(sil)) avg_sil <- mean(sil[, "sil_width"], na.rm = TRUE)
            }
        }
        if (exclude_outliers && length(noise_idx) > 0L) {
            cluster_vec[noise_idx] <- "100"
        }
    }

    out_df <- info_df
    out_df[[dim1_col]] <- as.numeric(emb_2d[, 1L])
    out_df[[dim2_col]] <- as.numeric(emb_2d[, 2L])
    out_df$pandora_cluster <- factor(cluster_vec, levels = sort_cluster_labels_numeric(cluster_vec))
    cent_df <- compute_cluster_centroids(out_df, dim1_col, dim2_col, point_size = settings$pointSize, outlier_min_offset = TRUE)

    list(
        info.norm = out_df,
        cluster_data = cent_df,
        avg_silhouette_score = avg_sil,
        modularity = NA_real_,
        num_clusters = length(unique(cluster_vec))
    )
}

cluster_embedding_density <- function(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings) {
    seed_val <- if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337L
    set.seed(seed_val)

    X <- as.matrix(cluster_coords)
    storage.mode(X) <- "double"
    n_obs <- nrow(X)
    avg_sil <- NA_real_

    minPts_base <- if (ncol(X) > 4L) min(10L, max(4L, floor(n_obs / 5L))) else ncol(X) * 2L
    minPts <- max(2L, min(as.integer(round(as.numeric(settings$minPtsAdjustmentFactor %||% 1) * minPts_base)), max(2L, n_obs - 1L)))

    cluster_vec <- rep("1", n_obs)
    if (n_obs >= 3L && (minPts - 1L) < n_obs) {
        k_dist <- dbscan::kNNdist(X, k = minPts - 1L)
        eps <- stats::quantile(k_dist, as.numeric(settings$epsQuantile %||% 0.9), na.rm = TRUE)
        ds_res <- fpc::dbscan(X, eps = eps, MinPts = minPts)
        cluster_vec <- as.character(ds_res$cluster)
        cluster_vec[cluster_vec == "0" | is.na(cluster_vec)] <- "100"
    }

    if (length(unique(cluster_vec)) >= 2L && n_obs > length(unique(cluster_vec))) {
        sil <- tryCatch(cluster::silhouette(as.integer(factor(cluster_vec)), stats::dist(X)), error = function(e) NULL)
        if (is.matrix(sil)) avg_sil <- mean(sil[, "sil_width"], na.rm = TRUE)
    }

    out_df <- info_df
    out_df[[dim1_col]] <- as.numeric(emb_2d[, 1L])
    out_df[[dim2_col]] <- as.numeric(emb_2d[, 2L])
    out_df$pandora_cluster <- factor(cluster_vec, levels = sort_cluster_labels_numeric(cluster_vec))
    cent_df <- compute_cluster_centroids(out_df, dim1_col, dim2_col, point_size = settings$pointSize, outlier_min_offset = FALSE)

    list(
        info.norm = out_df,
        cluster_data = cent_df,
        avg_silhouette_score = avg_sil,
        modularity = NA_real_,
        num_clusters = length(unique(cluster_vec))
    )
}

auto_simon_ml_shared <- function(dataset_ml, settings, manage_cluster = TRUE) {
    if (is_var_empty(settings$seed) == TRUE || !is.numeric(settings$seed)) settings$seed <- 1337
    set.seed(settings$seed)
    if (is_var_empty(settings$outcome) == TRUE) settings$outcome <- "immunaut"
    settings$outcome <- as.character(settings$outcome)[1L]
    if (is.na(settings$outcome) || !grepl("^[A-Za-z0-9_.]+$", settings$outcome)) {
        stop("Invalid outcome column identifier.")
    }
    if (is_var_empty(settings$selectedColumnsSIMON) == TRUE) settings$selectedColumnsSIMON <- NULL
    if (is_var_empty(settings$excludedColumns) == TRUE) settings$excludedColumns <- NULL
    raw_tt_s <- suppressWarnings(as.numeric(if (is_var_empty(settings$trainingTimeout)) 120 else settings$trainingTimeout)[1L])
    settings$trainingTimeout <- if (is.na(raw_tt_s) || !is.finite(raw_tt_s) || raw_tt_s <= 0) 120 else min(120, max(5, raw_tt_s))
    if (is_var_empty(settings$preProcessDataset) == TRUE || is.logical(settings$preProcessDataset)) settings$preProcessDataset <- NULL
    if (is_var_empty(settings$selectedPartitionSplit) == TRUE) settings$selectedPartitionSplit <- 0.7
    if (is_var_empty(settings$selectedPackages) == TRUE) settings$selectedPackages <- c("naive_bayes", "rpart")
    sp_s <- unique(trimws(as.character(unlist(settings$selectedPackages))))
    settings$selectedPackages <- utils::head(sp_s[!is.na(sp_s) & grepl("^[A-Za-z0-9._-]+$", sp_s)], 12L)

    if (!settings$outcome %in% colnames(dataset_ml)) {
        stop(paste("Outcome column", settings$outcome, "not found in the dataset."))
    }
    if (!is.null(settings$selectedColumnsSIMON)) {
        keep_simon <- intersect(unique(c(settings$outcome, settings$selectedColumnsSIMON)), colnames(dataset_ml))
        dataset_ml <- dataset_ml[, keep_simon, drop = FALSE]
    }
    if (!is.null(settings$excludedColumns)) {
        excl_cols <- setdiff(settings$excludedColumns, settings$outcome)
        dataset_ml <- dataset_ml[, !(colnames(dataset_ml) %in% excl_cols), drop = FALSE]
    }
    if (length(settings$selectedPackages) == 0L) {
        stop("No machine learning packages selected for training.")
    }

    dataset_ml <- dataset_ml[!is.na(dataset_ml[[settings$outcome]]), , drop = FALSE]
    for (pcol in setdiff(colnames(dataset_ml), settings$outcome)) {
        if (!is.numeric(dataset_ml[[pcol]])) {
            dataset_ml[[pcol]] <- suppressWarnings(as.numeric(as.character(dataset_ml[[pcol]])))
        }
    }

    outcome_col <- factor(as.character(dataset_ml[[settings$outcome]]))
    levels(outcome_col) <- make.names(levels(outcome_col), unique = TRUE)
    dataset_ml[[settings$outcome]] <- outcome_col
    if (nlevels(outcome_col) < 2L) {
        stop("Outcome column must contain at least 2 distinct classes for classification.")
    }

    split_prop <- suppressWarnings(as.numeric(settings$selectedPartitionSplit)[1L])
    if (!is.finite(split_prop) || split_prop <= 0 || split_prop >= 1) {
        split_prop <- 0.7
    }

    trainIndex <- caret::createDataPartition(outcome_col, p = split_prop, list = FALSE)
    trainData <- dataset_ml[trainIndex, , drop = FALSE]
    testData <- dataset_ml[-trainIndex, , drop = FALSE]

    pred_cols <- setdiff(colnames(trainData), settings$outcome)
    non_all_na <- vapply(trainData[, pred_cols, drop = FALSE], function(col) !all(is.na(col)), logical(1))
    keep_preds <- pred_cols[non_all_na]
    trainData <- trainData[, c(settings$outcome, keep_preds), drop = FALSE]
    testData <- testData[, c(settings$outcome, keep_preds), drop = FALSE]

    train_levels <- levels(outcome_col)
    trainData[[settings$outcome]] <- factor(as.character(trainData[[settings$outcome]]), levels = train_levels)
    testData[[settings$outcome]] <- factor(as.character(testData[[settings$outcome]]), levels = train_levels)

    if (!is.null(settings$preProcessDataset) && length(settings$preProcessDataset) > 0L) {
        pp_methods <- as.character(settings$preProcessDataset)
    } else if (anyNA(trainData[, keep_preds, drop = FALSE]) || anyNA(testData[, keep_preds, drop = FALSE])) {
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

    is_binary_classification <- length(train_levels) == 2L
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
            if (!is.null(cl)) try(parallel::stopCluster(cl), silent = TRUE)
            try(foreach::registerDoSEQ(), silent = TRUE)
        }, add = TRUE)
    }

    model_list <- list()
    train_metric <- if (is_binary_classification) "ROC" else "AUC"
    if (!grepl("^[A-Za-z0-9_.]+$", settings$outcome) || !(settings$outcome %in% colnames(dataset_ml))) {
        stop("Invalid outcome column identifier for model training formula.")
    }
    train_formula <- stats::as.formula(bquote(.(as.name(settings$outcome)) ~ .), env = environment())

    for (model_name in settings$selectedPackages) {
        tryCatch({
            R.utils::withTimeout({
                train_control <- caret::trainControl(
                    method = "cv",
                    number = cv_folds,
                    savePredictions = "final",
                    classProbs = TRUE,
                    summaryFunction = if (is_binary_classification) caret::twoClassSummary else caret::multiClassSummary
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

                probabilities <- stats::predict(trained_model, newdata = testData, type = "prob", na.action = stats::na.pass)
                test_obs_chr <- as.character(testData[[settings$outcome]])
                auroc <- NA_real_
                weighted_auroc <- NA_real_

                if (is_binary_classification) {
                    pos_cls <- train_levels[2L]
                    bin_obs <- as.integer(test_obs_chr == pos_cls)
                    pos_prob <- as.numeric(probabilities[, pos_cls])
                    valid <- !is.na(bin_obs) & is.finite(pos_prob)
                    if (length(unique(bin_obs[valid])) == 2L) {
                        rc <- pROC::roc(response = bin_obs[valid], predictor = pos_prob[valid], levels = c(0L, 1L), direction = "<", quiet = TRUE)
                        auroc <- as.numeric(pROC::auc(rc))
                    }
                } else {
                    class_aucs <- vapply(train_levels, function(cls) {
                        if (!(cls %in% colnames(probabilities))) return(NA_real_)
                        bin_obs <- as.integer(test_obs_chr == cls)
                        cls_prob <- as.numeric(probabilities[, cls])
                        valid <- !is.na(bin_obs) & is.finite(cls_prob)
                        if (length(unique(bin_obs[valid])) < 2L) return(NA_real_)
                        rc <- tryCatch(pROC::roc(response = bin_obs[valid], predictor = cls_prob[valid], levels = c(0L, 1L), direction = "<", quiet = TRUE), error = function(e) NULL)
                        if (is.null(rc)) NA_real_ else as.numeric(pROC::auc(rc))
                    }, numeric(1))
                    auroc <- if (any(is.finite(class_aucs))) mean(class_aucs, na.rm = TRUE) else NA_real_
                    class_counts <- vapply(train_levels, function(cls) sum(test_obs_chr == cls, na.rm = TRUE), numeric(1))
                    valid_auc <- is.finite(class_aucs) & class_counts > 0
                    if (any(valid_auc)) weighted_auroc <- sum(class_aucs[valid_auc] * class_counts[valid_auc]) / sum(class_counts[valid_auc])
                }

                model_list[[model_name]] <- list(
                    predictions = list(
                        AUROC = auroc,
                        weightedAUROC = if (!is_binary_classification) weighted_auroc else NA_real_
                    )
                )
            }, elapsed = settings$trainingTimeout, cpu = Inf)
        }, error = function(e) {
            message(paste("===> ERROR: auto_simon_ml_shared failed for", model_name, ":", conditionMessage(e)))
        })
    }

    list(models = model_list, is_binary_classification = is_binary_classification)
}

run_editing_clustering <- function(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, dataset_aligned, calc_obj, settings) {
    seed_val <- if (!is.null(settings$seed) && is.numeric(settings$seed)) settings$seed else 1337L
    set.seed(seed_val)

    ctype <- as.character(settings$clusterType %||% "Louvain")[1L]
    if (identical(ctype, "Hierarchical")) {
        return(cluster_embedding_hierarchical(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings))
    }
    if (identical(ctype, "Mclust")) {
        return(cluster_embedding_mclust(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings))
    }
    if (identical(ctype, "Density")) {
        return(cluster_embedding_density(info_df, cluster_coords, emb_2d, dim1_col, dim2_col, settings))
    }

    in_range <- list()
    all_candidates <- list()
    min_target <- min(as.numeric(settings$target_clusters_range))
    max_target <- max(as.numeric(settings$target_clusters_range))

    for (res_increment in settings$resolution_increments) {
        for (min_modularity in settings$min_modularities) {
            tmp <- tryCatch(
                cluster_embedding_knn_louvain(
                    info_df = info_df,
                    cluster_coords = cluster_coords,
                    emb_2d = emb_2d,
                    dim1_col = dim1_col,
                    dim2_col = dim2_col,
                    settings = settings,
                    resolution_increment = res_increment,
                    min_modularity = min_modularity
                ),
                error = function(e) {
                    message("===> WARNING: Louvain iteration failed: ", conditionMessage(e))
                    NULL
                }
            )
            if (is.null(tmp)) next
            all_candidates[[length(all_candidates) + 1L]] <- tmp
            if (tmp$num_clusters >= min_target && tmp$num_clusters <= max_target) {
                in_range[[length(in_range) + 1L]] <- tmp
            }
        }
    }

    if (length(in_range) == 0L && length(all_candidates) > 0L) {
        dists <- vapply(all_candidates, function(cand) {
            k <- cand$num_clusters
            if (k < min_target) min_target - k else if (k > max_target) k - max_target else 0
        }, numeric(1))
        in_range <- all_candidates[dists == min(dists)]
    }
    if (length(in_range) == 0L) {
        stop("No valid Louvain clustering results produced.")
    }

    pick_m <- as.character(settings$pickBestClusterMethod %||% "Modularity")[1L]
    norm_vec <- function(x) {
        fin <- is.finite(x)
        if (!any(fin)) return(rep(0, length(x)))
        rng <- range(x[fin])
        if ((rng[2L] - rng[1L]) <= 0) return(ifelse(fin, 1, 0))
        out <- rep(0, length(x))
        out[fin] <- (x[fin] - rng[1L]) / (rng[2L] - rng[1L])
        out
    }

    if (identical(pick_m, "Silhouette")) {
        sils <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$avg_silhouette_score)[1L]), numeric(1))
        best_idx <- if (any(is.finite(sils))) which.max(ifelse(is.finite(sils), sils, -Inf)) else 1L
        return(in_range[[best_idx]])
    }

    if (identical(pick_m, "Overall")) {
        coords <- as.matrix(cluster_coords)
        dist_mat <- stats::dist(coords)
        n_c <- length(in_range)
        mod_v <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$modularity)[1L]), numeric(1))
        sil_v <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$avg_silhouette_score)[1L]), numeric(1))
        dbi_v <- rep(NA_real_, n_c)
        ch_v <- rep(NA_real_, n_c)
        for (i in seq_len(n_c)) {
            cl <- as.integer(as.factor(in_range[[i]]$info.norm$pandora_cluster))
            if (length(unique(cl[!is.na(cl)])) >= 2L) {
                if (exists("compute_dbi_index", mode = "function")) {
                    dbi_v[i] <- tryCatch(compute_dbi_index(coords, cl), error = function(e) NA_real_)
                }
                ch_v[i] <- tryCatch(as.numeric(fpc::cluster.stats(d = dist_mat, clustering = cl)$ch), error = function(e) NA_real_)
            }
        }
        sc_mat <- cbind(norm_vec(mod_v), norm_vec(sil_v), 1 - norm_vec(dbi_v), norm_vec(ch_v))
        comb <- apply(sc_mat, 1L, function(r) if (all(!is.finite(r))) NA_real_ else mean(r[is.finite(r)]))
        best_idx <- if (any(is.finite(comb))) which.max(ifelse(is.finite(comb), comb, -Inf)) else 1L
        return(in_range[[best_idx]])
    }

    if (identical(pick_m, "SIMON") && !is.null(dataset_aligned)) {
        if (is.null(settings$selectedColumnsSIMON)) {
            settings$selectedColumnsSIMON <- settings$selectedColumns
        }
        n_c <- length(in_range)
        aucs <- rep(NA_real_, n_c)
        mods <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$modularity)[1L]), numeric(1))
        sils <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$avg_silhouette_score)[1L]), numeric(1))

        for (i in seq_len(n_c)) {
            ds_ml <- dataset_aligned
            ds_ml$pandora_cluster <- in_range[[i]]$info.norm$pandora_cluster
            ds_ml <- dplyr::rename(ds_ml, immunaut = pandora_cluster)
            ds_ml <- ds_ml[, c("immunaut", setdiff(names(ds_ml), "immunaut")), drop = FALSE]
            settings$outcome <- "immunaut"
            ml_res <- tryCatch(auto_simon_ml_shared(ds_ml, settings, manage_cluster = FALSE), error = function(e) NULL)
            if (!is.null(ml_res) && length(ml_res$models) > 0L) {
                vals <- vapply(ml_res$models, function(mm) {
                    v <- if (isTRUE(ml_res$is_binary_classification)) mm$predictions$AUROC else mm$predictions$weightedAUROC %||% mm$predictions$AUROC
                    suppressWarnings(as.numeric(v)[1L])
                }, numeric(1))
                vals <- vals[is.finite(vals)]
                if (length(vals) > 0L) aucs[i] <- mean(utils::head(sort(vals, decreasing = TRUE), 5L))
            }
        }
        w_auc <- suppressWarnings(as.numeric(settings$weights$AUROC %||% 0.5))
        w_mod <- suppressWarnings(as.numeric(settings$weights$modularity %||% 0.3))
        w_sil <- suppressWarnings(as.numeric(settings$weights$silhouette %||% 0.2))
        comb <- w_auc * norm_vec(aucs) + w_mod * norm_vec(mods) + w_sil * norm_vec(sils)
        best_idx <- if (any(is.finite(comb))) which.max(ifelse(is.finite(comb), comb, -Inf)) else 1L
        return(in_range[[best_idx]])
    }

    mods <- vapply(in_range, function(c) suppressWarnings(as.numeric(c$modularity)[1L]), numeric(1))
    best_idx <- if (any(is.finite(mods))) which.max(ifelse(is.finite(mods), mods, -Inf)) else 1L
    in_range[[best_idx]]
}

remove_outliers_safe <- function(dataset, settings) {
    if (is.null(dataset) || !is.data.frame(dataset)) return(dataset)
    if (isTRUE(settings$datasetAnalysisRemoveOutliersDownstream) && "pandora_cluster" %in% names(dataset)) {
        cl_chr <- as.character(dataset$pandora_cluster)
        non_out <- !is.na(cl_chr) & cl_chr != "100"
        if (any(cl_chr == "100", na.rm = TRUE) && sum(non_out) >= 2L) {
            return(dataset[non_out, , drop = FALSE])
        }
    }
    dataset
}

plot_clustered_embedding <- function(info_df, cluster_data, dim1_col, dim2_col, x_label, y_label, settings, tmp_hash) {
    theme_set(safe_ggplot_theme(settings$theme))

    df <- info_df
    cd <- cluster_data
    df$pandora_cluster <- as.character(df$pandora_cluster)
    cd$pandora_cluster <- as.character(cd$pandora_cluster)

    unique_clusters <- sort_cluster_labels_numeric(c(df$pandora_cluster, cd$pandora_cluster))
    df$pandora_cluster <- factor(df$pandora_cluster, levels = unique_clusters)
    cd$pandora_cluster <- factor(cd$pandora_cluster, levels = unique_clusters)

    colors_temp <- editing_build_palette(length(unique_clusters), settings$colorPalette)
    pt_size <- suppressWarnings(as.numeric(settings$pointSize %||% 1.5))
    if (!is.finite(pt_size)) pt_size <- 1.5

    p <- ggplot(df, aes(x = .data[[dim1_col]], y = .data[[dim2_col]])) +
        geom_point(aes(color = pandora_cluster), size = pt_size, alpha = 0.78) +
        scale_color_manual(values = colors_temp) +
        labs(x = x_label, y = y_label, color = "Cluster") +
        safe_ggplot_theme(settings$theme) +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = settings$legendPosition,
            legend.key.size = unit(0.5, "cm"),
            legend.title = element_text(face = "bold"),
            axis.title.x = element_text(size = settings$fontSize * 1.1),
            axis.title.y = element_text(size = settings$fontSize * 1.1),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        geom_label(
            data = cd,
            aes(x = .data[[dim1_col]], y = .data[[dim2_col]], label = as.character(label), color = pandora_cluster),
            fill = "white",
            size = settings$fontSize / 2,
            fontface = "bold",
            show.legend = FALSE
        )

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    print(p)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)

    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}

resolve_canonical_cols_from_header <- function(remapped_cols, fileHeader = NULL, orig_by_remapped = NULL, data_names = NULL, protected_cols = NULL) {
    if (is.null(remapped_cols) || length(remapped_cols) == 0L) {
        return(character(0))
    }
    rc <- as.character(remapped_cols)
    rc <- rc[!is.na(rc) & nzchar(rc)]
    if (length(rc) == 0L) {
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
    for (rc_i in rc) {
        if (rc_i %in% names(canon_map)) {
            mapped_i <- unname(canon_map[rc_i])
            if (!is.null(data_names) && !(mapped_i %in% data_names) && (rc_i %in% data_names) && !(rc_i %in% prot_raw)) {
                out <- c(out, rc_i)
            } else {
                out <- c(out, mapped_i)
            }
        } else if (!(rc_i %in% prot_canon)) {
            out <- c(out, rc_i)
        }
    }
    unique(out)
}

plot_cluster_features_means_shared <- function(data, settings, tmp_hash, fileHeader = NULL, orig_by_remapped = NULL) {
    theme_set(safe_ggplot_theme(settings$theme))

    if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
        gv <- resolve_canonical_cols_from_header(settings$groupingVariables, fileHeader = fileHeader, orig_by_remapped = orig_by_remapped, data_names = names(data), protected_cols = settings$selectedColumns)
        data <- data[, !(names(data) %in% gv), drop = FALSE]
    }

    coord_cols <- c("V1", "V2", "tsne1", "tsne2")
    specific_cols <- c(coord_cols, "pandora_cluster")
    cols_to_keep <- vapply(data, is.numeric, logical(1)) | (names(data) %in% specific_cols)
    data_filtered <- data[, cols_to_keep, drop = FALSE]
    feat_cols <- setdiff(names(data_filtered), specific_cols)
    if (length(feat_cols) == 0L || nrow(data_filtered) == 0L || !("pandora_cluster" %in% names(data_filtered))) {
        return(FALSE)
    }

    data_clean <- data_filtered[, c("pandora_cluster", feat_cols), drop = FALSE]
    data_clean$pandora_cluster <- as.character(data_clean$pandora_cluster)
    cluster_means <- data_clean %>%
        dplyr::group_by(pandora_cluster) %>%
        dplyr::summarise(dplyr::across(dplyr::everything(), ~ mean(.x, na.rm = TRUE)), .groups = "drop")

    long_df <- tidyr::pivot_longer(cluster_means, -pandora_cluster, names_to = "feature", values_to = "mean_value")
    n_feats <- length(unique(long_df$feature))
    colors_temp <- editing_build_palette(n_feats, settings$colorPalette)
    hide_legend <- n_feats > 20L
    subtitle_txt <- if (hide_legend) paste0("Showing ", n_feats, " features (legend hidden; inspect CSV/RData)") else NULL

    p <- ggplot(long_df, aes(x = factor(pandora_cluster, levels = sort_cluster_labels_numeric(pandora_cluster)), y = mean_value, fill = feature)) +
        geom_bar(stat = "identity", position = "dodge") +
        scale_fill_manual(values = colors_temp) +
        labs(title = "Mean Values of Features by Cluster", subtitle = subtitle_txt, x = "Cluster", y = "Mean Feature Value", fill = "Feature") +
        theme(
            text = element_text(size = settings$fontSize),
            axis.text.x = element_text(angle = 45, hjust = 1),
            legend.position = if (hide_legend) "none" else if (n_feats > 10L) "bottom" else settings$legendPosition,
            legend.key.size = unit(if (n_feats > 10L) 0.35 else 0.5, "cm"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )
    if (!hide_legend && n_feats > 10L) p <- p + guides(fill = guide_legend(ncol = 4, byrow = TRUE))

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(p))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)
    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}

plot_cluster_features_means_separated_shared <- function(data, settings, tmp_hash, fileHeader = NULL, orig_by_remapped = NULL) {
    theme_set(safe_ggplot_theme(settings$theme))

    if (!is.null(settings$groupingVariables) && length(settings$groupingVariables) > 0L) {
        gv <- resolve_canonical_cols_from_header(settings$groupingVariables, fileHeader = fileHeader, orig_by_remapped = orig_by_remapped, data_names = names(data), protected_cols = settings$selectedColumns)
        data <- data[, !(names(data) %in% gv), drop = FALSE]
    }

    coord_cols <- c("V1", "V2", "tsne1", "tsne2")
    specific_cols <- c(coord_cols, "pandora_cluster")
    cols_to_keep <- vapply(data, is.numeric, logical(1)) | (names(data) %in% specific_cols)
    data_filtered <- data[, cols_to_keep, drop = FALSE]
    feat_cols <- setdiff(names(data_filtered), specific_cols)
    if (length(feat_cols) == 0L || nrow(data_filtered) == 0L || !("pandora_cluster" %in% names(data_filtered))) {
        return(FALSE)
    }

    data_clean <- data_filtered[, c("pandora_cluster", feat_cols), drop = FALSE]
    data_clean$pandora_cluster <- as.character(data_clean$pandora_cluster)
    cluster_means <- data_clean %>%
        dplyr::group_by(pandora_cluster) %>%
        dplyr::summarise(dplyr::across(dplyr::everything(), ~ mean(.x, na.rm = TRUE)), .groups = "drop")

    overall_means <- base::colMeans(data_clean[, feat_cols, drop = FALSE], na.rm = TRUE)
    eps <- 1e-8
    long_df <- cluster_means %>%
        tidyr::pivot_longer(-pandora_cluster, names_to = "feature", values_to = "cluster_mean") %>%
        dplyr::mutate(
            overall_mean = unname(overall_means[feature]),
            fold_change = dplyr::case_when(
                !is.finite(cluster_mean) | !is.finite(overall_mean) ~ NA_real_,
                abs(cluster_mean - overall_mean) < eps ~ 0.0,
                abs(overall_mean) >= eps & abs(cluster_mean) >= eps & sign(cluster_mean) == sign(overall_mean) & cluster_mean > overall_mean ~ cluster_mean / overall_mean,
                abs(overall_mean) >= eps & abs(cluster_mean) >= eps & sign(cluster_mean) == sign(overall_mean) & cluster_mean < overall_mean ~ -1 * overall_mean / cluster_mean,
                TRUE ~ cluster_mean - overall_mean
            )
        )

    n_feats <- length(unique(long_df$feature))
    colors_temp <- editing_build_palette(n_feats, settings$colorPalette)
    hide_legend <- n_feats > 20L
    subtitle_txt <- if (hide_legend) paste0("Showing ", n_feats, " features (legend hidden; inspect CSV/RData)") else NULL

    p <- ggplot(long_df, aes(x = factor(pandora_cluster, levels = sort_cluster_labels_numeric(pandora_cluster)), y = fold_change, fill = feature)) +
        geom_col(na.rm = TRUE) +
        coord_flip() +
        scale_fill_manual(values = colors_temp) +
        labs(title = "Fold Change of Features Across Clusters", subtitle = subtitle_txt, x = "Cluster", y = "Fold Change", fill = "Feature") +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = if (hide_legend) "none" else if (n_feats > 10L) "bottom" else settings$legendPosition,
            legend.key.size = unit(if (n_feats > 10L) 0.35 else 0.5, "cm"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )
    if (!hide_legend && n_feats > 10L) p <- p + guides(fill = guide_legend(ncol = 4, byrow = TRUE))

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(p))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)
    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}

cluster_heatmap_shared <- function(cluster_data, settings, tmp_hash, fileHeader = NULL, orig_by_remapped = NULL) {
    if (is.null(cluster_data) || !is.data.frame(cluster_data) || nrow(cluster_data) < 2L || !("pandora_cluster" %in% names(cluster_data))) {
        return(FALSE)
    }
    cluster_data$pandora_cluster <- suppressWarnings(as.numeric(as.character(cluster_data$pandora_cluster)))
    cluster_data <- cluster_data[!is.na(cluster_data$pandora_cluster), , drop = FALSE]
    if (length(unique(cluster_data$pandora_cluster)) <= 1L) {
        return(FALSE)
    }

    excl_groups <- resolve_canonical_cols_from_header(settings$groupingVariables, fileHeader = fileHeader, orig_by_remapped = orig_by_remapped, data_names = names(cluster_data), protected_cols = settings$selectedColumns)

    sort_col <- if (!is.null(settings$datasetAnalysisSortColumn) && nzchar(as.character(settings$datasetAnalysisSortColumn)[1])) {
        sc <- as.character(settings$datasetAnalysisSortColumn)[1]
        canon_sc <- resolve_canonical_cols_from_header(sc, fileHeader = fileHeader, orig_by_remapped = orig_by_remapped, data_names = names(cluster_data))
        if (length(canon_sc) > 0L) canon_sc[1L] else sc
    } else {
        "pandora_cluster"
    }

    info_num <- cluster_data[, vapply(cluster_data, is.numeric, logical(1)), drop = FALSE]
    all_cols <- colnames(info_num)
    drop_cols <- c("V1", "V2", "tsne1", "tsne2", excl_groups)
    selected_rows <- all_cols[!(all_cols %in% c(drop_cols, "pandora_cluster"))]
    if (length(selected_rows) < 2L) {
        return(FALSE)
    }
    input_data <- info_num[, all_cols[!(all_cols %in% drop_cols)], drop = FALSE]

    ann_cols <- c("pandora_cluster")
    if (!isTRUE(settings$datasetAnalysisGrouped) && nzchar(sort_col) && sort_col %in% names(cluster_data) && !(sort_col %in% names(input_data))) {
        input_data[[sort_col]] <- as.character(cluster_data[[sort_col]])
        if (sort_col %in% excl_groups) ann_cols <- unique(c("pandora_cluster", sort_col))
    }

    heatmap_scale <- "column"
    if (isTRUE(settings$datasetAnalysisGrouped)) {
        input_data <- input_data %>%
            dplyr::group_by(pandora_cluster) %>%
            dplyr::summarise(dplyr::across(dplyr::where(is.numeric), ~ mean(.x, na.rm = TRUE)), .groups = "drop")
        input_data <- as.data.frame(input_data)
        heatmap_scale <- "row"
        ann_cols <- c("pandora_cluster")
        if (!(sort_col %in% names(input_data))) sort_col <- "pandora_cluster"
    }

    plot_clustered <- !identical(settings$datasetAnalysisType, "heatmap")
    min_fs <- suppressWarnings(as.numeric(settings$fontSize %||% 12))
    if (!is.finite(min_fs)) min_fs <- 12
    num_rows <- length(selected_rows)
    adj_row <- if (num_rows > 200L) 4 else max(min_fs, min_fs - sqrt(num_rows) / 30)
    adj_col <- min_fs
    adj_gen <- max(min_fs, min(adj_row, adj_col))

    input_args <- list(
        data = input_data,
        fileHeader = NULL,
        selectedColumns = ann_cols,
        selectedRows = selected_rows,
        removeNA = TRUE,
        scale = heatmap_scale,
        displayNumbers = FALSE,
        displayLegend = TRUE,
        displayColnames = FALSE,
        displayRownames = TRUE,
        plotWidth = settings$plot_size,
        plotRatio = settings$aspect_ratio,
        clustDistance = "euclidean",
        clustLinkage = settings$datasetAnalysisClustLinkage,
        clustOrdering = settings$datasetAnalysisClustOrdering,
        fontSizeGeneral = adj_gen,
        fontSizeRow = adj_row,
        fontSizeCol = adj_col,
        fontSizeNumbers = max(adj_gen - 2, 3),
        settings = settings,
        plotClustered = plot_clustered,
        orederingColumn = sort_col
    )

    clustering_out <- tryCatch(
        R.utils::withTimeout(do.call(plot.heatmap, input_args), elapsed = 300, cpu = Inf, onTimeout = "error"),
        error = function(e) NULL
    )
    if (is.null(clustering_out) || is.null(clustering_out$gtable)) {
        return(FALSE)
    }

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    grid::grid.newpage()
    grid::grid.draw(clustering_out$gtable)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)
    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}

compute_cluster_marker_differential <- function(feature_df, cluster_vec, feat_cols, max_json_rows = 500L) {
    empty_res <- list(
        full_table = data.frame(
            cluster = character(0), feature = character(0), nCluster = integer(0), nRest = integer(0),
            meanCluster = numeric(0), meanRest = numeric(0), medianCluster = numeric(0), medianRest = numeric(0),
            meanDiff = numeric(0), log2FC = numeric(0), direction = character(0),
            pValue = numeric(0), fdr = numeric(0), kruskalPValue = numeric(0), kruskalFdr = numeric(0),
            stringsAsFactors = FALSE
        ),
        json_table = list(),
        summary = list(nClusters = 0L, nFeaturesTested = 0L, nSignificantFdr05 = 0L, nRowsFull = 0L, nRowsReturned = 0L)
    )
    if (is.null(feature_df) || !is.data.frame(feature_df) || nrow(feature_df) < 4L || length(feat_cols) < 1L) {
        return(empty_res)
    }
    cl_chr <- as.character(cluster_vec)
    valid_cl <- !is.na(cl_chr) & nzchar(trimws(cl_chr))
    if (sum(valid_cl) < 4L) return(empty_res)
    feature_df <- feature_df[valid_cl, , drop = FALSE]
    cl_chr <- cl_chr[valid_cl]
    clusters <- sort_cluster_labels_numeric(cl_chr)
    if (length(clusters) < 2L) return(empty_res)

    avail_feats <- intersect(as.character(feat_cols), names(feature_df))
    avail_feats <- avail_feats[vapply(feature_df[, avail_feats, drop = FALSE], is.numeric, logical(1))]
    if (length(avail_feats) < 1L) return(empty_res)

    n_obs <- nrow(feature_df)
    n_feat <- length(avail_feats)
    n_cl <- length(clusters)
    X <- do.call(cbind, lapply(avail_feats, function(fn) {
        col_v <- feature_df[[fn]]
        if (is.double(col_v)) col_v else suppressWarnings(as.numeric(col_v))
    }))
    if (!is.matrix(X)) X <- matrix(X, nrow = n_obs, ncol = n_feat)
    if (!is.double(X)) storage.mode(X) <- "double"
    X[!is.finite(X)] <- NA_real_

    is_fin <- (!is.na(X)) * 1.0
    N_vec <- matrixStats::colSums2(is_fin)
    R <- matrixStats::colRanks(X, ties.method = "average", na.last = "keep", preserveShape = TRUE)
    r_var <- matrixStats::colVars(R, na.rm = TRUE)
    R0 <- R
    R0[is.na(R0)] <- 0
    X0 <- X
    X0[is.na(X0)] <- 0

    G <- outer(cl_chr, clusters, "==") * 1.0
    n_kg <- crossprod(G, is_fin)
    sum_r_kg <- crossprod(G, R0)
    sum_x_kg <- crossprod(G, X0)
    sum_x_all <- matrixStats::colSums2(X0)

    # Omnibus Kruskal-Wallis across all K clusters (exact tie- and NA-adjusted match to stats::kruskal.test)
    mean_r <- (N_vec + 1) / 2
    diff_r <- sum_r_kg - sweep(n_kg, 2L, mean_r, "*")
    ssb <- colSums(ifelse(n_kg > 0, (diff_r^2) / pmax(n_kg, 1), 0))
    k_active <- colSums(n_kg > 0)
    kruskal_p <- stats::setNames(rep(NA_real_, n_feat), avail_feats)
    ok_kw <- (N_vec >= 4) & (k_active >= 2) & is.finite(r_var) & (r_var >= 1e-9)
    if (any(ok_kw)) {
        H_stat <- ssb[ok_kw] / r_var[ok_kw]
        kruskal_p[ok_kw] <- stats::pchisq(pmax(H_stat, 0), df = k_active[ok_kw] - 1, lower.tail = FALSE)
    }
    deg_kw <- which((N_vec >= 4) & (k_active >= 2) & is.finite(r_var) & (r_var > 0) & (r_var < 1e-9))
    for (fj in deg_kw) {
        xv <- X[, fj]
        ok <- !is.na(xv)
        kp <- tryCatch(stats::kruskal.test(xv[ok], factor(cl_chr[ok]))$p.value, error = function(e) NA_real_)
        kruskal_p[fj] <- as.numeric(kp)
    }
    kruskal_fdr <- stats::setNames(rep(NA_real_, n_feat), avail_feats)
    fin_k <- is.finite(kruskal_p)
    if (any(fin_k)) {
        kruskal_fdr[fin_k] <- stats::p.adjust(kruskal_p[fin_k], method = "BH")
    }

    # One-vs-rest Wilcoxon rank-sum reusing the exact same rank matrix R
    cl_chunks <- vector("list", n_cl)
    for (ki in seq_len(n_cl)) {
        n_in <- n_kg[ki, ]
        n_out <- N_vec - n_in
        keep_f <- which((n_in >= 1) & (n_out >= 1))
        if (length(keep_f) == 0L) next
        in_idx <- which(cl_chr == clusters[ki])
        out_idx <- which(cl_chr != clusters[ki])
        ni_k <- n_in[keep_f]
        no_k <- n_out[keep_f]
        mu_in <- sum_x_kg[ki, keep_f] / ni_k
        mu_out <- (sum_x_all[keep_f] - sum_x_kg[ki, keep_f]) / no_k
        med_in <- matrixStats::colMedians(X, rows = in_idx, cols = keep_f, na.rm = TRUE)
        med_out <- matrixStats::colMedians(X, rows = out_idx, cols = keep_f, na.rm = TRUE)
        mdiff <- mu_in - mu_out
        l2fc <- ifelse((mu_in >= 0) & (mu_out >= 0), log2((mu_in + 1e-6) / (mu_out + 1e-6)), mdiff)

        W_stat <- sum_r_kg[ki, keep_f] - ni_k * (ni_k + 1) / 2
        z_raw <- W_stat - ni_k * no_k / 2
        var_w <- r_var[keep_f] * ni_k * no_k / N_vec[keep_f]
        pvals <- rep(NA_real_, length(keep_f))
        ok_w <- is.finite(var_w) & (var_w >= 1e-9)
        if (any(ok_w)) {
            zr <- z_raw[ok_w]
            corr <- sign(zr) * 0.5
            z_val <- (zr - corr) / sqrt(var_w[ok_w])
            pvals[ok_w] <- ifelse(zr == 0, 1.0, pmin(1.0, 2 * stats::pnorm(-abs(z_val))))
        }
        deg_w <- which(is.finite(var_w) & (var_w > 0) & (var_w < 1e-9))
        for (di in deg_w) {
            fj <- keep_f[di]
            xv <- X[, fj]
            in_vals <- xv[in_idx]
            in_vals <- in_vals[!is.na(in_vals)]
            out_vals <- xv[out_idx]
            out_vals <- out_vals[!is.na(out_vals)]
            pvals[di] <- tryCatch(
                suppressWarnings(as.numeric(stats::wilcox.test(in_vals, out_vals, exact = FALSE)$p.value)[1L]),
                error = function(e) NA_real_
            )
        }

        cl_chunks[[ki]] <- list(
            cluster = rep.int(clusters[ki], length(keep_f)),
            feature = avail_feats[keep_f],
            nCluster = as.integer(ni_k),
            nRest = as.integer(no_k),
            meanCluster = as.numeric(mu_in),
            meanRest = as.numeric(mu_out),
            medianCluster = as.numeric(med_in),
            medianRest = as.numeric(med_out),
            meanDiff = as.numeric(mdiff),
            log2FC = as.numeric(l2fc),
            direction = ifelse(mdiff >= 0, "up", "down"),
            pValue = as.numeric(pvals),
            kruskalPValue = as.numeric(kruskal_p[keep_f]),
            kruskalFdr = as.numeric(kruskal_fdr[keep_f])
        )
    }

    cl_chunks <- Filter(Negate(is.null), cl_chunks)
    if (length(cl_chunks) == 0L) return(empty_res)
    col_cat <- function(nm) unlist(lapply(cl_chunks, `[[`, nm), use.names = FALSE)
    p_all <- col_cat("pValue")
    full_df <- data.frame(
        cluster = col_cat("cluster"),
        feature = col_cat("feature"),
        nCluster = col_cat("nCluster"),
        nRest = col_cat("nRest"),
        meanCluster = col_cat("meanCluster"),
        meanRest = col_cat("meanRest"),
        medianCluster = col_cat("medianCluster"),
        medianRest = col_cat("medianRest"),
        meanDiff = col_cat("meanDiff"),
        log2FC = col_cat("log2FC"),
        direction = col_cat("direction"),
        pValue = p_all,
        fdr = rep(NA_real_, length(p_all)),
        kruskalPValue = col_cat("kruskalPValue"),
        kruskalFdr = col_cat("kruskalFdr"),
        stringsAsFactors = FALSE
    )
    fin_p <- is.finite(full_df$pValue)
    if (any(fin_p)) {
        full_df$fdr[fin_p] <- stats::p.adjust(full_df$pValue[fin_p], method = "BH")
    }
    full_df <- full_df[order(
        ifelse(is.finite(full_df$fdr), full_df$fdr, 1),
        ifelse(is.finite(full_df$pValue), full_df$pValue, 1),
        -abs(full_df$meanDiff)
    ), , drop = FALSE]
    rownames(full_df) <- NULL

    # Balanced top-rows selection across clusters for JSON payload
    per_cl_quota <- max(1L, as.integer(floor(max_json_rows / length(clusters))))
    picked_idx <- integer(0)
    for (cl in clusters) {
        cl_rows <- which(full_df$cluster == cl)
        if (length(cl_rows) > 0L) {
            picked_idx <- c(picked_idx, utils::head(cl_rows, per_cl_quota))
        }
    }
    if (length(picked_idx) < min(max_json_rows, nrow(full_df))) {
        rem_idx <- setdiff(seq_len(nrow(full_df)), picked_idx)
        picked_idx <- c(picked_idx, utils::head(rem_idx, max_json_rows - length(picked_idx)))
    }
    picked_idx <- sort(unique(picked_idx))
    sub_df <- full_df[picked_idx, , drop = FALSE]
    sub_df <- sub_df[order(
        ifelse(is.finite(sub_df$fdr), sub_df$fdr, 1),
        ifelse(is.finite(sub_df$pValue), sub_df$pValue, 1),
        -abs(sub_df$meanDiff)
    ), , drop = FALSE]

    json_rows <- lapply(seq_len(nrow(sub_df)), function(k) {
        list(
            cluster = as.character(sub_df$cluster[k]),
            feature = as.character(sub_df$feature[k]),
            nCluster = as.integer(sub_df$nCluster[k]),
            nRest = as.integer(sub_df$nRest[k]),
            meanCluster = round(sub_df$meanCluster[k], 5),
            meanRest = round(sub_df$meanRest[k], 5),
            medianCluster = round(sub_df$medianCluster[k], 5),
            medianRest = round(sub_df$medianRest[k], 5),
            meanDiff = round(sub_df$meanDiff[k], 5),
            log2FC = round(sub_df$log2FC[k], 5),
            direction = as.character(sub_df$direction[k]),
            pValue = if (is.finite(sub_df$pValue[k])) signif(sub_df$pValue[k], 5) else NA_real_,
            fdr = if (is.finite(sub_df$fdr[k])) signif(sub_df$fdr[k], 5) else NA_real_,
            kruskalPValue = if (is.finite(sub_df$kruskalPValue[k])) signif(sub_df$kruskalPValue[k], 5) else NA_real_,
            kruskalFdr = if (is.finite(sub_df$kruskalFdr[k])) signif(sub_df$kruskalFdr[k], 5) else NA_real_
        )
    })

    list(
        full_table = full_df,
        json_table = json_rows,
        summary = list(
            nClusters = as.integer(length(clusters)),
            nFeaturesTested = as.integer(length(avail_feats)),
            nSignificantFdr05 = as.integer(sum(is.finite(full_df$fdr) & full_df$fdr < 0.05)),
            nRowsFull = as.integer(nrow(full_df)),
            nRowsReturned = as.integer(length(json_rows))
        )
    )
}

plot_cluster_marker_heatmap <- function(feature_df, cluster_vec, marker_table, feat_cols, settings, tmp_hash) {
    if (is.null(feature_df) || !is.data.frame(feature_df) || nrow(feature_df) < 2L) return(FALSE)
    if (is.null(marker_table) || !is.data.frame(marker_table) || nrow(marker_table) < 1L) return(FALSE)

    cl_chr <- as.character(cluster_vec)
    clusters <- sort_cluster_labels_numeric(cl_chr)
    if (length(clusters) < 2L) return(FALSE)

    top_feats <- character(0)
    for (cl in clusters) {
        sub_m <- marker_table[marker_table$cluster == cl, , drop = FALSE]
        if (nrow(sub_m) == 0L) next
        sig_m <- sub_m[is.finite(sub_m$fdr) & sub_m$fdr < 0.05, , drop = FALSE]
        pick_m <- if (nrow(sig_m) > 0L) sig_m else sub_m
        top_feats <- c(top_feats, utils::head(as.character(pick_m$feature), 6L))
    }
    top_feats <- unique(intersect(top_feats, intersect(as.character(feat_cols), names(feature_df))))
    if (length(top_feats) > 45L) top_feats <- top_feats[seq_len(45L)]
    if (length(top_feats) < 2L) {
        top_feats <- unique(intersect(as.character(marker_table$feature), intersect(as.character(feat_cols), names(feature_df))))
        if (length(top_feats) > 45L) top_feats <- top_feats[seq_len(45L)]
    }
    if (length(top_feats) < 2L) return(FALSE)

    num_df <- feature_df[, top_feats, drop = FALSE]
    non_zv <- vapply(num_df, function(v) {
        vx <- stats::var(suppressWarnings(as.numeric(v)), na.rm = TRUE)
        is.finite(vx) && vx > 0
    }, logical(1))
    top_feats <- top_feats[non_zv]
    if (length(top_feats) < 2L) return(FALSE)

    hm_df <- num_df[, top_feats, drop = FALSE]
    hm_df$pandora_cluster <- factor(cl_chr, levels = clusters)

    if (isTRUE(settings$datasetAnalysisGrouped)) {
        hm_df <- hm_df %>%
            dplyr::group_by(pandora_cluster) %>%
            dplyr::summarise(dplyr::across(dplyr::everything(), ~ mean(.x, na.rm = TRUE)), .groups = "drop")
        hm_df <- as.data.frame(hm_df)
    } else {
        hm_df <- hm_df[order(hm_df$pandora_cluster), , drop = FALSE]
    }
    if (nrow(hm_df) < 2L) return(FALSE)

    hm_obj <- tryCatch(
        R.utils::withTimeout(
            plot.heatmap(
                data = hm_df,
                fileHeader = NULL,
                selectedColumns = c("pandora_cluster"),
                selectedRows = top_feats,
                removeNA = TRUE,
                scale = "row",
                displayNumbers = FALSE,
                displayLegend = TRUE,
                displayColnames = FALSE,
                displayRownames = TRUE,
                plotWidth = settings$plot_size %||% 12,
                plotRatio = settings$aspect_ratio %||% 1,
                clustDistance = "euclidean",
                clustLinkage = settings$datasetAnalysisClustLinkage %||% "ward.D2",
                clustOrdering = settings$datasetAnalysisClustOrdering %||% 1,
                fontSizeGeneral = settings$fontSize %||% 12,
                fontSizeRow = max(8, (settings$fontSize %||% 12) - 1),
                fontSizeCol = settings$fontSize %||% 12,
                fontSizeNumbers = max(6, (settings$fontSize %||% 12) - 3),
                settings = settings,
                plotClustered = FALSE,
                orederingColumn = "pandora_cluster"
            ),
            elapsed = 120,
            cpu = Inf,
            onTimeout = "error"
        ),
        error = function(e) NULL
    )
    if (is.null(hm_obj) || is.null(hm_obj$gtable)) return(FALSE)

    p_svg <- pandora_alloc_atomic_svg(resolve_plots_cache_dir(), tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = (settings$plot_size %||% 12) * (settings$aspect_ratio %||% 1), height = settings$plot_size %||% 12, pointsize = 12, family = "Arial", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = (settings$plot_size %||% 12) * (settings$aspect_ratio %||% 1), height = settings$plot_size %||% 12, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    grid::grid.newpage()
    grid::grid.draw(hm_obj$gtable)
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)
    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}
