#' @title Generate a specification for fitting a caret model
#' @description A caret model specificaiton consists of 2 parts: a model (as a string) and the argments to the train call for fitting that model
#' @param method the modeling method to pass to caret::train
#' @return a list of lists
#' @examples
#' caretModelSpec("rf", tuneLength=5, preProcess="ica")
caretModelSpec <- function(methodInclude="rf", ...){
    if(methodInclude == "catboost.caret"){
        ## Return a R function instead string in method
        methodInclude = base::get(methodInclude)
    }
    out <- c(list(method=methodInclude), list(...))
    return(out)
}

#' @title Check that the trainControl object supplied by the user is valid
#' @description This function checks the user-supplied trainControl object and makes sure it has all the required fields.
#' @param x a trainControl object.
#' @param y the target for the model. Used to determine resampling indexes.
#' @return trControl
trControlCheck <- function(x, y) {
    if (!length(x$savePredictions) == 1) {
        stop("Please pass exactly 1 argument to savePredictions, e.g. savePredictions='final'")
    }

    if (x$savePredictions == TRUE) {
        x$savePredictions <- "final"
    }

    if (!(x$savePredictions %in% c("all", "final"))) {
        x$savePredictions <- "final"
    }

    return(x)
}
#' @title Check that the trainControl has defined re-sampling indexes.
#' @description This function checks If the resampling indexes are missing, it adds them to the model.
#' @param x a trainControl object.
#' @param y the target for the model.  Used to determine resampling indexes.
#' @importFrom caret createResample createFolds createMultiFolds createDataPartition
#' @return trControl
trControlFolds <- function(x, y){
    set.seed(1337)

    if (is.null(x$index)) {
        if (x$method == "boot" | x$method == "adaptive_boot") {
            x$index <- caret::createResample(y, times = x$number, list = TRUE)
        } else if (x$method == "cv" | x$method == "adaptive_cv") {
            x$index <- caret::createFolds(y, k = x$number, list = TRUE, returnTrain = TRUE)
        } else if (x$method == "repeatedcv") {
            x$index <- caret::createMultiFolds(y, k = x$number, times = x$repeats) 

        } else if (x$method == "LGOCV" | x$method == "adaptive_LGOCV") {
            x$index <- caret::createDataPartition(y, times = x$number, p = 0.5, list = TRUE,
                groups = min(5, length(y)))
        } else {
            stop(paste0("caretList does not currently know how to handle cross-validation method='",
                x$method, "'. Please specify trControl$index manually"))
        }
    }
    return(x)
}

#' @title Create uniform seeds across model fits
#' @description Currently the seed structure is determined with the length of the 
#' seed list being number * repeats +1 and the length of all vectors B -1 being 
#' 20 * tuneLength^2 with the final vector being a single seed
#' @param ctrl trainControl object passed by the user
#' @param resampNumb the maximum number of resamples necessary
#' @return trControl
setSeeds <- function(ctrl, resampNumb){
    # resampNumb is the square of the tune-length
    B <- ctrl$number * ctrl$repeats 
    mseeds <- vector(mode = "list", length = B + 1) #length is = (n_repeats*nresampling)+1
    if(length(resampNumb) > 1){resampNumb <- max(resampNumb)}
    resampNumb <- resampNumb * 20 # hack for arbitrary scalar
    for(i in 1:B) mseeds[[i]] <- sample.int(n=resampNumb, resampNumb, replace = FALSE, prob = NULL)
    mseeds[[B+1]] <- sample.int(n=resampNumb, 1, replace = FALSE, prob = NULL)
    return(mseeds)
}

#' @title Create a list of several train models from the caret package
#' @param x a character vector of caret models
#' @return A list of train objects
tmpExtract <- function(x){
  if(is.null(names(x))){
    tmp <- 0
  } else if("tuneGrid" %in% names(x)){
    tmp <- nrow(x$tuneGrid)
  } else{
    tmp <- max(x$tuneLength)
  }
  return(tmp)
}

