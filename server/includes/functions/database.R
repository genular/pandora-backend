#' @title  db.checkUserAuthToken
#' @description Checks if a browser session token (64-hex, matched as sha256:<hex>) or personal API key (pdr_live_<48-hex>) is valid in MariaDB
#' @param auth_token Raw header token string
#' @return data.frame with columns id, uid, salt, account_type, is_admin, auth_type (0 rows if invalid)
db.checkUserAuthToken <- function(auth_token){
    empty_df <- data.frame(
        id = integer(0),
        uid = integer(0),
        salt = character(0),
        account_type = integer(0),
        is_admin = logical(0),
        auth_type = character(0),
        stringsAsFactors = FALSE
    )
    if (is.null(auth_token) || length(auth_token) != 1L || is.na(auth_token)) {
        return(empty_df)
    }
    tok <- trimws(as.character(auth_token))
    if (!nzchar(tok)) {
        return(empty_df)
    }

    attach_role_cols <- function(df) {
        if (!is.data.frame(df) || nrow(df) == 0L) {
            return(empty_df)
        }
        acct <- suppressWarnings(as.integer(df$account_type))
        acct[is.na(acct)] <- 2L
        df$account_type <- acct
        df$is_admin <- (acct == 1L)
        df
    }

    if (grepl("^pdr_live_[a-f0-9]{48}$", tok)) {
        return(tryCatch({
            key_hash <- tolower(digest::digest(tok, algo = "sha256", serialize = FALSE))
            sql <- "SELECT k.id AS id, k.uid AS uid, u.salt AS salt, COALESCE(ud.account_type, 2) AS account_type, 'api_key' AS auth_type FROM `users_api_keys` k INNER JOIN `users` u ON k.uid = u.id LEFT JOIN `users_details` ud ON ud.uid = u.id WHERE k.key_hash = ?key_hash AND COALESCE(u.email_status, 0) >= 0 AND (k.expires_at IS NULL OR k.expires_at > NOW()) LIMIT 1;"
            query <- sqlInterpolate(databasePool, sql, key_hash = key_hash)
            results <- dbGetQuery(databasePool, query)
            if (is.data.frame(results) && nrow(results) > 0L) {
                invisible(tryCatch({
                    touch_sql <- "UPDATE `users_api_keys` SET last_used_at = NOW() WHERE id = ?key_id AND (last_used_at IS NULL OR last_used_at < DATE_SUB(NOW(), INTERVAL 60 SECOND));"
                    touch_query <- sqlInterpolate(databasePool, touch_sql, key_id = as.integer(results$id[1]))
                    dbExecute(databasePool, touch_query)
                }, error = function(e) NULL))
                return(attach_role_cols(results))
            }
            empty_df
        }, error = function(e) empty_df))
    }

    if (grepl("^[a-f0-9]{64}$", tok)) {
        return(tryCatch({
            session_hash <- paste0("sha256:", tolower(digest::digest(tok, algo = "sha256", serialize = FALSE)))
            sql <- "SELECT us.id AS id, us.uid AS uid, u.salt AS salt, COALESCE(ud.account_type, 2) AS account_type, 'session' AS auth_type FROM `users_sessions` us INNER JOIN `users` u ON us.uid = u.id LEFT JOIN `users_details` ud ON ud.uid = u.id WHERE us.session = ?session_hash AND COALESCE(u.email_status, 0) >= 0 AND (us.expires_at IS NULL OR us.expires_at > NOW()) LIMIT 1;"
            query <- sqlInterpolate(databasePool, sql, session_hash = session_hash)
            results <- dbGetQuery(databasePool, query)
            attach_role_cols(results)
        }, error = function(e) empty_df))
    }

    return(empty_df)
}

.pandora_db_state <- new.env(parent = emptyenv())

pandora_random_hex <- function(n_bytes = 24L) {
    n_int <- max(8L, min(64L, as.integer(n_bytes)[1L]))
    raw_b <- tryCatch(
        openssl::rand_bytes(n_int),
        error = function(e) {
            con <- file("/dev/urandom", "rb")
            on.exit(close(con), add = TRUE)
            readBin(con, "raw", n = n_int)
        }
    )
    paste(sprintf("%02x", as.integer(raw_b)), collapse = "")
}

