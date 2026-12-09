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
    setwd(working_dir)
}

source("server/includes/header.R")
source("cron/functions/database.R")
source("cron/functions/helpers.R")

close_cron_pool_and_quit <- function(status = 0L) {
    if (exists("databasePool", inherits = TRUE)) {
        try(pool::poolClose(base::get("databasePool", inherits = TRUE)), silent = TRUE)
    }
    quit(save = "no", status = status)
}

script.dir <- dirname(thisFileLocation())
sourceFile <- paste0(script.dir, "/PANDORA_DATA")

## Configuration variable to detect mode of processing
isStandAlone <- !file.exists(sourceFile)

if (isStandAlone == FALSE) {
    ## Check if some other R CRON process is already running and KILL it
    process_list <- is_process_running("cron_analysis")
    kill_process_pids(process_list)

    ## Main SERVER data, when machine is created this file is created as-well via cloud-int function
    serverData <- paste(readLines(sourceFile), collapse = " ")
    serverData <- RCurl::base64Decode(serverData)
    serverData <- jsonlite::fromJSON(serverData)
} else {
    ## Get queues that need processing (silent early exit on idle 60s tick)
    serverData <- getProcessingEntries()
}

if (length(serverData) < 1) {
    close_cron_pool_and_quit(0L)
}

cat(paste0("======> SIMON CRON: Processing queueID: ", serverData$queueID, " <======\r\n"))

# for parallel CPU processing (loaded only when an active queue exists)
p_load(doMC)
p_load(caret)
p_load(ggplot2)
p_load(dplyr)

source("cron/functions/resampleHelpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/preProcessDataset.R")
source("cron/functions/survivalModels.R")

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
}else{
    CORES <- cpu_cores
}
max_cores_env <- suppressWarnings(as.numeric(Sys.getenv("PANDORA_MAX_CORES", "")))
if (!is.na(max_cores_env) && max_cores_env >= 1) {
    CORES <- min(CORES, as.integer(max_cores_env))
}

cat(paste0("===> INFO: Starting PANDORA analysis with ",CORES," CPU cores and ",maximum_memory," MB allocated \r\n"))

queue_start_time <- Sys.time()

# set up the parallel CPU processing
registerDoMC(CORES)

## Important: when processing is done delete PID file otherwise cron.R will not run next time
if(!file.exists(UPTIME_PID)){
    file.create(UPTIME_PID)
}else{
    pid_info <- file.info(UPTIME_PID)
    pid_time_diff <- round(difftime(Sys.time(), pid_info$mtime, units="secs"), digits = 0)

    cat(paste0("===> WARN: Found PID file Age: ", pid_time_diff," sec. Checking running cron_analysis process.\r\n"))

    ## Maybe time limit did not exceeded by some else killed our cron process and its not running anymore!?
    process_list <- is_process_running("cron_analysis")
    ## There are no process running delete PID file so cron can continue on next call
    if(length(process_list) == 0){
        cat(paste0("===> INFO: Deleting stale PID file, no CRON process is detected as running \r\n"))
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
            close_cron_pool_and_quit(0L)
        }
    }
}

