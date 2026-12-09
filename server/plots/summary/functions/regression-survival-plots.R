compute_regression_summary_metrics <- function(obs, pred) {
    o_raw <- suppressWarnings(as.numeric(obs))
    p_raw <- suppressWarnings(as.numeric(pred))
    ok <- is.finite(o_raw) & is.finite(p_raw)
    n_ok <- sum(ok)
    if (n_ok < 1L) {
        return(list(n = 0L, RMSE = NA_real_, MAE = NA_real_, Rsquared = NA_real_, PearsonR = NA_real_, SpearmanRho = NA_real_))
    }
    o <- o_raw[ok]
    p <- p_raw[ok]
    rmse <- sqrt(mean((o - p)^2))
    mae <- mean(abs(o - p))
    has_var <- (n_ok >= 2L && stats::sd(o) > 0 && stats::sd(p) > 0)
    r2 <- if (has_var) suppressWarnings(stats::cor(o, p)^2) else NA_real_
    pr <- if (n_ok >= 3L && has_var) suppressWarnings(stats::cor(o, p, method = "pearson")) else NA_real_
    sr <- if (n_ok >= 3L && has_var) suppressWarnings(stats::cor(o, p, method = "spearman")) else NA_real_
    list(
        n = as.integer(n_ok),
        RMSE = as.numeric(rmse),
        MAE = as.numeric(mae),
        Rsquared = as.numeric(r2),
        PearsonR = as.numeric(pr),
        SpearmanRho = as.numeric(sr)
    )
}

plot_regression_obs_pred <- function(df, metrics_df, title, subtitle, settings, tmp_hash) {
    if (is.null(df) || !is.data.frame(df) || nrow(df) < 2L) {
        return(FALSE)
    }
    df <- df[is.finite(df$Observed) & is.finite(df$Predicted), , drop = FALSE]
    if (nrow(df) < 2L) {
        return(FALSE)
    }

    reg_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(reg_theme_fn())

    methods_vec <- unique(as.character(df$Method))
    n_methods <- length(methods_vec)
    curve_colors <- setNames(build_roc_palette(n_methods, settings$colorPalette), methods_vec)
    pt_size <- max(1.6, suppressWarnings(as.numeric(settings$pointSize %||% 2.0)))

    label_map <- setNames(methods_vec, methods_vec)
    if (!is.null(metrics_df) && is.data.frame(metrics_df) && nrow(metrics_df) > 0L) {
        for (i in seq_len(nrow(metrics_df))) {
            m <- as.character(metrics_df$Method[i])
            if (m %in% methods_vec) {
                label_map[m] <- sprintf(
                    "%s (RMSE=%.3f, R\u00b2=%.3f, r=%.3f)",
                    m,
                    metrics_df$RMSE[i],
                    metrics_df$Rsquared[i],
                    metrics_df$PearsonR[i]
                )
            }
        }
    }
    df$MethodPanel <- factor(unname(label_map[as.character(df$Method)]), levels = unname(label_map[methods_vec]))

    smooth_df <- do.call(rbind, lapply(methods_vec, function(m) {
        sub_d <- df[df$Method == m, , drop = FALSE]
        if (nrow(sub_d) >= 3L && stats::sd(sub_d$Predicted) > 0) sub_d else NULL
    }))

    rng <- range(c(df$Observed, df$Predicted), na.rm = TRUE)
    p <- ggplot(df, aes(x = Predicted, y = Observed, color = Method)) +
        geom_abline(slope = 1, intercept = 0, linetype = "dashed", color = "#64748b", linewidth = 0.85) +
        geom_point(alpha = 0.80, size = pt_size) +
        scale_color_manual(values = curve_colors, labels = label_map) +
        coord_cartesian(xlim = rng, ylim = rng) +
        labs(
            title = title,
            subtitle = subtitle,
            x = "Predicted Value",
            y = "Observed Value",
            color = "Model"
        ) +
        reg_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            strip.text = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )

    if (!is.null(smooth_df) && nrow(smooth_df) >= 3L) {
        p <- p + geom_smooth(
            data = smooth_df,
            aes(x = Predicted, y = Observed, color = Method, fill = Method),
            method = "lm",
            se = TRUE,
            alpha = 0.14,
            linewidth = 0.85,
            show.legend = FALSE
        ) + scale_fill_manual(values = curve_colors)
    }

    if (n_methods > 1L) {
        p <- p + facet_wrap(~ MethodPanel, ncol = min(2L, n_methods)) + theme(legend.position = "none")
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(p)
    grDevices::dev.off()

    return(tmp_path)
}

