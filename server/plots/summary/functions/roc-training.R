## TRAINING ROC (PLOT 1):
## One-vs-All Strategy | SINGLE
roc_training_single <- function(modelData, settings, resampleID, outcome_mappings){

    # Map internal class names to external class names
    class_mapping <- setNames(modelData$info$outcome_mapping$class_original, modelData$info$outcome_mapping$class_remapped)

    # Extract observed class labels from the model data
    pred_df <- modelData$training$raw$data$pred
    if (is.null(pred_df) || nrow(pred_df) == 0 || is.null(pred_df$obs)) {
        return(list(roc_data = NULL, auc_labels = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }
    observed <- as.character(pred_df$obs)

    # Use character vector so class_mapping[classes] indexes by NAME (never factor integer codes!)
    classes <- sort(unique(observed[!is.na(observed)]), decreasing = TRUE)

    # Classes defined in outcome_mappings
    defined_classes <- unique(as.character(outcome_mappings$class_remapped))

    roc_list <- list()
    delong_raw <- list()
    ribbon_raw <- list()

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
                delong_raw[[class]] <- compute_roc_delong_ci(roc_obj)
                rib_df <- compute_roc_ci_ribbon(roc_obj, settings)
                if (!is.null(rib_df) && nrow(rib_df) > 0L) {
                    rib_df$Class <- class
                    ribbon_raw[[class]] <- rib_df
                }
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
        return(list(roc_data = NULL, auc_labels = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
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

    # Calculate AUC values + DeLong 95% CI and map names to external class names
    auc_values <- vapply(present_classes, function(cl) as.numeric(pROC::auc(roc_list[[cl]])), numeric(1))
    delong_ci_map <- setNames(delong_raw[present_classes], class_levels)
    auc_labels <- vapply(seq_along(present_classes), function(idx) {
        cl <- present_classes[idx]
        lbl <- class_levels[idx]
        format_auc_ci_label(lbl, auc_values[idx], delong_raw[[cl]])
    }, character(1))
    names(auc_labels) <- class_levels

    ci_ribbon_df <- NULL
    if (length(ribbon_raw) > 0L) {
        rib_list <- ribbon_raw[intersect(present_classes, names(ribbon_raw))]
        if (length(rib_list) > 0L) {
            ci_ribbon_df <- do.call(rbind, rib_list)
            ci_ribbon_df$Class <- factor(as.character(ci_ribbon_df$Class), levels = present_classes, labels = class_levels)
            ci_ribbon_df <- ci_ribbon_df[order(ci_ribbon_df$Class, ci_ribbon_df$FPR), , drop = FALSE]
        }
    }

    return(list(
        roc_data = roc_data,
        auc_labels = auc_labels,
        roc_objs = setNames(roc_list[present_classes], class_levels),
        delong_ci = delong_ci_map,
        ci_ribbon_df = ci_ribbon_df
    ))
}

roc_training_multi <- function(modelData, settings, resampleID, outcome_mappings, selected_classes = NULL){

    class_mapping <- setNames(as.character(modelData$info$outcome_mapping$class_original), as.character(modelData$info$outcome_mapping$class_remapped))
    pred_df <- modelData$training$raw$data$pred
    if (is.null(pred_df) || nrow(pred_df) == 0 || is.null(pred_df$obs)) {
        return(list(roc_data = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }
    observed <- as.character(pred_df$obs)
    classes <- sort(unique(observed[!is.na(observed)]), decreasing = TRUE)

    defined_classes <- unique(as.character(outcome_mappings$class_remapped))
    target_classes <- classes[classes %in% defined_classes]
    if (length(target_classes) < 2) {
        return(list(roc_data = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }
    filter_subset <- if (!is.null(selected_classes) && length(selected_classes) > 0L && length(selected_classes) < length(defined_classes)) {
        as.character(selected_classes)
    } else {
        NULL
    }

    roc_data <- data.frame(FPR = numeric(), TPR = numeric(), Class = character(), Comparison = character(), Thresholds = numeric(), stringsAsFactors = FALSE)
    auc_values <- list()
    delong_ci_map <- list()
    ribbon_raw <- list()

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
            delong_ci_map[[pair_key]] <- compute_roc_delong_ci(roc_obj)
            rib_df <- compute_roc_ci_ribbon(roc_obj, settings)
            if (!is.null(rib_df) && nrow(rib_df) > 0L) {
                rib_df$Comparison <- pair_key
                ribbon_raw[[pair_key]] <- rib_df
            }
        }
    }

    if (nrow(roc_data) < 1) {
        return(list(roc_data = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }

    auc_labels_vec <- vapply(names(auc_values), function(name) {
        format_auc_ci_label(name, auc_values[[name]], delong_ci_map[[name]])
    }, character(1))
    names(auc_labels_vec) <- names(auc_values)

    roc_data$Label <- unname(auc_labels_vec[roc_data$Comparison])
    roc_data <- roc_data[order(roc_data$Comparison, roc_data$FPR, roc_data$TPR), , drop = FALSE]

    ci_ribbon_df <- NULL
    if (length(ribbon_raw) > 0L) {
        ci_ribbon_df <- do.call(rbind, ribbon_raw)
        ci_ribbon_df$Label <- unname(auc_labels_vec[ci_ribbon_df$Comparison])
        ci_ribbon_df <- ci_ribbon_df[order(ci_ribbon_df$Label, ci_ribbon_df$FPR), , drop = FALSE]
    }

    return(list(roc_data = roc_data, delong_ci = delong_ci_map, ci_ribbon_df = ci_ribbon_df))
}
