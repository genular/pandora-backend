#!/usr/bin/Rscript --vanilla
# Disposable isolated child worker for dataset partitioning, preprocessing, and RFE
# (preProcessDataset). Opens its own minimal MariaDB pool (maxSize = 2) post-spawn and
# closes it cleanly on exit so no socket or flock descriptor is shared with cron/main.R.
# Args: --slot=<N> <in_rds> <out_rds> <stage_file>

Sys.setenv(
    PANDORA_R_DB_POOL_MAX = "2",
    OMP_NUM_THREADS = "1",
    OPENBLAS_NUM_THREADS = "1",
    MKL_NUM_THREADS = "1",
    BLIS_NUM_THREADS = "1",
    VECLIB_MAXIMUM_THREADS = "1",
    R_DATATABLE_NUM_THREADS = "1"
)
options(device = function(...) {
    dots <- list(...)
    dots$file <- NULL
    do.call(grDevices::pdf, c(list(file = NULL), dots))
})

detect_effective_mem_mib <- function() {
    host_mib <- NA_real_
    if (file.exists("/proc/meminfo")) {
        lines <- tryCatch(readLines("/proc/meminfo", n = 10L, warn = FALSE), error = function(e) character(0))
        hit <- grep("^MemTotal:", lines, value = TRUE)
        if (length(hit) >= 1L) {
            kb <- suppressWarnings(as.numeric(gsub("[^0-9]", "", hit[1L])))
            if (is.finite(kb) && kb > 0) {
                host_mib <- kb / 1024
            }
        }
    }
    cg_mib <- NA_real_
    if (file.exists("/sys/fs/cgroup/memory.max")) {
        raw_v2 <- tryCatch(trimws(readLines("/sys/fs/cgroup/memory.max", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_v2) && grepl("^[0-9]+$", raw_v2)) {
            b_v2 <- suppressWarnings(as.numeric(raw_v2))
            if (is.finite(b_v2) && b_v2 > 64 * 1024 * 1024 && b_v2 < 2^50) {
                cg_mib <- b_v2 / (1024 * 1024)
            }
        }
    }
    if (!is.finite(cg_mib) && file.exists("/sys/fs/cgroup/memory/memory.limit_in_bytes")) {
        raw_v1 <- tryCatch(trimws(readLines("/sys/fs/cgroup/memory/memory.limit_in_bytes", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_v1) && grepl("^[0-9]+$", raw_v1)) {
            b_v1 <- suppressWarnings(as.numeric(raw_v1))
            if (is.finite(b_v1) && b_v1 > 64 * 1024 * 1024 && b_v1 < 2^50) {
                cg_mib <- b_v1 / (1024 * 1024)
            }
        }
    }
    if (is.finite(cg_mib) && is.finite(host_mib)) return(min(cg_mib, host_mib))
    if (is.finite(cg_mib)) return(cg_mib)
    if (is.finite(host_mib)) return(host_mib)
    8192
}

cli_args <- commandArgs(trailingOnly = TRUE)
if (length(cli_args) < 4L) {
    stop("Usage: run_preprocess_worker.R --slot=<N> <in_rds> <out_rds> <stage_file>")
}
in_rds <- cli_args[2L]
out_rds <- cli_args[3L]
stage_file <- cli_args[4L]

write_stage <- function(stage_name) {
    tmp <- paste0(stage_file, ".tmp.", Sys.getpid())
    tryCatch({
        writeLines(as.character(stage_name)[1L], con = tmp)
        file.rename(tmp, stage_file)
    }, error = function(e) {
        if (file.exists(tmp)) try(unlink(tmp), silent = TRUE)
    })
}

write_result_atomic <- function(obj) {
    tmp <- paste0(out_rds, ".tmp.", Sys.getpid())
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, out_rds)
}

input <- readRDS(in_rds)
java_mem_mb <- suppressWarnings(as.integer(if (is.null(input$java_mem_mb)) 2048L else input$java_mem_mb)[1L])
if (is.na(java_mem_mb) || java_mem_mb < 256L) java_mem_mb <- 2048L
options(java.parameters = paste0("-Xmx", java_mem_mb, "M"))

is_rfe <- identical(suppressWarnings(as.integer(input$dataset$resampleDataSource)[1L]), 0L)
write_stage(if (is_rfe) "rfe" else "preprocessing")

source("server/includes/header.R")
on.exit({
    if (exists("databasePool", inherits = TRUE)) {
        pool_obj <- base::get("databasePool", inherits = TRUE)
        if (isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
            try(pool::poolClose(pool_obj), silent = TRUE)
        }
    }
}, add = TRUE)

suppressPackageStartupMessages({
    p_load(caret)
    p_load(dplyr)
})

if (requireNamespace("data.table", quietly = TRUE)) {
    try(data.table::setDTthreads(1L), silent = TRUE)
}
options(device = function(...) {
    dots <- list(...)
    dots$file <- NULL
    do.call(grDevices::pdf, c(list(file = NULL), dots))
})

cores <- suppressWarnings(as.integer(input$cores)[1L])
if (is.na(cores) || cores < 1L) {
    cores <- 1L
}
if (detect_effective_mem_mib() <= 20480) {
    cores <- min(cores, 2L)
}
if (cores > 1L && requireNamespace("doMC", quietly = TRUE)) {
    doMC::registerDoMC(cores)
} else if (requireNamespace("foreach", quietly = TRUE)) {
    foreach::registerDoSEQ()
}

source("cron/functions/database.R")
source("cron/functions/helpers.R")
source("cron/functions/batchAdjust.R")
source("cron/functions/resampleHelpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/preProcessDataset.R")

options(pandora.current_uid = suppressWarnings(as.integer(input$dataset$userID)[1L]))

err_msg <- NULL
ok <- tryCatch(
    isTRUE(preProcessDataset(input$dataset)),
    error = function(e) {
        err_msg <<- conditionMessage(e)
        FALSE
    }
)

write_result_atomic(list(
    ok = isTRUE(ok),
    error = err_msg
))
