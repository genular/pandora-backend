#' @title Expand resample subject tokens (integer vector or "1-10" range strings) to 1-based original row indices
#' @keywords internal
.expandSubjectIndices <- function(subjects_raw, n_rows) {
    n_rows <- suppressWarnings(as.integer(n_rows)[1L])
    if (is.na(n_rows) || n_rows <= 0L) return(integer(0))
    fallback <- seq_len(n_rows)
    if (is.null(subjects_raw) || length(subjects_raw) == 0L) return(fallback)
    tokens <- unlist(subjects_raw, use.names = FALSE)
    if (is.numeric(tokens)) {
        idx <- suppressWarnings(as.integer(tokens))
        if (length(idx) == n_rows && all(is.finite(idx) & idx >= 1L)) return(idx)
        return(fallback)
    }
    out <- integer(0)
    for (tok in as.character(tokens)) {
        if (is.na(tok)) next
        parts <- strsplit(trimws(tok), ",", fixed = TRUE)[[1L]]
        for (p in parts) {
            p <- trimws(p)
            if (!nzchar(p)) next
            if (grepl("^[0-9]+\\s*-\\s*[0-9]+$", p)) {
                bounds <- suppressWarnings(as.integer(strsplit(p, "-", fixed = TRUE)[[1L]]))
                if (length(bounds) == 2L && all(is.finite(bounds)) && bounds[1L] >= 1L && bounds[2L] >= bounds[1L]) {
                    out <- c(out, seq.int(bounds[1L], bounds[2L]))
                } else {
                    return(fallback)
                }
            } else if (grepl("^[0-9]+$", p)) {
                val <- suppressWarnings(as.integer(p))
                if (is.finite(val) && val >= 1L) out <- c(out, val) else return(fallback)
            } else {
                return(fallback)
            }
        }
    }
    if (length(out) == n_rows) out else fallback
}

#' @title preProcessDataset
#' @description Makes Train and Testing sets for the given dataset.
#' @param dataset
#' dataset$remotePathMain
#' dataset$outcome
#' dataset$features
#' dataset$preProcess
#' dataset$userID
#' dataset$queueID
#' dataset$resampleID
#' dataset$resampleDataSource
#' @return boolean
permuteOutcomeLabels <- function(df, outcome_col, group_col = NULL, seed = 1337L) {
    if (is.null(df) || !is.data.frame(df) || !(outcome_col %in% names(df)) || nrow(df) < 2L) {
        return(df)
    }
    set.seed(as.integer(seed))
    orig_vals <- df[[outcome_col]]
    was_factor <- is.factor(orig_vals)
    orig_levels <- if (was_factor) levels(orig_vals) else NULL
    vals_chr <- as.character(orig_vals)

    has_grp <- !is.null(group_col) && is.character(group_col) && length(group_col) == 1L &&
        !is.na(group_col) && nzchar(trimws(group_col)) && (group_col %in% names(df)) &&
        !anyNA(df[[group_col]]) && all(nzchar(trimws(as.character(df[[group_col]]))))

    perm_chr <- vals_chr
    if (has_grp) {
        g_chr <- as.character(df[[group_col]])
        per_grp_consistent <- all(tapply(vals_chr, g_chr, function(v) length(unique(v)) == 1L))
        if (isTRUE(per_grp_consistent) && length(unique(g_chr)) >= 2L) {
            u_g <- unique(g_chr)
            g_lbl <- vapply(u_g, function(g) vals_chr[match(g, g_chr)], character(1))
            perm_g_lbl <- sample(g_lbl, size = length(g_lbl), replace = FALSE)
            if (length(unique(g_lbl)) >= 2L && length(g_lbl) >= 4L && identical(perm_g_lbl, g_lbl)) {
                perm_g_lbl <- sample(g_lbl, size = length(g_lbl), replace = FALSE)
            }
            names(perm_g_lbl) <- u_g
            perm_chr <- unname(perm_g_lbl[g_chr])
        } else {
            perm_chr <- sample(vals_chr, size = length(vals_chr), replace = FALSE)
            if (length(unique(vals_chr)) >= 2L && length(vals_chr) >= 4L && identical(perm_chr, vals_chr)) {
                perm_chr <- sample(vals_chr, size = length(vals_chr), replace = FALSE)
            }
        }
    } else {
        perm_chr <- sample(vals_chr, size = length(vals_chr), replace = FALSE)
        if (length(unique(vals_chr)) >= 2L && length(vals_chr) >= 4L && identical(perm_chr, vals_chr)) {
            perm_chr <- sample(vals_chr, size = length(vals_chr), replace = FALSE)
        }
    }

    df[[outcome_col]] <- if (was_factor) factor(perm_chr, levels = orig_levels) else perm_chr
    df
}

