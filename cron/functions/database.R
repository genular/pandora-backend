.pandora_cron_db_state <- new.env(parent = emptyenv())
.pandora_cron_db_state$schema_attempted <- FALSE
.pandora_cron_db_state$lease_enabled <- TRUE
.pandora_cron_db_state$lease_warned <- FALSE
.pandora_cron_db_state$skip_locked_supported <- TRUE
.pandora_cron_db_state$attempt_cols_enabled <- TRUE

pandora_is_mysql_dup_schema_err <- function(msg) {
    txt <- tolower(as.character(msg %||% "")[1L])
    grepl("\\b(1060|1061)\\b|duplicate column name|duplicate key name", txt, perl = TRUE)
}

pandora_is_missing_lease_col_err <- function(msg) {
    txt <- tolower(as.character(msg %||% "")[1L])
    grepl("\\b1054\\b|unknown column", txt, perl = TRUE) &&
        grepl("claimed_by|claimed_at|heartbeat_at|lease_expires_at", txt, perl = TRUE)
}

pandora_is_skip_locked_syntax_err <- function(msg) {
    txt <- tolower(as.character(msg %||% "")[1L])
    grepl("\\b1064\\b|syntax error", txt, perl = TRUE) &&
        grepl("skip locked|locked", txt, perl = TRUE)
}

pandora_normalize_worker_id <- function(worker_id) {
    if (is.null(worker_id) || length(worker_id) == 0L || is.na(worker_id[1L])) {
        return("")
    }
    wid <- trimws(as.character(worker_id[1L]))
    if (!nzchar(wid)) return("")
    substr(wid, 1L, 128L)
}

pandora_normalize_lease_sec <- function(lease_sec, default_sec = 900L) {
    val <- suppressWarnings(as.integer(lease_sec)[1L])
    if (is.na(val) || !is.finite(val) || val < 60L) {
        val <- as.integer(default_sec)
    }
    max(60L, val)
}

pandora_format_queue_entry <- function(results) {
    queue <- list()
    if (is.data.frame(results) && nrow(results) > 0L) {
        packages <- as.numeric(jsonlite::fromJSON(results[1L, ]$packages)$packageID)
        queue <- list(
            "queueID" = results[1L, ]$id,
            "uid" = as.integer(results[1L, ]$uid),
            "queueName" = as.character(results[1L, ]$name),
            "internalServerID" = 0,
            "packages" = packages,
            "initialization_time" = NULL,
            "selectedOptions" = jsonlite::fromJSON(results[1L, ]$selectedOptions)
        )
    }
    queue
}

pandora_warn_lease_fallback_once <- function() {
    .pandora_cron_db_state$lease_enabled <- FALSE
    if (!isTRUE(.pandora_cron_db_state$lease_warned)) {
        .pandora_cron_db_state$lease_warned <- TRUE
        cat("===> WARNING: dataset_queue lease columns unavailable (insufficient DB privileges or unmigrated schema); serializing queue claims via GET_LOCK('pandora_claim_queue', 5)\r\n")
    }
}

pandora_claim_queue_serialized_legacy <- function() {
    conn <- pool::poolCheckout(databasePool)
    on.exit(pool::poolReturn(conn), add = TRUE)

    got_advisory <- FALSE
    on.exit({
        if (isTRUE(got_advisory)) {
            try(DBI::dbGetQuery(conn, "SELECT RELEASE_LOCK('pandora_claim_queue') AS rel;"), silent = TRUE)
        }
    }, add = TRUE)

    claimed_df <- DBI::dbWithTransaction(conn, {
        lck <- DBI::dbGetQuery(conn, "SELECT GET_LOCK('pandora_claim_queue', 5) AS got;")
        got_val <- if (is.data.frame(lck) && nrow(lck) >= 1L) suppressWarnings(as.integer(lck$got[1L])) else 0L
        if (is.na(got_val) || got_val != 1L) {
            return(data.frame())
        }
        got_advisory <<- TRUE

        cand <- DBI::dbGetQuery(
            conn,
            paste(
                "SELECT dq.id, dq.uid, dq.name, dq.packages, dq.selectedOptions",
                "FROM dataset_queue dq",
                "WHERE dq.status IN (1, 3, 4, 8)",
                "ORDER BY CASE WHEN dq.status = 4 THEN 1 ELSE 0 END ASC,",
                "         COALESCE(dq.updated, '1970-01-01 00:00:00') ASC,",
                "         dq.id ASC",
                "LIMIT 1 FOR UPDATE"
            )
        )
        if (!is.data.frame(cand) || nrow(cand) < 1L) {
            data.frame()
        } else {
            qid <- suppressWarnings(as.integer(cand$id[1L]))
            if (is.na(qid) || qid <= 0L) {
                data.frame()
            } else {
                upd_q <- DBI::sqlInterpolate(
                    conn,
                    "UPDATE dataset_queue SET status = 3, updated = NOW() WHERE id = ?qid AND status IN (1, 3, 4, 8);",
                    qid = qid
                )
                DBI::dbExecute(conn, upd_q)
                cand[1L, , drop = FALSE]
            }
        }
    })

    pandora_format_queue_entry(claimed_df)
}

#' @title getProcessingEntries
#' @description Legacy serialized queue claimer when lease columns are unavailable.
#' Serializes claiming via GET_LOCK('pandora_claim_queue', 5) + FOR UPDATE inside a transaction.
#' @return list formatted queue payload matching cron/main.R serverData (empty list if idle)
getProcessingEntries <- function(){
    pandora_claim_queue_serialized_legacy()
}

#' @title Atomically claim the next eligible queue with per-user round-robin fairness and worker leasing
#' @description Inside a single InnoDB transaction, computes per-uid active lease counts and per-uid
#' last_served_at (MAX(COALESCE(heartbeat_at, claimed_at, updated))), then locks and claims one
#' eligible queue ordered by (active_leases_for_uid ASC, last_served_for_uid ASC, dq.id ASC) via
#' FOR UPDATE SKIP LOCKED (or GET_LOCK('pandora_claim_queue', 5) + FOR UPDATE on MariaDB < 10.6 / unmigrated DBs).
#' @param worker_id Unique slot worker identity (host:slotN:pid, truncated to 128 chars)
#' @param initial_lease_sec Lease duration in seconds (default 900L, min 60L)
#' @return list formatted queue payload matching getProcessingEntries() (empty list if none claimed)
db.apps.claimNextQueue <- function(worker_id, initial_lease_sec = 900L) {
    wid <- pandora_normalize_worker_id(worker_id)
    if (!nzchar(wid)) {
        stop("db.apps.claimNextQueue requires a non-empty worker_id")
    }
    lease_i <- pandora_normalize_lease_sec(initial_lease_sec, default_sec = 900L)

    if (!isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(pandora_claim_queue_serialized_legacy())
    }

    attempt_claim <- function() {
        conn <- pool::poolCheckout(databasePool)
        on.exit(pool::poolReturn(conn), add = TRUE)

        got_advisory <- FALSE
        on.exit({
            if (isTRUE(got_advisory)) {
                try(DBI::dbGetQuery(conn, "SELECT RELEASE_LOCK('pandora_claim_queue') AS rel;"), silent = TRUE)
            }
        }, add = TRUE)

        acquire_claim_advisory_lock <- function() {
            if (isTRUE(got_advisory)) return(TRUE)
            lck <- DBI::dbGetQuery(conn, "SELECT GET_LOCK('pandora_claim_queue', 5) AS got;")
            got_val <- if (is.data.frame(lck) && nrow(lck) >= 1L) suppressWarnings(as.integer(lck$got[1L])) else 0L
            if (!is.na(got_val) && got_val == 1L) {
                got_advisory <<- TRUE
                return(TRUE)
            }
            FALSE
        }

        DBI::dbWithTransaction(conn, {
            if (!isTRUE(.pandora_cron_db_state$skip_locked_supported)) {
                if (!acquire_claim_advisory_lock()) {
                    return(data.frame())
                }
            }

            fairness_sql <- paste(
                "SELECT",
                "    dq_u.uid AS uid,",
                "    SUM(CASE WHEN dq_u.status IN (1, 3, 4, 8) AND dq_u.claimed_by IS NOT NULL AND dq_u.lease_expires_at >= NOW() THEN 1 ELSE 0 END) AS active_cnt,",
                "    DATE_FORMAT(MAX(COALESCE(dq_u.heartbeat_at, dq_u.claimed_at, dq_u.updated)), '%Y-%m-%d %H:%i:%s') AS last_served_at",
                "FROM dataset_queue dq_u",
                "WHERE dq_u.uid IN (",
                "    SELECT DISTINCT uid FROM dataset_queue WHERE status IN (1, 3, 4, 8) AND uid IS NOT NULL",
                ")",
                "GROUP BY dq_u.uid"
            )
            fairness_df <- DBI::dbGetQuery(conn, fairness_sql)

            order_terms <- character(0)
            if (is.data.frame(fairness_df) && nrow(fairness_df) > 0L) {
                u_vals <- suppressWarnings(as.integer(fairness_df$uid))
                c_vals <- suppressWarnings(as.integer(fairness_df$active_cnt))
                s_vals <- as.character(fairness_df$last_served_at)

                keep_active <- !is.na(u_vals) & !is.na(c_vals) & c_vals > 0L
                if (any(keep_active)) {
                    when_active <- sprintf("WHEN %d THEN %d", u_vals[keep_active], c_vals[keep_active])
                    order_terms <- c(order_terms, paste0("CASE dq.uid ", paste(when_active, collapse = " "), " ELSE 0 END ASC"))
                }

                keep_served <- !is.na(u_vals) & !is.na(s_vals) & nzchar(trimws(s_vals))
                if (any(keep_served)) {
                    quoted_ts <- vapply(
                        s_vals[keep_served],
                        function(ts) as.character(DBI::dbQuoteString(conn, trimws(ts))),
                        character(1)
                    )
                    when_served <- sprintf("WHEN %d THEN %s", u_vals[keep_served], quoted_ts)
                    order_terms <- c(
                        order_terms,
                        paste0(
                            "COALESCE(CASE dq.uid ",
                            paste(when_served, collapse = " "),
                            " ELSE NULL END, '1970-01-01 00:00:00') ASC"
                        )
                    )
                }
            }
            order_terms <- c(order_terms, "dq.id ASC")

            base_select <- paste(
                "SELECT dq.id, dq.uid, dq.name, dq.packages, dq.selectedOptions",
                "FROM dataset_queue dq",
                "WHERE dq.status IN (1, 3, 4, 8)",
                "  AND (dq.claimed_by IS NULL OR dq.lease_expires_at < NOW())",
                paste("ORDER BY", paste(order_terms, collapse = ", ")),
                "LIMIT 1"
            )

            cand <- if (isTRUE(.pandora_cron_db_state$skip_locked_supported)) {
                tryCatch(
                    DBI::dbGetQuery(conn, paste(base_select, "FOR UPDATE SKIP LOCKED")),
                    error = function(e) {
                        if (pandora_is_skip_locked_syntax_err(conditionMessage(e))) {
                            .pandora_cron_db_state$skip_locked_supported <- FALSE
                            if (!acquire_claim_advisory_lock()) {
                                return(data.frame())
                            }
                            DBI::dbGetQuery(conn, paste(base_select, "FOR UPDATE"))
                        } else {
                            stop(e)
                        }
                    }
                )
            } else {
                DBI::dbGetQuery(conn, paste(base_select, "FOR UPDATE"))
            }

            if (!is.data.frame(cand) || nrow(cand) < 1L) {
                data.frame()
            } else {
                qid <- suppressWarnings(as.integer(cand$id[1L]))
                if (is.na(qid) || qid <= 0L) {
                    data.frame()
                } else {
                    upd_sql <- paste(
                        "UPDATE dataset_queue",
                        "SET status = CASE WHEN status = 1 THEN 3 ELSE status END,",
                        "    claimed_by = ?wid,",
                        "    claimed_at = COALESCE(claimed_at, NOW()),",
                        "    heartbeat_at = NOW(),",
                        "    lease_expires_at = DATE_ADD(NOW(), INTERVAL ?lease SECOND)",
                        "WHERE id = ?qid",
                        "  AND status IN (1, 3, 4, 8)",
                        "  AND (claimed_by IS NULL OR lease_expires_at < NOW())"
                    )
                    upd_q <- DBI::sqlInterpolate(conn, upd_sql, wid = wid, lease = lease_i, qid = qid)
                    affected <- suppressWarnings(as.integer(DBI::dbExecute(conn, upd_q)))
                    if (!is.na(affected) && affected == 1L) {
                        cand[1L, , drop = FALSE]
                    } else {
                        data.frame()
                    }
                }
            }
        })
    }

    fallback_used <- FALSE
    claimed_row <- tryCatch(
        attempt_claim(),
        error = function(e) {
            if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
                if (!isTRUE(.pandora_cron_db_state$schema_attempted)) {
                    pandora_ensure_telemetry_schema(databasePool)
                    if (isTRUE(.pandora_cron_db_state$lease_enabled)) {
                        return(tryCatch(
                            attempt_claim(),
                            error = function(e2) {
                                if (pandora_is_missing_lease_col_err(conditionMessage(e2))) {
                                    pandora_warn_lease_fallback_once()
                                    fallback_used <<- TRUE
                                    data.frame()
                                } else {
                                    stop(e2)
                                }
                            }
                        ))
                    }
                }
                pandora_warn_lease_fallback_once()
                fallback_used <<- TRUE
                return(data.frame())
            }
            stop(e)
        }
    )

    if (isTRUE(fallback_used)) {
        return(pandora_claim_queue_serialized_legacy())
    }
    if (!is.data.frame(claimed_row) || nrow(claimed_row) < 1L) {
        return(list())
    }

    tryCatch(
        pandora_format_queue_entry(claimed_row),
        error = function(e) {
            try(db.apps.releaseQueueLease(claimed_row$id[1L], wid), silent = TRUE)
            stop(e)
        }
    )
}

