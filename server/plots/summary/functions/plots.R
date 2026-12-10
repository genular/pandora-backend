build_roc_palette <- function(n, palette_name = "Set1") {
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
        base_n <- max(3L, n)
        return(RColorBrewer::brewer.pal(base_n, palette_name)[seq_len(n)])
    }
    base_colors <- RColorBrewer::brewer.pal(max_col, palette_name)
    return(grDevices::colorRampPalette(base_colors)(n))
}


plot_auc_roc_multiclass_testing <- function(roc_data, settings, tmp_hash, method, ci_ribbon_df = NULL){

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    lbl_levels <- unique(as.character(roc_data$Label))
    n_curves <- max(1L, length(lbl_levels))
    curve_colors <- setNames(build_roc_palette(n_curves, settings$colorPalette), lbl_levels)
    legend_cols <- if (n_curves <= 4L) 1L else 2L

    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Label, group = Class))
    if (!is.null(ci_ribbon_df) && is.data.frame(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = Label, group = Label),
                alpha = 0.16,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    plotData <- plotData +
                geom_line(linewidth = 1) +
                coord_equal() +
                style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                          minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                          guide = TRUE,
                          xlab = "False Positive Rate (FPR) (1 - Specificity)",
                          ylab = "True Positive Rate (TPR) (Sensitivity)",
                          theme = roc_theme_fn) +
                geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
                scale_color_manual(values = curve_colors) +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.box = "vertical",
                    legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
                    legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE, title.position = "top")) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Testing set - One-vs-One",
                     color = "Class Comparison (AUC)")


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}


plot_auc_roc_multiclass_testing_single <- function(roc_data, auc_labels, settings, tmp_hash, method, ci_ribbon_df = NULL){

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    cls_levels <- if (is.factor(roc_data$Class)) levels(roc_data$Class) else unique(as.character(roc_data$Class))
    n_classes <- max(1L, length(cls_levels))
    curve_colors <- setNames(build_roc_palette(n_classes, settings$colorPalette), cls_levels)
    legend_cols <- if (n_classes <= 4L) 1L else 2L

    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Class))
    if (!is.null(ci_ribbon_df) && is.data.frame(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = Class),
                alpha = 0.16,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    plotData <- plotData +
                geom_line(linewidth = 1) +
                coord_equal() +
                style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                          minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                          guide = TRUE,
                          xlab = "False Positive Rate (FPR) (1 - Specificity)",
                          ylab = "True Positive Rate (TPR) (Sensitivity)",
                          theme = roc_theme_fn) +
                geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
                scale_color_manual(values = curve_colors, labels = auc_labels) +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.box = "vertical",
                    legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
                    legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE, title.position = "top")) +
                labs(title = paste0("One-vs-All ROC Curves for ", method),
                     subtitle = "Testing set - One-vs-All",
                     color = "Class (AUC)")


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}

plot_auc_roc_multiclass_training <- function(roc_data, settings, tmp_hash, method, ci_ribbon_df = NULL){

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    lbl_levels <- unique(as.character(roc_data$Label))
    n_curves <- max(1L, length(lbl_levels))
    curve_colors <- setNames(build_roc_palette(n_curves, settings$colorPalette), lbl_levels)
    legend_cols <- if (n_curves <= 4L) 1L else 2L
    group_col <- if ("Comparison" %in% names(roc_data)) "Comparison" else "Label"

    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Label, group = .data[[group_col]]))
    if (!is.null(ci_ribbon_df) && is.data.frame(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = Label, group = Label),
                alpha = 0.16,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    plotData <- plotData +
                geom_line(linewidth = 1) +
                coord_equal() +
                style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                          minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                          guide = TRUE,
                          xlab = "False Positive Rate (FPR) (1 - Specificity)",
                          ylab = "True Positive Rate (TPR) (Sensitivity)",
                          theme = roc_theme_fn) +
                geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
                scale_color_manual(values = curve_colors) +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.box = "vertical",
                    legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
                    legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE, title.position = "top")) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Training set - One-vs-One",
                     color = "Class Comparison (AUC)")


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}

