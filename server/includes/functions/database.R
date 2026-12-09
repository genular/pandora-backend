#' @title  db.checkUserAuthToken
#' @description Checks if a browser session token (64-hex) or personal API key (pdr_live_<48-hex>) is valid in MariaDB
#' @param auth_token Raw header token string
#' @return data.frame with columns id, uid, salt, auth_type (0 rows if invalid)
db.checkUserAuthToken <- function(auth_token){
    empty_df <- data.frame(id = integer(0), uid = integer(0), salt = character(0), auth_type = character(0), stringsAsFactors = FALSE)
    if (is.null(auth_token) || length(auth_token) != 1L || is.na(auth_token)) {
        return(empty_df)
    }
    tok <- trimws(as.character(auth_token))
    if (!nzchar(tok)) {
        return(empty_df)
    }

    if (grepl("^pdr_live_[a-f0-9]{48}$", tok)) {
        return(tryCatch({
            key_hash <- digest::digest(tok, algo = "sha256", serialize = FALSE)
            sql <- "SELECT k.id AS id, k.uid AS uid, users.salt AS salt, 'api_key' AS auth_type FROM `users_api_keys` k INNER JOIN users ON k.uid = users.id WHERE k.key_hash = ?key_hash AND COALESCE(users.email_status, 0) >= 0 AND (k.expires_at IS NULL OR k.expires_at > NOW()) LIMIT 1;"
            query <- sqlInterpolate(databasePool, sql, key_hash = key_hash)
            results <- dbGetQuery(databasePool, query)
            if (is.data.frame(results) && nrow(results) > 0L) {
                invisible(tryCatch({
                    touch_sql <- "UPDATE `users_api_keys` SET last_used_at = NOW() WHERE id = ?key_id AND (last_used_at IS NULL OR last_used_at < DATE_SUB(NOW(), INTERVAL 60 SECOND));"
                    touch_query <- sqlInterpolate(databasePool, touch_sql, key_id = as.integer(results$id[1]))
                    dbExecute(databasePool, touch_query)
                }, error = function(e) NULL))
                return(results)
            }
            empty_df
        }, error = function(e) empty_df))
    }

    if (grepl("^[a-f0-9]{64}$", tok)) {
        sql <- "SELECT users_sessions.id AS id, users_sessions.uid AS uid, users.salt AS salt, 'session' AS auth_type FROM `users_sessions` INNER JOIN users ON users_sessions.uid = users.id WHERE `session` = ?auth_token AND COALESCE(users.email_status, 0) >= 0 AND (users_sessions.expires_at IS NULL OR users_sessions.expires_at > NOW()) LIMIT 1;"
        query <- sqlInterpolate(databasePool, sql, auth_token = tok)
        results <- dbGetQuery(databasePool, query)
        return(results)
    }

    return(empty_df)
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


extractQueueColumnRemapped <- function(obj) {
    if (is.null(obj) || length(obj) == 0L) {
        return(NULL)
    }
    if (is.data.frame(obj)) {
        if ("remapped" %in% names(obj) && nrow(obj) > 0L) {
            val <- trimws(as.character(obj$remapped[1]))
            if (!is.na(val) && nzchar(val)) return(val)
        }
        return(NULL)
    }
    if (is.list(obj)) {
        if (!is.null(obj$remapped)) {
            val <- trimws(as.character(obj$remapped[1]))
            if (!is.na(val) && nzchar(val)) return(val)
        }
        if (length(obj) >= 1L && is.list(obj[[1]]) && !is.null(obj[[1]]$remapped)) {
            val <- trimws(as.character(obj[[1]]$remapped[1]))
            if (!is.na(val) && nzchar(val)) return(val)
        }
        return(NULL)
    }
    if (is.character(obj)) {
        val <- trimws(as.character(obj[1]))
        if (!is.na(val) && nzchar(val)) return(val)
    }
    NULL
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
    packagesSQL <- paste0("SELECT id, internal_id, label, classification, regression, survival FROM models_packages WHERE models_packages.id IN (", paste(pkg_ids, collapse = ", "), ");")
    packages <- dbGetQuery(databasePool, packagesSQL)

    ## Order by samples_total DESC, data_source ASC, id ASC so parents (0/1) ALWAYS precede twins (3)
    sql <- "## One Queue can have multiple resamples, resamples are datasets that needs to be processed on the server
            ## Select queue needed for processing and all resamples that did not processed on all servers
            SELECT 
                dataset_queue.id AS queueID,
                dataset_queue.uid AS userID,
                dataset_queue.name AS queueName,
                dataset_queue.ufid,
                dataset_queue.selectedOptions AS queueOptions,
                dataset_queue.impute,
                dataset_queue.extraction,
                dataset_queue.backwardSelection,
                dataset_queue.packages,
                dataset_queue.servers_total,
                dataset_resamples.id AS resampleID,
                dataset_resamples.data_source AS resampleDataSource,
                dataset_resamples.parent_resample_id AS parentResampleID,
                dataset_resamples.problemType AS problemType,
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

            ORDER BY dataset_resamples.samples_total DESC, dataset_resamples.data_source ASC, dataset_resamples.id ASC"

    query <- sqlInterpolate(databasePool, sql, queueID = as.integer(data$queueID))
    results <- dbGetQuery(databasePool, query)
    ## If we found any re-samples on selected queue lets construct list of data-frames
    if(nrow(results) > 0){
        parse_bool_flag <- function(v) {
            if (is.null(v) || length(v) == 0L || is.na(v[1])) return(FALSE)
            if (is.logical(v[1])) return(isTRUE(v[1]))
            if (is.numeric(v[1])) return(v[1] != 0)
            tolower(trimws(as.character(v[1]))) %in% c("true", "1", "yes", "t")
        }

        for (i in 1:nrow(results)) {
            q_opts <- tryCatch(jsonlite::fromJSON(as.character(results[i, ]$queueOptions), simplifyVector = TRUE), error = function(e) list())
            r_opts <- tryCatch(jsonlite::fromJSON(as.character(results[i, ]$resampleOptions), simplifyVector = TRUE), error = function(e) list())
            if (!is.list(q_opts)) q_opts <- list()
            if (!is.list(r_opts)) r_opts <- list()

            partitionSplit <- suppressWarnings(as.numeric(q_opts$partitionSplit))
            if (length(partitionSplit) != 1 || is.na(partitionSplit) || partitionSplit <= 0 || partitionSplit >= 100) {
                partitionSplit <- 75
            }

            if (is.null(r_opts[["modelProcessingTimeLimit"]])) {
                modelProcessingTimeLimit <- 300
            } else {
                modelProcessingTimeLimit <- r_opts$modelProcessingTimeLimit
            }

            raw_pt <- suppressWarnings(as.integer(results[i, ]$problemType))
            raw_mode <- tolower(trimws(as.character((q_opts$outcomeMode %||% r_opts$outcomeMode) %||% "")[1]))
            if (!(raw_mode %in% c("classification", "regression", "survival"))) {
                raw_mode <- if (!is.na(raw_pt) && raw_pt == 2L) "regression" else if (!is.na(raw_pt) && raw_pt == 4L) "survival" else "classification"
            }
            eff_pt <- if (!is.na(raw_pt) && raw_pt %in% c(1L, 2L, 4L)) {
                raw_pt
            } else if (identical(raw_mode, "regression")) {
                2L
            } else if (identical(raw_mode, "survival")) {
                4L
            } else {
                1L
            }

            survival_time_col <- extractQueueColumnRemapped(q_opts$survivalTimeColumn %||% r_opts$survivalTimeColumn %||% q_opts$survivalTime)
            group_col <- extractQueueColumnRemapped(q_opts$groupColumn %||% r_opts$groupColumn)

            imb_sampling <- tolower(trimws(as.character((q_opts$imbalanceSampling %||% r_opts$imbalanceSampling) %||% "none")[1]))
            if (!(imb_sampling %in% c("none", "down", "up", "smote")) || !identical(raw_mode, "classification")) {
                imb_sampling <- "none"
            }

            permute_labels <- parse_bool_flag(q_opts$permuteLabels %||% r_opts$permuteLabels) || identical(as.integer(results[i, ]$resampleDataSource), 3L)

            parent_rid <- suppressWarnings(as.integer(results[i, ]$parentResampleID))
            if (is.na(parent_rid) || parent_rid <= 0L) {
                parent_rid <- suppressWarnings(as.integer((r_opts$parentResampleID %||% NA_integer_)[1]))
            }
            if (is.na(parent_rid) || parent_rid <= 0L) {
                parent_rid <- NULL
            }

            outcome_col <- extractQueueColumnRemapped(r_opts$outcome)
            features_vec <- unique(as.character(unlist(r_opts$features)))
            features_vec <- features_vec[!is.na(features_vec) & nzchar(features_vec)]
            features_vec <- setdiff(features_vec, c(outcome_col, survival_time_col, group_col))

            classes_vec <- NULL
            if (!is.null(q_opts$classes)) {
                if (is.data.frame(q_opts$classes) && "remapped" %in% names(q_opts$classes)) {
                    classes_vec <- as.character(q_opts$classes$remapped)
                } else if (is.list(q_opts$classes)) {
                    classes_vec <- unlist(lapply(q_opts$classes, function(x) if (is.list(x)) x$remapped else NULL))
                }
            }

            datasets[[i]] <- list(
                    queueID = results[i, ]$queueID,
                    queueName = as.character(results[i, ]$queueName),
                    resampleID = results[i, ]$resampleID,
                    resampleDataSource = as.integer(results[i, ]$resampleDataSource),
                    dataSource = as.integer(results[i, ]$resampleDataSource),
                    parentResampleID = parent_rid,
                    problemType = eff_pt,
                    outcomeMode = raw_mode,
                    survivalTime = survival_time_col,
                    survivalTimeColumn = survival_time_col,
                    groupColumn = group_col,
                    imbalanceSampling = imb_sampling,
                    permuteLabels = permute_labels,
                    userID = results[i, ]$userID,
                    remotePathMain = results[i, ]$remotePathMain,
                    remotePathTrain = results[i, ]$remotePathTrain,
                    remotePathTest = results[i, ]$remotePathTest,
                    impute = results[i, ]$impute,
                    extraction = results[i, ]$extraction,
                    backwardSelection = results[i, ]$backwardSelection,
                    preProcess = q_opts$preProcess,
                    partitionSplit = (partitionSplit / 100),
                    modelProcessingTimeLimit = modelProcessingTimeLimit,
                    regressionFormula = extractQueueColumnRemapped(q_opts$formula),
                    samples_total = results[i, ]$samples_total,
                    samples_training = results[i, ]$samples_training,
                    samples_testing = results[i, ]$samples_testing,
                    classes = classes_vec,
                    features = features_vec,
                    outcome = outcome_col,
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
                dataset_resamples.parent_resample_id AS parentResampleID,
                dataset_resamples.problemType AS problemType,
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

            raw_pt <- suppressWarnings(as.integer(results[i, ]$problemType))
            raw_mode <- tolower(trimws(as.character((queueOptions[[1]]$outcomeMode %||% resampleOptions[[1]]$outcomeMode) %||% "")[1]))
            if (!(raw_mode %in% c("classification", "regression", "survival"))) {
                raw_mode <- if (!is.na(raw_pt) && raw_pt == 2L) "regression" else if (!is.na(raw_pt) && raw_pt == 4L) "survival" else "classification"
            }
            surv_col <- extractQueueColumnRemapped(queueOptions[[1]]$survivalTimeColumn %||% resampleOptions[[1]]$survivalTimeColumn %||% queueOptions[[1]]$survivalTime)
            grp_col <- extractQueueColumnRemapped(queueOptions[[1]]$groupColumn %||% resampleOptions[[1]]$groupColumn)
            imb_samp <- tolower(trimws(as.character((queueOptions[[1]]$imbalanceSampling %||% resampleOptions[[1]]$imbalanceSampling) %||% "none")[1]))
            if (!(imb_samp %in% c("none", "down", "up", "smote")) || !identical(raw_mode, "classification")) {
                imb_samp <- "none"
            }
            parent_rid <- suppressWarnings(as.integer(results[i, ]$parentResampleID))
            if (is.na(parent_rid) || parent_rid <= 0L) parent_rid <- NULL
            
            datasets[[i]] <- list(
                    queueID = queueID,
                    resampleID = resampleID,
                    resampleChildID = resampleChildID,
                    dataSource = as.integer(results[i, ]$dataSource),
                    parentResampleID = parent_rid,
                    problemType = if (!is.na(raw_pt)) raw_pt else 1L,
                    outcomeMode = raw_mode,
                    survivalTime = surv_col,
                    survivalTimeColumn = surv_col,
                    groupColumn = grp_col,
                    imbalanceSampling = imb_samp,
                    permuteLabels = isTRUE(queueOptions[[1]]$permuteLabels) || identical(as.integer(results[i, ]$dataSource), 3L),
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