#' @title Renew an active cron worker lease on dataset_queue
#' @description Extends heartbeat_at and lease_expires_at only when the row is still owned by
#' worker_id and in an active processing status (1, 3, 4, 8). Disambiguates RMySQL 0-row
#' changed counts occurring within the same 1-second timestamp from lost/paused leases.
#' @param queue_id dataset_queue.id
#' @param worker_id Active worker identity string
#' @param lease_sec Requested lease TTL in seconds (default 900L, min 60L)
#' @return Logical scalar TRUE iff lease remains validly held and active
db.apps.renewQueueLeaseDetailed <- function(queue_id, worker_id, lease_sec = 90L) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    wid <- pandora_normalize_worker_id(worker_id)
    lease_i <- pandora_normalize_lease_sec(lease_sec, default_sec = 90L)
    if (is.na(qid) || qid <= 0L || !nzchar(wid)) {
        return(list(state = "lost", queue_status = NA_integer_, deleted = FALSE))
    }

    inspect_queue_state <- function(conn) {
        q <- DBI::sqlInterpolate(
            conn,
            "SELECT status, claimed_by FROM dataset_queue WHERE id = ?qid LIMIT 1;",
            qid = qid
        )
        res <- DBI::dbGetQuery(conn, q)
        if (!is.data.frame(res) || nrow(res) < 1L) {
            return(list(state = "lost", queue_status = NA_integer_, deleted = TRUE))
        }
        qst <- suppressWarnings(as.integer(res$status[1L]))
        owner <- if (is.null(res$claimed_by) || is.na(res$claimed_by[1L])) "" else trimws(as.character(res$claimed_by[1L]))
        if (!(qst %in% c(1L, 3L, 4L, 8L))) {
            return(list(state = "lost", queue_status = qst, deleted = FALSE))
        }
        if (isTRUE(.pandora_cron_db_state$lease_enabled) && !identical(owner, wid)) {
            return(list(state = "lost", queue_status = qst, deleted = FALSE))
        }
        list(state = "ok", queue_status = qst, deleted = FALSE)
    }

    if (!isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(tryCatch({
            conn <- pool::poolCheckout(databasePool)
            on.exit(pool::poolReturn(conn), add = TRUE)
            q <- DBI::sqlInterpolate(conn, "SELECT status FROM dataset_queue WHERE id = ?qid LIMIT 1;", qid = qid)
            res <- DBI::dbGetQuery(conn, q)
            if (!is.data.frame(res) || nrow(res) < 1L) {
                list(state = "lost", queue_status = NA_integer_, deleted = TRUE)
            } else {
                qst <- suppressWarnings(as.integer(res$status[1L]))
                list(state = if (qst %in% c(1L, 3L, 4L, 8L)) "ok" else "lost", queue_status = qst, deleted = FALSE)
            }
        }, error = function(e) {
            cat(paste0("===> WARNING: renewQueueLease status check failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
            list(state = "db_error", queue_status = NA_integer_, deleted = FALSE)
        }))
    }

    tryCatch({
        conn <- pool::poolCheckout(databasePool)
        on.exit(pool::poolReturn(conn), add = TRUE)
        upd_q <- DBI::sqlInterpolate(
            conn,
            paste(
                "UPDATE dataset_queue",
                "SET heartbeat_at = NOW(),",
                "    lease_expires_at = DATE_ADD(NOW(), INTERVAL ?lease SECOND)",
                "WHERE id = ?qid",
                "  AND claimed_by = ?wid",
                "  AND status IN (1, 3, 4, 8);"
            ),
            lease = lease_i,
            qid = qid,
            wid = wid
        )
        affected <- suppressWarnings(as.integer(DBI::dbExecute(conn, upd_q)))
        if (!is.na(affected) && affected >= 1L) {
            return(list(state = "ok", queue_status = NA_integer_, deleted = FALSE))
        }
        # Disambiguate same-second RMySQL 0-row update from paused/canceled/deleted/reclaimed rows
        inspect_queue_state(conn)
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
            return(list(state = "db_error", queue_status = NA_integer_, deleted = FALSE))
        }
        cat(paste0("===> WARNING: renewQueueLease failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        list(state = "db_error", queue_status = NA_integer_, deleted = FALSE)
    })
}

db.apps.renewQueueLease <- function(queue_id, worker_id, lease_sec = 900L) {
    res <- db.apps.renewQueueLeaseDetailed(queue_id, worker_id, lease_sec = lease_sec)
    identical(res$state, "ok")
}

#' @title Update dataset_queue.status guarded by active worker lease ownership
#' @param queue_id dataset_queue.id
#' @param worker_id Active worker identity string
#' @param status Target integer status code
#' @param require_active When TRUE, also requires current status IN (1, 3, 4, 8) so admin pause/cancel is never clobbered
#' @return Logical scalar TRUE iff ownership held (and status matched when require_active = TRUE)
db.apps.updateQueueStatusIfOwned <- function(queue_id, worker_id, status, require_active = TRUE) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    st_i <- suppressWarnings(as.integer(status)[1L])
    wid <- pandora_normalize_worker_id(worker_id)
    if (is.na(qid) || qid <= 0L || is.na(st_i)) {
        return(FALSE)
    }
    if (!isTRUE(.pandora_cron_db_state$lease_enabled) || !nzchar(wid)) {
        updateDatabaseField("dataset_queue", "status", st_i, "id", qid)
        return(TRUE)
    }

    active_pred <- if (isTRUE(require_active)) " AND status IN (1, 3, 4, 8)" else ""
    tryCatch({
        conn <- pool::poolCheckout(databasePool)
        on.exit(pool::poolReturn(conn), add = TRUE)
        upd_q <- DBI::sqlInterpolate(
            conn,
            paste0("UPDATE dataset_queue SET status = ?status, updated = NOW() WHERE id = ?qid AND claimed_by = ?wid", active_pred, ";"),
            status = st_i,
            qid = qid,
            wid = wid
        )
        affected <- suppressWarnings(as.integer(DBI::dbExecute(conn, upd_q)))
        if (!is.na(affected) && affected >= 1L) {
            return(TRUE)
        }
        chk_q <- DBI::sqlInterpolate(
            conn,
            "SELECT 1 AS ok FROM dataset_queue WHERE id = ?qid AND claimed_by = ?wid AND status = ?status LIMIT 1;",
            qid = qid,
            wid = wid,
            status = st_i
        )
        chk <- DBI::dbGetQuery(conn, chk_q)
        is.data.frame(chk) && nrow(chk) >= 1L
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
            updateDatabaseField("dataset_queue", "status", st_i, "id", qid)
            return(TRUE)
        }
        cat(paste0("===> WARNING: updateQueueStatusIfOwned failed (queue_id=", qid, ", status=", st_i, "): ", conditionMessage(e), "\r\n"))
        FALSE
    })
}

#' @title Release a worker lease on dataset_queue if still held by worker_id
#' @param queue_id dataset_queue.id
#' @param worker_id Active worker identity string
#' @return invisible(TRUE/FALSE)
db.apps.releaseQueueLease <- function(queue_id, worker_id) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    wid <- pandora_normalize_worker_id(worker_id)
    if (is.na(qid) || qid <= 0L || !nzchar(wid) || !isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(invisible(FALSE))
    }
    if (!exists("databasePool", inherits = TRUE)) {
        return(invisible(FALSE))
    }
    pool_obj <- base::get("databasePool", inherits = TRUE)
    if (!isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
        return(invisible(FALSE))
    }
    tryCatch({
        q <- pool::sqlInterpolate(
            pool_obj,
            paste(
                "UPDATE dataset_queue",
                "SET claimed_by = NULL,",
                "    claimed_at = NULL,",
                "    heartbeat_at = NULL,",
                "    lease_expires_at = NULL",
                "WHERE id = ?qid",
                "  AND claimed_by = ?wid;"
            ),
            qid = qid,
            wid = wid
        )
        DBI::dbExecute(pool_obj, q)
        invisible(TRUE)
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
        } else {
            cat(paste0("===> WARNING: releaseQueueLease failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        }
        invisible(FALSE)
    })
}

#' @title Verify that an active cron worker still owns an active processing queue row
#' @param queue_id dataset_queue.id
#' @param worker_id Active worker identity string
#' @return Logical scalar TRUE iff row exists, is owned by worker_id, and has status IN (3, 4, 8)
db.apps.verifyActiveQueueOwnership <- function(queue_id, worker_id) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    wid <- pandora_normalize_worker_id(worker_id)
    if (is.na(qid) || qid <= 0L) {
        return(FALSE)
    }
    if (!exists("databasePool", inherits = TRUE)) {
        return(FALSE)
    }
    pool_obj <- base::get("databasePool", inherits = TRUE)
    if (!isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
        return(FALSE)
    }
    if (!isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(tryCatch({
            q <- pool::sqlInterpolate(
                pool_obj,
                "SELECT id FROM dataset_queue WHERE id = ?qid AND status IN (1, 3, 4, 8) LIMIT 1;",
                qid = qid
            )
            res <- DBI::dbGetQuery(pool_obj, q)
            is.data.frame(res) && nrow(res) >= 1L
        }, error = function(e) FALSE))
    }
    if (!nzchar(wid)) {
        return(FALSE)
    }
    tryCatch({
        q <- pool::sqlInterpolate(
            pool_obj,
            "SELECT id FROM dataset_queue WHERE id = ?qid AND claimed_by = ?wid AND status IN (1, 3, 4, 8) LIMIT 1;",
            qid = qid,
            wid = wid
        )
        res <- DBI::dbGetQuery(pool_obj, q)
        is.data.frame(res) && nrow(res) >= 1L
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
            return(tryCatch({
                q_fb <- pool::sqlInterpolate(
                    pool_obj,
                    "SELECT id FROM dataset_queue WHERE id = ?qid AND status IN (1, 3, 4, 8) LIMIT 1;",
                    qid = qid
                )
                res_fb <- DBI::dbGetQuery(pool_obj, q_fb)
                is.data.frame(res_fb) && nrow(res_fb) >= 1L
            }, error = function(e2) FALSE))
        }
        FALSE
    })
}

#' @title Check whether a waiting classmate with fewer active slots than current_uid is queued
#' @param current_uid Active user ID owning the current cron slot
#' @return Logical scalar TRUE iff a claimable queue exists for uid != current_uid with active leases < my_active
db.apps.hasWaitingUnderservedPeer <- function(current_uid) {
    uid_i <- suppressWarnings(as.integer(current_uid)[1L])
    if (is.na(uid_i) || uid_i <= 0L || !isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(FALSE)
    }
    tryCatch({
        my_q <- sqlInterpolate(
            databasePool,
            "SELECT COUNT(*) AS cnt
             FROM dataset_queue
             WHERE uid = ?uid
               AND status IN (1, 3, 4, 8)
               AND claimed_by IS NOT NULL
               AND lease_expires_at >= NOW();",
            uid = uid_i
        )
        my_df <- dbGetQuery(databasePool, my_q)
        my_active <- if (is.data.frame(my_df) && nrow(my_df) >= 1L && !is.na(my_df$cnt[1L])) {
            as.integer(my_df$cnt[1L])
        } else {
            0L
        }
        if (my_active < 1L) {
            return(FALSE)
        }
        peer_q <- sqlInterpolate(
            databasePool,
            "SELECT w.uid
             FROM dataset_queue w
             LEFT JOIN (
                 SELECT uid, COUNT(*) AS active_cnt
                 FROM dataset_queue
                 WHERE status IN (1, 3, 4, 8)
                   AND claimed_by IS NOT NULL
                   AND lease_expires_at >= NOW()
                 GROUP BY uid
             ) a ON a.uid = w.uid
             WHERE w.status IN (1, 3, 4, 8)
               AND (w.claimed_by IS NULL OR w.lease_expires_at < NOW())
               AND w.uid IS NOT NULL
               AND w.uid != ?uid
               AND COALESCE(a.active_cnt, 0) < ?my_active
             LIMIT 1;",
            uid = uid_i,
            my_active = my_active
        )
        peer_df <- dbGetQuery(databasePool, peer_q)
        is.data.frame(peer_df) && nrow(peer_df) >= 1L
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
        }
        FALSE
    })
}

