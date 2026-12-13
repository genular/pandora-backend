# ==============================================================================
# Publication-Grade ggplot2 Visualization Builders for Model Interpretation
# ==============================================================================

sanitize_filename <- function(name) {
    pandora_interp_sanitize_key(name)
}

pandora_interp_resolve_style <- function(settings) {
    fs <- suppressWarnings(as.numeric(settings$fontSize %||% 13)[1L])
    if (!is.finite(fs) || fs < 8) fs <- 13
    if (fs > 32) fs <- 32

    pt <- suppressWarnings(as.numeric(settings$pointSize %||% settings$point_size %||% 1.2)[1L])
    if (!is.finite(pt) || pt < 0.2) pt <- 1.2
    if (pt > 8) pt <- 8

    lbl <- suppressWarnings(as.numeric(settings$labelSize %||% settings$label_size %||% 3.6)[1L])
    if (!is.finite(lbl) || lbl < 1.5) lbl <- 3.6
    if (lbl > 12) lbl <- 12

    ps <- suppressWarnings(as.numeric(settings$plot_size %||% 10)[1L])
    ar <- suppressWarnings(as.numeric(settings$aspect_ratio %||% 1.35)[1L])
    if (exists("pandora_clamp_plot_dims", mode = "function")) {
        d <- pandora_clamp_plot_dims(ps, ar, default_size = 10, default_ratio = 1.35)
        ps <- d$plot_size
        ar <- d$aspect_ratio
    }

    pal_name <- as.character(settings$colorPalette %||% "Set1")[1L]
    th_name <- as.character(settings$theme %||% "theme_bw")[1L]

    list(
        fontSize = fs,
        pointSize = pt,
        labelSize = lbl,
        lineWidth = max(0.8, min(2.4, 0.75 + pt * 0.35)),
        plotSize = ps,
        aspectRatio = ar,
        paletteName = pal_name,
        themeName = th_name
    )
}

pandora_interp_discrete_colors <- function(palette_name, n = 6L) {
    n_req <- max(3L, as.integer(n))
    okabe_ito <- c("#1d4ed8", "#dc2626", "#059669", "#d97706", "#7c3aed", "#0891b2", "#db2777", "#475569")
    if (is.null(palette_name) || !nzchar(palette_name) || identical(tolower(palette_name), "default") || identical(tolower(palette_name), "pandora")) {
        return(rep_len(okabe_ito, n))
    }
    p_lo <- tolower(palette_name)
    if (p_lo %in% c("viridis", "magma", "plasma", "inferno", "cividis", "turbo") && requireNamespace("viridisLite", quietly = TRUE)) {
        return(viridisLite::viridis(n, option = p_lo, end = 0.88))
    }
    if (requireNamespace("RColorBrewer", quietly = TRUE) && palette_name %in% rownames(RColorBrewer::brewer.pal.info)) {
        max_c <- RColorBrewer::brewer.pal.info[palette_name, "maxcolors"]
        base_cols <- RColorBrewer::brewer.pal(min(max_c, max(3L, n_req)), palette_name)
        # Replace low-contrast pure yellow (#FFFF33 in Set1) with high-legibility amber
        base_cols[toupper(base_cols) %in% c("#FFFF33", "#FFFF99", "#FFFFB3")] <- "#D97706"
        if (n <= length(base_cols)) {
            return(base_cols[seq_len(n)])
        }
        return(grDevices::colorRampPalette(base_cols)(n))
    }
    rep_len(okabe_ito, n)
}

pandora_interp_continuous_colors <- function(palette_name, n = 64L) {
    p_lo <- tolower(as.character(palette_name %||% "viridis")[1L])
    if (p_lo %in% c("viridis", "magma", "plasma", "inferno", "cividis") && requireNamespace("viridisLite", quietly = TRUE)) {
        return(viridisLite::viridis(n, option = p_lo))
    }
    if (requireNamespace("RColorBrewer", quietly = TRUE) && palette_name %in% rownames(RColorBrewer::brewer.pal.info)) {
        p_info <- RColorBrewer::brewer.pal.info[palette_name, ]
        if (p_info$category %in% c("seq", "div")) {
            base_c <- RColorBrewer::brewer.pal(p_info$maxcolors, palette_name)
            return(grDevices::colorRampPalette(base_c)(n))
        }
    }
    if (requireNamespace("viridisLite", quietly = TRUE)) {
        return(viridisLite::viridis(n, option = "viridis"))
    }
    grDevices::colorRampPalette(c("#1e3a8a", "#0891b2", "#10b981", "#f59e0b", "#fef08a"))(n)
}

pandora_interp_base_theme <- function(st) {
    base_th <- if (exists("safe_ggplot_theme", mode = "function")) {
        safe_ggplot_theme(st$themeName, default = "theme_bw")
    } else {
        ggplot2::theme_bw()
    }
    base_th +
        ggplot2::theme(
            text = ggplot2::element_text(size = st$fontSize, colour = "#0f172a"),
            plot.title = ggplot2::element_text(size = st$fontSize * 1.12, face = "bold", colour = "#0f172a", margin = ggplot2::margin(b = 4)),
            plot.subtitle = ggplot2::element_text(size = st$fontSize * 0.86, colour = "#475569", margin = ggplot2::margin(b = 10)),
            axis.title = ggplot2::element_text(size = st$fontSize * 0.95, face = "bold", colour = "#1e293b"),
            axis.text = ggplot2::element_text(size = st$fontSize * 0.85, colour = "#334155"),
            legend.title = ggplot2::element_text(size = st$fontSize * 0.85, face = "bold"),
            legend.text = ggplot2::element_text(size = st$fontSize * 0.82),
            strip.text = ggplot2::element_text(size = st$fontSize * 0.9, face = "bold"),
            panel.grid.minor = ggplot2::element_blank(),
            plot.margin = ggplot2::margin(14, 22, 14, 14, "pt")
        )
}

