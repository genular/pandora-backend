roc_testing_single <- function(modelData, settings, resampleID, outcome_mappings){

    # Create a mapping from internal class names to original class names
    class_mapping <- setNames(as.character(modelData$info$outcome_mapping$class_original), as.character(modelData$info$outcome_mapping$class_remapped))

    # Prefer testing observed labels, falling back to training pred$obs if unavailable
    observed_raw <- if (!is.null(modelData$info$data$testing) && !is.null(modelData$info$outcome) &&
                        modelData$info$outcome %in% names(modelData$info$data$testing)) {
        modelData$info$data$testing[[modelData$info$outcome]]
    } else {
        modelData$training$raw$data$pred$obs
    }
    observed <- as.character(observed_raw)

    # Use character vector so class_mapping[classes] indexes by NAME (never factor integer codes!)
    classes <- sort(unique(observed[!is.na(observed)]), decreasing = TRUE)

    # Classes defined in outcome_mappings
    defined_classes <- unique(as.character(outcome_mappings$class_remapped))

    # Initialize an empty dataframe to store ROC data
    roc_data <- data.frame(FPR = numeric(), TPR = numeric(), Thresholds = numeric(), Class = character(), AUC = numeric(), stringsAsFactors = FALSE)
    delong_raw <- list()
    ribbon_raw <- list()
    roc_objs_raw <- list()

    # Loop over each class in the AUROC list
    for(class_name in names(modelData$predictions$AUROC)) {
        if(class_name == "Multiclass") {
            next
        }

        if (class_name %in% defined_classes) {
            entry <- modelData$predictions$AUROC[[class_name]]
            if (!is.list(entry)) next
            roc_obj <- entry$ROC
            auc_value <- suppressWarnings(as.numeric(entry$AUC))

            if(is.list(roc_obj) && "specificities" %in% names(roc_obj) && "sensitivities" %in% names(roc_obj)) {
                tmp_data <- data.frame(
                    FPR = 1 - roc_obj$specificities,
                    TPR = roc_obj$sensitivities,
                    Thresholds = roc_obj$thresholds,
                    Class = as.character(class_name),
                    AUC = rep(auc_value, length(roc_obj$specificities)),
                    stringsAsFactors = FALSE
                )
                roc_data <- rbind(roc_data, tmp_data)
                if (inherits(roc_obj, "roc")) {
                    roc_objs_raw[[class_name]] <- roc_obj
                    delong_raw[[class_name]] <- compute_roc_delong_ci(roc_obj)
                    rib_df <- compute_roc_ci_ribbon(roc_obj, settings)
                    if (!is.null(rib_df) && nrow(rib_df) > 0L) {
                        rib_df$Class <- as.character(class_name)
                        ribbon_raw[[class_name]] <- rib_df
                    }
                } else {
                    delong_raw[[class_name]] <- list(auc = auc_value, lower95 = NA_real_, upper95 = NA_real_, nPos = NA_integer_, nNeg = NA_integer_)
                }
            }
        }
    }

    if(nrow(roc_data) < 1){
        return(list(roc_data = NULL, auc_labels = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }

    present_classes <- classes[classes %in% unique(roc_data$Class)]
    if (length(present_classes) == 0) {
        present_classes <- sort(unique(roc_data$Class), decreasing = TRUE)
    }
    class_labels <- unname(class_mapping[present_classes])
    missing_lbl <- is.na(class_labels)
    class_labels[missing_lbl] <- present_classes[missing_lbl]

    # Map internal class names to external readable names and set factor levels
    roc_data$Class <- factor(as.character(roc_data$Class), levels = present_classes, labels = class_labels)
    roc_data <- roc_data[order(roc_data$Class, roc_data$FPR, roc_data$TPR), , drop = FALSE]

    # Calculate the average AUC for each class
    average_auc_per_class <- aggregate(AUC ~ Class, data = roc_data, FUN = function(x) mean(x, na.rm = TRUE))
    average_auc_per_class$Class <- factor(as.character(average_auc_per_class$Class), levels = class_labels)
    average_auc_per_class <- average_auc_per_class[order(average_auc_per_class$Class), , drop = FALSE]

    delong_ci_map <- setNames(delong_raw[present_classes], class_labels)
    auc_labels <- vapply(seq_len(nrow(average_auc_per_class)), function(idx) {
        lbl <- as.character(average_auc_per_class$Class[idx])
        auc_v <- average_auc_per_class$AUC[idx]
        format_auc_ci_label(lbl, auc_v, delong_ci_map[[lbl]])
    }, character(1))
    names(auc_labels) <- as.character(average_auc_per_class$Class)

    ci_ribbon_df <- NULL
    if (length(ribbon_raw) > 0L) {
        rib_list <- ribbon_raw[intersect(present_classes, names(ribbon_raw))]
        if (length(rib_list) > 0L) {
            ci_ribbon_df <- do.call(rbind, rib_list)
            ci_ribbon_df$Class <- factor(as.character(ci_ribbon_df$Class), levels = present_classes, labels = class_labels)
            ci_ribbon_df <- ci_ribbon_df[order(ci_ribbon_df$Class, ci_ribbon_df$FPR), , drop = FALSE]
        }
    }

    return(list(
        roc_data = roc_data,
        auc_labels = auc_labels,
        roc_objs = if (length(roc_objs_raw) > 0L) setNames(roc_objs_raw[intersect(present_classes, names(roc_objs_raw))], class_labels[present_classes %in% names(roc_objs_raw)]) else NULL,
        delong_ci = delong_ci_map,
        ci_ribbon_df = ci_ribbon_df
    ))
}


roc_testing_multi <- function(modelData, settings, resampleID, outcome_mappings, selected_classes = NULL){
    # Retrieve class mapping from model data
    class_mapping <- setNames(as.character(modelData$info$outcome_mapping$class_original), as.character(modelData$info$outcome_mapping$class_remapped))

    # Get ROC objects and AUC values
    roc_objs <- modelData$predictions$AUROC$Multiclass$ROC$rocs
    if (is.null(roc_objs) || length(roc_objs) == 0) {
        return(list(roc_data = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }
    auc_values <- list()
    ci_by_comp <- list()
    delong_ci_map <- list()
    ribbon_raw <- list()

    # Classes defined in outcome_mappings
    defined_classes <- unique(as.character(outcome_mappings$class_remapped))
    filter_subset <- if (!is.null(selected_classes) && length(selected_classes) > 0L && length(selected_classes) < length(defined_classes)) {
        as.character(selected_classes)
    } else {
        NULL
    }

    roc_data_df <- data.frame(FPR = numeric(), TPR = numeric(), Thresholds = numeric(), Class = character(), stringsAsFactors = FALSE)

    for (class_comp in names(roc_objs)) {
        classes <- strsplit(class_comp, "/")[[1]]
        if (!all(classes %in% defined_classes)) next
        if (!is.null(filter_subset) && !any(classes %in% filter_subset)) next

        comp_entry <- roc_objs[[class_comp]]
        # pROC::multiclass.roc with matrix predictor stores a 2-element list of `roc` objects per pair (A->B and B->A)
        roc_item <- if (inherits(comp_entry, "roc")) comp_entry else comp_entry[[1]]

        if (is.list(roc_item) && "specificities" %in% names(roc_item) && "sensitivities" %in% names(roc_item)) {
            # Pass the `roc` object directly to pROC::auc() (never raw sensitivity/specificity vectors!)
            if (!inherits(comp_entry, "roc") && length(comp_entry) >= 2 && inherits(comp_entry[[2]], "roc")) {
                auc_values[[class_comp]] <- mean(c(as.numeric(pROC::auc(comp_entry[[1]])), as.numeric(pROC::auc(comp_entry[[2]]))), na.rm = TRUE)
            } else {
                auc_values[[class_comp]] <- as.numeric(pROC::auc(roc_item))
            }

            ci_entry <- compute_roc_delong_ci(roc_item)
            if (is.list(ci_entry)) {
                ci_by_comp[[class_comp]] <- ci_entry
                p_lbl <- if (classes[1L] %in% names(class_mapping)) unname(class_mapping[classes[1L]]) else classes[1L]
                c_lbl <- if (length(classes) >= 2L && classes[2L] %in% names(class_mapping)) unname(class_mapping[classes[2L]]) else if (length(classes) >= 2L) classes[2L] else ""
                pair_lbl <- if (nzchar(c_lbl)) paste(p_lbl, "vs", c_lbl) else p_lbl
                delong_ci_map[[pair_lbl]] <- ci_entry
            }

            rib_df <- compute_roc_ci_ribbon(roc_item, settings)
            if (!is.null(rib_df) && nrow(rib_df) > 0L) {
                rib_df$Class <- class_comp
                ribbon_raw[[class_comp]] <- rib_df
            }

            tmp_data <- data.frame(
                FPR = 1 - roc_item$specificities,
                TPR = roc_item$sensitivities,
                Thresholds = roc_item$thresholds,
                Class = class_comp,
                stringsAsFactors = FALSE
            )
            roc_data_df <- rbind(roc_data_df, tmp_data)
        }
    }
    if(nrow(roc_data_df) < 1){
        return(list(roc_data = NULL, delong_ci = NULL, ci_ribbon_df = NULL))
    }

    comp_labels <- vapply(unique(roc_data_df$Class), function(cc) {
        update_class_labels_with_auc(cc, mapping = class_mapping, auc_values = auc_values, ci_values = ci_by_comp)
    }, character(1))
    names(comp_labels) <- unique(roc_data_df$Class)

    roc_data_df$Label <- unname(comp_labels[roc_data_df$Class])
    roc_data_df <- roc_data_df[order(roc_data_df$Class, roc_data_df$FPR, roc_data_df$TPR), , drop = FALSE]

    ci_ribbon_df <- NULL
    if (length(ribbon_raw) > 0L) {
        ci_ribbon_df <- do.call(rbind, ribbon_raw)
        ci_ribbon_df$Label <- unname(comp_labels[ci_ribbon_df$Class])
        ci_ribbon_df <- ci_ribbon_df[order(ci_ribbon_df$Label, ci_ribbon_df$FPR), , drop = FALSE]
    }

    return(list(roc_data = roc_data_df, delong_ci = delong_ci_map, ci_ribbon_df = ci_ribbon_df))
}
