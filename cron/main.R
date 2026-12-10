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
    # Guard so forked doMC worker children never release the parent lease or delete its PID file
    if (!identical(as.integer(Sys.getpid()), CRON_MASTER_PID)) {
        return(invisible(NULL))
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

ensure_queue_lease_or_exit <- function(ttl = 900L) {
    if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        if (!isTRUE(db.apps.renewQueueLease(claimed_queue_id, WORKER_ID, lease_sec = ttl))) {
            cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled; stopping slot cleanly\r\n"))
            close_cron_pool_and_quit(0L)
        }
    }
    invisible(TRUE)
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

    ## Atomically claim next eligible queue with per-user fairness (silent early exit on idle tick)
    serverData <- db.apps.claimNextQueue(WORKER_ID, initial_lease_sec = 900L)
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

cat(paste0(slot_prefix(), "===> INFO: Starting PANDORA analysis with ", CORES, " CPU cores and ", maximum_memory, " MB allocated (worker=", WORKER_ID, ")\r\n"))

queue_start_time <- Sys.time()

# Pin BLAS/OpenMP/data.table threads before forking doMC workers to avoid post-fork contention/deadlocks
if (!is.na(CORES) && CORES > 1L) {
    Sys.setenv(
        OPENBLAS_NUM_THREADS = "1",
        OMP_NUM_THREADS = "1",
        MKL_NUM_THREADS = "1",
        BLIS_NUM_THREADS = "1",
        VECLIB_MAXIMUM_THREADS = "1"
    )
    if (requireNamespace("data.table", quietly = TRUE)) {
        try(data.table::setDTthreads(1L), silent = TRUE)
    }
}

# set up the parallel CPU processing
registerDoMC(CORES)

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
        close_cron_pool_and_quit(0L)
    }
} else {
    updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
}
db.apps.pandora.recoverOrphanedRunningModels(serverData$queueID)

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
            close_cron_pool_and_quit(0L)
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
                pp_raw_to <- suppressWarnings(as.integer(datasets[[d]]$modelProcessingTimeLimit %||% 300L)[1L])
                pp_lease_ttl <- max(if (is.na(pp_raw_to) || pp_raw_to <= 0L) 600L else pp_raw_to + 300L, 900L)
                ensure_queue_lease_or_exit(pp_lease_ttl)
                cat(paste0(slot_prefix(), "===> INFO: Generating Train and Test data resampleID: ", rid, "  \r\n"))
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
    if (isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        if (!db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)) {
            cat(paste0(slot_prefix(), "Lease lost or queue paused/canceled; stopping slot cleanly\r\n"))
            close_cron_pool_and_quit(0L)
        }
    } else {
        updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
    }
}

