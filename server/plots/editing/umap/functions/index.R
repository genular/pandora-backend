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

umap_build_orig_by_remapped <- function(fileHeader, fallback_names = NULL) {
    if (is.null(fileHeader) || !is.data.frame(fileHeader) ||
        !all(c("remapped", "original") %in% names(fileHeader)) || nrow(fileHeader) == 0L) {
        if (is.null(fallback_names)) return(stats::setNames(character(0), character(0)))
        fn <- as.character(fallback_names)
        u_fn <- if (anyDuplicated(fn)) make.unique(fn, sep = "_") else fn
        return(stats::setNames(u_fn, fn))
    }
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
    stats::setNames(orig_vec, rem_vec)
}

umap_map_dataset_names <- function(col_names, orig_by_remapped) {
    cn <- as.character(col_names)
    out <- cn
    if (length(orig_by_remapped) > 0L && !is.null(names(orig_by_remapped))) {
        hit <- cn %in% names(orig_by_remapped)
        out[hit] <- unname(orig_by_remapped[cn[hit]])
    }
    if (anyDuplicated(out)) {
        out <- make.unique(out, sep = "_")
    }
    out
}

umap_resolve_group_col <- function(groupingVariable, fileHeader, orig_by_remapped, settings = NULL, df_for_tiebreak = NULL, available_remapped = NULL) {
    if (is.null(groupingVariable) || length(groupingVariable) == 0L || is.na(groupingVariable[1L])) {
        return(list(remapped = NULL, canonical = NULL, label = NULL))
    }
    gv_chr <- as.character(groupingVariable)[1L]
    if (!nzchar(gv_chr)) return(list(remapped = NULL, canonical = NULL, label = NULL))

    avail_chr <- if (!is.null(available_remapped)) as.character(available_remapped) else NULL
    has_fh <- !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader)) && nrow(fileHeader) > 0L

    # Exact remapped column ID match takes precedence (when not solely an original-name collision or when present in available_remapped)
    is_remapped_hit <- (gv_chr %in% names(orig_by_remapped)) && (is.null(avail_chr) || (gv_chr %in% avail_chr) || !(gv_chr %in% unname(orig_by_remapped)))
    if (is_remapped_hit) {
        canon <- unname(orig_by_remapped[gv_chr])
        lbl <- canon
        if (has_fh) {
            mi <- match(gv_chr, as.character(fileHeader$remapped))
            if (!is.na(mi) && nzchar(trimws(as.character(fileHeader$original[mi])))) {
                lbl <- as.character(fileHeader$original[mi])
            }
        }
        return(list(remapped = gv_chr, canonical = canon, label = lbl))
    }

    # Legacy fallback for direct callers passing original column name (e.g., verify_ml_fixes.R:327)
    if (has_fh) {
        fh_rem <- as.character(fileHeader$remapped)
        fh_orig <- as.character(fileHeader$original)
        cand <- fh_rem[fh_orig == gv_chr]
        if (!is.null(avail_chr)) {
            cand_avail <- intersect(cand, avail_chr)
            if (length(cand_avail) > 0L) cand <- cand_avail
        }
        if (length(cand) > 1L && !is.null(settings) && !is.null(settings$groupingVariables)) {
            cand_g <- intersect(cand, as.character(settings$groupingVariables))
            if (length(cand_g) >= 1L) cand <- cand_g
        }
        if (length(cand) > 1L && !is.null(df_for_tiebreak)) {
            df_names <- names(df_for_tiebreak)
            use_remapped <- all(cand %in% df_names)
            cand_df_cols <- if (use_remapped) {
                cand
            } else {
                vapply(cand, function(r) {
                    if (r %in% names(orig_by_remapped)) {
                        cn <- unname(orig_by_remapped[r])
                        if (cn %in% df_names) return(cn)
                    }
                    if (r %in% df_names) return(r)
                    NA_character_
                }, character(1))
            }
            valid_idx <- !is.na(cand_df_cols) & (cand_df_cols %in% df_names)
            if (any(valid_idx)) {
                cand_valid <- cand[valid_idx]
                cols_valid <- cand_df_cols[valid_idx]
                non_num_mask <- !vapply(cols_valid, function(cn) is.numeric(df_for_tiebreak[[cn]]), logical(1))
                if (any(non_num_mask)) {
                    cand <- cand_valid[non_num_mask]
                } else {
                    cand <- cand_valid
                }
            }
        }
        if (length(cand) >= 1L) {
            rem <- cand[1L]
            canon <- if (rem %in% names(orig_by_remapped)) unname(orig_by_remapped[rem]) else gv_chr
            return(list(remapped = rem, canonical = canon, label = gv_chr))
        }
    }

    if (gv_chr %in% unname(orig_by_remapped)) {
        mi <- match(gv_chr, unname(orig_by_remapped))
        rem <- names(orig_by_remapped)[mi]
        return(list(remapped = rem, canonical = gv_chr, label = gv_chr))
    }

    list(remapped = gv_chr, canonical = gv_chr, label = gv_chr)
}