pandora_interp_save_svg <- function(plot_obj, st, tmp_hash, width_mult = 1.0, height_mult = 1.0) {
    cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) resolve_plots_cache_dir() else tempdir(check = TRUE)
    p_svg <- pandora_alloc_atomic_svg(cache_dir, tmp_hash)
    on.exit(unlink(c(p_svg$tmp_svg, p_svg$tmp_png), force = TRUE), add = TRUE)
    w_in <- max(5, min(36, st$plotSize * st$aspectRatio * width_mult))
    h_in <- max(4.5, min(36, st$plotSize * height_mult))
    if (exists("pandora_open_svg", mode = "function")) pandora_open_svg(p_svg$tmp_svg, width = w_in, height = h_in, pointsize = 12, family = "sans", bg = "white") else grDevices::svg(p_svg$tmp_svg, width = w_in, height = h_in, pointsize = 12, onefile = TRUE, family = "sans", bg = "white", antialias = "default")
    svg_dev <- grDevices::dev.cur()
    on.exit(if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) try(grDevices::dev.off(svg_dev), silent = TRUE), add = TRUE)
    suppressWarnings(print(plot_obj))
    if (svg_dev > 1L && svg_dev %in% grDevices::dev.list()) grDevices::dev.off(svg_dev)
    committed <- pandora_commit_atomic_svg(p_svg, convert_png = FALSE)
    committed$final_svg
}

