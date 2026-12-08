#!/usr/bin/Rscript --vanilla

## Warning: This CRON should be run called in following way:
## * * * * * /usr/bin/flock -n /tmp/pandora_backend.pid /path/to/cron.R

## Set ROOT working directory since CRON is maybe not called from root
raw_args <- commandArgs(trailingOnly=FALSE)
working_dir <- NULL
for (arg in raw_args) {
   if(base::startsWith(arg, "--file=") == TRUE){
        cron_file <- gsub("^.*\\=","",arg)
        ## Check if its a absolute path or a relative path
        if(base::startsWith(cron_file, "/") == TRUE){
            cron_dir <- base::dirname(cron_file)
        }else{
            pre_dir <- system("pwd", TRUE)
            post_dir <- base::dirname(cron_file)
            cron_dir <- file.path(pre_dir, post_dir)
        }
        cron_dir <- base::normalizePath(cron_dir)
        # This is now path to CRON subdirectory
        # lets move it one directory up
        if(dir.exists(cron_dir)){
            work_dir <- base::normalizePath(paste0(cron_dir, "/../"))
            if(dir.exists(work_dir)){
                working_dir <- work_dir
            }
        }
   }
}

if (!is.null(working_dir)){
    cat(paste0("======> INFO: Initializing CRON. Working directory: ",working_dir," <======\r\n"))
    setwd(working_dir)
}

source("server/includes/header.R")

# for parallel CPU processing
p_load(doMC)
p_load(caret)
p_load(ggplot2)
p_load(dplyr)

source("cron/functions/database.R")
source("cron/functions/helpers.R")
source("cron/functions/resampleHelpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/preProcessDataset.R")

maximum_memory <- getUseableFreeMemory(basePoint = 1000, systemReserved = 2000000)
max_mem_env <- suppressWarnings(as.numeric(Sys.getenv("PANDORA_MAX_MEM_MB", "")))
if (!is.na(max_mem_env) && max_mem_env > 0) {
    maximum_memory <- min(maximum_memory, max_mem_env)
}
## options(warn=0)
options(max.print=1000000)
options(stringsAsFactors=FALSE)
##  Java - maximum size of memory allocation pool
options(java.parameters=paste0("-Xmx",maximum_memory,"M"))

# Set global CRON execution time limit in seconds, this is not model train time out limit
# 604800 <- 7 days
globalTimeLimit <- 604800
ghost_process <- FALSE


setTimeLimit(cpu = globalTimeLimit, elapsed = globalTimeLimit, transient=FALSE)

cpu_cores <- parallel::detectCores(logical=FALSE)
cpu_cores <- as.numeric(cpu_cores)

## Set max number of CPU cores to be used.
## Note: if the underlying model also uses foreach, the## number of cores specified above will double (along with## the memory requirements)
if(cpu_cores > 1 && cpu_cores <= 5){
    CORES <- cpu_cores - 1
    cat(paste0("===> INFO: Adding CPU cores (1): ",CORES," \r\n"))
}else{
    CORES <- cpu_cores
    cat(paste0("===> INFO: Adding CPU cores (3): ",CORES," \r\n"))
}
max_cores_env <- suppressWarnings(as.numeric(Sys.getenv("PANDORA_MAX_CORES", "")))
if (!is.na(max_cores_env) && max_cores_env >= 1) {
    CORES <- min(CORES, as.integer(max_cores_env))
}

cat(paste0("===> INFO: Starting PANDORA analysis with ",CORES," CPU cores and ",maximum_memory," MB allocated \r\n"))

queue_start_time <- Sys.time()

# set up the parallel CPU processing
registerDoMC(CORES)

script.dir <- dirname(thisFileLocation())
sourceFile <- paste0(script.dir, "/PANDORA_DATA")

## Configuration variable to detect mode of processing
isStandAlone <- FALSE
if(!file.exists(sourceFile)){
    ## If there is no PANDORA_DATA configuration file it means we are running on stand alone machine
    cat(paste0("===> INFO: Cannot locate source server file, falling back to single server mode! \r\n"))
    isStandAlone <- TRUE
}

if(isStandAlone == FALSE){
    cat(paste0("===> INFO: CRON mode: server \r\n"))

    ## Check if some other R CRON process is already running and KILL it
    process_list <- is_process_running("cron_analysis")
    kill_process_pids(process_list)

    ## Main SERVER data, when machine is created this file is created as-well via cloud-int function
    ## This process is being made via PHP backend api, in php cron task
    ## To run it manually: php public/index.php backend/system/cron
    ## File location: server/backend/source/routes/system/cronJobs.php in createQueueServer function
    serverData <- paste(readLines(sourceFile), collapse=" ")
    serverData <- RCurl::base64Decode(serverData)
    serverData <- jsonlite::fromJSON(serverData)
}else{
    cat(paste0("===> INFO: CRON mode: stand-alone \r\n"))
    ## Get queues that needs processing
    serverData <- getProcessingEntries()
}

