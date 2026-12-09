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