plot_regression_residuals <- function(df, title, subtitle, settings, tmp_hash) {
    if (is.null(df) || !is.data.frame(df) || nrow(df) < 2L) {
        return(FALSE)
    }
    df <- df[is.finite(df$Observed) & is.finite(df$Predicted), , drop = FALSE]
    if (nrow(df) < 2L) {
        return(FALSE)
    }
    df$Residual <- df$Observed - df$Predicted

    reg_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(reg_theme_fn())

    methods_vec <- unique(as.character(df$Method))
    n_methods <- length(methods_vec)
    curve_colors <- setNames(build_roc_palette(n_methods, settings$colorPalette), methods_vec)
    pt_size <- max(1.6, suppressWarnings(as.numeric(settings$pointSize %||% 2.0)))

    band_df <- do.call(rbind, lapply(methods_vec, function(m) {
        sub_d <- df[df$Method == m, , drop = FALSE]
        s <- stats::sd(sub_d$Residual, na.rm = TRUE)
        if (is.finite(s) && s > 0) {
            data.frame(Method = m, yint = c(-1.96 * s, 1.96 * s), stringsAsFactors = FALSE)
        } else {
            NULL
        }
    }))

    loess_df <- do.call(rbind, lapply(methods_vec, function(m) {
        sub_d <- df[df$Method == m, , drop = FALSE]
        if (nrow(sub_d) >= 8L && length(unique(sub_d$Predicted)) >= 5L) sub_d else NULL
    }))

    p <- ggplot(df, aes(x = Predicted, y = Residual, color = Method)) +
        geom_hline(yintercept = 0, linetype = "dashed", color = "#334155", linewidth = 0.85) +
        geom_point(alpha = 0.80, size = pt_size) +
        scale_color_manual(values = curve_colors) +
        labs(
            title = title,
            subtitle = subtitle,
            x = "Predicted Value",
            y = "Residual (Observed - Predicted)",
            color = "Model"
        ) +
        reg_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            strip.text = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )

    if (!is.null(band_df) && nrow(band_df) > 0L) {
        p <- p + geom_hline(data = band_df, aes(yintercept = yint), linetype = "dotted", color = "#94a3b8", linewidth = 0.7)
    }
    if (!is.null(loess_df) && nrow(loess_df) >= 8L) {
        p <- p + geom_smooth(
            data = loess_df,
            aes(x = Predicted, y = Residual, color = Method, fill = Method),
            method = "loess",
            formula = y ~ x,
            se = TRUE,
            alpha = 0.14,
            linewidth = 0.85,
            show.legend = FALSE
        ) + scale_fill_manual(values = curve_colors)
    }
    if (n_methods > 1L) {
        p <- p + facet_wrap(~ Method, ncol = min(2L, n_methods), scales = "free_x") + theme(legend.position = "none")
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(p)
    grDevices::dev.off()

    return(tmp_path)
}