pandora_make_scoped_hash <- function(seed_obj, uid = NULL, prefix = "", hex_len = 32L) {
    eff_uid <- if (!is.null(uid)) uid else getOption("pandora.current_uid", 0L)
    uid_int <- suppressWarnings(as.integer(if (length(eff_uid) >= 1L) eff_uid[1L] else 0L))
    if (is.na(uid_int) || uid_int < 0L) uid_int <- 0L
    sec <- if (exists("pandora_cache_secret", mode = "function")) pandora_cache_secret() else ""
    raw_hex <- tolower(digest::digest(list(uid = uid_int, secret = sec, payload = seed_obj), algo = "sha256"))
    n_hex <- max(16L, min(64L, as.integer(hex_len)[1L]))
    paste0(prefix, substr(raw_hex, 1L, n_hex))
}

pandora_is_valid_artifact_hash <- function(h) {
    is.character(h) && length(h) == 1L && !is.na(h) &&
        nchar(h) >= 8L && nchar(h) <= 128L &&
        !grepl("..", h, fixed = TRUE) &&
        grepl("^[A-Za-z0-9_.-]+$", h) &&
        identical(basename(h), h)
}

pandora_is_path_under_dir <- function(file_path, base_dir) {
    if (is.null(file_path) || !is.character(file_path) || length(file_path) != 1L || is.na(file_path) || !nzchar(file_path)) {
        return(FALSE)
    }
    if (is.null(base_dir) || !is.character(base_dir) || length(base_dir) != 1L || is.na(base_dir) || !nzchar(base_dir)) {
        return(FALSE)
    }
    if (!dir.exists(base_dir)) {
        return(FALSE)
    }
    root_real <- sub("/+$", "", normalizePath(base_dir, winslash = "/", mustWork = TRUE))
    file_real <- tryCatch(normalizePath(file_path, winslash = "/", mustWork = TRUE), error = function(e) "")
    nzchar(file_real) && startsWith(file_real, paste0(root_real, "/"))
}

pandora_ensure_temp_artifacts_table <- function(conn = databasePool) {
    if (isTRUE(.pandora_db_state$temp_artifacts_ready)) {
        return(invisible(TRUE))
    }
    ddl <- "CREATE TABLE IF NOT EXISTS temp_artifacts (id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT, object_hash VARCHAR(128) NOT NULL, uid INT NOT NULL, file_path VARCHAR(1024) NOT NULL, mime_type VARCHAR(128) NOT NULL DEFAULT 'application/octet-stream', expires_at DATETIME NOT NULL, created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (id), UNIQUE KEY uniq_temp_artifact_hash_uid (object_hash, uid), KEY idx_temp_artifact_exp (expires_at)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;"
    ok <- isTRUE(tryCatch({
        DBI::dbExecute(conn, ddl)
        TRUE
    }, error = function(e) FALSE))
    if (ok) {
        .pandora_db_state$temp_artifacts_ready <- TRUE
    }
    invisible(ok)
}

