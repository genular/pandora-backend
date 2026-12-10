compute_pr_curve_data <- function(binary_obs, scores, label, max_points = 400L) {
    obs_num <- suppressWarnings(as.integer(binary_obs))
    scr_num <- suppressWarnings(as.numeric(scores))
    valid <- !is.na(obs_num) & (obs_num %in% c(0L, 1L)) & is.finite(scr_num)
    if (!any(valid)) {
        return(NULL)
    }
    y <- obs_num[valid]
    s <- scr_num[valid]
    n_pos <- sum(y == 1L)
    n_neg <- sum(y == 0L)
    if (n_pos < 1L || n_neg < 1L) {
        return(NULL)
    }

    pr_obj <- tryCatch(
        PRROC::pr.curve(scores.class0 = s[y == 1L], scores.class1 = s[y == 0L], curve = TRUE),
        error = function(e) NULL
    )
    if (is.null(pr_obj) || is.null(pr_obj$curve) || nrow(pr_obj$curve) < 1L) {
        return(NULL)
    }

    prevalence <- n_pos / (n_pos + n_neg)
    mat <- pr_obj$curve
    curve_df <- data.frame(
        Recall = as.numeric(mat[, 1L]),
        Precision = as.numeric(mat[, 2L]),
        Threshold = as.numeric(mat[, 3L]),
        Group = as.character(label),
        stringsAsFactors = FALSE
    )
    curve_df <- curve_df[is.finite(curve_df$Recall) & is.finite(curve_df$Precision), , drop = FALSE]
    if (nrow(curve_df) < 1L) {
        return(NULL)
    }
    curve_df <- curve_df[order(curve_df$Recall, -curve_df$Precision), , drop = FALSE]

    n_pts <- nrow(curve_df)
    ds_idx <- if (n_pts > max_points) unique(round(seq(1, n_pts, length.out = max_points))) else seq_len(n_pts)
    ds_df <- curve_df[ds_idx, , drop = FALSE]
    pts_list <- lapply(seq_len(nrow(ds_df)), function(k) {
        list(
            recall = round(ds_df$Recall[k], 5),
            precision = round(ds_df$Precision[k], 5),
            threshold = if (is.finite(ds_df$Threshold[k])) round(ds_df$Threshold[k], 5) else NA_real_
        )
    })

    list(
        curve_df = curve_df,
        summary = list(
            label = as.character(label),
            prAucIntegral = as.numeric(pr_obj$auc.integral),
            prAucDavisGoadrich = as.numeric(pr_obj$auc.davis.goadrich),
            prevalenceBaseline = as.numeric(prevalence),
            nPos = as.integer(n_pos),
            nNeg = as.integer(n_neg),
            points = pts_list
        )
    )
}