# ------------------------------------------------------------------------------
# 1. Publication 1D Feature Effect Figure (PDP + ICE, Centered c-ICE, 1D ALE)
# ------------------------------------------------------------------------------
plot_pub_effect_1d <- function(feat_obj, model_method, y_axis_label, effect_type = "pdp_ice", settings = list(), tmp_hash = "pub1d") {
    if (is.null(feat_obj)) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 6L)
    primary_col <- cols[1L]
    is_num <- isTRUE(feat_obj$isNumeric)
    eff_mode <- tolower(as.character(effect_type %||% "pdp_ice")[1L])

    show_mean <- !identical(settings$showMeanCurve, FALSE)
    show_ice <- !identical(settings$showIceLines, FALSE)
    show_iqr <- !identical(settings$showIqrBand, FALSE)
    show_loess <- isTRUE(settings$showLoessTrend)
    show_rug <- !identical(settings$showRugTicks, FALSE)

    if (identical(eff_mode, "ale_1d") && length(feat_obj$aleX) >= 2L) {
        ax <- if (is_num) as.numeric(unlist(feat_obj$aleX)) else factor(as.character(unlist(feat_obj$aleX)), levels = as.character(unlist(feat_obj$aleX)))
        ay <- as.numeric(unlist(feat_obj$aleY))
        aly <- if (length(feat_obj$aleLoessY) == length(ay)) as.numeric(unlist(feat_obj$aleLoessY)) else ay
        df_ale <- data.frame(x = ax, y = ay, loess_y = aly, stringsAsFactors = FALSE)
        sub_txt <- sprintf(
            "%s | Accumulated Local Effect (unbiased for correlated predictors) | Delta(p10->p90) = %+.4f",
            model_method, as.numeric(feat_obj$summary$aleDeltaP10P90 %||% feat_obj$summary$deltaP10P90 %||% 0)
        )
        p <- ggplot2::ggplot(df_ale, ggplot2::aes(x = x, y = y, group = 1)) +
            ggplot2::geom_hline(yintercept = 0, linetype = "dashed", colour = "#94a3b8", linewidth = 0.6)
        if (show_mean || !show_loess) {
            p <- p +
                ggplot2::geom_line(colour = primary_col, linewidth = st$lineWidth * 1.25) +
                ggplot2::geom_point(colour = primary_col, size = st$pointSize * 1.4)
        }
        if (show_loess && is_num) {
            p <- p + ggplot2::geom_line(ggplot2::aes(y = loess_y), colour = "#d97706", linetype = "dashed", linewidth = st$lineWidth * 1.2)
        }
        p <- p +
            ggplot2::labs(
                title = paste0("1D Accumulated Local Effect (ALE): ", feat_obj$display),
                subtitle = sub_txt,
                x = feat_obj$display,
                y = paste0("Centered ALE on ", y_axis_label)
            ) +
            pandora_interp_base_theme(st)

        if (show_rug && is_num && length(feat_obj$rugPoints) > 0L) {
            rug_x <- as.numeric(vapply(feat_obj$rugPoints, function(rp) as.numeric(rp$x %||% NA_real_), numeric(1L)))
            rug_df <- data.frame(rx = rug_x[is.finite(rug_x)])
            if (nrow(rug_df) > 0L) {
                p <- p + ggplot2::geom_rug(data = rug_df, ggplot2::aes(x = rx), inherit.aes = FALSE, sides = "b", alpha = 0.35, colour = "#334155")
            }
        }
        return(pandora_interp_save_svg(p, st, tmp_hash, width_mult = 0.9, height_mult = 0.72))
    }

    # PDP + ICE or Centered c-ICE
    use_centered <- identical(eff_mode, "c_ice")
    gx <- if (is_num) as.numeric(unlist(feat_obj$gridX)) else factor(as.character(unlist(feat_obj$gridX)), levels = as.character(unlist(feat_obj$gridX)))
    mean_y <- as.numeric(unlist(if (use_centered) feat_obj$cPdpY else feat_obj$pdpY))
    loess_src <- if (use_centered) feat_obj$cLoessY else feat_obj$loessY
    loess_y <- if (length(loess_src) == length(mean_y)) as.numeric(unlist(loess_src)) else mean_y
    band_lo <- as.numeric(unlist(if (use_centered) feat_obj$cQ25 else feat_obj$q25))
    band_hi <- as.numeric(unlist(if (use_centered) feat_obj$cQ75 else feat_obj$q75))
    df_pdp <- data.frame(x = gx, y = mean_y, loess_y = loess_y, q25 = band_lo, q75 = band_hi, stringsAsFactors = FALSE)

    # Flatten ICE curves
    ice_rows <- list()
    if (length(feat_obj$iceCurves) > 0L) {
        for (ic in feat_obj$iceCurves) {
            yv <- as.numeric(unlist(if (use_centered) ic$cy else ic$y))
            if (length(yv) == length(gx)) {
                ice_rows[[length(ice_rows) + 1L]] <- data.frame(
                    x = gx,
                    y = yv,
                    sample_id = as.character(ic$sampleId),
                    true_out = as.character(ic$trueOutcome %||% ""),
                    stringsAsFactors = FALSE
                )
            }
        }
    }
    df_ice <- if (length(ice_rows) > 0L) do.call(rbind, ice_rows) else NULL

    ref_y <- if (use_centered) 0 else as.numeric(feat_obj$summary$baselineMean %||% NA_real_)
    title_prefix <- if (use_centered) "Centered ICE (c-ICE) & Mean Shift: " else "Partial Dependence (PDP) & ICE Profiles: "
    y_lbl_eff <- if (use_centered) paste0("Delta ", y_axis_label, " (vs. p10 anchor)") else y_axis_label
    sub_txt <- sprintf(
        "%s | Delta(p10->p90) = %+.4f | Shape: %s | ICE Slope SD = %.4f (%d trajectories)",
        model_method,
        as.numeric(feat_obj$summary$deltaP10P90 %||% 0),
        as.character(feat_obj$summary$shape %||% "Profile"),
        as.numeric(feat_obj$summary$iceHeterogeneity %||% 0),
        as.integer(feat_obj$summary$nIceDisplayed %||% 0L)
    )

    p <- ggplot2::ggplot()
    if (is.finite(ref_y)) {
        p <- p + ggplot2::geom_hline(yintercept = ref_y, linetype = "dashed", colour = "#64748b", linewidth = 0.55)
    }
    if (show_ice && !is.null(df_ice) && nrow(df_ice) > 0L) {
        p <- p + ggplot2::geom_line(
            data = df_ice,
            ggplot2::aes(x = x, y = y, group = sample_id),
            colour = if (!show_mean && !show_loess) primary_col else "#94a3b8",
            alpha = if (!show_mean && !show_loess) 0.36 else 0.24,
            linewidth = if (!show_mean && !show_loess) 0.58 else 0.45
        )
    }
    if (show_iqr && is_num) {
        p <- p + ggplot2::geom_ribbon(
            data = df_pdp,
            ggplot2::aes(x = x, ymin = q25, ymax = q75),
            fill = primary_col,
            alpha = 0.16
        )
    }
    if (show_mean) {
        p <- p +
            ggplot2::geom_line(data = df_pdp, ggplot2::aes(x = x, y = y, group = 1), colour = primary_col, linewidth = st$lineWidth * 1.35) +
            ggplot2::geom_point(data = df_pdp, ggplot2::aes(x = x, y = y), colour = primary_col, size = st$pointSize * 1.15)
    } else if (show_loess) {
        p <- p + ggplot2::geom_point(data = df_pdp, ggplot2::aes(x = x, y = y), colour = primary_col, alpha = 0.55, size = st$pointSize * 1.25)
    }
    if (show_loess && is_num) {
        p <- p + ggplot2::geom_line(
            data = df_pdp,
            ggplot2::aes(x = x, y = loess_y, group = 1),
            colour = "#d97706",
            linetype = if (show_mean) "dashed" else "solid",
            linewidth = st$lineWidth * 1.35
        )
    }

    if (show_rug && is_num && length(feat_obj$rugPoints) > 0L) {
        rug_x <- as.numeric(vapply(feat_obj$rugPoints, function(rp) as.numeric(rp$x %||% NA_real_), numeric(1L)))
        rug_cls <- vapply(feat_obj$rugPoints, function(rp) as.character(rp$trueOutcome %||% ""), character(1L))
        ok_rg <- is.finite(rug_x)
        rug_df <- data.frame(rx = rug_x[ok_rg], cls = rug_cls[ok_rg], stringsAsFactors = FALSE)
        if (nrow(rug_df) > 0L) {
            u_cls <- unique(rug_df$cls[nzchar(rug_df$cls)])
            if (length(u_cls) >= 2L && length(u_cls) <= 6L) {
                rug_cols <- setNames(pandora_interp_discrete_colors(st$paletteName, length(u_cls)), u_cls)
                p <- p +
                    ggplot2::geom_rug(data = rug_df, ggplot2::aes(x = rx, colour = cls), inherit.aes = FALSE, sides = "b", alpha = 0.55, length = grid::unit(0.028, "npc")) +
                    ggplot2::scale_colour_manual(values = rug_cols, name = "Observed Class")
            } else {
                p <- p + ggplot2::geom_rug(data = rug_df, ggplot2::aes(x = rx), inherit.aes = FALSE, sides = "b", alpha = 0.4, colour = "#334155")
            }
        }
    }

    p <- p +
        ggplot2::labs(
            title = paste0(title_prefix, feat_obj$display),
            subtitle = sub_txt,
            x = feat_obj$display,
            y = y_lbl_eff,
            caption = "Bold curve: Cohort mean effect | Shaded band: 25th-75th percentile ICE IQR | Thin lines: Individual holdout samples"
        ) +
        pandora_interp_base_theme(st) +
        ggplot2::theme(plot.caption = ggplot2::element_text(size = st$fontSize * 0.72, colour = "#64748b"))

    pandora_interp_save_svg(p, st, tmp_hash, width_mult = 0.92, height_mult = 0.74)
}