preProcessPermutedTwin <- function(dataset) {
    cat(paste0("===> INFO: preProcessPermutedTwin: started for twin resampleID: ", dataset$resampleID, "\r\n"))
    parent_id <- dataset$parentResampleID
    if (is.null(parent_id) || is.na(parent_id) || as.integer(parent_id) <= 0L) {
        fb_q <- sqlInterpolate(
            databasePool,
            "SELECT id FROM dataset_resamples WHERE dqid = ?dqid AND data_source IN (1, 2) ORDER BY data_source ASC, id ASC LIMIT 1;",
            dqid = as.integer(dataset$queueID)
        )
        fb_res <- dbGetQuery(databasePool, fb_q)
        if (nrow(fb_res) > 0L) {
            parent_id <- as.integer(fb_res$id[1])
        }
    }
    if (is.null(parent_id) || is.na(parent_id) || as.integer(parent_id) <= 0L) {
        msg <- "===> ERROR: Permuted twin could not locate parent resample\r\n"
        cat(msg)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
        return(FALSE)
    }

    parent_row <- db.apps.getResamplePartitionInfo(parent_id, dataset$queueID, dataset$userID)
    if (nrow(parent_row) == 0L) {
        msg <- paste0("===> ERROR: Parent resampleID ", parent_id, " not found for twin ", dataset$resampleID, "\r\n")
        cat(msg)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
        return(FALSE)
    }

    if (identical(as.integer(parent_row$data_source[1]), 2L)) {
        child_id <- db.apps.getChildForResample(parent_id)
        if (is.null(child_id) || is.na(child_id)) {
            msg <- paste0("===> ERROR: Parent RFE child resample not found for parent ", parent_id, "\r\n")
            cat(msg)
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
            return(FALSE)
        }
        parent_id <- as.integer(child_id)
        parent_row <- db.apps.getResamplePartitionInfo(parent_id, dataset$queueID, dataset$userID)
        if (nrow(parent_row) == 0L) {
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            return(FALSE)
        }
        p_opts <- tryCatch(jsonlite::fromJSON(as.character(parent_row$selectedOptions[1]), simplifyVector = TRUE), error = function(e) list())
        if (!is.list(p_opts)) p_opts <- list()
        if (!is.null(p_opts$features)) p_opts$features <- I(as.character(p_opts$features))
        if (!is.null(p_opts$subjects)) p_opts$subjects <- I(as.character(p_opts$subjects))
        p_opts$parentResampleID <- as.integer(parent_id)
        p_opts$isPermutedNull <- TRUE
        upd_q <- sqlInterpolate(
            databasePool,
            "UPDATE dataset_resamples SET parent_resample_id = ?pid, features_total = ?ft, datapoints = ?dp, selectedOptions = ?opts WHERE id = ?tid;",
            pid = as.integer(parent_id),
            ft = as.integer(parent_row$features_total[1]),
            dp = as.integer(parent_row$datapoints[1]),
            opts = as.character(jsonlite::toJSON(p_opts, auto_unbox = TRUE)),
            tid = as.integer(dataset$resampleID)
        )
        dbExecute(databasePool, upd_q)
        if (!is.null(p_opts$features)) {
            dataset$features <- as.character(p_opts$features)
        }
    }

    if (identical(as.integer(parent_row$status[1]), 6L) ||
        is.null(parent_row$remotePathTrain[1]) || is.na(parent_row$remotePathTrain[1]) ||
        is.null(parent_row$remotePathTest[1]) || is.na(parent_row$remotePathTest[1])) {
        msg <- paste0("===> ERROR: Parent resample ", parent_id, " has failed or lacks train/test partitions\r\n")
        cat(msg)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
        return(FALSE)
    }

    fp_train <- downloadDataset(parent_row$remotePathTrain[1])
    fp_test <- downloadDataset(parent_row$remotePathTest[1])
    if (isFALSE(fp_train) || is.na(fp_train) || isFALSE(fp_test) || is.na(fp_test)) {
        msg <- "===> ERROR: Cannot download parent train/test files for permuted twin\r\n"
        cat(msg)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
        return(FALSE)
    }

    train_df <- as.data.frame(loadDataFromFileSystem(fp_train, retype = FALSE))
    test_df <- as.data.frame(loadDataFromFileSystem(fp_test, retype = FALSE))

    del_map_q <- sqlInterpolate(databasePool, "DELETE FROM dataset_resamples_mappings WHERE drid = ?tid;", tid = as.integer(dataset$resampleID))
    dbExecute(databasePool, del_map_q)
    copyResampleMappings(dataset$queueID, parent_id, dataset$resampleID)

    train_df <- permuteOutcomeLabels(train_df, dataset$outcome, group_col = dataset$groupColumn, seed = 1337L + as.integer(parent_id))
    test_df <- permuteOutcomeLabels(test_df, dataset$outcome, group_col = dataset$groupColumn, seed = 1337L + as.integer(parent_id) + 100000L)

    train_df <- train_df[order(as.character(train_df[[dataset$outcome]])), , drop = FALSE]
    test_df <- test_df[order(as.character(test_df[[dataset$outcome]])), , drop = FALSE]

    JOB_DIR <- initilizeDatasetDirectory(dataset)
    updateDatabaseField("dataset_resamples", "samples_training", nrow(train_df), "id", dataset$resampleID)
    updateDatabaseField("dataset_resamples", "samples_testing", nrow(test_df), "id", dataset$resampleID)

    datasetProportions(dataset$resampleID, dataset$outcome, dataset$classes, list(training = train_df, testing = test_df))

    saveDataPaths <- saveAndUploadObject(
        train_df, dataset$userID,
        paste0(JOB_DIR, "/data/", dataset$queueID, "_", dataset$resampleID, "_training_partition.csv"),
        paste0("analysis/", dataset$queueID, "/", dataset$resampleID, "/partitions"),
        "csv", FALSE
    )
    savedFileIDTrain <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
    updateDatabaseField("dataset_resamples", "ufid_train", savedFileIDTrain, "id", dataset$resampleID)

    saveDataPaths <- saveAndUploadObject(
        test_df, dataset$userID,
        paste0(JOB_DIR, "/data/", dataset$queueID, "_", dataset$resampleID, "_testing_partition.csv"),
        paste0("analysis/", dataset$queueID, "/", dataset$resampleID, "/partitions"),
        "csv", FALSE
    )
    savedFileIDTest <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
    updateDatabaseField("dataset_resamples", "ufid_test", savedFileIDTest, "id", dataset$resampleID)

    if (is.null(savedFileIDTrain) || is.null(savedFileIDTest)) {
        msg <- "===> ERROR: Failed saving permuted twin train/test partitions\r\n"
        cat(msg)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", msg, "id", dataset$resampleID)
        return(FALSE)
    }

    updateDatabaseField("dataset_resamples", "status", 3, "id", dataset$resampleID)
    TRUE
}