plot_survival_km_with_nar <- function(surv_df, stats_meta, title, settings, tmp_hash) {
    if (is.null(surv_df) || !is.data.frame(surv_df) || nrow(surv_df) < 2L) {
        return(FALSE)
    }
    surv_df <- surv_df[
        is.finite(surv_df$time) & surv_df$time > 0 &
            !is.na(surv_df$event) & (surv_df$event %in% c(0L, 1L)) &
            !is.na(surv_df$riskGroup),
        ,
        drop = FALSE
    ]
    if (nrow(surv_df) < 2L) {
        return(FALSE)
    }

    surv_df$riskGroup <- factor(as.character(surv_df$riskGroup), levels = c("Low", "High"))
    surv_df <- surv_df[!is.na(surv_df$riskGroup), , drop = FALSE]
    surv_df$riskGroup <- droplevels(surv_df$riskGroup)
    if (nrow(surv_df) < 2L || nlevels(surv_df$riskGroup) < 1L) {
        return(FALSE)
    }

    sf <- tryCatch(
        survival::survfit(survival::Surv(time, event) ~ riskGroup, data = surv_df),
        error = function(e) NULL
    )
    if (is.null(sf)) {
        return(FALSE)
    }

    km_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(km_theme_fn())

    group_palette <- c("Low" = "#0f766e", "High" = "#dc2626")
    present_grps <- levels(surv_df$riskGroup)
    group_palette <- group_palette[present_grps]

    max_t <- max(surv_df$time, na.rm = TRUE)
    x_breaks <- pretty(c(0, max_t), n = 5)
    x_breaks <- x_breaks[x_breaks >= 0]
    if (length(x_breaks) < 2L) x_breaks <- c(0, max_t)
    x_lim <- c(0, max(max_t, max(x_breaks)))

    # Build step survival dataframe, CI step rectangles, and censor ticks
    strata_counts <- if (is.null(sf$strata)) stats::setNames(length(sf$time), paste0("riskGroup=", present_grps[1L])) else sf$strata
    km_list <- list()
    ci_list <- list()
    cens_list <- list()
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
        nc_vec <- c(0L, as.integer(sf$n.censor[idx]))

        lo_vec[!is.finite(lo_vec)] <- s_vec[!is.finite(lo_vec)]
        hi_vec[!is.finite(hi_vec)] <- s_vec[!is.finite(hi_vec)]

        km_list[[grp_lbl]] <- data.frame(
            time = t_vec,
            surv = s_vec,
            group = grp_lbl,
            stringsAsFactors = FALSE
        )

        if (length(t_vec) >= 2L) {
            ci_list[[grp_lbl]] <- data.frame(
                xmin = t_vec[-length(t_vec)],
                xmax = t_vec[-1L],
                ymin = lo_vec[-length(lo_vec)],
                ymax = hi_vec[-length(hi_vec)],
                group = grp_lbl,
                stringsAsFactors = FALSE
            )
        }

        c_idx <- which(nc_vec > 0L)
        if (length(c_idx) > 0L) {
            cens_list[[grp_lbl]] <- data.frame(
                time = t_vec[c_idx],
                surv = s_vec[c_idx],
                group = grp_lbl,
                stringsAsFactors = FALSE
            )
        }
    }

    km_df <- do.call(rbind, km_list)
    km_df$group <- factor(km_df$group, levels = present_grps)
    ci_rects <- if (length(ci_list) > 0L) do.call(rbind, ci_list) else NULL
    if (!is.null(ci_rects)) ci_rects$group <- factor(ci_rects$group, levels = present_grps)
    cens_df <- if (length(cens_list) > 0L) do.call(rbind, cens_list) else NULL
    if (!is.null(cens_df)) cens_df$group <- factor(cens_df$group, levels = present_grps)

    cidx_val <- suppressWarnings(as.numeric(stats_meta$cIndex %||% NA_real_))
    lr_val <- suppressWarnings(as.numeric(stats_meta$logRankPValue %||% NA_real_))
    hr_val <- suppressWarnings(as.numeric(stats_meta$hazardRatio %||% NA_real_))
    hr_lo <- suppressWarnings(as.numeric(stats_meta$hrLower95 %||% NA_real_))
    hr_hi <- suppressWarnings(as.numeric(stats_meta$hrUpper95 %||% NA_real_))
    med_cut <- suppressWarnings(as.numeric(stats_meta$riskMedianTrain %||% NA_real_))

    ann_parts <- character(0)
    if (is.finite(cidx_val)) ann_parts <- c(ann_parts, sprintf("C-index = %.3f", cidx_val))
    if (is.finite(lr_val)) ann_parts <- c(ann_parts, sprintf("Log-Rank p = %s", format.pval(lr_val, digits = 3, eps = 1e-4)))
    if (is.finite(hr_val)) {
        if (is.finite(hr_lo) && is.finite(hr_hi)) {
            ann_parts <- c(ann_parts, sprintf("HR = %.2f (95%% CI %.2f\u2013%.2f)", hr_val, hr_lo, hr_hi))
        } else {
            ann_parts <- c(ann_parts, sprintf("HR = %.2f", hr_val))
        }
    }
    if (is.finite(med_cut)) ann_parts <- c(ann_parts, sprintf("Train Median Cutoff = %.3f", med_cut))
    ann_txt <- paste(ann_parts, collapse = "\n")

    p_km <- ggplot(km_df, aes(x = time, y = surv, color = group))
    if (!is.null(ci_rects) && nrow(ci_rects) > 0L) {
        p_km <- p_km +
            geom_rect(
                data = ci_rects,
                aes(xmin = xmin, xmax = xmax, ymin = ymin, ymax = ymax, fill = group),
                alpha = 0.15,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = group_palette)
    }
    p_km <- p_km +
        geom_step(linewidth = 1.05)
    if (!is.null(cens_df) && nrow(cens_df) > 0L) {
        p_km <- p_km + geom_point(data = cens_df, aes(x = time, y = surv, color = group), shape = 3, size = 2.2, show.legend = FALSE)
    }
    p_km <- p_km +
        scale_color_manual(values = group_palette, labels = setNames(paste0(present_grps, " Risk"), present_grps)) +
        scale_x_continuous(limits = x_lim, breaks = x_breaks, expand = expansion(mult = c(0.03, 0.05))) +
        scale_y_continuous(limits = c(0, 1.02), breaks = seq(0, 1, by = 0.2)) +
        labs(
            title = title,
            subtitle = "Kaplan\u2013Meier Survival by Training-Median Risk Group (95% CI, + censored)",
            x = NULL,
            y = "Survival Probability",
            color = "Risk Stratum"
        ) +
        km_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "top",
            legend.title = element_text(face = "bold"),
            plot.margin = margin(10, 16, 4, 12, "pt")
        )
    if (nzchar(ann_txt)) {
        p_km <- p_km + annotate(
            "label",
            x = x_lim[1L] + 0.02 * diff(x_lim),
            y = 0.06,
            label = ann_txt,
            hjust = 0,
            vjust = 0,
            size = 3.3,
            fill = "#ffffff",
            alpha = 0.9,
            color = "#0f172a"
        )
    }

    nar_sum <- summary(sf, times = x_breaks, extend = TRUE)
    nar_strata <- if (is.null(nar_sum$strata)) {
        rep(present_grps[1L], length(nar_sum$time))
    } else {
        sub("^riskGroup=", "", as.character(nar_sum$strata))
    }
    nar_df <- data.frame(
        time = as.numeric(nar_sum$time),
        n.risk = as.integer(nar_sum$n.risk),
        group = factor(nar_strata, levels = rev(present_grps)),
        stringsAsFactors = FALSE
    )

    p_nar <- ggplot(nar_df, aes(x = time, y = group, label = n.risk, color = group)) +
        geom_text(size = 3.5, fontface = "bold", show.legend = FALSE) +
        scale_color_manual(values = group_palette) +
        scale_x_continuous(limits = x_lim, breaks = x_breaks, expand = expansion(mult = c(0.03, 0.05))) +
        labs(title = "Number at Risk", x = "Follow-up Time", y = NULL) +
        km_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            plot.title = element_text(size = rel(0.88), face = "bold"),
            panel.grid.major = element_blank(),
            panel.grid.minor = element_blank(),
            plot.margin = margin(2, 16, 10, 12, "pt")
        )

    combined_plot <- tryCatch(
        patchwork::wrap_plots(p_km, p_nar, ncol = 1L, heights = c(3.2, 1.0)),
        error = function(e) cowplot::plot_grid(p_km, p_nar, ncol = 1L, align = "v", axis = "lr", rel_heights = c(3.2, 1.0))
    )

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(combined_plot)
    grDevices::dev.off()

    return(tmp_path)
}

