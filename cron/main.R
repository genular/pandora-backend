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
            pre_dir <- getwd()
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

## Resolve multi-slot cron worker identity before sourcing header.R
parse_cron_slot <- function(cli_args = commandArgs(trailingOnly = TRUE)) {
    slot_val <- NA_integer_
    for (arg_i in cli_args) {
        if (grepl("^--slot=[0-9]+$", arg_i)) {
            slot_val <- suppressWarnings(as.integer(sub("^--slot=", "", arg_i)))
            break
        }
    }
    if (is.na(slot_val) || slot_val < 1L) {
        slot_val <- suppressWarnings(as.integer(Sys.getenv("PANDORA_CRON_SLOT", "1")))
    }
    if (is.na(slot_val) || slot_val < 1L) {
        slot_val <- 1L
    }
    slot_val
}
CRON_SLOT <- parse_cron_slot()
Sys.setenv(PANDORA_CRON_SLOT = as.character(CRON_SLOT))
CRON_MASTER_PID <- as.integer(Sys.getpid())
WORKER_ID <- sprintf("%s:slot%d:pid%d", as.character(Sys.info()[["nodename"]]), CRON_SLOT, CRON_MASTER_PID)

# Set global CRON execution time limit in seconds, this is not model train time out limit
# 604800 <- 7 days
globalTimeLimit <- 604800

source("server/includes/header.R")
source("cron/functions/database.R")
source("cron/functions/helpers.R")
source("cron/functions/batchAdjust.R")
source("cron/functions/supervisor.R")

BACKEND_ROOT_DIR <- normalizePath(getwd(), mustWork = TRUE)
DEFAULT_LEASE_TTL_SEC <- 90L
MAX_INTERRUPTED_ATTEMPTS <- suppressWarnings(as.integer(trimws(Sys.getenv("PANDORA_CRON_MAX_ATTEMPTS", "2")))[1L])
if (is.na(MAX_INTERRUPTED_ATTEMPTS) || MAX_INTERRUPTED_ATTEMPTS < 1L) {
    MAX_INTERRUPTED_ATTEMPTS <- 2L
} else if (MAX_INTERRUPTED_ATTEMPTS > 5L) {
    MAX_INTERRUPTED_ATTEMPTS <- 5L
}

## Ensure UPTIME_PID is strictly slot-scoped regardless of header.R version
slot_pid_suffix <- paste0("_slot_", CRON_SLOT, ".pid")
if (!exists("UPTIME_PID", inherits = TRUE) || !base::endsWith(as.character(UPTIME_PID), slot_pid_suffix)) {
    UPTIME_PID <- file.path(TEMP_DIR, paste0("uptime_", SERVER_NAME, slot_pid_suffix))
}

claimed_queue_id <- NULL
owns_pid_file <- FALSE
cron_cleanup_done <- FALSE

slot_prefix <- function(qid = NULL) {
    q_eff <- qid
    if (is.null(q_eff) && !is.null(claimed_queue_id)) {
        q_eff <- claimed_queue_id
    } else if (is.null(q_eff) && exists("serverData", inherits = TRUE)) {
        sd <- base::get("serverData", inherits = TRUE)
        if (is.list(sd) && !is.null(sd$queueID)) {
            q_eff <- sd$queueID
        }
    }
    q_lbl <- if (!is.null(q_eff) && length(q_eff) >= 1L && !is.na(q_eff[1L]) && nzchar(as.character(q_eff[1L]))) {
        as.character(q_eff[1L])
    } else {
        "-"
    }
    sprintf("[slot%d:q%s] ", CRON_SLOT, q_lbl)
}

cron_pid_is_alive <- function(pid) {
    p_i <- suppressWarnings(as.integer(pid)[1L])
    if (is.na(p_i) || p_i <= 0L) return(FALSE)
    if (dir.exists("/proc")) {
        proc_dir <- paste0("/proc/", p_i)
        if (!dir.exists(proc_dir)) return(FALSE)
        stat_file <- file.path(proc_dir, "stat")
        if (file.exists(stat_file)) {
            st_line <- tryCatch(readLines(stat_file, n = 1L, warn = FALSE), error = function(e) "")
            if (length(st_line) == 1L && nzchar(st_line)) {
                after_comm <- sub("^.*\\)\\s*", "", st_line)
                if (identical(substr(after_comm, 1L, 1L), "Z")) return(FALSE)
            }
        }
        return(TRUE)
    }
    rc <- tryCatch(
        suppressWarnings(system2("kill", c("-0", as.character(p_i)), stdout = FALSE, stderr = FALSE)),
        error = function(e) 1L
    )
    identical(as.integer(rc), 0L)
}

cron_kill_own_children <- function() {
    if (exists("pandora_kill_own_children", mode = "function")) {
        return(invisible(pandora_kill_own_children()))
    }
    root_pid <- as.integer(Sys.getpid())
    ps_lines <- tryCatch(
        suppressWarnings(system2("ps", c("-eo", "pid=,ppid="), stdout = TRUE, stderr = FALSE)),
        error = function(e) character(0)
    )
    if (length(ps_lines) == 0L) return(invisible(integer(0)))
    pids <- integer(0)
    ppids <- integer(0)
    for (ln in ps_lines) {
        tr <- trimws(ln)
        if (!nzchar(tr)) next
        parts <- strsplit(tr, "\\s+", perl = TRUE)[[1L]]
        if (length(parts) >= 2L) {
            p_i <- suppressWarnings(as.integer(parts[1L]))
            pp_i <- suppressWarnings(as.integer(parts[2L]))
            if (!is.na(p_i) && !is.na(pp_i) && p_i > 0L) {
                pids <- c(pids, p_i)
                ppids <- c(ppids, pp_i)
            }
        }
    }
    if (length(pids) == 0L) return(invisible(integer(0)))
    descendants <- integer(0)
    frontier <- root_pid
    while (length(frontier) > 0L) {
        kids <- setdiff(pids[ppids %in% frontier], c(root_pid, descendants))
        if (length(kids) == 0L) break
        descendants <- c(descendants, kids)
        frontier <- kids
    }
    if (length(descendants) > 0L) {
        targets <- rev(descendants)
        cat(paste0(slot_prefix(), "===> INFO: Found ", length(targets), " orphaned descendant process(es) at end of analysis: ", paste(targets, collapse = ", "), "\r\n"))
        for (kp in targets) {
            try(tools::pskill(kp, signal = 15L), silent = TRUE)
        }
        Sys.sleep(0.2)
        for (kp in targets) {
            if (cron_pid_is_alive(kp)) {
                try(tools::pskill(kp, signal = 9L), silent = TRUE)
            }
        }
    }
    invisible(descendants)
}

cron_release_and_cleanup <- function(close_pool = FALSE) {
    # Guard so child processes never release the parent lease or delete its PID file
    if (!identical(as.integer(Sys.getpid()), CRON_MASTER_PID)) {
        return(invisible(NULL))
    }
    if (exists("pandora_kill_active_isolated_worker", mode = "function")) {
        try(pandora_kill_active_isolated_worker(grace_sec = 2), silent = TRUE)
    }
    if (!is.null(claimed_queue_id)) {
        qid_rel <- claimed_queue_id
        claimed_queue_id <<- NULL
        try(db.apps.releaseQueueLease(qid_rel, WORKER_ID), silent = TRUE)
    }
    if (isTRUE(owns_pid_file) && exists("UPTIME_PID", inherits = TRUE) && file.exists(UPTIME_PID)) {
        owns_pid_file <<- FALSE
        try(invisible(file.remove(UPTIME_PID)), silent = TRUE)
    }
    if (isTRUE(close_pool) && !isTRUE(cron_cleanup_done)) {
        cron_cleanup_done <<- TRUE
        if (exists("databasePool", inherits = TRUE)) {
            pool_obj <- base::get("databasePool", inherits = TRUE)
            if (isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
                try(pool::poolClose(pool_obj), silent = TRUE)
            }
        }
    }
    invisible(NULL)
}

.cron_exit_sentinel <- new.env(parent = emptyenv())
invisible(reg.finalizer(.cron_exit_sentinel, function(e) {
    cron_release_and_cleanup(close_pool = TRUE)
}, onexit = TRUE))

options(error = function() {
    if (identical(as.integer(Sys.getpid()), CRON_MASTER_PID)) {
        cron_release_and_cleanup(close_pool = TRUE)
        quit(save = "no", status = 1L)
    }
})

close_cron_pool_and_quit <- function(status = 0L) {
    cron_release_and_cleanup(close_pool = TRUE)
    quit(save = "no", status = status)
}

quit_with_drain_check <- function() {
    has_more <- if (exists("isStandAlone", inherits = TRUE) && isTRUE(base::get("isStandAlone", inherits = TRUE))) {
        isTRUE(tryCatch(db.apps.hasMoreClaimableQueues(), error = function(e) FALSE))
    } else {
        FALSE
    }
    close_cron_pool_and_quit(if (has_more) 20L else 0L)
}

verify_active_ownership <- function() {
    if (isTRUE(isStandAlone)) {
        return(isTRUE(db.apps.verifyActiveQueueOwnership(serverData$queueID, WORKER_ID)))
    }
    isTRUE(db.apps.checkIfQueueExsist(serverData$queueID))
}

abort_on_lost_ownership <- function(mid = NULL, path_details_obj = NULL, cleanup_fn = NULL) {
    if (is.function(cleanup_fn)) {
        try(cleanup_fn(mid, path_details_obj), silent = TRUE)
    }
    cat(paste0(slot_prefix(), "===> INFO: Active queue ownership lost (paused/canceled/deleted/reclaimed); stopping slot cleanly\r\n"))
    claimed_queue_id <<- NULL
    quit_with_drain_check()
}

ensure_queue_lease_or_exit <- function(ttl = DEFAULT_LEASE_TTL_SEC) {
    if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        res <- db.apps.renewQueueLeaseDetailed(claimed_queue_id, WORKER_ID, lease_sec = ttl)
        if (identical(res$state, "lost") || !verify_active_ownership()) {
            cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled; stopping slot cleanly\r\n"))
            claimed_queue_id <<- NULL
            quit_with_drain_check()
        }
    }
    invisible(TRUE)
}

cron_global_deadline_exceeded <- function() {
    if (!exists("queue_start_time", inherits = TRUE)) return(FALSE)
    elapsed <- suppressWarnings(as.numeric(difftime(Sys.time(), queue_start_time, units = "secs")))
    is.finite(elapsed) && elapsed >= globalTimeLimit
}

script.dir <- dirname(thisFileLocation())
sourceFile <- paste0(script.dir, "/PANDORA_DATA")

## Configuration variable to detect mode of processing
isStandAlone <- !file.exists(sourceFile)