pandora_register_temp_artifact <- function(uid, file_path, mime_type = "application/octet-stream", object_hash = NULL, ttl_sec = 172800L) {
    uid_int <- suppressWarnings(as.integer(if (!is.null(uid) && length(uid) >= 1L) uid[1L] else NA_integer_))
    if (is.na(uid_int) || uid_int <= 0L) {
        return(NULL)
    }
    if (is.null(file_path) || !is.character(file_path) || length(file_path) != 1L || is.na(file_path) || !nzchar(file_path)) {
        return(NULL)
    }
    if (!file.exists(file_path) || dir.exists(file_path)) {
        return(NULL)
    }
    lnk <- tryCatch(Sys.readlink(file_path), error = function(e) NA_character_)
    if (is.na(lnk) || nzchar(lnk)) {
        return(NULL)
    }
    in_plots <- exists("PLOTS_CACHE_DIR", inherits = TRUE) && pandora_is_path_under_dir(file_path, base::get("PLOTS_CACHE_DIR", inherits = TRUE))
    in_temp <- exists("TEMP_DIR", inherits = TRUE) && pandora_is_path_under_dir(file_path, base::get("TEMP_DIR", inherits = TRUE))
    if (!in_plots && !in_temp) {
        return(NULL)
    }
    real_path <- normalizePath(file_path, winslash = "/", mustWork = TRUE)
    if (is.null(object_hash) || length(object_hash) < 1L || is.na(object_hash[1L]) || !nzchar(trimws(as.character(object_hash[1L])))) {
        object_hash <- pandora_random_hex(24L)
    } else {
        object_hash <- trimws(as.character(object_hash[1L]))
    }
    if (!pandora_is_valid_artifact_hash(object_hash)) {
        return(NULL)
    }
    mt <- if (is.character(mime_type) && length(mime_type) >= 1L && !is.na(mime_type[1L]) && nzchar(trimws(mime_type[1L]))) {
        substr(gsub("[\r\n;]+.*$", "", trimws(mime_type[1L])), 1L, 128L)
    } else {
        "application/octet-stream"
    }
    ttl_int <- suppressWarnings(as.integer(ttl_sec)[1L])
    if (is.na(ttl_int)) ttl_int <- 172800L
    ttl_int <- max(60L, min(604800L, ttl_int))

    if (!pandora_ensure_temp_artifacts_table(databasePool)) {
        return(NULL)
    }
    ok <- isTRUE(tryCatch({
        sql <- "INSERT INTO `temp_artifacts` (`object_hash`, `uid`, `file_path`, `mime_type`, `expires_at`) VALUES (?object_hash, ?uid, ?file_path, ?mime_type, DATE_ADD(NOW(), INTERVAL ?ttl_sec SECOND)) ON DUPLICATE KEY UPDATE `file_path` = VALUES(`file_path`), `mime_type` = VALUES(`mime_type`), `expires_at` = VALUES(`expires_at`);"
        q <- DBI::sqlInterpolate(
            databasePool,
            sql,
            object_hash = object_hash,
            uid = uid_int,
            file_path = real_path,
            mime_type = mt,
            ttl_sec = ttl_int
        )
        DBI::dbExecute(databasePool, q)
        invisible(tryCatch(DBI::dbExecute(databasePool, "DELETE FROM `temp_artifacts` WHERE `expires_at` < NOW() LIMIT 200;"), error = function(e) NULL))
        TRUE
    }, error = function(e) FALSE))
    if (ok) object_hash else NULL
}

pandora_lookup_temp_artifact <- function(uid, object_hash) {
    uid_int <- suppressWarnings(as.integer(if (!is.null(uid) && length(uid) >= 1L) uid[1L] else NA_integer_))
    if (is.na(uid_int) || uid_int <= 0L || !pandora_is_valid_artifact_hash(object_hash)) {
        return(NULL)
    }
    if (!pandora_ensure_temp_artifacts_table(databasePool)) {
        return(NULL)
    }
    res <- tryCatch({
        sql <- "SELECT `object_hash`, `uid`, `file_path`, `mime_type`, `expires_at` FROM `temp_artifacts` WHERE `object_hash` = ?object_hash AND `uid` = ?uid AND `expires_at` > NOW() LIMIT 1;"
        q <- DBI::sqlInterpolate(databasePool, sql, object_hash = object_hash, uid = uid_int)
        DBI::dbGetQuery(databasePool, q)
    }, error = function(e) NULL)
    if (is.data.frame(res) && nrow(res) == 1L) res else NULL
}