#' @title preProcessDataset
#' @description Makes Train and Testing sets for the given dataset.
#' @param dataset
#' dataset$remotePathMain
#' dataset$outcome
#' dataset$features
#' dataset$preProcess
#' dataset$userID
#' dataset$queueID
#' dataset$resampleID
#' dataset$resampleDataSource
#' @return boolean
preProcessDataset <- function(dataset) {
    success <- TRUE

    if (identical(as.integer(dataset$resampleDataSource), 3L)) {
        return(preProcessPermutedTwin(dataset))
    }

    cat(paste0("===> INFO: preProcessDataset: started: ", dataset$remotePathMain,"\r\n"))

    globalDataset <- loadGlobalDataset(dataset$remotePathMain, dataset$resampleID)
    if (isFALSE(globalDataset) || !is.data.frame(globalDataset) || nrow(globalDataset) == 0) {
        return(FALSE)
    }
    globalDataset[[".pandora_orig_row"]] <- .expandSubjectIndices(dataset$subjects, nrow(globalDataset))

    status <- checkSelectedOutcomeColumns(dataset$outcome, dataset$resampleID)
    if(status == FALSE){
        return(status)
    }

    is_regression <- identical(dataset$outcomeMode, "regression") || identical(suppressWarnings(as.integer(dataset$problemType %||% 1L)), 2L)
    is_survival <- identical(dataset$outcomeMode, "survival") || identical(suppressWarnings(as.integer(dataset$problemType %||% 1L)), 4L)

    ## Create local job processing directory /tmp/xyz
    JOB_DIR <- initilizeDatasetDirectory(dataset)

    cat(paste0("===> INFO: preProcessDataset: removing unnecessary columns: \r\n"))

    ## Keep predictor features + outcome + classes + groupColumn + survivalTime + study-design metadata + original row index
    keep_initial_cols <- unique(c(
        dataset$features, dataset$outcome, dataset$classes, dataset$groupColumn,
        dataset$survivalTime, dataset$timeColumn, dataset$batchColumn,
        dataset$residualizeCovariates, ".pandora_orig_row"
    ))
    datasetData <- globalDataset[, names(globalDataset) %in% keep_initial_cols, drop = FALSE]

    ## Combine non-predictor metadata columns so they are NEVER coerced/remapped as numeric predictors
    outcome_and_classes <- unique(c(
        dataset$outcome, dataset$survivalTime, dataset$groupColumn, dataset$classes,
        dataset$timeColumn, dataset$batchColumn, dataset$residualizeCovariates, ".pandora_orig_row"
    ))

    cat(paste0("===> INFO: preProcessDataset: converting predictor columns to numeric: \r\n"))
    predictor_cols <- setdiff(names(datasetData), outcome_and_classes)
    if (length(predictor_cols) > 0) {
        datasetData[predictor_cols] <- lapply(datasetData[, predictor_cols, drop = FALSE], function(x) {
            if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x)))
        })
    }

    if (is_regression) {
        datasetData[[dataset$outcome]] <- suppressWarnings(as.numeric(as.character(datasetData[[dataset$outcome]])))
        status <- checkRegressionOutcomeValues(datasetData, dataset$outcome)
        if (!isTRUE(status)) {
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", "Invalid regression outcome values (>= 5 finite unique numeric values required)", "id", dataset$resampleID)
            return(FALSE)
        }
        resampleMappings <- generateResampleMappings(datasetData, dataset$outcome, outcome_and_classes, dataset$queueID, dataset$resampleID, skipOutcome = TRUE)
        datasetData <- resampleMappings$datasetData
    } else if (is_survival) {
        status <- checkSurvivalOutcomeAndTime(datasetData, dataset$outcome, dataset$survivalTime)
        if (!isTRUE(status)) {
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", "Invalid survival outcome (0/1) or follow-up time (> 0)", "id", dataset$resampleID)
            return(FALSE)
        }
        datasetData[[dataset$outcome]] <- as.integer(suppressWarnings(as.numeric(as.character(datasetData[[dataset$outcome]]))))
        datasetData[[dataset$survivalTime]] <- suppressWarnings(as.numeric(as.character(datasetData[[dataset$survivalTime]])))
        resampleMappings <- generateResampleMappings(datasetData, dataset$outcome, outcome_and_classes, dataset$queueID, dataset$resampleID, skipOutcome = TRUE)
        datasetData <- resampleMappings$datasetData
    } else {
        cat(paste0("===> INFO: preProcessDataset: defining factors: \r\n"))
        datasetData[[dataset$outcome]] <- as.factor(datasetData[[dataset$outcome]])

        status <- checkSelectedOutcomeValues(datasetData, dataset$outcome)
        if(status == FALSE){
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values"), "id", dataset$resampleID)
            return(status)
        }

        ## make mappings of outcome values and remap simultaneously (no sequential overwrite)
        resampleMappings <- generateResampleMappings(datasetData, dataset$outcome, outcome_and_classes, dataset$queueID, dataset$resampleID, skipOutcome = FALSE)
        datasetData <- resampleMappings$datasetData
    }

    ## IMPORTANT (Option B - zero train/test & zero CV-fold leakage):
    ## Split datasetData into training and testing subsets BEFORE any preprocessing.
    data <- createDataPartitions(
        datasetData,
        outcome = dataset$outcome,
        split = dataset$partitionSplit,
        group_col = dataset$groupColumn,
        outcome_mode = dataset$outcomeMode %||% "classification"
    )
    data$training <- as.data.frame(data$training)
    data$testing <- as.data.frame(data$testing)

    ## Maintain order of outcome values for consistent reporting
    if (is_regression || is_survival) {
        data$training <- data$training[order(data$training[[dataset$outcome]]), , drop = FALSE]
        data$testing <- data$testing[order(data$testing[[dataset$outcome]]), , drop = FALSE]
    } else {
        data$training <- data$training[order(as.character(data$training[[dataset$outcome]])), , drop = FALSE]
        data$testing <- data$testing[order(as.character(data$testing[[dataset$outcome]])), , drop = FALSE]
    }

    ## If PCA is requested, fit PCA rotation strictly on TRAINING predictors only for optional archival
    if ("pca" %in% normalizePreProcessMethods(dataset$preProcess)) {
        train_for_pca <- data$training[, intersect(c(dataset$features, dataset$outcome), names(data$training)), drop = FALSE]
        pca_fit <- tryCatch(
            preProcessResample(train_for_pca, dataset$preProcess, dataset$outcome, dataset$outcome),
            error = function(e) {
                cat(paste0("===> WARNING: Could not save train-only PCA preProcessMapping: ", e$message, "\r\n"))
                NULL
            }
        )
        if (!is.null(pca_fit) && !is.null(pca_fit$preProcessMapping)) {
            saveDataPaths <- saveAndUploadObject(pca_fit$preProcessMapping, dataset$userID,
                paste0(JOB_DIR, "/data/", dataset$queueID, "_", dataset$resampleID, "_preProcessMapping.RData"),
                paste0("analysis/", dataset$queueID, "/", dataset$resampleID, "/data"),
                "RData", FALSE)
            preProcessMappingFileID <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
            if (nzchar(saveDataPaths$renamed_path) && file.exists(saveDataPaths$renamed_path)) unlink(saveDataPaths$renamed_path)
            if (nzchar(saveDataPaths$gzipped_path) && file.exists(saveDataPaths$gzipped_path)) unlink(saveDataPaths$gzipped_path)
        }
    }

    updateDatabaseField("dataset_resamples", "samples_training", nrow(data$training), "id", dataset$resampleID)
    updateDatabaseField("dataset_resamples", "samples_testing", nrow(data$testing), "id", dataset$resampleID)

    ## Calculate dataset proportions (preserve classes + survivalTime for numeric summary; never include internal row tracker)
    prop_classes <- setdiff(unique(c(dataset$classes, dataset$survivalTime)), ".pandora_orig_row")
    datasetProportions(dataset$resampleID, dataset$outcome, prop_classes, data)

    saveDataPaths <- saveAndUploadObject(data$training, dataset$userID, 
        paste0(JOB_DIR,"/data/",dataset$queueID,"_",dataset$resampleID,"_training_partition.csv"), 
        paste0("analysis/",dataset$queueID,"/",dataset$resampleID,"/partitions"),
        "csv", FALSE)
    savedFileIDTrain <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)

    updateDatabaseField("dataset_resamples", "ufid_train", savedFileIDTrain, "id", dataset$resampleID)

    saveDataPaths <- saveAndUploadObject(data$testing, dataset$userID, 
        paste0(JOB_DIR,"/data/",dataset$queueID,"_",dataset$resampleID,"_testing_partition.csv"), 
        paste0("analysis/",dataset$queueID,"/",dataset$resampleID,"/partitions"),
        "csv", FALSE)
    savedFileIDTest <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
    updateDatabaseField("dataset_resamples", "ufid_test", savedFileIDTest, "id", dataset$resampleID)

    if(is.null(savedFileIDTest) || is.null(savedFileIDTrain)){
        success <- FALSE
        message <- paste0("===> ERROR: Cannot save partitioned data into database, detected file ids: ",savedFileIDTrain," - ", savedFileIDTest)
        cat(message)

        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
        return(success)
    }

    ## Post-split outcome validation
    if (is_regression) {
        if (nrow(data$training) < 5L || length(unique(data$training[[dataset$outcome]])) < 2L ||
            nrow(data$testing) < 5L || length(unique(data$testing[[dataset$outcome]])) < 2L) {
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", "Regression split lacks sufficient samples (>=5) or unique values in train/test", "id", dataset$resampleID)
            return(FALSE)
        }
    } else if (is_survival) {
        tr_ev <- as.integer(data$training[[dataset$outcome]])
        te_ev <- as.integer(data$testing[[dataset$outcome]])
        if (nrow(data$testing) < 5L || sum(tr_ev == 1L) < 2L || sum(tr_ev == 0L) < 1L || sum(te_ev == 1L) < 1L || sum(te_ev == 0L) < 1L) {
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", "Survival train/test split lacks both event and censored samples", "id", dataset$resampleID)
            return(FALSE)
        }
    } else {
        status <- checkSelectedOutcomeValues(data$training, dataset$outcome)
        if(status == FALSE){
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values in Training partition"), "id", dataset$resampleID)
            return(status)
        }

        status <- checkSelectedOutcomeValues(data$testing, dataset$outcome)
        if(status == FALSE){
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values in Testing partition"), "id", dataset$resampleID)
            return(status)
        }
    }

    updateDatabaseField("dataset_resamples", "status", 3, "id", dataset$resampleID)

    ## If we successfully generated and partitioned current resample check if we need to do RFE
    if(isTRUE(dataset$resampleDataSource == 0) && isTRUE(dataset$backwardSelection == 1)){
        message <- paste0("===> INFO: Starting Recursive Feature Elimination (training partition only)\r\n")
        cat(message)

        ## Strictly exclude non-outcome metadata columns from RFE to prevent leakage
        rfe_feat_clean <- setdiff(
            as.character(dataset$features),
            c(dataset$outcome, dataset$survivalTime, dataset$groupColumn, dataset$timeColumn, dataset$batchColumn, dataset$residualizeCovariates, ".pandora_orig_row")
        )
        rfe_cols <- intersect(c(rfe_feat_clean, dataset$outcome), names(data$training))
        rfe_train <- data$training[, rfe_cols, drop = FALSE]

        ## Drop predictor columns that are 100% NA or constant on training split
        rfe_pred_cols <- setdiff(names(rfe_train), dataset$outcome)
        bad_cols <- rfe_pred_cols[vapply(rfe_train[, rfe_pred_cols, drop = FALSE], function(x) {
            xf <- x[!is.na(x)]
            length(xf) == 0L || (is.numeric(xf) && length(unique(xf)) < 2L)
        }, logical(1))]
        if (length(bad_cols) > 0) {
            cat(paste0("===> WARNING: RFE dropping all-NA / zero-variance training columns: ", paste(bad_cols, collapse = ","), "\r\n"))
            rfe_train <- rfe_train[, setdiff(names(rfe_train), bad_cols), drop = FALSE]
        }

        ## Pass preprocessing methods into recursiveFeatureElimination so imputation/scaling is fit per inner RFE fold (zero inner-fold leakage)
        rfe_methods <- setdiff(normalizePreProcessMethods(dataset$preProcess), c("pca", "ica"))
        filter_only_methods <- intersect(c("zv", "nzv", "corr"), rfe_methods)
        if (length(filter_only_methods) > 0L && ncol(rfe_train) > 2L) {
            rfe_filter_pp <- tryCatch(
                preProcessResample(rfe_train, filter_only_methods, dataset$outcome, dataset$outcome),
                error = function(e) NULL
            )
            if (!is.null(rfe_filter_pp) && !is.null(rfe_filter_pp$datasetData)) {
                rfe_train <- rfe_filter_pp$datasetData
            }
        }

        rfe_mode <- if (is_regression) "regression" else "classification"
        rfe_group_vec <- if (!is.null(dataset$groupColumn) && is.character(dataset$groupColumn) && length(dataset$groupColumn) == 1L && nzchar(dataset$groupColumn) && dataset$groupColumn %in% names(data$training)) {
            data$training[[dataset$groupColumn]]
        } else {
            NULL
        }
        rfeResults <- recursiveFeatureElimination(rfe_train, list(process_timeout = 3600), dataset$outcome, preProcessMethods = rfe_methods, outcomeMode = rfe_mode, group_vec = rfe_group_vec)

        if(isTRUE(rfeResults$status) && length(rfeResults$modelPredictors) > 0){
            message <- paste0("===> INFO: RFE selected ",length(rfeResults$modelPredictors)," columns\r\n")
            cat(message)
            message <- paste0("===> INFO: Columns: ",paste(rfeResults$modelPredictors, collapse = ",")," \r\n")
            cat(message)

            ## 1. Save the new resample in database with newly selected features
            rfeResampleID <- db.apps.pandora.saveRecursiveFeatureElimination(rfeResults$modelData, rfeResults$modelPredictors, data$training, dataset$resampleID)

            if(isFALSE(rfeResampleID) || is.null(rfeResampleID) || is.na(rfeResampleID)){
                message <- paste0("===> ERROR: Error creating new resample from RFE results \r\n")
                cat(message)
                appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
                updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
                return(FALSE)
            }
            ## 2. Save the RFE model on file-system
            saveDataPaths <- saveAndUploadObject(rfeResults, dataset$userID, 
                paste0(JOB_DIR,"/data/",dataset$queueID,"_",dataset$resampleID,"_rfe_model.RData"), 
                paste0("analysis/",dataset$queueID,"/",dataset$resampleID,"/models"),
                "RData", FALSE)
            ## 3. Save the file in database
            rfeFileID <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)

            ## 4. Generate new raw train and test files from original split (preserving study-design metadata & original row index)
            keep_rfe_cols <- unique(c(
                rfeResults$modelPredictors, dataset$outcome, dataset$classes, dataset$groupColumn,
                dataset$survivalTime, dataset$timeColumn, dataset$batchColumn,
                dataset$residualizeCovariates, ".pandora_orig_row"
            ))
            rfeData <- list(
                training = data$training[, names(data$training) %in% keep_rfe_cols, drop = FALSE],
                testing = data$testing[, names(data$testing) %in% keep_rfe_cols, drop = FALSE]
            )
            ## Calculate and save dataset proportions
            datasetProportions(rfeResampleID, dataset$outcome, prop_classes, rfeData)
            ## Copy mappings from original resample to our RFE one
            status <- copyResampleMappings(dataset$queueID, dataset$resampleID, rfeResampleID)

            ## Save Train and Test files
            saveDataPaths <- saveAndUploadObject(rfeData$training, dataset$userID, 
                paste0(JOB_DIR,"/data/",dataset$queueID,"_",rfeResampleID,"_training_partition.csv"), 
                paste0("analysis/",dataset$queueID,"/",rfeResampleID,"/partitions"),
                "csv", FALSE)
            savedFileIDTrain <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
            updateDatabaseField("dataset_resamples", "ufid_train", savedFileIDTrain, "id", rfeResampleID)

            saveDataPaths <- saveAndUploadObject(rfeData$testing, dataset$userID, 
                paste0(JOB_DIR,"/data/",dataset$queueID,"_",rfeResampleID,"_testing_partition.csv"), 
                paste0("analysis/",dataset$queueID,"/",rfeResampleID,"/partitions"),
                "csv", FALSE)
            savedFileIDTest <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
            updateDatabaseField("dataset_resamples", "ufid_test", savedFileIDTest, "id", rfeResampleID)

            if(is.null(savedFileIDTest) || is.null(savedFileIDTrain)){
                success <- FALSE
                message <- paste0("===> ERROR: RFE - Cannot save partitioned data into database, detected file ids: ",savedFileIDTrain," - ", savedFileIDTest)
                cat(message)

                updateDatabaseField("dataset_resamples", "status", 6, "id", rfeResampleID)
                appendDatabaseFiled("dataset_resamples", "error", message, "id", rfeResampleID)
                return(success)
            }

            if (!is_regression && !is_survival) {
                status <- checkSelectedOutcomeValues(rfeData$training, dataset$outcome)
                if(status == FALSE){
                    updateDatabaseField("dataset_resamples", "status", 6, "id", rfeResampleID)
                    appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values in Training partition"), "id", rfeResampleID)
                    return(status)
                }

                status <- checkSelectedOutcomeValues(rfeData$testing, dataset$outcome)
                if(status == FALSE){
                    updateDatabaseField("dataset_resamples", "status", 6, "id", rfeResampleID)
                    appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values in Testing partition"), "id", rfeResampleID)
                    return(status)
                }
            }

            updateDatabaseField("dataset_resamples", "status", 3, "id", rfeResampleID)

            ## Mark shadow parent resample as RFE processed only after child resample is ready
            updateDatabaseField("dataset_resamples", "data_source", 2, "id", dataset$resampleID)
            updateDatabaseField("dataset_resamples", "status", 5, "id", dataset$resampleID)

            ## If parallel permuted-label control is active, create paired data_source = 3 twin pointing to rfeResampleID
            if (isTRUE(dataset$permuteLabels) && !is_regression && !is_survival) {
                twin_id <- db.apps.pandora.ensureRfePermutedTwin(dataset$queueID, rfeResampleID, dataset$resampleID, userID = dataset$userID)
                cat(paste0("===> INFO: Ensured post-RFE permuted twin resampleID: ", twin_id, " for RFE child ", rfeResampleID, "\r\n"))
            }
        }else{
            rfe_err_msg <- if (!is.null(rfeResults$modelData) && is.character(rfeResults$modelData)) {
                paste(rfeResults$modelData, collapse = "; ")
            } else {
                "RFE failed or selected zero predictors."
            }
            message <- paste0("===> ERROR: Could not process RFE: ", rfe_err_msg, "\r\n")
            cat(message)
            str(rfeResults)
            appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
            updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
            return(FALSE)
        }
    }

    return(success)
}
