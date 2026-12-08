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

    cat(paste0("===> INFO: preProcessDataset: started: ", dataset$remotePathMain,"\r\n"))

    globalDataset <- loadGlobalDataset(dataset$remotePathMain, dataset$resampleID)
    if (isFALSE(globalDataset) || !is.data.frame(globalDataset) || nrow(globalDataset) == 0) {
        return(FALSE)
    }

    status <- checkSelectedOutcomeColumns(dataset$outcome, dataset$resampleID)
    if(status == FALSE){
        return(status)
    }

    ## Create local job processing directory /tmp/xyz
    JOB_DIR <- initilizeDatasetDirectory(dataset)

    cat(paste0("===> INFO: preProcessDataset: removing unnecessary columns: \r\n"))

    ## Remove all other than necessary columns, this should already be removed on intersect generation in PHP
    datasetData <- globalDataset[, names(globalDataset) %in% c(dataset$features, dataset$outcome, dataset$classes), drop = FALSE]
    
    cat(paste0("===> INFO: preProcessDataset: defining factors: \r\n"))
    ## Maintain outcome as factors
    datasetData[[dataset$outcome]] <- as.factor(datasetData[[dataset$outcome]])
    ## Combine Outcome and Classes
    outcome_and_classes <- unique(c(dataset$outcome, dataset$classes))

    cat(paste0("===> INFO: preProcessDataset: converting columns to numeric: \r\n"))
    ## Convert all predictor columns (except "outcome_and_classes") to numeric values, preserving single-column frames
    predictor_cols <- setdiff(names(datasetData), outcome_and_classes)
    if (length(predictor_cols) > 0) {
        datasetData[predictor_cols] <- lapply(datasetData[, predictor_cols, drop = FALSE], function(x) {
            if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x)))
        })
    }

    status <- checkSelectedOutcomeValues(datasetData, dataset$outcome)
    if(status == FALSE){
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", paste0("Not enough number of unique outcome class levels/values"), "id", dataset$resampleID)
        return(status)
    }

    ## make mappings of outcome values and remap simultaneously (no sequential overwrite)
    resampleMappings <- generateResampleMappings(datasetData, dataset$outcome, outcome_and_classes, dataset$queueID, dataset$resampleID)
    datasetData <- resampleMappings$datasetData

    ## IMPORTANT (Option B - zero train/test & zero CV-fold leakage):
    ## Split datasetData into training and testing subsets BEFORE any preprocessing.
    ## Preprocessing (imputation, scaling, PCA, corr, etc.) is passed into caret::train()
    ## so it is fitted strictly inside each CV fold and then on training only for test prediction.
    data <- createDataPartitions(datasetData, outcome = dataset$outcome, split = dataset$partitionSplit)
    ## Coerce data to a standard data.frame
    data$training <- as.data.frame(data$training)
    data$testing <- as.data.frame(data$testing)

    ## Maintain order of outcome classes for consistent reporting
    data$training <- data$training[order(data$training[[dataset$outcome]]), , drop = FALSE]
    data$testing <- data$testing[order(data$testing[[dataset$outcome]]), , drop = FALSE]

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
                "RData")
            preProcessMappingFileID <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
        }
    }

    updateDatabaseField("dataset_resamples", "samples_training",nrow(data$training), "id", dataset$resampleID)
    updateDatabaseField("dataset_resamples", "samples_testing", nrow(data$testing), "id", dataset$resampleID)


    ## Calculate dataset proportions
    datasetProportions(dataset$resampleID, dataset$outcome, dataset$classes, data)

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

    ## Check number of unique outcomes in our partitions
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

    updateDatabaseField("dataset_resamples", "status", 3, "id", dataset$resampleID)

    ## If we successfully generated and partitioned current resample check if we need to do RFE
    if(isTRUE(dataset$resampleDataSource == 0) && isTRUE(dataset$backwardSelection == 1)){
        message <- paste0("===> INFO: Starting Recursive Feature Elimination (training partition only)\r\n")
        cat(message)

        ## Strictly exclude non-outcome dataset$classes metadata columns from RFE to prevent leakage
        rfe_cols <- intersect(c(dataset$features, dataset$outcome), names(data$training))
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

        rfeResults <- recursiveFeatureElimination(rfe_train, list(process_timeout = 3600), dataset$outcome, preProcessMethods = rfe_methods)

        if(isTRUE(rfeResults$status) && length(rfeResults$modelPredictors) > 0){
            message <- paste0("===> INFO: RFE selected ",length(rfeResults$modelPredictors)," columns\r\n")
            cat(message)
            message <- paste0("===> INFO: Columns: ",paste(rfeResults$modelPredictors, collapse = ",")," \r\n")
            cat(message)

            print("*******************************************")
            print(rfeResults$modelData)
            print("*******************************************")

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

            ## 4. Generate new raw train and test files from original split and update newly created resample in database
            keep_rfe_cols <- c(rfeResults$modelPredictors, dataset$outcome, dataset$classes)
            rfeData <- list(
                training = data$training[, names(data$training) %in% keep_rfe_cols, drop = FALSE],
                testing = data$testing[, names(data$testing) %in% keep_rfe_cols, drop = FALSE]
            )
            ## Calculate and save dataset proportions
            datasetProportions(rfeResampleID, dataset$outcome, dataset$classes, rfeData)
            ## Copy mappings from original resample to our RFE one
            status <- copyResampleMappings(dataset$queueID, dataset$resampleID, rfeResampleID)

            ## Save Train and Test files
            ## Update RFE resample with newly saved files IDS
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

            ## Check number of unique outcomes in our partitions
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

            updateDatabaseField("dataset_resamples", "status", 3, "id", rfeResampleID)

            ## Mark shadow parent resample as RFE processed only after child resample is ready
            updateDatabaseField("dataset_resamples", "data_source", 2, "id", dataset$resampleID)
            updateDatabaseField("dataset_resamples", "status", 5, "id", dataset$resampleID)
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
