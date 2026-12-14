# ==============================================================================
# Structured Numerical Extraction Engine for SOTA Model Interpretation Workbench
# Powers:
#   - Mode 1: 1D Feature Effects (PDP + ICE, Centered c-ICE, 1D ALE, Multi-Model)
#   - Mode 2: 2D Feature Interactions (Friedman H-Statistic + 2D ALE / 2D PDP)
#   - Mode 3: Global Attribution & Rules (Holdout Permutation + Tree Surrogate)
#   - Mode 4: Local Sample Explanations (iml::Shapley Waterfall + Universal LIME)
#   - Searchable Holdout Sample Directory & Neutralized CSV Export
# ==============================================================================

pandora_interp_lapply <- function(items, fn, fork_safe = TRUE, is_render = FALSE) {
    n_items <- length(items)
    if (n_items == 0L) {
        return(list())
    }
    if (isTRUE(is_render) || !isTRUE(fork_safe)) {
        return(lapply(items, fn))
    }
    raw_env_cores <- trimws(Sys.getenv("PANDORA_MAX_CORES", unset = ""))
    env_cores <- if (nzchar(raw_env_cores)) suppressWarnings(as.integer(raw_env_cores)[1L]) else 1L
    if (is.na(env_cores) || env_cores < 1L) env_cores <- 1L
    if (exists("pandora_max_psock_cores", mode = "function")) {
        env_cores <- min(env_cores, pandora_max_psock_cores())
    } else {
        env_cores <- min(env_cores, 4L)
    }
    max_c <- min(n_items, env_cores)
    if (!is.na(max_c) && max_c > 1L && n_items > 1L && identical(.Platform$OS.type, "unix")) {
        res <- suppressWarnings(parallel::mclapply(
            items,
            function(it) {
                tryCatch(
                    list(ok = TRUE, val = fn(it)),
                    error = function(e) list(ok = FALSE, err = conditionMessage(e))
                )
            },
            mc.cores = max_c,
            mc.set.seed = FALSE,
            mc.preschedule = FALSE
        ))
        out <- vector("list", n_items)
        for (i in seq_len(n_items)) {
            el <- if (length(res) >= i) res[[i]] else NULL
            if (is.null(el) || inherits(el, "try-error") || !is.list(el) || !identical(el$ok, TRUE)) {
                val_i <- fn(items[[i]])
            } else {
                val_i <- el$val
            }
            if (is.null(val_i)) {
                out[i] <- list(NULL)
            } else {
                out[[i]] <- val_i
            }
        }
        return(out)
    }
    lapply(items, fn)
}

pandora_bundles_fork_safe <- function(bundles) {
    if (length(bundles) == 0L || !exists("pandora_is_fork_safe_model", mode = "function")) {
        return(FALSE)
    }
    all(vapply(bundles, function(b) {
        pandora_is_fork_safe_model(b$rawFit %||% b$fit, b$method %||% b$methodId %||% "")
    }, logical(1L)))
}

pandora_as_json_array <- function(x) {
    if (is.null(x) || length(x) == 0L) {
        return(list())
    }
    unname(as.list(x))
}

pandora_safe_num <- function(v, digits = 6L) {
    val <- suppressWarnings(as.numeric(v)[1L])
    if (is.na(val) || !is.finite(val)) {
        return(NULL)
    }
    round(val, digits)
}

pandora_safe_num_vec <- function(vec, digits = 6L) {
    nums <- suppressWarnings(as.numeric(vec))
    unname(lapply(nums, function(v) {
        if (is.na(v) || !is.finite(v)) NULL else round(v, digits)
    }))
}

pandora_safe_loess_vec <- function(x_vec, y_vec, span = 0.75) {
    xv <- suppressWarnings(as.numeric(x_vec))
    yv <- suppressWarnings(as.numeric(y_vec))
    ok <- is.finite(xv) & is.finite(yv)
    if (sum(ok) < 5L || length(unique(xv[ok])) < 4L) {
        return(yv)
    }
    fit_y <- tryCatch({
        df_l <- data.frame(x = xv[ok], y = yv[ok])
        fit <- suppressWarnings(stats::loess(y ~ x, data = df_l, span = span, control = stats::loess.control(surface = "direct")))
        as.numeric(stats::predict(fit, newdata = data.frame(x = xv)))
    }, error = function(e) yv)
    bad <- !is.finite(fit_y)
    if (any(bad)) fit_y[bad] <- yv[bad]
    fit_y
}

pandora_points_in_convex_hull <- function(px, py, obs_x, obs_y) {
    ox <- suppressWarnings(as.numeric(obs_x))
    oy <- suppressWarnings(as.numeric(obs_y))
    ok_o <- is.finite(ox) & is.finite(oy)
    ox <- ox[ok_o]
    oy <- oy[ok_o]
    n_pts <- length(px)
    if (length(ox) < 3L || n_pts == 0L) {
        return(list(inside = rep(TRUE, n_pts), hull = list()))
    }
    h_idx <- tryCatch(grDevices::chull(ox, oy), error = function(e) integer(0))
    if (length(h_idx) < 3L) {
        return(list(inside = rep(TRUE, n_pts), hull = list()))
    }
    hx <- ox[h_idx]
    hy <- oy[h_idx]
    k <- length(hx)
    cx <- base::mean(hx)
    cy <- base::mean(hy)
    # Check polygon is non-degenerate (non-collinear area > 0)
    hx_next <- c(hx[-1L], hx[1L])
    hy_next <- c(hy[-1L], hy[1L])
    c_cent <- (hx_next - hx) * (cy - hy) - (hy_next - hy) * (cx - hx)
    max_area <- max(abs(c_cent), na.rm = TRUE)
    if (!is.finite(max_area) || max_area < 1e-11) {
        return(list(inside = rep(TRUE, n_pts), hull = list()))
    }
    # Slight outward tolerance (1.5%) so grid boundary ticks spanning [min, max] stay included
    tol <- 0.03 * max_area
    orient <- ifelse(c_cent >= 0, 1, -1)
    inside <- rep(TRUE, n_pts)
    for (e in seq_len(k)) {
        ce <- (hx_next[e] - hx[e]) * (py - hy[e]) - (hy_next[e] - hy[e]) * (px - hx[e])
        inside <- inside & (!is.finite(ce) | (orient[e] * ce >= -tol))
    }
    hull_pts <- unname(lapply(c(seq_len(k), 1L), function(i) {
        list(round(hx[i], 5), round(hy[i], 5))
    }))
    list(inside = inside, hull = hull_pts)
}

