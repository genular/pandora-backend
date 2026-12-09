loadGlobalDataset <- function(remotePathMain, resampleID){

    filepath_extracted <- downloadDataset(remotePathMain)

    ## If data is missing cancel processing! 
    if(isFALSE(filepath_extracted) || is.na(filepath_extracted)){
        success <- FALSE

        message <- paste0("===> ERROR: Cannot download remote dataset data: ",remotePathMain," \r\n")
        cat(message)

        updateDatabaseField("dataset_resamples", "status", 6, "id", resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", resampleID)
        return(success)
    }

    globalDataset <- loadDataFromFileSystem(filepath_extracted, retype = FALSE)

    return(globalDataset)
}

checkSelectedOutcomeColumns <- function(selectedOutcomeColumns, resampleID){
    success <- TRUE

    if(length(selectedOutcomeColumns) != 1){
        success <- FALSE
        message <- paste0("===> ERROR: Invalid number (",length(selectedOutcomeColumns),") of outcome columns detected. Currently only one is supported.")
        cat(message)

        updateDatabaseField("dataset_resamples", "status", 6, "id", resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", resampleID)
    }

    return(success)
}

checkSelectedOutcomeValues <- function(datasetData, selectedOutcomeColumns){
    success <- TRUE

    outcome_unique <- unique(datasetData[[selectedOutcomeColumns]])
    outcome_unique_count <- length(outcome_unique)

    if(outcome_unique_count < 2 || outcome_unique_count > 702){
        success <- FALSE
        cat(paste0("===> ERROR: You have: ", outcome_unique_count, " outcome class. You should have anything between 2-702 including 2 and 702.\r\n"))
        print(outcome_unique)
    }

    na_check <- as.numeric(sum(is.na(datasetData[[selectedOutcomeColumns]])))
    
    if(na_check > 0){
        success <- FALSE
        cat(paste0("===> ERROR: NA Values found in outcome column: ",selectedOutcomeColumns,"\r\n"))
        print(outcome_unique)    
    }
    
    return(success)
}

checkRegressionOutcomeValues <- function(df, outcome_col, min_unique = 5L, min_rows = 5L) {
    if (is.null(df) || !is.data.frame(df) || !(outcome_col %in% names(df)) || nrow(df) < min_rows) {
        return(FALSE)
    }
    y <- suppressWarnings(as.numeric(as.character(df[[outcome_col]])))
    if (any(is.na(y) | !is.finite(y))) {
        cat(paste0("===> ERROR: Regression outcome column contains NA/non-finite values: ", outcome_col, "\r\n"))
        return(FALSE)
    }
    if (length(unique(y)) < min_unique) {
        cat(paste0("===> ERROR: Regression outcome requires >= ", min_unique, " unique finite values (found ", length(unique(y)), ")\r\n"))
        return(FALSE)
    }
    sd_y <- stats::sd(y)
    if (!is.finite(sd_y) || sd_y <= 0) {
        cat("===> ERROR: Regression outcome has zero variance\r\n")
        return(FALSE)
    }
    TRUE
}

checkSurvivalOutcomeAndTime <- function(df, event_col, time_col, min_events = 3L, min_censored = 1L, min_rows = 5L) {
    if (is.null(df) || !is.data.frame(df) || nrow(df) < min_rows) {
        return(FALSE)
    }
    if (is.null(event_col) || is.null(time_col) || !nzchar(event_col) || !nzchar(time_col) || identical(event_col, time_col)) {
        return(FALSE)
    }
    if (!(event_col %in% names(df)) || !(time_col %in% names(df))) {
        return(FALSE)
    }
    ev_raw <- suppressWarnings(as.numeric(as.character(df[[event_col]])))
    if (any(is.na(ev_raw) | !is.finite(ev_raw)) || !all(ev_raw %in% c(0, 1))) {
        cat(paste0("===> ERROR: Survival event column must contain binary 0/1 values only: ", event_col, "\r\n"))
        return(FALSE)
    }
    tm_raw <- suppressWarnings(as.numeric(as.character(df[[time_col]])))
    if (any(is.na(tm_raw) | !is.finite(tm_raw)) || any(tm_raw <= 0)) {
        cat(paste0("===> ERROR: Survival follow-up time column must contain strictly positive finite numeric values (> 0): ", time_col, "\r\n"))
        return(FALSE)
    }
    ev <- as.integer(ev_raw)
    if (sum(ev == 1L) < min_events || sum(ev == 0L) < min_censored) {
        cat(paste0("===> ERROR: Survival outcome requires >= ", min_events, " events and >= ", min_censored, " censored observations\r\n"))
        return(FALSE)
    }
    TRUE
}

generateResampleMappings <- function(datasetData, selectedOutcomeColumns, outcome_and_classes, queueID, resampleID, skipOutcome = FALSE){
    mapping_rows <- list()

    if (!isTRUE(skipOutcome)) {
        outcome_vals <- as.character(datasetData[[selectedOutcomeColumns]])
        outcome_unique <- unique(outcome_vals[!is.na(outcome_vals)])
        if (length(outcome_unique) > 1L) {
            outcome_unique <- stringr::str_sort(outcome_unique, numeric = TRUE)
        }
        outcome_unique_count <- length(outcome_unique)

        ## Generate letters: LIMIT: 702 letters (A..Z, AA..ZZ)
        outcome_remapping <- c(LETTERS, as.vector(sapply(LETTERS, function(x) paste0(x, LETTERS))))

        if (outcome_unique_count > 0) {
            mapping_rows[[1]] <- data.frame(
                class_column = rep(as.character(selectedOutcomeColumns), outcome_unique_count),
                class_type = rep("2", outcome_unique_count),
                class_original = outcome_unique,
                class_remapped = outcome_remapping[seq_len(outcome_unique_count)],
                stringsAsFactors = FALSE
            )
            # Simultaneous remapping via match() avoids sequential collision (e.g. B->A then A->B)
            idx <- match(outcome_vals, outcome_unique)
            matched <- !is.na(idx)
            outcome_vals[matched] <- outcome_remapping[idx[matched]]
            datasetData[[selectedOutcomeColumns]] <- outcome_vals
        }
    }

    ## Extract any remaining non-numeric predictor columns safely (without recycled boolean indexing)
    predictor_cols <- setdiff(names(datasetData), outcome_and_classes)
    non_numeric_column_names <- if (length(predictor_cols) > 0) {
        predictor_cols[!vapply(datasetData[, predictor_cols, drop = FALSE], is.numeric, logical(1))]
    } else {
        character(0)
    }

    if (length(non_numeric_column_names) > 0) {
        for (column_name in non_numeric_column_names) {
            col_vals <- as.character(datasetData[[column_name]])
            column_unique <- unique(col_vals[!is.na(col_vals)])
            if (length(column_unique) == 0) next

            column_remapping <- as.character(seq_len(length(column_unique)))
            mapping_rows[[length(mapping_rows) + 1L]] <- data.frame(
                class_column = rep(as.character(column_name), length(column_unique)),
                class_type = rep("2", length(column_unique)),
                class_original = column_unique,
                class_remapped = column_remapping,
                stringsAsFactors = FALSE
            )
            idx <- match(col_vals, column_unique)
            matched <- !is.na(idx)
            col_vals[matched] <- column_remapping[idx[matched]]
            datasetData[[column_name]] <- col_vals
        }
    }

    mappings <- if (length(mapping_rows) > 0) {
        do.call(base::rbind, mapping_rows)
    } else {
        data.frame(
            class_column = character(0),
            class_type = character(0),
            class_original = character(0),
            class_remapped = character(0),
            stringsAsFactors = FALSE
        )
    }
    rownames(mappings) <- NULL

    if (nrow(mappings) > 0) {
        q_col <- vapply(mappings$class_column, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
        q_orig <- vapply(mappings$class_original, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
        q_remap <- vapply(mappings$class_remapped, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
        q_type <- suppressWarnings(as.integer(mappings$class_type))

        values_sql <- paste(
            sprintf("(NULL, %d, %d, %s, %d, %s, %s, NOW())",
                    as.integer(queueID), as.integer(resampleID),
                    q_col, q_type, q_orig, q_remap),
            collapse = ","
        )
        query <- paste0(
            "INSERT IGNORE INTO `dataset_resamples_mappings` ",
            "(`id`, `dqid`, `drid`, `class_column`, `class_type`, `class_original`, `class_remapped`, `created`) ",
            "VALUES ", values_sql
        )
        dbExecute(databasePool, query)
    }

    return(list(mappings = mappings, datasetData = datasetData))
}

ramapColumnValuesByMappings <- function(datasetData, resampleMappings, mapFrom = "class_original", mapTo = "class_remapped"){
    if (is.null(resampleMappings) || nrow(resampleMappings) == 0) {
        return(datasetData)
    }
    for (col in unique(as.character(resampleMappings$class_column))) {
        if (!col %in% names(datasetData)) next
        sub_map <- resampleMappings[as.character(resampleMappings$class_column) == col, , drop = FALSE]
        vals <- as.character(datasetData[[col]])
        idx <- match(vals, as.character(sub_map[[mapFrom]]))
        matched <- !is.na(idx)
        vals[matched] <- as.character(sub_map[[mapTo]][idx[matched]])
        datasetData[[col]] <- vals
    }
    return(datasetData)
}


preProcessResample <- function(datasetData, preProcess, selectedOutcomeColumns, outcome_and_classes, corr_cutoff = 0.9){
    # ==> 2 PREPROCESSING: Assay Stage 1 -> Imputation -> Caret Stage 2 -> Assay Stage 3 (pareto) -> Caret Stage 4 (PCA/ICA/corr)
    preProcessMapping <- NULL
    imputeParams <- NULL
    transformParams <- NULL
    projParams <- NULL
    assayStage1Fit <- NULL
    assayStage3Fit <- NULL

    pp_split <- if (exists("splitPreProcessMethods", mode = "function")) {
        splitPreProcessMethods(preProcess)
    } else {
        m <- normalizePreProcessMethods(preProcess)
        list(all = m, assay_stage1 = character(0), caret_stage2 = m, assay_stage3 = character(0), caret_stage4 = character(0))
    }

    methods_clean <- pp_split$all
    if (length(methods_clean) > 0) {
        transformations <- paste(methods_clean, collapse = ",")
        cat(paste0("===> INFO: Pre-processing transformation(s) (", transformations, ") \r\n"))

        present_exclude <- if (!is.null(outcome_and_classes)) intersect(as.character(outcome_and_classes), names(datasetData)) else character(0)
        cand_cols <- setdiff(names(datasetData), present_exclude)
        pred_cols <- if (length(cand_cols) > 0L) {
            cand_cols[vapply(datasetData[, cand_cols, drop = FALSE], is.numeric, logical(1))]
        } else {
            character(0)
        }

        if (length(pp_split$assay_stage1) > 0L && length(pred_cols) > 0L) {
            assayStage1Fit <- pandoraAssayTransformFit(datasetData, pp_split$assay_stage1, pred_cols)
            datasetData <- pandoraAssayTransformApply(datasetData, assayStage1Fit)
        }

        caret_s2 <- pp_split$caret_stage2
        impute_idx <- grepl("impute", tolower(caret_s2), fixed = FALSE)
        methods_impute <- caret_s2[impute_idx]
        methods_no_impute <- caret_s2[!impute_idx]

        if (length(methods_impute) > 0) {
            imputedRes <- preProcessData(datasetData, selectedOutcomeColumns, outcome_and_classes, methods_impute, corr_cutoff = corr_cutoff)
            if (!is.null(imputedRes) && !is.null(imputedRes$processedMat)) {
                datasetData <- imputedRes$processedMat
                imputeParams <- imputedRes$preprocessParams
            } else {
                cat("===> WARNING: Could not apply imputation preprocessing transformations, continuing with un-imputed data..\r\n")
            }
        }

        if (length(methods_no_impute) > 0) {
            transformRes <- preProcessData(datasetData, selectedOutcomeColumns, outcome_and_classes, methods_no_impute, corr_cutoff = corr_cutoff)
            if (!is.null(transformRes) && !is.null(transformRes$processedMat)) {
                datasetData <- transformRes$processedMat
                transformParams <- transformRes$preprocessParams
            } else {
                cat("===> WARNING: Could not apply non-impute preprocessing transformations, continuing without them..\r\n")
            }
        }

        cand_cols3 <- setdiff(names(datasetData), present_exclude)
        pred_cols3 <- if (length(cand_cols3) > 0L) {
            cand_cols3[vapply(datasetData[, cand_cols3, drop = FALSE], is.numeric, logical(1))]
        } else {
            character(0)
        }
        if (length(pp_split$assay_stage3) > 0L && length(pred_cols3) > 0L) {
            assayStage3Fit <- pandoraAssayTransformFit(datasetData, pp_split$assay_stage3, pred_cols3)
            datasetData <- pandoraAssayTransformApply(datasetData, assayStage3Fit)
        }

        if (length(pp_split$caret_stage4) > 0L) {
            projRes <- preProcessData(datasetData, selectedOutcomeColumns, outcome_and_classes, pp_split$caret_stage4, corr_cutoff = corr_cutoff)
            if (!is.null(projRes) && !is.null(projRes$processedMat)) {
                datasetData <- projRes$processedMat
                projParams <- projRes$preprocessParams
                if ("pca" %in% pp_split$caret_stage4 && !is.null(projParams$rotation)) {
                    preProcessMapping <- projParams$rotation
                }
            }
        }
    }

    return(list(
        preProcessMapping = preProcessMapping,
        imputeParams = imputeParams,
        transformParams = transformParams,
        projParams = projParams,
        assayStage1Fit = assayStage1Fit,
        assayStage3Fit = assayStage3Fit,
        excludeClasses = outcome_and_classes,
        datasetData = datasetData
    ))
}

#' @title Apply a previously fitted preProcessResample object to new/test data (zero leakage)
#' @param newdata data.frame to transform using parameters fitted strictly on training data
#' @param fit result object returned by preProcessResample()
#' @param excludeClasses optional character vector of columns to leave untouched
#' @return transformed data.frame
applyPreProcessResample <- function(newdata, fit, excludeClasses = NULL) {
    if (is.null(fit) || is.null(newdata) || !is.data.frame(newdata)) {
        return(newdata)
    }
    ex_cols <- if (!is.null(excludeClasses)) excludeClasses else fit$excludeClasses
    present_exclude <- if (!is.null(ex_cols)) intersect(as.character(ex_cols), names(newdata)) else character(0)
    saved_exclude <- if (length(present_exclude) > 0) newdata[, present_exclude, drop = FALSE] else NULL

    cur <- if (length(present_exclude) > 0) {
        newdata[, !(names(newdata) %in% present_exclude), drop = FALSE]
    } else {
        newdata
    }

    if (!is.null(fit$assayStage1Fit)) {
        cur <- pandoraAssayTransformApply(cur, fit$assayStage1Fit)
    }
    if (!is.null(fit$imputeParams)) {
        cur <- stats::predict(fit$imputeParams, newdata = cur)
    }
    if (!is.null(fit$transformParams)) {
        cur <- stats::predict(fit$transformParams, newdata = cur)
    }
    if (!is.null(fit$assayStage3Fit)) {
        cur <- pandoraAssayTransformApply(cur, fit$assayStage3Fit)
    }
    if (!is.null(fit$projParams)) {
        cur <- stats::predict(fit$projParams, newdata = cur)
    }
    if (!is.null(saved_exclude)) {
        for (col in names(saved_exclude)) {
            cur[[col]] <- saved_exclude[[col]]
        }
    }
    cur
}