# ------------------------------------------------------------------------------
# 2. Multi-Model 1D Feature Effect Overlay Figure
# ------------------------------------------------------------------------------
plot_pub_multimodel_effect_1d <- function(effects_by_model, feat_rem, y_axis_label, effect_type = "pdp_ice", models_summary = list(), settings = list(), tmp_hash = "pubmm1d") {
    st <- pandora_interp_resolve_style(settings)
    eff_mode <- tolower(as.character(effect_type %||% "pdp_ice")[1L])
    metric_lookup <- list()
    for (ms in models_summary) {
        lbl <- ms$method
        if (!is.null(ms$primaryMetricValue)) {
            lbl <- sprintf("%s (%s %.3f)%s", ms$method, ms$primaryMetricName, ms$primaryMetricValue, if (isTRUE(ms$isDegenerateFlat)) " [Flat]" else "")
        }
        metric_lookup[[ms$method]] <- lbl
    }

    rows <- list()
    feat_disp <- feat_rem
    is_num <- TRUE
    for (m_name in names(effects_by_model)) {
        f_obj <- effects_by_model[[m_name]][[feat_rem]]
        if (is.null(f_obj)) next
        feat_disp <- f_obj$display
        is_num <- isTRUE(f_obj$isNumeric)
        m_lbl <- metric_lookup[[m_name]] %||% m_name

        if (identical(eff_mode, "ale_1d") && length(f_obj$aleX) >= 2L) {
            xv <- if (is_num) as.numeric(unlist(f_obj$aleX)) else as.character(unlist(f_obj$aleX))
            yv <- as.numeric(unlist(f_obj$aleY))
            rows[[length(rows) + 1L]] <- data.frame(model = m_lbl, x = xv, y = yv, q25 = yv, q75 = yv, stringsAsFactors = FALSE)
        } else {
            use_c <- identical(eff_mode, "c_ice")
            xv <- if (is_num) as.numeric(unlist(f_obj$gridX)) else as.character(unlist(f_obj$gridX))
            yv <- as.numeric(unlist(if (use_c) f_obj$cPdpY else f_obj$pdpY))
            lo <- as.numeric(unlist(if (use_c) f_obj$cQ25 else f_obj$q25))
            hi <- as.numeric(unlist(if (use_c) f_obj$cQ75 else f_obj$q75))
            rows[[length(rows) + 1L]] <- data.frame(model = m_lbl, x = xv, y = yv, q25 = lo, q75 = hi, stringsAsFactors = FALSE)
        }
    }
    if (length(rows) == 0L) return(NULL)
    df_all <- do.call(rbind, rows)
    u_models <- unique(df_all$model)
    df_all$model <- factor(df_all$model, levels = u_models)
    cols <- setNames(pandora_interp_discrete_colors(st$paletteName, length(u_models)), u_models)

    y_lbl <- if (identical(eff_mode, "ale_1d")) {
        paste0("Centered 1D ALE on ", y_axis_label)
    } else if (identical(eff_mode, "c_ice")) {
        paste0("Delta ", y_axis_label, " (vs. p10 anchor)")
    } else {
        y_axis_label
    }

    p <- ggplot2::ggplot(df_all, ggplot2::aes(x = x, y = y, colour = model, fill = model, group = model))
    if (identical(eff_mode, "ale_1d") || identical(eff_mode, "c_ice")) {
        p <- p + ggplot2::geom_hline(yintercept = 0, linetype = "dashed", colour = "#94a3b8", linewidth = 0.55)
    }
    if (is_num && !identical(eff_mode, "ale_1d")) {
        p <- p + ggplot2::geom_ribbon(ggplot2::aes(ymin = q25, ymax = q75), alpha = 0.10, colour = NA)
    }
    p <- p +
        ggplot2::geom_line(linewidth = st$lineWidth * 1.25) +
        ggplot2::geom_point(size = st$pointSize * 1.15) +
        ggplot2::scale_colour_manual(values = cols, name = "Trained Model") +
        ggplot2::scale_fill_manual(values = cols, name = "Trained Model") +
        ggplot2::labs(
            title = paste0("Multi-Model Response Comparison: ", feat_disp),
            subtitle = paste0("Comparing ", length(u_models), " selected models across holdout evaluation range"),
            x = feat_disp,
            y = y_lbl
        ) +
        pandora_interp_base_theme(st) +
        ggplot2::theme(legend.position = "top")

    pandora_interp_save_svg(p, st, tmp_hash, width_mult = 0.95, height_mult = 0.75)
}