if(length(serverData) < 1){
    cat(paste0("===> INFO: Nothing to analyze! Could not detect any queue in database.\r\n"))
    quit()
}else{
    ## Important: when processing is done delete PID file otherwise cron.R will not run next time
    if(!file.exists(UPTIME_PID)){
        file.create(UPTIME_PID)
    }else{
        pid_info <- file.info(UPTIME_PID)
        pid_time_diff <- round(difftime(Sys.time(), pid_info$mtime, units="secs"), digits = 0)

        cat(paste0("===> ERROR: Found PID file ", UPTIME_PID, " Age: ", pid_time_diff," sec. Waiting for existing cron task to finish.\r\n"))

        ## Maybe time limit did not exceeded by some else killed our cron process and its not running anymore!?
        process_list <- is_process_running("cron_analysis")
        ## There are no process running delete PID file so cron can continue on next call
        if(length(process_list) == 0){
            cat(paste0("===> INFO: Deleting PID file, no CRON process is detected as running \r\n"))
            invisible(file.remove(UPTIME_PID))
            file.create(UPTIME_PID)
        }else{
            if(pid_time_diff > globalTimeLimit){
                cat(paste0("===> INFO: Deleting PID file since exceeded global time limit defined of ", globalTimeLimit ," sec \r\n"))
                if(file.exists(UPTIME_PID)){
                    invisible(file.remove(UPTIME_PID))
                }
                file.create(UPTIME_PID)
            }else{
                # Another live cron_analysis process is running; quit safely without deleting its PID or killing it
                cat(paste0("===> INFO: Quitting, found ", length(process_list), " running cron_analysis process(es) \r\n"))
                quit(save = "no", status = 0)
            }
        }
    }
}

## Dataset queue status: 3 Marked for processing 
queue_status <- 3
## At this stage status og the queue should be changed to 3 - Marked for processing
updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)

## If more than 1 server is started for specific dataset one must wait while 
## 1st one makes train and test partitions and save them into database, 
## so all other servers can use the same training and testing sets to process different algorithms
generateData <- function(serverData, failed_ids = integer(0), max_wait_retries = 120){
    wait_retries <- 0L
    repeat {
        ## 1st - Get JOB and its Info from database
        datasets <- db.apps.getCronJobQueue(serverData)

        if(length(datasets) < 1){
            cat(paste0("===> INFO: Nothing to analyze! No datasets found in database for queueID: ",serverData$queueID," \r\n"))
            if (file.exists(UPTIME_PID)) invisible(file.remove(UPTIME_PID))
            quit(save = "no", status = 0)
        }else{
            cat(paste0("===> INFO: generateData Found ",length(datasets)," resamples for queueID: ",serverData$queueID," \r\n"))
        }

        needs_reload <- FALSE
        ## Loop all datasets and make Train and Test Sets if initial server
        for (d in seq_along(datasets)) {
            rid <- as.integer(datasets[[d]]$resampleID)
            datasets[[d]]$status <- TRUE
            if (rid %in% failed_ids) {
                datasets[[d]]$status <- FALSE
                next()
            }
            if(is.null(datasets[[d]]$remotePathMain) || is.na(datasets[[d]]$remotePathMain)){
                cat(paste0("===> ERROR: remotePathMain missing for resampleID: ",rid,", removing it from processing..\r\n"))
                datasets[[d]]$status <- FALSE
                failed_ids <- unique(c(failed_ids, rid))
                next()
            }
            # Download and make sets
            if(serverData$internalServerID > 0 && (is.null(datasets[[d]]$remotePathTrain) || is.na(datasets[[d]]$remotePathTrain))){
                wait_retries <- wait_retries + 1L
                if (wait_retries > max_wait_retries) {
                    cat(paste0("===> ERROR: Timed out waiting for Train and Test data for resampleID: ", rid, "\r\n"))
                    datasets[[d]]$status <- FALSE
                    failed_ids <- unique(c(failed_ids, rid))
                    next()
                }
                cat(paste0("===> INFO: Waiting for Train and Test data to be generated for resampleID: ",rid,"! Retrying in 60sec (", wait_retries, "/", max_wait_retries, ")\r\n"))
                Sys.sleep(60)
                needs_reload <- TRUE
                break
            }
            if(serverData$internalServerID == 0 && (is.null(datasets[[d]]$remotePathTrain) || is.na(datasets[[d]]$remotePathTrain))){
                cat(paste0("===> INFO: Generating Train and Test data resampleID: ",rid,"  \r\n"))
                preProcessStatus <- tryCatch(
                    preProcessDataset(datasets[[d]]),
                    error = function(e) {
                        cat(paste0("===> ERROR: preProcessDataset threw error for resampleID ", rid, ": ", conditionMessage(e), "\r\n"))
                        updateDatabaseField("dataset_resamples", "status", 6, "id", rid)
                        appendDatabaseFiled("dataset_resamples", "error", conditionMessage(e), "id", rid)
                        FALSE
                    }
                )
                if(isFALSE(preProcessStatus)){
                    cat(paste0("===> ERROR: Cannot preProcess resample: ",rid,", removing it from processing..\r\n"))
                    datasets[[d]]$status <- FALSE
                    failed_ids <- unique(c(failed_ids, rid))
                    next()
                }else{
                    needs_reload <- TRUE
                    break
                }
            }else{
                cat(paste0("===> INFO: Train and Test sets are already generated for: ",rid,"! \r\n"))
            }
        }
        if (!needs_reload) {
            return(datasets)
        }
    }
}
## Get data and generate data partitions if necessarily
datasets <- generateData(serverData)