umap_resolve_cpu_cores <- function() {
    detected_cores <- parallel::detectCores(logical = FALSE)
    if (is.na(detected_cores) || detected_cores < 1L) detected_cores <- 1L
    env_max_cores <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = "")))
    if (!is.na(env_max_cores) && env_max_cores >= 1L) {
        as.integer(min(detected_cores, env_max_cores))
    } else if (exists("pandora_max_psock_cores", mode = "function")) {
        as.integer(min(detected_cores, pandora_max_psock_cores()))
    } else {
        as.integer(min(detected_cores, 4L))
    }
}

umap_preload_uwot_backends <- function() {
    # Work around uwot:::is_installed() passing warn.conflicts = FALSE to requireNamespace(),
    # which R 4.4.1 loadNamespace() rejects unless the namespace is already loaded.
    for (pkg in c("rnndescent", "RcppAnnoy", "RcppHNSW", "RSpectra", "bigstatsr")) {
        suppressPackageStartupMessages(try(requireNamespace(pkg, quietly = TRUE), silent = TRUE))
    }
    invisible(TRUE)
}

calculate_umap <- function(dataset, groupingVariable = NULL, settings, fileHeader){

    seed_val <- suppressWarnings(as.integer(settings$seed))
    if (length(seed_val) != 1L || is.na(seed_val)) seed_val <- 1337L
    set.seed(seed_val)
    umap_preload_uwot_backends()

    # Detect CPU cores for parallel processing while respecting PANDORA_MAX_CORES cap
    cpu_cores <- umap_resolve_cpu_cores()
    message(paste("==> Using CPU cores:", cpu_cores))

    orig_by_remapped <- umap_build_orig_by_remapped(fileHeader, names(dataset))
    grp_info <- umap_resolve_group_col(
        groupingVariable = groupingVariable,
        fileHeader = fileHeader,
        orig_by_remapped = orig_by_remapped,
        settings = settings,
        df_for_tiebreak = dataset,
        available_remapped = names(dataset)
    )
    y_vec <- if (!is.null(grp_info$remapped) && grp_info$remapped %in% names(dataset)) {
        as.factor(dataset[[grp_info$remapped]])
    } else if (!is.null(groupingVariable) && length(groupingVariable) == 1L && as.character(groupingVariable) %in% names(dataset)) {
        as.factor(dataset[[as.character(groupingVariable)]])
    } else {
        NULL
    }

    umap_data <- dataset
    if (!is.null(grp_info$remapped)) {
        print(paste0("====> Removing grouping variable: ", grp_info$remapped))
        umap_data <- umap_data %>% select(-any_of(grp_info$remapped))

        if (isFALSE(settings$includeOtherGroups) && !is.null(settings$groupingVariables)) {
            print("====> Removing all other grouping variables")
            other_vars <- setdiff(as.character(settings$groupingVariables), grp_info$remapped)
            if (length(other_vars) > 0L) {
                drop_other <- intersect(other_vars, names(umap_data))
                if (length(drop_other) == 0L && !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
                    cand_other <- as.character(fileHeader$remapped[fileHeader$original %in% other_vars])
                    if (!is.null(settings$selectedColumns)) {
                        cand_other <- setdiff(cand_other, as.character(settings$selectedColumns))
                    }
                    drop_other <- intersect(cand_other, names(umap_data))
                }
                if (length(drop_other) > 0L) {
                    umap_data <- umap_data %>% select(-any_of(drop_other))
                }
            }
        }
    } else if (!is.null(settings$groupingVariables)) {
        other_vars <- as.character(settings$groupingVariables)
        drop_grps <- intersect(other_vars, names(umap_data))
        if (length(drop_grps) == 0L && !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
            cand_grps <- as.character(fileHeader$remapped[fileHeader$original %in% other_vars])
            if (!is.null(settings$selectedColumns)) {
                cand_grps <- setdiff(cand_grps, as.character(settings$selectedColumns))
            }
            drop_grps <- intersect(cand_grps, names(umap_data))
        }
        if (length(drop_grps) > 0L) {
            umap_data <- umap_data %>% select(-any_of(drop_grps))
        }
    }

    # Exclude color-only variables that were not selected as UMAP features (by remapped ID before renaming)
    if (!is.null(settings$colorVariables) && !is.null(settings$selectedColumns)) {
        extra_color_remapped <- setdiff(as.character(settings$colorVariables), as.character(settings$selectedColumns))
        if (length(extra_color_remapped) > 0L) {
            umap_data <- umap_data %>% select(-any_of(extra_color_remapped))
        }
    }

    names(dataset) <- umap_map_dataset_names(names(dataset), orig_by_remapped)
    names(umap_data) <- umap_map_dataset_names(names(umap_data), orig_by_remapped)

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
    if (anyNA(umap_data)) {
        stop("Input data for UMAP contains missing values. Enable removeNA or an imputation method.")
    }

    # Suppress double scaling when user already applied scale, range, or pareto preprocessing
    pca_scale <- !(is.character(settings$preProcessDataset) && any(c("scale", "range", "pareto") %in% settings$preProcessDataset))

    # Cap PCA components strictly below min(n_samples, n_features) when reducing dimensionality,
    # and pass pca = NULL to uwot::umap() to eliminate double PCA!
    req_pca <- suppressWarnings(as.integer(settings$pca_clusters))
    if (is.na(req_pca) || req_pca < 2L) req_pca <- 25L
    max_rank <- max(2L, min(n_features, n_samples - 1L))
    pca_clusters <- min(req_pca, max_rank)
    pca_result <- NULL

    if (n_features > pca_clusters && n_samples > pca_clusters) {
        message("==> Reducing dimensions with PCA (", n_features, " -> ", pca_clusters, ")")
        if (requireNamespace("irlba", quietly = TRUE) && min(n_samples, n_features) >= max(3L * pca_clusters, 60L)) {
            pca_result <- tryCatch(local({
                has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
                old_seed <- if (has_seed) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
                on.exit({
                    if (has_seed) assign(".Random.seed", old_seed, envir = .GlobalEnv)
                    else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) rm(".Random.seed", envir = .GlobalEnv)
                }, add = TRUE)
                set.seed(1337L)
                fit_irlba <- irlba::prcomp_irlba(umap_data, n = pca_clusters, center = TRUE, scale. = pca_scale)
                cn_umap <- colnames(umap_data)
                if (!is.null(cn_umap) && !is.null(fit_irlba$rotation) && length(cn_umap) == nrow(fit_irlba$rotation)) {
                    rownames(fit_irlba$rotation) <- cn_umap
                }
                fit_irlba
            }), error = function(e) {
                stats::prcomp(umap_data, center = TRUE, scale. = pca_scale, rank. = pca_clusters)
            })
        } else {
            pca_result <- stats::prcomp(umap_data, center = TRUE, scale. = pca_scale, rank. = pca_clusters)
        }
        umap_data <- as.data.frame(pca_result$x)
        high_dim_matrix <- as.matrix(pca_result$x)
    } else {
        high_dim_matrix <- base::scale(as.matrix(umap_data), center = TRUE, scale = pca_scale)
        high_dim_matrix[!is.finite(high_dim_matrix)] <- 0
    }

    # Set UMAP parameters dynamically and clamp n_neighbors strictly below n_samples
    n_neighbors_base <- if (n_samples < 1000L) 30L else if (n_samples < 10000L) 40L else min(50L, as.integer(round(sqrt(n_samples) / 2)))
    n_neighbors <- max(2L, min(100L, n_neighbors_base, n_samples - 1L))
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
    reduced_umap <- R.utils::withTimeout(
        uwot::umap(
            X = umap_data,
            y = y_vec,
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
            n_sgd_threads = 1L,
            verbose = TRUE
        ),
        elapsed = 120,
        cpu = Inf,
        onTimeout = "error"
    )

    info.norm <- cbind(
        dataset,
        V1 = as.numeric(reduced_umap$embedding[, 1L]),
        V2 = as.numeric(reduced_umap$embedding[, 2L])
    )

    message("==> UMAP completed successfully")

    return(list(
        umap_data = reduced_umap,
        umap_dataset = umap_data,
        dataset = dataset,
        info.norm = info.norm,
        pca_result = pca_result,
        pca_scale = pca_scale,
        high_dim_matrix = high_dim_matrix,
        feature_cols = feature_cols,
        orig_by_remapped = orig_by_remapped,
        group_col_remapped = grp_info$remapped,
        group_col_canonical = grp_info$canonical,
        group_col_label = grp_info$label
    ))
}