if (isStandAlone == FALSE) {
    ## Legacy single-tenant cloud-init mode (dedicated VM configured via PANDORA_DATA);
    ## kept strictly behind !isStandAlone so standalone multi-slot cron workers never kill siblings.
    process_list <- is_process_running("cron_analysis")
    kill_process_pids(process_list)

    ## Main SERVER data, when machine is created this file is created as-well via cloud-int function
    serverData <- paste(readLines(sourceFile), collapse = " ")
    serverData <- RCurl::base64Decode(serverData)
    serverData <- jsonlite::fromJSON(serverData)
} else {
    ## Secondary slot-scoped PID guard (flock on pandora_cron_slot_<N>.lock is primary exclusion);
    ## checked BEFORE claiming from MariaDB so a duplicate tick never grabs a queue lease.
    if (file.exists(UPTIME_PID)) {
        pid_info <- file.info(UPTIME_PID)
        pid_time_diff <- round(as.numeric(difftime(Sys.time(), pid_info$mtime, units = "secs")), digits = 0)
        stored_line <- tryCatch(trimws(readLines(UPTIME_PID, n = 1L, warn = FALSE)[1L]), error = function(e) NA_character_)
        stored_pid <- if (!is.na(stored_line) && grepl("^[0-9]+$", stored_line)) suppressWarnings(as.integer(stored_line)) else NA_integer_
        if (!is.na(stored_pid) && stored_pid != CRON_MASTER_PID && cron_pid_is_alive(stored_pid)) {
            if (is.finite(pid_time_diff) && pid_time_diff > globalTimeLimit) {
                cat(paste0(slot_prefix(), "===> INFO: Deleting slot PID file (pid=", stored_pid, ") exceeded global time limit of ", globalTimeLimit, " sec\r\n"))
                invisible(file.remove(UPTIME_PID))
            } else {
                cat(paste0(slot_prefix(), "===> INFO: Quitting, slot ", CRON_SLOT, " is already active under PID ", stored_pid, "\r\n"))
                close_cron_pool_and_quit(0L)
            }
        } else {
            cat(paste0(slot_prefix(), "===> INFO: Deleting stale slot PID file (age=", pid_time_diff, "s, pid=", ifelse(is.na(stored_pid), "none", stored_pid), ")\r\n"))
            invisible(file.remove(UPTIME_PID))
        }
    }

    if (exists("pandora_check_storage_budget", mode = "function")) {
        sb_pre <- pandora_check_storage_budget()
        if (identical(sb_pre$status, "critical")) {
            cat(paste0(
                slot_prefix(),
                sprintf(
                    "===> WARNING: DISK_PRESSURE_DEFERRED - deferring queue claim due to critical disk space (%.0f MiB free < %.0f MiB critical floor)\r\n",
                    as.numeric(sb_pre$free_mb),
                    as.numeric(sb_pre$critical_mb)
                )
            ))
            close_cron_pool_and_quit(0L)
        }
    }

    ## Atomically claim next eligible queue with per-user fairness (silent early exit on idle tick)
    serverData <- db.apps.claimNextQueue(WORKER_ID, initial_lease_sec = DEFAULT_LEASE_TTL_SEC)
    if (length(serverData) >= 1) {
        claimed_queue_id <- suppressWarnings(as.integer(serverData$queueID)[1L])
    }
}

if (length(serverData) < 1) {
    close_cron_pool_and_quit(0L)
}

writeLines(as.character(CRON_MASTER_PID), con = UPTIME_PID)
owns_pid_file <- TRUE

cat(paste0(slot_prefix(), "======> SIMON CRON: Processing queueID: ", serverData$queueID, " (worker=", WORKER_ID, ") <======\r\n"))
pandora_ensure_telemetry_schema(databasePool)

# Keep cron/main.R as a thin DB-only supervisor (zero ML packages, zero doMC forks).
# Heavy modeling, survival fitting, and preprocessing/RFE run inside disposable isolated
# child process groups via cron/functions/supervisor.R.
maximum_memory <- getUseableFreeMemory(basePoint = 1000, systemReserved = 2000000)
max_mem_env <- suppressWarnings(as.numeric(Sys.getenv("PANDORA_MAX_MEM_MB", "")))
if (!is.na(max_mem_env) && max_mem_env > 0) {
    maximum_memory <- min(maximum_memory, max_mem_env)
}
options(max.print = 1000000)
options(stringsAsFactors = FALSE)

worker_mem_limit_mb <- pandora_resolve_worker_mem_limit_mb(max_mem_env_mb = if (is.finite(max_mem_env) && max_mem_env > 0) max_mem_env else NULL)
java_child_mem_mb <- as.integer(max(256L, min(maximum_memory, if (worker_mem_limit_mb > 0L) floor(worker_mem_limit_mb * 0.55) else maximum_memory)))

ghost_process <- FALSE

cpu_cores <- pandora_detect_effective_cpus()
cpu_cores <- max(1L, as.integer(cpu_cores))

if (cpu_cores > 1L && cpu_cores <= 5L) {
    CORES <- cpu_cores - 1L
} else {
    CORES <- cpu_cores
}
for (cores_env_var in c("PANDORA_CRON_MAX_CORES", "PANDORA_MAX_CORES")) {
    max_cores_env <- suppressWarnings(as.numeric(trimws(Sys.getenv(cores_env_var, "")))[1L])
    if (!is.na(max_cores_env) && max_cores_env >= 1) {
        CORES <- min(CORES, as.integer(max_cores_env))
    }
}
CORES <- max(1L, as.integer(CORES))

fair_quantum_models <- suppressWarnings(as.integer(trimws(Sys.getenv("PANDORA_CRON_FAIR_QUANTUM_MODELS", "2")))[1L])
if (is.na(fair_quantum_models) || fair_quantum_models < 1L) {
    fair_quantum_models <- 2L
}
fair_quantum_sec <- suppressWarnings(as.numeric(trimws(Sys.getenv("PANDORA_CRON_FAIR_QUANTUM_SEC", "120")))[1L])
if (is.na(fair_quantum_sec) || !is.finite(fair_quantum_sec) || fair_quantum_sec <= 0) {
    fair_quantum_sec <- 120
}
quantum_models_done <- 0L
quantum_start_sec <- as.numeric(proc.time()[["elapsed"]])

cat(paste0(
    slot_prefix(),
    "===> INFO: Starting PANDORA isolated supervisor with ", CORES,
    " worker core(s), child RAM ceiling ", ifelse(worker_mem_limit_mb > 0L, paste0(worker_mem_limit_mb, " MB"), "unlimited"),
    ", max interrupted attempts=", MAX_INTERRUPTED_ATTEMPTS,
    " (worker=", WORKER_ID, ")\r\n"
))

queue_start_time <- Sys.time()
locks_dir_global <- file.path(TEMP_DIR, "locks")
create_directory(locks_dir_global)
queue_stop_flag_file <- file.path(locks_dir_global, paste0("stop_cron_analysis_", as.integer(serverData$queueID)))
step_scratch_root <- file.path(TEMP_DIR, "cron_data")
create_directory(step_scratch_root)

check_active_queue_lease <- function() {
    if (!isTRUE(isStandAlone) || is.null(claimed_queue_id)) {
        return(list(state = "ok", queue_status = 4L, deleted = FALSE))
    }
    db.apps.renewQueueLeaseDetailed(claimed_queue_id, WORKER_ID, lease_sec = DEFAULT_LEASE_TTL_SEC)
}

## Slot-scoped PID gate and UPTIME_PID write already executed around queue acquisition above.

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
## At this stage status of the queue should be changed to 3 - Marked for processing
if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
    if (!db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)) {
        cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled; stopping slot cleanly\r\n"))
        claimed_queue_id <- NULL
        quit_with_drain_check()
    }
} else {
    updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
}
db.apps.pandora.recoverOrphanedRunningResamples(serverData$queueID, max_attempts = MAX_INTERRUPTED_ATTEMPTS)
db.apps.pandora.recoverOrphanedRunningModels(serverData$queueID, max_attempts = MAX_INTERRUPTED_ATTEMPTS)

revert_preprocess_resample_if_exists <- function(rid_val) {
    if (!isTRUE(db.apps.checkIfQueueExsist(serverData$queueID))) {
        return(invisible(FALSE))
    }
    try(dbExecute(databasePool, sqlInterpolate(
        databasePool,
        if (isTRUE(.pandora_cron_db_state$attempt_cols_enabled)) {
            "UPDATE `dataset_resamples` SET `status` = 2, `attempt_count` = GREATEST(0, `attempt_count` - 1), `updated` = NOW() WHERE `id` = ?rid AND `ufid_train` IS NULL;"
        } else {
            "UPDATE `dataset_resamples` SET `status` = 2, `updated` = NOW() WHERE `id` = ?rid AND `ufid_train` IS NULL;"
        },
        rid = as.integer(rid_val)
    )), silent = TRUE)
    invisible(TRUE)
}