pandora_replace_feature_tokens <- function(text_str, rename_map) {
    if (is.null(text_str) || length(text_str) == 0L || is.na(text_str)) {
        return("")
    }
    out <- gsub("[\r\n]+", " ", as.character(text_str)[1L])
    out <- gsub("\\s+&\\s+", " AND ", out)
    out <- trimws(gsub("\\s+", " ", out))
    if (length(rename_map) == 0L) {
        return(out)
    }
    # Sort keys longest-first so column12 is replaced before column1
    keys <- names(rename_map)
    keys <- keys[order(-nchar(keys))]
    for (k in keys) {
        lbl <- unname(rename_map[[k]])
        if (!is.na(lbl) && nzchar(lbl) && !identical(k, lbl)) {
            pat <- paste0("(?<![A-Za-z0-9_])", gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", k), "(?![A-Za-z0-9_])")
            out <- gsub(pat, lbl, out, perl = TRUE)
        }
    }
    # Round verbose 6+ decimal split thresholds (e.g. 1.69897000433602 -> 1.699) for clean clinical rules
    m_pos <- gregexpr("-?[0-9]+\\.[0-9]{5,}", out, perl = TRUE)
    if (length(m_pos) > 0L && m_pos[[1L]][1L] != -1L) {
        regmatches(out, m_pos) <- lapply(regmatches(out, m_pos), function(vec) {
            vapply(vec, function(tok) as.character(signif(as.numeric(tok), 4L)), character(1L))
        })
    }
    out
}

pandora_write_interp_csv_artifact <- function(df, hash_seed, uid, cache_dir) {
    if (!is.data.frame(df) || nrow(df) == 0L) {
        return(NULL)
    }
    clean_df <- df
    if (exists("pandora_neutralize_csv_df", mode = "function")) {
        clean_df <- pandora_neutralize_csv_df(clean_df)
    }
    csv_hash <- if (exists("pandora_make_scoped_hash", mode = "function")) {
        pandora_make_scoped_hash(paste0("interp_csv_", hash_seed), uid = uid, hex_len = 32L)
    } else {
        digest::digest(paste0("interp_csv_", uid, "_", hash_seed), algo = "md5", serialize = FALSE)
    }
    csv_path <- file.path(cache_dir, paste0(csv_hash, ".csv"))
    tryCatch({
        atomicWriteCSV(clean_df, csv_path, row.names = FALSE)
        if (exists("pandora_register_temp_artifact", mode = "function")) {
            try(pandora_register_temp_artifact(uid, csv_path, "text/csv; charset=utf-8", csv_hash), silent = TRUE)
        }
        csv_hash
    }, error = function(e) NULL)
}

# ------------------------------------------------------------------------------
# 0. Holdout Sample Directory & Ranked Model Health Summary
# ------------------------------------------------------------------------------
pandora_build_interp_overview <- function(bundles) {
    if (length(bundles) == 0L) {
        return(list())
    }
    primary_b <- bundles[[1L]]
    om <- primary_b$outcomeMeta
    fr <- primary_b$frames

    # Ranked model health summaries
    models_summary <- unname(lapply(seq_along(bundles), function(idx) {
        b <- bundles[[idx]]
        diag_note <- NULL
        if (isTRUE(b$isDegenerateFlat)) {
            diag_note <- sprintf(
                "%s predicts a constant value (%.4f; SD = 0.000) across all %s samples — likely collapsed to a root-node stump or zero-coefficient intercept.",
                b$method, b$predMean, b$frames$evalSource
            )
        } else if (isTRUE(b$isHardClassFallback)) {
            diag_note <- sprintf("%s outputs discrete class labels rather than calibrated probabilities (0/1 step indicator used).", b$method)
        }
        list(
            rank = idx,
            method = b$method,
            modelID = b$modelID,
            primaryMetricName = b$primaryMetricName,
            primaryMetricValue = pandora_safe_num(b$primaryMetricValue, 4L),
            lowerIsBetter = isTRUE(b$lowerIsBetter),
            predMean = pandora_safe_num(b$predMean, 5L),
            predSD = pandora_safe_num(b$predSD, 5L),
            predMin = pandora_safe_num(b$predMin, 5L),
            predMax = pandora_safe_num(b$predMax, 5L),
            isDegenerateFlat = isTRUE(b$isDegenerateFlat),
            isHardClassFallback = isTRUE(b$isHardClassFallback),
            evalSource = b$frames$evalSource,
            nEval = nrow(b$frames$evalX),
            diagnosticNote = diag_note
        )
    }))

    # Consensus feature catalog across non-flat (or all) models
    active_bundles <- Filter(function(b) !isTRUE(b$isDegenerateFlat), bundles)
    if (length(active_bundles) == 0L) active_bundles <- bundles

    all_cols <- fr$modelInputCols
    score_mat <- vapply(active_bundles, function(b) {
        sc <- b$featureScores[all_cols]
        if (all(is.na(sc))) {
            # Rank fallback -> descending linear score
            rk <- match(all_cols, b$rankedFeatures)
            rk[is.na(rk)] <- length(all_cols)
            sc <- 100 * (1 - (rk - 1) / max(1, length(all_cols) - 1))
        } else {
            sc[is.na(sc)] <- 0
        }
        as.numeric(sc)
    }, numeric(length(all_cols)))
    if (is.null(dim(score_mat))) {
        mean_scores <- as.numeric(score_mat)
    } else {
        mean_scores <- as.numeric(base::rowMeans(score_mat, na.rm = TRUE))
    }
    feat_ord <- order(-mean_scores, seq_along(all_cols))
    feature_catalog <- unname(lapply(seq_along(feat_ord), function(r_i) {
        c_idx <- feat_ord[r_i]
        rem <- all_cols[c_idx]
        st <- fr$trainStats[[rem]]
        list(
            rank = r_i,
            remapped = rem,
            original = unname(fr$renameSanitized[[rem]]),
            display = unname(fr$renameDisplay[[rem]]),
            consensusScore = pandora_safe_num(mean_scores[c_idx], 2L),
            isNumeric = isTRUE(st$isNumeric)
        )
    }))

    # Holdout sample directory
    n_samples <- nrow(fr$evalX)
    samples_list <- unname(lapply(seq_len(n_samples), function(s_idx) {
        sid <- fr$sampleIds[s_idx]
        true_disp <- as.character(fr$obsDisplay[s_idx] %||% "N/A")
        y_num_s <- fr$yNumeric[s_idx]

        preds_by_model <- list()
        pred_label_by_model <- list()
        is_error_by_model <- list()
        error_mag_by_model <- list()

        for (b in bundles) {
            pv <- b$evalPreds[s_idx]
            preds_by_model[[b$method]] <- pandora_safe_num(pv, 5L)
            if (identical(om$outcomeMode, "classification")) {
                if (!is.null(b$evalProbsDf) && nrow(b$evalProbsDf) >= s_idx) {
                    row_p <- as.numeric(b$evalProbsDf[s_idx, ])
                    best_c <- colnames(b$evalProbsDf)[which.max(row_p)[1L]] %||% ""
                    pred_label_by_model[[b$method]] <- best_c
                    is_err <- nzchar(best_c) && nzchar(true_disp) && !identical(best_c, true_disp)
                    is_error_by_model[[b$method]] <- isTRUE(is_err)
                } else {
                    pred_c <- if (is.finite(pv) && pv >= 0.5) om$targetClassOriginal else "Other"
                    pred_label_by_model[[b$method]] <- pred_c
                    is_error_by_model[[b$method]] <- is.finite(pv) && is.finite(y_num_s) && ((pv >= 0.5) != (y_num_s >= 0.5))
                }
                error_mag_by_model[[b$method]] <- pandora_safe_num(abs(y_num_s - pv), 4L)
            } else if (identical(om$outcomeMode, "survival")) {
                rg <- if (is.finite(pv) && is.finite(b$riskMedianTrain) && pv >= b$riskMedianTrain) "High Risk" else "Low Risk"
                pred_label_by_model[[b$method]] <- rg
                # Discordant heuristic: Event with Low Risk or long survivor censored with very High Risk
                ev_s <- if (!is.null(fr$evalEvent)) fr$evalEvent[s_idx] else 0L
                is_error_by_model[[b$method]] <- isTRUE((ev_s == 1L && identical(rg, "Low Risk")))
                error_mag_by_model[[b$method]] <- pandora_safe_num(abs(pv - (b$riskMedianTrain %||% b$predMedian)), 4L)
            } else {
                pred_label_by_model[[b$method]] <- as.character(signif(pv, 4L))
                resid_v <- if (is.finite(y_num_s) && is.finite(pv)) abs(y_num_s - pv) else NA_real_
                err_cut <- max(1e-9, stats::IQR(b$evalPreds, na.rm = TRUE))
                is_error_by_model[[b$method]] <- isTRUE(is.finite(resid_v) && resid_v > err_cut)
                error_mag_by_model[[b$method]] <- pandora_safe_num(resid_v, 4L)
            }
        }

        p_main <- primary_b$evalPreds[s_idx]
        border_dist <- if (identical(om$outcomeMode, "classification")) {
            abs((p_main %||% 0.5) - 0.5)
        } else if (identical(om$outcomeMode, "survival")) {
            abs((p_main %||% 0) - (primary_b$riskMedianTrain %||% primary_b$predMedian))
        } else {
            abs((p_main %||% 0) - primary_b$predMedian)
        }

        list(
            rowIndex = s_idx,
            sampleId = sid,
            trueOutcome = true_disp,
            primaryPrediction = pandora_safe_num(p_main, 5L),
            primaryPredictedLabel = pred_label_by_model[[primary_b$method]],
            primaryIsError = isTRUE(is_error_by_model[[primary_b$method]]),
            primaryErrorMagnitude = error_mag_by_model[[primary_b$method]],
            borderlineDistance = pandora_safe_num(border_dist, 5L),
            predictionsByModel = preds_by_model,
            predictedLabelByModel = pred_label_by_model,
            isErrorByModel = is_error_by_model,
            errorMagnitudeByModel = error_mag_by_model
        )
    }))

    target_classes <- if (nrow(om$classes) > 0L) {
        unname(lapply(seq_len(nrow(om$classes)), function(k) {
            list(
                id = om$classes$id[k],
                remapped = om$classes$class_remapped[k],
                original = om$classes$class_original[k]
            )
        }))
    } else list()

    list(
        outcomeMode = om$outcomeMode,
        outcomeLabel = om$outcomeDisplay,
        yAxisLabel = om$yAxisLabel,
        targetClassRemapped = om$targetClassRemapped,
        targetClassOriginal = om$targetClassOriginal,
        targetClasses = target_classes,
        evalSource = fr$evalSource,
        nEval = n_samples,
        modelsSummary = models_summary,
        featureCatalog = feature_catalog,
        samples = samples_list
    )
}

# ------------------------------------------------------------------------------
# Mode 1: 1D Feature Effects (PDP + ICE, Centered c-ICE, 1D ALE, Multi-Model)
# ------------------------------------------------------------------------------
pandora_compute_1d_effects <- function(bundles, selected_features, settings = list()) {
    grid_size <- suppressWarnings(as.integer(settings$gridSize %||% 20L)[1L])
    if (is.na(grid_size) || grid_size < 10L) grid_size <- 10L
    if (grid_size > 40L) grid_size <- 40L

    max_ice <- suppressWarnings(as.integer(settings$maxIceCurves %||% 60L)[1L])
    if (is.na(max_ice) || max_ice < 15L) max_ice <- 15L
    if (max_ice > 120L) max_ice <- 120L

    by_model <- list()
    tasks <- list()

    for (bi in seq_along(bundles)) {
        b <- bundles[[bi]]
        if (is.null(b$imlPredictor)) next
        by_model[[b$method]] <- list()
        model_feats <- intersect(selected_features, b$frames$modelInputCols)
        for (feat_rem in model_feats) {
            tasks[[length(tasks) + 1L]] <- list(b_idx = bi, feat_rem = feat_rem)
        }
    }

    eval_1d_task <- function(task) {
        b <- bundles[[task$b_idx]]
        fr <- b$frames
        feat_rem <- task$feat_rem
        local_csv_rows <- list()

            disp_lbl <- unname(fr$renameDisplay[[feat_rem]])
            san_lbl <- unname(fr$renameSanitized[[feat_rem]])
            st <- fr$trainStats[[feat_rem]]
            is_num <- isTRUE(st$isNumeric)

            # 1) PDP + ICE
            fe_pdp <- tryCatch(
                suppressWarnings(iml::FeatureEffect$new(b$imlPredictor, feature = feat_rem, method = "pdp+ice", grid.size = grid_size)),
                error = function(e) NULL
            )
            # 2) 1D ALE
            fe_ale <- tryCatch(
                suppressWarnings(iml::FeatureEffect$new(b$imlPredictor, feature = feat_rem, method = "ale", grid.size = grid_size)),
                error = function(e) NULL
            )

            if (is.null(fe_pdp) || is.null(fe_pdp$results) || nrow(fe_pdp$results) == 0L) {
                return(NULL)
            }

            res_df <- as.data.frame(fe_pdp$results, stringsAsFactors = FALSE)
            pdp_rows <- res_df[res_df$.type == "pdp", , drop = FALSE]
            ice_rows <- res_df[res_df$.type == "ice", , drop = FALSE]

            if (is_num) {
                pdp_rows[[feat_rem]] <- as.numeric(pdp_rows[[feat_rem]])
                pdp_rows <- pdp_rows[order(pdp_rows[[feat_rem]]), , drop = FALSE]
                grid_x <- as.numeric(pdp_rows[[feat_rem]])
            } else {
                grid_x <- as.character(pdp_rows[[feat_rem]])
            }
            pdp_y <- as.numeric(pdp_rows$.value)
            n_grid <- length(grid_x)

            # Build full cohort ICE matrix (n_samples x n_grid)
            ice_ids <- sort(unique(as.integer(ice_rows$.id)))
            n_ice_total <- length(ice_ids)
            ice_mat <- matrix(NA_real_, nrow = n_ice_total, ncol = n_grid)
            if (n_ice_total > 0L && n_grid > 0L) {
                for (g_i in seq_len(n_grid)) {
                    gx <- grid_x[g_i]
                    sub_g <- if (is_num) {
                        ice_rows[abs(as.numeric(ice_rows[[feat_rem]]) - gx) <= 1e-9, , drop = FALSE]
                    } else {
                        ice_rows[as.character(ice_rows[[feat_rem]]) == gx, , drop = FALSE]
                    }
                    if (nrow(sub_g) > 0L) {
                        m_pos <- match(as.integer(sub_g$.id), ice_ids)
                        ok_p <- !is.na(m_pos)
                        ice_mat[m_pos[ok_p], g_i] <- as.numeric(sub_g$.value[ok_p])
                    }
                }
            }

            # Anchor index at p10 (for numeric) or 1st level (for categorical) for centered ICE (c-ICE)
            anchor_idx <- 1L
            if (is_num && n_grid >= 2L && is.finite(st$p10)) {
                anchor_idx <- which.min(abs(grid_x - st$p10))[1L] %||% 1L
            }
            anchor_vec <- if (nrow(ice_mat) > 0L) ice_mat[, anchor_idx] else numeric(0)
            c_ice_mat <- if (nrow(ice_mat) > 0L) sweep(ice_mat, 1L, anchor_vec, FUN = "-") else ice_mat
            c_pdp_y <- pdp_y - pdp_y[anchor_idx]

            q10 <- q25 <- q50 <- q75 <- q90 <- pdp_y
            cq25 <- cq75 <- c_pdp_y
            ice_sd_centered <- rep(0, n_grid)

            if (nrow(ice_mat) >= 2L) {
                for (g_i in seq_len(n_grid)) {
                    col_v <- ice_mat[, g_i]
                    ccol_v <- c_ice_mat[, g_i]
                    if (any(is.finite(col_v))) {
                        qv <- as.numeric(stats::quantile(col_v, probs = c(0.1, 0.25, 0.5, 0.75, 0.9), na.rm = TRUE, names = FALSE))
                        q10[g_i] <- qv[1L]; q25[g_i] <- qv[2L]; q50[g_i] <- qv[3L]; q75[g_i] <- qv[4L]; q90[g_i] <- qv[5L]
                    }
                    if (any(is.finite(ccol_v))) {
                        cqv <- as.numeric(stats::quantile(ccol_v, probs = c(0.25, 0.75), na.rm = TRUE, names = FALSE))
                        cq25[g_i] <- cqv[1L]; cq75[g_i] <- cqv[2L]
                        ice_sd_centered[g_i] <- stats::sd(ccol_v, na.rm = TRUE)
                    }
                }
            }

            # Subsample representative ICE curves stratified by baseline prediction
            keep_rows <- seq_len(nrow(ice_mat))
            if (nrow(ice_mat) > max_ice) {
                ord_p <- order(b$evalPreds[ice_ids], seq_along(ice_ids))
                pick_pos <- unique(round(seq(1, length(ord_p), length.out = max_ice)))
                keep_rows <- sort(ord_p[pick_pos])
            }
            ice_curves_json <- unname(lapply(keep_rows, function(r_k) {
                orig_row_idx <- ice_ids[r_k]
                obs_x_val <- fr$evalX[[feat_rem]][orig_row_idx]
                list(
                    rowIndex = orig_row_idx,
                    sampleId = fr$sampleIds[orig_row_idx],
                    trueOutcome = as.character(fr$obsDisplay[orig_row_idx] %||% ""),
                    observedX = if (is_num) pandora_safe_num(obs_x_val, 5L) else as.character(obs_x_val),
                    observedPred = pandora_safe_num(b$evalPreds[orig_row_idx], 5L),
                    y = pandora_safe_num_vec(ice_mat[r_k, ], 5L),
                    cy = pandora_safe_num_vec(c_ice_mat[r_k, ], 5L)
                )
            }))

            # 1D ALE extraction + LOESS smooth trends
            loess_y <- if (is_num) pandora_safe_loess_vec(grid_x, pdp_y) else pdp_y
            c_loess_y <- if (is_num) pandora_safe_loess_vec(grid_x, c_pdp_y) else c_pdp_y

            ale_x <- list()
            ale_y <- list()
            ale_loess_y <- list()
            ale_delta <- NULL
            if (!is.null(fe_ale) && !is.null(fe_ale$results) && nrow(fe_ale$results) > 0L) {
                ale_df <- as.data.frame(fe_ale$results, stringsAsFactors = FALSE)
                if (is_num) {
                    ale_df[[feat_rem]] <- as.numeric(ale_df[[feat_rem]])
                    ale_df <- ale_df[order(ale_df[[feat_rem]]), , drop = FALSE]
                    ax_vec <- as.numeric(ale_df[[feat_rem]])
                    ay_vec <- as.numeric(ale_df$.value)
                    ale_x <- pandora_safe_num_vec(ax_vec, 5L)
                    ale_y <- pandora_safe_num_vec(ay_vec, 5L)
                    ale_loess_y <- pandora_safe_num_vec(pandora_safe_loess_vec(ax_vec, ay_vec), 5L)
                    if (length(ax_vec) >= 2L && is.finite(st$p10) && is.finite(st$p90)) {
                        ay_10 <- stats::approx(ax_vec, ay_vec, xout = st$p10, rule = 2)$y
                        ay_90 <- stats::approx(ax_vec, ay_vec, xout = st$p90, rule = 2)$y
                        ale_delta <- pandora_safe_num(ay_90 - ay_10, 5L)
                    }
                } else {
                    ale_x <- pandora_as_json_array(as.character(ale_df[[feat_rem]]))
                    ale_y <- pandora_safe_num_vec(ale_df$.value, 5L)
                    ale_loess_y <- ale_y
                }
            }

            # Quantitative effect metrics
            delta_p10_p90 <- if (is_num && n_grid >= 2L && is.finite(st$p10) && is.finite(st$p90)) {
                y10 <- stats::approx(grid_x, pdp_y, xout = st$p10, rule = 2)$y
                y90 <- stats::approx(grid_x, pdp_y, xout = st$p90, rule = 2)$y
                y90 - y10
            } else if (n_grid >= 2L) {
                pdp_y[n_grid] - pdp_y[1L]
            } else 0

            total_swing <- if (n_grid >= 2L) max(pdp_y, na.rm = TRUE) - min(pdp_y, na.rm = TRUE) else 0
            rho <- if (is_num && n_grid >= 3L && total_swing > 1e-7) {
                suppressWarnings(stats::cor(grid_x, pdp_y, method = "spearman", use = "complete.obs"))
            } else NA_real_

            diffs <- diff(pdp_y)
            pos_move <- sum(pmax(diffs, 0), na.rm = TRUE)
            neg_move <- sum(pmax(-diffs, 0), na.rm = TRUE)
            monotonic_ratio <- if ((pos_move + neg_move) > 1e-8) abs(pos_move - neg_move) / (pos_move + neg_move) else 1

            shape_label <- if (!is.finite(total_swing) || total_swing < 1e-5) {
                "Flat"
            } else if (!is_num) {
                "Categorical"
            } else if (is.finite(rho) && rho >= 0.85 && monotonic_ratio >= 0.75) {
                "Monotonic Increasing"
            } else if (is.finite(rho) && rho <= -0.85 && monotonic_ratio >= 0.75) {
                "Monotonic Decreasing"
            } else {
                "Non-Linear"
            }

            ice_hetero <- mean(ice_sd_centered[is.finite(ice_sd_centered)], na.rm = TRUE)
            if (!is.finite(ice_hetero)) ice_hetero <- 0
            has_interaction_signal <- isTRUE(ice_hetero > 0.015 && (ice_hetero / max(total_swing, 0.04)) > 0.35)

            # Sample rug points (up to 160 points)
            rug_idx <- seq_len(nrow(fr$evalX))
            if (length(rug_idx) > 160L) {
                rug_idx <- unique(round(seq(1, nrow(fr$evalX), length.out = 160L)))
            }
            rug_pts <- unname(lapply(rug_idx, function(ri) {
                vx <- fr$evalX[[feat_rem]][ri]
                list(
                    sampleId = fr$sampleIds[ri],
                    x = if (is_num) pandora_safe_num(vx, 5L) else as.character(vx),
                    trueOutcome = as.character(fr$obsDisplay[ri] %||% ""),
                    pred = pandora_safe_num(b$evalPreds[ri], 5L)
                )
            }))

            feat_entry <- list(
                remapped = feat_rem,
                original = san_lbl,
                display = disp_lbl,
                isNumeric = is_num,
                anchorIndex = anchor_idx,
                anchorX = if (is_num) pandora_safe_num(grid_x[anchor_idx], 5L) else as.character(grid_x[anchor_idx]),
                gridX = if (is_num) pandora_safe_num_vec(grid_x, 5L) else pandora_as_json_array(grid_x),
                pdpY = pandora_safe_num_vec(pdp_y, 5L),
                cPdpY = pandora_safe_num_vec(c_pdp_y, 5L),
                loessY = pandora_safe_num_vec(loess_y, 5L),
                cLoessY = pandora_safe_num_vec(c_loess_y, 5L),
                q10 = pandora_safe_num_vec(q10, 5L),
                q25 = pandora_safe_num_vec(q25, 5L),
                q50 = pandora_safe_num_vec(q50, 5L),
                q75 = pandora_safe_num_vec(q75, 5L),
                q90 = pandora_safe_num_vec(q90, 5L),
                cQ25 = pandora_safe_num_vec(cq25, 5L),
                cQ75 = pandora_safe_num_vec(cq75, 5L),
                aleX = ale_x,
                aleY = ale_y,
                aleLoessY = ale_loess_y,
                iceCurves = ice_curves_json,
                rugPoints = rug_pts,
                quantiles = if (is_num) list(
                    min = pandora_safe_num(st$min, 5L),
                    p10 = pandora_safe_num(st$p10, 5L),
                    p25 = pandora_safe_num(st$p25, 5L),
                    p50 = pandora_safe_num(st$p50, 5L),
                    p75 = pandora_safe_num(st$p75, 5L),
                    p90 = pandora_safe_num(st$p90, 5L),
                    max = pandora_safe_num(st$max, 5L)
                ) else NULL,
                summary = list(
                    baselineMean = pandora_safe_num(b$predMean, 5L),
                    deltaP10P90 = pandora_safe_num(delta_p10_p90, 5L),
                    aleDeltaP10P90 = ale_delta,
                    totalSwing = pandora_safe_num(total_swing, 5L),
                    spearmanRho = pandora_safe_num(rho, 4L),
                    shape = shape_label,
                    direction = if (abs(delta_p10_p90) < 1e-5) "flat" else if (delta_p10_p90 > 0) "positive" else "negative",
                    iceHeterogeneity = pandora_safe_num(ice_hetero, 5L),
                    hasInteractionSignal = has_interaction_signal,
                    nIceTotal = n_ice_total,
                    nIceDisplayed = length(ice_curves_json)
                )
            )

            # Append tidy CSV rows
            for (g_i in seq_len(n_grid)) {
                local_csv_rows[[g_i]] <- data.frame(
                    model = b$method,
                    feature = disp_lbl,
                    feature_id = feat_rem,
                    grid_x = as.character(grid_x[g_i]),
                    pdp_mean = round(pdp_y[g_i], 6),
                    c_pdp_mean = round(c_pdp_y[g_i], 6),
                    ice_q25 = round(q25[g_i], 6),
                    ice_q50 = round(q50[g_i], 6),
                    ice_q75 = round(q75[g_i], 6),
                    delta_p10_p90 = round(delta_p10_p90, 6),
                    response_shape = shape_label,
                    ice_heterogeneity = round(ice_hetero, 6),
                    stringsAsFactors = FALSE
                )
            }
        list(method = b$method, feat_rem = feat_rem, entry = feat_entry, csv_rows = local_csv_rows)
    }

    task_results <- pandora_interp_lapply(tasks, eval_1d_task, fork_safe = pandora_bundles_fork_safe(bundles))
    csv_chunks <- list()
    for (tr in task_results) {
        if (is.null(tr)) next
        by_model[[tr$method]][[tr$feat_rem]] <- tr$entry
        if (length(tr$csv_rows) > 0L) {
            csv_chunks[[length(csv_chunks) + 1L]] <- tr$csv_rows
        }
    }
    csv_rows <- if (length(csv_chunks) > 0L) unlist(csv_chunks, recursive = FALSE) else list()
    csv_df <- if (length(csv_rows) > 0L) do.call(rbind, csv_rows) else data.frame()
    list(byModel = by_model, csvDf = csv_df)
}

# ------------------------------------------------------------------------------
# Mode 2: 2D Feature Interactions (Friedman H-Statistic + 2D ALE / 2D PDP)
# ------------------------------------------------------------------------------
pandora_compute_2d_interactions <- function(bundles, selected_features, settings = list()) {
    grid_2d <- suppressWarnings(as.integer(settings$gridSize2D %||% 15L)[1L])
    if (is.na(grid_2d) || grid_2d < 8L) grid_2d <- 8L
    if (grid_2d > 25L) grid_2d <- 25L

    req_pair <- as.character(unlist(settings$interactionPair %||% character(0)))
    req_focal <- trimws(as.character(settings$focalFeature %||% "")[1L])

    valid_bundles <- Filter(function(b) !is.null(b$imlPredictor) && length(b$frames$modelInputCols) >= 2L, bundles)

    eval_2d_bundle <- function(b, parallelize_surfaces = FALSE) {
        fr <- b$frames
        cols <- fr$modelInputCols
        local_csv_rows <- list()

        # Cap H-statistic screening predictor set to top 12 features so screening stays fast (<2s)
        cand_cols <- unique(c(intersect(selected_features, cols), head(b$rankedFeatures, 12L)))
        cand_cols <- head(cand_cols, min(12L, length(cand_cols)))
        if (length(cand_cols) < 2L) cand_cols <- head(cols, min(12L, length(cols)))

        # Build a lightweight sub-predictor if total columns > 15 so Interaction$new only perturbs candidate features
        ia_pred <- b$imlPredictor
        if (length(cols) > 15L) {
            fixed_df <- fr$evalX
            ia_pred <- tryCatch(
                iml::Predictor$new(
                    model = b$rawFit,
                    data = fr$evalX[, cand_cols, drop = FALSE],
                    y = fr$yNumeric,
                    predict.function = function(m, newdata) {
                        full_nd <- fixed_df[rep(1L, nrow(newdata)), , drop = FALSE]
                        if (nrow(newdata) == nrow(fixed_df)) {
                            full_nd <- fixed_df
                        }
                        for (cc in cand_cols) {
                            full_nd[[cc]] <- newdata[[cc]]
                        }
                        data.frame(score = as.numeric(b$predictScalarFn(full_nd)))
                    }
                ),
                error = function(e) b$imlPredictor
            )
        }

        overall_h <- list()
        ia_overall <- tryCatch(
            suppressWarnings(iml::Interaction$new(ia_pred, grid.size = 10L)),
            error = function(e) NULL
        )
        if (!is.null(ia_overall) && !is.null(ia_overall$results) && nrow(ia_overall$results) > 0L) {
            ia_df <- as.data.frame(ia_overall$results, stringsAsFactors = FALSE)
            ia_df$.interaction <- suppressWarnings(as.numeric(ia_df$.interaction))
            ia_df$.interaction[!is.finite(ia_df$.interaction)] <- 0
            ia_df <- ia_df[order(-ia_df$.interaction), , drop = FALSE]
            overall_h <- unname(lapply(seq_len(nrow(ia_df)), function(r) {
                f_rem <- as.character(ia_df$.feature[r])
                list(
                    remapped = f_rem,
                    original = unname(fr$renameSanitized[[f_rem]] %||% f_rem),
                    display = unname(fr$renameDisplay[[f_rem]] %||% f_rem),
                    hScore = pandora_safe_num(pmin(pmax(ia_df$.interaction[r], 0), 1), 4L)
                )
            }))
        }

        # Resolve focal feature & pairwise H-scores
        focal_rem <- NULL
        if (nzchar(req_focal)) {
            focal_rem <- pandora_resolve_requested_features(req_focal, b, default_n = 1L, max_n = 1L)[1L]
        }
        if (is.null(focal_rem) && length(req_pair) >= 1L) {
            focal_rem <- pandora_resolve_requested_features(req_pair[1L], b, default_n = 1L, max_n = 1L)[1L]
        }
        if (is.null(focal_rem) && length(overall_h) > 0L) {
            focal_rem <- overall_h[[1L]]$remapped
        }
        if (is.null(focal_rem) || !(focal_rem %in% cand_cols)) {
            focal_rem <- cand_cols[1L]
        }

        pairwise_h <- list()
        ia_pair <- tryCatch(
            suppressWarnings(iml::Interaction$new(ia_pred, feature = focal_rem, grid.size = 10L)),
            error = function(e) NULL
        )
        if (!is.null(ia_pair) && !is.null(ia_pair$results) && nrow(ia_pair$results) > 0L) {
            p_df <- as.data.frame(ia_pair$results, stringsAsFactors = FALSE)
            p_df$.interaction <- suppressWarnings(as.numeric(p_df$.interaction))
            p_df$.interaction[!is.finite(p_df$.interaction)] <- 0
            p_df <- p_df[order(-p_df$.interaction), , drop = FALSE]
            pairwise_h <- unname(lapply(seq_len(nrow(p_df)), function(r) {
                parts <- strsplit(as.character(p_df$.feature[r]), ":", fixed = TRUE)[[1L]]
                partner_rem <- setdiff(parts, focal_rem)[1L] %||% parts[1L]
                list(
                    focalRemapped = focal_rem,
                    focalDisplay = unname(fr$renameDisplay[[focal_rem]] %||% focal_rem),
                    partnerRemapped = partner_rem,
                    partnerOriginal = unname(fr$renameSanitized[[partner_rem]] %||% partner_rem),
                    partnerDisplay = unname(fr$renameDisplay[[partner_rem]] %||% partner_rem),
                    pairLabel = paste0(unname(fr$renameDisplay[[focal_rem]] %||% focal_rem), " × ", unname(fr$renameDisplay[[partner_rem]] %||% partner_rem)),
                    hScore = pandora_safe_num(pmin(pmax(p_df$.interaction[r], 0), 1), 4L)
                )
            }))
        }

        # Resolve (feat1, feat2) for 2D joint surface
        feat1 <- focal_rem
        feat2 <- NULL
        if (length(req_pair) >= 2L) {
            res_p <- pandora_resolve_requested_features(req_pair[1:2], b, default_n = 2L, max_n = 2L)
            if (length(res_p) >= 2L) {
                feat1 <- res_p[1L]
                feat2 <- res_p[2L]
            }
        }
        if (is.null(feat2) && length(pairwise_h) > 0L) {
            feat2 <- pairwise_h[[1L]]$partnerRemapped
        }
        if (is.null(feat2) || identical(feat1, feat2) || !(feat2 %in% cols)) {
            alt_pool <- setdiff(c(selected_features, b$rankedFeatures, cols), feat1)
            feat2 <- intersect(alt_pool, cols)[1L]
        }

        # Compute both 2D ALE and 2D PDP surfaces on (feat1, feat2) for instant client-side switching!
        build_surface_payload <- function(surf_method) {
            fe2 <- tryCatch(
                suppressWarnings(iml::FeatureEffect$new(b$imlPredictor, feature = c(feat1, feat2), method = surf_method, grid.size = grid_2d)),
                error = function(e) NULL
            )
            if (is.null(fe2) || is.null(fe2$results) || nrow(fe2$results) == 0L) {
                return(NULL)
            }
            s_df <- as.data.frame(fe2$results, stringsAsFactors = FALSE)
            val_col <- if (".ale" %in% names(s_df)) ".ale" else ".value"
            if (!(val_col %in% names(s_df))) return(NULL)

            is_num1 <- isTRUE(fr$trainStats[[feat1]]$isNumeric)
            is_num2 <- isTRUE(fr$trainStats[[feat2]]$isNumeric)

            xv <- if (is_num1) round(as.numeric(s_df[[feat1]]), 5) else as.character(s_df[[feat1]])
            yv <- if (is_num2) round(as.numeric(s_df[[feat2]]), 5) else as.character(s_df[[feat2]])
            zv <- suppressWarnings(as.numeric(s_df[[val_col]]))

            ux <- if (is_num1) sort(unique(xv[is.finite(xv)])) else unique(xv)
            uy <- if (is_num2) sort(unique(yv[is.finite(yv)])) else unique(yv)

            # Convex-hull support check using combined observed train + eval samples (prevents 2D extrapolation artifacts)
            hull_res <- list(inside = rep(TRUE, nrow(s_df)), hull = list())
            if (is_num1 && is_num2) {
                ref_x <- c(as.numeric(fr$trainX[[feat1]]), as.numeric(fr$evalX[[feat1]]))
                ref_y <- c(as.numeric(fr$trainX[[feat2]]), as.numeric(fr$evalX[[feat2]]))
                hull_res <- pandora_points_in_convex_hull(xv, yv, ref_x, ref_y)
            }

            cells <- list()
            in_hull_count <- 0L
            for (r_i in seq_len(nrow(s_df))) {
                if (!is.finite(zv[r_i])) next
                xi <- match(xv[r_i], ux) - 1L
                yi <- match(yv[r_i], uy) - 1L
                if (!is.na(xi) && !is.na(yi)) {
                    ih_flag <- if (isTRUE(hull_res$inside[r_i])) 1L else 0L
                    if (ih_flag == 1L) in_hull_count <- in_hull_count + 1L
                    cells[[length(cells) + 1L]] <- list(xi, yi, round(zv[r_i], 5), ih_flag)
                }
            }
            fin_z <- zv[is.finite(zv)]
            z_min <- if (length(fin_z) > 0L) min(fin_z) else 0
            z_max <- if (length(fin_z) > 0L) max(fin_z) else 0
            in_hull_pct <- if (length(cells) > 0L) round(100 * in_hull_count / length(cells), 1) else 100
            list(
                surfaceMethod = surf_method,
                xCategories = pandora_as_json_array(as.character(ux)),
                yCategories = pandora_as_json_array(as.character(uy)),
                xValues = if (is_num1) pandora_safe_num_vec(ux, 5L) else pandora_as_json_array(ux),
                yValues = if (is_num2) pandora_safe_num_vec(uy, 5L) else pandora_as_json_array(uy),
                cells = cells,
                convexHullPolygon = hull_res$hull,
                inHullCoveragePct = in_hull_pct,
                zMin = pandora_safe_num(z_min, 5L),
                zMax = pandora_safe_num(z_max, 5L),
                jointSwing = pandora_safe_num(z_max - z_min, 5L),
                rawDf = s_df
            )
        }

        if (isTRUE(parallelize_surfaces)) {
            surf_pair <- pandora_interp_lapply(c("ale", "pdp"), build_surface_payload, fork_safe = pandora_bundles_fork_safe(list(b)))
            ale2_surf <- surf_pair[[1L]]
            pdp2_surf <- surf_pair[[2L]]
        } else {
            ale2_surf <- build_surface_payload("ale")
            pdp2_surf <- build_surface_payload("pdp")
        }

        # Observed holdout sample coordinates for scatter overlay on 2D surface
        obs_idx <- seq_len(nrow(fr$evalX))
        if (length(obs_idx) > 200L) {
            obs_idx <- unique(round(seq(1, nrow(fr$evalX), length.out = 200L)))
        }
        is_n1 <- isTRUE(fr$trainStats[[feat1]]$isNumeric)
        is_n2 <- isTRUE(fr$trainStats[[feat2]]$isNumeric)
        obs_pts <- unname(lapply(obs_idx, function(ri) {
            list(
                sampleId = fr$sampleIds[ri],
                x = if (is_n1) pandora_safe_num(fr$evalX[[feat1]][ri], 5L) else as.character(fr$evalX[[feat1]][ri]),
                y = if (is_n2) pandora_safe_num(fr$evalX[[feat2]][ri], 5L) else as.character(fr$evalX[[feat2]][ri]),
                trueOutcome = as.character(fr$obsDisplay[ri] %||% ""),
                pred = pandora_safe_num(b$evalPreds[ri], 5L)
            )
        }))

        pair_h_val <- NULL
        if (length(pairwise_h) > 0L) {
            for (ph in pairwise_h) {
                if (identical(ph$partnerRemapped, feat2)) {
                    pair_h_val <- ph$hScore
                    break
                }
            }
        }

        if (length(overall_h) > 0L) {
            for (oh in overall_h) {
                local_csv_rows[[length(local_csv_rows) + 1L]] <- data.frame(
                    model = b$method,
                    type = "overall_H",
                    feature_1 = oh$display,
                    feature_2 = "(All other features)",
                    h_statistic = oh$hScore %||% 0,
                    stringsAsFactors = FALSE
                )
            }
        }
        if (length(pairwise_h) > 0L) {
            for (ph in pairwise_h) {
                local_csv_rows[[length(local_csv_rows) + 1L]] <- data.frame(
                    model = b$method,
                    type = "pairwise_H",
                    feature_1 = ph$focalDisplay,
                    feature_2 = ph$partnerDisplay,
                    h_statistic = ph$hScore %||% 0,
                    stringsAsFactors = FALSE
                )
            }
        }

        if (!is.null(ale2_surf)) ale2_surf$rawDf <- NULL
        if (!is.null(pdp2_surf)) pdp2_surf$rawDf <- NULL

        list(
            method = b$method,
            entry = list(
                focalFeature = list(
                    remapped = feat1,
                    original = unname(fr$renameSanitized[[feat1]] %||% feat1),
                    display = unname(fr$renameDisplay[[feat1]] %||% feat1),
                    isNumeric = is_n1
                ),
                partnerFeature = list(
                    remapped = feat2,
                    original = unname(fr$renameSanitized[[feat2]] %||% feat2),
                    display = unname(fr$renameDisplay[[feat2]] %||% feat2),
                    isNumeric = is_n2
                ),
                pairHScore = pair_h_val,
                overallH = overall_h,
                pairwiseH = pairwise_h,
                surfaces = list(
                    ale_2d = ale2_surf,
                    pdp_2d = pdp2_surf
                ),
                observedPoints = obs_pts
            ),
            csv_rows = local_csv_rows
        )
    }

    bundle_results <- if (length(valid_bundles) > 1L) {
        pandora_interp_lapply(
            valid_bundles,
            function(b) eval_2d_bundle(b, parallelize_surfaces = FALSE),
            fork_safe = pandora_bundles_fork_safe(valid_bundles)
        )
    } else if (length(valid_bundles) == 1L) {
        list(eval_2d_bundle(valid_bundles[[1L]], parallelize_surfaces = TRUE))
    } else {
        list()
    }

    by_model <- list()
    csv_chunks <- list()
    for (br in bundle_results) {
        if (is.null(br)) next
        by_model[[br$method]] <- br$entry
        if (length(br$csv_rows) > 0L) {
            csv_chunks[[length(csv_chunks) + 1L]] <- br$csv_rows
        }
    }
    csv_rows <- if (length(csv_chunks) > 0L) unlist(csv_chunks, recursive = FALSE) else list()
    csv_df <- if (length(csv_rows) > 0L) do.call(rbind, csv_rows) else data.frame()
    list(byModel = by_model, csvDf = csv_df)
}

# ------------------------------------------------------------------------------
# Helper: Convert partykit constparty tree into nested ECharts TreeChart JSON
# ------------------------------------------------------------------------------
pandora_party_to_tree_json <- function(party_obj, results_df, rename_map) {
    if (is.null(party_obj) || !requireNamespace("partykit", quietly = TRUE)) {
        return(NULL)
    }
    var_names <- names(partykit::data_party(party_obj))

    walk_node <- function(nd, edge_cond = "All Samples") {
        nid <- partykit::id_node(nd)
        kids <- partykit::kids_node(nd)
        sub_r <- results_df[results_df$.node == nid, , drop = FALSE]

        if (is.null(kids) || length(kids) == 0L) {
            # Terminal leaf
            n_leaf <- nrow(sub_r)
            mean_bb <- if (n_leaf > 0L) mean(as.numeric(sub_r$.y.hat), na.rm = TRUE) else NA_real_
            tree_hat <- if (n_leaf > 0L) as.numeric(sub_r$.y.hat.tree[1L]) else NA_real_
            lbl <- sprintf("%s\nLeaf #%d (n=%d)\nPred: %.3f", edge_cond, nid, n_leaf, tree_hat %||% 0)
            return(list(
                name = lbl,
                nodeId = nid,
                isLeaf = TRUE,
                condition = edge_cond,
                nSamples = n_leaf,
                prediction = pandora_safe_num(tree_hat, 4L),
                meanBlackBox = pandora_safe_num(mean_bb, 4L)
            ))
        }

        sp <- partykit::split_node(nd)
        sp_var_raw <- var_names[partykit::varid_split(sp)] %||% "Feature"
        sp_var <- unname(rename_map[[sp_var_raw]] %||% sp_var_raw)
        breaks_v <- partykit::breaks_split(sp)
        right_closed <- isTRUE(partykit::right_split(sp))

        child_nodes <- unname(lapply(seq_along(kids), function(k_i) {
            cond_k <- paste0(sp_var, " branch ", k_i)
            if (!is.null(breaks_v) && length(breaks_v) == 1L && length(kids) == 2L) {
                thr_txt <- signif(as.numeric(breaks_v[1L]), 4L)
                if (k_i == 1L) {
                    cond_k <- paste0(sp_var, if (right_closed) " <= " else " < ", thr_txt)
                } else {
                    cond_k <- paste0(sp_var, if (right_closed) " > " else " >= ", thr_txt)
                }
            }
            walk_node(kids[[k_i]], edge_cond = cond_k)
        }))

        n_sub <- sum(vapply(child_nodes, function(ch) as.integer(ch$nSamples %||% 0L), integer(1L)))
        node_lbl <- if (identical(edge_cond, "All Samples")) {
            sprintf("Root (n=%d)\nSplit: %s", n_sub, sp_var)
        } else {
            sprintf("%s\nSplit: %s", edge_cond, sp_var)
        }
        list(
            name = node_lbl,
            nodeId = nid,
            isLeaf = FALSE,
            condition = edge_cond,
            splitFeature = sp_var,
            nSamples = n_sub,
            children = child_nodes
        )
    }

    tryCatch(walk_node(partykit::node_party(party_obj), "All Samples"), error = function(e) NULL)
}

# ------------------------------------------------------------------------------
# Mode 3: Global Attribution & Decision-Tree Surrogate
# ------------------------------------------------------------------------------
pandora_compute_global_attribution <- function(bundles, settings = list()) {
    n_reps <- suppressWarnings(as.integer(settings$permutationReps %||% 5L)[1L])
    if (is.na(n_reps) || n_reps < 3L) n_reps <- 3L
    if (n_reps > 20L) n_reps <- 20L

    tree_depth <- suppressWarnings(as.integer(settings$surrogateDepth %||% 3L)[1L])
    if (is.na(tree_depth) || tree_depth < 2L) tree_depth <- 2L
    if (tree_depth > 4L) tree_depth <- 4L

    valid_bundles <- Filter(function(b) !is.null(b$imlPredictor), bundles)

    eval_global_bundle <- function(b, parallelize_surv = FALSE) {
        fr <- b$frames
        local_csv_rows <- list()

        loss_name <- if (identical(b$outcomeMeta$outcomeMode, "classification")) {
            "Brier Score Loss Increase (MSE)"
        } else if (identical(b$outcomeMeta$outcomeMode, "survival")) {
            "Concordance Drop (Δ C-Index)"
        } else {
            "Holdout RMSE Increase"
        }

        # 1) Holdout Permutation Loss Importance
        fi_df <- NULL
        if (identical(b$outcomeMeta$outcomeMode, "survival") &&
            !is.null(fr$evalTime) && !is.null(fr$evalEvent) &&
            sum(fr$evalEvent == 1L, na.rm = TRUE) >= 2L &&
            requireNamespace("survival", quietly = TRUE)) {
            # Direct exact C-Index permutation loop for Time-to-Event Survival models
            base_cidx <- tryCatch(
                as.numeric(survival::concordance(survival::Surv(fr$evalTime, fr$evalEvent) ~ b$evalPreds, reverse = TRUE)$concordance),
                error = function(e) NA_real_
            )
            if (is.finite(base_cidx)) {
                perm_fork_safe <- isTRUE(parallelize_surv) && pandora_bundles_fork_safe(list(b))
                perm_rows <- pandora_interp_lapply(seq_along(fr$modelInputCols), function(fi) {
                    cn <- fr$modelInputCols[fi]
                    has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
                    old_seed <- if (has_seed) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
                    on.exit({
                        if (has_seed) assign(".Random.seed", old_seed, envir = .GlobalEnv)
                        else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) rm(".Random.seed", envir = .GlobalEnv)
                    }, add = TRUE)
                    set.seed(3000L + as.integer(fi))
                    drops <- replicate(n_reps, {
                        x_p <- fr$evalX
                        x_p[[cn]] <- sample(x_p[[cn]])
                        p_perm <- b$predictScalarFn(x_p)
                        c_p <- tryCatch(
                            as.numeric(survival::concordance(survival::Surv(fr$evalTime, fr$evalEvent) ~ p_perm, reverse = TRUE)$concordance),
                            error = function(e) base_cidx
                        )
                        max(0, base_cidx - (if (is.finite(c_p)) c_p else base_cidx))
                    })
                    qs_d <- as.numeric(stats::quantile(drops, probs = c(0.05, 0.5, 0.95), na.rm = TRUE, names = FALSE))
                    data.frame(
                        feature = cn,
                        importance.05 = qs_d[1L],
                        importance = qs_d[2L],
                        importance.95 = qs_d[3L],
                        stringsAsFactors = FALSE
                    )
                }, fork_safe = perm_fork_safe)
                fi_df <- do.call(rbind, perm_rows)
            }
        }

        if (is.null(fi_df)) {
            fi_obj <- tryCatch(
                suppressWarnings(iml::FeatureImp$new(b$imlPredictor, loss = b$lossFn, compare = "difference", n.repetitions = n_reps)),
                error = function(e) {
                    tryCatch(suppressWarnings(iml::FeatureImp$new(b$imlPredictor, loss = "mae", compare = "difference", n.repetitions = n_reps)), error = function(e2) NULL)
                }
            )
            if (!is.null(fi_obj) && !is.null(fi_obj$results) && nrow(fi_obj$results) > 0L) {
                fi_df <- as.data.frame(fi_obj$results, stringsAsFactors = FALSE)
            }
        }

        imp_rows <- list()
        effective_k80 <- 0L

        if (!is.null(fi_df) && nrow(fi_df) > 0L) {
            fi_df$importance <- pmax(suppressWarnings(as.numeric(fi_df$importance)), 0)
            fi_df$importance.05 <- pmax(suppressWarnings(as.numeric(fi_df$importance.05)), 0)
            fi_df$importance.95 <- pmax(suppressWarnings(as.numeric(fi_df$importance.95)), 0)
            fi_df$importance[!is.finite(fi_df$importance)] <- 0
            fi_df <- fi_df[order(-fi_df$importance), , drop = FALSE]

            max_imp <- max(fi_df$importance, na.rm = TRUE)
            sum_imp <- sum(fi_df$importance, na.rm = TRUE)
            if (sum_imp > 1e-9) {
                cum_share <- cumsum(fi_df$importance) / sum_imp
                effective_k80 <- which(cum_share >= 0.80)[1L] %||% nrow(fi_df)
            }

            top_n_show <- min(30L, nrow(fi_df))
            for (r_i in seq_len(top_n_show)) {
                f_rem <- as.character(fi_df$feature[r_i])
                disp_f <- unname(fr$renameDisplay[[f_rem]] %||% f_rem)
                norm_v <- if (max_imp > 1e-9) 100 * (fi_df$importance[r_i] / max_imp) else 0
                imp_rows[[length(imp_rows) + 1L]] <- list(
                    rank = r_i,
                    remapped = f_rem,
                    original = unname(fr$renameSanitized[[f_rem]] %||% f_rem),
                    display = disp_f,
                    lossDrop = pandora_safe_num(fi_df$importance[r_i], 5L),
                    lossDropQ05 = pandora_safe_num(fi_df$importance.05[r_i], 5L),
                    lossDropQ95 = pandora_safe_num(fi_df$importance.95[r_i], 5L),
                    normalizedScore = pandora_safe_num(norm_v, 2L)
                )
                local_csv_rows[[length(local_csv_rows) + 1L]] <- data.frame(
                    model = b$method,
                    rank = r_i,
                    feature = disp_f,
                    feature_id = f_rem,
                    loss_increase_median = round(fi_df$importance[r_i], 6),
                    loss_increase_q05 = round(fi_df$importance.05[r_i], 6),
                    loss_increase_q95 = round(fi_df$importance.95[r_i], 6),
                    normalized_importance = round(norm_v, 2),
                    stringsAsFactors = FALSE
                )
            }
        }

        # 2) Global Decision-Tree Surrogate (iml::TreeSurrogate with small-cohort adaptive ctree controls)
        n_ev_rows <- nrow(fr$evalX)
        surr_tree_args <- if (n_ev_rows < 40L) {
            list(
                minsplit = max(4L, as.integer(floor(n_ev_rows / 4L))),
                minbucket = max(2L, as.integer(floor(n_ev_rows / 8L))),
                mincriterion = 0.65
            )
        } else {
            list(mincriterion = 0.85)
        }
        ts_obj <- tryCatch(
            suppressWarnings(iml::TreeSurrogate$new(b$imlPredictor, maxdepth = tree_depth, tree.args = surr_tree_args)),
            error = function(e) NULL
        )
        surrogate_payload <- NULL
        if (!is.null(ts_obj) && !is.null(ts_obj$results) && nrow(ts_obj$results) > 0L) {
            r2_val <- suppressWarnings(as.numeric(ts_obj$r.squared)[1L])
            if (is.na(r2_val) || !is.finite(r2_val)) r2_val <- if (isTRUE(b$isDegenerateFlat)) 1 else 0
            r2_val <- pmin(pmax(r2_val, 0), 1)

            ts_df <- as.data.frame(ts_obj$results, stringsAsFactors = FALSE)
            nodes_u <- sort(unique(as.integer(ts_df$.node)))
            n_tot <- nrow(ts_df)
            rules_list <- unname(lapply(nodes_u, function(nid) {
                sub_n <- ts_df[as.integer(ts_df$.node) == nid, , drop = FALSE]
                raw_path <- as.character(sub_n$.path[1L] %||% "")
                clean_rule <- pandora_replace_feature_tokens(raw_path, fr$renameDisplay)
                if (!nzchar(clean_rule)) clean_rule <- "All Samples (Single Root Leaf)"
                bb_vals <- suppressWarnings(as.numeric(sub_n$.y.hat))
                tr_val <- suppressWarnings(as.numeric(sub_n$.y.hat.tree[1L]))
                list(
                    nodeId = nid,
                    rule = clean_rule,
                    nSamples = nrow(sub_n),
                    pctSamples = pandora_safe_num(100 * nrow(sub_n) / max(1L, n_tot), 1L),
                    surrogatePrediction = pandora_safe_num(tr_val, 4L),
                    meanBlackBoxPrediction = pandora_safe_num(mean(bb_vals, na.rm = TRUE), 4L),
                    q25BlackBox = pandora_safe_num(stats::quantile(bb_vals, 0.25, na.rm = TRUE, names = FALSE), 4L),
                    q75BlackBox = pandora_safe_num(stats::quantile(bb_vals, 0.75, na.rm = TRUE, names = FALSE), 4L)
                )
            }))
            # Order rules from highest predicted score to lowest for quick clinical reading
            ord_r <- order(-vapply(rules_list, function(rl) as.numeric(rl$surrogatePrediction %||% -Inf), numeric(1L)))
            rules_list <- rules_list[ord_r]

            tree_json <- pandora_party_to_tree_json(ts_obj$tree, ts_df, fr$renameDisplay)
            surrogate_payload <- list(
                maxDepth = tree_depth,
                rSquared = pandora_safe_num(r2_val, 4L),
                nLeaves = length(rules_list),
                rules = rules_list,
                treeDiagram = tree_json
            )
        }

        list(
            method = b$method,
            entry = list(
                lossMetricLabel = loss_name,
                effectiveFeatures80Pct = effective_k80,
                permutationImportance = imp_rows,
                surrogate = surrogate_payload
            ),
            csv_rows = local_csv_rows
        )
    }

    bundle_results <- if (length(valid_bundles) > 1L) {
        pandora_interp_lapply(
            valid_bundles,
            function(b) eval_global_bundle(b, parallelize_surv = FALSE),
            fork_safe = pandora_bundles_fork_safe(valid_bundles)
        )
    } else if (length(valid_bundles) == 1L) {
        list(eval_global_bundle(valid_bundles[[1L]], parallelize_surv = TRUE))
    } else {
        list()
    }

    by_model <- list()
    csv_chunks <- list()
    for (br in bundle_results) {
        if (is.null(br)) next
        by_model[[br$method]] <- br$entry
        if (length(br$csv_rows) > 0L) {
            csv_chunks[[length(csv_chunks) + 1L]] <- br$csv_rows
        }
    }
    csv_rows <- if (length(csv_chunks) > 0L) unlist(csv_chunks, recursive = FALSE) else list()
    csv_df <- if (length(csv_rows) > 0L) do.call(rbind, csv_rows) else data.frame()
    list(byModel = by_model, csvDf = csv_df)
}