plot_auc_roc_multiclass_training_single <- function(roc_data, auc_labels, settings, tmp_hash, method, ci_ribbon_df = NULL){
    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    cls_levels <- if (is.factor(roc_data$Class)) levels(roc_data$Class) else unique(as.character(roc_data$Class))
    n_classes <- max(1L, length(cls_levels))
    curve_colors <- setNames(build_roc_palette(n_classes, settings$colorPalette), cls_levels)
    legend_cols <- if (n_classes <= 4L) 1L else 2L

    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Class))
    if (!is.null(ci_ribbon_df) && is.data.frame(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = Class),
                alpha = 0.16,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    plotData <- plotData +
                geom_line(linewidth = 1) +
                coord_equal() +
                style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                          minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                          guide = TRUE,
                          xlab = "False Positive Rate (FPR) (1 - Specificity)",
                          ylab = "True Positive Rate (TPR) (Sensitivity)",
                          theme = roc_theme_fn) +
                geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
                scale_color_manual(values = curve_colors, labels = auc_labels) +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.box = "vertical",
                    legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
                    legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE, title.position = "top")) +
                labs(title = paste0("One-vs-All ROC Curves for ", method),
                     subtitle = "Training set - One-vs-All",
                     color = "Class (AUC)")

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}



### TWO CLASS PLOTS
plot_auc_roc_training_probabilities <- function(trainingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, tmp_hash){

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    primary_code <- as.character(outcome_mapping_primary$class_remapped[1])
    if (is.null(trainingPredictions) || !(primary_code %in% names(trainingPredictions))) {
        return(FALSE)
    }

    plot_df <- trainingPredictions
    plot_df$.marker <- suppressWarnings(as.numeric(plot_df[[primary_code]]))
    # Explicit 0/1 indicator (1 = positive/primary class) so plotROC::geom_roc never inverts the curve
    plot_df$.disease <- as.integer(as.character(plot_df$obs) == primary_code)
    plot_df$method <- as.character(plot_df$method)
    plot_df <- plot_df[is.finite(plot_df$.marker) & !is.na(plot_df$.disease) & !is.na(plot_df$method), , drop = FALSE]

    if (nrow(plot_df) == 0L || length(unique(plot_df$.disease)) < 2L) {
        return(FALSE)
    }

    methods_vec <- sort(unique(plot_df$method))
    n_methods <- max(1L, length(methods_vec))
    curve_colors <- setNames(build_roc_palette(n_methods, settings$colorPalette), methods_vec)
    pos_lbl <- as.character(outcome_mapping_primary$class_original[1])

    method_labels <- setNames(methods_vec, methods_vec)
    ribbon_list <- list()
    for (m in methods_vec) {
        sub_df <- plot_df[plot_df$method == m, , drop = FALSE]
        if (length(unique(sub_df$.disease)) >= 2L) {
            roc_m <- tryCatch(
                pROC::roc(response = sub_df$.disease, predictor = sub_df$.marker, levels = c(0L, 1L), direction = "<", quiet = TRUE),
                error = function(e) NULL
            )
            if (!is.null(roc_m)) {
                ci_m <- compute_roc_delong_ci(roc_m)
                method_labels[m] <- format_auc_ci_label(m, ci_m$auc, ci_m)
                rib_m <- compute_roc_ci_ribbon(roc_m, settings)
                if (!is.null(rib_m) && nrow(rib_m) > 0L) {
                    rib_m$method <- m
                    ribbon_list[[m]] <- rib_m
                }
            }
        }
    }
    ci_ribbon_df <- if (length(ribbon_list) > 0L) do.call(rbind, ribbon_list) else NULL

    plotData <- ggplot(plot_df, aes(m = .marker, d = .disease, color = method))
    if (!is.null(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = method),
                alpha = 0.14,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    show_cutoffs <- isTRUE(settings$showCutoffs) || n_methods <= 1L
    roc_layer <- if (show_cutoffs) {
        geom_roc(
            cutoffs.at = c(0.1, 0.25, 0.5, 0.75, 0.9),
            labelround = 2,
            hjust = -0.35,
            vjust = 1.4,
            linealpha = 1,
            increasing = TRUE,
            pointsize = settings$pointSize,
            labelsize = settings$labelSize
        )
    } else {
        geom_roc(n.cuts = 0, labels = FALSE, linealpha = 1, increasing = TRUE)
    }
    plotData <- plotData +
        roc_layer +
        coord_equal() +
        style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                  minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                  guide = TRUE,
                  xlab = "False Positive Rate (FPR) (1 - Specificity)",
                  ylab = "True Positive Rate (TPR) (Sensitivity)",
                  theme = roc_theme_fn) +
        geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
        scale_color_manual(values = curve_colors, labels = method_labels) +
        labs(title = paste0("ROC Curves - Positive class: ", pos_lbl),
             subtitle = "Training set - Predicted Probabilities",
             color = "Model (AUC / 95% DeLong CI)") +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.box = "vertical",
            legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
            legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        guides(color = guide_legend(ncol = if (n_methods <= 4L) 1L else 2L, byrow = TRUE, title.position = "top"))


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}