# Simple total/skipped metrics
total_datasets <- length(datasets)
skipped_datasets <- 0

if(total_datasets > 0){
    ## At this stage status of the queue should be changed to 4 - Processing
    queue_status <- 4
    updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
}

## Lets sort resample datasets by number of samples so we process one with more samples first
# datasets <- datasets[order(-as.numeric(datasets$samples_total)),]

## MAIN DATASET LOOP START
for (dataset in datasets) {

    if(dataset$status == FALSE){
        skipped_datasets = skipped_datasets + 1
        next()
    }
    ## make garbage collection to take place
    gc()

    resample_time_start <- Sys.time()
    JOB_DIR <- initilizeDatasetDirectory(dataset)
    ## Development overwrite
    ## sink(paste0(JOB_DIR,"/logs/output.txt"))
    cat(paste0("+++> INFO: Started resampleID: ",dataset$resampleID," outcome: ",dataset$outcome," at: ", resample_time_start," Local-path: ",JOB_DIR," <+++\r\n"))

    ## Mark re-sample in database that is currently processing
    updateDatabaseField("dataset_resamples", "status", 4, "id", dataset$resampleID)

    data = list(training = "",testing = "")
    outcome_and_classes <- c(dataset$outcome, dataset$classes)

    filePathTraining <- downloadDataset(dataset$remotePathTrain)
    filePathTesting <- downloadDataset(dataset$remotePathTest)

    if(isFALSE(filePathTraining) || is.na(filePathTraining) || isFALSE(filePathTesting) || is.na(filePathTesting)){
        message <- paste0(
            "===> ERROR: SKIPPING Dataset processing cannot locate downloaded Training or Testing files \r\n",
            "===> ERROR: SKIPPING INFO: remotePathTrain: ", dataset$remotePathTrain, " filePathTraining: ", filePathTraining, "\r\n",
            "===> ERROR: SKIPPING INFO: remotePathTest: ", dataset$remotePathTest, " filePathTesting: ", filePathTesting, "\r\n"
        )
        cat(message)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
        skipped_datasets <- skipped_datasets + 1
        next()
    }

    ## Align minimum testing partition size with PHP DatasetCalculations::validateSampleSize (>= 5)
    n_test_samples <- suppressWarnings(as.numeric(dataset$samples_testing))
    if (is.null(dataset$samples_testing) || length(n_test_samples) != 1 || is.na(n_test_samples) || n_test_samples < 5) {
        message <- paste0("===> ERROR: SKIPPING Cannot make predictions on the model, not enough samples in test set (>=5 required), samples_testing: ",dataset$samples_testing," \r\n")
        cat(message)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
        skipped_datasets <- skipped_datasets + 1
        next()
    } else if (n_test_samples < 10) {
        cat(paste0("===> WARNING: Small test set (samples_testing = ", n_test_samples, " < 10); test performance metrics may have high variance.\r\n"))
    }

    cat(paste0("===> INFO: Reading datasets: Training: ",dataset$remotePathTrain," Testing: ",dataset$remotePathTest," \n"))

    data$training <- loadDataFromFileSystem(filePathTraining, retype = FALSE)
    data$testing <- loadDataFromFileSystem(filePathTesting, retype = FALSE)

    outcome_mapping <- getDatasetResamplesMappings(dataset$queueID, dataset$resampleID, dataset$outcome)
    
    ## Coerce data to a standard data.frame
    data$training <- base::as.data.frame(data$training)
    data$testing <- base::as.data.frame(data$testing)

    ## Strictly keep ONLY selected predictor features and outcome column (never leak dataset$classes metadata, even with PCA/ICA!)
    keep_cols <- intersect(c(dataset$features, dataset$outcome), intersect(base::names(data$training), base::names(data$testing)))
    data$training <- data$training[, keep_cols, drop = FALSE]
    data$testing <- data$testing[, keep_cols, drop = FALSE]

    ## Ensure predictor columns are numeric and drop predictors that are 100% NA in training split (fitted on training only)
    pred_cols <- setdiff(keep_cols, dataset$outcome)
    if (length(pred_cols) > 0) {
        data$training[pred_cols] <- lapply(data$training[, pred_cols, drop = FALSE], function(x) if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x))))
        data$testing[pred_cols] <- lapply(data$testing[, pred_cols, drop = FALSE], function(x) if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x))))

        all_na_train <- pred_cols[vapply(data$training[, pred_cols, drop = FALSE], function(x) all(is.na(x)), logical(1))]
        if (length(all_na_train) > 0) {
            cat(paste0("===> WARNING: Dropping ", length(all_na_train), " all-NA training predictor column(s): ", paste(all_na_train, collapse = ","), "\r\n"))
            remain_cols <- setdiff(names(data$training), all_na_train)
            data$training <- data$training[, remain_cols, drop = FALSE]
            data$testing <- data$testing[, remain_cols, drop = FALSE]
        }
    }

    if (ncol(data$training) < 2) {
        message <- "===> ERROR: SKIPPING No valid predictor columns remain after filtering all-NA training columns.\r\n"
        cat(message)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
        skipped_datasets <- skipped_datasets + 1
        next()
    }

    modelData = list(training = data$training, testing = data$testing)
    cat(paste0("===> INFO: Setting factors for datasets on: ",dataset$outcome," column. \n"))

    ## Establish identical factor levels for training and testing outcome columns (prevents level mismatch errors)
    ## Specify library ("base") since some other libraries overwrite as.factor functions like h2o
    train_levels <- if (!is.null(outcome_mapping) && nrow(outcome_mapping) > 0) {
        sort(unique(as.character(outcome_mapping$class_remapped)))
    } else {
        sort(unique(as.character(modelData$training[[dataset$outcome]])))
    }
    modelData$training[[dataset$outcome]] <- base::factor(
        as.character(modelData$training[[dataset$outcome]]), levels = train_levels
    )
    modelData$testing[[dataset$outcome]] <- base::factor(
        as.character(modelData$testing[[dataset$outcome]]), levels = train_levels
    )
    
    ## User selected methods
    models_to_process <- dataset$packages$internal_id

    ## list of models that are completely unsupported
    models_restrict <- c("null", "mxnet")
    core_protected_packages <- c(
        "base", "stats", "utils", "methods", "graphics", "grDevices", "datasets",
        "caret", "dplyr", "ggplot2", "doMC", "foreach", "iterators", "parallel",
        "lattice", "DBI", "pool", "RMySQL", "pROC", "PRROC", "pacman", "config",
        "urltools", "data.table", "jsonlite", "tibble", "tidyr", "reshape2",
        "digest", "stringr", "rlang", "R.utils", "RCurl", "mime"
    )
    loaded_libraries_for_model <- c()
    queue_deleted <- FALSE

    cat(paste0("===> INFO: Starting to process models for the resample \n"))
    ## Loop all user selected methods and make models
    for (model in rev(models_to_process)) {
        ## Checks if user requested to stop current running task
        if(isStandAlone == TRUE){
            stop_flag_file <- paste0("/tmp/stop_cron_analysis_", serverData$queueID)
            if(file.exists(stop_flag_file)){ 
                cat(paste0("======> INFO: Stopping current running task (stop flag detected) \r\n"))
                ## At this stage status of the queue should be changed to 7 - User paused
                queue_status <- 7
                updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
                invisible(file.remove(stop_flag_file))

                cat(paste0("======> INFO: Deleting UPTIME_PID file and exiting \r\n"))
                if (file.exists(UPTIME_PID)) invisible(file.remove(UPTIME_PID))
                quit(save = "no", status = 0)
            }
        }
        ## Used when saving model to models DB table to set training_time value
        model_time_start <- Sys.time()
        error_models <- c()
        trainModel <- NULL

        model_details <- dataset$packages[dataset$packages$internal_id %in% model,]
        ## Set timeout from database (user selected in Start Analysis) - used for model training
        if(is.null(dataset[["modelProcessingTimeLimit"]])){
            print(dataset)
            model_details$process_timeout <- 500
        }else{
            model_details$process_timeout <- as.numeric(dataset$modelProcessingTimeLimit)
        }
        cat(paste0("===> INFO: Setting model processing timeout limit to: ",model_details$process_timeout," seconds \r\n"))

        model_details$model_specific_args <- NULL
        ## Interface can be formula or matrix
        model_details$interface <- "matrix"
        ## Does models supports probabilities
        model_details$prob <- TRUE

        ## TODO add this in database!
        if(model %in% c("qrnn", "penalized", "pcaNNet", "nnet", "multinom", "avNNet")){
            model_details$model_specific_args <- list(trace=FALSE)

        }else if(model %in% c("lmStepAIC", "glmStepAIC")){
            model_details$model_specific_args <- list(trace=0)

        }else if(model %in% c("sda", "rfRules", "plsRglm", "mxnet", "hda", "deepboost", "brnn", "binda", "bartMachine", "avMxnet", "ORFsvm", "ORFridge", "ORFpls", "ORFlog", "gbm")){
            model_details$model_specific_args <- list(verbose=FALSE)

        }else if(model %in% c("mlpKerasDropoutCost", "mlpKerasDropout", "mlpKerasDecayCost", "mlpKerasDecay")){
            model_details$model_specific_args <- list(verbose=0)

        }else if(model %in% c("stepLDA", "stepQDA")){
            model_details$model_specific_args <- list(output=FALSE)
        }

        if(model %in% models_restrict){
            cat(paste0("===> WARNING: RESTRICTED. Skipping model: ",model," \r\n"))
            next()
        }

        if(ghost_process == TRUE){
            cat(paste0("===> INFO: Ghost process detected, skipping model: ",model," \r\n"))
            next()
        }

        cat(paste0("===> INFO: STARTING Model: ",paste0(model_details$internal_id, " " ,model_details$id," S: ",dataset$samples_total," F: ",ncol(modelData$training) - 1L)," analysis at: ",model_time_start,"\r\n"))
        model_info_list <- caret::getModelInfo(model = model_details$internal_id, regex = FALSE)
        if (is.null(model_info_list) || length(model_info_list) == 0 || is.null(model_info_list[[1]])) {
            cat(paste0("===> ERROR: SKIPPING Unknown caret model: ", model_details$internal_id, "\r\n"))
            next()
        }
        model_info <- model_info_list[[1]]
        is_loaded <- TRUE
        failed_package <- NULL
        
        problemType <- "classification"
        ## Don t process regression...
        if("Classification" %!in% model_info$type){
            problemType <- "regression"
        }
        ## Does model support probabilities
        if(is.null(model_info$prob) || !is.function(model_info$prob)){
            model_details$prob <- FALSE
        }
        ## Use formula interface for regression problems
        if(problemType == "regression"){
            model_details$interface <- "formula"
        }

        ## Check if specific model for current feature set is already processed
        model_processed <- db.apps.checkIfModelProcessed(dataset$resampleID, model_details$id)
        if(model_processed == TRUE){
            cat(paste0("===> INFO: SKIPPING Model is already processed. Model: ", model_details$internal_id, "\r\n"))
            next()
        }
        ## Check if Queue Task still exists (if user deleted a queue while processing was running stop immediately)
        queue_exsist <- db.apps.checkIfQueueExsist(serverData$queueID)
        if(queue_exsist == FALSE){
            cat(paste0("===> INFO: Queue not found in database. Stopping model processing\r\n"))
            queue_deleted <- TRUE
            break()
        }
        
        ### Remove previously loaded model-specific libraries (never detach core framework packages)
        if(length(loaded_libraries_for_model) > 0){
            detachable <- setdiff(unique(loaded_libraries_for_model), core_protected_packages)
            if (length(detachable) > 0) {
                cat(paste0("===> INFO: Unloading packages of previous model: ", paste(detachable, collapse = ","), " \r\n"))
                for (prev_package in detachable) {
                    try(detach_package(prev_package, character.only = TRUE), silent = TRUE)
                }
            }
            loaded_libraries_for_model <- c()
        }
        if(!is.null(model_info$library)){
            ## Try to load ALL required model libraries; if ANY fails, mark is_loaded <- FALSE
            for (package in unique(c(model_info$library))) {
                if(package %!in% (.packages())){
                    cat(paste0("===> WARNING: Package is not loaded: ",package," - trying to load it \r\n"))

                    if (!require(package, character.only=TRUE, quietly=TRUE, warn.conflicts=FALSE)) {
                        cat(paste0("===> ERROR: Package not found: ",package," trying to install it:\r\n"))
                        github_path <- paste0("cran/", package)
                        url_ok <- isTRUE(tryCatch(RCurl::url.exists(paste0("https://github.com/", github_path)), error = function(e) FALSE))
                        if(url_ok){
                            installed_ok <- isTRUE(tryCatch(p_load_gh(c(github_path), install = TRUE, update = FALSE, dependencies = TRUE), error = function(e) FALSE))
                            if(!installed_ok){
                                cat(paste0("===> ERROR: Package : ",package," could not be installed from github \r\n"))
                                is_loaded <- FALSE
                                failed_package <- package
                                break()
                            }else{
                                cat(paste0("===> SUCCESS: Package is successfully loaded: ",package," \r\n"))
                                if (package %!in% core_protected_packages) {
                                    loaded_libraries_for_model <- c(loaded_libraries_for_model, package)
                                }
                            }
                        }else{
                            cat(paste0("===> ERROR: Package : ",github_path," not found on github \r\n"))
                            is_loaded <- FALSE
                            failed_package <- package
                            break()
                        }

                    }else{
                        cat(paste0("===> SUCCESS: Package is successfully loaded: ",package," \r\n"))
                        if (package %!in% core_protected_packages) {
                            loaded_libraries_for_model <- c(loaded_libraries_for_model, package)
                        }
                    }
                }
            }
        }

        if(isFALSE(is_loaded)){
            cat(paste0("===> ERROR: SKIPPING Package libraries could not be loaded, skipping: ", failed_package, " \r\n"))
            next()
        }
        cat(paste0("===> INFO: Model Training Start: ",model_details$internal_id," Interface: ",model_details$interface," problemType: ",problemType," <=== \r\n"))

        ## Pass dataset$preProcess directly into caret::train() so preprocessing is fitted inside every CV fold (zero leakage)
        trainModel <- caretTrainModel(modelData$training, model_details, problemType, dataset$outcome, dataset$preProcess, dataset$resampleID, JOB_DIR)

        ## Define results variables
        trainingVariableImportance <- NULL
        predictionObject <- NULL
        predictionProcessed <- NULL
        AUROC <- NULL
        prAUC <- NULL

        predictionPostResample <- NULL
        predictionConfusionMatrix <- NULL

        if(trainModel$status == TRUE){
            cat(paste0("===> INFO: Calculating variable importance for model: ",model," \r\n"))
            trainingVariableImportance <- prepareVariableImportance(trainModel$data, outcome_mapping)
            if (is.null(trainingVariableImportance)) {
                # Non-fatal: some valid models lack built-in varImp; do not fail the entire model
                cat(paste0("===> WARNING: Variable importance unavailable for model: ", model, " (continuing)\r\n"))
            }
        }else{
            error_models <- c(error_models, trainModel$data)
        }
        if(trainModel$status == TRUE){
            cat(paste0("===> INFO: Training of ",model," finished at ", Sys.time(),". Starting with predictions \r\n"))
            ## Test prediction with prediction dataset on our newly trained model
            predictionObject <- caretPredict(trainModel$data, modelData$testing, dataset$outcome, model_details)

            cat(paste0("===> INFO: Predictions of ",model," finished. Prediction TYPE: ",predictionObject$type," Interface: ",model_details$interface," \r\n"))

            ## Go to following step only if predictions are successful
            if (predictionObject$status == TRUE) {
                predictionProcessed <- NULL
                valuesProcessedCheck <- TRUE
                
                ## Handling predictions based on the type
                if(predictionObject$type == "prob"){
                    outcomes <- colnames(predictionObject$predictions)
                    if(!all(outcome_mapping$class_remapped %in% outcomes)){
                        cat("===> ERROR: Not all outcomes found in predictions.\r\n")

                        error_models <- c(error_models, paste0("===> ERROR: Not all outcomes found in predictions: ", paste(outcomes, collapse = ",")))

                        valuesProcessedCheck <- FALSE
                    }

                    if(valuesProcessedCheck){
                        ## Multi-class handling with highest probability (guards all-NA rows cleanly)
                        prob_mat <- predictionObject$predictions[, as.character(outcome_mapping$class_remapped), drop = FALSE]
                        predictionsTmpCutOff <- apply(prob_mat, 1, function(x) {
                            if (all(is.na(x))) NA_character_ else names(x)[which.max(x)]
                        })
                        predictionProcessed <- factor(predictionsTmpCutOff, levels = train_levels)
                    }
                } else if(predictionObject$type == "raw"){
                    if (problemType == "classification") {
                        predictionProcessed <- factor(as.character(predictionObject$predictions), levels = train_levels)
                    } else {
                        predictionProcessed <- predictionObject$predictions
                    }
                }


                if(!is.null(predictionProcessed)){

                    cat(paste0("===> INFO: Trying to calculate confusionMatrix \r\n"))
                    ## Calculate confusion matrix
                    predConfusionMatrix <- getConfusionMatrix(predictionProcessed, modelData$testing[[dataset$outcome]], model_details)
                    
                    if(predConfusionMatrix$status == TRUE){
                        predictionConfusionMatrix <- predConfusionMatrix$data
                    }else{
                        cat(paste0("===> ERROR: Cannot calculate confusion matrix: ",predConfusionMatrix$data," \r\n"))
                        error_models <- c(error_models, paste0("===> ERROR: Cannot calculate confusion matrix: ",predConfusionMatrix$data," \r\n"))
                    }
                    
                    if(predictionObject$type == "prob" && !is.null(predictionObject$predictions)){
                        cat(paste0("===> INFO: Calculating AUROC \r\n"))
                        # Initialize an empty list to store results
                        AUROC <- list()

                        # Determine if it's a binary or multi-class classification
                        num_classes <- nlevels(modelData$testing[[dataset$outcome]])
                        cat(paste0("===> INFO: Number of classes: ", num_classes, "\r\n"))

                        # Calculate individual class AUCs
                        for(class in levels(modelData$testing[[dataset$outcome]])) {
                            if(class %in% colnames(predictionObject$predictions)) {

                                cat(paste0("===> INFO: Compute AUC for: ",class, "\r\n"))

                                result <- compute_auc_for_class(class, predictionObject$predictions, modelData$testing[[dataset$outcome]])
                                if (result$status) {
                                    AUROC[[class]] <- result$data
                                } else {
                                    cat(paste0("===> ERROR computing AUC for class", class, ": ", result$message, "\r\n"))
                                    error_models <- c(error_models, paste0("===> ERROR computing AUC for class", class, ": ", result$message, "\n"))
                                }
                            } else {
                                cat(paste0("===> WARNING: Class ", class, " not found in predictions.\r\n"))
                            }
                        }
                        
                        if (num_classes > 2) {
                            cat(paste0("===> INFO: Compute Multi-class  AUC\r\n"))
                            multiclass_result <- compute_multiclass_auc(modelData$testing[[dataset$outcome]], predictionObject$predictions)
                            if (multiclass_result$status) {
                                AUROC$Multiclass <- multiclass_result$data
                            } else {
                                cat(paste0("===> ERROR computing multi-class AUC: ", multiclass_result$message, "\r\n"))
                                error_models <- c(error_models, paste0("===> ERROR computing multi-class AUC: ", multiclass_result$message, "\n"))
                            }
                         }

                        # Calculate PrAUC for probability-based predictions
                        predPrAUC <- getPrAUC(predictionObject$predictions, modelData$testing[[dataset$outcome]], dataset, outcome_mapping, model_details)
                        
                        if(predPrAUC$status == TRUE) {
                            cat("===> PrAUC calculated successfully.\r\n")
                            prAUC <- predPrAUC$data
                        } else {
                            cat(paste0("===> ERROR: Cannot calculate PrAUC: ", predPrAUC$data, "\r\n"))
                            error_models <- c(error_models, "Cannot calculate PrAUC")
                        }

                    }else if(predictionObject$type == "raw" && !is.null(predictionObject$predictions)){
                        cat(paste0("===> INFO: Calculating raw predictions - getPostResample \r\n"))
                        ## Calculates performance across resamples
                        ## Given two numeric vectors of data, the mean squared error and R-squared are calculated. For two factors, the overall agreement rate and Kappa are determined.
                        predPostResample <- getPostResample(predictionObject$predictions, modelData$testing[,dataset$outcome], model_details)
                        if(predPostResample$status == TRUE){
                            predictionPostResample <- predPostResample$data
                        }else{
                            cat(paste0("===> ERROR: Cannot calculate getPostResample \r\n"))
                            error_models <- c(error_models, "Cannot calculate getPostResample")
                        }
                    }else{
                        error_models <- c(error_models, paste0("Skipping AUC and potResample calculations. Type: ", predictionObject$type))
                    }
                }else{
                    error_models <- c(error_models, "Cannot calculate prediction probabilities")
                }
            }else{ ## Predict status check
                error_models <- c(error_models, "Cannot make predictions on the trained model")
            }
        } ## Model FAILED check

        ## If we are here we must have something
        # 1. everything is okay length(error_models) == 0
        # 2. something failed length(error_models) > 0

        ## Refresh the list of exist performance variables from database
        performanceVariables <- getAllPerformanceVariables()

        ## Load dplyr since some packages overwrite it
        p_load(dplyr)
        ## Save failed model so we don't process it again
        methodDetails <- db.apps.pandora.saveMethodAnalysisData(
                                                                dataset$resampleID, 
                                                                trainModel,
                                                                predictionConfusionMatrix,
                                                                model_details,
                                                                performanceVariables,
                                                                prAUC,
                                                                AUROC,
                                                                predictionPostResample,
                                                                outcome_mapping,
                                                                error_models,
                                                                model_time_start
                                                            )


        if(trainModel$status == TRUE){
            if(!is.null(trainingVariableImportance)){
                db.apps.pandora.saveVariableImportance(
                    trainingVariableImportance,
                    methodDetails$modelID
                )
            }
            ## All in one object for user to download
            pandoraData <- list(
                ## General processing info
                info = list(
                    resampleID = dataset$resampleID,
                    problemType = problemType,
                    ## Lets put this here just because convenience
                    data = modelData,
                    ## String name of outcome column
                    outcome = dataset$outcome,
                    ## Mapping for outcome classes
                    outcome_mapping = outcome_mapping,
                    model_details = model_details,
                    db_method_details = methodDetails,
                    ## Data from getProcessingEntries()
                    dataset_queue_options = serverData$selectedOptions
                ),
                ## Model FIT
                training = list(
                    raw = trainModel,
                    varImportance = trainingVariableImportance
                ),
                ## Predictions
                predictions = list(
                    raw = predictionObject,
                    processed = predictionProcessed,
                    prAUC = prAUC, 
                    AUROC = AUROC, 
                    postResample = predictionPostResample,
                    confusionMatrix = predictionConfusionMatrix
                )
            )
            saveDataPaths = list(path_initial = "", renamed_path = "", gzipped_path = "", file_path = "")
            ## JOB_DIR is temporarily directory on our local file-system
            saveDataPaths$path_initial <- paste0(JOB_DIR,"/models/modelID_",model_details$internal_id,"_", methodDetails$modelID, ".RData")
            ## Save data in .RData since write_feather supports only data-frames
            save(pandoraData, file = saveDataPaths$path_initial)
            path_details = compressPath(saveDataPaths$path_initial)
            
            saveDataPaths$renamed_path = path_details$renamed_path
            saveDataPaths$gzipped_path = path_details$gzipped_path

            saveDataPaths$file_path = uploadFile(dataset$userID, saveDataPaths$gzipped_path, paste0("analysis/",serverData$queueID,"/",dataset$resampleID,"/models"))
            file_id <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)

            if(!is.null(file_id)){
                updateDatabaseField("models", "ufid", file_id, "id", methodDetails$modelID)    
            }else{
                updateDatabaseField("models", "status", 0, "id", methodDetails$modelID)
                message <- paste0("Error saving model information file")
                appendDatabaseFiled("models", "error", message, "id", methodDetails$modelID)

                error_models <- c(error_models, message)
            }
            
            if(file.exists(saveDataPaths$gzipped_path)){ file.remove(saveDataPaths$gzipped_path) }
            if(file.exists(saveDataPaths$renamed_path)){ file.remove(saveDataPaths$renamed_path) }
        }

        if(length(error_models) > 0){
            cat(paste0("===> ERROR: Training of ",model," failed with ",length(error_models)," following errors: \r\n"))
            cat(paste0("===>        ", paste(error_models, collapse = " | "), "\r\n"))
            ## Clear all processes that are in "hang" state from that method
            ## process_list <- is_process_running("cron_analysis")
            ## https://rdrr.io/cran/fscaret/src/R/timeout.R
        }

        # rm(trainModel)
    } ## END caret model/algorithm loop

    if (isTRUE(queue_deleted)) {
        cat(paste0("===> INFO: Queue ", serverData$queueID, " deleted; breaking out of resample loop.\r\n"))
        break()
    }

    cat(paste0("===> INFO: Processing of resample ID: ",dataset$resampleID," END \r\n"))

    resample_total_time <- calculateTimeDifference(resample_time_start, unit = "ms")
    incrementDatabaseFiled("dataset_resamples", "processing_time", resample_total_time, "id", dataset$resampleID)
    ## 5 - Finished Success
    updateDatabaseField("dataset_resamples", "status", 5, "id", dataset$resampleID)

} ## MAIN RESAMPLE DATASET LOOP END

queue_total_time <- calculateTimeDifference(queue_start_time, unit = "ms")
incrementDatabaseFiled("dataset_queue", "processing_time", queue_total_time, "id", serverData$queueID)

## If we skipped all resamples mark queue as failed
if(skipped_datasets >= total_datasets){
    queue_status <- 6 # Finished - Errors
}else{
    queue_status <- 5 # Finished - Success
}

updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)

cat(paste0("======> INFO: PROCESSING END (",queue_total_time," ms)  \r\n"))

## Remove PID file
if(file.exists(UPTIME_PID)){
    cat(paste0("======> INFO: Deleting UPTIME_PID file \r\n"))
    invisible(file.remove(UPTIME_PID))
}

## Make sure there aren't any cron_analysis child processes from parallel:: package_version still running
process_list <- is_process_running("cron_analysis")
## If there are process still running
if(length(process_list) > 0){
    cat(paste0("===> INFO: Found abandoned process at end of analysis \r\n"))
    # kill $(ps aux | grep 'cron_analysis' | awk '{print $2}') 
    kill_process_pids(process_list)
}

cat(paste0("======> DONE \r\n"))
