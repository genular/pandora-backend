sanitize_filename <- function(name) {
    # Trim leading and trailing whitespace
    trimmed_name <- trimws(name)
    
    # Replace slashes with underscore
    sanitized <- gsub("/", "_", trimmed_name)
    
    # Replace backticks with nothing
    sanitized <- gsub("`", "", sanitized)
    
    # Replace all remaining whitespace characters (spaces, tabs, new lines, etc.) with underscores
    sanitized <- gsub("\\s+", "_", sanitized)
    
    return(sanitized)
}



plot_interpretation_scatter <- function(pdp_data, original_feature_name, original_outcome_name, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL){

    theme_set(safe_ggplot_theme(settings$theme))
    cls_suffix <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0(" (", target_class_label, ")") else ""
    y_label <- if (isTRUE(is_prob)) paste0("Average Predicted Probability", cls_suffix) else "Average Prediction"

    plotData <- ggplot(pdp_data, aes(x = .data[[original_feature_name]], y = yhat)) +
        geom_point(alpha = 0.5) +
        geom_smooth(method = "loess", se = FALSE) +
        labs(title = paste("Scatter and Smoothed Trends of", original_feature_name, "on", original_outcome_name, "Prediction"),
             subtitle = if (nzchar(cls_suffix)) paste0("Target outcome class: ", target_class_label) else NULL,
             x = original_feature_name, y = y_label) +
        theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    suppressWarnings(print(plotData))
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_heatmap <- function(pd_interaction, original_name1, original_name2, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL){

    theme_set(safe_ggplot_theme(settings$theme))
    cls_line <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0("\n(", target_class_label, ")") else ""
    fill_label <- if (isTRUE(is_prob)) paste0("Predicted\nProbability", cls_line) else "Predicted\nValue"
    
    plotData <- ggplot(pd_interaction, aes(x = .data[[original_name1]], y = .data[[original_name2]], fill = yhat)) +
                geom_tile() +  # Use tiles to create the heatmap
                scale_fill_gradientn(colors = RColorBrewer::brewer.pal(9, "YlOrRd"), name = fill_label) +  # Color scale
                labs(title = paste("Interaction between", original_name1, "and", original_name2),
                     subtitle = if (nzchar(cls_line)) paste0("Target outcome class: ", target_class_label) else NULL,
                     x = original_name1, y = original_name2) +
                theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_ice <- function(ice_data, original_feature_name, settings, tmp_hash, is_prob = TRUE, target_class_label = NULL){

    theme_set(safe_ggplot_theme(settings$theme))
    cls_suffix <- if (isTRUE(is_prob) && !is.null(target_class_label) && nzchar(target_class_label)) paste0(" (", target_class_label, ")") else ""
    y_label <- if (isTRUE(is_prob)) paste0("Predicted Probability", cls_suffix) else "Predicted Value"
    
    if ("yhat.id" %in% names(ice_data)) {
        plotData <- ggplot(ice_data, aes(x = .data[[original_feature_name]], y = yhat, group = yhat.id))
    } else {
        plotData <- ggplot(ice_data, aes(x = .data[[original_feature_name]], y = yhat))
    }

    plotData <- plotData +
                geom_line(alpha = 0.3) +  # Use transparency to manage overplotting
                labs(title = paste("ICE Plot for", original_feature_name),
                     subtitle = if (nzchar(cls_suffix)) paste0("Target outcome class: ", target_class_label) else NULL,
                     x = original_feature_name,
                     y = y_label) +
                theme(legend.position = "none", text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_lime <- function(explanation, i, settings, tmp_hash){

    theme_set(safe_ggplot_theme(settings$theme))

    if (is.null(explanation) || nrow(explanation) == 0L) {
        return(NULL)
    }

    # Update plot with appropriate title using original feature names
    plotData <- lime::plot_features(explanation)

    # Enhance title with descriptive names
    enhanced_title <- paste("LIME Explanation for Instance", i, "\nFeatures: ", paste(unique(explanation$feature), collapse = ", "))
    plotData <- plotData + ggtitle(enhanced_title) +
                theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}


plot_interpretation_iml_featureimp <- function(mod, rename_vector_features, settings, tmp_hash, loss = "ce"){
    theme_set(safe_ggplot_theme(settings$theme))

    out <- tryCatch({
        suppressWarnings(iml::FeatureImp$new(mod, loss = loss, features = NULL))
    }, error = function(e) {
        cat("===> ERROR (iml_featureimp): ", conditionMessage(e), "\n")
        NULL
    })
    if (is.null(out)) {
        return(NULL)
    }

    plotData <- plot(out) +
                scale_y_discrete(labels = function(x) {
                    mapped <- unname(rename_vector_features[as.character(x)])
                    ifelse(is.na(mapped), as.character(x), mapped)
                }) +
                theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_iml_interaction <- function(mod, rename_vector_features, rename_vector_outcome, settings, tmp_hash){
    theme_set(safe_ggplot_theme(settings$theme))

    out <- tryCatch({
        suppressWarnings(iml::Interaction$new(mod, feature = NULL))
    }, error = function(e) {
        cat("===> ERROR (iml_interaction): ", conditionMessage(e), "\n")
        NULL
    })
    if (is.null(out)) {
        return(NULL)
    }
    
    plotData <- plot(out)
    if (!is.null(out$results) && ".class" %in% names(out$results) && length(rename_vector_outcome) > 0L) {
        plotData <- plotData + facet_wrap(~.class, labeller = labeller(.class = function(x) {
            mapped <- unname(rename_vector_outcome[as.character(x)])
            ifelse(is.na(mapped), as.character(x), mapped)
        }))
    }
    plotData <- plotData +
                scale_y_discrete(labels = function(x) {
                    mapped <- unname(rename_vector_features[as.character(x)])
                    ifelse(is.na(mapped), as.character(x), mapped)
                }) +
                theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_iml_featureeffect_ale <- function(mod, features_to_compare, rename_vector_features, rename_vector_outcome, settings, tmp_hash){
    theme_set(safe_ggplot_theme(settings$theme))

    out <- tryCatch({
        suppressWarnings({
            iml::FeatureEffect$new(mod, feature = features_to_compare, method = "ale")
        })
    }, error = function(e) {
        cat("===> ERROR (iml_featureeffect_ale): ", conditionMessage(e), "\n")
        NULL
    })

    if (is.null(out)) {
        return(NULL)
    }

    p <- plot(out)
    if (!is.null(out$results) && ".class" %in% names(out$results) && length(rename_vector_outcome) > 0L) {
        p <- p + facet_wrap(~.class, labeller = labeller(.class = function(x) {
            mapped <- unname(rename_vector_outcome[as.character(x)])
            ifelse(is.na(mapped), as.character(x), mapped)
        }))
    }
    lbl1 <- unname(rename_vector_features[features_to_compare[1]])
    if (is.na(lbl1)) lbl1 <- features_to_compare[1]
    if (length(features_to_compare) == 1L) {
        p <- p + xlab(lbl1)
    } else {
        lbl2 <- unname(rename_vector_features[features_to_compare[2]])
        if (is.na(lbl2)) lbl2 <- features_to_compare[2]
        # Keep continuous axes intact (never apply scale_x_discrete/scale_y_discrete to continuous ALE plots!)
        p <- p + xlab(lbl1) + ylab(lbl2)
    }
    plotData <- p + theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}

plot_interpretation_iml_featureeffect_pdp_ice <- function(mod, process_feature, rename_vector_outcome, settings, tmp_hash){
    theme_set(safe_ggplot_theme(settings$theme))

    out <- tryCatch({
        suppressWarnings(iml::FeatureEffect$new(mod, feature = as.character(process_feature$remapped[1]), method = "pdp+ice"))
    }, error = function(e) {
        cat("===> ERROR (iml_featureeffect_pdp_ice): ", conditionMessage(e), "\n")
        NULL
    })
    if (is.null(out)) {
        return(NULL)
    }

    p <- plot(out)
    if (!is.null(out$results) && ".class" %in% names(out$results) && length(rename_vector_outcome) > 0L) {
        p <- p + facet_wrap(~.class, labeller = labeller(.class = function(x) {
            mapped <- unname(rename_vector_outcome[as.character(x)])
            ifelse(is.na(mapped), as.character(x), mapped)
        }))
    }
    p <- p + xlab(as.character(process_feature$original[1]))
    plotData <- p + theme(text = element_text(size = settings$fontSize), plot.margin = margin(12, 28, 12, 12, "pt"))

    tmp_path <- tempfile(pattern = tmp_hash, tmpdir = resolve_plots_cache_dir(), fileext = ".svg")
    svg(tmp_path, width = settings$plot_size * settings$aspect_ratio, height = settings$plot_size, pointsize = 12, onefile = TRUE, family = "Arial", bg = "white", antialias = "default")
    on.exit(if (grDevices::dev.cur() > 1L) grDevices::dev.off(), add = TRUE)
    print(plotData)
    grDevices::dev.off()

    return(tmp_path) 
}