# ------------------------------------------------------------------------------
# 3. Publication 2D Interaction Screening & Joint Surface Figure
# ------------------------------------------------------------------------------
plot_pub_interactions_panel <- function(ia_obj, model_method, y_axis_label, surface_type = "ale_2d", settings = list(), tmp_hash = "pub2d") {
    if (is.null(ia_obj)) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 4L)
    surf_key <- if (identical(tolower(as.character(surface_type %||% "ale_2d")[1L]), "pdp_2d")) "pdp_2d" else "ale_2d"
    surf <- ia_obj$surfaces[[surf_key]] %||% ia_obj$surfaces$ale_2d %||% ia_obj$surfaces$pdp_2d

    # Panel A: Friedman H-statistic bar/lollipop
    p_h <- NULL
    if (length(ia_obj$overallH) > 0L) {
        h_df <- do.call(rbind, lapply(ia_obj$overallH, function(it) {
            data.frame(feature = as.character(it$display), h = as.numeric(it$hScore %||% 0), stringsAsFactors = FALSE)
        }))
        h_df <- head(h_df[order(-h_df$h), , drop = FALSE], 12L)
        h_df$feature <- factor(h_df$feature, levels = rev(h_df$feature))
        p_h <- ggplot2::ggplot(h_df, ggplot2::aes(x = h, y = feature)) +
            ggplot2::geom_segment(ggplot2::aes(x = 0, xend = h, y = feature, yend = feature), colour = "#94a3b8", linewidth = 0.9) +
            ggplot2::geom_point(colour = cols[1L], size = st$pointSize * 2.2) +
            ggplot2::scale_x_continuous(limits = c(0, max(0.25, max(h_df$h, na.rm = TRUE) * 1.15))) +
            ggplot2::labs(
                title = "A. Friedman's H-Statistic Screening",
                subtitle = paste0(model_method, " | Share of prediction variance from interactions"),
                x = "Interaction Strength (H)",
                y = NULL
            ) +
            pandora_interp_base_theme(st)
    }

    # Panel B: 2D Joint Surface + Observed Sample Coordinates
    p_s <- NULL
    if (!is.null(surf) && length(surf$cells) > 0L) {
        x_vals <- unlist(surf$xValues)
        y_vals <- unlist(surf$yValues)
        is_n1 <- isTRUE(ia_obj$focalFeature$isNumeric)
        is_n2 <- isTRUE(ia_obj$partnerFeature$isNumeric)

        mask_hull <- isTRUE(settings$maskConvexHull)
        tile_df <- do.call(rbind, lapply(surf$cells, function(cl) {
            xi <- as.integer(cl[[1L]]) + 1L
            yi <- as.integer(cl[[2L]]) + 1L
            zv <- as.numeric(cl[[3L]])
            ih <- if (length(cl) >= 4L) as.integer(cl[[4L]]) else 1L
            data.frame(
                x = if (is_n1) as.numeric(x_vals[xi]) else as.character(x_vals[xi]),
                y = if (is_n2) as.numeric(y_vals[yi]) else as.character(y_vals[yi]),
                z = zv,
                in_hull = ih,
                stringsAsFactors = FALSE
            )
        }))
        if (mask_hull && any(tile_df$in_hull == 1L)) {
            tile_df <- tile_df[tile_df$in_hull == 1L, , drop = FALSE]
        }

        fill_lbl <- if (identical(surf_key, "ale_2d")) "2nd-Order\nALE" else "Joint\nPrediction"
        surf_title <- if (identical(surf_key, "ale_2d")) "B. 2D Second-Order ALE Surface" else "B. 2D Joint Partial Dependence Surface"
        hull_note <- if (mask_hull && !is.null(surf$inHullCoveragePct)) sprintf(" | Convex-Hull (%s%% grid)", surf$inHullCoveragePct) else ""
        pair_sub <- sprintf(
            "%s x %s%s | Joint Swing = %.4f%s",
            ia_obj$focalFeature$display,
            ia_obj$partnerFeature$display,
            if (!is.null(ia_obj$pairHScore)) sprintf(" (Pair H = %.3f)", ia_obj$pairHScore) else "",
            as.numeric(surf$jointSwing %||% 0),
            hull_note
        )

        p_s <- ggplot2::ggplot(tile_df, ggplot2::aes(x = x, y = y, fill = z)) +
            ggplot2::geom_tile() +
            ggplot2::scale_fill_gradientn(colours = pandora_interp_continuous_colors(st$paletteName, 64L), name = fill_lbl) +
            ggplot2::labs(
                title = surf_title,
                subtitle = pair_sub,
                x = ia_obj$focalFeature$display,
                y = ia_obj$partnerFeature$display
            ) +
            pandora_interp_base_theme(st)

        if (is_n1 && is_n2 && length(ia_obj$observedPoints) > 0L) {
            ox <- vapply(ia_obj$observedPoints, function(pt) as.numeric(pt$x %||% NA_real_), numeric(1L))
            oy <- vapply(ia_obj$observedPoints, function(pt) as.numeric(pt$y %||% NA_real_), numeric(1L))
            ok_o <- is.finite(ox) & is.finite(oy)
            if (any(ok_o)) {
                obs_df <- data.frame(ox = ox[ok_o], oy = oy[ok_o])
                p_s <- p_s + ggplot2::geom_point(
                    data = obs_df,
                    ggplot2::aes(x = ox, y = oy),
                    inherit.aes = FALSE,
                    shape = 21,
                    fill = "white",
                    colour = "#0f172a",
                    alpha = 0.55,
                    size = st$pointSize * 1.15
                )
            }
        }
    }

    combined <- if (!is.null(p_h) && !is.null(p_s) && requireNamespace("patchwork", quietly = TRUE)) {
        p_h + p_s + patchwork::plot_layout(widths = c(1, 1.35))
    } else if (!is.null(p_s)) {
        p_s
    } else {
        p_h
    }
    if (is.null(combined)) return(NULL)
    pandora_interp_save_svg(combined, st, tmp_hash, width_mult = 1.15, height_mult = 0.75)
}

# ------------------------------------------------------------------------------
# 4. Publication Global Attribution & Tree Surrogate Figures
# ------------------------------------------------------------------------------
plot_pub_global_importance <- function(glob_obj, model_method, settings = list(), tmp_hash = "pubglob") {
    if (is.null(glob_obj) || length(glob_obj$permutationImportance) == 0L) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 4L)

    imp_list <- head(glob_obj$permutationImportance, 20L)
    df_imp <- do.call(rbind, lapply(imp_list, function(it) {
        data.frame(
            feature = as.character(it$display),
            med = as.numeric(it$lossDrop %||% 0),
            q05 = as.numeric(it$lossDropQ05 %||% 0),
            q95 = as.numeric(it$lossDropQ95 %||% 0),
            stringsAsFactors = FALSE
        )
    }))
    df_imp$feature <- factor(df_imp$feature, levels = rev(df_imp$feature))

    p <- ggplot2::ggplot(df_imp, ggplot2::aes(x = med, y = feature)) +
        ggplot2::geom_vline(xintercept = 0, linetype = "dashed", colour = "#94a3b8", linewidth = 0.55) +
        ggplot2::geom_errorbarh(ggplot2::aes(xmin = q05, xmax = q95), height = 0.28, colour = "#64748b", linewidth = 0.7) +
        ggplot2::geom_point(colour = cols[1L], size = st$pointSize * 2.3) +
        ggplot2::labs(
            title = paste0("Holdout Permutation Feature Importance: ", model_method),
            subtitle = sprintf(
                "Metric: %s | %d features account for >=80%% of total attribution",
                as.character(glob_obj$lossMetricLabel %||% "Permutation Loss Increase"),
                as.integer(glob_obj$effectiveFeatures80Pct %||% nrow(df_imp))
            ),
            x = as.character(glob_obj$lossMetricLabel %||% "Loss Increase When Feature Permuted"),
            y = NULL,
            caption = "Points: Median holdout loss increase across permutations | Horizontal bars: 5th-95th percentile interval"
        ) +
        pandora_interp_base_theme(st)

    pandora_interp_save_svg(p, st, tmp_hash, width_mult = 0.95, height_mult = 0.78)
}