transform_umap_test <- function(umap_data, pca_result = NULL, umap_dataset, groupingVariable = NULL, fileHeader, feature_cols = NULL, settings = NULL) {
    umap_preload_uwot_backends()
    ds <- umap_dataset
    raw_names <- names(ds)
    orig_by_remapped <- umap_build_orig_by_remapped(fileHeader, raw_names)

    if (!is.null(feature_cols) && length(feature_cols) > 0L) {
        names(ds) <- umap_map_dataset_names(raw_names, orig_by_remapped)
        missing_cols <- setdiff(feature_cols, names(ds))
        if (length(missing_cols) > 0L) {
            stop(paste0("Test dataset is missing required UMAP feature columns: ", paste(missing_cols, collapse = ", ")))
        }
        data_input_test <- ds[, feature_cols, drop = FALSE]
    } else {
        grp_info <- umap_resolve_group_col(
            groupingVariable = groupingVariable,
            fileHeader = fileHeader,
            orig_by_remapped = orig_by_remapped,
            settings = settings,
            df_for_tiebreak = ds,
            available_remapped = raw_names
        )
        if (!is.null(grp_info$remapped)) {
            ds <- ds %>% dplyr::select(-dplyr::any_of(grp_info$remapped))
            if (isFALSE(settings$includeOtherGroups) && !is.null(settings$groupingVariables)) {
                other_vars <- setdiff(as.character(settings$groupingVariables), grp_info$remapped)
                if (length(other_vars) > 0L) {
                    drop_other <- intersect(other_vars, names(ds))
                    if (length(drop_other) == 0L && !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
                        cand_other <- as.character(fileHeader$remapped[fileHeader$original %in% other_vars])
                        if (!is.null(settings$selectedColumns)) {
                            cand_other <- setdiff(cand_other, as.character(settings$selectedColumns))
                        }
                        drop_other <- intersect(cand_other, names(ds))
                    }
                    if (length(drop_other) > 0L) {
                        ds <- ds %>% dplyr::select(-dplyr::any_of(drop_other))
                    }
                }
            }
        } else if (!is.null(settings$groupingVariables)) {
            other_vars <- as.character(settings$groupingVariables)
            drop_grps <- intersect(other_vars, names(ds))
            if (length(drop_grps) == 0L && !is.null(fileHeader) && is.data.frame(fileHeader) && all(c("remapped", "original") %in% names(fileHeader))) {
                cand_grps <- as.character(fileHeader$remapped[fileHeader$original %in% other_vars])
                if (!is.null(settings$selectedColumns)) {
                    cand_grps <- setdiff(cand_grps, as.character(settings$selectedColumns))
                }
                drop_grps <- intersect(cand_grps, names(ds))
            }
            if (length(drop_grps) > 0L) {
                ds <- ds %>% dplyr::select(-dplyr::any_of(drop_grps))
            }
        }
        if (!is.null(settings$colorVariables) && !is.null(settings$selectedColumns)) {
            extra_color_remapped <- setdiff(as.character(settings$colorVariables), as.character(settings$selectedColumns))
            if (length(extra_color_remapped) > 0L) {
                ds <- ds %>% dplyr::select(-dplyr::any_of(extra_color_remapped))
            }
        }
        names(ds) <- umap_map_dataset_names(names(ds), orig_by_remapped)
        data_input_test <- ds %>% dplyr::select(where(is.numeric))
    }

    cpu_cores <- umap_resolve_cpu_cores()
    if (!is.null(pca_result)) {
        pca_test_result <- stats::predict(pca_result, newdata = data_input_test)
        emb <- as.data.frame(uwot::umap_transform(pca_test_result, umap_data, n_threads = cpu_cores, n_sgd_threads = 1L))
    } else {
        reduced_umap <- uwot::umap_transform(data_input_test, umap_data, n_threads = cpu_cores, n_sgd_threads = 1L)
        emb <- as.data.frame(reduced_umap)
    }
    colnames(emb)[1:2] <- c("V1", "V2")
    return(emb)
}


