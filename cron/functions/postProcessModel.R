#' @title  getPrAUC
#' @description Calculate PRAUC
#' @param predictionProcessed predictionProcessed
#' @param responseData modelData$testing[[dataset$outcome]]
#' @param dataset
#' @param outcome_mapping
#' @return list
getPrAUC <- function(predictionProcessed, responseData, dataset, outcome_mapping, model_details) {
    results <- list(status = FALSE, data = list(), errors = list())

    # Coerce matrix to data.frame or return clean error without throwing unhandled stop()
    if (is.matrix(predictionProcessed)) {
        predictionProcessed <- as.data.frame(predictionProcessed, check.names = FALSE)
    }
    if (!is.data.frame(predictionProcessed)) {
        results$data <- "predictionProcessed should be a dataframe with class probabilities as columns."
        return(results)
    }

    response_chr <- as.character(responseData)
    unique_classes <- unique(response_chr[!is.na(response_chr)])
    timeout_sec <- if (!is.null(model_details$process_timeout)) as.numeric(model_details$process_timeout) else 60

    for (class_name in unique_classes) {
        if (is.null(predictionProcessed[[class_name]])) {
            results$errors[[class_name]] <- paste("No probability column for class", class_name)
            next
        }
        class_probs <- as.numeric(predictionProcessed[[class_name]])
        valid_mask <- !is.na(response_chr) & is.finite(class_probs)
        if (!any(valid_mask)) {
            results$errors[[class_name]] <- paste("No finite predictions for class", class_name)
            next
        }

        binary_response <- ifelse(response_chr[valid_mask] == class_name, 1L, 0L)
        pos_scores <- class_probs[valid_mask][binary_response == 1L]
        neg_scores <- class_probs[valid_mask][binary_response == 0L]

        if (length(pos_scores) == 0 || length(neg_scores) == 0) {
            results$errors[[class_name]] <- paste("Insufficient positive/negative samples for class", class_name)
            next
        }

        # PRROC::pr.curve: scores.class0 = positive class scores, scores.class1 = negative class scores
        input_args <- list(scores.class0 = pos_scores,
                           scores.class1 = neg_scores,
                           curve = TRUE)

        process.execution <- tryCatch({
            pr_curve_data <- R.utils::withTimeout(
                do.call(PRROC::pr.curve, input_args),
                elapsed = timeout_sec,
                cpu = Inf,
                onTimeout = "error"
            )
            list(curve_data = pr_curve_data, class_name = class_name)
        }, error = function(e) {
            return(list(error = conditionMessage(e), class_name = class_name))
        })

        if (!is.null(process.execution$curve_data) && is.null(process.execution$error)) {
            results$status <- TRUE
            results$data[[class_name]] <- process.execution$curve_data
        } else {
            results$errors[[class_name]] <- paste("Error computing PrAUC for class", class_name, ":", process.execution$error)
        }
    }

    return(results)
}

# Helper function to compute ROC data frame for each class
compute_roc_df <- function(class_name, class_probs, true_labels, timeout = 60) {
    result <- list(roc_df = NULL, error = NULL)
    class_name <- as.character(class_name)
    true_chr <- as.character(true_labels)
    probs <- as.numeric(class_probs[[class_name]])
    valid_mask <- !is.na(true_chr) & is.finite(probs)
    binary_labels <- ifelse(true_chr[valid_mask] == class_name, 1L, 0L)

    if (length(unique(binary_labels)) < 2) {
        result$error <- paste("Insufficient positive/negative labels for ROC of class", class_name)
        return(result)
    }

    # Explicit levels = c(0, 1) and direction = "<" prevents pROC from flipping AUC < 0.5 to 1 - AUC
    roc_computation <- tryCatch({
        R.utils::withTimeout({
            roc_obj <- pROC::roc(
                response = binary_labels,
                predictor = probs[valid_mask],
                levels = c(0L, 1L),
                direction = "<",
                quiet = TRUE
            )
            roc_df <- data.frame(spec = (1 - roc_obj$specificities), sens = roc_obj$sensitivities)
            roc_df$class_name <- as.factor(class_name)
            roc_df
        }, timeout = timeout, elapsed = timeout, cpu = Inf, onTimeout = "error")
    }, error = function(e) e)

    if (inherits(roc_computation, "error")) {
        result$error <- paste("Timeout or error in ROC computation for class", class_name, ":", conditionMessage(roc_computation))
    } else {
        result$roc_df <- roc_computation
    }

    return(result)
}