plot_survival_hr_forest <- function(coef_tbl, engine, title, settings, tmp_hash) {
    if (is.null(coef_tbl) || !is.data.frame(coef_tbl) || nrow(coef_tbl) < 1L) {
        return(FALSE)
    }
    df <- coef_tbl
    df$feature <- as.character(df$feature)
    df$beta <- suppressWarnings(as.numeric(df$beta))
    df <- df[is.finite(df$beta), , drop = FALSE]
    if (nrow(df) < 1L) {
        return(FALSE)
    }

    nonzero <- df[abs(df$beta) > 1e-8, , drop = FALSE]
    if (nrow(nonzero) >= 1L) {
        df <- nonzero
    }
    df <- df[order(abs(df$beta), decreasing = TRUE), , drop = FALSE]
    if (nrow(df) > 25L) {
        df <- df[seq_len(25L), , drop = FALSE]
    }

    df$hr <- exp(pmax(pmin(df$beta, 20), -20))
    se_vec <- if ("se" %in% names(df)) suppressWarnings(as.numeric(df$se)) else rep(NA_real_, nrow(df))
    has_ci <- is.finite(se_vec) & se_vec > 0
    df$hr_low <- ifelse(has_ci, exp(pmax(pmin(df$beta - 1.96 * se_vec, 20), -20)), NA_real_)
    df$hr_high <- ifelse(has_ci, exp(pmax(pmin(df$beta + 1.96 * se_vec, 20), -20)), NA_real_)
    df$direction <- ifelse(df$hr >= 1.0, "Higher Risk (HR >= 1)", "Protective (HR < 1)")
    df$feature <- factor(df$feature, levels = rev(df$feature))
    df$label_txt <- ifelse(
        is.finite(df$hr_low) & is.finite(df$hr_high),
        sprintf("HR %.2f (%.2f\u2013%.2f)", df$hr, df$hr_low, df$hr_high),
        sprintf("HR %.2f (\u03b2=%.3f)", df$hr, df$beta)
    )

    hr_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(hr_theme_fn())

    x_vals <- c(df$hr, df$hr_low, df$hr_high, 1.0)
    x_vals <- x_vals[is.finite(x_vals) & x_vals > 0]
    x_min <- max(1e-4, min(x_vals) * 0.80)
    x_max <- max(x_vals) * 1.45

    p <- ggplot(df, aes(x = hr, y = feature, color = direction)) +
        geom_vline(xintercept = 1, linetype = "dashed", color = "#64748b", linewidth = 0.8) +
        geom_point(size = 2.8) +
        geom_text(aes(x = x_max * 0.98, label = label_txt), hjust = 1, size = 3.1, color = "#0f172a", show.legend = FALSE) +
        scale_x_log10(limits = c(x_min, x_max)) +
        scale_color_manual(values = c("Higher Risk (HR >= 1)" = "#dc2626", "Protective (HR < 1)" = "#0f766e")) +
        labs(
            title = title,
            subtitle = paste0("Cox Model Hazard Ratios (", engine, ")"),
            x = "Hazard Ratio (log10 scale)",
            y = NULL,
            color = "Effect"
        ) +
        hr_theme_fn() +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        )

    ci_rows <- df[is.finite(df$hr_low) & is.finite(df$hr_high), , drop = FALSE]
    if (nrow(ci_rows) > 0L) {
        p <- p + geom_errorbar(
            data = ci_rows,
            aes(xmin = hr_low, xmax = hr_high, y = feature, color = direction),
            orientation = "y",
            width = 0.25,
            linewidth = 0.75,
            inherit.aes = FALSE
        )
    }

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(p)
    grDevices::dev.off()

    return(tmp_path)
}
