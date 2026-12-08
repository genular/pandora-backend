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
            }
        }
    }

    if(nrow(roc_data) < 1){
        return(list(roc_data = NULL, auc_labels = NULL))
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

    auc_labels <- sprintf("%s - (%.2f)", as.character(average_auc_per_class$Class), average_auc_per_class$AUC)
    names(auc_labels) <- as.character(average_auc_per_class$Class)

    return(list(roc_data = roc_data, auc_labels = auc_labels))
}


roc_testing_multi <- function(modelData, settings, resampleID, outcome_mappings, selected_classes = NULL){
    # Retrieve class mapping from model data
    class_mapping <- setNames(as.character(modelData$info$outcome_mapping$class_original), as.character(modelData$info$outcome_mapping$class_remapped))

    # Get ROC objects and AUC values
    roc_objs <- modelData$predictions$AUROC$Multiclass$ROC$rocs
    if (is.null(roc_objs) || length(roc_objs) == 0) {
        return(list(roc_data = NULL))
    }
    auc_values <- list()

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
        return(list(roc_data = NULL))
    }

    roc_data_df$Label <- sapply(roc_data_df$Class, update_class_labels_with_auc, mapping = class_mapping, auc_values = auc_values)
    roc_data_df <- roc_data_df[order(roc_data_df$Class, roc_data_df$FPR, roc_data_df$TPR), , drop = FALSE]

    return(list(roc_data = roc_data_df))
}