#' @title  getPredictROC
#' @description Build a ROC curve
#' @param responseData modelData$testing[[dataset$outcome]]
#' @param predictionsData predictionObject$predictions[, outcome_mapping[1, ]$class_remapped]
#' @param model_details
#' @return list
getPredictROC <- function(responseData, predictionsData, model_details) {
    results <- list(status = FALSE, data = list())
    responseData <- factor(responseData)
    timeout <- model_details$process_timeout # assuming this field exists and is set in seconds
    
    if(nlevels(responseData) < 3) {
        # Binary classification
        binary_class <- levels(responseData)[1]
        roc_result <- compute_roc_df(binary_class, predictionsData, responseData, timeout)
        if(is.null(roc_result$error)) {
            results$data[[binary_class]] <- roc_result$roc_df
            results$status <- TRUE
        } else {
            results$data[[binary_class]] <- roc_result$error
        }
    } else {
        # Multi-class handling
        for(class_level in levels(responseData)) {
            if(class_level %in% colnames(predictionsData)) {
                roc_result <- compute_roc_df(class_level, predictionsData, responseData, timeout)
                if(is.null(roc_result$error)) {
                    results$data[[class_level]] <- roc_result$roc_df
                    results$status <- TRUE
                } else {
                    results$data[[class_level]] <- roc_result$error
                }
            } else {
                results$data[[class_level]] <- paste("Error: Class probabilities for", class_level, "not found in predictionsData.")
            }
        }
    }
    
    if(!results$status) {
        results$data <- "ROC calculation failed due to an error or timeout."
    }
    
    return(results)
}

compute_auc_for_class <- function(class_name, class_probs, true_labels, timeout_seconds = 30) {
    results <- list(status = FALSE, data = NULL, message = "")
    tryCatch({
        class_name <- as.character(class_name)
        true_chr <- as.character(true_labels)
        probs <- as.numeric(class_probs[[class_name]])
        valid_mask <- !is.na(true_chr) & is.finite(probs)
        response_binary <- ifelse(true_chr[valid_mask] == class_name, 1L, 0L)

        if (length(unique(response_binary)) < 2) {
            stop(paste("Insufficient positive/negative samples to compute AUC for class", class_name))
        }

        # Explicit levels = c(0, 1) and direction = "<" prevents auto-direction from inverting AUC < 0.5
        roc_obj <- R.utils::withTimeout({
            pROC::roc(
                response = response_binary,
                predictor = probs[valid_mask],
                levels = c(0L, 1L),
                direction = "<",
                quiet = TRUE
            )
        }, timeout = timeout_seconds, elapsed = timeout_seconds, cpu = Inf, onTimeout = "error")
        
        auc_value <- as.numeric(pROC::auc(roc_obj))
        roc_details <- data.frame(specificities = roc_obj$specificities, sensitivities = roc_obj$sensitivities)
        
        results$data <- list(
            Class = class_name,
            AUC = auc_value,
            ROC_Details = roc_details,
            ROC = roc_obj
        )
        results$status <- TRUE
    }, error = function(e) {
        results$message <<- conditionMessage(e)
    })
    
    if(!results$status) {
        results$data <- results$message
    }
    
    return(results)
}

compute_multiclass_auc <- function(true_labels, class_probs, timeout_seconds = 30) {
    results <- list(status = FALSE, data = NULL, message = "")
    tryCatch({
        if (is.data.frame(class_probs)) {
            prob_mat <- as.matrix(class_probs)
        } else {
            prob_mat <- class_probs
        }
        storage.mode(prob_mat) <- "numeric"
        true_chr <- as.character(true_labels)

        # Keep rows with observed label and all finite class probabilities
        valid_mask <- !is.na(true_chr) & apply(prob_mat, 1, function(r) all(is.finite(r)))
        true_chr <- true_chr[valid_mask]
        prob_mat <- prob_mat[valid_mask, , drop = FALSE]

        observed_classes <- intersect(colnames(prob_mat), unique(true_chr))
        if (length(observed_classes) < 2) {
            stop("Fewer than 2 observed classes with finite probabilities for multiclass AUC")
        }
        prob_mat <- prob_mat[, observed_classes, drop = FALSE]
        true_factor <- factor(true_chr, levels = observed_classes)

        multiclass_roc_obj <- R.utils::withTimeout({
            # Hand & Till (2001) pairwise multi-class ROC AUC
            pROC::multiclass.roc(response = true_factor, predictor = prob_mat, quiet = TRUE)
        }, timeout = timeout_seconds, elapsed = timeout_seconds, cpu = Inf, onTimeout = "error")
        
        auc_value <- as.numeric(multiclass_roc_obj$auc)
        
        results$data <- list(
            AUC = auc_value,
            ROC = multiclass_roc_obj
        )
        results$status <- TRUE
    }, error = function(e) {
        results$message <<- conditionMessage(e)
    })
    
    if(!results$status) {
        results$data <- results$message
    }
    
    return(results)
}

