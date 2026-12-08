#' @title  db.checkUserAuthToken
#' @description Checks if user session X-TOKEN exist in database
#' @param auth_token
#' @return boolean
db.checkUserAuthToken  <- function(auth_token){

    sql <- "SELECT users_sessions.id AS id, users_sessions.uid AS uid, users.salt AS salt FROM `users_sessions` INNER JOIN users ON users_sessions.uid = users.id WHERE `session` = ?auth_token LIMIT 1;"
    query <- sqlInterpolate(databasePool, sql, auth_token = auth_token)
    results <- dbGetQuery(databasePool, query)

    return(results)
}

#' @title  db.getTotalCount
#' @description Return total count of data from mysql table
#' @param tables
#' @param where_clause
#' @return integer
db.getTotalCount <- function(tables, where_clause = NULL){
    data_count <- list()
    for (table in tables) {
        sql <- paste0("SELECT * FROM ",table,"")
        if(!is.null(where_clause)){
            sql <- paste0(sql, " WHERE ",where_clause,";")
        }
        results <- dbGetQuery(databasePool, sql)
        data_count[[table]] <- nrow(results)
    }
    return(data_count)
}


#' @title  db.apps.getCronJobQueue
#' @description Returns list of datasets that needs to be processed by a CRON script
#' @param data serverData
#' @return list List of data-frames
db.apps.getCronJobQueue <- function(data){
    datasets = list()

    pkg_ids <- suppressWarnings(as.integer(unlist(data$packages)))
    pkg_ids <- pkg_ids[!is.na(pkg_ids)]
    if (length(pkg_ids) == 0) {
        return(datasets)
    }
    packagesSQL <- paste0("SELECT id, internal_id, classification, regression  FROM models_packages WHERE models_packages.id IN (", paste(pkg_ids, collapse = ", "), ");")
    packages <- dbGetQuery(databasePool, packagesSQL)

    ## Order by samples_total descending so we process first resamples with mode data
    sql <- "## One Queue can have multiple resamples, resamples are datasets that needs to be processed on the server
            ## Select queue needed for processing and all resamples that did not processed on all servers
            SELECT 
                dataset_queue.id AS queueID,
                dataset_queue.uid AS userID,
                dataset_queue.ufid,
                dataset_queue.selectedOptions AS queueOptions,
                dataset_queue.impute,
                dataset_queue.extraction,
                dataset_queue.backwardSelection,
                dataset_queue.packages,
                dataset_queue.servers_total,
                dataset_resamples.id AS resampleID,
                dataset_resamples.data_source AS resampleDataSource,
                dataset_resamples.selectedOptions AS resampleOptions,
                dataset_resamples.samples_total AS samples_total,
                dataset_resamples.samples_training AS samples_training,
                dataset_resamples.samples_testing  AS samples_testing,
                users_files_main.file_path AS remotePathMain,
                users_files_train.file_path AS remotePathTrain,
                users_files_test.file_path AS remotePathTest

            FROM dataset_queue
            INNER JOIN dataset_resamples ON dataset_queue.id = dataset_resamples.dqid
                 ## Select only re-samples that are user Selected (2) or R train/test partitions created 3
                 ## If processing is canceled unexpectedly status will be 4 R cron started processing
                 AND dataset_resamples.status IN (2, 3, 4)
                 AND dataset_resamples.servers_finished != dataset_queue.servers_total

            LEFT JOIN users_files users_files_main ON dataset_resamples.ufid = users_files_main.id
                 AND users_files_main.uid = dataset_queue.uid

            LEFT JOIN users_files users_files_train ON dataset_resamples.ufid_train = users_files_train.id
                 AND users_files_train.uid = dataset_queue.uid

            LEFT JOIN users_files users_files_test ON dataset_resamples.ufid_test = users_files_test.id
                 AND users_files_test.uid = dataset_queue.uid
            ## Select datasets that are marked for processing or already processing
            WHERE dataset_queue.id = ?queueID AND dataset_queue.status IN(3,4,8)

            ORDER BY dataset_resamples.samples_total DESC"

    query <- sqlInterpolate(databasePool, sql, queueID = as.integer(data$queueID))
    results <- dbGetQuery(databasePool, query)
    ## If we found any re-samples on selected queue lets construct list of data-frames
    if(nrow(results) > 0){
        for (i in 1:nrow(results)) {
            queueOptions <- list(jsonlite::fromJSON(results[i, ]$queueOptions))
            resampleOptions <- list(jsonlite::fromJSON(results[i, ]$resampleOptions))
            partitionSplit <- suppressWarnings(as.numeric(queueOptions[[1]]$partitionSplit))
            if (length(partitionSplit) != 1 || is.na(partitionSplit) || partitionSplit <= 0 || partitionSplit >= 100) {
                partitionSplit <- 75
            }
           
            if(is.null(resampleOptions[[1]][["modelProcessingTimeLimit"]])){
                modelProcessingTimeLimit <- 300
            }else{
                modelProcessingTimeLimit <- resampleOptions[[1]]$modelProcessingTimeLimit
            }

            datasets[[i]] <- list(
                    queueID = results[i, ]$queueID,
                    resampleID = results[i, ]$resampleID,
                    resampleDataSource = results[i, ]$resampleDataSource,
                    userID = results[i, ]$userID,
                    remotePathMain =  results[i, ]$remotePathMain,
                    remotePathTrain =  results[i, ]$remotePathTrain,
                    remotePathTest =  results[i, ]$remotePathTest,
                    impute =  results[i, ]$impute,
                    extraction =  results[i, ]$extraction,
                    backwardSelection = results[i, ]$backwardSelection,
                    preProcess = queueOptions[[1]]$preProcess,
                    partitionSplit = (partitionSplit / 100),
                    modelProcessingTimeLimit = modelProcessingTimeLimit,
                    regressionFormula = queueOptions[[1]]$formula$remapped,
                    samples_total = results[i, ]$samples_total,
                    samples_training = results[i, ]$samples_training,
                    samples_testing = results[i, ]$samples_testing,
                    classes = queueOptions[[1]]$classes$remapped,
                    features = resampleOptions[[1]]$features,
                    outcome = resampleOptions[[1]]$outcome$remapped,
                    packages = packages
                )
        }
    }
    return(datasets)
}