plot_pr_curves <- function(pr_df, legend_labels, prevalence, title, subtitle, settings, tmp_hash) {
    if (is.null(pr_df) || !is.data.frame(pr_df) || nrow(pr_df) < 1L) {
        return(FALSE)
    }

    pr_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(pr_theme_fn())

    grp_levels <- if (is.factor(pr_df$Group)) levels(pr_df$Group) else sort(unique(as.character(pr_df$Group)))
    n_grps <- max(1L, length(grp_levels))
    curve_colors <- setNames(build_roc_palette(n_grps, settings$colorPalette), grp_levels)
    if (is.null(legend_labels) || length(legend_labels) == 0L) {
        legend_labels <- setNames(grp_levels, grp_levels)
    }

    prev_val <- suppressWarnings(as.numeric(prevalence)[1L])
    p <- ggplot(pr_df, aes(x = Recall, y = Precision, color = Group)) +
        geom_line(linewidth = 1) +
        coord_cartesian(xlim = c(0, 1), ylim = c(0, 1)) +
        scale_color_manual(values = curve_colors, labels = legend_labels) +
        labs(
            title = title,
            subtitle = subtitle,
            x = "Recall (Sensitivity)",
            y = "Precision (PPV)",
            color = "PR-AUC (Integral)"
        ) +
        pr_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        guides(color = guide_legend(ncol = if (n_grps <= 2L) n_grps else 2L, byrow = TRUE))

    if (is.finite(prev_val) && prev_val >= 0 && prev_val <= 1) {
        lbl_y <- if (prev_val < 0.90) prev_val + 0.035 else prev_val - 0.06
        p <- p +
            geom_hline(yintercept = prev_val, linetype = "dashed", color = "#64748b", linewidth = 0.75) +
            annotate(
                "text",
                x = 0.02,
                y = lbl_y,
                label = sprintf("Prevalence baseline = %.3f", prev_val),
                hjust = 0,
                vjust = 0,
                size = 3.4,
                color = "#475569"
            )
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(p)
    grDevices::dev.off()

    return(tmp_path)
}

compute_threshold_explorer <- function(binary_obs, probs) {
    obs_num <- suppressWarnings(as.integer(binary_obs))
    p_num <- suppressWarnings(as.numeric(probs))
    valid <- !is.na(obs_num) & (obs_num %in% c(0L, 1L)) & is.finite(p_num)
    if (!any(valid)) {
        return(NULL)
    }
    y <- obs_num[valid]
    p <- p_num[valid]
    n_total <- length(y)
    n_pos <- as.integer(sum(y == 1L))
    n_neg <- as.integer(sum(y == 0L))
    if (n_total < 1L || n_pos < 1L || n_neg < 1L) {
        return(NULL)
    }

    thresholds <- round(seq(0.01, 0.99, by = 0.01), 2)
    grid <- vector("list", length(thresholds))
    sens_vec <- numeric(length(thresholds))
    spec_vec <- numeric(length(thresholds))
    f1_vec <- numeric(length(thresholds))
    j_vec <- numeric(length(thresholds))

    for (i in seq_along(thresholds)) {
        thr <- thresholds[i]
        pred_pos <- as.integer(p >= thr)
        tp <- as.integer(sum(pred_pos == 1L & y == 1L))
        fp <- as.integer(sum(pred_pos == 1L & y == 0L))
        fn <- as.integer(sum(pred_pos == 0L & y == 1L))
        tn <- as.integer(sum(pred_pos == 0L & y == 0L))

        sens <- if ((tp + fn) > 0L) tp / (tp + fn) else NA_real_
        spec <- if ((tn + fp) > 0L) tn / (tn + fp) else NA_real_
        ppv <- if ((tp + fp) > 0L) tp / (tp + fp) else NA_real_
        npv <- if ((tn + fn) > 0L) tn / (tn + fn) else NA_real_
        f1 <- if ((2L * tp + fp + fn) > 0L) (2.0 * tp) / (2.0 * tp + fp + fn) else NA_real_
        acc <- (tp + tn) / n_total
        bal_acc <- if (is.finite(sens) && is.finite(spec)) 0.5 * (sens + spec) else NA_real_
        youden_j <- if (is.finite(sens) && is.finite(spec)) sens + spec - 1.0 else NA_real_

        sens_vec[i] <- sens
        spec_vec[i] <- spec
        f1_vec[i] <- f1
        j_vec[i] <- youden_j

        grid[[i]] <- list(
            threshold = thr,
            tp = tp,
            fp = fp,
            fn = fn,
            tn = tn,
            sensitivity = sens,
            specificity = spec,
            ppv = ppv,
            npv = npv,
            f1 = f1,
            accuracy = acc,
            balancedAccuracy = bal_acc,
            youdenJ = youden_j
        )
    }

    pick_tie_closest_050 <- function(cands) {
        if (length(cands) <= 1L) return(cands[1L])
        cands[which.min(abs(thresholds[cands] - 0.50))]
    }

    idx_050 <- which.min(abs(thresholds - 0.50))

    max_j <- suppressWarnings(max(j_vec[is.finite(j_vec)]))
    idx_youden <- if (is.finite(max_j)) pick_tie_closest_050(which(is.finite(j_vec) & abs(j_vec - max_j) < 1e-12)) else idx_050

    max_f1 <- suppressWarnings(max(f1_vec[is.finite(f1_vec)]))
    idx_f1 <- if (is.finite(max_f1)) pick_tie_closest_050(which(is.finite(f1_vec) & abs(f1_vec - max_f1) < 1e-12)) else idx_050

    s90_cands <- which(is.finite(sens_vec) & sens_vec >= 0.90)
    if (length(s90_cands) > 0L) {
        best_sp <- max(spec_vec[s90_cands], na.rm = TRUE)
        top_s90 <- s90_cands[abs(spec_vec[s90_cands] - best_sp) < 1e-12]
        idx_sens90 <- max(top_s90)
    } else {
        best_se <- max(sens_vec, na.rm = TRUE)
        idx_sens90 <- min(which(is.finite(sens_vec) & abs(sens_vec - best_se) < 1e-12))
    }

    sp90_cands <- which(is.finite(spec_vec) & spec_vec >= 0.90)
    if (length(sp90_cands) > 0L) {
        best_se <- max(sens_vec[sp90_cands], na.rm = TRUE)
        top_sp90 <- sp90_cands[abs(sens_vec[sp90_cands] - best_se) < 1e-12]
        idx_spec90 <- min(top_sp90)
    } else {
        best_sp <- max(spec_vec, na.rm = TRUE)
        idx_spec90 <- max(which(is.finite(spec_vec) & abs(spec_vec - best_sp) < 1e-12))
    }

    list(
        nPos = n_pos,
        nNeg = n_neg,
        nTotal = as.integer(n_total),
        prevalence = n_pos / n_total,
        grid = grid,
        presets = list(
            default_050 = grid[[idx_050]],
            youden = grid[[idx_youden]],
            f1 = grid[[idx_f1]],
            sens90 = grid[[idx_sens90]],
            spec90 = grid[[idx_spec90]]
        )
    )
}

derive_eval_sample_ids <- function(eval_df, n_fallback = 0L) {
    if (!is.null(eval_df) && is.data.frame(eval_df) && nrow(eval_df) > 0L) {
        raw_rnames <- rownames(eval_df)
        has_named <- !is.null(raw_rnames) &&
            length(raw_rnames) == nrow(eval_df) &&
            !identical(raw_rnames, as.character(seq_len(nrow(eval_df))))
        if (has_named) {
            return(as.character(raw_rnames))
        }
        return(sprintf("Sample_%03d", seq_len(nrow(eval_df))))
    }
    if (n_fallback > 0L) {
        return(sprintf("Sample_%03d", seq_len(as.integer(n_fallback))))
    }
    character(0)
}

downsample_roc_points <- function(roc_df, max_points = 300L) {
    if (is.null(roc_df) || !is.data.frame(roc_df) || nrow(roc_df) < 1L) {
        return(list())
    }
    cls_vec <- if ("Class" %in% names(roc_df)) as.character(roc_df$Class) else rep("Primary", nrow(roc_df))
    cls_levels <- unique(cls_vec)
    out <- list()
    for (cl in cls_levels) {
        sub_d <- roc_df[cls_vec == cl & is.finite(roc_df$FPR) & is.finite(roc_df$TPR), , drop = FALSE]
        if (nrow(sub_d) < 1L) next
        sub_d <- sub_d[order(sub_d$FPR, sub_d$TPR), , drop = FALSE]
        n_pts <- nrow(sub_d)
        idx <- if (n_pts > max_points) unique(round(seq(1L, n_pts, length.out = max_points))) else seq_len(n_pts)
        ds <- sub_d[idx, , drop = FALSE]
        auc_v <- if ("AUC" %in% names(ds) && any(is.finite(ds$AUC))) mean(ds$AUC, na.rm = TRUE) else NA_real_
        pts <- lapply(seq_len(nrow(ds)), function(k) {
            thr_v <- if ("Thresholds" %in% names(ds) && is.finite(ds$Thresholds[k])) round(as.numeric(ds$Thresholds[k]), 5) else NA_real_
            list(
                fpr = round(as.numeric(ds$FPR[k]), 5),
                tpr = round(as.numeric(ds$TPR[k]), 5),
                threshold = thr_v
            )
        })
        out[[cl]] <- list(
            label = cl,
            auc = if (is.finite(auc_v)) round(as.numeric(auc_v), 5) else NA_real_,
            points = pts
        )
    }
    out
}

compute_calibration_diagnostics <- function(binary_obs, probs, max_bins = 10L) {
    obs_num <- suppressWarnings(as.integer(binary_obs))
    p_num <- suppressWarnings(as.numeric(probs))
    valid <- !is.na(obs_num) & (obs_num %in% c(0L, 1L)) & is.finite(p_num)
    if (!any(valid)) {
        return(NULL)
    }
    y <- obs_num[valid]
    p <- pmax(0, pmin(1, p_num[valid]))
    n_total <- length(y)
    n_pos <- sum(y == 1L)
    n_neg <- sum(y == 0L)
    if (n_total < 3L || n_pos < 1L || n_neg < 1L) {
        return(NULL)
    }

    prev <- n_pos / n_total
    brier <- mean((p - y)^2)
    brier_null <- prev * (1.0 - prev)
    brier_skill <- if (brier_null > 1e-12) (1.0 - (brier / brier_null)) else NA_real_

    # Equal-width reliability bins over [0, 1] (populated bins contribute to ECE & MCE)
    n_bins <- min(as.integer(max_bins), max(4L, as.integer(floor(n_total / 4L))))
    edges <- seq(0, 1, length.out = n_bins + 1L)
    bin_idx <- findInterval(p, edges, rightmost.closed = TRUE, all.inside = TRUE)
    bins_list <- list()
    ece_acc <- 0.0
    mce_val <- 0.0
    for (b in seq_len(n_bins)) {
        mask <- (bin_idx == b)
        cnt <- sum(mask)
        if (cnt < 1L) next
        mp <- mean(p[mask])
        or <- mean(y[mask])
        gap <- abs(mp - or)
        ece_acc <- ece_acc + (cnt / n_total) * gap
        if (gap > mce_val) mce_val <- gap
        bins_list[[length(bins_list) + 1L]] <- list(
            binLower = round(edges[b], 3),
            binUpper = round(edges[b + 1L], 3),
            binMid = round(0.5 * (edges[b] + edges[b + 1L]), 3),
            meanPred = round(mp, 5),
            obsRate = round(or, 5),
            absGap = round(gap, 5),
            count = as.integer(cnt)
        )
    }

    # Logistic calibration intercept (calibration-in-the-large) & calibration slope
    p_clamp <- pmax(1e-5, pmin(1.0 - 1e-5, p))
    lp <- stats::qlogis(p_clamp)
    cal_slope <- NA_real_
    cal_intercept <- NA_real_
    if (stats::sd(lp) > 1e-6) {
        fit_slope <- tryCatch(suppressWarnings(stats::glm(y ~ lp, family = stats::binomial())), error = function(e) NULL)
        if (!is.null(fit_slope) && length(stats::coef(fit_slope)) >= 2L) {
            cal_slope <- suppressWarnings(as.numeric(stats::coef(fit_slope)[2L]))
        }
        fit_citl <- tryCatch(suppressWarnings(stats::glm(y ~ stats::offset(lp), family = stats::binomial())), error = function(e) NULL)
        if (!is.null(fit_citl) && length(stats::coef(fit_citl)) >= 1L) {
            cal_intercept <- suppressWarnings(as.numeric(stats::coef(fit_citl)[1L]))
        }
    }

    # Smooth LOESS calibration curve when predictor has enough distinct values
    smooth_pts <- list()
    uniq_p <- sort(unique(round(p, 4)))
    if (length(uniq_p) >= 5L && n_total >= 10L) {
        grid_x <- seq(min(p), max(p), length.out = 50L)
        lo_fit <- tryCatch(
            suppressWarnings(stats::loess(y ~ p, span = 0.80, degree = 1L)),
            error = function(e) NULL
        )
        if (!is.null(lo_fit)) {
            lo_y <- tryCatch(suppressWarnings(as.numeric(stats::predict(lo_fit, newdata = data.frame(p = grid_x)))), error = function(e) NULL)
            if (!is.null(lo_y) && length(lo_y) == length(grid_x)) {
                for (g in seq_along(grid_x)) {
                    if (is.finite(lo_y[g])) {
                        smooth_pts[[length(smooth_pts) + 1L]] <- list(
                            pred = round(grid_x[g], 4),
                            obs = round(max(0, min(1, lo_y[g])), 4)
                        )
                    }
                }
            }
        }
    }

    # Decile predicted probability histogram counts for rug/bar overlay
    hist_edges <- seq(0, 1, by = 0.1)
    hist_idx <- findInterval(p, hist_edges, rightmost.closed = TRUE, all.inside = TRUE)
    hist_bins <- lapply(seq_len(10L), function(hb) {
        m_hb <- (hist_idx == hb)
        list(
            binMid = round(0.5 * (hist_edges[hb] + hist_edges[hb + 1L]), 2),
            posCount = as.integer(sum(m_hb & y == 1L)),
            negCount = as.integer(sum(m_hb & y == 0L)),
            totalCount = as.integer(sum(m_hb))
        )
    })

    list(
        nTotal = as.integer(n_total),
        nPos = as.integer(n_pos),
        nNeg = as.integer(n_neg),
        prevalence = round(prev, 5),
        brierScore = round(brier, 5),
        brierNull = round(brier_null, 5),
        brierSkillScore = if (is.finite(brier_skill)) round(brier_skill, 4) else NA_real_,
        ece = round(ece_acc, 5),
        mce = round(mce_val, 5),
        calibrationIntercept = if (is.finite(cal_intercept)) round(cal_intercept, 4) else NA_real_,
        calibrationSlope = if (is.finite(cal_slope)) round(cal_slope, 4) else NA_real_,
        bins = bins_list,
        smoothCurve = smooth_pts,
        histogram = hist_bins
    )
}

compute_decision_curve_analysis <- function(binary_obs, probs) {
    obs_num <- suppressWarnings(as.integer(binary_obs))
    p_num <- suppressWarnings(as.numeric(probs))
    valid <- !is.na(obs_num) & (obs_num %in% c(0L, 1L)) & is.finite(p_num)
    if (!any(valid)) {
        return(NULL)
    }
    y <- obs_num[valid]
    p <- pmax(0, pmin(1, p_num[valid]))
    n_total <- length(y)
    n_pos <- sum(y == 1L)
    n_neg <- sum(y == 0L)
    if (n_total < 2L || n_pos < 1L || n_neg < 1L) {
        return(NULL)
    }
    prev <- n_pos / n_total

    pt_grid <- seq(0.01, 0.95, by = 0.01)
    curve <- vector("list", length(pt_grid))
    useful_pts <- numeric(0)
    max_adv <- -Inf
    nb_at_prev <- NA_real_
    prev_idx <- which.min(abs(pt_grid - prev))

    for (i in seq_along(pt_grid)) {
        pt <- pt_grid[i]
        odds_w <- pt / (1.0 - pt)
        tp <- sum(p >= pt & y == 1L)
        fp <- sum(p >= pt & y == 0L)

        nb_model <- (tp / n_total) - (fp / n_total) * odds_w
        nb_all <- prev - (1.0 - prev) * odds_w
        nb_none <- 0.0
        best_default <- max(nb_all, nb_none)
        adv <- nb_model - best_default
        if (adv > 1e-6) {
            useful_pts <- c(useful_pts, pt)
        }
        if (adv > max_adv) {
            max_adv <- adv
        }
        if (i == prev_idx) {
            nb_at_prev <- nb_model
        }

        avoided_per_100 <- max(0, (nb_model - nb_all) * ((1.0 - pt) / pt) * 100.0)
        curve[[i]] <- list(
            threshold = round(pt, 2),
            nbModel = round(nb_model, 5),
            nbAll = round(nb_all, 5),
            nbNone = 0.0,
            advantage = round(adv, 5),
            interventionsAvoidedPer100 = round(avoided_per_100, 2)
        )
    }

    list(
        prevalence = round(prev, 5),
        nTotal = as.integer(n_total),
        usefulRangeMin = if (length(useful_pts) > 0L) round(min(useful_pts), 2) else NA_real_,
        usefulRangeMax = if (length(useful_pts) > 0L) round(max(useful_pts), 2) else NA_real_,
        usefulSpanPct = round(100.0 * length(useful_pts) / length(pt_grid), 1),
        netBenefitAtPrevalence = if (is.finite(nb_at_prev)) round(nb_at_prev, 5) else NA_real_,
        maxNetBenefitAdvantage = if (is.finite(max_adv)) round(max_adv, 5) else NA_real_,
        curve = curve
    )
}

compute_pairwise_delong_matrix <- function(roc_map) {
    if (is.null(roc_map) || length(roc_map) < 1L) {
        return(list(models = character(0), pairs = list()))
    }
    valid_names <- names(roc_map)[vapply(roc_map, function(r) inherits(r, "roc"), logical(1))]
    if (length(valid_names) < 1L) {
        return(list(models = character(0), pairs = list()))
    }
    aucs <- vapply(valid_names, function(m) suppressWarnings(as.numeric(pROC::auc(roc_map[[m]]))), numeric(1))
    ord_names <- valid_names[order(-aucs, valid_names)]
    if (length(ord_names) < 2L) {
        return(list(models = ord_names, pairs = list()))
    }

    pairs_raw <- list()
    p_vals <- numeric(0)
    for (i in seq_len(length(ord_names) - 1L)) {
        for (j in seq(i + 1L, length(ord_names))) {
            ma <- ord_names[i]
            mb <- ord_names[j]
            ra <- roc_map[[ma]]
            rb <- roc_map[[mb]]
            is_paired <- (length(ra$response) == length(rb$response)) && identical(as.integer(ra$response), as.integer(rb$response))
            rt <- tryCatch(
                suppressWarnings(pROC::roc.test(ra, rb, method = "delong", paired = is_paired)),
                error = function(e) NULL
            )
            pv <- if (!is.null(rt) && !is.null(rt$p.value) && is.finite(rt$p.value)) as.numeric(rt$p.value) else NA_real_
            zv <- if (!is.null(rt) && !is.null(rt$statistic) && is.finite(rt$statistic)) as.numeric(rt$statistic) else NA_real_
            auc_a <- suppressWarnings(as.numeric(pROC::auc(ra)))
            auc_b <- suppressWarnings(as.numeric(pROC::auc(rb)))
            p_vals <- c(p_vals, pv)
            pairs_raw[[length(pairs_raw) + 1L]] <- list(
                modelA = ma,
                modelB = mb,
                aucA = round(auc_a, 4),
                aucB = round(auc_b, 4),
                deltaAuc = round(auc_a - auc_b, 4),
                zStat = if (is.finite(zv)) round(zv, 3) else NA_real_,
                pValue = if (is.finite(pv)) pv else NA_real_,
                paired = isTRUE(is_paired)
            )
        }
    }

    adj_p <- stats::p.adjust(p_vals, method = "BH")
    for (k in seq_along(pairs_raw)) {
        pairs_raw[[k]]$bhAdjP <- if (is.finite(adj_p[k])) adj_p[k] else NA_real_
    }

    list(
        models = ord_names,
        pairs = pairs_raw
    )
}

extract_holdout_sample_predictions <- function(testing_df, outcome_col, raw_preds, outcome_mappings, primary_code, max_samples = 400L) {
    if (is.null(testing_df) || !is.data.frame(testing_df) || nrow(testing_df) < 1L || !(outcome_col %in% names(testing_df))) {
        return(list())
    }
    if (is.null(raw_preds)) {
        return(list())
    }
    obs_codes <- as.character(testing_df[[outcome_col]])
    n_rows <- length(obs_codes)
    s_ids <- derive_eval_sample_ids(testing_df, n_rows)

    code_to_orig <- stats::setNames(as.character(outcome_mappings$class_original), as.character(outcome_mappings$class_remapped))
    secondary_codes <- setdiff(names(code_to_orig), primary_code)
    secondary_orig <- if (length(secondary_codes) >= 1L) unname(code_to_orig[secondary_codes[1L]]) else "Negative"
    primary_orig <- if (primary_code %in% names(code_to_orig)) unname(code_to_orig[primary_code]) else primary_code

    has_prob_mat <- (is.data.frame(raw_preds) || is.matrix(raw_preds)) &&
        nrow(raw_preds) == n_rows &&
        (primary_code %in% colnames(raw_preds))
    if (!has_prob_mat) {
        return(list())
    }

    probs <- suppressWarnings(as.numeric(raw_preds[, primary_code]))
    # Multiclass argmax or binary 0.50 default class
    all_codes <- intersect(colnames(raw_preds), names(code_to_orig))
    if (length(all_codes) >= 3L) {
        prob_mat <- as.matrix(raw_preds[, all_codes, drop = FALSE])
        max_col <- max.col(prob_mat, ties.method = "first")
        pred_codes_050 <- all_codes[max_col]
    } else {
        sec_code <- if (length(secondary_codes) >= 1L) secondary_codes[1L] else ""
        pred_codes_050 <- ifelse(probs >= 0.50, primary_code, sec_code)
    }

    idx_seq <- seq_len(n_rows)
    if (n_rows > max_samples) {
        # Keep all misclassified/borderline samples first, then subsample confident ones
        err_flag <- (obs_codes != pred_codes_050)
        ord_margin <- order(!err_flag, abs(probs - 0.50))
        idx_seq <- sort(ord_margin[seq_len(max_samples)])
    }

    lapply(idx_seq, function(idx) {
        tc_code <- obs_codes[idx]
        tc_orig <- if (tc_code %in% names(code_to_orig)) unname(code_to_orig[tc_code]) else tc_code
        pr_val <- if (is.finite(probs[idx])) round(probs[idx], 5) else NA_real_
        pc_code <- pred_codes_050[idx]
        pc_orig <- if (!is.na(pc_code) && pc_code %in% names(code_to_orig)) unname(code_to_orig[pc_code]) else (if (is.finite(pr_val) && pr_val >= 0.5) primary_orig else secondary_orig)
        is_pos <- identical(tc_code, primary_code)
        list(
            sampleId = s_ids[idx],
            rowIndex = as.integer(idx),
            trueClass = tc_orig,
            isPositive = isTRUE(is_pos),
            predProb = pr_val,
            predClass050 = pc_orig,
            isError050 = !identical(tc_orig, pc_orig)
        )
    })
}

extract_survival_km_structured <- function(surv_df) {
    if (is.null(surv_df) || !is.data.frame(surv_df) || nrow(surv_df) < 2L) {
        return(NULL)
    }
    clean_df <- surv_df[
        is.finite(surv_df$time) & surv_df$time > 0 &
            !is.na(surv_df$event) & (surv_df$event %in% c(0L, 1L)) &
            !is.na(surv_df$riskGroup),
        ,
        drop = FALSE
    ]
    if (nrow(clean_df) < 2L) return(NULL)
    clean_df$riskGroup <- factor(as.character(clean_df$riskGroup), levels = c("Low", "High"))
    clean_df <- clean_df[!is.na(clean_df$riskGroup), , drop = FALSE]
    clean_df$riskGroup <- droplevels(clean_df$riskGroup)
    if (nrow(clean_df) < 2L || nlevels(clean_df$riskGroup) < 1L) return(NULL)

    sf <- tryCatch(survival::survfit(survival::Surv(time, event) ~ riskGroup, data = clean_df), error = function(e) NULL)
    if (is.null(sf)) return(NULL)

    present_grps <- levels(clean_df$riskGroup)
    strata_counts <- if (is.null(sf$strata)) stats::setNames(length(sf$time), paste0("riskGroup=", present_grps[1L])) else sf$strata
    strata_out <- list()
    offset <- 1L
    for (s_name in names(strata_counts)) {
        cnt <- as.integer(strata_counts[[s_name]])
        idx <- seq(offset, offset + cnt - 1L)
        offset <- offset + cnt
        grp_lbl <- sub("^riskGroup=", "", s_name)

        t_vec <- c(0, as.numeric(sf$time[idx]))
        s_vec <- c(1, as.numeric(sf$surv[idx]))
        lo_vec <- c(1, as.numeric(sf$lower[idx]))
        hi_vec <- c(1, as.numeric(sf$upper[idx]))
        nr_vec <- c(as.integer(sf$n.risk[idx[1L]]), as.integer(sf$n.risk[idx]))
        nc_vec <- c(0L, as.integer(sf$n.censor[idx]))
        lo_vec[!is.finite(lo_vec)] <- s_vec[!is.finite(lo_vec)]
        hi_vec[!is.finite(hi_vec)] <- s_vec[!is.finite(hi_vec)]

        pts <- lapply(seq_along(t_vec), function(k) {
            list(
                time = round(t_vec[k], 4),
                surv = round(s_vec[k], 4),
                lower = round(lo_vec[k], 4),
                upper = round(hi_vec[k], 4),
                nRisk = nr_vec[k],
                nCensor = nc_vec[k]
            )
        })
        strata_out[[grp_lbl]] <- list(
            group = grp_lbl,
            nInitial = nr_vec[1L],
            points = pts
        )
    }
    list(strata = strata_out)
}

extract_survival_hr_structured <- function(coef_tbl, max_features = 25L) {
    if (is.null(coef_tbl) || !is.data.frame(coef_tbl) || nrow(coef_tbl) < 1L) {
        return(list())
    }
    df <- coef_tbl
    df$feature <- as.character(df$feature)
    df$beta <- suppressWarnings(as.numeric(df$beta))
    df <- df[is.finite(df$beta), , drop = FALSE]
    if (nrow(df) < 1L) return(list())
    nonzero <- df[abs(df$beta) > 1e-8, , drop = FALSE]
    if (nrow(nonzero) >= 1L) df <- nonzero
    df <- df[order(abs(df$beta), decreasing = TRUE), , drop = FALSE]
    if (nrow(df) > max_features) df <- df[seq_len(max_features), , drop = FALSE]

    se_vec <- if ("se" %in% names(df)) suppressWarnings(as.numeric(df$se)) else rep(NA_real_, nrow(df))
    p_vec <- if ("p" %in% names(df)) suppressWarnings(as.numeric(df$p)) else if ("pValue" %in% names(df)) suppressWarnings(as.numeric(df$pValue)) else rep(NA_real_, nrow(df))

    lapply(seq_len(nrow(df)), function(i) {
        b <- df$beta[i]
        hr <- exp(max(-20, min(20, b)))
        has_se <- is.finite(se_vec[i]) && se_vec[i] > 0
        lo <- if (has_se) exp(max(-20, min(20, b - 1.96 * se_vec[i]))) else NA_real_
        hi <- if (has_se) exp(max(-20, min(20, b + 1.96 * se_vec[i]))) else NA_real_
        list(
            feature = df$feature[i],
            beta = round(b, 4),
            hr = round(hr, 4),
            hrLow = if (is.finite(lo)) round(lo, 4) else NA_real_,
            hrHigh = if (is.finite(hi)) round(hi, 4) else NA_real_,
            pValue = if (is.finite(p_vec[i])) p_vec[i] else NA_real_
        )
    })
}