#' @title  getPostResample
#' @description postResample function to get an accuracy/Kappa (classification) or RMSE/Rsquared/MAE (regression) score
#' https://github.com/topepo/caret/blob/master/pkg/caret/R/postResample.R#L119
#' https://topepo.github.io/caret/measuring-performance.html
#' @param predictionProcessed predictionProcessed
#' @param referenceData dataTesting[,outcomeColumn]
#' @param model_details
#' @return list
getPostResample <- function(predictionProcessed, referenceData, model_details) {
    results <- list(status = FALSE, data = NULL)
    if (is.numeric(referenceData) && is.numeric(predictionProcessed)) {
        input_args <- list(pred = as.numeric(predictionProcessed), obs = as.numeric(referenceData))
    } else {
        ref_chr <- as.character(referenceData)
        pred_chr <- as.character(predictionProcessed)
        all_levels <- unique(c(ref_chr[!is.na(ref_chr)], pred_chr[!is.na(pred_chr)]))
        referenceData <- factor(ref_chr, levels = all_levels)
        predictionProcessed <- factor(pred_chr, levels = all_levels)
        input_args <- list(pred = predictionProcessed, obs = referenceData)
    }
    
    timeout_sec <- if (!is.null(model_details$process_timeout)) as.numeric(model_details$process_timeout) else 60
    process.execution <- tryCatch({
        results$data <- R.utils::withTimeout(
            do.call(caret::postResample, input_args),
            elapsed = timeout_sec,
            cpu = Inf,
            onTimeout = "error"
        )
        results$status <- TRUE
    }, error = function(e) {
        results$data <<- conditionMessage(e)
        results$status <<- FALSE
    })
    
    return(results)
}


#' @title  getConfusionMatrix
#' @description Calculation of confusionMatrix
#' @param predictionProcessed predictionProcessed
#' @param referenceData Outcome column 
#' @param model_details Model details list
#' @param mode caret::confusionMatrix mode
#' @return list
getConfusionMatrix <- function(predictionProcessed, referenceData, model_details, mode = "everything") {
    results <- list(status = FALSE, data = NULL)

    input_args <- c(list(data = predictionProcessed, reference = referenceData, mode = mode))

    process.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$data <- R.utils::withTimeout(do.call(caret::confusionMatrix, input_args), elapsed = model_details$process_timeout, cpu = Inf, onTimeout = "error")
        ),
        error = function(e) { return(e) }
    )

    if(!inherits(process.execution, "error") && !inherits(results$data, 'try-error') && !is.null(results$data)){
        results$status <- TRUE
    }else{
        if(inherits(results$data, 'try-error')){
            message <- base::geterrmessage()
            process.execution$message <- message
        }
        results$data <- process.execution$message
    }

    return(results)
}

#' @title  getVariableImportance
#' @description Calculation of variable importance for regression and classification models
#' @param model Model Fit from caret::train function
#' @param scale 
#' @return data frame
getRegressionCorrelations <- function(pred, obs) {
    p <- suppressWarnings(as.numeric(pred))
    o <- suppressWarnings(as.numeric(obs))
    ok <- is.finite(p) & is.finite(o)
    if (sum(ok) < 3L || stats::sd(p[ok]) <= 0 || stats::sd(o[ok]) <= 0) {
        return(c(PearsonR = NA_real_, SpearmanRho = NA_real_))
    }
    c(
        PearsonR = suppressWarnings(as.numeric(stats::cor(o[ok], p[ok], method = "pearson"))),
        SpearmanRho = suppressWarnings(as.numeric(stats::cor(o[ok], p[ok], method = "spearman")))
    )
}

getVariableImportance <- function(model, scale = TRUE) {
    model_for_vi <- model
    fold_pp <- if (!is.null(model$finalModel)) attr(model$finalModel, "pandora_fold_pp") else NULL
    has_proj <- !is.null(fold_pp) && !is.null(fold_pp$pp4)
    if (is.list(model_for_vi) &&
        (is.null(model_for_vi$modelInfo) || is.null(model_for_vi$modelInfo$varImp)) &&
        !is.null(model_for_vi$pandora_assay_fit) &&
        !is.null(model_for_vi$trainingData) &&
        !has_proj &&
        exists("pandoraAssayTransformApply", mode = "function")) {
        model_for_vi$trainingData <- tryCatch(
            pandoraAssayTransformApply(model_for_vi$trainingData, model_for_vi$pandora_assay_fit),
            error = function(e) model_for_vi$trainingData
        )
    }

    out <- tryCatch(
        withCallingHandlers(
            caret::varImp(model_for_vi, scale = scale),
            warning = function(w) {
                cat(paste0("===> WARNING: getVariableImportance (scale=", scale, "): ", conditionMessage(w), "\n"))
                invokeRestart("muffleWarning")
            }
        ),
        error = function(e) {
            cat(paste0("===> ERROR: getVariableImportance (scale=", scale, "): ", conditionMessage(e), "\n"))
            return(NULL)
        }
    )
    return(out)
}