# ------------------------------------------------------------------------------
# Mode 4: Local Sample Explanations (iml::Shapley Waterfall + Universal LIME)
# ------------------------------------------------------------------------------
pandora_compute_local_explanations <- function(bundles, settings = list()) {
    if (length(bundles) == 0L) {
        return(list(byModel = list(), csvDf = data.frame()))
    }
    shap_samples <- suppressWarnings(as.integer(settings$shapleySampleSize %||% 60L)[1L])
    if (is.na(shap_samples) || shap_samples < 20L) shap_samples <- 20L
    if (shap_samples > 150L) shap_samples <- 150L

    top_k <- suppressWarnings(as.integer(settings$localTopFeatures %||% 10L)[1L])
    if (is.na(top_k) || top_k < 4L) top_k <- 4L
    if (top_k > 20L) top_k <- 20L

    local_method <- tolower(trimws(as.character(settings$localMethod %||% "both")[1L]))
    run_shap <- local_method %in% c("shapley", "both")
    run_lime <- local_method %in% c("lime", "both")

    primary_b <- bundles[[1L]]
    fr0 <- primary_b$frames
    n_eval <- nrow(fr0$evalX)

    # Resolve requested sample row indices (default to up to 3 informative samples: Highest, Lowest, Borderline)
    req_sids <- settings$sampleIds
    target_indices <- integer(0)
    if (!is.null(req_sids) && length(req_sids) > 0L) {
        num_sids <- suppressWarnings(as.integer(fr0$sampleIds))
        for (tok in unlist(req_sids)) {
            as_int <- suppressWarnings(as.integer(tok))
            if (!is.na(as_int) && as_int >= 1L && as_int <= n_eval && !(as_int %in% num_sids)) {
                target_indices <- c(target_indices, as_int)
            } else {
                m_i <- match(as.character(tok), fr0$sampleIds)
                if (!is.na(m_i)) {
                    target_indices <- c(target_indices, m_i)
                } else if (!is.na(as_int) && as_int >= 1L && as_int <= n_eval) {
                    target_indices <- c(target_indices, as_int)
                }
            }
        }
    }
    target_indices <- unique(target_indices[target_indices >= 1L & target_indices <= n_eval])
    if (length(target_indices) == 0L && n_eval > 0L) {
        p_vec <- primary_b$evalPreds
        hi_i <- which.max(p_vec)[1L] %||% 1L
        lo_i <- which.min(p_vec)[1L] %||% min(2L, n_eval)
        mid_target <- if (identical(primary_b$outcomeMeta$outcomeMode, "classification")) 0.5 else stats::median(p_vec, na.rm = TRUE)
        mid_i <- which.min(abs(p_vec - mid_target))[1L] %||% 1L
        target_indices <- unique(c(hi_i, mid_i, lo_i))
    }
    target_indices <- head(target_indices, 5L)

    by_model <- list()
    explainers <- vector("list", length(bundles))
    tasks <- list()

    for (bi in seq_along(bundles)) {
        b <- bundles[[bi]]
        if (is.null(b$imlPredictor)) next
        fr <- b$frames

        # Build LIME explainer once per model if needed
        if (run_lime && isTRUE(pandora_interp_ensure_lime_s3())) {
            explainers[[bi]] <- tryCatch(
                suppressWarnings(lime::lime(fr$trainX, b$limeWrapped, bin_continuous = TRUE, n_bins = 4)),
                error = function(e) {
                    tryCatch(suppressWarnings(lime::lime(fr$trainX, b$limeWrapped, bin_continuous = FALSE)), error = function(e2) NULL)
                }
            )
        }

        by_model[[b$method]] <- list(
            selectedSampleIds = pandora_as_json_array(fr$sampleIds[target_indices]),
            samples = list()
        )
        for (s_idx in target_indices) {
            tasks[[length(tasks) + 1L]] <- list(b_idx = bi, s_idx = s_idx)
        }
    }

    eval_local_task <- function(task) {
        b <- bundles[[task$b_idx]]
        fr <- b$frames
        lime_explainer <- explainers[[task$b_idx]]
        s_idx <- task$s_idx
        local_csv_rows <- list()

            sid <- fr$sampleIds[s_idx]
            x_row <- fr$evalX[s_idx, , drop = FALSE]
            pred_val <- b$evalPreds[s_idx]
            true_out <- as.character(fr$obsDisplay[s_idx] %||% "")

            # 1) Exact Monte-Carlo Shapley Values (iml::Shapley)
            shap_payload <- NULL
            if (run_shap) {
                sh_obj <- tryCatch({
                    set.seed(1000L + as.integer(s_idx))
                    suppressWarnings(iml::Shapley$new(b$imlPredictor, x.interest = x_row, sample.size = shap_samples))
                }, error = function(e) NULL)

                if (!is.null(sh_obj) && !is.null(sh_obj$results) && nrow(sh_obj$results) > 0L) {
                    sh_df <- as.data.frame(sh_obj$results, stringsAsFactors = FALSE)
                    sh_df$phi <- suppressWarnings(as.numeric(sh_df$phi))
                    sh_df$phi[!is.finite(sh_df$phi)] <- 0
                    sh_df$phi.var <- suppressWarnings(as.numeric(sh_df$phi.var))

                    baseline_v <- if (is.finite(b$predMean)) b$predMean else suppressWarnings(as.numeric(sh_obj$y.hat.average)[1L])
                    if (!is.finite(baseline_v)) baseline_v <- 0
                    interest_v <- if (is.finite(pred_val)) pred_val else suppressWarnings(as.numeric(sh_obj$y.hat.interest)[1L])
                    if (!is.finite(interest_v)) interest_v <- baseline_v

                    # Normalize Monte-Carlo Shapley attributions so sum(phi) == f(x) - E[f(X)] strictly
                    target_delta <- interest_v - baseline_v
                    raw_sum <- sum(sh_df$phi, na.rm = TRUE)
                    mc_gap <- target_delta - raw_sum
                    abs_sum <- sum(abs(sh_df$phi), na.rm = TRUE)
                    if (abs(mc_gap) > 1e-12) {
                        if (abs_sum > 1e-12) {
                            sh_df$phi <- sh_df$phi + mc_gap * (abs(sh_df$phi) / abs_sum)
                        } else if (nrow(sh_df) > 0L) {
                            sh_df$phi <- sh_df$phi + (mc_gap / nrow(sh_df))
                        }
                    }
                    sh_df <- sh_df[order(-abs(sh_df$phi)), , drop = FALSE]

                    k_take <- min(top_k, nrow(sh_df))
                    top_sh <- sh_df[seq_len(k_take), , drop = FALSE]
                    rem_count <- nrow(sh_df) - k_take
                    rem_phi <- if (rem_count > 0L) (target_delta - sum(top_sh$phi, na.rm = TRUE)) else 0

                    contribs <- vector("list", nrow(top_sh))
                    for (r_k in seq_len(nrow(top_sh))) {
                        f_rem <- as.character(top_sh$feature[r_k])
                        disp_f <- unname(fr$renameDisplay[[f_rem]] %||% f_rem)
                        raw_v <- x_row[[f_rem]][1L]
                        st <- fr$trainStats[[f_rem]]
                        val_str <- if (isTRUE(st$isNumeric)) as.character(signif(as.numeric(raw_v), 4L)) else as.character(raw_v)
                        pct_val <- if (isTRUE(st$isNumeric) && length(st$sortedValues) > 0L) {
                            round(100 * mean(st$sortedValues <= as.numeric(raw_v)))
                        } else NULL

                        local_csv_rows[[length(local_csv_rows) + 1L]] <- data.frame(
                            model = b$method,
                            sample_id = sid,
                            method = "Shapley",
                            true_outcome = true_out,
                            baseline = round(baseline_v, 6),
                            prediction = round(interest_v, 6),
                            feature = disp_f,
                            feature_value = val_str,
                            attribution = round(top_sh$phi[r_k], 6),
                            stringsAsFactors = FALSE
                        )

                        contribs[[r_k]] <- list(
                            remapped = f_rem,
                            original = unname(fr$renameSanitized[[f_rem]] %||% f_rem),
                            display = disp_f,
                            value = val_str,
                            featureValueLabel = paste0(disp_f, " = ", val_str),
                            cohortPercentile = pct_val,
                            phi = pandora_safe_num(top_sh$phi[r_k], 6L),
                            phiSD = pandora_safe_num(sqrt(pmax(top_sh$phi.var[r_k] %||% 0, 0)), 6L),
                            isRemainder = FALSE
                        )
                    }

                    if (rem_count > 0L) {
                        lbl_rem <- sprintf("Other %d features", rem_count)
                        contribs[[length(contribs) + 1L]] <- list(
                            remapped = "_other",
                            original = "Other_features",
                            display = lbl_rem,
                            value = "",
                            featureValueLabel = lbl_rem,
                            cohortPercentile = NULL,
                            phi = pandora_safe_num(rem_phi, 6L),
                            phiSD = NULL,
                            isRemainder = TRUE
                        )
                    }

                    shap_payload <- list(
                        baseline = pandora_safe_num(baseline_v, 5L),
                        prediction = pandora_safe_num(interest_v, 5L),
                        deltaFromBaseline = pandora_safe_num(interest_v - baseline_v, 5L),
                        sampleSize = shap_samples,
                        contributions = contribs
                    )
                }
            }

            # 2) Universal LIME Explanation
            lime_payload <- NULL
            if (run_lime && !is.null(lime_explainer)) {
                n_lf <- min(top_k, ncol(fr$trainX))
                l_exp <- tryCatch({
                    set.seed(2000L + as.integer(s_idx))
                    if (identical(b$outcomeMeta$outcomeMode, "classification")) {
                        lbl_target <- b$outcomeMeta$targetClassOriginal
                        suppressWarnings(lime::explain(x_row, lime_explainer, labels = lbl_target, n_features = n_lf, n_permutations = 1500L))
                    } else {
                        suppressWarnings(lime::explain(x_row, lime_explainer, n_features = n_lf, n_permutations = 1500L))
                    }
                }, error = function(e) NULL)

                if (!is.null(l_exp) && nrow(l_exp) > 0L) {
                    l_df <- as.data.frame(l_exp, stringsAsFactors = FALSE)
                    l_df$feature_weight <- suppressWarnings(as.numeric(l_df$feature_weight))
                    l_df$feature_weight[!is.finite(l_df$feature_weight)] <- 0
                    l_df <- l_df[order(-abs(l_df$feature_weight)), , drop = FALSE]

                    r2_l <- suppressWarnings(as.numeric(l_df$model_r2[1L]))
                    icpt_l <- suppressWarnings(as.numeric(l_df$model_intercept[1L]))
                    mpred_l <- suppressWarnings(as.numeric(l_df$model_prediction[1L]))

                    l_bars <- vector("list", nrow(l_df))
                    for (r_k in seq_len(nrow(l_df))) {
                        f_rem <- as.character(l_df$feature[r_k])
                        disp_f <- unname(fr$renameDisplay[[f_rem]] %||% f_rem)
                        clean_desc <- pandora_replace_feature_tokens(l_df$feature_desc[r_k], fr$renameDisplay)
                        raw_v <- as.character(l_df$feature_value[r_k] %||% "")

                        local_csv_rows[[length(local_csv_rows) + 1L]] <- data.frame(
                            model = b$method,
                            sample_id = sid,
                            method = "LIME",
                            true_outcome = true_out,
                            baseline = round(icpt_l %||% b$predMean, 6),
                            prediction = round(pred_val, 6),
                            feature = clean_desc,
                            feature_value = raw_v,
                            attribution = round(l_df$feature_weight[r_k], 6),
                            stringsAsFactors = FALSE
                        )

                        l_bars[[r_k]] <- list(
                            remapped = f_rem,
                            original = unname(fr$renameSanitized[[f_rem]] %||% f_rem),
                            display = disp_f,
                            ruleDescription = clean_desc,
                            value = raw_v,
                            weight = pandora_safe_num(l_df$feature_weight[r_k], 6L)
                        )
                    }

                    lime_payload <- list(
                        localR2 = pandora_safe_num(r2_l, 4L),
                        intercept = pandora_safe_num(icpt_l, 5L),
                        localPrediction = pandora_safe_num(mpred_l, 5L),
                        blackBoxPrediction = pandora_safe_num(pred_val, 5L),
                        contributions = l_bars
                    )
                }
            }

            list(
                method = b$method,
                sid = sid,
                entry = list(
                    rowIndex = s_idx,
                    sampleId = sid,
                    trueOutcome = true_out,
                    prediction = pandora_safe_num(pred_val, 5L),
                    baselineMean = pandora_safe_num(b$predMean, 5L),
                    shapley = shap_payload,
                    lime = lime_payload
                ),
                csv_rows = local_csv_rows
            )
    }

    task_results <- pandora_interp_lapply(tasks, eval_local_task, fork_safe = pandora_bundles_fork_safe(bundles))
    csv_chunks <- list()
    for (tr in task_results) {
        if (is.null(tr)) next
        by_model[[tr$method]]$samples[[tr$sid]] <- tr$entry
        if (length(tr$csv_rows) > 0L) {
            csv_chunks[[length(csv_chunks) + 1L]] <- tr$csv_rows
        }
    }
    csv_rows <- if (length(csv_chunks) > 0L) unlist(csv_chunks, recursive = FALSE) else list()
    csv_df <- if (length(csv_rows) > 0L) do.call(rbind, csv_rows) else data.frame()
    list(byModel = by_model, csvDf = csv_df)
}