plot_pub_tree_surrogate <- function(surr_obj, model_method, y_axis_label, settings = list(), tmp_hash = "pubsurr") {
    if (is.null(surr_obj) || length(surr_obj$rules) == 0L) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 4L)

    df_r <- do.call(rbind, lapply(seq_along(surr_obj$rules), function(idx) {
        rl <- surr_obj$rules[[idx]]
        wrapped_rule <- paste(strwrap(as.character(rl$rule), width = 46L), collapse = "\n")
        lbl <- sprintf("Leaf #%d (n=%d, %.1f%%)\n%s", as.integer(rl$nodeId), as.integer(rl$nSamples), as.numeric(rl$pctSamples %||% 0), wrapped_rule)
        data.frame(
            leaf_label = lbl,
            surr = as.numeric(rl$surrogatePrediction %||% 0),
            bb_mean = as.numeric(rl$meanBlackBoxPrediction %||% 0),
            q25 = as.numeric(rl$q25BlackBox %||% 0),
            q75 = as.numeric(rl$q75BlackBox %||% 0),
            stringsAsFactors = FALSE
        )
    }))
    df_r$leaf_label <- factor(df_r$leaf_label, levels = rev(df_r$leaf_label))

    p <- ggplot2::ggplot(df_r, ggplot2::aes(y = leaf_label)) +
        ggplot2::geom_errorbarh(ggplot2::aes(xmin = q25, xmax = q75), height = 0.25, colour = "#64748b", linewidth = 0.85) +
        ggplot2::geom_point(ggplot2::aes(x = bb_mean, colour = "Black-Box Mean (IQR)"), size = st$pointSize * 2.3) +
        ggplot2::geom_point(ggplot2::aes(x = surr, colour = "Surrogate Rule Prediction"), shape = 18, size = st$pointSize * 2.8) +
        ggplot2::scale_colour_manual(values = c("Black-Box Mean (IQR)" = cols[1L], "Surrogate Rule Prediction" = cols[2L]), name = NULL) +
        ggplot2::labs(
            title = paste0("Global Decision-Tree Surrogate Rules: ", model_method),
            subtitle = sprintf("Surrogate Fidelity R^2 = %.3f (Max Depth = %d | %d Terminal Rule Leaves)", as.numeric(surr_obj$rSquared %||% 0), as.integer(surr_obj$maxDepth %||% 3L), nrow(df_r)),
            x = y_axis_label,
            y = NULL
        ) +
        pandora_interp_base_theme(st) +
        ggplot2::theme(legend.position = "top")

    pandora_interp_save_svg(p, st, tmp_hash, width_mult = 1.05, height_mult = 0.8)
}