## If more than 1 server is started for specific dataset one must wait while 
## 1st one makes train and test partitions and save them into database, 
## so all other servers can use the same training and testing sets to process different algorithms
generateData <- function(serverData, failed_ids = integer(0), max_wait_retries = 120){
    wait_retries <- 0L
    repeat {
        ## 1st - Get JOB and its Info from database
        datasets <- db.apps.getCronJobQueue(serverData)

        if(length(datasets) < 1){
            cat(paste0(slot_prefix(), "===> INFO: Nothing to analyze! No datasets found in database for queueID: ", serverData$queueID, " \r\n"))
            if (!is.null(claimed_queue_id)) {
                if (db.apps.verifyActiveQueueOwnership(claimed_queue_id, WORKER_ID)) {
                    db.apps.updateQueueStatusIfOwned(claimed_queue_id, WORKER_ID, 6L, require_active = TRUE)
                }
                db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                claimed_queue_id <<- NULL
            }
            quit_with_drain_check()
        }else{
            cat(paste0(slot_prefix(), "===> INFO: generateData Found ", length(datasets), " resamples for queueID: ", serverData$queueID, " \r\n"))
        }

        needs_reload <- FALSE
        ## Loop all datasets and make Train and Test Sets if initial server
        for (d in seq_along(datasets)) {
            options(pandora.current_uid = suppressWarnings(as.integer(datasets[[d]]$userID)[1L]))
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
                if (cron_global_deadline_exceeded()) {
                    cat(paste0(slot_prefix(), "===> INFO: Global slot runtime window reached prior to preprocessing Split #", rid, "; yielding cleanly for next tick.\r\n"))
                    close_cron_pool_and_quit(0L)
                }
                if (isTRUE(isStandAlone) && file.exists(queue_stop_flag_file)) {
                    lchk <- check_active_queue_lease()
                    if (isTRUE(lchk$deleted)) {
                        cat(paste0(slot_prefix(), "===> INFO: Queue deleted before preprocessing Split #", rid, "; exiting cleanly.\r\n"))
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        claimed_queue_id <<- NULL
                        quit_with_drain_check()
                    } else if (!is.na(lchk$queue_status) && as.integer(lchk$queue_status) == 2L) {
                        cat(paste0(slot_prefix(), "===> INFO: Queue canceled before preprocessing Split #", rid, "; releasing slot cleanly.\r\n"))
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        if (!is.null(claimed_queue_id)) {
                            db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                            claimed_queue_id <<- NULL
                        }
                        quit_with_drain_check()
                    } else if (identical(lchk$state, "lost")) {
                        cat(paste0(slot_prefix(), "===> INFO: Queue lease lost before preprocessing Split #", rid, "; exiting cleanly.\r\n"))
                        if (!is.na(lchk$queue_status) && as.integer(lchk$queue_status) == 7L) {
                            invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        }
                        claimed_queue_id <<- NULL
                        quit_with_drain_check()
                    } else {
                        cat(paste0(slot_prefix(), "===> INFO: Stop flag detected before preprocessing Split #", rid, "; pausing cleanly.\r\n"))
                        db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, 7L, require_active = TRUE)
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        if (!is.null(claimed_queue_id)) {
                            db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                            claimed_queue_id <<- NULL
                        }
                        quit_with_drain_check()
                    }
                }
                pp_raw_to <- suppressWarnings(as.integer(datasets[[d]]$modelProcessingTimeLimit %||% 300L)[1L])
                if (is.na(pp_raw_to) || pp_raw_to <= 0L) pp_raw_to <- 300L
                is_rfe_split <- identical(suppressWarnings(as.integer(datasets[[d]]$resampleDataSource)[1L]), 0L)
                pp_env_name <- if (is_rfe_split) "PANDORA_RFE_TIMEOUT_SEC" else "PANDORA_PREPROCESS_TIMEOUT_SEC"
                pp_env_val <- suppressWarnings(as.integer(trimws(Sys.getenv(pp_env_name, "")))[1L])
                pp_timeout_sec <- if (!is.na(pp_env_val) && pp_env_val >= 30L) {
                    pp_env_val
                } else if (is_rfe_split) {
                    3600L
                } else {
                    max(600L, pp_raw_to * 2L)
                }
                ensure_queue_lease_or_exit(DEFAULT_LEASE_TTL_SEC)
                if (exists("pandora_check_storage_budget", mode = "function")) {
                    sb_pp <- pandora_check_storage_budget()
                    if (identical(sb_pp$status, "critical")) {
                        cat(paste0(
                            slot_prefix(),
                            sprintf(
                                "===> WARNING: DISK_PRESSURE_DEFERRED - deferring preprocessing for Split #%d due to critical disk space (%.0f MiB free < %.0f MiB critical floor)\r\n",
                                as.integer(rid),
                                as.numeric(sb_pp$free_mb),
                                as.numeric(sb_pp$critical_mb)
                            )
                        ))
                        now_iso_dp <- format(as.POSIXct(Sys.time(), tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
                        try(db.apps.pandora.updateQueueProgress(serverData$queueID, list(
                            queueID = as.integer(serverData$queueID),
                            workerPid = CRON_MASTER_PID,
                            updatedAt = now_iso_dp,
                            heartbeatAt = now_iso_dp,
                            stage = "disk_pressure_deferred",
                            warning = "DISK_PRESSURE_DEFERRED",
                            active = NULL
                        )), silent = TRUE)
                        pandora_log_user(
                            uid = datasets[[d]]$userID,
                            channel = "simon",
                            level = "WARN",
                            scope = paste0("Queue #", serverData$queueID, " / Split #", rid),
                            event = "simon.worker.disk_pressure",
                            message = sprintf(
                                "DISK_PRESSURE_DEFERRED: paused dispatch before Split #%d preprocessing (%.0f MiB free < %.0f MiB floor); will resume automatically once disk space recovers.",
                                as.integer(rid),
                                as.numeric(sb_pp$free_mb),
                                as.numeric(sb_pp$critical_mb)
                            ),
                            meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(rid), warning = "DISK_PRESSURE_DEFERRED")
                        )
                        if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
                            try(db.apps.yieldQueueLeaseFairly(claimed_queue_id, WORKER_ID), silent = TRUE)
                            claimed_queue_id <<- NULL
                        }
                        close_cron_pool_and_quit(0L)
                    }
                }
                pp_attempt <- db.apps.pandora.incrementResampleAttempt(rid)
                cat(paste0(slot_prefix(), "===> INFO: Generating Train and Test data resampleID: ", rid, " (isolated, timeout=", pp_timeout_sec, "s, attempt=", pp_attempt, ")\r\n"))
                pp_t0 <- proc.time()[["elapsed"]]
                pp_started_iso <- format(as.POSIXct(Sys.time(), tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
                pp_stage_init <- if (is_rfe_split) "rfe" else "preprocessing"
                pp_step_dir <- file.path(step_scratch_root, sprintf("cron_step_q%d_r%d_prep_p%d", as.integer(serverData$queueID), rid, CRON_MASTER_PID))
                dir.create(pp_step_dir, recursive = TRUE, showWarnings = FALSE, mode = "0700")
                pp_in_rds <- file.path(pp_step_dir, "step_in.rds")
                pp_out_rds <- file.path(pp_step_dir, "step_out.rds")
                pp_stage_file <- file.path(pp_step_dir, "stage.txt")
                pp_log_file <- file.path(pp_step_dir, "worker.log")
                saveRDS(list(dataset = datasets[[d]], cores = CORES, java_mem_mb = java_child_mem_mb), file = pp_in_rds, compress = FALSE)

                pp_step_res <- pandora_run_isolated_step(
                    worker_script = file.path(BACKEND_ROOT_DIR, "cron", "run_preprocess_worker.R"),
                    worker_args = c(paste0("--slot=", CRON_SLOT), pp_in_rds, pp_out_rds, pp_stage_file),
                    stage_file = pp_stage_file,
                    log_file = pp_log_file,
                    backend_dir = BACKEND_ROOT_DIR,
                    runtime_dir = TEMP_DIR,
                    timeout_sec = pp_timeout_sec,
                    initial_stage = pp_stage_init,
                    mem_limit_mb = worker_mem_limit_mb,
                    stop_flag_file = if (isTRUE(isStandAlone)) queue_stop_flag_file else NULL,
                    check_lease_fn = check_active_queue_lease,
                    on_progress_fn = function(info) {
                        if (!verify_active_ownership()) {
                            return(invisible(FALSE))
                        }
                        now_iso <- format(as.POSIXct(Sys.time(), tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
                        db.apps.pandora.updateQueueProgress(serverData$queueID, list(
                            queueID = as.integer(serverData$queueID),
                            workerPid = CRON_MASTER_PID,
                            updatedAt = now_iso,
                            heartbeatAt = now_iso,
                            active = list(
                                resampleID = rid,
                                label = if (is_rfe_split) "Feature selection (RFE)" else "Dataset preprocessing",
                                internalId = pp_stage_init,
                                stage = info$stage,
                                startedAt = pp_started_iso,
                                elapsedMs = info$elapsed_ms,
                                rssMb = info$rss_mb,
                                peakRssMb = info$peak_rss_mb,
                                memoryLimitMb = info$memory_limit_mb,
                                timeoutSec = as.integer(pp_timeout_sec),
                                childPid = info$child_pid,
                                attempt = as.integer(pp_attempt),
                                isolated = TRUE
                            )
                        ))
                    },
                    extra_env = c(PANDORA_R_DB_POOL_MAX = "2")
                )

                pp_out <- if (isTRUE(pp_step_res$ok) && file.exists(pp_out_rds)) {
                    tryCatch(readRDS(pp_out_rds), error = function(e) list(ok = FALSE, error = conditionMessage(e)))
                } else {
                    NULL
                }
                try(unlink(pp_step_dir, recursive = TRUE, force = TRUE), silent = TRUE)

                if (!is.null(pp_step_res$kill_reason) && pp_step_res$kill_reason %in% c("paused", "canceled", "deleted", "lease_lost")) {
                    kr <- pp_step_res$kill_reason
                    cat(paste0(slot_prefix(), "===> INFO: Isolated preprocessing stopped for resampleID ", rid, " (reason=", kr, ")\r\n"))
                    if (identical(kr, "paused")) {
                        revert_preprocess_resample_if_exists(rid)
                        db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, 7L, require_active = TRUE)
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        if (!is.null(claimed_queue_id)) {
                            db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                            claimed_queue_id <<- NULL
                        }
                    } else if (identical(kr, "canceled")) {
                        revert_preprocess_resample_if_exists(rid)
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        if (!is.null(claimed_queue_id)) {
                            db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                            claimed_queue_id <<- NULL
                        }
                    } else if (identical(kr, "deleted")) {
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                        claimed_queue_id <<- NULL
                    } else if (identical(kr, "lease_lost")) {
                        claimed_queue_id <<- NULL
                    }
                    quit_with_drain_check()
                }

                if (!verify_active_ownership()) {
                    q_st_chk <- tryCatch(
                        dbGetQuery(databasePool, sqlInterpolate(databasePool, "SELECT status FROM `dataset_queue` WHERE id = ?qid LIMIT 1;", qid = as.integer(serverData$queueID))),
                        error = function(e) NULL
                    )
                    if (is.data.frame(q_st_chk) && nrow(q_st_chk) >= 1L && suppressWarnings(as.integer(q_st_chk$status[1L])) %in% c(2L, 7L)) {
                        revert_preprocess_resample_if_exists(rid)
                    }
                    abort_on_lost_ownership()
                }

                preProcessStatus <- FALSE
                pp_err_msg <- NULL
                if (is.list(pp_out) && isTRUE(pp_out$ok)) {
                    preProcessStatus <- TRUE
                } else if (is.list(pp_out) && !is.null(pp_out$error) && nzchar(as.character(pp_out$error))) {
                    pp_err_msg <- as.character(pp_out$error)
                } else if (!isTRUE(pp_step_res$ok)) {
                    pp_err_msg <- pp_step_res$error_message %||% "Isolated preprocessing worker terminated unexpectedly."
                } else {
                    pp_err_msg <- "Preprocessing did not generate valid train/test partitions."
                }

                if (isFALSE(preProcessStatus)) {
                    if (!verify_active_ownership()) {
                        abort_on_lost_ownership()
                    }
                    if (nzchar(pp_step_res$log_tail %||% "")) {
                        cat(paste0(slot_prefix(), "===> WORKER LOG TAIL (resampleID=", rid, "):\n", pp_step_res$log_tail, "\n"))
                    }
                    cat(paste0(slot_prefix(), "===> ERROR: Cannot preProcess resample: ", rid, " (", pp_err_msg, ")\r\n"))
                    updateDatabaseField("dataset_resamples", "status", 6, "id", rid)
                    appendDatabaseFiled("dataset_resamples", "error", pp_err_msg, "id", rid)
                    pandora_log_user(
                        uid = datasets[[d]]$userID,
                        channel = "simon",
                        level = "ERROR",
                        scope = paste0("Queue #", serverData$queueID, " / Split #", rid),
                        event = "simon.split.error",
                        message = paste0("Failed to partition/preprocess Split #", rid, ": ", substr(pandora_sanitize_log(pp_err_msg), 1L, 300L)),
                        duration_ms = round((proc.time()[["elapsed"]] - pp_t0) * 1000),
                        meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(rid), errorCode = pp_step_res$error_code %||% "PREPROCESS_FAILED")
                    )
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
                            if (is_rfe_split) " (+ Recursive Feature Elimination)" else if (identical(as.integer(datasets[[d]]$resampleDataSource), 3L)) " [Permuted Null]" else ""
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
    if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        if (!db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)) {
            cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled; stopping slot cleanly\r\n"))
            claimed_queue_id <- NULL
            quit_with_drain_check()
        }
    } else {
        updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
    }
}

queue_started_at <- format(as.POSIXct(queue_start_time, tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
n_queue_pkgs <- length(unique(suppressWarnings(as.integer(unlist(serverData$packages)))))
all_resamples_cnt_df <- tryCatch(
    dbGetQuery(
        databasePool,
        sqlInterpolate(
            databasePool,
            "SELECT COUNT(*) AS cnt FROM `dataset_resamples` WHERE `dqid` = ?qid AND `status` IN (2, 3, 4, 5);",
            qid = as.integer(serverData$queueID)
        )
    ),
    error = function(e) NULL
)
all_resamples_cnt <- if (is.data.frame(all_resamples_cnt_df) && nrow(all_resamples_cnt_df) > 0L && !is.na(all_resamples_cnt_df$cnt[1L])) {
    as.integer(all_resamples_cnt_df$cnt[1L])
} else {
    0L
}
planned_total_slots <- max(
    as.integer(all_resamples_cnt * max(0L, n_queue_pkgs)),
    sum(vapply(datasets, function(ds) {
        if (isFALSE(ds$status) || is.null(ds$packages)) 0L else as.integer(nrow(ds$packages))
    }, integer(1)))
)
completed_durations_ms <- numeric(0)

compute_trimmed_eta_ms <- function(durations_ms, remaining_slots) {
    rem <- suppressWarnings(as.integer(remaining_slots)[1L])
    if (is.na(rem) || rem <= 0L) return(0L)
    d <- as.numeric(durations_ms)
    d <- d[is.finite(d) & d > 0]
    if (length(d) == 0L) return(NULL)
    if (length(d) >= 4L) {
        med0 <- stats::median(d)
        if (is.finite(med0) && med0 > 0) {
            d_trim <- d[d <= 3 * med0]
            if (length(d_trim) > 0L) d <- d_trim
        }
    }
    as.integer(round(stats::median(d) * rem))
}

emit_queue_progress <- function(active_info = NULL, final_override = FALSE, lease_sec = DEFAULT_LEASE_TTL_SEC, skip_lease_renew = FALSE, stage_override = NULL, allow_unowned = FALSE, warning = NULL) {
    if (!isTRUE(final_override) && !isTRUE(allow_unowned)) {
        if (!isTRUE(skip_lease_renew) && isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
            lres <- db.apps.renewQueueLeaseDetailed(claimed_queue_id, WORKER_ID, lease_sec = lease_sec)
            if (identical(lres$state, "lost") || !verify_active_ownership()) {
                return(invisible(FALSE))
            }
        } else if (!verify_active_ownership()) {
            return(invisible(FALSE))
        }
    }
    counts_df <- tryCatch(
        dbGetQuery(
            databasePool,
            sqlInterpolate(
                databasePool,
                "SELECT m.status, COUNT(*) AS cnt
                 FROM `models` m
                 INNER JOIN `dataset_resamples` dr ON dr.id = m.drid
                 WHERE dr.dqid = ?qid
                 GROUP BY m.status;",
                qid = as.integer(serverData$queueID)
            )
        ),
        error = function(e) NULL
    )
    get_cnt <- function(st) {
        if (!is.data.frame(counts_df) || nrow(counts_df) == 0L) return(0L)
        hit <- counts_df$cnt[suppressWarnings(as.integer(counts_df$status)) == as.integer(st)]
        if (length(hit) == 0L || is.na(hit[1L])) 0L else as.integer(hit[1L])
    }
    succeeded_n <- get_cnt(1L)
    failed_n <- get_cnt(0L)
    skipped_n <- get_cnt(3L)
    running_n <- if (isTRUE(final_override)) 0L else get_cnt(2L)
    done_n <- succeeded_n + failed_n + skipped_n
    total_n <- max(as.integer(planned_total_slots), done_n + running_n)
    queued_n <- if (isTRUE(final_override)) 0L else max(0L, total_n - done_n - running_n)
    pct_val <- if (total_n > 0L) round(min(100, (done_n / total_n) * 100), 1) else if (isTRUE(final_override)) 100 else 0
    now_iso <- format(as.POSIXct(Sys.time(), tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
    eta_val <- if (isTRUE(final_override)) 0L else compute_trimmed_eta_ms(completed_durations_ms, max(0L, total_n - done_n))
    med_ms <- if (length(completed_durations_ms) > 0L) as.integer(round(stats::median(completed_durations_ms))) else NULL

    payload <- list(
        queueID = as.integer(serverData$queueID),
        workerPid = CRON_MASTER_PID,
        startedAt = queue_started_at,
        updatedAt = now_iso,
        heartbeatAt = now_iso,
        total = as.integer(total_n),
        completed = as.integer(done_n),
        succeeded = as.integer(succeeded_n),
        failed = as.integer(failed_n),
        skipped = as.integer(skipped_n),
        running = as.integer(running_n),
        queued = as.integer(queued_n),
        percent = pct_val,
        medianModelMs = med_ms,
        etaMs = eta_val,
        active = if (isTRUE(final_override)) NULL else active_info
    )
    if (!is.null(stage_override) && length(stage_override) >= 1L && nzchar(as.character(stage_override)[1L])) {
        payload$stage <- as.character(stage_override)[1L]
    }
    if (!is.null(warning) && length(warning) >= 1L && nzchar(as.character(warning)[1L])) {
        payload$warning <- as.character(warning)[1L]
    }
    db.apps.pandora.updateQueueProgress(serverData$queueID, payload)
}

## Lets sort resample datasets by number of samples so we process one with more samples first
# datasets <- datasets[order(-as.numeric(datasets$samples_total)),]

revert_running_resample_to_ready_if_exists <- function(rid_val) {
    if (!isTRUE(db.apps.checkIfQueueExsist(serverData$queueID))) {
        return(invisible(FALSE))
    }
    try(dbExecute(databasePool, sqlInterpolate(
        databasePool,
        "UPDATE `dataset_resamples` SET `status` = 3, `updated` = NOW() WHERE `id` = ?rid AND `status` = 4 AND `ufid_train` IS NOT NULL;",
        rid = as.integer(rid_val)
    )), silent = TRUE)
    invisible(TRUE)
}

## MAIN DATASET LOOP START
for (ds_idx in seq_along(datasets)) {
    dataset <- datasets[[ds_idx]]
    options(pandora.current_uid = suppressWarnings(as.integer(dataset$userID)[1L]))

    if(dataset$status == FALSE){
        skipped_datasets = skipped_datasets + 1
        next()
    }
    ## make garbage collection to take place
    gc()

    if (!verify_active_ownership()) {
        abort_on_lost_ownership()
    }

    resample_time_start <- Sys.time()
    JOB_DIR <- initilizeDatasetDirectory(dataset)
    ## Development overwrite
    ## sink(paste0(JOB_DIR,"/logs/output.txt"))
    cat(paste0(slot_prefix(), "+++> INFO: Started resampleID: ", dataset$resampleID, " outcome: ", dataset$outcome, " at: ", resample_time_start, " Local-path: ", JOB_DIR, " <+++\r\n"))

    ## Mark re-sample in database that is currently processing
    updateDatabaseField("dataset_resamples", "status", 4, "id", dataset$resampleID)

    data = list(training = "",testing = "")
    outcome_and_classes <- c(dataset$outcome, dataset$classes)

    filePathTraining <- downloadDataset(dataset$remotePathTrain)
    filePathTesting <- downloadDataset(dataset$remotePathTest)

    if(isFALSE(filePathTraining) || is.na(filePathTraining) || isFALSE(filePathTesting) || is.na(filePathTesting)){
        if (!verify_active_ownership()) {
            abort_on_lost_ownership()
        }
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
        if (!verify_active_ownership()) {
            abort_on_lost_ownership()
        }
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
                if (!verify_active_ownership()) {
                    abort_on_lost_ownership()
                }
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

    ## Capture original 1-based row indices BEFORE subsetting predictor columns
    train_orig_idx <- if (".pandora_orig_row" %in% base::names(data$training)) {
        suppressWarnings(as.integer(data$training[[".pandora_orig_row"]]))
    } else {
        NULL
    }
    test_orig_idx <- if (".pandora_orig_row" %in% base::names(data$testing)) {
        suppressWarnings(as.integer(data$testing[[".pandora_orig_row"]]))
    } else {
        NULL
    }

    ## Capture train/test batch and nuisance-covariate metadata BEFORE subsetting predictor columns
    batch_method_eff <- if (exists("pandoraNormalizeBatchMethod", mode = "function")) {
        pandoraNormalizeBatchMethod(dataset$batchAdjustMethod)
    } else {
        "none"
    }
    batch_col_raw <- dataset$batchColumn
    batch_col_eff <- if (!is.null(batch_col_raw) && is.character(batch_col_raw) && length(batch_col_raw) >= 1L && nzchar(trimws(batch_col_raw[1L]))) {
        trimws(batch_col_raw[1L])
    } else {
        NULL
    }
    batch_cov_cols <- unique(trimws(as.character(dataset$residualizeCovariates %||% character(0))))
    batch_cov_cols <- batch_cov_cols[!is.na(batch_cov_cols) & nzchar(batch_cov_cols)]
    batch_meta_cols <- unique(c(batch_col_eff, batch_cov_cols))
    batch_meta_train_cols <- intersect(batch_meta_cols, base::names(data$training))
    batch_meta_test_cols <- intersect(batch_meta_cols, base::names(data$testing))
    batch_meta_train <- if (length(batch_meta_train_cols) > 0L) {
        df_btr <- base::as.data.frame(data$training[, batch_meta_train_cols, drop = FALSE], stringsAsFactors = FALSE, check.names = FALSE)
        rownames(df_btr) <- sprintf("tr_%d", seq_len(nrow(df_btr)))
        df_btr
    } else {
        NULL
    }
    batch_meta_test <- if (length(batch_meta_test_cols) > 0L) {
        base::as.data.frame(data$testing[, batch_meta_test_cols, drop = FALSE], stringsAsFactors = FALSE, check.names = FALSE)
    } else {
        NULL
    }
    batch_col_present <- if (!is.null(batch_col_eff) && !is.null(batch_meta_train) && (batch_col_eff %in% names(batch_meta_train))) batch_col_eff else NULL
    batch_cov_present <- if (!is.null(batch_meta_train)) intersect(batch_cov_cols, names(batch_meta_train)) else character(0)
    batch_enabled <- !identical(batch_method_eff, "none") && (!is.null(batch_col_present) || length(batch_cov_present) > 0L)
    batch_spec <- list(
        enabled = batch_enabled,
        method = batch_method_eff,
        batch_col = batch_col_present,
        cov_cols = batch_cov_present,
        meta_lookup = if (batch_enabled) batch_meta_train else NULL
    )

    ## Strictly exclude outcome, groupColumn, survivalTime, timeColumn, batchColumn, residualizeCovariates, and internal row index from predictors
    non_pred_cols <- unique(c(
        dataset$outcome, dataset$groupColumn, dataset$survivalTime,
        dataset$timeColumn, dataset$batchColumn, dataset$residualizeCovariates, ".pandora_orig_row"
    ))
    model_features <- setdiff(as.character(dataset$features), non_pred_cols)
    keep_cols <- intersect(
        c(model_features, dataset$outcome, if (is_survival) dataset$survivalTime else NULL),
        intersect(base::names(data$training), base::names(data$testing))
    )
    data$training <- data$training[, keep_cols, drop = FALSE]
    data$testing <- data$testing[, keep_cols, drop = FALSE]

    ## Ensure predictor columns are numeric and drop predictors that are 100% NA in training split (fitted on training only)
    pred_cols <- setdiff(keep_cols, non_pred_cols)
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
        if (!verify_active_ownership()) {
            abort_on_lost_ownership()
        }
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
    emit_queue_progress(NULL)

    ## list of models that are completely unsupported
    models_restrict <- c("null", "mxnet")
    queue_deleted <- FALSE
    rev_models <- rev(models_to_process)

    cat(paste0(slot_prefix(), "===> INFO: Starting to process models for the resample (isolated per-model workers)\n"))
    ## Loop all user selected methods and run each inside a disposable OS-isolated child process group
    for (m_idx in seq_along(rev_models)) {
        model <- rev_models[[m_idx]]
        if (cron_global_deadline_exceeded()) {
            cat(paste0(slot_prefix(), "===> INFO: Global slot runtime window reached; yielding remaining models for next tick.\r\n"))
            revert_running_resample_to_ready_if_exists(dataset$resampleID)
            close_cron_pool_and_quit(0L)
        }
        ## Checks if user requested to stop current running task
        if(isStandAlone == TRUE){
            if(file.exists(queue_stop_flag_file)){ 
                lchk <- check_active_queue_lease()
                if (isTRUE(lchk$deleted)) {
                    cat(paste0(slot_prefix(), "======> INFO: Queue deleted (stop flag detected); exiting cleanly \r\n"))
                    invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                    claimed_queue_id <- NULL
                    quit_with_drain_check()
                } else if (!is.na(lchk$queue_status) && as.integer(lchk$queue_status) == 2L) {
                    cat(paste0(slot_prefix(), "======> INFO: Queue canceled (stop flag detected); reverting resample status and releasing slot \r\n"))
                    revert_running_resample_to_ready_if_exists(dataset$resampleID)
                    invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                    if (!is.null(claimed_queue_id)) {
                        db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                        claimed_queue_id <- NULL
                    }
                    quit_with_drain_check()
                } else if (identical(lchk$state, "lost")) {
                    cat(paste0(slot_prefix(), "======> INFO: Queue lease lost (stop flag detected); exiting cleanly \r\n"))
                    if (!is.na(lchk$queue_status) && as.integer(lchk$queue_status) == 7L) {
                        revert_running_resample_to_ready_if_exists(dataset$resampleID)
                        invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                    }
                    claimed_queue_id <- NULL
                    quit_with_drain_check()
                } else {
                    cat(paste0(slot_prefix(), "======> INFO: Stopping current running task (stop flag detected) \r\n"))
                    revert_running_resample_to_ready_if_exists(dataset$resampleID)
                    queue_status <- 7
                    paused_ok <- if (!is.null(claimed_queue_id)) {
                        db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)
                    } else {
                        updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
                        TRUE
                    }
                    invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                    if (isTRUE(paused_ok)) {
                        pandora_log_user(
                            uid = dataset$userID,
                            channel = "simon",
                            level = "WARN",
                            scope = paste0("Queue #", serverData$queueID),
                            event = "simon.worker.paused",
                            message = paste0("Paused SIMON Task #", serverData$queueID),
                            meta = list(queueID = as.integer(serverData$queueID))
                        )
                        emit_queue_progress(NULL, skip_lease_renew = TRUE, allow_unowned = TRUE)
                    }
                    if (!is.null(claimed_queue_id)) {
                        db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                        claimed_queue_id <- NULL
                    }
                    cat(paste0(slot_prefix(), "======> INFO: Deleting UPTIME_PID file and exiting \r\n"))
                    quit_with_drain_check()
                }
            }
        }
        ## Used when saving model to models DB table to set training_time value
        model_time_start <- Sys.time()
        error_models <- c()
        trainModel <- NULL

        model_details <- dataset$packages[dataset$packages$internal_id %in% model, , drop = FALSE]
        if (nrow(model_details) > 1L) {
            model_details <- model_details[1L, , drop = FALSE]
        }
        cv_cfg <- dataset$cvConfig
        if (is.list(cv_cfg) && nrow(model_details) == 1L) {
            model_details$trControl <- list(list(
                method = cv_cfg$cvMethod %||% "repeatedcv",
                number = as.integer(cv_cfg$cvFolds %||% 10L),
                repeats = as.integer(cv_cfg$cvRepeats %||% 2L)
            ))
        }
        mark_model_skipped <- function(code_str, msg_str) {
            if (!verify_active_ownership()) {
                abort_on_lost_ownership()
            }
            if (nrow(model_details) >= 1L && !db.apps.checkIfModelProcessed(dataset$resampleID, model_details$id[1L])) {
                db.apps.pandora.markModelStage(
                    dataset$resampleID,
                    model_details$id[1L],
                    status = 3L,
                    stage = "skipped",
                    error_code = code_str,
                    error_msg = msg_str
                )
            }
            emit_queue_progress(NULL)
        }
        ## Set timeout from database (user selected in Start Analysis) - clamped to [10, 3600]s
        raw_timeout <- if (is.null(dataset[["modelProcessingTimeLimit"]])) 300 else suppressWarnings(as.numeric(dataset$modelProcessingTimeLimit)[1L])
        if (is.na(raw_timeout) || !is.finite(raw_timeout) || raw_timeout <= 0) {
            model_details$process_timeout <- 300
        } else {
            model_details$process_timeout <- min(3600, max(10, raw_timeout))
        }
        cat(paste0(slot_prefix(), "===> INFO: Setting model processing timeout limit to: ", model_details$process_timeout, " seconds \r\n"))
        ensure_queue_lease_or_exit(DEFAULT_LEASE_TTL_SEC)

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
            mark_model_skipped("UNSUPPORTED", paste0("Model '", model, "' is restricted/unsupported on this worker."))
            next()
        }

        if(ghost_process == TRUE){
            cat(paste0("===> INFO: Ghost process detected, skipping model: ",model," \r\n"))
            next()
        }

        cat(paste0(slot_prefix(), "===> INFO: STARTING Model: ", paste0(model_details$internal_id, " ", model_details$id, " S: ", dataset$samples_total, " F: ", length(pred_cols)), " analysis at: ", model_time_start, "\r\n"))
        if (nrow(model_details) < 1L) {
            cat(paste0(slot_prefix(), "===> WARNING: Missing package metadata for model '", model, "'; skipping.\r\n"))
            next()
        }

        ## Check if specific model for current feature set is already processed
        model_processed <- db.apps.checkIfModelProcessed(dataset$resampleID, model_details$id[1L])
        if (isTRUE(model_processed)) {
            cat(paste0(slot_prefix(), "===> INFO: SKIPPING Model is already processed. Model: ", model_details$internal_id[1L], "\r\n"))
            next()
        }

        ## Check if Queue Task still exists (if user deleted a queue while processing was running stop immediately)
        queue_exsist <- db.apps.checkIfQueueExsist(serverData$queueID)
        if (isFALSE(queue_exsist)) {
            cat(paste0(slot_prefix(), "===> INFO: Queue not found in database. Stopping model processing\r\n"))
            queue_deleted <- TRUE
            break()
        }

        model_display_label <- if (!is.null(model_details$label) && nzchar(as.character(model_details$label[1L]))) {
            paste0(as.character(model_details$label[1L]), " (", as.character(model_details$internal_id[1L]), ")")
        } else {
            as.character(model_details$internal_id[1L])
        }

        prev_attempts <- db.apps.pandora.getModelAttemptCount(dataset$resampleID, model_details$id[1L])
        if (prev_attempts >= MAX_INTERRUPTED_ATTEMPTS) {
            if (!verify_active_ownership()) {
                abort_on_lost_ownership()
            }
            max_att_msg <- sprintf(
                "Model exceeded maximum interrupted worker attempts (%d/%d) and was marked failed to prevent an infinite retry loop.",
                as.integer(prev_attempts),
                as.integer(MAX_INTERRUPTED_ATTEMPTS)
            )
            cat(paste0(slot_prefix(), "===> ERROR: ", model, " - ", max_att_msg, "\r\n"))
            db.apps.pandora.markModelStage(
                dataset$resampleID,
                model_details$id[1L],
                status = 0L,
                stage = "failed",
                error_code = "WORKER_CRASH",
                error_msg = max_att_msg
            )
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "WARN",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.failed",
                message = sprintf("Model %s failed - %s", model_display_label, max_att_msg),
                meta = list(
                    queueID = as.integer(serverData$queueID),
                    resampleID = as.integer(dataset$resampleID),
                    errorCode = "WORKER_CRASH"
                )
            )
            emit_queue_progress(NULL)
            next()
        }
        current_attempt <- as.integer(prev_attempts) + 1L

        ensure_queue_lease_or_exit(DEFAULT_LEASE_TTL_SEC)
        if (exists("pandora_check_storage_budget", mode = "function")) {
            sb_model <- pandora_check_storage_budget()
            if (identical(sb_model$status, "critical")) {
                cat(paste0(
                    slot_prefix(),
                    sprintf(
                        "===> WARNING: DISK_PRESSURE_DEFERRED - deferring dispatch of model %s (Split #%d) due to critical disk space (%.0f MiB free < %.0f MiB critical floor)\r\n",
                        as.character(model),
                        as.integer(dataset$resampleID),
                        as.numeric(sb_model$free_mb),
                        as.numeric(sb_model$critical_mb)
                    )
                ))
                revert_running_resample_to_ready_if_exists(dataset$resampleID)
                try(emit_queue_progress(
                    active_info = NULL,
                    skip_lease_renew = TRUE,
                    stage_override = "disk_pressure_deferred",
                    allow_unowned = TRUE,
                    warning = "DISK_PRESSURE_DEFERRED"
                ), silent = TRUE)
                pandora_log_user(
                    uid = dataset$userID,
                    channel = "simon",
                    level = "WARN",
                    scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                    event = "simon.worker.disk_pressure",
                    message = sprintf(
                        "DISK_PRESSURE_DEFERRED: deferred %s on Split #%d due to low disk space (%.0f MiB free < %.0f MiB floor); queue yielded cleanly without failing models.",
                        model_display_label,
                        as.integer(dataset$resampleID),
                        as.numeric(sb_model$free_mb),
                        as.numeric(sb_model$critical_mb)
                    ),
                    meta = list(
                        queueID = as.integer(serverData$queueID),
                        resampleID = as.integer(dataset$resampleID),
                        warning = "DISK_PRESSURE_DEFERRED"
                    )
                )
                if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
                    try(db.apps.yieldQueueLeaseFairly(claimed_queue_id, WORKER_ID), silent = TRUE)
                    claimed_queue_id <- NULL
                }
                close_cron_pool_and_quit(0L)
            }
        }
        ## Reserve models.id and atomically increment attempt_count BEFORE spawning the disposable worker
        reserved_model_id <- db.apps.pandora.markModelStage(
            dataset$resampleID,
            model_details$id[1L],
            status = 2L,
            stage = "loading",
            increment_attempt = TRUE
        )

        cleanup_partial_model_files <- function(mid, path_details_obj = NULL) {
            candidates <- character(0)
            if (!is.null(mid) && !is.na(mid) && suppressWarnings(as.integer(mid)) > 0L) {
                models_dir <- file.path(JOB_DIR, "models")
                base_rdata <- paste0("modelID_", model, "_", as.integer(mid), ".RData")
                p_init <- file.path(models_dir, base_rdata)
                md5_name <- digest::digest(base_rdata, algo = "md5", serialize = FALSE)
                p_ren <- file.path(models_dir, md5_name)
                p_gz <- paste0(p_ren, ".tar.gz")
                candidates <- c(candidates, p_init, p_ren, p_gz)
            }
            if (is.list(path_details_obj)) {
                for (k in c("path_initial", "renamed_path", "gzipped_path")) {
                    v <- path_details_obj[[k]]
                    if (is.character(v) && length(v) == 1L && nzchar(v)) {
                        candidates <- c(candidates, v)
                    }
                }
            }
            for (fp in unique(candidates)) {
                if (file.exists(fp)) {
                    try(file.remove(fp), silent = TRUE)
                }
            }
            invisible(TRUE)
        }

        make_active_info <- function(stage_name, rss_mb = NULL, peak_rss_mb = NULL, child_pid = NULL) {
            info_obj <- list(
                resampleID = as.integer(dataset$resampleID),
                mpid = as.integer(model_details$id[1L]),
                model = as.character(model_details$internal_id[1L]),
                internalId = as.character(model_details$internal_id[1L]),
                label = as.character(model_display_label),
                stage = as.character(stage_name),
                startedAt = format(as.POSIXct(model_time_start, tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ"),
                elapsedMs = as.integer(calculateTimeDifference(model_time_start, unit = "ms")),
                memoryLimitMb = as.integer(worker_mem_limit_mb),
                timeoutSec = as.integer(round(model_details$process_timeout)),
                attempt = as.integer(current_attempt),
                isolated = TRUE
            )
            if (!is.null(rss_mb) && !is.na(rss_mb)) info_obj$rssMb <- as.integer(rss_mb)
            if (!is.null(peak_rss_mb) && !is.na(peak_rss_mb)) info_obj$peakRssMb <- as.integer(peak_rss_mb)
            if (!is.null(child_pid) && !is.na(child_pid)) info_obj$childPid <- as.integer(child_pid)
            info_obj
        }

        attempt_note <- if (current_attempt > 1L) sprintf(" [attempt %d/%d]", current_attempt, as.integer(MAX_INTERRUPTED_ATTEMPTS)) else ""
        pandora_log_user(
            uid = dataset$userID,
            channel = "simon",
            level = "INFO",
            scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
            event = "simon.model.start",
            message = sprintf(
                "Training %s on %d samples x %d features (%s)%s",
                model_display_label,
                nrow(modelData$training),
                length(pred_cols),
                ds_tag,
                attempt_note
            ),
            meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
        )
        emit_queue_progress(make_active_info("loading"), lease_sec = DEFAULT_LEASE_TTL_SEC)

        step_dir <- file.path(
            step_scratch_root,
            sprintf("cron_step_q%d_r%d_m%d_p%d", as.integer(serverData$queueID), as.integer(dataset$resampleID), as.integer(model_details$id[1L]), CRON_MASTER_PID)
        )
        if (dir.exists(step_dir)) {
            try(unlink(step_dir, recursive = TRUE, force = TRUE), silent = TRUE)
        }
        dir.create(step_dir, recursive = TRUE, showWarnings = FALSE, mode = "0700")
        step_in_rds <- file.path(step_dir, "step_in.rds")
        step_out_rds <- file.path(step_dir, "step_out.rds")
        step_stage_file <- file.path(step_dir, "stage.txt")
        step_log_file <- file.path(step_dir, "worker.log")

        step_input <- list(
            java_mem_mb = java_child_mem_mb,
            model_details = model_details,
            is_survival = is_survival,
            is_regression = is_regression,
            modelData = modelData,
            dataset = dataset,
            pred_cols = pred_cols,
            train_groups = train_groups,
            train_levels = train_levels,
            outcome_mapping = outcome_mapping,
            batch_spec = batch_spec,
            batch_meta_train = batch_meta_train,
            batch_meta_test = batch_meta_test,
            batch_method_eff = batch_method_eff,
            batch_col_eff = batch_col_eff,
            batch_cov_cols = batch_cov_cols,
            train_orig_idx = train_orig_idx,
            test_orig_idx = test_orig_idx,
            server_selected_options = serverData$selectedOptions,
            job_dir = JOB_DIR,
            reserved_model_id = reserved_model_id,
            cores = CORES
        )
        saveRDS(step_input, file = step_in_rds, compress = FALSE)

        post_train_grace_sec <- min(300, max(120, round(model_details$process_timeout * 0.5)))
        last_db_stage <- "loading"
        cat(paste0(
            slot_prefix(),
            sprintf(
                "===> INFO: Dispatching isolated worker for %s (modelID=%s, timeout=%ds, post_grace=%ds, mem_limit=%dMB, attempt=%d)\r\n",
                model,
                ifelse(is.na(reserved_model_id), "NA", as.character(reserved_model_id)),
                as.integer(round(model_details$process_timeout)),
                as.integer(post_train_grace_sec),
                as.integer(worker_mem_limit_mb),
                as.integer(current_attempt)
            )
        ))

        step_res <- pandora_run_isolated_step(
            worker_script = file.path(BACKEND_ROOT_DIR, "cron", "run_model_worker.R"),
            worker_args = c(step_in_rds, step_out_rds, step_stage_file),
            stage_file = step_stage_file,
            log_file = step_log_file,
            backend_dir = BACKEND_ROOT_DIR,
            runtime_dir = TEMP_DIR,
            timeout_sec = model_details$process_timeout,
            post_train_grace_sec = post_train_grace_sec,
            post_train_stages = c("evaluating", "saving"),
            initial_stage = "loading",
            mem_limit_mb = worker_mem_limit_mb,
            stop_flag_file = if (isTRUE(isStandAlone)) queue_stop_flag_file else NULL,
            check_lease_fn = check_active_queue_lease,
            on_progress_fn = function(info) {
                if (!verify_active_ownership()) {
                    return(invisible(FALSE))
                }
                if (isTRUE(info$stage_changed) && !identical(info$stage, last_db_stage)) {
                    last_db_stage <<- info$stage
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 2L,
                        stage = info$stage,
                        peak_rss_mb = info$peak_rss_mb
                    )
                }
                emit_queue_progress(
                    make_active_info(
                        info$stage,
                        rss_mb = info$rss_mb,
                        peak_rss_mb = info$peak_rss_mb,
                        child_pid = info$child_pid
                    ),
                    skip_lease_renew = TRUE
                )
            }
        )

        step_out <- if (isTRUE(step_res$ok) && file.exists(step_out_rds)) {
            tryCatch(readRDS(step_out_rds), error = function(e) {
                cat(paste0(slot_prefix(), "===> ERROR: Failed to deserialize worker output RDS for ", model, ": ", conditionMessage(e), "\r\n"))
                NULL
            })
        } else {
            NULL
        }
        try(unlink(step_dir, recursive = TRUE, force = TRUE), silent = TRUE)

        if (!is.null(step_res$kill_reason) && step_res$kill_reason %in% c("paused", "canceled", "deleted", "lease_lost")) {
            kr <- step_res$kill_reason
            cleanup_partial_model_files(reserved_model_id, if (is.list(step_out)) step_out$path_details else NULL)
            cat(paste0(slot_prefix(), "===> INFO: Isolated worker for ", model, " stopped cleanly (reason=", kr, ", peak_rss=", step_res$peak_rss_mb, "MB)\r\n"))
            if (identical(kr, "paused")) {
                if (isTRUE(db.apps.checkIfQueueExsist(serverData$queueID))) {
                    db.apps.pandora.clearPausedModelStub(reserved_model_id)
                    revert_running_resample_to_ready_if_exists(dataset$resampleID)
                }
                paused_ok <- if (!is.null(claimed_queue_id)) {
                    db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, 7L, require_active = TRUE)
                } else {
                    updateDatabaseField("dataset_queue", "status", 7L, "id", serverData$queueID)
                    TRUE
                }
                invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                if (isTRUE(paused_ok)) {
                    pandora_log_user(
                        uid = dataset$userID,
                        channel = "simon",
                        level = "WARN",
                        scope = paste0("Queue #", serverData$queueID),
                        event = "simon.worker.paused",
                        message = paste0("Paused SIMON Task #", serverData$queueID),
                        meta = list(queueID = as.integer(serverData$queueID))
                    )
                    emit_queue_progress(NULL, skip_lease_renew = TRUE, allow_unowned = TRUE)
                }
                if (!is.null(claimed_queue_id)) {
                    db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                    claimed_queue_id <- NULL
                }
                quit_with_drain_check()
            } else if (identical(kr, "deleted")) {
                invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                queue_deleted <- TRUE
                claimed_queue_id <- NULL
                quit_with_drain_check()
            } else if (identical(kr, "canceled")) {
                if (isTRUE(db.apps.checkIfQueueExsist(serverData$queueID))) {
                    db.apps.pandora.clearPausedModelStub(reserved_model_id)
                    revert_running_resample_to_ready_if_exists(dataset$resampleID)
                }
                invisible(try(file.remove(queue_stop_flag_file), silent = TRUE))
                if (!is.null(claimed_queue_id)) {
                    db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                    claimed_queue_id <- NULL
                }
                quit_with_drain_check()
            } else {
                claimed_queue_id <- NULL
                quit_with_drain_check()
            }
        }

        if (isFALSE(db.apps.checkIfQueueExsist(serverData$queueID))) {
            cleanup_partial_model_files(reserved_model_id, if (is.list(step_out)) step_out$path_details else NULL)
            cat(paste0(slot_prefix(), "===> INFO: Queue deleted while worker finished ", model, "; stopping.\r\n"))
            queue_deleted <- TRUE
            claimed_queue_id <- NULL
            quit_with_drain_check()
        }
        ensure_queue_lease_or_exit(DEFAULT_LEASE_TTL_SEC)
        if (!verify_active_ownership()) {
            cleanup_partial_model_files(reserved_model_id, if (is.list(step_out)) step_out$path_details else NULL)
            q_st_chk <- tryCatch(
                dbGetQuery(databasePool, sqlInterpolate(databasePool, "SELECT status FROM `dataset_queue` WHERE id = ?qid LIMIT 1;", qid = as.integer(serverData$queueID))),
                error = function(e) NULL
            )
            if (is.data.frame(q_st_chk) && nrow(q_st_chk) >= 1L && suppressWarnings(as.integer(q_st_chk$status[1L])) %in% c(2L, 7L)) {
                db.apps.pandora.clearPausedModelStub(reserved_model_id)
                revert_running_resample_to_ready_if_exists(dataset$resampleID)
            }
            abort_on_lost_ownership()
        }

        if (is.list(step_out) && isTRUE(step_out$skipped)) {
            cleanup_partial_model_files(reserved_model_id, step_out$path_details)
            skip_code <- if (!is.null(step_out$error_code) && nzchar(as.character(step_out$error_code))) as.character(step_out$error_code)[1L] else "UNSUPPORTED"
            skip_msg <- if (!is.null(step_out$skip_message) && nzchar(as.character(step_out$skip_message))) as.character(step_out$skip_message)[1L] else "Model skipped by isolated worker."
            cat(paste0(slot_prefix(), "===> INFO: SKIPPING ", model, " [", skip_code, "]: ", skip_msg, "\r\n"))
            if (identical(skip_code, "PKG_MISSING")) {
                pandora_log_user(
                    uid = dataset$userID,
                    channel = "simon",
                    level = "WARN",
                    scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                    event = "simon.model.pkg_missing",
                    message = skip_msg,
                    meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
                )
            }
            db.apps.pandora.markModelStage(
                dataset$resampleID,
                model_details$id[1L],
                status = 3L,
                stage = "skipped",
                error_code = skip_code,
                error_msg = skip_msg,
                exit_code = step_res$exit_status,
                peak_rss_mb = step_res$peak_rss_mb
            )
            emit_queue_progress(NULL)
            next()
        }

        explicit_err_code <- NULL
        metric_bits <- character(0)
        methodDetails <- list(modelID = reserved_model_id)
        problemType <- if (is_survival) "survival" else if (is_regression) "regression" else "classification"

        if (!isTRUE(step_res$ok) || !is.list(step_out)) {
            cleanup_partial_model_files(reserved_model_id, if (is.list(step_out)) step_out$path_details else NULL)
            if (!verify_active_ownership()) {
                abort_on_lost_ownership()
            }
            if (nzchar(step_res$log_tail %||% "")) {
                cat(paste0(slot_prefix(), "===> WORKER LOG TAIL (", model, "):\n", step_res$log_tail, "\n"))
            }
            explicit_err_code <- step_res$error_code %||% "WORKER_CRASH"
            error_models <- c(step_res$error_message %||% "Isolated worker exited unexpectedly without producing a result.")
            fail_stub <- list(status = FALSE, data = error_models[1L])
            tryCatch({
                performanceVariables <- getAllPerformanceVariables()
                methodDetails <- db.apps.pandora.saveMethodAnalysisData(
                    dataset$resampleID,
                    fail_stub,
                    NULL,
                    model_details,
                    performanceVariables,
                    NULL,
                    NULL,
                    NULL,
                    outcome_mapping,
                    error_models,
                    model_time_start,
                    training_time_ms = round(as.numeric(step_res$elapsed_sec) * 1000),
                    explicit_error_code = explicit_err_code,
                    exit_code = step_res$exit_status,
                    peak_rss_mb = step_res$peak_rss_mb
                )
            }, error = function(e) {
                cat(paste0(slot_prefix(), "===> WARNING: saveMethodAnalysisData failed after worker abort for ", model, ": ", conditionMessage(e), "\r\n"))
                if (verify_active_ownership()) {
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 0L,
                        stage = "failed",
                        error_code = explicit_err_code,
                        error_msg = paste(error_models, collapse = "\n"),
                        exit_code = step_res$exit_status,
                        peak_rss_mb = step_res$peak_rss_mb
                    )
                }
            })
        } else {
            problemType <- step_out$problem_type %||% problemType
            if (!is.null(step_out$model_interface) && nzchar(as.character(step_out$model_interface)[1L])) {
                model_details$interface <- as.character(step_out$model_interface)[1L]
            }
            error_models <- if (!is.null(step_out$error_models) && length(step_out$error_models) > 0L) {
                as.character(step_out$error_models)
            } else {
                character(0)
            }
            metric_bits <- if (!is.null(step_out$metric_bits) && length(step_out$metric_bits) > 0L) {
                as.character(step_out$metric_bits)
            } else {
                character(0)
            }
            cat(paste0(
                slot_prefix(),
                sprintf(
                    "===> INFO: Isolated worker finished %s (train_status=%s, backend=%s, elapsed=%.1fs, peak_rss=%dMB)\r\n",
                    model,
                    as.character(isTRUE(step_out$train_status)),
                    as.character(step_out$parallel_backend %||% "seq"),
                    as.numeric(step_res$elapsed_sec),
                    as.integer(step_res$peak_rss_mb)
                )
            ))

            if (!verify_active_ownership()) {
                cleanup_partial_model_files(reserved_model_id, step_out$path_details)
                abort_on_lost_ownership()
            }

            tryCatch({
                performanceVariables <- getAllPerformanceVariables()
                train_stub <- list(
                    status = isTRUE(step_out$train_status),
                    data = if (!isTRUE(step_out$train_status) && length(error_models) > 0L) error_models[1L] else NULL
                )
                methodDetails <- db.apps.pandora.saveMethodAnalysisData(
                    dataset$resampleID,
                    train_stub,
                    step_out$confusion_matrix,
                    model_details,
                    performanceVariables,
                    step_out$pr_auc,
                    step_out$auroc,
                    step_out$post_resample,
                    outcome_mapping,
                    error_models,
                    model_time_start,
                    train_perf = step_out$train_perf,
                    training_time_ms = step_out$training_time_ms,
                    exit_code = step_res$exit_status,
                    peak_rss_mb = step_res$peak_rss_mb
                )
                target_model_id <- if (!is.null(methodDetails$modelID) && is.finite(suppressWarnings(as.integer(methodDetails$modelID)[1L]))) {
                    as.integer(methodDetails$modelID)[1L]
                } else {
                    reserved_model_id
                }
                if (isTRUE(step_out$train_status)) {
                    if (!verify_active_ownership()) {
                        cleanup_partial_model_files(reserved_model_id, step_out$path_details)
                        abort_on_lost_ownership()
                    }
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 2L,
                        stage = "saving",
                        peak_rss_mb = step_res$peak_rss_mb
                    )
                    emit_queue_progress(make_active_info("saving", peak_rss_mb = step_res$peak_rss_mb))
                    if (!is.null(step_out$var_importance)) {
                        db.apps.pandora.saveVariableImportance(step_out$var_importance, target_model_id)
                    }
                    pd <- step_out$path_details
                    gz_path <- if (is.list(pd) && is.character(pd$gzipped_path) && length(pd$gzipped_path) == 1L) pd$gzipped_path else ""
                    ren_path <- if (is.list(pd) && is.character(pd$renamed_path) && length(pd$renamed_path) == 1L) pd$renamed_path else ""
                    file_id <- NULL
                    if (nzchar(gz_path) && file.exists(gz_path)) {
                        if (!verify_active_ownership()) {
                            cleanup_partial_model_files(reserved_model_id, step_out$path_details)
                            abort_on_lost_ownership()
                        }
                        saveDataPaths <- list(
                            path_initial = file.path(JOB_DIR, "models", paste0("modelID_", model, "_", target_model_id, ".RData")),
                            renamed_path = ren_path,
                            gzipped_path = gz_path,
                            file_path = ""
                        )
                        saveDataPaths$file_path <- uploadFile(
                            dataset$userID,
                            saveDataPaths$gzipped_path,
                            paste0("analysis/", serverData$queueID, "/", dataset$resampleID, "/models")
                        )
                        file_id <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)
                    }
                    if (!is.null(file_id)) {
                        updateDatabaseField("models", "ufid", file_id, "id", target_model_id)
                        if (length(error_models) > 0L) {
                            explicit_err_code <<- pandora_classify_model_error(error_models)
                            db.apps.pandora.markModelStage(
                                dataset$resampleID,
                                model_details$id[1L],
                                status = 0L,
                                stage = "failed",
                                error_code = explicit_err_code,
                                error_msg = paste(error_models, collapse = "\n"),
                                exit_code = step_res$exit_status,
                                peak_rss_mb = step_res$peak_rss_mb
                            )
                        } else {
                            db.apps.pandora.markModelStage(
                                dataset$resampleID,
                                model_details$id[1L],
                                status = 1L,
                                stage = "done",
                                exit_code = step_res$exit_status,
                                peak_rss_mb = step_res$peak_rss_mb
                            )
                        }
                    } else {
                        save_err <- "Error saving model information file"
                        explicit_err_code <<- "SAVE_FAILED"
                        error_models <<- c(error_models, save_err)
                        db.apps.pandora.markModelStage(
                            dataset$resampleID,
                            model_details$id[1L],
                            status = 0L,
                            stage = "failed",
                            error_code = "SAVE_FAILED",
                            error_msg = paste(error_models, collapse = "\n"),
                            exit_code = step_res$exit_status,
                            peak_rss_mb = step_res$peak_rss_mb
                        )
                    }
                } else {
                    explicit_err_code <- pandora_classify_model_error(error_models)
                }
            }, error = function(e) {
                persist_err <- paste0("Error persisting isolated model results: ", conditionMessage(e))
                cat(paste0(slot_prefix(), "===> ERROR: ", model, " - ", persist_err, "\r\n"))
                explicit_err_code <<- "SAVE_FAILED"
                error_models <<- c(error_models, persist_err)
                if (verify_active_ownership()) {
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 0L,
                        stage = "failed",
                        error_code = "SAVE_FAILED",
                        error_msg = paste(error_models, collapse = "\n"),
                        exit_code = step_res$exit_status,
                        peak_rss_mb = step_res$peak_rss_mb
                    )
                }
            })
            cleanup_partial_model_files(reserved_model_id, step_out$path_details)
        }

        model_elapsed_ms <- calculateTimeDifference(model_time_start, unit = "ms")
        if (!is.null(model_elapsed_ms) && length(model_elapsed_ms) == 1L && is.finite(as.numeric(model_elapsed_ms)) && as.numeric(model_elapsed_ms) > 0) {
            completed_durations_ms <- c(completed_durations_ms, as.numeric(model_elapsed_ms))
        }
        emit_queue_progress(NULL)
        if (length(error_models) > 0L) {
            cat(paste0(slot_prefix(), "===> ERROR: Training of ", model, " failed with ", length(error_models), " error(s) [", explicit_err_code %||% "UNKNOWN", ", peak_rss=", step_res$peak_rss_mb, "MB]:\r\n"))
            cat(paste0(slot_prefix(), "===>        ", paste(error_models, collapse = " | "), "\r\n"))
            err_short <- substr(pandora_sanitize_log(paste(error_models, collapse = "; ")), 1L, 260L)
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "WARN",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.failed",
                message = sprintf("Model %s did not converge or failed - %s", model_display_label, err_short),
                duration_ms = model_elapsed_ms,
                meta = list(
                    queueID = as.integer(serverData$queueID),
                    resampleID = as.integer(dataset$resampleID),
                    errorCode = explicit_err_code %||% pandora_classify_model_error(error_models),
                    peakRssMb = as.integer(step_res$peak_rss_mb)
                )
            )
        } else {
            metric_suffix <- if (length(metric_bits) > 0L) paste0(" - ", paste(metric_bits, collapse = ", ")) else ""
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "SUCCESS",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.done",
                message = sprintf("Trained %s [%s]%s", model_display_label, ds_tag, metric_suffix),
                duration_ms = model_elapsed_ms,
                meta = list(
                    queueID = as.integer(serverData$queueID),
                    resampleID = as.integer(dataset$resampleID),
                    modelID = if (!is.null(methodDetails$modelID)) as.integer(methodDetails$modelID) else NULL,
                    peakRssMb = as.integer(step_res$peak_rss_mb)
                )
            )
        }

        ## Cooperative inter-model time-slicing for classroom multi-user fairness
        quantum_models_done <- as.integer(quantum_models_done) + 1L
        quantum_elapsed_sec <- as.numeric(proc.time()[["elapsed"]]) - quantum_start_sec
        if (isTRUE(isStandAlone) && !is.null(claimed_queue_id) &&
            (quantum_models_done >= fair_quantum_models || quantum_elapsed_sec >= fair_quantum_sec)) {
            has_more_in_current_resample <- FALSE
            if (m_idx < length(rev_models)) {
                rem_internal_ids <- setdiff(as.character(rev_models[(m_idx + 1L):length(rev_models)]), models_restrict)
                if (length(rem_internal_ids) > 0L) {
                    rem_mpids <- suppressWarnings(as.integer(dataset$packages$id[dataset$packages$internal_id %in% rem_internal_ids]))
                    rem_mpids <- rem_mpids[!is.na(rem_mpids)]
                    if (length(rem_mpids) > 0L) {
                        done_mpids_df <- tryCatch(
                            dbGetQuery(
                                databasePool,
                                sqlInterpolate(
                                    databasePool,
                                    "SELECT mpid FROM `models` WHERE `drid` = ?drid AND `status` IN (0, 1, 3);",
                                    drid = as.integer(dataset$resampleID)
                                )
                            ),
                            error = function(e) NULL
                        )
                        done_mpids <- if (is.data.frame(done_mpids_df) && nrow(done_mpids_df) > 0L) {
                            suppressWarnings(as.integer(done_mpids_df$mpid))
                        } else {
                            integer(0)
                        }
                        has_more_in_current_resample <- length(setdiff(rem_mpids, done_mpids)) > 0L
                    }
                }
            }
            has_more_in_future_resamples <- FALSE
            if (ds_idx < length(datasets)) {
                for (next_ds_i in (ds_idx + 1L):length(datasets)) {
                    if (!isFALSE(datasets[[next_ds_i]]$status) && !is.null(datasets[[next_ds_i]]$packages) && nrow(datasets[[next_ds_i]]$packages) > 0L) {
                        has_more_in_future_resamples <- TRUE
                        break
                    }
                }
            }
            if ((isTRUE(has_more_in_current_resample) || isTRUE(has_more_in_future_resamples)) &&
                verify_active_ownership() &&
                isTRUE(db.apps.hasWaitingUnderservedPeer(queue_uid))) {
                resample_slice_ms <- calculateTimeDifference(resample_time_start, unit = "ms")
                if (!is.null(resample_slice_ms) && length(resample_slice_ms) == 1L && is.finite(as.numeric(resample_slice_ms)) && as.numeric(resample_slice_ms) > 0) {
                    incrementDatabaseFiled("dataset_resamples", "processing_time", resample_slice_ms, "id", dataset$resampleID)
                }
                if (isTRUE(has_more_in_current_resample)) {
                    revert_running_resample_to_ready_if_exists(dataset$resampleID)
                } else {
                    updateDatabaseField("dataset_resamples", "status", 5, "id", dataset$resampleID)
                }
                queue_slice_ms <- calculateTimeDifference(queue_start_time, unit = "ms")
                if (!is.null(queue_slice_ms) && length(queue_slice_ms) == 1L && is.finite(as.numeric(queue_slice_ms)) && as.numeric(queue_slice_ms) > 0) {
                    incrementDatabaseFiled("dataset_queue", "processing_time", queue_slice_ms, "id", serverData$queueID)
                }
                queue_start_time <- Sys.time()
                emit_queue_progress(
                    active_info = list(
                        resampleID = as.integer(dataset$resampleID),
                        label = "Queued (fair turn rotation)",
                        internalId = "queued_fair_yield",
                        stage = "queued_fair_yield",
                        isolated = TRUE
                    ),
                    skip_lease_renew = TRUE,
                    stage_override = "queued_fair_yield"
                )
                yielded_ok <- db.apps.yieldQueueLeaseFairly(claimed_queue_id, WORKER_ID)
                cat(paste0(
                    slot_prefix(),
                    sprintf(
                        "===> INFO: Cooperatively yielded queueID %s after %d model(s) (%.1fs) for waiting peer fairness (yielded=%s)\r\n",
                        as.character(serverData$queueID),
                        as.integer(quantum_models_done),
                        quantum_elapsed_sec,
                        as.character(isTRUE(yielded_ok))
                    )
                ))
                claimed_queue_id <- NULL
                close_cron_pool_and_quit(20L)
            }
        }
    } ## END caret model/algorithm loop

    if (isTRUE(queue_deleted)) {
        cat(paste0(slot_prefix(), "===> INFO: Queue ", serverData$queueID, " deleted; breaking out of resample loop.\r\n"))
        break()
    }

    if (!verify_active_ownership()) {
        abort_on_lost_ownership()
    }

    cat(paste0(slot_prefix(), "===> INFO: Processing of resample ID: ", dataset$resampleID, " END \r\n"))

    resample_total_time <- calculateTimeDifference(resample_time_start, unit = "ms")
    incrementDatabaseFiled("dataset_resamples", "processing_time", resample_total_time, "id", dataset$resampleID)
    ## 5 - Finished Success
    updateDatabaseField("dataset_resamples", "status", 5, "id", dataset$resampleID)

} ## MAIN RESAMPLE DATASET LOOP END