#' @title  prepareVariableImportance
#' @description 
#' @param model Model Fit from caret::train function
#' @param outcome_mapping
#' @return data frame
prepareVariableImportance <- function(model, outcome_mapping) {
    importance <- NULL

    if (is.null(outcome_mapping) || !is.data.frame(outcome_mapping) || nrow(outcome_mapping) == 0L) {
        outcome_mapping <- data.frame(id = integer(0), class_remapped = character(0), stringsAsFactors = FALSE)
    }

    # Get variable importance
    imp_perc <- getVariableImportance(model, TRUE)  # Scaled importance
    imp_no <- getVariableImportance(model, FALSE)   # Raw importance

    if (!is.null(imp_perc) && !is.null(imp_no)) {
        importance <- tryCatch({
            # Extract importance data
            imp_perc_data <- imp_perc$importance
            imp_no_data <- imp_no$importance
        
            imp_perc_data <- as.data.frame(imp_perc_data)
            imp_no_data <- as.data.frame(imp_no_data)
            
            # Get column names
            perc_cols <- colnames(imp_perc_data)
            no_cols <- colnames(imp_no_data)
            
            # Check for 'Overall' column
            has_overall <- 'Overall' %in% perc_cols
            
            # Get per-class columns (excluding 'Overall')
            class_cols <- setdiff(perc_cols, 'Overall')
            
            # Identify matching class columns
            matching_class_cols <- if (nrow(outcome_mapping) > 0L && "class_remapped" %in% names(outcome_mapping)) {
                intersect(class_cols, as.character(outcome_mapping$class_remapped))
            } else {
                character(0)
            }
            
            # Initialize importance data frames
            importance_perc <- NULL
            importance_no <- NULL
            
            # Process per-class importance if matching classes are present
            if (length(matching_class_cols) > 0) {
                # Use per-class importance for matching classes
                imp_perc_class <- imp_perc_data[, matching_class_cols, drop = FALSE]
                imp_no_class <- imp_no_data[, matching_class_cols, drop = FALSE]

                imp_perc_class <- as.data.frame(imp_perc_class)
                imp_no_class <- as.data.frame(imp_no_class)
            
                # Reshape per-class importance data to long format
                importance_perc_class <- imp_perc_class %>%
                    tibble::rownames_to_column('feature_name') %>%
                    tidyr::pivot_longer(cols = -feature_name, names_to = "outcome_class", values_to = "score_perc")
                
                importance_no_class <- imp_no_class %>%
                    tibble::rownames_to_column('feature_name') %>%
                    tidyr::pivot_longer(cols = -feature_name, names_to = "outcome_class", values_to = "score_no")
                
                # Combine per-class importance data
                importance_perc <- importance_perc_class
                importance_no <- importance_no_class
            }
            
            # Always emit a unified 'Overall' (drm_id = 0) importance row for every model
            if (has_overall) {
                importance_perc_overall <- imp_perc_data %>%
                    tibble::rownames_to_column('feature_name') %>%
                    dplyr::select(feature_name, score_perc = Overall) %>%
                    dplyr::mutate(outcome_class = 'Overall')
                
                importance_no_overall <- imp_no_data %>%
                    tibble::rownames_to_column('feature_name') %>%
                    dplyr::select(feature_name, score_no = Overall) %>%
                    dplyr::mutate(outcome_class = 'Overall')
            } else {
                # Synthesize 'Overall' from mean absolute raw per-class (or available numeric) importances, scaled to [0, 100]
                src_no_cols <- if (length(matching_class_cols) > 0) intersect(matching_class_cols, colnames(imp_no_data)) else colnames(imp_no_data)
                src_perc_cols <- if (length(matching_class_cols) > 0) matching_class_cols else colnames(imp_perc_data)
                raw_mat <- as.matrix(imp_no_data[, src_no_cols, drop = FALSE])
                storage.mode(raw_mat) <- "double"
                overall_no_vec <- base::rowMeans(base::abs(raw_mat), na.rm = TRUE)
                overall_no_vec[!is.finite(overall_no_vec)] <- NA_real_

                finite_vals <- overall_no_vec[is.finite(overall_no_vec)]
                if (length(finite_vals) >= 2L && (max(finite_vals) - min(finite_vals)) > 0) {
                    min_v <- min(finite_vals)
                    max_v <- max(finite_vals)
                    overall_perc_vec <- ((overall_no_vec - min_v) / (max_v - min_v)) * 100
                } else {
                    perc_mat <- as.matrix(imp_perc_data[, src_perc_cols, drop = FALSE])
                    storage.mode(perc_mat) <- "double"
                    overall_perc_vec <- base::rowMeans(perc_mat, na.rm = TRUE)
                    overall_perc_vec[!is.finite(overall_perc_vec)] <- NA_real_
                }

                feat_names <- rownames(imp_perc_data)
                importance_perc_overall <- data.frame(
                    feature_name = feat_names,
                    score_perc = as.numeric(overall_perc_vec),
                    outcome_class = "Overall",
                    stringsAsFactors = FALSE
                )
                importance_no_overall <- data.frame(
                    feature_name = rownames(imp_no_data),
                    score_no = as.numeric(overall_no_vec),
                    outcome_class = "Overall",
                    stringsAsFactors = FALSE
                )
            }

            if (!is.null(importance_perc)) {
                importance_perc <- dplyr::bind_rows(importance_perc, importance_perc_overall)
                importance_no <- dplyr::bind_rows(importance_no, importance_no_overall)
            } else {
                importance_perc <- importance_perc_overall
                importance_no <- importance_no_overall
            }
            
            # Merge the importance data
            importance <- dplyr::full_join(importance_perc, importance_no, by = c("feature_name", "outcome_class"))
            
            # Clean data: Convert to numeric and handle NAs, NaNs, and Inf
            importance <- cleanImportanceData(importance)
            
            # Compute ranks (use score_no fallback if score_perc is all NA)
            importance <- importance %>%
                dplyr::group_by(outcome_class) %>%
                dplyr::mutate(
                    .rank_basis = if (all(is.na(score_perc))) score_no else score_perc,
                    rank = as.integer(rank(-.rank_basis, ties.method = "first", na.last = "keep"))
                ) %>%
                dplyr::select(-.rank_basis) %>%
                dplyr::ungroup()

            # Deduplicate outcome_mapping by class_remapped and align integer types for dplyr::if_else
            if (nrow(outcome_mapping) > 0L) {
                om_dedup <- outcome_mapping %>%
                    dplyr::mutate(
                        id = as.integer(id),
                        class_remapped = as.character(class_remapped)
                    ) %>%
                    dplyr::distinct(class_remapped, .keep_all = TRUE)

                importance <- importance %>%
                    dplyr::left_join(om_dedup, by = c("outcome_class" = "class_remapped")) %>%
                    dplyr::mutate(drm_id = dplyr::if_else(is.na(id), 0L, as.integer(id))) %>%
                    dplyr::select(-outcome_class, -id)
            } else {
                importance <- importance %>%
                    dplyr::mutate(drm_id = 0L) %>%
                    dplyr::select(-outcome_class)
            }
            
            importance <- as.data.frame(importance)

            importance  # Return the computed importance
        }, error = function(e) {
            cat(paste0("===> ERROR in prepareVariableImportance: ", e$message, "\n"))
            NULL  # Return NULL in case of error
        })
    }

    return(importance)
}

processImportanceData <- function(imp_data, value_name) {
    # Convert the 'importance' data to a data frame and explicitly add a 'feature_name' column
    df <- as.data.frame(imp_data$importance, stringsAsFactors = FALSE)
    df$feature_name <- rownames(df)
    
    # Now, melt the data frame, ensuring 'feature_name' is treated as an ID variable
    melted <- reshape2::melt(df, id.vars = "feature_name", variable.name = "outcome_class", value.name = value_name)
    
    return(melted)
}

cleanImportanceData <- function(importance) {
    # Convert score columns to numeric and round
    importance$score_perc <- round(as.numeric(as.character(importance$score_perc)), digits = 10)
    importance$score_no <- round(as.numeric(as.character(importance$score_no)), digits = 10)

    # Replace Inf, -Inf, NaN with NA
    importance$score_perc[is.infinite(importance$score_perc) | is.nan(importance$score_perc)] <- NA
    importance$score_no[is.infinite(importance$score_no) | is.nan(importance$score_no)] <- NA

    # Remove rows where both scores are NA
    importance <- importance[!is.na(importance$score_perc) | !is.na(importance$score_no), ]

    return(importance)
}