plot_umap <- function(umap_data, pca_result = NULL, umap_dataset, type = "train", groupingVariable = NULL, settings, fileHeader, tmp_hash, feature_cols = NULL, precomputed_embedding = NULL){
    theme_set(safe_ggplot_theme(settings$theme))

    orig_by_remapped <- umap_build_orig_by_remapped(fileHeader, names(umap_dataset))

    if(type == "train"){
        inputData <- if (!is.null(precomputed_embedding)) as.data.frame(precomputed_embedding) else as.data.frame(umap_data$embedding)
        grp_info <- umap_resolve_group_col(
            groupingVariable = groupingVariable,
            fileHeader = fileHeader,
            orig_by_remapped = orig_by_remapped,
            settings = settings,
            df_for_tiebreak = umap_dataset
        )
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
                feature_cols = feature_cols,
                settings = settings
            )
        }
        grp_info <- umap_resolve_group_col(
            groupingVariable = groupingVariable,
            fileHeader = fileHeader,
            orig_by_remapped = orig_by_remapped,
            settings = settings,
            df_for_tiebreak = umap_dataset,
            available_remapped = names(umap_dataset)
        )
        names(umap_dataset) <- umap_map_dataset_names(names(umap_dataset), orig_by_remapped)
    } else {
        inputData <- if (!is.null(precomputed_embedding)) as.data.frame(precomputed_embedding) else as.data.frame(umap_data$embedding)
        grp_info <- umap_resolve_group_col(groupingVariable, fileHeader, orig_by_remapped, settings = settings, df_for_tiebreak = umap_dataset)
    }

    colnames(inputData)[1:2] <- c("V1", "V2")

    raw_pt <- suppressWarnings(as.numeric(settings$pointSize))
    pt_size <- if (length(raw_pt) == 1L && !is.na(raw_pt) && is.finite(raw_pt)) min(10, max(0.5, raw_pt)) else 2.5

    group_col_name <- if (!is.null(grp_info$canonical) && grp_info$canonical %in% names(umap_dataset)) {
        grp_info$canonical
    } else if (!is.null(grp_info$remapped) && grp_info$remapped %in% names(umap_dataset)) {
        grp_info$remapped
    } else {
        groupingVariable
    }
    group_label <- if (!is.null(grp_info$label) && nzchar(grp_info$label)) grp_info$label else groupingVariable

    # If a grouping variable is provided, use it for coloring
    if(!is.null(group_col_name) && length(group_col_name) == 1L && group_col_name %in% names(umap_dataset)){
        inputData$Categories <- as.factor(umap_dataset[[group_col_name]])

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

    # Save plot to SVG atomically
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
