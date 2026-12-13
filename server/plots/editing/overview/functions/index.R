plot_tableplot = function(dataset, settings, fileHeader){
    old_warn <- getOption("warn")
    on.exit(options(warn = old_warn), add = TRUE)

    results <- list(status = FALSE, data = NULL)

    names(dataset) <- plyr::mapvalues(names(dataset), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)
    input_args <- list(dataset, fontsize = settings$fontSize, plot = FALSE)

    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$data <- R.utils::withTimeout(do.call(tabplot::tableplot, input_args), elapsed = 120, cpu = Inf, onTimeout = "error")
        ),
        error = function(e) { return(e) }
    )

    options(warn = -1)
    if (!inherits(model.execution, "error") && !inherits(results$data, "try-error") && !is.null(results$data)) {
        results$status <- TRUE
    } else {
        if (inherits(results$data, "try-error")) {
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$data <- model.execution$message
    }

    return(results)
}

save_tableplot = function(plot_data, path, settings){
    old_warn <- getOption("warn")
    prev_dev <- grDevices::dev.cur()
    on.exit({
        while (grDevices::dev.cur() > prev_dev && grDevices::dev.cur() > 1L) {
            try(grDevices::dev.off(), silent = TRUE)
        }
        options(warn = old_warn)
    }, add = TRUE)

    results <- list(status = FALSE, data = NULL)
    input_args <- list(plot_data, filename = path, width = 12 * settings$aspect_ratio, height = 12, onePage = TRUE)

    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$data <- R.utils::withTimeout(do.call(tabplot::tableSave, input_args), elapsed = 120, cpu = Inf, onTimeout = "error")
        ),
        error = function(e) { return(e) }
    )
    while (grDevices::dev.cur() > prev_dev && grDevices::dev.cur() > 1L) {
        try(grDevices::dev.off(), silent = TRUE)
    }
    options(warn = -1)
    if (!inherits(model.execution, "error") && !inherits(results$data, "try-error") &&
        file.exists(path) && !is.na(file.info(path)$size) && file.info(path)$size > 0) {
        results$status <- TRUE
    } else {
        if (inherits(results$data, "try-error")) {
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$data <- TRUE
    }
    return(results)
}

