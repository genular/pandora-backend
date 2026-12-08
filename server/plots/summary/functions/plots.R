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


plot_auc_roc_multiclass_testing <- function(roc_data, settings, tmp_hash, method){ 

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    n_curves <- max(1L, length(unique(roc_data$Label)))
    curve_colors <- build_roc_palette(n_curves, settings$colorPalette)
    legend_cols <- if (n_curves <= 2L) n_curves else if (n_curves <= 6L) 2L else 3L
   
    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Label, group = Class)) +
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
                    legend.title = element_text(face = "bold"),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE)) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Testing set \u2014 One-vs-One",
                     color = "Class Comparison (AUC)") 


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}


plot_auc_roc_multiclass_testing_single <- function(roc_data, auc_labels, settings, tmp_hash, method){ 

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    n_classes <- max(1L, length(unique(roc_data$Class)))
    curve_colors <- build_roc_palette(n_classes, settings$colorPalette)
    legend_cols <- if (n_classes <= 3L) n_classes else if (n_classes <= 6L) 2L else 3L
   
    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Class)) +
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
                    legend.title = element_text(face = "bold"),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE)) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Testing set \u2014 One-vs-All",
                     color = "Class (AUC)") 


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_auc_roc_multiclass_training <- function(roc_data, settings, tmp_hash, method){ 

    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    n_curves <- max(1L, length(unique(roc_data$Label)))
    curve_colors <- build_roc_palette(n_curves, settings$colorPalette)
    legend_cols <- if (n_curves <= 2L) n_curves else if (n_curves <= 6L) 2L else 3L
    group_col <- if ("Comparison" %in% names(roc_data)) "Comparison" else "Label"
   
    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Label, group = .data[[group_col]])) +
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
                    legend.title = element_text(face = "bold"),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE)) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Training set \u2014 One-vs-One",
                     color = "Class Comparison (AUC)") 


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_auc_roc_multiclass_training_single <- function(roc_data, auc_labels, settings, tmp_hash, method){
    roc_theme_fn <- function() safe_ggplot_theme(settings$theme, default = "theme_bw")
    theme_set(roc_theme_fn())

    n_classes <- max(1L, length(unique(roc_data$Class)))
    curve_colors <- build_roc_palette(n_classes, settings$colorPalette)
    legend_cols <- if (n_classes <= 3L) n_classes else if (n_classes <= 6L) 2L else 3L

    plotData <- ggplot(roc_data, aes(x = FPR, y = TPR, color = Class)) +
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
                    legend.title = element_text(face = "bold"),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(ncol = legend_cols, byrow = TRUE)) +
                labs(title = paste0("Multi-class ROC Curves for ", method),
                     subtitle = "Training set \u2014 One-vs-All",
                     color = "Class (AUC)") 

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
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
    plot_df <- plot_df[is.finite(plot_df$.marker) & !is.na(plot_df$.disease), , drop = FALSE]

    if (nrow(plot_df) == 0L || length(unique(plot_df$.disease)) < 2L) {
        return(FALSE)
    }

    n_methods <- max(1L, length(unique(plot_df$method)))
    curve_colors <- build_roc_palette(n_methods, settings$colorPalette)
    pos_lbl <- as.character(outcome_mapping_primary$class_original[1])

    plotData <- ggplot(plot_df, aes(m = .marker, d = .disease, color = method)) + 
        geom_roc(hjust = -0.4, vjust = 1.5, linealpha = 1, increasing = TRUE, pointsize = settings$pointSize, labelsize = settings$labelSize) + 
        coord_equal() +
        style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                  minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                  guide = TRUE, 
                  xlab = "False Positive Rate (FPR) (1 - Specificity)",
                  ylab = "True Positive Rate (TPR) (Sensitivity)",
                  theme = roc_theme_fn) + 
        geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
        scale_color_manual(values = curve_colors) +
        labs(title = paste0("ROC Curves — Positive class: ", pos_lbl),
             subtitle = "Training set \u2014 Predicted Probabilities",
             color = "Model") +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        guides(color = guide_legend(nrow = ceiling(n_methods / 4), byrow = TRUE))


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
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
    plot_df <- plot_df[is.finite(plot_df$.marker) & !is.na(plot_df$.disease), , drop = FALSE]

    if (nrow(plot_df) == 0L || length(unique(plot_df$.disease)) < 2L) {
        return(FALSE)
    }

    n_methods <- max(1L, length(unique(plot_df$method)))
    curve_colors <- build_roc_palette(n_methods, settings$colorPalette)
    pos_lbl <- as.character(outcome_mapping_primary$class_original[1])

    plotData <- ggplot(plot_df, aes(m = .marker, d = .disease, color = method)) + 
        geom_roc(hjust = -0.4, vjust = 1.5, linealpha = 1, increasing = TRUE, pointsize = settings$pointSize, labelsize = settings$labelSize) + 
        coord_equal() +
        style_roc(major.breaks = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1),
                  minor.breaks = c(seq(0, 0.1, by = 0.01), seq(0.9, 1, by = 0.01)),
                  guide = TRUE, 
                  xlab = "False Positive Rate (FPR) (1 - Specificity)",
                  ylab = "True Positive Rate (TPR) (Sensitivity)",
                  theme = roc_theme_fn) + 
        geom_abline(slope = 1, intercept = 0, color = "#D3D3D3", alpha = 0.85, linetype="longdash") +
        scale_color_manual(values = curve_colors) +
        labs(title = paste0("ROC Curves — Positive class: ", pos_lbl),
             subtitle = "Testing set \u2014 Predicted Probabilities",
             color = "Model") +
        theme(
            text = element_text(size = settings$fontSize),
            legend.position = "bottom",
            legend.title = element_text(face = "bold"),
            plot.margin = margin(12, 18, 12, 12, "pt")
        ) +
        guides(color = guide_legend(nrow = ceiling(n_methods / 4), byrow = TRUE))


    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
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

    n_methods <- max(1L, length(unique(roc_plot_data$Method)))
    curve_colors <- build_roc_palette(n_methods, settings$colorPalette)

    plotData <- ggplot(roc_plot_data, aes(x = FPR, y = TPR, color = Method)) +
                geom_line(linewidth = 1) +
                coord_equal() +
                geom_abline(slope = 1, intercept = 0, linetype = "dashed", color = "gray") +
                labs(title = paste0("ROC Curves by Model \u2014 Positive class: ", outcome_mapping_primary$class_original),
                     subtitle = "Model comparison \u2014 Class label predictions",
                     x = "False Positive Rate (1 - Specificity)",
                     y = "True Positive Rate (Sensitivity)",
                     color = "Model") +
                theme(
                    text = element_text(size = settings$fontSize),
                    legend.position = "bottom",
                    legend.title = element_text(face = "bold"),
                    plot.margin = margin(12, 18, 12, 12, "pt")
                ) +
                guides(color = guide_legend(nrow = ceiling(n_methods / 4), byrow = TRUE)) +
                scale_color_manual(values = curve_colors)

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = tempdir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}