queue_uid <- suppressWarnings(as.integer(serverData$uid)[1L])
if (is.na(queue_uid) || queue_uid <= 0L) {
    q_meta <- tryCatch(
        dbGetQuery(databasePool, sqlInterpolate(databasePool, "SELECT uid, name FROM dataset_queue WHERE id = ?qid LIMIT 1;", qid = as.integer(serverData$queueID))),
        error = function(e) NULL
    )
    if (!is.null(q_meta) && nrow(q_meta) > 0L) {
        queue_uid <- as.integer(q_meta$uid[1L])
        if (is.null(serverData$queueName) || !nzchar(as.character(serverData$queueName))) {
            serverData$queueName <- as.character(q_meta$name[1L])
        }
    }
}
queue_title <- if (!is.null(serverData$queueName) && nzchar(as.character(serverData$queueName)[1L])) as.character(serverData$queueName)[1L] else paste0("Task #", serverData$queueID)
queue_mode_label <- if (!is.null(serverData$selectedOptions$outcomeMode)) as.character(serverData$selectedOptions$outcomeMode)[1L] else "classification"
pandora_log_user(
    uid = queue_uid,
    channel = "simon",
    level = "INFO",
    scope = paste0("Queue #", serverData$queueID),
    event = "simon.worker.start",
    message = sprintf(
        "SIMON worker started Task #%s \"%s\" - %s mode, %d algorithm(s), %d CPU core(s)",
        as.character(serverData$queueID),
        queue_title,
        tools::toTitleCase(queue_mode_label),
        length(unlist(serverData$packages)),
        as.integer(CORES)
    ),
    meta = list(queueID = as.integer(serverData$queueID))
)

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
            close_cron_pool_and_quit(0L)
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
                pp_t0 <- proc.time()[["elapsed"]]
                preProcessStatus <- tryCatch(
                    preProcessDataset(datasets[[d]]),
                    error = function(e) {
                        cat(paste0("===> ERROR: preProcessDataset threw error for resampleID ", rid, ": ", conditionMessage(e), "\r\n"))
                        updateDatabaseField("dataset_resamples", "status", 6, "id", rid)
                        appendDatabaseFiled("dataset_resamples", "error", conditionMessage(e), "id", rid)
                        pandora_log_user(
                            uid = datasets[[d]]$userID,
                            channel = "simon",
                            level = "ERROR",
                            scope = paste0("Queue #", serverData$queueID, " / Split #", rid),
                            event = "simon.split.error",
                            message = paste0("Failed to partition/preprocess Split #", rid, ": ", conditionMessage(e)),
                            duration_ms = round((proc.time()[["elapsed"]] - pp_t0) * 1000),
                            meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(rid))
                        )
                        FALSE
                    }
                )
                if(isFALSE(preProcessStatus)){
                    cat(paste0("===> ERROR: Cannot preProcess resample: ",rid,", removing it from processing..\r\n"))
                    datasets[[d]]$status <- FALSE
                    failed_ids <- unique(c(failed_ids, rid))
                    next()
                }else{
                    pandora_log_user(
                        uid = datasets[[d]]$userID,
                        channel = "simon",
                        level = "INFO",
                        scope = paste0("Queue #", serverData$queueID, " / Split #", rid),
                        event = "simon.split.partitioned",
                        message = sprintf(
                            "Created leak-free train/test partitions for Split #%d%s",
                            as.integer(rid),
                            if (identical(as.integer(datasets[[d]]$resampleDataSource), 0L)) " (+ Recursive Feature Elimination)" else if (identical(as.integer(datasets[[d]]$resampleDataSource), 3L)) " [Permuted Null]" else ""
                        ),
                        duration_ms = round((proc.time()[["elapsed"]] - pp_t0) * 1000),
                        meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(rid))
                    )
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

    is_regression <- identical(dataset$outcomeMode, "regression") || identical(suppressWarnings(as.integer(dataset$problemType %||% 1L)), 2L)
    is_survival <- identical(dataset$outcomeMode, "survival") || identical(suppressWarnings(as.integer(dataset$problemType %||% 1L)), 4L)

    ## Extract donor/group vector BEFORE subsetting predictor columns, and verify zero leakage across splits
    train_groups <- NULL
    if (!is.null(dataset$groupColumn) && is.character(dataset$groupColumn) && length(dataset$groupColumn) == 1L && nzchar(dataset$groupColumn)) {
        if ((dataset$groupColumn %in% base::names(data$training)) && (dataset$groupColumn %in% base::names(data$testing))) {
            train_groups <- as.character(data$training[[dataset$groupColumn]])
            test_groups <- as.character(data$testing[[dataset$groupColumn]])
            if (length(intersect(train_groups, test_groups)) > 0L) {
                message <- "===> ERROR: Donor/group overlap detected between training and testing splits.\r\n"
                cat(message)
                updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
                appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
                skipped_datasets <- skipped_datasets + 1
                next()
            }
        } else if (dataset$groupColumn %in% base::names(data$training)) {
            train_groups <- as.character(data$training[[dataset$groupColumn]])
        }
    }

    ## Strictly exclude outcome, groupColumn, and survivalTime from model predictors
    model_features <- setdiff(as.character(dataset$features), c(dataset$outcome, dataset$groupColumn, dataset$survivalTime))
    keep_cols <- intersect(
        c(model_features, dataset$outcome, if (is_survival) dataset$survivalTime else NULL),
        intersect(base::names(data$training), base::names(data$testing))
    )
    data$training <- data$training[, keep_cols, drop = FALSE]
    data$testing <- data$testing[, keep_cols, drop = FALSE]

    ## Ensure predictor columns are numeric and drop predictors that are 100% NA in training split (fitted on training only)
    pred_cols <- setdiff(keep_cols, c(dataset$outcome, dataset$survivalTime, dataset$groupColumn))
    if (length(pred_cols) > 0) {
        data$training[pred_cols] <- lapply(data$training[, pred_cols, drop = FALSE], function(x) if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x))))
        data$testing[pred_cols] <- lapply(data$testing[, pred_cols, drop = FALSE], function(x) if (is.numeric(x)) x else suppressWarnings(as.numeric(as.character(x))))

        all_na_train <- pred_cols[vapply(data$training[, pred_cols, drop = FALSE], function(x) all(is.na(x)), logical(1))]
        if (length(all_na_train) > 0) {
            cat(paste0("===> WARNING: Dropping ", length(all_na_train), " all-NA training predictor column(s): ", paste(all_na_train, collapse = ","), "\r\n"))
            remain_cols <- setdiff(names(data$training), all_na_train)
            data$training <- data$training[, remain_cols, drop = FALSE]
            data$testing <- data$testing[, remain_cols, drop = FALSE]
            pred_cols <- setdiff(pred_cols, all_na_train)
        }
    }

    if (length(pred_cols) < 1L) {
        message <- "===> ERROR: SKIPPING No valid predictor columns remain after filtering all-NA training columns.\r\n"
        cat(message)
        updateDatabaseField("dataset_resamples", "status", 6, "id", dataset$resampleID)
        appendDatabaseFiled("dataset_resamples", "error", message, "id", dataset$resampleID)
        skipped_datasets <- skipped_datasets + 1
        next()
    }

    modelData = list(training = data$training, testing = data$testing)
    train_levels <- NULL

    if (is_regression) {
        cat(paste0("===> INFO: Formatting continuous regression numeric outcome: ", dataset$outcome, "\n"))
        modelData$training[[dataset$outcome]] <- suppressWarnings(as.numeric(as.character(modelData$training[[dataset$outcome]])))
        modelData$testing[[dataset$outcome]] <- suppressWarnings(as.numeric(as.character(modelData$testing[[dataset$outcome]])))
    } else if (is_survival) {
        cat(paste0("===> INFO: Formatting survival event (", dataset$outcome, ") and time (", dataset$survivalTime, ")\n"))
        modelData$training[[dataset$outcome]] <- as.integer(suppressWarnings(as.numeric(as.character(modelData$training[[dataset$outcome]]))))
        modelData$testing[[dataset$outcome]] <- as.integer(suppressWarnings(as.numeric(as.character(modelData$testing[[dataset$outcome]]))))
        modelData$training[[dataset$survivalTime]] <- suppressWarnings(as.numeric(as.character(modelData$training[[dataset$survivalTime]])))
        modelData$testing[[dataset$survivalTime]] <- suppressWarnings(as.numeric(as.character(modelData$testing[[dataset$survivalTime]])))
    } else {
        cat(paste0("===> INFO: Setting factors for datasets on: ",dataset$outcome," column. \n"))
        ## Establish identical factor levels for training and testing outcome columns (prevents level mismatch errors)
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
    }

    ## User selected methods
    models_to_process <- dataset$packages$internal_id

    ds_tag <- if (identical(as.integer(dataset$resampleDataSource), 3L)) {
        "Permuted Null"
    } else if (!is.null(dataset$parentResampleID) && !is.na(dataset$parentResampleID) && as.integer(dataset$parentResampleID) > 0L) {
        "RFE Selected"
    } else {
        "Initial Split"
    }
    pp_vec <- as.character(unlist(dataset$preProcess))
    pp_summary <- if (length(pp_vec) > 0L) paste(pp_vec, collapse = ", ") else "none"
    small_test_note <- if (nrow(modelData$testing) < 10L) " [Small holdout N < 10: interpret variance carefully]" else ""
    pandora_log_user(
        uid = dataset$userID,
        channel = "simon",
        level = if (nrow(modelData$testing) < 10L) "WARN" else "INFO",
        scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
        event = "simon.split.start",
        message = sprintf(
            "Evaluating %s #%d - %d train / %d test samples, %d predictors (preprocess: %s)%s",
            ds_tag,
            as.integer(dataset$resampleID),
            nrow(modelData$training),
            nrow(modelData$testing),
            length(pred_cols),
            pp_summary,
            small_test_note
        ),
        meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
    )

    ## list of models that are completely unsupported
    models_restrict <- c("null", "mxnet")
    core_protected_packages <- c(
        "base", "stats", "utils", "methods", "graphics", "grDevices", "datasets",
        "caret", "dplyr", "ggplot2", "doMC", "foreach", "iterators", "parallel",
        "lattice", "DBI", "pool", "RMySQL", "pROC", "PRROC", "pacman", "config",
        "urltools", "data.table", "jsonlite", "tibble", "tidyr", "reshape2",
        "digest", "stringr", "rlang", "R.utils", "RCurl", "mime",
        "glmnet", "survival", "RANN", "FNN", "pls"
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
                pandora_log_user(
                    uid = dataset$userID,
                    channel = "simon",
                    level = "WARN",
                    scope = paste0("Queue #", serverData$queueID),
                    event = "simon.worker.paused",
                    message = paste0("Paused SIMON Task #", serverData$queueID, " after completing in-flight step"),
                    meta = list(queueID = as.integer(serverData$queueID))
                )

                cat(paste0("======> INFO: Deleting UPTIME_PID file and exiting \r\n"))
                if (file.exists(UPTIME_PID)) invisible(file.remove(UPTIME_PID))
                close_cron_pool_and_quit(0L)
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

        cat(paste0("===> INFO: STARTING Model: ",paste0(model_details$internal_id, " " ,model_details$id," S: ",dataset$samples_total," F: ",length(pred_cols))," analysis at: ",model_time_start,"\r\n"))
        is_loaded <- TRUE
        failed_package <- NULL
        model_info <- NULL

        if (is_survival) {
            if (!isSurvivalEngine(model) || !isTRUE(suppressWarnings(as.integer(model_details$survival)) == 1L)) {
                cat(paste0("===> WARNING: Skipping non-survival package in survival mode: ", model, "\r\n"))
                next()
            }
            problemType <- "survival"
            model_details$prob <- FALSE
            model_details$interface <- "survival"
        } else {
            model_info_list <- caret::getModelInfo(model = model_details$internal_id, regex = FALSE)
            if (is.null(model_info_list) || length(model_info_list) == 0 || is.null(model_info_list[[1]])) {
                cat(paste0("===> ERROR: SKIPPING Unknown caret model: ", model_details$internal_id, "\r\n"))
                next()
            }
            model_info <- model_info_list[[1]]

            if (is_regression) {
                if (("Regression" %!in% model_info$type) || !isTRUE(suppressWarnings(as.integer(model_details$regression)) == 1L)) {
                    cat(paste0("===> WARNING: Skipping non-regression package in regression mode: ", model, "\r\n"))
                    next()
                }
                problemType <- "regression"
                model_details$prob <- FALSE
                formula_reg_models <- c("lm", "lmStepAIC", "glm", "glmStepAIC", "rlm", "gam", "gamLoess", "gamSpline", "earth", "mars", "brnn")
                model_details$interface <- if (model %in% formula_reg_models) "formula" else "matrix"
            } else {
                problemType <- "classification"
                if("Classification" %!in% model_info$type){
                    problemType <- "regression"
                }
                if(is.null(model_info$prob) || !is.function(model_info$prob)){
                    model_details$prob <- FALSE
                }
                if(problemType == "regression"){
                    model_details$interface <- "formula"
                }
            }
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
        if(!is.null(model_info) && !is.null(model_info$library)){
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
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "WARN",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.pkg_missing",
                message = sprintf("Skipped %s - R dependency '%s' is unavailable on this worker", as.character(model_details$internal_id[1L]), as.character(failed_package)),
                meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
            )
            next()
        }
        model_display_label <- if (!is.null(model_details$label) && nzchar(as.character(model_details$label[1L]))) {
            paste0(as.character(model_details$label[1L]), " (", as.character(model_details$internal_id[1L]), ")")
        } else {
            as.character(model_details$internal_id[1L])
        }
        pandora_log_user(
            uid = dataset$userID,
            channel = "simon",
            level = "INFO",
            scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
            event = "simon.model.start",
            message = sprintf(
                "Training %s on %d samples x %d features (%s)",
                model_display_label,
                nrow(modelData$training),
                length(pred_cols),
                ds_tag
            ),
            meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
        )
        cat(paste0("===> INFO: Model Training Start: ",model_details$internal_id," Interface: ",model_details$interface," problemType: ",problemType," <=== \r\n"))

        ## Define results variables
        trainingVariableImportance <- NULL
        predictionObject <- NULL
        predictionProcessed <- NULL
        AUROC <- NULL
        prAUC <- NULL

        predictionPostResample <- NULL
        predictionConfusionMatrix <- NULL
        survEval <- NULL

        if (problemType == "survival") {
            trainModel <- trainSurvivalModel(
                modelData$training,
                model_name = model_details$internal_id,
                outcome_col = dataset$outcome,
                time_col = dataset$survivalTime,
                features = pred_cols,
                preProcess = dataset$preProcess,
                groupVec = train_groups,
                timeout_sec = model_details$process_timeout
            )
            if (isTRUE(trainModel$status)) {
                trainingVariableImportance <- extractSurvivalVarImportance(trainModel$data)
                predictionObject <- predictSurvivalModel(trainModel$data, modelData$testing)
                if (isTRUE(predictionObject$status)) {
                    survEval <- computeSurvivalMetrics(
                        trainModel$data,
                        modelData$training,
                        modelData$testing,
                        dataset$outcome,
                        dataset$survivalTime
                    )
                    predictionProcessed <- survEval$testRiskGroup
                    predictionPostResample <- survEval$metrics
                } else {
                    error_models <- c(error_models, predictionObject$error %||% "Survival prediction failed")
                }
            } else {
                error_models <- c(error_models, trainModel$data)
            }
        } else {
            ## Pass dataset$preProcess, train_groups, and imbalanceSampling into caretTrainModel() (zero leakage)
            trainModel <- caretTrainModel(
                modelData$training,
                model_details,
                problemType,
                dataset$outcome,
                dataset$preProcess,
                dataset$resampleID,
                JOB_DIR,
                groupVec = train_groups,
                imbalanceSampling = dataset$imbalanceSampling %||% "none"
            )

            if(trainModel$status == TRUE){
                cat(paste0("===> INFO: Calculating variable importance for model: ",model," \r\n"))
                trainingVariableImportance <- prepareVariableImportance(trainModel$data, outcome_mapping)
                if (is.null(trainingVariableImportance)) {
                    cat(paste0("===> WARNING: Variable importance unavailable for model: ", model, " (continuing)\r\n"))
                }
            }else{
                error_models <- c(error_models, trainModel$data)
            }
            if(trainModel$status == TRUE){
                cat(paste0("===> INFO: Training of ",model," finished at ", Sys.time(),". Starting with predictions \r\n"))
                predictionObject <- caretPredict(trainModel$data, modelData$testing, dataset$outcome, model_details)

                cat(paste0("===> INFO: Predictions of ",model," finished. Prediction TYPE: ",predictionObject$type," Interface: ",model_details$interface," \r\n"))

                if (predictionObject$status == TRUE) {
                    predictionProcessed <- NULL
                    valuesProcessedCheck <- TRUE
                    
                    if(predictionObject$type == "prob"){
                        outcomes <- colnames(predictionObject$predictions)
                        if(!all(outcome_mapping$class_remapped %in% outcomes)){
                            cat("===> ERROR: Not all outcomes found in predictions.\r\n")
                            error_models <- c(error_models, paste0("===> ERROR: Not all outcomes found in predictions: ", paste(outcomes, collapse = ",")))
                            valuesProcessedCheck <- FALSE
                        }

                        if(valuesProcessedCheck){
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
                            predictionProcessed <- suppressWarnings(as.numeric(predictionObject$predictions))
                        }
                    }

                    if(!is.null(predictionProcessed)){
                        if (problemType == "classification") {
                            cat(paste0("===> INFO: Trying to calculate confusionMatrix \r\n"))
                            predConfusionMatrix <- getConfusionMatrix(predictionProcessed, modelData$testing[[dataset$outcome]], model_details)
                            if(predConfusionMatrix$status == TRUE){
                                predictionConfusionMatrix <- predConfusionMatrix$data
                            }else{
                                cat(paste0("===> ERROR: Cannot calculate confusion matrix: ",predConfusionMatrix$data," \r\n"))
                                error_models <- c(error_models, paste0("===> ERROR: Cannot calculate confusion matrix: ",predConfusionMatrix$data," \r\n"))
                            }
                        }

                        if(predictionObject$type == "prob" && !is.null(predictionObject$predictions)){
                            cat(paste0("===> INFO: Calculating AUROC \r\n"))
                            AUROC <- list()
                            num_classes <- nlevels(modelData$testing[[dataset$outcome]])
                            cat(paste0("===> INFO: Number of classes: ", num_classes, "\r\n"))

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
                            predPostResample <- getPostResample(predictionProcessed, modelData$testing[[dataset$outcome]], model_details)
                            if(predPostResample$status == TRUE){
                                predictionPostResample <- predPostResample$data
                                if (problemType == "regression") {
                                    reg_corrs <- getRegressionCorrelations(predictionProcessed, modelData$testing[[dataset$outcome]])
                                    predictionPostResample <- c(predictionPostResample, reg_corrs)
                                }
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
                }else{
                    error_models <- c(error_models, "Cannot make predictions on the trained model")
                }
            }
        }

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
            survival_meta_info <- NULL
            survival_pred_info <- NULL
            if (problemType == "survival") {
                survival_meta_info <- list(
                    timeCol = dataset$survivalTime,
                    eventCol = dataset$outcome,
                    riskMedianTrain = trainModel$data$riskMedianTrain,
                    engine = model_details$internal_id,
                    selectedLambda = trainModel$data$selectedLambda,
                    activeFeatures = trainModel$data$activeFeatures,
                    screenedFeatures = trainModel$data$screenedFeatures,
                    coefTable = trainModel$data$coefTable
                )
                if (!is.null(survEval)) {
                    survival_pred_info <- list(
                        trainCIndex = unname(survEval$metrics["TrainCIndex"]),
                        testCIndex = unname(survEval$metrics["CIndex"]),
                        logRankPValue = unname(survEval$metrics["LogRankPValue"]),
                        hazardRatio = unname(survEval$metrics["HazardRatio"]),
                        hrCI = survEval$hrCI,
                        riskMedianTrain = survEval$riskMedianTrain,
                        train = survEval$trainData,
                        test = survEval$testData,
                        coefTable = trainModel$data$coefTable
                    )
                }
            }
            ## All in one object for user to download
            pandoraData <- list(
                ## General processing info
                info = list(
                    resampleID = dataset$resampleID,
                    problemType = problemType,
                    outcomeMode = dataset$outcomeMode %||% problemType,
                    survivalTime = dataset$survivalTime,
                    groupColumn = dataset$groupColumn,
                    imbalanceSampling = dataset$imbalanceSampling %||% "none",
                    assayTransformFit = trainModel$data$pandora_assay_fit,
                    survivalMeta = survival_meta_info,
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
                    confusionMatrix = predictionConfusionMatrix,
                    survival = survival_pred_info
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

        model_elapsed_ms <- calculateTimeDifference(model_time_start, unit = "ms")
        if(length(error_models) > 0){
            cat(paste0("===> ERROR: Training of ",model," failed with ",length(error_models)," following errors: \r\n"))
            cat(paste0("===>        ", paste(error_models, collapse = " | "), "\r\n"))
            err_short <- substr(pandora_sanitize_log(paste(error_models, collapse = "; ")), 1L, 260L)
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "WARN",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.failed",
                message = sprintf("Model %s did not converge or failed - %s", model_display_label, err_short),
                duration_ms = model_elapsed_ms,
                meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
            )
            ## Clear all processes that are in "hang" state from that method
            ## process_list <- is_process_running("cron_analysis")
            ## https://rdrr.io/cran/fscaret/src/R/timeout.R
        } else {
            metric_bits <- character(0)
            if (problemType == "classification") {
                if (!is.null(predictionConfusionMatrix) && !is.null(predictionConfusionMatrix$overall["Accuracy"])) {
                    acc_val <- suppressWarnings(as.numeric(predictionConfusionMatrix$overall["Accuracy"]))
                    if (is.finite(acc_val)) metric_bits <- c(metric_bits, sprintf("Holdout Accuracy: %.1f%%", acc_val * 100))
                }
                if (!is.null(AUROC) && length(AUROC) > 0L) {
                    auc_num <- NA_real_
                    if (!is.null(AUROC$Multiclass) && is.finite(suppressWarnings(as.numeric(AUROC$Multiclass$roc_val)))) {
                        auc_num <- as.numeric(AUROC$Multiclass$roc_val)
                    } else if (!is.null(AUROC[[1]]$roc_val) && is.finite(suppressWarnings(as.numeric(AUROC[[1]]$roc_val)))) {
                        auc_num <- as.numeric(AUROC[[1]]$roc_val)
                    }
                    if (is.finite(auc_num)) metric_bits <- c(metric_bits, sprintf("Holdout AUC: %.3f", auc_num))
                }
            } else if (problemType == "regression" && !is.null(predictionPostResample)) {
                rmse_val <- suppressWarnings(as.numeric(predictionPostResample["RMSE"]))
                r2_val <- suppressWarnings(as.numeric(predictionPostResample["Rsquared"]))
                if (is.finite(rmse_val)) metric_bits <- c(metric_bits, sprintf("Holdout RMSE: %.4g", rmse_val))
                if (is.finite(r2_val)) metric_bits <- c(metric_bits, sprintf("R2: %.3f", r2_val))
            } else if (problemType == "survival" && !is.null(survEval)) {
                ci_val <- suppressWarnings(as.numeric(survEval$metrics["CIndex"]))
                lr_p <- suppressWarnings(as.numeric(survEval$metrics["LogRankPValue"]))
                if (is.finite(ci_val)) metric_bits <- c(metric_bits, sprintf("Holdout C-Index: %.3f", ci_val))
                if (is.finite(lr_p)) metric_bits <- c(metric_bits, sprintf("Log-rank p: %.3g", lr_p))
            }
            metric_suffix <- if (length(metric_bits) > 0L) paste0(" - ", paste(metric_bits, collapse = ", ")) else ""
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "SUCCESS",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.done",
                message = paste0("Trained ", model_display_label, " [", ds_tag, "]", metric_suffix),
                duration_ms = model_elapsed_ms,
                meta = list(
                    queueID = as.integer(serverData$queueID),
                    resampleID = as.integer(dataset$resampleID),
                    modelID = if (!is.null(methodDetails$modelID)) as.integer(methodDetails$modelID) else NULL
                )
            )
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

## Summarize final queue results for the user's activity stream
q_summary_df <- tryCatch(
    dbGetQuery(
        databasePool,
        sqlInterpolate(
            databasePool,
            "SELECT COUNT(m.id) AS total_models,
                    SUM(CASE WHEN m.status > 0 THEN 1 ELSE 0 END) AS ok_models
             FROM dataset_resamples dr
             LEFT JOIN models m ON m.drid = dr.id
             WHERE dr.dqid = ?qid AND dr.data_source != 3;",
            qid = as.integer(serverData$queueID)
        )
    ),
    error = function(e) NULL
)
tot_m <- if (!is.null(q_summary_df) && nrow(q_summary_df) > 0L && !is.na(q_summary_df$total_models[1L])) as.integer(q_summary_df$total_models[1L]) else 0L
ok_m <- if (!is.null(q_summary_df) && nrow(q_summary_df) > 0L && !is.na(q_summary_df$ok_models[1L])) as.integer(q_summary_df$ok_models[1L]) else 0L
pandora_log_user(
    uid = queue_uid,
    channel = "simon",
    level = if (queue_status == 5 && ok_m > 0L) "SUCCESS" else "WARN",
    scope = paste0("Queue #", serverData$queueID),
    event = "simon.worker.done",
    message = sprintf(
        "Finished SIMON Task #%s \"%s\" - %d/%d primary model(s) succeeded",
        as.character(serverData$queueID),
        queue_title,
        ok_m,
        tot_m
    ),
    duration_ms = queue_total_time,
    meta = list(queueID = as.integer(serverData$queueID))
)

cat(paste0("======> INFO: PROCESSING END (",queue_total_time," ms)  \r\n"))

## Remove PID file
if(file.exists(UPTIME_PID)){
    cat(paste0("======> INFO: Deleting UPTIME_PID file \r\n"))
    invisible(file.remove(UPTIME_PID))
}

## Close DB pool cleanly so finalizer never emits <pool> Checked-out object warning
if (exists("databasePool", inherits = TRUE)) {
    try(pool::poolClose(databasePool), silent = TRUE)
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