pandora_parse_positive_ids <- function(raw_ids) {
    if (is.null(raw_ids) || length(raw_ids) == 0L) {
        return(NULL)
    }
    items <- raw_ids
    if (is.character(items) && length(items) == 1L) {
        tr <- trimws(items)
        if (!nzchar(tr)) {
            return(NULL)
        }
        if (startsWith(tr, "[")) {
            parsed <- tryCatch(jsonlite::fromJSON(tr, simplifyVector = TRUE), error = function(e) NULL)
            if (is.null(parsed) || is.data.frame(parsed)) {
                return(NULL)
            }
            items <- parsed
        } else if (grepl(",", tr, fixed = TRUE)) {
            items <- trimws(unlist(strsplit(tr, ",", fixed = TRUE), use.names = FALSE))
        }
    }
    if (is.list(items)) {
        if (length(items) == 0L) {
            return(NULL)
        }
        if (any(vapply(items, function(el) is.null(el) || is.list(el) || length(el) != 1L, logical(1)))) {
            return(NULL)
        }
        items <- unlist(items, use.names = FALSE)
    }
    if (length(items) == 0L || is.logical(items)) {
        return(NULL)
    }
    if (is.character(items)) {
        items <- trimws(items)
        if (any(is.na(items) | !grepl("^[0-9]+$", items))) {
            return(NULL)
        }
        nums <- suppressWarnings(as.numeric(items))
    } else if (is.numeric(items)) {
        nums <- as.numeric(items)
        if (any(is.na(nums) | !is.finite(nums) | nums != floor(nums))) {
            return(NULL)
        }
    } else {
        return(NULL)
    }
    if (any(is.na(nums) | !is.finite(nums) | nums < 1 | nums > .Machine$integer.max)) {
        return(NULL)
    }
    unique(as.integer(nums))
}

pandora_require_auth <- function(req, res) {
    uid <- if (!is.null(req) && !is.null(req$uid) && length(req$uid) == 1L) {
        suppressWarnings(as.integer(req$uid))
    } else {
        NA_integer_
    }
    if (is.na(uid) || uid <= 0L) {
        if (!is.null(res)) res$status <- 401L
        return(FALSE)
    }
    TRUE
}

pandora_require_admin <- function(req, res) {
    if (!pandora_require_auth(req, res)) {
        return(FALSE)
    }
    if (!isTRUE(req$is_admin)) {
        if (!is.null(res)) res$status <- 403L
        return(FALSE)
    }
    TRUE
}

.pandora_check_owned_count <- function(req, res, raw_ids, sql_template, allow_admin = FALSE) {
    if (!pandora_require_auth(req, res)) {
        return(FALSE)
    }
    ids <- pandora_parse_positive_ids(raw_ids)
    if (is.null(ids) || length(ids) == 0L) {
        if (!is.null(res)) res$status <- 403L
        return(FALSE)
    }
    if (isTRUE(allow_admin) && isTRUE(req$is_admin)) {
        return(TRUE)
    }
    id_csv <- paste(as.integer(ids), collapse = ", ")
    sql <- sprintf(sql_template, id_csv)
    cnt <- tryCatch({
        q <- DBI::sqlInterpolate(databasePool, sql, uid = as.integer(req$uid))
        df <- DBI::dbGetQuery(databasePool, q)
        if (is.data.frame(df) && nrow(df) == 1L) suppressWarnings(as.integer(df$cnt[1L])) else NA_integer_
    }, error = function(e) NA_integer_)
    if (is.na(cnt) || cnt != length(ids)) {
        if (!is.null(res)) res$status <- 403L
        return(FALSE)
    }
    TRUE
}

pandora_assert_owns_files <- function(req, res, file_ids, allow_admin = FALSE) {
    .pandora_check_owned_count(
        req, res, file_ids,
        "SELECT COUNT(DISTINCT id) AS cnt FROM `users_files` WHERE id IN (%s) AND uid = ?uid;",
        allow_admin = allow_admin
    )
}

pandora_assert_owns_queues <- function(req, res, queue_ids, allow_admin = FALSE) {
    .pandora_check_owned_count(
        req, res, queue_ids,
        "SELECT COUNT(DISTINCT id) AS cnt FROM `dataset_queue` WHERE id IN (%s) AND uid = ?uid;",
        allow_admin = allow_admin
    )
}

pandora_assert_owns_resamples <- function(req, res, resample_ids, allow_admin = FALSE) {
    .pandora_check_owned_count(
        req, res, resample_ids,
        "SELECT COUNT(DISTINCT dr.id) AS cnt FROM `dataset_resamples` dr INNER JOIN `dataset_queue` dq ON dq.id = dr.dqid WHERE dr.id IN (%s) AND dq.uid = ?uid;",
        allow_admin = allow_admin
    )
}