plot_matrix_plot = function(dataset, settings, fileHeader){

    print("Generating plot_matrix_plot")

    if (length(settings$selectedColumns) > 5L) {
        ## Limit selected columns to 5
        settings$selectedColumns <- tail(settings$selectedColumns, n = 5L)
    }

    theme_set(safe_ggplot_theme(settings$theme))
    renderedPlot <- NULL

    # Coerce numeric-like character columns (e.g., containing stray tokens like "NAna") to numeric
    # and drop remaining high-cardinality (>15 levels) discrete columns so GGally::ggpairs() won't abort.
    sanitize_matrix_df <- function(df, keep_group = NULL, max_levels = 15L) {
        keep_cols <- character(0)
        for (cn in names(df)) {
            if (!is.null(keep_group) && identical(cn, keep_group)) {
                df[[cn]] <- as.factor(df[[cn]])
                keep_cols <- c(keep_cols, cn)
                next
            }
            col <- df[[cn]]
            if (is.character(col) || is.factor(col)) {
                raw_chr <- trimws(as.character(col))
                non_empty <- !is.na(raw_chr) & nzchar(raw_chr)
                parsed <- suppressWarnings(as.numeric(raw_chr))
                if (sum(non_empty) > 0L && (sum(is.finite(parsed)) / sum(non_empty)) >= 0.5) {
                    df[[cn]] <- parsed
                    if (sum(is.finite(parsed)) >= 2L) {
                        keep_cols <- c(keep_cols, cn)
                    }
                    next
                }
                n_lvls <- length(unique(raw_chr[non_empty]))
                if (n_lvls >= 1L && n_lvls <= max_levels) {
                    df[[cn]] <- as.factor(raw_chr)
                    keep_cols <- c(keep_cols, cn)
                }
            } else {
                keep_cols <- c(keep_cols, cn)
            }
        }
        df[, keep_cols, drop = FALSE]
    }

    if (!is.null(settings$groupingVariable) && length(settings$groupingVariable) > 0L) {
        print("Generating plot_matrix_plot grouped")
        settings$groupingVariable <- tail(settings$groupingVariable, n = 1L)
        groupingVariableOriginal <- fileHeader %>% filter(remapped %in% settings$groupingVariable)
        groupingVariableOriginal <- groupingVariableOriginal$original[1]

        plot_dataset <- dataset %>%
            select_if(~ sum(!is.na(.)) > 0) %>%
            select(any_of(c(settings$selectedColumns, settings$groupingVariable)))

        names(plot_dataset) <- plyr::mapvalues(names(plot_dataset), from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE)

        if (!is.na(groupingVariableOriginal) && groupingVariableOriginal %in% names(plot_dataset) && ncol(plot_dataset) >= 2L) {
            plot_dataset <- sanitize_matrix_df(plot_dataset, keep_group = groupingVariableOriginal)
            grp_lvls <- nlevels(plot_dataset[[groupingVariableOriginal]])
            if (ncol(plot_dataset) >= 2L && nrow(plot_dataset) >= 2L && grp_lvls >= 1L && grp_lvls <= 15L) {
                renderedPlot <- tryCatch(
                    GGally::ggpairs(
                        plot_dataset,
                        title = paste0("Correlation matrix by ", groupingVariableOriginal),
                        mapping = ggplot2::aes(colour = .data[[groupingVariableOriginal]]),
                        lower = list(continuous = GGally::wrap("smooth", alpha = 0.3, size = 0.1), discrete = "blank", combo = "blank"),
                        diag = list(discrete = "barDiag", continuous = GGally::wrap("densityDiag", alpha = 0.5)),
                        upper = list(combo = GGally::wrap("box_no_facet", alpha = 0.5))
                    ),
                    error = function(e) {
                        message("plot_matrix_plot (grouped) failed: ", conditionMessage(e))
                        NULL
                    }
                )
            }
        }
    } else {
        print("Generating plot_matrix_plot single")

        plot_dataset <- as.data.frame(dataset)
        valid_columns <- settings$selectedColumns[settings$selectedColumns %in% colnames(plot_dataset)]
        if (length(valid_columns) < 2L) {
            print("No valid columns found in dataset to generate the plot. Ensure at least two columns are selected.")
            renderedPlot <- NULL
        } else {
            plot_dataset <- plot_dataset %>%
                select(any_of(valid_columns))

            existing_mapped_columns <- valid_columns[valid_columns %in% fileHeader$remapped]
            if (length(existing_mapped_columns) > 0L) {
                plot_dataset <- plot_dataset %>%
                    rename_with(~ plyr::mapvalues(.x, from = fileHeader$remapped, to = fileHeader$original, warn_missing = FALSE), .cols = all_of(existing_mapped_columns))
            }

            plot_dataset <- sanitize_matrix_df(plot_dataset) %>%
                drop_na()

            if (ncol(plot_dataset) >= 2L && nrow(plot_dataset) >= 2L) {
                renderedPlot <- tryCatch(
                    GGally::ggpairs(
                        plot_dataset,
                        title = "Correlation matrix",
                        lower = list(
                            continuous = GGally::wrap("smooth", alpha = 0.3, size = 0.1),
                            discrete = "blank",
                            combo = "blank"
                        ),
                        diag = list(
                            discrete = "barDiag",
                            continuous = GGally::wrap("densityDiag", alpha = 0.5)
                        ),
                        upper = list(combo = GGally::wrap("box_no_facet", alpha = 0.5))
                    ),
                    error = function(e) {
                        message("plot_matrix_plot (single) failed: ", conditionMessage(e))
                        NULL
                    }
                )
                if (!is.null(renderedPlot)) {
                    print("Plot generated successfully.")
                }
            } else {
                print("Insufficient columns or rows for plotting. At least two columns and rows are required for a correlation matrix.")
                renderedPlot <- NULL
            }
        }
    }

    if (!is.null(renderedPlot)) {
        renderedPlot <- renderedPlot +
            theme(text = element_text(size = settings$fontSize), axis.title.x = element_blank(), axis.text.x = element_blank(), axis.ticks.x = element_blank())
    }

    return(renderedPlot)
}