#' @title Calculate maximum number of resamples necessary
#' @param tuneList trainControl object passed by the user
#' @param model the maximum number of resamples necessary
#' @return integer
getResamplesNumber <- function(tuneList){
    suppressWarnings(tmp <- tmpExtract(tuneList))
    tmp2 <- length(unique(caret::modelLookup(tuneList$method)$parameter))

    tmp <- as.numeric(tmp)
    tmp2 <- as.numeric(tmp2)

    resamplesNumber <- max(tmp^tmp2)

    return(resamplesNumber)
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train model.  Since there are 2 methods to call caret::train, this function also has 2 methods.
#' @param ... a set of arguments, as in the caret::train function
extractCaretTarget <- function(...){
    UseMethod("extractCaretTarget")
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train.default function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train.default model.
#' @param x an object where samples are in rows and features are in columns. This could be a simple matrix, data frame or other type (e.g. sparse matrix). See Details below.
#' @param y a numeric or factor vector containing the outcome for each sample.
#' @param ... ignored
#' @method extractCaretTarget default
extractCaretTarget.default <- function(x, y, ...){
    return(y)
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train.formula function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train.formula model.
#' @param form A formula of the form y ~ x1 + x2 + ...
#' @param data Data frame from which variables specified in formula are preferentially to be taken.
#' @param ... ignored
#' @method extractCaretTarget formula
extractCaretTarget.formula <- function(form, data, ...){
    y <- stats::model.response(stats::model.frame(form, data))
    names(y) <- NULL
    return(y)
}

#' @title Prepares and Trains Model with caret::train
#' @description This function prepares all parameters to use with caret::train function
#' @param data Data frame with features and outcome
#' @param model_details Details frame of current model
#' @param problemType classification or regression
#' @param outcomeColumn Name of the outcome column in data
#' @param preProcess c("pca")
#' @param resampleID Current Feature set ID
#' @param dataDir Data root save dir for current analysis (TEMP_DIR,"/cron_data/",dataset$userID,"/",dataset$queueID,"/",dataset$resampleID)
#' @return model fit
caretTrainModel <- function(data, model_details, problemType, outcomeColumn, preProcess = NULL, resampleID, dataDir){
    set.seed(1337)

    results <- list(status = FALSE, data = NULL)
    trControl <- NULL
    old_warn <- getOption("warn")
    on.exit(options(warn = old_warn), add = TRUE)

    tc_cfg <- model_details[["trControl"]]
    tc_method <- if (is.null(tc_cfg[["method"]])) "repeatedcv" else tc_cfg[["method"]]
    tc_number <- if (is.null(tc_cfg[["number"]])) 10 else as.integer(tc_cfg[["number"]])
    tc_repeats <- if (is.null(tc_cfg[["repeats"]])) 2 else as.integer(tc_cfg[["repeats"]])
    tc_save_preds <- if (is.null(tc_cfg[["savePredictions"]])) "final" else tc_cfg[["savePredictions"]]
    tc_class_probs <- if (is.null(tc_cfg[["classProbs"]])) isTRUE(model_details$prob) else isTRUE(tc_cfg[["classProbs"]])
    tc_summary_fn <- if (is.null(tc_cfg[["summaryFunction"]])) caret::multiClassSummary else tc_cfg[["summaryFunction"]]
    tc_verbose <- if (is.null(tc_cfg[["verboseIter"]])) TRUE else isTRUE(tc_cfg[["verboseIter"]])
    tc_parallel <- if (is.null(tc_cfg[["allowParallel"]])) TRUE else isTRUE(tc_cfg[["allowParallel"]])

    # Guard k against very small training sets
    if (tc_method %in% c("cv", "repeatedcv", "adaptive_cv") && nrow(data) >= 2) {
        tc_number <- max(2L, min(tc_number, nrow(data)))
        if (problemType == "classification") {
            min_class_n <- min(table(data[[outcomeColumn]]))
            if (is.finite(min_class_n) && min_class_n >= 2 && min_class_n < tc_number) {
                cat(paste0("===> WARNING: Smallest training class has ", min_class_n, " samples (< ", tc_number, " folds); adjusting k-folds to ", min_class_n, "\r\n"))
                tc_number <- as.integer(min_class_n)
            }
        }
    }

    if(problemType == "classification"){
        trControl <- caret::trainControl(
                method = tc_method,
                ## Either the number of folds or number of resampling iterations
                number = tc_number,
                ## For repeated k-fold cross-validation only: the number of complete sets of folds to compute
                repeats = tc_repeats,
                savePredictions = tc_save_preds,
                classProbs = tc_class_probs,
                summaryFunction = tc_summary_fn,
                verboseIter = tc_verbose,
                allowParallel = tc_parallel
            )
    }else{
        trControl <- caret::trainControl(
                method = tc_method,
                ## Either the number of folds or number of resampling iterations
                number = tc_number,
                ## For repeated k-fold cross-validation only: the number of complete sets of folds to compute
                repeats = tc_repeats,
                savePredictions = tc_save_preds,
                verboseIter = tc_verbose,
                allowParallel = tc_parallel
            )
    }

    # Normalize & validate preprocessing methods so caret::train fits them inside EVERY CV fold (zero leakage)
    preProcess_clean <- if (exists("normalizePreProcessMethods", mode = "function")) {
        normalizePreProcessMethods(preProcess)
    } else if (!is.null(preProcess) && !is.logical(preProcess)) {
        unique(as.character(unlist(preProcess)))
    } else {
        character(0)
    }
    if (length(preProcess_clean) == 0) {
        preProcess_clean <- NULL
    } else {
        # Ensure zero-variance removal runs inside folds when scaling/pca/ica are requested
        if (any(c("scale", "pca", "ica") %in% preProcess_clean) && !("zv" %in% preProcess_clean)) {
            preProcess_clean <- c("zv", preProcess_clean)
        }
        n_pred_cols <- ncol(data) - 1L
        if (n_pred_cols < 2L) {
            preProcess_clean <- setdiff(preProcess_clean, c("pca", "ica", "corr", "knnImpute", "bagImpute", "spatialSign"))
            if (length(preProcess_clean) == 0) preProcess_clean <- NULL
        }
    }

    # Make a tuneList
    # The tuneLength parameter tells the algorithm to try different default values for the main parameter
    tune_len <- if (!is.null(model_details[["tuneLength"]])) as.integer(model_details$tuneLength) else 2L
    tuneList <- caretModelSpec(model_details$internal_id, tuneLength = tune_len, preProcess = preProcess_clean)

    # Add model-specific arguments passed via `...` to the underlying engine
    model_specific_args <- list()
    if(!is.null(model_details[["model_specific_args"]])){
        model_specific_args <- model_details$model_specific_args
    }
    # ranger requires importance="impurity" via `...` (NOT trControl$importance) for caret::varImp()
    if (is.character(model_details$internal_id) && length(model_details$internal_id) == 1 && model_details$internal_id == "ranger") {
        if (is.null(model_specific_args$importance)) {
            model_specific_args$importance <- "impurity"
        }
    }

    if(length(model_specific_args) > 0){
        tuneList <- c(tuneList, model_specific_args)
    }

    # Add shared CV resampling indexes across all models in the same resample.
    # Extract target directly from data[[outcomeColumn]] instead of stats::model.frame() so NA rows
    # in predictors are NOT dropped (which previously truncated the tail of outcome-sorted data!).
    if (!is.null(trControl) && is.null(trControl$index) && problemType == "classification") {
        cat(paste0("===> INFO: Adding indexes to trControl \r\n"))

        cachePath <- paste0(dataDir, "/folds/train_control_folds_", trControl$method, "_", trControl$number, "x", trControl$repeats, "_n", nrow(data), ".RData")
        target <- base::as.factor(base::make.names(as.character(data[[outcomeColumn]])))
        folds <- checkCachedList(cachePath)

        expected_len <- if (trControl$method == "repeatedcv") trControl$number * trControl$repeats else trControl$number
        folds_valid <- !is.null(folds) && is.list(folds) && length(folds) == expected_len &&
            all(vapply(folds, function(idx) length(idx) > 0 && all(idx >= 1L & idx <= nrow(data)), logical(1)))

        if (folds_valid) {
            trControl$index <- folds
            rm(folds)
        } else {
            trControl$index <- trControlFolds(x = trControl, y = target)$index
            dir.create(dirname(cachePath), recursive = TRUE, showWarnings = FALSE)
            saveCachedList(cachePath, trControl$index)
        }
        ## Check is Train Control is valid
        trControl <- trControlCheck(x = trControl, y = target)
    }

    ## Use matrix interface for classification problems
    if(model_details$interface == "matrix"){
        data_x <- data[, !(names(data) %in% outcomeColumn), drop = FALSE]
        data_y <- data[[outcomeColumn]]
        train_args <- list(x = data_x, y = base::as.factor(base::make.names(as.character(data_y))), trControl = trControl)

    }else if(model_details$interface == "formula"){
        train_args <- list(form = stats::as.formula(paste0("`", outcomeColumn, "` ~ .")), data = data, trControl = trControl, na.action = quote(na.pass))
    }else{
        cat(paste0("===> ERROR: model_details$interface is not defined \r\n"))
        print(model_details)
        stop("model_details$interface is not defined")
    }

    model_time_start <- Sys.time()
    cat(paste0("===> INFO: Model RAW training start: ",model_time_start," Timeout: ",model_details$process_timeout,"s (elapsed)\r\n"))

    train_args <- c(train_args, tuneList)
    # Use wall-clock elapsed timeout (cpu = Inf) so multi-core doMC workers do not cut timeout by 1/CORES
    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$data <- R.utils::withTimeout(
                do.call(caret::train, train_args),
                elapsed = model_details$process_timeout,
                cpu = Inf,
                onTimeout = "error"
            )
        ),
        error = function(e){ return(e) }
    )

    model_time_end <- Sys.time()
    cat(paste0("===> INFO: Model RAW training end: ",model_time_end,"\r\n"))

    options(warn = -1)
    if(!inherits(model.execution, "error") && !inherits(results$data, 'try-error') && !is.null(results$data)){
        params <- results$data$modelInfo$parameters$parameter
        params <- results$data$results[,params, drop = TRUE]
        if(length(params) > 0){   
            results$status <- TRUE
        }else{
            results$data <- "No performance parameters available"
        }
    }else{
        if(inherits(results$data, 'try-error')){
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$data <- if (inherits(model.execution, "condition")) conditionMessage(model.execution) else as.character(model.execution)
    }
    options(warn = old_warn)

    model_time_end <- Sys.time()
    time_passed <- as.numeric(ceiling(difftime(model_time_end, model_time_start,  units = c("secs"))))

    cat(paste0("===> INFO: Model RAW training stop: ",model_time_end," Time passed (sec): ",time_passed,"\r\n"))

    return(results)
}

#' @title Predicts Testing data on previously trained model Fit
#' @description This function predicts Testing set if available, it returns class probabilities for predictions
#' There are two types of evaluation we can do here, raw or prob. Raw gives you a class prediction, yes and nope, 
#' while prob gives you the probability on how sure the model is about it’s choice.
#' @param trainingFit Model Fit from caret::train function
#' @param dataTesting Testing set data with features and outcomes
#' @param outcomeColumn Name of the outcome column
#' @param model_details model_details list
#' @return list(status, type, predictions, error)
caretPredict <- function(trainingFit, dataTesting, outcomeColumn, model_details){
    results <- list(status = TRUE, type = NULL, predictions = NULL, error = NULL)
    predictOnData <- NULL

    if (is.null(dataTesting)) {
        dataTesting <- trainingFit$trainingData
        if (is.null(dataTesting)) {
            cat(paste0("===> ERROR: caretPredict: Could not find training data in the model \r\n"))
            results$status <- FALSE
            results$error <- "Missing testing and training data"
        }
    }

    ## Remove outcome column (preserving data.frame structure for single-feature datasets)
    if(results$status == TRUE){
        if(model_details$interface == "matrix"){
            predictOnData <- dataTesting[, !(names(dataTesting) %in% outcomeColumn), drop = FALSE]
        }else if(model_details$interface == "formula"){
            predictOnData <- dataTesting
        }else{
            predictOnData <- dataTesting[, !(names(dataTesting) %in% outcomeColumn), drop = FALSE]
        }
    }

    if(results$status == TRUE){
        if (trainingFit$modelType == "Classification") {
            ## Check if probabilities are supported by model
            if (isTRUE(trainingFit$control$classProbs)) {
                results$type <- "prob"
            } else {
                results$type <- "raw"
            }
        } else if (trainingFit$modelType == "Regression") {
            results$type <- "raw"
        } else {
            cat(paste0("===> ERROR: caretPredict: Unknown modelType:", trainingFit$modelType," \r\n"))
            results$status <- FALSE
            results$error <- paste0("Unknown modelType: ", trainingFit$modelType)
        }
        ## Finally make predictions (caret::predict.train applies trainingFit$preProcess automatically)
        if(results$status == TRUE){
            pred_out <- tryCatch(
                caret::predict.train(trainingFit, type = results$type, newdata = predictOnData, na.action = stats::na.pass),
                error = function(e){
                    cat(paste0("===> ERROR: caretPredict:caret::predict.train: ", conditionMessage(e), "\r\n"))
                    return(e)
                }
            )
            if (inherits(pred_out, "error") || is.null(pred_out)) {
                results$status <- FALSE
                results$predictions <- NULL
                results$error <- if (inherits(pred_out, "error")) conditionMessage(pred_out) else "predict.train returned NULL"
                return(results)
            }
            results$predictions <- pred_out

            # Do NOT silently impute NA test predictions using test-set column means (leaks test distribution & breaks probability simplex).
            if (results$type == "prob") {
                if (is.matrix(results$predictions)) {
                    results$predictions <- as.data.frame(results$predictions, check.names = FALSE)
                }
                if (is.data.frame(results$predictions)) {
                    for (cn in colnames(results$predictions)) {
                        if (is.numeric(results$predictions[[cn]])) {
                            results$predictions[[cn]][is.nan(results$predictions[[cn]]) | is.infinite(results$predictions[[cn]])] <- NA_real_
                        }
                    }
                    all_na_rows <- apply(results$predictions, 1, function(r) all(is.na(r)))
                    if (all(all_na_rows)) {
                        cat("===> ERROR: caretPredict produced all-NA/NaN probability predictions\r\n")
                        results$status <- FALSE
                        results$predictions <- NULL
                        results$error <- "All probability predictions were NA/NaN"
                    } else if (any(is.na(results$predictions))) {
                        n_na_rows <- sum(apply(results$predictions, 1, function(r) any(is.na(r))))
                        cat(paste0("===> WARNING: caretPredict returned NA/NaN probabilities for ", n_na_rows, " of ", nrow(results$predictions), " test rows (preserving NAs without test-set imputation)\r\n"))
                    }
                }
            } else if (results$type == "raw") {
                if (all(is.na(results$predictions))) {
                    cat("===> ERROR: caretPredict produced all-NA raw predictions\r\n")
                    results$status <- FALSE
                    results$predictions <- NULL
                    results$error <- "All raw predictions were NA"
                } else if (any(is.na(results$predictions))) {
                    cat(paste0("===> WARNING: caretPredict returned ", sum(is.na(results$predictions)), " NA raw predictions (preserving NAs)\r\n"))
                }
            }
        }
    }

    return(results)
}

#' @title Perform RFE with caret
#' @description Perform RFE with caret and return list of relevant predictors
#' @param data Data frame with features and outcome (training partition ONLY)
#' @param model_details Details frame of current model
#' @param outcomeColumn Name of the outcome column in data
#' @return list(status, modelData, modelPredictors)
recursiveFeatureElimination <- function(data, model_details, outcomeColumn, preProcessMethods = NULL){
    set.seed(1337)
    old_warn <- getOption("warn")
    on.exit(options(warn = old_warn), add = TRUE)

    # Initialize results list
    results <- list(status = FALSE, modelData = NULL, modelPredictors = NULL)

    # Separate predictor variables and outcome variable (drop = FALSE protects 1-feature datasets)
    data_x <- data[, !(names(data) %in% outcomeColumn), drop = FALSE]
    data_y <- base::as.factor(base::make.names(as.character(data[[outcomeColumn]])))

    if (ncol(data_x) < 1) {
        results$modelData <- "No predictor columns available for RFE"
        return(results)
    }

    k_folds <- max(2L, min(10L, nrow(data_x)))
    min_class_n <- min(table(data_y))
    if (is.finite(min_class_n) && min_class_n >= 2 && min_class_n < k_folds) {
        k_folds <- as.integer(min_class_n)
    }

    # Dimension-preserving inner-fold preprocessing (imputation + scaling/transforms fit strictly per RFE fold)
    dim_preserving_allowed <- c("medianImpute", "bagImpute", "knnImpute", "expoTrans", "YeoJohnson", "BoxCox", "center", "scale", "range", "spatialSign")
    fold_pp_methods <- intersect(dim_preserving_allowed, as.character(preProcessMethods))
    if (anyNA(data_x) && !any(c("medianImpute", "bagImpute", "knnImpute") %in% fold_pp_methods)) {
        fold_pp_methods <- c("medianImpute", fold_pp_methods)
    }

    rfe_funcs <- caret::rfFuncs
    if (length(fold_pp_methods) > 0L) {
        rfe_funcs$fit <- function(x, y, first, last, ...) {
            x_df <- as.data.frame(x)
            eff_methods <- fold_pp_methods
            if (ncol(x_df) < 2L) {
                eff_methods <- setdiff(eff_methods, c("knnImpute", "bagImpute", "spatialSign"))
            }
            pp_obj <- NULL
            if (length(eff_methods) > 0L) {
                pp_obj <- tryCatch(caret::preProcess(x_df, method = eff_methods), error = function(e) NULL)
                if (!is.null(pp_obj)) {
                    x_df <- tryCatch(stats::predict(pp_obj, x_df), error = function(e) x_df)
                }
            }
            # Fallback fold-training median imputation for any remaining NAs (randomForest rejects NA)
            fold_meds <- vapply(x_df, function(col) {
                if (is.numeric(col)) {
                    m <- stats::median(col, na.rm = TRUE)
                    if (is.finite(m)) m else 0
                } else {
                    NA_real_
                }
            }, numeric(1))
            if (anyNA(x_df)) {
                for (cn in names(x_df)) {
                    if (is.numeric(x_df[[cn]]) && anyNA(x_df[[cn]])) {
                        x_df[[cn]][is.na(x_df[[cn]])] <- fold_meds[[cn]]
                    }
                }
            }
            fit_obj <- caret::rfFuncs$fit(x_df, y, first, last, ...)
            attr(fit_obj, "pandora_rfe_pp") <- pp_obj
            attr(fit_obj, "pandora_rfe_meds") <- fold_meds
            fit_obj
        }
        rfe_funcs$pred <- function(object, x) {
            x_df <- as.data.frame(x)
            pp_obj <- attr(object, "pandora_rfe_pp")
            fold_meds <- attr(object, "pandora_rfe_meds")
            if (!is.null(pp_obj)) {
                x_df <- tryCatch(stats::predict(pp_obj, x_df), error = function(e) x_df)
            }
            if (anyNA(x_df) && !is.null(fold_meds)) {
                for (cn in intersect(names(x_df), names(fold_meds))) {
                    if (is.numeric(x_df[[cn]]) && anyNA(x_df[[cn]])) {
                        x_df[[cn]][is.na(x_df[[cn]])] <- fold_meds[[cn]]
                    }
                }
            }
            caret::rfFuncs$pred(object, x_df)
        }
    }

    # Set up RFE control
    rfeControl <- caret::rfeControl(
        method = "repeatedcv",
        number = k_folds,
        repeats = 5,
        functions = rfe_funcs,
        returnResamp = "all",
        saveDetails = TRUE,
        allowParallel = TRUE
    )

    # Avoid evaluating 1..20000 subsets on high-dimensional omics datasets
    subset_sizes <- if (ncol(data_x) <= 50) {
        seq_len(ncol(data_x))
    } else if (exists("generateRFESizes", mode = "function")) {
        generateRFESizes(data_x)
    } else {
        unique(as.integer(round(seq(1, ncol(data_x), length.out = 25))))
    }

    # Set up training arguments
    train_args <- list(x = data_x, y = data_y, sizes = subset_sizes, rfeControl = rfeControl)

    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$modelData <- R.utils::withTimeout(
                do.call(caret::rfe, train_args),
                elapsed = model_details$process_timeout,
                cpu = Inf,
                onTimeout = "error"
            )
        ),
        error = function(e){ return(e) }
    )

    options(warn = -1)
    if(!inherits(model.execution, "error") && !inherits(results$modelData, 'try-error') && !is.null(results$modelData)){
        results$status <- TRUE
    }else{
        if(inherits(results$modelData, 'try-error')){
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$modelData <- if (inherits(model.execution, "condition")) conditionMessage(model.execution) else as.character(model.execution)
    }
    options(warn = old_warn)

    if(results$status == TRUE){
        results$modelPredictors <- caret::predictors(results$modelData)
    }

    return(results)
}