db.apps.getModelsDetailsData <-function(modelsIDs){
    ids <- suppressWarnings(as.integer(unlist(modelsIDs)))
    ids <- ids[!is.na(ids)]
    if (length(ids) == 0) {
        return(data.frame(modelID = integer(0), modelInternalID = character(0), remotePathMain = character(0), stringsAsFactors = FALSE))
    }
    sql <- paste0("SELECT models.id                   AS modelID,
                           models_packages.internal_id AS modelInternalID,
                           users_files.file_path     AS remotePathMain
                    FROM   models
                           LEFT JOIN models_packages
                                  ON models_packages.id = models.mpid
                           LEFT JOIN users_files
                                  ON users_files.id = models.ufid
                    WHERE  models.id IN(", paste(ids, collapse = ", "), ")
                    ORDER BY models.id ASC;")
    query <- sqlInterpolate(databasePool, sql)
    results <- dbGetQuery(databasePool, query)

    return(results)
}


db.apps.getDatasetResamplesMappings <- function(resamplesID){
    ids <- suppressWarnings(as.integer(unlist(resamplesID)))
    ids <- ids[!is.na(ids)]
    if (length(ids) == 0) {
        return(data.frame(id = integer(0), dqid = integer(0), drid = integer(0),
                          class_column = character(0), class_type = integer(0),
                          class_original = character(0), class_remapped = character(0),
                          class_possition = integer(0), created = character(0),
                          stringsAsFactors = FALSE))
    }
    mappings = list()

    sql <- paste0("SELECT dataset_resamples_mappings.id AS id,
                        dataset_resamples_mappings.dqid AS dqid,
                        dataset_resamples_mappings.drid AS drid,
                        dataset_resamples_mappings.class_column AS class_column,
                        dataset_resamples_mappings.class_type AS class_type,
                        dataset_resamples_mappings.class_original AS class_original,
                        dataset_resamples_mappings.class_remapped AS class_remapped,
                        dataset_resamples_mappings.class_possition AS class_possition,
                        dataset_resamples_mappings.created AS created

        FROM dataset_resamples_mappings

        WHERE dataset_resamples_mappings.drid IN (", paste(ids, collapse = ", "), ") 

        ORDER BY id DESC;")

    query <- sqlInterpolate(databasePool, sql)
    results <- dbGetQuery(databasePool, query)
    if(nrow(results) > 0){
        for (i in 1:nrow(results)) {

            mappings[[i]] <- list(
                    id = results[i, ]$id,
                    dqid = results[i, ]$dqid,
                    drid = results[i, ]$drid,
                    class_column = results[i, ]$class_column,
                    class_type =  results[i, ]$class_type,
                    class_original =  results[i, ]$class_original,
                    class_remapped =  results[i, ]$class_remapped,
                    class_possition = results[i, ]$class_possition,
                    created = results[i, ]$created
                )       
        }
    }
    return(results)
}

db.apps.getFeatureSetData <- function(resamplesID){
    datasets = list()
    ids <- suppressWarnings(as.integer(unlist(resamplesID)))
    ids <- ids[!is.na(ids)]
    if (length(ids) == 0) {
        return(datasets)
    }

    sql <- paste0("SELECT 
                dataset_queue.id AS queueID,
                dataset_queue.uid AS userID,
                dataset_queue.ufid,
                dataset_queue.selectedOptions AS queueOptions,
                dataset_queue.impute,
                dataset_queue.extraction,
                dataset_queue.packages,
                dataset_queue.servers_total,
                dataset_resamples.id AS resampleID,
                dataset_resamples.data_source AS dataSource,
                dataset_resamples.selectedOptions AS resampleOptions,
                dataset_resamples.samples_total AS samples_total,
                users_files_main.file_path AS remotePathMain,
                users_files_train.file_path AS remotePathTrain,
                users_files_test.file_path AS remotePathTest

            FROM dataset_queue
            INNER JOIN dataset_resamples ON dataset_queue.id = dataset_resamples.dqid
                 AND dataset_resamples.id IN (", paste(ids, collapse = ", "), ")

            LEFT JOIN users_files users_files_main ON dataset_resamples.ufid = users_files_main.id
                 AND users_files_main.uid = dataset_queue.uid

            LEFT JOIN users_files users_files_train ON dataset_resamples.ufid_train = users_files_train.id
                 AND users_files_train.uid = dataset_queue.uid

            LEFT JOIN users_files users_files_test ON dataset_resamples.ufid_test = users_files_test.id
                 AND users_files_test.uid = dataset_queue.uid

            ORDER BY dataset_resamples.id ASC;")

    query <- sqlInterpolate(databasePool, sql)
    results <- dbGetQuery(databasePool, query)
    if(nrow(results) > 0){
        for (i in 1:nrow(results)) {
            queueOptions <- list(jsonlite::fromJSON(results[i, ]$queueOptions))
            packages <- list(jsonlite::fromJSON(results[i, ]$packages))
            
            resampleOptions <- list(jsonlite::fromJSON(results[i, ]$resampleOptions))



            queueID <- results[i, ]$queueID
            resampleID <- results[i, ]$resampleID
            userID <- results[i, ]$userID

            samples_total <- results[i, ]$samples_total
            remotePathMain <-  results[i, ]$remotePathMain
            remotePathTrain <-  results[i, ]$remotePathTrain
            remotePathTest <-  results[i, ]$remotePathTest

            preProcess <- queueOptions[[1]]$preProcess
            partitionSplit <- queueOptions[[1]]$partitionSplit

            regressionFormula <- queueOptions[[1]]$formula
            
            q_features <- queueOptions[[1]]$features
            r_features <- resampleOptions[[1]]$features
            features <- q_features[q_features$remapped %in% r_features, ]

            outcome <- resampleOptions[[1]]$outcome
            classes <- queueOptions[[1]]$classes

            resampleChildID <- NULL
            if(results[i, ]$dataSource == 2){
                resampleChildID <- db.apps.getChildForResample(resampleID)
            }
            
            datasets[[i]] <- list(
                    queueID = queueID,
                    resampleID = resampleID,
                    resampleChildID = resampleChildID,
                    userID = userID,
                    remotePathMain =  remotePathMain,
                    remotePathTrain =  remotePathTrain,
                    remotePathTest =  remotePathTest,
                    preProcess = preProcess,
                    partitionSplit = (partitionSplit / 100),
                    regressionFormula = regressionFormula,
                    samples_total = samples_total,
                    classes = classes,
                    features = features,
                    outcome = outcome,
                    packages = packages
                )       
        }
    }
    return(datasets)
}

#' @title db.apps.getChildForResample
#' @description Get generated dataset(resample) for some "parent resample
#' @param resampleChildID 
db.apps.getChildForResample <- function(resampleID){
    resampleChildID <- NULL

    query <- "SELECT * FROM dataset_resamples WHERE id = ?resampleID LIMIT 1;"
    query <- sqlInterpolate(databasePool, query, resampleID=resampleID)
    results <- dbGetQuery(databasePool, query)


    if(nrow(results) > 0 && isTRUE(results$data_source[1] == 2)){
        subQuery <- "SELECT id, selectedOptions FROM dataset_resamples WHERE dqid = ?dqid AND ufid = ?ufid AND data_source = ?data_source AND samples_training = ?samples_training AND samples_testing = ?samples_testing;"
        subQuery <- sqlInterpolate(databasePool, subQuery, dqid=results$dqid[1], ufid=results$ufid[1], data_source=1, 
                                   samples_training=results$samples_training[1], samples_testing=results$samples_testing[1])
        subResults <- dbGetQuery(databasePool, subQuery)
        if(nrow(subResults) > 0){
            matched_id <- NULL
            for (k in seq_len(nrow(subResults))) {
                opts <- tryCatch(jsonlite::fromJSON(as.character(subResults$selectedOptions[k])), error = function(e) NULL)
                if (is.list(opts) && !is.null(opts$parentResampleID) && as.integer(opts$parentResampleID) == as.integer(resampleID)) {
                    matched_id <- subResults$id[k]
                    break
                }
            }
            resampleChildID <- if (!is.null(matched_id)) matched_id else subResults$id[1]
        }
    }

    return(resampleChildID)
}

#' @title Get specific file details
#' @description Get specific file details from database
#' @param fileID 
db.apps.getFileDetails <-function(fileID){
    ids <- suppressWarnings(as.integer(unlist(fileID)))
    ids <- ids[!is.na(ids)]
    if (length(ids) == 0) {
        return(data.frame())
    }
    sql <- paste0("SELECT *
                    FROM   users_files
                    WHERE  users_files.id IN(", paste(ids, collapse = ", "), ")
                    ORDER BY users_files.id ASC;")
    
    query <- sqlInterpolate(databasePool, sql)
    results <- dbGetQuery(databasePool, query)

    return(results)
}


#' @title Check if specific model is processed
#' @description Check if model is processed for current resample ID
#' @param resampleID 
#' @param modelID
#' @return boolean
db.apps.checkIfModelProcessed <- function (resampleID, modelID){
    status <- FALSE
    query <- "SELECT id FROM models WHERE drid = ?resampleID AND mpid = ?modelID LIMIT 1;"
    
    query <- sqlInterpolate(databasePool, query, resampleID=resampleID, modelID=modelID)
    results <- dbGetQuery(databasePool, query)

    if(nrow(results) > 0){
        status <- TRUE
    }

    return (status)
}


#' @title Check if specific queue is still in database
#' @description 
#' @param resampleID 
#' @param modelID
#' @return boolean
db.apps.checkIfQueueExsist <- function (queueID){
    status <- FALSE
    query <- "SELECT id FROM dataset_queue WHERE id = ?queueID LIMIT 1;"
    
    query <- sqlInterpolate(databasePool, query, queueID=queueID)
    results <- dbGetQuery(databasePool, query)

    if(nrow(results) > 0){
        status <- TRUE
    }

    return (status)
}