pandora_assert_owns_models <- function(req, res, model_ids, allow_admin = FALSE) {
    .pandora_check_owned_count(
        req, res, model_ids,
        "SELECT COUNT(DISTINCT m.id) AS cnt FROM `models` m INNER JOIN `dataset_resamples` dr ON dr.id = m.drid INNER JOIN `dataset_queue` dq ON dq.id = dr.dqid WHERE m.id IN (%s) AND dq.uid = ?uid;",
        allow_admin = allow_admin
    )
}

pandora_clamp_plot_dims <- function(plot_size, aspect_ratio, default_size = 12, default_ratio = 1) {
    ps <- suppressWarnings(as.numeric(if (!is.null(plot_size) && length(plot_size) >= 1L) plot_size[1L] else NA_real_))
    if (length(ps) != 1L || is.na(ps) || !is.finite(ps)) {
        ps <- default_size
    }
    ps <- min(24, max(4, ps))

    ar <- suppressWarnings(as.numeric(if (!is.null(aspect_ratio) && length(aspect_ratio) >= 1L) aspect_ratio[1L] else NA_real_))
    if (length(ar) != 1L || is.na(ar) || !is.finite(ar)) {
        ar <- default_ratio
    }
    ar <- min(3.0, max(0.3, ar))

    list(plot_size = ps, aspect_ratio = ar)
}

pandora_neutralize_csv_vec <- function(x) {
    if (length(x) == 0L) return(x)
    s <- as.character(x)
    non_na <- !is.na(s)
    if (!any(non_na)) return(s)
    vals <- s[non_na]
    starts_danger <- grepl("^[=+\\-@\t\r]", vals, perl = TRUE)
    is_num_lit <- grepl("^[+-]?(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?$", vals, perl = TRUE)
    needs_quote <- starts_danger & !is_num_lit
    if (any(needs_quote)) {
        vals[needs_quote] <- paste0("'", vals[needs_quote])
        s[non_na] <- vals
    }
    s
}

pandora_neutralize_csv_df <- function(df) {
    if (is.matrix(df)) {
        if (is.character(df)) {
            df[] <- pandora_neutralize_csv_vec(df)
        }
        cn <- colnames(df)
        if (!is.null(cn)) colnames(df) <- pandora_neutralize_csv_vec(cn)
        return(df)
    }
    if (!is.data.frame(df)) {
        return(df)
    }
    for (j in seq_along(df)) {
        col <- df[[j]]
        if (is.character(col)) {
            df[[j]] <- pandora_neutralize_csv_vec(col)
        } else if (is.factor(col)) {
            levels(col) <- pandora_neutralize_csv_vec(levels(col))
            df[[j]] <- col
        }
    }
    cn <- names(df)
    if (!is.null(cn)) {
        names(df) <- pandora_neutralize_csv_vec(cn)
    }
    df
}

