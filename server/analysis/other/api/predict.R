#' @get /analysis/other/predict/catboost/renderOptions
pandora$handle$analysis$other$predict$catboost$renderOptions <- expression(
    function(){
        data <- list()

        data$kFolds <-list(value= 5, min= 1, max= 10, step= 1)
        data$cvRepeats <-list(value= 3, min= 1, max= 10, step= 1)
        data$tuneLength <-list(value= 5, min= 1, max= 10, step= 1)
        data$random_seed <- sample(1000:10000, 1)

        return(list(
            status = "success",
            message = data
        ))
    }
)

#' @get /analysis/other/predict/catboost/submit
pandora$handle$analysis$other$predict$catboost$submit <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(RCurl::base64Decode(URLdecode(args$settings)))
        }

        package_installed <- TRUE
        if (!require("catboost", character.only=T, quietly=T)) {
            package_installed <- FALSE
        }
        if(package_installed == FALSE){
            return(list(
                    status = package_installed,
                    message = "catboost package missing")
            )
        }

        ## Get JOB and its Info from database
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(status = FALSE, message = "Resample not found"))
        }

        dataset <- resampleDetails[[1]]
        data <- list(training = "", testing = "")

        filePathTraining <- downloadDataset(dataset$remotePathTrain)
        filePathTesting <- downloadDataset(dataset$remotePathTest)
        if (isFALSE(filePathTraining) || is.na(filePathTraining) || isFALSE(filePathTesting) || is.na(filePathTesting)) {
            return(list(status = FALSE, message = "Cannot locate and load training/testing files"))
        }

        ## Download dataset if not downloaded already
        data$training <- loadDataFromFileSystem(filePathTraining, retype = FALSE)
        data$testing <- loadDataFromFileSystem(filePathTesting, retype = FALSE)

        ## Coerce data to a standard data.frame
        data$training <- base::as.data.frame(data$training, stringsAsFactors = FALSE)
        data$testing <- base::as.data.frame(data$testing, stringsAsFactors = FALSE)

        ## Remove all columns except selected features and outcome (preserve data.frame with drop = FALSE)
        outcome_col <- as.character(dataset$outcome$remapped[1])
        keep_cols <- c(as.character(dataset$features$remapped), outcome_col)
        data$training <- data$training[, base::names(data$training) %in% keep_cols, drop = FALSE]
        data$testing <- data$testing[, base::names(data$testing) %in% keep_cols, drop = FALSE]

        modelData <- list(training = data$training, testing = data$testing)

        cat(paste0("===> INFO: Setting factors for datasets on: ", outcome_col, " column. \n"))

        ## Establish identical factor levels from training on BOTH training and testing outcome columns
        train_levels <- base::sort(base::unique(base::as.character(modelData$training[[outcome_col]])))
        modelData$training[[outcome_col]] <- base::factor(base::as.character(modelData$training[[outcome_col]]), levels = train_levels)
        modelData$testing[[outcome_col]] <- base::factor(base::as.character(modelData$testing[[outcome_col]]), levels = train_levels)

        JOB_DIR <- initilizeDatasetDirectory(dataset)
        
        model_details <- list(
            internal_id = "catboost.caret",
            interface = "matrix",
            prob = TRUE,
            trControl = list(method = "boot", number = 3, repeats = 3, allowParallel = FALSE),
            process_timeout = 300,
            ## https://github.com/catboost/catboost/blob/master/catboost/R-package/R/catboost.R
            model_specific_args = list(logging_level = 'Info', train_dir = JOB_DIR, save_snapshot = FALSE, allow_writing_files = FALSE, thread_count = 1)
        )

        # Pass dataset$preProcess so preprocessing is fitted inside resampling folds (leak-free Option B)
        trainModel <- caretTrainModel(modelData$training, model_details, "classification", outcome_col, dataset$preProcess, dataset$resampleID, JOB_DIR)
        
        ## Define results variables
        results_auc <- NULL
        results_confusionMatrix <- NULL
        results_varImportance <- NULL
        prediction <- NULL

        print(trainModel)

        return(list(
                training_model = NULL,
                prediction = NULL,
                importance = NULL,
                roc = NULL,
                auc = NULL)
        )
    }
)