#' @title Cooperatively yield an active queue lease back to status = 3 while stamping heartbeat_at = NOW()
#' @param queue_id dataset_queue.id
#' @param worker_id Active worker identity string
#' @return Logical scalar TRUE iff lease was cleanly yielded
db.apps.yieldQueueLeaseFairly <- function(queue_id, worker_id) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    wid <- pandora_normalize_worker_id(worker_id)
    if (is.na(qid) || qid <= 0L) {
        return(FALSE)
    }
    if (!isTRUE(.pandora_cron_db_state$lease_enabled) || !nzchar(wid)) {
        return(tryCatch({
            q <- sqlInterpolate(
                databasePool,
                "UPDATE dataset_queue SET status = 3, updated = NOW() WHERE id = ?qid AND status IN (3, 4, 8);",
                qid = qid
            )
            affected <- suppressWarnings(as.integer(dbExecute(databasePool, q)))
            !is.na(affected) && affected >= 1L
        }, error = function(e) FALSE))
    }
    tryCatch({
        q <- sqlInterpolate(
            databasePool,
            paste(
                "UPDATE dataset_queue",
                "SET status = 3,",
                "    claimed_by = NULL,",
                "    lease_expires_at = NULL,",
                "    heartbeat_at = NOW(),",
                "    updated = NOW()",
                "WHERE id = ?qid",
                "  AND claimed_by = ?wid",
                "  AND status IN (3, 4, 8);"
            ),
            qid = qid,
            wid = wid
        )
        affected <- suppressWarnings(as.integer(dbExecute(databasePool, q)))
        !is.na(affected) && affected >= 1L
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
        } else {
            cat(paste0("===> WARNING: yieldQueueLeaseFairly failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        }
        FALSE
    })
}

#' @title Check whether any claimable dataset_queue row is waiting for immediate slot draining
#' @return Logical scalar TRUE iff at least one claimable row exists
db.apps.hasMoreClaimableQueues <- function() {
    if (!exists("databasePool", inherits = TRUE)) {
        return(FALSE)
    }
    pool_obj <- base::get("databasePool", inherits = TRUE)
    if (!isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
        return(FALSE)
    }
    if (!isTRUE(.pandora_cron_db_state$lease_enabled)) {
        return(tryCatch({
            res <- DBI::dbGetQuery(pool_obj, "SELECT id FROM dataset_queue WHERE status IN (1, 3, 4, 8) LIMIT 1;")
            is.data.frame(res) && nrow(res) >= 1L
        }, error = function(e) FALSE))
    }
    tryCatch({
        res <- DBI::dbGetQuery(
            pool_obj,
            "SELECT id FROM dataset_queue WHERE status IN (1, 3, 4, 8) AND (claimed_by IS NULL OR lease_expires_at < NOW()) LIMIT 1;"
        )
        is.data.frame(res) && nrow(res) >= 1L
    }, error = function(e) {
        if (pandora_is_missing_lease_col_err(conditionMessage(e))) {
            pandora_warn_lease_fallback_once()
            return(tryCatch({
                res_fb <- DBI::dbGetQuery(pool_obj, "SELECT id FROM dataset_queue WHERE status IN (1, 3, 4, 8) LIMIT 1;")
                is.data.frame(res_fb) && nrow(res_fb) >= 1L
            }, error = function(e2) FALSE))
        }
        FALSE
    })
}

#' @title Idempotently verify additive study-design, lease, and model-telemetry columns/indexes exist
#' @param pool DBI/pool connection object
#' @return invisible(TRUE/FALSE)
pandora_ensure_telemetry_schema <- function(pool) {
    if (is.null(pool)) return(invisible(FALSE))
    .pandora_cron_db_state$schema_attempted <- TRUE
    lease_cols <- c("claimed_by", "claimed_at", "heartbeat_at", "lease_expires_at")
    attempt_cols <- c("attempt_count", "last_exit_code", "peak_rss_mb")
    lease_cols_ok <- TRUE
    attempt_cols_ok <- TRUE
    tryCatch({
        col_specs <- list(
            list(table = "dataset_queue", column = "progress_json", ddl = "ALTER TABLE `dataset_queue` ADD COLUMN `progress_json` longtext DEFAULT NULL COMMENT 'Live JSON telemetry snapshot written by cron/main.R'"),
            list(table = "dataset_queue", column = "claimed_by", ddl = "ALTER TABLE `dataset_queue` ADD COLUMN `claimed_by` varchar(128) DEFAULT NULL COMMENT 'Active cron worker identity host:slotN:pid'"),
            list(table = "dataset_queue", column = "claimed_at", ddl = "ALTER TABLE `dataset_queue` ADD COLUMN `claimed_at` datetime DEFAULT NULL COMMENT 'Timestamp when active worker lease was acquired'"),
            list(table = "dataset_queue", column = "heartbeat_at", ddl = "ALTER TABLE `dataset_queue` ADD COLUMN `heartbeat_at` datetime DEFAULT NULL COMMENT 'Last cron worker lease heartbeat'"),
            list(table = "dataset_queue", column = "lease_expires_at", ddl = "ALTER TABLE `dataset_queue` ADD COLUMN `lease_expires_at` datetime DEFAULT NULL COMMENT 'Lease expiry after which another cron slot may reclaim'"),
            list(table = "dataset_resamples", column = "group_column", ddl = "ALTER TABLE `dataset_resamples` ADD COLUMN `group_column` varchar(255) DEFAULT NULL"),
            list(table = "dataset_resamples", column = "batch_column", ddl = "ALTER TABLE `dataset_resamples` ADD COLUMN `batch_column` varchar(255) DEFAULT NULL"),
            list(table = "dataset_resamples", column = "batch_method", ddl = "ALTER TABLE `dataset_resamples` ADD COLUMN `batch_method` varchar(32) DEFAULT NULL"),
            list(table = "dataset_resamples", column = "time_column", ddl = "ALTER TABLE `dataset_resamples` ADD COLUMN `time_column` varchar(255) DEFAULT NULL"),
            list(table = "dataset_resamples", column = "attempt_count", ddl = "ALTER TABLE `dataset_resamples` ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0"),
            list(table = "models", column = "started_at", ddl = "ALTER TABLE `models` ADD COLUMN `started_at` datetime DEFAULT NULL"),
            list(table = "models", column = "stage", ddl = "ALTER TABLE `models` ADD COLUMN `stage` varchar(32) DEFAULT NULL"),
            list(table = "models", column = "error_code", ddl = "ALTER TABLE `models` ADD COLUMN `error_code` varchar(64) DEFAULT NULL"),
            list(table = "models", column = "attempt_count", ddl = "ALTER TABLE `models` ADD COLUMN `attempt_count` smallint(5) unsigned NOT NULL DEFAULT 0"),
            list(table = "models", column = "last_exit_code", ddl = "ALTER TABLE `models` ADD COLUMN `last_exit_code` int(11) DEFAULT NULL"),
            list(table = "models", column = "peak_rss_mb", ddl = "ALTER TABLE `models` ADD COLUMN `peak_rss_mb` int(10) unsigned DEFAULT NULL")
        )
        for (spec in col_specs) {
            tryCatch({
                q_chk <- pool::sqlInterpolate(
                    pool,
                    "SELECT COUNT(*) AS cnt FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?tbl AND COLUMN_NAME = ?col;",
                    tbl = spec$table,
                    col = spec$column
                )
                res <- DBI::dbGetQuery(pool, q_chk)
                if (!is.data.frame(res) || nrow(res) == 0L || as.integer(res$cnt[1L]) == 0L) {
                    DBI::dbExecute(pool, spec$ddl)
                }
            }, error = function(e) {
                msg <- conditionMessage(e)
                if (!pandora_is_mysql_dup_schema_err(msg)) {
                    if (identical(spec$table, "dataset_queue") && (spec$column %in% lease_cols)) {
                        lease_cols_ok <<- FALSE
                    }
                    if (spec$column %in% attempt_cols) {
                        attempt_cols_ok <<- FALSE
                    }
                    cat(paste0("===> WARNING: pandora_ensure_telemetry_schema failed for ", spec$table, ".", spec$column, ": ", msg, "\r\n"))
                }
            })
        }
        .pandora_cron_db_state$lease_enabled <- lease_cols_ok
        .pandora_cron_db_state$attempt_cols_enabled <- attempt_cols_ok

        idx_specs <- list(
            list(table = "models", index = "idx_models_drid_status", ddl = "ALTER TABLE `models` ADD INDEX `idx_models_drid_status` (`drid`, `status`);"),
            list(table = "dataset_queue", index = "idx_dq_status_lease_uid", ddl = "ALTER TABLE `dataset_queue` ADD INDEX `idx_dq_status_lease_uid` (`status`, `lease_expires_at`, `uid`, `id`);"),
            list(table = "dataset_queue", index = "idx_dq_uid_id", ddl = "ALTER TABLE `dataset_queue` ADD INDEX `idx_dq_uid_id` (`uid`, `id`);"),
            list(table = "dataset_resamples", index = "idx_dr_dqid_source_status", ddl = "ALTER TABLE `dataset_resamples` ADD INDEX `idx_dr_dqid_source_status` (`dqid`, `data_source`, `status`);")
        )
        for (spec in idx_specs) {
            tryCatch({
                q_idx <- pool::sqlInterpolate(
                    pool,
                    "SELECT COUNT(*) AS cnt FROM INFORMATION_SCHEMA.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?tbl AND INDEX_NAME = ?idx;",
                    tbl = spec$table,
                    idx = spec$index
                )
                idx_res <- DBI::dbGetQuery(pool, q_idx)
                if (!is.data.frame(idx_res) || nrow(idx_res) == 0L || as.integer(idx_res$cnt[1L]) == 0L) {
                    DBI::dbExecute(pool, spec$ddl)
                }
            }, error = function(e) {
                msg <- conditionMessage(e)
                if (!pandora_is_mysql_dup_schema_err(msg)) {
                    cat(paste0("===> WARNING: pandora_ensure_telemetry_schema failed for ", spec$table, ".", spec$index, ": ", msg, "\r\n"))
                }
            })
        }
        invisible(TRUE)
    }, error = function(e) {
        cat(paste0("===> WARNING: pandora_ensure_telemetry_schema failed: ", conditionMessage(e), "\r\n"))
        invisible(FALSE)
    })
}

#' @title Map a raw model error message to a normalized telemetry error code
#' @param err_text Character scalar or vector of error text
#' @return Character(1) normalized code
pandora_classify_model_error <- function(err_text) {
    if (is.null(err_text) || length(err_text) == 0L) return("UNKNOWN")
    txt <- tolower(trimws(paste(as.character(err_text[!is.na(err_text)]), collapse = " ")))
    if (!nzchar(txt)) return("UNKNOWN")
    if (grepl("timeout|timed out|elapsed time limit|cpu time limit", txt)) return("TIMEOUT")
    if (grepl("package.*not installed|no package called|namespace.*not available|could not load.*package|not pre-installed|pkg_missing|dependency.*unavailable", txt)) return("PKG_MISSING")
    if (grepl("zero[- ]variance|constant|all .*predictors have zero variance|nzv", txt)) return("ZERO_VARIANCE")
    if (grepl("rank[- ]deficien|singular|non-conformable|lapack|not positive definite", txt)) return("RANK_DEFICIENT")
    if (grepl("converg|maxit|maximum.*iteration|separation", txt)) return("CONVERGENCE")
    if (grepl("one class|two classes|single class|only one.*level|fewer than 2", txt)) return("SINGLE_CLASS")
    if (grepl("cannot allocate|out of memory|memory limit|memory ceiling|allocvector|std::bad_alloc|\\boom\\b|sigkill|exit 137", txt)) return("MEMORY")
    if (grepl("sigsegv|sigabrt|sigill|sigbus|sigfpe|segmentation fault|native.*crash|worker_crash|exit 139|exit 134", txt)) return("WORKER_CRASH")
    if (grepl("save|upload|write file|file information", txt)) return("SAVE_FAILED")
    if (grepl("unsupported|restricted|non-survival|non-regression|unknown caret model", txt)) return("UNSUPPORTED")
    if (grepl("interrupt|killed|sigterm|aborted", txt)) return("WORKER_INTERRUPTED")
    "UNKNOWN"
}

#' @title Upsert real-time lifecycle status and stage for a (drid, mpid) model row
#' @return Reserved models.id integer (or invisible(NA_integer_) on failure)
#' @keywords internal
db.apps.pandora.markModelStage <- function(drid, mpid, status, stage, error_code = NULL, error_msg = NULL, increment_attempt = FALSE, exit_code = NULL, peak_rss_mb = NULL) {
    drid_i <- suppressWarnings(as.integer(drid)[1L])
    mpid_i <- suppressWarnings(as.integer(mpid)[1L])
    status_i <- suppressWarnings(as.integer(status)[1L])
    if (is.na(drid_i) || is.na(mpid_i) || is.na(status_i)) return(invisible(NA_integer_))
    stage_s <- if (is.null(stage) || length(stage) == 0L || is.na(stage[1L])) NA_character_ else as.character(stage[1L])
    err_code_s <- if (is.null(error_code) || length(error_code) == 0L || is.na(error_code[1L]) || !nzchar(as.character(error_code[1L]))) NA_character_ else as.character(error_code[1L])
    err_msg_s <- if (is.null(error_msg) || length(error_msg) == 0L || all(is.na(error_msg))) {
        NA_character_
    } else {
        joined <- paste(as.character(error_msg[!is.na(error_msg)]), collapse = "\n")
        if (nzchar(joined)) joined else NA_character_
    }
    is_start_stage <- stage_s %in% c("loading", "training")
    if (isTRUE(is_start_stage) && is.na(err_msg_s)) {
        err_code_s <- NA_character_
    }
    inc_i <- if (isTRUE(increment_attempt)) 1L else 0L
    exit_i <- if (is.null(exit_code) || length(exit_code) == 0L || is.na(exit_code[1L])) NA_integer_ else suppressWarnings(as.integer(exit_code[1L]))
    rss_i <- if (is.null(peak_rss_mb) || length(peak_rss_mb) == 0L || is.na(peak_rss_mb[1L])) NA_integer_ else max(0L, suppressWarnings(as.integer(peak_rss_mb[1L])))

    use_ext <- isTRUE(.pandora_cron_db_state$attempt_cols_enabled)
    sql <- if (use_ext) {
        "INSERT INTO `models`
            (`drid`, `mpid`, `status`, `stage`, `error_code`, `error`, `attempt_count`, `last_exit_code`, `peak_rss_mb`, `started_at`, `created`, `updated`)
        VALUES
            (?drid, ?mpid, ?status, ?stage, ?error_code, ?error, ?inc, ?exit_code, ?peak_rss, IF(?stage IN ('loading','training'), NOW(), NULL), NOW(), NOW())
        ON DUPLICATE KEY UPDATE
            `id` = LAST_INSERT_ID(`id`),
            `status` = VALUES(`status`),
            `stage` = VALUES(`stage`),
            `error_code` = IF(VALUES(`stage`) IN ('loading','training') AND VALUES(`error`) IS NULL, NULL, VALUES(`error_code`)),
            `error` = IF(VALUES(`stage`) IN ('loading','training') AND VALUES(`error`) IS NULL, NULL, VALUES(`error`)),
            `attempt_count` = `attempt_count` + ?inc,
            `last_exit_code` = IF(?exit_code IS NOT NULL, ?exit_code, `last_exit_code`),
            `peak_rss_mb` = IF(?peak_rss IS NOT NULL, ?peak_rss, `peak_rss_mb`),
            `started_at` = IF(?inc = 1, NOW(), IF(VALUES(`stage`) IN ('loading','training') AND `started_at` IS NULL, NOW(), `started_at`)),
            `updated` = NOW();"
    } else {
        "INSERT INTO `models`
            (`drid`, `mpid`, `status`, `stage`, `error_code`, `error`, `started_at`, `created`, `updated`)
        VALUES
            (?drid, ?mpid, ?status, ?stage, ?error_code, ?error, IF(?stage IN ('loading','training'), NOW(), NULL), NOW(), NOW())
        ON DUPLICATE KEY UPDATE
            `id` = LAST_INSERT_ID(`id`),
            `status` = VALUES(`status`),
            `stage` = VALUES(`stage`),
            `error_code` = IF(VALUES(`stage`) IN ('loading','training') AND VALUES(`error`) IS NULL, NULL, VALUES(`error_code`)),
            `error` = IF(VALUES(`stage`) IN ('loading','training') AND VALUES(`error`) IS NULL, NULL, VALUES(`error`)),
            `started_at` = IF(VALUES(`stage`) IN ('loading','training') AND `started_at` IS NULL, NOW(), `started_at`),
            `updated` = NOW();"
    }
    tryCatch({
        q <- if (use_ext) {
            sqlInterpolate(
                databasePool,
                sql,
                drid = drid_i,
                mpid = mpid_i,
                status = status_i,
                stage = stage_s,
                error_code = err_code_s,
                error = err_msg_s,
                inc = inc_i,
                exit_code = exit_i,
                peak_rss = rss_i
            )
        } else {
            sqlInterpolate(
                databasePool,
                sql,
                drid = drid_i,
                mpid = mpid_i,
                status = status_i,
                stage = stage_s,
                error_code = err_code_s,
                error = err_msg_s
            )
        }
        exec_res <- dbExecuteGetLastId(q, accept_counts = c(0L, 1L, 2L))
        mid <- if (!is.null(exec_res$last_id) && is.finite(exec_res$last_id)) as.integer(exec_res$last_id) else NA_integer_
        if (is.na(mid) || mid <= 0L) {
            sel <- dbGetQuery(databasePool, sqlInterpolate(databasePool, "SELECT id FROM `models` WHERE `drid` = ?drid AND `mpid` = ?mpid LIMIT 1;", drid = drid_i, mpid = mpid_i))
            if (is.data.frame(sel) && nrow(sel) >= 1L) mid <- suppressWarnings(as.integer(sel$id[1L]))
        }
        invisible(mid)
    }, error = function(e) {
        cat(paste0("===> WARNING: markModelStage failed (drid=", drid_i, ", mpid=", mpid_i, ", stage=", stage_s, "): ", conditionMessage(e), "\r\n"))
        invisible(NA_integer_)
    })
}

#' @title Read current attempt_count for a (drid, mpid) model row
#' @keywords internal
db.apps.pandora.getModelAttemptCount <- function(drid, mpid) {
    if (!isTRUE(.pandora_cron_db_state$attempt_cols_enabled)) return(0L)
    tryCatch({
        q <- sqlInterpolate(databasePool, "SELECT attempt_count FROM `models` WHERE `drid` = ?drid AND `mpid` = ?mpid LIMIT 1;", drid = as.integer(drid), mpid = as.integer(mpid))
        res <- dbGetQuery(databasePool, q)
        if (is.data.frame(res) && nrow(res) >= 1L && !is.na(res$attempt_count[1L])) as.integer(res$attempt_count[1L]) else 0L
    }, error = function(e) 0L)
}

#' @title Remove an incomplete running model placeholder when paused by the user so Resume re-runs it cleanly
#' @keywords internal
db.apps.pandora.clearPausedModelStub <- function(model_id) {
    mid <- suppressWarnings(as.integer(model_id)[1L])
    if (is.na(mid) || mid <= 0L) return(invisible(FALSE))
    tryCatch({
        q <- sqlInterpolate(databasePool, "DELETE FROM `models` WHERE `id` = ?mid AND `status` = 2 AND `ufid` IS NULL LIMIT 1;", mid = mid)
        dbExecute(databasePool, q)
        invisible(TRUE)
    }, error = function(e) invisible(FALSE))
}

#' @title Persist compact JSON telemetry snapshot onto dataset_queue.progress_json
#' @keywords internal
db.apps.pandora.updateQueueProgress <- function(queue_id, payload_list) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    if (is.na(qid) || qid <= 0L || is.null(payload_list)) return(invisible(FALSE))
    tryCatch({
        json_str <- as.character(jsonlite::toJSON(payload_list, auto_unbox = TRUE, null = "null", na = "null"))
        q <- sqlInterpolate(
            databasePool,
            "UPDATE `dataset_queue` SET `progress_json` = ?pjson, `updated` = NOW() WHERE `id` = ?qid;",
            pjson = json_str,
            qid = qid
        )
        dbExecute(databasePool, q)
        invisible(TRUE)
    }, error = function(e) {
        cat(paste0("===> WARNING: updateQueueProgress failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        invisible(FALSE)
    })
}

#' @title Recover orphaned running (status = 2) models in a newly claimed queue with bounded retry
#' @keywords internal
db.apps.pandora.recoverOrphanedRunningModels <- function(queue_id, max_attempts = 2L) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    max_a <- max(1L, suppressWarnings(as.integer(max_attempts)[1L]))
    if (is.na(qid) || qid <= 0L) return(invisible(0L))
    tryCatch({
        if (isTRUE(.pandora_cron_db_state$attempt_cols_enabled) && max_a > 1L) {
            fail_msg <- sprintf("Worker process was interrupted across %d attempt(s); marked failed to prevent blocking the queue.", max_a)
            sql_fail <- "UPDATE `models` m
                         INNER JOIN `dataset_resamples` dr ON dr.id = m.drid
                         SET m.status = 0,
                             m.stage = 'failed',
                             m.error_code = 'WORKER_CRASH',
                             m.error = COALESCE(NULLIF(m.error, ''), ?fmsg),
                             m.updated = NOW()
                         WHERE dr.dqid = ?qid AND m.status = 2 AND m.attempt_count >= ?maxa;"
            failed_n <- as.integer(dbExecute(databasePool, sqlInterpolate(databasePool, sql_fail, fmsg = fail_msg, qid = qid, maxa = max_a)))

            sql_retry <- "UPDATE `models` m
                          INNER JOIN `dataset_resamples` dr ON dr.id = m.drid
                          SET m.stage = 'retrying',
                              m.error_code = 'WORKER_INTERRUPTED',
                              m.updated = NOW()
                          WHERE dr.dqid = ?qid AND m.status = 2 AND m.attempt_count < ?maxa;"
            retry_n <- as.integer(dbExecute(databasePool, sqlInterpolate(databasePool, sql_retry, qid = qid, maxa = max_a)))
            if ((!is.na(failed_n) && failed_n > 0L) || (!is.na(retry_n) && retry_n > 0L)) {
                cat(sprintf("===> WARNING: Recovered orphaned running models for queueID %d (retrying=%d, failed_max_attempts=%d)\r\n",
                    qid, ifelse(is.na(retry_n), 0L, retry_n), ifelse(is.na(failed_n), 0L, failed_n)))
            }
            return(invisible(ifelse(is.na(failed_n), 0L, failed_n) + ifelse(is.na(retry_n), 0L, retry_n)))
        }

        sql <- "UPDATE `models` m
                INNER JOIN `dataset_resamples` dr ON dr.id = m.drid
                SET m.status = 0,
                    m.stage = 'failed',
                    m.error_code = 'WORKER_INTERRUPTED',
                    m.error = COALESCE(NULLIF(m.error, ''), 'Worker process interrupted before model completed.'),
                    m.updated = NOW()
                WHERE dr.dqid = ?qid AND m.status = 2;"
        affected <- as.integer(dbExecute(databasePool, sqlInterpolate(databasePool, sql, qid = qid)))
        if (!is.na(affected) && affected > 0L) {
            cat(paste0("===> WARNING: Recovered ", affected, " orphaned running model(s) for queueID ", qid, "\r\n"))
        }
        invisible(affected)
    }, error = function(e) {
        cat(paste0("===> WARNING: recoverOrphanedRunningModels failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        invisible(0L)
    })
}

#' @title Increment attempt_count and mark resample active (status = 4) prior to isolated preprocessing/RFE
#' @keywords internal
db.apps.pandora.incrementResampleAttempt <- function(resample_id) {
    rid <- suppressWarnings(as.integer(resample_id)[1L])
    if (is.na(rid) || rid <= 0L) return(invisible(1L))
    tryCatch({
        if (isTRUE(.pandora_cron_db_state$attempt_cols_enabled)) {
            q <- sqlInterpolate(databasePool, "UPDATE `dataset_resamples` SET `status` = 4, `attempt_count` = `attempt_count` + 1, `updated` = NOW() WHERE `id` = ?rid;", rid = rid)
            dbExecute(databasePool, q)
            sel <- dbGetQuery(databasePool, sqlInterpolate(databasePool, "SELECT `attempt_count` FROM `dataset_resamples` WHERE `id` = ?rid LIMIT 1;", rid = rid))
            if (is.data.frame(sel) && nrow(sel) >= 1L && !is.na(sel$attempt_count[1L])) {
                return(invisible(as.integer(sel$attempt_count[1L])))
            }
        } else {
            updateDatabaseField("dataset_resamples", "status", 4, "id", rid)
        }
        invisible(1L)
    }, error = function(e) {
        invisible(1L)
    })
}

#' @title Fail resamples repeatedly interrupted during preprocessing/RFE (ufid_train IS NULL) to stop crash loops
#' @keywords internal
db.apps.pandora.recoverOrphanedRunningResamples <- function(queue_id, max_attempts = 2L) {
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    max_a <- max(1L, suppressWarnings(as.integer(max_attempts)[1L]))
    if (is.na(qid) || qid <= 0L || !isTRUE(.pandora_cron_db_state$attempt_cols_enabled)) return(invisible(0L))
    fail_msg <- sprintf("Preprocessing/RFE was interrupted across %d attempt(s) before creating train/test partitions; marked failed to prevent blocking the queue.", max_a)
    tryCatch({
        sql <- "UPDATE `dataset_resamples`
                SET `status` = 6,
                    `error` = COALESCE(NULLIF(`error`, ''), ?fmsg),
                    `updated` = NOW()
                WHERE `dqid` = ?qid
                  AND `status` = 4
                  AND `ufid_train` IS NULL
                  AND `attempt_count` >= ?maxa;"
        affected <- as.integer(dbExecute(databasePool, sqlInterpolate(databasePool, sql, fmsg = fail_msg, qid = qid, maxa = max_a)))
        if (!is.na(affected) && affected > 0L) {
            cat(sprintf("===> WARNING: Marked %d poison-pill preprocessing/RFE resample(s) as failed for queueID %d\r\n", affected, qid))
        }
        invisible(affected)
    }, error = function(e) {
        cat(paste0("===> WARNING: recoverOrphanedRunningResamples failed (queue_id=", qid, "): ", conditionMessage(e), "\r\n"))
        invisible(0L)
    })
}

#' @title Execute an INSERT statement and return LAST_INSERT_ID() on the SAME pooled connection
#' @keywords internal
dbExecuteGetLastId <- function(query, accept_counts = c(1L)) {
    conn <- pool::poolCheckout(databasePool)
    on.exit(pool::poolReturn(conn), add = TRUE)
    affected <- DBI::dbExecute(conn, query)
    last_id <- NULL
    if (affected %in% accept_counts) {
        res <- DBI::dbGetQuery(conn, "SELECT LAST_INSERT_ID() AS id;")
        if (nrow(res) > 0 && !is.na(res$id[1]) && as.numeric(res$id[1]) > 0) {
            last_id <- as.numeric(res$id[1])
        }
    }
    list(affected = affected, last_id = last_id)
}

#' @title Format a numeric metric value for SQL INSERT (true unquoted NULL for NA/NaN/Inf)
#' @keywords internal
formatSqlNumeric <- function(val, quoted = TRUE, digits = 10L) {
    v <- suppressWarnings(as.numeric(val))
    fmt <- if (quoted) paste0("'%.", digits, "f'") else paste0("%.", digits, "f")
    vapply(v, function(x) {
        if (length(x) != 1 || is.na(x) || is.nan(x) || !is.finite(x)) "NULL" else sprintf(fmt, x)
    }, character(1))
}

#' @title Build normalized confusion matrix metric rows (supports BOTH binary named vectors and multi-class matrices)
#' @keywords internal
extractConfusionMatrixMetrics <- function(cm) {
    if (is.null(cm)) return(NULL)
    overall_metrics <- data.frame(
        className = rep("0", length(cm$overall)),
        prefName = names(cm$overall),
        prefValue = as.numeric(cm$overall),
        row.names = NULL,
        stringsAsFactors = FALSE
    )

    by_class <- cm$byClass
    class_metrics <- NULL
    if (is.matrix(by_class)) {
        # Multi-class (>= 3 classes): rows are "Class: X", cols are metrics
        df <- as.data.frame(by_class, check.names = FALSE)
        df$Class <- rownames(df)
        melted <- reshape2::melt(df, id.vars = "Class", variable.name = "metric", value.name = "prefValue")
        per_class <- data.frame(
            className = gsub("^Class: ", "", as.character(melted$Class)),
            prefName = as.character(melted$metric),
            prefValue = as.numeric(melted$prefValue),
            stringsAsFactors = FALSE
        )
        # Also include macro-average across classes under drm_id = 0 ("Overall")
        macro_vals <- colMeans(by_class, na.rm = TRUE)
        macro_vals[is.nan(macro_vals)] <- NA_real_
        macro_df <- data.frame(
            className = rep("0", length(macro_vals)),
            prefName = names(macro_vals),
            prefValue = as.numeric(macro_vals),
            stringsAsFactors = FALSE
        )
        class_metrics <- base::rbind(macro_df, per_class)
    } else if (is.numeric(by_class) && !is.null(names(by_class))) {
        # Binary (2 classes): named numeric vector for positive class (matches caret::multiClassSummary convention for drm_id = 0)
        pos_class <- if (!is.null(cm$positive) && length(cm$positive) == 1) as.character(cm$positive) else rownames(cm$table)[1]
        all_levels <- rownames(cm$table)
        neg_class <- setdiff(all_levels, pos_class)[1]
        rows_list <- list(
            data.frame(className = rep("0", length(by_class)), prefName = names(by_class), prefValue = as.numeric(by_class), stringsAsFactors = FALSE),
            data.frame(className = rep(pos_class, length(by_class)), prefName = names(by_class), prefValue = as.numeric(by_class), stringsAsFactors = FALSE)
        )
        if (!is.null(neg_class) && length(neg_class) == 1 && !is.na(neg_class) && nzchar(neg_class)) {
            cm_neg <- tryCatch(
                caret::confusionMatrix(cm$table, positive = neg_class, mode = "everything")$byClass,
                error = function(e) NULL
            )
            if (!is.null(cm_neg) && is.numeric(cm_neg) && !is.null(names(cm_neg))) {
                rows_list[[length(rows_list) + 1L]] <- data.frame(
                    className = rep(neg_class, length(cm_neg)),
                    prefName = names(cm_neg),
                    prefValue = as.numeric(cm_neg),
                    stringsAsFactors = FALSE
                )
            }
        }
        class_metrics <- do.call(base::rbind, rows_list)
    }

    combined <- if (!is.null(class_metrics)) base::rbind(overall_metrics, class_metrics) else overall_metrics
    combined$prefName <- gsub(" ", "", as.character(combined$prefName))
    rownames(combined) <- NULL
    combined
}

#' @title getPerformanceVariable
#' @description Ensures ALL requested performance variable names exist in models_performance_variables
#' @param variableValue character vector of metric names
#' @param performanceVariables data-frame(id, value)
#' @return data-frame
getPerformanceVariable <- function(variableValue, performanceVariables){
    requested <- unique(as.character(variableValue))
    requested <- requested[!is.na(requested) & nzchar(requested)]
    missing_vars <- setdiff(requested, as.character(performanceVariables$value))

    if (length(missing_vars) > 0) {
        cat(paste0("===> WARNING: Creating missing performance variable(s): ", paste(missing_vars, collapse = ", "), " \r\n"))
        for (vv in missing_vars) {
            createPerformanceVariable(vv)
        }
        performanceVariables <- getAllPerformanceVariables()
    }

    return(performanceVariables)
}

#' @title createPerformanceVariable
#' @description 
#' @param variableValue 
#' @return numeric or NULL
createPerformanceVariable <- function(variableValue){
    sql <- "INSERT IGNORE INTO models_performance_variables (id, value, created) VALUES (NULL, ?variableValue, NOW())
                ON DUPLICATE KEY UPDATE 
                id=LAST_INSERT_ID(id), value=?variableValue;"
    query <- sqlInterpolate(databasePool, sql, variableValue = as.character(variableValue))
    exec_res <- dbExecuteGetLastId(query, accept_counts = c(0L, 1L, 2L))
    return(exec_res$last_id)
}

#' @title getAllPerformanceVariables
#' @description Get all Performance Variables that are known to be used for model metrics
#' @return data-frame
getAllPerformanceVariables <- function(){
    query <- "SELECT id, value FROM models_performance_variables ORDER BY id ASC;"
    results <- dbGetQuery(databasePool, query)
    
    return(results)
}

#' @title getDatasetResamplesMappings
#' @description 
#' @param resampleID 
#' @param outcome_and_classes
#' @param data
#' @return 
getDatasetResamplesMappings <- function(queueID, resampleID, class_column){
    query <- "SELECT id, class_column, class_original, class_remapped FROM dataset_resamples_mappings WHERE dqid =?queueID AND drid =?resampleID AND class_column=?class_column"
    
    query <- sqlInterpolate(databasePool, query, queueID = queueID, resampleID=resampleID, class_column=class_column)
    results <- dbGetQuery(databasePool, query)
    
    return(results)
}

#' @title updateDatabaseField
#' @description 
#' @param table 
#' @param column
#' @param value
#' @param whereColumn
#' @param whereValue
#' @return 
pandora_assert_sql_ident <- function(ident, label = "identifier") {
    val <- if (!is.null(ident) && length(ident) == 1L && !is.na(ident)) as.character(ident) else ""
    if (!grepl("^[A-Za-z0-9_]+$", val)) {
        stop(paste0("Invalid SQL ", label, ": ", val))
    }
    paste0("`", val, "`")
}

updateDatabaseField <- function(table, column, value, whereColumn, whereValue){
    tbl_q <- pandora_assert_sql_ident(table, "table")
    col_q <- pandora_assert_sql_ident(column, "column")
    whr_q <- pandora_assert_sql_ident(whereColumn, "whereColumn")
    update_sql <- paste0("UPDATE ", tbl_q, " SET ", col_q, " = ?value WHERE ", whr_q, " = ?whereValue;")
    update_query <- sqlInterpolate(databasePool, update_sql, value=value, whereValue=whereValue)
    dbExecute(databasePool, update_query)
}

#' @title appendDatabaseFiled
#' @description 
#' @param table 
#' @param column
#' @param value
#' @param whereColumn
#' @param whereValue
#' @return 
appendDatabaseFiled <- function(table, column, value, whereColumn, whereValue){
    tbl_q <- pandora_assert_sql_ident(table, "table")
    col_q <- pandora_assert_sql_ident(column, "column")
    whr_q <- pandora_assert_sql_ident(whereColumn, "whereColumn")
    value <- paste0(value, "\r\n")
    update_sql <- paste0("UPDATE ", tbl_q, " SET ", col_q, " = if(", col_q, " is null, ?value, concat(", col_q, ", ?value)) WHERE ", whr_q, " = ?whereValue;")
    update_query <- sqlInterpolate(databasePool, update_sql, value=value, whereValue=whereValue)
    dbExecute(databasePool, update_query)
}

#' @title incrementDatabaseFiled
#' @description 
#' @param table 
#' @param column
#' @param value
#' @param whereColumn
#' @param whereValue
#' @return 
incrementDatabaseFiled <- function(table, column, value, whereColumn, whereValue){
    tbl_q <- pandora_assert_sql_ident(table, "table")
    col_q <- pandora_assert_sql_ident(column, "column")
    whr_q <- pandora_assert_sql_ident(whereColumn, "whereColumn")
    update_sql <- paste0("UPDATE ", tbl_q, " SET ", col_q, " = COALESCE(", col_q, ", 0) + ?value WHERE ", whr_q, " = ?whereValue;")
    update_query <- sqlInterpolate(databasePool, update_sql, value=value, whereValue=whereValue)
    dbExecute(databasePool, update_query)
}

#' @title datasetProportions
#' @description 
#' Classes that contains "strings" as values (eg. outcome) 
#' For-each "sting" value calculate following =>
#' outcome - (no) 1 - number
#' outcome - (%)  2 - percentage
#' 
#' Classes that contains "numbers" as values (eg. age) 
#' For-each "numeric" column calculate following =>
#' Age - (med) 3 - median
#' Age - (min) 4 - min
#' Age - (max) 5 - max
#' Age - (unq) 6 - unique values
#' Age - (tot) 7 - total values
#' 
#' @param resampleID Current resample ID
#' @param outcomes Character vector outcome columns
#' @param classes Character vector classes columns
#' @param data dataframe that contains data needed for training, testing or validation analysis
#' @return NULL
datasetProportions <- function(resampleID, outcomes, classes, data){
    outcome_and_classes <- c(outcomes, classes)

    ## Assign calculation types depending what kind of values are in columns
    ## Calculate 7 (total values) for both
    ## Since 6 and 7 is just length use if for both variable types
    calculate_types <- list(
            string = c(1,2,6,7),
            numbers = c(3,4,5,6,7)
        )

    props <- list()
    i <- 0
    
    for (dataSetsType in names(data)) {
        dataSetsTypeId = NULL

        if(dataSetsType == "training"){
            dataSetsTypeId = 1
        } else if(dataSetsType == "testing"){
            dataSetsTypeId = 2
        } else if(dataSetsType == "validation"){
            dataSetsTypeId = 3
        }else{
            dataSetsTypeId = 4
        }
        
        if(is.null(data[[dataSetsType]]) || nrow(data[[dataSetsType]]) < 2){
            next()
        }
        outcome_and_classes <- unique(outcome_and_classes)

        for(classColumn in outcome_and_classes){
            if (!(classColumn %in% names(data[[dataSetsType]]))) {
                next()
            }

            class_name = classColumn
            feature_set_type = dataSetsTypeId

            valuesOriginal <- data[[dataSetsType]][[classColumn]]
            non_na_mask <- !is.na(valuesOriginal) & trimws(as.character(valuesOriginal)) != "" & as.character(valuesOriginal) != "NA"
            valuesNonNA <- valuesOriginal[non_na_mask]
            prefixedCol <- ifelse(non_na_mask, paste0("data_", as.character(valuesOriginal)), "data_NA")
            valuesUnique <- unique(prefixedCol[non_na_mask])

            if (length(valuesUnique) == 0L) {
                next()
            }

            table_percentage <- prop.table(table(prefixedCol[non_na_mask]))
            table_numbers <- table(prefixedCol[non_na_mask])

            calculateType = "string"
            isOutcome <- FALSE
            if(length(valuesNonNA) > 0L && all.is.numeric(valuesNonNA)){
                calculateType = "numbers"
                valuesOriginalNum <- suppressWarnings(as.numeric(as.character(valuesNonNA)))
            }
            if(classColumn %in% outcomes){
                isOutcome <- TRUE
            }
            ## loop proportion tables and gather values
            for(classValue in valuesUnique){
                if(classValue == "data_" || classValue == "data_NA"){
                    next()
                }
                for(measurement_type in calculate_types[[calculateType]]){
                    result <- NULL
                    if(measurement_type == 2){
                        result <- round(table_percentage[[classValue]], 2)
                    }else if(measurement_type == 1){
                        result <- round(table_numbers[[classValue]], 2)
                    }else if(measurement_type == 3){ # median
                        valid_num <- valuesOriginalNum[!is.na(valuesOriginalNum)]
                        if (length(valid_num) > 0) result <- median(valid_num, na.rm = TRUE)
                    }else if(measurement_type == 4){ # min
                        valid_num <- valuesOriginalNum[!is.na(valuesOriginalNum)]
                        if (length(valid_num) > 0) result <- min(valid_num, na.rm = TRUE)
                    }else if(measurement_type == 5){ # max
                        valid_num <- valuesOriginalNum[!is.na(valuesOriginalNum)]
                        if (length(valid_num) > 0) result <- max(valid_num, na.rm = TRUE)
                    }else if(measurement_type == 6){ # unique (non-NA)
                        result <- length(valuesUnique)
                    }else if(measurement_type == 7){ # total non-NA values for the class
                        result <- length(valuesNonNA)
                    }

                    if(!is.null(result) && length(result) == 1 && !is.na(result) && as.character(result) != ""){
                        i <- i + 1
                        ID <- paste0("element_", i)
                        props[[ID]] <- list()

                        if(calculateType == "string"){
                            props[[ID]]$value <- sub("^data_", "", classValue)
                        }else{
                            props[[ID]]$value = ""
                        }

                        props[[ID]]$class_name <- class_name
                        props[[ID]]$proportion_class_name <- class_name
                        props[[ID]]$feature_set_type <- feature_set_type
                        props[[ID]]$measurement_type <- measurement_type
                        props[[ID]]$result <- result
                    }
                } ## measurement_type loop
                ## Dont calculate global number stats more than once for same data
                if(calculateType == "numbers"){
                    break
                }
            } ## classValue for loop

            if(isOutcome == FALSE && calculateType == "numbers"){
                ## Loop outcome columns and gather stats
                for(outcome in outcomes){
                    if (!(outcome %in% names(data[[dataSetsType]]))) {
                        next()
                    }
                    out_col_raw <- data[[dataSetsType]][[outcome]]
                    out_valid_mask <- !is.na(out_col_raw) & trimws(as.character(out_col_raw)) != "" & as.character(out_col_raw) != "NA"
                    out_prefixed <- ifelse(out_valid_mask, paste0("data_", as.character(out_col_raw)), "data_NA")
                    valuesUniqueOut <- unique(out_prefixed[out_valid_mask])
                    ## Loop unique outcome column value
                    for(classValue in valuesUniqueOut){
                        if(classValue == "data_" || classValue == "data_NA"){
                            next()
                        }

                        subset_raw <- data[[dataSetsType]][out_prefixed %in% classValue, , drop = FALSE][[classColumn]]
                        subset_num <- suppressWarnings(as.numeric(sub("^data_", "", as.character(subset_raw))))
                        valid_num <- subset_num[!is.na(subset_num)]

                        for(measurement_type in calculate_types[[calculateType]]){
                            result <- NULL
                            ## calculateType - numbers
                            if(measurement_type == 3 && length(valid_num) > 0){ # median
                                result <- median(valid_num, na.rm = TRUE)
                            }else if(measurement_type == 4 && length(valid_num) > 0){ # min
                                result <- min(valid_num, na.rm = TRUE)
                            }else if(measurement_type == 5 && length(valid_num) > 0){ # max
                                result <- max(valid_num, na.rm = TRUE)
                            }else if(measurement_type == 7){ # total non-NA values
                                result <- length(valid_num)
                            }
         
                            if(!is.null(result) && length(result) == 1 && !is.na(result) && as.character(result) != ""){
                                i <- i + 1
                                ID <- paste0("element_", i)
                                props[[ID]] <- list()
                                props[[ID]]$value = sub("^data_", "", classValue)
                                props[[ID]]$class_name <- class_name
                                props[[ID]]$proportion_class_name <- outcome
                                props[[ID]]$feature_set_type <- feature_set_type
                                props[[ID]]$measurement_type <- measurement_type
                                props[[ID]]$result <- result
                            }
                        } ## measurement_type loop
                    }
                }
            }

        } ## classColumn for loop
    } ## dataSetsType for loop

    if (length(props) == 0) {
        return(invisible(0L))
    }
    props <- as.data.frame(data.table::rbindlist(props))
    q_cn <- vapply(props$class_name, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
    q_pcn <- vapply(props$proportion_class_name, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
    q_val <- vapply(props$value, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
    q_res <- vapply(props$result, function(v) as.character(DBI::dbQuoteString(databasePool, as.character(v))), character(1))
    query <- paste0(
        "INSERT IGNORE INTO `dataset_proportions` ",
        "(`id`, `drid`, `class_name`, `proportion_class_name`, `feature_set_type`, `measurement_type`, `value`, `result`, `created`) VALUES ",
        paste(sprintf("(NULL, %d, %s, %s, %d, %d, %s, %s, NOW())",
                      as.integer(resampleID), q_cn, q_pcn,
                      as.integer(props$feature_set_type), as.integer(props$measurement_type),
                      q_val, q_res), collapse = ",")
    )
    dbExecute(databasePool, query)
}
#' @title db.apps.pandora.saveFileInfo
#' @description Used to save newly generated Test/Train partitions files to MySQL
#' @param uid 
#' @param paths 
#' @return string
db.apps.pandora.saveFileInfo <- function(uid, paths){
    ufid <- NULL

    fp_str <- if (!is.null(paths$file_path) && length(paths$file_path) >= 1L && !is.na(paths$file_path[1L])) {
        as.character(paths$file_path[1L])
    } else {
        ""
    }
    if (grepl("^users/[0-9]+/analysis/[0-9]+/", fp_str)) {
        qid_chk <- suppressWarnings(as.integer(sub("^users/[0-9]+/analysis/([0-9]+)/.*$", "\\1", fp_str)))
        if (!is.na(qid_chk) && qid_chk > 0L) {
            q_ok <- tryCatch({
                chk_df <- dbGetQuery(
                    databasePool,
                    sqlInterpolate(
                        databasePool,
                        "SELECT id FROM `dataset_queue` WHERE id = ?qid AND status IN (1, 3, 4, 8) LIMIT 1;",
                        qid = qid_chk
                    )
                )
                is.data.frame(chk_df) && nrow(chk_df) >= 1L
            }, error = function(e) TRUE)
            if (!isTRUE(q_ok)) {
                if (exists("STORAGE_CONFIGURATION", inherits = TRUE)) {
                    sc <- base::get("STORAGE_CONFIGURATION", inherits = TRUE)
                    if (is.list(sc) && is.list(sc$local) && !is.null(sc$local$data_path)) {
                        local_target <- file.path(sc$local$data_path, fp_str)
                        if (file.exists(local_target)) try(unlink(local_target, force = TRUE), silent = TRUE)
                    }
                }
                stop("QUEUE_INACTIVE_ABORT: queue was canceled, paused, or deleted before saveFileInfo")
            }
        }
    }

    extension <- ".csv"
    filename <- ""
    display_filename <- "default"
    mime_type <- "unknown"
    size <- 0
    file_hash <- ""

    sql <- "INSERT IGNORE INTO `users_files`
            (`id`, `uid`, `ufsid`, `item_type`, `file_path`, `filename`, `display_filename`, 
            `size`, `extension`, `mime_type`, `details`, `file_hash`, `created`, `updated`)
            VALUES (NULL,
                    ?uid,
                    1,
                    2,
                    ?file_path,
                    ?filename,
                    ?display_filename,
                    ?size,
                    ?extension,
                    ?mime_type,
                    NULL,
                    ?file_hash,
                    NOW(), NOW())
            ON DUPLICATE KEY UPDATE 
                id=LAST_INSERT_ID(id), uid=?uid, file_path=?file_path, filename=?filename, 
                display_filename=?display_filename, size=?size, extension=?extension, mime_type=?mime_type, file_hash=?file_hash"

    if("path_initial" %in% names(paths)){
        extension <- paste0(".", getExtension(paths$path_initial))
        ## Take the last extension in case multiple are detected
        if(length(extension) > 1){
            extension <- extension[length(extension)]
        }
        display_filename <- sub('\\..*$', '', basename(paths$path_initial))
        ##  Based on the data derived from /etc/mime.types
        mime_type <- mime::guess_type(paths$path_initial)
        ## Take the last mime in case multiple are detected
        if(length(mime_type) > 1){
            mime_type <- mime_type[length(mime_type)]
        }
    }
    
    if("renamed_path" %in% names(paths)){
        if(file.exists(paths$renamed_path)){
            size <- file.info(paths$renamed_path)$size
        }

        filename <- basename(paths$renamed_path)
        file_hash <- digest::digest(paths$renamed_path, algo="sha256", serialize=F, file=TRUE)
    }

    query <- sqlInterpolate(databasePool, sql, 
            uid=uid, 
            file_path=paths$file_path,
            filename=filename,
            display_filename=display_filename,
            size=size, 
            extension=extension,
            mime_type=mime_type,
            file_hash=file_hash
    )
    # MySQL ON DUPLICATE KEY UPDATE returns: 0 (unchanged), 1 (inserted), or 2 (updated)
    exec_res <- dbExecuteGetLastId(query, accept_counts = c(0L, 1L, 2L))
    if (!is.null(exec_res$last_id)) {
        ufid <- exec_res$last_id
    } else {
        print(paste0("====>>> ERROR: db.apps.pandora.saveFileInfo affected=", exec_res$affected))
    }
    return(ufid)
}

#' @title db.apps.pandora.saveFeatureSetsInfo
#' @description 
#' @param data 
#' @param samples
#' @param total_features
#' @param pqid
#' @param error
#' @return 
db.apps.pandora.saveFeatureSetsInfo <- function(data, samples, total_features, pqid, error){
    fs_id <- NULL

    sql <- "INSERT IGNORE INTO `feature_sets` 
            (`id`, `pqid`, `data_source`, `samples_total`, `samples_training`, `samples_testing`, `features_count`, `error`, `created`, `updated`) 
            VALUES 
            (NULL, ?pqid, ?data_source, ?samples_total, ?samples_training, ?samples_testing, ?features_count, ?error, NOW(), NULL)

            ON DUPLICATE KEY UPDATE 
                samples_total=?samples_total, samples_training=?samples_training, samples_testing=?samples_testing, features_count=?features_count, error=?error, updated=NOW()"

    query <- sqlInterpolate(databasePool, sql, pqid=pqid, 
            data_source=as.numeric(1), 
            samples_total=samples$total, 
            samples_training=samples$training, 
            samples_testing=samples$testing, 
            features_count=total_features,
            error=toString(jsonlite::toJSON(error, pretty=TRUE)))
    
    exec_res <- dbExecuteGetLastId(query, accept_counts = c(1L))
    if(!is.null(exec_res$last_id)){
        fs_id <- exec_res$last_id
    }else{
        query <- sqlInterpolate(databasePool, "SELECT id FROM `feature_sets` WHERE `pqid` = ?pqid LIMIT 1;", pqid=pqid)
        results <- dbGetQuery(databasePool, query)
        if(nrow(results) > 0){
            fs_id <- results$id
        }
    }


    return(fs_id)
}

#' @title db.apps.pandora.saveMethodAnalysisData
#' @description Save Model data into database with all performance measurements
#' @param resampleID ID of current processing re-sample
#' @param trainModel Complete model produces by caret::train
#' @param predictionConfusionMatrix
#' @param model_details Data-frame with current model details
#' @param prAUC PRROC::pr.curve for each class on model training data
#' @param AUROC Precision/Recall AUC for each class on model testing data
#' @param predPostResample Model performance metrics
#' @param outcome_mapping Data-frame with outcome mapping
#' @param status Boolean, true or false
#' @param errors Character vector with listed errors that occurred during training
#' @param model_time_start Sys.time() object with model starting time
#' @return list
db.apps.pandora.saveMethodAnalysisData <- function(resampleID, trainModel, 
    predictionConfusionMatrix, model_details, 
    performanceVariables, prAUC, AUROC, predPostResample, outcome_mapping,
    errors, model_time_start, train_perf = NULL, training_time_ms = NULL,
    explicit_error_code = NULL, exit_code = NULL, peak_rss_mb = NULL){
    model_status <- 1
    training_time <- NULL

    ## Get total amount of time needed for model to process - time in DB should always be in milliseconds
    processing_time <- calculateTimeDifference(model_time_start, unit = "ms")
    if(is.null(processing_time) || length(processing_time) == 0) {
        processing_time <- 0
        cat(paste0("===> WARNING: Cannot calculate processing time. Time start: ",model_time_start," \r\n"))
    }else{
        cat(paste0("===> INFO: Model processing time: ", processing_time ," ms, Time start: ",model_time_start," Time end: ",Sys.time()," \r\n"))
    }

    if(length(errors) > 0){
        model_status <- 0
        errors <- paste(errors, collapse = "\n")
    }else{
        errors <- NULL
    }

    if (!is.null(training_time_ms) && length(training_time_ms) == 1L && is.finite(as.numeric(training_time_ms))) {
        training_time <- max(0, ceiling(as.numeric(training_time_ms)))
    } else if (isTRUE(trainModel$status)) {
        ## Get only model training time
        training_time <- ceiling(as.numeric(trainModel$data$times$everything[3]) * 1000)
    }else{
        training_time <- 0
    }

    cat(paste0("===> INFO: Model training time: ", training_time ," milliseconds \r\n"))

    sql <- "INSERT INTO `models`
                (
                    `id`,
                    `drid`,
                    `mpid`,
                    `status`,
                    `stage`,
                    `error_code`,
                    `error`,
                    `training_time`,
                    `processing_time`,
                    `credits`,
                    `created`,
                    `updated`
                )
                    VALUES
                (
                    NULL,
                    ?drid,
                    ?mpid,
                    ?status,
                    ?stage,
                    ?error_code,
                    ?error,
                    ?training_time,
                    ?processing_time,
                    NULL,
                    NOW(),
                    NOW()
                )   ON DUPLICATE KEY UPDATE
                id=LAST_INSERT_ID(id), drid=?drid, mpid=?mpid, status=?status, stage=?stage, error_code=?error_code, error=?error, training_time=?training_time, processing_time=?processing_time, started_at=started_at, updated=NOW();"

    error_param <- if (is.null(errors)) NA_character_ else as.character(errors)
    stage_param <- if (as.integer(model_status) == 1L) "done" else "failed"
    error_code_param <- if (as.integer(model_status) == 1L) {
        NA_character_
    } else if (!is.null(explicit_error_code) && length(explicit_error_code) == 1L && !is.na(explicit_error_code) && nzchar(trimws(as.character(explicit_error_code)))) {
        toupper(trimws(as.character(explicit_error_code)))
    } else {
        pandora_classify_model_error(error_param)
    }
    query <- sqlInterpolate(databasePool, sql, 
        drid=as.integer(resampleID), 
        mpid=as.integer(model_details$id), 
        status=as.integer(model_status), 
        stage=stage_param,
        error_code=error_code_param,
        error=error_param, 
        training_time=as.integer(training_time), 
        processing_time=as.integer(processing_time))

    exec_res <- dbExecuteGetLastId(query, accept_counts = c(0L, 1L, 2L))
    modelID <- exec_res$last_id
    if (is.null(modelID)) {
        query <- sqlInterpolate(databasePool, "SELECT id FROM `models` WHERE `drid` = ?drid AND `mpid` = ?mpid LIMIT 1;", drid=as.integer(resampleID), mpid=as.integer(model_details$id))
        results <- dbGetQuery(databasePool, query)
        if(nrow(results) > 0){
            modelID <- as.numeric(results$id[1])
        }
    }

    ## Insert other model Variables:
    if(!is.null(modelID)){
        if (isTRUE(.pandora_cron_db_state$attempt_cols_enabled) && (!is.null(exit_code) || !is.null(peak_rss_mb))) {
            ec_i <- if (is.null(exit_code) || length(exit_code) == 0L || is.na(exit_code[1L])) NA_integer_ else suppressWarnings(as.integer(exit_code[1L]))
            pr_i <- if (is.null(peak_rss_mb) || length(peak_rss_mb) == 0L || is.na(peak_rss_mb[1L])) NA_integer_ else max(0L, suppressWarnings(as.integer(peak_rss_mb[1L])))
            try(dbExecute(databasePool, sqlInterpolate(
                databasePool,
                "UPDATE `models` SET `last_exit_code` = IF(?ec IS NOT NULL, ?ec, `last_exit_code`), `peak_rss_mb` = IF(?pr IS NOT NULL, ?pr, `peak_rss_mb`) WHERE `id` = ?mid;",
                ec = ec_i, pr = pr_i, mid = as.integer(modelID)
            )), silent = TRUE)
        }
        prefQuery <- NULL                   

        ## Insert Model Training parameters
        print(paste0("===> INFO: Inserting model performance variables for modelID: ", modelID))

        if (isTRUE(trainModel$status)) {
            if (!is.null(train_perf) && is.data.frame(train_perf)) {
                preferencies <- train_perf
            } else if (isTRUE(trainModel$data$isSurvival)) {
                preferencies <- if (!is.null(trainModel$data$trainPerf) && is.data.frame(trainModel$data$trainPerf)) {
                    trainModel$data$trainPerf
                } else {
                    data.frame(TrainCIndex = NA_real_, stringsAsFactors = FALSE)
                }
            } else if (!is.null(trainModel$data)) {
                preferencies <- caret::getTrainPerf(trainModel$data)
            } else {
                preferencies <- data.frame()
            }
            preferencies <- preferencies[, !(names(preferencies) %in% c("method")), drop = FALSE]
            performanceVariables <- getPerformanceVariable(names(preferencies), performanceVariables)

            query <- character(0)
            for(pref in names(preferencies)){
                pv_id <- performanceVariables$id[match(pref, performanceVariables$value)]
                if (is.na(pv_id)) next
                for(value in preferencies[[pref]]){
                    outcome_class_id <- 0L ## Overall means "all classes"
                    val_sql <- formatSqlNumeric(value, quoted = TRUE, digits = 10L)
                    query <- c(query, sprintf("(NULL, %d, %d, %d, %s, NOW())", as.integer(modelID), outcome_class_id, as.integer(pv_id), val_sql))
                }
            }
            if (length(query) > 0) {
                prefQuery <- paste(query, collapse = ",")
            }
        }

        ## Insert Model Testing parameters (supports BOTH binary named numeric vector and multi-class matrix byClass)
        if(!is.null(predictionConfusionMatrix)) {
            print(paste0("===> INFO: Inserting model predictionConfusionMatrix variables"))

            combined_metrics <- extractConfusionMatrixMetrics(predictionConfusionMatrix)
            if (!is.null(combined_metrics) && nrow(combined_metrics) > 0) {
                performanceVariables <- getPerformanceVariable(combined_metrics$prefName, performanceVariables)
                merged_values <- base::merge(combined_metrics, performanceVariables, by.x = "prefName", by.y = "value", all.x = TRUE)
                merged_values <- merged_values[!is.na(merged_values$id), , drop = FALSE]

                if (nrow(merged_values) > 0) {
                    indices <- match(as.character(merged_values$className), as.character(outcome_mapping$class_remapped))
                    merged_values$classNameID <- outcome_mapping$id[indices]
                    merged_values$classNameID[is.na(merged_values$classNameID)] <- 0L
                    val_sql <- formatSqlNumeric(merged_values$prefValue, quoted = TRUE, digits = 10L)

                    query <- paste(sprintf("(NULL, %d, %d, %d, %s, NOW())",
                                           as.integer(modelID),
                                           as.integer(merged_values$classNameID),
                                           as.integer(merged_values$id),
                                           val_sql), collapse = ",")
                    prefQuery <- paste(c(prefQuery, query), collapse = ",")
                }
            }
        }

        ## Insert Testing AUROC (per-class + Overall drm_id = 0 for both binary and multi-class)
        if(!is.null(AUROC) && length(AUROC) > 0){
            print(paste0("===> INFO: Inserting model AUROC variables"))

            performanceVariables <- getPerformanceVariable("PredictAUC", performanceVariables)
            pv_id <- performanceVariables$id[match("PredictAUC", performanceVariables$value)]
            per_class_aucs <- numeric(0)
            has_overall_auc <- FALSE

            for (class_name in names(AUROC)) {
                if (is.list(AUROC[[class_name]]) && !is.null(AUROC[[class_name]]$AUC)) {
                    if (class_name == "Multiclass") {
                        class_id <- 0L
                        has_overall_auc <- TRUE
                    } else {
                        matched_ids <- outcome_mapping$id[as.character(outcome_mapping$class_remapped) == class_name]
                        class_id <- if (length(matched_ids) >= 1) as.integer(matched_ids[1]) else NULL
                        auc_num <- suppressWarnings(as.numeric(AUROC[[class_name]]$AUC))
                        if (length(auc_num) == 1 && is.finite(auc_num)) {
                            per_class_aucs <- c(per_class_aucs, auc_num)
                        }
                    }

                    if (!is.null(class_id) && length(class_id) == 1 && !is.na(class_id)) {
                        val_sql <- formatSqlNumeric(AUROC[[class_name]]$AUC, quoted = TRUE, digits = 10L)
                        row_sql <- sprintf("(NULL, %d, %d, %d, %s, NOW())", as.integer(modelID), as.integer(class_id), as.integer(pv_id), val_sql)
                        prefQuery <- paste(c(prefQuery, row_sql), collapse = ",")
                    } else if (class_name != "Multiclass") {
                        warning(paste("ID for class", class_name, "not found in outcome_mapping."))
                    }
                }
            }

            # For binary classification (or when Multiclass wasn't returned), record overall PredictAUC under drm_id = 0
            if (!has_overall_auc && length(per_class_aucs) > 0 && !is.na(pv_id)) {
                overall_auc <- mean(per_class_aucs)
                val_sql <- formatSqlNumeric(overall_auc, quoted = TRUE, digits = 10L)
                row_sql <- sprintf("(NULL, %d, 0, %d, %s, NOW())", as.integer(modelID), as.integer(pv_id), val_sql)
                prefQuery <- paste(c(prefQuery, row_sql), collapse = ",")
            }
        }

        ## Insert Testing prAUC (per-class + macro-average under drm_id = 0)
        if (!is.null(prAUC) && is.list(prAUC) && length(prAUC) > 0) {
            print(paste0("===> INFO: Inserting model prAUC variables"))
            performanceVariables <- getPerformanceVariable("prAUC", performanceVariables)
            pv_id <- performanceVariables$id[match("prAUC", performanceVariables$value)]
            per_class_praucs <- numeric(0)

            for (class_name in names(prAUC)) {
                class_prAUC <- prAUC[[class_name]]

                if (is.list(class_prAUC) && !is.null(class_prAUC$auc.integral)) {
                    auc_integral_value <- suppressWarnings(as.numeric(class_prAUC$auc.integral))
                    matched_ids <- outcome_mapping$id[as.character(outcome_mapping$class_remapped) == class_name]
                    class_id <- if (length(matched_ids) >= 1 && !is.na(matched_ids[1])) as.integer(matched_ids[1]) else 0L
                    if (length(auc_integral_value) == 1 && is.finite(auc_integral_value)) {
                        per_class_praucs <- c(per_class_praucs, auc_integral_value)
                    }
                    val_sql <- formatSqlNumeric(auc_integral_value, quoted = TRUE, digits = 10L)
                    row_sql <- sprintf("(NULL, %d, %d, %d, %s, NOW())", as.integer(modelID), class_id, as.integer(pv_id), val_sql)
                    prefQuery <- paste(c(prefQuery, row_sql), collapse = ",")
                } else {
                    warning(paste("prAUC or auc.integral missing or invalid for class", class_name))
                }
            }

            if (length(per_class_praucs) > 0 && !is.na(pv_id)) {
                macro_prauc <- mean(per_class_praucs)
                val_sql <- formatSqlNumeric(macro_prauc, quoted = TRUE, digits = 10L)
                row_sql <- sprintf("(NULL, %d, 0, %d, %s, NOW())", as.integer(modelID), as.integer(pv_id), val_sql)
                prefQuery <- paste(c(prefQuery, row_sql), collapse = ",")
            }
        }

        ## Insert Testing Accuracy/Kappa or RMSE, Rsquared, MAE
        if(!is.null(predPostResample) && length(predPostResample) >= 2){
            print(paste0("===> INFO: Inserting model predPostResample variables"))
            postResampleData <- data.frame(prefName=names(predPostResample), prefValue=as.numeric(predPostResample), row.names=NULL, stringsAsFactors=FALSE)

            postResampleData$prefName <- gsub(" ", "", postResampleData$prefName)
            performanceVariables <- getPerformanceVariable(postResampleData$prefName, performanceVariables)
            merged_values <- base::merge(postResampleData, performanceVariables, by.x = "prefName", by.y = "value", all.x = TRUE)
            merged_values <- merged_values[!is.na(merged_values$id), , drop = FALSE]

            if (nrow(merged_values) > 0) {
                val_sql <- formatSqlNumeric(merged_values$prefValue, quoted = TRUE, digits = 10L)
                query <- paste(sprintf("(NULL, %d, 0, %d, %s, NOW())", as.integer(modelID), as.integer(merged_values$id), val_sql), collapse = ",")
                prefQuery <- paste(c(prefQuery, query), collapse = ",")
            }
        }

        ## When everything is ready insert data
        if(!is.null(prefQuery) && nzchar(prefQuery)){
            query <- paste0("INSERT INTO models_performance (id, mid, drm_id, mpvid, prefValue, created) VALUES ", prefQuery, " ON DUPLICATE KEY UPDATE prefValue=VALUES(prefValue);")
            dbExecute(databasePool, query)
        }
    }
    return(list(
        modelID = modelID,
        performanceVariables = performanceVariables))
}
#' @title Save variable importance to the database
#' @description  Save variable importance to the database and calculate unique variable importance hash
#' @param varImportance
#' @param modelID
#' @return 
db.apps.pandora.saveVariableImportance <- function(varImportance, modelID){
    if (is.null(varImportance) || !is.data.frame(varImportance) || nrow(varImportance) == 0) {
        return(0L)
    }
    modelID <- as.integer(modelID)

    quoted_feature_names <- vapply(as.character(varImportance$feature_name), function(x) {
        as.character(DBI::dbQuoteString(databasePool, x))
    }, character(1))
    score_perc_sql <- formatSqlNumeric(varImportance$score_perc, quoted = FALSE, digits = 6L)
    score_no_sql <- formatSqlNumeric(varImportance$score_no, quoted = FALSE, digits = 6L)
    drm_id_sql <- vapply(suppressWarnings(as.integer(varImportance$drm_id)), function(x) if (is.na(x)) "0" else sprintf("%d", x), character(1))
    rank_sql <- vapply(suppressWarnings(as.integer(varImportance$rank)), function(x) if (is.na(x)) "NULL" else sprintf("%d", x), character(1))

    # Construct the query part for each row (true SQL NULL for NA/NaN/Inf instead of unquoted NA)
    query_values <- sprintf("(NULL, %d, %s, %s, %s, %s, %s, NOW())",
                            modelID,
                            quoted_feature_names,
                            drm_id_sql,
                            score_perc_sql,
                            score_no_sql,
                            rank_sql)

    query <- paste("INSERT INTO `models_variables` (`id`, `mid`, `feature_name`, `drm_id`, `score_perc`, `score_no`, `rank`, `created`) VALUES",
                   paste(query_values, collapse = ", "),
                   "ON DUPLICATE KEY UPDATE score_perc=VALUES(score_perc), score_no=VALUES(score_no), rank=VALUES(rank)")

    results <- tryCatch({
        dbExecute(databasePool, query)
    }, error = function(e) {
        cat("Error executing saveVariableImportance query for modelID", modelID, ":", conditionMessage(e), "\n")
        return(NULL)
    })

    # Calculate deterministic hash over unique ordered feature names
    unique_features_ordered <- sort(unique(as.character(varImportance$feature_name)), decreasing = FALSE)
    mv_hash <- digest::digest(paste(unique_features_ordered, collapse = ','), algo = "md5", serialize = FALSE)

    tryCatch({
        updateDatabaseField("models", "mv_hash", mv_hash, "id", modelID)
    }, error = function(e) {
        cat("Error updating mv_hash field for modelID", modelID, ":", conditionMessage(e), "\n")
        return(NULL)
    })

    return(results)
}


#' @title Save RFE results
#' @description  Save new resample with selected columns from RFE
#' @param modelData
#' @param modelPredictors
#' @param dataTraining
#' @param resampleID
#' @return 
db.apps.pandora.saveRecursiveFeatureElimination <- function(modelData, modelPredictors, dataTraining, resampleID){

    newResampleID <- FALSE

    query <- sqlInterpolate(databasePool, "SELECT * FROM `dataset_resamples` WHERE `id` = ?resampleID AND `data_source` = ?data_source AND `status` = ?status LIMIT 1;", resampleID=resampleID, data_source=0, status=3)
    originalResample <- dbGetQuery(databasePool, query)
    if (nrow(originalResample) == 0) {
        cat(paste0("===> ERROR: saveRecursiveFeatureElimination could not find parent resampleID: ", resampleID, "\r\n"))
        return(FALSE)
    }

    orig_pt <- suppressWarnings(as.integer(originalResample$problemType[1]))
    if (is.na(orig_pt) || !(orig_pt %in% c(1L, 2L, 4L))) {
        orig_pt <- 1L
    }

    sql <- "INSERT INTO `dataset_resamples`
                (
                    `id`,
                    `dqid`,
                    `ufid`,
                    `ufid_train`,
                    `ufid_test`,
                    `data_source`,
                    `parent_resample_id`,
                    `samples_total`,
                    `samples_training`,
                    `samples_testing`,
                    `features_total`,
                    `selectedOptions`,
                    `datapoints`,
                    `problemType`,
                    `group_column`,
                    `batch_column`,
                    `batch_method`,
                    `time_column`,
                    `status`,
                    `servers_finished`,
                    `processing_time`,
                    `error`,
                    `created`,
                    `updated`
                )
                    VALUES
                (
                    NULL,
                    ?dqid,
                    ?ufid,
                    NULL,
                    NULL,
                    '1',
                    ?parent_resample_id,
                    ?samples_total,
                    ?samples_training,
                    ?samples_testing,
                    ?features_total,
                    ?selected_options,
                    ?datapoints,
                    ?problem_type,
                    ?group_column,
                    ?batch_column,
                    ?batch_method,
                    ?time_column,
                    '3',
                    '0',
                    NULL,
                    NULL,
                    NOW(),
                    NOW()
                );"

    opt_chr_col <- function(df, col_name) {
        if (!(col_name %in% names(df)) || nrow(df) == 0L || is.null(df[[col_name]][1L]) || is.na(df[[col_name]][1L])) {
            return(NA_character_)
        }
        v <- as.character(df[[col_name]][1L])
        if (nzchar(v)) v else NA_character_
    }

    selectedOptions <- list(jsonlite::fromJSON(originalResample$selectedOptions, simplifyVector = TRUE))
    selectedOptions[[1]]$features <- I(as.character(modelPredictors))
    if (!is.null(selectedOptions[[1]]$subjects)) {
        selectedOptions[[1]]$subjects <- I(as.character(selectedOptions[[1]]$subjects))
    }
    selectedOptions[[1]]$parentResampleID <- as.integer(resampleID)

    query <- pool::sqlInterpolate(databasePool, sql, 
            dqid=originalResample$dqid, 
            ufid=originalResample$ufid, 
            parent_resample_id=as.integer(resampleID),
            samples_total=as.numeric(originalResample$samples_total), 
            samples_training=as.numeric(originalResample$samples_training), 
            samples_testing=as.numeric(originalResample$samples_testing), 
            features_total=as.numeric(length(modelPredictors)), 
            selected_options=as.character(jsonlite::toJSON(selectedOptions[[1]], auto_unbox = TRUE)), 
            datapoints=as.numeric(length(modelPredictors) * as.numeric(originalResample$samples_total)),
            problem_type=as.integer(orig_pt),
            group_column=opt_chr_col(originalResample, "group_column"),
            batch_column=opt_chr_col(originalResample, "batch_column"),
            batch_method=opt_chr_col(originalResample, "batch_method"),
            time_column=opt_chr_col(originalResample, "time_column")
        )

    exec_res <- dbExecuteGetLastId(query, accept_counts = c(1L))
    if(!is.null(exec_res$last_id)){
        newResampleID <- exec_res$last_id
    }
    
    return(newResampleID)
}

#' @title Fetch partition info and file paths for a resample row scoped strictly to queue & user
#' @keywords internal
db.apps.getResamplePartitionInfo <- function(parent_id, queue_id, user_id) {
    pid <- suppressWarnings(as.integer(parent_id)[1L])
    qid <- suppressWarnings(as.integer(queue_id)[1L])
    uid <- suppressWarnings(as.integer(user_id)[1L])
    if (is.na(pid) || pid <= 0L || is.na(qid) || qid <= 0L || is.na(uid) || uid <= 0L) {
        return(data.frame())
    }
    sql <- "SELECT
                dr.id,
                dr.dqid,
                dr.ufid,
                dr.ufid_train,
                dr.ufid_test,
                dr.data_source,
                dr.parent_resample_id,
                dr.samples_total,
                dr.samples_training,
                dr.samples_testing,
                dr.features_total,
                dr.selectedOptions,
                dr.datapoints,
                dr.problemType,
                dr.group_column,
                dr.batch_column,
                dr.batch_method,
                dr.time_column,
                dr.status,
                uft.file_path AS remotePathTrain,
                ufte.file_path AS remotePathTest
            FROM dataset_resamples dr
            INNER JOIN dataset_queue dq ON dq.id = dr.dqid
            LEFT JOIN users_files uft ON uft.id = dr.ufid_train AND uft.uid = dq.uid
            LEFT JOIN users_files ufte ON ufte.id = dr.ufid_test AND ufte.uid = dq.uid
            WHERE dr.id = ?resampleID AND dr.dqid = ?queueID AND dq.uid = ?userID
            LIMIT 1;"
    query <- sqlInterpolate(databasePool, sql, resampleID = pid, queueID = qid, userID = uid)
    dbGetQuery(databasePool, query)
}

#' @title Ensure a data_source = 3 permuted twin row exists for a post-RFE child resample
#' @keywords internal
db.apps.pandora.ensureRfePermutedTwin <- function(queueID, rfeResampleID, origResampleID = NULL, userID = NULL) {
    q_chk <- "SELECT id FROM dataset_resamples WHERE dqid = ?dqid AND data_source = 3 AND parent_resample_id IN (?rfe_id, ?orig_id) LIMIT 1;"
    orig_id_val <- if (!is.null(origResampleID) && is.finite(as.numeric(origResampleID))) as.integer(origResampleID) else as.integer(rfeResampleID)
    chk <- dbGetQuery(databasePool, sqlInterpolate(databasePool, q_chk, dqid = as.integer(queueID), rfe_id = as.integer(rfeResampleID), orig_id = orig_id_val))
    if (nrow(chk) > 0L) {
        return(as.integer(chk$id[1]))
    }

    eff_uid <- if (!is.null(userID)) userID else getOption("pandora.current_uid", NA_integer_)
    rfe_row <- db.apps.getResamplePartitionInfo(rfeResampleID, queueID, eff_uid)
    if (nrow(rfe_row) == 0L) {
        return(NULL)
    }
    rfe_opts <- tryCatch(jsonlite::fromJSON(as.character(rfe_row$selectedOptions[1]), simplifyVector = TRUE), error = function(e) list())
    if (!is.list(rfe_opts)) rfe_opts <- list()
    if (!is.null(rfe_opts$features)) rfe_opts$features <- I(as.character(rfe_opts$features))
    if (!is.null(rfe_opts$subjects)) rfe_opts$subjects <- I(as.character(rfe_opts$subjects))
    rfe_opts$parentResampleID <- as.integer(rfeResampleID)
    rfe_opts$isPermutedNull <- TRUE

    pt <- suppressWarnings(as.integer(rfe_row$problemType[1]))
    if (is.na(pt) || !(pt %in% c(1L, 2L, 4L))) pt <- 1L

    opt_chr_col <- function(df, col_name) {
        if (!(col_name %in% names(df)) || nrow(df) == 0L || is.null(df[[col_name]][1L]) || is.na(df[[col_name]][1L])) {
            return(NA_character_)
        }
        v <- as.character(df[[col_name]][1L])
        if (nzchar(v)) v else NA_character_
    }

    ins_sql <- "INSERT INTO `dataset_resamples`
        (`id`, `dqid`, `ufid`, `ufid_train`, `ufid_test`, `data_source`, `parent_resample_id`,
         `samples_total`, `samples_training`, `samples_testing`, `features_total`, `selectedOptions`,
         `datapoints`, `problemType`, `group_column`, `batch_column`, `batch_method`, `time_column`,
         `status`, `servers_finished`, `processing_time`, `error`, `created`, `updated`)
        VALUES
        (NULL, ?dqid, ?ufid, NULL, NULL, 3, ?parent_resample_id,
         ?samples_total, 0, 0, ?features_total, ?selected_options,
         ?datapoints, ?problem_type, ?group_column, ?batch_column, ?batch_method, ?time_column,
         2, 0, NULL, NULL, NOW(), NOW());"

    ins_q <- pool::sqlInterpolate(
        databasePool, ins_sql,
        dqid = as.integer(queueID),
        ufid = as.integer(rfe_row$ufid[1]),
        parent_resample_id = as.integer(rfeResampleID),
        samples_total = as.integer(rfe_row$samples_total[1]),
        features_total = as.integer(rfe_row$features_total[1]),
        selected_options = as.character(jsonlite::toJSON(rfe_opts, auto_unbox = TRUE)),
        datapoints = as.integer(rfe_row$datapoints[1]),
        problem_type = as.integer(pt),
        group_column = opt_chr_col(rfe_row, "group_column"),
        batch_column = opt_chr_col(rfe_row, "batch_column"),
        batch_method = opt_chr_col(rfe_row, "batch_method"),
        time_column = opt_chr_col(rfe_row, "time_column")
    )
    exec_res <- dbExecuteGetLastId(ins_q, accept_counts = c(1L))
    if (!is.null(exec_res$last_id)) as.integer(exec_res$last_id) else NULL
}

#' @title copyResampleMappings
#' @description  Copy values from existing resample to a new one (duplicate)
#' @param queueID
#' @param resampleFromID
#' @param resampleToID
#' @return numeric
copyResampleMappings <- function(queueID, resampleFromID, resampleToID){

    sql <- "INSERT INTO dataset_resamples_mappings
                (dqid, drid, class_column, class_type, class_original, class_remapped, class_possition, created)
            SELECT 
                dqid, ?resampleToID, class_column, class_type, class_original, class_remapped, class_possition, created
            FROM 
                dataset_resamples_mappings
            WHERE 
                dqid = ?queueID AND drid = ?resampleFromID;"

    query <- sqlInterpolate(databasePool, sql,
        queueID=queueID,
        resampleToID=resampleToID, 
        resampleFromID=resampleFromID)

    results <- dbExecute(databasePool, query)

    return(results)
}