queue_started_at <- format(as.POSIXct(queue_start_time, tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ")
planned_total_slots <- sum(vapply(datasets, function(ds) {
    if (isFALSE(ds$status) || is.null(ds$packages)) 0L else as.integer(nrow(ds$packages))
}, integer(1)))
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

emit_queue_progress <- function(active_info = NULL, final_override = FALSE, lease_sec = 900L, skip_lease_renew = FALSE) {
    if (!isTRUE(final_override) && !isTRUE(skip_lease_renew) && isTRUE(isStandAlone) && !is.null(claimed_queue_id)) {
        if (!isTRUE(db.apps.renewQueueLease(claimed_queue_id, WORKER_ID, lease_sec = lease_sec))) {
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
    db.apps.pandora.updateQueueProgress(serverData$queueID, payload)
}

## Lets sort resample datasets by number of samples so we process one with more samples first
# datasets <- datasets[order(-as.numeric(datasets$samples_total)),]

## MAIN DATASET LOOP START
for (dataset in datasets) {
    options(pandora.current_uid = suppressWarnings(as.integer(dataset$userID)[1L]))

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
    cat(paste0(slot_prefix(), "+++> INFO: Started resampleID: ", dataset$resampleID, " outcome: ", dataset$outcome, " at: ", resample_time_start, " Local-path: ", JOB_DIR, " <+++\r\n"))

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
            locks_dir <- file.path(TEMP_DIR, "locks")
            create_directory(locks_dir)
            stop_flag_file <- file.path(locks_dir, paste0("stop_cron_analysis_", as.integer(serverData$queueID)))
            if(file.exists(stop_flag_file)){ 
                cat(paste0(slot_prefix(), "======> INFO: Stopping current running task (stop flag detected) \r\n"))
                ## At this stage status of the queue should be changed to 7 - User paused
                queue_status <- 7
                paused_ok <- if (!is.null(claimed_queue_id)) {
                    db.apps.updateQueueStatusIfOwned(serverData$queueID, WORKER_ID, queue_status, require_active = TRUE)
                } else {
                    updateDatabaseField("dataset_queue", "status", queue_status, "id", serverData$queueID)
                    TRUE
                }
                invisible(file.remove(stop_flag_file))
                if (isTRUE(paused_ok)) {
                    pandora_log_user(
                        uid = dataset$userID,
                        channel = "simon",
                        level = "WARN",
                        scope = paste0("Queue #", serverData$queueID),
                        event = "simon.worker.paused",
                        message = paste0("Paused SIMON Task #", serverData$queueID, " after completing in-flight step"),
                        meta = list(queueID = as.integer(serverData$queueID))
                    )
                    emit_queue_progress(NULL, skip_lease_renew = TRUE)
                }
                if (!is.null(claimed_queue_id)) {
                    db.apps.releaseQueueLease(claimed_queue_id, WORKER_ID)
                    claimed_queue_id <- NULL
                }

                cat(paste0(slot_prefix(), "======> INFO: Deleting UPTIME_PID file and exiting \r\n"))
                close_cron_pool_and_quit(0L)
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
        model_lease_ttl <- max(as.integer(model_details$process_timeout %||% 300L) + 300L, 900L)
        ensure_queue_lease_or_exit(model_lease_ttl)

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
        is_loaded <- TRUE
        failed_package <- NULL
        model_info <- NULL

        if (is_survival) {
            if (!isSurvivalEngine(model) || !isTRUE(suppressWarnings(as.integer(model_details$survival)) == 1L)) {
                cat(paste0("===> WARNING: Skipping non-survival package in survival mode: ", model, "\r\n"))
                mark_model_skipped("UNSUPPORTED", paste0("Model '", model, "' does not support survival analysis mode."))
                next()
            }
            problemType <- "survival"
            model_details$prob <- FALSE
            model_details$interface <- "survival"
        } else {
            model_info_list <- caret::getModelInfo(model = model_details$internal_id, regex = FALSE)
            if (is.null(model_info_list) || length(model_info_list) == 0 || is.null(model_info_list[[1]])) {
                cat(paste0("===> ERROR: SKIPPING Unknown caret model: ", model_details$internal_id, "\r\n"))
                mark_model_skipped("UNSUPPORTED", paste0("Unknown caret model: ", as.character(model_details$internal_id[1L])))
                next()
            }
            model_info <- model_info_list[[1]]

            if (is_regression) {
                if (("Regression" %!in% model_info$type) || !isTRUE(suppressWarnings(as.integer(model_details$regression)) == 1L)) {
                    cat(paste0("===> WARNING: Skipping non-regression package in regression mode: ", model, "\r\n"))
                    mark_model_skipped("UNSUPPORTED", paste0("Model '", model, "' does not support regression analysis mode."))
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

                    if (!is.character(package) || length(package) != 1L || is.na(package) || !grepl("^[A-Za-z0-9._-]+$", package)) {
                        cat("===> ERROR: Rejected invalid R package identifier; skipping model \r\n")
                        is_loaded <- FALSE
                        failed_package <- as.character(package)[1L]
                        break()
                    }
                    if (!require(package, character.only=TRUE, quietly=TRUE, warn.conflicts=FALSE)) {
                        cat(paste0("===> ERROR: Required R package '", package, "' is not pre-installed. Runtime installation from GitHub is disabled for security; install the package offline/via image build.\r\n"))
                        is_loaded <- FALSE
                        failed_package <- package
                        break()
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
            pkg_skip_msg <- sprintf("Skipped %s - R dependency '%s' is unavailable on this worker", as.character(model_details$internal_id[1L]), as.character(failed_package))
            pandora_log_user(
                uid = dataset$userID,
                channel = "simon",
                level = "WARN",
                scope = paste0("Queue #", serverData$queueID, " / Split #", dataset$resampleID),
                event = "simon.model.pkg_missing",
                message = pkg_skip_msg,
                meta = list(queueID = as.integer(serverData$queueID), resampleID = as.integer(dataset$resampleID))
            )
            mark_model_skipped("PKG_MISSING", pkg_skip_msg)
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

        make_active_info <- function(stage_name) {
            list(
                resampleID = as.integer(dataset$resampleID),
                mpid = as.integer(model_details$id[1L]),
                model = as.character(model_details$internal_id[1L]),
                label = as.character(model_display_label),
                stage = as.character(stage_name),
                startedAt = format(as.POSIXct(model_time_start, tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ"),
                elapsedMs = as.integer(calculateTimeDifference(model_time_start, unit = "ms"))
            )
        }
        ensure_queue_lease_or_exit(model_lease_ttl)
        db.apps.pandora.markModelStage(dataset$resampleID, model_details$id[1L], status = 2L, stage = "training")
        emit_queue_progress(make_active_info("training"), lease_sec = model_lease_ttl)

        if (problemType == "survival") {
            trainModel <- trainSurvivalModel(
                modelData$training,
                model_name = model_details$internal_id,
                outcome_col = dataset$outcome,
                time_col = dataset$survivalTime,
                features = pred_cols,
                preProcess = dataset$preProcess,
                groupVec = train_groups,
                timeout_sec = model_details$process_timeout,
                batch_spec = batch_spec
            )
            if (isTRUE(trainModel$status)) {
                db.apps.pandora.markModelStage(dataset$resampleID, model_details$id[1L], status = 2L, stage = "evaluating")
                emit_queue_progress(make_active_info("evaluating"))
                trainingVariableImportance <- extractSurvivalVarImportance(trainModel$data)
                predictionObject <- predictSurvivalModel(trainModel$data, modelData$testing, batch_meta = batch_meta_test)
                if (isTRUE(predictionObject$status)) {
                    survEval <- computeSurvivalMetrics(
                        trainModel$data,
                        modelData$training,
                        modelData$testing,
                        dataset$outcome,
                        dataset$survivalTime,
                        train_batch_meta = batch_meta_train,
                        test_batch_meta = batch_meta_test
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
            ## Pass dataset$preProcess, train_groups, imbalanceSampling, and batch_spec into caretTrainModel() (zero leakage)
            trainModel <- caretTrainModel(
                modelData$training,
                model_details,
                problemType,
                dataset$outcome,
                dataset$preProcess,
                dataset$resampleID,
                JOB_DIR,
                groupVec = train_groups,
                imbalanceSampling = dataset$imbalanceSampling %||% "none",
                batch_spec = batch_spec
            )

            if(trainModel$status == TRUE){
                db.apps.pandora.markModelStage(dataset$resampleID, model_details$id[1L], status = 2L, stage = "evaluating")
                emit_queue_progress(make_active_info("evaluating"))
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
                predictionObject <- caretPredict(trainModel$data, modelData$testing, dataset$outcome, model_details, batch_meta = batch_meta_test)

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
            db.apps.pandora.markModelStage(dataset$resampleID, model_details$id[1L], status = 2L, stage = "saving")
            emit_queue_progress(make_active_info("saving"))
            if(!is.null(trainingVariableImportance)){
                db.apps.pandora.saveVariableImportance(
                    trainingVariableImportance,
                    methodDetails$modelID
                )
            }
            # Ensure zero transient training covariate metadata remains inside serialized wrapper closures or fold objects
            if (!is.null(trainModel$data$modelInfo)) {
                me_save <- attr(trainModel$data$modelInfo, "pandora_meta_env")
                if (is.environment(me_save)) me_save$batch_spec <- NULL
                if (is.function(trainModel$data$modelInfo$predict)) {
                    pe_save <- environment(trainModel$data$modelInfo$predict)
                    if (!is.null(pe_save) && exists("meta_env", envir = pe_save, inherits = FALSE)) {
                        me_inner <- base::get("meta_env", envir = pe_save, inherits = FALSE)
                        if (is.environment(me_inner)) me_inner$batch_spec <- NULL
                    }
                }
            }
            if ("batch_spec" %in% names(model_details)) {
                model_details[["batch_spec"]] <- NULL
            }
            extracted_batch_fit <- if (problemType == "survival") {
                if (!is.null(trainModel$data$foldPP)) {
                    trainModel$data$foldPP$meta_lookup <- NULL
                    trainModel$data$foldPP$batch_fit
                } else {
                    NULL
                }
            } else {
                fpp_save <- if (!is.null(trainModel$data$finalModel)) attr(trainModel$data$finalModel, "pandora_fold_pp") else NULL
                if (!is.null(fpp_save)) {
                    fpp_save$meta_lookup <- NULL
                    attr(trainModel$data$finalModel, "pandora_fold_pp") <- fpp_save
                    fpp_save$batch_fit
                } else {
                    NULL
                }
            }
            batch_adjust_summary <- if (exists("pandoraBatchAdjustSummary", mode = "function")) {
                pandoraBatchAdjustSummary(extracted_batch_fit)
            } else {
                NULL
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
                    timeColumn = dataset$timeColumn,
                    batchAdjustConfig = list(
                        method = batch_method_eff,
                        batchColumn = batch_col_eff,
                        residualizeCovariates = I(as.character(batch_cov_cols))
                    ),
                    batchAdjustSummary = batch_adjust_summary,
                    trainOrigRowIndices = train_orig_idx,
                    testOrigRowIndices = test_orig_idx,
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
            ## Save uncompressed .RData to avoid double-gzip overhead right before compressPath() (tar -zcf)
            save(pandoraData, file = saveDataPaths$path_initial, compress = FALSE)
            path_details = compressPath(saveDataPaths$path_initial)
            
            saveDataPaths$renamed_path = path_details$renamed_path
            saveDataPaths$gzipped_path = path_details$gzipped_path

            saveDataPaths$file_path = uploadFile(dataset$userID, saveDataPaths$gzipped_path, paste0("analysis/",serverData$queueID,"/",dataset$resampleID,"/models"))
            file_id <- db.apps.pandora.saveFileInfo(dataset$userID, saveDataPaths)

            if(!is.null(file_id)){
                updateDatabaseField("models", "ufid", file_id, "id", methodDetails$modelID)
                if (length(error_models) > 0) {
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 0L,
                        stage = "failed",
                        error_code = pandora_classify_model_error(error_models),
                        error_msg = paste(error_models, collapse = "\n")
                    )
                } else {
                    db.apps.pandora.markModelStage(
                        dataset$resampleID,
                        model_details$id[1L],
                        status = 1L,
                        stage = "done"
                    )
                }
            }else{
                updateDatabaseField("models", "status", 0, "id", methodDetails$modelID)
                updateDatabaseField("models", "stage", "failed", "id", methodDetails$modelID)
                updateDatabaseField("models", "error_code", "SAVE_FAILED", "id", methodDetails$modelID)
                message <- paste0("Error saving model information file")
                appendDatabaseFiled("models", "error", message, "id", methodDetails$modelID)

                error_models <- c(error_models, message)
            }
            
            if(file.exists(saveDataPaths$gzipped_path)){ file.remove(saveDataPaths$gzipped_path) }
            if(file.exists(saveDataPaths$renamed_path)){ file.remove(saveDataPaths$renamed_path) }
        }

        model_elapsed_ms <- calculateTimeDifference(model_time_start, unit = "ms")
        if (!is.null(model_elapsed_ms) && length(model_elapsed_ms) == 1L && is.finite(as.numeric(model_elapsed_ms)) && as.numeric(model_elapsed_ms) > 0) {
            completed_durations_ms <- c(completed_durations_ms, as.numeric(model_elapsed_ms))
        }
        emit_queue_progress(NULL)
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
        cat(paste0(slot_prefix(), "===> INFO: Queue ", serverData$queueID, " deleted; breaking out of resample loop.\r\n"))
        break()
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

## Release any remaining lease, unlink slot UPTIME_PID, and close DB pool cleanly
if (isTRUE(owns_pid_file) && file.exists(UPTIME_PID)) {
    cat(paste0(slot_prefix(), "======> INFO: Deleting UPTIME_PID file \r\n"))
}
cron_release_and_cleanup(close_pool = TRUE)

## Reap only orphaned descendant processes of this cron slot (never sibling slots)
cron_kill_own_children()

cat(paste0(slot_prefix(), "======> DONE \r\n"))