plot_auc_roc_testing_probabilities <- function(testingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, tmp_hash){
    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    primary_code <- as.character(outcome_mapping_primary$class_remapped[1])
    if (is.null(testingPredictions) || nrow(testingPredictions) == 0L) {
        return(FALSE)
    }

    plot_df <- testingPredictions
    plot_df$.marker <- suppressWarnings(as.numeric(plot_df$predictionObject))
    # Explicit 0/1 indicator (1 = positive/primary class) so plotROC::geom_roc never inverts the curve
    plot_df$.disease <- as.integer(as.character(plot_df$referenceData) == primary_code)
    plot_df$method <- as.character(plot_df$method)
    plot_df <- plot_df[is.finite(plot_df$.marker) & !is.na(plot_df$.disease) & !is.na(plot_df$method), , drop = FALSE]

    if (nrow(plot_df) == 0L || length(unique(plot_df$.disease)) < 2L) {
        return(FALSE)
    }

    methods_vec <- sort(unique(plot_df$method))
    n_methods <- max(1L, length(methods_vec))
    curve_colors <- setNames(build_roc_palette(n_methods, settings$colorPalette), methods_vec)
    pos_lbl <- as.character(outcome_mapping_primary$class_original[1])

    method_labels <- setNames(methods_vec, methods_vec)
    ribbon_list <- list()
    for (m in methods_vec) {
        sub_df <- plot_df[plot_df$method == m, , drop = FALSE]
        if (length(unique(sub_df$.disease)) >= 2L) {
            roc_m <- tryCatch(
                pROC::roc(response = sub_df$.disease, predictor = sub_df$.marker, levels = c(0L, 1L), direction = "<", quiet = TRUE),
                error = function(e) NULL
            )
            if (!is.null(roc_m)) {
                ci_m <- compute_roc_delong_ci(roc_m)
                method_labels[m] <- format_auc_ci_label(m, ci_m$auc, ci_m)
                rib_m <- compute_roc_ci_ribbon(roc_m, settings)
                if (!is.null(rib_m) && nrow(rib_m) > 0L) {
                    rib_m$method <- m
                    ribbon_list[[m]] <- rib_m
                }
            }
        }
    }
    ci_ribbon_df <- if (length(ribbon_list) > 0L) do.call(rbind, ribbon_list) else NULL

    plotData <- ggplot(plot_df, aes(m = .marker, d = .disease, color = method))
    if (!is.null(ci_ribbon_df) && nrow(ci_ribbon_df) > 0L) {
        plotData <- plotData +
            geom_ribbon(
                data = ci_ribbon_df,
                aes(x = FPR, ymin = TPR_low, ymax = TPR_high, fill = method),
                alpha = 0.14,
                inherit.aes = FALSE,
                show.legend = FALSE
            ) +
            scale_fill_manual(values = curve_colors)
    }
    show_cutoffs <- isTRUE(settings$showCutoffs) || n_methods <= 1L
    roc_layer <- if (show_cutoffs) {
        geom_roc(
            cutoffs.at = c(0.1, 0.25, 0.5, 0.75, 0.9),
            labelround = 2,
            hjust = -0.35,
            vjust = 1.4,
            linealpha = 1,
            increasing = TRUE,
            pointsize = settings$pointSize,
            labelsize = settings$labelSize
        )
    } else {
        geom_roc(n.cuts = 0, labels = FALSE, linealpha = 1, increasing = TRUE)
    }
    plotData <- plotData +
        roc_layer +
        coord_equal() +
        style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                  minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                  guide = TRUE,
                  xlab = "False Positive Rate (FPR) (1 - Specificity)",
                  ylab = "True Positive Rate (TPR) (Sensitivity)",
                  theme = roc_theme_fn) +
        geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
        scale_color_manual(values = curve_colors, labels = method_labels) +
        labs(title = paste0("ROC Curves - Positive class: ", pos_lbl),
             subtitle = "Testing set - Predicted Probabilities",
             color = "Model (AUC / 95% DeLong CI)") +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.box = "vertical",
            legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
            legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        guides(color = guide_legend(ncol = if (n_methods <= 4L) 1L else 2L, byrow = TRUE, title.position = "top"))


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}