# ------------------------------------------------------------------------------
# 5. Publication Local Sample Waterfall & 2-Sample Contrast Figures
# ------------------------------------------------------------------------------
pandora_build_local_waterfall_ggplot <- function(sample_exp, model_method, y_axis_label, local_type = "shapley", st = NULL, x_limits = NULL) {
    if (is.null(sample_exp)) return(NULL)
    if (is.null(st)) st <- pandora_interp_resolve_style(list())
    use_lime <- identical(tolower(as.character(local_type %||% "shapley")[1L]), "lime")

    if (use_lime && !is.null(sample_exp$lime) && length(sample_exp$lime$contributions) > 0L) {
        lm_obj <- sample_exp$lime
        df_l <- do.call(rbind, lapply(lm_obj$contributions, function(cb) {
            w <- as.numeric(cb$weight %||% 0)
            data.frame(
                label = as.character(cb$ruleDescription %||% cb$display),
                weight = w,
                dir = ifelse(w >= 0, "Supports / Increases", "Contradicts / Decreases"),
                stringsAsFactors = FALSE
            )
        }))
        df_l$label <- factor(df_l$label, levels = rev(unique(df_l$label)))
        df_l$dir <- factor(df_l$dir, levels = c("Supports / Increases", "Contradicts / Decreases"))
        p <- ggplot2::ggplot(df_l, ggplot2::aes(x = weight, y = label, fill = dir)) +
            ggplot2::geom_vline(xintercept = 0, colour = "#475569", linewidth = 0.6) +
            ggplot2::geom_col(width = 0.66, alpha = 0.92, show.legend = TRUE) +
            ggplot2::scale_fill_manual(
                values = c("Supports / Increases" = "#2563eb", "Contradicts / Decreases" = "#dc2626"),
                limits = c("Supports / Increases", "Contradicts / Decreases"),
                drop = FALSE,
                name = "Local Effect"
            ) +
            ggplot2::labs(
                title = sprintf("LIME Local Explanation - %s (%s)", sample_exp$sampleId, model_method),
                subtitle = sprintf(
                    "Observed: %s | Pred = %.4f | Local Fidelity R^2 = %.3f",
                    as.character(sample_exp$trueOutcome %||% "N/A"),
                    as.numeric(sample_exp$prediction %||% 0),
                    as.numeric(lm_obj$localR2 %||% 0)
                ),
                x = paste0("Local Feature Weight on ", y_axis_label),
                y = NULL
            ) +
            pandora_interp_base_theme(st) +
            ggplot2::theme(legend.position = "top")
        if (!is.null(x_limits) && length(x_limits) == 2L && all(is.finite(x_limits))) {
            p <- p + ggplot2::coord_cartesian(xlim = x_limits)
        }
        return(p)
    }

    sh_obj <- sample_exp$shapley
    if (is.null(sh_obj) || length(sh_obj$contributions) == 0L) return(NULL)

    base_v <- as.numeric(sh_obj$baseline %||% 0)
    pred_v <- as.numeric(sh_obj$prediction %||% 0)
    contribs <- sh_obj$contributions
    n_c <- length(contribs)

    wf_rows <- list()
    cur_v <- base_v
    for (i in seq_len(n_c)) {
        cb <- contribs[[i]]
        phi_v <- as.numeric(cb$phi %||% 0)
        next_v <- cur_v + phi_v
        lbl <- as.character(cb$featureValueLabel %||% cb$display)
        if (!is.null(cb$cohortPercentile) && !isTRUE(cb$isRemainder)) {
            lbl <- sprintf("%s (p%d)", lbl, as.integer(cb$cohortPercentile))
        }
        role <- if (isTRUE(cb$isRemainder)) {
            "Other Features"
        } else if (phi_v >= 0) {
            "Increases Prediction (+phi)"
        } else {
            "Decreases Prediction (-phi)"
        }
        wf_rows[[i]] <- data.frame(
            step = i,
            label = lbl,
            start = cur_v,
            end = next_v,
            xmin = min(cur_v, next_v),
            xmax = max(cur_v, next_v),
            phi = phi_v,
            phi_txt = sprintf("%+.4f", phi_v),
            role = role,
            stringsAsFactors = FALSE
        )
        cur_v <- next_v
    }
    df_wf <- do.call(rbind, wf_rows)
    df_wf$label <- make.unique(df_wf$label, sep = " ")
    df_wf$y_idx <- rev(seq_len(nrow(df_wf)))
    y_breaks <- df_wf$y_idx
    y_labels <- df_wf$label

    span_x <- max(1e-4, max(c(df_wf$xmax, base_v, pred_v, x_limits)) - min(c(df_wf$xmin, base_v, pred_v, x_limits)))
    df_wf$txt_x <- ifelse(df_wf$phi >= 0, df_wf$xmax + 0.018 * span_x, df_wf$xmin - 0.018 * span_x)
    df_wf$txt_hj <- ifelse(df_wf$phi >= 0, 0, 1)

    role_levels <- if (any(df_wf$role == "Other Features")) {
        c("Increases Prediction (+phi)", "Decreases Prediction (-phi)", "Other Features")
    } else {
        c("Increases Prediction (+phi)", "Decreases Prediction (-phi)")
    }
    df_wf$role <- factor(df_wf$role, levels = role_levels)

    p <- ggplot2::ggplot(df_wf) +
        ggplot2::geom_vline(xintercept = base_v, linetype = "dashed", colour = "#64748b", linewidth = 0.65) +
        ggplot2::geom_vline(xintercept = pred_v, linetype = "solid", colour = "#0f172a", linewidth = 0.8) +
        ggplot2::geom_rect(
            ggplot2::aes(xmin = xmin, xmax = xmax, ymin = y_idx - 0.34, ymax = y_idx + 0.34, fill = role),
            alpha = 0.92,
            show.legend = TRUE
        ) +
        ggplot2::geom_text(
            ggplot2::aes(x = txt_x, y = y_idx, label = phi_txt, hjust = txt_hj),
            size = st$labelSize * 0.88,
            colour = "#1e293b",
            fontface = "bold"
        ) +
        ggplot2::scale_y_continuous(breaks = y_breaks, labels = y_labels) +
        ggplot2::scale_x_continuous(
            expand = ggplot2::expansion(mult = c(0.14, 0.14))
        ) +
        ggplot2::scale_fill_manual(
            values = c(
                "Increases Prediction (+phi)" = "#2563eb",
                "Decreases Prediction (-phi)" = "#dc2626",
                "Other Features" = "#94a3b8"
            ),
            limits = role_levels,
            drop = FALSE,
            name = "Shapley Attribution"
        ) +
        ggplot2::labs(
            title = sprintf("Shapley Waterfall - %s (%s)", sample_exp$sampleId, model_method),
            subtitle = sprintf(
                "Observed: %s | E[f(X)] = %.4f -> f(x) = %.4f (Delta = %+.4f)",
                as.character(sample_exp$trueOutcome %||% "N/A"),
                base_v,
                pred_v,
                pred_v - base_v
            ),
            x = y_axis_label,
            y = NULL
        ) +
        pandora_interp_base_theme(st) +
        ggplot2::theme(legend.position = "top")
    if (!is.null(x_limits) && length(x_limits) == 2L && all(is.finite(x_limits))) {
        p <- p + ggplot2::coord_cartesian(xlim = x_limits)
    }
    p
}

plot_pub_local_waterfall <- function(sample_exp, model_method, y_axis_label, local_type = "shapley", settings = list(), tmp_hash = "publoc") {
    st <- pandora_interp_resolve_style(settings)
    p <- pandora_build_local_waterfall_ggplot(sample_exp, model_method, y_axis_label, local_type = local_type, st = st)
    if (is.null(p)) return(NULL)
    pandora_interp_save_svg(p, st, tmp_hash, width_mult = 1.05, height_mult = 0.78)
}

pandora_compute_local_x_bounds <- function(sample_exp, use_lime = FALSE) {
    if (is.null(sample_exp)) return(c(NA_real_, NA_real_))
    if (isTRUE(use_lime)) {
        if (is.null(sample_exp$lime) || length(sample_exp$lime$contributions) == 0L) return(c(NA_real_, NA_real_))
        ws <- vapply(sample_exp$lime$contributions, function(cb) as.numeric(cb$weight %||% 0), numeric(1L))
        return(range(c(0, ws), na.rm = TRUE))
    }
    sh <- sample_exp$shapley
    if (is.null(sh) || length(sh$contributions) == 0L) return(c(NA_real_, NA_real_))
    bv <- as.numeric(sh$baseline %||% 0)
    pv <- as.numeric(sh$prediction %||% 0)
    phis <- vapply(sh$contributions, function(cb) as.numeric(cb$phi %||% 0), numeric(1L))
    cum_pts <- c(bv, pv, bv + cumsum(phis))
    rng <- range(cum_pts[is.finite(cum_pts)], na.rm = TRUE)
    pad <- max(0.02, diff(rng) * 0.14)
    c(rng[1L] - pad, rng[2L] + pad)
}

