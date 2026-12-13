## =============================================================================
## Multi-User Isolated Scientific Activity Logger for R (SIMON, Analysis, Plots)
## Writes structured single-line JSONL records to:
##   server/backend/source/logs/users/uid_<uid>/{all,simon,plots,analysis,api-backend}.jsonl
## Matches PHP PANDORA\System\UserActivityLogger schema & path sanitization.
## =============================================================================

pandora_resolve_users_logs_dir <- function() {
    candidates <- c(
        "server/backend/source/logs",
        file.path(getwd(), "server/backend/source/logs")
    )
    base_dir <- NULL
    for (cand in candidates) {
        if (dir.exists(cand)) {
            base_dir <- normalizePath(cand, mustWork = FALSE)
            break
        }
    }
    if (is.null(base_dir)) {
        base_dir <- normalizePath("server/backend/source/logs", mustWork = FALSE)
        dir.create(base_dir, recursive = TRUE, showWarnings = FALSE)
    }
    users_dir <- file.path(base_dir, "users")
    if (exists("pandora_ensure_private_dir", mode = "function")) {
        pandora_ensure_private_dir(users_dir, mode = "2770", fallback_mode = "0770")
    } else {
        if (!dir.exists(users_dir)) {
            dir.create(users_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
        }
        try(suppressWarnings(Sys.chmod(users_dir, mode = "0770", use_umask = FALSE)), silent = TRUE)
    }
    users_dir
}

pandora_sanitize_log <- function(text) {
    if (is.null(text) || length(text) == 0L) {
        return("")
    }
    clean <- paste(as.character(text), collapse = " ")
    clean <- gsub("[\r\n]+", " ", clean)

    if (exists("TEMP_DIR", inherits = TRUE)) {
        td <- as.character(base::get("TEMP_DIR", inherits = TRUE))
        if (nzchar(td)) {
            clean <- gsub(td, "[tmp]", clean, fixed = TRUE)
        }
    }
    if (exists("pandoraConfig", inherits = TRUE)) {
        cfg <- base::get("pandoraConfig", inherits = TRUE)
        if (!is.null(cfg$salt) && nzchar(as.character(cfg$salt))) {
            clean <- gsub(as.character(cfg$salt), "[redacted]", clean, fixed = TRUE)
        }
        if (!is.null(cfg$storage$local$data_path) && nzchar(as.character(cfg$storage$local$data_path))) {
            dp <- sub("/+$", "", as.character(cfg$storage$local$data_path))
            clean <- gsub(paste0(dp, "/"), "", clean, fixed = TRUE)
            clean <- gsub(dp, "[storage]", clean, fixed = TRUE)
        }
    }

    clean <- gsub("<e2><80><94>|<e2><80><93>", "-", clean, ignore.case = TRUE)
    clean <- gsub("<c2><b7>", "/", clean, ignore.case = TRUE)
    clean <- gsub("/?mnt/projects/[^[:space:]\"']+/", "", clean, perl = TRUE)
    clean <- gsub("\\busers/[0-9]+/uploads/(?:queue/[0-9]+/)?", "", clean, perl = TRUE)
    clean <- gsub("/tmp/[A-Za-z0-9._-]+/(?:downloads|cache)/[^[:space:]\"']*", "[temp-file]", clean, perl = TRUE)
    clean <- gsub("\\s{2,}", " ", clean, perl = TRUE)
    trimws(clean)
}

pandora_log_user <- function(
    uid,
    channel = "plots",
    level = "INFO",
    message = "",
    scope = NULL,
    duration_ms = NULL,
    event = NULL,
    meta = NULL
) {
    tryCatch({
        uid_int <- suppressWarnings(as.integer(uid)[1L])
        if (is.na(uid_int) || uid_int <= 0L) {
            return(invisible(FALSE))
        }
        clean_msg <- pandora_sanitize_log(message)
        if (!nzchar(clean_msg)) {
            return(invisible(FALSE))
        }

        ch_norm <- tolower(trimws(as.character(channel)[1L]))
        slug <- if (ch_norm %in% c("simon", "cron")) {
            "simon"
        } else if (ch_norm %in% c("analysis")) {
            "analysis"
        } else if (ch_norm %in% c("api-backend", "workspace", "api")) {
            "api-backend"
        } else {
            "plots"
        }

        channel_label <- switch(
            slug,
            "simon" = "SIMON",
            "analysis" = "Analysis",
            "api-backend" = "Workspace & API",
            "Plots & Discovery"
        )

        lvl_raw <- toupper(trimws(as.character(level)[1L]))
        norm_level <- if (lvl_raw %in% c("SUCCESS", "OK", "DONE", "COMPLETED")) {
            "SUCCESS"
        } else if (lvl_raw %in% c("WARN", "WARNING")) {
            "WARN"
        } else if (lvl_raw %in% c("ERROR", "ERR", "FATAL")) {
            "ERROR"
        } else {
            "INFO"
        }

        now_num <- as.numeric(Sys.time())
        rec <- list(
            ts = format(as.POSIXct(now_num, origin = "1970-01-01"), "%Y-%m-%d %H:%M:%S"),
            epoch_ms = round(now_num * 1000),
            level = norm_level,
            channel = channel_label,
            scope = if (!is.null(scope) && nzchar(trimws(as.character(scope)[1L]))) pandora_sanitize_log(scope) else NULL,
            event = if (!is.null(event) && nzchar(as.character(event)[1L])) as.character(event)[1L] else NULL,
            message = clean_msg,
            duration_ms = if (!is.null(duration_ms) && is.finite(suppressWarnings(as.numeric(duration_ms)[1L]))) as.integer(round(as.numeric(duration_ms)[1L])) else NULL
        )
        if (!is.null(meta) && is.list(meta) && length(meta) > 0L) {
            rec$meta <- meta
        }

        json_line <- paste0(jsonlite::toJSON(rec, auto_unbox = TRUE, null = "null"), "\n")
        json_line <- gsub(" <e2><80><94> |<e2><80><94>|<e2><80><93>", " - ", json_line, ignore.case = TRUE)
        json_line <- gsub(" <c2><b7> |<c2><b7>", " / ", json_line, ignore.case = TRUE)
        json_line <- gsub("  +", " ", json_line)

        users_dir <- pandora_resolve_users_logs_dir()
        user_dir <- file.path(users_dir, paste0("uid_", uid_int))
        if (exists("pandora_ensure_private_dir", mode = "function")) {
            pandora_ensure_private_dir(user_dir, mode = "2770", fallback_mode = "0770")
        } else {
            if (!dir.exists(user_dir)) {
                dir.create(user_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
            }
            try(suppressWarnings(Sys.chmod(user_dir, mode = "0770", use_umask = FALSE)), silent = TRUE)
        }

        targets <- c(
            file.path(user_dir, paste0(slug, ".jsonl")),
            file.path(user_dir, "all.jsonl")
        )
        append_locked_jsonl <- function(tf, line) {
            lk <- if (requireNamespace("filelock", quietly = TRUE)) {
                lock_file <- paste0(tf, ".lock")
                l_obj <- tryCatch(filelock::lock(lock_file, timeout = 2000L), error = function(e) NULL)
                if (!is.null(l_obj)) {
                    try(suppressWarnings(Sys.chmod(lock_file, mode = "0660", use_umask = FALSE)), silent = TRUE)
                }
                l_obj
            } else {
                NULL
            }
            if (!is.null(lk)) {
                on.exit(try(filelock::unlock(lk), silent = TRUE), add = TRUE)
            }
            is_new <- !file.exists(tf)
            cat(line, file = tf, append = TRUE, sep = "")
            if (is_new) {
                try(suppressWarnings(Sys.chmod(tf, mode = "0660", use_umask = FALSE)), silent = TRUE)
            }
        }
        for (tf in targets) {
            append_locked_jsonl(tf, json_line)
        }
        invisible(TRUE)
    }, error = function(e) {
        invisible(FALSE)
    })
}

## Resolve human-readable display filename or Queue label from DB for informative R logs (strictly scoped to caller uid)
pandora_resolve_file_label <- function(file_id, uid = NULL) {
    fid <- suppressWarnings(as.integer(file_id)[1L])
    eff_uid <- if (!is.null(uid)) uid else getOption("pandora.current_uid", NULL)
    uid_int <- if (!is.null(eff_uid) && length(eff_uid) >= 1L) suppressWarnings(as.integer(eff_uid[1L])) else NA_integer_
    if (is.na(fid) || fid <= 0L || is.na(uid_int) || uid_int <= 0L || !exists("databasePool", inherits = TRUE)) {
        return(if (!is.na(fid) && fid > 0L) paste0("File #", fid) else "Dataset")
    }
    db_pool <- base::get("databasePool", inherits = TRUE)
    res <- tryCatch({
        q <- DBI::sqlInterpolate(
            db_pool,
            "SELECT display_filename FROM users_files WHERE id = ?fid AND uid = ?uid LIMIT 1;",
            fid = fid,
            uid = uid_int
        )
        DBI::dbGetQuery(db_pool, q)
    }, error = function(e) NULL)
    if (!is.null(res) && nrow(res) > 0L && nzchar(as.character(res$display_filename[1L]))) {
        return(paste0(as.character(res$display_filename[1L]), " (#", fid, ")"))
    }
    paste0("File #", fid)
}

pandora_resolve_resample_scope <- function(resample_id, model_id = NULL, uid = NULL) {
    rid <- suppressWarnings(as.integer(resample_id)[1L])
    if (is.na(rid) || rid <= 0L || !exists("databasePool", inherits = TRUE)) {
        return("Exploration")
    }
    eff_uid <- if (!is.null(uid)) uid else getOption("pandora.current_uid", NULL)
    uid_int <- if (!is.null(eff_uid) && length(eff_uid) >= 1L) suppressWarnings(as.integer(eff_uid[1L])) else NA_integer_
    res <- NULL
    if (!is.na(uid_int) && uid_int > 0L) {
        db_pool <- base::get("databasePool", inherits = TRUE)
        res <- tryCatch({
            q <- DBI::sqlInterpolate(
                db_pool,
                "SELECT dr.dqid, dq.name FROM dataset_resamples dr INNER JOIN dataset_queue dq ON dr.dqid = dq.id WHERE dr.id = ?rid AND dq.uid = ?uid LIMIT 1;",
                rid = rid,
                uid = uid_int
            )
            DBI::dbGetQuery(db_pool, q)
        }, error = function(e) NULL)
    }
    scope <- if (!is.null(res) && nrow(res) > 0L) {
        paste0("Queue #", res$dqid[1L], " / Split #", rid)
    } else {
        paste0("Split #", rid)
    }
    mid <- suppressWarnings(as.integer(model_id)[1L])
    if (!is.na(mid) && mid > 0L) {
        scope <- paste0(scope, " / Model #", mid)
    }
    scope
}

pandora_auto_extract_scope <- function(req, dots, fallback_label = "Analysis") {
    fid <- NA_integer_
    rid <- NA_integer_
    mid <- NA_integer_
    req_uid <- if (!is.null(req$uid)) suppressWarnings(as.integer(req$uid)[1L]) else NA_integer_
    if (is.na(req_uid) || req_uid <= 0L) {
        return(fallback_label)
    }

    if (!is.null(dots$selectedFileID)) {
        fid <- suppressWarnings(as.integer(dots$selectedFileID)[1L])
    }
    if (!is.null(dots$resampleID)) {
        rid <- suppressWarnings(as.integer(dots$resampleID)[1L])
    }
    if (!is.null(dots$modelID)) {
        mid <- suppressWarnings(as.integer(dots$modelID)[1L])
    }

    parse_json_candidate <- function(raw_str) {
        if (is.null(raw_str) || !is.character(raw_str) || length(raw_str) < 1L || !nzchar(raw_str[1L])) {
            return(NULL)
        }
        tryCatch(jsonlite::fromJSON(raw_str[1L], simplifyVector = TRUE), error = function(e) NULL)
    }

    if (is.na(fid) && is.na(rid) && !is.null(dots$settings)) {
        st <- parse_json_candidate(dots$settings)
        if (is.list(st)) {
            if (!is.null(st$selectedFileID)) fid <- suppressWarnings(as.integer(st$selectedFileID)[1L])
            if (!is.null(st$resampleID)) rid <- suppressWarnings(as.integer(st$resampleID)[1L])
            if (!is.null(st$selectedModels) && length(st$selectedModels) == 1L) {
                mid <- suppressWarnings(as.integer(st$selectedModels)[1L])
            }
        }
    }

    if (is.na(fid) && is.na(rid) && !is.null(req$postBody)) {
        pb <- parse_json_candidate(req$postBody)
        if (is.list(pb)) {
            if (!is.null(pb$selectedFileID)) fid <- suppressWarnings(as.integer(pb$selectedFileID)[1L])
            if (!is.null(pb$resampleID)) rid <- suppressWarnings(as.integer(pb$resampleID)[1L])
            if (!is.null(pb$modelID)) mid <- suppressWarnings(as.integer(pb$modelID)[1L])
        }
    }

    if (!is.na(fid) && fid > 0L) {
        return(pandora_resolve_file_label(fid, uid = req_uid))
    }
    if (!is.na(rid) && rid > 0L) {
        return(pandora_resolve_resample_scope(rid, if (!is.na(mid) && mid > 0L) mid else NULL, uid = req_uid))
    }
    fallback_label
}

## Wrap a Plumber endpoint handler (supports both expression(function(...)) and function(...),
## and preserves match.call() named arguments via do.call)
pandora_with_logged_endpoint <- function(channel, action_label, handler_expr, log_success = TRUE, scope_extractor = NULL) {
    force(channel)
    force(action_label)
    force(log_success)
    force(scope_extractor)
    handler_fn <- if (is.expression(handler_expr)) eval(handler_expr) else handler_expr
    force(handler_fn)

    function(req, res, ...) {
        on.exit(options(pandora.current_uid = NULL), add = TRUE)
        t0 <- proc.time()[["elapsed"]]
        dots <- list(...)
        uid <- if (!is.null(req$uid)) suppressWarnings(as.integer(req$uid)[1L]) else NA_integer_
        req$.pandora_logged_custom <- FALSE

        resolve_safe_scope <- function(http_status = 200L) {
            st_int <- suppressWarnings(as.integer(http_status)[1L])
            if (!is.na(st_int) && st_int >= 400L) {
                return(action_label)
            }
            s_txt <- pandora_auto_extract_scope(req, dots, action_label)
            if (is.function(scope_extractor)) {
                custom_scope <- tryCatch(scope_extractor(req, dots), error = function(e) NULL)
                if (!is.null(custom_scope) && nzchar(as.character(custom_scope)[1L])) {
                    s_txt <- as.character(custom_scope)[1L]
                }
            }
            s_txt
        }

        fn_formals <- names(formals(handler_fn))
        raw_call_args <- c(list(req = req, res = res), dots)
        call_args <- if (is.null(fn_formals) || length(fn_formals) == 0L) {
            list()
        } else if ("..." %in% fn_formals) {
            raw_call_args
        } else {
            raw_call_args[intersect(names(raw_call_args), fn_formals)]
        }

        out <- tryCatch(
            do.call(handler_fn, call_args),
            error = function(err) {
                elapsed_ms <- as.integer(round((proc.time()[["elapsed"]] - t0) * 1000))
                if (!is.na(uid) && uid > 0L) {
                    pandora_log_user(
                        uid = uid,
                        channel = channel,
                        level = "ERROR",
                        scope = action_label,
                        event = paste0(channel, ".error"),
                        message = paste0(action_label, " failed: ", conditionMessage(err)),
                        duration_ms = elapsed_ms
                    )
                }
                stop(err)
            }
        )

        elapsed_ms <- as.integer(round((proc.time()[["elapsed"]] - t0) * 1000))
        http_status <- if (!is.null(res) && !is.null(res$status)) suppressWarnings(as.integer(res$status)[1L]) else 200L
        if (is.na(http_status)) http_status <- 200L
        if (http_status >= 400L) {
            return(out)
        }
        if (isTRUE(log_success) && !isTRUE(req$.pandora_logged_custom) && !is.na(uid) && uid > 0L) {
            scope_txt <- resolve_safe_scope(http_status)
            is_err_payload <- is.list(out) && (
                identical(out$status, FALSE) ||
                identical(out$status, "error") ||
                identical(out$success, FALSE)
            )
            if (is_err_payload) {
                err_detail <- ""
                if (!is.null(out$message) && is.character(out$message)) {
                    err_detail <- paste(out$message, collapse = "; ")
                } else if (!is.null(out$description) && is.character(out$description)) {
                    err_detail <- paste(out$description, collapse = "; ")
                } else if (!is.null(out$error) && is.character(out$error)) {
                    err_detail <- paste(out$error, collapse = "; ")
                }
                pandora_log_user(
                    uid = uid,
                    channel = channel,
                    level = "WARN",
                    scope = scope_txt,
                    event = paste0(channel, ".warn"),
                    message = paste0(action_label, if (nzchar(err_detail)) paste0(" - ", err_detail) else " returned empty/warning response"),
                    duration_ms = elapsed_ms
                )
            } else {
                pandora_log_user(
                    uid = uid,
                    channel = channel,
                    level = "SUCCESS",
                    scope = scope_txt,
                    event = paste0(channel, ".done"),
                    message = paste0("Completed ", action_label),
                    duration_ms = elapsed_ms
                )
            }
        }
        out
    }
}