plot_auc_roc_class_labels <- function(predictions, outcome_mapping_primary, outcome_mapping_secondary, settings, tmp_hash){

    theme_set(safe_ggplot_theme(settings$theme))

    if (is.null(predictions) || nrow(predictions) == 0L) {
        return(FALSE)
    }

    primary_code <- as.character(outcome_mapping_primary$class_remapped[1])

    # Check if 'pred' column exists and has non-NA data
    if ("pred" %in% names(predictions) && any(!is.na(predictions$pred))) {
        predictions$numeric_pred <- as.numeric(as.character(predictions$pred) == primary_code)
    } else if ("predictionObject" %in% names(predictions) && any(!is.na(predictions$predictionObject))) {
        names(predictions)[names(predictions) == "referenceData"] <- "obs"
        names(predictions)[names(predictions) == "predictionObject"] <- "pred"
        predictions$numeric_pred <- as.numeric(as.character(predictions$pred) == primary_code)
    } else {
        print("===> ERROR: No valid prediction data found.")
        return(FALSE)
    }

    if (!("obs" %in% names(predictions))) {
        return(FALSE)
    }

    # Initialize a list to store ROC objects for each model
    roc_list <- list()

    # Calculate ROC for each method with explicit 0/1 response and fixed direction = "<"
    methods <- unique(as.character(predictions$method))
    for (method in methods) {
        mask <- as.character(predictions$method) == method
        obs_sub <- as.character(predictions$obs[mask])
        pred_sub <- predictions$numeric_pred[mask]
        valid <- !is.na(obs_sub) & is.finite(pred_sub)
        binary_obs <- as.integer(obs_sub[valid] == primary_code)
        if (length(unique(binary_obs)) < 2L) {
            next
        }
        roc_data <- tryCatch(
            pROC::roc(response = binary_obs, predictor = pred_sub[valid], levels = c(0L, 1L), direction = "<", quiet = TRUE),
            error = function(e) NULL
        )
        if (!is.null(roc_data)) {
            roc_list[[method]] <- roc_data
        }
    }

    if (length(roc_list) == 0L) {
        return(FALSE)
    }

    # Create a dataframe for plotting
    roc_plot_data <- do.call(rbind, lapply(names(roc_list), function(m) {
        df <- data.frame(
            FPR = 1 - roc_list[[m]]$specificities,
            TPR = roc_list[[m]]$sensitivities,
            Method = m,
            stringsAsFactors = FALSE
        )
        df[order(df$FPR, df$TPR), , drop = FALSE]
    }))

    if (is.null(roc_plot_data) || nrow(roc_plot_data) == 0L) {
        return(FALSE)
    }

    methods_vec <- sort(unique(roc_plot_data$Method))
    n_methods <- max(1L, length(methods_vec))
    curve_colors <- setNames(build_roc_palette(n_methods, settings$colorPalette), methods_vec)
    method_labels <- vapply(methods_vec, function(m) {
        ci_m <- compute_roc_delong_ci(roc_list[[m]])
        format_auc_ci_label(m, ci_m$auc, ci_m)
    }, character(1))
    names(method_labels) <- methods_vec

    plotData <- ggplot(roc_plot_data, aes(x = FPR, y = TPR, color = Method)) +
                geom_line(linewidth = 1) +
                coord_equal() +
                geom_abline(slope = 1, intercept = 0, linetype = "dashed", color = "gray") +
                labs(title = paste0("ROC Curves by Model - Positive class: ", outcome_mapping_primary$class_original),
                     subtitle = "Model comparison - Class label predictions",
                     x = "False Positive Rate (1 - Specificity)",
                     y = "True Positive Rate (Sensitivity)",
                     color = "Model") +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.box = "vertical",
                    legend.title = element_text(face = "bold", size = max(9, settings$fontSize - 1)),
                    legend.text = element_text(size = max(8.5, settings$fontSize - 1.5)),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = if (n_methods <= 4L) 1L else 2L, byrow = TRUE, title.position = "top")) +
                scale_color_manual(values = curve_colors, labels = method_labels)

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path)
}