plot_pub_local_contrast <- function(sample_a, sample_b, model_method, y_axis_label, local_type = "shapley", settings = list(), tmp_hash = "pubcontrast") {
    if (is.null(sample_a) || is.null(sample_b)) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    use_lime <- identical(tolower(as.character(local_type %||% "shapley")[1L]), "lime")
    ra <- pandora_compute_local_x_bounds(sample_a, use_lime = use_lime)
    rb <- pandora_compute_local_x_bounds(sample_b, use_lime = use_lime)
    shared_xlim <- if (all(is.finite(c(ra, rb)))) c(min(ra[1L], rb[1L]), max(ra[2L], rb[2L])) else NULL

    pa <- pandora_build_local_waterfall_ggplot(sample_a, model_method, y_axis_label, local_type = local_type, st = st, x_limits = shared_xlim)
    pb <- pandora_build_local_waterfall_ggplot(sample_b, model_method, y_axis_label, local_type = local_type, st = st, x_limits = shared_xlim)
    if (is.null(pa) && is.null(pb)) return(NULL)
    if (is.null(pa) || is.null(pb) || !requireNamespace("patchwork", quietly = TRUE)) {
        return(pandora_interp_save_svg(pa %||% pb, st, tmp_hash, width_mult = 1.05, height_mult = 0.78))
    }
    comb <- pa + pb + patchwork::plot_layout(ncol = 2L, guides = "collect") & ggplot2::theme(legend.position = "top")
    pandora_interp_save_svg(comb, st, tmp_hash, width_mult = 1.55, height_mult = 0.82)
}

# ------------------------------------------------------------------------------
# Legacy Backward-Compatible Plot Wrappers (Upgraded Styling & Clean Y-Axis)
# ------------------------------------------------------------------------------
plot_interpretation_scatter <- function(pdp_data, original_feature_name, original_outcome_name, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL) {
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 3L)
    cls_suffix <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0(" (", target_class_label, ")") else ""
    y_label <- if (isTRUE(is_prob)) paste0("Predicted Probability", cls_suffix) else paste0("Predicted ", original_outcome_name)

    p <- ggplot2::ggplot(pdp_data, ggplot2::aes(x = .data[[original_feature_name]], y = yhat)) +
        ggplot2::geom_point(alpha = 0.65, colour = cols[1L], size = st$pointSize * 1.3) +
        ggplot2::geom_smooth(method = "loess", se = FALSE, colour = cols[2L], linewidth = st$lineWidth) +
        ggplot2::labs(
            title = paste("Partial Dependence Profile:", original_feature_name),
            subtitle = paste0("Outcome: ", original_outcome_name, cls_suffix),
            x = original_feature_name,
            y = y_label
        ) +
        pandora_interp_base_theme(st)
    pandora_interp_save_svg(p, st, tmp_hash)
}

plot_interpretation_heatmap <- function(pd_interaction, original_name1, original_name2, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL) {
    st <- pandora_interp_resolve_style(settings)
    cls_line <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0("\n(", target_class_label, ")") else ""
    fill_label <- if (isTRUE(is_prob)) paste0("Predicted\nProbability", cls_line) else "Predicted\nValue"

    p <- ggplot2::ggplot(pd_interaction, ggplot2::aes(x = .data[[original_name1]], y = .data[[original_name2]], fill = yhat)) +
        ggplot2::geom_tile() +
        ggplot2::scale_fill_gradientn(colours = pandora_interp_continuous_colors(st$paletteName, 64L), name = fill_label) +
        ggplot2::labs(
            title = paste("2D Joint Partial Dependence:", original_name1, "x", original_name2),
            x = original_name1,
            y = original_name2
        ) +
        pandora_interp_base_theme(st)
    pandora_interp_save_svg(p, st, tmp_hash)
}

plot_interpretation_ice <- function(ice_data, original_feature_name, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL) {
    st <- pandora_interp_resolve_style(settings)
    cols <- pandora_interp_discrete_colors(st$paletteName, 2L)
    cls_suffix <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0(" (", target_class_label, ")") else ""
    y_label <- if (isTRUE(is_prob)) paste0("Predicted Probability", cls_suffix) else "Predicted Value"

    p <- if ("yhat.id" %in% names(ice_data)) {
        ggplot2::ggplot(ice_data, ggplot2::aes(x = .data[[original_feature_name]], y = yhat, group = yhat.id))
    } else {
        ggplot2::ggplot(ice_data, ggplot2::aes(x = .data[[original_feature_name]], y = yhat))
    }
    p <- p +
        ggplot2::geom_line(alpha = 0.28, colour = cols[1L], linewidth = 0.5) +
        ggplot2::labs(title = paste("ICE Trajectories:", original_feature_name), x = original_feature_name, y = y_label) +
        pandora_interp_base_theme(st) +
        ggplot2::theme(legend.position = "none")
    pandora_interp_save_svg(p, st, tmp_hash)
}

plot_interpretation_lime <- function(explanation, i, settings, tmp_hash) {
    if (is.null(explanation) || nrow(explanation) == 0L) return(NULL)
    st <- pandora_interp_resolve_style(settings)
    p <- lime::plot_features(explanation) +
        ggplot2::ggtitle(paste("LIME Local Explanation - Sample", i)) +
        pandora_interp_base_theme(st)
    pandora_interp_save_svg(p, st, tmp_hash)
}