queue_total_time <- calculateTimeDifference(queue_start_time, unit = "ms")
final_owned <- !isTRUE(queue_deleted)

if (!isTRUE(queue_deleted)) {
    ## If we skipped all resamples mark queue as failed
    if (skipped_datasets >= total_datasets) {
        queue_status <- 6 # Finished - Errors
    } else {
        queue_status <- 5 # Finished - Success
    }

    if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        final_owned <- db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)
        if (isTRUE(final_owned)) {
            incrementDatabaseFiled("dataset_queue", "processing_time", queue_total_time, "id", serverData$queueID)
            emit_queue_progress(NULL, final_override = TRUE)
        } else {
            cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled before completion; leaving queue status unchanged\r\n"))
        }
        db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
        claimed_queue_id <- NULL
    } else {
        incrementDatabaseFiled("dataset_queue", "processing_time", queue_total_time, "id", serverData$queueID)
        updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
        emit_queue_progress(NULL, final_override = TRUE)
    }
} else {
    claimed_queue_id <- NULL
}

if (isTRUE(final_owned)) {
    ## Summarize final queue results for the user's activity stream
    q_summary_df <- tryCatch(
        dbGetQuery(
            databasePool,
            sqlInterpolate(
                databasePool,
                "SELECT COUNT(m.id) AS total_models,
                        SUM(CASE WHEN m.status = 1 THEN 1 ELSE 0 END) AS ok_models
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
}

cat(paste0(slot_prefix(), "======> INFO: PROCESSING END (", queue_total_time, " ms)  \r\n"))

has_more_queues_after_done <- if (isTRUE(isStandAlone)) {
    isTRUE(tryCatch(db.apps.hasMoreClaimableQueues(), error = function(e) FALSE))
} else {
    FALSE
}

## Release any remaining lease, unlink slot UPTIME_PID, and close DB pool cleanly
if (isTRUE(owns_pid_file) && file.exists(UPTIME_PID)) {
    cat(paste0(slot_prefix(), "======> INFO: Deleting UPTIME_PID file \r\n"))
}
cron_release_and_cleanup(close_pool = TRUE)

## Reap only orphaned descendant processes of this cron slot (never sibling slots)
cron_kill_own_children()

cat(paste0(slot_prefix(), "======> DONE \r\n"))
if (isTRUE(has_more_queues_after_done)) {
    quit(save = "no", status = 20L)
}