#' @title  db.getTotalCount
#' @description Return total count of data from mysql table
#' @param tables
#' @param where_clause
#' @return list of integer counts keyed by table name
db.getTotalCount <- function(tables, where_clause = NULL){
    data_count <- list()
    for (table in as.character(tables)) {
        if (is.na(table) || !grepl("^[A-Za-z0-9_]+$", table)) {
            stop(paste0("db.getTotalCount: invalid table identifier: ", table))
        }
        sql <- paste0("SELECT COUNT(*) AS cnt FROM `", table, "`")
        if (!is.null(where_clause)) {
            stop("db.getTotalCount: raw SQL where_clause is disallowed")
        }
        results <- dbGetQuery(databasePool, paste0(sql, ";"))
        data_count[[table]] <- if (is.data.frame(results) && nrow(results) > 0L) as.numeric(results$cnt[1L]) else 0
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
        if (length(obj) >= 1L && is.character(obj[[1]])) {
            val <- trimws(as.character(obj[[1]][1]))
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
            WHERE dataset_queue.id = ?queueID AND dataset_queue.status IN(1,3,4,8)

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

            raw_mtl <- suppressWarnings(as.numeric(if (is.null(r_opts[["modelProcessingTimeLimit"]])) 300 else r_opts$modelProcessingTimeLimit)[1L])
            if (is.na(raw_mtl) || !is.finite(raw_mtl) || raw_mtl <= 0) {
                modelProcessingTimeLimit <- 300
            } else {
                modelProcessingTimeLimit <- min(3600, max(10, raw_mtl))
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

            outcome_col <- extractQueueColumnRemapped(r_opts$outcome)
            survival_time_col <- extractQueueColumnRemapped(q_opts$survivalTimeColumn %||% r_opts$survivalTimeColumn %||% q_opts$survivalTime)
            group_col <- extractQueueColumnRemapped(q_opts$groupColumn %||% r_opts$groupColumn)
            time_col <- extractQueueColumnRemapped(r_opts$timeColumn %||% q_opts$timeColumn %||% q_opts$time_series %||% q_opts$timeSeriesDate)
            batch_col <- extractQueueColumnRemapped(r_opts$batchColumn %||% q_opts$batchColumn)

            batch_method_raw <- tolower(trimws(as.character((r_opts$batchAdjustMethod %||% q_opts$batchAdjustMethod %||% r_opts$batchMethod %||% q_opts$batchMethod) %||% "none")[1L]))
            batch_method <- if (batch_method_raw %in% c("none", "eb_combat", "location_only", "ols_residualize", "combat_plus_ols")) batch_method_raw else "none"

            extract_remapped_vec <- function(obj) {
                if (is.null(obj) || length(obj) == 0L) return(character(0))
                out <- character(0)
                if (is.data.frame(obj)) {
                    if ("remapped" %in% names(obj)) out <- as.character(obj$remapped)
                } else if (is.list(obj)) {
                    if (!is.null(obj$remapped)) {
                        out <- as.character(obj$remapped)
                    } else {
                        out <- unlist(lapply(obj, function(x) {
                            if (is.list(x) && !is.null(x$remapped)) as.character(x$remapped)
                            else if (is.character(x)) as.character(x)
                            else character(0)
                        }), use.names = FALSE)
                    }
                } else if (is.character(obj)) {
                    out <- as.character(obj)
                }
                out <- unique(trimws(out))
                out[!is.na(out) & nzchar(out)]
            }
            resid_covs <- setdiff(extract_remapped_vec(r_opts$residualizeCovariates %||% q_opts$residualizeCovariates), c(outcome_col, survival_time_col))

            cv_raw <- if (is.list(q_opts$cvConfig)) q_opts$cvConfig else if (is.list(r_opts$cvConfig)) r_opts$cvConfig else list()
            cv_method_raw <- tolower(trimws(as.character((cv_raw$cvMethod %||% cv_raw$method %||% q_opts$cvMethod %||% r_opts$cvMethod) %||% "repeatedcv")[1L]))
            cv_method <- if (cv_method_raw %in% c("repeatedcv", "cv")) cv_method_raw else "repeatedcv"
            cv_folds_raw <- suppressWarnings(as.integer((cv_raw$cvFolds %||% cv_raw$folds %||% cv_raw$number %||% q_opts$cvFolds %||% r_opts$cvFolds) %||% 10L)[1L])
            cv_folds <- if (is.na(cv_folds_raw)) 10L else max(3L, min(10L, cv_folds_raw))
            cv_repeats_raw <- suppressWarnings(as.integer((cv_raw$cvRepeats %||% cv_raw$repeats %||% q_opts$cvRepeats %||% r_opts$cvRepeats) %||% 2L)[1L])
            cv_repeats <- if (is.na(cv_repeats_raw)) 2L else max(1L, min(5L, cv_repeats_raw))
            if (identical(cv_method, "cv")) cv_repeats <- 1L
            cv_config <- list(cvMethod = cv_method, cvFolds = cv_folds, cvRepeats = cv_repeats)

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

            features_vec <- unique(as.character(unlist(r_opts$features)))
            features_vec <- features_vec[!is.na(features_vec) & nzchar(features_vec)]
            features_vec <- setdiff(features_vec, c(outcome_col, survival_time_col, group_col, time_col, batch_col, resid_covs, ".pandora_orig_row"))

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
                    timeColumn = time_col,
                    batchColumn = batch_col,
                    batchAdjustMethod = batch_method,
                    residualizeCovariates = resid_covs,
                    cvConfig = cv_config,
                    subjects = r_opts$subjects,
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
    query <- "SELECT id FROM models WHERE drid = ?resampleID AND mpid = ?modelID AND status IN (0, 1, 3) LIMIT 1;"
    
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

