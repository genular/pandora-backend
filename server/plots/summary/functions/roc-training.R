## TRAINIG ROC (PLOT 1):
## One-vs-All Strategy | SINGLE
roc_training_single <- function(modelData, settings, resampleID, outcome_mappings){

    # Map internal class names to external class names
    class_mapping <- setNames(modelData$info$outcome_mapping$class_original, modelData$info$outcome_mapping$class_remapped)

    # Extract observed class labels from the model data
    pred_df <- modelData$training$raw$data$pred
    if (is.null(pred_df) || nrow(pred_df) == 0 || is.null(pred_df$obs)) {
        return(list(roc_data = NULL, auc_labels = NULL))
    }
    observed <- as.character(pred_df$obs)

    # Use character vector so class_mapping[classes] indexes by NAME (never factor integer codes!)
    classes <- sort(unique(observed[!is.na(observed)]), decreasing = TRUE)

    # Classes defined in outcome_mappings
    defined_classes <- unique(as.character(outcome_mappings$class_remapped))

    roc_list <- list()

    # Compute ROC object for each class
    for (class in classes) {
        if (class %in% defined_classes) {
            cat(paste0("===> INFO: Calculating ROC TRAINING for class: ", class, "\n"))
            if (is.null(pred_df[[class]])) {
                cat(paste("Skipping ROC for class due to missing column in pred data:", class, "\n"))
                next
            }
            probs <- suppressWarnings(as.numeric(pred_df[[class]]))
            valid_mask <- !is.na(observed) & is.finite(probs)
            binary_observed <- ifelse(observed[valid_mask] == class, 1L, 0L)

            if (length(unique(binary_observed)) < 2) {
                cat(paste("Skipping ROC for class due to insufficient data:", class, "\n"))
                next
            }

            # Explicit levels = c(0, 1) and direction = "<" prevents pROC flipping AUC < 0.5
            roc_obj <- tryCatch(
                pROC::roc(response = binary_observed, predictor = probs[valid_mask], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                error = function(e) NULL
            )
            if (!is.null(roc_obj)) {
                roc_list[[class]] <- roc_obj
            }
        }
    }

    # Initialize an empty data frame for ROC data
    roc_data <- data.frame(FPR = numeric(), TPR = numeric(), Thresholds = numeric(), Class = character(), stringsAsFactors = FALSE)

    # Extract and bind data for each class
    for (class in names(roc_list)) {
        roc_item <- roc_list[[class]]
        tmp_data <- data.frame(
            FPR = 1 - roc_item$specificities,
            TPR = roc_item$sensitivities,
            Thresholds = roc_item$thresholds,
            Class = class,
            stringsAsFactors = FALSE
        )
        roc_data <- rbind(roc_data, tmp_data)
    }

    if (nrow(roc_data) < 1) {
        return(list(roc_data = NULL, auc_labels = NULL))
    }

    # Keep only classes present in roc_data and mapped in class_mapping
    present_classes <- classes[classes %in% names(roc_list)]
    class_levels <- unname(class_mapping[present_classes])
    valid_map <- !is.na(class_levels)
    present_classes <- present_classes[valid_map]
    class_levels <- class_levels[valid_map]
    if (length(present_classes) == 0) {
        present_classes <- names(roc_list)
        class_levels <- present_classes
    }

    roc_data$Class <- factor(as.character(roc_data$Class), levels = present_classes, labels = class_levels)
    roc_data <- roc_data[order(roc_data$Class, roc_data$FPR, roc_data$TPR), , drop = FALSE]

    # Calculate AUC values and map names to external class names
    auc_values <- vapply(present_classes, function(cl) as.numeric(pROC::auc(roc_list[[cl]])), numeric(1))
    auc_labels <- sprintf("%s - (%.2f)", class_levels, auc_values)
    names(auc_labels) <- class_levels

    return(list(roc_data = roc_data, auc_labels = auc_labels))
}

roc_training_multi <- function(modelData, settings, resampleID, outcome_mappings, selected_classes = NULL){

    class_mapping <- setNames(as.character(modelData$info$outcome_mapping$class_original), as.character(modelData$info$outcome_mapping$class_remapped))
    pred_df <- modelData$training$raw$data$pred
    if (is.null(pred_df) || nrow(pred_df) == 0 || is.null(pred_df$obs)) {
        return(list(roc_data = NULL))
    }
    observed <- as.character(pred_df$obs)
    classes <- sort(unique(observed[!is.na(observed)]), decreasing = TRUE)

    defined_classes <- unique(as.character(outcome_mappings$class_remapped))
    target_classes <- classes[classes %in% defined_classes]
    if (length(target_classes) < 2) {
        return(list(roc_data = NULL))
    }
    filter_subset <- if (!is.null(selected_classes) && length(selected_classes) > 0L && length(selected_classes) < length(defined_classes)) {
        as.character(selected_classes)
    } else {
        NULL
    }

    roc_data <- data.frame(FPR = numeric(), TPR = numeric(), Class = character(), Comparison = character(), Thresholds = numeric(), stringsAsFactors = FALSE)
    auc_values <- list()

    # True One-vs-One pairwise ROC curves: restrict to samples in {primary_class, comparison_class}
    # and score using primary_class predicted probability with fixed direction = "<".
    for (idx1 in seq_len(length(target_classes) - 1L)) {
        for (idx2 in seq(idx1 + 1L, length(target_classes))) {
            primary_class <- target_classes[idx1]
            comparison_class <- target_classes[idx2]
            if (!is.null(filter_subset) && !any(c(primary_class, comparison_class) %in% filter_subset)) {
                next
            }

            if (is.null(pred_df[[primary_class]])) {
                next
            }
            pair_mask <- observed %in% c(primary_class, comparison_class)
            probs_pair <- suppressWarnings(as.numeric(pred_df[[primary_class]][pair_mask]))
            obs_pair <- observed[pair_mask]
            valid_mask <- is.finite(probs_pair)
            binary_observed <- ifelse(obs_pair[valid_mask] == primary_class, 1L, 0L)

            if (length(unique(binary_observed)) < 2) {
                next
            }

            roc_obj <- tryCatch(
                pROC::roc(response = binary_observed, predictor = probs_pair[valid_mask], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                error = function(e) NULL
            )
            if (is.null(roc_obj)) next

            p_label <- if (!is.na(class_mapping[primary_class])) unname(class_mapping[primary_class]) else primary_class
            c_label <- if (!is.na(class_mapping[comparison_class])) unname(class_mapping[comparison_class]) else comparison_class
            pair_key <- paste(p_label, "vs", c_label)

            tmp_data <- data.frame(
                FPR = 1 - roc_obj$specificities,
                TPR = roc_obj$sensitivities,
                Thresholds = roc_obj$thresholds,
                Class = p_label,
                Comparison = pair_key,
                stringsAsFactors = FALSE
            )
            roc_data <- rbind(roc_data, tmp_data)
            auc_values[[pair_key]] <- as.numeric(pROC::auc(roc_obj))
        }
    }

    if (nrow(roc_data) < 1) {
        return(list(roc_data = NULL))
    }

    auc_labels_vec <- vapply(names(auc_values), function(name) {
        sprintf("%s - (%.2f)", name, auc_values[[name]])
    }, character(1))

    roc_data$Label <- unname(auc_labels_vec[roc_data$Comparison])
    roc_data <- roc_data[order(roc_data$Comparison, roc_data$FPR, roc_data$TPR), , drop = FALSE]

    return(list(roc_data = roc_data))
}
